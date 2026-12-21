import Foundation

public enum StatusProviderID: String, Sendable, Hashable, Codable, CaseIterable {
    case openai, anthropic, googleGemini, googleAntigravity

    public static let independentlyReported: [Self] = [.openai, .anthropic, .googleGemini]

    public var displayName: String {
        switch self {
        case .openai: "OpenAI"
        case .anthropic: "Claude"
        case .googleGemini: "Gemini"
        case .googleAntigravity: "Google Antigravity"
        }
    }

    /// Antigravity's link is its product site. Enterprise status requires an explicit product target.
    public var officialURL: URL {
        let address = switch self {
        case .openai: "https://status.openai.com/"
        case .anthropic: "https://status.claude.com/"
        case .googleGemini: "https://www.google.com/appsstatus/dashboard/"
        case .googleAntigravity: "https://antigravity.google/"
        }
        return URL(string: address)!
    }

    public var relatedServiceID: ServiceID {
        switch self {
        case .openai: .chatgpt
        case .anthropic: .claude
        case .googleGemini: .gemini
        case .googleAntigravity: .antigravity
        }
    }
}

public enum StatusTargetRef: Sendable, Hashable, Codable, Identifiable {
    case provider(StatusProviderID)
    case product(providerID: StatusProviderID, productID: String)
    case component(
        providerID: StatusProviderID,
        productID: String?,
        componentID: String,
        displayNameSnapshot: String? = nil
    )

    public static let antigravityEnterprise = Self.product(
        providerID: .googleAntigravity, productID: "hZpxrZf6wIdajCN6y30V"
    )

    public var providerID: StatusProviderID {
        switch self {
        case let .provider(providerID), let .product(providerID, _), let .component(providerID, _, _, _):
            providerID
        }
    }

    /// Component IDs are scoped to the provider. Group moves and renames preserve identity.
    public var id: String {
        switch self {
        case let .provider(providerID): providerID.rawValue
        case let .product(providerID, productID): "\(providerID.rawValue):product:\(productID)"
        case let .component(providerID, _, componentID, _): "\(providerID.rawValue):component:\(componentID)"
        }
    }
}

public enum OfficialStatusIndicator: String, Sendable, Hashable, Codable {
    case solidGreen, greenRing, solidBlue, solidYellow, solidOrange, solidRed, grayRing
}

public enum OfficialHealthState: String, Sendable, Hashable, Codable, CaseIterable, Comparable {
    case operational, noActiveIncident, underMaintenance, degradedPerformance, partialOutage
    case majorOutage, unknown, unavailable, unsupportedSource

    /// Comparison is for ordering. Aggregation must account for coverage and exclude unsupported sources.
    public var severityRank: Int {
        switch self {
        case .operational: 0
        case .noActiveIncident: 1
        case .unsupportedSource: 2
        case .unknown: 3
        case .unavailable: 4
        case .underMaintenance: 5
        case .degradedPerformance: 6
        case .partialOutage: 7
        case .majorOutage: 8
        }
    }

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.severityRank < rhs.severityRank }

    public var indicator: OfficialStatusIndicator {
        switch self {
        case .operational: .solidGreen
        case .noActiveIncident: .greenRing
        case .underMaintenance: .solidBlue
        case .degradedPerformance: .solidYellow
        case .partialOutage: .solidOrange
        case .majorOutage: .solidRed
        case .unknown, .unavailable, .unsupportedSource: .grayRing
        }
    }
}

public enum StatusFreshness: String, Sendable, Hashable, Codable {
    case fresh, stale, cachedOffline, neverFetched
}

public enum StatusSourceKind: String, Sendable, Hashable, Codable {
    case officialStatuspageJSON, officialGoogleDashboardJSON, officialRSSFallback, unsupported
}

public enum StatusSourceConfidence: String, Sendable, Hashable, Codable {
    case componentLevelVerified, incidentFeedOnly, mixedWithEnterpriseOrDependencies, unsupported
}

