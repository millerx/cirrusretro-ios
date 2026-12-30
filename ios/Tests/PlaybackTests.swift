import AVFAudio
import MediaPlayer
import NowPlaying
import XCTest
@testable import CirrusRetro

final class PlaybackTests: XCTestCase {
    private func fixture(_ name: String = "pulse", ext: String = "nsf") throws -> Data {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: ext))
        return try MusicImport.read(url)
    }

    func testShuffledPositionsCanGoBackAndRestoreAuthoredOrder() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = MusicLibrary(applicationSupport: root)
        let pair = try library.add(fixture(), fileName: "pair.nsf").recording
        let spc = try library.add(fixture(ext: "spc"), fileName: "pulse.spc").recording
        let a = PlaybackTrack(recording: pair, track: 0)
        let b = PlaybackTrack(recording: pair, track: 1)
        let c = PlaybackTrack(recording: spc, track: 0)
        var sequence = try XCTUnwrap(PlaybackSequence([a, b, b, c], startingAt: 2))
        sequence.setShuffle(true, randomIndex: { $0.lowerBound })
        let first = sequence.position
        XCTAssertEqual(first, 2)
        XCTAssertFalse(sequence.canMove(.previous, wrapping: false))
        XCTAssertTrue(sequence.move(.next, wrapping: false))
        let second = sequence.position
        XCTAssertTrue(sequence.move(.previous, wrapping: false))
        XCTAssertEqual(sequence.position, first)
        XCTAssertTrue(sequence.move(.next, wrapping: false))
        XCTAssertEqual(sequence.position, second)
        var played = [first, second]
        while sequence.move(.next, wrapping: false) { played.append(sequence.position) }
        XCTAssertEqual(Set(played), Set(0..<4))
        XCTAssertEqual(Set(played.prefix(3).map { [a, b, b, c][$0].identity }).count, 3)
        XCTAssertEqual(sequence.position, 1)
        XCTAssertTrue(sequence.move(.next, wrapping: true))
        XCTAssertEqual(sequence.position, first)
        sequence.setShuffle(false, randomIndex: { $0.lowerBound })
        XCTAssertTrue(sequence.move(.next, wrapping: false))
        XCTAssertEqual(sequence.position, 3)
        XCTAssertFalse(sequence.move(.next, wrapping: false))
        XCTAssertTrue(sequence.move(.next, wrapping: true))
        XCTAssertEqual(sequence.position, 0)
    }

    func testListeningPreferencesRestoreAndRecoverFromInvalidValues() throws {
        let suite = "CirrusRetroTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = ListeningPreferences(defaults: defaults)
        XCTAssertFalse(preferences.shuffle)
        XCTAssertEqual(preferences.repeatMode, .off)
        let player = LibraryPlayer(preferences: preferences, randomIndex: { $0.lowerBound })
        player.playback.queue.sync {
            player.setShuffle(true)
            player.setRepeatMode(.one)
        }

        let reopened = ListeningPreferences(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        let second = LibraryPlayer(preferences: reopened)
        second.playback.queue.sync {
            XCTAssertTrue(second.snapshot.shuffle)
            XCTAssertEqual(second.snapshot.repeatMode, .one)
            XCTAssertFalse(second.snapshot.canAdvance)
        }
        defaults.set("future-mode", forKey: "listening.repeat")
        XCTAssertEqual(reopened.repeatMode, .off)
        XCTAssertTrue(reopened.shuffle)
    }

    func testTransportImportAndRecovery() throws {
        let player = Playback()
        try player.queue.sync {
            defer { player.shutdown() }
            let saved = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: saved) }
            let data = try fixture()
            try player.load(data, saveTo: saved)
            XCTAssertEqual(try MusicImport.fromFiles(saved), data)
            XCTAssertEqual(player.state.title, "Pulse pair")
            XCTAssertEqual(player.state.artist, "Cirrus Retro test")
            XCTAssertEqual(player.state.copyright, "Synthetic fixture")
            XCTAssertEqual(player.state.count, 2)
            XCTAssertEqual(player.state.track, 1)
            try player.play()
            XCTAssertEqual(player.state.transport, .playing)
            player.pause()
            XCTAssertEqual(player.state.transport, .paused)
            try player.play()
            try player.select(0)
            XCTAssertEqual(player.state.track, 0)
            XCTAssertEqual(player.state.transport, .playing)
            XCTAssertThrowsError(try player.load(Data([0]), saveTo: saved))
            XCTAssertEqual(try MusicImport.read(saved), data)
            XCTAssertEqual(player.state.transport, .playing)
            player.stop()
            XCTAssertEqual(player.state.transport, .stopped)
            try player.load(fixture("warning"))
            XCTAssertThrowsError(try player.play())
            XCTAssertEqual(player.state.transport, .stopped)
            try player.select(0)
            try player.play()
        }
    }

    func testReplaceSavedMusicAcrossFormats() throws {
        let player = Playback()
        let saved = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: saved) }
        try player.queue.sync {
            defer { player.shutdown() }
            for (ext, title) in [("spc", "BRR pulse"), ("vgm", "PSG pulse"), ("nsf", "Pulse pair")] {
                let data = try fixture(ext: ext)
                try player.load(data, saveTo: saved)
                try player.play()
                player.pause()
                XCTAssertThrowsError(try player.load(Data(data.prefix(32)), saveTo: saved))
                XCTAssertEqual(player.state.transport, .paused)
                XCTAssertEqual(try MusicImport.fromFiles(saved), data)
                try player.play()
                player.shutdown()
                try player.load(MusicImport.read(saved))
                XCTAssertEqual(player.state.title, title)
            }
        }
    }

    func testLibraryTrackIndicatorRequiresActivePlayback() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = MusicLibrary(applicationSupport: root)
        let recording = try library.add(fixture(), fileName: "pulse.nsf").recording
        let other = try library.add(fixture(ext: "spc"), fileName: "pulse.spc").recording
        let track = recording.metadata.defaultTrack
        var snapshot = PlayerSnapshot(recording: recording)
        snapshot.playback.track = track

        XCTAssertNotEqual(snapshot.transport(recordingID: recording.id, track: track, generation: nil), .playing)
        snapshot.playback.transport = .playing
        XCTAssertEqual(snapshot.transport(recordingID: recording.id, track: track, generation: nil), .playing)
        XCTAssertNotEqual(snapshot.transport(recordingID: recording.id, track: 0, generation: nil), .playing)
        XCTAssertNotEqual(snapshot.transport(recordingID: other.id, track: track, generation: nil), .playing)
        snapshot.playback.transport = .paused
        XCTAssertNotEqual(snapshot.transport(recordingID: recording.id, track: track, generation: nil), .playing)
        snapshot.playback.transport = .stopped
        XCTAssertNil(snapshot.transport(recordingID: recording.id, track: track, generation: nil))
    }

    func testLibraryMigratesEachLegacyFormatAndSurvivesReopening() throws {
        for ext in ["nsf", "spc", "vgm"] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }
            let legacy = root.appendingPathComponent("current.nsf")
            let data = try fixture(ext: ext)
            try data.write(to: legacy)

            let library = MusicLibrary(applicationSupport: root)
            let entry = try XCTUnwrap(library.migrateLegacy())
            XCTAssertEqual(entry.fileName, "current.\(ext)")
            XCTAssertEqual(entry.metadata.format.rawValue, ext.uppercased())
            XCTAssertTrue(entry.available)
            XCTAssertFalse(FileManager.default.fileExists(atPath: legacy.path))

            let reopened = MusicLibrary(applicationSupport: root)
            XCTAssertNil(try reopened.migrateLegacy())
            XCTAssertEqual(try reopened.contents().recordings.map(\.id), [entry.id])
            XCTAssertEqual(try MusicImport.read(entry.url), data)
            XCTAssertEqual(try reopened.add(data, fileName: "renamed.music").recording.id, entry.id)
            XCTAssertFalse(try reopened.add(data, fileName: "renamed.music").added)
            try reopened.remove(entry)
            XCTAssertTrue(try reopened.contents().recordings.isEmpty)
            XCTAssertNil(try reopened.migrateLegacy())
        }
    }

    func testUpgradeReadsExisting032CatalogAndRepairsChangedAudioInPlace() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        // Frozen 0.3.2 on-disk layout, independent of the current catalog writer.
        let id = "1a1416707d79a7623cbd1c00d982f0fd10ace36fbbd864e960f8eb45f64f5913"
        let folder = root.appendingPathComponent("MusicLibrary").appendingPathComponent(id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let metadata = Data(#"{"fileName":"original.nsf","metadata":{"format":"NSF","title":"Pulse pair","artist":"Cirrus Retro test","copyright":"Synthetic fixture","trackCount":2,"defaultTrack":1}}"#.utf8)
        let catalogURL = folder.appendingPathComponent("metadata.json")
        try metadata.write(to: catalogURL)
        let original = try fixture()
        try original.write(to: folder.appendingPathComponent("music"))
        let library = MusicLibrary(applicationSupport: root)
        let item = try XCTUnwrap(library.contents().recordings.first)
        XCTAssertEqual(item.id, id)
        XCTAssertEqual(item.metadata.defaultTrack, 1)
        XCTAssertEqual(try item.readForPlayback(), original)
        XCTAssertFalse(try library.add(original, fileName: "copy.nsf").added)
        XCTAssertEqual(try Data(contentsOf: catalogURL), metadata)

        // A different, playable recording must not be opened under this identity.
        try fixture(ext: "spc").write(to: item.url)
        let player = LibraryPlayer()
        try player.playback.queue.sync {
            defer { player.playback.shutdown() }
            XCTAssertThrowsError(try player.prepare(item))
            XCTAssertNil(player.recording)
            let repaired = try library.add(original, fileName: "backup.nsf").recording
            XCTAssertEqual(repaired.fileName, "original.nsf")
            try player.prepare(repaired)
            XCTAssertEqual(player.recording?.id, id)
        }
        XCTAssertEqual(try library.contents().recordings.count, 1)
    }

    func testLibraryKeepsValidImportsWhenOthersFailAndRepairsMissingMedia() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let library = MusicLibrary(applicationSupport: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let spc = try fixture(ext: "spc")
        let malformed = Data(spc.prefix(32))
        let legacy = root.appendingPathComponent("current.nsf")
        _ = try library.contents()
        try malformed.write(to: legacy)
        XCTAssertThrowsError(try library.migrateLegacy())
        XCTAssertEqual(try MusicImport.read(legacy), malformed)

        let first = try library.add(fixture(), fileName: "two-tracks.nsf")
        XCTAssertThrowsError(try library.add(malformed, fileName: "invalid.spc"))
        let second = try library.add(spc, fileName: "recording.bin").recording
        _ = try library.add(fixture(ext: "vgm"), fileName: "pulse.vgm")
        XCTAssertTrue(first.added)
        XCTAssertEqual(first.recording.metadata.trackCount, 2)
        XCTAssertEqual(first.recording.metadata.defaultTrack, 1)
        let catalog = LibraryCatalog(recordings: [first.recording, second])
        XCTAssertEqual(catalog.search("CIRRUS").map(\.id), [
            .route(.recording(first.recording.id)), .route(.recording(second.id))
        ])
        XCTAssertEqual(catalog.search("two-tracks").map(\.id), [.route(.recording(first.recording.id))])
        XCTAssertEqual(catalog.search("spc").map(\.id), [.route(.recording(second.id))])
        XCTAssertEqual(try library.contents().recordings.map(\.title), ["BRR pulse", "PSG pulse", "Pulse pair"])

        try FileManager.default.removeItem(at: second.url)
        let missing = try XCTUnwrap(library.contents().recordings.first { $0.id == second.id })
        XCTAssertFalse(missing.available)
        let repaired = try library.add(spc, fileName: "recovered.spc")
        XCTAssertTrue(repaired.added)
        XCTAssertTrue(repaired.recording.available)
        XCTAssertEqual(repaired.recording.id, second.id)
        try FileManager.default.removeItem(at: second.url)
        try library.remove(second)
        XCTAssertEqual(try library.contents().recordings.count, 2)
    }

    func testSequenceSkipsMissingAndUnplayableTracksAndRetiresWithItsRecording() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let library = MusicLibrary(applicationSupport: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let missing = try library.add(fixture(ext: "spc"), fileName: "missing.spc").recording
        let finite = try library.add(fixture(ext: "vgm"), fileName: "finite.vgm").recording
        let unplayable = try library.add(fixture("warning"), fileName: "warning.nsf").recording
        let next = try library.add(fixture(), fileName: "next.nsf").recording
        try FileManager.default.removeItem(at: missing.url)

        let session = LibraryPlayer()
        let advanced = expectation(description: "finite track advanced to next playable item")
        defer { session.playback.queue.sync { session.playback.shutdown() } }
        try session.playback.queue.sync {
            session.publish = { snapshot in
                guard snapshot.recording?.id == next.id else { return }
                XCTAssertEqual(snapshot.playback.track, 0)
                XCTAssertEqual(snapshot.playback.transport, .playing)
                XCTAssertTrue(snapshot.message?.contains("Skipped 2") == true)
                XCTAssertTrue(snapshot.canAdvance)
                advanced.fulfill()
            }
            try session.play(sequence([(finite, 0), (missing, 0), (unplayable, 1), (next, 0), (next, 1)]))
        }
        wait(for: [advanced], timeout: 6)
        session.playback.queue.sync {
            session.playback.stop()
            XCTAssertTrue(session.snapshot.canAdvance)
            session.remove(next)
            XCTAssertFalse(session.snapshot.canAdvance)
            XCTAssertNil(session.recording)
            XCTAssertEqual(session.playback.state.transport, .stopped)
        }
    }

    func testOpeningThePlayingLibraryTrackKeepsItsAudioAndNewSelectionReplacesItsSequence() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = MusicLibrary(applicationSupport: root)
        let pair = try library.add(fixture(), fileName: "pair.nsf").recording
        let pulse = try library.add(fixture(ext: "spc"), fileName: "pulse.spc").recording
        let player = LibraryPlayer()
        try player.playback.queue.sync {
            defer { player.playback.shutdown() }
            try player.play(pair, track: 1)
            let playbackID = player.playback.state.playbackID
            let remaining = player.playback.remaining

            // The active emulator already owns the music. Opening Playback
            // from Library must work even if reopening its media would fail.
            let moved = root.appendingPathComponent("held.nsf")
            try FileManager.default.moveItem(at: pair.url, to: moved)
            try player.play(pair, track: 1)
            XCTAssertEqual(player.snapshot.transport(recordingID: pair.id, track: 1, generation: nil), .playing)
            XCTAssertEqual(player.playback.remaining, remaining)
            XCTAssertTrue(player.snapshot.canGoBack)
            XCTAssertFalse(player.snapshot.canAdvance)
            XCTAssertEqual(player.playback.state.playbackID, playbackID)

            try FileManager.default.moveItem(at: moved, to: pair.url)
            try player.play(pair, track: 0)
            XCTAssertEqual(player.snapshot.transport(recordingID: pair.id, track: 0, generation: nil), .playing)
            try player.play(pulse, track: 0)
            XCTAssertEqual(player.snapshot.transport(recordingID: pulse.id, track: 0, generation: nil), .playing)
            XCTAssertFalse(player.snapshot.canGoBack)
            XCTAssertFalse(player.snapshot.canAdvance)
        }
    }

    func testPlaybackReportRetainsTheLast128EventsInOrder() {
        let trace = PlaybackDiagnostics()
        for number in 0..<140 { trace.record("event \(number)") }
        let lines = trace.report.components(separatedBy: "\n")
        XCTAssertEqual(lines.count, 129)
        XCTAssertTrue(lines[1].hasSuffix("event 12"))
        XCTAssertTrue(lines.last?.hasSuffix("event 139") == true)
    }

    @MainActor
    func testStopAndReplayOrderOutstandingPrimaryRequests() async {
        let requests = MediaPrimaryRequests()
        let began = expectation(description: "initial primary request began")
        let replayed = expectation(description: "latest replay requested primacy")
        var release: CheckedContinuation<Void, Never>?
        var events: [String] = []
        requests.submit { _ in
            events.append("initial")
            await withCheckedContinuation { continuation in
                release = continuation
                began.fulfill()
            }
            XCTAssertTrue(Task.isCancelled)
            events.append("retired")
        }
        await fulfillment(of: [began], timeout: 3)
        requests.cancel()
        requests.submit { _ in events.append("superseded replay") }
        requests.cancel()
        requests.submit { _ in
            events.append("latest replay")
            replayed.fulfill()
        }
        XCTAssertEqual(events, ["initial"])
        release?.resume()
        await fulfillment(of: [replayed], timeout: 3)
        XCTAssertEqual(events, ["initial", "retired", "latest replay"])
    }

    @MainActor
    func testForegroundRecoveryKeepsLatestPlaybackStartWhilePromotionIsOutstanding() async {
        let requests = MediaPrimaryRequests()
        let began = expectation(description: "first request is in flight")
        let retried = expectation(description: "latest request ran")
        var release: CheckedContinuation<Void, Never>?
        requests.submit { _ in
            await withCheckedContinuation { continuation in
                release = continuation
                began.fulfill()
            }
            XCTAssertFalse(Task.isCancelled)
        }
        await fulfillment(of: [began], timeout: 3)
        requests.submit(playbackStarted: true) { _ in XCTFail("superseded request ran") }
        requests.submit { playbackStarted in
            XCTAssertTrue(playbackStarted, "foreground activation must preserve an outstanding playback start")
            retried.fulfill()
        }
        release?.resume()
        await fulfillment(of: [retried], timeout: 3)
    }

    @available(iOS 27.0, *)
    @MainActor
    private final class TestNowPlayingSession: NowPlayingSession {
        let model: NativeNowPlaying.Model
        var allowsSystemPromotion: Bool
        let canBecomeApplicationPrimary = true
        private(set) var isApplicationPrimary = false
        private(set) var isSystemPrimary = false
        private(set) var systemRequests = 0

        init(model: NativeNowPlaying.Model, allowsSystemPromotion: Bool) {
            self.model = model
            self.allowsSystemPromotion = allowsSystemPromotion
        }

        func requestToBecomeApplicationPrimary() async throws {
            isApplicationPrimary = true
        }

        func requestToBecomeSystemPrimary() async throws {
            systemRequests += 1
            guard allowsSystemPromotion else { throw MediaSessionError.internalFailure }
            isApplicationPrimary = true
            isSystemPrimary = true
        }
    }

    @MainActor
    func testIndividualImportRequestsNowPlayingOnFirstPlayAndReplay() async throws {
        guard #available(iOS 27.0, *) else { throw XCTSkip("Explicit system primacy requires iOS 27") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = MusicLibrary(applicationSupport: root)
        let pair = try library.add(fixture(), fileName: "Pulse pair.nsf").recording
        var sessions: [TestNowPlayingSession] = []
        let media = SystemMedia { player, diagnostics in
            NativeNowPlaying(player: player, diagnostics: diagnostics) { model in
                let session = TestNowPlayingSession(model: model, allowsSystemPromotion: !sessions.isEmpty)
                sessions.append(session)
                return session
            }
        }
        let model = PlayerModel(applicationSupport: root, media: media)
        defer { model.stop() }
        func waitFor(_ description: String, _ condition: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(8)
            while !condition() && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(25))
            }
            XCTAssertTrue(condition(), description)
        }
        try await waitFor("Individual Imports loaded") { !model.busy && !model.recordings.isEmpty }
        let track = TrackIdentity.imported(recording: pair.id, track: 0)
        let native = try XCTUnwrap(media.presentation as? NativeNowPlaying)
        for attempt in 0..<2 {
            model.chooseTrack(track)
            if attempt == 0 {
                try await waitFor("The framework rejection was recorded") {
                    media.diagnostics.report.contains("system primary request failed") &&
                    model.player.transport(recordingID: pair.id, track: 0, generation: nil) == .playing
                }
                XCTAssertFalse(native.isSystemPrimary)
                try XCTUnwrap(sessions.first).allowsSystemPromotion = true
                native.requestPrimary()
            }
            try await waitFor("The requested session owns playback") {
                native.isSystemPrimary &&
                model.player.transport(recordingID: pair.id, track: 0, generation: nil) == .playing
            }
            XCTAssertEqual(sessions.count, attempt + 1)
            let session = try XCTUnwrap(sessions.last)
            XCTAssertNotNil(session.model.content)
            XCTAssertNotNil(session.model.playbackSnapshot)
            XCTAssertFalse(session.model.commands.isEmpty)
            XCTAssertEqual(model.player.mediaTitle, "Pulse pair · Track 1")
            let id = model.player.playback.playbackID
            try await native.run(.pause, id: id)
            try await waitFor("Pause reaches the library") {
                model.player.transport(recordingID: pair.id, track: 0, generation: nil) == .paused
            }
            let beforeResume = session.systemRequests
            try await native.run(.play, id: id)
            try await waitFor("Resume requests promotion on the same session") {
                model.player.playback.transport == .playing && native.isSystemPrimary && session.systemRequests > beforeResume
            }
            model.stop()
            try await waitFor("Stop clears both system ownership and the library indicator") {
                model.player.playback.transport == .stopped &&
                model.player.transport(recordingID: pair.id, track: 0, generation: nil) == nil &&
                !native.isSystemPrimary
            }
            XCTAssertNil(session.model.content)
            XCTAssertNil(session.model.playbackSnapshot)
            XCTAssertTrue(session.model.commands.isEmpty)
        }

        let report = model.media.playbackReport()
        for event in ["audio activated", "engine started", "published playback", "primary request submitted",
                      "retiring session", "audio deactivated", "report copied transport=Stopped"] {
            XCTAssertTrue(report.localizedCaseInsensitiveContains(event), event)
        }
        XCTAssertFalse(report.contains("Pulse pair"))

        model.chooseTrack(track)
        try await waitFor("Third playback acquired") { native.isSystemPrimary }
        XCTAssertEqual(sessions.count, 3)
        let session = try XCTUnwrap(sessions.last)
        let beforeAdvance = session.systemRequests
        let id = model.player.playback.playbackID
        try await native.seek(to: 185, id: id)
        try await waitFor("Track advanced on the same system session") {
            model.player.mediaTitle == "Pulse pair · Track 2" && native.isSystemPrimary && session.systemRequests > beforeAdvance
        }
        XCTAssertEqual(sessions.count, 3)
        do {
            try await native.seek(to: 185, id: id)
            XCTFail("An old Lock Screen scrub reached the replacement track")
        } catch {
            XCTAssertEqual(model.player.mediaTitle, "Pulse pair · Track 2")
        }
    }

    @MainActor
    func testNowPlayingTransportIsRegisteredBeforePlayback() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = MusicLibrary(applicationSupport: root)
        let item = try library.add(fixture(), fileName: "pair.nsf").recording
        let player = LibraryPlayer()
        let media = SystemMedia()
        media.connectLegacyCommands(to: player)
        defer { player.playback.queue.sync { player.playback.shutdown() } }
        let commands = MPRemoteCommandCenter.shared()
        let info = MPNowPlayingInfoCenter.default()
        media.update(player.snapshot)
        XCTAssertTrue(commands.playCommand.isEnabled)
        XCTAssertTrue(commands.pauseCommand.isEnabled)
        XCTAssertTrue(commands.togglePlayPauseCommand.isEnabled)
        XCTAssertFalse(commands.nextTrackCommand.isEnabled)
        XCTAssertNil(info.nowPlayingInfo?[MPMediaItemPropertyTitle])

        let playing = try player.playback.queue.sync {
            try player.play(item, track: 0)
            return player.snapshot
        }
        media.update(playing)
        XCTAssertEqual(info.nowPlayingInfo?[MPMediaItemPropertyTitle] as? String, "Pulse pair · Track 1")
        XCTAssertEqual(info.nowPlayingInfo?[MPNowPlayingInfoPropertyPlaybackRate] as? Double, 1)
        XCTAssertTrue(commands.nextTrackCommand.isEnabled)
        let paused = player.playback.queue.sync {
            player.playback.pause()
            return player.snapshot
        }
        media.update(paused)
        XCTAssertEqual(info.nowPlayingInfo?[MPNowPlayingInfoPropertyPlaybackRate] as? Double, 0)
        XCTAssertTrue(commands.playCommand.isEnabled)
    }

    func testSystemControlsFollowCurrentSectionMetadataAndLibraryIndicator() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = MusicLibrary(applicationSupport: root)
        let nsf = try library.add(fixture(), fileName: "pair.nsf").recording
        let vgm = try library.add(fixture(ext: "vgm"), fileName: "finite.vgm").recording
        let player = LibraryPlayer()
        try player.playback.queue.sync {
            defer { player.playback.shutdown() }
            try player.prepare(nsf, track: 0)
            XCTAssertNil(SystemMedia.info(for: player.snapshot))
            try player.playback.play()
            XCTAssertFalse(SystemMedia.Command.previous.enabled(in: player.snapshot))
            XCTAssertEqual(SystemMedia.Command.next.run(on: player), .success)
            XCTAssertEqual(player.snapshot.transport(recordingID: nsf.id, track: 1, generation: nil), .playing)
            XCTAssertFalse(SystemMedia.Command.next.enabled(in: player.snapshot))
            var info = try XCTUnwrap(SystemMedia.info(for: player.snapshot))
            XCTAssertEqual(info[MPMediaItemPropertyTitle] as? String, "Pulse pair · Track 2")
            XCTAssertEqual(info[MPMediaItemPropertyArtist] as? String, nsf.metadata.artist)
            XCTAssertEqual(info[MPMediaItemPropertyPlaybackDuration] as? Double, 185)

            XCTAssertEqual(SystemMedia.Command.pause.run(on: player), .success)
            XCTAssertNotEqual(player.snapshot.transport(recordingID: nsf.id, track: 1, generation: nil), .playing)
            info = try XCTUnwrap(SystemMedia.info(for: player.snapshot))
            XCTAssertEqual(info[MPNowPlayingInfoPropertyPlaybackRate] as? Double, 0)
            XCTAssertEqual(SystemMedia.Command.play.run(on: player), .success)
            XCTAssertEqual(SystemMedia.Command.next.run(on: player), .noActionableNowPlayingItem)
            XCTAssertEqual(SystemMedia.Command.previous.run(on: player), .success)
            XCTAssertEqual(player.snapshot.transport(recordingID: nsf.id, track: 0, generation: nil), .playing)
            try player.play(vgm, track: 0)
            XCTAssertFalse(SystemMedia.Command.previous.enabled(in: player.snapshot))
            XCTAssertFalse(SystemMedia.Command.next.enabled(in: player.snapshot))
            player.playback.stop()
            XCTAssertNil(SystemMedia.info(for: player.snapshot))
            XCTAssertFalse(SystemMedia.Command.toggle.enabled(in: player.snapshot))
        }
    }

    func testInterruptionIntentAndRouteLossPreservePausedPosition() throws {
        let player = Playback()
        try player.queue.sync {
            defer { player.shutdown() }
            try player.load(fixture())
            try player.play()
            let remaining = player.remaining
            player.interruptionBegan()
            XCTAssertEqual(player.state.transport, .paused)
            XCTAssertTrue(player.resumeAfterInterruption)
            try player.interruptionEnded(shouldResume: true)
            XCTAssertEqual(player.state.transport, .playing)
            XCTAssertEqual(player.remaining, remaining)

            player.interruptionBegan()
            try player.interruptionEnded(shouldResume: false)
            XCTAssertEqual(player.state.transport, .paused)
            try player.play()
            player.interruptionBegan()
            player.pause()
            try player.interruptionEnded(shouldResume: true)
            XCTAssertEqual(player.state.transport, .paused)

            try player.play()
            player.interruptionBegan()
            try player.routeChanged(.oldDeviceUnavailable)
            try player.interruptionEnded(shouldResume: true)
            try player.routeChanged(.newDeviceAvailable)
            XCTAssertEqual(player.state.transport, .paused)
            XCTAssertEqual(player.remaining, remaining)
            try player.play()
            try player.routeChanged(.newDeviceAvailable)
            XCTAssertEqual(player.state.transport, .playing)
            try player.routeChanged(.oldDeviceUnavailable)
            XCTAssertEqual(player.state.transport, .paused)
            player.stop()
            try player.interruptionEnded(shouldResume: true)
            XCTAssertEqual(player.state.transport, .stopped)
        }
    }

    func testSystemMediaReacquiredAfterStopThroughBackgroundAdvance() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = MusicLibrary(applicationSupport: root)
        let pair = try library.add(fixture(), fileName: "pair.nsf").recording
        let short = try library.add(fixture(ext: "vgm"), fileName: "short.vgm").recording
        let player = LibraryPlayer()
        let media = SystemMedia()
        media.connectLegacyCommands(to: player)
        defer { player.playback.queue.sync { player.playback.shutdown() } }
        let advanced = expectation(description: "automatic background transition published")
        let info = MPNowPlayingInfoCenter.default()
        let commands = MPRemoteCommandCenter.shared()
        player.playback.queue.sync {
            var retiredID = player.playback.state.playbackID
            for _ in 0..<3 {
                XCTAssertTrue(player.perform { try $0.play(pair, track: 1) })
                XCTAssertEqual(info.nowPlayingInfo?[MPMediaItemPropertyTitle] as? String, "Pulse pair · Track 2")
                XCTAssertTrue(commands.playCommand.isEnabled)
                XCTAssertTrue(commands.changePlaybackPositionCommand.isEnabled)
                XCTAssertEqual(SystemMedia.changePosition(185, playbackID: retiredID, on: player), .noActionableNowPlayingItem)
                retiredID = player.playback.state.playbackID
                XCTAssertTrue(player.perform { $0.playback.stop() })
                XCTAssertNil(info.nowPlayingInfo)
                XCTAssertFalse(commands.changePlaybackPositionCommand.isEnabled)
            }
            XCTAssertTrue(player.perform { try $0.play() })
            for action in [SystemMedia.Command.pause, .play] {
                XCTAssertEqual(action.run(on: player), .success)
                XCTAssertEqual(info.nowPlayingInfo?[MPNowPlayingInfoPropertyPlaybackRate] as? Double,
                               action == .pause ? 0 : 1)
            }
            XCTAssertTrue(player.perform { $0.playback.interruptionBegan() })
            XCTAssertEqual(info.nowPlayingInfo?[MPNowPlayingInfoPropertyPlaybackRate] as? Double, 0)
            XCTAssertTrue(player.perform { try $0.playback.interruptionEnded(shouldResume: true) })
            XCTAssertEqual(info.nowPlayingInfo?[MPNowPlayingInfoPropertyPlaybackRate] as? Double, 1)
            let replacedID = player.playback.state.playbackID
            XCTAssertTrue(player.perform { try $0.play(sequence([(short, 0), (pair, 0)])) })
            XCTAssertEqual(SystemMedia.changePosition(185, playbackID: replacedID, on: player), .noActionableNowPlayingItem)
            let shortID = player.playback.state.playbackID
            player.publish = { snapshot in
                guard snapshot.recording?.id == pair.id else { return }
                XCTAssertEqual(info.nowPlayingInfo?[MPMediaItemPropertyTitle] as? String, "Pulse pair · Track 1")
                XCTAssertTrue(commands.changePlaybackPositionCommand.isEnabled)
                XCTAssertEqual(SystemMedia.changePosition(1, playbackID: shortID, on: player), .noActionableNowPlayingItem)
                player.publish = nil
                advanced.fulfill()
            }
        }
        // No foreground UI update drives either the end of track or this publication.
        XCTAssertTrue((Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String])?.contains("audio") == true)
        wait(for: [advanced], timeout: 6)
        withExtendedLifetime(media) {}
    }

    func testPausedSeekToLongEndpointCompletesInOneWorkerTurnAndCanRewind() throws {
        let playback = Playback()
        defer { playback.queue.sync { playback.shutdown() } }
        let rewind = expectation(description: "rewind from skipped endpoint")
        try playback.queue.sync {
            try playback.load(fixture(ext: "spc"))
            try playback.play()
            playback.pause()
            try playback.seek(to: 185)
            playback.queue.async {
                // The first seek continuation has run. No replay of 185 seconds is needed.
                XCTAssertFalse(playback.state.seeking)
                XCTAssertEqual(playback.remaining, 0)
                XCTAssertEqual(playback.state.elapsed, 185)
                XCTAssertEqual(playback.state.transport, .paused)
                playback.progress = { state in
                    XCTAssertEqual(state.elapsed, 0.5)
                    XCTAssertEqual(state.transport, .paused)
                    rewind.fulfill()
                }
                do { try playback.seek(to: 0.5) } catch { XCTFail(error.localizedDescription) }
            }
        }
        wait(for: [rewind], timeout: 5)
    }

    func testSupersedeAnInFlightSPCSeekAndRenderTheExpectedFade() throws {
        let data = try fixture(ext: "spc")
        let target = 182 * Int(CR_MUSIC_RATE)
        let plan = cr_playback_plan(total_frames: UInt32(185 * CR_MUSIC_RATE), fade_frames: UInt32(5 * CR_MUSIC_RATE))
        var reference: OpaquePointer?
        defer { cr_music_close(reference) }
        XCTAssertNil(data.withUnsafeBytes {
            cr_music_open($0.bindMemory(to: UInt8.self).baseAddress, $0.count, &reference)
        })
        XCTAssertNil(cr_music_select(reference, 0))
        var samples = [Int16](repeating: 0, count: 8192)
        var position = 0
        while position < target {
            let n = min(4096, target - position)
            XCTAssertNil(cr_music_render(reference, &samples, n))
            position += n
        }
        XCTAssertNil(cr_music_render(reference, &samples, 512))
        cr_apply_playback_fade(plan, UInt32(target), &samples, 512)
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512))
        var outputs = [CRAudioOutput]()
        let playback = Playback {
            let audio = CRAudioOutput()
            do { try audio.engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 512) }
            catch { XCTFail(error.localizedDescription) }
            outputs.append(audio)
            return audio
        }
        defer { playback.queue.sync { playback.shutdown() } }
        let landed = expectation(description: "latest SPC destination")
        try playback.queue.sync {
            try playback.load(data)
            try playback.play()
            try playback.seek(to: 184.5)
            playback.queue.async {
                XCTAssertTrue(playback.state.seeking)
                playback.progress = { state in
                    XCTAssertEqual(state.elapsed, 182)
                    landed.fulfill()
                }
                do { try playback.seek(to: 182) } catch { XCTFail(error.localizedDescription) }
            }
        }
        wait(for: [landed], timeout: 10)
        try playback.queue.sync {
            XCTAssertEqual(outputs.count, 2)
            let audio = try XCTUnwrap(outputs.last)
            XCTAssertEqual(try audio.engine.renderOffline(512, to: buffer), .success)
            let planes = try XCTUnwrap(buffer.floatChannelData)
            for channel in 0..<2 {
                let error = (0..<512).map { abs(planes[channel][$0] - Float(samples[2 * $0 + channel]) / 32768) }
                XCTAssertLessThanOrEqual(error.max() ?? 1, 1 / 32768)
            }
        }
    }

    func testNativeSubsongIdentitySurvivesPlaylistOrderAndReload() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = MusicLibrary(applicationSupport: root)
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "native", withExtension: "nsfe",
                                                           subdirectory: "Timing"))
        let saved = try library.add(Data(contentsOf: url), fileName: "pair.nsfe").recording
        let item = try XCTUnwrap(library.contents().recordings.first)
        XCTAssertEqual(item.metadata.displayOrder, [1, 0])
        XCTAssertEqual(item.mediaTitle(track: 0), "Low")
        XCTAssertEqual(item.mediaTitle(track: 1), "High")
        XCTAssertEqual(TrackIdentity(recording: item, track: 0), .imported(recording: saved.id, track: 0))
    }

    func testPlayingAndPausedSeekForEveryProfile() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = MusicLibrary(applicationSupport: root)
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512))
        for name in ["unknown.nsf", "brr.spc", "finite.vgm", "loop-cue.vgm", "fm-cue.vgm",
                     "dac-loop.vgm", "stereo.vgm", "mixed.vgm", "native.nsfe", "mmc5.nsfe",
                     "sunsoft.nsfe", "legacy.nsf"] {
            let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: nil,
                                                               subdirectory: "Timing"))
            let item = try library.add(Data(contentsOf: url), fileName: name).recording
            var output = CRAudioOutput()
            var graphs = 0
            let playback = Playback {
                output = CRAudioOutput()
                do { try output.engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 512) }
                catch { XCTFail(error.localizedDescription) }
                graphs += 1
                return output
            }
            let player = LibraryPlayer(playback: playback)
            defer { playback.queue.sync { playback.shutdown() } }
            let track = (item.metadata.defaultTrack + 1) % item.metadata.trackCount
            let duration = try playback.queue.sync {
                try player.play(sequence([(item, track), (item, 0)]))
                player.setShuffle(true)
                return try XCTUnwrap(playback.state.duration)
            }
            for (iteration, time) in [duration / 2, 0, duration - 0.025, duration].enumerated() {
                let ready = expectation(description: "\(name) positioned at \(time)")
                try playback.queue.sync {
                    if iteration.isMultiple(of: 2) { try player.play() } else { playback.pause() }
                    let transport = playback.state.transport
                    let position = player.snapshot.soundtrackPosition
                    let before = graphs
                    player.progress = { state in
                        guard !state.seeking else { return }
                        XCTAssertEqual(state.track, track)
                        XCTAssertEqual(state.transport, transport)
                        XCTAssertEqual(state.duration, duration)
                        XCTAssertEqual(state.elapsed, time, accuracy: 1 / 44100.0)
                        XCTAssertEqual(graphs, before + 1)
                        XCTAssertEqual(player.snapshot.soundtrackPosition, position)
                        XCTAssertTrue(player.snapshot.canAdvance)
                        XCTAssertTrue(player.snapshot.shuffle)
                        let info = SystemMedia.info(for: player.snapshot)
                        XCTAssertEqual(info?[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double, state.elapsed)
                        XCTAssertEqual(info?[MPNowPlayingInfoPropertyPlaybackRate] as? Double, transport == .playing ? 1 : 0)
                        player.progress = nil
                        ready.fulfill()
                    }
                    for offset in 0..<40 {
                        try playback.seek(to: offset.isMultiple(of: 2) ? duration : 0)
                    }
                    XCTAssertEqual(SystemMedia.changePosition(time, playbackID: playback.state.playbackID, on: player), .success)
                    XCTAssertEqual(SystemMedia.info(for: player.snapshot)?[MPNowPlayingInfoPropertyPlaybackRate] as? Double, 0)
                }
                wait(for: [ready], timeout: 10)
                if iteration.isMultiple(of: 2) {
                    try playback.queue.sync {
                        XCTAssertEqual(try output.engine.renderOffline(512, to: buffer), .success)
                        XCTAssertGreaterThan(playback.state.elapsed, time)
                    }
                }
            }
            // A paused seek to the endpoint advances exactly once upon resume.
            try playback.queue.sync {
                try player.play()
                playback.tick()
                playback.tick()
                XCTAssertFalse(player.snapshot.canAdvance)
                XCTAssertEqual(playback.state.track, 0)
                XCTAssertEqual(playback.state.elapsed, 0)
                // A queued seek continuation cannot resurrect a stopped graph.
                try playback.seek(to: duration)
                playback.stop()
                try player.play()
                XCTAssertEqual(playback.state.elapsed, 0)
                XCTAssertFalse(playback.state.seeking)
            }
        }
    }

    func testFiniteVGMDrainsAndStops() throws {
        let player = Playback()
        let stopped = expectation(description: "finite VGM reached end")
        defer { player.queue.sync { player.shutdown() } }
        try player.queue.sync {
            player.notify = { state in
                XCTAssertNil(state.error)
                XCTAssertEqual(state.transport, .stopped)
                stopped.fulfill()
            }
            try player.load(fixture(ext: "vgm"))
            try player.play()
        }
        wait(for: [stopped], timeout: 6)
        player.queue.sync { XCTAssertEqual(player.remaining, 0) }
    }

    func testLiveProducerRefillsBeyondRingCapacity() throws {
        let player = Playback()
        defer { player.queue.sync { player.shutdown() } }
        try player.queue.sync {
            try player.load(fixture())
            try player.play()
        }
        let refilled = expectation(description: "producer refilled a consumed ring")
        let probe = DispatchSource.makeTimerSource(queue: player.queue)
        probe.schedule(deadline: .now(), repeating: .milliseconds(20))
        probe.setEventHandler {
            if 185 * Int(CR_MUSIC_RATE) - player.remaining > Int(CR_QUEUE_FRAMES) {
                probe.cancel()
                refilled.fulfill()
            }
        }
        probe.resume()
        defer { probe.cancel() }
        wait(for: [refilled], timeout: 5)
        try player.queue.sync {
            player.pause()
            let paused = player.remaining
            try player.play()
            XCTAssertEqual(player.remaining, paused)
            try player.select(0)
            XCTAssertEqual(player.remaining, Int(185 * CR_MUSIC_RATE - CR_QUEUE_FRAMES))
            player.stop()
            XCTAssertEqual(player.state.transport, .stopped)
        }
    }

    func testLargeAudioPullsBetweenProducerWakes() throws {
        let frames: AVAudioFrameCount = 4096
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2))
        for ext in ["nsf", "spc"] {
            let output = CRAudioOutput()
            let player = Playback { output }
            try player.queue.sync { () throws -> Void in
                defer { player.shutdown() }
                try output.engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: frames)
                let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
                try player.load(fixture(ext: ext))
                try player.play()
                // Holding the serial queue makes the producer cadence deterministic.
                // Alternate single and double pulls before allowing its next wake.
                for wake in 0..<8 {
                    for _ in 0..<(1 + wake % 2) {
                        let before = Int(output.freeFrames)
                        XCTAssertEqual(try output.engine.renderOffline(frames, to: buffer), .success)
                        XCTAssertEqual(buffer.frameLength, frames)
                        XCTAssertEqual(Int(output.freeFrames) - before, Int(frames), "Every frame must come from the ring")
                    }
                    let consumed = Int(output.freeFrames)
                    let previous = player.remaining
                    player.tick()
                    XCTAssertEqual(previous - player.remaining, consumed)
                    XCTAssertEqual(output.freeFrames, 0)
                }
            }
        }
    }

    func testOfflinePolicyDrainReplacementAndSectionProgress() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = MusicLibrary(applicationSupport: root)
        let finite = try library.add(fixture(ext: "vgm"), fileName: "finite.vgm").recording
        let fallback = try library.add(fixture(), fileName: "unknown.nsf").recording
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "loop-cue", withExtension: "vgm",
                                                           subdirectory: "Timing"))
        let loop = try library.add(Data(contentsOf: url), fileName: "loop.vgm").recording
        let rate = Int(CR_MUSIC_RATE)
        let chunk = 4096
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 2))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: UInt32(chunk)))
        let outputs = (0..<4).map { _ in CRAudioOutput() }
        for output in outputs {
            try output.engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: UInt32(chunk))
        }
        var index = 0
        let playback = Playback {
            defer { index += 1 }
            return outputs[index]
        }
        let session = LibraryPlayer(playback: playback)
        try playback.queue.sync {
            defer { playback.shutdown() }
            // Consume exact source frames, refilling between slices. Leave the final
            // worker poll to the caller to exercise commands racing a drained ring.
            func consume(_ output: CRAudioOutput, _ count: Int) throws {
                var left = count
                while left > 0 {
                    playback.tick()
                    let frames = min(left, chunk)
                    XCTAssertEqual(try output.engine.renderOffline(UInt32(frames), to: buffer), .success)
                    left -= frames
                }
            }
            try session.play(finite, track: 0)
            try consume(outputs[0], rate)
            XCTAssertEqual(playback.state.elapsed, 1)
            try session.play(sequence([(loop, 0), (fallback, 1), (finite, 0)]))
            playback.tick()
            XCTAssertTrue(session.snapshot.canAdvance)
            XCTAssertEqual(playback.state.duration, 8)
            XCTAssertEqual(playback.state.elapsed, 0)
            try consume(outputs[1], 4 * rate + 13)
            let elapsed = playback.state.elapsed
            XCTAssertEqual(elapsed, Double(4 * rate + 13) / Double(rate))
            playback.interruptionBegan()
            playback.tick()
            XCTAssertEqual(playback.state.elapsed, elapsed)
            try playback.interruptionEnded(shouldResume: true)
            try playback.routeChanged(.oldDeviceUnavailable)
            XCTAssertEqual(playback.state.transport, .paused)
            XCTAssertEqual(playback.state.elapsed, elapsed)
            try playback.play()
            try consume(outputs[1], 4 * rate - 13)
            XCTAssertEqual(playback.state.elapsed, 8)
            playback.tick()
            playback.tick()
            XCTAssertEqual(session.recording?.id, fallback.id)
            XCTAssertTrue(session.snapshot.canAdvance)
            XCTAssertEqual(playback.state.duration, 185)
            XCTAssertEqual(playback.state.elapsed, 0)
            try consume(outputs[2], 185 * rate)
            // A source-node underrun supplies silence without advancing the track.
            XCTAssertEqual(try outputs[2].engine.renderOffline(123, to: buffer), .success)
            XCTAssertEqual(playback.state.elapsed, 185)
            playback.tick()
            XCTAssertEqual(session.recording?.id, finite.id)
            XCTAssertFalse(session.snapshot.canAdvance)
            try consume(outputs[3], rate)
            playback.tick()
            playback.tick()
            XCTAssertEqual(playback.state.transport, .stopped)
            XCTAssertEqual(playback.state.elapsed, 1)
            XCTAssertEqual(index, 4)
        }
    }

    func testNaturalRepeatModesAndExplicitCommandsKeepTheCurrentOutput() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = MusicLibrary(applicationSupport: root)
        let bundle = Bundle(for: Self.self)
        func timing(_ name: String) throws -> Recording {
            let url = try XCTUnwrap(bundle.url(forResource: name, withExtension: "vgm", subdirectory: "Timing"))
            return try library.add(Data(contentsOf: url), fileName: "\(name).vgm").recording
        }
        let loop = try timing("loop-cue")
        let finite = try timing("finite")
        let rate = Int(CR_MUSIC_RATE)
        let chunk = 4096
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 2))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: UInt32(chunk)))
        for section in SoundtrackSection.allCases {
            let outputs = (0..<9).map { _ in CRAudioOutput() }
            for output in outputs {
                try output.engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: UInt32(chunk))
            }
            var starts = 0
            let playback = Playback {
                defer { starts += 1 }
                // Reuse the last output if a regression starts too many graphs so assertions report the count.
                return outputs[min(starts, outputs.count - 1)]
            }
            let player = LibraryPlayer(playback: playback, randomIndex: { $0.upperBound - 1 })
            try playback.queue.sync {
                defer { playback.shutdown() }

                func finishCurrent() throws {
                    let current = outputs[starts - 1]
                    var frames = Int(try XCTUnwrap(playback.state.duration)) * rate
                    while frames > 0 {
                        playback.tick()
                        let count = min(frames, chunk)
                        XCTAssertEqual(try current.engine.renderOffline(UInt32(count), to: buffer), .success)
                        frames -= count
                    }
                    playback.tick()
                    playback.tick()
                }

                player.setRepeatMode(.one)
                try player.play(sequence([(loop, 0), (finite, 0)], section: section))
                try finishCurrent()
                XCTAssertEqual(starts, 2)
                XCTAssertEqual(player.recording?.id, loop.id)
                XCTAssertEqual(playback.state.duration, 8)
                XCTAssertEqual(playback.state.elapsed, 0)
                XCTAssertTrue(player.snapshot.canAdvance)
                XCTAssertFalse(player.snapshot.canGoBack)

                XCTAssertEqual(SystemMedia.Command.next.run(on: player), .success)
                XCTAssertEqual(player.recording?.id, finite.id)
                XCTAssertEqual(SystemMedia.Command.previous.run(on: player), .success)
                XCTAssertEqual(player.recording?.id, loop.id)
                XCTAssertTrue(player.snapshot.canAdvance)
                XCTAssertEqual(starts, 4)

                player.setRepeatMode(.all)
                try finishCurrent()
                XCTAssertEqual(player.recording?.id, finite.id)
                try finishCurrent()
                XCTAssertEqual(player.recording?.id, loop.id)
                XCTAssertEqual(starts, 6)
                player.setShuffle(true)
                XCTAssertEqual(starts, 6)
                XCTAssertEqual(player.recording?.id, loop.id)
                try finishCurrent()
                XCTAssertEqual(player.recording?.id, finite.id)
                try finishCurrent()
                XCTAssertEqual(player.recording?.id, loop.id)
                XCTAssertEqual(starts, 8)

                player.setRepeatMode(.off)
                player.setShuffle(false)
                try finishCurrent()
                XCTAssertEqual(player.recording?.id, finite.id)
                try finishCurrent()
                XCTAssertEqual(starts, 9)
                XCTAssertEqual(playback.state.transport, .stopped)
                XCTAssertEqual(playback.state.elapsed, 1)
                XCTAssertFalse(player.snapshot.canAdvance)
            }
        }
    }

    func testRepeatAllWrapsFromLastPositionToFirstInEachSection() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = MusicLibrary(applicationSupport: root)
        let effect = try library.add(fixture(ext: "spc"), fileName: "effect.spc").recording
        let pair = try library.add(fixture(), fileName: "pair.nsf").recording
        let player = LibraryPlayer()
        try player.playback.queue.sync {
            defer { player.playback.shutdown() }
            player.setRepeatMode(.all)
            for section in SoundtrackSection.allCases {
                let entries = section == .music ? [(pair, 1), (pair, 0), (pair, 1)] : [(pair, 0), (pair, 1), (effect, 0)]
                try player.play(sequence(entries, startingAt: 1, section: section))
                XCTAssertEqual(player.snapshot.soundtrackPosition?.index, 1)
                XCTAssertEqual(SystemMedia.Command.next.run(on: player), .success)
                XCTAssertEqual(player.snapshot.soundtrackPosition?.index, 2)
                XCTAssertEqual(SystemMedia.Command.next.run(on: player), .success)
                XCTAssertEqual(player.snapshot.soundtrackPosition?.index, 0)
                XCTAssertEqual(player.recording?.id, entries[0].0.id)
                XCTAssertEqual(player.playback.state.track, entries[0].1)
                XCTAssertEqual(SystemMedia.Command.previous.run(on: player), .success)
                XCTAssertEqual(player.snapshot.soundtrackPosition?.index, 2)
                XCTAssertEqual(player.recording?.id, entries[2].0.id)
            }
        }
    }

    func testEmptyAndRejectedTracksCannotSpinWithRepeat() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = MusicLibrary(applicationSupport: root)
        var empty = try library.add(fixture(), fileName: "empty.nsf").recording
        var timing = cr_track_timing()
        timing.kind = CR_TIMING_FINITE
        empty.packageTiming = timing
        let rejected = try library.add(fixture("warning"), fileName: "warning.nsf").recording
        let player = LibraryPlayer()
        try player.playback.queue.sync {
            defer { player.playback.shutdown() }
            for section in SoundtrackSection.allCases {
                player.setRepeatMode(.one)
                let single = try sequence([(empty, 0)], section: section)
                XCTAssertFalse(player.perform { try $0.play(single) })
                XCTAssertEqual(player.playback.state.transport, .stopped)
                XCTAssertFalse(player.snapshot.canAdvance)
                player.setRepeatMode(.all)
                let failing = try sequence([(empty, 0), (rejected, 1), (empty, 1)], section: section)
                var result = PlayerSnapshot()
                player.publish = { result = $0 }
                XCTAssertFalse(player.perform { try $0.play(failing) })
                XCTAssertEqual(player.playback.state.transport, .stopped)
                XCTAssertTrue(result.message?.contains("Skipped 2") == true)
                XCTAssertFalse(player.perform { try $0.advance() })
                XCTAssertTrue(result.message?.contains("Skipped 3") == true)
            }
        }
    }

    private func sequence(_ tracks: [(Recording, Int)], startingAt position: Int = 0,
                          section: SoundtrackSection = .everything) throws -> PlaybackSequence {
        try XCTUnwrap(PlaybackSequence(tracks.map { PlaybackTrack(recording: $0.0, track: $0.1) },
                                      startingAt: position,
                                      section: SoundtrackSectionID(collection: "fixtures", soundtrack: "test", section: section)))
    }

    func testGuestWorkLimitOnARM64() throws {
        var data = try fixture()
        data[110] = 1 // One microsecond NTSC play period.
        data[111] = 0
        var handle: OpaquePointer?
        defer { cr_music_close(handle) }
        let error = data.withUnsafeBytes {
            cr_music_open($0.bindMemory(to: UInt8.self).baseAddress, $0.count, &handle)
        }
        XCTAssertNil(error)
        XCTAssertNil(cr_music_select(handle, 0))
        var pcm = [Int16](repeating: 0, count: Int(CR_BLOCK_FRAMES * CR_MUSIC_CHANNELS))
        let start = DispatchTime.now().uptimeNanoseconds
        XCTAssertNotNil(cr_music_render(handle, &pcm, Int(CR_BLOCK_FRAMES)))
        let elapsed = DispatchTime.now().uptimeNanoseconds - start
        print("Guest work-limit rejection in \(Double(elapsed) / 1_000_000) ms")
        XCTAssertLessThan(elapsed, 1_000_000_000)
    }

    func testFileSizeLimit() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try Data(count: Int(CR_MUSIC_MAX_BYTES) + 1).write(to: file)
        XCTAssertThrowsError(try MusicImport.read(file))
    }

    func testEmulatorThroughSourceNode() throws {
        let output = CRAudioOutput()
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2))
        try output.engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 512)
        try output.engine.start()
        defer { output.engine.stop() }
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512))
        let tones: [(String, UInt32, Double)] = [
            ("nsf", 0, 440), ("nsf", 1, 881), ("spc", 0, 500), ("vgm", 0, 499)
        ]
        for (ext, track, pitch) in tones {
            let data = try fixture(ext: ext)
            var music: OpaquePointer?
            let error = data.withUnsafeBytes {
                cr_music_open($0.bindMemory(to: UInt8.self).baseAddress, $0.count, &music)
            }
            XCTAssertNil(error)
            defer { cr_music_close(music) }
            XCTAssertNil(cr_music_select(music, track))
            var crossings = 0
            var previous: Float = 0
            var samples = [Int16](repeating: 0, count: 1024)
            for _ in 0..<86 {
                XCTAssertNil(cr_music_render(music, &samples, 512))
                output.write(samples, frames: 512)
                XCTAssertEqual(try output.engine.renderOffline(512, to: buffer), .success)
                XCTAssertEqual(buffer.frameLength, 512)
                let left = try XCTUnwrap(buffer.floatChannelData)[0]
                for index in 0..<512 {
                    if previous <= 0 && left[index] > 0 { crossings += 1 }
                    previous = left[index]
                }
            }
            XCTAssertEqual(Double(crossings), pitch, accuracy: 15)
        }
        XCTAssertEqual(try output.engine.renderOffline(512, to: buffer), .success)
        let planes = try XCTUnwrap(buffer.floatChannelData)
        for channel in 0..<2 {
            XCTAssertTrue((0..<512).allSatisfy { planes[channel][$0] == 0 })
        }
    }
}
