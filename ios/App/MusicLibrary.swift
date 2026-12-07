import Foundation
import CryptoKit

struct PlayerFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum MusicImport {
    static func read(_ url: URL, limit: Int = Int(CR_MUSIC_MAX_BYTES)) throws -> Data {
        guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw PlayerFailure("Choose a regular music file")
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var data = Data()
        while data.count <= limit {
            let size = min(65536, limit + 1 - data.count)
            guard let chunk = try file.read(upToCount: size), !chunk.isEmpty else { return data }
            data.append(chunk)
        }
        throw PlayerFailure("This file exceeds the \(limit >> 20) MiB import limit")
    }

    static func fromFiles(_ url: URL, limit: Int = Int(CR_MUSIC_MAX_BYTES)) throws -> Data {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var result: Result<Data, Error>?
        var error: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) { local in
            result = Result { try read(local, limit: limit) }
        }
        if let error { throw error }
        guard let result else { throw PlayerFailure("Files could not open this document") }
        return try result.get()
    }
}

struct MusicMetadata: Codable {
    enum Format: String, Codable {
        case nsf = "NSF", nsfe = "NSFe", spc = "SPC", vgm = "VGM"
    }

    let format: Format
    let title: String
    let artist: String
    let copyright: String
    let trackCount: Int
    let defaultTrack: Int

    var packageNES: PackageNES?

    static func inspect(_ data: Data, selectDefault: Bool) throws -> MusicMetadata {
        var handle: OpaquePointer?
        if let error = data.withUnsafeBytes({ cr_music_open($0.bindMemory(to: UInt8.self).baseAddress, $0.count, &handle) }) {
            throw PlayerFailure(String(cString: error))
        }
        guard let handle else { throw PlayerFailure("Music could not be opened") }
        defer { cr_music_close(handle) }
        var info = cr_music_info()
        if let error = cr_music_get_info(handle, &info) { throw PlayerFailure(String(cString: error)) }
        if selectDefault, let error = cr_music_select(handle, info.default_track) { throw PlayerFailure(String(cString: error)) }
        return try MusicMetadata(info, handle: handle)
    }

    let trackLabels: [String]?
    let ripper: String?
    let nativeOrder: [Int]?
    let soundEffects: Set<Int>?

    var displayOrder: [Int] { nativeOrder ?? Array(0..<trackCount) }

    func trackLabel(_ index: Int) -> String? {
        guard let trackLabels, trackLabels.indices.contains(index), !trackLabels[index].isEmpty else { return nil }
        return trackLabels[index]
    }

    func trackName(_ index: Int) -> String {
        trackLabel(index) ?? "Track \(index + 1)"
    }

    init(_ info: cr_music_info, handle: OpaquePointer) throws {
        switch info.format {
        case CR_FORMAT_NSF: format = .nsf
        case CR_FORMAT_NSFE: format = .nsfe
        case CR_FORMAT_SPC: format = .spc
        case CR_FORMAT_VGM: format = .vgm
        default: throw PlayerFailure("Unsupported music format")
        }
        func text(_ pointer: UnsafePointer<CChar>?) -> String? {
            guard let pointer else { return nil }
            let bytes = Data(bytes: pointer, count: strlen(pointer))
            return Self.decode(bytes)
        }
        title = text(cr_music_album_text(handle, CR_ALBUM_TITLE)) ?? Self.label(info.title)
        artist = text(cr_music_album_text(handle, CR_ALBUM_ARTIST)) ?? Self.label(info.artist)
        copyright = text(cr_music_album_text(handle, CR_ALBUM_COPYRIGHT)) ?? Self.label(info.copyright)
        ripper = text(cr_music_album_text(handle, CR_ALBUM_RIPPER))
        nativeOrder = info.format == CR_FORMAT_NSFE ? (0..<info.track_count).map {
            Int(cr_music_native_at(handle, $0))
        } : nil
        soundEffects = info.format == CR_FORMAT_NSFE ? Set((0..<info.track_count).filter {
            cr_music_is_sound_effect(handle, $0) != 0
        }.map { Int($0) }) : nil
        trackLabels = info.format == CR_FORMAT_NSFE ? (0..<info.track_count).map {
            text(cr_music_track_label(handle, $0)) ?? ""
        } : nil
        trackCount = Int(info.track_count)
        defaultTrack = Int(info.default_track)
    }

