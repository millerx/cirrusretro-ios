import Foundation

struct InstalledCollection: Codable, Identifiable {
    let manifest: PackManifest
    let generation: UUID
    let retired: Set<String>
    let metadata: [String: MusicMetadata]
    var id: String { manifest.collection_id }

    // Never deserialize authorization from a legacy pointer. The exact
    // validated manifest binds game IDs, filenames and every payload hash.
    private enum CodingKeys: String, CodingKey { case manifest, generation, retired, metadata }
    fileprivate(set) var verifiedOwnerMapping = false

    init(manifest: PackManifest, generation: UUID, retired: Set<String>, metadata: [String: MusicMetadata]) {
        self.manifest = manifest
        self.generation = generation
        self.retired = retired
        self.metadata = metadata
    }

    fileprivate init(manifest: PackManifest, generation: UUID, retired: Set<String>,
                     metadata: [String: MusicMetadata], json: Data) {
        self.init(manifest: manifest, generation: generation, retired: retired, metadata: metadata)
        verifiedOwnerMapping = manifest.box_art?.access == "track-open" && Self.verifiedMapping(json)
    }

    private static func verifiedMapping(_ json: Data) -> Bool {
        // Domain-separated commitment after independent offline comparison
        // with the owner's assignments. No mapping or source digest shipped.
        let binding = "Cirrus owner track-open v1\n" + Recording.contentID(json)
        return Recording.contentID(Data(binding.utf8)) == "f1e5c1adb700532a96114df13913a230a8e133abc362e7ef964ebe8a71688b7f"
    }

    func recordingID(for track: PackManifest.Track) -> Recording.ID {
        id + "/" + track.id
    }
}

// The library queue is the sole writer. Each current.json names an immutable
// directory of verified media. Its atomic replacement is the commit point.
struct CollectionStore {
    private let root: URL
    private let files = FileManager.default

    // Available capacity already excludes the installed generation.
    private let available: (URL) throws -> Int64
    init(applicationSupport: URL, available: @escaping (URL) throws -> Int64 = { url in
        let values = try url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        return values.volumeAvailableCapacityForImportantUsage ?? Int64(values.volumeAvailableCapacity ?? 0)
    }) {
        self.available = available
        root = applicationSupport.appendingPathComponent("CirrusCollections", isDirectory: true)
    }

    private func folder(_ id: String) -> URL { root.appendingPathComponent(id, isDirectory: true) }
    func consoleURL(for collection: InstalledCollection) -> URL {
        folder(collection.id).appendingPathComponent(collection.generation.uuidString).appendingPathComponent("console")
    }

    private func pointer(_ folder: URL) -> URL { folder.appendingPathComponent("current.json") }
    private struct Pointer: Codable {
        let generation: UUID
        let retired: Set<String>
        let layout: Int
    }

