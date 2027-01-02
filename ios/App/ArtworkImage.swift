import Foundation
import ImageIO

// Import, disk reads and remote responses share one serial decoder. Never
// send metadata (including compressed ICC profiles or EXIF) to ImageIO.
enum ArtworkImage {
    enum Kind { case png, jpeg, cover, remoteJPEG, cached }
    // These descriptions contain only local labels and bounded integers.
    // No source text, image bytes or metadata survive in a rejection.
    struct Rejection: LocalizedError, Equatable {
        let detail: String
        fileprivate init(_ detail: String) { self.detail = detail }
        var errorDescription: String? { "Invalid or oversized artwork. " + detail }
    }

    static let invalid = Rejection("Invalid image data.")
    private static let decoder = DispatchQueue(label: "CirrusRetro.images", qos: .utility)

    static func decode(_ bytes: Data, kind: Kind) throws -> CGImage {
        try decoder.sync {
            try autoreleasepool {
                let game = kind == .cover || kind == .remoteJPEG || kind == .cached
                guard bytes.count <= (game ? 4 : 12) << 20 else { throw Rejection("Encoded size limit exceeded.") }
                let clean = try bytes.withUnsafeBytes { raw in
                    let b = raw.bindMemory(to: UInt8.self)
                    if kind == .jpeg || kind == .remoteJPEG { return try jpeg(b, game: game) }
                    return try png(b, game: game, cached: kind == .cached)
                }
                guard let source = CGImageSourceCreateWithData(clean as CFData, nil),
                      CGImageSourceGetCount(source) == 1,
                      CGImageSourceGetStatus(source) == .statusComplete else { throw Rejection("ImageIO rejected the image source.") }
                let options: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceShouldCacheImmediately: true,
                    kCGImageSourceThumbnailMaxPixelSize: game ? 512 : 384
                ]
                guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
                      CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete,
                      max(image.width, image.height) <= (game ? 512 : 384) else { throw Rejection("ImageIO thumbnail decode failed.") }
                return image
            }
        }
    }

    static func encode(_ image: CGImage) throws -> Data {
        let result = NSMutableData()
        guard let out = CGImageDestinationCreateWithData(result, "public.png" as CFString, 1, nil) else { throw invalid }
        CGImageDestinationAddImage(out, image, nil)
        guard CGImageDestinationFinalize(out) else { throw invalid }
        return result as Data
    }

    private typealias Bytes = UnsafeBufferPointer<UInt8>

    private static func dimensions(_ w: Int, _ h: Int, game: Bool = false) throws {
        guard w > 0, h > 0, max(w, h) <= (game ? 3072 : 6000),
              w * h <= (game ? 8_000_000 : 17_000_000) else { throw Rejection("Invalid dimensions or pixel count (\(w) × \(h)).") }
    }

    private static func png(_ b: Bytes, game: Bool, cached: Bool) throws -> Data {
        func int(_ p: Int) -> Int { (0..<4).reduce(0) { ($0 << 8) | Int(b[p+$1]) } }
        guard b.starts(with: [137,80,78,71,13,10,26,10]) else { throw Rejection("PNG signature missing.") }
        var result = Data(b.prefix(8))
        var p = 8, w = 0, h = 0, depth = 0, color = 0, palette = 0
        var interlaced = false
        var seen = Set<String>(), idat = [Range<Int>]()
        var metadata = 0, ended = false
        for chunk in 0..<4096 {
            guard b.count - p >= 12 else { throw invalid }
            let length = int(p), start = p + 8, end = start + length
            guard end + 4 <= b.count,
                  crc32(0, b.baseAddress! + p + 4, UInt32(4 + length)) == int(end),
                  let name = String(bytes: b[p+4..<start], encoding: .ascii),
                  (chunk == 0) == (name == "IHDR") else { throw invalid }
            var keep = true
            switch name {
            case "IHDR":
                guard length == 13 else { throw invalid }
                w = int(start)
                h = int(start + 4)
                try dimensions(w, h, game: game)
                depth = Int(b[start+8])
                color = Int(b[start+9])
                interlaced = b[start+12] == 1
                let allowed = [0:[1,2,4,8,16], 2:[8,16], 3:[1,2,4,8], 4:[8,16], 6:[8,16]]
                guard allowed[color]?.contains(depth) == true, b[start+10] == 0, b[start+11] == 0,
                      b[start+12] <= 1, !cached || max(w,h) <= 512,
                      game || (!interlaced && depth == 8 && [2,6].contains(color)) else { throw invalid }
            case "PLTE":
                guard game, idat.isEmpty, palette == 0, !seen.contains("tRNS"), [2,3,6].contains(color),
                      (3...768).contains(length), length % 3 == 0 else { throw invalid }
                palette = length / 3
                guard color != 3 || palette <= 1 << depth else { throw invalid }
            case "tRNS":
                guard game, idat.isEmpty, seen.insert(name).inserted,
                      (color == 3 && length > 0 && length <= palette) ||
                      (color == 0 && length == 2) || (color == 2 && length == 6) else { throw invalid }
            case "IDAT":
                guard !ended, color != 3 || palette > 0 else { throw invalid }
                idat.append(start..<end)
            case "IEND":
                guard length == 0, end + 4 == b.count, !idat.isEmpty else { throw invalid }
                let channels = [1,0,3,1,2,0,4][color]
                try verifyRaster(b, idat, w, h, channels * depth, interlaced, color == 3 ? palette : 0)
                result.append(contentsOf: b[p..<end+4])
                return result
            default:
                metadata += length
                let common = ["pHYs","iCCP","cHRM","sRGB","gAMA"].contains(name)
                if game {
                    guard metadata <= 512 << 10, common || ["bKGD","tIME","sBIT","hIST","tEXt","zTXt","iTXt","eXIf","cICP"].contains(name) else { throw invalid }
                    if !idat.isEmpty { ended = true }
                } else {
                    guard common, idat.isEmpty, seen.insert(name).inserted else { throw invalid }
                }
                keep = false
            }
            if keep { result.append(contentsOf: b[p..<end+4]) }
            p = end + 4
        }
        throw invalid
    }

    // ImageIO may display partial streams. Inflate to the exact pass/row
    // lengths first, including Adler-32 and end-of-input, using two rows.
    private static func verifyRaster(_ b: Bytes, _ chunks: [Range<Int>], _ w: Int, _ h: Int,
                                     _ bits: Int, _ interlaced: Bool, _ palette: Int) throws {
        var z = z_stream()
        guard inflateInit_(&z, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { throw invalid }
        defer { inflateEnd(&z) }
        var cursor = 0, status = Z_OK
        let size = 1 + (w * bits + 7) / 8
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: size)
        defer { buffer.deallocate() }
        func read(_ count: Int) throws -> Int {
            z.next_out = buffer
            z.avail_out = UInt32(count)
            while z.avail_out > 0 && status != Z_STREAM_END {
                while z.avail_in == 0 && cursor < chunks.count {
                    let range = chunks[cursor]
                    cursor += 1
                    z.next_in = UnsafeMutablePointer(mutating: b.baseAddress! + range.lowerBound)
                    z.avail_in = UInt32(range.count)
                }
                status = inflate(&z, Z_NO_FLUSH)
                guard status == Z_OK || status == Z_STREAM_END else { throw invalid }
            }
            return count - Int(z.avail_out)
        }
        let passes = interlaced ? [(0,0,8,8),(4,0,8,8),(0,4,4,8),(2,0,4,4),(0,2,2,4),(1,0,2,2),(0,1,1,2)] : [(0,0,1,1)]
        for (x,y,dx,dy) in passes where x < w && y < h {
            let width = (w - x + dx - 1) / dx
            let length = 1 + (width * bits + 7) / 8
            var previous = [UInt8](repeating: 0, count: length)
            for _ in stride(from: y, to: h, by: dy) {
                guard try read(length) == length, buffer[0] <= 4 else { throw invalid }
                // A partial palette can have out-of-range indices even in
                // a perfectly framed PNG. Reconstruct packed samples.
                if palette == 0 || palette == 1 << bits { continue }
                var left = 0, corner = 0
                for i in 1..<length {
                    let up = Int(previous[i])
                    let prediction: Int
                    switch buffer[0] {
                    case 0: prediction = 0
                    case 1: prediction = left
                    case 2: prediction = up
                    case 3: prediction = (left + up) / 2
                    default:
                        let a = abs(up-corner), c = abs(left+up-2*corner), d = abs(left-corner)
                        prediction = a <= d && a <= c ? left : d <= c ? up : corner
                    }
                    corner = up
                    left = (prediction + Int(buffer[i])) & 255
                    previous[i] = UInt8(left)
                    for bit in stride(from: 0, to: 8, by: bits) where (i-1)*8 + bit < width*bits {
                        guard (left >> (8-bits-bit)) & ((1 << bits)-1) < palette else { throw invalid }
                    }
                }
            }
        }
        guard try read(1) == 0, status == Z_STREAM_END, z.avail_in == 0,
              chunks[cursor...].allSatisfy(\.isEmpty) else { throw invalid }
    }

    // Walk the baseline entropy stream without allocating a coefficient
    // surface. This also rejects an early EOI that a tolerant decoder fills in.
    private struct Huffman {
        var first = [Int](), limit = [Int](), symbols = [UInt8]()
        init(_ b: Bytes, _ p: inout Int, _ end: Int) throws {
            guard p + 16 <= end else { throw Rejection("Truncated JPEG Huffman table.") }
            var code = 0, count = 0
            for i in 0..<16 {
                first.append(code - count)
                let n = Int(b[p+i])
                count += n
                code += n
                guard code < 2 << i else { throw Rejection("Invalid JPEG Huffman code lengths.") }
                limit.append(code)
                code *= 2
            }
            p += 16
            guard (1...256).contains(count), p + count <= end else { throw Rejection("Invalid JPEG Huffman symbol count.") }
            symbols = Array(b[p..<p+count])
            p += count
        }
    }

    private static func jpeg(_ b: Bytes, game: Bool) throws -> Data {
        func word(_ p: Int) -> Int { Int(b[p]) * 256 + Int(b[p+1]) }
        guard b.count > 4, word(0) == 0xffd8 else { throw Rejection("JPEG start marker missing.") }
        var clean = Data(b.prefix(2))
        var p = 2, rows = 0, cols = 0, restart = 0, metadata = 0
        var frame = [Int:(blocks: Int, quant: Int)]()
        var tables = [Int:Huffman](), quant = Set<Int>()
        for _ in 0..<4096 {
            let start = p
            guard p + 4 <= b.count, b[p] == 255 else { throw Rejection("Missing JPEG header marker at byte \(p).") }
            let marker = b[p+1], end = p + 2 + word(p+2)
            p += 4
            guard p <= end, end <= b.count else { throw Rejection("Invalid JPEG segment length at byte \(start).") }
            switch marker {
            case 0xe0...0xef, 0xfe:
                // COM is opaque header metadata in remote JPEGs only. Use the
                // checked segment length even if its payload looks like EOI.
                guard marker != 0xfe || game else { throw Rejection("JPEG comments are not permitted in console photos.") }
                metadata += end - p
                guard !game || metadata <= 512 << 10 else { throw Rejection("JPEG metadata exceeds 512 KiB.") }
                p = end
                continue
            case 0xdb:
                guard p < end else { throw Rejection("Empty JPEG quantization segment.") }
                while p < end {
                    guard p + 65 <= end, b[p] <= 3, !b[p+1..<p+65].contains(0) else { throw Rejection("Invalid JPEG quantization table.") }
                    quant.insert(Int(b[p]))
                    p += 65
                }
            case 0xc4:
                guard p < end else { throw Rejection("Empty JPEG Huffman segment.") }
                while p < end {
                    let id = Int(b[p])
                    guard [0,1,16,17].contains(id) else { throw Rejection("Unsupported JPEG Huffman table ID \(id).") }
                    p += 1
                    tables[id] = try Huffman(b, &p, end)
                }
            case 0xdd:
                guard end == p + 2 else { throw Rejection("Invalid JPEG restart interval.") }
                restart = word(p)
            case 0xc2: throw Rejection("Progressive JPEG frame (FFC2).")
            case 0xc0:
                guard frame.isEmpty, end == p + 15, b[p] == 8, b[p+5] == 3 else { throw Rejection("Unsupported JPEG frame layout.") }
                let h = word(p+1), w = word(p+3)
                try dimensions(w, h, game: game)
                var mx = 0, my = 0
                for i in stride(from: p+6, to: end, by: 3) {
                    let id = Int(b[i]), x = Int(b[i+1] >> 4), y = Int(b[i+1] & 15)
                    guard frame[id] == nil, (1...4).contains(x), (1...4).contains(y) else { throw Rejection("Invalid JPEG component or sampling factor.") }
                    frame[id] = (x*y, Int(b[i+2]))
                    mx = max(x,mx)
                    my = max(y,my)
                }
                cols = (w + mx*8-1) / (mx*8)
                rows = (h + my*8-1) / (my*8)
            case 0xda:
                guard end == p + 10, b[p] == 3, b[end-3..<end].elementsEqual([0,63,0]) else { throw Rejection("Unsupported JPEG scan layout.") }
                var blocks = [(Huffman,Huffman)]()
                for i in stride(from: p+1, to: p+7, by: 2) {
                    let id = Int(b[i+1])
                    guard let component = frame.removeValue(forKey: Int(b[i])), quant.contains(component.quant),
                          id <= 0x11, id & 15 <= 1, let dc = tables[id >> 4], let ac = tables[16 + (id & 15)] else { throw Rejection("Missing or invalid JPEG scan tables.") }
                    blocks += Array(repeating: (dc, ac), count: component.blocks)
                }
                guard blocks.count <= 10 else { throw Rejection("JPEG block count exceeds the limit.") }
                p = end
                var remaining = 0, value = 0
                func bit() throws -> Int {
                    if remaining == 0 {
                        guard p < b.count else { throw Rejection("Truncated JPEG entropy stream.") }
                        value = Int(b[p])
                        p += 1
                        if value == 255 {
                            guard p < b.count, b[p] == 0 else { throw Rejection("Unexpected JPEG marker in entropy data at byte \(p-1).") }
                            p += 1
                        }
                        remaining = 8
                    }
                    remaining -= 1
                    return (value >> remaining) & 1
                }
                func symbol(_ table: Huffman) throws -> Int {
                    var code = 0
                    for i in 0..<16 {
                        code = try code * 2 + bit()
                        if code < table.limit[i] { return Int(table.symbols[code-table.first[i]]) }
                    }
                    throw Rejection("Invalid JPEG Huffman code.")
                }
                func finish(_ marker: Int) throws {
                    while remaining > 0 { guard try bit() == 1 else { throw Rejection("Invalid JPEG entropy padding.") } }
                    guard p + 2 <= b.count, word(p) == marker else { throw Rejection("Expected JPEG marker \(String(format: "%04X", marker)) at byte \(p).") }
                    p += 2
                }
                for mcu in 0..<(cols * rows) {
                    if mcu > 0 && restart > 0 && mcu % restart == 0 {
                        try finish(0xffd0 + (mcu/restart - 1) % 8)
                    }
                    for (dc, ac) in blocks {
                        let size = try symbol(dc)
                        guard size <= 11 else { throw Rejection("Invalid JPEG DC symbol.") }
                        for _ in 0..<size { _ = try bit() }
                        var k = 1
                        while k < 64 {
                            let run = try symbol(ac)
                            if run == 0 { break }
                            let count = run & 15
                            k += 1 + (run >> 4)
                            guard k <= 64, run == 240 || (1...10).contains(count) else { throw Rejection("Invalid JPEG AC run.") }
                            for _ in 0..<count { _ = try bit() }
                        }
                    }
                }
                try finish(0xffd9)
                guard p == b.count else { throw Rejection("Trailing bytes after JPEG end marker (\(b.count-p)).") }
                clean.append(contentsOf: b[start...])
                return clean
            default: throw Rejection("Unsupported JPEG marker \(String(format: "FF%02X", marker)) at byte \(start).")
            }
            clean.append(contentsOf: b[start..<end])
            p = end
        }
        throw Rejection("Too many JPEG segments.")
    }
}
