import Foundation
import PrismCore

public enum TrendGapReason: String, Sendable, Codable {
    case routeEpochChange, networkInterruption, samplingGap
}

public struct TrendChartGap: Sendable, Hashable {
    public let start: Date
    public let end: Date
    public let reason: TrendGapReason

    public init(start: Date, end: Date, reason: TrendGapReason) {
        self.start = start
        self.end = end
        self.reason = reason
    }
}

public struct TrendChartPoint: Sendable, Hashable {
    public let timestamp: Date
    public let latencyMs: Double?
    public let category: ProbeOutcomeCategory
    public let routeEpochID: RouteEpochID
    public let isTimeoutOrFailure: Bool
    public let isAbnormal: Bool

    public init(
        timestamp: Date,
        latencyMs: Double?,
        category: ProbeOutcomeCategory,
        routeEpochID: RouteEpochID,
        isTimeoutOrFailure: Bool,
        isAbnormal: Bool
    ) {
        self.timestamp = timestamp
        self.latencyMs = latencyMs
        self.category = category
        self.routeEpochID = routeEpochID
        self.isTimeoutOrFailure = isTimeoutOrFailure
        self.isAbnormal = isAbnormal
    }
}

public enum TrendChartEventKind: String, Sendable, Codable {
    case nodeSwitch, timeout, failure, gap
}

public struct TrendChartEvent: Sendable, Hashable, Identifiable {
    public let id: UUID
    public let timestamp: Date
    public let kind: TrendChartEventKind
    public let routeEpochID: RouteEpochID?
    public let label: String

    public init(
        id: UUID = UUID(),
        timestamp: Date,
        kind: TrendChartEventKind,
        routeEpochID: RouteEpochID?,
        label: String
    ) {
        self.id = id
        self.timestamp = timestamp
        self.kind = kind
        self.routeEpochID = routeEpochID
        self.label = label
    }
}

public struct TrendChartSegment: Sendable, Hashable {
    public let routeEpochID: RouteEpochID
    public let points: [TrendChartPoint]

    public init(routeEpochID: RouteEpochID, points: [TrendChartPoint]) {
        self.routeEpochID = routeEpochID
        self.points = points
    }

    public var isEmpty: Bool { points.isEmpty }
}

public struct TrendChartSeries: Sendable, Hashable {
    public let range: ChartTimeRange
    public let segments: [TrendChartSegment]
    public let gaps: [TrendChartGap]
    public let events: [TrendChartEvent]
    public let peakLatencyMs: Double?
    public let latestLatencyMs: Double?

    public init(
        range: ChartTimeRange,
        segments: [TrendChartSegment],
        gaps: [TrendChartGap],
        events: [TrendChartEvent],
        peakLatencyMs: Double?,
        latestLatencyMs: Double?
    ) {
        self.range = range
        self.segments = segments
        self.gaps = gaps
        self.events = events
        self.peakLatencyMs = peakLatencyMs
        self.latestLatencyMs = latestLatencyMs
    }

    public var points: [TrendChartPoint] {
        segments.flatMap(\.points).sorted { $0.timestamp < $1.timestamp }
    }

    public var nodeSwitchEvents: [TrendChartEvent] {
        events.filter { $0.kind == .nodeSwitch }
    }

    public var timeoutAndFailureEvents: [TrendChartEvent] {
        events.filter { $0.kind == .timeout || $0.kind == .failure }
    }
}

/// Builds polyline-ready segments for the four frozen chart ranges. A segment
/// never spans a data gap or a route-epoch change, so a chart cannot draw a line
/// across an outage or across a node switch. Aggregation keeps the maximum
/// latency point of each bucket, which prevents a peak from being smoothed away.
public struct TrendChartSeriesBuilder: Sendable {
    public init() {}

