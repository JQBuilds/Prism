import Foundation

public enum MenuBarDensity: String, Sendable, Hashable, Codable, CaseIterable {
    case compact, standard
}

public enum MenuBarLatencyTarget: String, Sendable, Hashable, Codable, CaseIterable {
    case aggregate, chatgpt, claude, gemini, antigravity

    public var serviceID: ServiceID? { ServiceID(rawValue: rawValue) }
}

public enum MenuBarIndicatorStyle: String, Sendable, Hashable, Codable, CaseIterable {
    case singleDot, multiDot, matrix2x2, belowLatency
}

public enum OfficialStatusWatchScope: Sendable, Hashable, Codable {
    /// Aggregate latency follows all watched providers. A single target follows its provider.
    /// Neither case depends on the local probe toggle for that service.
    case followLatencyTarget
    case allWatchedServices
    case provider(StatusProviderID)
    case product(providerID: StatusProviderID, productID: String)
    case component(StatusTargetRef)
    case customTargets([StatusTargetRef])
}

public struct MenuBarConfiguration: Sendable, Hashable, Codable {
    public static let defaultTargets: [StatusTargetRef] = [
        .provider(.openai), .provider(.anthropic), .provider(.googleGemini), .provider(.googleAntigravity),
    ]

    public var showLogo: Bool { didSet { ensureVisibility() } }
    public var showLatency: Bool { didSet { ensureVisibility() } }
    public var showOfficialStatusIndicator: Bool { didSet { ensureVisibility() } }
    public var density: MenuBarDensity
    public var latencyTarget: MenuBarLatencyTarget
    public var indicatorStyle: MenuBarIndicatorStyle
    public var officialStatusScope: OfficialStatusWatchScope
    public var multiDotTargets: [StatusTargetRef] {
        didSet { multiDotTargets = Array(multiDotTargets.prefix(Self.defaultTargets.count)) }
    }
    /// Row-major order. Missing trailing positions retain their default target.
    public var matrixTargets: [StatusTargetRef] {
        didSet { matrixTargets = Self.normalizedMatrixTargets(matrixTargets) }
    }

    public init(
        showLogo: Bool = true,
        showLatency: Bool = true,
        showOfficialStatusIndicator: Bool = true,
        density: MenuBarDensity = .compact,
        latencyTarget: MenuBarLatencyTarget = .aggregate,
        indicatorStyle: MenuBarIndicatorStyle = .singleDot,
        officialStatusScope: OfficialStatusWatchScope = .followLatencyTarget,
        multiDotTargets: [StatusTargetRef] = Self.defaultTargets,
        matrixTargets: [StatusTargetRef] = Self.defaultTargets
    ) {
        self.showLogo = showLogo || (!showLatency && !showOfficialStatusIndicator)
        self.showLatency = showLatency
        self.showOfficialStatusIndicator = showOfficialStatusIndicator
        self.density = density
        self.latencyTarget = latencyTarget
        self.indicatorStyle = indicatorStyle
        self.officialStatusScope = officialStatusScope
        self.multiDotTargets = Array(multiDotTargets.prefix(Self.defaultTargets.count))
        self.matrixTargets = Self.normalizedMatrixTargets(matrixTargets)
    }

    public init(legacyMode: MenuBarDisplayMode) {
        let target: MenuBarLatencyTarget = switch legacyMode {
        case .iconAndChatGPT: .chatgpt
        case .iconAndClaude: .claude
        case .iconAndGemini: .gemini
        case .iconAndAntigravity: .antigravity
        case .iconOnly, .iconAndAggregate, .latencyOnly: .aggregate
        }
        self.init(
            showLogo: legacyMode != .latencyOnly,
            showLatency: legacyMode != .iconOnly,
            showOfficialStatusIndicator: legacyMode != .iconOnly && legacyMode != .latencyOnly,
            latencyTarget: target
        )
    }

    public var legacyMode: MenuBarDisplayMode {
        guard showLatency else { return .iconOnly }
        guard showLogo else { return .latencyOnly }
        switch latencyTarget {
        case .aggregate: return .iconAndAggregate
        case .chatgpt: return .iconAndChatGPT
        case .claude: return .iconAndClaude
        case .gemini: return .iconAndGemini
        case .antigravity: return .iconAndAntigravity
        }
    }

