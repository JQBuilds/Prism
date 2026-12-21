import Darwin
import Foundation
import Network
import PrismCore

struct HTTPHead {
    static let terminator = Data([13, 10, 13, 10])
    /// Upper bound for a complete HTTP/1.1 response head. 64 KiB aligns with
    /// modern HTTPS client limits and still admits origin security headers that
    /// are unusually large (Google serves ~26 KiB of CSP/Permissions-Policy on
    /// some hosts), while bounding the bytes a hostile peer can make us buffer.
    static let maximumHeaderBytes = 65_536
    let status: Int
    let isHTTP11: Bool
    private let fields: [String: [String]]

    init(data: Data) throws {
        guard data.suffix(4) == Self.terminator else { throw ProbeWireError.malformedHTTP }
        let lines = String(decoding: data.dropLast(4), as: UTF8.self).components(separatedBy: "\r\n")
        let statusLine = lines[0].split(separator: " ", maxSplits: 2)
        guard statusLine.count >= 2, ["HTTP/1.0", "HTTP/1.1"].contains(statusLine[0]),
              statusLine[1].count == 3, let status = Int(statusLine[1]), (100...599).contains(status)
        else { throw ProbeWireError.malformedHTTP }
        self.status = status
        isHTTP11 = statusLine[0] == "HTTP/1.1"
        var values: [String: [String]] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { throw ProbeWireError.malformedHTTP }
            let name = line[..<colon]
            guard !name.isEmpty, name.utf8.allSatisfy({
                (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
                    || "!#$%&'*+-.^`_|~".utf8.contains($0)
            }) else { throw ProbeWireError.malformedHTTP }
            let value = line[line.index(after: colon)...]
            guard value.utf8.allSatisfy({ $0 == 9 || $0 >= 32 && $0 != 127 })
            else { throw ProbeWireError.malformedHTTP }
            values[name.lowercased(), default: []].append(value.trimmingCharacters(in: .whitespaces))
        }
        fields = values
    }

    func value(_ name: String) -> String? {
        guard let values = fields[name], values.count == 1 else { return nil }
        return values[0]
    }

    func contains(_ name: String) -> Bool { fields[name] != nil }

    var canKeepAlive: Bool {
        let tokens = fields["connection", default: []].flatMap { $0.lowercased().split(separator: ",") }
            .map { $0.trimmingCharacters(in: .whitespaces) }
        return !tokens.contains("close") && (isHTTP11 || tokens.contains("keep-alive"))
    }

    enum BodyFraming {
        case none, length(Int), chunked, untilClose, invalid
    }

    func bodyFraming(for method: ProbeHTTPMethod) -> BodyFraming {
        if method == .head || status == 204 || status == 304 || (100..<200).contains(status) { return .none }
        if contains("transfer-encoding") {
            guard !contains("content-length"), value("transfer-encoding")?.lowercased() == "chunked"
            else { return .invalid }
            return .chunked
        }
        guard contains("content-length") else { return .untilClose }
        guard let raw = value("content-length"), !raw.isEmpty,
              raw.utf8.allSatisfy({ (48...57).contains($0) }), let length = Int(raw)
        else { return .invalid }
        return length == 0 ? .none : .length(length)
    }
}

struct HTTPResponseStart {
    let head: HTTPHead
    let firstByteAt: ContinuousClock.Instant
    let headersAt: ContinuousClock.Instant
    let eof: Bool
}

struct HTTPBodyPrefix {
    var bytes = Data()
    var complete = false
}

extension ProbeConnection {
    func writeRequest(method: ProbeHTTPMethod, keepAlive: Bool) async throws {
        let connection = keepAlive ? "keep-alive" : "close"
        let request = "\(method.rawValue.uppercased()) \(target.requestPath) HTTP/1.1\r\n"
            + "Host: \(target.authority)\r\n"
            + "User-Agent: PrismProbe/1.0 (read-only health check)\r\n"
            + "Cache-Control: no-cache, no-store\r\nAccept-Encoding: identity\r\n"
            + "Connection: \(connection)\r\n\r\n"
        try await send(Data(request.utf8))
    }

    func readResponseStart() async throws -> HTTPResponseStart {
        // Read wire data in 4 KiB blocks and scan the shared buffer for the
        // header terminator. Any body bytes that arrived with the header stay in
        // the buffer for `readBodyPrefix` instead of being dropped.
        for _ in 0..<5 {
            while true {
                let bytes = readBuffer.bytes
                if let terminator = bytes.range(of: HTTPHead.terminator) {
                    let end = terminator.upperBound
                    let head = try HTTPHead(data: bytes.prefix(end))
                    let firstByteAt = readBuffer.arrival(at: 0) ?? .now
                    let headersAt = readBuffer.arrival(at: end - 1) ?? firstByteAt
                    let eof = readBuffer.isEOF
                    readBuffer.consume(end)
                    if (100..<200).contains(head.status) {
                        guard head.status != 101, !eof else { throw ProbeWireError.malformedHTTP }
                        break
                    }
                    return .init(head: head, firstByteAt: firstByteAt, headersAt: headersAt, eof: eof)
                }
                // Reject only once the buffered prefix exceeds the 64 KiB cap
                // without containing the header terminator. A 4 KiB read block
                // can overshoot the cap by at most one block, so the buffer
                // stays bounded even for a peer that never terminates its head.
                if bytes.count >= HTTPHead.maximumHeaderBytes { throw ProbeWireError.malformedHTTP }
                if readBuffer.isEOF { throw ProbeWireError.endOfStream }
                try await fillReadBuffer()
            }
        }
        throw ProbeWireError.malformedHTTP
    }

