import PrismCore
import Testing

private struct ScoreVector: Sendable {
    let name: String
    let success: Int
    let failure: Int
    let timeouts: Int
    let p95: Double?
    let jitter: Double?
    let streak: Int
    let expected: Int

    init(_ name: String, _ success: Int, _ failure: Int, _ timeouts: Int,
         _ p95: Double?, _ jitter: Double?, _ streak: Int, _ expected: Int) {
        self.name = name
        self.success = success
        self.failure = failure
        self.timeouts = timeouts
        self.p95 = p95
        self.jitter = jitter
        self.streak = streak
        self.expected = expected
    }
}

@Test(arguments: [
    ScoreVector("V1", 20, 0, 0, 500, 0, 0, 100),
    ScoreVector("V2", 20, 0, 0, 500, 10, 0, 99),
    ScoreVector("V3", 18, 2, 0, 1_000, 60, 1, 84),
    ScoreVector("V4", 16, 2, 2, 1_500, 120, 1, 68),
    ScoreVector("V5", 12, 5, 3, 3_000, 180, 3, 36),
    ScoreVector("V6", 4, 5, 1, 6_000, 250, 4, 13),
    ScoreVector("V7", 0, 0, 10, nil, nil, 10, 0),
    ScoreVector("V8", 0, 10, 0, nil, nil, 10, 0),
    ScoreVector("V9", 15, 3, 2, 2_000, 80, 2, 59),
    ScoreVector("V12", 15, 3, 2, 2_000, 90, 2, 59),
    ScoreVector("V13", 12, 4, 4, 2_500, 140, 2, 44),
    ScoreVector("V14", 15, 0, 5, 500, 20, 1, 59),
    ScoreVector("V15", 11, 0, 9, 500, 20, 1, 39),
    ScoreVector("20% timeouts", 16, 0, 4, 500, 20, 1, 68),
    ScoreVector("alternating success and failure", 10, 10, 0, 500, nil, 1, 35),
    ScoreVector("one success and nine timeouts", 1, 0, 9, nil, nil, 9, 7),
])
private func frozenScoreVectors(_ vector: ScoreVector) {
    let state = StabilityScoringPolicy.score(
        serviceID: .claude, successCount: vector.success, nonTimeoutFailureCount: vector.failure,
        timeoutCount: vector.timeouts, proxyFailureCount: 0, isLocalNetworkOffline: false,
        latencySampleCount: vector.success, p95LatencyMs: vector.p95, jitterMs: vector.jitter,
        adjacentPairCount: vector.jitter == nil ? 0 : 1, maxBurstFailureStreak: vector.streak
    )
    guard case let .scored(score, grade, breakdown, lowP95Confidence) = state else {
        Issue.record("Expected a score for \(vector.name)")
        return
    }
    #expect(score == vector.expected)
    #expect(grade == QualityGrade(score: vector.expected))
    #expect(lowP95Confidence == (vector.success < 10))
    if vector.jitter == nil { #expect(breakdown.c3Jitter == 0) }
    if vector.success < 2 { #expect(breakdown.c2P95Latency == 0) }
}

@Test func scoringStatePriority() {
    func state(success: Int = 0, failures: Int, proxy: Int, offline: Bool = false) -> StabilityScoreState {
        StabilityScoringPolicy.score(
            serviceID: .claude, successCount: success, nonTimeoutFailureCount: failures,
            timeoutCount: 0, proxyFailureCount: proxy, isLocalNetworkOffline: offline,
            latencySampleCount: success, p95LatencyMs: 500, jitterMs: 0,
            adjacentPairCount: max(0, success - 1), maxBurstFailureStreak: failures
        )
    }

    #expect(state(success: 9, failures: 0, proxy: 0) == .sampling(collected: 9, required: 10))
    #expect(state(success: 4, failures: 6, proxy: 6) == .unavailable(reason: .proxyUnavailable))
    #expect(state(failures: 3, proxy: 3) == .unavailable(reason: .proxyUnavailable))
    #expect(state(failures: 3, proxy: 3, offline: true) == .unavailable(reason: .localNetworkOffline))
    #expect(state(failures: 2, proxy: 2) == .sampling(collected: 2, required: 10))
    #expect(state(success: 2, failures: 2, proxy: 2) == .sampling(collected: 4, required: 10))
}