public enum IncidentLifecycleStage: String, Sendable, Hashable, Codable {
    case investigating, identified, monitoring, resolved, scheduled, inProgress, completed, unknown

    public var isTerminal: Bool { self == .resolved || self == .completed }
}

public enum IncidentSeverity: String, Sendable, Hashable, Codable {
    case none, maintenance, minor, major, critical, unknown
}

public enum StatusHistoryRange: Int, Sendable, Hashable, Codable, CaseIterable {
    case sevenDays = 7, thirtyDays = 30, ninetyDays = 90
}

public enum DayCoverageState: String, Sendable, Hashable, Codable {
    case covered, partial, uncovered
}

public enum AvailabilityMethod: String, Sendable, Hashable, Codable {
    case officialReported, incidentEstimated, localObserved
}

public enum AvailabilityUnavailableReason: String, Sendable, Hashable, Codable {
    case noData, insufficientCoverage, sourceIncomplete, unsupported
}

public enum AvailabilityMetric: Sendable, Hashable, Codable {
    /// Percentage uses 0...100 and coverage ratio uses 0...1.
    /// Only full outage is deducted in the incident-estimated and local-observed methods.
    case available(
        percentage: Double,
        method: AvailabilityMethod,
        coverageRatio: Double?,
        affectedDurationSeconds: TimeInterval,
        degradedDurationSeconds: TimeInterval,
        maintenanceDurationSeconds: TimeInterval,
        windowDays: Int,
        partialOutageDurationSeconds: TimeInterval = 0
    )
    case unavailable(reason: AvailabilityUnavailableReason, coverageRatio: Double?)
}

public enum ObservationBoundaryReason: String, Sendable, Hashable, Codable {
    case pause, sleep, offline, sourceError, appExit, resume
}

public enum OfficialStatusContract {
    public static let freshnessThreshold: Duration = .seconds(15 * 60)
    public static let retainedHistoryDays = StatusHistoryRange.ninetyDays.rawValue
    public static let persistedSummaryCharacterLimit = 200
}

/// A missing declared window represents an incomplete feed. An old record establishes no coverage by itself.
public struct OfficialIncidentHistory: Sendable, Hashable {
    public var incidents: [ServiceIncident]
    public var completeWindow: DateInterval?

    public init(incidents: [ServiceIncident], completeWindow: DateInterval? = nil) {
        self.incidents = incidents
        self.completeWindow = completeWindow
    }
}

/// One target and availability method in a fixed calendar time zone.
public struct StatusHistoryResult: Sendable, Hashable, Codable {
    public var target: StatusTargetRef
    public var range: StatusHistoryRange
    public var method: AvailabilityMethod
    public var timeZoneIdentifier: String
    public var buckets: [ServiceHistoryBucket]
    public var availability: AvailabilityMetric

    public init(
        target: StatusTargetRef,
        range: StatusHistoryRange,
        method: AvailabilityMethod,
        timeZoneIdentifier: String,
        buckets: [ServiceHistoryBucket],
        availability: AvailabilityMetric
    ) {
        self.target = target
        self.range = range
        self.method = method
        self.timeZoneIdentifier = timeZoneIdentifier
        self.buckets = buckets
        self.availability = availability
    }
}

public enum OfficialStatusCrossDiagnosis: String, Sendable, Hashable, Codable {
    case healthy, localPathIssue, officialIssueLocallyReachable, corroboratedOfficialIssue
    case officialIssue, officialUnknown, localIssueWithOfficialUnknown, insufficientEvidence
}

/// The status item inherits the native menu bar appearance. An app appearance
/// preference applies to the panel/settings windows. Local warnings style the
/// latency text, while the template logo and official light retain their meaning.
public enum MenuBarStatusPresentation {
    public static func lightOutlineWidth(backingScaleFactor: Double, emphasize: Bool) -> Double {
        let oneDevicePixel = 1 / max(1, backingScaleFactor)
        return emphasize ? max(0.75, oneDevicePixel) : oneDevicePixel
    }
}


