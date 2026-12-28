import Foundation
import MediaPlayer
import XCTest
@testable import CirrusRetro

final class PackageTests: XCTestCase {
    private func pack(_ name: String) throws -> Data {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: "cirruspack",
                                                           subdirectory: "Packages"))
        return try Data(contentsOf: url)
    }

    // Rebuild the envelope and all CRCs so each rejection exercises the
    // intended schema/profile check, independently of ZIP integrity.
    private func archive(_ members: [String: Data]) -> Data {
        var local = Data(), directory = Data()
        func number(_ value: Int, _ width: Int) -> Data {
            Data((0..<width).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) })
        }
        for (path, payload) in members.sorted(by: { $0.key < $1.key }) {
            let name = Data(path.utf8)
            let crc = payload.withUnsafeBytes { Int(crc32(0, $0.bindMemory(to: UInt8.self).baseAddress, UInt32($0.count))) }
            let offset = local.count
            var header = number(20, 2) + Data(repeating: 0, count: 8)
            header += number(crc, 4) + number(payload.count, 4) + number(payload.count, 4)
            header += number(name.count, 2) + number(0, 2)
            local += number(0x04034b50, 4) + header + name + payload
            directory += number(0x02014b50, 4) + number(20, 2) + header
            directory += Data(repeating: 0, count: 10) + number(offset, 4) + name
        }
        let end = number(0x06054b50, 4) + number(0, 4) + number(members.count, 2) + number(members.count, 2)
        return local + directory + end + number(directory.count, 4) + number(local.count, 4) + number(0, 2)
    }

    private func members(_ name: String) throws -> [String: Data] {
        let source = try StoredArchive(pack(name))
        return Dictionary(uniqueKeysWithValues: source.names.map { ($0, source[$0]!) })
    }

    func testV2MigrationPlaylistsTimingAndRecovery() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = CollectionStore(applicationSupport: root)
        let bytes = try pack("nes-v2")
        XCTAssertEqual(Recording.contentID(bytes), "c5e29ac8412fcdbd33397ab32683d967adf942eab472ca7a603406806a405825")
        let invalid = try pack("invalid-required-v2")
        XCTAssertEqual(Recording.contentID(invalid), "f3ddf373330c383c85803489158dfe454058e3c4df2fdedf9f686a2464befb14")
        XCTAssertTrue(try store.install(pack("multi-nsf")))
        let prior = try XCTUnwrap(store.contents().items.first)
        XCTAssertThrowsError(try store.install(invalid))
        XCTAssertThrowsError(try CollectionStore(applicationSupport: root, available: { _ in 0 }).install(bytes))
        var checks = 0
        XCTAssertThrowsError(try store.install(bytes, checkCancellation: {
            checks += 1
            if checks == 9 { throw CancellationError() } // after staging the first payload
        }))
        XCTAssertEqual(try store.contents().items.first?.generation, prior.generation)
        XCTAssertTrue(try store.install(bytes))
        XCTAssertFalse(try store.install(bytes))
        XCTAssertThrowsError(try store.install(pack("multi-nsf")))
        let fresh = CollectionStore(applicationSupport: root)
        let all = try fresh.contents().items
        let catalog = LibraryCatalog(collections: all)
        let package = try XCTUnwrap(catalog.packages["multi-nsf"])
        XCTAssertEqual(package.tracks.count, 16)
        let saved = try XCTUnwrap(catalog.resolveTrack(.package(collection: "multi-nsf", track: "track-2"), collections: fresh))
        XCTAssertEqual(saved.track, 1)
        let entry = QueuedTrack(recording: saved.recording, track: saved.track)
        let duplicate = QueuedTrack(recording: saved.recording, track: saved.track)
        let large = Array(repeating: entry, count: 8192).map { QueuedTrack(recording: $0.recording, track: $0.track) }
        let authored = try XCTUnwrap(ListeningQueue.Authored([entry, duplicate] + large))
        var queue = ListeningQueue()
        queue.setShuffle(true)
        queue.replace(with: authored)
        XCTAssertEqual(Set(queue.upcoming.map(\.id)), Set(([duplicate] + large).map(\.id)))
        queue.setShuffle(false)
        XCTAssertEqual(queue.upcoming.map(\.id), ([duplicate] + large).map(\.id))
        for disc in ["base", "mmc5", "sunsoft"] {
            let soundtrack = try XCTUnwrap(package.soundtracks["disc-" + disc]?.manifest)
            let order = soundtrack.listeningOrder(metadata: package.collection.metadata)
            XCTAssertEqual(order.map(\.index), [2, 1, 2])
            XCTAssertEqual(order.first?.id, order.last?.id)
            XCTAssertEqual(soundtrack.tracks.map(\.index), [1, 2, 3, 4])
            for (offset, duration) in [0.0, 180.5, 6.2, 185].enumerated() {
                let record = try XCTUnwrap(catalog.resolveTrack(.package(collection: "multi-nsf", track: soundtrack.tracks[offset].id),
                                                                collections: fresh))
                let player = LibraryPlayer()
                try player.prepare(record.recording, track: record.track)
                XCTAssertEqual(player.playback.state.duration, duration)
                XCTAssertEqual(record.track, offset)
                if offset == 0 {
                    XCTAssertEqual(record.recording.packageComposer, "Fixture composer")
                    XCTAssertEqual(record.recording.packageAuthor, "Artist A")
                    XCTAssertEqual(record.recording.packageAttribution, "Original Builder ensemble")
                }
                player.playback.shutdown()
            }
        }
        let legacy = try XCTUnwrap(catalog.resolveTrack(.package(collection: "multi-nsf", track: "legacy-1"), collections: fresh))
        XCTAssertEqual(legacy.recording.packageTiming?.body_frames, 0)
        XCTAssertEqual(legacy.recording.packageTiming?.fade_frames, UInt64(5 * CR_MUSIC_RATE))
        XCTAssertEqual(try legacy.recording.readForPlayback()[5], 255)
        try fresh.remove(package.collection)
        XCTAssertTrue(try store.contents().items.isEmpty)
    }

    func testV2RejectsConflictsAndPreservesRetaggedPrograms() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = CollectionStore(applicationSupport: root)
        let source = try members("nes-v2")
        let json = String(decoding: source["manifest.json"]!, as: UTF8.self)
        try store.install(pack("nes-v2"))
        func revised(_ before: String, _ after: String, revision: Int = 3) -> [String: Data] {
            XCTAssertTrue(json.contains(before))
            var result = source
            let updated = json.replacingOccurrences(of: before, with: after)
                .replacingOccurrences(of: #""revision": 2"#, with: #""revision": "# + String(revision))
            result["manifest.json"] = Data(updated.utf8)
            return result
        }
        for (before, after) in [
            (#""title": "base study 1""#, #""title": "changed", "duration_ms": 0"#),
            (#""title": "base study 2""#, #""title": "changed", "duration_ms": -1"#),
            (#""sound_effect": true"#, #""sound_effect": false"#),
            (#""title": "base study 1""#, #""title": null"#),
            (#""id": "base-1""#, #""id": "replacement""#),
            (#""index": 4"#, #""index": 5"#),
            (#""console": "nes""#, #""console": "genesis""#)
        ] {
            XCTAssertThrowsError(try store.install(archive(revised(before, after))), before)
        }
        XCTAssertThrowsError(try store.install(archive(revised("Study 1", "Changed", revision: 2))))
        func editedPayload(_ path: String, edit: (inout Data) -> Void) -> [String: Data] {
            var bytes = source[path]!
            let old = Recording.contentID(bytes)
            edit(&bytes)
            var result = revised(old, Recording.contentID(bytes))
            result[path] = bytes
            return result
        }
        for change in [122, 124, 125, 128] {
            let changed = editedPayload("music/study.nsf") { $0[change] = 16 }
            XCTAssertThrowsError(try store.install(archive(changed)))
        }
        let retagged = editedPayload("music/study.nsf") { $0[14] = 65 }
        XCTAssertTrue(try store.install(archive(retagged)))
    }

    func testPinnedReferencePacks() throws {
        for (file, digest, expected) in [
            ("multi-nsf", "66d856b674dd5334cb6734049b205756212c4cdb403efa3c80bc3d2cb973bf8b", [0, 1]),
            ("single-vgm", "5f686234a1bbca30f5c04f8397abefa148e2d281b27d1df306dc864b7ea8c8b2", [0, 0])
        ] {
            let bytes = try pack(file)
            XCTAssertEqual(Recording.contentID(bytes), digest)
            let archive = try StoredArchive(bytes)
            let manifest = try PackManifest.decode(XCTUnwrap(archive["manifest.json"]))
            let info = try manifest.validate(in: archive)
            let tracks = manifest.games[0].soundtracks[0].tracks
            XCTAssertEqual(tracks.map(\.playerIndex), expected)
            XCTAssertEqual(Set(tracks.map(\.file)), Set(info.keys))
        }
    }

    func testClosedManifestAndInventory() throws {
        let archive = try StoredArchive(pack("multi-nsf"))
        let json = try XCTUnwrap(String(data: XCTUnwrap(archive["manifest.json"]), encoding: .utf8))
        for (before, after) in [
            (#""revision": 1"#, #""revision": 1.0"#),
            (#""revision": 1"#, #""revision": 1e0"#),
            (#""revision": 1"#, #""revision": 1, "revi\u0073ion": 1"#),
            (#""revision": 1"#, #""Revision": 1"#),
            (#""revision": 1"#, #""revision": null"#),
            (#""title": "Study 1""#, #""title": "Study 1", "extra": "x""#),
            (#""schema_version": 1"#, #""schema_version": 2"#),
            (#""index": 2"#, #""index": 3"#),
            ("track-2", "game-study"),
            ("Study 1", " "),
            ("Study 1", String(repeating: "a", count: 257)),
            ("music/study.nsf", "music/missing.nsf"),
            (#""release_region": "US""#, #""release_region": "us""#)
        ] {
            XCTAssertTrue(json.contains(before))
            let changed = Data(json.replacingOccurrences(of: before, with: after).utf8)
            XCTAssertThrowsError(try PackManifest.decode(changed).validate(in: archive), before)
        }
        XCTAssertThrowsError(try PackManifest.decode(Data([0xff])))
        XCTAssertThrowsError(try StoredArchive(Data(count: StoredArchive.limit + 1)))
    }

    func testStoredEnvelopeConsistency() throws {
        let data = try pack("multi-nsf")
        let end = data.count - 22
        let directory = (0..<4).reduce(0) { $0 | Int(data[end + 16 + $1]) << (8 * $1) }
        // Local flags, method and CRC, then central disk, size, method, type,
        // local offset and EOCD counts, comment and directory length.
        for offset in [0, 6, 8, 14, 30, directory + 34, directory + 24, directory + 10,
                       directory + 41, directory + 42, end + 8, end + 20, end + 12] {
            var changed = data
            changed[offset] ^= offset == directory + 41 ? 0x20 : 1
            XCTAssertThrowsError(try StoredArchive(changed), "offset \\(offset)")
        }
        var corrupted = data
        corrupted[30 + Int(data[26])] ^= 1
        XCTAssertThrowsError(try StoredArchive(corrupted))
        for length in [0, 21, data.count - 1] { XCTAssertThrowsError(try StoredArchive(data.prefix(length))) }
        for path in ["/music/a.nsf", "../a.nsf", "music/../a.nsf", "music/a\\b.spc", "music/a.nsf\n"] {
            XCTAssertFalse(StoredArchive.musicPath(path))
        }
    }

    func testRepairAndInterruptedStaging() throws {
        let fs = FileManager.default
        let root = fs.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fs.removeItem(at: root) }
        let store = CollectionStore(applicationSupport: root)
        let bytes = try pack("pitch-r1")
        XCTAssertTrue(try store.install(bytes))
        let original = try XCTUnwrap(store.contents().items.first)
        let dir = root.appendingPathComponent("CirrusCollections/pitch-pair")
        let orphan = dir.appendingPathComponent(UUID().uuidString)
        try fs.createDirectory(at: orphan, withIntermediateDirectories: true)
        let relaunched = CollectionStore(applicationSupport: root)
        XCTAssertEqual(try relaunched.contents().items.first?.generation, original.generation)
        XCTAssertFalse(fs.fileExists(atPath: orphan.path))
        let file = try XCTUnwrap(original.manifest.files.first)
        let oldMedia = dir.appendingPathComponent(original.generation.uuidString).appendingPathComponent(file.sha256)
        try Data([0]).write(to: oldMedia)
        XCTAssertTrue(try relaunched.install(bytes))
        let repaired = try XCTUnwrap(store.contents().items.first)
        XCTAssertEqual(original.manifest, repaired.manifest)
        XCTAssertNotEqual(original.generation, repaired.generation)
        XCTAssertFalse(fs.fileExists(atPath: oldMedia.path))
        XCTAssertFalse(try store.install(bytes))
    }

    func testCollectionDisplayNamesAndDuplicateConsoles() {
        func installed(_ id: String, console: String?) -> InstalledCollection {
            let manifest = PackManifest(schema_version: console == nil ? 1 : 2, revision: 1,
                                        collection_id: id, games: [], files: [], console: console)
            return InstalledCollection(manifest: manifest, generation: UUID(), retired: [], metadata: [:])
        }
        let nes = installed("nes", console: "nes")
        let snes = installed("super-famicom", console: "snes")
        let genesis = installed("mega-drive", console: "genesis")
        let legacy = installed("legacy-mix", console: nil)
        let catalog = LibraryCatalog(collections: [nes, snes, genesis, legacy])
        XCTAssertEqual(catalog.collectionDisplayName(for: nes.id), "Nintendo Entertainment System")
        XCTAssertEqual(catalog.collectionDisplayName(for: snes.id), "Super Nintendo Entertainment System")
        XCTAssertEqual(catalog.collectionDisplayName(for: genesis.id), "Sega Genesis")
        XCTAssertEqual(catalog.collectionDisplayName(for: legacy.id), "legacy-mix")
        XCTAssertEqual(catalog.search("  SEGA genesis ").map(\.id), [.route(.collection(genesis.id))])
        XCTAssertEqual(catalog.search("mega-drive").map(\.title), ["Sega Genesis"])
        XCTAssertEqual(catalog.search("legacy-mix").map(\.title), ["legacy-mix"])

        let alternate = installed("nes-studies", console: "nes")
        for order in [[nes, alternate], [alternate, nes]] {
            let duplicates = LibraryCatalog(collections: order)
            let results = duplicates.search("Nintendo Entertainment System")
            XCTAssertEqual(duplicates.collectionDisplayName(for: nes.id), "Nintendo Entertainment System · nes")
            XCTAssertEqual(duplicates.collectionDisplayName(for: alternate.id), "Nintendo Entertainment System · nes-studies")
            XCTAssertEqual(results.map(\.title), order.map { duplicates.collectionDisplayName(for: $0.id) })
            XCTAssertEqual(results.map(\.id), order.map { .route(.collection($0.id)) })
        }
    }

    func testConsoleSearchContextAndIdentityAcrossV2Revisions() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = CollectionStore(applicationSupport: root)
        var source = try members("nes-v2")
        let bytes = try XCTUnwrap(source["manifest.json"])
        var manifest = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        manifest["collection_id"] = "nes"
        let revision = try XCTUnwrap(manifest["revision"] as? Int)
        source["manifest.json"] = try JSONSerialization.data(withJSONObject: manifest)
        XCTAssertTrue(try store.install(archive(source)))

        let previous = LibraryCatalog(collections: try store.contents().items)
        let name = "Nintendo Entertainment System"
        let installed = try XCTUnwrap(previous.packages["nes"]?.collection)
        let game = try XCTUnwrap(installed.manifest.games.first)
        let disc = try XCTUnwrap(game.soundtracks.first)
        let track = try XCTUnwrap(disc.tracks.first)
        let identity = TrackIdentity.package(collection: "nes", track: track.id)
        let before = try XCTUnwrap(previous.resolveTrack(identity, collections: store))

        manifest["revision"] = revision + 1
        source["manifest.json"] = try JSONSerialization.data(withJSONObject: manifest)
        XCTAssertTrue(try store.install(archive(source)))
        let current = LibraryCatalog(collections: try store.contents().items)
        let after = try XCTUnwrap(current.resolveTrack(identity, collections: store))
        XCTAssertNotEqual(before.recording.generation, after.recording.generation)
        XCTAssertEqual(before.recording.id, after.recording.id)
        XCTAssertEqual(TrackIdentity(recording: after.recording, track: after.track), identity)
        XCTAssertEqual(before.track, after.track)

        for (catalog, currentRevision) in [(previous, revision), (current, revision + 1)] {
            XCTAssertEqual(catalog.collectionDisplayName(for: "nes"), name)
            let collection = try XCTUnwrap(catalog.search(name).first)
            XCTAssertEqual(collection.id, .route(.collection("nes")))
            XCTAssertEqual(collection.title, name)
            XCTAssertEqual(collection.context, "Collection · r\(currentRevision)")
            XCTAssertEqual(catalog.search(game.title).first { $0.id == .route(.game(collection: "nes", id: game.id)) }?.context, name)
            XCTAssertEqual(catalog.search(disc.title).first { $0.id == .route(.soundtrack(collection: "nes", id: disc.id)) }?.context,
                           "\(name) › \(game.title)")
            XCTAssertEqual(catalog.search(track.title).first { $0.id == .track(collection: "nes", id: track.id) }?.context,
                           "\(name) › \(game.title) › \(disc.title)")
        }
    }

    func testHierarchySearchKeepsCuratedOrderAndStableRoutes() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = CollectionStore(applicationSupport: root)
        let id = "listening-atlas"
        XCTAssertTrue(try store.install(pack("hierarchy-r1")))
        let original = LibraryCatalog(collections: try store.contents().items)
        let first = try XCTUnwrap(original.packages[id])
        XCTAssertEqual(first.collection.manifest.games.map(\.title), ["Zéphyr Atlas", "Amber Harbor"])
        XCTAssertEqual(first.games["atlas"]?.soundtracks.map(\.title), ["Atlas Suite", "Bonus Tones"])
        XCTAssertEqual(first.soundtracks["atlas-suite"]?.manifest.tracks.map(\.title), ["Café Beacon Low", "Beacon High"])
        let collectionRoute: LibrarySearchResult.Target = .route(.collection(id))
        let gameRoute: LibrarySearchResult.Target = .route(.game(collection: id, id: "atlas"))
        let suiteRoute: LibrarySearchResult.Target = .route(.soundtrack(collection: id, id: "atlas-suite"))
        let low: LibrarySearchResult.Target = .track(collection: id, id: "beacon-low")
        let high: LibrarySearchResult.Target = .track(collection: id, id: "beacon-high")
        XCTAssertEqual(original.search("LISTENING-ATLAS").map(\.id), [collectionRoute])
        XCTAssertEqual(original.search("  zephyr ").map(\.id), [gameRoute])
        XCTAssertEqual(original.search("Atlas Suite").map(\.id), [suiteRoute])
        XCTAssertEqual(original.search("beacon").map(\.id), [low, high])
        XCTAssertEqual(original.search("ＣＡＦＥ").first?.context, "listening-atlas › Zéphyr Atlas › Atlas Suite")
        XCTAssertTrue(original.search("missing").isEmpty)

        XCTAssertTrue(try store.install(pack("hierarchy-r2")))
        let current = LibraryCatalog(collections: try store.contents().items)
        let revised = try XCTUnwrap(current.packages[id])
        XCTAssertNotEqual(revised.collection.generation, first.collection.generation)
        XCTAssertEqual(revised.collection.manifest.games.map(\.id), ["harbor", "atlas"])
        XCTAssertEqual(revised.games["atlas"]?.soundtracks.map(\.id), ["atlas-extras", "atlas-suite"])
        XCTAssertEqual(revised.soundtracks["atlas-suite"]?.manifest.tracks.map(\.id), ["beacon-high", "beacon-low"])
        XCTAssertEqual(current.search("Atlas Suite (revised)").map(\.id), [suiteRoute])
        XCTAssertEqual(current.search("beacon").map(\.id), [high, low])
        XCTAssertEqual(revised.tracks["beacon-low"]?.manifest.playerIndex, 0)
        XCTAssertEqual(revised.tracks["beacon-high"]?.manifest.playerIndex, 1)
    }

    func testCollectionGameSearchAndRoutesAcrossCommittedRevisions() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = CollectionStore(applicationSupport: root)
        let id = "listening-atlas"
        XCTAssertTrue(try store.install(pack("hierarchy-r1")))
        XCTAssertTrue(try store.install(pack("signal-grid")))
        let catalog = LibraryCatalog(collections: try store.contents().items)
        let package = try XCTUnwrap(catalog.packages[id])
        XCTAssertEqual(package.games(matching: " \n ").map(\.id), ["atlas", "harbor"])
        XCTAssertEqual(package.games(matching: "ÉＰＨＹＲ—atl").map(\.id), ["atlas"])
        XCTAssertEqual(package.games(matching: "Amber   har").map(\.id), ["harbor"])
        XCTAssertTrue(package.games(matching: "Sector 64").isEmpty)
        XCTAssertTrue(package.games(matching: "Beacon").isEmpty) // track title, not a game
        XCTAssertTrue(package.games(matching: "—").isEmpty)
        XCTAssertEqual(catalog.search("Sector 64").map(\.id),
                       [.route(.game(collection: "signal-grid", id: "sector-64"))])

        let single = try XCTUnwrap(package.games(matching: "har").first)
        let multi = try XCTUnwrap(package.games(matching: "zeph").first)
        guard case .tracks(let harbor) = package.gameDestination(single.id),
              case .soundtracks(let atlas) = package.gameDestination(multi.id) else {
            return XCTFail("Expected direct tracks for Harbor and soundtrack choices for Atlas")
        }
        XCTAssertEqual(harbor.manifest.id, "harbor-suite")
        XCTAssertEqual(atlas.soundtracks.map(\.id), ["atlas-suite", "atlas-extras"])
        XCTAssertEqual(catalog.search("zeph").first?.id, .route(.game(collection: id, id: multi.id)))

        // Transfer the extras to Harbor, preserving every soundtrack and track ID.
        var updated = try members("hierarchy-r2")
        let bytes = try XCTUnwrap(updated["manifest.json"])
        var manifest = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        var games = try XCTUnwrap(manifest["games"] as? [[String: Any]])
        var atlasDiscs = try XCTUnwrap(games[1]["soundtracks"] as? [[String: Any]])
        var harborDiscs = try XCTUnwrap(games[0]["soundtracks"] as? [[String: Any]])
        harborDiscs.append(atlasDiscs.removeFirst())
        games[0]["soundtracks"] = harborDiscs
        games[1]["soundtracks"] = atlasDiscs
        games[1]["title"] = "Zéphyr’s Atlas: Revised"
        manifest["games"] = games
        updated["manifest.json"] = try JSONSerialization.data(withJSONObject: manifest)
        XCTAssertTrue(try store.install(archive(updated)))
        let revised = try XCTUnwrap(LibraryCatalog(collections: try store.contents().items).packages[id])
        XCTAssertNotEqual(revised.collection.generation, package.collection.generation)
        XCTAssertEqual(revised.games(matching: "zephyrs atlas-rev").map(\.id), [multi.id])
        XCTAssertTrue(revised.games(matching: "zephyr atlas").isEmpty)
        guard case .soundtracks(let harbor) = revised.gameDestination(single.id),
              case .tracks(let atlas) = revised.gameDestination(multi.id) else {
            return XCTFail("Existing game IDs must use the current soundtrack counts")
        }
        XCTAssertEqual(harbor.soundtracks.map(\.id), ["harbor-suite", "atlas-extras"])
        XCTAssertEqual(atlas.manifest.title, "Atlas Suite (revised)")
        XCTAssertEqual(atlas.manifest.tracks.map(\.id), ["beacon-high", "beacon-low"])
        XCTAssertNil(revised.gameDestination("unknown-game"))
    }

    func testSingleSoundtrackRetainsNativeTracksAndAuthoredQueue() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = CollectionStore(applicationSupport: root)
        var source = try members("nes-v2")
        let bytes = try XCTUnwrap(source["manifest.json"])
        var manifest = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        let games = try XCTUnwrap(manifest["games"] as? [[String: Any]])
        var game = try XCTUnwrap(games.first)
        var discs = try XCTUnwrap(game["soundtracks"] as? [[String: Any]])
        let base = try XCTUnwrap(discs.firstIndex { $0["id"] as? String == "disc-base" })
        var extras = game
        extras["id"] = "game-extras"
        extras["title"] = "Extras"
        game["soundtracks"] = [discs.remove(at: base)]
        extras["soundtracks"] = discs
        manifest["games"] = [game, extras]
        source["manifest.json"] = try JSONSerialization.data(withJSONObject: manifest)
        XCTAssertTrue(try store.install(archive(source)))
        let catalog = LibraryCatalog(collections: try store.contents().items)
        let package = try XCTUnwrap(catalog.packages["multi-nsf"])
        let result = try XCTUnwrap(package.games(matching: "imaginary").first)
        guard case .tracks(let soundtrack) = package.gameDestination(result.id) else {
            return XCTFail("Expected tracks from the game search result")
        }
        XCTAssertEqual(soundtrack.music.map(\.index), [2, 1, 2])
        XCTAssertEqual(soundtrack.manifest.tracks.map(\.index), [1, 2, 3, 4])
        let authored = try ListeningQueue.Authored(soundtrack.music.map { track in
            let identity = TrackIdentity.package(collection: package.collection.id, track: track.id)
            let selected = try XCTUnwrap(catalog.resolveTrack(identity, collections: store))
            XCTAssertEqual(TrackIdentity(recording: selected.recording, track: selected.track), identity)
            return QueuedTrack(recording: selected.recording, track: selected.track)
        })
        var queue = ListeningQueue()
        queue.replace(with: try XCTUnwrap(authored))
        XCTAssertEqual(queue.upcoming.map(\.track), [0, 1])
        let effect = try XCTUnwrap(soundtrack.manifest.tracks.last)
        let selected = try XCTUnwrap(catalog.resolveTrack(
            .package(collection: package.collection.id, track: effect.id), collections: store))
        let player = LibraryPlayer()
        defer { player.playback.shutdown() }
        try player.prepare(selected.recording, track: selected.track)
        XCTAssertEqual(player.playback.state.track, 3)
    }

    func testCollectionGameSearchAtNESScale() throws {
        // A metadata-only catalog at the installed collection's scale.
        var files: [PackManifest.File] = []
        let games = (0..<716).map { game in
            let path = "music/study-\(game).nsfe"
            files.append(.init(path: path, sha256: String(format: "%064d", game),
                               source_region: "world", source: "Original study", rights: "Synthetic fixture"))
            let count = game < 70 ? 30 : 29
            let tracks: [PackManifest.Track] = (1...count).map { index in
                .init(id: "track-\(game)-\(index)", title: "Native \(index)", file: path, index: index)
            }
            let disc = PackManifest.Soundtrack(id: "disc-\(game)", title: "Study \(game)", tracks: tracks)
            return PackManifest.Game(id: "game-\(game)", title: "Séctor: \(game)", release_region: "world",
                                     soundtracks: [disc])
        }
        let manifest = PackManifest(schema_version: 2, revision: 1, collection_id: "scale-study",
                                    games: games, files: files, console: "nes")
        let installed = InstalledCollection(manifest: manifest, generation: UUID(), retired: [], metadata: [:])
        let package = try XCTUnwrap(LibraryCatalog(collections: [installed]).packages[installed.id])
        XCTAssertEqual(package.inventory.count, 716)
        XCTAssertEqual(package.tracks.count, 20_834)

        let start = ContinuousClock.now
        for _ in 0..<40 {
            XCTAssertEqual(package.games(matching: "sec").count, 716)
            XCTAssertEqual(package.games(matching: "sector-715").map(\.id), ["game-715"])
            XCTAssertTrue(package.games(matching: "nonexistent").isEmpty)
        }
        let elapsed = ContinuousClock.now - start
        print("716 soundtracks / 20,834 tracks: 120 scoped queries in \(elapsed)")
        XCTAssertLessThan(elapsed, .seconds(1))
    }

    func testLargeCollectionSearchAndNavigationTiming() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = CollectionStore(applicationSupport: root)
        XCTAssertTrue(try store.install(pack("signal-grid")))
        let installed = try store.contents().items
        let start = Date.timeIntervalSinceReferenceDate
        let catalog = LibraryCatalog(collections: installed)
        let indexing = (Date.timeIntervalSinceReferenceDate - start) * 1_000
        let package = try XCTUnwrap(catalog.packages["signal-grid"])
        XCTAssertEqual(package.games.count, 64)
        XCTAssertEqual(package.soundtracks.count, 192)
        XCTAssertEqual(package.tracks.count, 3072)
        XCTAssertEqual(package.collection.manifest.games.first?.title, "Sector 64")

        let queried = Date.timeIntervalSinceReferenceDate
        for _ in 0..<20 {
            let broad = catalog.search("signal")
            XCTAssertEqual(broad.count, 3073)
            XCTAssertEqual(broad.first?.title, "signal-grid")
            XCTAssertEqual(broad.dropFirst().first?.title, "Signal 64.3.16")
            XCTAssertEqual(broad.last?.title, "Signal 01.1.01")
            XCTAssertEqual(catalog.search("signal 01.1.01").map(\.title), ["Signal 01.1.01"])
        }
        let search = (Date.timeIntervalSinceReferenceDate - queried) * 1_000 / 40

        let opened = Date.timeIntervalSinceReferenceDate
        for g in 1...64 {
            let gameID = String(format: "sector-%02d", g)
            let game = try XCTUnwrap(package.games[gameID])
            let soundtrack = try XCTUnwrap(package.soundtracks[gameID + "-1"])
            XCTAssertEqual(game.soundtracks.last?.id, soundtrack.manifest.id)
            XCTAssertEqual(soundtrack.manifest.tracks.first?.index, 2)
        }
        let navigation = (Date.timeIntervalSinceReferenceDate - opened) * 1_000 / 64
        print(String(format: "3,072 tracks: index %.2f ms, search %.2f ms/query, route lookup %.4f ms",
                     indexing, search, navigation))
    }

    func testFavoriteIdentityResolvesAcrossRevisionsAndMissingMedia() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "CirrusRetroFavorites.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let library = MusicLibrary(applicationSupport: root)
        let store = library.collections
        let r1 = try pack("pitch-r1")
        let raw = try XCTUnwrap(StoredArchive(r1)["music/pulse.nsf"])
        let loose = try library.add(raw, fileName: "pair.nsf").recording
        try store.install(r1)
        func catalog() throws -> LibraryCatalog {
            let contents = try library.contents()
            return LibraryCatalog(collections: contents.collections, recordings: contents.recordings)
        }
        let first = try catalog()
        let packageID = TrackIdentity.package(collection: "pitch-pair", track: "low")
        let looseID = TrackIdentity(recording: loose, track: 1)
        let low = try XCTUnwrap(first.resolveTrack(packageID, collections: store))
        XCTAssertEqual(TrackIdentity(recording: low.recording, track: low.track), packageID)
        XCTAssertEqual(low.track, 0)
        let favorites = ListeningPreferences(defaults: defaults)
        favorites.favorites = [packageID, looseID]

        try store.install(pack("pitch-r2"))
        let revised = try catalog()
        let updatedLow = try XCTUnwrap(revised.resolveTrack(packageID, collections: store))
        XCTAssertNotEqual(updatedLow.recording.generation, low.recording.generation)
        XCTAssertEqual(TrackIdentity(recording: updatedLow.recording, track: updatedLow.track), packageID)
        XCTAssertEqual(try updatedLow.recording.readForPlayback(), raw)
        XCTAssertNil(revised.resolveTrack(.package(collection: "other", track: "low"), collections: store))

        try store.remove(XCTUnwrap(revised.collections.first))
        try FileManager.default.removeItem(at: loose.url)
        let missing = try catalog()
        XCTAssertNil(missing.resolveTrack(packageID, collections: store))
        XCTAssertNil(missing.resolveTrack(looseID, collections: store))
        XCTAssertEqual(favorites.favorites, [packageID, looseID])

        try store.install(r1)
        try library.add(raw, fileName: "reimported.nsf")
        let restored = try catalog()
        XCTAssertNotNil(restored.resolveTrack(packageID, collections: store))
        XCTAssertEqual(restored.resolveTrack(looseID, collections: store)?.track, 1)
        XCTAssertEqual(restored.resolveTrack(looseID, collections: store)?.recording.id, loose.id)
        XCTAssertNil(restored.resolveTrack(.imported(recording: loose.id, track: 2), collections: store))
    }

    func testOfflineInstallUpgradeConflictAndRemoval() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = MusicLibrary(applicationSupport: root)
        let store = library.collections
        let v1 = try pack("pitch-r1")
        let raw = try XCTUnwrap(StoredArchive(v1)["music/pulse.nsf"])
        let loose = try library.add(raw, fileName: "pulse.nsf").recording
        XCTAssertTrue(try store.install(v1))
        XCTAssertFalse(try store.install(v1))
        let first = try XCTUnwrap(store.contents().items.first)
        let tracks = first.manifest.games[0].soundtracks[0].tracks
        let inventory = Dictionary(uniqueKeysWithValues: first.manifest.files.map { ($0.path, $0) })
        let low = try XCTUnwrap(store.recording(tracks[0], in: first, inventory: inventory, album: "Test tones"))
        XCTAssertEqual(low.id, "pitch-pair/low")
        XCTAssertNotEqual(loose.id, low.id)
        XCTAssertEqual(try low.readForPlayback(), raw)
        let session = LibraryPlayer()
        try session.playback.queue.sync {
            defer { session.playback.shutdown() }
            try session.prepare(low, track: tracks[0].playerIndex)
            XCTAssertEqual(session.playback.state.track, 0) // NSF default is 1.
            var active = session.snapshot
            active.playback.transport = .playing
            XCTAssertEqual(active.transport(recordingID: low.id, track: 0, generation: first.generation), .playing)
            XCTAssertNil(active.transport(recordingID: low.id, track: 0, generation: UUID()))
            let info = try XCTUnwrap(SystemMedia.info(for: active))
            XCTAssertEqual(info[MPMediaItemPropertyTitle] as? String, tracks[0].title)
            XCTAssertEqual(info[MPMediaItemPropertyAlbumTitle] as? String, "Test tones")
            XCTAssertNil(info[MPMediaItemPropertyAlbumTrackCount])

            session.enqueue(loose, track: 0)
            session.enqueue(low, track: 0)
            XCTAssertTrue(try store.install(pack("pitch-r2"), didCommit: session.retireCollection))
            XCTAssertNil(session.recording)
            XCTAssertNil(SystemMedia.info(for: session.snapshot))
            XCTAssertEqual(session.upcoming.map(\.recording.id), [loose.id])
            let updated = try XCTUnwrap(CollectionStore(applicationSupport: root).contents().items.first)
            let revised = updated.manifest.games[0].soundtracks[0].tracks
            XCTAssertEqual(revised.map(\.id), ["high", "low"])
            XCTAssertEqual(revised.map(\.playerIndex), [1, 0])
            XCTAssertEqual(updated.id + "/" + revised[1].id, low.id)
            session.reconcileCollections([updated.id: updated.generation])
            XCTAssertNil(session.recording)
            XCTAssertEqual(session.upcoming.map { $0.recording.id }, [loose.id])
            for name in ["pitch-r1", "pitch-conflict", "pitch-bad-checksum"] {
                XCTAssertThrowsError(try store.install(pack(name)))
                XCTAssertEqual(try store.contents().items.first?.generation, updated.generation)
            }
            XCTAssertThrowsError(try store.remove(first))
            XCTAssertTrue(try store.install(pack("chip-pair")))
            try store.remove(updated)
            XCTAssertEqual(try store.contents().items.map(\.id), ["chip-pair"])
            XCTAssertEqual(try loose.readForPlayback(), raw)
            XCTAssertTrue(try store.install(v1))
        }
    }
}
