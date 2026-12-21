import Foundation

/// Scores the aggregate inputs for one endpoint/epoch window. PrismMetrics
/// selects the samples, calculates percentiles and jitter, and owns diagnostics.
public enum StabilityScoringPolicy: Sendable {
    public static let minimumCompletedSamples = 10
    public static let minimumSamplesForScoringP95 = 2
    public static let minimumSamplesForDisplayedP95 = 10
    public static let minimumProxyFailureSamples = 3
    public static let minimumAdjacentPairs = 1

    public static func score(
        serviceID: ServiceID,
        successCount: Int,
        nonTimeoutFailureCount: Int,
        timeoutCount: Int,
        proxyFailureCount: Int,
        isLocalNetworkOffline: Bool,
        latencySampleCount: Int,
        p95LatencyMs: Double?,
        jitterMs: Double?,
        adjacentPairCount: Int,
        maxBurstFailureStreak: Int
    ) -> StabilityScoreState {
        if isLocalNetworkOffline {
            return .unavailable(reason: .localNetworkOffline)
        }
        let completedCount = successCount + nonTimeoutFailureCount + timeoutCount
        if completedCount >= minimumProxyFailureSamples && proxyFailureCount > completedCount / 2 {
            return .unavailable(reason: .proxyUnavailable)
        }
        if completedCount < minimumCompletedSamples {
            return .sampling(collected: completedCount, required: minimumCompletedSamples)
        }

        let sampleCount = Double(completedCount)
        let unavailabilityRate = Double(nonTimeoutFailureCount + timeoutCount) / sampleCount
        let lowP95Confidence = latencySampleCount < minimumSamplesForDisplayedP95
        if successCount == 0 {
            return .scored(
                score: 0, grade: .critical,
                breakdown: .init(
                    c1NonTimeoutSuccess: 0, c2P95Latency: 0, c3Jitter: 0,
                    c4BurstStreak: 0, c5Timeout: 0, rawWeightedScore: 0,
                    reliabilityCapApplied: false, unavailabilityRate: unavailabilityRate
                ),
                lowP95Confidence: lowP95Confidence
            )
        }

        let c1 = clamp(100 - 300 * Double(nonTimeoutFailureCount) / sampleCount)
        let c2 = latencySampleCount >= minimumSamplesForScoringP95
            ? p95LatencyMs.map { latencyScore(ratio: $0 / serviceID.baselineMs) } ?? 0 : 0
        let c3 = adjacentPairCount >= minimumAdjacentPairs
            ? jitterMs.map { clamp(100 - 50 * $0 / serviceID.jitterBaselineMs) } ?? 0 : 0
        let c4 = clamp(100 - 20 * Double(max(0, maxBurstFailureStreak - 1)))
        let c5 = clamp(100 - 300 * Double(timeoutCount) / sampleCount)
        let raw = 0.35 * c1 + 0.25 * c2 + 0.20 * c3 + 0.10 * c4 + 0.10 * c5
        let cap = reliabilityCap(unavailabilityRate)
        let score = Int(min(raw, cap).rounded(.toNearestOrAwayFromZero))
        return .scored(
            score: score, grade: QualityGrade(score: score),
            breakdown: .init(
                c1NonTimeoutSuccess: c1, c2P95Latency: c2, c3Jitter: c3,
                c4BurstStreak: c4, c5Timeout: c5, rawWeightedScore: raw,
                reliabilityCapApplied: raw > cap, unavailabilityRate: unavailabilityRate
            ),
            lowP95Confidence: lowP95Confidence
        )
    }

    private static func clamp(_ score: Double) -> Double {
        min(100, max(0, score))
    }

    private static func latencyScore(ratio: Double) -> Double {
        switch ratio {
        case ...1: 100
        case ...5: 100 - 22.5 * (ratio - 1)
        default: max(0, 10 - 2 * (ratio - 5))
        }
    }

    private static func reliabilityCap(_ rate: Double) -> Double {
        switch rate {
        case ...0.10: 100 - 150 * rate
        case ...0.25: 85 - (26 / 0.15) * (rate - 0.10)
        case ...0.45: 59 - 100 * (rate - 0.25)
        default: 39 * (1 - (rate - 0.45) / 0.55)
        }
    }
}
