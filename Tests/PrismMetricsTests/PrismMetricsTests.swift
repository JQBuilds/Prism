import Foundation
import PrismCore
import PrismMetrics
import Testing

// MARK: - Fixtures

private func makeSample(
    service: ServiceID = .claude,
    endpoint: String = "claude.messages",
    epoch: RouteEpochID = RouteEpochID(),
    category: ProbeOutcomeCategory = .success2xx,
    latencyMs: Double? = 500,
    at timestamp: Date,
    pathID: String = "fixture-path",
    failureReason: String? = nil
) -> ProbeSample {
    ProbeSample(
        timestamp: timestamp,
        serviceID: service,
        endpointID: endpoint,
        endpointRole: .apiGateway,
        routeEpochID: epoch,
        pathID: pathID,
        evidenceLevel: .verifiedConnection,
        httpStatusCode: category.countsAsSuccess ? 200 : nil,
        category: category,
        timing: ProbeTimingBreakdown(
            totalDurationMs: latencyMs,
            ttfbMs: latencyMs,
            isConnectionReused: false
        ),
        connectionMode: .freshConnection,
        failureReasonSummary: failureReason
    )
}

private func makeWindow(
    service: ServiceID,
    category: ProbeOutcomeCategory = .success2xx,
    valid: Int = 20,
    success: Int = 20,
    failure: Int = 0,
    timeout: Int = 0,
    p95: Double? = 500,
    jitter: Double? = 0,
    isStale: Bool = false,
    consecutiveFailureCount: Int = 0,
    lastSuccessAt: Date? = Date(),
    scoreState: StabilityScoreState? = nil
) -> ServiceWindowStats {
    ServiceWindowStats(
        serviceID: service,
        endpointID: "\(service.rawValue).primary",
        routeEpochID: RouteEpochID(),
        pathID: "fixture-path-\(service.rawValue)",
        windowDescription: "fixture",
        validSampleCount: valid,
        successSampleCount: success,
        nonTimeoutFailureCount: failure,
        timeoutCount: timeout,
        latestLatencyMs: success > 0 ? p95 : nil,
        meanLatencyMs: success > 0 ? p95 : nil,
        p50LatencyMs: success > 0 ? p95 : nil,
        p95LatencyMs: success >= 10 ? p95 : nil,
        minLatencyMs: success > 0 ? p95 : nil,
        maxLatencyMs: success > 0 ? p95 : nil,
        jitterMs: jitter,
        adjacentPairCount: jitter == nil ? 0 : 1,
        consecutiveFailureCount: consecutiveFailureCount,
        maxBurstFailureStreak: max(consecutiveFailureCount, failure + timeout),
        lastSuccessAt: lastSuccessAt,
        latestCategory: category,
        latestFailureReason: category.countsAsSuccess ? nil : "fixture",
        scoreState: scoreState ?? .sampling(collected: valid, required: 10),
        isRateLimited: category == .rateLimited429,
        isStale: isStale
    )
}

private func makeProxy(
    reachable: Bool = true,
    portConfigured: Bool = true,
    multiNode: Bool = false,
    routes: [ServiceID: ResolvedRoute] = [:],
    status: String = "fixture",
    sourceKind: ProxySourceKind = .mihomoUnixSocket
) -> ProxySnapshot {
    ProxySnapshot(
        capturedAt: Date(),
        sourceKind: sourceKind,
        controllerVersion: "fixture",
        mode: .rule,
        mixedPort: 7890,
        isControllerReachable: reachable,
        isProxyPortConfigured: portConfigured,
        primaryDisplayNode: "fixture",
        isMultiNodeSplit: multiNode,
        serviceRoutes: routes,
        statusSummary: status
    )
}

private func makeRoute(service: ServiceID, pathID: String) -> ResolvedRoute {
    ResolvedRoute(
        serviceID: service,
        routeEpochID: RouteEpochID(),
        pathID: pathID,
        displayNodeName: "fixture",
        displayGroupChain: ["fixture"],
        mode: .rule,
        sourceKind: .mihomoUnixSocket,
        evidenceLevel: .verifiedConnection,
        isDirect: false,
        isMultiHop: false,
        resolvedAt: Date()
    )
}

private func approximately(_ value: Double?, _ expected: Double, tolerance: Double = 1e-6) -> Bool {
    guard let value else { return false }
    return abs(value - expected) <= tolerance
}

// MARK: - Frozen scoring vectors (C-2)

private enum ExpectedScore: Sendable {
    case scored(Int)
    case sampling(Int)
    case unavailable(ScoreUnavailableReason)
}

private struct ScoreVector: Sendable {
    let name: String
    let success: Int
    let failure: Int
    let timeout: Int
    let proxyFailure: Int
    let p95: Double?
    let jitter: Double?
    let adjacentPairs: Int
    let streak: Int
    let latencySampleCount: Int
    let expected: ExpectedScore

    init(
        _ name: String, success: Int, failure: Int, timeout: Int,
        proxyFailure: Int = 0, p95: Double?, jitter: Double?,
        adjacentPairs: Int, streak: Int, latencySampleCount: Int? = nil,
        expected: ExpectedScore
    ) {
        self.name = name
        self.success = success
        self.failure = failure
        self.timeout = timeout
        self.proxyFailure = proxyFailure
        self.p95 = p95
        self.jitter = jitter
        self.adjacentPairs = adjacentPairs
        self.streak = streak
        self.latencySampleCount = latencySampleCount ?? success
        self.expected = expected
    }
}

