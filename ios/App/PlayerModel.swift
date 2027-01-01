import Foundation
import Combine

private struct SkippedTracks: LocalizedError {
    let errorDescription: String?
    let advanced: Bool
}

struct PlayerSnapshot {
    var playback = PlaybackState()
    var recording: Recording?
    var soundtrackPosition: SoundtrackPosition?
    var message: String?
    var canAdvance = false
    var canGoBack = false
    var resumePending = false
    var shuffle = false
    var repeatMode = RepeatMode.off

    var mediaTitle: String {
        guard let recording else { return "" }
        return recording.mediaTitle(track: playback.track)
    }

    func transport(recordingID: Recording.ID, track: Int, generation: UUID?,
                   position: SoundtrackPosition? = nil) -> PlaybackState.Transport? {
        guard let recording, recording.id == recordingID, recording.generation == generation,
              position == nil || position == soundtrackPosition,
              playback.track == track, playback.transport != .stopped else { return nil }
        return playback.transport
    }
}

// The playback worker owns the sequence and decoder. The audio callback
// continues to consume only the PCM ring.
final class LibraryPlayer {
    let playback: Playback
    private let preferences: ListeningPreferences?
    private let randomIndex: (Range<Int>) -> Int
    private var sequence: PlaybackSequence?
    private var shuffle: Bool
    private var repeatMode: RepeatMode

    var recording: Recording? { sequence?.current.recording }

    var snapshot: PlayerSnapshot {
        let position: SoundtrackPosition? = sequence.flatMap { sequence in
            guard sequence.sourceGeneration == sequence.current.recording.generation else { return nil }
            return sequence.section.map { SoundtrackPosition(section: $0, index: sequence.position) }
        }
        let wraps = repeatMode == .all
        let canGoBack = sequence.map { $0.canMove(.previous, wrapping: wraps && $0.count > 1) } ?? false
        return PlayerSnapshot(playback: playback.state, recording: recording, soundtrackPosition: position,
                              canAdvance: sequence?.canMove(.next, wrapping: wraps) ?? false, canGoBack: canGoBack,
                              resumePending: playback.resumeAfterInterruption, shuffle: shuffle, repeatMode: repeatMode)
    }

    var publish: ((PlayerSnapshot) -> Void)?
    var presentMedia: ((PlayerSnapshot) -> Void)?
    var presentProgress: ((PlaybackState, Recording?) -> Void)?
    var progress: ((PlaybackState) -> Void)?

