import Foundation
import Combine

private struct QueueSkip: LocalizedError {
    let errorDescription: String?
    let advanced: Bool
}

struct PlayerSnapshot {
    var playback = PlaybackState()
    var recording: Recording?
    var upcoming: [QueuedTrack] = []
    var message: String?
    var hasPrevious = false
    var resumePending = false
    var shuffle = false
    var repeatMode = RepeatMode.off
    var canRepeatQueue = false

    var mediaTitle: String {
        guard let recording else { return "" }
        return recording.mediaTitle(track: playback.track)
    }

    var canAdvance: Bool { !upcoming.isEmpty || canRepeatQueue || recording?.neighbor(of: playback.track, offset: 1) != nil }
    var canGoBack: Bool { hasPrevious || recording?.neighbor(of: playback.track, offset: -1) != nil }

    func transport(recordingID: Recording.ID, track: Int, generation: UUID?) -> PlaybackState.Transport? {
        guard let recording, recording.id == recordingID, recording.generation == generation,
              playback.track == track, playback.transport != .stopped else { return nil }
        return playback.transport
    }
}

// Selection, queue mutations and automatic progression share the playback
// worker. The audio callback continues to consume only the PCM ring.
final class LibraryPlayer {
    let playback: Playback
    private let preferences: ListeningPreferences?
    private var queue: ListeningQueue
    private var repeatMode: RepeatMode
    private var selection: QueuedTrack?
    var recording: Recording? { selection?.recording }
    var upcoming: [QueuedTrack] { queue.upcoming }
    private var history: [QueuedTrack] = []

    var snapshot: PlayerSnapshot {
        PlayerSnapshot(playback: playback.state, recording: recording, upcoming: upcoming,
                       hasPrevious: !history.isEmpty, resumePending: playback.resumeAfterInterruption,
                       shuffle: queue.isShuffled, repeatMode: repeatMode, canRepeatQueue: canRepeatQueue)
    }

    private var canRepeatQueue: Bool {
        repeatMode == .all && (!queue.cycle.isEmpty || playback.hasPlayedSelection && selection != nil)
    }

    var publish: ((PlayerSnapshot) -> Void)?
    var presentMedia: ((PlayerSnapshot) -> Void)?
    var presentProgress: ((PlaybackState, Recording?) -> Void)?
    var progress: ((PlaybackState) -> Void)?

    init(playback: Playback = Playback(), preferences: ListeningPreferences? = nil,
         randomIndex: @escaping (Range<Int>) -> Int = { Int.random(in: $0) }) {
        self.playback = playback
        self.preferences = preferences
        queue = ListeningQueue(randomIndex: randomIndex)
        queue.setShuffle(preferences?.shuffle ?? false)
        repeatMode = preferences?.repeatMode ?? .off
        playback.progress = { [weak self] state in
            guard let self else { return }
            self.presentProgress?(state, self.recording)
            self.progress?(state)
        }
        playback.notify = { [weak self] state in
            self?.perform {
                if let error = state.error { throw PlayerFailure(error) }
                try $0.completed()
            }
        }
    }

    @discardableResult
    func perform(_ action: (LibraryPlayer) throws -> Void) -> Bool {
        var message: String?
        var success = true
        do {
            try action(self)
        } catch let warning as QueueSkip {
            message = warning.errorDescription
            success = warning.advanced
        } catch {
            message = error.localizedDescription
            success = false
        }
        var result = snapshot
        result.message = message
        presentMedia?(result)
        publish?(result)
        return success
    }

    func prepare(_ item: Recording, track: Int? = nil, continuingSession: Bool = false) throws {
        let data = try item.readForPlayback()
        try playback.load(data, track: track, continuingSession: continuingSession, packageTiming: item.packageTiming)
        selection = QueuedTrack(recording: item, track: playback.state.track)
    }

    func setShuffle(_ enabled: Bool) {
        queue.setShuffle(enabled)
        preferences?.shuffle = enabled
    }

    func setRepeatMode(_ mode: RepeatMode) {
        repeatMode = mode
        preferences?.repeatMode = mode
    }

    func play() throws {
        try playback.play()
        if let selection { queue.register(selection) }
    }

    func play(_ item: Recording, track: Int) throws {
        if let selection, selection.recording.id == item.id,
           selection.recording.generation == item.generation, selection.track == track {
            try play()
            return
        }
        let previous = playback.hasPlayedSelection ? selection : nil
        let entry = QueuedTrack(recording: item, track: track)
        try start(entry)
        queue.begin(with: entry)
        if let previous { history.append(previous) }
    }

    func select(_ track: Int) throws {
        guard let current = selection, current.track != track else { return }
        let previous = playback.hasPlayedSelection ? current : nil
        defer {
            // A restart can fail after the selection itself has changed.
            if playback.state.track == track {
                let entry = QueuedTrack(recording: current.recording, track: track)
                selection = entry
                queue.begin(with: entry)
                if let previous { history.append(previous) }
            }
        }
        try playback.select(track)
    }

