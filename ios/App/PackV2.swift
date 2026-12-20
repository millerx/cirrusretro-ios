import Foundation
import CryptoKit

// The core already validated the native layout. Keep package-only evidence
// separate from the individual import's deduplicated display order.
struct PackageNES: Codable {
    var playlist: [Int]?
    var authors: [String] = []
    var bodies: [Int] = []
    var fades: [Int] = []
    var program: String?

    init?(_ bytes: Data, metadata: MusicMetadata) throws {
        guard metadata.format == .nsf || metadata.format == .nsfe else { return nil }
        var settings = Data(repeating: 0, count: 22)
        var rom: Data.SubSequence
        if metadata.format == .nsf {
            let declared = Int(bytes[125]) + Int(bytes[126]) * 256 + Int(bytes[127]) * 65536
            guard bytes[122] <= 3, bytes[124] == 0, declared == 0 || declared == bytes.count - 128 else {
                throw PlayerFailure("Unsupported NSF region, extension or declared length")
            }
            settings[0..<6] = bytes[8..<14]
            settings[6..<8] = bytes[110..<112]
            settings[8..<10] = bytes[120..<122]
            settings[10..<18] = bytes[112..<120]
            settings[18] = bytes[122]
            settings[20] = bytes[6]
            settings[21] = bytes[112..<120].contains(where: { $0 != 0 }) ? 1 : 0
            rom = bytes[128...]
        } else {
            var chunks: [UInt32: Range<Int>] = [:]
            var comparable = true
            var pos = 4
            var programRange: Range<Int>?
            while pos + 8 <= bytes.count {
                let length = Int(bytes.le32(pos))
                let id = bytes.le32(pos + 4)
                let name = String(decoding: bytes[pos+4..<pos+8], as: UTF8.self)
                pos += 8
                guard length <= bytes.count - pos else { throw PlayerFailure("Truncated NSFe chunk") }
                let range = pos..<(pos + length)
                pos += length
                guard chunks.count < 4096, chunks.updateValue(range, forKey: id) == nil else {
                    throw PlayerFailure("Excessive or duplicate NSFe chunks")
                }
                switch name {
                case "INFO":
                    let start = range.lowerBound
                    settings[0..<6] = bytes[start..<start+6]
                    settings[18..<21] = bytes[start+6..<start+9]
                case "BANK":
                    settings[10..<10+length] = bytes[range]
                    settings[21] = 1
                case "DATA": programRange = range
                case "plst": playlist = bytes[range].map(Int.init)
                case "time", "fade":
                    let values = stride(from: range.lowerBound, to: range.upperBound, by: 4)
                        .prefix(metadata.trackCount).map { Int(Int32(bitPattern: bytes.le32($0))) }
                    if name == "time" { bodies = values } else { fades = values }
                case "taut":
                    guard chunks[0x4f464e49] != nil else { throw PlayerFailure("NSFe authors precede INFO") }
                    var start = range.lowerBound
                    while start < range.upperBound {
                        guard let end = bytes[start..<range.upperBound].firstIndex(of: 0) else {
                            throw PlayerFailure("Unterminated NSFe track author")
                        }
                        if authors.count < metadata.trackCount {
                            guard end - start <= 4096 else { throw PlayerFailure("NSFe track author too long") }
                            authors.append(MusicMetadata.decode(bytes[start..<end]))
                        }
                        start = end + 1
                    }
                case "auth", "tlbl", "psfx", "text", "NEND": break
                default: comparable = false
                }
                if name == "NEND" { break } // core checked the optional second empty terminator
            }
            guard comparable, let programRange else { return }
            rom = bytes[programRange]
        }
        var digest = SHA256()
        digest.update(data: Data("cirrus-nes-program-v1\0".utf8))
        digest.update(data: settings)
        digest.update(data: rom)
        program = digest.finalize().map { String(format: "%02x", $0) }.joined()
    }

    func timing(for track: PackManifest.Track) -> cr_track_timing {
        let index = track.playerIndex
        func frames(_ native: [Int], _ package: Int?, _ fallback: Int) -> UInt64 {
            let ms = native.indices.contains(index) ? native[index] : (package ?? -1)
            return (UInt64(ms < 0 ? fallback : ms) * UInt64(CR_MUSIC_RATE) + 500) / 1000
        }
        return cr_track_timing(kind: CR_TIMING_FINITE, body_frames: frames(bodies, track.duration_ms, 180000),
                               loop_frames: 0, fade_frames: frames(fades, track.fade_ms, 5000))
    }
}

private extension Data {
    func le32(_ index: Int) -> UInt32 {
        withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: index, as: UInt32.self)) }
    }
}

extension MusicMetadata.Format {
    var console: String {
        switch self {
        case .nsf, .nsfe: return "nes"
        case .spc: return "snes"
        case .vgm: return "genesis"
        }
    }
}

