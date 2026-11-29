import Foundation
import XCTest
@testable import CirrusRetro

final class PackageTests: XCTestCase {
    private func pack(_ name: String) throws -> Data {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: "cirruspack",
                                                           subdirectory: "Packages"))
        return try Data(contentsOf: url)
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
        let low = try XCTUnwrap(store.recording(tracks[0], in: first, inventory: inventory))
        XCTAssertEqual(low.id, "pitch-pair/low")
        XCTAssertNotEqual(loose.id, low.id)
        XCTAssertEqual(try low.readForPlayback(), raw)
        let session = LibraryPlayer()
        try session.playback.queue.sync {
            defer { session.playback.shutdown() }
            try session.prepare(low, track: tracks[0].playerIndex)
            XCTAssertEqual(session.playback.state.track, 0) // NSF default is 1.
            session.enqueue(loose, track: 0)
            session.enqueue(low, track: 0)
            XCTAssertTrue(try store.install(pack("pitch-r2")))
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
