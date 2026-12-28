import Darwin
import Foundation
import Network
import PrismCore
import Security
import Testing
@testable import PrismNetworking

private func endpoint(
    service: ServiceID = .chatgpt, url: String = "https://chatgpt.com/",
    method: ProbeHTTPMethod = .head, expected: Set<Int> = [200],
    fallback: Bool = false, limit: Int = 4_096, redirects: Bool = false, id: String = "test.endpoint"
) -> ProbeEndpoint {
    ProbeEndpoint(id: id, serviceID: service, url: URL(string: url)!, role: .website, method: method,
                  expectedStatusCodes: expected, fallbackToGetWhenUnexpectedMethodNotAllowed: fallback,
                  maxResponseBodyBytes: limit, acceptsSameRegistrableDomainRedirects: redirects)
}

private func route(_ service: ServiceID = .chatgpt, epoch: RouteEpochID = .init(),
                   evidence: RouteEvidenceLevel = .inferredRule, pathID: String = "inferred") -> ResolvedRoute {
    ResolvedRoute(serviceID: service, routeEpochID: epoch, pathID: pathID, displayNodeName: "Loopback Fixture",
                  displayGroupChain: [], mode: .rule, sourceKind: .manualProxyPort, evidenceLevel: evidence,
                  isDirect: false, isMultiHop: false, resolvedAt: .now)
}

/// The regular fixture always terminates its head, so a raw TLS loopback
/// server is used when a test needs to send an unterminated head.
private func rawLoopbackTLSListener(
    host: String, handler: @escaping @Sendable (FixturePeer) async throws -> Void
) async throws -> (listener: LoopbackListener, anchor: Data) {
    let trust = try LoopbackTLSIdentity.make(host: host)
    let tls = NWProtocolTLS.Options()
    guard let identity = sec_identity_create(trust.identity) else {
        throw LoopbackTLSIdentity.FixtureError.certificate
    }
    sec_protocol_options_set_local_identity(tls.securityProtocolOptions, identity)
    sec_protocol_options_add_tls_application_protocol(tls.securityProtocolOptions, "http/1.1")
    let listener = try await LoopbackListener(
        parameters: NWParameters(tls: tls, tcp: NWProtocolTCP.Options()), handler: handler
    )
    return (listener, trust.anchor)
}

private func unlisteningPort() throws -> UInt16 {
    let fd = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
    guard fd >= 0 else { throw LoopbackTLSIdentity.FixtureError.listener }
    defer { close(fd) }
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    var size = socklen_t(MemoryLayout<sockaddr_in>.size)
    let ok = withUnsafeMutablePointer(to: &address) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            bind(fd, $0, size) == 0 && getsockname(fd, $0, &size) == 0
        }
    }
    guard ok else { throw LoopbackTLSIdentity.FixtureError.listener }
    return UInt16(bigEndian: address.sin_port)
}

private actor RecordingInspector: ProxyInspectorProtocol {
    private let routes: [ResolvedRoute]
    private(set) var contexts: [ProbeRouteContext] = []
    init(_ observedRoute: ResolvedRoute) { routes = [observedRoute] }
    init(routes: [ResolvedRoute]) { self.routes = routes }
    func snapshot() async throws -> ProxySnapshot { throw CancellationError() }
    func route(for serviceID: ServiceID, context: ProbeRouteContext,
               before deadline: ContinuousClock.Instant) async throws -> ResolvedRoute {
        contexts.append(context)
        return routes[min(contexts.count - 1, routes.count - 1)]
    }
}

private actor SchedulerFixtureEngine: ProbeEngineProtocol {
    struct Start: Sendable {
        let service: ServiceID
        let at: ContinuousClock.Instant
    }

    private(set) var starts: [Start] = []
    private(set) var peakConcurrency = 0
    private var current = 0
    private let rateLimit: ServiceID?

    init(rateLimit: ServiceID? = nil) { self.rateLimit = rateLimit }

    func probe(endpoint: ProbeEndpoint, transport: ProbeTransportRoute, route: ResolvedRoute,
               connectionMode: ProbeConnectionMode, timeout: Duration) async -> ProbeSample {
        starts.append(.init(service: endpoint.serviceID, at: .now))
        current += 1
        peakConcurrency = max(peakConcurrency, current)
        defer { current -= 1 }
        try? await Task.sleep(for: .milliseconds(160))
        let category: ProbeOutcomeCategory = Task.isCancelled ? .userCancelled
            : endpoint.serviceID == rateLimit ? .rateLimited429 : .success2xx
        return ProbeSample(timestamp: .now, serviceID: endpoint.serviceID, endpointID: endpoint.id,
                           endpointRole: endpoint.role, routeEpochID: route.routeEpochID, pathID: route.pathID,
                           evidenceLevel: route.evidenceLevel, category: category, timing: .init(),
                           connectionMode: connectionMode, retryAfterSeconds: category == .rateLimited429 ? 5 : nil)
    }

    func invalidateConnections(for serviceID: ServiceID, routeEpochID: RouteEpochID) async {}
}

