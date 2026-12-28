import CryptoKit
import Foundation
import PrismCore
import PrismProxy
import Testing
@testable import PrismApp

private let loopbackTransports: [ProbeTransportRoute] = [
    .httpConnect(host: "127.0.0.1", port: 7890),
    .socks5(host: "127.0.0.1", port: 7890),
]

@Test func automaticModeAcceptsValidDirectNonLoopbackHop() {
    let resolution = PrismICMPEntryPolicy.resolve(
        mode: .automatic, enabled: true, online: true, authorizedHost: "203.0.113.10",
        transports: [.httpConnect(host: "203.0.113.10", port: 7890)],
        controllerEntry: .unavailable(.entryHostUnidentified)
    )
    #expect(resolution.isResolved)
    #expect(resolution.entryIPv4 == "203.0.113.10")
    #expect(resolution.approvedIPv4 == "203.0.113.10")
    #expect(resolution.scope == .verifiedEntry)
    #expect(resolution.entryID == "verified-entry")
    #expect(resolution.unavailable == nil)
}

@Test func automaticModeNeverTreatsLoopbackProxyAsRemoteEntry() {
    let resolution = PrismICMPEntryPolicy.resolve(
        mode: .automatic, enabled: true, online: true, authorizedHost: "203.0.113.10",
        transports: loopbackTransports,
        controllerEntry: .unavailable(.entryHostUnidentified)
    )
    #expect(!resolution.isResolved)
    #expect(resolution.entryIPv4 == nil)
    #expect(resolution.scope == nil)
    #expect(resolution.unavailable == .entryHostUnidentified)
}

@Test func automaticModeUsesTrustworthyControllerMappingForLoopbackProxy() {
    let resolution = PrismICMPEntryPolicy.resolve(
        mode: .automatic, enabled: true, online: true, authorizedHost: "203.0.113.10",
        transports: loopbackTransports,
        controllerEntry: .resolved(entryIPv4: "203.0.113.10")
    )
    #expect(resolution.isResolved)
    #expect(resolution.entryIPv4 == "203.0.113.10")
    #expect(resolution.scope == .verifiedEntry)
    #expect(resolution.unavailable == nil)
}

@Test func automaticModeRejectsMissingOrMismatchedAuthorization() {
    let missing = PrismICMPEntryPolicy.resolve(
        mode: .automatic, enabled: true, online: true, authorizedHost: nil,
        transports: loopbackTransports, controllerEntry: .resolved(entryIPv4: "203.0.113.10")
    )
    #expect(missing.unavailable == .entryNotPermitted)
    #expect(missing.entryIPv4 == nil)

    let mismatch = PrismICMPEntryPolicy.resolve(
        mode: .automatic, enabled: true, online: true, authorizedHost: "203.0.113.99",
        transports: loopbackTransports, controllerEntry: .resolved(entryIPv4: "203.0.113.10")
    )
    #expect(mismatch.unavailable == .entryNotPermitted)
    #expect(mismatch.entryIPv4 == nil)

    let loopbackAuthorization = PrismICMPEntryPolicy.resolve(
        mode: .automatic, enabled: true, online: true, authorizedHost: "127.0.0.1",
        transports: loopbackTransports, controllerEntry: .resolved(entryIPv4: "127.0.0.1")
    )
    #expect(loopbackAuthorization.unavailable == .entryHostUnidentified)
    #expect(loopbackAuthorization.entryIPv4 == nil)
}

@Test func automaticModeReportsAmbiguousAndDirectMappingsConservatively() {
    let ambiguous = PrismICMPEntryPolicy.resolve(
        mode: .automatic, enabled: true, online: true, authorizedHost: "203.0.113.10",
        transports: loopbackTransports, controllerEntry: .unavailable(.entryMappingAmbiguous)
    )
    #expect(ambiguous.unavailable == .entryMappingAmbiguous)
    #expect(ambiguous.entryIPv4 == nil)

    let direct = PrismICMPEntryPolicy.resolve(
        mode: .automatic, enabled: true, online: true, authorizedHost: "203.0.113.10",
        transports: [.systemObservation], controllerEntry: .unavailable(.directRoute)
    )
    #expect(direct.unavailable == .directRoute)
    #expect(direct.entryIPv4 == nil)

    let mixed = PrismICMPEntryPolicy.resolve(
        mode: .automatic, enabled: true, online: true, authorizedHost: "203.0.113.10",
        transports: [.httpConnect(host: "203.0.113.10", port: 7890), .socks5(host: "127.0.0.1", port: 7890)],
        controllerEntry: .resolved(entryIPv4: "203.0.113.10")
    )
    #expect(mixed.unavailable == .entryMappingAmbiguous)
    #expect(mixed.entryIPv4 == nil)

    let split = PrismICMPEntryPolicy.resolve(
        mode: .automatic, enabled: true, online: true, authorizedHost: "203.0.113.10",
        transports: [.httpConnect(host: "203.0.113.10", port: 7890), .httpConnect(host: "203.0.113.20", port: 7890)],
        controllerEntry: .resolved(entryIPv4: "203.0.113.10")
    )
    #expect(split.unavailable == .entryMappingAmbiguous)
}

