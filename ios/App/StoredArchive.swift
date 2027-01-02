import Foundation

// The v1 envelope allows stored members only. Directory order may differ from
// local order. Validate all extents before reading or checksumming member data.
struct StoredArchive {
    static let imagePaths = ["artwork/console.png", "artwork/console.jpg"]
    static let limit = 256 << 20
    private var directoryBytes = 0
    func enforceVersion(_ version: Int) throws {
        guard (1...3).contains(version) else { throw PlayerFailure("Unsupported package schema version") }
        if version < 3 && (members.count > 2049 || !names.isDisjoint(with: Self.imagePaths)) {
            throw PlayerFailure("Unexpected artwork or excess archive members")
        }
        if version == 1 {
            guard bytes.count <= 32 << 20, directoryBytes <= 128 << 10, members.count <= 256,
                  (members["manifest.json"]?.count ?? 0) <= 1 << 20,
                  !members.keys.contains(where: { $0.hasSuffix(".nsfe") }) else {
                throw PlayerFailure("Package exceeds the v1 envelope")
            }
        }
    }
    var payloadBytes: Int { members.filter { $0.key != "manifest.json" }.values.reduce(0) { $0 + $1.count } }
    private let bytes: Data
    private var members: [String: Range<Int>] = [:]
    var names: Set<String> { Set(members.keys) }

    subscript(name: String) -> Data? {
        members[name].map { bytes.subdata(in: $0) }
    }

    static func musicPath(_ name: String) -> Bool {
        guard name.hasPrefix("music/") else { return false }
        let parts = name.dropFirst(6).split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 2 && PackManifest.validID(String(parts[0]))
            && ["nsf", "nsfe", "spc", "vgm"].contains(String(parts[1]))
    }

    init(_ data: Data) throws {
        let invalid = PlayerFailure("Invalid or unsupported cirruspack ZIP envelope")
        guard data.count >= 22, data.count <= Self.limit else { throw invalid }
        bytes = data
        // Index a rebased buffer, including when callers supply a Data slice.
        try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let b = raw.bindMemory(to: UInt8.self)
            func u16(_ i: Int) -> Int { Int(b[i]) | Int(b[i + 1]) << 8 }
            func u32(_ i: Int) -> Int { u16(i) | u16(i + 2) << 16 }
            func extras(_ range: Range<Int>) throws {
                var i = range.lowerBound
                while i < range.upperBound {
                    guard i + 4 <= range.upperBound, u16(i) != 1 else { throw invalid }
                    i += 4 + u16(i + 2)
                    guard i <= range.upperBound else { throw invalid }
                }
            }

            let end = b.count - 22
            let count = u16(end + 10), directory = u32(end + 16)
            guard u32(end) == 0x06054b50, u32(end + 4) == 0, u16(end + 20) == 0,
                  (1...2050).contains(count), u16(end + 8) == count,
                  u32(end + 12) <= 512 << 10, directory + u32(end + 12) == end else { throw invalid }

            directoryBytes = u32(end + 12)
            var extents: [Range<Int>] = []
            var checksums: [(Range<Int>, Int)] = []
            var pos = directory, total = 0
            for _ in 0..<count {
                guard pos + 46 <= end, u32(pos) == 0x02014b50 else { throw invalid }
                let flags = u16(pos + 8), crc = u32(pos + 16), size = u32(pos + 20)
                let nameStart = pos + 46, nameEnd = nameStart + u16(pos + 28)
                let extraEnd = nameEnd + u16(pos + 30), next = extraEnd + u16(pos + 32)
                let attributes = u32(pos + 38), kind = (attributes >> 28) & 15
                guard next <= end, flags & ~0x808 == 0, u16(pos + 10) == 0,
                      u16(pos + 34) == 0, u32(pos + 24) == size,
                      attributes & 0x18 == 0, kind == 0 || kind == 8,
                      let name = String(bytes: b[nameStart..<nameEnd], encoding: .ascii),
                      members[name] == nil, name == "manifest.json" || Self.musicPath(name) || Self.imagePaths.contains(name),
                      size <= (name == "manifest.json" ? 16 << 20 : Self.imagePaths.contains(name) ? 12 << 20 : 8 << 20) else { throw invalid }
                try extras(nameEnd..<extraEnd)
                total += size
                guard total <= Self.limit else { throw invalid }

                let local = u32(pos + 42)
                guard local + 30 <= directory, u32(local) == 0x04034b50,
                      b[local + 4..<local + 14].elementsEqual(b[pos + 6..<pos + 16]),
                      u16(local + 26) == nameEnd - nameStart else { throw invalid }
                let localName = local + 30, localExtra = localName + u16(local + 26)
                let payload = localExtra + u16(local + 28), payloadEnd = payload + size
                guard payloadEnd <= directory,
                      b[localName..<localExtra].elementsEqual(b[nameStart..<nameEnd]) else { throw invalid }
                try extras(localExtra..<payload)
                let descriptor = flags & 8 != 0
                for offset in [14, 18, 22] {
                    let value = u32(local + offset)
                    guard value == u32(pos + offset + 2) || (descriptor && value == 0) else { throw invalid }
                }
                var localEnd = payloadEnd
                if descriptor {
                    let expected = b[pos + 16..<pos + 28]
                    if localEnd + 16 <= directory, u32(localEnd) == 0x08074b50,
                       b[localEnd + 4..<localEnd + 16].elementsEqual(expected) {
                        localEnd += 16
                    } else if localEnd + 12 <= directory, b[localEnd..<localEnd + 12].elementsEqual(expected) {
                        localEnd += 12
                    } else { throw invalid }
                }
                extents.append(local..<localEnd)
                checksums.append((payload..<payloadEnd, crc))
                members[name] = data.startIndex + payload..<data.startIndex + payloadEnd
                pos = next
            }
            guard pos == end else { throw invalid }
            var cursor = 0
            for extent in extents.sorted(by: { $0.lowerBound < $1.lowerBound }) {
                guard extent.lowerBound == cursor else { throw invalid }
                cursor = extent.upperBound
            }
            guard cursor == directory else { throw invalid }
            for (range, expected) in checksums {
                let start = b.baseAddress!.advanced(by: range.lowerBound)
                guard crc32(0, start, UInt32(range.count)) == UInt(expected) else {
                    throw PlayerFailure("Package member failed ZIP CRC verification")
                }
            }
        }
    }
}