    init(playback: Playback = Playback(), preferences: ListeningPreferences? = nil,
         randomIndex: @escaping (Range<Int>) -> Int = { Int.random(in: $0) }) {
        self.playback = playback
        self.preferences = preferences
        self.randomIndex = randomIndex
        shuffle = preferences?.shuffle ?? false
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
        } catch let warning as SkippedTracks {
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

    private func sequence(for item: Recording, track: Int) throws -> PlaybackSequence {
        let order = item.collectionID == nil ? item.metadata.displayOrder : [track]
        guard let start = order.firstIndex(of: track),
              let sequence = PlaybackSequence(order.map { PlaybackTrack(recording: item, track: $0) }, startingAt: start) else {
            throw PlayerFailure("Invalid track")
        }
        return sequence
    }

    func prepare(_ item: Recording, track: Int? = nil) throws {
        var prepared = try sequence(for: item, track: track ?? item.metadata.defaultTrack)
        if shuffle { prepared.setShuffle(true, randomIndex: randomIndex) }
        try load(prepared, continuingSession: false)
    }

    func setShuffle(_ enabled: Bool) {
        guard shuffle != enabled else { return }
        sequence?.setShuffle(enabled, randomIndex: randomIndex)
        shuffle = enabled
        preferences?.shuffle = enabled
    }

    func setRepeatMode(_ mode: RepeatMode) {
        repeatMode = mode
        preferences?.repeatMode = mode
    }

    func play() throws {
        guard playback.state.duration == 0 else {
            try playback.play()
            return
        }
        // A selected zero-duration track never starts an audio graph.
        defer { if playback.state.transport == .stopped { playback.stop() } }
        if repeatMode != .one, try move(.next, excludingCurrent: true) { return }
        throw PlayerFailure("This track has an authored duration of zero.")
    }

    func play(_ item: Recording, track: Int) throws {
        try play(sequence(for: item, track: track))
    }

    func play(_ selected: PlaybackSequence) throws {
        if playback.state.transport != .stopped, let sequence,
           sequence.section == selected.section, sequence.position == selected.position,
           sequence.sourceGeneration == selected.sourceGeneration,
           sequence.current.identity == selected.current.identity,
           sequence.current.recording.generation == selected.current.recording.generation {
            try play()
            return
        }
        var selected = selected
        if shuffle { selected.setShuffle(true, randomIndex: randomIndex) }
        try load(selected)
        try play()
    }

    private func load(_ selected: PlaybackSequence, continuingSession: Bool = true,
                      requireNonzeroDuration: Bool = false) throws {
        let entry = selected.current
        let data = try entry.recording.readForPlayback()
        try playback.load(data, track: entry.track, continuingSession: continuingSession,
                          packageTiming: entry.recording.packageTiming, requireNonzeroDuration: requireNonzeroDuration)
        sequence = selected
    }

    func remove(_ item: Recording) {
        discardSequence { $0.id == item.id }
    }

    func retireCollection(_ id: String) {
        discardSequence { $0.collectionID == id }
    }

    func migrate(_ package: CollectionCatalog, store: CollectionStore) throws {
        guard var rebound = sequence, rebound.current.recording.collectionID == package.collection.id else { return }
        let old = rebound.current
        let soundtrackID = rebound.section?.soundtrack
        guard rebound.rebind({ entry in
            guard let id = entry.recording.packageTrackID, let track = package.tracks[id],
                  soundtrackID == nil || track.soundtrack.manifest.id == soundtrackID,
                  let recording = store.recording(track.manifest, in: package.collection, inventory: package.inventory,
                                                  album: track.soundtrack.manifest.title,
                                                  attribution: track.soundtrack.manifest.attribution) else { return nil }
            return PlaybackTrack(recording: recording, track: track.manifest.playerIndex)
        }) else {
            clearSequence()
            return
        }
        if let section = rebound.section, let disc = package.soundtracks[section.soundtrack] {
            rebound.confirmOrder(disc.tracks(in: section.section))
        }
        let next = rebound.current
        // Keep the live graph when both the subsong and resolved plan match.
        if old.recording.packageHash == next.recording.packageHash, old.track == next.track,
           playback.matchesPlan(next.recording.packageTiming) {
            sequence = rebound
            return
        }
        let state = playback.state
        do {
            try load(rebound)
            if state.transport != .stopped, playback.state.duration != 0 {
                try playback.play()
                if state.transport == .paused { playback.pause() }
                try playback.seek(to: state.elapsed)
            } else {
                playback.stop()
            }
        } catch {
            clearSequence()
            throw error
        }
    }

    func reconcileCollections(_ generations: [String: UUID]) {
        discardSequence { item in
            guard let id = item.collectionID else { return false }
            return generations[id] != item.generation
        }
    }

    private func discardSequence(where stale: (Recording) -> Bool) {
        if let recording, stale(recording) { clearSequence() }
    }

    private func clearSequence() {
        playback.shutdown()
        sequence = nil
    }

    private func completed() throws {
        if repeatMode == .one {
            if playback.state.duration != 0 { try playback.play() }
        } else {
            try advance()
        }
    }

    func advance() throws { _ = try move(.next) }
    func previous() throws { _ = try move(.previous) }

    @discardableResult
    private func move(_ direction: PlaybackSequence.Direction, excludingCurrent: Bool = false) throws -> Bool {
        guard var candidate = sequence else { return false }
        let wraps = repeatMode == .all && (direction == .next || candidate.count > 1)
        // One pass covers every position at most once, even if all entries
        // are empty, missing, or rejected by the decoder under Repeat All.
        let attempts = candidate.count - (excludingCurrent ? 1 : 0)
        var skipped = 0
        var firstFailure: String?
        var advanced = false
        for _ in 0..<attempts {
            guard candidate.move(direction, wrapping: wraps) else { break }
            let entry = candidate.current
            do {
                try load(candidate, requireNonzeroDuration: true)
            } catch {
                skipped += 1
                firstFailure = firstFailure ?? "\(entry.recording.title) — \(error.localizedDescription)"
                continue
            }
            do {
                try playback.play()
                advanced = true
                break
            } catch let error as PlaybackEmulationFailure {
                // Audio session and engine failures propagate for retry.
                skipped += 1
                firstFailure = firstFailure ?? "\(entry.recording.title) — \(error.localizedDescription)"
            }
        }
        if let firstFailure {
            throw SkippedTracks(errorDescription: "Skipped \(skipped) track(s). \(firstFailure)", advanced: advanced)
        }
        return advanced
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

    let artwork = ArtworkService()
    private let defaults: UserDefaults
    @Published private(set) var remoteArtwork: Bool
    @Published private(set) var zopharGeneration: UUID?
    // Separate from preferences restored from backups. If iOS reclaims
    // this small local grant, the owner must opt in again.
    private let grantURL = URL.cachesDirectory.appendingPathComponent("CirrusZopharGrant")
    var verifiedNES: InstalledCollection? {
        catalog.collections.first { $0.verifiedOwnerMapping && $0.manifest.box_art?.access == "track-open" }
    }
    @Published private(set) var artworkVersion: UInt64?
    @Published private(set) var artworkMessage: String?
    private var artworkRevision: UInt64 = 0
    private var artworkUpdate: Task<Void, Never>?

    func setRemoteArtwork(_ enabled: Bool) {
        defaults.set(enabled, forKey: "artwork.privateUS.v1")
        remoteArtwork = enabled
        refreshArtwork()
    }

    func setZopharArtwork(_ enabled: Bool) {
        guard !busy else { return }
        if enabled {
            guard let generation = verifiedNES?.generation else { return }
            do {
                try Data(generation.uuidString.utf8).write(to: grantURL, options: .atomic)
                defaults.set(generation.uuidString, forKey: "artwork.zophar.grant")
                zopharGeneration = generation
            } catch {
                artworkMessage = "Couldn’t save local authorization."
                return
            }
        } else {
            defaults.removeObject(forKey: "artwork.zophar.grant")
            zopharGeneration = nil
            try? FileManager.default.removeItem(at: grantURL)
        }
        refreshArtwork()
    }

    func showsArtwork(_ collection: InstalledCollection) -> Bool {
        guard let art = collection.manifest.box_art else { return false }
        if art.access == "track-open" {
            return collection.verifiedOwnerMapping && collection.generation == zopharGeneration
        }
        return remoteArtwork
    }

    func consoleURL(_ item: InstalledCollection) -> URL { library.collections.consoleURL(for: item) }

    func refreshArtwork(clear: Bool = false) {
        artworkMessage = clear ? "Clearing artwork cache…" : nil
        artworkVersion = nil
        artworkRevision += 1
        let version = artworkRevision
        let previous = artworkUpdate, packages = catalog.packages
        let owner = zopharGeneration
        var providers = Set<CoverProvider>()
        if remoteArtwork { providers.insert(.libretro) }
        if owner != nil { providers.insert(.zophar) }
        let enabled = providers
        artworkUpdate = Task { [weak self, artwork] in
            await previous?.value
            let success = await artwork.configure(version, packages: packages,
                                                  enabled: enabled, ownerGeneration: owner, clear: clear)
            guard let self, self.artworkRevision == version else { return }
            if clear {
                self.artworkMessage = success ? "Artwork cache cleared." : "Unable to clear the artwork cache. Please try again."
            }
            self.artworkVersion = !enabled.isEmpty && success ? version : nil
            self.artworkUpdate = nil
        }
    }

    private let session: LibraryPlayer
    let media: SystemMedia
    private let library: MusicLibrary
    private var importProgress: Progress?
    private let libraryQueue = DispatchQueue(label: "CirrusRetro.library", qos: .userInitiated)

    init(applicationSupport: URL = FileManager.default.urls(for: .applicationSupportDirectory,
                                                             in: .userDomainMask)[0],
         defaults: UserDefaults = .standard, media: SystemMedia = SystemMedia()) {
        self.defaults = defaults
        remoteArtwork = defaults.bool(forKey: "artwork.privateUS.v1")
        let preferences = ListeningPreferences(defaults: defaults)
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
                if let generation = self.verifiedNES?.generation,
                   self.defaults.string(forKey: "artwork.zophar.grant") == generation.uuidString,
                   let data = try? Data(contentsOf: self.grantURL), data == Data(generation.uuidString.utf8) {
                    self.zopharGeneration = generation
                } else {
                    self.zopharGeneration = nil
                }
                self.busy = false
                self.refreshArtwork()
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
                            if installed.manifest.usesNativeCatalog {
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

    func chooseTrack(_ id: TrackIdentity) {
        guard !busy else { return }
        if case .package(let collection, let track) = id {
            if let selection = catalog.nativePosition(collection: collection, track: track) {
                chooseTrack(at: selection)
            }
        } else if let (item, track) = catalog.resolveTrack(id, collections: library.collections) {
            let session = session
            libraryQueue.async {
                session.playback.queue.async { session.perform { try $0.play(item, track: track) } }
            }
        }
    }

    func chooseTrack(at selection: SoundtrackPosition) {
        guard !busy else { return }
        let catalog = catalog, store = library.collections, session = session
        libraryQueue.async {
            guard let sequence = catalog.playbackSequence(at: selection, collections: store) else { return }
            session.playback.queue.async { session.perform { try $0.play(sequence) } }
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
    func select(_ track: Int) {
        guard let recording = player.recording, recording.collectionID == nil else { return }
        chooseTrack(.imported(recording: recording.id, track: track))
    }
}
