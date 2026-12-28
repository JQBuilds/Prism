import Foundation
import Observation
import PrismCore
import PrismMetrics

/// Preferences whose storage contract is not yet part of AppSettings.
public struct PrismNotificationOptions: Sendable, Hashable, Codable {
    public var notifyOnAllServicesFailure: Bool
    public var notifyOnHighLatency: Bool
    public var notifyOnHighFailureRate: Bool
    public var cooldownSeconds: Int

    public init(
        notifyOnAllServicesFailure: Bool = true,
        notifyOnHighLatency: Bool = false,
        notifyOnHighFailureRate: Bool = false,
        cooldownSeconds: Int = 300
    ) {
        self.notifyOnAllServicesFailure = notifyOnAllServicesFailure
        self.notifyOnHighLatency = notifyOnHighLatency
        self.notifyOnHighFailureRate = notifyOnHighFailureRate
        self.cooldownSeconds = cooldownSeconds
    }
}

public struct PrismUIActions: Sendable {
    public var onRefreshNow: @MainActor @Sendable () -> Void
    public var onTogglePause: @MainActor @Sendable () -> Void
    public var onToggleHighFrequency: @MainActor @Sendable () -> Void
    public var onOpenSettings: @MainActor @Sendable () -> Void
    public var onColdConnectProbe: @MainActor @Sendable (ServiceID) -> Void
    public var onAuxiliaryProbe: @MainActor @Sendable (ServiceID) -> Void
    public var onSettingsChanged: @MainActor @Sendable (AppSettings) -> Void
    public var onNotificationOptionsChanged: @MainActor @Sendable (PrismNotificationOptions) -> Void
    public var onSaveControllerSecret: @MainActor @Sendable (String) -> Void
    public var onDeleteControllerSecret: @MainActor @Sendable () -> Void
    public var onClearHistory: @MainActor @Sendable () -> Void
    public var onExportDiagnostics: @MainActor @Sendable () -> Void
    public var onResetSettings: @MainActor @Sendable () -> Void
    public var onQuit: @MainActor @Sendable () -> Void
    public var onRefreshOfficialStatus: @MainActor @Sendable () -> Void
    public var onOpenOfficialURL: @MainActor @Sendable (URL) -> Void
    public var onSelectMainTab: @MainActor @Sendable (PrismMainTab) -> Void
    public var onHistoryRangeChanged: @MainActor @Sendable (StatusHistoryRange) -> Void
    public var onJumpToOfficialStatus: @MainActor @Sendable (StatusProviderID, String?) -> Void
    public var onCheckForUpdates: @MainActor @Sendable () -> Void
    public var onInstallUpdate: @MainActor @Sendable (PrismReleaseInfo) -> Void
    public var onOpenReleasePage: @MainActor @Sendable (URL) -> Void

    public init(
        onRefreshNow: @escaping @MainActor @Sendable () -> Void = {},
        onTogglePause: @escaping @MainActor @Sendable () -> Void = {},
        onToggleHighFrequency: @escaping @MainActor @Sendable () -> Void = {},
        onOpenSettings: @escaping @MainActor @Sendable () -> Void = {},
        onColdConnectProbe: @escaping @MainActor @Sendable (ServiceID) -> Void = { _ in },
        onAuxiliaryProbe: @escaping @MainActor @Sendable (ServiceID) -> Void = { _ in },
        onSettingsChanged: @escaping @MainActor @Sendable (AppSettings) -> Void = { _ in },
        onNotificationOptionsChanged: @escaping @MainActor @Sendable (PrismNotificationOptions) -> Void = { _ in },
        onSaveControllerSecret: @escaping @MainActor @Sendable (String) -> Void = { _ in },
        onDeleteControllerSecret: @escaping @MainActor @Sendable () -> Void = {},
        onClearHistory: @escaping @MainActor @Sendable () -> Void = {},
        onExportDiagnostics: @escaping @MainActor @Sendable () -> Void = {},
        onResetSettings: @escaping @MainActor @Sendable () -> Void = {},
        onQuit: @escaping @MainActor @Sendable () -> Void = {},
        onRefreshOfficialStatus: @escaping @MainActor @Sendable () -> Void = {},
        onOpenOfficialURL: @escaping @MainActor @Sendable (URL) -> Void = { _ in },
        onSelectMainTab: @escaping @MainActor @Sendable (PrismMainTab) -> Void = { _ in },
        onHistoryRangeChanged: @escaping @MainActor @Sendable (StatusHistoryRange) -> Void = { _ in },
        onJumpToOfficialStatus: @escaping @MainActor @Sendable (StatusProviderID, String?) -> Void = { _, _ in },
        onCheckForUpdates: @escaping @MainActor @Sendable () -> Void = {},
        onInstallUpdate: @escaping @MainActor @Sendable (PrismReleaseInfo) -> Void = { _ in },
        onOpenReleasePage: @escaping @MainActor @Sendable (URL) -> Void = { _ in }
    ) {
        self.onRefreshNow = onRefreshNow
        self.onTogglePause = onTogglePause
        self.onToggleHighFrequency = onToggleHighFrequency
        self.onOpenSettings = onOpenSettings
        self.onColdConnectProbe = onColdConnectProbe
        self.onAuxiliaryProbe = onAuxiliaryProbe
        self.onSettingsChanged = onSettingsChanged
        self.onNotificationOptionsChanged = onNotificationOptionsChanged
        self.onSaveControllerSecret = onSaveControllerSecret
        self.onDeleteControllerSecret = onDeleteControllerSecret
        self.onClearHistory = onClearHistory
        self.onExportDiagnostics = onExportDiagnostics
        self.onResetSettings = onResetSettings
        self.onQuit = onQuit
        self.onRefreshOfficialStatus = onRefreshOfficialStatus
        self.onOpenOfficialURL = onOpenOfficialURL
        self.onSelectMainTab = onSelectMainTab
        self.onHistoryRangeChanged = onHistoryRangeChanged
        self.onJumpToOfficialStatus = onJumpToOfficialStatus
        self.onCheckForUpdates = onCheckForUpdates
        self.onInstallUpdate = onInstallUpdate
        self.onOpenReleasePage = onOpenReleasePage
    }
}

