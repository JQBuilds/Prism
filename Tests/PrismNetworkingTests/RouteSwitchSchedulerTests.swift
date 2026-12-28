import Foundation
import PrismCore
import Testing
@testable import PrismNetworking

private actor LateResultEngine: ProbeEngineProtocol {
    struct Start: Sendable {
        let epoch: RouteEpochID
        let at: ContinuousClock.Instant
    }

    private(set) var starts: [Start] = []
    private(set) var invalidated: [RouteEpochID] = []
    private let delay: TimeInterval

    init(delay: TimeInterval) { self.delay = delay }

    func probe(endpoint: ProbeEndpoint, transport: ProbeTransportRoute, route: ResolvedRoute,
               connectionMode: ProbeConnectionMode, timeout: Duration) async -> ProbeSample {
        starts.append(.init(epoch: route.routeEpochID, at: .now))
        return await withCheckedContinuation { continuation in
            DispatchQueue.global().asyncAfter(deadline: .now() + delay) {
                continuation.resume(returning: ProbeSample(
                    timestamp: .now, serviceID: endpoint.serviceID, endpointID: endpoint.id,
                    endpointRole: endpoint.role, routeEpochID: route.routeEpochID, pathID: route.pathID,
                    displayNodeName: route.displayNodeName, evidenceLevel: route.evidenceLevel,
                    category: .success2xx, timing: .init(), connectionMode: connectionMode
                ))
            }
        }
    }

    func invalidateConnections(for serviceID: ServiceID, routeEpochID: RouteEpochID) async {
        invalidated.append(routeEpochID)
    }
}

private actor SampleLog {
    private(set) var samples: [ProbeSample] = []
    func append(_ sample: ProbeSample) { samples.append(sample) }
    func count() -> Int { samples.count }
    func samples(for epoch: RouteEpochID) -> [ProbeSample] { samples.filter { $0.routeEpochID == epoch } }
}

private func fixtureEndpoint() -> ProbeEndpoint {
    DefaultProbeCatalog.endpoints().first { $0.serviceID == .chatgpt && !$0.isAuxiliary }!
}

private func fixtureRoute(epoch: RouteEpochID, pathID: String) -> ResolvedRoute {
    ResolvedRoute(
        serviceID: .chatgpt, routeEpochID: epoch, pathID: pathID, displayNodeName: pathID,
        displayGroupChain: [], mode: .rule, sourceKind: .mihomoUnixSocket,
        evidenceLevel: .verifiedConnection, isDirect: false, isMultiHop: false, resolvedAt: .now
    )
}

private func fixtureJob(epoch: RouteEpochID, pathID: String) -> ProbeScheduler.Job {
    ProbeScheduler.Job(
        endpoint: fixtureEndpoint(), transport: .httpConnect(host: "127.0.0.1", port: 7890),
        route: fixtureRoute(epoch: epoch, pathID: pathID), interval: .seconds(30), timeout: .seconds(2)
    )
}

private func waitFor(
    timeout: Duration = .seconds(3), _ condition: @escaping @Sendable () async -> Bool
) async throws {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while ContinuousClock.now < deadline {
        if await condition() { return }
        try await Task.sleep(for: .milliseconds(15))
    }
    Issue.record("Timed out waiting for condition")
}

@Test func routeSwitchCancelsOldGenerationSamplesNewNodeImmediatelyAndRejectsLateResult() async throws {
    let engine = LateResultEngine(delay: 0.35)
    let scheduler = ProbeScheduler(engine: engine)
    let log = SampleLog()
    let consumer = Task { for await sample in scheduler.samples { await log.append(sample) } }
    await scheduler.updateNetworkPath(.init(isOnline: true, interfaces: ["fixture0"], supportsIPv4: true))
    let epochA = RouteEpochID()
    await scheduler.replaceJobs([fixtureJob(epoch: epochA, pathID: "node-a")])
    try await waitFor { await engine.starts.count == 1 }

    let epochB = RouteEpochID()
    let switchAt = ContinuousClock.now
    await scheduler.replaceJobs([fixtureJob(epoch: epochB, pathID: "node-b")])
    try await waitFor { await engine.starts.count == 2 }
    let newStart = try #require(await engine.starts.last)
    #expect(newStart.epoch == epochB)
    #expect(switchAt.duration(to: newStart.at) < .milliseconds(500), "new node was not sampled immediately")
    #expect(await engine.invalidated.contains(epochA))

    // The old generation result arrives late, after the route already changed.
    // It is detached and dropped; only the new generation may enter samples.
    try await waitFor { await log.samples(for: epochB).count == 1 }
    try await Task.sleep(for: .milliseconds(450))
    #expect(await log.samples(for: epochA).isEmpty)
    let newSamples = await log.samples(for: epochB)
    let newSample = try #require(newSamples.first)
    #expect(newSample.category == .success2xx)
    #expect(newSample.pathID == "node-b")

    // A → B → A creates distinct generations and never reuses the old epoch.
    let epochA2 = RouteEpochID()
    await scheduler.replaceJobs([fixtureJob(epoch: epochA2, pathID: "node-a-again")])
    try await waitFor { await engine.starts.count == 3 }
    #expect(await engine.starts.last?.epoch == epochA2)
    #expect(epochA2 != epochA && epochA2 != epochB)

    await scheduler.stop()
    consumer.cancel()
}
