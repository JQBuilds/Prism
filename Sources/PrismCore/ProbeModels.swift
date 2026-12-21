import Foundation

public enum ProbeConnectionMode: String, Sendable, Codable {
    case keepAlivePool, freshConnection

    /// Periodic probes use one fresh connection by default.
    public static let periodicDefault: Self = .freshConnection
}

/// Classify only after verifying response provenance and the endpoint contract.
/// Use nonStandardReachable for an expected API denial such as Gemini's 403.
/// Unexpected 2xx/401/404/405 responses become endpointDrift.
public enum ProbeOutcomeCategory: String, Sendable, Codable, CaseIterable {
    case success2xx, redirect3xx, authRequired401, policyBlocked403
    case notFound404, methodNotAllowed405, rateLimited429, serverError5xx
    case dnsFailed, tlsFailed, tcpFailed, proxyConnectionFailed, timeout
    case localOffline, systemSleeping, userCancelled, routeSwitchCancelled
    case edgeChallenge, intercepted, endpointDrift, redirectAnomaly, nonStandardReachable

    private enum Disposition {
        case success, failure, timeout, excluded
    }

    private var disposition: Disposition {
        switch self {
        case .success2xx, .redirect3xx, .authRequired401, .notFound404,
             .methodNotAllowed405, .nonStandardReachable:
            .success
        case .serverError5xx, .dnsFailed, .tlsFailed, .tcpFailed, .proxyConnectionFailed:
            .failure
        case .timeout:
            .timeout
        case .policyBlocked403, .rateLimited429, .localOffline, .systemSleeping,
             .userCancelled, .routeSwitchCancelled, .edgeChallenge, .intercepted,
             .endpointDrift, .redirectAnomaly:
            .excluded
        }
    }

    public var isReachableAtApplicationLayer: Bool {
        switch self {
        case .success2xx, .redirect3xx, .authRequired401, .policyBlocked403, .notFound404,
             .methodNotAllowed405, .rateLimited429, .serverError5xx, .edgeChallenge,
             .endpointDrift, .redirectAnomaly, .nonStandardReachable:
            true
        case .dnsFailed, .tlsFailed, .tcpFailed, .proxyConnectionFailed, .timeout,
             .localOffline, .systemSleeping, .userCancelled, .routeSwitchCancelled, .intercepted:
            false
        }
    }

    public var countsAsValidCompletedSample: Bool { disposition != .excluded }
    public var countsAsSuccess: Bool { disposition == .success }
    public var countsAsNonTimeoutFailure: Bool { disposition == .failure }
    public var countsAsTimeout: Bool { disposition == .timeout }
    public var isExcludedFromFailureStats: Bool { disposition == .excluded }

    public var triggersMenuBarAlert: Bool {
        switch self {
        case .rateLimited429, .intercepted, .policyBlocked403, .edgeChallenge,
             .endpointDrift, .redirectAnomaly:
            true
        default:
            countsAsNonTimeoutFailure || countsAsTimeout
        }
    }
}

public enum TimingOriginNote: String, Sendable, Codable {
    case directMeasured, localProxyHopOnly, handledByProxy, connectionReused, unavailable
}

/// Unavailable measurements use nil. Origins describe what each hop measured.
public struct ProbeTimingBreakdown: Sendable, Hashable, Codable {
    public let totalDurationMs: Double?
    public let dnsMs: Double?
    public let dnsOrigin: TimingOriginNote
    public let tcpMs: Double?
    public let tcpOrigin: TimingOriginNote
    public let tlsMs: Double?
    public let tlsOrigin: TimingOriginNote
    public let ttfbMs: Double?
    public let isConnectionReused: Bool

    public init(
        totalDurationMs: Double? = nil,
        dnsMs: Double? = nil,
        dnsOrigin: TimingOriginNote = .unavailable,
        tcpMs: Double? = nil,
        tcpOrigin: TimingOriginNote = .unavailable,
        tlsMs: Double? = nil,
        tlsOrigin: TimingOriginNote = .unavailable,
        ttfbMs: Double? = nil,
        isConnectionReused: Bool = false
    ) {
        self.totalDurationMs = totalDurationMs
        self.dnsMs = dnsMs
        self.dnsOrigin = dnsOrigin
        self.tcpMs = tcpMs
        self.tcpOrigin = tcpOrigin
        self.tlsMs = tlsMs
        self.tlsOrigin = tlsOrigin
        self.ttfbMs = ttfbMs
        self.isConnectionReused = isConnectionReused
    }
}


public struct ProbeSample: Sendable, Hashable, Codable, Identifiable {
    public let id: UUID
    public let timestamp: Date
    public let serviceID: ServiceID
    public let endpointID: String
    public let endpointRole: EndpointRole
    public let routeEpochID: RouteEpochID
    public let pathID: String
    public let displayNodeName: String?
    public let evidenceLevel: RouteEvidenceLevel
    public let httpStatusCode: Int?
    public let category: ProbeOutcomeCategory
    public let timing: ProbeTimingBreakdown
    public let connectionMode: ProbeConnectionMode
    public let retryAfterSeconds: TimeInterval?
    public let failureReasonSummary: String?

    public init(
        id: UUID = UUID(),
        timestamp: Date,
        serviceID: ServiceID,
        endpointID: String,
        endpointRole: EndpointRole,
        routeEpochID: RouteEpochID,
        pathID: String,
        displayNodeName: String? = nil,
        evidenceLevel: RouteEvidenceLevel,
        httpStatusCode: Int? = nil,
        category: ProbeOutcomeCategory,
        timing: ProbeTimingBreakdown,
        connectionMode: ProbeConnectionMode,
        retryAfterSeconds: TimeInterval? = nil,
        failureReasonSummary: String? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.serviceID = serviceID
        self.endpointID = endpointID
        self.endpointRole = endpointRole
        self.routeEpochID = routeEpochID
        self.pathID = pathID
        self.displayNodeName = displayNodeName
        self.evidenceLevel = evidenceLevel
        self.httpStatusCode = httpStatusCode
        self.category = category
        self.timing = timing
        self.connectionMode = connectionMode
        self.retryAfterSeconds = retryAfterSeconds
        self.failureReasonSummary = failureReasonSummary
    }
}

