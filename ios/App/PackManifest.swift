import Foundation

struct PackManifest: Codable, Equatable {
    struct File: Codable, Equatable {
        let path, sha256, source_region, source, rights: String
    }
    struct Track: Codable, Equatable, Identifiable {
        let id, title, file: String
        let index: Int
        var playerIndex: Int { index - 1 }
    }
    struct Soundtrack: Codable, Equatable, Identifiable {
        let id, title: String
        let tracks: [Track]
    }
    struct Game: Codable, Equatable, Identifiable {
        let id, title, release_region: String
        let soundtracks: [Soundtrack]
    }
    let schema_version, revision: Int
    let collection_id: String
    let games: [Game]
    var files: [File]

    static func validID(_ value: String) -> Bool {
        let bytes = value.utf8
        guard let first = bytes.first, (97...122).contains(first), bytes.count <= 64 else { return false }
        return bytes.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
    }

    static func decode(_ data: Data) throws -> Self {
        var grammar = ManifestGrammar(data)
        try grammar.check()
        var manifest = try JSONDecoder().decode(Self.self, from: data)
        // Inventory is a set. Catalog arrays carry display order.
        manifest.files.sort { $0.path < $1.path }
        return manifest
    }

    private static func label(_ s: String) -> Bool {
        s.unicodeScalars.count <= 256 && s.unicodeScalars.contains { !$0.properties.isWhitespace }
    }

    private static func region(_ s: String) -> Bool {
        s == "world" || s == "unknown" || (s.utf8.count == 2 && s.utf8.allSatisfy { (65...90).contains($0) })
    }

    func validate(in archive: StoredArchive) throws -> [String: MusicMetadata] {
        guard schema_version == 1 else { throw PlayerFailure("Unsupported package schema version") }
        guard Self.validID(collection_id), (1...2147483647).contains(revision), !games.isEmpty,
              !files.isEmpty, files.count <= 255, archive.names.count == files.count + 1 else {
            throw PlayerFailure("Invalid collection identity, revision or inventory")
        }
        var metadata: [String: MusicMetadata] = [:]
        for file in files {
            guard metadata[file.path] == nil, StoredArchive.musicPath(file.path),
                  Self.region(file.source_region), Self.label(file.source), Self.label(file.rights),
                  let payload = archive[file.path], Recording.contentID(payload) == file.sha256 else {
                throw PlayerFailure("Package inventory or payload checksum is invalid")
            }
            let ext = String(file.path.suffix(3))
            if ext == "nsf", payload.count <= 5 || payload[5] != 1 {
                throw PlayerFailure("Package v1 requires an NSF v1 header")
            }
            if ext == "vgm" {
                try payload.withUnsafeBytes { buffer in
                    if let error = cr_check_pack_vgm(buffer.bindMemory(to: UInt8.self).baseAddress, buffer.count) {
                        throw PlayerFailure(String(cString: error))
                    }
                }
            }
            // The native inspector enforces the v1 NSF/SPC profile and decoder bounds.
            let info = try Playback.inspect(payload)
            guard info.format.rawValue.lowercased() == ext else { throw PlayerFailure("Payload format mismatch") }
            metadata[file.path] = info
        }
        var ids = Set<String>(), referenced = Set<String>()
        func entity(_ id: String, _ title: String) throws {
            guard Self.validID(id), Self.label(title), ids.insert(id).inserted else {
                throw PlayerFailure("Invalid or repeated catalog identity or title")
            }
        }
        for game in games {
            try entity(game.id, game.title)
            guard Self.region(game.release_region), !game.soundtracks.isEmpty else { throw PlayerFailure("Invalid game") }
            for disc in game.soundtracks {
                try entity(disc.id, disc.title)
                guard !disc.tracks.isEmpty else { throw PlayerFailure("Empty soundtrack") }
                for track in disc.tracks {
                    try entity(track.id, track.title)
                    guard let count = metadata[track.file]?.trackCount, track.index >= 1, track.index <= count else {
                        throw PlayerFailure("Track references an unknown file or subsong")
                    }
                    referenced.insert(track.file)
                }
            }
        }
        guard referenced.count == files.count else { throw PlayerFailure("Unreferenced package payload") }
        return metadata
    }

    var entityKinds: [String: String] {
        var kinds: [String: String] = [:]
        for game in games {
            kinds[game.id] = "game"
            for disc in game.soundtracks {
                kinds[disc.id] = "soundtrack"
                for track in disc.tracks { kinds[track.id] = "track" }
            }
        }
        return kinds
    }
}

// JSONDecoder supplies the typed values but discards duplicate and unknown
// keys and can coerce numeric spellings. Check the closed v1 grammar first.
// Recursion follows the fixed schema, never the depth of untrusted JSON.
private struct ManifestGrammar {
    private static let fields: [String: Set<String>] = [
        "root": ["schema_version", "collection_id", "revision", "games", "files"],
        "games": ["id", "title", "release_region", "soundtracks"],
        "soundtracks": ["id", "title", "tracks"],
        "tracks": ["id", "title", "file", "index"],
        "files": ["path", "sha256", "source_region", "source", "rights"]
    ]
    let bytes: [UInt8]
    var pos = 0
    let invalid = PlayerFailure("Manifest must match the cirruspack v1 JSON schema")
    init(_ data: Data) { bytes = Array(data) }

    mutating func check() throws {
        guard String(bytes: bytes, encoding: .utf8) != nil else { throw invalid }
        try object("root")
        whitespace()
        guard pos == bytes.count else { throw invalid }
    }

    mutating func whitespace() {
        while pos < bytes.count {
            switch bytes[pos] {
            case 9, 10, 13, 32: pos += 1
            default: return
            }
        }
    }

    mutating func take(_ byte: UInt8) -> Bool {
        whitespace()
        guard pos < bytes.count, bytes[pos] == byte else { return false }
        pos += 1
        return true
    }

    mutating func string() throws -> Range<Int> {
        guard take(34) else { throw invalid }
        let start = pos - 1
        while pos < bytes.count {
            let byte = bytes[pos]
            pos += 1
            if byte == 34 { return start..<pos }
            if byte < 32 { throw invalid }
            if byte == 92 { pos += 1 } // JSONDecoder validates escapes.
        }
        throw invalid
    }

    mutating func object(_ type: String) throws {
        guard take(123), var missing = Self.fields[type] else { throw invalid }
        repeat {
            let keyRange = try string()
            // The longest v1 key fits even when every ASCII scalar is escaped.
            guard keyRange.count <= 100 else { throw invalid }
            let key = try JSONDecoder().decode(String.self, from: Data(bytes[keyRange]))
            guard missing.remove(key) != nil, take(58) else { throw invalid }
            if Self.fields[key] != nil {
                guard take(91) else { throw invalid }
                repeat { try object(key) } while take(44)
                guard take(93) else { throw invalid }
            } else if ["schema_version", "revision", "index"].contains(key) {
                whitespace()
                guard pos < bytes.count, (49...57).contains(bytes[pos]) else { throw invalid }
                repeat { pos += 1 } while pos < bytes.count && (48...57).contains(bytes[pos])
            } else {
                _ = try string()
            }
        } while take(44)
        guard missing.isEmpty, take(125) else { throw invalid }
    }
}