public struct IncidentUpdateEntry: Sendable, Hashable, Codable, Identifiable {
    public var id: String
    public var stage: IncidentLifecycleStage
    public var body: String
    public var createdAt: Date
    public var updatedAt: Date?

    public init(
        id: String,
        stage: IncidentLifecycleStage,
        body: String,
        createdAt: Date,
        updatedAt: Date? = nil
    ) {
        self.id = id
        self.stage = stage
        self.body = body
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public struct ServiceIncident: Sendable, Hashable, Codable, Identifiable {
    public var id: String
    public var providerID: StatusProviderID
    public var title: String
    public var summary: String
    public var severity: IncidentSeverity
    public var lifecycleStage: IncidentLifecycleStage
    public var healthImpact: OfficialHealthState
    public var affectedComponentIDs: [String]
    public var affectedComponentNames: [String]
    public var hasAmbiguousGlobalScope: Bool
    public var startedAt: Date
    public var updatedAt: Date?
    public var resolvedAt: Date?
    public var officialURL: URL?
    public var updates: [IncidentUpdateEntry]
    public var sourceKind: StatusSourceKind
    /// A blue official notice with no inferred maintenance or outage.
    public var isInformational: Bool

    /// Local display identity for collections containing multiple providers.
    public var scopedID: String { "\(providerID.rawValue):\(id)" }

    public init(
        id: String,
        providerID: StatusProviderID,
        title: String,
        summary: String = "",
        severity: IncidentSeverity,
        lifecycleStage: IncidentLifecycleStage,
        healthImpact: OfficialHealthState,
        affectedComponentIDs: [String] = [],
        affectedComponentNames: [String] = [],
        hasAmbiguousGlobalScope: Bool = false,
        startedAt: Date,
        updatedAt: Date? = nil,
        resolvedAt: Date? = nil,
        officialURL: URL? = nil,
        updates: [IncidentUpdateEntry] = [],
        sourceKind: StatusSourceKind,
        isInformational: Bool = false
    ) {
        self.id = id
        self.providerID = providerID
        self.title = title
        self.summary = summary
        self.severity = severity
        self.lifecycleStage = lifecycleStage
        self.healthImpact = healthImpact
        self.affectedComponentIDs = affectedComponentIDs
        self.affectedComponentNames = affectedComponentNames
        self.hasAmbiguousGlobalScope = hasAmbiguousGlobalScope
        self.startedAt = startedAt
        self.updatedAt = updatedAt
        self.resolvedAt = resolvedAt
        self.officialURL = officialURL
        self.updates = updates
        self.sourceKind = sourceKind
        self.isInformational = isInformational
    }
}

public struct ServiceHistoryBucket: Sendable, Hashable, Codable, Identifiable {
    public var id: String
    public var dayStart: Date
    public var dayEnd: Date
    public var effectiveEnd: Date
    public var coverageState: DayCoverageState
    /// Uncovered buckets use unknown; partial buckets retain the worst health observed.
    public var observedHealth: OfficialHealthState
    public var sourceMethod: AvailabilityMethod?
    public var incidentIDs: [String]
    public var incidentTitles: [String]
    public var outageDurationSeconds: TimeInterval
    public var degradedDurationSeconds: TimeInterval
    public var maintenanceDurationSeconds: TimeInterval
    public var isToday: Bool
    public var partialOutageDurationSeconds: TimeInterval
    public var informationalDurationSeconds: TimeInterval
    public var observedDurationSeconds: TimeInterval

    public var coveredFraction: Double? {
        let duration = effectiveEnd.timeIntervalSince(dayStart)
        guard duration > 0 else { return nil }
        return observedDurationSeconds / duration
    }

    public init(
        id: String,
        dayStart: Date,
        dayEnd: Date,
        effectiveEnd: Date,
        coverageState: DayCoverageState,
        observedHealth: OfficialHealthState,
        sourceMethod: AvailabilityMethod? = nil,
        incidentIDs: [String] = [],
        incidentTitles: [String] = [],
        outageDurationSeconds: TimeInterval = 0,
        degradedDurationSeconds: TimeInterval = 0,
        maintenanceDurationSeconds: TimeInterval = 0,
        isToday: Bool = false,
        partialOutageDurationSeconds: TimeInterval = 0,
        informationalDurationSeconds: TimeInterval = 0,
        observedDurationSeconds: TimeInterval = 0
    ) {
        self.id = id
        self.dayStart = dayStart
        self.dayEnd = dayEnd
        self.effectiveEnd = effectiveEnd
        self.coverageState = coverageState
        self.observedHealth = observedHealth
        self.sourceMethod = sourceMethod
        self.incidentIDs = incidentIDs
        self.incidentTitles = incidentTitles
        self.outageDurationSeconds = outageDurationSeconds
        self.degradedDurationSeconds = degradedDurationSeconds
        self.maintenanceDurationSeconds = maintenanceDurationSeconds
        self.isToday = isToday
        self.partialOutageDurationSeconds = partialOutageDurationSeconds
        self.informationalDurationSeconds = informationalDurationSeconds
        self.observedDurationSeconds = observedDurationSeconds
    }
}

public struct ServiceComponent: Sendable, Hashable, Codable, Identifiable {
    public var id: String
    public var providerID: StatusProviderID
    public var groupID: String
    public var displayName: String
    public var localizedName: String?
    public var officialName: String
    public var position: Int?
    public var currentStatus: OfficialHealthState
    public var statusDescription: String?
    public var lastUpdated: Date?
    public var relatedIncidentIDs: [String]
    public var history30d: [ServiceHistoryBucket]
    public var history90d: [ServiceHistoryBucket]
    public var uptime30d: AvailabilityMetric
    public var uptime90d: AvailabilityMetric
    public var dataSource: StatusSourceKind
    public var isLeaf: Bool
    public var parentGroupComponentID: String?
    public var isPersonalScopeUnavailable: Bool

    /// Canonical order for a flat list with absent or duplicate positions.
    public static func isOrderedBefore(_ lhs: Self, _ rhs: Self) -> Bool {
        (lhs.position ?? Int.max, lhs.officialName, lhs.id)
            < (rhs.position ?? Int.max, rhs.officialName, rhs.id)
    }

    public init(
        id: String,
        providerID: StatusProviderID,
        groupID: String,
        displayName: String,
        localizedName: String? = nil,
        officialName: String,
        position: Int? = nil,
        currentStatus: OfficialHealthState,
        statusDescription: String? = nil,
        lastUpdated: Date? = nil,
        relatedIncidentIDs: [String] = [],
        history30d: [ServiceHistoryBucket] = [],
        history90d: [ServiceHistoryBucket] = [],
        uptime30d: AvailabilityMetric = .unavailable(reason: .unsupported, coverageRatio: nil),
        uptime90d: AvailabilityMetric = .unavailable(reason: .unsupported, coverageRatio: nil),
        dataSource: StatusSourceKind,
        isLeaf: Bool = true,
        parentGroupComponentID: String? = nil,
        isPersonalScopeUnavailable: Bool = false
    ) {
        self.id = id
        self.providerID = providerID
        self.groupID = groupID
        self.displayName = displayName
        self.localizedName = localizedName
        self.officialName = officialName
        self.position = position
        self.currentStatus = currentStatus
        self.statusDescription = statusDescription
        self.lastUpdated = lastUpdated
        self.relatedIncidentIDs = relatedIncidentIDs
        self.history30d = history30d
        self.history90d = history90d
        self.uptime30d = uptime30d
        self.uptime90d = uptime90d
        self.dataSource = dataSource
        self.isLeaf = isLeaf
        self.parentGroupComponentID = parentGroupComponentID
        self.isPersonalScopeUnavailable = isPersonalScopeUnavailable
    }
}

public struct ServiceProductGroup: Sendable, Hashable, Codable, Identifiable {
    public var id: String
    public var providerID: StatusProviderID
    public var displayName: String
    public var localizedName: String?
    public var components: [ServiceComponent]
    public var aggregateStatus: OfficialHealthState
    public var officialGroupStatus: OfficialHealthState?
    public var operationalCount: Int
    public var noActiveIncidentCount: Int
    public var affectedCount: Int
    public var unknownCount: Int
    public var unsupportedCount: Int
    public var isOtherFallbackGroup: Bool

    public init(
        id: String,
        providerID: StatusProviderID,
        displayName: String,
        localizedName: String? = nil,
        components: [ServiceComponent] = [],
        aggregateStatus: OfficialHealthState,
        officialGroupStatus: OfficialHealthState? = nil,
        operationalCount: Int = 0,
        noActiveIncidentCount: Int = 0,
        affectedCount: Int = 0,
        unknownCount: Int = 0,
        unsupportedCount: Int = 0,
        isOtherFallbackGroup: Bool = false
    ) {
        self.id = id
        self.providerID = providerID
        self.displayName = displayName
        self.localizedName = localizedName
        self.components = components
        self.aggregateStatus = aggregateStatus
        self.officialGroupStatus = officialGroupStatus
        self.operationalCount = operationalCount
        self.noActiveIncidentCount = noActiveIncidentCount
        self.affectedCount = affectedCount
        self.unknownCount = unknownCount
        self.unsupportedCount = unsupportedCount
        self.isOtherFallbackGroup = isOtherFallbackGroup
    }
}

public struct StatusProviderSnapshot: Sendable, Hashable, Codable, Identifiable {
    public var id: StatusProviderID
    public var displayName: String
    public var officialURL: URL
    public var statusSource: StatusSourceKind
    public var sourceConfidence: StatusSourceConfidence
    public var overallStatus: OfficialHealthState
    public var officialReportedOverallStatus: OfficialHealthState?
    public var productGroups: [ServiceProductGroup]
    public var activeIncidents: [ServiceIncident]
    public var recentResolvedIncidents: [ServiceIncident]
    public var scheduledMaintenances: [ServiceIncident]
    public var lastSuccessfulFetch: Date?
    public var lastValidatedAt: Date?
    public var lastAttemptAt: Date?
    public var lastFailureSummary: String?
    public var freshness: StatusFreshness
    public var schemaDiagnostics: StatusSchemaDiagnostics?
    public var lastPayloadChangedAt: Date?
    public var isIncidentSummaryUnavailable: Bool

    /// Cached health stays available in overallStatus for historical detail.
    public func liveHealth(at date: Date) -> OfficialHealthState {
        if overallStatus == .unsupportedSource { return .unsupportedSource }
        guard freshness == .fresh, lastFailureSummary == nil, let lastValidatedAt else { return .unknown }
        let age = Duration.seconds(date.timeIntervalSince(lastValidatedAt))
        return age <= OfficialStatusContract.freshnessThreshold ? overallStatus : .unknown
    }

    public init(
        id: StatusProviderID,
        displayName: String,
        officialURL: URL,
        statusSource: StatusSourceKind,
        sourceConfidence: StatusSourceConfidence,
        overallStatus: OfficialHealthState,
        officialReportedOverallStatus: OfficialHealthState? = nil,
        productGroups: [ServiceProductGroup] = [],
        activeIncidents: [ServiceIncident] = [],
        recentResolvedIncidents: [ServiceIncident] = [],
        scheduledMaintenances: [ServiceIncident] = [],
        lastSuccessfulFetch: Date? = nil,
        lastValidatedAt: Date? = nil,
        lastAttemptAt: Date? = nil,
        lastFailureSummary: String? = nil,
        freshness: StatusFreshness,
        schemaDiagnostics: StatusSchemaDiagnostics? = nil,
        lastPayloadChangedAt: Date? = nil,
        isIncidentSummaryUnavailable: Bool = false
    ) {
        self.id = id
        self.displayName = displayName
        self.officialURL = officialURL
        self.statusSource = statusSource
        self.sourceConfidence = sourceConfidence
        self.overallStatus = overallStatus
        self.officialReportedOverallStatus = officialReportedOverallStatus
        self.productGroups = productGroups
        self.activeIncidents = activeIncidents
        self.recentResolvedIncidents = recentResolvedIncidents
        self.scheduledMaintenances = scheduledMaintenances
        self.lastSuccessfulFetch = lastSuccessfulFetch
        self.lastValidatedAt = lastValidatedAt
        self.lastAttemptAt = lastAttemptAt
        self.lastFailureSummary = lastFailureSummary
        self.freshness = freshness
        self.schemaDiagnostics = schemaDiagnostics
        self.lastPayloadChangedAt = lastPayloadChangedAt
        self.isIncidentSummaryUnavailable = isIncidentSummaryUnavailable
    }
}

public struct StatusSchemaDiagnostics: Sendable, Hashable, Codable {
    public var summaryMissingIDs: [String]
    public var unknownComponentIDs: [String]
    public var missingWhitelistProductIDs: [String]

    public init(
        summaryMissingIDs: [String] = [],
        unknownComponentIDs: [String] = [],
        missingWhitelistProductIDs: [String] = []
    ) {
        self.summaryMissingIDs = summaryMissingIDs
        self.unknownComponentIDs = unknownComponentIDs
        self.missingWhitelistProductIDs = missingWhitelistProductIDs
    }
}

public struct AggregatedOfficialStatus: Sendable, Hashable, Codable {
    public var health: OfficialHealthState
    public var freshness: StatusFreshness
    public var hasPartialCoverage: Bool
    public var hasAmbiguousGlobalIncident: Bool
    public var operationalCount: Int
    public var noActiveIncidentCount: Int
    public var affectedCount: Int
    public var unknownCount: Int
    public var unsupportedCount: Int
    public var activeIncidentCount: Int
    public var summaryText: String
    public var missingTargetIDs: [String]
    public var hasInformationalNotice: Bool

    public init(
        health: OfficialHealthState,
        freshness: StatusFreshness,
        hasPartialCoverage: Bool = false,
        hasAmbiguousGlobalIncident: Bool = false,
        operationalCount: Int = 0,
        noActiveIncidentCount: Int = 0,
        affectedCount: Int = 0,
        unknownCount: Int = 0,
        unsupportedCount: Int = 0,
        activeIncidentCount: Int = 0,
        summaryText: String = "",
        missingTargetIDs: [String] = [],
        hasInformationalNotice: Bool = false
    ) {
        self.health = health
        self.freshness = freshness
        self.hasPartialCoverage = hasPartialCoverage
        self.hasAmbiguousGlobalIncident = hasAmbiguousGlobalIncident
        self.operationalCount = operationalCount
        self.noActiveIncidentCount = noActiveIncidentCount
        self.affectedCount = affectedCount
        self.unknownCount = unknownCount
        self.unsupportedCount = unsupportedCount
        self.activeIncidentCount = activeIncidentCount
        self.summaryText = summaryText
        self.missingTargetIDs = missingTargetIDs
        self.hasInformationalNotice = hasInformationalNotice
    }
}

public struct OfficialObservationEvent: Sendable, Hashable, Codable, Identifiable {
    public var id: UUID
    public var timestamp: Date
    public var kind: Kind
    /// A nil boundary provider closes observation for all providers.
    public var boundaryProviderID: StatusProviderID?
    /// Cadence in effect when the official snapshot was validated.
    public var observationCadenceSeconds: Int?

    public enum Kind: Sendable, Hashable, Codable {
        /// Only successfully validated official data can produce an observation.
        case snapshot(
            providerID: StatusProviderID,
            componentStates: [String: OfficialHealthState],
            sourceKind: StatusSourceKind
        )
        case sessionBoundary(reason: ObservationBoundaryReason)
    }

    public init(
        id: UUID = UUID(),
        timestamp: Date,
        kind: Kind,
        boundaryProviderID: StatusProviderID? = nil,
        observationCadenceSeconds: Int? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.kind = kind
        self.boundaryProviderID = boundaryProviderID
        self.observationCadenceSeconds = observationCadenceSeconds
    }
}
