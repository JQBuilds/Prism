import Darwin
import Foundation

public enum MenuBarDisplayMode: String, Sendable, Codable, CaseIterable {
    case iconOnly, iconAndAggregate, iconAndChatGPT, iconAndClaude, iconAndGemini
    case iconAndAntigravity, latencyOnly
}

public enum ChartTimeRange: String, Sendable, Codable, CaseIterable {
    case fiveMinutes, fifteenMinutes, oneHour, twentyFourHours

    public var duration: Duration {
        switch self {
        case .fiveMinutes: .seconds(300)
        case .fifteenMinutes: .seconds(900)
        case .oneHour: .seconds(3_600)
        case .twentyFourHours: .seconds(86_400)
        }
    }
}

public enum RetentionPolicy: String, Sendable, Codable, CaseIterable {
    case twentyFourHours, sevenDays, thirtyDays, disabled

    public var duration: Duration? {
        switch self {
        case .twentyFourHours: .seconds(86_400)
        case .sevenDays: .seconds(7 * 86_400)
        case .thirtyDays: .seconds(30 * 86_400)
        case .disabled: nil
        }
    }
}

public enum AppearancePreference: String, Sendable, Codable, CaseIterable {
    case system, light, dark
}

public enum InterfaceLanguagePreference: String, Sendable, Codable, CaseIterable {
    case system, simplifiedChinese, english
}

public enum ProxyDiscoveryPreference: String, Sendable, Codable {
    case autoDiscover, manualController, systemProxyOnly, manualProxyPort, observationOnly
}

public struct AppSettings: Sendable, Hashable, Codable {
    public var launchAtLogin: Bool
    /// Compatibility projection for the v0.1.0 settings and menu bar.
    public var menuBarDisplayMode: MenuBarDisplayMode {
        get { menuBarConfiguration.legacyMode }
        set { menuBarConfiguration.applyLegacyMode(newValue) }
    }
    public var menuBarConfiguration: MenuBarConfiguration
    public var officialNotificationSubscription: OfficialNotificationSubscription
    public var officialStatusRefreshEnabled: Bool
    public var officialStatusHistoryRange: StatusHistoryRange
    public var enabledServices: Set<ServiceID>
    public var expandedProbeIntervalSeconds: TimeInterval
    public var collapsedProbeIntervalSeconds: TimeInterval
    public var energySavingProbeIntervalSeconds: TimeInterval
    public var probeTimeoutSeconds: TimeInterval
    public var isEnergySavingEnabled: Bool
    public var retentionPolicy: RetentionPolicy
    public var notificationsEnabled: Bool
    public var notifyOnServiceFailure: Bool
    public var notifyOnProxyUnavailable: Bool
    public var notifyOnRecovery: Bool
    public var notifyOnNodeChange: Bool
    public var notifyOnRateLimit: Bool
    public var proxyDiscoveryPreference: ProxyDiscoveryPreference
    public var manualProxyHost: String?
    public var manualProxyPort: UInt16?
    public var antigravityChannel: AntigravityChannel
    public var isICMPEnabled: Bool
    public var allowedICMPEntryHost: String?
    public var icmpProbeMode: IcmpProbeMode
    /// Persisted consent to read the fixed local Clash Verge config (read-only)
    /// to resolve the active authorized entry. No raw public IP is persisted.
    public var icmpTrustLocalConfig: Bool
    public var appearancePreference: AppearancePreference
    public var interfaceLanguage: InterfaceLanguagePreference
    public var updateRepository: String?
    public var automaticallyCheckForUpdates: Bool

    private var validatedControllerURL: URL?

    /// HTTP(S) loopback origin with no embedded credentials. Store secrets in Keychain.
    public var manualControllerURL: URL? {
        get { validatedControllerURL }
        set { validatedControllerURL = Self.validatedManualControllerURL(newValue) }
    }

    /// Entry authorization still requires matching the observed upstream peer.
    public var authorizedICMPEntryHost: String? {
        guard isICMPEnabled, let host = allowedICMPEntryHost, !host.isEmpty else { return nil }
        return host
    }

