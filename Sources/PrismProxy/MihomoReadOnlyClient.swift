import Darwin
import Foundation
import PrismCore

public struct MihomoReadOnlyClient: Sendable {
    typealias ReadResponse = @Sendable (MihomoEndpoint, ContinuousClock.Instant) async throws -> Data

    private let readResponse: ReadResponse
    let controller: MihomoController?
    let timeout: Duration

    public init(unixSocketPath: String, timeout: Duration = .seconds(1)) throws {
        guard unixSocketPath.hasPrefix("/"), !unixSocketPath.utf8.contains(0),
              unixSocketPath.utf8.count < MemoryLayout.size(ofValue: sockaddr_un().sun_path)
        else { throw MihomoClientError.invalidController }
        self.init(controller: .unix(unixSocketPath), timeout: timeout, secretStore: nil, secretAccount: nil)
    }

    public init(
        controllerURL: URL, timeout: Duration = .seconds(1),
        secretStore: (any KeychainSecretStoreProtocol)? = nil, secretAccount: String? = nil
    ) throws {
        let controller = try MihomoController(url: controllerURL)
        self.init(controller: controller, timeout: timeout, secretStore: secretStore, secretAccount: secretAccount)
    }

    private init(
        controller: MihomoController, timeout: Duration,
        secretStore: (any KeychainSecretStoreProtocol)?, secretAccount: String?
    ) {
        self.controller = controller
        self.timeout = timeout
        readResponse = { endpoint, deadline in
            var secret: String?
            if let secretStore, let secretAccount {
                secret = try await withMihomoDeadline(deadline) {
                    do {
                        guard let data = try await secretStore.readSecret(for: secretAccount) else { return nil }
                        guard let value = String(data: data, encoding: .utf8), !value.isEmpty,
                              value.utf8.allSatisfy({ (33...126).contains($0) })
                        else { throw MihomoClientError.secretUnavailable }
                        return value
                    } catch {
                        try Task.checkCancellation()
                        throw MihomoClientError.secretUnavailable
                    }
                }
            }
            return try await MihomoHTTP.get(endpoint, from: controller, secret: secret, before: deadline)
        }
    }

    init(timeout: Duration = .seconds(1), readResponse: @escaping ReadResponse) {
        controller = nil
        self.timeout = timeout
        self.readResponse = readResponse
    }

    public static func discoverUnixSocketPaths() -> [String] {
        let uid = getuid()
        return [
            "/var/run/clash-verge-service/users/\(uid)/verge-mihomo.sock",
            "/var/run/clash-verge-service/verge-mihomo.sock",
            "/var/run/mihomo/mihomo.sock",
            "/var/run/mihomo.sock",
            "/tmp/verge/verge-mihomo.sock",
            "/tmp/mihomo.sock",
        ].filter { path in
            var info = stat()
            return lstat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFSOCK
                && (info.st_uid == uid || info.st_uid == 0)
        }
    }

    public func version() async throws -> String {
        try await decode(.version, as: MihomoVersion.self, before: .now.advanced(by: timeout)).version
    }

    func state(before deadline: ContinuousClock.Instant) async throws -> MihomoState {
        let cutoff = min(deadline, .now.advanced(by: timeout))
        async let version = decode(.version, as: MihomoVersion.self, before: cutoff)
        async let config = decode(.configs, as: MihomoConfig.self, before: cutoff)
        async let proxies = project(.proxies, before: cutoff, transform: MihomoProxies.init)
        async let rules = decode(.rules, as: MihomoRules.self, before: cutoff)
        return try await MihomoState(version: version.version, config: config, proxies: proxies, rules: rules)
    }

    func matchingChains(for context: ProbeRouteContext, before deadline: ContinuousClock.Instant) async throws -> [String]? {
        let start = ContinuousClock.now
        let wallTime = Date()
        let match = try await decode(.connections, as: MihomoConnectionMatch.self, before: min(deadline, start.advanced(by: timeout))) {
            $0.userInfo[.probeMatch] = ProbeConnectionMatchContext(probe: context, capturedAt: Date())
        }
        let (seconds, attoseconds) = start.duration(to: .now).components
        let elapsed = Double(seconds) + Double(attoseconds) / 1e18
        guard abs(Date().timeIntervalSince(wallTime) - elapsed) < 0.1 else { return nil }
        return match.chains
    }

    private func decode<T: Decodable & Sendable>(
        _ endpoint: MihomoEndpoint, as type: T.Type, before deadline: ContinuousClock.Instant,
        configure: @Sendable (JSONDecoder) -> Void = { _ in }
    ) async throws -> T {
        try await project(endpoint, before: deadline) { body in
            let decoder = JSONDecoder()
            configure(decoder)
            return try decoder.decode(type, from: body)
        }
    }

