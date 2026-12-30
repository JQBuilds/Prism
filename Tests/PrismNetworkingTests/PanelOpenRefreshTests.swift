import Foundation
import PrismCore
import Testing
@testable import PrismNetworking

private actor InstantEngine: ProbeEngineProtocol {
    struct Start: Sendable {
        let service: ServiceID
        let at: ContinuousClock.Instant
    }

    private(set) var starts: [Start] = []
    private let delay: TimeInterval

    init(delay: TimeInterval = 0.2) { self.delay = delay }

    func probe(endpoint: ProbeEndpoint, transport: ProbeTransportRoute, route: ResolvedRoute,
               connectionMode: ProbeConnectionMode, timeout: Duration) async -> ProbeSample {
        starts.append(.init(service: endpoint.serviceID, at: .now))
        try? await Task.sleep(for: .seconds(delay))
        return ProbeSample(
            timestamp: .now, serviceID: endpoint.serviceID, endpointID: endpoint.id,
            endpointRole: endpoint.role, routeEpochID: route.routeEpochID, pathID: route.pathID,
            displayNodeName: route.displayNodeName, evidenceLevel: route.evidenceLevel,
            category: .success2xx, timing: .init(), connectionMode: connectionMode
        )
    }

    func invalidateConnections(for serviceID: ServiceID, routeEpochID: RouteEpochID) async {}
}

private func fixtureJob(_ service: ServiceID, epoch: RouteEpochID, interval: Duration) -> ProbeScheduler.Job {
    let endpoint = DefaultProbeCatalog.endpoints().first { $0.serviceID == service && !$0.isAuxiliary }!
    let route = ResolvedRoute(
        serviceID: service, routeEpochID: epoch, pathID: "node-a", displayNodeName: "node-a",
        displayGroupChain: [], mode: .rule, sourceKind: .mihomoUnixSocket,
        evidenceLevel: .verifiedConnection, isDirect: false, isMultiHop: false, resolvedAt: .now
    )
    return ProbeScheduler.Job(
        endpoint: endpoint, transport: .httpConnect(host: "127.0.0.1", port: 7890),
        route: route, interval: interval, timeout: .seconds(2)
    )
}

private func waitUntil(
    timeout: Duration = .seconds(4), _ condition: @escaping @Sendable () async -> Bool
) async throws {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while ContinuousClock.now < deadline {
        if await condition() { return }
        try await Task.sleep(for: .milliseconds(20))
    }
    Issue.record("Timed out waiting for condition")
}

/// Opening the panel shortens the cadence from 60 s to 15 s, but the jobs
/// already scheduled under the collapsed cadence would otherwise wait up to
/// ~15 s for their next due time (the panel showed stale data until the user
/// pressed Refresh). `refreshNow()` — called by the coordinator when the panel
/// opens — must launch every idle job right away.
@Test func refreshNowLaunchesIdleJobsImmediatelyAfterCollapsedCadence() async throws {
    let engine = InstantEngine(delay: 0.2)
    let scheduler = ProbeScheduler(engine: engine)
    await scheduler.updateNetworkPath(.init(isOnline: true, interfaces: ["fixture0"], supportsIPv4: true))
    let epoch = RouteEpochID()
    let services: [ServiceID] = [.chatgpt, .claude, .gemini, .antigravity]
    await scheduler.replaceJobs(services.map { fixtureJob($0, epoch: epoch, interval: .seconds(60)) })
    try await waitUntil(timeout: .seconds(4)) { await engine.starts.count >= 4 }
    // Let the initial cold-start flights finish so every job is idle when the
    // panel opens (an in-flight job is already probing and is skipped by design).
    try await Task.sleep(for: .milliseconds(400))
    #expect(await engine.starts.count == 4)

    // Panel opens: same routes, expanded cadence, immediate kick.
    let kickAt = ContinuousClock.now
    await scheduler.replaceJobs(services.map { fixtureJob($0, epoch: epoch, interval: .seconds(15)) })
    let kickedServices = await scheduler.refreshNow()
    #expect(kickedServices == Set(services), "every idle job must be kicked on open")
    try await waitUntil(timeout: .seconds(2)) { await engine.starts.count >= 8 }
    let kicked = Array(await engine.starts.prefix(8).dropFirst(4))
    for start in kicked {
        let elapsed = kickAt.duration(to: start.at)
        #expect(elapsed < .milliseconds(1_200), "idle job \(start.service.rawValue) waited \(elapsed)")
    }
    #expect(Set(kicked.map(\.service)) == Set(services))

    await scheduler.stop()
}