@Test func frozenStabilityScoringVectorsC1C2C5AndCap() {
    let vectors: [ScoreVector] = [
        .init("V1", success: 20, failure: 0, timeout: 0, p95: 500, jitter: 0,
              adjacentPairs: 1, streak: 0, expected: .scored(100)),
        .init("V2", success: 20, failure: 0, timeout: 0, p95: 500, jitter: 10,
              adjacentPairs: 1, streak: 0, expected: .scored(99)),
        .init("V3", success: 18, failure: 2, timeout: 0, p95: 1_000, jitter: 60,
              adjacentPairs: 1, streak: 1, expected: .scored(84)),
        .init("V4", success: 16, failure: 2, timeout: 2, p95: 1_500, jitter: 120,
              adjacentPairs: 1, streak: 1, expected: .scored(68)),
        .init("V5", success: 12, failure: 5, timeout: 3, p95: 3_000, jitter: 180,
              adjacentPairs: 1, streak: 3, expected: .scored(36)),
        .init("V6", success: 4, failure: 5, timeout: 1, p95: 6_000, jitter: 250,
              adjacentPairs: 1, streak: 4, latencySampleCount: 4, expected: .scored(13)),
        .init("V7", success: 0, failure: 0, timeout: 10, p95: nil, jitter: nil,
              adjacentPairs: 0, streak: 10, latencySampleCount: 0, expected: .scored(0)),
        .init("V8", success: 0, failure: 10, timeout: 0, p95: nil, jitter: nil,
              adjacentPairs: 0, streak: 10, latencySampleCount: 0, expected: .scored(0)),
        .init("V9", success: 15, failure: 3, timeout: 2, p95: 2_000, jitter: 80,
              adjacentPairs: 1, streak: 2, expected: .scored(59)),
        .init("V10", success: 9, failure: 0, timeout: 0, p95: 500, jitter: 0,
              adjacentPairs: 1, streak: 0, expected: .sampling(9)),
        .init("V11", success: 0, failure: 3, timeout: 0, proxyFailure: 3,
              p95: nil, jitter: nil, adjacentPairs: 0, streak: 3,
              latencySampleCount: 0, expected: .unavailable(.proxyUnavailable)),
        .init("V12", success: 15, failure: 3, timeout: 2, p95: 2_000, jitter: 90,
              adjacentPairs: 1, streak: 2, expected: .scored(59)),
        .init("V13", success: 12, failure: 4, timeout: 4, p95: 2_500, jitter: 140,
              adjacentPairs: 1, streak: 2, expected: .scored(44)),
        .init("V14", success: 15, failure: 0, timeout: 5, p95: 500, jitter: 20,
              adjacentPairs: 1, streak: 1, expected: .scored(59)),
        .init("V15", success: 11, failure: 0, timeout: 9, p95: 500, jitter: 20,
              adjacentPairs: 1, streak: 1, expected: .scored(39)),
        .init("20% timeouts", success: 16, failure: 0, timeout: 4, p95: 500,
              jitter: 20, adjacentPairs: 1, streak: 1, expected: .scored(68)),
        .init("24% timeouts no cliff", success: 19, failure: 0, timeout: 6,
              p95: 500, jitter: 0, adjacentPairs: 1, streak: 1, expected: .scored(61)),
        .init("50% alternating failures with zero adjacent pairs", success: 10,
              failure: 10, timeout: 0, p95: 500, jitter: nil, adjacentPairs: 0,
              streak: 1, expected: .scored(35)),
        .init("S=1 T=9", success: 1, failure: 0, timeout: 9, p95: nil,
              jitter: nil, adjacentPairs: 0, streak: 9, latencySampleCount: 1,
              expected: .scored(7)),
        .init("N=3 all proxy failures", success: 0, failure: 3, timeout: 0,
              proxyFailure: 3, p95: nil, jitter: nil, adjacentPairs: 0,
              streak: 3, latencySampleCount: 0, expected: .unavailable(.proxyUnavailable)),
        .init("N=9 sampling", success: 9, failure: 0, timeout: 0, p95: 500,
              jitter: 0, adjacentPairs: 1, streak: 0, expected: .sampling(9)),
        .init("N=10 normal scoring", success: 10, failure: 0, timeout: 0,
              p95: 500, jitter: 0, adjacentPairs: 1, streak: 0, expected: .scored(100)),
    ]

    for vector in vectors {
        let state = StabilityScoringPolicy.score(
            serviceID: .claude,
            successCount: vector.success,
            nonTimeoutFailureCount: vector.failure,
            timeoutCount: vector.timeout,
            proxyFailureCount: vector.proxyFailure,
            isLocalNetworkOffline: false,
            latencySampleCount: vector.latencySampleCount,
            p95LatencyMs: vector.p95,
            jitterMs: vector.jitter,
            adjacentPairCount: vector.adjacentPairs,
            maxBurstFailureStreak: vector.streak
        )
        switch (state, vector.expected) {
        case let (.scored(score, grade, _, lowP95Confidence), .scored(expectedScore)):
            #expect(score == expectedScore, "\(vector.name)")
            #expect(grade == QualityGrade(score: expectedScore), "\(vector.name)")
            #expect(
                lowP95Confidence == (vector.latencySampleCount < 10),
                "\(vector.name) low P95 confidence"
            )
        case let (.sampling(collected, required), .sampling(expectedCollected)):
            #expect(collected == expectedCollected, "\(vector.name)")
            #expect(required == StabilityScoringPolicy.minimumCompletedSamples, "\(vector.name)")
        case let (.unavailable(reason), .unavailable(expectedReason)):
            #expect(reason == expectedReason, "\(vector.name)")
        default:
            Issue.record("Unexpected state for \(vector.name): \(state)")
        }
    }
}

@Test func scoringPriorityPutsOfflineAndProxyBeforeSampling() {
    let offline = StabilityScoringPolicy.score(
        serviceID: .claude, successCount: 0, nonTimeoutFailureCount: 3, timeoutCount: 0,
        proxyFailureCount: 3, isLocalNetworkOffline: true,
        latencySampleCount: 0, p95LatencyMs: nil, jitterMs: nil,
        adjacentPairCount: 0, maxBurstFailureStreak: 3
    )
    #expect(offline == .unavailable(reason: .localNetworkOffline))

    let proxy = StabilityScoringPolicy.score(
        serviceID: .claude, successCount: 0, nonTimeoutFailureCount: 3, timeoutCount: 0,
        proxyFailureCount: 3, isLocalNetworkOffline: false,
        latencySampleCount: 0, p95LatencyMs: nil, jitterMs: nil,
        adjacentPairCount: 0, maxBurstFailureStreak: 3
    )
    #expect(proxy == .unavailable(reason: .proxyUnavailable))

    let sampling = StabilityScoringPolicy.score(
        serviceID: .claude, successCount: 4, nonTimeoutFailureCount: 2, timeoutCount: 0,
        proxyFailureCount: 0, isLocalNetworkOffline: false,
        latencySampleCount: 4, p95LatencyMs: 500, jitterMs: 0,
        adjacentPairCount: 3, maxBurstFailureStreak: 1
    )
    #expect(sampling == .sampling(collected: 6, required: 10))
}

// MARK: - Percentiles and jitter

@Test func percentileUsesType7LinearInterpolation() {
    #expect(approximately(PrismMetricsCalculator.percentile([100, 200, 300, 400], p: 0.5), 250))
    #expect(approximately(PrismMetricsCalculator.percentile([100, 200, 300, 400], p: 0.95), 385))
    #expect(approximately(PrismMetricsCalculator.percentile([100, 200, 300], p: 0), 100))
    #expect(approximately(PrismMetricsCalculator.percentile([100, 200, 300], p: 1), 300))
    #expect(approximately(PrismMetricsCalculator.percentile([500], p: 0.5), 500))
    #expect(PrismMetricsCalculator.percentile([], p: 0.5) == nil)
    #expect(PrismMetricsCalculator.percentile([100], p: -0.1) == nil)
    #expect(PrismMetricsCalculator.percentile([100], p: 1.1) == nil)

    let ten = (1...10).map { Double($0 * 100) }
    #expect(approximately(PrismMetricsCalculator.percentile(ten, p: 0.5), 550))
    #expect(approximately(PrismMetricsCalculator.percentile(ten, p: 0.95), 955))
}

