import Darwin
import Foundation
import Security
import Network

protocol ArtworkTransport: Sendable {
    func fetch(_ request: CoverRequest, conditions: ArtworkHeaders) async throws -> ArtworkResponse
}

enum PublicPeer {
    // Conservative exclusions from the IANA special-purpose registries.
    // Reject mapped, transition, translation and scoped addresses outright.
    static func accepts(_ a: [UInt8]) -> Bool {
        if a.count == 4 {
            switch (a[0], a[1], a[2]) {
            case (0,_,_), (10,_,_), (100,64...127,_), (127,_,_), (169,254,_), (172,16...31,_),
                 (192,0,0), (192,0,2), (192,31,196), (192,52,193), (192,88,99), (192,168,_),
                 (192,175,48), (198,18...19,_), (198,51,100), (203,0,113), (224...,_,_): return false
            default: return true
            }
        }
        guard a.count == 16, a[0] & 0xe0 == 0x20 else { return false }
        return !(a[0] == 0x20 && a[1] == 1 && a[2] <= 1)
            && !a.starts(with: [0x20,1,0xd,0xb8]) && !a.starts(with: [0x20,2])
            && !a.starts(with: [0x26,0x20,0,0x4f,0x80,0])
            && !(a[0] == 0x3f && a[1] == 0xff && a[2] < 16)
    }

    // Validate the entire snapshot before attempting any address. Only
    // TCP reachability failures may advance to another approved endpoint.
    static func select(_ answers: [[UInt8]], local: [Subnet],
                       connect: (Int, Bool) throws -> Void) throws {
        guard !answers.isEmpty, answers.allSatisfy({ ip in
            accepts(ip) && !local.contains(where: { $0.contains(ip) })
        }) else { throw ArtworkFailure.blocked }
        var order = Array(answers.indices)
        if let other = order.firstIndex(where: { answers[$0].count != answers[0].count }) {
            order.swapAt(1, other)
        }
        for index in order {
            do {
                try connect(index, index == order.last)
                return
            } catch ArtworkFailure.transient { continue }
        }
        throw ArtworkFailure.transient
    }

    static func address(_ ptr: UnsafePointer<sockaddr>, port: Bool) -> [UInt8]? {
        let raw = UnsafeRawPointer(ptr)
        switch Int32(ptr.pointee.sa_family) {
        case AF_INET:
            guard ptr.pointee.sa_len == MemoryLayout<sockaddr_in>.size else { return nil }
            let v = raw.loadUnaligned(as: sockaddr_in.self)
            guard !port || v.sin_port == UInt16(443).bigEndian else { return nil }
            return withUnsafeBytes(of: v.sin_addr) { Array($0) }
        case AF_INET6:
            guard ptr.pointee.sa_len == MemoryLayout<sockaddr_in6>.size else { return nil }
            let v = raw.loadUnaligned(as: sockaddr_in6.self)
            guard !port || (v.sin6_port == UInt16(443).bigEndian && v.sin6_scope_id == 0) else { return nil }
            return withUnsafeBytes(of: v.sin6_addr) { Array($0) }
        default: return nil
        }
    }

    struct Subnet {
        let address: [UInt8]
        let mask: [UInt8]

        func contains(_ ip: [UInt8]) -> Bool {
            ip.count == address.count && ip.indices.allSatisfy { (address[$0] ^ ip[$0]) & mask[$0] == 0 }
        }
    }

    // Globally assigned addresses can still be on the same local link.
    // Darwin shortens IPv4 masks by omitting trailing zero octets.
    static func localNetworks() throws -> [Subnet] {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0, let first else { throw ArtworkFailure.blocked }
        defer { freeifaddrs(first) }
        var local = [Subnet]()
        var item: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = item?.pointee {
            if let p = entry.ifa_addr, let ip = address(p, port: false) {
                var mask = [UInt8](repeating: 255, count: ip.count)
                if let netmask = entry.ifa_netmask {
                    let offset = ip.count == 4 ? 4 : 8
                    let bytes = UnsafeRawBufferPointer(start: netmask, count: Int(netmask.pointee.sa_len))
                    guard bytes.count > offset else { throw ArtworkFailure.blocked }
                    for i in ip.indices { mask[i] = offset + i < bytes.count ? bytes[offset+i] : 0 }
                }
                local.append(Subnet(address: ip, mask: mask))
            }
            item = entry.ifa_next
        }
        return local
    }
}

extension CoverRequest {
    func httpRequest(conditions: ArtworkHeaders) throws -> Data {
        let policy = provider.policy
        var lines = ["GET \(path) HTTP/1.1", "Host: \(policy.host)", "Connection: close",
                     "Accept: \(policy.format.rawValue)", "Accept-Encoding: identity"]
        for (name,value) in conditions {
            guard ["If-Modified-Since","If-None-Match"].contains(name),
                  value.utf8.allSatisfy({ (32...126).contains($0) }) else { throw ArtworkFailure.blocked }
            lines.append(name + ": " + value)
        }
        return Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
    }
}

