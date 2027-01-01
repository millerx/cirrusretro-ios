import Foundation
import CoreGraphics
import ImageIO

private final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var date = Date(timeIntervalSince1970: 1800000000)
    func now() -> Date { lock.withLock { date } }
    func add(_ n: Double) { lock.withLock { date.addTimeInterval(n) } }
}

private actor Mock: ArtworkTransport {
    var calls = [ArtworkHeaders]()
    var results: [Result<ArtworkResponse, ArtworkFailure>] = []
    var running = 0, peak = 0
    func send(_ next: Result<ArtworkResponse, ArtworkFailure>...) { results += next }
    func fetch(_ request: CoverRequest, conditions: ArtworkHeaders) async throws -> ArtworkResponse {
        calls.append(conditions)
        running += 1
        peak = max(peak, running)
        defer { running -= 1 }
        let result = results.removeFirst()
        try await Task.sleep(for: .milliseconds(25))
        return try result.get()
    }
}

private extension ArtworkService {
    func visit(_ request: CoverRequest, version: UInt64) async -> CoverResult {
        await cover(request, version: version, opening: TrackOpening(request, version: version))
    }
}

@main struct ArtworkChecks {
    static func check(_ success: Bool, _ line: Int = #line) {
        precondition(success, "Artwork regression at line \(line)")
    }