extension PackManifest {
    func validateV2(_ metadata: [String: MusicMetadata]) throws {
        guard metadata.values.allSatisfy({ $0.format.console == console }),
              Set(files.map(\.sha256)).count == files.count else {
            throw PlayerFailure("Collection console mismatch or duplicate payload hash")
        }
        var owners: [String: String] = [:]
        var visited: [String: Set<Int>] = [:]
        var positions = 0
        for game in games {
            guard game.original_license.map({ ["licensed", "unlicensed"].contains($0) }) ?? true,
                  game.release_type.map({ ["commercial", "noncommercial"].contains($0) }) ?? true else {
                throw PlayerFailure("Unknown release classification")
            }
            for disc in game.soundtracks {
                guard disc.attribution.map(Self.label) ?? true else { throw PlayerFailure("Invalid attribution") }
                for track in disc.tracks {
                    guard let info = metadata[track.file], track.composer.map(Self.label) ?? true,
                          visited[track.file, default: []].insert(track.index).inserted else {
                        throw PlayerFailure("Invalid or repeated native selection")
                    }
                    if owners[track.file] == nil {
                        owners[track.file] = disc.id
                        positions += info.packageNES?.playlist?.count ?? info.trackCount
                    }
                    guard owners[track.file] == disc.id, positions <= 65536,
                          !(track.sound_effect == false && info.soundEffects?.contains(track.playerIndex) == true) else {
                        throw PlayerFailure("Invalid soundtrack, playlist size or effect classification")
                    }
                    func valid(_ value: Int?, _ entries: [Int]?) -> Bool {
                        guard let value else { return true }
                        return info.format.console == "nes" && (-1...3600000).contains(value)
                            && track.playerIndex >= (entries?.count ?? 0)
                    }
                    guard valid(track.duration_ms, info.packageNES?.bodies), valid(track.fade_ms, info.packageNES?.fades) else {
                        throw PlayerFailure("Invalid or conflicting track timing")
                    }
                }
            }
        }
        guard metadata.allSatisfy({ visited[$0.key]?.count == $0.value.trackCount }) else {
            throw PlayerFailure("Missing native track")
        }
    }

    func checkBindings(from old: InstalledCollection, metadata: [String: MusicMetadata],
                       predecessorProgram: (File) throws -> String?) throws {
        guard schema_version >= old.manifest.schema_version else { throw PlayerFailure("Package schema downgrade") }
        guard schema_version == 2 else { return }
        guard old.metadata.values.allSatisfy({ $0.format.console == console }) else {
            throw PlayerFailure("Predecessor contains a different console")
        }
        let inventory = Dictionary(uniqueKeysWithValues: files.map { ($0.path, $0.sha256) })
        let previous = Dictionary(uniqueKeysWithValues: old.manifest.files.map { ($0.path, $0) })
        var byID: [String: Track] = [:]
        var byPath: [String: [Int: String]] = [:], byHash: [String: [Int: String]] = [:]
        for game in games {
            for disc in game.soundtracks {
                for track in disc.tracks {
                    byID[track.id] = track
                    byPath[track.file, default: [:]][track.index] = track.id
                    byHash[inventory[track.file]!, default: [:]][track.index] = track.id
                }
            }
        }
        var checked = Set<String>()
        for game in old.manifest.games {
            for disc in game.soundtracks {
                for track in disc.tracks {
                    guard let file = previous[track.file] else { throw PlayerFailure("Missing predecessor inventory") }
                    for id in [byPath[track.file]?[track.index], byHash[file.sha256]?[track.index]].compactMap({ $0 }) {
                        guard id == track.id else { throw PlayerFailure("A retained selection changed identity") }
                    }
                    if let next = byID[track.id] {
                        guard next.index == track.index else { throw PlayerFailure("A retained track changed native index") }
                        if inventory[next.file] != file.sha256 {
                            guard track.file == next.file else { throw PlayerFailure("Unverified replacement program") }
                            if checked.insert(next.file).inserted {
                                guard let signature = metadata[next.file]?.packageNES?.program,
                                      try predecessorProgram(file) == signature else {
                                    throw PlayerFailure("Unverified replacement program")
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

extension PackManifest.Soundtrack {
    func listeningOrder(metadata: [String: MusicMetadata]) -> [PackManifest.Track] {
        var paths: [String] = []
        var rows: [String: [Int: PackManifest.Track]] = [:]
        for track in tracks {
            if rows[track.file] == nil { paths.append(track.file) }
            rows[track.file, default: [:]][track.playerIndex] = track
        }
        return paths.flatMap { path -> [PackManifest.Track] in
            guard let info = metadata[path], let native = rows[path] else { return [] }
            return (info.packageNES?.playlist ?? Array(0..<info.trackCount)).compactMap { index in
                guard let track = native[index], track.sound_effect != true,
                      info.soundEffects?.contains(index) != true else { return nil }
                return track
            }
        }
    }
}
