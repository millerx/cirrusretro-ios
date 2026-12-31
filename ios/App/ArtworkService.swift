import Foundation
import CoreGraphics

actor ArtworkService {
    private let transport: any ArtworkTransport
    private let now: @Sendable () -> Date
    private let pause: @Sendable () async throws -> Void
    private let cache: ArtworkCache
    private var generation: UInt64 = 0
    private var allowed = Set<String>()
    private struct Flight {
        let id = UUID()
        var waiters: [UUID: CheckedContinuation<CGImage?, Never>] = [:]
        var task: Task<Void, Never>?
    }
    private var flights: [String: Flight] = [:]
    private var queue = [CoverRequest]()
    private var running = 0
    private var cooldown = Date.distantPast
    private var suppressed = [String: Date]()

    init(root: URL = URL.cachesDirectory.appendingPathComponent("PrivateArtwork"),
         transport: any ArtworkTransport = DirectArtworkTransport(),
         now: @escaping @Sendable () -> Date = { Date() },
         pause: @escaping @Sendable () async throws -> Void = { try await Task.sleep(for: .seconds(2)) }) {
        cache = ArtworkCache(root: root)
        self.transport = transport
        self.now = now
        self.pause = pause
    }

    @discardableResult
    func configure(_ version: UInt64, packages: [String: CollectionCatalog], enabled: Bool, clear: Bool) -> Bool {
        var keys = Set<String>()
        for package in packages.values {
            keys.insert(package.collection.generation.uuidString)
            if enabled { keys.formUnion(package.covers.values.map(\.key)) }
        }
        return configure(version, keys: keys, clear: clear)
    }

    @discardableResult
    func configure(_ version: UInt64, keys: Set<String>, clear: Bool = false) -> Bool {
        guard version > generation else { return false }
        generation = version
        allowed = keys
        for flight in flights.values {
            flight.task?.cancel()
            for waiter in flight.waiters.values { waiter.resume(returning: nil) }
        }
        flights.removeAll()
        queue.removeAll()
        suppressed = suppressed.filter { keys.contains($0.key) && $0.value > now() }
        if clear { return cache.clear() }
        cache.retain(keys)
        return true
    }

    func console(_ url: URL, image: PackManifest.ConsoleImage, generation: UUID) -> CGImage? {
        let key = generation.uuidString
        guard !Task.isCancelled else { return nil }
        if let hit = cache.lookup(key) { return hit.image }
        guard let data = try? MusicImport.read(url, limit: 12 << 20), Recording.contentID(data) == image.sha256,
              !Task.isCancelled, let result = try? ArtworkImage.decode(data, kind: image.media_type == "image/png" ? .png : .jpeg)
        else { return nil }
        cache.save(key, image: result)
        return result
    }

    func cover(_ request: CoverRequest, version: UInt64) async -> CGImage? {
        let key = request.key, observer = UUID()
        guard version == generation, allowed.contains(key), !Task.isCancelled else { return nil }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { waiter in
                if flights[key] == nil {
                    flights[key] = Flight()
                    queue.append(request)
                }
                flights[key]?.waiters[observer] = waiter
                start()
            }
        } onCancel: {
            Task { await self.cancel(key, observer) }
        }
    }

    private func cancel(_ key: String, _ observer: UUID) {
        flights[key]?.waiters.removeValue(forKey: observer)?.resume(returning: nil)
        if flights[key]?.waiters.isEmpty == true {
            flights.removeValue(forKey: key)?.task?.cancel()
            queue.removeAll { $0.key == key }
        }
    }

    private func start() {
        while running < 3 && !queue.isEmpty {
            let request = queue.removeFirst(), key = request.key
            guard let id = flights[key]?.id else { continue }
            running += 1
            flights[key]?.task = Task {
                let result = await load(request)
                if flights[key]?.id == id, let flight = flights.removeValue(forKey: key) {
                    for waiter in flight.waiters.values { waiter.resume(returning: result) }
                }
                running -= 1
                start()
            }
        }
    }

    private func load(_ request: CoverRequest) async -> CGImage? {
        let key = request.key
        guard !Task.isCancelled else { return nil }
        let old = cache.lookup(key)
        if old?.policy?.fresh(now()) == true { return old?.image }
        let conditions = old?.policy?.conditions ?? [:]
        var offline = false
        for attempt in 0...1 {
            let sent = now()
            guard !Task.isCancelled, sent >= cooldown, sent >= suppressed[key, default: .distantPast] else { return nil }
            do {
                let response = try await transport.fetch(request, conditions: conditions)
                try Task.checkCancellation()
                let received = now()
                let headers = response.headers
                let policy = ArtworkPolicy(headers, sent: sent, now: received, prior: response.status == 304 ? old?.policy : nil)
                let wait = ArtworkPolicy.delay(headers["retry-after"], now: received)
                switch response.status {
                case 200:
                    if !policy.storable { cache.remove(key) }
                    try response.checkImage()
                    // All stored renditions are transformed. Do not process
                    // a no-transform response, even when already small.
                    guard !policy.noTransform else { cache.remove(key); return nil }
                    let result = try ArtworkImage.decode(response.bytes, kind: .cover)
                    try Task.checkCancellation()
                    cache.save(key, image: result, policy: policy)
                    return result
                case 304:
                    if !policy.storable { cache.remove(key) }
                    guard !policy.noTransform, let old, old.policy?.matches304(headers) == true,
                          response.bytes.isEmpty else { throw ArtworkFailure.invalid }
                    cache.save(key, image: old.image, policy: policy)
                    return old.image
                case 401, 403, 407, 451:
                    cache.remove(key)
                    cooldown = max(cooldown, received.addingTimeInterval(max(900, wait)))
                    return nil
                case 429, 503:
                    cooldown = max(cooldown, received.addingTimeInterval(max(900, wait)))
                    if response.status == 503, old?.policy?.stale(received, disconnected: false) == true { return old?.image }
                    return nil
                case 408, 500, 502, 504:
                    if wait > 2 { suppressed[key] = received.addingTimeInterval(max(900, wait)) }
                    throw ArtworkFailure.transient
                default:
                    // Denials, removals, redirects and challenges cannot
                    // resurrect an old image after a subsequent network loss.
                    cache.remove(key)
                    let until = received.addingTimeInterval(max(900, wait))
                    suppressed[key] = policy.fresh(received) ? max(until, policy.expiry) : until
                    return nil
                }
            } catch is CancellationError { return nil }
            catch ArtworkFailure.offline { offline = true; break }
            catch ArtworkFailure.transient {
                if attempt == 0 && suppressed[key, default: .distantPast] <= now() {
                    do { try await pause() } catch { return nil }
                    continue
                }
            } catch {
                if !Task.isCancelled { suppressed[key] = now().addingTimeInterval(900) }
                return nil
            }
        }
        guard !Task.isCancelled else { return nil }
        if !offline { suppressed[key] = max(suppressed[key, default: .distantPast], now().addingTimeInterval(900)) }
        return old?.policy?.stale(now(), disconnected: offline) == true ? old?.image : nil
    }
}
