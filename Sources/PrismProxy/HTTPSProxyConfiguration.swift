import CFNetwork
import Foundation
import Network
import PrismCore

extension ProbeTransportRoute {
    /// Require the resolved explicit proxy for HTTPS. System observation uses
    /// the normal system configuration, including any PAC rules.
    public func configureHTTPSProxy(in configuration: URLSessionConfiguration) throws {
        var settings: [String: Any] = [
            kCFNetworkProxiesHTTPEnable as String: 0,
            kCFNetworkProxiesHTTPSEnable as String: 0,
            kCFNetworkProxiesSOCKSEnable as String: 0,
            kCFNetworkProxiesProxyAutoConfigEnable as String: 0,
            kCFNetworkProxiesProxyAutoDiscoveryEnable as String: 0,
            kCFNetworkProxiesExceptionsList as String: [String](),
            kCFNetworkProxiesExcludeSimpleHostnames as String: 0,
        ]
        var proxy: ProxyConfiguration
        switch self {
        case .systemObservation:
            return
        case let .httpConnect(host, port):
            let endpoint = try Self.proxyEndpoint(host, port)
            proxy = ProxyConfiguration(httpCONNECTProxy: endpoint)
            settings[kCFNetworkProxiesHTTPEnable as String] = 1
            settings[kCFNetworkProxiesHTTPProxy as String] = host
            settings[kCFNetworkProxiesHTTPPort as String] = Int(port)
            settings[kCFNetworkProxiesHTTPSEnable as String] = 1
            settings[kCFNetworkProxiesHTTPSProxy as String] = host
            settings[kCFNetworkProxiesHTTPSPort as String] = Int(port)
        case let .socks5(host, port):
            let endpoint = try Self.proxyEndpoint(host, port)
            proxy = ProxyConfiguration(socksv5Proxy: endpoint)
            settings[kCFNetworkProxiesSOCKSEnable as String] = 1
            settings[kCFNetworkProxiesSOCKSProxy as String] = host
            settings[kCFNetworkProxiesSOCKSPort as String] = Int(port)
        }

        configuration.connectionProxyDictionary = settings
        proxy.allowFailover = false
        configuration.proxyConfigurations = [proxy]
    }

    private static func proxyEndpoint(_ host: String, _ port: UInt16) throws -> NWEndpoint {
        guard !host.isEmpty, port > 0, let endpointPort = NWEndpoint.Port(rawValue: port) else {
            throw URLError(.cannotConnectToHost)
        }
        return .hostPort(host: NWEndpoint.Host(host), port: endpointPort)
    }
}