    private func current(in dir: URL) throws -> InstalledCollection {
        let data = try Data(contentsOf: pointer(dir))
        let state: InstalledCollection
        if let ref = try? JSONDecoder().decode(Pointer.self, from: data) {
            guard ref.layout == 2 else { throw PlayerFailure("Unknown collection storage layout") }
            let media = dir.appendingPathComponent(ref.generation.uuidString)
            let json = try Data(contentsOf: media.appendingPathComponent("manifest.json"))
            let manifest = try PackManifest.decode(json)
            var metadata: [String: MusicMetadata] = [:]
            for file in manifest.files {
                guard file.sha256.utf8.count == 64, file.sha256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
                    throw PlayerFailure("Invalid installed payload hash")
                }
                metadata[file.path] = try JSONDecoder().decode(MusicMetadata.self, from:
                    Data(contentsOf: media.appendingPathComponent(file.sha256 + ".json")))
            }
            state = InstalledCollection(manifest: manifest, generation: ref.generation, retired: ref.retired,
                                        metadata: metadata, json: json)
        } else {
            state = try JSONDecoder().decode(InstalledCollection.self, from: data)
        }
        guard state.id == dir.lastPathComponent,
              Set(state.manifest.files.map(\.path)).count == state.manifest.files.count else { throw PlayerFailure("Invalid installed collection identity") }
        return state
    }

    // A missing pointer means a first import stopped before committing. A
    // corrupt pointer is reported and preserved for recovery.
    func contents() throws -> (items: [InstalledCollection], unreadable: Int) {
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        var items: [InstalledCollection] = [], unreadable = 0
        for dir in try files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
            if dir.lastPathComponent.hasPrefix(".removed-") || dir.lastPathComponent.hasPrefix(".incoming-") {
                try? files.removeItem(at: dir)
                continue
            }
            guard PackManifest.validID(dir.lastPathComponent) else { continue }
            do {
                let state = try current(in: dir)
                items.append(state)
                clean(dir, keeping: state.generation)
            } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
                if files.fileExists(atPath: pointer(dir).path) { unreadable += 1 }
                else { clean(dir, keeping: nil) }
            } catch { unreadable += 1 }
        }
        return (items.sorted { $0.id < $1.id }, unreadable)
    }

    private func clean(_ dir: URL, keeping generation: UUID?) {
        for url in (try? files.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] {
            if let uuid = UUID(uuidString: url.lastPathComponent), uuid != generation {
                try? files.removeItem(at: url)
            }
        }
    }

    private func requireSpace(_ bytes: Int) throws {
        guard try available(root) >= Int64(bytes + (8 << 20)) else {
            throw PlayerFailure("Insufficient storage to stage this collection")
        }
    }

    // Own the mapped inode throughout validation and publication. Files providers
    // can release coordinated access as soon as the bounded snapshot is complete.
    func install(from url: URL, checkCancellation: () throws -> Void = {},
                 didPublish: (InstalledCollection) -> Void = { _ in }) throws -> Bool {
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        let incoming = root.appendingPathComponent(".incoming-" + UUID().uuidString)
        defer { try? files.removeItem(at: incoming) }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var result: Result<Void, Error>?
        var error: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) { local in
            result = Result {
                let values = try local.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                guard values.isRegularFile == true, let size = values.fileSize, size <= StoredArchive.limit else {
                    throw PlayerFailure("Invalid package file or archive size")
                }
                try requireSpace(size)
                guard files.createFile(atPath: incoming.path, contents: nil) else { throw PlayerFailure("Cannot stage package") }
                let source = try FileHandle(forReadingFrom: local)
                defer { try? source.close() }
                let target = try FileHandle(forWritingTo: incoming)
                defer { try? target.close() }
                var copied = 0
                while let chunk = try source.read(upToCount: 256 << 10), !chunk.isEmpty {
                    try checkCancellation()
                    copied += chunk.count
                    guard copied <= size else { throw PlayerFailure("Package size changed during import") }
                    try target.write(contentsOf: chunk)
                }
                guard copied == size else { throw PlayerFailure("Incomplete package snapshot") }
                try target.close()
            }
        }
        if let error { throw error }
        guard let result else { throw PlayerFailure("Files could not open the package") }
        try result.get()
        return try install(Data(contentsOf: incoming, options: .alwaysMapped),
                           checkCancellation: checkCancellation, didPublish: didPublish)
    }

    func install(_ bytes: Data, checkCancellation: () throws -> Void = {},
                 didPublish: (InstalledCollection) -> Void = { _ in }, didCommit: (String) -> Void = { _ in }) throws -> Bool {
        try checkCancellation()
        let archive = try StoredArchive(bytes)
        guard let json = archive["manifest.json"] else { throw PlayerFailure("Package is missing manifest.json") }
        let manifest = try PackManifest.decode(json)
        let metadata = try manifest.validate(in: archive, checkCancellation: checkCancellation)
        let dir = folder(manifest.collection_id)
        var retired = Set<String>()
        let old: InstalledCollection?
        do { old = try current(in: dir) }
        catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError
            && !files.fileExists(atPath: pointer(dir).path) { old = nil }
        if let old {
            if old.manifest.revision == manifest.revision {
                guard old.manifest == manifest else { throw PlayerFailure("Different contents at the installed revision") }
                // A matching archive can also restore missing or damaged offline media.
                let saved = dir.appendingPathComponent(old.generation.uuidString)
                let intact = Set(manifest.files.map(\.sha256)).allSatisfy { hash in
                    guard let data = try? MusicImport.read(saved.appendingPathComponent(hash)) else { return false }
                    return Recording.contentID(data) == hash
                }
                if intact {
                    guard let image = manifest.console_image else { return false }
                    if let data = try? MusicImport.read(consoleURL(for: old), limit: 12 << 20),
                       Recording.contentID(data) == image.sha256 { return false }
                }
            }
            guard manifest.revision >= old.manifest.revision else { throw PlayerFailure("A newer revision is installed") }
            try manifest.checkBindings(from: old, metadata: metadata) { file in
                if let nes = old.metadata[file.path]?.packageNES { return nes.program }
                guard let info = old.metadata[file.path] else { return nil }
                let data = try MusicImport.read(dir.appendingPathComponent(old.generation.uuidString).appendingPathComponent(file.sha256))
                guard Recording.contentID(data) == file.sha256 else { throw PlayerFailure("Damaged predecessor media") }
                // Legacy v1 files may carry extensions excluded from v2.
                return (try? PackageNES(data, metadata: info))?.program
            }
            let previous = old.manifest.entityKinds, next = manifest.entityKinds
            guard old.retired.isDisjoint(with: next.keys),
                  previous.allSatisfy({ key, kind in next[key] == nil || next[key] == kind }) else {
                throw PlayerFailure("Revision reuses a retired identity or changes its kind")
            }
            retired = old.retired.union(previous.keys.filter { next[$0] == nil })
        }

        try files.createDirectory(at: root, withIntermediateDirectories: true)
        // Measure each encoded index shard before writing. Account for block
        // rounding of both the metadata and the corresponding media file.
        let encoder = JSONEncoder()
        let ref = Pointer(generation: UUID(), retired: retired, layout: 2)
        let pointerData = try encoder.encode(ref)
        let blocks = 2 * manifest.files.count + (manifest.console_image == nil ? 2 : 3)
        var required = archive.payloadBytes + json.count + pointerData.count + 4096 * blocks
        for info in metadata.values { required += try encoder.encode(info).count }
        try requireSpace(required)
        let media = dir.appendingPathComponent(ref.generation.uuidString, isDirectory: true)
        try files.createDirectory(at: media, withIntermediateDirectories: true)
        var committed = false
        defer { if !committed { try? files.removeItem(at: media) } }
        var saved = Set<String>()
        for file in manifest.files where saved.insert(file.sha256).inserted {
            try checkCancellation()
            guard let data = archive[file.path] else { throw PlayerFailure("Missing verified payload") }
            try data.write(to: media.appendingPathComponent(file.sha256))
            try encoder.encode(metadata[file.path]!).write(to: media.appendingPathComponent(file.sha256 + ".json"))
        }
        if let image = manifest.console_image {
            try checkCancellation()
            guard let data = archive[image.path] else { throw PlayerFailure("Missing console image") }
            try data.write(to: media.appendingPathComponent("console"))
        }
        try json.write(to: media.appendingPathComponent("manifest.json"))
        try checkCancellation()
        try pointerData.write(to: pointer(dir), options: .atomic)
        committed = true
        didPublish(InstalledCollection(manifest: manifest, generation: ref.generation, retired: retired,
                                       metadata: metadata, json: json))
        didCommit(manifest.collection_id)
        clean(dir, keeping: ref.generation)
        return true
    }

    func remove(_ item: InstalledCollection) throws {
        let dir = folder(item.id)
        guard try current(in: dir).generation == item.generation else { throw PlayerFailure("Collection has changed") }
        let trash = root.appendingPathComponent(".removed-" + UUID().uuidString)
        try files.moveItem(at: dir, to: trash)
        try? files.removeItem(at: trash)
    }

    func recording(_ track: PackManifest.Track, in collection: InstalledCollection,
                   inventory: [String: PackManifest.File], album: String? = nil, attribution: String? = nil) -> Recording? {
        guard let entry = inventory[track.file], let info = collection.metadata[track.file] else { return nil }
        let url = folder(collection.id).appendingPathComponent(collection.generation.uuidString)
            .appendingPathComponent(entry.sha256)
        return Recording(id: collection.recordingID(for: track), fileName: track.file, metadata: info,
                         url: url, available: true, packageTiming: info.packageNES?.timing(for: track),
                         packageTrack: track, packageComposer: track.composer,
                         packageAuthor: info.packageNES?.authors.indices.contains(track.playerIndex) == true
                            ? info.packageNES?.authors[track.playerIndex] : nil,
                         packageAttribution: attribution ?? info.artist, provenance: entry, packageHash: entry.sha256, packageTitle: track.title,
                         packageTrackID: track.id, collectionID: collection.id, generation: collection.generation, packageAlbum: album)
    }
}
