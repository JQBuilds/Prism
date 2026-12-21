import Foundation
import PrismCore

/// Pure, side-effect-free aggregation for one `(service, endpoint, routeEpoch)`
/// window. Selection is strict: excluded outcomes never enter the rates, but the
/// latest raw outcome is kept for alerting so a blocking challenge or a 429 is
/// never hidden behind a stale green number.
public struct PrismMetricsCalculator: MetricsCalculatorProtocol, Sendable {
    /// The statistics window is the most recent 50 valid completions or 15
    /// minutes, whichever ends first.
    public static let maximumWindowSamples = 50
    public static let windowDurationSeconds: TimeInterval = 15 * 60

    public init() {}

    /// Hyndman–Fan type 7 linear interpolation. The pure function accepts any
    /// non-empty sample set (`M >= 1`); display thresholds are applied by the
    /// callers (P95 display requires ten successful latency samples).
    public static func percentile(_ values: [Double], p: Double) -> Double? {
        guard p.isFinite, p >= 0, p <= 1 else { return nil }
        let sorted = values.filter(\.isFinite).sorted()
        guard let first = sorted.first else { return nil }
        guard sorted.count > 1 else { return first }

        let h = Double(sorted.count - 1) * p
        let k = Int(h.rounded(.down))
        if k >= sorted.count - 1 { return sorted[sorted.count - 1] }
        let fraction = h - Double(k)
        return sorted[k] + fraction * (sorted[k + 1] - sorted[k])
    }

    /// The composite median used by the menu bar. Fewer than two usable values
    /// cannot produce a meaningful median.
    public static func median(_ values: [Double]) -> Double? {
        guard values.count >= 2 else { return nil }
        return percentile(values, p: 0.5)
    }