    private func load(_ entry: QueuedTrack) throws {
        try prepare(entry.recording, track: entry.track, continuingSession: true)
        selection = entry
    }

    private func start(_ entry: QueuedTrack) throws {
        try load(entry)
        try playback.play()
    }

    func playQueue(_ authored: ListeningQueue.Authored) throws {
        let previous = playback.hasPlayedSelection ? selection : nil
        try start(authored.first)
        queue.replace(with: authored)
        if let previous { history.append(previous) }
    }

    func enqueue(_ item: Recording, track: Int) {
        queue.append(QueuedTrack(recording: item, track: track))
    }

    func dequeue(_ id: QueuedTrack.ID) {
        queue.removeUpcoming(id)
    }

    func remove(_ item: Recording) {
        discardTracks { $0.id == item.id }
    }

    func retireCollection(_ id: String) {
        discardTracks { $0.collectionID == id }
    }

    func migrate(_ package: CollectionCatalog, store: CollectionStore) throws {
        func replacement(_ entry: QueuedTrack) -> QueuedTrack? {
            guard entry.recording.collectionID == package.collection.id else { return entry }
            guard let id = entry.recording.packageTrackID, let track = package.tracks[id],
                  let recording = store.recording(track.manifest, in: package.collection, inventory: package.inventory,
                                                  album: track.soundtrack.manifest.title,
                                                  attribution: track.soundtrack.manifest.attribution) else { return nil }
            return QueuedTrack(id: entry.id, recording: recording, track: track.manifest.playerIndex)
        }
        queue.rebind(replacement)
        history = history.compactMap(replacement)
        guard let old = selection, old.recording.collectionID == package.collection.id else { return }
        guard let next = replacement(old) else {
            playback.shutdown()
            selection = nil
            return
        }
        // Keep the live graph when the payload and resolved plan still match.
        if old.recording.packageHash == next.recording.packageHash,
           playback.matchesPlan(next.recording.packageTiming) {
            selection = next
            return
        }
        let state = playback.state
        do {
            try load(next)
            if state.transport != .stopped {
                try playback.play()
                if state.transport == .paused { playback.pause() }
                try playback.seek(to: state.elapsed)
            }
        } catch {
            playback.shutdown()
            selection = nil
            throw error
        }
    }

    func reconcileCollections(_ generations: [String: UUID]) {
        discardTracks { item in
            guard let id = item.collectionID else { return false }
            return generations[id] != item.generation
        }
    }

    private func discardTracks(where stale: (Recording) -> Bool) {
        history.removeAll { stale($0.recording) }
        queue.remove { stale($0.recording) }
        if let item = recording, stale(item) {
            playback.shutdown()
            selection = nil
        }
    }

    private func completed() throws {
        if repeatMode == .one {
            if playback.state.duration != 0 { try playback.play() }
        } else {
            try next()
        }
    }

    private func next() throws {
        let previous = playback.hasPlayedSelection ? selection : nil
        if let previous { queue.register(previous) }
        var restarted = false
        var advanced = false
        var firstFailure: String?
        var skipped = 0
        while true {
            if let entry = queue.takeNext() {
                if let error = try startQueuedTrack(entry) {
                    queue.remove { $0.id == entry.id }
                    skipped += 1
                    if firstFailure == nil {
                        firstFailure = "\(entry.recording.title) — \(error.localizedDescription)"
                    }
                    continue
                }
                queue.didPlay(entry)
                if let previous, previous.id != entry.id { history.append(previous) }
                advanced = true
                break
            }
            guard canRepeatQueue, !restarted else { break }
            queue.restart(after: previous)
            // Keep a cycle of navigation history without growing across wraps.
            history = Array(history.suffix(max(0, queue.cycle.count - 1)))
            restarted = true
        }
        if let firstFailure {
            throw QueueSkip(errorDescription: "Skipped \(skipped) queued item(s). \(firstFailure)", advanced: advanced)
        }
    }

    private func startQueuedTrack(_ item: QueuedTrack) throws -> Error? {
        do {
            try load(item)
            if playback.state.duration == 0 {
                return PlayerFailure("This subsong has an authored duration of zero.")
            }
        } catch {
            return error
        }
        do {
            try playback.play()
        } catch let error as PlaybackEmulationFailure {
            return error
        }
        // Audio session or engine errors propagate so the selected track can be retried.
        return nil
    }

    func advance() throws {
        if !upcoming.isEmpty || canRepeatQueue {
            try next()
        } else if let recording, let track = recording.neighbor(of: playback.state.track, offset: 1) {
            try play(recording, track: track)
        }
    }