    func readBodyPrefix(framing: HTTPHead.BodyFraming, limit: Int) async -> HTTPBodyPrefix {
        var result = HTTPBodyPrefix()
        guard limit > 0 else { return result }
        do {
            switch framing {
            case .none:
                result.complete = true
            case let .length(length):
                try await readBodyBytes(into: &result.bytes, count: min(length, limit))
                result.complete = result.bytes.count == length
            case .untilClose:
                while result.bytes.count < limit {
                    let buffered = readBuffer.take(upTo: limit - result.bytes.count)
                    if !buffered.isEmpty {
                        result.bytes.append(buffered)
                    } else if readBuffer.isEOF {
                        break
                    } else {
                        try await fillReadBuffer()
                    }
                }
            case .chunked:
                var framingAllowance = 16_384
                while result.bytes.count < limit {
                    let line = try await readLine(allowance: &framingAllowance)
                    guard let size = line.split(separator: ";", maxSplits: 1).first, !size.isEmpty,
                          size.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }),
                          let count = Int(size, radix: 16)
                    else { throw ProbeWireError.malformedHTTP }
                    if count == 0 {
                        while try await !readLine(allowance: &framingAllowance).isEmpty {}
                        result.complete = true
                        break
                    }
                    try await readBodyBytes(into: &result.bytes, count: min(count, limit - result.bytes.count))
                    if result.bytes.count == limit { break }
                    guard try await readLine(allowance: &framingAllowance).isEmpty
                    else { throw ProbeWireError.malformedHTTP }
                }
            case .invalid:
                break
            }
        } catch {
            // Headers have already arrived. Keep the prefix for classification and
            // discard the incomplete stream instead of returning it to the pool.
        }
        return result
    }

    private func readBodyBytes(into bytes: inout Data, count: Int) async throws {
        let end = bytes.count + count
        while bytes.count < end {
            let buffered = readBuffer.take(upTo: end - bytes.count)
            if !buffered.isEmpty {
                bytes.append(buffered)
                continue
            }
            if readBuffer.isEOF { throw ProbeWireError.endOfStream }
            try await fillReadBuffer()
        }
    }

    private func readLine(allowance: inout Int) async throws -> String {
        let terminator = Data([13, 10])
        while allowance > 0 {
            let bytes = readBuffer.bytes
            if let range = bytes.range(of: terminator) {
                let line = bytes[..<range.lowerBound]
                guard line.count <= 1_024 else { throw ProbeWireError.malformedHTTP }
                readBuffer.consume(range.upperBound)
                allowance -= range.upperBound
                return String(decoding: line, as: UTF8.self)
            }
            guard bytes.count < 1_024, allowance > bytes.count else { throw ProbeWireError.malformedHTTP }
            if readBuffer.isEOF { throw ProbeWireError.malformedHTTP }
            try await fillReadBuffer()
        }
        throw ProbeWireError.malformedHTTP
    }
}

enum ProbeHTTPClassification {
    static func category(for head: HTTPHead, prefix: Data, endpoint: ProbeEndpoint) -> ProbeOutcomeCategory {
        let status = head.status
        let expected = endpoint.expectedStatusCodes.contains(status)
        let text = String(decoding: prefix, as: UTF8.self).lowercased()
        if head.value("cf-mitigated")?.lowercased() == "challenge"
            || ["just a moment", "challenge-platform", "cf-chl-", "attention required! | cloudflare"].contains(where: text.contains) {
            return .edgeChallenge
        }
        if status == 407 || head.contains("proxy-authenticate")
            || ["err_proxy", "err_tunnel_connection_failed", "proxy authentication required"].contains(where: text.contains)
            || ((502...504).contains(status) && (head.contains("x-proxy-error") || head.contains("x-squid-error"))) {
            return .proxyConnectionFailed
        }
        if status == 511 || ["captive portal", "wi-fi sign in", "network authentication required"].contains(where: text.contains) {
            return .intercepted
        }
        switch status {
        case 200...299:
            return expected ? .success2xx : .endpointDrift
        case 300...399:
            return redirect(head.value("location"), endpoint: endpoint, expected: expected)
        case 401:
            return expected ? .authRequired401 : .endpointDrift
        case 403:
            let blocked = ["unsupported_country", "not available in your", "not available in this country",
                           "region is not supported", "country is not supported", "geo-block"]
            return expected && !blocked.contains(where: text.contains) ? .nonStandardReachable : .policyBlocked403
        case 404:
            return expected ? .notFound404 : .endpointDrift
        case 405:
            return expected ? .methodNotAllowed405 : .endpointDrift
        case 421:
            let openAIRoot = endpoint.serviceID == .chatgpt
                && endpoint.url.host?.lowercased() == "api.openai.com"
                && (endpoint.url.path.isEmpty || endpoint.url.path == "/")
            return expected || openAIRoot ? .nonStandardReachable : .endpointDrift
        case 429:
            return .rateLimited429
        case 451:
            return .policyBlocked403
        case 500...599:
            return .serverError5xx
        default:
            return expected ? .nonStandardReachable : .endpointDrift
        }
    }