@Test func manualAuthorizedModeMeasuresOnlyConfiguredEndpointAndLabelsScope() {
    let manual = PrismICMPEntryPolicy.resolve(
        mode: .manualAuthorized, enabled: true, online: true, authorizedHost: "203.0.113.50",
        transports: loopbackTransports, controllerEntry: .unavailable(.entryHostUnidentified)
    )
    #expect(manual.isResolved)
    #expect(manual.entryIPv4 == "203.0.113.50")
    #expect(manual.scope == .configuredEndpoint)
    #expect(manual.entryID == "configured-endpoint")

    for raw in [nil, "", "127.0.0.1", "169.254.1.1", "224.0.0.1", "localhost"] as [String?] {
        let invalid = PrismICMPEntryPolicy.resolve(
            mode: .manualAuthorized, enabled: true, online: true, authorizedHost: raw,
            transports: loopbackTransports, controllerEntry: .resolved(entryIPv4: "203.0.113.50")
        )
        #expect(invalid.unavailable == .manualEndpointInvalid, "unexpectedly accepted \(raw ?? "nil")")
        #expect(invalid.entryIPv4 == nil)
    }
}

@Test func disabledAndOfflineModesReportMeaningfulReasons() {
    let disabled = PrismICMPEntryPolicy.resolve(
        mode: .automatic, enabled: false, online: true, authorizedHost: "203.0.113.10",
        transports: loopbackTransports, controllerEntry: .resolved(entryIPv4: "203.0.113.10")
    )
    #expect(disabled.unavailable == .disabled)
    let offline = PrismICMPEntryPolicy.resolve(
        mode: .manualAuthorized, enabled: true, online: false, authorizedHost: "203.0.113.10",
        transports: loopbackTransports, controllerEntry: .resolved(entryIPv4: "203.0.113.10")
    )
    #expect(offline.unavailable == .localOffline)
}

@Test func sampleKeyChangesOnEntryModeScopeAuthorizationAndSelectionChanges() {
    let automaticA = PrismICMPEntryPolicy.resolve(
        mode: .automatic, enabled: true, online: true, authorizedHost: "203.0.113.10",
        transports: loopbackTransports, controllerEntry: .resolved(entryIPv4: "203.0.113.10")
    )
    let automaticB = PrismICMPEntryPolicy.resolve(
        mode: .automatic, enabled: true, online: true, authorizedHost: "203.0.113.20",
        transports: loopbackTransports, controllerEntry: .resolved(entryIPv4: "203.0.113.20")
    )
    let manual = PrismICMPEntryPolicy.resolve(
        mode: .manualAuthorized, enabled: true, online: true, authorizedHost: "203.0.113.10",
        transports: loopbackTransports, controllerEntry: .resolved(entryIPv4: "203.0.113.10")
    )
    let unauthorized = PrismICMPEntryPolicy.resolve(
        mode: .automatic, enabled: true, online: true, authorizedHost: nil,
        transports: loopbackTransports, controllerEntry: .resolved(entryIPv4: "203.0.113.10")
    )
    #expect(automaticA.sampleKey != automaticB.sampleKey)
    #expect(automaticA.sampleKey != manual.sampleKey)
    #expect(automaticA.sampleKey != unauthorized.sampleKey)
    #expect(manual.sampleKey != unauthorized.sampleKey)
}