public enum PrismMainTab: String, CaseIterable, Sendable {
    case network, serviceStatus
}

@MainActor
@Observable
public final class PrismUIModel {
    public var proxySnapshot: ProxySnapshot?
    public var serviceWindows: [ServiceID: ServiceWindowStats] = [:]
    /// Periodic samples, including the history needed for the selected chart window.
    public var recentSamples: [ServiceID: [ProbeSample]] = [:]
    public var diagnostics: [DiagnosticFinding] = []
    public var icmpStatus: IcmpLinkStatus = .unavailable(.disabled)
    /// Measurement scope for the current ICMP reading: verified entry or user-configured endpoint.
    public var icmpScope: IcmpMeasurementScope?
    public var settings: AppSettings
    public var notificationOptions: PrismNotificationOptions
    public var isPaused = false
    public var isRefreshing = false
    public var isHighFrequencyMode = false
    public var highFrequencyRemainingSeconds: Int?
    public var lastUpdatedAt: Date?
    public var localNetworkOnline: Bool?
    public var menuBarSampleRevisions: [MenuBarLatencyTarget: UInt64] = [:]
    public var selectedTimeRange: ChartTimeRange = .fiveMinutes
    public var selectedChartService: ServiceID?
    public var selectedDetailService: ServiceID?
    public var controllerSecretConfigured = false
    public var operationNotice: String?
    public var updateState: PrismUpdateState = .idle
    public var updateTrustStatus: PrismUpdateTrustStatus = .manualGitHubDownloadOnly(reason: .adHocOrUnsignedBuild)
    public var requestedSettingsSection: PrismSettingsSection?
    public let defaultUpdateRepository: String
    public var updateRepository: PrismUpdateRepository? {
        PrismUpdateRepository(settings.updateRepository ?? defaultUpdateRepository)
    }
    public var coldConnectResults: [ServiceID: ProbeSample] = [:]
    public var auxiliaryResults: [ServiceID: ProbeSample] = [:]
    public var coldConnectInProgress: Set<ServiceID> = []
    public var auxiliaryInProgress: Set<ServiceID> = []
    public var actions: PrismUIActions
    public var selectedMainTab: PrismMainTab = .network
    public var providerSnapshots: [StatusProviderID: StatusProviderSnapshot] = [:]
    public var menuBarOfficialStatus = AggregatedOfficialStatus(health: .unknown, freshness: .neverFetched)
    /// Horizontal order or matrix row-major order. Supply unknown readings for occupied slots without data.
    public var menuBarDotStatuses: [MenuBarIndicatorDotModel] = []
    public var crossDiagnoses: [ServiceID: OfficialStatusCrossDiagnosis] = [:]
    public var officialHistoryRange: StatusHistoryRange {
        get { settings.officialStatusHistoryRange }
        set { settings.officialStatusHistoryRange = newValue }
    }
    /// Concrete interface language after resolving the stored preference.
    public var effectiveLanguage: PrismLanguage {
        switch settings.interfaceLanguage {
        case .system:
            Locale.preferredLanguages.first?.lowercased().hasPrefix("zh") == true
                ? .simplifiedChinese : .english
        case .simplifiedChinese: .simplifiedChinese
        case .english: .english
        }
    }
    @ObservationIgnored var plotSeriesCache: [PrismPlotSeriesCacheKey: PrismPlotSeries] = [:]
    @ObservationIgnored var plotSeriesCacheHits = 0
    @ObservationIgnored var plotSeriesBuilds = 0
    public var expandedProviderIDs: Set<StatusProviderID> = []
    public var expandedGroupIDs: Set<String> = []
    public var showOnlyAffectedComponents = false
    public var selectedIncident: ServiceIncident?
    public var isRefreshingOfficialStatus = false
    public var officialStatusLastUpdatedAt: Date?
    /// Current history window, keyed by StatusTargetRef.id, including product-level results.
    public var officialHistoryResults: [String: StatusHistoryResult] = [:]
    public var officialHistoryByMethod: [String: [AvailabilityMethod: StatusHistoryResult]] = [:]
    /// Older incident details used by the currently displayed history results.
    public var officialHistoryIncidents: [ServiceIncident] = []
    public internal(set) var isVisualDemo = false
    var demoOpensMenuBarSettings = false
    var initializedOfficialExpansion = false
    var officialJump: OfficialStatusJump?