@Test func p95DisplayGateRequiresTenSamples() async {
    let epoch = RouteEpochID()
    let now = Date()
    let nine = (1...9).map { index in
        makeSample(
            epoch: epoch, latencyMs: Double(index * 100),
            at: now.addingTimeInterval(Double(index - 10) * 15)
        )
    }
    let calculator = PrismMetricsCalculator()
    let nineStats = await calculator.statistics(
        for: .claude, endpointID: "claude.messages", routeEpochID: epoch,
        pathID: "fixture", samples: nine, now: now,
        probeInterval: .seconds(15), isLocalNetworkOffline: false
    )
    #expect(nineStats.validSampleCount == 9)
    #expect(nineStats.p95LatencyMs == nil)
    #expect(nineStats.scoreState == .sampling(collected: 9, required: 10))

    let ten = (1...10).map { index in
        makeSample(
            epoch: epoch, latencyMs: Double(index * 100),
            at: now.addingTimeInterval(Double(index - 11) * 15)
        )
    }
    let tenStats = await calculator.statistics(
        for: .claude, endpointID: "claude.messages", routeEpochID: epoch,
        pathID: "fixture", samples: ten, now: now,
        probeInterval: .seconds(15), isLocalNetworkOffline: false
    )
    #expect(tenStats.validSampleCount == 10)
    #expect(approximately(tenStats.p95LatencyMs, 955))
    #expect(approximately(tenStats.p50LatencyMs, 550))
    guard case let .scored(score, _, _, lowP95Confidence) = tenStats.scoreState else {
        Issue.record("Expected a scored state for ten samples")
        return
    }
    #expect(score == 90)
    #expect(!lowP95Confidence)
}

@Test func jitterUsesAdjacentDifferencesAndBreaksChains() async {
    let epoch = RouteEpochID()
    let base = Date()
    let calculator = PrismMetricsCalculator()

    let contiguous = [
        makeSample(epoch: epoch, latencyMs: 100, at: base),
        makeSample(epoch: epoch, latencyMs: 120, at: base.addingTimeInterval(15)),
        makeSample(epoch: epoch, latencyMs: 110, at: base.addingTimeInterval(30)),
    ]
    let contiguousStats = await calculator.statistics(
        for: .claude, endpointID: "claude.messages", routeEpochID: epoch,
        pathID: "fixture", samples: contiguous,
        now: base.addingTimeInterval(31), probeInterval: .seconds(15),
        isLocalNetworkOffline: false
    )
    #expect(contiguousStats.adjacentPairCount == 2)
    #expect(approximately(contiguousStats.jitterMs, 15))

    let split = [
        makeSample(epoch: epoch, latencyMs: 100, at: base),
        makeSample(epoch: epoch, latencyMs: 120, at: base.addingTimeInterval(15)),
        makeSample(epoch: epoch, latencyMs: 300, at: base.addingTimeInterval(615)),
        makeSample(epoch: epoch, latencyMs: 340, at: base.addingTimeInterval(630)),
    ]
    let splitStats = await calculator.statistics(
        for: .claude, endpointID: "claude.messages", routeEpochID: epoch,
        pathID: "fixture", samples: split,
        now: base.addingTimeInterval(640), probeInterval: .seconds(15),
        isLocalNetworkOffline: false
    )
    #expect(splitStats.adjacentPairCount == 2)
    #expect(approximately(splitStats.jitterMs, 30))

    let interrupted = [
        makeSample(epoch: epoch, latencyMs: 100, at: base),
        makeSample(epoch: epoch, category: .serverError5xx, latencyMs: nil,
                   at: base.addingTimeInterval(15)),
        makeSample(epoch: epoch, latencyMs: 300, at: base.addingTimeInterval(30)),
    ]
    let interruptedStats = await calculator.statistics(
        for: .claude, endpointID: "claude.messages", routeEpochID: epoch,
        pathID: "fixture", samples: interrupted,
        now: base.addingTimeInterval(31), probeInterval: .seconds(15),
        isLocalNetworkOffline: false
    )
    #expect(interruptedStats.adjacentPairCount == 0)
    #expect(interruptedStats.jitterMs == nil)

    let excludedInBetween = [
        makeSample(epoch: epoch, latencyMs: 100, at: base),
        makeSample(epoch: epoch, category: .rateLimited429, latencyMs: nil,
                   at: base.addingTimeInterval(15)),
        makeSample(epoch: epoch, latencyMs: 300, at: base.addingTimeInterval(30)),
    ]
    let excludedStats = await calculator.statistics(
        for: .claude, endpointID: "claude.messages", routeEpochID: epoch,
        pathID: "fixture", samples: excludedInBetween,
        now: base.addingTimeInterval(31), probeInterval: .seconds(15),
        isLocalNetworkOffline: false
    )
    #expect(excludedStats.adjacentPairCount == 0)
    #expect(excludedStats.jitterMs == nil)

    let tooFarApart = [
        makeSample(epoch: epoch, latencyMs: 100, at: base),
        makeSample(epoch: epoch, latencyMs: 300, at: base.addingTimeInterval(40)),
    ]
    let tooFarStats = await calculator.statistics(
        for: .claude, endpointID: "claude.messages", routeEpochID: epoch,
        pathID: "fixture", samples: tooFarApart,
        now: base.addingTimeInterval(41), probeInterval: .seconds(15),
        isLocalNetworkOffline: false
    )
    #expect(tooFarStats.adjacentPairCount == 0)
    #expect(tooFarStats.jitterMs == nil)
}

// MARK: - C-1 loss semantics

@Test func lossRatesKeepFailureAndTimeoutMutuallyExclusive() async {
    let epoch = RouteEpochID()
    let now = Date()
    var samples: [ProbeSample] = []
    for index in 0..<16 {
        samples.append(makeSample(
            epoch: epoch, latencyMs: 500,
            at: now.addingTimeInterval(Double(index - 25) * 15)
        ))
    }
    for index in 0..<2 {
        samples.append(makeSample(
            epoch: epoch, category: .serverError5xx, latencyMs: nil,
            at: now.addingTimeInterval(Double(index - 9) * 15)
        ))
    }
    for index in 0..<2 {
        samples.append(makeSample(
            epoch: epoch, category: .timeout, latencyMs: nil,
            at: now.addingTimeInterval(Double(index - 7) * 15)
        ))
    }
    let stats = await PrismMetricsCalculator().statistics(
        for: .claude, endpointID: "claude.messages", routeEpochID: epoch,
        pathID: "fixture", samples: samples, now: now,
        probeInterval: .seconds(15), isLocalNetworkOffline: false
    )
    #expect(stats.validSampleCount == 20)
    #expect(stats.successSampleCount == 16)
    #expect(stats.nonTimeoutFailureCount == 2)
    #expect(stats.timeoutCount == 2)
    #expect(approximately(stats.requestSuccessRate, 0.8))
    #expect(approximately(stats.requestFailureRate, 0.2))
    #expect(approximately(stats.nonTimeoutErrorRate, 0.1))
    #expect(approximately(stats.timeoutRate, 0.1))
    #expect(approximately(stats.availabilityRate, 0.8))
}

@Test func allTimeoutsReportOneHundredPercentTotalFailure() async {
    let epoch = RouteEpochID()
    let now = Date()
    let samples = (0..<20).map { index in
        makeSample(
            epoch: epoch, category: .timeout, latencyMs: nil,
            at: now.addingTimeInterval(Double(index - 20) * 15)
        )
    }
    let stats = await PrismMetricsCalculator().statistics(
        for: .claude, endpointID: "claude.messages", routeEpochID: epoch,
        pathID: "fixture", samples: samples, now: now,
        probeInterval: .seconds(15), isLocalNetworkOffline: false
    )
    #expect(approximately(stats.requestSuccessRate, 0))
    #expect(approximately(stats.requestFailureRate, 1))
    #expect(approximately(stats.nonTimeoutErrorRate, 0))
    #expect(approximately(stats.timeoutRate, 1))
    #expect(stats.hasAlert)
}