    static func decode(_ data: Data) -> String {
        (String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func label<T>(_ field: T) -> String {
        withUnsafeBytes(of: field) { bytes in
            let text = Data(bytes.prefix(while: { $0 != 0 }))
            return decode(text)
        }
    }
}

struct Recording: Identifiable {
    let id: String
    let fileName: String
    let metadata: MusicMetadata
    let url: URL
    let available: Bool

    var packageTiming: cr_track_timing?
    var packageTrack: PackManifest.Track?
    var packageComposer: String?
    var packageAuthor: String?
    var packageAttribution: String?
    var provenance: PackManifest.File?
    var packageHash: String? = nil
    var packageTitle: String? = nil
    var packageTrackID: String? = nil
    var collectionID: String? = nil
    var generation: UUID? = nil
    var packageAlbum: String? = nil

    var title: String {
        if let packageTitle { return packageTitle }
        return metadata.title.isEmpty ? fileName : metadata.title
    }

    func neighbor(of native: Int, offset: Int) -> Int? {
        guard collectionID == nil else { return nil }
        if let order = metadata.nativeOrder {
            guard let row = order.firstIndex(of: native), order.indices.contains(row + offset) else { return nil }
            return order[row + offset]
        }
        let target = native + offset
        return (0..<metadata.trackCount).contains(target) ? target : nil
    }

    func mediaTitle(track: Int) -> String {
        if collectionID == nil {
            if let label = metadata.trackLabel(track) { return label }
            if metadata.trackCount > 1 { return "\(title) · Track \(track + 1)" }
        }
        return title
    }

    static func contentID(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    func readForPlayback() throws -> Data {
        let data = try MusicImport.read(url)
        guard Self.contentID(data) == (packageHash ?? id) else {
            throw PlayerFailure("Library file has changed. Import the original file again to restore playback.")
        }
        return data
    }

}

// The model serializes all catalog operations on its library queue. Playback
// only reads committed media files and opens its own emulator handle.
struct MusicLibrary {
    private struct Entry: Codable {
        let fileName: String
        let metadata: MusicMetadata
    }

    struct Contents {
        var recordings: [Recording] = []
        var collections: [InstalledCollection] = []
        var unreadableEntries = 0
    }

    let collections: CollectionStore
    private let root: URL
    private let legacy: URL
    private let files = FileManager.default

    init(applicationSupport: URL) {
        collections = CollectionStore(applicationSupport: applicationSupport)
        root = applicationSupport.appendingPathComponent("MusicLibrary", isDirectory: true)
        legacy = applicationSupport.appendingPathComponent("current.nsf")
    }

    func contents() throws -> Contents {
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        let folders = try files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil,
                                                    options: .skipsHiddenFiles)
        var result = Contents()
        for folder in folders {
            do {
                let entry = try readEntry(in: folder)
                result.recordings.append(recording(entry, in: folder))
            } catch {
                result.unreadableEntries += 1
            }
        }
        result.recordings.sort {
            let order = $0.title.localizedStandardCompare($1.title)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
        let packages = try collections.contents()
        result.collections = packages.items
        result.unreadableEntries += packages.unreadable
        return result
    }

    func migrateLegacy() throws -> Recording? {
        guard files.fileExists(atPath: legacy.path) else { return nil }
        let data = try MusicImport.read(legacy)
        return try install(data, fileName: nil, moving: legacy).recording
    }

    func add(_ data: Data, fileName: String) throws -> (recording: Recording, added: Bool) {
        try install(data, fileName: fileName, moving: nil)
    }

    func remove(_ recording: Recording) throws {
        let folder = recording.url.deletingLastPathComponent()
        do {
            try files.removeItem(at: folder)
        } catch let error as NSError where error.domain == NSCocoaErrorDomain
            && error.code == NSFileNoSuchFileError {
            // An already missing entry counts as removed.
        }
    }

    private func install(_ data: Data, fileName: String?, moving source: URL?) throws
        -> (recording: Recording, added: Bool) {
        let id = Recording.contentID(data)
        let folder = root.appendingPathComponent(id, isDirectory: true)
        let media = folder.appendingPathComponent("music")
        let previous = try? readEntry(in: folder)
        if let entry = previous,
           (try? MusicImport.read(media)) == data {
            if let source { try files.removeItem(at: source) }
            return (recording(entry, in: folder), false)
        }

        let metadata = try MusicMetadata.inspect(data, selectDefault: true)
        let entry = Entry(fileName: previous?.fileName ?? fileName ?? "current.\(metadata.format.rawValue.lowercased())",
                          metadata: metadata)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(entry).write(to: entryURL(in: folder), options: .atomic)
        if let source, !files.fileExists(atPath: media.path) {
            // Commit by moving the original within Application Support. An
            // interrupted migration can retry while the original still exists.
            try files.moveItem(at: source, to: media)
        } else {
            try data.write(to: media, options: .atomic)
            if let source { try files.removeItem(at: source) }
        }
        return (recording(entry, in: folder), true)
    }

    private func entryURL(in folder: URL) -> URL {
        folder.appendingPathComponent("metadata.json")
    }

    private func readEntry(in folder: URL) throws -> Entry {
        let entry = try JSONDecoder().decode(Entry.self, from: Data(contentsOf: entryURL(in: folder)))
        guard (1...255).contains(entry.metadata.trackCount),
              (0..<entry.metadata.trackCount).contains(entry.metadata.defaultTrack) else {
            throw PlayerFailure("Invalid library track metadata")
        }
        return entry
    }

    private func recording(_ entry: Entry, in folder: URL) -> Recording {
        let url = folder.appendingPathComponent("music")
        let available = (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        return Recording(id: folder.lastPathComponent, fileName: entry.fileName,
                         metadata: entry.metadata, url: url, available: available)
    }
}