/// Opt-in check of the real user entry point on this Mac: autoDiscover with the
/// current system proxy/controller. Read-only; never prints node details or
/// private configuration, and only uses synthetic authorized endpoint literals.
@Test func localRealSystemProxyEntryPointIfAuthorized() async throws {
    guard ProcessInfo.processInfo.environment["PRISM_RUN_LOCAL_CONTROLLER_TEST"] == "1" else { return }
    let settings = AppSettings(proxyDiscoveryPreference: .autoDiscover)
    let inspector = PrismProxyInspector(
        settings: settings, discovery: ProxyDiscoveryCoordinator(), pathKey: SymmetricKey(size: .bits256)
    )
    let snapshot = try await inspector.snapshot()
    let endpoint = try #require(
        DefaultProbeCatalog.endpoints(antigravityChannel: settings.antigravityChannel)
            .first { $0.serviceID == .chatgpt && !$0.isAuxiliary }
    )
    let transport = await inspector.resolveTransportRoute(for: endpoint, settings: settings, snapshot: snapshot)
    let controllerEntry = await inspector.icmpEntryResolution()

    let automatic = PrismICMPEntryPolicy.resolve(
        mode: .automatic, enabled: true, online: true, authorizedHost: nil,
        transports: [transport], controllerEntry: controllerEntry
    )
    // A loopback local proxy must never be silently probed as the remote entry.
    if case let .httpConnect(host, _) = transport, host == "127.0.0.1" || host == "localhost" {
        #expect(automatic.entryIPv4 != "127.0.0.1")
        #expect(automatic.entryIPv4 == nil)
    }
    #expect(automatic.entryIPv4 != "127.0.0.1")

    let manual = PrismICMPEntryPolicy.resolve(
        mode: .manualAuthorized, enabled: true, online: true, authorizedHost: "203.0.113.50",
        transports: [transport], controllerEntry: controllerEntry
    )
    #expect(manual.isResolved)
    #expect(manual.scope == .configuredEndpoint)
    #expect(manual.entryIPv4 == "203.0.113.50")
}

@Test func trustedLocalConfigConsentAuthorizesVerifiedActiveEntryWithoutPersistingIP() {
    let resolution = PrismICMPEntryPolicy.resolve(
        mode: .automatic, enabled: true, online: true, authorizedHost: nil,
        transports: loopbackTransports, controllerEntry: .unavailable(.entryHostUnidentified),
        trustLocalConfig: true, trustedConfigEntry: .resolved(entryIPv4: "203.0.113.10")
    )
    #expect(resolution.isResolved)
    #expect(resolution.entryIPv4 == "203.0.113.10")
    #expect(resolution.scope == .verifiedEntry)

    let notTrusted = PrismICMPEntryPolicy.resolve(
        mode: .automatic, enabled: true, online: true, authorizedHost: nil,
        transports: loopbackTransports, controllerEntry: .unavailable(.entryHostUnidentified),
        trustLocalConfig: false, trustedConfigEntry: .resolved(entryIPv4: "203.0.113.10")
    )
    #expect(notTrusted.unavailable == .entryHostUnidentified)
    #expect(notTrusted.entryIPv4 == nil)

    let mismatchHost = PrismICMPEntryPolicy.resolve(
        mode: .automatic, enabled: true, online: true, authorizedHost: "203.0.113.99",
        transports: loopbackTransports, controllerEntry: .unavailable(.entryHostUnidentified),
        trustLocalConfig: true, trustedConfigEntry: .resolved(entryIPv4: "203.0.113.10")
    )
    #expect(mismatchHost.unavailable == .entryNotPermitted)
    #expect(mismatchHost.entryIPv4 == nil)
}