// MARK: - Isolation, stale state and end-to-end scoring

@Test func windowIsolationExcludesOtherServiceEndpointAndEpoch() async {
    let epoch = RouteEpochID()
    let otherEpoch = RouteEpochID()
    let now = Date()
    var samples: [ProbeSample] = []
    for index in 0..<10 {
        samples.append(makeSample(
            epoch: epoch, latencyMs: 500,
            at: now.addingTimeInterval(Double(index - 10) * 15)
        ))
    }
    samples.append(makeSample(
        service: .chatgpt, epoch: epoch, latencyMs: 999,
        at: now.addingTimeInterval(-5)
    ))
    samples.append(makeSample(
        endpoint: "claude.gateway", epoch: epoch, latencyMs: 888,
        at: now.addingTimeInterval(-4)
    ))
    samples.append(makeSample(
        epoch: otherEpoch, latencyMs: 777,
        at: now.addingTimeInterval(-3)
    ))
    let stats = await PrismMetricsCalculator().statistics(
        for: .claude, endpointID: "claude.messages", routeEpochID: epoch,
        pathID: "fixture", samples: samples, now: now,
        probeInterval: .seconds(15), isLocalNetworkOffline: false
    )
    #expect(stats.validSampleCount == 10)
    #expect(stats.successSampleCount == 10)
    #expect(stats.meanLatencyMs == 500)
    #expect(stats.maxLatencyMs == 500)
}

@Test func excludedOutcomesAreKeptForDisplayButNotForRates() async {
    let epoch = RouteEpochID()
    let now = Date()
    var samples = (0..<10).map { index in
        makeSample(
            epoch: epoch, latencyMs: 500,
            at: now.addingTimeInterval(Double(index - 15) * 15)
        )
    }
    samples.append(makeSample(
        epoch: epoch, category: .rateLimited429, latencyMs: nil,
        at: now.addingTimeInterval(-4)
    ))
    let stats = await PrismMetricsCalculator().statistics(
        for: .claude, endpointID: "claude.messages", routeEpochID: epoch,
        pathID: "fixture", samples: samples, now: now,
        probeInterval: .seconds(15), isLocalNetworkOffline: false
    )
    #expect(stats.validSampleCount == 10)
    #expect(stats.latestCategory == .rateLimited429)
    #expect(stats.isRateLimited)
    #expect(stats.hasAlert)
    #expect(approximately(stats.requestFailureRate, 0))
}

@Test func staleFlagUsesLastValidCompletionAndKeepsLatestCategory() async {
    let epoch = RouteEpochID()
    let now = Date()
    let samples = (0..<10).map { index in
        makeSample(
            epoch: epoch, latencyMs: 500,
            at: now.addingTimeInterval(Double(index - 20) * 15)
        )
    }
    let stats = await PrismMetricsCalculator().statistics(
        for: .claude, endpointID: "claude.messages", routeEpochID: epoch,
        pathID: "fixture", samples: samples,
        now: now.addingTimeInterval(301), probeInterval: .seconds(15),
        isLocalNetworkOffline: false
    )
    #expect(stats.isStale)
    #expect(stats.hasAlert)
    #expect(stats.latestCategory == .success2xx)
    #expect(stats.lastSuccessAt != nil)
}

@Test func calculatorIntegratesCountsJitterAndScoring() async {
    let epoch = RouteEpochID()
    let now = Date()
    let samples = (1...10).map { index in
        makeSample(
            epoch: epoch, latencyMs: Double(index * 100),
            at: now.addingTimeInterval(Double(index - 11) * 15)
        )
    }
    let stats = await PrismMetricsCalculator().statistics(
        for: .claude, endpointID: "claude.messages", routeEpochID: epoch,
        pathID: "fixture", samples: samples, now: now,
        probeInterval: .seconds(15), isLocalNetworkOffline: false
    )
    #expect(stats.validSampleCount == 10)
    #expect(stats.successSampleCount == 10)
    #expect(stats.adjacentPairCount == 9)
    #expect(approximately(stats.jitterMs, 100))
    #expect(approximately(stats.meanLatencyMs, 550))
    #expect(stats.minLatencyMs == 100)
    #expect(stats.maxLatencyMs == 1_000)
    #expect(stats.latestLatencyMs == 1_000)
    #expect(stats.consecutiveFailureCount == 0)
    guard case let .scored(score, grade, breakdown, lowP95Confidence) = stats.scoreState else {
        Issue.record("Expected a scored state")
        return
    }
    #expect(score == 90)
    #expect(grade == .excellent)
    #expect(approximately(breakdown.c3Jitter, 50))
    #expect(!lowP95Confidence)
}

@Test func proxyUnavailableAndSamplingComeFromRealSamples() async {
    let epoch = RouteEpochID()
    let now = Date()
    let proxyFailures = (0..<3).map { index in
        makeSample(
            epoch: epoch, category: .proxyConnectionFailed, latencyMs: nil,
            at: now.addingTimeInterval(Double(index - 3) * 15)
        )
    }
    let proxyStats = await PrismMetricsCalculator().statistics(
        for: .claude, endpointID: "claude.messages", routeEpochID: epoch,
        pathID: "fixture", samples: proxyFailures, now: now,
        probeInterval: .seconds(15), isLocalNetworkOffline: false
    )
    #expect(proxyStats.scoreState == .unavailable(reason: .proxyUnavailable))
}

// MARK: - Menu bar summary (C-5)

@Test func menuBarMedianMatchesFrozenVectors() {
    let calculator = MenuBarSummaryCalculator()
    let windows = [
        makeWindow(service: .chatgpt, p95: 480, lastSuccessAt: Date()),
        makeWindow(service: .claude, p95: 320, lastSuccessAt: Date()),
        makeWindow(service: .gemini, p95: 700, lastSuccessAt: Date()),
        makeWindow(service: .antigravity, p95: 1_200, lastSuccessAt: Date()),
    ]
    let summary = calculator.summary(
        for: windows, enabledServices: Set(ServiceID.allCases), now: Date()
    )
    #expect(approximately(summary.aggregateLatencyMs, 590))
    #expect(summary.contributingServiceCount == 4)
    #expect(summary.alertLevel == .normal)
    #expect(summary.compactText == "590 ms")
    #expect(!summary.hasAlert)
    #expect(summary.abnormalServices.isEmpty)
}

@Test func menuBarWarnsWhenAnyEnabledServiceIsMissing() {
    let calculator = MenuBarSummaryCalculator()
    let windows = [
        makeWindow(service: .chatgpt, p95: 480, lastSuccessAt: Date()),
        makeWindow(service: .claude, p95: 320, lastSuccessAt: Date()),
        makeWindow(service: .gemini, p95: 700, lastSuccessAt: Date()),
    ]
    let summary = calculator.summary(
        for: windows, enabledServices: Set(ServiceID.allCases), now: Date()
    )
    #expect(approximately(summary.aggregateLatencyMs, 480))
    #expect(summary.contributingServiceCount == 3)
    #expect(summary.alertLevel == .warning)
    #expect(summary.abnormalServices.contains(.antigravity))
    #expect(summary.compactText == "480 ms")
    #expect(summary.tooltipText.contains("3/4"))
    #expect(summary.statusSymbolName == "exclamationmark.triangle")
}