    func previous() throws {
        let current = selection
        let previous: QueuedTrack
        if let last = history.last {
            previous = last
            try start(previous)
            history.removeLast()
        } else if let current, let track = current.recording.neighbor(of: current.track, offset: -1) {
            previous = QueuedTrack(recording: current.recording, track: track)
            try start(previous)
        } else {
            return
        }
        queue.goBack(from: current, to: previous)
    }
}

@MainActor
final class PlayerModel: ObservableObject {
    @Published private(set) var player = PlayerSnapshot()
    @Published private(set) var recordings: [Recording] = []
    @Published private(set) var favoriteIDs: [TrackIdentity]
    @Published private(set) var catalog = LibraryCatalog()
    @Published private(set) var busy = true
    @Published private(set) var importing = false
    @Published var libraryMessage: String?

    private let session: LibraryPlayer
    private let preferences: ListeningPreferences
    let media: SystemMedia
    private let library: MusicLibrary
    private var importProgress: Progress?
    private let libraryQueue = DispatchQueue(label: "CirrusRetro.library", qos: .userInitiated)

    init(applicationSupport: URL = FileManager.default.urls(for: .applicationSupportDirectory,
                                                             in: .userDomainMask)[0],
         defaults: UserDefaults = .standard, media: SystemMedia = SystemMedia()) {
        let preferences = ListeningPreferences(defaults: defaults)
        self.preferences = preferences
        favoriteIDs = preferences.favorites
        session = LibraryPlayer(preferences: preferences)
        library = MusicLibrary(applicationSupport: applicationSupport)
        self.media = media
        player = session.snapshot
        session.publish = { [weak self] snapshot in
            DispatchQueue.main.async {
                guard let self else { return }
                self.player = snapshot
            }
        }
        session.progress = { [weak self] state in
            DispatchQueue.main.async {
                guard let self else { return }
                guard self.player.playback.playbackID == state.playbackID,
                      self.player.playback.transport == state.transport else { return }
                self.player.playback.elapsed = state.elapsed
                self.player.playback.seeking = state.seeking
            }
        }
        media.connect(to: session)
        updateLibrary { library, _ in
            do {
                let legacy = try library.migrateLegacy()
                return (legacy, nil)
            } catch {
                return (nil, "Previous import — \(error.localizedDescription)")
            }
        }
    }

    deinit {
        let session = session
        session.playback.queue.async { session.playback.shutdown() }
    }

    // Storage edits are serialized and published together with a fresh catalog.
    // File coordination and emulator validation on import stay off the audio worker.
    private func updateLibrary(
        _ edit: @escaping (MusicLibrary, (String) -> Void) throws -> (preferred: Recording?, message: String?),
        removed: Recording? = nil
    ) {
        let library = library
        let session = session
        busy = true
        libraryQueue.async { [weak self] in
            var preferred: Recording?
            var message: String?
            var removedItem: Recording?
            var retiredCollections = Set<String>()
            do {
                (preferred, message) = try edit(library) { id in
                    retiredCollections.insert(id)
                    // A later Files provider read in the same batch may take time.
                    session.playback.queue.async { session.perform { $0.retireCollection(id) } }
                }
                removedItem = removed
            } catch {
                message = error.localizedDescription
            }

            let contents = Result {
                let contents = try library.contents()
                let catalog = LibraryCatalog(collections: contents.collections, recordings: contents.recordings)
                return (contents, catalog)
            }
            DispatchQueue.main.async { [weak self, preferred, message, removedItem, retiredCollections] in
                guard let self else { return }
                var notices = [message].compactMap { $0 }
                switch contents {
                case .success(let (contents, catalog)):
                    self.recordings = contents.recordings
                    self.catalog = catalog
                    let generations = Dictionary(uniqueKeysWithValues: contents.collections.map { ($0.id, $0.generation) })
                    if contents.unreadableEntries > 0 {
                        notices.append("Some library metadata could not be read.")
                    }
                    let first = preferred ?? contents.recordings.first(where: \.available)
                    self.perform { session in
                        session.reconcileCollections(generations)
                        if let removedItem { session.remove(removedItem) }
                        if removedItem == nil, session.recording == nil, let first {
                            try session.prepare(first)
                        }
                    }
                case .failure(let error):
                    notices.append(error.localizedDescription)
                    if let removedItem {
                        self.recordings.removeAll { $0.id == removedItem.id }
                        self.perform { $0.remove(removedItem) }
                    }
                    if removedItem != nil || !retiredCollections.isEmpty {
                        let unchanged = self.catalog.collections.filter { !retiredCollections.contains($0.id) }
                        self.catalog = LibraryCatalog(collections: unchanged, recordings: self.recordings)
                    }
                }
                self.libraryMessage = notices.isEmpty ? nil : notices.joined(separator: "\n")
                self.importProgress = nil
                self.importing = false
                self.busy = false
            }
        }
    }