    mutating func applyLegacyMode(_ mode: MenuBarDisplayMode) {
        let migrated = Self(legacyMode: mode)
        self = Self(
            showLogo: migrated.showLogo,
            showLatency: migrated.showLatency,
            showOfficialStatusIndicator: migrated.showOfficialStatusIndicator,
            density: density,
            latencyTarget: migrated.latencyTarget,
            indicatorStyle: indicatorStyle,
            officialStatusScope: officialStatusScope,
            multiDotTargets: multiDotTargets,
            matrixTargets: matrixTargets
        )
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            showLogo: try values.decodeIfPresent(Bool.self, forKey: .showLogo) ?? true,
            showLatency: try values.decodeIfPresent(Bool.self, forKey: .showLatency) ?? true,
            showOfficialStatusIndicator: try values.decodeIfPresent(Bool.self, forKey: .showOfficialStatusIndicator) ?? true,
            density: (try? values.decodeIfPresent(MenuBarDensity.self, forKey: .density)) ?? .compact,
            latencyTarget: (try? values.decodeIfPresent(MenuBarLatencyTarget.self, forKey: .latencyTarget)) ?? .aggregate,
            indicatorStyle: (try? values.decodeIfPresent(MenuBarIndicatorStyle.self, forKey: .indicatorStyle)) ?? .singleDot,
            officialStatusScope: (try? values.decodeIfPresent(OfficialStatusWatchScope.self, forKey: .officialStatusScope))
                ?? .followLatencyTarget,
            multiDotTargets: (try? values.decodeIfPresent([StatusTargetRef].self, forKey: .multiDotTargets))
                ?? Self.defaultTargets,
            matrixTargets: (try? values.decodeIfPresent([StatusTargetRef].self, forKey: .matrixTargets))
                ?? Self.defaultTargets
        )
    }

    private mutating func ensureVisibility() {
        if !showLogo && !showLatency && !showOfficialStatusIndicator { showLogo = true }
    }

    private static func normalizedMatrixTargets(_ targets: [StatusTargetRef]) -> [StatusTargetRef] {
        Array(targets.prefix(defaultTargets.count)) + defaultTargets.dropFirst(targets.count)
    }
}

/// Runtime notification deduplication is independent of local notifications and keyed
/// by provider, incident (and component where applicable), and notified state.
public struct OfficialNotificationSubscription: Sendable, Hashable, Codable {
    public var enabled: Bool
    public var subscribedTargets: [StatusTargetRef]
    public var notifyOnNewIncident: Bool
    public var notifyOnImpactEscalation: Bool
    public var notifyOnMajorStageChange: Bool
    public var notifyOnResolved: Bool
    public var notifyOnScheduledMaintenance: Bool
    public var minimumHealthImpact: OfficialHealthState

    public init(
        enabled: Bool = false,
        subscribedTargets: [StatusTargetRef] = [],
        notifyOnNewIncident: Bool = true,
        notifyOnImpactEscalation: Bool = true,
        notifyOnMajorStageChange: Bool = true,
        notifyOnResolved: Bool = true,
        notifyOnScheduledMaintenance: Bool = false,
        minimumHealthImpact: OfficialHealthState = .degradedPerformance
    ) {
        self.enabled = enabled
        self.subscribedTargets = subscribedTargets
        self.notifyOnNewIncident = notifyOnNewIncident
        self.notifyOnImpactEscalation = notifyOnImpactEscalation
        self.notifyOnMajorStageChange = notifyOnMajorStageChange
        self.notifyOnResolved = notifyOnResolved
        self.notifyOnScheduledMaintenance = notifyOnScheduledMaintenance
        self.minimumHealthImpact = minimumHealthImpact
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            enabled: try values.decodeIfPresent(Bool.self, forKey: .enabled) ?? false,
            subscribedTargets: (try? values.decodeIfPresent([StatusTargetRef].self, forKey: .subscribedTargets)) ?? [],
            notifyOnNewIncident: try values.decodeIfPresent(Bool.self, forKey: .notifyOnNewIncident) ?? true,
            notifyOnImpactEscalation: try values.decodeIfPresent(Bool.self, forKey: .notifyOnImpactEscalation) ?? true,
            notifyOnMajorStageChange: try values.decodeIfPresent(Bool.self, forKey: .notifyOnMajorStageChange) ?? true,
            notifyOnResolved: try values.decodeIfPresent(Bool.self, forKey: .notifyOnResolved) ?? true,
            notifyOnScheduledMaintenance: try values.decodeIfPresent(Bool.self, forKey: .notifyOnScheduledMaintenance) ?? false,
            minimumHealthImpact: (try? values.decodeIfPresent(OfficialHealthState.self, forKey: .minimumHealthImpact))
                ?? .degradedPerformance
        )
    }
}

