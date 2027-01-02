import Foundation

enum ArtworkFailure: Error {
    case invalid, offline, transient, blocked, mediaType, tooLarge
}

typealias ArtworkHeaders = [String: String]

struct ArtworkResponse {
    let status: Int
    let headers: ArtworkHeaders
    var bytes = Data()

    func checkImage(for provider: CoverProvider) throws {
        guard headers["content-type"]?.lowercased() == provider.policy.format.rawValue else { throw ArtworkFailure.mediaType }
        guard bytes.count <= ArtworkHTTP.limit else { throw ArtworkFailure.tooLarge }
        guard status == 200, (headers["content-encoding"] ?? "identity").lowercased() == "identity",
              !bytes.isEmpty, headers["content-range"] == nil,
              headers["content-length"].map({ Int($0) == bytes.count }) ?? true else {
            throw ArtworkFailure.invalid
        }
    }
}

// Single HTTP/1.x response, connection close. No redirects or challenge
// handling. Bound both framing overhead and body independently of length.
struct ArtworkHTTP {
    private let provider: CoverProvider

    init(for request: CoverRequest) { provider = request.provider }

    private var pending = Data()
    private var response: ArtworkResponse?
    private var chunked = false
    private var chunk: Int?
    private var length: Int?
    private var framing = 0
    static let limit = 4 << 20

    mutating func receive(_ input: Data, eof: Bool = false) throws -> ArtworkResponse? {
        guard input.count <= Self.limit + 65536 else { throw ArtworkFailure.tooLarge }
        pending.append(input)
        if response == nil {
            guard let boundary = pending.range(of: Data([13,10,13,10])) else {
                guard pending.count <= 32768, !eof else { throw ArtworkFailure.invalid }
                return nil
            }
            guard boundary.upperBound - pending.startIndex <= 32768 else { throw ArtworkFailure.invalid }
            let head = pending[..<boundary.lowerBound]
            guard head.allSatisfy({ $0 == 13 || $0 == 10 || $0 == 9 || (32...126).contains($0) }) else { throw ArtworkFailure.invalid }
            let lines = String(decoding: head, as: UTF8.self).components(separatedBy: "\r\n")
            let status = lines[0].split(separator: " ")
            guard status.count >= 2, ["HTTP/1.0","HTTP/1.1"].contains(status[0]),
                  status[1].count == 3, let code = Int(status[1]), (200...599).contains(code) else { throw ArtworkFailure.invalid }
            var headers = ArtworkHeaders()
            for line in lines.dropFirst() {
                guard let split = line.firstIndex(of: ":"), split != line.startIndex,
                      line[..<split].allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }),
                      !line.contains("\r"), !line.contains("\n") else { throw ArtworkFailure.invalid }
                let name = line[..<split].lowercased()
                let value = line[line.index(after: split)...].trimmingCharacters(in: .whitespaces)
                if let prior = headers[name] {
                    guard ["cache-control","vary","set-cookie","link"].contains(name) else { throw ArtworkFailure.invalid }
                    headers[name] = prior + "," + value
                } else { headers[name] = value }
            }
            pending.removeSubrange(..<boundary.upperBound)
            response = ArtworkResponse(status: code, headers: headers)
            guard code == 200 else { return response }
            if let transfer = headers["transfer-encoding"] {
                guard transfer.lowercased() == "chunked", headers["content-length"] == nil else { throw ArtworkFailure.invalid }
                chunked = true
            }
            if let value = headers["content-length"] {
                guard value.allSatisfy(\.isNumber), let size = Int(value), size > 0 else { throw ArtworkFailure.invalid }
                guard size <= Self.limit else { throw ArtworkFailure.tooLarge }
                length = size
            }
            guard headers["content-type"]?.lowercased() == provider.policy.format.rawValue else { throw ArtworkFailure.mediaType }
            guard (headers["content-encoding"] ?? "identity").lowercased() == "identity" else { throw ArtworkFailure.invalid }
        }
        if !chunked {
            guard pending.count <= Self.limit else { throw ArtworkFailure.tooLarge }
            if let length, pending.count > length { throw ArtworkFailure.invalid }
            if pending.count == length || eof {
                response?.bytes = pending
                try response?.checkImage(for: provider)
                return response
            }
            return nil
        }
        let crlf = Data([13,10])
        while !pending.isEmpty {
            if chunk == nil {
                guard let line = pending.range(of: crlf) else {
                    guard pending.count <= 16 else { throw ArtworkFailure.invalid }
                    break
                }
                let digits = String(decoding: pending[..<line.lowerBound], as: UTF8.self)
                framing += digits.utf8.count + 4
                guard framing <= 65536, digits.count <= 16, digits.allSatisfy(\.isHexDigit),
                      let count = Int(digits, radix: 16) else { throw ArtworkFailure.invalid }
                guard count <= Self.limit - response!.bytes.count else { throw ArtworkFailure.tooLarge }
                chunk = count
                pending.removeSubrange(..<line.upperBound)
            }
            guard let count = chunk, pending.count >= count + 2 else { break }
            guard pending.dropFirst(count).starts(with: crlf) else { throw ArtworkFailure.invalid }
            response?.bytes.append(pending.prefix(count))
            pending.removeFirst(count + 2)
            if count == 0 {
                guard pending.isEmpty else { throw ArtworkFailure.invalid }
                try response?.checkImage(for: provider)
                return response
            }
            chunk = nil
        }
        if eof { throw ArtworkFailure.invalid }
        return nil
    }
}