@Test func menuBarNeverMasksFailureTimeoutRateLimitChallengeOrStale() {
    let calculator = MenuBarSummaryCalculator()
    let now = Date()

    let failure = calculator.summary(
        for: [
            makeWindow(service: .chatgpt, category: .serverError5xx, failure: 2,
                       p95: 480, lastSuccessAt: now),
            makeWindow(service: .claude, p95: 320, lastSuccessAt: now),
            makeWindow(service: .gemini, p95: 700, lastSuccessAt: now),
            makeWindow(service: .antigravity, p95: 1_200, lastSuccessAt: now),
        ],
        enabledServices: Set(ServiceID.allCases), now: now
    )
    #expect(failure.alertLevel == .warning)
    #expect(failure.abnormalServices == [.chatgpt])
    #expect(failure.tooltipText.contains("服务端错误"))
    #expect(failure.accessibilityDescription.contains("ChatGPT"))
    #expect(failure.compactText.count <= 8)

    let rateLimited = calculator.summary(
        for: [
            makeWindow(service: .chatgpt, category: .rateLimited429, p95: 480,
                       lastSuccessAt: now.addingTimeInterval(-10)),
            makeWindow(service: .claude, p95: 320, lastSuccessAt: now),
            makeWindow(service: .gemini, p95: 700, lastSuccessAt: now),
            makeWindow(service: .antigravity, p95: 1_200, lastSuccessAt: now),
        ],
        enabledServices: Set(ServiceID.allCases), now: now
    )
    #expect(rateLimited.alertLevel == .warning)
    #expect(rateLimited.abnormalServices.contains(.chatgpt))
    #expect(rateLimited.tooltipText.contains("请求限流"))

    let challenge = calculator.summary(
        for: [
            makeWindow(service: .chatgpt, category: .edgeChallenge, p95: 480,
                       lastSuccessAt: now.addingTimeInterval(-10)),
            makeWindow(service: .claude, p95: 320, lastSuccessAt: now),
            makeWindow(service: .gemini, p95: 700, lastSuccessAt: now),
            makeWindow(service: .antigravity, p95: 1_200, lastSuccessAt: now),
        ],
        enabledServices: Set(ServiceID.allCases), now: now
    )
    #expect(challenge.abnormalServices.contains(.chatgpt))
    #expect(challenge.tooltipText.contains("人机挑战"))

    // Stale means "no fresh completion", not "the machine lost its network".
    // It is still surfaced (C-5) but must not borrow the offline wording, which
    // is reserved for actual local-network/proxy evidence.
    let allStale = calculator.summary(
        for: ServiceID.allCases.map { service in
            makeWindow(service: service, p95: 500, isStale: true,
                       lastSuccessAt: now.addingTimeInterval(-400))
        },
        enabledServices: Set(ServiceID.allCases), now: now
    )
    #expect(allStale.alertLevel == .critical)
    #expect(allStale.compactText == "异常")
    #expect(allStale.statusSymbolName == "exclamationmark.triangle.fill")
    #expect(allStale.tooltipText.contains("样本过期"))
    #expect(allStale.tooltipText.contains("整体状态：异常"))
    #expect(!allStale.tooltipText.contains("整体状态：离线"))

    let localOffline = calculator.summary(
        for: ServiceID.allCases.map { service in
            makeWindow(service: service, category: .localOffline, valid: 0,
                       success: 0, p95: nil, lastSuccessAt: nil)
        },
        enabledServices: Set(ServiceID.allCases), now: now
    )
    #expect(localOffline.alertLevel == .offline)
    #expect(localOffline.compactText == "离线")
    #expect(localOffline.statusSymbolName == "wifi.slash")
    #expect(localOffline.tooltipText.contains("整体状态：离线"))

    // The score layer can declare the local network offline even when the last
    // raw sample is a timeout; the menu bar must follow the score state instead
    // of only looking at latestCategory.
    let offlineViaScoreState = calculator.summary(
        for: ServiceID.allCases.map { service in
            makeWindow(service: service, category: .timeout, valid: 3, success: 0,
                       timeout: 3, p95: nil, lastSuccessAt: nil,
                       scoreState: .unavailable(reason: .localNetworkOffline))
        },
        enabledServices: Set(ServiceID.allCases), now: now
    )
    #expect(offlineViaScoreState.alertLevel == .offline)
    #expect(offlineViaScoreState.compactText == "离线")
}

@Test func menuBarEscalatesTwoFailuresOrLongStreakToCritical() {
    let calculator = MenuBarSummaryCalculator()
    let now = Date()
    let twoFailures = calculator.summary(
        for: [
            makeWindow(service: .chatgpt, category: .serverError5xx, failure: 2,
                       p95: 480, lastSuccessAt: now),
            makeWindow(service: .claude, category: .timeout, timeout: 2,
                       p95: 320, lastSuccessAt: now),
            makeWindow(service: .gemini, p95: 700, lastSuccessAt: now),
            makeWindow(service: .antigravity, p95: 1_200, lastSuccessAt: now),
        ],
        enabledServices: Set(ServiceID.allCases), now: now
    )
    #expect(twoFailures.alertLevel == .critical)
    #expect(twoFailures.compactText == "异常")
    #expect(twoFailures.statusSymbolName == "exclamationmark.triangle.fill")

    let longStreak = calculator.summary(
        for: [
            makeWindow(service: .chatgpt, category: .timeout, timeout: 5,
                       p95: 480, consecutiveFailureCount: 3, lastSuccessAt: now),
            makeWindow(service: .claude, p95: 320, lastSuccessAt: now),
            makeWindow(service: .gemini, p95: 700, lastSuccessAt: now),
            makeWindow(service: .antigravity, p95: 1_200, lastSuccessAt: now),
        ],
        enabledServices: Set(ServiceID.allCases), now: now
    )
    #expect(longStreak.alertLevel == .critical)
    #expect(longStreak.compactText == "异常")
}

// MARK: - Diagnostics matrix

@Test func diagnosticsLocalNetworkOfflineSuppressesServiceFindings() async {
    let windows = ServiceID.allCases.map { service in
        makeWindow(service: service, category: .localOffline, valid: 0, success: 0,
                   p95: nil, lastSuccessAt: nil)
    }
    let findings = await PrismMetricsCalculator().diagnostics(
        for: windows, proxy: makeProxy(), icmp: .unavailable(.localOffline)
    )
    #expect(findings.count == 1)
    #expect(findings.first?.code == "localNetworkOffline")
    #expect(findings.first?.severity == .critical)
    #expect(!findings.contains { $0.code == "serviceTransportFailure" })
}

