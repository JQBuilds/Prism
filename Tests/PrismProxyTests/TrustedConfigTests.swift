import CryptoKit
import Foundation
import PrismCore
import Testing
@testable import PrismProxy

private let trustedKey = SymmetricKey(data: Data(repeating: 11, count: 32))

private actor TrustedControllerFixture {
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

private func makeInspector(_ fixture: TrustedControllerFixture, settings: AppSettings = .init()) -> PrismProxyInspector {
    let discovery = ProxyDiscoveryCoordinator(
        systemProxyReader: SystemProxyReader { .init() },
        autoClients: { [fixture.client()] }, manualClient: { _ in nil }
    )
    return PrismProxyInspector(settings: settings, discovery: discovery, pathKey: trustedKey)
}

private func writeConfig(_ text: String) throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appending(path: "prism-config-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let url = dir.appending(path: "clash-verge.yaml")
    try Data(text.utf8).write(to: url)
    return url
}

private let selectorProxies = """
{"proxies":{
  "Select":{"type":"Selector","now":"Node A","all":["Node A","Node B"]},
  "Node A":{"type":"Vless"},"Node B":{"type":"Vless"},"DIRECT":{"type":"Direct"}
}}
"""

private let selectorConfig = """
mode: rule
proxies:
- name: "Node A"
  type: vless
  server: 203.0.113.10
  port: 443
  uuid: synthetic-fixture-secret
- name: Node B
  type: trojan
  server: 203.0.113.20
  port: 443
proxy-groups:
- name: Select
  type: select
  proxies:
    - Node A
    - Node B
"""

@Test func trustedConfigMatchesControllerSelectedNodeAndTracksChanges() async throws {
    let configURL = try writeConfig(selectorConfig)
    defer { try? FileManager.default.removeItem(at: configURL.deletingLastPathComponent()) }
    let fixture = TrustedControllerFixture(proxies: selectorProxies)
    let inspector = makeInspector(fixture)
    _ = try await inspector.snapshot()
    #expect(await inspector.trustedConfigICMPEntry(configURL: configURL) == .resolved(entryIPv4: "203.0.113.10"))

    await fixture.setProxies(selectorProxies.replacingOccurrences(of: #""now":"Node A""#, with: #""now":"Node B""#))
    _ = try await inspector.snapshot()
    #expect(await inspector.trustedConfigICMPEntry(configURL: configURL) == .resolved(entryIPv4: "203.0.113.20"))

    // Config changes are re-read and never persisted or projected.
    try Data(selectorConfig.replacingOccurrences(of: "203.0.113.20", with: "203.0.113.21").utf8).write(to: configURL)
    #expect(await inspector.trustedConfigICMPEntry(configURL: configURL) == .resolved(entryIPv4: "203.0.113.21"))
}

@Test func trustedConfigFollowsConfigDialerChainButRejectsCyclesAndDuplicates() async throws {
    let graph = """
    {"proxies":{
      "Select":{"type":"Selector","now":"Exit","all":["Exit"]},
      "Exit":{"type":"Vless"},"Entry":{"type":"Vless"}
    }}
    """
    let chainConfig = """
    proxies:
    - name: Exit
      type: vless
      server: 203.0.113.30
      dialer-proxy: Entry
    - name: Entry
      type: vless
      server: 203.0.113.40
    """
    let chainURL = try writeConfig(chainConfig)
    defer { try? FileManager.default.removeItem(at: chainURL.deletingLastPathComponent()) }
    let chainInspector = makeInspector(TrustedControllerFixture(proxies: graph))
    _ = try await chainInspector.snapshot()
    #expect(await chainInspector.trustedConfigICMPEntry(configURL: chainURL) == .resolved(entryIPv4: "203.0.113.40"))

    let cycleConfig = """
    proxies:
    - name: Exit
      type: vless
      server: 203.0.113.30
      dialer-proxy: Entry
    - name: Entry
      type: vless
      server: 203.0.113.40
      dialer-proxy: Exit
    """
    let cycleURL = try writeConfig(cycleConfig)
    defer { try? FileManager.default.removeItem(at: cycleURL.deletingLastPathComponent()) }
    #expect(await chainInspector.trustedConfigICMPEntry(configURL: cycleURL) == .unavailable(.trustedConfigAmbiguous))

    let duplicateConfig = """
    proxies:
    - name: Exit
      type: vless
      server: 203.0.113.30
    - name: Exit
      type: vless
      server: 203.0.113.31
    """
    let duplicateURL = try writeConfig(duplicateConfig)
    defer { try? FileManager.default.removeItem(at: duplicateURL.deletingLastPathComponent()) }
    #expect(await chainInspector.trustedConfigICMPEntry(configURL: duplicateURL) == .unavailable(.trustedConfigAmbiguous))
}

@Test func trustedConfigIsConservativeForProviderMissingDirectAndInvalidServers() async throws {
    let fixture = TrustedControllerFixture(proxies: selectorProxies)
    let inspector = makeInspector(fixture)
    _ = try await inspector.snapshot()

    let missingURL = URL(fileURLWithPath: "/tmp/prism-nonexistent-\(UUID().uuidString).yaml")
    #expect(await inspector.trustedConfigICMPEntry(configURL: missingURL) == .unavailable(.trustedConfigUnavailable))

    for (name, server) in [("Node A", "127.0.0.1"), ("Node A", "entry.example.test"), ("Node A", "169.254.1.1")] {
        let text = "proxies:\n- name: \(name)\n  type: vless\n  server: \(server)\n"
        let url = try writeConfig(text)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        #expect(await inspector.trustedConfigICMPEntry(configURL: url) == .unavailable(.trustedConfigUnavailable))
    }

    let providerURL = try writeConfig("""
    proxy-providers:
      remote:
        type: http
        url: https://example.test/provider
    proxies: []
    """)
    defer { try? FileManager.default.removeItem(at: providerURL.deletingLastPathComponent()) }
    #expect(await inspector.trustedConfigICMPEntry(configURL: providerURL) == .unavailable(.trustedConfigUnavailable))

    let directGraph = """
    {"proxies":{"Select":{"type":"Selector","now":"DIRECT","all":["DIRECT"]},"DIRECT":{"type":"Direct"}}}
    """
    let directInspector = makeInspector(TrustedControllerFixture(proxies: directGraph))
    _ = try await directInspector.snapshot()
    #expect(await directInspector.trustedConfigICMPEntry(configURL: providerURL) == .unavailable(.directRoute))
}

@Test func trustedConfigUsesExactUTF8NodeNames() async throws {
    let composed = "节点-é"
    let decomposed = "节点-e\u{301}"
    let graph = """
    {"proxies":{
      "Select":{"type":"Selector","now":"\(decomposed)","all":["\(composed)","\(decomposed)"]},
      "\(composed)":{"type":"Vless"},"\(decomposed)":{"type":"Vless"}
    }}
    """
    let config = """
    proxies:
    - name: "\(composed)"
      type: vless
      server: 203.0.113.10
    - name: "\(decomposed)"
      type: vless
      server: 203.0.113.20
    """
    let url = try writeConfig(config)
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let inspector = makeInspector(TrustedControllerFixture(proxies: graph))
    _ = try await inspector.snapshot()
    #expect(await inspector.trustedConfigICMPEntry(configURL: url) == .resolved(entryIPv4: "203.0.113.20"))
}

/// Opt-in read-only check against the real local Clash Verge config and the
/// already running controller. It never prints or persists node names, servers,
/// config text, or credentials.
@Test func localRealTrustedConfigResolutionIfAuthorized() async throws {
    guard ProcessInfo.processInfo.environment["PRISM_RUN_LOCAL_CONTROLLER_TEST"] == "1" else { return }
    let configURL = PrismTrustedConfig.clashVergeConfigURL
    guard FileManager.default.fileExists(atPath: configURL.path) else { return }
    let settings = AppSettings(proxyDiscoveryPreference: .autoDiscover)
    let inspector = PrismProxyInspector(
        settings: settings, discovery: ProxyDiscoveryCoordinator(), pathKey: SymmetricKey(size: .bits256)
    )
    _ = try await inspector.snapshot()
    switch await inspector.trustedConfigICMPEntry(configURL: configURL) {
    case let .resolved(ipv4):
        #expect(IcmpEntryAddress.normalizedRemoteIPv4(ipv4) == ipv4)
    case let .unavailable(reason):
        #expect([
            .trustedConfigUnavailable, .trustedConfigAmbiguous, .directRoute,
            .entryHostUnidentified, .entryMappingAmbiguous,
        ].contains(reason))
    }
}
