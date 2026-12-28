import CryptoKit
import Foundation
import PrismCore
import Testing
@testable import PrismProxy

private let entryFixtureKey = SymmetricKey(data: Data(repeating: 9, count: 32))

private actor EntryMappingFixture {
    private var responses: [MihomoEndpoint: Data]

    init(proxies: String, rules: String = #"{"rules":[{"type":"Match","proxy":"Select"}]}"#) {
        responses = [
            .version: Data(#"{"version":"v1.fixture","meta":true}"#.utf8),
            .configs: Data(#"{"mode":"Rule","mixed-port":8123,"port":0,"socks-port":0,"tun":{"enable":false}}"#.utf8),
            .proxies: Data(proxies.utf8),
            .rules: Data(rules.utf8),
            .connections: Data(#"{"connections":null}"#.utf8),
        ]
    }

    nonisolated func client() -> MihomoReadOnlyClient {
        MihomoReadOnlyClient { endpoint, _ in try await self.response(for: endpoint) }
    }

    func setProxies(_ proxies: String) { responses[.proxies] = Data(proxies.utf8) }

    private func response(for endpoint: MihomoEndpoint) throws -> Data {
        guard let data = responses[endpoint] else { throw MihomoClientError.unavailable }
        return data
    }
}

private func makeEntryInspector(_ fixture: EntryMappingFixture, settings: AppSettings = .init()) -> PrismProxyInspector {
    let discovery = ProxyDiscoveryCoordinator(
        systemProxyReader: SystemProxyReader { .init() },
        autoClients: { [fixture.client()] },
        manualClient: { _ in nil }
    )
    return PrismProxyInspector(settings: settings, discovery: discovery, pathKey: entryFixtureKey)
}

private let selectorGraph = """
{"proxies":{
  "Select":{"type":"Selector","now":"NodeA","all":["NodeA","NodeB"]},
  "NodeA":{"type":"Vless","server":"203.0.113.10"},
  "NodeB":{"type":"Vless","server":"203.0.113.20"},
  "DIRECT":{"type":"Direct"},"REJECT":{"type":"Reject"}
}}
"""

@Test func trustworthySelectorMappingResolvesActualEntryAndRotatesOnSelectionChange() async throws {
    let fixture = EntryMappingFixture(proxies: selectorGraph)
    let inspector = makeEntryInspector(fixture)
    let first = try await inspector.snapshot()
    #expect(await inspector.icmpEntryResolution() == .resolved(entryIPv4: "203.0.113.10"))
    // Server metadata must never leak into the projected snapshot.
    let encoded = String(decoding: try JSONEncoder().encode(first), as: UTF8.self)
    #expect(!encoded.contains("203.0.113.10"))
    #expect(!encoded.contains("203.0.113.20"))

    await fixture.setProxies(selectorGraph.replacingOccurrences(of: #""now":"NodeA""#, with: #""now":"NodeB""#))
    let second = try await inspector.snapshot()
    #expect(second.serviceRoutes[.chatgpt]?.routeEpochID != first.serviceRoutes[.chatgpt]?.routeEpochID)
    #expect(await inspector.icmpEntryResolution() == .resolved(entryIPv4: "203.0.113.20"))
}

@Test func chainedDialerUsesFirstUpstreamEntryNotTerminalExit() async throws {
    let graph = """
    {"proxies":{
      "Select":{"type":"Selector","now":"Exit","all":["Exit"]},
      "Exit":{"type":"Vless","server":"203.0.113.30","dialer-proxy":"Dialer"},
      "Dialer":{"type":"Selector","now":"Entry","all":["Entry"]},
      "Entry":{"type":"Vless","server":"203.0.113.40"}
    }}
    """
    let inspector = makeEntryInspector(EntryMappingFixture(proxies: graph))
    _ = try await inspector.snapshot()
    #expect(await inspector.icmpEntryResolution() == .resolved(entryIPv4: "203.0.113.40"))
}

@Test func loadBalancedAndMissingOrLoopbackMetadataAreConservative() async throws {
    let loadBalanced = """
    {"proxies":{
      "Select":{"type":"LoadBalance","all":["NodeA","NodeB"]},
      "NodeA":{"type":"Vless","server":"203.0.113.10"},
      "NodeB":{"type":"Vless","server":"203.0.113.20"}
    }}
    """
    let balanced = makeEntryInspector(EntryMappingFixture(proxies: loadBalanced))
    _ = try await balanced.snapshot()
    #expect(await balanced.icmpEntryResolution() == .unavailable(.entryMappingAmbiguous))

    let missing = """
    {"proxies":{
      "Select":{"type":"Selector","now":"NodeA","all":["NodeA"]},
      "NodeA":{"type":"Vless"}
    }}
    """
    let noMetadata = makeEntryInspector(EntryMappingFixture(proxies: missing))
    _ = try await noMetadata.snapshot()
    #expect(await noMetadata.icmpEntryResolution() == .unavailable(.entryHostUnidentified))

    let loopback = """
    {"proxies":{
      "Select":{"type":"Selector","now":"NodeA","all":["NodeA"]},
      "NodeA":{"type":"Vless","server":"127.0.0.1"}
    }}
    """
    let loopbackInspector = makeEntryInspector(EntryMappingFixture(proxies: loopback))
    _ = try await loopbackInspector.snapshot()
    #expect(await loopbackInspector.icmpEntryResolution() == .unavailable(.entryHostUnidentified))

    let linkLocal = """
    {"proxies":{
      "Select":{"type":"Selector","now":"NodeA","all":["NodeA"]},
      "NodeA":{"type":"Vless","server":"169.254.10.20"}
    }}
    """
    let linkLocalInspector = makeEntryInspector(EntryMappingFixture(proxies: linkLocal))
    _ = try await linkLocalInspector.snapshot()
    #expect(await linkLocalInspector.icmpEntryResolution() == .unavailable(.entryHostUnidentified))
}

@Test func directRouteHasNoProxyEntry() async throws {
    let direct = """
    {"proxies":{"Select":{"type":"Selector","now":"DIRECT","all":["DIRECT"]},"DIRECT":{"type":"Direct"}}}
    """
    let inspector = makeEntryInspector(EntryMappingFixture(proxies: direct))
    _ = try await inspector.snapshot()
    #expect(await inspector.icmpEntryResolution() == .unavailable(.directRoute))
}

@Test func splitServicesWithDifferentEntriesAreAmbiguous() async throws {
    let graph = """
    {"proxies":{
      "A":{"type":"Selector","now":"NodeA","all":["NodeA"]},
      "B":{"type":"Selector","now":"NodeB","all":["NodeB"]},
      "NodeA":{"type":"Vless","server":"203.0.113.10"},
      "NodeB":{"type":"Vless","server":"203.0.113.20"}
    }}
    """
    let rules = """
    {"rules":[
      {"type":"Domain","payload":"chatgpt.com","proxy":"A"},
      {"type":"Match","proxy":"B"}
    ]}
    """
    let inspector = makeEntryInspector(EntryMappingFixture(proxies: graph, rules: rules))
    _ = try await inspector.snapshot()
    #expect(await inspector.icmpEntryResolution() == .unavailable(.entryMappingAmbiguous))
}

/// Opt-in local read-only check against the controller that is already running
/// on this Mac. It never prints or stores node names, servers, or credentials.
@Test func localRealControllerEntryResolutionIfAuthorized() async throws {
    guard ProcessInfo.processInfo.environment["PRISM_RUN_LOCAL_CONTROLLER_TEST"] == "1" else { return }
    let settings = AppSettings(proxyDiscoveryPreference: .autoDiscover)
    let inspector = PrismProxyInspector(
        settings: settings, discovery: ProxyDiscoveryCoordinator(), pathKey: SymmetricKey(size: .bits256)
    )
    let snapshot = try await inspector.snapshot()
    #expect(snapshot.isControllerReachable)
    #expect(snapshot.isProxyPortConfigured)
    switch await inspector.icmpEntryResolution() {
    case let .resolved(ipv4):
        #expect(IcmpEntryAddress.normalizedRemoteIPv4(ipv4) == ipv4)
    case let .unavailable(reason):
        #expect([.entryHostUnidentified, .entryMappingAmbiguous, .directRoute].contains(reason))
    }
}