    var incidentForDetails: ServiceIncident? {
        guard let selectedIncident else { return nil }
        guard let snapshot = providerSnapshots[selectedIncident.providerID] else { return selectedIncident }
        let current = snapshot.activeIncidents + snapshot.recentResolvedIncidents + snapshot.scheduledMaintenances
        return current.first { $0.id == selectedIncident.id } ?? selectedIncident
    }

    public init(
        settings: AppSettings = AppSettings(),
        notificationOptions: PrismNotificationOptions = .init(),
        actions: PrismUIActions = .init(),
        defaultUpdateRepository: String = Bundle.main.object(forInfoDictionaryKey: "PrismGitHubRepository") as? String
            ?? PrismUpdateRepository.defaultSlug
    ) {
        self.settings = settings
        self.defaultUpdateRepository = defaultUpdateRepository
        self.notificationOptions = notificationOptions
        self.actions = actions
    }

    public func selectMainTab(_ tab: PrismMainTab) {
        guard selectedMainTab != tab else { return }
        selectedMainTab = tab
        actions.onSelectMainTab(tab)
    }

    public func selectOfficialHistoryRange(_ range: StatusHistoryRange) {
        guard officialHistoryRange != range else { return }
        var settings = settings
        settings.officialStatusHistoryRange = range
        updateSettings(settings)
        actions.onHistoryRangeChanged(range)
    }

    /// Component IDs are provider-scoped. A nil ID locates the provider heading.
    public func jumpToOfficialStatus(_ provider: StatusProviderID, componentID: String? = nil) {
        initializeOfficialExpansion(now: .now)
        expandedProviderIDs.insert(provider)
        if let componentID, let snapshot = providerSnapshots[provider] {
            let readout = OfficialProviderReadout(snapshot: snapshot, now: .now)
            for group in snapshot.productGroups where group.components.contains(where: { $0.id == componentID }) {
                for ancestor in readout.groupPath(to: group.id) {
                    expandedGroupIDs.insert(StatusTargetRef.product(providerID: provider, productID: ancestor.id).id)
                }
                let components = group.components
                var next = components.first { $0.id == componentID }?.parentGroupComponentID
                var seen: Set<String> = [componentID]
                while let parent = next, seen.insert(parent).inserted {
                    expandedGroupIDs.insert(StatusTargetRef.component(
                        providerID: provider, productID: group.id, componentID: parent
                    ).id)
                    next = components.first { $0.id == parent }?.parentGroupComponentID
                }
            }
        }
        showOnlyAffectedComponents = false
        selectedIncident = nil
        officialJump = OfficialStatusJump(provider: provider, componentID: componentID)
        selectMainTab(.serviceStatus)
        actions.onJumpToOfficialStatus(provider, componentID)
    }

    public func menuBarSummary(now: Date = .now) -> MenuBarSummary {
        let enabled = settings.enabledServices
        return MenuBarSummaryCalculator().summary(
            for: serviceWindows.values.filter { enabled.contains($0.serviceID) },
            enabledServices: enabled,
            now: now
        )
    }

    public func menuBarPresentation(
        now: Date = .now, minimumTier: PrismMenuBarLatencyTier = .threeDigits,
        language: PrismLanguage = .simplifiedChinese
    ) -> PrismMenuBarPresentation {
        PrismMenuBarPresentation(summary: menuBarSummary(now: now), configuration: settings.menuBarConfiguration,
                                 officialStatus: menuBarOfficialStatus, dots: menuBarDotStatuses,
                                 isPaused: isPaused, minimumTier: minimumTier, language: language)
    }

    public func updateSettings(_ settings: AppSettings) {
        guard self.settings != settings else { return }
        self.settings = settings
        if let selectedChartService, !settings.enabledServices.contains(selectedChartService) {
            self.selectedChartService = nil
        }
        actions.onSettingsChanged(settings)
    }

    func updateNotificationOptions(_ options: PrismNotificationOptions) {
        guard notificationOptions != options else { return }
        notificationOptions = options
        actions.onNotificationOptionsChanged(options)
    }

    func periodicEndpoint(for service: ServiceID) -> ProbeEndpoint? {
        let endpoints = DefaultProbeCatalog.endpoints(antigravityChannel: settings.antigravityChannel)
        if let endpointID = serviceWindows[service]?.endpointID,
           let endpoint = endpoints.first(where: { $0.id == endpointID && $0.serviceID == service }) {
            return endpoint
        }
        return endpoints.first { $0.serviceID == service && !$0.isAuxiliary }
    }
}

struct OfficialStatusJump: Equatable {
    let provider: StatusProviderID
    let componentID: String?
    private let requestID = UUID()

    var anchorID: String {
        componentID.map {
            StatusTargetRef.component(providerID: provider, productID: nil, componentID: $0).id
        } ?? provider.rawValue
    }
}