    private func project<T: Sendable>(
        _ endpoint: MihomoEndpoint, before deadline: ContinuousClock.Instant,
        transform: @Sendable (Data) throws -> T
    ) async throws -> T {
        do {
            let body = try await readResponse(endpoint, deadline)
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { throw MihomoClientError.timedOut }
            let projection = try transform(body)
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { throw MihomoClientError.timedOut }
            return projection
        } catch {
            try Task.checkCancellation()
            if let safeError = error as? MihomoClientError { throw safeError }
            if error is DecodingError { throw MihomoClientError.invalidJSON }
            throw MihomoClientError.unavailable
        }
    }
}

private struct MihomoVersion: Decodable, Sendable {
    let version: String

    private enum CodingKeys: String, CodingKey { case version }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        version = safeLabel(try values.decode(String.self, forKey: .version))
    }
}

struct MihomoState: Sendable {
    let version: String
    let config: MihomoConfig
    let proxies: MihomoProxies
    let rules: MihomoRules
}

struct MihomoConfig: Decodable, Sendable {
    struct Tun: Decodable, Sendable {
        let enable: Bool?
        let stack: String?
        let device: String?
    }

    let mode: ProxyMode
    let mixedPort: UInt16?
    let httpPort: UInt16?
    let socksPort: UInt16?
    let interfaceName: String?
    let tun: Tun?

    private enum CodingKeys: String, CodingKey {
        case mode, tun
        case mixedPort = "mixed-port"
        case httpPort = "port"
        case socksPort = "socks-port"
        case interfaceName = "interface-name"
    }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        mode = ProxyMode(rawValue: try values.decodeIfPresent(String.self, forKey: .mode)?.lowercased() ?? "") ?? .unknown
        mixedPort = Self.port(try values.decodeIfPresent(Int.self, forKey: .mixedPort))
        httpPort = Self.port(try values.decodeIfPresent(Int.self, forKey: .httpPort))
        socksPort = Self.port(try values.decodeIfPresent(Int.self, forKey: .socksPort))
        interfaceName = try values.decodeIfPresent(String.self, forKey: .interfaceName).map(safeLabel)
        tun = try values.decodeIfPresent(Tun.self, forKey: .tun)
    }

    private static func port(_ value: Int?) -> UInt16? {
        guard let value, value > 0 else { return nil }
        return UInt16(exactly: value)
    }
}

struct MihomoProxies: Sendable {
    struct Entry: Sendable {
        let type: String
        let now: String?
        let all: [String]?
        let dialer: String?
        let emptyFallback: String?
        /// Optional literal server metadata exposed by some read-only controllers.
        /// Never projected into snapshots, logs, diagnostics, or persisted state.
        let server: String?
    }

    private let entries: [Data: Entry]

    init(_ body: Data) throws {
        // NSDictionary keeps distinct UTF-8 policy names that Swift String equality folds together.
        guard let root = (try? JSONSerialization.jsonObject(with: body)) as? NSDictionary,
              let proxies = root["proxies"] as? NSDictionary else { throw MihomoClientError.invalidJSON }
        var entries: [Data: Entry] = [:]
        for (key, value) in proxies {
            try Task.checkCancellation()
            guard let name = key as? String, let entry = value as? NSDictionary,
                  let type = entry["type"] as? String else { continue }
            entries[Data(name.utf8)] = Entry(
                type: type, now: entry["now"] as? String, all: entry["all"] as? [String],
                dialer: entry["dialer-proxy"] as? String, emptyFallback: entry["emptyFallback"] as? String,
                server: entry["server"] as? String
            )
        }
        self.entries = entries
    }

    subscript(name: String) -> Entry? { entries[Data(name.utf8)] }
}

struct MihomoRules: Decodable, Sendable {
    struct Rule: Decodable, Sendable {
        struct Extra: Decodable, Sendable { let disabled: Bool? }

        let type: String
        let payload: String?
        let proxy: String
        let extra: Extra?
    }

    let rules: [Rule]
}

private extension CodingUserInfoKey {
    static let probeMatch = Self(rawValue: "com.jqbuilds.Prism.connection-match")!
}

private struct ProbeConnectionMatchContext: Sendable {
    let probe: ProbeRouteContext
    let capturedAt: Date
}

private struct MihomoConnectionMatch: Decodable, Sendable {
    let chains: [String]?

    private enum ListKeys: String, CodingKey { case connections }
    private enum ConnectionKeys: String, CodingKey { case chains, metadata, start }