    static func main() async throws {
        if let path = CommandLine.arguments.dropFirst().first {
            let photo = try Data(contentsOf: URL(fileURLWithPath: path))
            let kind: ArtworkImage.Kind = path.hasSuffix(".jpg") ? .jpeg : .png
            let result = try ArtworkImage.decode(photo, kind: kind)
            print(result.width, result.height, result.bytesPerRow * result.height)
            check((try? ArtworkImage.decode(photo.dropLast(100) + photo.suffix(2), kind: kind)) == nil)
            return
        }
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        let fixtures = URL(fileURLWithPath: "ios/Tests/Packages")
        let zip = try StoredArchive(Data(contentsOf: fixtures.appendingPathComponent("libretro-v3.cirruspack")))
        let png = zip["artwork/console.png"]!
        let manifest = try PackManifest.decode(zip["manifest.json"]!)
        let request = manifest.request(for: manifest.games[0])!
        check(request.synthetic && request.path.hasSuffix("/Imaginary%20Game%27s%20Study%21%20%2B%20Mix%20%28USA%2C%20Europe%29.png"))
        let testZip = try StoredArchive(Data(contentsOf: fixtures.appendingPathComponent("nes-v3.cirruspack")))
        let mockOnly = try PackManifest.decode(testZip["manifest.json"]!)
        check(mockOnly.request(for: mockOnly.games[0]) == nil)
        let offline = PackManifest.BoxArt(base_url: "https://fi.zophar.net/soundcovers/nintendo-nes-nsf/",
                                           provider: "Offline", rights: "No retrieval", access: "offline-only", index: nil)
        check(offline.accepts("abc.jpg", console: "nes") && CoverRequest(offline, name: "abc.jpg", console: "nes") == nil)
        let directories = [
            "nes": "Nintendo%20-%20Nintendo%20Entertainment%20System",
            "snes": "Nintendo%20-%20Super%20Nintendo%20Entertainment%20System",
            "genesis": "Sega%20-%20Mega%20Drive%20-%20Genesis"
        ]
        for (console, directory) in directories {
            let art = PackManifest.BoxArt(base_url: "https://thumbnails.libretro.com/\(directory)/Named_Boxarts/",
                                          provider: "Libretro Thumbnails", rights: "Test", access: "on-demand", index: manifest.box_art!.index)
            check(CoverRequest(art, name: "A... B+$~.png", console: console)?.path == "/\(directory)/Named_Boxarts/A...%20B%2B%24~.png")
            check(CoverRequest(art, name: "A.png", console: console == "nes" ? "genesis" : "nes") == nil)
        }
        // Pin the existing on-wire contract and cache identity independently
        // of the profile. Only assemble bytes here. Nothing opens a socket.
        check(request.provider == .libretro)
        check(request.provider.policy.host == "thumbnails.libretro.com")
        let target = "https://thumbnails.libretro.com" + request.path
        check(request.key == Recording.contentID(Data(("private-us-v1\n" + target).utf8)))
        let wire = try request.httpRequest(conditions: [:])
        let expected = ["GET \(request.path) HTTP/1.1", "Host: thumbnails.libretro.com", "Connection: close",
                        "Accept: image/png", "Accept-Encoding: identity", "", ""].joined(separator: "\r\n")
        check(wire == Data(expected.utf8))
        for override in [["Host":"example.invalid"], ["Accept":"image/jpeg"], ["If-None-Match":"x\r\nHost: y"]] {
            check((try? request.httpRequest(conditions: override)) == nil)
        }
        let unknown = PackManifest.BoxArt(base_url: manifest.box_art!.base_url, provider: "Unknown",
                                           rights: "Study", access: "on-demand", index: manifest.box_art!.index)
        check(!unknown.accepts("Study.png", console: "nes"))
        let wrongFormat = ArtworkResponse(status: 200, headers: ["content-type":"image/jpeg"], bytes: png)
        check((try? wrongFormat.checkImage(for: request.provider)) == nil)
        var wrongParser = ArtworkHTTP(for: request)
        let mismatch = "HTTP/1.1 200 OK\r\nContent-Type: image/jpeg\r\nContent-Length: 1\r\n\r\nx"
        check((try? wrongParser.receive(Data(mismatch.utf8), eof: true)) == nil)
        for ip: [UInt8] in [[0,0,0,0],[10,0,0,1],[127,1,1,1],[100,65,0,1],[169,254,0,9],[172,31,0,0],
                            [192,168,1,1],[224,0,0,1],[255,255,255,255],[203,0,113,3],
                            Array(repeating: 0, count: 10)+[255,255,10,0,0,1],
                            [0x20,1,13,184]+Array(repeating: 0, count: 12)] {
            check(!PublicPeer.accepts(ip))
        }
        check(PublicPeer.accepts([8,8,8,8]))
        let subnet = PublicPeer.Subnet(address: [8,8,8,8], mask: [255,255,255,0])
        check(subnet.contains([8,8,8,9]) && !subnet.contains([8,8,7,8]))
        var attempts = [Int]()
        let routes: [[UInt8]] = [[0x26,0x06]+Array(repeating: 0, count: 14), [8,8,8,8]]
        try PublicPeer.select(routes, local: []) { index, last in
            attempts.append(index)
            if !last { throw ArtworkFailure.transient }
        }
        check(attempts == [0,1])
        attempts.removeAll()
        do {
            try PublicPeer.select(routes + [[127,0,0,1]], local: []) { index, _ in attempts.append(index) }
            preconditionFailure("Accepted mixed answers")
        } catch ArtworkFailure.blocked {}
        check(attempts.isEmpty)
        var parser = ArtworkHTTP(for: request)
        let header = "HTTP/1.1 200 OK\r\nContent-Type: image/png\r\nTransfer-Encoding: chunked\r\n\r\n"
        let raw = Data((header + String(png.count, radix: 16) + "\r\n").utf8) + png + Data("\r\n0\r\n\r\n".utf8)
        var received: ArtworkResponse?
        for byte in raw { received = try parser.receive(Data([byte])) }
        check(received?.bytes == png)
        for bad in ["Content-Length: 4194305", "Content-Length: 1\r\nContent-Length: 1",
                    "Transfer-Encoding: gzip", "Content-Encoding: br", "Transfer-Encoding: chunked\r\nContent-Length: 1"] {
            var invalid = ArtworkHTTP(for: request)
            do {
                _ = try invalid.receive(Data("HTTP/1.1 200 OK\r\nContent-Type: image/png\r\n\(bad)\r\n\r\n".utf8))
                preconditionFailure("Accepted invalid framing")
            } catch ArtworkFailure.tooLarge { check(bad.hasPrefix("Content-Length: 4194305")) }
            catch ArtworkFailure.invalid { check(!bad.hasPrefix("Content-Length: 4194305")) }
        }
        let clock = Clock(), date = clock.now()
        func policy(_ directive: String, age: String = "0") -> ArtworkPolicy {
            ArtworkPolicy(["cache-control":directive,"age":age], sent: date, now: date)
        }
        check(!policy("").fresh(date))
        check(!policy("max-age=100").fresh(date.addingTimeInterval(-1)))
        check(!policy("max-age=2678400", age:"172800").fresh(date.addingTimeInterval(29*86400)))
        check(!policy("max-age=60, no-cache").fresh(date))
        check(!policy("no-store").storable)
        check(!policy("no-transform").storable)
        check(!ArtworkPolicy(["vary":"*"], sent: date, now: date).storable)
        check(!policy("must-revalidate").stale(date, disconnected: true))
        check(policy("stale-if-error=30").stale(date.addingTimeInterval(20), disconnected: false))
        check(!policy("stale-if-error=30").stale(date.addingTimeInterval(31), disconnected: true))
        let ok = ArtworkResponse(status: 200, headers: ["content-type":"image/png","etag":"\"abc\"",
                                  "last-modified":"Sun, 06 Nov 1994 08:49:37 GMT","cache-control":"max-age=2678400"], bytes: png)
        let strong = ArtworkPolicy(ok.headers, sent: date, now: date)
        check(strong.matches304(["etag":"W/\"abc\""]))
        let weak = ArtworkPolicy(["etag":"W/\"abc\""], sent: date, now: date)
        check(weak.matches304(["etag":"\"abc\""]))
        check(!weak.matches304(["etag":"\"ABC\""]))
        check(!weak.matches304(["etag":"abc"]))
        // A provider must be explicitly enabled for this generation, even
        // when both the manifest and the cached rendition are valid.
        let sandbox = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: sandbox) }
        let store = CollectionStore(applicationSupport: sandbox)
        check(try store.install(from: fixtures.appendingPathComponent("libretro-v3.cirruspack")))
        let library = LibraryCatalog(collections: try store.contents().items)
        let providerMock = Mock()
        let scoped = ArtworkService(root: sandbox.appendingPathComponent("cache"), transport: providerMock)
        await scoped.configure(1, packages: library.packages, enabled: [], clear: false)
        check(await scoped.visit(request, version: 1).image == nil)
        await scoped.configure(2, packages: library.packages, enabled: [.libretro], clear: false)
        check(await providerMock.calls.isEmpty)
        await providerMock.send(.success(ok))
        check(await scoped.visit(request, version: 2).image != nil)
        await scoped.configure(3, packages: library.packages, enabled: [], clear: false)
        check(await scoped.visit(request, version: 2).image == nil)
        check(await scoped.visit(request, version: 3).image == nil)
        check(await providerMock.calls.count == 1)

        let mock = Mock()
        let service = ArtworkService(root: root, transport: mock, now: { clock.now() }, pause: { clock.add(2) })
        func get() async -> CGImage? { await service.visit(request, version: 1).image }
        check(await get() == nil)
        await service.configure(1, keys: [request.key])
        await mock.send(.success(ok))
        check(await service.cover(request, version: 1).image == nil)
        let activation = TrackOpening(request, version: 1)
        async let one = service.cover(request, version: 1, opening: activation).image
        async let two = service.visit(request, version: 1).image
        let pair = await (one,two)
        check(pair.0 != nil && pair.1 != nil)
        clock.add(30*86400-1)
        check(await get() != nil)
        check(await mock.calls.count == 1)
        check(ArtworkCache(root: root).lookup(request.key) != nil)
        clock.add(1)
        // Foregrounding and returning from playback cannot refresh expired art.
        check(await service.cover(request, version: 1, opening: activation).image == nil)
        check(await service.cover(request, version: 1).image == nil)
        check(await mock.calls.count == 1)
        await mock.send(.success(.init(status:304, headers:["cache-control":"max-age=10","etag":"W/\"abc\""])), .failure(.offline))
        check(await get() != nil)
        let sent = await mock.calls.last!
        check(sent["If-None-Match"] == "\"abc\"" && sent["If-Modified-Since"] != nil)
        clock.add(10)
        check(await get() != nil)
        await mock.send(.failure(.transient),.failure(.transient))
        check(await get() == nil)
        check(await get() == nil)
        check(await mock.calls.count == 5)
        clock.add(901)
        await mock.send(.success(.init(status:404,headers:[:])))
        check(await get() == nil)
        check(await get() == nil)
        check(ArtworkCache(root: root).lookup(request.key) == nil)
        clock.add(901)
        await mock.send(.success(.init(status:304,headers:[:])))
        check(await get() == nil)
        let requests = (0..<8).map { CoverRequest(manifest.box_art!, name: "Sample\($0).png", console: "nes")! }
        await service.configure(2, keys: Set(requests.map(\.key)), clear: true)
        await mock.send(.success(.init(status:429,headers:["retry-after":"1800"])))
        check(await service.visit(requests[0],version:2).image == nil)
        clock.add(901)
        check(await service.visit(requests[1],version:2).image == nil)
        clock.add(900)
        for _ in requests { await mock.send(.success(ok)) }
        await withTaskGroup(of: Void.self) { group in
            for req in requests {
                group.addTask { check(await service.visit(req,version:2).image != nil) }
            }
        }
        check(await mock.peak == 3)
        await service.configure(3, keys: [request.key], clear: true)
        await mock.send(.success(ok))
        let cancelled = Task { await service.visit(request,version:3).image }
        try await Task.sleep(for: .milliseconds(5))
        cancelled.cancel()
        check(await cancelled.value == nil)
        await service.configure(4, keys: [], clear: true)
        check(ArtworkCache(root: root).lookup(request.key) == nil)
        // A cached representation must never survive a withdrawal, even
        // when the response to a conditional request carries no body.
        let rules = Mock()
        let test = ArtworkService(root: root, transport: rules, now: { clock.now() }, pause: { clock.add(2) })
        await test.configure(1, keys: Set(requests.map(\.key)))
        func demand(_ i: Int = 0) async -> CGImage? { await test.visit(requests[i], version: 1).image }
        for directive in ["no-store", "no-cache", "must-revalidate", "stale-if-error=60"] {
            var headers = ok.headers
            headers["cache-control"] = directive
            let response = ArtworkResponse(status: 200, headers: headers, bytes: png)
            await rules.send(.success(response), .failure(.offline))
            check(await demand() != nil)
            check(ArtworkCache(root: root).lookup(requests[0].key) == nil ? directive == "no-store" : directive != "no-store")
            let stale = await demand()
            check((stale != nil) == directive.hasPrefix("stale"))
        }
        await rules.send(.success(.init(status: 304, headers: ["cache-control":"no-store"])))
        check(await demand() != nil)
        check(ArtworkCache(root: root).lookup(requests[0].key) == nil)
        for status in [302, 503] {
            await rules.send(.success(.init(status: status, headers: ["location":"https://example.invalid", "retry-after":"1000"])))
            check(await demand() == nil)
            if status != 302 { check(await demand(1) == nil) }
            clock.add(1001)
        }
        // A CDN can cache a 404 for weeks even when the filename is
        // present in its directory. Block that key only, with no polling.
        let miss = ArtworkResponse(status: 404, headers: [
            "cache-control":"max-age=2678400", "age":"345600", "content-type":"text/html"
        ])
        let deadline = clock.now().addingTimeInterval(2678400 - 345600)
        let initialCalls = await rules.calls.count
        await rules.send(.success(miss), .success(ok), .success(ok))
        func expectMissing(_ version: UInt64, _ index: Int, _ issue: CoverResult.Issue, _ until: Date?) async {
            let result = await test.visit(requests[index], version: version)
            guard case .missing(let actual, let retry) = result else { preconditionFailure("Expected a placeholder") }
            check(actual == issue && retry == until)
        }
        await expectMissing(1, 2, .http(404), deadline)
        await test.configure(2, keys: Set(requests.map(\.key)), clear: true)
        check(await test.visit(requests[3], version: 2).image != nil)
        clock.add(2678400 - 345600 - 1)
        await expectMissing(2, 2, .http(404), deadline)
        check(await rules.calls.count == initialCalls + 2)
        clock.add(1)
        check(await test.visit(requests[2], version: 2).image != nil)
        check(await rules.calls.count == initialCalls + 3)

        await rules.send(.success(.init(status:404, headers:["cache-control":"no-store, max-age=86400"])),
                         .failure(.offline), .failure(.blocked),
                         .success(.init(status:200, headers:ok.headers, bytes:Data([1]))))
        let limited = clock.now().addingTimeInterval(900)
        await expectMissing(2, 4, .http(404), limited)
        await expectMissing(2, 4, .retryPaused, limited)
        await expectMissing(2, 5, .offline, nil)
        await expectMissing(2, 6, .verification, limited)
        guard case .missing(.image(let rejection), let deadline) = await test.visit(requests[7], version: 2) else {
            preconditionFailure("Missing validation diagnosis")
        }
        check(rejection.detail == "PNG signature missing." && deadline == limited)
        let priorCalls = await rules.calls.count
        await expectMissing(2, 7, .image(rejection), limited)
        await expectMissing(2, 6, .verification, limited)
        check(await rules.calls.count == priorCalls)

        var oversize = ArtworkHTTP(for: request)
        let start = "HTTP/1.1 200 OK\r\nContent-Type: image/png\r\n\r\n"
        check(try oversize.receive(Data(start.utf8) + Data(count: 4 << 20)) == nil)
        do {
            _ = try oversize.receive(Data([1]))
            preconditionFailure("Accepted oversized streamed response")
        } catch ArtworkFailure.tooLarge {}
        let pixels = pair.0!.bytesPerRow * pair.0!.height
        let memory = ArtworkCache(root: root, memoryLimit: pixels * 2)
        memory.save("first", image: pair.0!)
        memory.save("second", image: pair.0!)
        check(memory.lookup("first") != nil)
        memory.save("third", image: pair.0!)
        check(memory.lookup("second") == nil && memory.lookup("first") != nil)
        check(memory.clear())
        let small = ArtworkCache(root: root, diskLimit: 1, memoryLimit: 1)
        small.save(request.key, image: pair.0!, policy: policy("max-age=10"))
        check(small.lookup(request.key) == nil)
        try await checkTrackOpen(fixtures, png, request)
        print("Provider, HTTP, cache, deduplication, retry, concurrency and cancellation checks passed")
    }

    static func checkTrackOpen(_ fixtures: URL, _ png: Data, _ cdn: CoverRequest) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let zip = try StoredArchive(Data(contentsOf: fixtures.appendingPathComponent("track-open-v3.cirruspack")))
        let manifest = try PackManifest.decode(zip["manifest.json"]!)
        let request = manifest.request(for: manifest.games[0])!
        check(request.synthetic && request.provider == .zophar && request.ownerGeneration == nil)
        check(request.key != cdn.key && request.provider.policy.host == "fi.zophar.net")
        let wire = try request.httpRequest(conditions: [:])
        check(wire == Data(["GET /soundcovers/nintendo-nes-nsf/nes_cirrus_synthetic_study.jpg HTTP/1.1",
                            "Host: fi.zophar.net", "Connection: close", "Accept: image/jpeg",
                            "Accept-Encoding: identity", "", ""].joined(separator: "\r\n").utf8))
        check(CoverRequest(manifest.box_art!, name: "nes_a.jpg", console: "snes") == nil)
        let study = try Data(contentsOf: fixtures.appendingPathComponent("comment-study.jpg"))
        try checkCommentStudy(study)
        let source = try ArtworkImage.decode(png, kind: .cover)
        let bytes = NSMutableData()
        let dest = CGImageDestinationCreateWithData(bytes, "public.jpeg" as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, source, nil)
        check(CGImageDestinationFinalize(dest))
        let jpeg = bytes as Data
        let decoded = try ArtworkImage.decode(jpeg, kind: .remoteJPEG)
        check(decoded.width == source.width && decoded.height == source.height)
        var parser = ArtworkHTTP(for: request)
        let start = "HTTP/1.1 200 OK\r\nContent-Type: image/jpeg\r\nContent-Length: \(jpeg.count)\r\n\r\n"
        check(try parser.receive(Data(start.utf8) + jpeg)?.bytes == jpeg)
        var swapped = ArtworkHTTP(for: request)
        let wrong = start.replacingOccurrences(of: "image/jpeg", with: "image/png")
        check((try? swapped.receive(Data(wrong.utf8) + jpeg)) == nil)
        check((try? ArtworkImage.decode(jpeg, kind: .cover)) == nil)
        check((try? ArtworkImage.decode(jpeg, kind: .cached)) == nil)
        let frame = jpeg.range(of: Data([255,192,0,17,8]))!.lowerBound
        var progressive = jpeg, wide = jpeg, large = jpeg
        progressive[frame+1] = 194
        wide.replaceSubrange(frame+7...frame+8, with: [12,1])
        large.replaceSubrange(frame+5...frame+8, with: [12,0,12,0])
        let metadata = Data([255,225,255,255]) + Data(count: 65533)
        var bomb = Data([255,216])
        for _ in 0..<9 { bomb.append(metadata) }
        bomb.append(jpeg.dropFirst(2))
        for (bad, expected) in [(png, "start marker"), (progressive, "Progressive"), (wide, "3073"), (large, "pixel count"),
                                (bomb, "metadata"), (jpeg + jpeg, "Trailing"), (Data(jpeg.dropLast()), "FFD9"),
                                (Data(count: (4 << 20)+1), "Encoded size")] {
            do {
                _ = try ArtworkImage.decode(bad, kind: .remoteJPEG)
                preconditionFailure("Expected JPEG rejection")
            } catch let error as ArtworkImage.Rejection {
                check(error.detail.contains(expected))
            }
        }

        let date = ArtworkPolicy.date("Sun, 06 Nov 1994 08:49:37 GMT")!
        let base = ["date":"Sun, 06 Nov 1994 08:49:37 GMT","last-modified":"Sat, 05 Nov 1994 08:49:37 GMT","age":"100"]
        func heuristic(_ extra: ArtworkHeaders, status: Int = 200) -> ArtworkPolicy {
            ArtworkPolicy(base.merging(extra) { _, new in new }, sent: date, now: date, provider: .zophar, status: status)
        }
        check(heuristic([:]).expiry == date.addingTimeInterval(8540))
        check(heuristic(["cache-control":"max-age=120"]).expiry == date.addingTimeInterval(20))
        check(!ArtworkPolicy(base, sent: date, now: date).fresh(date))
        check(!heuristic([:], status: 404).fresh(date))
        for headers in [["date":"bad"],["last-modified":"bad"],["expires":"bad"],["cache-control":"must-revalidate"],
                        ["cache-control":"no-cache"],["cache-control":"no-store"],["cache-control":"max-age=x"]] {
            check(!heuristic(headers).fresh(date))
        }

        let mock = Mock(), clock = Clock()
        let service = ArtworkService(root: root, transport: mock, now: { clock.now() },
                                     pause: { preconditionFailure("Unexpected retry") })
        let other = CoverRequest(manifest.box_art!, name: "nes_mock.jpg", console: "nes")!
        let ok = ArtworkResponse(status: 200, headers: ["content-type":"image/jpeg", "cache-control":"max-age=60",
                                                        "etag":"\"one\""], bytes: study)
        try await checkDiagnosis(request, other, cdn, ok)
        await service.configure(1, keys: [cdn.key])
        await mock.send(.success(.init(status: 404, headers: ["cache-control":"max-age=2000000"])))
        check(await service.visit(cdn, version: 1).image == nil)
        await service.configure(2, keys: [cdn.key, request.key, other.key])
        func open(_ req: CoverRequest) async -> CoverResult {
            await service.cover(req, version: 2, opening: TrackOpening(req, version: 2))
        }
        check(await service.cover(request, version: 2).image == nil)
        let obsolete = TrackOpening(request, version: 2)
        obsolete.invalidate()
        check(await service.cover(request, version: 2, opening: obsolete).image == nil)
        check(await mock.calls.count == 1)
        await mock.send(.success(ok))
        let visit = TrackOpening(request, version: 2)
        async let a = service.cover(request, version: 2, opening: visit)
        async let b = service.cover(request, version: 2, opening: TrackOpening(request, version: 2))
        let pair = await (a,b)
        check(pair.0.image != nil && pair.1.image != nil)
        check(await mock.calls.count == 2)
        check(await mock.calls.last!.isEmpty)
        clock.add(61)
        check(await service.cover(request, version: 2, opening: visit).image == nil)
        check(await mock.calls.count == 2)
        await mock.send(.success(.init(status:304, headers:["etag":"\"one\""])))
        check(await open(request).image != nil)
        check(await mock.calls.last?["If-None-Match"] == "\"one\"")
        clock.add(ArtworkPolicy.ceiling - 1)
        await mock.send(.failure(.offline))
        check(await open(request).image != nil)
        let cold = ArtworkCache(root: root, now: { clock.now() })
        check(cold.lookup(request.key) != nil)
        clock.add(1)
        check(cold.lookup(request.key) == nil)
        await service.purgeExpired()
        check(!FileManager.default.fileExists(atPath: root.appendingPathComponent(request.key).path))
        await mock.send(.failure(.transient))
        check(await open(request).image == nil)
        check(await mock.calls.last!.isEmpty)
        check(await open(request).image == nil)
        check(await mock.calls.count == 5)
        clock.add(900)
        await mock.send(.success(ok), .success(ok))
        async let x = service.cover(request, version: 2, opening: TrackOpening(request, version: 2))
        async let y = service.cover(other, version: 2, opening: TrackOpening(other, version: 2))
        let results = await (x,y)
        check(results.0.image != nil && results.1.image != nil)
        check(await mock.peak == 1)
        clock.add(61)
        await mock.send(.success(.init(status: 403, headers: [:])))
        check(await open(request).image == nil)
        clock.add(10000)
        check(await open(other).image == nil)
        check(await mock.calls.count == 8)
        check(ArtworkCache(root: root, now: { clock.now() }).lookup(request.key) == nil)
        check(ArtworkCache(root: root, now: { clock.now() }).lookup(other.key) == nil)
        clock.add(ArtworkPolicy.ceiling)
        let restarted = ArtworkCache(root: root, now: { clock.now() })
        check(restarted.lookup(other.key) == nil)
        print("Track-open grants, JPEG, negative cache isolation, hard expiry and provider denial passed")
    }

    static func checkCommentStudy(_ study: Data) throws {
        check(Recording.contentID(study) == "660cba62dcaede5225cb1719af5e955a6a98dc36e1b04c8d68fd3e9e6c345bbd")
        check(study[20..<24].elementsEqual([255, 254, 0, 59]))
        check((try? ArtworkImage.decode(study, kind: .jpeg)) == nil)
        let thumbnail = try ArtworkImage.decode(study, kind: .remoteJPEG)
        check((445...447).contains(thumbnail.width) && thumbnail.height == 512)
        let encoded = try ArtworkImage.encode(thumbnail)
        let plain = Data(study.prefix(20)) + Data(study.dropFirst(81))
        let control = try ArtworkImage.decode(Data(plain), kind: .remoteJPEG)
        check(try ArtworkImage.encode(control) == encoded)
        check(encoded.range(of: study[24..<81]) == nil)

        // APP0 uses 14 bytes. With eight 65,533-byte comments exactly
        // ten more payload bytes fit. Include a legal empty COM too.
        let full = Data([255,254,255,255]) + Data(count: 65533)
        var header = Data(study.prefix(20))
        for _ in 0..<8 { header.append(full) }
        header.append(contentsOf: [255,254,0,2,255,254,0,12])
        header.append(Data(count: 10))
        let tail = Data(study.dropFirst(81))
        check(try ArtworkImage.decode(header + tail, kind: .remoteJPEG).height == 512)
        let overBudget = header + Data([255,254,0,3,1]) + tail
        let shortLength = Data(study.prefix(20)) + Data([255,254,0,1]) + tail
        let truncated = Data(study.dropLast(50)) + Data([255,217])
        let malformed: [Data] = [overBudget, shortLength, Data(study.prefix(80)), study + Data([0]), study + study, truncated]
        for bad in malformed {
            check((try? ArtworkImage.decode(bad, kind: .remoteJPEG)) == nil)
        }
        var excessive = Data(study.prefix(20))
        for _ in 0..<4096 { excessive.append(contentsOf: [255,254,0,2]) }
        check((try? ArtworkImage.decode(excessive + tail, kind: .remoteJPEG)) == nil)
        print("Remote JPEG comment study, console exclusion and bounded stripping passed")
    }

    static func checkDiagnosis(_ request: CoverRequest, _ other: CoverRequest, _ cdn: CoverRequest,
                               _ valid: ArtworkResponse) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let mock = Mock(), clock = Clock()
        let service = ArtworkService(root: root, transport: mock, now: { clock.now() },
                                     pause: { preconditionFailure("Unexpected retry") })
        let keys: Set<String> = [request.key, other.key, cdn.key]
        await service.configure(1, keys: keys)
        var invalid = valid
        invalid.bytes.append(0)
        let retry = clock.now().addingTimeInterval(900)
        await mock.send(.success(invalid))
        let visit = TrackOpening(request, version: 1)
        let first = await service.cover(request, version: 1, opening: visit)
        guard case .missing(.image(let reason), let until) = first else { preconditionFailure("Expected local failure") }
        check(reason.detail.contains("Trailing") && until == retry)
        func expect(_ result: CoverResult, _ issue: CoverResult.Issue, _ deadline: Date) {
            guard case .missing(let cause, let next) = result else { preconditionFailure("Expected cooldown") }
            check(issue == cause && deadline == next)
        }
        clock.add(899)
        expect(await service.cover(request, version: 1, opening: visit), .image(reason), retry)
        expect(await service.visit(request, version: 1), .image(reason), retry)
        await service.configure(2, keys: keys, clear: true)
        expect(await service.visit(request, version: 2), .image(reason), retry)
        check(await mock.calls.count == 1)
        clock.add(1)
        guard case .missing(.reopen, _) = await service.cover(request, version: 2) else {
            preconditionFailure("Expiry triggered a download")
        }
        await mock.send(.success(valid))
        check(await service.visit(request, version: 2).image != nil)
        check(await mock.calls.count == 2)
        for (failure, issue) in [(ArtworkFailure.tooLarge, CoverResult.Issue.tooLarge),
                                 (.mediaType, .mediaType), (.blocked, .verification),
                                 (.invalid, .response), (.transient, .connection)] {
            let deadline = clock.now().addingTimeInterval(900)
            await mock.send(.failure(failure))
            expect(await service.visit(other, version: 2), issue, deadline)
            expect(await service.cover(other, version: 2), issue, deadline)
            clock.add(900)
        }
        for status in [429, 503] {
            let deadline = clock.now().addingTimeInterval(1800)
            await mock.send(.success(.init(status: status, headers: ["retry-after":"1800"])), .failure(.offline))
            expect(await service.visit(other, version: 2), status == 429 ? .throttled : .providerPaused, deadline)
            expect(await service.visit(request, version: 2), status == 429 ? .throttled : .providerPaused, deadline)
            guard case .missing(.offline, _) = await service.visit(cdn, version: 2) else {
                preconditionFailure("Cooldown crossed providers")
            }
            clock.add(1800)
        }
        print("Validation diagnostics, lifecycle, retry and provider pause checks passed")
    }
}
