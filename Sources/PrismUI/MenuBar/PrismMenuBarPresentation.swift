import Foundation
import PrismCore
import PrismMetrics

public struct MenuBarIndicatorDotModel: Sendable, Hashable {
    public var target: StatusTargetRef?
    public var label: String
    public var health: OfficialHealthState
    public var freshness: StatusFreshness
    public var hasInformationalNotice: Bool

    public init(
        target: StatusTargetRef? = nil, label: String, health: OfficialHealthState,
        freshness: StatusFreshness = .fresh, hasInformationalNotice: Bool = false
    ) {
        self.target = target
        self.label = label
        self.health = health
        self.freshness = freshness
        self.hasInformationalNotice = hasInformationalNotice
    }

    var visibleHealth: OfficialHealthState {
        if health == .unsupportedSource { return health }
        if freshness == .stale || freshness == .cachedOffline { return .unknown }
        if freshness == .neverFetched, health != .unavailable { return .unknown }
        return health
    }

    var indicator: OfficialStatusIndicator {
        if freshness == .fresh, hasInformationalNotice, visibleHealth < .underMaintenance {
            return .solidBlue
        }
        return visibleHealth.indicator
    }

    func description(_ strings: PrismStrings) -> String {
        let title: String
        if health == .unsupportedSource {
            title = strings.officialHealth(health)
        } else if freshness == .stale || freshness == .cachedOffline {
            title = strings.localized("数据过期", "Stale data")
        } else if indicator == .solidBlue && visibleHealth != .underMaintenance {
            title = strings.localized("官方信息公告", "Official notice")
        } else {
            title = strings.officialHealth(visibleHealth)
        }
        return "\(label) · \(title)"
    }
}

/// Local probe text and official status indicators have independent inputs.
public struct PrismMenuBarPresentation: Sendable, Equatable {
    public let configuration: MenuBarConfiguration
    public let latencyTier: PrismMenuBarLatencyTier
    public let latencyMs: Double?
    public let dots: [MenuBarIndicatorDotModel]
    public let text: String
    public let tooltip: String
    public let accessibilityValue: String
    public let warnsOnLatency: Bool
    public let dimsLogo: Bool

    @MainActor public var width: CGFloat {
        PrismMenuBarLayoutEngine.measure(configuration: configuration, tier: latencyTier, dotCount: dots.count).width
    }

    /// Compatibility for the legacy host pending migration to PrismStatusBarContentView.
    public var symbolName: String? { configuration.showLogo ? "triangle" : nil }

    public init(
        summary: MenuBarSummary,
        mode: MenuBarDisplayMode,
        language: PrismLanguage = .simplifiedChinese
    ) {
        self.init(summary: summary, configuration: MenuBarConfiguration(legacyMode: mode), language: language)
    }

