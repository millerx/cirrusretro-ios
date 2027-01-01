// Local macOS probe linking the same storage, catalog and C decoder as the app.
// Print aggregate measurements only. Keep every temporary generation local.
import Foundation

func measure(_ paths: ArraySlice<String>) throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? files.removeItem(at: root) }
    let store = CollectionStore(applicationSupport: root)
    for path in paths {
        let start = Date()
        let added = try store.install(from: URL(fileURLWithPath: path))
        let staged = Date()
        let catalog = LibraryCatalog(collections: try store.contents().items)
        let indexed = Date()
        var queues: [String: [String]] = [:]
        for package in catalog.packages.values {
            for disc in package.soundtracks.values {
                queues[disc.manifest.id] = disc.manifest.listeningOrder(metadata: package.collection.metadata).map(\.id)
            }
        }
        let tracks = catalog.packages.values.reduce(0) { $0 + $1.tracks.count }
        let positions = queues.values.reduce(0) { $0 + $1.count }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileAllocatedSizeKey, .fileSizeKey]
        var allocated = 0, logical = 0
        for case let url as URL in files.enumerator(at: root, includingPropertiesForKeys: Array(keys))! {
            let values = try url.resourceValues(forKeys: keys)
            if values.isRegularFile == true {
                allocated += values.fileAllocatedSize ?? 0
                logical += values.fileSize ?? 0
            }
        }
        if path == paths.last, ProcessInfo.processInfo.environment["VERIFY_OWNER_ART"] == "1" {
            guard let nes = catalog.packages["nes"], nes.collection.verifiedOwnerMapping,
                  !nes.covers.isEmpty, nes.covers.values.allSatisfy({
                      $0.provider == .zophar && !$0.synthetic && $0.ownerGeneration == nes.collection.generation
                  }) else { throw PlayerFailure("Unverified owner artwork") }
            print("Verified owner assignments", nes.covers.count, "distinct", Set(nes.covers.values.map(\.key)).count)
        }
        if path == paths.last, let expected = ProcessInfo.processInfo.environment["BUILDER_PLAYLISTS"] {
            let data = try Data(contentsOf: URL(fileURLWithPath: expected))
            guard queues == (try JSONDecoder().decode([String: [String]].self, from: data)) else {
                throw PlayerFailure("Player queues differ from Builder")
            }
        }
        print("added", added, "rows", tracks, "positions", positions, "install_s", staged.timeIntervalSince(start),
              "index_s", indexed.timeIntervalSince(staged), "logical_bytes", logical, "allocated_bytes", allocated)
    }
}
// Terminate the test process at observable transaction boundaries. The next
// invocation opens the same test root and runs the app's startup cleanup.
func recovery(_ args: [String]) throws {
    let root = URL(fileURLWithPath: args[2])
    let store = CollectionStore(applicationSupport: root)
    let phase = args[3]
    let state = try store.contents()
    if phase == "read" {
        guard state.unreadable == 0, let item = state.items.first else { throw PlayerFailure("Unreadable test state") }
        print(item.manifest.revision)
        return
    }
    let base = root.appendingPathComponent("CirrusCollections/multi-nsf")
    _ = try store.install(from: URL(fileURLWithPath: args[4]), checkCancellation: {
        if phase == "incoming" { _exit(42) }
        if phase == "staged",
           let children = try? FileManager.default.contentsOfDirectory(at: base, includingPropertiesForKeys: nil),
           children.filter({ UUID(uuidString: $0.lastPathComponent) != nil }).count == 2 { _exit(42) }
    }, didPublish: { _ in if phase == "published" { _exit(42) } })
}

do {
    if CommandLine.arguments.count >= 4 && CommandLine.arguments[1] == "--recovery" {
        try recovery(CommandLine.arguments)
    } else {
        try measure(CommandLine.arguments.dropFirst())
    }
}
catch { FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8)); exit(1) }