struct DirectArtworkTransport: ArtworkTransport {
    // A blocked system resolver cannot hold a caller past its deadline or
    // cause unbounded worker creation. Expired lookups never open a socket.
    // A cancelled caller can return before its resolver or socket exits.
    // Serialize the worker itself too, within the global three-worker cap.
    private static let trackWorker = NSLock()
    private static let workers: OperationQueue = {
        let queue = OperationQueue()
        queue.qualityOfService = .utility
        queue.maxConcurrentOperationCount = 3
        return queue
    }()

    func fetch(_ request: CoverRequest, conditions: ArtworkHeaders) async throws -> ArtworkResponse {
        guard !request.synthetic, request.provider != .zophar || request.ownerGeneration != nil else { throw ArtworkFailure.blocked }
        let transfer = DirectTransfer()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                transfer.begin(continuation)
                DispatchQueue.global().asyncAfter(deadline: transfer.deadline) {
                    transfer.finish(.failure(ArtworkFailure.transient))
                }
                Self.workers.addOperation {
                    let run = { try transfer.run(request, conditions) }
                    transfer.finish(Result {
                        if request.provider == .zophar { return try Self.trackWorker.withLock(run) }
                        return try run()
                    })
                }
            }
        } onCancel: { transfer.finish(.failure(CancellationError())) }
    }
}

// Use an OS TLS session over the exact inspected descriptor. NWParameters'
// preferNoProxies still permits proxy fallback. No proxy, URL loader, trust
// network fetch, cookie jar, redirect handler or shared cache participates.
private final class DirectTransfer: @unchecked Sendable {
    let deadline = DispatchTime.now() + .seconds(15)
    private let lock = NSLock()
    private var done = false
    private var continuation: CheckedContinuation<ArtworkResponse, Error>?
    private var fd: Int32 = -1 // owned exclusively by the worker

    func begin(_ observer: CheckedContinuation<ArtworkResponse, Error>) {
        lock.lock()
        defer { lock.unlock() }
        if done { observer.resume(throwing: CancellationError()) }
        else { continuation = observer }
    }

    func finish(_ result: Result<ArtworkResponse, Error>) {
        lock.lock()
        done = true
        let observer = continuation
        continuation = nil
        lock.unlock()
        observer?.resume(with: result)
    }

    private var active: Bool { lock.withLock { !done && DispatchTime.now() < deadline } }

    private func wait(_ events: Int32, until: DispatchTime = .distantFuture) -> Bool {
        var descriptor = pollfd(fd: fd, events: Int16(events), revents: 0)
        while active && DispatchTime.now() < until {
            let n = poll(&descriptor, 1, 50)
            if n > 0 { return active && descriptor.revents & Int16(events) != 0 }
            if n < 0 && errno != EINTR { break }
        }
        return false
    }

    private func connectVerified(_ provider: CoverProvider) throws {
        guard active else { throw CancellationError() }
        // Resolve only on a usable path. A name lookup failure by itself is
        // not evidence of disconnection and cannot authorize stale reuse.
        let monitor = NWPathMonitor()
        let ready = DispatchSemaphore(value: 0)
        monitor.pathUpdateHandler = { _ in ready.signal() }
        monitor.start(queue: .global(qos: .utility))
        let initial = ready.wait(timeout: min(deadline, .now() + .seconds(1)))
        let path = monitor.currentPath
        monitor.cancel()
        guard active else { throw CancellationError() }
        if initial == .success && path.status == .unsatisfied &&
            path.unsatisfiedReason == .notAvailable { throw ArtworkFailure.offline }
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        hints.ai_protocol = IPPROTO_TCP
        hints.ai_flags = AI_NUMERICSERV
        var first: UnsafeMutablePointer<addrinfo>?
        // Absolute DNS name suppresses search-domain suffixes.
        let status = getaddrinfo(provider.policy.host + ".", "443", &hints, &first)
        guard status == 0, let first else {
            throw status == EAI_AGAIN ? ArtworkFailure.transient : ArtworkFailure.blocked
        }
        defer { freeaddrinfo(first) }
        let local = try PublicPeer.localNetworks()
        var item: UnsafeMutablePointer<addrinfo>? = first
        var answers = [[UInt8]](), targets = [addrinfo]()
        while let record = item?.pointee {
            guard answers.count < 64, let address = record.ai_addr, record.ai_addrlen == address.pointee.sa_len,
                  let ip = PublicPeer.address(address, port: true) else { throw ArtworkFailure.blocked }
            targets.append(record)
            answers.append(ip)
            item = record.ai_next
        }
        try PublicPeer.select(answers, local: local) { index, last in
            guard active else { throw CancellationError() }
            let current = try PublicPeer.localNetworks()
            guard answers.allSatisfy({ ip in !current.contains(where: { $0.contains(ip) }) }) else {
                throw ArtworkFailure.blocked
            }
            do {
                try connectTCP(targets[index], expected: answers[index],
                               until: last ? deadline : min(deadline, .now() + .seconds(2)))
            } catch {
                if fd >= 0 { Darwin.close(fd); fd = -1 }
                throw error
            }
        }
    }