@Test func diagnosticsProxyUnavailableSuppressesDownstreamAttribution() async {
    let windows = ServiceID.allCases.map { service in
        makeWindow(
            service: service, category: .proxyConnectionFailed,
            valid: 3, success: 0, failure: 3, p95: nil, lastSuccessAt: nil,
            scoreState: .unavailable(reason: .proxyUnavailable)
        )
    }
    let findings = await PrismMetricsCalculator().diagnostics(
        for: windows,
        proxy: makeProxy(reachable: false, portConfigured: false),
        icmp: .sampling(entryID: "fixture", sentCount: 1, minSamples: 5)
    )
    #expect(findings.count == 1)
    #expect(findings.first?.code == "proxyUnavailable")
    #expect(findings.first?.severity == .critical)
}

@Test func diagnosticsLocalNetworkOfflineViaScoreStateSuppressesServiceFindings() async {
    // The score layer may mark the local network offline while the latest raw
    // sample is a timeout. That must still suppress per-service timeout findings.
    let windows = ServiceID.allCases.map { service in
        makeWindow(
            service: service, category: .timeout, valid: 3, success: 0,
            timeout: 3, p95: nil, lastSuccessAt: nil,
            scoreState: .unavailable(reason: .localNetworkOffline)
        )
    }
    let findings = await PrismMetricsCalculator().diagnostics(
        for: windows, proxy: makeProxy(), icmp: .sampling(entryID: "fixture", sentCount: 1, minSamples: 5)
    )
    #expect(findings.count == 1)
    #expect(findings.first?.code == "localNetworkOffline")
    #expect(!findings.contains { $0.code == "serviceTimeout" })
    #expect(!findings.contains { $0.code == "proxyUnavailable" })
}

@Test func diagnosticsStaleSamplesDoNotClaimLocalNetworkOffline() async {
    // Staleness alone is not local-network evidence, so diagnostics must not
    // fabricate an offline verdict from windows that merely stopped updating.
    let windows = ServiceID.allCases.map { service in
        makeWindow(service: service, p95: 500, isStale: true,
                   lastSuccessAt: Date().addingTimeInterval(-400))
    }
    let findings = await PrismMetricsCalculator().diagnostics(
        for: windows, proxy: makeProxy(), icmp: .sampling(entryID: "fixture", sentCount: 1, minSamples: 5)
    )
    #expect(!findings.contains { $0.code == "localNetworkOffline" })
    #expect(findings.contains { $0.code == "awaitingSamples" })
}

@Test func diagnosticsNonControllerProxySourceDoesNotReportProxyUnavailable() async {
    // systemProxy / manualProxyPort / degraded observation have no usable
    // controller, so an unreachable controller is expected and must not be
    // reported as a proxy outage while explicit probes keep succeeding.
    let windows = ServiceID.allCases.map { makeWindow(service: $0, p95: 500) }
    for sourceKind in [
        ProxySourceKind.systemProxy,
        .manualProxyPort,
        .systemObservationDegraded,
    ] {
        let findings = await PrismMetricsCalculator().diagnostics(
            for: windows,
            proxy: makeProxy(reachable: false, portConfigured: false, sourceKind: sourceKind),
            icmp: .sampling(entryID: "fixture", sentCount: 1, minSamples: 5)
        )
        #expect(!findings.contains { $0.code == "proxyUnavailable" }, "\(sourceKind.rawValue)")
        #expect(findings.contains { $0.code == "networkHealthy" }, "\(sourceKind.rawValue)")
        #expect(!findings.contains { $0.severity == .critical }, "\(sourceKind.rawValue)")
    }
}

@Test func diagnosticsNonControllerProxySourceKeepsSingleServiceFailureAttribution() async {
    // A minority proxy failure stays attributable to that service: the global
    // proxyUnavailable verdict is reserved for a majority of failed windows.
    let windows = [
        makeWindow(
            service: .chatgpt, category: .proxyConnectionFailed, valid: 3,
            success: 0, failure: 3, p95: nil, lastSuccessAt: nil,
            scoreState: .unavailable(reason: .proxyUnavailable)
        ),
        makeWindow(service: .claude, p95: 320),
        makeWindow(service: .gemini, p95: 700),
        makeWindow(service: .antigravity, p95: 1_200),
    ]
    let findings = await PrismMetricsCalculator().diagnostics(
        for: windows,
        proxy: makeProxy(reachable: false, portConfigured: false, sourceKind: .systemProxy),
        icmp: .sampling(entryID: "fixture", sentCount: 1, minSamples: 5)
    )
    #expect(!findings.contains { $0.code == "proxyUnavailable" })
    let attribution = findings.first { $0.code == "serviceProxyConnectionFailure" }
    #expect(attribution?.affectedServices == [.chatgpt])
    #expect(attribution?.severity == .warning)
}

@Test func diagnosticsSingleServiceRateLimit() async {
    let windows = [
        makeWindow(service: .chatgpt, category: .rateLimited429, p95: 480,
                   lastSuccessAt: Date().addingTimeInterval(-10)),
        makeWindow(service: .claude, p95: 320),
        makeWindow(service: .gemini, p95: 700),
        makeWindow(service: .antigravity, p95: 1_200),
    ]
    let findings = await PrismMetricsCalculator().diagnostics(
        for: windows, proxy: makeProxy(), icmp: .sampling(entryID: "e", sentCount: 1, minSamples: 5)
    )
    let rateLimit = findings.first { $0.code == "serviceRateLimited" }
    #expect(rateLimit != nil)
    #expect(rateLimit?.affectedServices == [.chatgpt])
    #expect(rateLimit?.severity == .warning)
}

@Test func diagnosticsSingleServiceTransportFailure() async {
    let windows = [
        makeWindow(service: .chatgpt, category: .tlsFailed, valid: 5, success: 0,
                   failure: 5, p95: nil, lastSuccessAt: nil),
        makeWindow(service: .claude, p95: 320),
        makeWindow(service: .gemini, p95: 700),
        makeWindow(service: .antigravity, p95: 1_200),
    ]
    let findings = await PrismMetricsCalculator().diagnostics(
        for: windows, proxy: makeProxy(), icmp: .sampling(entryID: "e", sentCount: 1, minSamples: 5)
    )
    let transport = findings.first { $0.code == "serviceTransportFailure" }
    #expect(transport != nil)
    #expect(transport?.affectedServices == [.chatgpt])
    #expect(transport?.detail.contains("TLS") == true || transport?.detail.contains("传输") == true)
}

@Test func diagnosticsPolicyChallengeInterceptionAndDrift() async {
    let cases: [(ProbeOutcomeCategory, String)] = [
        (.policyBlocked403, "servicePolicyBlocked"),
        (.edgeChallenge, "serviceEdgeChallenge"),
        (.intercepted, "serviceIntercepted"),
        (.endpointDrift, "serviceEndpointDrift"),
        (.redirectAnomaly, "serviceRedirectAnomaly"),
    ]
    for (category, code) in cases {
        let windows = [
            makeWindow(service: .chatgpt, category: category,
                       lastSuccessAt: Date().addingTimeInterval(-10)),
            makeWindow(service: .claude, p95: 320),
            makeWindow(service: .gemini, p95: 700),
            makeWindow(service: .antigravity, p95: 1_200),
        ]
        let findings = await PrismMetricsCalculator().diagnostics(
            for: windows, proxy: makeProxy(),
            icmp: .sampling(entryID: "e", sentCount: 1, minSamples: 5)
        )
        #expect(findings.contains { $0.code == code }, "\(category.rawValue)")
    }
}

