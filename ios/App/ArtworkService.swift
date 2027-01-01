import Foundation
import CoreGraphics

// Only fixed, local explanations reach the view. Never display server text,
// URLs, cache identifiers or underlying network errors.
enum CoverResult {
    enum Issue: Equatable {
        case unavailable, unmapped, localOnly, offline, connection, verification, response, image, noTransform
        case http(Int), providerPaused, retryPaused, denied, reopen
    }

    case loaded(CGImage, discardAfter: Date? = nil)
    case missing(Issue, retryAfter: Date? = nil)

    var image: CGImage? {
        if case .loaded(let image, _) = self { return image }
        return nil
    }
}

// Minted only in a track navigation button action. View reconstruction,
// section switches and foreground transitions cannot create another grant.
final class TrackOpening: @unchecked Sendable {
    private let lock = NSLock()
    private var unused = true
    private let request: CoverRequest
    private let version: UInt64

    init(_ request: CoverRequest, version: UInt64) {
        self.request = request
        self.version = version
    }

    func invalidate() { lock.withLock { unused = false } }

    fileprivate func consume(_ request: CoverRequest, version: UInt64) -> Bool {
        lock.withLock {
            defer { unused = false }
            return unused && self.request == request && self.version == version
        }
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
        let provider: CoverProvider
        var waiters: [UUID: CheckedContinuation<CoverResult, Never>] = [:]
        var task: Task<Void, Never>?
    }
    private var flights: [String: Flight] = [:]
    private var queue = [CoverRequest]()
    private var running = 0
    private var trackRunning = false
    private var cleanup: Task<Void, Never>?
    private var denied = Set<CoverProvider>()
    private var providerKeys = [CoverProvider: Set<String>]()
    private var cooldowns = [CoverProvider: Date]()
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
        cache = ArtworkCache(root: root, now: now)
        if transport is DirectArtworkTransport {
            for provider in [CoverProvider.zophar, .libretro] {
                if UserDefaults.standard.bool(forKey: "artwork.denied." + provider.policy.host) {
                    denied.insert(provider)
                }
            }
        }
        self.transport = transport
        self.now = now
        self.pause = pause
    }

    @discardableResult
    func configure(_ version: UInt64, packages: [String: CollectionCatalog], enabled: Set<CoverProvider>,
                   ownerGeneration: UUID? = nil, clear: Bool) -> Bool {
        guard version > generation else { return false }
        providerKeys.removeAll()
        var keys = Set<String>()
        for package in packages.values {
            keys.insert(package.collection.generation.uuidString)
            for request in package.covers.values where enabled.contains(request.provider) {
                guard !denied.contains(request.provider) else { continue }
                if request.provider == .zophar {
                    guard let ownerGeneration, ownerGeneration == package.collection.generation,
                          request.ownerGeneration == ownerGeneration else { continue }
                }
                providerKeys[request.provider, default: []].insert(request.key)
                keys.insert(request.key)
            }
        }
        return apply(version, keys: keys, clear: clear)
    }

    @discardableResult
    func configure(_ version: UInt64, keys: Set<String>, clear: Bool = false) -> Bool {
        // Synthetic tests inject a mock. Live configuration must go through
        // the installed collection and independent consent checks above.
        guard !(transport is DirectArtworkTransport) else { return false }
        return apply(version, keys: keys, clear: clear)
    }

    private func apply(_ version: UInt64, keys: Set<String>, clear: Bool) -> Bool {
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
        cleanup?.cancel()
        if clear { return cache.clear() }
        cache.retain(keys)
        purgeExpired()
        return true
    }

    // Only local deletion is scheduled. Recheck wall time on foreground,
    // relaunch and every lookup, even if iOS suspended the cleanup task.
    func purgeExpired() {
        cleanup?.cancel()
        guard let deadline = cache.purgeExpired() else { return }
        let delay = max(1, min(ArtworkPolicy.ceiling, deadline.timeIntervalSince(now())))
        cleanup = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            await self?.purgeExpired()
        }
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

    func cover(_ request: CoverRequest, version: UInt64, opening: TrackOpening? = nil) async -> CoverResult {
        let key = request.key, observer = UUID()
        guard version == generation, !Task.isCancelled else { return .missing(.unavailable) }
        if denied.contains(request.provider) { return .missing(.denied) }
        guard allowed.contains(key) else { return .missing(.unavailable) }
        providerKeys[request.provider, default: []].insert(key)
        // A restored or reappearing page is cache-only for both providers.
        if opening?.consume(request, version: version) != true {
            if let hit = cache.lookup(key), let policy = hit.policy, policy.fresh(now()) {
                return .loaded(hit.image, discardAfter: policy.discardAfter)
            }
            return .missing(.reopen)
        }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { waiter in
                if flights[key] == nil {
                    flights[key] = Flight(provider: request.provider)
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
        while running < 3, let index = queue.firstIndex(where: { !trackRunning || $0.provider != .zophar }) {
            let request = queue.remove(at: index), key = request.key
            guard let id = flights[key]?.id else { continue }
            if request.provider == .zophar { trackRunning = true }
            running += 1
            flights[key]?.task = Task {
                let result = await load(request)
                if flights[key]?.id == id, let flight = flights.removeValue(forKey: key) {
                    for waiter in flight.waiters.values { waiter.resume(returning: result) }
                }
                if request.provider == .zophar { trackRunning = false }
                running -= 1
                start()
            }
        }
    }

    private func load(_ request: CoverRequest) async -> CoverResult {
        let key = request.key
        guard !Task.isCancelled else { return .missing(.unavailable) }
        guard !denied.contains(request.provider) else { return .missing(.denied) }
        let old = cache.lookup(key)
        if let old, old.policy?.fresh(now()) == true { return .loaded(old.image, discardAfter: old.policy?.discardAfter) }
        let conditions = old?.policy?.conditions ?? [:]
        var failure = CoverResult.Issue.connection
        let provider = request.provider
        let attempts = provider.policy.retriesTransientFailure ? 2 : 1
        for attempt in 0..<attempts {
            let sent = now()
            guard !Task.isCancelled else { return .missing(.unavailable) }
            let cooldown = cooldowns[provider] ?? .distantPast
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
                let policy = ArtworkPolicy(headers, sent: sent, now: received, prior: response.status == 304 ? old?.policy : nil,
                                           provider: provider, status: response.status)
                let wait = ArtworkPolicy.delay(headers["retry-after"], now: received)
                switch response.status {
                case 200:
                    if !policy.storable { cache.remove(key) }
                    try response.checkImage(for: provider)
                    // All stored renditions are transformed. Do not process
                    // a no-transform response, even when already small.
                    guard !policy.noTransform else { cache.remove(key); return .missing(.noTransform) }
                    guard let result = try? ArtworkImage.decode(response.bytes, kind: provider.policy.format.decoder) else {
                        return pauseRetries(key, .image)
                    }
                    try Task.checkCancellation()
                    cache.save(key, image: result, policy: policy)
                    if policy.discardAfter != nil { purgeExpired() }
                    return .loaded(result, discardAfter: policy.discardAfter)
                case 304:
                    if !policy.storable || old?.policy?.expired(received) == true { cache.remove(key) }
                    guard !policy.noTransform, let old, old.policy?.expired(received) == false,
                          (headers["content-type"]?.lowercased() ?? provider.policy.format.rawValue) == provider.policy.format.rawValue,
                          (headers["content-encoding"] ?? "identity").lowercased() == "identity",
                          old.policy?.matches304(headers) == true,
                          response.bytes.isEmpty else { throw ArtworkFailure.invalid }
                    cache.save(key, image: old.image, policy: policy)
                    if provider == .zophar { purgeExpired() }
                    return .loaded(old.image, discardAfter: policy.discardAfter)
                case 401, 403, 407, 451:
                    stopProvider(provider, except: key)
                    return .missing(.http(response.status))
                case 429, 503:
                    let until = deferProvider(provider, until: received.addingTimeInterval(max(900, wait)))
                    if response.status == 503, let old, old.policy?.stale(received, disconnected: false) == true {
                        return .loaded(old.image, discardAfter: old.policy?.discardAfter)
                    }
                    return .missing(.http(response.status), retryAfter: until)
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
                if attempt + 1 < attempts && (suppressed[key]?.until ?? .distantPast) <= now() {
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
        if let old, old.policy?.stale(now(), disconnected: offline) == true { return .loaded(old.image, discardAfter: old.policy?.discardAfter) }
        return fallback
    }

    private func stopProvider(_ provider: CoverProvider, except key: String) {
        denied.insert(provider)
        if transport is DirectArtworkTransport {
            UserDefaults.standard.set(true, forKey: "artwork.denied." + provider.policy.host)
        }
        cache.remove(key)
        for other in providerKeys[provider] ?? [] { cache.remove(other) }
        queue.removeAll { $0.provider == provider }
        for (other, flight) in flights where other != key && flight.provider == provider {
            flights.removeValue(forKey: other)
            flight.task?.cancel()
            for waiter in flight.waiters.values { waiter.resume(returning: .missing(.denied)) }
        }
    }

    // Another transfer can extend the provider pause while fetch is suspended.
    private func deferProvider(_ provider: CoverProvider, until date: Date) -> Date {
        let until = max(cooldowns[provider] ?? .distantPast, date)
        cooldowns[provider] = until
        return until
    }

    private func pauseRetries(_ key: String, _ issue: CoverResult.Issue) -> CoverResult {
        guard !Task.isCancelled else { return .missing(.unavailable) }
        let until = max(suppressed[key]?.until ?? .distantPast, now().addingTimeInterval(900))
        suppressed[key] = Backoff(until: until)
        return .missing(issue, retryAfter: until)
    }
}
