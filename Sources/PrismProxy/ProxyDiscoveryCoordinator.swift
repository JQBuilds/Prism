import CFNetwork
import Foundation
import PrismCore

public struct SystemProxyReader: Sendable {
    public struct Endpoint: Sendable, Hashable {
        public let host: String
        public let port: UInt16

        public init?(host: String, port: UInt16) {
            let host = host.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !host.isEmpty, port > 0, host.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
                  host.rangeOfCharacter(from: .controlCharacters) == nil
            else { return nil }
            self.host = host
            self.port = port
        }
    }

    public struct Settings: Sendable, Hashable {
        public let http: Endpoint?
        public let https: Endpoint?
        public let socks: Endpoint?

        public init(http: Endpoint? = nil, https: Endpoint? = nil, socks: Endpoint? = nil) {
            self.http = http
            self.https = https
            self.socks = socks
        }

        var hasProxy: Bool { http != nil || https != nil || socks != nil }

        func transport(scheme: String?) -> ProbeTransportRoute? {
            let preferred = scheme?.lowercased() == "https" ? https : http
            if let preferred { return .httpConnect(host: preferred.host, port: preferred.port) }
            if let socks { return .socks5(host: socks.host, port: socks.port) }
            if let other = https ?? http { return .httpConnect(host: other.host, port: other.port) }
            return nil
        }
    }

    private let readSettings: @Sendable () -> Settings

    public init() { readSettings = Self.readSystemSettings }

    init(readSettings: @escaping @Sendable () -> Settings) { self.readSettings = readSettings }

    public func read() -> Settings { readSettings() }

    private static func readSystemSettings() -> Settings {
        guard let dictionary = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any]
        else { return Settings() }
        return Settings(
            http: endpoint(dictionary, "HTTP"),
            https: endpoint(dictionary, "HTTPS"),
            socks: endpoint(dictionary, "SOCKS")
        )
    }

    private static func endpoint(_ values: [String: Any], _ key: String) -> Endpoint? {
        guard (values[key + "Enable"] as? NSNumber)?.boolValue == true,
              let host = values[key + "Proxy"] as? String,
              let value = values[key + "Port"] as? Int, let port = UInt16(exactly: value)
        else { return nil }
        return Endpoint(host: host, port: port)
    }
}

public struct ProxyDiscoveryCoordinator: Sendable {
    struct Selection: Sendable {
        let source: ProxySourceKind
        var client: MihomoReadOnlyClient?
        var state: MihomoState?
        var systemProxy: SystemProxyReader.Settings?
        var manualProxy: SystemProxyReader.Endpoint?

        func transport(scheme: String?) -> ProbeTransportRoute {
            if let config = state?.config {
                return ProxyDiscoveryCoordinator.controllerTransport(
                    mixed: config.mixedPort, http: config.httpPort, socks: config.socksPort
                )
            }
            if let transport = systemProxy?.transport(scheme: scheme) { return transport }
            if let manualProxy { return .httpConnect(host: manualProxy.host, port: manualProxy.port) }
            return .systemObservation
        }
    }

    private let systemProxyReader: SystemProxyReader
    private let autoClients: @Sendable () -> [MihomoReadOnlyClient]
    private let manualClient: @Sendable (AppSettings) -> MihomoReadOnlyClient?

    public init(
        systemProxyReader: SystemProxyReader = SystemProxyReader(),
        manualUnixSocketPath: String? = nil, secretStore: (any KeychainSecretStoreProtocol)? = nil,
        secretAccount: String? = nil, controllerTimeout: Duration = .seconds(1)
    ) {
        self.init(
            systemProxyReader: systemProxyReader,
            autoClients: {
                MihomoReadOnlyClient.discoverUnixSocketPaths().compactMap {
                    try? MihomoReadOnlyClient(unixSocketPath: $0, timeout: controllerTimeout)
                }
            },
            manualClient: { settings in
                if let manualUnixSocketPath {
                    return try? MihomoReadOnlyClient(unixSocketPath: manualUnixSocketPath, timeout: controllerTimeout)
                }
                guard let url = settings.manualControllerURL else { return nil }
                return try? MihomoReadOnlyClient(
                    controllerURL: url, timeout: controllerTimeout, secretStore: secretStore, secretAccount: secretAccount
                )
            }
        )
    }