struct ArtworkPolicy: Codable {
    static let ceiling: TimeInterval = 30 * 86400
    let headers: ArtworkHeaders
    let received: Date
    let expiry: Date
    let discardAfter: Date?
    let storable: Bool
    let noTransform: Bool
    private let validate: Bool
    private let mandatory: Bool
    private let staleAllowance: TimeInterval?

    static func date(_ text: String?) -> Date? {
        guard let text else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE',' dd MMM yyyy HH':'mm':'ss 'GMT'"
        guard let parsed = formatter.date(from: text), formatter.string(from: parsed) == text else { return nil }
        return parsed
    }

    static func delay(_ value: String?, now: Date) -> TimeInterval {
        guard let value else { return 0 }
        if value.utf8.allSatisfy({ (48...57).contains($0) }), let seconds = Double(value) {
            return min(seconds, Date.distantFuture.timeIntervalSince(now))
        }
        return date(value)?.timeIntervalSince(now) ?? 0
    }

    init(_ response: ArtworkHeaders, sent: Date, now: Date, prior: ArtworkPolicy? = nil,
         provider: CoverProvider = .libretro, status: Int = 200) {
        received = now
        discardAfter = provider == .zophar ? now.addingTimeInterval(Self.ceiling) : nil
        var fields = prior?.headers ?? [:]
        for key in ["cache-control","expires","vary","etag","last-modified","pragma"] {
            if let value = response[key] { fields[key] = value }
        }
        headers = fields
        let vary = (fields["vary"] ?? "").lowercased().split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        // Only request fields invariant across this policy version may vary.
        let matches = vary.allSatisfy { ["accept","accept-encoding","host","user-agent"].contains($0) }
        var directives = [String: [String]]()
        for part in (fields["cache-control"] ?? "").lowercased().split(separator: ",") {
            let pair = part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let name = pair[0].trimmingCharacters(in: .whitespaces)
            let value = pair.count == 2 ? pair[1].trimmingCharacters(in: CharacterSet(charactersIn: " \t\"")) : ""
            directives[name, default: []].append(value)
        }
        func seconds(_ value: String) -> Double? {
            guard !value.isEmpty, value.utf8.allSatisfy({ (48...57).contains($0) }), let number = Double(value), number.isFinite else { return nil }
            return min(number, 2147483648)
        }
        noTransform = directives["no-transform"] != nil
        storable = matches && directives["no-store"] == nil && !noTransform
        let serverDate = Self.date(response["date"])
        let date = serverDate ?? now
        let expires = Self.date(fields["expires"])
        let age = seconds(response["age"] ?? "0")
        let invalid = age == nil || (response["date"] != nil && serverDate == nil)
            || (fields["expires"] != nil && expires == nil)
            || now < sent || (directives["max-age"]?.count ?? 0) > 1
        validate = invalid || directives["no-cache"] != nil || fields["pragma"]?.lowercased().contains("no-cache") == true
            || (directives["max-age"].map { seconds($0[0]) == nil } ?? false)
        mandatory = directives["must-revalidate"] != nil
        staleAllowance = directives["stale-if-error"].flatMap { $0.count == 1 ? seconds($0[0]) : 0 }
        var lifetime = directives["max-age"].flatMap { seconds($0[0]) }
            ?? expires?.timeIntervalSince(date) ?? 0
        // Heuristics apply only to a cacheable representation, never to
        // negative responses or a malformed or restrictive expiry.
        if provider == .zophar, status == 200 || (status == 304 && prior != nil),
           storable, !validate, !mandatory, fields["expires"] == nil,
           directives.keys.allSatisfy({ ["public", "private"].contains($0) }),
           let serverDate, let modified = Self.date(fields["last-modified"]), serverDate > modified {
            lifetime = serverDate.timeIntervalSince(modified) / 10
        }
        let initialAge = max(now.timeIntervalSince(date), (age ?? 0) + max(0, now.timeIntervalSince(sent)))
        expiry = now.addingTimeInterval(min(Self.ceiling, max(0, lifetime) - initialAge))
    }

    func expired(_ now: Date) -> Bool { discardAfter.map { now >= $0 } ?? false }

    func fresh(_ now: Date) -> Bool { storable && !validate && received <= now && now < expiry && !expired(now) }

    func stale(_ now: Date, disconnected: Bool) -> Bool {
        guard storable, !validate, !mandatory, !expired(now), now >= received, now >= expiry else { return false }
        if let allowance = staleAllowance { return allowance > 0 && now.timeIntervalSince(expiry) <= allowance }
        return disconnected
    }

    private static func opaqueTag(_ value: String?) -> Substring? {
        guard let value, value.range(of: #"\A(W/)?"[!#-~]*"\z"#, options: .regularExpression) != nil else { return nil }
        return value.dropFirst(value.hasPrefix("W/") ? 2 : 0)
    }

    var conditions: ArtworkHeaders {
        var result = ArtworkHeaders()
        if let tag = headers["etag"], Self.opaqueTag(tag) != nil {
            result["If-None-Match"] = tag
        }
        if let modified = headers["last-modified"], Self.date(modified) != nil {
            result["If-Modified-Since"] = modified
        }
        return result
    }

    func matches304(_ fields: ArtworkHeaders) -> Bool {
        let sent = conditions
        guard !sent.isEmpty else { return false }
        if let tag = fields["etag"] {
            guard let received = Self.opaqueTag(tag) else { return false }
            return received == Self.opaqueTag(sent["If-None-Match"])
        }
        if let modified = fields["last-modified"] { return modified == sent["If-Modified-Since"] }
        return true
    }
}