    init(from decoder: any Decoder) throws {
        let root = try decoder.container(keyedBy: ListKeys.self)
        guard let context = decoder.userInfo[.probeMatch] as? ProbeConnectionMatchContext,
              root.contains(.connections), try !root.decodeNil(forKey: .connections) else {
            chains = nil
            return
        }
        var rows = try root.nestedUnkeyedContainer(forKey: .connections)
        var matched: [String]?
        while !rows.isAtEnd {
            try Task.checkCancellation()
            let row = try rows.superDecoder().container(keyedBy: ConnectionKeys.self)
            guard let metadata = try? row.decode(Metadata.self, forKey: .metadata),
                  metadata.matches(context.probe),
                  let start = try? row.decode(String.self, forKey: .start),
                  let time = (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(start))
                    ?? (try? Date.ISO8601FormatStyle().parse(start)),
                  time >= context.probe.startedAt.addingTimeInterval(-0.1),
                  time <= context.capturedAt.addingTimeInterval(0.1)
            else { continue }
            guard matched == nil, let value = try? row.decode([String].self, forKey: .chains),
                  !value.isEmpty, value.count <= 64, value.allSatisfy({ !$0.isEmpty })
            else {
                chains = nil
                return
            }
            matched = value
        }
        chains = matched
    }

    private struct Metadata: Decodable {
        private enum CodingKeys: String, CodingKey {
            case network, sourceIP, sourcePort, inboundIP, inboundPort, host, destinationIP, destinationPort
        }

        private let values: KeyedDecodingContainer<CodingKeys>

        init(from decoder: any Decoder) throws {
            values = try decoder.container(keyedBy: CodingKeys.self)
        }

        func matches(_ probe: ProbeRouteContext) -> Bool {
            guard probe.localPort > 0, probe.targetPort > 0, text(.network)?.lowercased() == "tcp",
                  port(.sourcePort) == probe.localPort, port(.destinationPort) == probe.targetPort,
                  let source = text(.sourceIP), let address = IPIdentity(source),
                  address == IPIdentity(probe.localAddress)
            else { return false }
            if let inbound = probe.inboundAddress {
                guard let actual = text(.inboundIP).flatMap(IPIdentity.init), actual == IPIdentity(inbound)
                else { return false }
            }
            if let inboundPort = probe.inboundPort, port(.inboundPort) != inboundPort { return false }
            if let ip = IPIdentity(probe.targetHost) {
                return (text(.host).flatMap(IPIdentity.init) ?? text(.destinationIP).flatMap(IPIdentity.init)) == ip
            }
            let target = normalizedHost(probe.targetHost)
            return !target.isEmpty && text(.host).map(normalizedHost) == target
        }

        private func text(_ key: CodingKeys) -> String? { try? values.decode(String.self, forKey: key) }

        private func port(_ key: CodingKeys) -> UInt16? {
            (try? values.decode(UInt16.self, forKey: key)) ?? text(key).flatMap { UInt16($0) }
        }
    }
}

func safeLabel(_ value: String) -> String {
    let redacted = PrivacySanitizer.redact(value)
    let visible = redacted.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) || $0.value == 0x200D }
    return String(String.UnicodeScalarView(visible).prefix(160))
}

func normalizedHost(_ value: String) -> String {
    let withoutRoot = value.hasSuffix(".") ? String(value.dropLast()) : value
    var parts = URLComponents()
    parts.scheme = "https"
    parts.host = withoutRoot
    return (parts.url?.host() ?? withoutRoot).lowercased()
}

private struct IPIdentity: Equatable {
    let bytes: [UInt8]

    init?(_ endpoint: ProbeEndpointAddress) {
        switch endpoint {
        case .loopbackIPv4: self.init("127.0.0.1")
        case .loopbackIPv6: self.init("::1")
        case let .interfaceIP(value): self.init(value)
        }
    }

    init?(_ input: String) {
        let value = String(input.prefix(while: { $0 != "%" }))
            .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        var v4 = in_addr()
        if value.withCString({ inet_pton(AF_INET, $0, &v4) }) == 1 {
            bytes = withUnsafeBytes(of: &v4) { Array($0) }
            return
        }
        var v6 = in6_addr()
        guard value.withCString({ inet_pton(AF_INET6, $0, &v6) }) == 1 else { return nil }
        let ipv6 = withUnsafeBytes(of: &v6) { Array($0) }
        let mappedIPv4 = ipv6.prefix(10).allSatisfy { $0 == 0 } && ipv6[10] == 255 && ipv6[11] == 255
        bytes = mappedIPv4 ? Array(ipv6.suffix(4)) : ipv6
    }
}
