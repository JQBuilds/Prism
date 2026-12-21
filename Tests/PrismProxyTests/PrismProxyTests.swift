import CryptoKit
import Foundation
import PrismCore
import Testing
@testable import PrismProxy

private let fixtureKey = SymmetricKey(data: Data(repeating: 42, count: 32))

private actor ControllerFixture {
    private var responses: [MihomoEndpoint: Data]
    private var requests: [MihomoEndpoint] = []

    init(
        mode: String = "Rule", proxies: Data = ControllerFixture.splitProxies, rules: Data = ControllerFixture.rules,
        connections: Data = Data(#"{"connections":null}"#.utf8)
    ) {
        responses = [
            .version: Data(#"{"version":"v1.fixture","meta":true}"#.utf8),
            .configs: Self.config(mode),
            .proxies: proxies,
            .rules: rules,
            .connections: connections,
        ]
    }

    nonisolated func client() -> MihomoReadOnlyClient {
        MihomoReadOnlyClient { endpoint, _ in try await self.response(for: endpoint) }
    }

    func set(_ endpoint: MihomoEndpoint, to data: Data) { responses[endpoint] = data }
    func count(_ endpoint: MihomoEndpoint) -> Int { requests.filter { $0 == endpoint }.count }

    private func response(for endpoint: MihomoEndpoint) throws -> Data {
        requests.append(endpoint)
        guard let data = responses[endpoint] else { throw MihomoClientError.unavailable }
        return data
    }

    static func config(_ mode: String, interface: String = "") -> Data {
        Data("""
        {"mode":"\(mode)","interface-name":"\(interface)","mixed-port":8123,"port":0,"socks-port":0,
         "tun":{"enable":true,"stack":"mixed"},
         "authentication":["fixture-auth-value"],"tuic-server":{"private-key":"fixture-private-value"}}
        """.utf8)
    }

    static let splitProxies = Data("""
    {"proxies":{
      "会话 🌈":{"type":"Selector","now":"北端","all":["北端","南端"]},
      "Claude lanes":{"type":"Selector","now":"南端","all":["北端","南端"]},
      "GLOBAL":{"type":"Selector","now":"全局 🌍","all":["全局 🌍"]},
      "全局 🌍":{"type":"Fallback","now":"北端","all":["北端","南端"]},
      "北端":{"type":"Vless","dialer-proxy":""},"南端":{"type":"Socks5"},
      "DIRECT":{"type":"Direct"},"REJECT":{"type":"Reject"}
    }}
    """.utf8)

    static let rules = Data("""
    {"rules":[
      {"type":"Domain","payload":"chatgpt.com","proxy":"REJECT","extra":{"disabled":true}},
      {"type":"Network","payload":"udp","proxy":"REJECT"},
      {"type":"DOMAIN","payload":"chatgpt.com","proxy":"会话 🌈"},
      {"type":"DomainSuffix","payload":"anthropic.com","proxy":"Claude lanes"},
      {"type":"DomainKeyword","payload":"gemini","proxy":"北端"},
      {"type":"Match","payload":"","proxy":"北端"}
    ]}
    """.utf8)

    static func connections(_ context: ProbeRouteContext, chains: [String] = ["北端", "会话 🌈"], ambiguous: Bool = false)
        throws -> Data {
        let date = Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(context.startedAt)
        var metadata: [String: Any] = [
            "network": "tcp", "host": "CHATGPT.COM.", "destinationPort": "443",
            "sourceIP": "::ffff:127.0.0.1", "sourcePort": String(context.localPort),
            "inboundIP": "127.0.0.1", "inboundPort": 8123,
            "processPath": "fixture-irrelevant-process", "remoteDestination": "192.0.2.42",
        ]
        if case let .interfaceIP(address) = context.localAddress { metadata["sourceIP"] = address }
        if case let .interfaceIP(address)? = context.inboundAddress { metadata["inboundIP"] = address }
        func row(_ metadata: [String: Any], _ rowChains: [String] = ["无关节点"], start: String = date) -> [String: Any] {
            ["metadata": metadata, "chains": rowChains, "start": start, "id": "fixture-unrelated-id"]
        }
        let correct = row(metadata, chains)
        var rows = [
            row(metadata.merging(["sourcePort": 9999, "host": "fixture-unrelated.example"], uniquingKeysWith: { _, new in new })),
            row(metadata.merging(["sourceIP": "192.0.2.7"], uniquingKeysWith: { _, new in new })),
            row(metadata.merging(["destinationPort": 444], uniquingKeysWith: { _, new in new })),
            row(metadata.merging(["host": "fixture-unrelated.example"], uniquingKeysWith: { _, new in new })),
            row(metadata, start: "2000-01-01T00:00:00Z"),
            correct,
        ]
        if context.inboundPort != nil {
            rows.append(row(metadata.merging(["inboundPort": 9999], uniquingKeysWith: { _, new in new })))
        }
        if ambiguous { rows.append(correct) }
        return try JSONSerialization.data(withJSONObject: ["connections": rows])
    }
}

private func inspector(_ fixture: ControllerFixture, settings: AppSettings = .init()) -> PrismProxyInspector {
    let discovery = ProxyDiscoveryCoordinator(
        systemProxyReader: SystemProxyReader { .init() }, autoClients: { [fixture.client()] }, manualClient: { _ in nil }
    )
    return PrismProxyInspector(settings: settings, discovery: discovery, pathKey: fixtureKey)
}

private func context(port: UInt16 = 53_421, localAddress: ProbeEndpointAddress = .loopbackIPv4) -> ProbeRouteContext {
    ProbeRouteContext(targetHost: "chatgpt.com", targetPort: 443, localAddress: localAddress,
                      localPort: port, inboundAddress: localAddress == .loopbackIPv4 ? .loopbackIPv4 : .interfaceIP("192.0.2.18"),
                      inboundPort: 8123, startedAt: Date())
}

private func deadline() -> ContinuousClock.Instant { .now.advanced(by: .seconds(2)) }

@Suite(.timeLimit(.minutes(1))) struct PrismProxyTests {
    @Test func ruleGlobalAndDirect() async throws {
        let fixture = ControllerFixture()
        let inspector = inspector(fixture)
        let rule = try await inspector.snapshot()
        #expect(rule.mode == .rule)
        #expect(rule.sourceKind == .mihomoUnixSocket)
        #expect(rule.controllerVersion == "v1.fixture")
        #expect(rule.mixedPort == 8123 && rule.httpPort == nil)
        #expect(rule.tunEnabled == true && rule.tunStack == "mixed")
        #expect(rule.serviceRoutes.count == 4 && rule.isMultiNodeSplit)
        #expect(rule.primaryDisplayNode == nil)
        #expect(rule.serviceRoutes[.chatgpt]?.displayGroupChain == ["会话 🌈"])
        #expect(rule.serviceRoutes[.chatgpt]?.displayNodeName == "北端")
        #expect(rule.serviceRoutes[.claude]?.displayNodeName == "南端")
        #expect(rule.serviceRoutes[.gemini]?.displayNodeName == "北端")
        #expect(rule.serviceRoutes[.antigravity]?.displayNodeName == "北端")

        await fixture.set(.configs, to: ControllerFixture.config("Global"))
        let global = try await inspector.snapshot()
        #expect(global.mode == .global)
        #expect(global.primaryDisplayNode == "北端" && !global.isMultiNodeSplit)
        #expect(global.serviceRoutes[.claude]?.displayGroupChain == ["GLOBAL", "全局 🌍"])
        #expect(global.serviceRoutes.values.allSatisfy { $0.evidenceLevel == .inferredRule })

        await fixture.set(.configs, to: ControllerFixture.config("Direct"))
        let direct = try await inspector.snapshot()
        #expect(direct.mode == .direct && !direct.isMultiNodeSplit)
        #expect(direct.serviceRoutes.values.allSatisfy { $0.isDirect && $0.displayNodeName == "DIRECT" })
        #expect(await fixture.count(.connections) == 0)
    }

    @Test func nestedGroupsRelayAndDialer() async throws {
        let graph = """
        {"proxies":{
          "选择 🎛️":{"type":"Selector","now":"测延迟","all":["测延迟"]},
          "测延迟":{"type":"URLTest","now":"备用","all":["备用"]},
          "备用":{"type":"Fallback","now":"接力","all":["接力"]},
          "接力":{"type":"Relay","all":["前段","末端"]},
          "前段":{"type":"Vless"},
          "末端":{"type":"Socks5","dialer-proxy":"拨号 🧭"},
          "拨号 🧭":{"type":"Selector","now":"上游甲","all":["上游甲","上游乙"]},
          "上游甲":{"type":"Trojan"},"上游乙":{"type":"Trojan"}
        }}
        """
        let fixture = ControllerFixture(
            proxies: Data(graph.utf8), rules: Data(#"{"rules":[{"type":"Match","proxy":"选择 🎛️"}]}"#.utf8)
        )
        let inspector = inspector(fixture)
        let first = try await inspector.snapshot()
        let route = try #require(first.serviceRoutes[.chatgpt])
        #expect(route.displayGroupChain == ["选择 🎛️", "测延迟", "备用", "接力", "前段", "拨号 🧭", "上游甲"])
        #expect(route.displayNodeName == "末端" && route.isMultiHop && !first.isMultiNodeSplit)

        await fixture.set(.proxies, to: Data(graph.replacingOccurrences(of: #""now":"上游甲""#, with: #""now":"上游乙""#).utf8))
        let second = try await inspector.snapshot()
        #expect(second.serviceRoutes[.chatgpt]?.pathID != route.pathID)
        #expect(second.serviceRoutes[.chatgpt]?.displayNodeName == route.displayNodeName)
        #expect(second.serviceRoutes[.chatgpt]?.routeEpochID != route.routeEpochID)

        let cycle = graph.replacingOccurrences(of: #""dialer-proxy":"拨号 🧭""#, with: #""dialer-proxy":"选择 🎛️""#)
        await fixture.set(.proxies, to: Data(cycle.utf8))
        let unresolved = try await inspector.snapshot()
        #expect(unresolved.serviceRoutes[.chatgpt]?.evidenceLevel == .unknown)
    }

    @Test func compatibleEmptyFallbackAndLoadBalance() async throws {
        let graph = """
        {"proxies":{
          "入口":{"type":"Selector","now":"","all":[],"emptyFallback":"兼容"},
          "兼容":{"type":"Compatible"},
          "随机":{"type":"LoadBalance","now":"节点一","all":["节点一","节点二"]},
          "共同":{"type":"LoadBalance","all":["甲","乙"]},
          "甲":{"type":"Selector","now":"节点一","all":["节点一"]},
          "乙":{"type":"Selector","now":"节点一","all":["节点一"]},
          "节点一":{"type":"Vless"},"节点二":{"type":"Vless"}
        }}
        """
        let rules = """
        {"rules":[{"type":"Domain","payload":"chatgpt.com","proxy":"入口"},
        {"type":"DomainSuffix","payload":"anthropic.com","proxy":"随机"},
        {"type":"Match","proxy":"共同"}]}
        """
        let fixture = ControllerFixture(proxies: Data(graph.utf8), rules: Data(rules.utf8))
        let result = try await inspector(fixture).snapshot()
        #expect(result.serviceRoutes[.chatgpt]?.isDirect == true)
        #expect(result.serviceRoutes[.claude]?.evidenceLevel == .unknown)
        #expect(result.serviceRoutes[.claude]?.displayGroupChain == ["随机"])
        #expect(result.serviceRoutes[.gemini]?.displayNodeName == "节点一")
    }

    @Test func canonicallyEquivalentNamesStayDistinctForMihomo() async throws {
        let composed = "节点-é"
        let decomposed = "节点-e\u{301}"
        let graph = """
        {"proxies":{
          "入口 🌐":{"type":"Selector","now":"\(decomposed)","all":["\(composed)","\(decomposed)"]},
          "\(composed)":{"type":"Direct"},
          "\(decomposed)":{"type":"Vless"}
        }}
        """
        let rules = """
        {"rules":[{"type":"Domain","payload":"chatgpt.com","proxy":"\(composed)"},{"type":"Match","proxy":"入口 🌐"}]}
        """
        let result = try await inspector(ControllerFixture(proxies: Data(graph.utf8), rules: Data(rules.utf8))).snapshot()
        #expect(result.serviceRoutes[.chatgpt]?.isDirect == true)
        let gemini = try #require(result.serviceRoutes[.gemini])
        #expect(gemini.evidenceLevel == .inferredRule && !gemini.isDirect)
        #expect(gemini.displayNodeName.utf8.elementsEqual(decomposed.utf8))
    }

    @Test func unsupportedEarlierRuleAndSuffixBoundary() async throws {
        let rules = """
        {"rules":[
          {"type":"DomainSuffix","payload":"gpt.com","proxy":"REJECT"},
          {"type":"Domain","payload":"CHATGPT.COM.","proxy":"会话 🌈"},
          {"type":"GeoSite","payload":"example","proxy":"REJECT"},
          {"type":"Match","proxy":"北端"}
        ]}
        """
        let result = try await inspector(ControllerFixture(rules: Data(rules.utf8))).snapshot()
        #expect(result.serviceRoutes[.chatgpt]?.displayNodeName == "北端")
        #expect(result.serviceRoutes[.claude]?.evidenceLevel == .unknown)
    }

    @Test(arguments: [ProbeEndpointAddress.loopbackIPv4, .interfaceIP("192.0.2.12")])
    func uniqueLiveConnectionAndNoRetainedConnectionData(address: ProbeEndpointAddress) async throws {
        let fixture = ControllerFixture()
        let inspector = inspector(fixture)
        let initial = try await inspector.snapshot()
        let probe = context(localAddress: address)
        await fixture.set(.connections, to: try ControllerFixture.connections(probe))
        let verified = try await inspector.route(for: .chatgpt, context: probe, before: deadline())
        #expect(verified.evidenceLevel == .verifiedConnection)
        #expect(verified.note == "Prism 探测路径")
        #expect(verified.displayGroupChain == ["会话 🌈"] && verified.displayNodeName == "北端")
        #expect(verified.pathID == initial.serviceRoutes[.chatgpt]?.pathID)
        #expect(verified.routeEpochID == initial.serviceRoutes[.chatgpt]?.routeEpochID)
        let json = String(decoding: try JSONEncoder().encode(verified), as: UTF8.self)
        for marker in ["fixture-irrelevant-process", "fixture-unrelated", "192.0.2.42", "无关节点"] {
            #expect(!json.contains(marker))
        }

        let missed = try await inspector.route(for: .chatgpt, context: context(port: 53_422), before: deadline())
        #expect(missed.evidenceLevel == .inferredRule)
        await fixture.set(.connections, to: try ControllerFixture.connections(probe, ambiguous: true))
        let ambiguous = try await inspector.route(for: .chatgpt, context: probe, before: deadline())
        #expect(ambiguous.evidenceLevel == .inferredRule)
        await fixture.set(.connections, to: Data(#"{"connections":null}"#.utf8))
        let cleared = try await inspector.route(for: .chatgpt, context: probe, before: deadline())
        #expect(cleared.evidenceLevel == .inferredRule)
        #expect(await fixture.count(.connections) == 4)
    }

    @Test func snapshotAndLivePathRotateOnlyAffectedService() async throws {
        let fixture = ControllerFixture()
        let inspector = inspector(fixture)
        var events = await inspector.routeChanges().makeAsyncIterator()
        let initial = try await inspector.snapshot()
        let switched = String(decoding: ControllerFixture.splitProxies, as: UTF8.self)
            .replacingOccurrences(of: #""now":"南端""#, with: #""now":"北端""#)
        await fixture.set(.proxies, to: Data(switched.utf8))
        let second = try await inspector.snapshot()
        #expect(!second.isMultiNodeSplit && second.primaryDisplayNode == "北端")
        for service in ServiceID.allCases {
            let changed = initial.serviceRoutes[service]?.routeEpochID != second.serviceRoutes[service]?.routeEpochID
            #expect(changed == (service == .claude))
        }
        let event = await events.next()
        #expect(event?.serviceID == .claude && event?.reason == .pathChanged)
        #expect(event?.previousEpochID == initial.serviceRoutes[.claude]?.routeEpochID)

        let probe = context()
        await fixture.set(.connections, to: try ControllerFixture.connections(probe, chains: ["南端", "会话 🌈"]))
        let live = try await inspector.route(for: .chatgpt, context: probe, before: deadline())
        #expect(live.displayNodeName == "南端" && live.evidenceLevel == .verifiedConnection)
        let liveEvent = await events.next()
        #expect(liveEvent?.serviceID == .chatgpt && liveEvent?.routeEpochID == live.routeEpochID)
        let repeated = try await inspector.route(for: .chatgpt, context: probe, before: deadline())
        #expect(repeated.routeEpochID == live.routeEpochID)
        let third = try await inspector.snapshot()
        #expect(third.serviceRoutes[.chatgpt]?.routeEpochID == live.routeEpochID)
        #expect(third.serviceRoutes[.claude]?.routeEpochID == second.serviceRoutes[.claude]?.routeEpochID)
    }

    @Test func liveTUNMatchAllowsUnknownInboundEndpoint() async throws {
        let fixture = ControllerFixture()
        let inspector = inspector(fixture)
        _ = try await inspector.snapshot()
        let probe = ProbeRouteContext(
            targetHost: "chatgpt.com", targetPort: 443, localAddress: .interfaceIP("2001:db8::10"),
            localPort: 53_423, startedAt: Date()
        )
        await fixture.set(.connections, to: try ControllerFixture.connections(probe))
        let observed = try await inspector.route(for: .chatgpt, context: probe, before: deadline())
        #expect(observed.evidenceLevel == .verifiedConnection)
    }

    @Test func liveDialerChainKeepsObservedUpstreamWhenConfigHasMoved() async throws {
        let graph = """
        {"proxies":{
          "链路":{"type":"Selector","now":"末端","all":["末端"]},
          "末端":{"type":"Socks5","dialer-proxy":"拨号"},
          "拨号":{"type":"Selector","now":"北端","all":["北端","南端"]},
          "北端":{"type":"Vless"},"南端":{"type":"Vless"}
        }}
        """
        let rules = """
        {"rules":[{"type":"Match","proxy":"链路"}]}
        """
        let fixture = ControllerFixture(proxies: Data(graph.utf8), rules: Data(rules.utf8))
        let inspector = inspector(fixture)
        let first = try await inspector.snapshot()
        let probe = context()
        await fixture.set(.connections, to: try ControllerFixture.connections(probe, chains: ["末端", "链路"]))
        let inferredUpstream = try await inspector.route(for: .chatgpt, context: probe, before: deadline())
        #expect(inferredUpstream.pathID == first.serviceRoutes[.chatgpt]?.pathID)
        #expect(inferredUpstream.note?.contains("上游拨号由配置推断") == true)
        await fixture.set(.connections, to: try ControllerFixture.connections(probe, chains: ["末端", "南端", "拨号", "链路"]))
        let observedUpstream = try await inspector.route(for: .chatgpt, context: probe, before: deadline())
        #expect(observedUpstream.displayGroupChain == ["链路", "拨号", "南端"])
        #expect(observedUpstream.pathID != inferredUpstream.pathID)
        #expect(observedUpstream.evidenceLevel == .verifiedConnection && observedUpstream.isMultiHop)
    }

    @Test func globalAndInterfaceChangesRotateAllServices() async throws {
        let fixture = ControllerFixture()
        let inspector = inspector(fixture)
        var events = await inspector.routeChanges().makeAsyncIterator()
        let first = try await inspector.snapshot()
        await fixture.set(.configs, to: ControllerFixture.config("Global"))
        let global = try await inspector.snapshot()
        for service in ServiceID.allCases {
            let event = await events.next()
            #expect(event?.serviceID == service && event?.reason == .configurationChanged)
            #expect(event?.previousEpochID == first.serviceRoutes[service]?.routeEpochID)
            #expect(event?.routeEpochID == global.serviceRoutes[service]?.routeEpochID)
        }
        let switched = String(decoding: ControllerFixture.splitProxies, as: UTF8.self)
            .replacingOccurrences(of: #""type":"Fallback","now":"北端""#, with: #""type":"Fallback","now":"南端""#)
        await fixture.set(.proxies, to: Data(switched.utf8))
        let globalSwitched = try await inspector.snapshot()
        #expect(globalSwitched.primaryDisplayNode == "南端")
        for service in ServiceID.allCases {
            #expect(globalSwitched.serviceRoutes[service]?.routeEpochID != global.serviceRoutes[service]?.routeEpochID)
        }
        await fixture.set(.configs, to: ControllerFixture.config("Global", interface: "fixture-interface"))
        let changed = try await inspector.snapshot()
        for service in ServiceID.allCases {
            #expect(changed.serviceRoutes[service]?.routeEpochID != globalSwitched.serviceRoutes[service]?.routeEpochID)
        }
        await inspector.networkDidChange()
        let network = try await inspector.snapshot()
        for service in ServiceID.allCases {
            #expect(network.serviceRoutes[service]?.routeEpochID != changed.serviceRoutes[service]?.routeEpochID)
        }
    }

    @Test func autodiscoveryPrecedesManualControllerAndCanBeOverridden() async throws {
        let automatic = ControllerFixture()
        let manual = ControllerFixture(mode: "Direct")
        let discovery = ProxyDiscoveryCoordinator(
            systemProxyReader: SystemProxyReader { .init(https: .init(host: "127.0.0.1", port: 8888)) },
            autoClients: { [automatic.client()] }, manualClient: { _ in manual.client() }
        )
        let inspector = PrismProxyInspector(discovery: discovery, pathKey: fixtureKey)
        let unix = try await inspector.snapshot()
        #expect(unix.sourceKind == .mihomoUnixSocket && unix.mode == .rule)
        #expect(await manual.count(.version) == 0)
        await inspector.updateSettings(AppSettings(proxyDiscoveryPreference: .manualController))
        let override = try await inspector.snapshot()
        #expect(override.sourceKind == .manualController && override.mode == .direct)
        #expect(await automatic.count(.version) == 1)
        #expect(await manual.count(.version) == 1)
    }

    @Test func credentialsAndRawBodyAreAbsentFromSnapshotAndError() async throws {
        let snapshot = try await inspector(ControllerFixture()).snapshot()
        let output = String(decoding: try JSONEncoder().encode(snapshot), as: UTF8.self)
        for marker in ["fixture-auth-value", "fixture-private-value", "authentication", "private-key"] {
            #expect(!output.contains(marker))
        }
        let malformed = MihomoReadOnlyClient { _, _ in Data(#"{"private-key":"fixture-private-value""#.utf8) }
        await #expect(throws: MihomoClientError.invalidJSON) { try await malformed.version() }
        struct UntrustedError: Error { let body: String }
        let failing = MihomoReadOnlyClient { _, _ in throw UntrustedError(body: "fixture-private-value") }
        await #expect(throws: MihomoClientError.unavailable) { try await failing.version() }
    }

    @Test func pollingIntervalCanBeChangedWhileMonitoringAndStopsCleanly() async throws {
        let fixture = ControllerFixture()
        let inspector = inspector(fixture)
        await inspector.setPollingInterval(.seconds(5))
        await inspector.startMonitoring(observesNetworkPath: false)

        let firstDeadline = ContinuousClock.now.advanced(by: .seconds(2))
        while await fixture.count(.version) < 1, ContinuousClock.now < firstDeadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(await fixture.count(.version) == 1)

        // The five second cadence must not fire a second snapshot after 250 ms.
        try await Task.sleep(for: .milliseconds(250))
        #expect(await fixture.count(.version) == 1)

        // Shortening the interval wakes the pending sleep so the new cadence
        // applies immediately instead of waiting out the original five seconds.
        await inspector.setPollingInterval(.milliseconds(120))
        let wakeDeadline = ContinuousClock.now.advanced(by: .seconds(2))
        while await fixture.count(.version) < 2, ContinuousClock.now < wakeDeadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(await fixture.count(.version) >= 2)

        await inspector.stopMonitoring()
        try await Task.sleep(for: .milliseconds(200))
        let stoppedCount = await fixture.count(.version)
        try await Task.sleep(for: .milliseconds(400))
        #expect(await fixture.count(.version) == stoppedCount)
    }

    @Test(.enabled(if: !MihomoReadOnlyClient.discoverUnixSocketPaths().isEmpty))
    func realUnixSocketReadOnly() async throws {
        let path = try #require(MihomoReadOnlyClient.discoverUnixSocketPaths().first)
        let client = try MihomoReadOnlyClient(unixSocketPath: path, timeout: .seconds(3))
        let result = try await client.state(before: .now.advanced(by: .seconds(3)))
        #expect(!result.version.isEmpty)
        #expect(result.config.mode != .unknown)
    }
}
