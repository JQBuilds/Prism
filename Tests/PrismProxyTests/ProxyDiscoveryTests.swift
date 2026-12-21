import CryptoKit
import Foundation
import PrismCore
import Synchronization
import Testing
@testable import PrismProxy

@Suite struct ProxyDiscoveryTests {
    private let endpoint = DefaultProbeCatalog.endpoints()[0]
    private let key = SymmetricKey(data: Data(repeating: 13, count: 32))
    private let down = MihomoReadOnlyClient { _, _ in throw MihomoClientError.unavailable }

    @Test func controllerFailureUsesSystemProxyWithoutClaimingAnExit() async throws {
        let discovery = ProxyDiscoveryCoordinator(
            systemProxyReader: SystemProxyReader {
                .init(http: .init(host: "127.0.0.1", port: 8001),
                      https: .init(host: "192.0.2.80", port: 8002),
                      socks: .init(host: "::1", port: 8003))
            },
            autoClients: { [down] }, manualClient: { _ in down }
        )
        let settings = AppSettings(manualControllerURL: URL(string: "http://localhost:38001"), manualProxyPort: 8004)
        let inspector = PrismProxyInspector(settings: settings, discovery: discovery, pathKey: key)
        let state = try await inspector.snapshot()
        #expect(state.sourceKind == .systemProxy && !state.isControllerReachable)
        #expect(state.isProxyPortConfigured && state.primaryDisplayNode == nil)
        #expect(state.serviceRoutes.count == 4)
        #expect(state.serviceRoutes.values.allSatisfy { $0.evidenceLevel == .unknown })
        let transport = await inspector.resolveTransportRoute(for: endpoint, settings: settings, snapshot: state)
        #expect(transport == .httpConnect(host: "192.0.2.80", port: 8002))
    }

    @Test func manualLANTakesPriorityWhenSelectedEvenIfPortIsUnavailable() async throws {
        let discovery = ProxyDiscoveryCoordinator(
            systemProxyReader: SystemProxyReader { .init(https: .init(host: "127.0.0.1", port: 8080)) },
            autoClients: { [down] }, manualClient: { _ in down }
        )
        let settings = AppSettings(proxyDiscoveryPreference: .manualProxyPort, manualProxyHost: "192.0.2.2", manualProxyPort: 63_890)
        let inspector = PrismProxyInspector(settings: settings, discovery: discovery, pathKey: key)
        let state = try await inspector.snapshot()
        #expect(state.sourceKind == .manualProxyPort && state.isProxyPortConfigured)
        #expect(await inspector.resolveTransportRoute(for: endpoint, settings: settings, snapshot: state)
                == .httpConnect(host: "192.0.2.2", port: 63_890))
    }

    @Test func discoveryFallsBackToManualPortThenExplicitObservation() async throws {
        let discovery = ProxyDiscoveryCoordinator(
            systemProxyReader: SystemProxyReader { .init() }, autoClients: { [down] }, manualClient: { _ in down }
        )
        let settings = AppSettings(manualProxyPort: 63_890)
        let inspector = PrismProxyInspector(settings: settings, discovery: discovery, pathKey: key)
        let manual = try await inspector.snapshot()
        #expect(manual.sourceKind == .manualProxyPort)
        #expect(await inspector.resolveTransportRoute(for: endpoint, settings: settings, snapshot: manual)
                == .httpConnect(host: "127.0.0.1", port: 63_890))

        let observe = AppSettings(proxyDiscoveryPreference: .observationOnly, manualProxyPort: 63_890)
        await inspector.updateSettings(observe)
        let degraded = try await inspector.snapshot()
        #expect(degraded.sourceKind == .systemObservationDegraded && !degraded.isProxyPortConfigured)
        #expect(degraded.primaryDisplayNode == nil && degraded.statusSummary.contains("降级"))
        #expect(await inspector.resolveTransportRoute(for: endpoint, settings: observe, snapshot: degraded)
                == .systemObservation)

        let unavailable = PrismProxyInspector(discovery: discovery, pathKey: key)
        let noController = try await unavailable.snapshot()
        #expect(noController.sourceKind == .systemObservationDegraded && !noController.isControllerReachable)
    }

    @Test func retainsExplicitSystemEndpointWhenSourceDisappears() async throws {
        let current = MutableSystemSettings(.init(socks: .init(host: "192.0.2.15", port: 63_891)))
        let settings = AppSettings(proxyDiscoveryPreference: .systemProxyOnly)
        let discovery = ProxyDiscoveryCoordinator(
            systemProxyReader: SystemProxyReader { current.get() }, autoClients: { [] }, manualClient: { _ in nil }
        )
        let inspector = PrismProxyInspector(settings: settings, discovery: discovery, pathKey: key)
        let initial = try await inspector.snapshot()
        #expect(initial.sourceKind == .systemProxy)
        #expect(await inspector.resolveTransportRoute(for: endpoint, settings: settings, snapshot: initial)
                == .socks5(host: "192.0.2.15", port: 63_891))
        current.set(.init())
        let fallback = try await inspector.snapshot()
        #expect(fallback.sourceKind == .systemObservationDegraded && fallback.isProxyPortConfigured)
        #expect(await inspector.resolveTransportRoute(for: endpoint, settings: settings, snapshot: fallback)
                == .socks5(host: "192.0.2.15", port: 63_891))
    }

    @Test(arguments: [
        "http://example.com:9090", "http://127.0.0.2:9090", "http://user@localhost:9090",
        "http://localhost:9090/configs", "http://localhost:9090/?secret=x", "http://[::ffff:127.0.0.1]:9090",
    ])
    func rejectsNonLocalOrNonOriginController(address: String) throws {
        let url = try #require(URL(string: address))
        #expect(throws: MihomoClientError.invalidController) { try MihomoReadOnlyClient(controllerURL: url) }
    }

    @Test(arguments: ["http://127.0.0.1:9090", "https://localhost:9090/", "http://[::1]:9090"])
    func acceptsOnlyExplicitLoopbackOrigins(address: String) throws {
        _ = try MihomoReadOnlyClient(controllerURL: #require(URL(string: address)))
    }

    private final class MutableSystemSettings: Sendable {
        private let lock: Mutex<SystemProxyReader.Settings>

        init(_ settings: SystemProxyReader.Settings) { lock = .init(settings) }
        func get() -> SystemProxyReader.Settings { lock.withLock { $0 } }
        func set(_ settings: SystemProxyReader.Settings) { lock.withLock { $0 = settings } }
    }
}