    public init(
        launchAtLogin: Bool = false,
        menuBarDisplayMode: MenuBarDisplayMode = .iconAndAggregate,
        enabledServices: Set<ServiceID> = Set(ServiceID.allCases),
        expandedProbeIntervalSeconds: TimeInterval = 15,
        collapsedProbeIntervalSeconds: TimeInterval = 60,
        energySavingProbeIntervalSeconds: TimeInterval = 120,
        probeTimeoutSeconds: TimeInterval = 8,
        isEnergySavingEnabled: Bool = false,
        retentionPolicy: RetentionPolicy = .sevenDays,
        notificationsEnabled: Bool = false,
        notifyOnServiceFailure: Bool = true,
        notifyOnProxyUnavailable: Bool = true,
        notifyOnRecovery: Bool = true,
        notifyOnNodeChange: Bool = false,
        notifyOnRateLimit: Bool = false,
        proxyDiscoveryPreference: ProxyDiscoveryPreference = .autoDiscover,
        manualControllerURL: URL? = nil,
        manualProxyHost: String? = nil,
        manualProxyPort: UInt16? = nil,
        antigravityChannel: AntigravityChannel = .production,
        isICMPEnabled: Bool = false,
        allowedICMPEntryHost: String? = nil,
        icmpProbeMode: IcmpProbeMode = .automatic,
        icmpTrustLocalConfig: Bool = false,
        appearancePreference: AppearancePreference = .system,
        menuBarConfiguration: MenuBarConfiguration? = nil,
        officialNotificationSubscription: OfficialNotificationSubscription = .init(),
        officialStatusRefreshEnabled: Bool = true,
        officialStatusHistoryRange: StatusHistoryRange = .thirtyDays,
        interfaceLanguage: InterfaceLanguagePreference = .simplifiedChinese,
        updateRepository: String? = nil,
        automaticallyCheckForUpdates: Bool = true
    ) {
        self.launchAtLogin = launchAtLogin
        self.menuBarConfiguration = menuBarConfiguration ?? MenuBarConfiguration(legacyMode: menuBarDisplayMode)
        self.officialNotificationSubscription = officialNotificationSubscription
        self.officialStatusRefreshEnabled = officialStatusRefreshEnabled
        self.officialStatusHistoryRange = officialStatusHistoryRange
        self.enabledServices = enabledServices
        self.expandedProbeIntervalSeconds = expandedProbeIntervalSeconds
        self.collapsedProbeIntervalSeconds = collapsedProbeIntervalSeconds
        self.energySavingProbeIntervalSeconds = energySavingProbeIntervalSeconds
        self.probeTimeoutSeconds = probeTimeoutSeconds
        self.isEnergySavingEnabled = isEnergySavingEnabled
        self.retentionPolicy = retentionPolicy
        self.notificationsEnabled = notificationsEnabled
        self.notifyOnServiceFailure = notifyOnServiceFailure
        self.notifyOnProxyUnavailable = notifyOnProxyUnavailable
        self.notifyOnRecovery = notifyOnRecovery
        self.notifyOnNodeChange = notifyOnNodeChange
        self.notifyOnRateLimit = notifyOnRateLimit
        self.proxyDiscoveryPreference = proxyDiscoveryPreference
        self.manualProxyHost = manualProxyHost
        self.manualProxyPort = manualProxyPort
        self.antigravityChannel = antigravityChannel
        self.isICMPEnabled = isICMPEnabled
        self.allowedICMPEntryHost = allowedICMPEntryHost
        self.icmpProbeMode = icmpProbeMode
        self.icmpTrustLocalConfig = icmpTrustLocalConfig
        self.appearancePreference = appearancePreference
        self.interfaceLanguage = interfaceLanguage
        self.updateRepository = updateRepository
        self.automaticallyCheckForUpdates = automaticallyCheckForUpdates
        self.validatedControllerURL = Self.validatedManualControllerURL(manualControllerURL)
    }

    private enum CodingKeys: String, CodingKey {
        case launchAtLogin
        case menuBarDisplayMode
        case menuBarConfiguration
        case officialNotificationSubscription
        case officialStatusRefreshEnabled
        case officialStatusHistoryRange
        case enabledServices
        case expandedProbeIntervalSeconds
        case collapsedProbeIntervalSeconds
        case energySavingProbeIntervalSeconds
        case probeTimeoutSeconds
        case isEnergySavingEnabled
        case retentionPolicy
        case notificationsEnabled
        case notifyOnServiceFailure
        case notifyOnProxyUnavailable
        case notifyOnRecovery
        case notifyOnNodeChange
        case notifyOnRateLimit
        case proxyDiscoveryPreference
        case manualControllerURL
        case manualProxyHost
        case manualProxyPort
        case antigravityChannel
        case isICMPEnabled
        case allowedICMPEntryHost
        case icmpProbeMode
        case icmpTrustLocalConfig
        case appearancePreference
        case interfaceLanguage
        case updateRepository
        case automaticallyCheckForUpdates
    }