    func cancelImport() { importProgress?.cancel() }

    func open(_ urls: [URL]) {
        guard !busy, !urls.isEmpty else { return }
        let progress = Progress(totalUnitCount: Int64(urls.count))
        importProgress = progress
        importing = true
        let session = session
        updateLibrary { library, retire in
            var first: Recording?
            var added = 0, duplicates = 0, failed = 0
            var firstError: String?
            for url in urls {
                if progress.isCancelled { firstError = "Import cancelled"; break }
                do {
                    if url.pathExtension.lowercased() == "cirruspack" {
                        if try library.collections.install(from: url, checkCancellation: {
                            if progress.isCancelled { throw PlayerFailure("Import cancelled") }
                        }, didPublish: { installed in
                            if installed.manifest.schema_version == 2 {
                                let catalog = CollectionCatalog(installed)
                                session.playback.queue.sync {
                                    session.perform { try $0.migrate(catalog, store: library.collections) }
                                }
                            } else { retire(installed.id) }
                        }) { added += 1 } else { duplicates += 1 }
                        continue
                    }
                    let result = try library.add(MusicImport.fromFiles(url), fileName: url.lastPathComponent)
                    if first == nil { first = result.recording }
                    if result.added { added += 1 } else { duplicates += 1 }
                } catch {
                    failed += 1
                    if firstError == nil { firstError = "\(url.lastPathComponent) — \(error.localizedDescription)" }
                }
            }
            var summary: String?
            if duplicates > 0 || failed > 0 || progress.isCancelled {
                summary = "Imported \(added) · Already in Library \(duplicates) · Failed \(failed)"
                if let firstError { summary = "\(summary ?? "")\n\(firstError)" }
            }
            return (first, summary)
        }
    }

    func remove(_ collection: InstalledCollection) {
        guard !busy else { return }
        updateLibrary { library, retire in
            try library.collections.remove(collection)
            retire(collection.id)
            return (nil, nil)
        }
    }

    func resolveTrack(_ id: TrackIdentity) -> (recording: Recording, track: Int)? {
        catalog.resolveTrack(id, collections: library.collections)
    }

    func chooseTrack(_ id: TrackIdentity, enqueue: Bool) {
        guard !busy, let (item, track) = resolveTrack(id) else { return }
        if enqueue {
            self.enqueue(item, track: track)
        } else {
            play(item, track: track)
        }
    }

    func playMusic(_ tracks: [PackManifest.Track], in collection: String) {
        guard !busy else { return }
        let catalog = catalog, store = library.collections, session = session
        libraryQueue.async {
            let entries = tracks.compactMap { track -> QueuedTrack? in
                guard let item = catalog.resolveTrack(.package(collection: collection, track: track.id),
                                                      collections: store) else { return nil }
                return QueuedTrack(recording: item.recording, track: item.track)
            }
            guard let authored = ListeningQueue.Authored(entries) else { return }
            session.playback.queue.async { session.perform { try $0.playQueue(authored) } }
        }
    }

    func toggleFavorite(_ id: TrackIdentity) {
        var updated = favoriteIDs
        if let index = updated.firstIndex(of: id) {
            updated.remove(at: index)
        } else {
            updated.append(id)
        }
        preferences.favorites = updated
        favoriteIDs = updated
    }

    func remove(_ item: Recording) {
        guard !busy else { return }
        updateLibrary({ library, _ in
            try library.remove(item)
            return (nil, nil)
        }, removed: item)
    }

    private func perform(_ action: @escaping (LibraryPlayer) throws -> Void) {
        let session = session
        session.playback.queue.async { session.perform(action) }
    }

    private func play(_ item: Recording, track: Int) { perform { try $0.play(item, track: track) } }
    private func enqueue(_ item: Recording, track: Int) { perform { $0.enqueue(item, track: track) } }
    func dequeue(_ id: QueuedTrack.ID) { perform { $0.dequeue(id) } }
    func next() { if !busy { perform { try $0.advance() } } }
    func previous() { if !busy { perform { try $0.previous() } } }
    func setShuffle(_ enabled: Bool) { perform { $0.setShuffle(enabled) } }
    func setRepeatMode(_ mode: RepeatMode) { perform { $0.setRepeatMode(mode) } }
    func play() { if !busy { perform { try $0.play() } } }
    func seek(_ seconds: Double, playbackID: UUID) {
        perform { session in
            guard session.playback.state.playbackID == playbackID else { return }
            try session.playback.seek(to: seconds)
        }
    }
    func pause() { perform { $0.playback.pause() } }
    func stop() { perform { $0.playback.stop() } }
    func select(_ track: Int) { if !busy { perform { try $0.select(track) } } }
}