    private func connectTCP(_ target: addrinfo, expected: [UInt8], until: DispatchTime) throws {
        guard active else { throw CancellationError() }
        fd = socket(target.ai_family, SOCK_STREAM, IPPROTO_TCP)
        var yes: Int32 = 1
        guard fd >= 0, fcntl(fd, F_SETFL, O_NONBLOCK) == 0,
              setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, 4) == 0, active else { throw ArtworkFailure.blocked }
        if Darwin.connect(fd, target.ai_addr, target.ai_addrlen) != 0 {
            if errno == EACCES || errno == EPERM { throw ArtworkFailure.blocked }
            guard errno == EINPROGRESS, wait(POLLOUT, until: until) else { throw ArtworkFailure.transient }
            var error: Int32 = 0, length: socklen_t = 4
            guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &length) == 0, error == 0 else { throw ArtworkFailure.transient }
        }
        var peer = sockaddr_storage()
        var size = socklen_t(MemoryLayout.size(ofValue: peer))
        let ip = withUnsafeMutablePointer(to: &peer) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { p -> [UInt8]? in
                guard getpeername(fd, p, &size) == 0, size == p.pointee.sa_len else { return nil }
                return PublicPeer.address(p, port: true)
            }
        }
        guard let ip, ip == expected, PublicPeer.accepts(ip),
              try !PublicPeer.localNetworks().contains(where: { $0.contains(ip) }) else { throw ArtworkFailure.blocked }
    }

    private func io(_ length: UnsafeMutablePointer<Int>, read: Bool, operation: (Int, Int) -> Int) -> OSStatus {
        let count = length.pointee
        length.pointee = 0
        while length.pointee < count {
            guard wait(read ? POLLIN : POLLOUT) else { return errSSLClosedAbort }
            let n = operation(length.pointee, count - length.pointee)
            if n < 0 && (errno == EINTR || errno == EAGAIN) { continue }
            guard n > 0 else { return errSSLClosedAbort }
            length.pointee += n
        }
        return noErr
    }

    func run(_ request: CoverRequest, _ conditions: ArtworkHeaders) throws -> ArtworkResponse {
        defer { if fd >= 0 { Darwin.close(fd) } }
        let data = try request.httpRequest(conditions: conditions)
        try connectVerified(request.provider)
        let host = request.provider.policy.host
        guard let tls = SSLCreateContext(nil, .clientSide, .streamType),
              SSLSetProtocolVersionMin(tls, .tlsProtocol12) == noErr,
              SSLSetPeerDomainName(tls, host, host.utf8.count) == noErr,
              SSLSetSessionOption(tls, .breakOnServerAuth, true) == noErr,
              SSLSetConnection(tls, Unmanaged.passUnretained(self).toOpaque()) == noErr,
              SSLSetIOFuncs(tls, { connection, buffer, length in
                  let task = Unmanaged<DirectTransfer>.fromOpaque(connection).takeUnretainedValue()
                  return task.io(length, read: true) { recv(task.fd, buffer + $0, $1, 0) }
              }, { connection, buffer, length in
                  let task = Unmanaged<DirectTransfer>.fromOpaque(connection).takeUnretainedValue()
                  return task.io(length, read: false) { send(task.fd, buffer + $0, $1, 0) }
              }) == noErr else { throw ArtworkFailure.blocked }
        var trust: SecTrust?
        guard SSLHandshake(tls) == errSSLPeerAuthCompleted,
              SSLCopyPeerTrust(tls, &trust) == noErr, let trust,
              SecTrustSetPolicies(trust, SecPolicyCreateSSL(true, host as CFString)) == errSecSuccess,
              SecTrustSetNetworkFetchAllowed(trust, false) == errSecSuccess,
              SecTrustEvaluateWithError(trust, nil), SSLHandshake(tls) == noErr, active else { throw ArtworkFailure.blocked }

        var count = 0
        let status = data.withUnsafeBytes { SSLWrite(tls, $0.baseAddress, $0.count, &count) }
        guard status == noErr, count == data.count else { throw ArtworkFailure.transient }
        var buffer = [UInt8](repeating: 0, count: 16384)
        var parser = ArtworkHTTP(for: request)
        while active {
            let status = SSLRead(tls, &buffer, 16384, &count)
            guard status == noErr || status == errSSLClosedGraceful else { throw ArtworkFailure.transient }
            if let result = try parser.receive(Data(buffer.prefix(count)), eof: status == errSSLClosedGraceful) {
                return result
            }
        }
        throw ArtworkFailure.transient
    }
}