    public init(from decoder: any Decoder) throws {
        self.init()
        guard let values = try? decoder.container(keyedBy: CodingKeys.self) else { return }
        launchAtLogin = (try? values.decodeIfPresent(Bool.self, forKey: .launchAtLogin)) ?? launchAtLogin
        let legacyMode = (try? values.decodeIfPresent(MenuBarDisplayMode.self, forKey: .menuBarDisplayMode))
            ?? menuBarDisplayMode
        menuBarConfiguration = (try? values.decodeIfPresent(MenuBarConfiguration.self, forKey: .menuBarConfiguration))
            ?? MenuBarConfiguration(legacyMode: legacyMode)
        officialNotificationSubscription = (try? values.decodeIfPresent(
            OfficialNotificationSubscription.self, forKey: .officialNotificationSubscription
        )) ?? officialNotificationSubscription
        officialStatusRefreshEnabled = (try? values.decodeIfPresent(Bool.self, forKey: .officialStatusRefreshEnabled))
            ?? officialStatusRefreshEnabled
        officialStatusHistoryRange = (try? values.decodeIfPresent(StatusHistoryRange.self, forKey: .officialStatusHistoryRange))
            ?? officialStatusHistoryRange
        enabledServices = (try? values.decodeIfPresent(Set<ServiceID>.self, forKey: .enabledServices)) ?? enabledServices
        expandedProbeIntervalSeconds = (try? values.decodeIfPresent(TimeInterval.self, forKey: .expandedProbeIntervalSeconds)) ?? expandedProbeIntervalSeconds
        collapsedProbeIntervalSeconds = (try? values.decodeIfPresent(TimeInterval.self, forKey: .collapsedProbeIntervalSeconds)) ?? collapsedProbeIntervalSeconds
        energySavingProbeIntervalSeconds = (try? values.decodeIfPresent(TimeInterval.self, forKey: .energySavingProbeIntervalSeconds)) ?? energySavingProbeIntervalSeconds
        probeTimeoutSeconds = (try? values.decodeIfPresent(TimeInterval.self, forKey: .probeTimeoutSeconds)) ?? probeTimeoutSeconds
        isEnergySavingEnabled = (try? values.decodeIfPresent(Bool.self, forKey: .isEnergySavingEnabled)) ?? isEnergySavingEnabled
        retentionPolicy = (try? values.decodeIfPresent(RetentionPolicy.self, forKey: .retentionPolicy)) ?? retentionPolicy
        notificationsEnabled = (try? values.decodeIfPresent(Bool.self, forKey: .notificationsEnabled)) ?? notificationsEnabled
        notifyOnServiceFailure = (try? values.decodeIfPresent(Bool.self, forKey: .notifyOnServiceFailure)) ?? notifyOnServiceFailure
        notifyOnProxyUnavailable = (try? values.decodeIfPresent(Bool.self, forKey: .notifyOnProxyUnavailable)) ?? notifyOnProxyUnavailable
        notifyOnRecovery = (try? values.decodeIfPresent(Bool.self, forKey: .notifyOnRecovery)) ?? notifyOnRecovery
        notifyOnNodeChange = (try? values.decodeIfPresent(Bool.self, forKey: .notifyOnNodeChange)) ?? notifyOnNodeChange
        notifyOnRateLimit = (try? values.decodeIfPresent(Bool.self, forKey: .notifyOnRateLimit)) ?? notifyOnRateLimit
        proxyDiscoveryPreference = (try? values.decodeIfPresent(ProxyDiscoveryPreference.self, forKey: .proxyDiscoveryPreference))
            ?? proxyDiscoveryPreference
        manualControllerURL = try? values.decodeIfPresent(URL.self, forKey: .manualControllerURL)
        manualProxyHost = Self.persistableHost(try? values.decodeIfPresent(String.self, forKey: .manualProxyHost))
        manualProxyPort = try? values.decodeIfPresent(UInt16.self, forKey: .manualProxyPort)
        antigravityChannel = (try? values.decodeIfPresent(AntigravityChannel.self, forKey: .antigravityChannel))
            ?? antigravityChannel
        isICMPEnabled = (try? values.decodeIfPresent(Bool.self, forKey: .isICMPEnabled)) ?? isICMPEnabled
        allowedICMPEntryHost = Self.persistableHost(try? values.decodeIfPresent(String.self, forKey: .allowedICMPEntryHost))
        icmpProbeMode = (try? values.decodeIfPresent(IcmpProbeMode.self, forKey: .icmpProbeMode)) ?? icmpProbeMode
        icmpTrustLocalConfig = (try? values.decodeIfPresent(Bool.self, forKey: .icmpTrustLocalConfig)) ?? icmpTrustLocalConfig
        appearancePreference = (try? values.decodeIfPresent(AppearancePreference.self, forKey: .appearancePreference))
            ?? appearancePreference
        interfaceLanguage = (try? values.decodeIfPresent(
            InterfaceLanguagePreference.self, forKey: .interfaceLanguage
        )) ?? interfaceLanguage
        updateRepository = try? values.decodeIfPresent(String.self, forKey: .updateRepository)
        automaticallyCheckForUpdates = (try? values.decodeIfPresent(Bool.self, forKey: .automaticallyCheckForUpdates))
            ?? automaticallyCheckForUpdates
    }