    public init(
        summary: MenuBarSummary, configuration: MenuBarConfiguration,
        officialStatus: AggregatedOfficialStatus? = nil, dots: [MenuBarIndicatorDotModel] = [],
        isPaused: Bool = false, minimumTier: PrismMenuBarLatencyTier = .threeDigits,
        language: PrismLanguage = .simplifiedChinese
    ) {
        self.configuration = configuration
        let strings = PrismStrings(language: language)
        let target = configuration.latencyTarget.serviceID
        let targetLine = summary.lines.first { $0.serviceID == target }
        let reading = target == nil ? summary.aggregateLatencyMs : targetLine?.latencyMs
        let disabled = summary.enabledServiceCount == 0 || (target != nil && targetLine == nil)
        let offline = summary.alertLevel == .offline || targetLine?.category == .localOffline
        let critical = summary.alertLevel == .critical && (target == nil || targetLine?.isAbnormal == true)
        warnsOnLatency = !isPaused && !offline && !disabled
            && (target == nil ? summary.hasAlert : targetLine?.isAbnormal == true)
        dimsLogo = isPaused || offline
        let statusText: String?
        if isPaused { statusText = strings(.paused) }
        else if disabled { statusText = strings(.monitoringOff) }
        else if offline { statusText = strings(.offline) }
        else if critical || (warnsOnLatency && reading == nil) { statusText = strings(.compactWarning) }
        else { statusText = nil }
        if configuration.showLatency, statusText == nil, let reading, reading.isFinite, reading >= 0 {
            latencyMs = reading
            text = reading >= 9_999.5 ? "9999+ ms" : "\(Int(reading.rounded())) ms"
        } else {
            latencyMs = nil
            text = configuration.showLatency ? (statusText ?? strings(.noLatency)) : ""
        }
        let requiredTier = PrismMenuBarLatencyTier(latencyMs: latencyMs)
        latencyTier = requiredTier.rawValue > minimumTier.rawValue ? requiredTier : minimumTier

        if !configuration.showOfficialStatusIndicator {
            self.dots = []
        } else if configuration.indicatorStyle == .singleDot {
            self.dots = [MenuBarIndicatorDotModel(
                target: dots.count == 1 ? dots.first?.target : nil,
                label: dots.count == 1 ? dots[0].label : strings.localized("官方状态", "Official status"),
                health: officialStatus?.health ?? .unknown,
                freshness: officialStatus?.freshness ?? .neverFetched,
                hasInformationalNotice: officialStatus?.hasInformationalNotice ?? false
            )]
        } else {
            self.dots = Array(dots.filter { dot in
                dot.target.map { StatusProviderID.independentlyReported.contains($0.providerID) } ?? true
            }.prefix(3))
        }
        let officialDescription = if configuration.showOfficialStatusIndicator && self.dots.isEmpty {
            [strings.localized("官方状态未知", "Official status unknown")]
        } else {
            self.dots.map { $0.description(strings) }
        }
        let officialSummary = if configuration.showOfficialStatusIndicator, let officialStatus {
            strings.isEnglish ? Self.englishOfficialSummary(officialStatus) : officialStatus.summaryText
        } else {
            ""
        }
        let localTooltip = summary.enabledServiceCount == 0
            ? strings(.noServices)
            : summary.localizedTooltipText(english: strings.isEnglish)
        let localValue = summary.enabledServiceCount == 0
            ? strings(.noServices)
            : summary.localizedAccessibilityDescription(english: strings.isEnglish)
        tooltip = ([statusText ?? "", localTooltip, officialSummary] + officialDescription)
            .filter { !$0.isEmpty }.joined(separator: "\n")
        accessibilityValue = ([statusText ?? "", localValue, officialSummary] + officialDescription)
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private static func englishOfficialSummary(_ status: AggregatedOfficialStatus) -> String {
        let healthy = status.operationalCount + status.noActiveIncidentCount
        let unknown = status.unknownCount
        var text: String
        switch status.health {
        case .majorOutage:
            text = "Official major outage reported"
        case .partialOutage:
            text = "Official partial outage reported"
        case .degradedPerformance:
            text = "Official degraded performance reported"
        case .underMaintenance:
            text = "Official maintenance or informational notice"
        case .operational:
            text = "All \(status.operationalCount) officially confirmed healthy"
        case .noActiveIncident:
            if status.operationalCount > 0 {
                text = "\(healthy) healthy (\(status.operationalCount) officially confirmed healthy, \(status.noActiveIncidentCount) with no active official incidents)"
            } else {
                text = "\(status.noActiveIncidentCount) with no active official incidents"
            }
        case .unknown, .unavailable:
            if healthy == 0 {
                text = unknown > 0 ? "All \(unknown) status unknown" : "No monitored targets"
            } else {
                text = "Partial coverage: \(healthy) healthy, \(unknown) unknown"
            }
        case .unsupportedSource:
            if status.unsupportedCount > 0 && healthy == 0 && status.affectedCount == 0 {
                text = "Only targets without a public official status source (\(status.unsupportedCount))"
            } else {
                text = "Status unknown"
            }
        }
        if status.affectedCount > 0, status.health != .operational,
           status.health != .noActiveIncident, status.health != .unsupportedSource {
            if unknown > 0 {
                text += " (\(status.affectedCount) affected, \(unknown) unknown)"
            } else {
                text += " (\(status.affectedCount) affected)"
            }
        } else if unknown > 0, status.health != .unknown, status.health != .unavailable {
            text += " (\(unknown) unknown)"
        }
        if status.unsupportedCount > 0, status.health != .unsupportedSource {
            text += "; \(status.unsupportedCount) more without a public official status source"
        }
        if !status.missingTargetIDs.isEmpty, status.health != .unknown,
           status.health != .unavailable, unknown == 0 {
            text += " (\(status.missingTargetIDs.count) missing targets)"
        }
        return text
    }
}