@Test func diagnosticsSharedLinkCongestionIsCautious() async {
    let windows = ServiceID.allCases.map { service in
        makeWindow(service: service, p95: 3_000, jitter: 300)
    }
    let findings = await PrismMetricsCalculator().diagnostics(
        for: windows, proxy: makeProxy(), icmp: .sampling(entryID: "e", sentCount: 1, minSamples: 5)
    )
    let congestion = findings.first { $0.code == "sharedLinkCongestion" }
    #expect(congestion != nil)
    #expect(congestion?.affectedServices.count == 4)
    #expect(congestion?.detail.contains("疑似") == true)
}

@Test func diagnosticsDistinguishesICMPLossFromICMPRateLimit() async {
    let healthy = ServiceID.allCases.map { makeWindow(service: $0, p95: 500) }
    let ambiguous = await PrismMetricsCalculator().diagnostics(
        for: healthy, proxy: makeProxy(),
        icmp: .available(entryID: "entry", lossRate: 0.4, rttP50Ms: 30,
                         sampleCount: 10, updatedAt: Date())
    )
    #expect(ambiguous.contains { $0.code == "icmpLossAmbiguous" })
    #expect(!ambiguous.contains { $0.code == "icmpPacketLoss" })

    let failing = ServiceID.allCases.map { service in
        makeWindow(service: service, failure: 5, p95: 500)
    }
    let packetLoss = await PrismMetricsCalculator().diagnostics(
        for: failing, proxy: makeProxy(),
        icmp: .available(entryID: "entry", lossRate: 0.5, rttP50Ms: 60,
                         sampleCount: 10, updatedAt: Date())
    )
    #expect(packetLoss.contains { $0.code == "icmpPacketLoss" })
}

@Test func diagnosticsMultiNodeSplitHealthyAndRecovered() async {
    let routes: [ServiceID: ResolvedRoute] = [
        .chatgpt: makeRoute(service: .chatgpt, pathID: "path-a"),
        .claude: makeRoute(service: .claude, pathID: "path-b"),
    ]
    let split = await PrismMetricsCalculator().diagnostics(
        for: ServiceID.allCases.map { makeWindow(service: $0, p95: 500) },
        proxy: makeProxy(multiNode: true, routes: routes),
        icmp: .sampling(entryID: "e", sentCount: 1, minSamples: 5)
    )
    #expect(split.contains { $0.code == "multiNodeSplit" })

    let healthy = await PrismMetricsCalculator().diagnostics(
        for: ServiceID.allCases.map { makeWindow(service: $0, p95: 500) },
        proxy: makeProxy(), icmp: .sampling(entryID: "e", sentCount: 1, minSamples: 5)
    )
    #expect(healthy.contains { $0.code == "networkHealthy" })
    #expect(!healthy.contains { $0.code == "networkRecovered" })

    let recovered = await PrismMetricsCalculator().diagnostics(
        for: ServiceID.allCases.map {
            makeWindow(service: $0, success: 18, failure: 2, p95: 500)
        },
        proxy: makeProxy(), icmp: .sampling(entryID: "e", sentCount: 1, minSamples: 5)
    )
    #expect(recovered.contains { $0.code == "networkRecovered" })
}

// MARK: - Trend chart gaps, switches and peaks

@Test func trendChartPreservesGapsAndNeverConnectsAcrossThem() {
    let epoch = RouteEpochID()
    let base = Date()
    let samples = [
        makeSample(epoch: epoch, latencyMs: 100, at: base),
        makeSample(epoch: epoch, latencyMs: 120, at: base.addingTimeInterval(15)),
        makeSample(epoch: epoch, latencyMs: 110, at: base.addingTimeInterval(30)),
        makeSample(epoch: epoch, latencyMs: 300, at: base.addingTimeInterval(600)),
        makeSample(epoch: epoch, latencyMs: 340, at: base.addingTimeInterval(615)),
    ]
    let series = TrendChartSeriesBuilder().build(
        serviceID: .claude, endpointID: "claude.messages", samples: samples,
        range: .fifteenMinutes, now: base.addingTimeInterval(700),
        probeInterval: .seconds(15)
    )
    #expect(series.segments.count == 2)
    #expect(series.segments[0].points.count == 3)
    #expect(series.segments[1].points.count == 2)
    #expect(series.gaps.count == 1)
    #expect(series.gaps.first?.reason == .samplingGap)
    #expect(series.points.allSatisfy { $0.routeEpochID == epoch })
}

@Test func trendChartMarksTimeoutsFailuresOfflineAndNodeSwitch() {
    let firstEpoch = RouteEpochID()
    let secondEpoch = RouteEpochID()
    let base = Date()
    let samples = [
        makeSample(epoch: firstEpoch, latencyMs: 100, at: base),
        makeSample(epoch: firstEpoch, category: .timeout, latencyMs: nil,
                   at: base.addingTimeInterval(15)),
        makeSample(epoch: firstEpoch, category: .serverError5xx, latencyMs: nil,
                   at: base.addingTimeInterval(30)),
        makeSample(epoch: firstEpoch, category: .localOffline, latencyMs: nil,
                   at: base.addingTimeInterval(45)),
        makeSample(epoch: firstEpoch, latencyMs: 500, at: base.addingTimeInterval(60)),
        makeSample(epoch: secondEpoch, latencyMs: 200, at: base.addingTimeInterval(75)),
    ]
    let series = TrendChartSeriesBuilder().build(
        serviceID: .claude, endpointID: "claude.messages", samples: samples,
        range: .fifteenMinutes, now: base.addingTimeInterval(100),
        probeInterval: .seconds(15)
    )
    #expect(series.events.contains { $0.kind == .timeout })
    #expect(series.events.contains { $0.kind == .failure })
    #expect(series.events.contains { $0.kind == .gap })
    #expect(series.events.contains { $0.kind == .nodeSwitch })
    #expect(series.gaps.contains { $0.reason == .networkInterruption })
    #expect(series.gaps.contains { $0.reason == .routeEpochChange })
    #expect(series.nodeSwitchEvents.count == 1)
    #expect(series.segments.count >= 3)
    #expect(series.points.contains { $0.category == .timeout && $0.latencyMs == nil })
    #expect(series.points.contains { $0.category == .serverError5xx && $0.latencyMs == nil })
}

@Test func trendChartAggregationKeepsPeaksAndFailureMarkers() {
    let epoch = RouteEpochID()
    let base = Date().addingTimeInterval(-3_600)
    var samples: [ProbeSample] = (1...20).map { index in
        makeSample(
            epoch: epoch, latencyMs: Double(index * 100),
            at: base.addingTimeInterval(Double(index) * 5)
        )
    }
    samples.append(makeSample(
        epoch: epoch, latencyMs: 5_000,
        at: base.addingTimeInterval(110)
    ))
    samples.append(makeSample(
        epoch: epoch, category: .timeout, latencyMs: nil,
        at: base.addingTimeInterval(115)
    ))
    let series = TrendChartSeriesBuilder().build(
        serviceID: .claude, endpointID: "claude.messages", samples: samples,
        range: .twentyFourHours, now: Date(),
        probeInterval: .seconds(15)
    )
    #expect(series.peakLatencyMs == 5_000)
    #expect(series.points.contains { $0.latencyMs == 5_000 })
    #expect(series.points.contains { $0.category == .timeout })
    #expect(series.timeoutAndFailureEvents.contains { $0.kind == .timeout })
    #expect(series.points.count < samples.count)
}

