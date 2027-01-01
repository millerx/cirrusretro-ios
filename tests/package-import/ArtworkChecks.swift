import Foundation
import CoreGraphics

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
        for (console, directory) in CoverRequest.directories {
            let art = PackManifest.BoxArt(base_url: "https://thumbnails.libretro.com/\(directory)/Named_Boxarts/",
                                          provider: "Libretro Thumbnails", rights: "Test", access: "on-demand", index: manifest.box_art!.index)
            check(CoverRequest(art, name: "A... B+$~.png", console: console)?.path == "/\(directory)/Named_Boxarts/A...%20B%2B%24~.png")
            check(CoverRequest(art, name: "A.png", console: console == "nes" ? "genesis" : "nes") == nil)
        }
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
        var parser = ArtworkHTTP()
        let header = "HTTP/1.1 200 OK\r\nContent-Type: image/png\r\nTransfer-Encoding: chunked\r\n\r\n"
        let raw = Data((header + String(png.count, radix: 16) + "\r\n").utf8) + png + Data("\r\n0\r\n\r\n".utf8)
        var received: ArtworkResponse?
        for byte in raw { received = try parser.receive(Data([byte])) }
        check(received?.bytes == png)
        for bad in ["Content-Length: 4194305", "Content-Length: 1\r\nContent-Length: 1",
                    "Transfer-Encoding: gzip", "Content-Encoding: br", "Transfer-Encoding: chunked\r\nContent-Length: 1"] {
            var invalid = ArtworkHTTP()
            do {
                _ = try invalid.receive(Data("HTTP/1.1 200 OK\r\nContent-Type: image/png\r\n\(bad)\r\n\r\n".utf8))
                preconditionFailure("Accepted invalid framing")
            } catch ArtworkFailure.invalid {}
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
        let mock = Mock()
        let service = ArtworkService(root: root, transport: mock, now: { clock.now() }, pause: { clock.add(2) })
        func get() async -> CGImage? { await service.cover(request, version: 1).image }
        check(await get() == nil)
        await service.configure(1, keys: [request.key])
        await mock.send(.success(ok))
        async let one = service.cover(request, version: 1).image
        async let two = service.cover(request, version: 1).image
        let pair = await (one,two)
        check(pair.0 != nil && pair.1 != nil)
        clock.add(30*86400-1)
        check(await get() != nil)
        check(await mock.calls.count == 1)
        check(ArtworkCache(root: root).lookup(request.key) != nil)
        clock.add(1)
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
        check(await service.cover(requests[0],version:2).image == nil)
        clock.add(901)
        check(await service.cover(requests[1],version:2).image == nil)
        clock.add(900)
        for _ in requests { await mock.send(.success(ok)) }
        await withTaskGroup(of: Void.self) { group in
            for req in requests {
                group.addTask { check(await service.cover(req,version:2).image != nil) }
            }
        }
        check(await mock.peak == 3)
        await service.configure(3, keys: [request.key], clear: true)
        await mock.send(.success(ok))
        let cancelled = Task { await service.cover(request,version:3).image }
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
        func demand(_ i: Int = 0) async -> CGImage? { await test.cover(requests[i], version: 1).image }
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
        for status in [302, 403, 503] {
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
            let result = await test.cover(requests[index], version: version)
            guard case .missing(let actual, let retry) = result else { preconditionFailure("Expected a placeholder") }
            check(actual == issue && retry == until)
        }
        await expectMissing(1, 2, .http(404), deadline)
        await test.configure(2, keys: Set(requests.map(\.key)), clear: true)
        check(await test.cover(requests[3], version: 2).image != nil)
        clock.add(2678400 - 345600 - 1)
        await expectMissing(2, 2, .http(404), deadline)
        check(await rules.calls.count == initialCalls + 2)
        clock.add(1)
        check(await test.cover(requests[2], version: 2).image != nil)
        check(await rules.calls.count == initialCalls + 3)

        await rules.send(.success(.init(status:404, headers:["cache-control":"no-store, max-age=86400"])),
                         .failure(.offline), .failure(.blocked),
                         .success(.init(status:200, headers:ok.headers, bytes:Data([1]))))
        let limited = clock.now().addingTimeInterval(900)
        await expectMissing(2, 4, .http(404), limited)
        await expectMissing(2, 4, .retryPaused, limited)
        await expectMissing(2, 5, .offline, nil)
        await expectMissing(2, 6, .verification, limited)
        await expectMissing(2, 7, .image, limited)

        var oversize = ArtworkHTTP()
        let start = "HTTP/1.1 200 OK\r\nContent-Type: image/png\r\n\r\n"
        check(try oversize.receive(Data(start.utf8) + Data(count: 4 << 20)) == nil)
        do {
            _ = try oversize.receive(Data([1]))
            preconditionFailure("Accepted oversized streamed response")
        } catch ArtworkFailure.invalid {}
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
        print("Provider, HTTP, cache, deduplication, retry, concurrency and cancellation checks passed")
    }
}