    init(
        systemProxyReader: SystemProxyReader, autoClients: @escaping @Sendable () -> [MihomoReadOnlyClient],
        manualClient: @escaping @Sendable (AppSettings) -> MihomoReadOnlyClient?
    ) {
        self.systemProxyReader = systemProxyReader
        self.autoClients = autoClients
        self.manualClient = manualClient
    }

    func discover(settings: AppSettings, before deadline: ContinuousClock.Instant) async throws -> Selection {
        let preference = settings.proxyDiscoveryPreference
        if preference == .autoDiscover {
            for client in autoClients() {
                if let selection = try await read(client, source: .mihomoUnixSocket, before: deadline) { return selection }
            }
        }
        if preference == .autoDiscover || preference == .manualController, let client = manualClient(settings),
           let selection = try await read(client, source: .manualController, before: deadline) {
            return selection
        }
        try Task.checkCancellation()
        if preference == .autoDiscover || preference == .manualController || preference == .systemProxyOnly {
            let system = systemProxyReader.read()
            if system.hasProxy { return Selection(source: .systemProxy, systemProxy: system) }
        }
        if preference == .autoDiscover || preference == .manualController || preference == .manualProxyPort,
           let manual = Self.manualProxy(settings) {
            return Selection(source: .manualProxyPort, manualProxy: manual)
        }
        return Selection(source: .systemObservationDegraded)
    }

    public func resolveTransportRoute(
        for endpoint: ProbeEndpoint, settings: AppSettings, snapshot: ProxySnapshot
    ) -> ProbeTransportRoute {
        switch snapshot.sourceKind {
        case .mihomoUnixSocket, .manualController:
            return Self.controllerTransport(mixed: snapshot.mixedPort, http: snapshot.httpPort, socks: snapshot.socksPort)
        case .systemProxy:
            if let route = systemProxyReader.read().transport(scheme: endpoint.url.scheme) { return route }
            return Self.controllerTransport(mixed: nil, http: snapshot.httpPort, socks: snapshot.socksPort)
        case .manualProxyPort:
            guard let proxy = Self.manualProxy(settings) else {
                if let port = snapshot.httpPort {
                    return .httpConnect(host: settings.manualProxyHost ?? "127.0.0.1", port: port)
                }
                return .systemObservation
            }
            return .httpConnect(host: proxy.host, port: proxy.port)
        case .systemObservationDegraded:
            return Self.controllerTransport(mixed: snapshot.mixedPort, http: snapshot.httpPort, socks: snapshot.socksPort)
        }
    }

    private func read(
        _ client: MihomoReadOnlyClient, source: ProxySourceKind, before deadline: ContinuousClock.Instant
    ) async throws -> Selection? {
        do {
            let state = try await client.state(before: deadline)
            return Selection(source: source, client: client, state: state)
        } catch {
            try Task.checkCancellation()
            return nil
        }
    }

    private static func manualProxy(_ settings: AppSettings) -> SystemProxyReader.Endpoint? {
        guard let port = settings.manualProxyPort else { return nil }
        return SystemProxyReader.Endpoint(host: settings.manualProxyHost ?? "127.0.0.1", port: port)
    }

    private static func controllerTransport(mixed: UInt16?, http: UInt16?, socks: UInt16?) -> ProbeTransportRoute {
        if let port = mixed ?? http { return .httpConnect(host: "127.0.0.1", port: port) }
        if let socks { return .socks5(host: "127.0.0.1", port: socks) }
        return .systemObservation
    }
}
