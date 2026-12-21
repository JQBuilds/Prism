import Foundation

public enum QualityGrade: String, Sendable, Codable {
    case excellent, good, fair, poor, critical

    public init(score: Int) {
        switch score {
        case 90...: self = .excellent
        case 75...: self = .good
        case 60...: self = .fair
        case 40...: self = .poor
        default: self = .critical
        }
    }
}

public enum ScoreUnavailableReason: String, Sendable, Codable {
    case localNetworkOffline, proxyUnavailable
}

public enum StabilityScoreState: Sendable, Hashable, Codable {
    case scored(score: Int, grade: QualityGrade, breakdown: ScoreBreakdown, lowP95Confidence: Bool)
    case sampling(collected: Int, required: Int)
    case unavailable(reason: ScoreUnavailableReason)
}

public struct ScoreBreakdown: Sendable, Hashable, Codable {
    public let c1NonTimeoutSuccess: Double
    public let c2P95Latency: Double
    public let c3Jitter: Double
    public let c4BurstStreak: Double
    public let c5Timeout: Double
    public let rawWeightedScore: Double
    public let reliabilityCapApplied: Bool
    public let unavailabilityRate: Double

    public init(
        c1NonTimeoutSuccess: Double,
        c2P95Latency: Double,
        c3Jitter: Double,
        c4BurstStreak: Double,
        c5Timeout: Double,
        rawWeightedScore: Double,
        reliabilityCapApplied: Bool,
        unavailabilityRate: Double
    ) {
        self.c1NonTimeoutSuccess = c1NonTimeoutSuccess
        self.c2P95Latency = c2P95Latency
        self.c3Jitter = c3Jitter
        self.c4BurstStreak = c4BurstStreak
        self.c5Timeout = c5Timeout
        self.rawWeightedScore = rawWeightedScore
        self.reliabilityCapApplied = reliabilityCapApplied
        self.unavailabilityRate = unavailabilityRate
    }
}


/// Each window belongs to one service, one endpoint and one route epoch.
public struct ServiceWindowStats: Sendable, Hashable, Codable {
    public static let staleAfterSeconds: TimeInterval = 300

    public static func isSampleStale(timestamp: Date, now: Date) -> Bool {
        now.timeIntervalSince(timestamp) > staleAfterSeconds
    }

    public let serviceID: ServiceID
    public let endpointID: String
    public let routeEpochID: RouteEpochID
    public let pathID: String
    public let windowDescription: String
    public let validSampleCount: Int
    public let successSampleCount: Int
    public let nonTimeoutFailureCount: Int
    public let timeoutCount: Int
    public let latestLatencyMs: Double?
    public let meanLatencyMs: Double?
    public let p50LatencyMs: Double?
    public let p95LatencyMs: Double?
    public let minLatencyMs: Double?
    public let maxLatencyMs: Double?
    public let jitterMs: Double?
    public let adjacentPairCount: Int
    public let consecutiveFailureCount: Int
    public let maxBurstFailureStreak: Int
    public let lastSuccessAt: Date?
    public let latestCategory: ProbeOutcomeCategory?
    public let latestFailureReason: String?
    public let scoreState: StabilityScoreState
    public let isRateLimited: Bool
    public let isStale: Bool

    public init(
        serviceID: ServiceID,
        endpointID: String,
        routeEpochID: RouteEpochID,
        pathID: String,
        windowDescription: String,
        validSampleCount: Int,
        successSampleCount: Int,
        nonTimeoutFailureCount: Int,
        timeoutCount: Int,
        latestLatencyMs: Double? = nil,
        meanLatencyMs: Double? = nil,
        p50LatencyMs: Double? = nil,
        p95LatencyMs: Double? = nil,
        minLatencyMs: Double? = nil,
        maxLatencyMs: Double? = nil,
        jitterMs: Double? = nil,
        adjacentPairCount: Int = 0,
        consecutiveFailureCount: Int = 0,
        maxBurstFailureStreak: Int = 0,
        lastSuccessAt: Date? = nil,
        latestCategory: ProbeOutcomeCategory? = nil,
        latestFailureReason: String? = nil,
        scoreState: StabilityScoreState,
        isRateLimited: Bool = false,
        isStale: Bool = false
    ) {
        self.serviceID = serviceID
        self.endpointID = endpointID
        self.routeEpochID = routeEpochID
        self.pathID = pathID
        self.windowDescription = windowDescription
        self.validSampleCount = validSampleCount
        self.successSampleCount = successSampleCount
        self.nonTimeoutFailureCount = nonTimeoutFailureCount
        self.timeoutCount = timeoutCount
        self.latestLatencyMs = latestLatencyMs
        self.meanLatencyMs = meanLatencyMs
        self.p50LatencyMs = p50LatencyMs
        self.p95LatencyMs = p95LatencyMs
        self.minLatencyMs = minLatencyMs
        self.maxLatencyMs = maxLatencyMs
        self.jitterMs = jitterMs
        self.adjacentPairCount = adjacentPairCount
        self.consecutiveFailureCount = consecutiveFailureCount
        self.maxBurstFailureStreak = maxBurstFailureStreak
        self.lastSuccessAt = lastSuccessAt
        self.latestCategory = latestCategory
        self.latestFailureReason = latestFailureReason
        self.scoreState = scoreState
        self.isRateLimited = isRateLimited
        self.isStale = isStale
    }

    public var requestSuccessRate: Double? { rate(successSampleCount) }
    public var requestFailureRate: Double? { rate(nonTimeoutFailureCount + timeoutCount) }
    public var nonTimeoutErrorRate: Double? { rate(nonTimeoutFailureCount) }
    public var timeoutRate: Double? { rate(timeoutCount) }
    public var availabilityRate: Double? { requestSuccessRate }

    public var hasAlert: Bool {
        isStale || isRateLimited || latestCategory?.triggersMenuBarAlert == true
    }

    private func rate(_ count: Int) -> Double? {
        guard validSampleCount > 0 else { return nil }
        return Double(count) / Double(validSampleCount)
    }
}


public enum DiagnosticSeverity: String, Sendable, Codable {
    case info, warning, critical
}

public struct DiagnosticFinding: Sendable, Hashable, Codable, Identifiable {
    public let id: UUID
    public let code: String
    public let severity: DiagnosticSeverity
    public let title: String
    public let detail: String
    public let affectedServices: [ServiceID]
    public let evidenceSummary: String

    public init(
        id: UUID = UUID(),
        code: String,
        severity: DiagnosticSeverity,
        title: String,
        detail: String,
        affectedServices: [ServiceID],
        evidenceSummary: String
    ) {
        self.id = id
        self.code = code
        self.severity = severity
        self.title = title
        self.detail = detail
        self.affectedServices = affectedServices
        self.evidenceSummary = evidenceSummary
    }
}