    public func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(launchAtLogin, forKey: .launchAtLogin)
        try values.encode(menuBarDisplayMode, forKey: .menuBarDisplayMode)
        try values.encode(menuBarConfiguration, forKey: .menuBarConfiguration)
        try values.encode(officialNotificationSubscription, forKey: .officialNotificationSubscription)
        try values.encode(officialStatusRefreshEnabled, forKey: .officialStatusRefreshEnabled)
        try values.encode(officialStatusHistoryRange, forKey: .officialStatusHistoryRange)
        try values.encode(enabledServices, forKey: .enabledServices)
        try values.encode(expandedProbeIntervalSeconds, forKey: .expandedProbeIntervalSeconds)
        try values.encode(collapsedProbeIntervalSeconds, forKey: .collapsedProbeIntervalSeconds)
        try values.encode(energySavingProbeIntervalSeconds, forKey: .energySavingProbeIntervalSeconds)
        try values.encode(probeTimeoutSeconds, forKey: .probeTimeoutSeconds)
        try values.encode(isEnergySavingEnabled, forKey: .isEnergySavingEnabled)
        try values.encode(retentionPolicy, forKey: .retentionPolicy)
        try values.encode(notificationsEnabled, forKey: .notificationsEnabled)
        try values.encode(notifyOnServiceFailure, forKey: .notifyOnServiceFailure)
        try values.encode(notifyOnProxyUnavailable, forKey: .notifyOnProxyUnavailable)
        try values.encode(notifyOnRecovery, forKey: .notifyOnRecovery)
        try values.encode(notifyOnNodeChange, forKey: .notifyOnNodeChange)
        try values.encode(notifyOnRateLimit, forKey: .notifyOnRateLimit)
        try values.encode(proxyDiscoveryPreference, forKey: .proxyDiscoveryPreference)
        try values.encodeIfPresent(manualControllerURL, forKey: .manualControllerURL)
        try values.encodeIfPresent(Self.persistableHost(manualProxyHost), forKey: .manualProxyHost)
        try values.encodeIfPresent(manualProxyPort, forKey: .manualProxyPort)
        try values.encode(antigravityChannel, forKey: .antigravityChannel)
        try values.encode(isICMPEnabled, forKey: .isICMPEnabled)
        try values.encodeIfPresent(Self.persistableHost(allowedICMPEntryHost), forKey: .allowedICMPEntryHost)
        try values.encode(icmpProbeMode, forKey: .icmpProbeMode)
        try values.encode(icmpTrustLocalConfig, forKey: .icmpTrustLocalConfig)
        try values.encode(appearancePreference, forKey: .appearancePreference)
        try values.encode(interfaceLanguage, forKey: .interfaceLanguage)
        try values.encodeIfPresent(updateRepository, forKey: .updateRepository)
        try values.encode(automaticallyCheckForUpdates, forKey: .automaticallyCheckForUpdates)
    }

    private static func validatedManualControllerURL(_ url: URL?) -> URL? {
        guard let url, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              parts.path.isEmpty || parts.path == "/",
              parts.port.map({ (1...65_535).contains($0) }) ?? true,
              let host = parts.host,
              isLoopback(host)
        else { return nil }
        return url
    }

    private static func isLoopback(_ host: String) -> Bool {
        let literal = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if literal.lowercased() == "localhost" { return true }
        var ipv4 = in_addr()
        if literal.withCString({ inet_pton(AF_INET, $0, &ipv4) == 1 }) {
            return UInt32(bigEndian: ipv4.s_addr) >> 24 == 127
        }
        var ipv6 = in6_addr()
        guard literal.withCString({ inet_pton(AF_INET6, $0, &ipv6) == 1 }) else { return false }
        return withUnsafeBytes(of: &ipv6) { $0.prefix(15).allSatisfy { $0 == 0 } && $0.last == 1 }
    }

    /// Persist DNS names, loopback and local IPv4 configuration. Routable IP
    /// literals can be used for this session and are omitted from saved settings.
    private static func persistableHost(_ value: String?) -> String? {
        guard let value else { return nil }
        if isLoopback(value) { return value }
        var ipv4 = in_addr()
        if value.withCString({ inet_pton(AF_INET, $0, &ipv4) == 1 }) {
            let address = UInt32(bigEndian: ipv4.s_addr)
            if address >> 24 == 10 || address >> 20 == 0xAC1 || address >> 16 == 0xC0A8 {
                return value
            }
            return nil
        }
        // The final dot is allowed. Require a DNS label so alternate numeric
        // encodings of an IPv4 address cannot bypass the literal-address policy.
        guard value.wholeMatch(of: #/[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*\.?/#) != nil,
              value.split(separator: ".").last?.first?.isLetter == true,
              PrivacySanitizer.redact(value) == value
        else { return nil }
        return value
    }
}