    public func statistics(
        for serviceID: ServiceID,
        endpointID: String,
        routeEpochID: RouteEpochID,
        pathID: String,
        samples: [ProbeSample],
        now: Date,
        probeInterval: Duration,
        isLocalNetworkOffline: Bool
    ) async -> ServiceWindowStats {
        let matching = samples
            .filter {
                $0.serviceID == serviceID
                    && $0.endpointID == endpointID
                    && $0.routeEpochID == routeEpochID
            }
            .sorted { $0.timestamp < $1.timestamp }

        let latestSample = matching.last
        let windowStart = now.addingTimeInterval(-Self.windowDurationSeconds)
        let validInWindow = matching.filter {
            $0.category.countsAsValidCompletedSample && $0.timestamp >= windowStart
        }
        let windowSamples = Array(validInWindow.suffix(Self.maximumWindowSamples))
        let effectiveStart = windowSamples.first?.timestamp ?? windowStart

        let successSamples = windowSamples.filter { $0.category.countsAsSuccess }
        let latencySamples = successSamples.compactMap { sample -> (Date, Double)? in
            guard let latency = sample.timing.totalDurationMs,
                  latency.isFinite, latency >= 0 else { return nil }
            return (sample.timestamp, latency)
        }
        let latencyValues = latencySamples.map(\.1)
        let failureCount = windowSamples.filter { $0.category.countsAsNonTimeoutFailure }.count
        let timeoutCount = windowSamples.filter { $0.category.countsAsTimeout }.count
        let proxyFailureCount = windowSamples.filter { $0.category == .proxyConnectionFailed }.count

        // Jitter is the mean absolute difference of truly adjacent successful
        // pairs. Any failure, timeout, rate-limit, cancellation or route change
        // breaks the chain; a pair that is further apart than two probe intervals
        // is not adjacent. Standard deviation is deliberately never used.
        let pairingSamples = matching.filter {
            $0.timestamp >= effectiveStart && $0.timestamp <= now
        }
        var jitterSum = 0.0
        var adjacentPairCount = 0
        var previousSuccess: (timestamp: Date, latency: Double)?
        let maximumPairGap = 2 * PrismTime.seconds(of: probeInterval)
        for sample in pairingSamples {
            guard sample.category.countsAsSuccess,
                  let latency = sample.timing.totalDurationMs,
                  latency.isFinite, latency >= 0 else {
                previousSuccess = nil
                continue
            }
            if let previous = previousSuccess {
                let gap = sample.timestamp.timeIntervalSince(previous.timestamp)
                if gap >= 0, gap <= maximumPairGap {
                    jitterSum += abs(latency - previous.latency)
                    adjacentPairCount += 1
                }
            }
            previousSuccess = (sample.timestamp, latency)
        }

        var currentFailureStreak = 0
        var maximumFailureStreak = 0
        for sample in windowSamples {
            if sample.category.countsAsNonTimeoutFailure || sample.category.countsAsTimeout {
                currentFailureStreak += 1
                maximumFailureStreak = max(maximumFailureStreak, currentFailureStreak)
            } else {
                currentFailureStreak = 0
            }
        }
        // `consecutiveFailureCount` is the streak that is still open at the end
        // of the window, i.e. the trailing run of F ∪ T.
        var trailingFailureStreak = 0
        for sample in windowSamples.reversed() {
            guard sample.category.countsAsNonTimeoutFailure || sample.category.countsAsTimeout else { break }
            trailingFailureStreak += 1
        }

        let p95ForScoring = latencyValues.count >= StabilityScoringPolicy.minimumSamplesForScoringP95
            ? Self.percentile(latencyValues, p: 0.95)
            : nil
        let p95ForDisplay = latencyValues.count >= StabilityScoringPolicy.minimumSamplesForDisplayedP95
            ? Self.percentile(latencyValues, p: 0.95)
            : nil
        let jitterMs = adjacentPairCount > 0 ? jitterSum / Double(adjacentPairCount) : nil
        // Look at the whole scoped series, not only the 15-minute window: a
        // successful completion that has aged past both the window and the
        // 300 s staleness threshold is genuinely stale. A scope that has never
        // produced a completed sample is merely sampling and is not stale.
        let lastValidCompletedAt = matching.last {
            $0.category.countsAsValidCompletedSample
        }?.timestamp
        let isStale = lastValidCompletedAt.map {
            ServiceWindowStats.isSampleStale(timestamp: $0, now: now)
        } ?? false

        let scoreState = StabilityScoringPolicy.score(
            serviceID: serviceID,
            successCount: successSamples.count,
            nonTimeoutFailureCount: failureCount,
            timeoutCount: timeoutCount,
            proxyFailureCount: proxyFailureCount,
            isLocalNetworkOffline: isLocalNetworkOffline,
            latencySampleCount: latencyValues.count,
            p95LatencyMs: p95ForScoring,
            jitterMs: jitterMs,
            adjacentPairCount: adjacentPairCount,
            maxBurstFailureStreak: maximumFailureStreak
        )

        let latestCategory = latestSample?.category
        let latestFailureReason = latestCategory?.countsAsSuccess == true
            ? nil
            : latestSample?.failureReasonSummary

        return ServiceWindowStats(
            serviceID: serviceID,
            endpointID: endpointID,
            routeEpochID: routeEpochID,
            pathID: pathID,
            windowDescription: "最近 \(Self.maximumWindowSamples) 个有效完成样本 / 15 分钟",
            validSampleCount: windowSamples.count,
            successSampleCount: successSamples.count,
            nonTimeoutFailureCount: failureCount,
            timeoutCount: timeoutCount,
            latestLatencyMs: latencyValues.last,
            meanLatencyMs: latencyValues.isEmpty
                ? nil
                : latencyValues.reduce(0, +) / Double(latencyValues.count),
            p50LatencyMs: Self.percentile(latencyValues, p: 0.5),
            p95LatencyMs: p95ForDisplay,
            minLatencyMs: latencyValues.min(),
            maxLatencyMs: latencyValues.max(),
            jitterMs: jitterMs,
            adjacentPairCount: adjacentPairCount,
            consecutiveFailureCount: trailingFailureStreak,
            maxBurstFailureStreak: maximumFailureStreak,
            lastSuccessAt: successSamples.last?.timestamp,
            latestCategory: latestCategory,
            latestFailureReason: latestFailureReason,
            scoreState: scoreState,
            isRateLimited: latestCategory == .rateLimited429,
            isStale: isStale
        )
    }
}

enum PrismTime {
    static func seconds(of duration: Duration) -> TimeInterval {
        let components = duration.components
        return Double(components.seconds) + Double(components.attoseconds) / 1e18
    }
}
