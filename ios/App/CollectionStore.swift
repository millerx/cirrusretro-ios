import Foundation

struct InstalledCollection: Codable, Identifiable {
    let manifest: PackManifest
    let generation: UUID
    let retired: Set<String>
    let metadata: [String: MusicMetadata]
    var id: String { manifest.collection_id }

    func recordingID(for track: PackManifest.Track) -> Recording.ID {
        id + "/" + track.id
    }
}

// The library queue is the sole writer. Each current.json names an immutable
// directory of verified media. Its atomic replacement is the commit point.
struct CollectionStore {
    private let root: URL
    private let files = FileManager.default

    init(applicationSupport: URL) {
        root = applicationSupport.appendingPathComponent("CirrusCollections", isDirectory: true)
    }

    private func folder(_ id: String) -> URL { root.appendingPathComponent(id, isDirectory: true) }
    private func pointer(_ folder: URL) -> URL { folder.appendingPathComponent("current.json") }
    private func current(in dir: URL) throws -> InstalledCollection {
        let state = try JSONDecoder().decode(InstalledCollection.self, from: Data(contentsOf: pointer(dir)))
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
            if dir.lastPathComponent.hasPrefix(".removed-") {
                try? files.removeItem(at: dir)
                continue
            }
            guard PackManifest.validID(dir.lastPathComponent) else { continue }
            do {
                let state = try current(in: dir)
                items.append(state)
                clean(dir, keeping: state.generation)
            } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
                clean(dir, keeping: nil)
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

    func install(_ bytes: Data, didCommit: (String) -> Void = { _ in }) throws -> Bool {
        let archive = try StoredArchive(bytes)
        guard let json = archive["manifest.json"] else { throw PlayerFailure("Package is missing manifest.json") }
        let manifest = try PackManifest.decode(json)
        let metadata = try manifest.validate(in: archive)
        let dir = folder(manifest.collection_id)
        var retired = Set<String>()
        do {
            let old = try current(in: dir)
            if old.manifest.revision == manifest.revision {
                guard old.manifest == manifest else { throw PlayerFailure("Different contents at the installed revision") }
                // A matching archive can also restore missing or damaged offline media.
                let saved = dir.appendingPathComponent(old.generation.uuidString)
                let intact = Set(manifest.files.map(\.sha256)).allSatisfy { hash in
                    guard let data = try? MusicImport.read(saved.appendingPathComponent(hash)) else { return false }
                    return Recording.contentID(data) == hash
                }
                if intact { return false }
            }
            guard manifest.revision >= old.manifest.revision else { throw PlayerFailure("A newer revision is installed") }
            let previous = old.manifest.entityKinds, next = manifest.entityKinds
            guard old.retired.isDisjoint(with: next.keys),
                  previous.allSatisfy({ key, kind in next[key] == nil || next[key] == kind }) else {
                throw PlayerFailure("Revision reuses a retired identity or changes its kind")
            }
            retired = old.retired.union(previous.keys.filter { next[$0] == nil })
        } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
            // First installation.
        }

        let state = InstalledCollection(manifest: manifest, generation: UUID(), retired: retired, metadata: metadata)
        let media = dir.appendingPathComponent(state.generation.uuidString, isDirectory: true)
        try files.createDirectory(at: media, withIntermediateDirectories: true)
        var committed = false
        defer { if !committed { try? files.removeItem(at: media) } }
        var saved = Set<String>()
        for file in manifest.files where saved.insert(file.sha256).inserted {
            guard let data = archive[file.path] else { throw PlayerFailure("Missing verified payload") }
            try data.write(to: media.appendingPathComponent(file.sha256))
        }
        try JSONEncoder().encode(state).write(to: pointer(dir), options: .atomic)
        committed = true
        didCommit(state.id)
        clean(dir, keeping: state.generation)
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
                   inventory: [String: PackManifest.File], album: String? = nil) -> Recording? {
        guard let entry = inventory[track.file], let info = collection.metadata[track.file] else { return nil }
        let url = folder(collection.id).appendingPathComponent(collection.generation.uuidString)
            .appendingPathComponent(entry.sha256)
        return Recording(id: collection.recordingID(for: track), fileName: track.file, metadata: info,
                         url: url, available: true, packageHash: entry.sha256, packageTitle: track.title,
                         packageTrackID: track.id, collectionID: collection.id, generation: collection.generation, packageAlbum: album)
    }
}