@Test func trustedLocalConfigConsentKeepsConfigAndControllerAmbiguityTruthful() {
    let unavailable = PrismICMPEntryPolicy.resolve(
        mode: .automatic, enabled: true, online: true, authorizedHost: nil,
        transports: loopbackTransports, controllerEntry: .unavailable(.entryHostUnidentified),
        trustLocalConfig: true, trustedConfigEntry: .unavailable(.trustedConfigUnavailable)
    )
    #expect(unavailable.unavailable == .trustedConfigUnavailable)

    let ambiguousConfig = PrismICMPEntryPolicy.resolve(
        mode: .automatic, enabled: true, online: true, authorizedHost: nil,
        transports: loopbackTransports, controllerEntry: .unavailable(.entryHostUnidentified),
        trustLocalConfig: true, trustedConfigEntry: .unavailable(.trustedConfigAmbiguous)
    )
    #expect(ambiguousConfig.unavailable == .trustedConfigAmbiguous)

    let controllerAmbiguous = PrismICMPEntryPolicy.resolve(
        mode: .automatic, enabled: true, online: true, authorizedHost: nil,
        transports: loopbackTransports, controllerEntry: .unavailable(.entryMappingAmbiguous),
        trustLocalConfig: true, trustedConfigEntry: .resolved(entryIPv4: "203.0.113.10")
    )
    #expect(controllerAmbiguous.unavailable == .entryMappingAmbiguous)

    let conflicting = PrismICMPEntryPolicy.resolve(
        mode: .automatic, enabled: true, online: true, authorizedHost: nil,
        transports: loopbackTransports, controllerEntry: .resolved(entryIPv4: "203.0.113.10"),
        trustLocalConfig: true, trustedConfigEntry: .resolved(entryIPv4: "203.0.113.20")
    )
    #expect(conflicting.unavailable == .entryMappingAmbiguous)

    let confirmed = PrismICMPEntryPolicy.resolve(
        mode: .automatic, enabled: true, online: true, authorizedHost: nil,
        transports: loopbackTransports, controllerEntry: .resolved(entryIPv4: "203.0.113.10"),
        trustLocalConfig: true, trustedConfigEntry: .resolved(entryIPv4: "203.0.113.10")
    )
    #expect(confirmed.isResolved)
    #expect(confirmed.entryIPv4 == "203.0.113.10")

    // Manual mode still measures only the explicitly configured endpoint.
    let manual = PrismICMPEntryPolicy.resolve(
        mode: .manualAuthorized, enabled: true, online: true, authorizedHost: "203.0.113.50",
        transports: loopbackTransports, controllerEntry: .resolved(entryIPv4: "203.0.113.10"),
        trustLocalConfig: true, trustedConfigEntry: .resolved(entryIPv4: "203.0.113.10")
    )
    #expect(manual.scope == .configuredEndpoint)
    #expect(manual.entryIPv4 == "203.0.113.50")
}

@Test func trustedConfigTargetChangeChangesSampleKey() {
    let a = PrismICMPEntryPolicy.resolve(
        mode: .automatic, enabled: true, online: true, authorizedHost: nil,
        transports: loopbackTransports, controllerEntry: .unavailable(.entryHostUnidentified),
        trustLocalConfig: true, trustedConfigEntry: .resolved(entryIPv4: "203.0.113.10")
    )
    let b = PrismICMPEntryPolicy.resolve(
        mode: .automatic, enabled: true, online: true, authorizedHost: nil,
        transports: loopbackTransports, controllerEntry: .unavailable(.entryHostUnidentified),
        trustLocalConfig: true, trustedConfigEntry: .resolved(entryIPv4: "203.0.113.20")
    )
    #expect(a.sampleKey != b.sampleKey)
}

@Test func staleRouteGenerationResultsAreRejectedBeforeEnteringSamples() throws {
    let endpoint = DefaultProbeCatalog.endpoints().first { $0.serviceID == .chatgpt && !$0.isAuxiliary }!
    let oldEpoch = RouteEpochID()
    let newEpoch = RouteEpochID()
    func sample(epoch: RouteEpochID, endpointID: String = endpoint.id) -> ProbeSample {
        ProbeSample(
            timestamp: .now, serviceID: .chatgpt, endpointID: endpointID, endpointRole: endpoint.role,
            routeEpochID: epoch, pathID: "fixture", evidenceLevel: .verifiedConnection,
            category: .routeSwitchCancelled, timing: .init(), connectionMode: .freshConnection
        )
    }
    #expect(PrismMonitorCoordinator.acceptsSample(sample(epoch: oldEpoch), endpointID: endpoint.id, routeEpochID: newEpoch) == false)
    #expect(PrismMonitorCoordinator.acceptsSample(sample(epoch: oldEpoch), endpointID: "other", routeEpochID: oldEpoch) == false)
    #expect(PrismMonitorCoordinator.acceptsSample(sample(epoch: newEpoch), endpointID: endpoint.id, routeEpochID: newEpoch))
    #expect(PrismMonitorCoordinator.acceptsSample(sample(epoch: oldEpoch), endpointID: endpoint.id, routeEpochID: oldEpoch))
}