@Test func trendChartFiltersByRangeAndEndpoint() {
    let epoch = RouteEpochID()
    let now = Date()
    let samples = [
        makeSample(epoch: epoch, latencyMs: 100, at: now.addingTimeInterval(-1_000)),
        makeSample(epoch: epoch, latencyMs: 200, at: now.addingTimeInterval(-60)),
        makeSample(endpoint: "claude.gateway", epoch: epoch, latencyMs: 300,
                   at: now.addingTimeInterval(-50)),
    ]
    let series = TrendChartSeriesBuilder().build(
        serviceID: .claude, endpointID: "claude.messages", samples: samples,
        range: .fiveMinutes, now: now, probeInterval: .seconds(15)
    )
    #expect(series.points.count == 1)
    #expect(series.points.first?.latencyMs == 200)
}

// MARK: - P1-3 cold-start staggering regressions

@Test func coldStartFirstCompletionDoesNotMarkWaitingServicesAbnormalOrStale() async {
    let calculator = PrismMetricsCalculator()
    let now = Date()
    let epoch = RouteEpochID()
    let chatgptSample = makeSample(
        service: .chatgpt, endpoint: "chatgpt.website", epoch: epoch,
        latencyMs: 480, at: now
    )
    let chatgpt = await calculator.statistics(
        for: .chatgpt, endpointID: "chatgpt.website", routeEpochID: epoch,
        pathID: "fixture", samples: [chatgptSample], now: now,
        probeInterval: .seconds(15), isLocalNetworkOffline: false
    )
    #expect(chatgpt.validSampleCount == 1)
    #expect(!chatgpt.isStale)

    var windows = [chatgpt]
    for service in [ServiceID.claude, .gemini, .antigravity] {
        let waiting = await calculator.statistics(
            for: service, endpointID: "\(service.rawValue).primary", routeEpochID: epoch,
            pathID: "fixture", samples: [], now: now,
            probeInterval: .seconds(15), isLocalNetworkOffline: false
        )
        // A brand-new epoch is "waiting for its first sample", not "stale".
        #expect(waiting.validSampleCount == 0)
        #expect(waiting.latestCategory == nil)
        #expect(!waiting.isStale)
        #expect(!waiting.hasAlert)
        windows.append(waiting)
    }

    let summary = MenuBarSummaryCalculator().summary(
        for: windows, enabledServices: Set(ServiceID.allCases), now: now
    )
    #expect(summary.alertLevel == .normal)
    #expect(!summary.hasAlert)
    #expect(summary.compactText == "480 ms")
    #expect(summary.abnormalServices.isEmpty)
    #expect(summary.awaitingFirstSampleServices.count == 3)
    #expect(summary.statusSymbolName == "network")
    #expect(summary.tooltipText.contains("其余 3 个服务采样中"))
    #expect(summary.accessibilityDescription.contains("其余 3 个服务仍在采样中"))
    #expect(!summary.tooltipText.contains("样本过期"))
    #expect(!summary.tooltipText.contains("异常"))
}

@Test func coldStartAllServicesWaitingShowsSamplingStateWithoutAlert() {
    let now = Date()
    let epoch = RouteEpochID()
    let waitingWindows = ServiceID.allCases.map { service in
        ServiceWindowStats(
            serviceID: service,
            endpointID: "\(service.rawValue).primary",
            routeEpochID: epoch,
            pathID: "fixture",
            windowDescription: "fixture",
            validSampleCount: 0,
            successSampleCount: 0,
            nonTimeoutFailureCount: 0,
            timeoutCount: 0,
            scoreState: .sampling(collected: 0, required: 10),
            isStale: false
        )
    }
    let summary = MenuBarSummaryCalculator().summary(
        for: waitingWindows, enabledServices: Set(ServiceID.allCases), now: now
    )
    #expect(summary.alertLevel == .normal)
    #expect(!summary.hasAlert)
    #expect(summary.abnormalServices.isEmpty)
    #expect(summary.aggregateLatencyMs == nil)
    #expect(summary.compactText == "— ms")
    #expect(summary.isAwaitingFirstSamples)
    #expect(summary.tooltipText.contains("所有启用服务均在采样中"))
    #expect(summary.accessibilityDescription.contains("正在等待所有启用服务的首批探测样本"))
}

@Test func realSamplesOlderThanThreeHundredSecondsStillRaiseAStaleAlert() async {
    let calculator = PrismMetricsCalculator()
    let now = Date()
    let epoch = RouteEpochID()
    let old = now.addingTimeInterval(-400)
    let samples = (1...10).map { index in
        makeSample(
            service: .claude, endpoint: "claude.messages", epoch: epoch,
            latencyMs: 320, at: old.addingTimeInterval(Double(index - 10) * 15)
        )
    }
    let stale = await calculator.statistics(
        for: .claude, endpointID: "claude.messages", routeEpochID: epoch,
        pathID: "fixture", samples: samples, now: now,
        probeInterval: .seconds(15), isLocalNetworkOffline: false
    )
    #expect(stale.validSampleCount == 10)
    #expect(stale.isStale)
    #expect(stale.hasAlert)

    let windows = [stale] + [.chatgpt, .gemini, .antigravity].map { service in
        makeWindow(service: service, p95: 500, lastSuccessAt: now)
    }
    let summary = MenuBarSummaryCalculator().summary(
        for: windows, enabledServices: Set(ServiceID.allCases), now: now
    )
    #expect(summary.hasAlert)
    #expect(summary.alertLevel == .warning)
    #expect(summary.abnormalServices == [.claude])
    #expect(summary.tooltipText.contains("样本过期"))
    #expect(summary.tooltipText.contains("整体状态：需要关注"))
}

@Test func staleDetectionUsesTheLastCompletionEvenOutsideTheFifteenMinuteWindow() async {
    let calculator = PrismMetricsCalculator()
    let now = Date()
    let epoch = RouteEpochID()
    let samples = (1...10).map { index in
        makeSample(
            service: .claude, endpoint: "claude.messages", epoch: epoch,
            latencyMs: 320, at: now.addingTimeInterval(-1_200 + Double(index))
        )
    }
    let stats = await calculator.statistics(
        for: .claude, endpointID: "claude.messages", routeEpochID: epoch,
        pathID: "fixture", samples: samples, now: now,
        probeInterval: .seconds(15), isLocalNetworkOffline: false
    )
    // No completion falls inside the statistics window, but the scope did have
    // real completions more than 300 s ago, so it is stale rather than
    // "still waiting for its first sample".
    #expect(stats.validSampleCount == 0)
    #expect(stats.latestCategory == .success2xx)
    #expect(stats.isStale)
    #expect(stats.hasAlert)
}
