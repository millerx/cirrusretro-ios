import Foundation
import CoreGraphics

// Only fixed, local explanations reach the view. Never display server text,
// URLs, cache identifiers or underlying network errors.
enum CoverResult {
    enum Issue: Equatable {
        case unavailable, unmapped, localOnly, offline, connection, verification, response, image, noTransform
        case http(Int), providerPaused, retryPaused
    }

    case loaded(CGImage)
    case missing(Issue, retryAfter: Date? = nil)

    var image: CGImage? {
        if case .loaded(let image) = self { return image }
        return nil
    }
}

actor ArtworkService {
    private let transport: any ArtworkTransport
    private let now: @Sendable () -> Date
    private let pause: @Sendable () async throws -> Void
    private let cache: ArtworkCache
    private var generation: UInt64 = 0
    private var allowed = Set<String>()
    private struct Flight {
        let id = UUID()
        var waiters: [UUID: CheckedContinuation<CoverResult, Never>] = [:]
        var task: Task<Void, Never>?
    }
    private var flights: [String: Flight] = [:]
    private var queue = [CoverRequest]()
    private var running = 0
    private var cooldown = Date.distantPast
    // A local backoff can outlast the HTTP freshness of a 404. Only
    // describe a previous response while its policy still allows reuse.
    private struct Backoff {
        let until: Date
        var notFound: Range<Date>?
    }
    private var suppressed = [String: Backoff]()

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
            for waiter in flight.waiters.values { waiter.resume(returning: .missing(.unavailable)) }
        }
        flights.removeAll()
        queue.removeAll()
        suppressed = suppressed.filter { keys.contains($0.key) && $0.value.until > now() }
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

    func cover(_ request: CoverRequest, version: UInt64) async -> CoverResult {
        let key = request.key, observer = UUID()
        guard version == generation, allowed.contains(key), !Task.isCancelled else { return .missing(.unavailable) }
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
        flights[key]?.waiters.removeValue(forKey: observer)?.resume(returning: .missing(.unavailable))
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

    private func load(_ request: CoverRequest) async -> CoverResult {
        let key = request.key
        guard !Task.isCancelled else { return .missing(.unavailable) }
        let old = cache.lookup(key)
        if let old, old.policy?.fresh(now()) == true { return .loaded(old.image) }
        let conditions = old?.policy?.conditions ?? [:]
        var failure = CoverResult.Issue.connection
        for attempt in 0...1 {
            let sent = now()
            guard !Task.isCancelled else { return .missing(.unavailable) }
            if let backoff = suppressed[key], sent < backoff.until {
                let missing = backoff.notFound?.contains(sent) == true
                return .missing(missing ? .http(404) : .retryPaused, retryAfter: max(cooldown, backoff.until))
            }
            guard sent >= cooldown else { return .missing(.providerPaused, retryAfter: cooldown) }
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
                    guard !policy.noTransform else { cache.remove(key); return .missing(.noTransform) }
                    guard let result = try? ArtworkImage.decode(response.bytes, kind: .cover) else {
                        return pauseRetries(key, .image)
                    }
                    try Task.checkCancellation()
                    cache.save(key, image: result, policy: policy)
                    return .loaded(result)
                case 304:
                    if !policy.storable { cache.remove(key) }
                    guard !policy.noTransform, let old, old.policy?.matches304(headers) == true,
                          response.bytes.isEmpty else { throw ArtworkFailure.invalid }
                    cache.save(key, image: old.image, policy: policy)
                    return .loaded(old.image)
                case 401, 403, 407, 451:
                    cache.remove(key)
                    cooldown = max(cooldown, received.addingTimeInterval(max(900, wait)))
                    return .missing(.http(response.status), retryAfter: cooldown)
                case 429, 503:
                    cooldown = max(cooldown, received.addingTimeInterval(max(900, wait)))
                    if response.status == 503, let old, old.policy?.stale(received, disconnected: false) == true {
                        return .loaded(old.image)
                    }
                    return .missing(.http(response.status), retryAfter: cooldown)
                case 408, 500, 502, 504:
                    if wait > 2 { suppressed[key] = Backoff(until: received.addingTimeInterval(max(900, wait))) }
                    failure = .http(response.status)
                    throw ArtworkFailure.transient
                default:
                    // Denials, removals, redirects and challenges cannot
                    // resurrect an old image after a subsequent network loss.
                    cache.remove(key)
                    let expiry = policy.fresh(received) ? policy.expiry : nil
                    let until = max(received.addingTimeInterval(max(900, wait)), expiry ?? .distantPast)
                    let notFound = response.status == 404 ? expiry.map { received..<$0 } : nil
                    suppressed[key] = Backoff(until: until, notFound: notFound)
                    return .missing(.http(response.status), retryAfter: until)
                }
            } catch is CancellationError { return .missing(.unavailable) }
            catch ArtworkFailure.offline { failure = .offline; break }
            catch ArtworkFailure.transient {
                if attempt == 0 && (suppressed[key]?.until ?? .distantPast) <= now() {
                    do { try await pause() } catch { return .missing(.unavailable) }
                    failure = .connection
                    continue
                }
            } catch {
                if case ArtworkFailure.blocked = error { return pauseRetries(key, .verification) }
                return pauseRetries(key, .response)
            }
        }
        guard !Task.isCancelled else { return .missing(.unavailable) }
        let offline = failure == .offline
        let fallback = offline ? CoverResult.missing(.offline) : pauseRetries(key, failure)
        if let old, old.policy?.stale(now(), disconnected: offline) == true { return .loaded(old.image) }
        return fallback
    }

    private func pauseRetries(_ key: String, _ issue: CoverResult.Issue) -> CoverResult {
        guard !Task.isCancelled else { return .missing(.unavailable) }
        let until = max(suppressed[key]?.until ?? .distantPast, now().addingTimeInterval(900))
        suppressed[key] = Backoff(until: until)
        return .missing(issue, retryAfter: until)
    }
}