    public func build(
        serviceID: ServiceID,
        endpointID: String?,
        samples: [ProbeSample],
        range: ChartTimeRange,
        now: Date,
        probeInterval: Duration? = nil,
        gapTolerance: TimeInterval? = nil,
        bucketDuration: TimeInterval? = nil
    ) -> TrendChartSeries {
        let durationSeconds = PrismTime.seconds(of: range.duration)
        let lowerBound = now.addingTimeInterval(-durationSeconds)
        let filtered = samples
            .filter { sample in
                sample.serviceID == serviceID
                    && (endpointID == nil || sample.endpointID == endpointID)
                    && sample.timestamp >= lowerBound
                    && sample.timestamp <= now
            }
            .sorted { $0.timestamp < $1.timestamp }

        let interval = probeInterval ?? IcmpLinkStatus.defaultProbeInterval
        let tolerance = gapTolerance ?? max(2 * PrismTime.seconds(of: interval), 1)

        var segments: [TrendChartSegment] = []
        var gaps: [TrendChartGap] = []
        var events: [TrendChartEvent] = []
        var currentPoints: [TrendChartPoint] = []
        var currentEpoch: RouteEpochID?
        var previousSample: ProbeSample?
        var pendingInterruptionStart: Date?

        func flush() {
            guard let epoch = currentEpoch, !currentPoints.isEmpty else {
                currentPoints = []
                currentEpoch = nil
                return
            }
            segments.append(TrendChartSegment(routeEpochID: epoch, points: currentPoints))
            currentPoints = []
            currentEpoch = nil
        }

        for sample in filtered {
            if let interruptionStart = pendingInterruptionStart {
                gaps.append(TrendChartGap(
                    start: interruptionStart,
                    end: sample.timestamp,
                    reason: .networkInterruption
                ))
                pendingInterruptionStart = nil
            } else if let previous = previousSample {
                if sample.routeEpochID != previous.routeEpochID {
                    flush()
                    gaps.append(TrendChartGap(
                        start: previous.timestamp,
                        end: sample.timestamp,
                        reason: .routeEpochChange
                    ))
                    events.append(TrendChartEvent(
                        timestamp: sample.timestamp,
                        kind: .nodeSwitch,
                        routeEpochID: sample.routeEpochID,
                        label: "节点 / 路径切换"
                    ))
                } else {
                    let spacing = sample.timestamp.timeIntervalSince(previous.timestamp)
                    if spacing > tolerance {
                        flush()
                        gaps.append(TrendChartGap(
                            start: previous.timestamp,
                            end: sample.timestamp,
                            reason: .samplingGap
                        ))
                        events.append(TrendChartEvent(
                            timestamp: sample.timestamp,
                            kind: .gap,
                            routeEpochID: sample.routeEpochID,
                            label: "数据缺口"
                        ))
                    }
                }
            }

            if sample.category.isChartInterruption {
                flush()
                pendingInterruptionStart = previousSample?.timestamp ?? sample.timestamp
                events.append(TrendChartEvent(
                    timestamp: sample.timestamp,
                    kind: .gap,
                    routeEpochID: sample.routeEpochID,
                    label: "\(sample.category.displayNameZH)，保留数据缺口"
                ))
                previousSample = sample
                continue
            }

            if currentEpoch == nil || currentEpoch != sample.routeEpochID {
                flush()
                currentEpoch = sample.routeEpochID
            }

            let latency = sample.category.countsAsSuccess
                ? sample.timing.totalDurationMs.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
                : nil
            let point = TrendChartPoint(
                timestamp: sample.timestamp,
                latencyMs: latency,
                category: sample.category,
                routeEpochID: sample.routeEpochID,
                isTimeoutOrFailure: sample.category.countsAsNonTimeoutFailure
                    || sample.category.countsAsTimeout,
                isAbnormal: sample.category.isMenuBarAbnormal
            )
            currentPoints.append(point)

            switch sample.category {
            case .timeout:
                events.append(TrendChartEvent(
                    timestamp: sample.timestamp,
                    kind: .timeout,
                    routeEpochID: sample.routeEpochID,
                    label: "超时"
                ))
            default:
                if sample.category.isMenuBarAbnormal
                    || sample.category.countsAsNonTimeoutFailure {
                    events.append(TrendChartEvent(
                        timestamp: sample.timestamp,
                        kind: .failure,
                        routeEpochID: sample.routeEpochID,
                        label: sample.category.displayNameZH
                    ))
                }
            }
            previousSample = sample
        }

        if let interruptionStart = pendingInterruptionStart {
            gaps.append(TrendChartGap(
                start: interruptionStart,
                end: now,
                reason: .networkInterruption
            ))
        }
        flush()

        let bucket = bucketDuration ?? Self.defaultBucketDuration(for: range)
        if bucket > 0 {
            segments = segments.map { segment in
                TrendChartSegment(
                    routeEpochID: segment.routeEpochID,
                    points: Self.aggregatePeakPreserving(segment.points, bucketDuration: bucket)
                )
            }
            .filter { !$0.points.isEmpty }
        }

        let allPoints = segments.flatMap(\.points)
        return TrendChartSeries(
            range: range,
            segments: segments,
            gaps: gaps,
            events: events.sorted { $0.timestamp < $1.timestamp },
            peakLatencyMs: allPoints.compactMap(\.latencyMs).max(),
            latestLatencyMs: allPoints.last(where: { $0.latencyMs != nil })?.latencyMs
        )
    }

    private static func defaultBucketDuration(for range: ChartTimeRange) -> TimeInterval {
        switch range {
        case .fiveMinutes, .fifteenMinutes: 0
        case .oneHour: 60
        case .twentyFourHours: 300
        }
    }

    private static func aggregatePeakPreserving(
        _ points: [TrendChartPoint],
        bucketDuration: TimeInterval
    ) -> [TrendChartPoint] {
        guard !points.isEmpty else { return [] }
        let grouped = Dictionary(grouping: points) { point in
            Int((point.timestamp.timeIntervalSince1970 / bucketDuration).rounded(.down))
        }
        var result: [TrendChartPoint] = []
        for key in grouped.keys.sorted() {
            guard let bucket = grouped[key] else { continue }
            // Keep the highest latency point in each bucket so spikes survive.
            if let peak = bucket
                .filter({ $0.latencyMs != nil })
                .max(by: { ($0.latencyMs ?? 0) < ($1.latencyMs ?? 0) }) {
                result.append(peak)
            }
            // Failure/timeout markers are never dropped.
            result.append(contentsOf: bucket.filter { $0.latencyMs == nil })
        }
        return result.sorted { $0.timestamp < $1.timestamp }
    }
}
