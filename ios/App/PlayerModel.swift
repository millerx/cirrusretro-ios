import Foundation
import Combine

struct QueuedTrack: Identifiable {
    let id = UUID()
    let recording: Recording
    let track: Int
}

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

    var canAdvance: Bool { !upcoming.isEmpty || (recording?.collectionID == nil && playback.track + 1 < playback.count) }
    var canGoBack: Bool { hasPrevious || (recording?.collectionID == nil && playback.track > 0) }

    func transport(recordingID: Recording.ID, track: Int, generation: UUID?) -> PlaybackState.Transport? {
        guard let recording, recording.id == recordingID, recording.generation == generation,
              playback.track == track else { return nil }
        return playback.transport
    }
}

// Selection, queue mutations and automatic progression share the playback
// worker. The audio callback continues to consume only the PCM ring.
final class LibraryPlayer {
    let playback: Playback
    private(set) var recording: Recording?
    private(set) var upcoming: [QueuedTrack] = []
    private var history: [QueuedTrack] = []
    var snapshot: PlayerSnapshot {
        PlayerSnapshot(playback: playback.state, recording: recording, upcoming: upcoming,
                       hasPrevious: !history.isEmpty, resumePending: playback.resumeAfterInterruption)
    }

    var publish: ((PlayerSnapshot) -> Void)?

    init(playback: Playback = Playback()) {
        self.playback = playback
        playback.notify = { [weak self] state in
            self?.perform {
                if let error = state.error { throw PlayerFailure(error) }
                try $0.next()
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
        publish?(result)
        return success
    }

    func prepare(_ item: Recording, track: Int? = nil, continuingSession: Bool = false) throws {
        let data = try item.readForPlayback()
        try playback.load(data, track: track, continuingSession: continuingSession)
        recording = item
    }

    func play(_ item: Recording, track: Int) throws {
        switch snapshot.transport(recordingID: item.id, track: track, generation: item.generation) {
        case .playing: return
        case .paused:
            try playback.play()
            return
        default: break
        }
        let previous = playback.hasPlayedSelection ? currentTrack : nil
        try start(item, track: track)
        if let previous { history.append(previous) }
    }

    private var currentTrack: QueuedTrack? {
        recording.map { QueuedTrack(recording: $0, track: playback.state.track) }
    }

    private func start(_ item: Recording, track: Int) throws {
        try prepare(item, track: track, continuingSession: true)
        try playback.play()
    }

    func enqueue(_ item: Recording, track: Int) {
        upcoming.append(QueuedTrack(recording: item, track: track))
    }

    func dequeue(_ id: QueuedTrack.ID) {
        upcoming.removeAll { $0.id == id }
    }

    func remove(_ item: Recording) {
        history.removeAll { $0.recording.id == item.id }
        upcoming.removeAll { $0.recording.id == item.id }
        if recording?.id == item.id {
            playback.shutdown()
            recording = nil
        }
    }

    func retireCollection(_ id: String) {
        discardPackageTracks { $0.collectionID == id }
    }

    func reconcileCollections(_ generations: [String: UUID]) {
        discardPackageTracks { item in
            guard let id = item.collectionID else { return false }
            return generations[id] != item.generation
        }
    }

    private func discardPackageTracks(where stale: (Recording) -> Bool) {
        history.removeAll { stale($0.recording) }
        upcoming.removeAll { stale($0.recording) }
        if let item = recording, stale(item) {
            playback.shutdown()
            recording = nil
        }
    }

    func next() throws {
        let previous = playback.hasPlayedSelection ? currentTrack : nil
        var advanced = false
        var firstFailure: String?
        var skipped = 0
        while !upcoming.isEmpty {
            let item = upcoming.removeFirst()
            guard let error = try startQueuedTrack(item) else {
                advanced = true
                if let previous { history.append(previous) }
                break
            }
            skipped += 1
            if firstFailure == nil {
                firstFailure = "\(item.recording.title) — \(error.localizedDescription)"
            }
        }
        if let firstFailure {
            throw QueueSkip(errorDescription: "Skipped \(skipped) queued item(s). \(firstFailure)", advanced: advanced)
        }
    }

    private func startQueuedTrack(_ item: QueuedTrack) throws -> Error? {
        do {
            try prepare(item.recording, track: item.track, continuingSession: true)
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
        if !upcoming.isEmpty {
            try next()
        } else if let recording, recording.collectionID == nil, playback.state.track + 1 < playback.state.count {
            try play(recording, track: playback.state.track + 1)
        }
    }

    func previous() throws {
        guard let current = currentTrack else { return }
        if let last = history.last {
            try start(last.recording, track: last.track)
            history.removeLast()
        } else if current.recording.collectionID == nil, current.track > 0 {
            try start(current.recording, track: current.track - 1)
        } else {
            return
        }
        upcoming.insert(current, at: 0)
    }
}

@MainActor
final class PlayerModel: ObservableObject {
    @Published private(set) var player = PlayerSnapshot()
    @Published private(set) var recordings: [Recording] = []
    @Published private(set) var catalog = LibraryCatalog()
    @Published private(set) var busy = true
    @Published private(set) var importing = false
    @Published var libraryMessage: String?

    private let session = LibraryPlayer()
    private let media: SystemMedia
    private let library: MusicLibrary
    private let libraryQueue = DispatchQueue(label: "CirrusRetro.library", qos: .userInitiated)

    init(applicationSupport: URL = FileManager.default.urls(for: .applicationSupportDirectory,
                                                             in: .userDomainMask)[0]) {
        library = MusicLibrary(applicationSupport: applicationSupport)
        media = SystemMedia()
        session.publish = { [weak self] snapshot in
            DispatchQueue.main.async {
                guard let self else { return }
                self.player = snapshot
                self.media.update(snapshot)
            }
        }
        session.playback.progress = { [weak self] state in
            DispatchQueue.main.async {
                guard let self else { return }
                self.player.playback = state
                self.media.update(self.player)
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
                self.importing = false
                self.busy = false
            }
        }
    }

    func open(_ urls: [URL]) {
        guard !busy, !urls.isEmpty else { return }
        importing = true
        updateLibrary { library, retire in
            var first: Recording?
            var added = 0, duplicates = 0, failed = 0
            var firstError: String?
            for url in urls {
                do {
                    if url.pathExtension.lowercased() == "cirruspack" {
                        let data = try MusicImport.fromFiles(url, limit: StoredArchive.limit)
                        if try library.collections.install(data, didCommit: retire) { added += 1 } else { duplicates += 1 }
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
            if duplicates > 0 || failed > 0 {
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

    func selectPackageTrack(collection id: String, track trackID: String, enqueue: Bool) {
        guard !busy, let package = catalog.packages[id], let track = package.tracks[trackID],
              let item = library.collections.recording(track.manifest, in: package.collection,
                                                       inventory: package.inventory,
                                                       album: track.soundtrack.manifest.title) else { return }
        let index = track.manifest.playerIndex
        if enqueue {
            self.enqueue(item, track: index)
        } else {
            play(item, track: index)
        }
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

    func play(_ item: Recording, track: Int) { perform { try $0.play(item, track: track) } }
    func enqueue(_ item: Recording, track: Int) { perform { $0.enqueue(item, track: track) } }
    func dequeue(_ id: QueuedTrack.ID) { perform { $0.dequeue(id) } }
    func next() { perform { try $0.next() } }
    func play() { perform { try $0.playback.play() } }
    func pause() { perform { $0.playback.pause() } }
    func stop() { perform { $0.playback.stop() } }
    func select(_ track: Int) { perform { try $0.playback.select(track) } }
}
