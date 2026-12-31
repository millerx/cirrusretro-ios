import Foundation

struct PackManifest: Codable, Equatable {
    struct File: Codable, Equatable {
        let path, sha256, source_region, source, rights: String
    }
    struct Track: Codable, Equatable, Identifiable {
        let id, title, file: String
        let index: Int
        var composer: String?
        var duration_ms, fade_ms: Int?
        var sound_effect: Bool?
        var playerIndex: Int { index - 1 }
    }
    struct Soundtrack: Codable, Equatable, Identifiable {
        let id, title: String
        let tracks: [Track]
        var attribution: String?
    }
    struct Game: Codable, Equatable, Identifiable {
        let id, title, release_region: String
        let soundtracks: [Soundtrack]
        var original_license, release_type, cover: String?
    }
    let schema_version, revision: Int
    let collection_id: String
    let games: [Game]
    var files: [File]
    var console: String?
    var console_image: ConsoleImage?
    var box_art: BoxArt?
    var usesNativeCatalog: Bool { schema_version == 2 || schema_version == 3 }

    static func validID(_ value: String) -> Bool {
        let bytes = value.utf8
        guard let first = bytes.first, (97...122).contains(first), bytes.count <= 64 else { return false }
        return bytes.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
    }

    static func decode(_ data: Data) throws -> Self {
        try data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            guard String(bytes: bytes, encoding: .utf8) != nil else { throw PlayerFailure("Invalid manifest UTF-8") }
            var grammar = ManifestGrammar(bytes: bytes)
            try grammar.check()
        }
        var manifest = try JSONDecoder().decode(Self.self, from: data)
        // Inventory is a set. Catalog arrays carry display order.
        manifest.files.sort { $0.path < $1.path }
        return manifest
    }

    static func label(_ s: String) -> Bool {
        s.unicodeScalars.count <= 256 && s.unicodeScalars.contains { !$0.properties.isWhitespace }
    }

    private static func region(_ s: String) -> Bool {
        s == "world" || s == "unknown" || (s.utf8.count == 2 && s.utf8.allSatisfy { (65...90).contains($0) })
    }

    func validate(in archive: StoredArchive, checkCancellation: () throws -> Void = {}) throws -> [String: MusicMetadata] {
        try archive.enforceVersion(schema_version)
        let v2 = usesNativeCatalog
        guard Self.validID(collection_id), (1...2147483647).contains(revision), !games.isEmpty,
              !files.isEmpty, files.count <= (v2 ? 2048 : 255), archive.names.count == files.count + (console_image == nil ? 1 : 2) else {
            throw PlayerFailure("Invalid collection identity, revision or inventory")
        }
        if schema_version == 3 {
            try checkCancellation()
            try validateArtwork(archive)
        }
        var metadata: [String: MusicMetadata] = [:]
        for file in files {
            try checkCancellation()
            guard metadata[file.path] == nil, StoredArchive.musicPath(file.path),
                  Self.region(file.source_region), Self.label(file.source), Self.label(file.rights),
                  let payload = archive[file.path], Recording.contentID(payload) == file.sha256 else {
                throw PlayerFailure("Package inventory or payload checksum is invalid")
            }
            let ext = String(file.path.split(separator: ".").last ?? "")
            if !v2, ext == "nsf", payload.count <= 5 || payload[5] != 1 {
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
            var info = try MusicMetadata.inspect(payload, selectDefault: !v2)
            guard info.format.rawValue.lowercased() == ext else { throw PlayerFailure("Payload format mismatch") }
            if v2 { info.packageNES = try PackageNES(payload, metadata: info) }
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
        if v2 { try validateV2(metadata) }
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
// keys and can coerce numeric spellings. Check the closed versioned grammar first.
// Recursion follows the fixed schema, never the depth of untrusted JSON.
private struct ManifestGrammar {
    private static let fields: [String: Set<String>] = [
        "root": ["schema_version", "collection_id", "revision", "games", "files"],
        "games": ["id", "title", "release_region", "soundtracks"],
        "soundtracks": ["id", "title", "tracks"],
        "tracks": ["id", "title", "file", "index"],
        "files": ["path", "sha256", "source_region", "source", "rights"],
        "console_image": ["path", "media_type", "sha256", "credit"],
        "credit": ["title", "author", "source", "license", "changes"],
        "box_art": ["base_url", "access", "provider", "rights"],
        "index": ["as_of", "sha256"]
    ]
    private static let additions: [String: Set<String>] = [
        "root": ["console"], "games": ["original_license", "release_type"],
        "soundtracks": ["attribution"], "tracks": ["composer", "duration_ms", "fade_ms", "sound_effect"]
    ]
    private static let artwork: [String: Set<String>] = [
        "root": ["console_image", "box_art"], "games": ["cover"],
        "credit": ["license_url"], "box_art": ["index"]
    ]
    var usesV3 = false
    let bytes: UnsafeBufferPointer<UInt8>
    var pos = 0
    var version = 0
    var usesV2 = false
    var counts: [String: Int] = [:]
    let invalid = PlayerFailure("Invalid cirruspack manifest grammar or resource limit")

    mutating func check() throws {
        try object("root")
        whitespace()
        guard pos == bytes.count, [1, 2, 3].contains(version), !usesV3 || version == 3 else { throw invalid }
        if version == 1 {
            guard !usesV2, bytes.count <= 1 << 20 else { throw invalid }
        } else {
            guard hasConsole, counts.allSatisfy({ $0.value <= ($0.key == "tracks" ? 65536 : 2048) }) else { throw invalid }
        }
    }

    var hasConsole = false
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
        guard take(123), let required = Self.fields[type] else { throw invalid }
        var seen = Set<String>()
        repeat {
            let keyRange = try string()
            guard keyRange.count <= 100 else { throw invalid }
            let raw = bytes[keyRange.dropFirst().dropLast()]
            let key = raw.contains(92) ? try JSONDecoder().decode(String.self, from: Data(bytes[keyRange]))
                : String(decoding: raw, as: UTF8.self)
            let additional = Self.additions[type]?.contains(key) == true
            let art = Self.artwork[type]?.contains(key) == true
            if art { usesV3 = true }
            guard (required.contains(key) || additional || art), seen.insert(key).inserted, take(58) else { throw invalid }
            if additional { usesV2 = true }
            if ["console_image", "credit", "box_art"].contains(key) || (type == "box_art" && key == "index") {
                try object(key)
            } else if ["games", "files", "soundtracks", "tracks"].contains(key) {
                guard take(91) else { throw invalid }
                repeat {
                    counts[key, default: 0] += 1
                    // Even if schema_version comes last, v1 cannot fit more
                    // records than this within its one-MiB manifest.
                    guard counts[key, default: 0] <= 65536 else { throw invalid }
                    try object(key)
                } while take(44)
                guard take(93) else { throw invalid }
            } else if ["schema_version", "revision", "index", "duration_ms", "fade_ms"].contains(key) {
                whitespace()
                let start = pos
                if pos < bytes.count && bytes[pos] == 45 { pos += 1 }
                guard pos < bytes.count, (48...57).contains(bytes[pos]) else { throw invalid }
                repeat { pos += 1 } while pos < bytes.count && (48...57).contains(bytes[pos])
                if key == "schema_version" { version = Int(String(decoding: bytes[start..<pos], as: UTF8.self)) ?? 0 }
            } else if key == "sound_effect" {
                whitespace()
                if bytes[pos...].starts(with: "true".utf8) { pos += 4 }
                else if bytes[pos...].starts(with: "false".utf8) { pos += 5 }
                else { throw invalid }
            } else {
                if key == "console" { hasConsole = true }
                let range = try string()
                guard range.count <= 3074 else { throw invalid } // 256 escaped surrogate pairs
            }
        } while take(44)
        guard required.isSubset(of: seen), take(125) else { throw invalid }
    }
}