    static func retryAfter(_ value: String?, now: Date) -> TimeInterval? {
        guard let value, !value.isEmpty else { return nil }
        if value.utf8.allSatisfy({ (48...57).contains($0) }) {
            return Double(value).flatMap { $0.isFinite ? $0 : nil }
        }
        let dateParser = DateFormatter()
        dateParser.locale = Locale(identifier: "en_US_POSIX")
        dateParser.calendar = Calendar(identifier: .gregorian)
        dateParser.timeZone = TimeZone(secondsFromGMT: 0)
        for format in ["EEE, dd MMM yyyy HH:mm:ss zzz", "EEEE, dd-MMM-yy HH:mm:ss zzz", "EEE MMM d HH:mm:ss yyyy"] {
            dateParser.dateFormat = format
            if let date = dateParser.date(from: value) { return max(0, date.timeIntervalSince(now)) }
        }
        return nil
    }

    private static func redirect(_ location: String?, endpoint: ProbeEndpoint, expected: Bool) -> ProbeOutcomeCategory {
        guard let location, !location.isEmpty, !location.contains("\\"),
              let resolved = URL(string: location, relativeTo: endpoint.url)?.absoluteURL,
              let parts = URLComponents(url: resolved, resolvingAgainstBaseURL: true),
              let rawHost = parts.host, let sourceHost = endpoint.url.host
        else { return .redirectAnomaly }
        let host = normalizedHost(rawHost)
        let source = normalizedHost(sourceHost)
        if isLocalAddress(host) { return .intercepted }
        let authNames: Set<String> = ["login", "signin", "sign-in", "sign_in", "oauth", "oauth2",
                                      "sso", "auth", "accounts", "authenticate", "captive", "portal"]
        let pathNames = parts.path.lowercased().split(whereSeparator: { "/.;".contains($0) })
        if pathNames.contains(where: { authNames.contains(String($0)) })
            || host.split(separator: ".").contains(where: { authNames.contains(String($0)) }) {
            return .redirectAnomaly
        }
        guard parts.scheme?.lowercased() == "https", parts.user == nil, parts.password == nil,
              parts.port == nil || parts.port == 443 || (host == source && parts.port == endpoint.url.port),
              host.contains("."), resolved.standardized != endpoint.url.standardized,
              !(host == source && parts.path == endpoint.url.path && parts.query == endpoint.url.query
                && (parts.port ?? 443) == (endpoint.url.port ?? 443)),
              expected, endpoint.acceptsSameRegistrableDomainRedirects
        else { return .redirectAnomaly }
        let domains: [ServiceID: [String]] = [
            .chatgpt: ["chatgpt.com", "openai.com"],
            .claude: ["anthropic.com", "claude.ai"],
            .gemini: ["google.com", "googleapis.com"],
            .antigravity: ["antigravity.google", "google.com", "googleapis.com"]
        ]
        let sameRegistration = domains[endpoint.serviceID, default: []].contains { domain in
            (source == domain || source.hasSuffix("." + domain)) && (host == domain || host.hasSuffix("." + domain))
        }
        return host == source || sameRegistration ? .redirect3xx : .redirectAnomaly
    }

    private static func normalizedHost(_ host: String) -> String {
        host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]."))
    }

    private static func isLocalAddress(_ host: String) -> Bool {
        if !host.contains(".") && !host.contains(":") { return true }
        if [".localhost", ".local", ".internal", ".home.arpa"].contains(where: host.hasSuffix) { return true }
        var address = in_addr()
        if host.withCString({ inet_aton($0, &address) == 1 }) {
            let value = UInt32(bigEndian: address.s_addr)
            return [0, 10, 127].contains(value >> 24) || value >> 22 == 0x191
                || value >> 20 == 0xAC1 || [0xA9FE, 0xC0A8].contains(value >> 16) || value >> 28 >= 14
        }
        if let ipv6 = IPv6Address(host) {
            let bytes = Array(ipv6.rawValue)
            return bytes[0] & 0xE0 != 0x20
        }
        return false
    }
}