@Suite(.serialized) struct PrismNetworkingTests {
    @Test func refusedProxyDoesNotReachWorkingOrigin() async throws {
        let fixture = try await LoopbackProbeFixture { _, _ in .init(status: 200) }
        defer { fixture.close() }
        let unavailable = try unlisteningPort()
        let caller = endpoint(url: "https://127.0.0.1:\(fixture.origin.port.rawValue)/")
        let engine = PrismProbeEngine(testAnchors: [fixture.anchor])
        for transport in [ProbeTransportRoute.httpConnect(host: "127.0.0.1", port: unavailable),
                          .socks5(host: "127.0.0.1", port: unavailable)] {
            let failed = await engine.probe(endpoint: caller, transport: transport, route: route(),
                                            connectionMode: .freshConnection, timeout: .seconds(2))
            #expect(failed.category == .proxyConnectionFailed)
        }
        #expect(await fixture.traffic.requests.isEmpty)
        let control = await engine.probe(endpoint: caller, transport: .systemObservation, route: route(),
                                         connectionMode: .freshConnection, timeout: .seconds(2))
        #expect(control.category == .success2xx)
    }

    @Test func rejectedAndSilentProxyHaveDifferentOutcomes() async throws {
        for (style, expected) in [(LoopbackProbeFixture.ProxyStyle.reject, ProbeOutcomeCategory.proxyConnectionFailed),
                                  (.hang, .timeout)] {
            let fixture = try await LoopbackProbeFixture(proxyStyle: style) { _, _ in .init(status: 200) }
            defer { fixture.close() }
            let engine = PrismProbeEngine(testAnchors: [fixture.anchor])
            let result = await engine.probe(endpoint: endpoint(), transport: .httpConnect(host: "127.0.0.1", port: fixture.proxy.port.rawValue),
                                            route: route(), connectionMode: .freshConnection, timeout: .milliseconds(250))
            #expect(result.category == expected)
            #expect(await fixture.traffic.requests.isEmpty)
        }
    }

    @Test func responseHeaderDeadline() async throws {
        let fixture = try await LoopbackProbeFixture { _, _ in .init(status: 200, waitBeforeHeaders: .seconds(1)) }
        defer { fixture.close() }
        let engine = PrismProbeEngine(testAnchors: [fixture.anchor])
        let start = ContinuousClock.now
        let result = await engine.probe(endpoint: endpoint(), transport: .httpConnect(host: "127.0.0.1", port: fixture.proxy.port.rawValue),
                                        route: route(), connectionMode: .freshConnection, timeout: .milliseconds(350))
        #expect(result.category == .timeout)
        #expect(result.timing.totalDurationMs == nil)
        #expect(start.duration(to: .now) < .seconds(1))
        #expect(await fixture.traffic.requests.count == 1)
    }

    @Test(arguments: [false, true])
    func proxyTLSAndLiveRouteInspection(useSOCKS5: Bool) async throws {
        let fixture = try await LoopbackProbeFixture(proxyStyle: useSOCKS5 ? .socks5 : .connect) { _, _ in .init(status: 200) }
        defer { fixture.close() }
        let verified = route(evidence: .verifiedConnection, pathID: "observed")
        let inspector = RecordingInspector(verified)
        let engine = PrismProbeEngine(testAnchors: [fixture.anchor], inspector: inspector)
        let port = fixture.proxy.port.rawValue
        let transport: ProbeTransportRoute = useSOCKS5 ? .socks5(host: "127.0.0.1", port: port)
            : .httpConnect(host: "127.0.0.1", port: port)
        let result = await engine.probe(endpoint: endpoint(), transport: transport,
                                        route: route(), connectionMode: .freshConnection, timeout: .seconds(2))
        #expect(result.category == .success2xx)
        #expect(result.pathID == verified.pathID)
        #expect(result.routeEpochID == verified.routeEpochID)
        #expect(result.evidenceLevel == .verifiedConnection)
        #expect(result.timing.dnsMs == nil)
        #expect(result.timing.dnsOrigin == .handledByProxy)
        #expect(result.timing.tcpMs != nil)
        #expect(result.timing.tcpOrigin == .localProxyHopOnly)
        #expect(result.timing.tlsMs != nil)
        #expect(result.timing.tlsOrigin == .directMeasured)
        #expect(result.timing.ttfbMs != nil)
        #expect((result.timing.totalDurationMs ?? 0) >= (result.timing.ttfbMs ?? 1))
        #expect(await fixture.traffic.authorities == ["chatgpt.com:443"])
        let contexts = await inspector.contexts
        let ports = await fixture.traffic.proxyPorts
        #expect(contexts.count == 1)
        #expect(contexts.allSatisfy {
            $0.localAddress == .loopbackIPv4 && $0.localPort == ports.first
                && $0.inboundAddress == .loopbackIPv4 && $0.inboundPort == fixture.proxy.port.rawValue
                && $0.targetHost == "chatgpt.com" && $0.targetPort == 443
        })
        let request = try #require(await fixture.traffic.requests.first)
        #expect(request.hasPrefix("HEAD / HTTP/1.1\r\n"))
        #expect(request.contains("User-Agent: PrismProbe/1.0 (read-only health check)"))
        #expect(request.contains("Cache-Control: no-cache, no-store"))
        #expect(!request.lowercased().contains("cookie:"))
        #expect(!request.lowercased().contains("authorization:"))
    }

    @Test func inferredTLSRouteStillTriggersHeadersFallbackLookup() async throws {
        let fixture = try await LoopbackProbeFixture { _, _ in .init(status: 200) }
        defer { fixture.close() }
        let inferred = route(evidence: .inferredRule, pathID: "inferred-first")
        let verified = route(evidence: .verifiedConnection, pathID: "observed-second")
        let inspector = RecordingInspector(routes: [inferred, verified])
        let engine = PrismProbeEngine(testAnchors: [fixture.anchor], inspector: inspector)
        let result = await engine.probe(
            endpoint: endpoint(), transport: .httpConnect(host: "127.0.0.1", port: fixture.proxy.port.rawValue),
            route: route(), connectionMode: .freshConnection, timeout: .seconds(2)
        )
        #expect(result.category == .success2xx)
        #expect(result.evidenceLevel == .verifiedConnection)
        #expect(result.pathID == "observed-second")
        #expect(await inspector.contexts.count == 2)
    }

    @Test func untrustedTLSDoesNotSendHTTPRequest() async throws {
        let fixture = try await LoopbackProbeFixture { _, _ in .init(status: 200) }
        defer { fixture.close() }
        let result = await PrismProbeEngine().probe(endpoint: endpoint(),
            transport: .httpConnect(host: "127.0.0.1", port: fixture.proxy.port.rawValue),
            route: route(), connectionMode: .freshConnection, timeout: .seconds(2))
        #expect(result.category == .tlsFailed)
        let hostnameMismatch = await PrismProbeEngine(testAnchors: [fixture.anchor]).probe(
            endpoint: endpoint(url: "https://claude.ai/"),
            transport: .httpConnect(host: "127.0.0.1", port: fixture.proxy.port.rawValue),
            route: route(), connectionMode: .freshConnection, timeout: .seconds(2))
        #expect(hostnameMismatch.category == .tlsFailed)
        #expect(await fixture.traffic.requests.isEmpty)
    }

    @Test func credentialQueryIsRejectedBeforeConnecting() async throws {
        let fixture = try await LoopbackProbeFixture { _, _ in .init(status: 200) }
        defer { fixture.close() }
        let result = await PrismProbeEngine(testAnchors: [fixture.anchor]).probe(
            endpoint: endpoint(url: "https://chatgpt.com/?api_key=placeholder"),
            transport: .httpConnect(host: "127.0.0.1", port: fixture.proxy.port.rawValue),
            route: route(), connectionMode: .freshConnection, timeout: .seconds(2))
        #expect(result.category == .endpointDrift)
        #expect(await fixture.traffic.proxyPorts.isEmpty)
    }

    struct StatusCase: Sendable, CustomStringConvertible {
        let name: String
        let response: FixtureResponse
        let expected: Set<Int>
        let category: ProbeOutcomeCategory
        let method: ProbeHTTPMethod
        var description: String { name }

        init(_ name: String, _ status: Int, _ expected: Set<Int>, _ category: ProbeOutcomeCategory,
             headers: [String: String] = [:], body: String = "", method: ProbeHTTPMethod = .head) {
            self.name = name
            response = .init(status: status, headers: headers, body: Data(body.utf8))
            self.expected = expected
            self.category = category
            self.method = method
        }
    }

    @Test(arguments: [
        StatusCase("200", 200, [200], .success2xx),
        StatusCase("200 drift", 200, [401], .endpointDrift),
        StatusCase("302 same domain", 302, [302], .redirect3xx, headers: ["Location": "https://www.chatgpt.com/app"]),
        StatusCase("302 login", 302, [302], .redirectAnomaly, headers: ["Location": "/auth/login"]),
        StatusCase("302 insecure", 302, [302], .redirectAnomaly, headers: ["Location": "http://www.chatgpt.com/app"]),
        StatusCase("302 private", 302, [302], .intercepted, headers: ["Location": "https://192.168.0.1/app"]),
        StatusCase("302 loop", 302, [302], .redirectAnomaly, headers: ["Location": "https://chatgpt.com/#anchor"]),
        StatusCase("401", 401, [401], .authRequired401),
        StatusCase("403 Cloudflare", 403, [403], .edgeChallenge, headers: ["cf-mitigated": "challenge"]),
        StatusCase("403 policy", 403, [200], .policyBlocked403),
        StatusCase("403 Gemini", 403, [403], .nonStandardReachable, body: "API key missing", method: .get),
        StatusCase("403 explicit region restriction", 403, [403], .policyBlocked403,
                   body: "Service is not available in your country", method: .get),
        StatusCase("404 expected", 404, [404], .notFound404),
        StatusCase("404 drift", 404, [200], .endpointDrift),
        StatusCase("405 expected", 405, [405], .methodNotAllowed405),
        StatusCase("405 drift", 405, [200], .endpointDrift),
        StatusCase("429", 429, [200], .rateLimited429, headers: ["Retry-After": "120"]),
        StatusCase("502", 502, [200], .serverError5xx),
        StatusCase("503", 503, [200], .serverError5xx),
        StatusCase("proxy error", 502, [200], .proxyConnectionFailed, headers: ["X-Proxy-Error": "test"]),
        StatusCase("portal", 511, [200], .intercepted)
    ])
    func classifications(test: StatusCase) async throws {
        let isGemini = test.name == "403 Gemini"
        let host = isGemini ? "generativelanguage.googleapis.com" : "chatgpt.com"
        let service: ServiceID = isGemini ? .gemini : .chatgpt
        let fixture = try await LoopbackProbeFixture(host: host) { _, _ in test.response }
        defer { fixture.close() }
        let input = endpoint(service: service, url: "https://\(host)/", method: test.method, expected: test.expected, redirects: true)
        let result = await PrismProbeEngine(testAnchors: [fixture.anchor]).probe(
            endpoint: input, transport: .httpConnect(host: "127.0.0.1", port: fixture.proxy.port.rawValue),
            route: route(service), connectionMode: .freshConnection, timeout: .seconds(3)
        )
        #expect(result.category == test.category)
        #expect(result.httpStatusCode == test.response.status)
        #expect(await fixture.traffic.requests.count == 1)
        if test.response.status == 429 { #expect(result.retryAfterSeconds == 120) }
    }

    @Test(arguments: [405, 501])
    func fallbackOnlyForUnexpectedMethodStatus(status: Int) async throws {
        let fixture = try await LoopbackProbeFixture(host: "api.anthropic.com") { method, _ in
            .init(status: method == "HEAD" ? status : 200)
        }
        defer { fixture.close() }
        let engine = PrismProbeEngine(testAnchors: [fixture.anchor])
        let address = ProbeTransportRoute.httpConnect(host: "127.0.0.1", port: fixture.proxy.port.rawValue)
        let url = "https://api.anthropic.com/v1/messages"
        let expected = endpoint(service: .claude, url: url, expected: [status], fallback: true)
        let first = await engine.probe(endpoint: expected, transport: address, route: route(.claude),
                                       connectionMode: .freshConnection, timeout: .seconds(2))
        #expect(first.httpStatusCode == status)
        #expect(await fixture.traffic.requests.count == 1)
        let fallback = endpoint(service: .claude, url: url, expected: [200], fallback: true)
        let second = await engine.probe(endpoint: fallback, transport: address, route: route(.claude),
                                        connectionMode: .freshConnection, timeout: .seconds(2))
        #expect(second.category == .success2xx)
        #expect(await fixture.traffic.requests.map { $0.components(separatedBy: " ")[0] } == ["HEAD", "HEAD", "GET"])
    }

    @Test func openAI421() async throws {
        let fixture = try await LoopbackProbeFixture(host: "api.openai.com") { _, _ in .init(status: 421) }
        defer { fixture.close() }
        let result = await PrismProbeEngine(testAnchors: [fixture.anchor]).probe(
            endpoint: endpoint(url: "https://api.openai.com/"),
            transport: .httpConnect(host: "127.0.0.1", port: fixture.proxy.port.rawValue),
            route: route(), connectionMode: .freshConnection, timeout: .seconds(2))
        #expect(result.category == .nonStandardReachable)
    }

    @Test(arguments: [false, true])
    func bodyLimitAndChunkedFraming(chunked: Bool) async throws {
        let marker = Data("<title>Just a moment</title>".utf8)
        let fixture = try await LoopbackProbeFixture { _, index in
            let content = Data(repeating: 120, count: index == 0 ? 4_096 : 10) + marker
            if chunked {
                let split = content.count / 2
                let fragments = [content.prefix(split), content.suffix(from: split)]
                let body = fragments.reduce(into: Data()) { output, fragment in
                    output += Data("\(String(fragment.count, radix: 16))\r\n".utf8) + fragment + Data("\r\n".utf8)
                } + Data("0\r\nX-Fixture: done\r\n\r\n".utf8)
                return .init(status: 403, headers: ["Transfer-Encoding": "chunked"], body: body)
            }
            return .init(status: 403, body: content)
        }
        defer { fixture.close() }
        let engine = PrismProbeEngine(testAnchors: [fixture.anchor])
        let transport = ProbeTransportRoute.httpConnect(host: "127.0.0.1", port: fixture.proxy.port.rawValue)
        var outcomes: [ProbeOutcomeCategory] = []
        for limit in [9_999, 10, 200] {
            let result = await engine.probe(endpoint: endpoint(method: .get, limit: limit), transport: transport,
                                            route: route(), connectionMode: .freshConnection, timeout: .seconds(2))
            outcomes.append(result.category)
        }
        #expect(outcomes == [.policyBlocked403, .policyBlocked403, .edgeChallenge])
    }

    @Test func successfulGETReturnsAtHeadersWithoutWaitingForBody() async throws {
        let fixture = try await LoopbackProbeFixture { _, _ in
            .init(status: 200, headers: ["Content-Length": "999999"], sendHeadersOnly: true)
        }
        defer { fixture.close() }
        let result = await PrismProbeEngine(testAnchors: [fixture.anchor]).probe(
            endpoint: endpoint(method: .get), transport: .httpConnect(host: "127.0.0.1", port: fixture.proxy.port.rawValue),
            route: route(), connectionMode: .keepAlivePool, timeout: .seconds(2))
        #expect(result.category == .success2xx)
        #expect(result.timing.totalDurationMs != nil)
    }

    @Test func freshPooledIdleCloseAndEpochIsolation() async throws {
        let fixture = try await LoopbackProbeFixture { _, index in
            .init(status: 200, headers: index == 5 ? ["Connection": "close"] : [:])
        }
        defer { fixture.close() }
        let engine = PrismProbeEngine(testAnchors: [fixture.anchor], keepAliveIdleTimeout: .milliseconds(250))
        let transport = ProbeTransportRoute.httpConnect(host: "127.0.0.1", port: fixture.proxy.port.rawValue)
        let original = route()
        let probe: @Sendable (ResolvedRoute, ProbeConnectionMode) async -> ProbeSample = {
            await engine.probe(endpoint: endpoint(), transport: transport, route: $0,
                               connectionMode: $1, timeout: .seconds(2))
        }
        let fresh1 = await probe(original, .freshConnection)
        let fresh2 = await probe(original, .freshConnection)
        let pooled1 = await probe(original, .keepAlivePool)
        let pooled2 = await probe(original, .keepAlivePool)
        #expect(await fixture.traffic.proxyPorts.count == 3)
        #expect([fresh1, fresh2, pooled1].allSatisfy { $0.category == .success2xx && !$0.timing.isConnectionReused })
        #expect(pooled2.category == .success2xx)
        #expect(pooled2.timing.isConnectionReused)
        #expect(pooled2.timing.tcpMs == nil && pooled2.timing.tlsMs == nil)
        #expect(pooled2.timing.tcpOrigin == .connectionReused && pooled2.timing.tlsOrigin == .connectionReused)
        await engine.invalidateConnections(for: .chatgpt, routeEpochID: original.routeEpochID)
        let next = route()
        let pooled3 = await probe(next, .keepAlivePool)
        #expect(!pooled3.timing.isConnectionReused)
        try await Task.sleep(for: .milliseconds(350))
        let pooled4 = await probe(next, .keepAlivePool)
        let pooled5 = await probe(next, .keepAlivePool)
        #expect([pooled3, pooled4, pooled5].allSatisfy { $0.category == .success2xx && !$0.timing.isConnectionReused })
        #expect(await fixture.traffic.proxyPorts.count == 6)
    }

    @Test func routeInvalidationCancelsOnlyMatchingInFlightProbe() async throws {
        let fixture = try await LoopbackProbeFixture { _, _ in .init(status: 200, waitBeforeHeaders: .milliseconds(500)) }
        defer { fixture.close() }
        let engine = PrismProbeEngine(testAnchors: [fixture.anchor])
        let transport = ProbeTransportRoute.httpConnect(host: "127.0.0.1", port: fixture.proxy.port.rawValue)
        let old = route()
        let new = route()
        async let first = engine.probe(endpoint: endpoint(), transport: transport, route: old,
                                       connectionMode: .freshConnection, timeout: .seconds(2))
        async let second = engine.probe(endpoint: endpoint(), transport: transport, route: new,
                                        connectionMode: .freshConnection, timeout: .seconds(2))
        let deadline = ContinuousClock.now.advanced(by: .seconds(1))
        while await fixture.traffic.requests.count < 2, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await fixture.traffic.requests.count == 2)
        await engine.invalidateConnections(for: .chatgpt, routeEpochID: old.routeEpochID)
        let (oldSample, newSample) = await (first, second)
        #expect(oldSample.category == .routeSwitchCancelled)
        #expect(newSample.category == .success2xx)
    }

    @Test(arguments: [ProbeCancellationReason.userCancelled, .systemSleeping])
    func explicitCancellationIsExcluded(reason: ProbeCancellationReason) async throws {
        let fixture = try await LoopbackProbeFixture(proxyStyle: .hang) { _, _ in .init(status: 200) }
        defer { fixture.close() }
        let engine = PrismProbeEngine(testAnchors: [fixture.anchor])
        let transport = ProbeTransportRoute.httpConnect(host: "127.0.0.1", port: fixture.proxy.port.rawValue)
        async let pending = engine.probe(endpoint: endpoint(), transport: transport, route: route(),
                                         connectionMode: .keepAlivePool, timeout: .seconds(2))
        let deadline = ContinuousClock.now.advanced(by: .seconds(1))
        while await fixture.traffic.proxyPorts.isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await fixture.traffic.proxyPorts.count == 1)
        await engine.cancelProbes(reason: reason)
        let result = await pending
        #expect(result.category == reason.category)
        #expect(result.category.isExcludedFromFailureStats)
    }

    @Test func retryAfterHTTPDateAndBoundedBackoff() async throws {
        let fixture = try await LoopbackProbeFixture { _, _ in
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
            return .init(status: 429, headers: ["Retry-After": formatter.string(from: .now.addingTimeInterval(180))])
        }
        defer { fixture.close() }
        let result = await PrismProbeEngine(testAnchors: [fixture.anchor]).probe(
            endpoint: endpoint(), transport: .httpConnect(host: "127.0.0.1", port: fixture.proxy.port.rawValue),
            route: route(), connectionMode: .freshConnection, timeout: .seconds(2))
        let seconds = try #require(result.retryAfterSeconds)
        #expect((177...180).contains(seconds))
        #expect(ProbeScheduler.backoffSeconds(interval: .seconds(60), previous: nil, retryAfter: 30) == 120)
        #expect(ProbeScheduler.backoffSeconds(interval: .seconds(60), previous: 120, retryAfter: seconds) == 240)
        #expect(ProbeScheduler.backoffSeconds(interval: .seconds(60), previous: nil, retryAfter: 3_600) == 900)
    }

    @Test func schedulerStaggersLaunchesAndHonorsPerServiceCooldown() async throws {
        let engine = SchedulerFixtureEngine(rateLimit: .chatgpt)
        let scheduler = ProbeScheduler(engine: engine)
        let jobs = ServiceID.allCases.map { service in
            ProbeScheduler.Job(endpoint: endpoint(service: service, id: service.rawValue),
                               transport: .systemObservation, route: route(service), interval: .milliseconds(220))
        }
        await scheduler.updateNetworkPath(.init(isOnline: true))
        await scheduler.replaceJobs(jobs)
        try await Task.sleep(for: .milliseconds(750))
        let starts = await engine.starts
        let peak = await engine.peakConcurrency
        let cooldown = await scheduler.cooldownRemaining(for: .chatgpt)
        await scheduler.stop()
        #expect(peak == 2)
        #expect(Set(starts.map(\.service)) == Set(ServiceID.allCases))
        #expect(starts.filter { $0.service == .chatgpt }.count == 1)
        #expect((cooldown ?? .zero) > .seconds(3))
        for (earlier, later) in zip(starts, starts.dropFirst()) {
            #expect(earlier.at.duration(to: later.at) >= .milliseconds(30))
        }
    }

    @Test(arguments: [1_500, 4_100, 8_192, 15_000])
    func blockBufferedHeaderAndAdjacentBodyAreNotLost(headerPadding: Int) async throws {
        let marker = "unsupported_country"
        let fixture = try await LoopbackProbeFixture { _, _ in
            .init(status: 403,
                  headers: ["X-Fixture-Padding": String(repeating: "x", count: headerPadding)],
                  body: Data(marker.utf8))
        }
        defer { fixture.close() }
        let result = await PrismProbeEngine(testAnchors: [fixture.anchor]).probe(
            endpoint: endpoint(method: .get, expected: [403], limit: 4_096),
            transport: .httpConnect(host: "127.0.0.1", port: fixture.proxy.port.rawValue),
            route: route(), connectionMode: .freshConnection, timeout: .seconds(3)
        )
        // The marker lives in the body bytes that arrived in the same read chunk
        // as the header terminator; losing or truncating them classifies the same
        // response as merely non-standard.
        #expect(result.category == .policyBlocked403)
        #expect(result.httpStatusCode == 403)
    }

    @Test func responseHeaderCapIs64KiB() {
        // Guards the Gemini regression: gemini.google.com serves ~26.5 KiB of
        // security headers on HEAD, so a 16 KiB cap turned a 200 into tcpFailed.
        #expect(HTTPHead.maximumHeaderBytes == 65_536)
    }

    @Test(arguments: [30_000, 60_000])
    func largeResponseHeadersStillSucceed(headerPadding: Int) async throws {
        // 30 KiB mirrors the real Gemini response head; 60 KiB keeps the case
        // close to (but under) the 64 KiB cap, across several 4 KiB read blocks.
        let fixture = try await LoopbackProbeFixture { _, _ in
            .init(status: 200, headers: [
                "Content-Security-Policy": String(repeating: "x", count: headerPadding)
            ])
        }
        defer { fixture.close() }
        let result = await PrismProbeEngine(testAnchors: [fixture.anchor]).probe(
            endpoint: endpoint(), transport: .httpConnect(host: "127.0.0.1", port: fixture.proxy.port.rawValue),
            route: route(), connectionMode: .freshConnection, timeout: .seconds(5)
        )
        #expect(result.category == .success2xx)
        #expect(result.httpStatusCode == 200)
        #expect(result.timing.ttfbMs != nil)
        #expect(await fixture.traffic.requests.count == 1)
    }

    @Test func oversizedUnterminatedHeaderIsRejectedWithBoundedBuffer() async throws {
        let (origin, anchor) = try await rawLoopbackTLSListener(host: "chatgpt.com") { peer in
            _ = try await peer.readHead()
            try await peer.send(Data("HTTP/1.1 200 OK\r\nX-Oversized: ".utf8))
            // ~96 KiB of header bytes followed by no CRLFCRLF at all. The probe
            // must stop at its 64 KiB cap instead of buffering until EOF or the
            // deadline; the server keeps the stream open to prove that.
            for _ in 0..<12 {
                try await peer.send(Data(repeating: 120, count: 8_192))
            }
            try await Task.sleep(for: .milliseconds(500))
        }
        defer { origin.close() }
        let started = ContinuousClock.now
        let result = await PrismProbeEngine(testAnchors: [anchor]).probe(
            endpoint: endpoint(url: "https://127.0.0.1:\(origin.port.rawValue)/"),
            transport: .systemObservation, route: route(), connectionMode: .freshConnection,
            timeout: .seconds(5)
        )
        #expect(result.category == .tcpFailed)
        #expect(result.httpStatusCode == nil)
        #expect(started.duration(to: .now) < .seconds(3))
    }

    @Test func terminatedHeaderBeyondCapIsRejected() async throws {
        // Even a well-formed head that only terminates past 64 KiB is refused,
        // so the cap cannot be bypassed by appending the terminator late.
        let fixture = try await LoopbackProbeFixture { _, _ in
            .init(status: 200, headers: ["X-Oversized": String(repeating: "x", count: 70_000)])
        }
        defer { fixture.close() }
        let result = await PrismProbeEngine(testAnchors: [fixture.anchor]).probe(
            endpoint: endpoint(), transport: .httpConnect(host: "127.0.0.1", port: fixture.proxy.port.rawValue),
            route: route(), connectionMode: .freshConnection, timeout: .seconds(5)
        )
        #expect(result.category == .tcpFailed)
        #expect(result.httpStatusCode == nil)
    }

    @Test func schedulerColdStartLaunchesFirstRoundWithinSeconds() async throws {
        let engine = SchedulerFixtureEngine()
        let scheduler = ProbeScheduler(engine: engine)
        let jobs = ServiceID.allCases.map { service in
            ProbeScheduler.Job(endpoint: endpoint(service: service, id: service.rawValue),
                               transport: .systemObservation, route: route(service), interval: .seconds(60))
        }
        await scheduler.updateNetworkPath(.init(isOnline: true))
        await scheduler.replaceJobs(jobs)
        let deadline = ContinuousClock.now.advanced(by: .seconds(4))
        while await engine.starts.count < ServiceID.allCases.count, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let starts = await engine.starts
        #expect(starts.count == ServiceID.allCases.count)
        #expect(Set(starts.map(\.service)) == Set(ServiceID.allCases))
        if let first = starts.first, let last = starts.last {
            // A 60 s job would normally stagger first probes by 15 s each.
            #expect(first.at.duration(to: last.at) < .seconds(3))
        }
        for (earlier, later) in zip(starts, starts.dropFirst()) {
            #expect(earlier.at.duration(to: later.at) >= .milliseconds(300))
        }
        #expect(await engine.peakConcurrency <= 2)
        // After the compressed first round the scheduler returns to the normal
        // low-power cadence: no extra launch before a full interval elapses.
        try await Task.sleep(for: .milliseconds(900))
        #expect(await engine.starts.count == ServiceID.allCases.count)
        await scheduler.stop()
    }

    @Test func schedulerPausesOfflineAndRefreshesBeforeRecovery() async throws {
        let engine = SchedulerFixtureEngine()
        let scheduler = ProbeScheduler(engine: engine)
        let offline = NetworkPathState(isOnline: false)
        let online = NetworkPathState(isOnline: true, interfaces: ["fixture0"], supportsIPv4: true)
        await scheduler.updateNetworkPath(offline)
        await scheduler.replaceJobs([.init(endpoint: endpoint(), transport: .systemObservation,
                                           route: route(), interval: .milliseconds(120))])
        try await Task.sleep(for: .milliseconds(200))
        #expect(await engine.starts.isEmpty)
        await scheduler.updateNetworkPath(online) {
            #expect(await engine.starts.isEmpty)
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while await engine.starts.isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        await scheduler.updateNetworkPath(offline)
        try await Task.sleep(for: .milliseconds(200))
        #expect(await engine.starts.count == 1)
        await scheduler.stop()
        var observed: [ProbeOutcomeCategory] = []
        for await sample in scheduler.samples { observed.append(sample.category) }
        #expect(observed == [.localOffline])
    }

    @Test func realUnprivilegedICMPAndEntryAuthorization() async throws {
        let prober = UnprivilegedICMPProber(interval: .milliseconds(60), timeout: .milliseconds(500))
        #expect(await prober.poll(entryIPv4: nil, approvedIPv4: "127.0.0.1", entryID: "loopback") == .unavailable(.entryHostUnidentified))
        #expect(await prober.poll(entryIPv4: "127.0.0.1", approvedIPv4: "127.0.0.2", entryID: "loopback") == .unavailable(.entryNotPermitted))
        // Loopback is never treated as a remote entry unless an explicit local test opts in.
        #expect(await prober.poll(entryIPv4: "127.0.0.1", approvedIPv4: "127.0.0.1", entryID: "loopback") == .unavailable(.entryNotPermitted))
        let sharedEpoch = UUID()
        async let serviceA = prober.poll(entryIPv4: "127.0.0.1", approvedIPv4: "127.0.0.1", entryID: "loopback",
                                         pathEpoch: sharedEpoch, allowLoopback: true)
        async let serviceB = prober.poll(entryIPv4: "127.0.0.1", approvedIPv4: "127.0.0.1", entryID: "loopback",
                                         pathEpoch: sharedEpoch, allowLoopback: true)
        let (first, shared) = await (serviceA, serviceB)
        #expect(first == .sampling(entryID: "loopback", sentCount: 1, minSamples: 5))
        #expect(shared == first)
        var result = first
        for _ in 0..<4 {
            try await Task.sleep(for: .milliseconds(70))
            result = await prober.poll(entryIPv4: "127.0.0.1", approvedIPv4: "127.0.0.1", entryID: "loopback",
                                       pathEpoch: sharedEpoch, allowLoopback: true)
        }
        guard case let .available(id, loss, median, count, _) = result else {
            Issue.record("Expected five non-privileged loopback samples; got \(result)")
            return
        }
        #expect(id == "loopback" && count == 5 && loss == 0)
        #expect((median ?? -1) >= 0)
    }

    @Test func icmpProberReportsFilteredOnlyWhenHTTPSIsReachable() async throws {
        let silent = UnprivilegedICMPProber(interval: .milliseconds(1), timeout: .milliseconds(1)) { _, _ in .noReply }
        let epoch = UUID()
        var filtered: IcmpLinkStatus = .unavailable(.disabled)
        for _ in 0..<5 {
            filtered = await silent.poll(
                entryIPv4: "203.0.113.10", approvedIPv4: "203.0.113.10", entryID: "fixture",
                pathEpoch: epoch, httpsReachable: true
            )
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(filtered == .unavailable(.icmpFilteredOrRateLimited))

        await silent.reset()
        var lossy: IcmpLinkStatus = .unavailable(.disabled)
        for _ in 0..<5 {
            lossy = await silent.poll(
                entryIPv4: "203.0.113.10", approvedIPv4: "203.0.113.10", entryID: "fixture",
                pathEpoch: epoch, httpsReachable: false
            )
            try await Task.sleep(for: .milliseconds(2))
        }
        guard case let .available(_, loss, median, count, _) = lossy else {
            Issue.record("Expected a 100% loss reading without HTTPS evidence; got \(lossy)")
            return
        }
        #expect(count == 5 && loss == 1 && median == nil)
    }

    @Test func icmpProberRateLimitsAndResetsSamples() async throws {
        let replies = UnprivilegedICMPProber(interval: .seconds(5), timeout: .milliseconds(1)) { _, _ in .reply(12) }
        let epoch = UUID()
        let first = await replies.poll(
            entryIPv4: "203.0.113.10", approvedIPv4: "203.0.113.10", entryID: "fixture", pathEpoch: epoch
        )
        let second = await replies.poll(
            entryIPv4: "203.0.113.10", approvedIPv4: "203.0.113.10", entryID: "fixture", pathEpoch: epoch
        )
        #expect(first == .sampling(entryID: "fixture", sentCount: 1, minSamples: 5))
        #expect(second == first)
        await replies.reset()
        let afterReset = await replies.poll(
            entryIPv4: "203.0.113.10", approvedIPv4: "203.0.113.10", entryID: "fixture", pathEpoch: epoch
        )
        #expect(afterReset == first)
    }
}
