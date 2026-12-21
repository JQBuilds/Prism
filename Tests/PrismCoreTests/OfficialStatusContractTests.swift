import Foundation
import PrismCore
import Testing

@Test(arguments: [
    (MenuBarDisplayMode.iconOnly, true, false, false, MenuBarLatencyTarget.aggregate),
    (.latencyOnly, false, true, false, .aggregate),
    (.iconAndAggregate, true, true, true, .aggregate),
    (.iconAndChatGPT, true, true, true, .chatgpt),
    (.iconAndClaude, true, true, true, .claude),
    (.iconAndGemini, true, true, true, .gemini),
    (.iconAndAntigravity, true, true, true, .antigravity),
])
func legacySettingsMigrateLosslessly(
    mode: MenuBarDisplayMode, showLogo: Bool, showLatency: Bool, showStatus: Bool, target: MenuBarLatencyTarget
) throws {
    let fixture = Data("""
    {
      "menuBarDisplayMode":"\(mode.rawValue)",
      "launchAtLogin":true, "enabledServices":["claude"],
      "expandedProbeIntervalSeconds":19, "collapsedProbeIntervalSeconds":75,
      "energySavingProbeIntervalSeconds":150, "probeTimeoutSeconds":11,
      "isEnergySavingEnabled":true, "retentionPolicy":"thirtyDays",
      "notificationsEnabled":true, "notifyOnServiceFailure":false,
      "notifyOnProxyUnavailable":false, "notifyOnRecovery":false,
      "notifyOnNodeChange":true, "notifyOnRateLimit":true,
      "proxyDiscoveryPreference":"manualController",
      "manualControllerURL":"http://127.0.0.1:9090/",
      "manualProxyHost":"localhost", "manualProxyPort":7891,
      "antigravityChannel":"daily", "isICMPEnabled":true,
      "allowedICMPEntryHost":"entry.example.com", "appearancePreference":"dark"
    }
    """.utf8)
    let decoder = JSONDecoder()
    let settings = try decoder.decode(AppSettings.self, from: fixture)
    let configuration = settings.menuBarConfiguration
    #expect(configuration.showLogo == showLogo)
    #expect(configuration.showLatency == showLatency)
    #expect(configuration.showOfficialStatusIndicator == showStatus)
    #expect(configuration.latencyTarget == target)
    #expect(configuration.density == .compact)
    #expect(configuration.indicatorStyle == .singleDot)
    #expect(configuration.officialStatusScope == .followLatencyTarget)
    #expect(settings.officialStatusHistoryRange == .thirtyDays)
    #expect(settings.officialStatusRefreshEnabled)
    #expect(settings.officialNotificationSubscription == OfficialNotificationSubscription())

    let encoded = try JSONEncoder().encode(settings)
    let old = try #require(JSONSerialization.jsonObject(with: fixture) as? [String: Any])
    let upgraded = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    for (key, value) in old {
        #expect((upgraded[key] as? NSObject) == (value as? NSObject), "Legacy field \(key)")
    }
    #expect(try decoder.decode(AppSettings.self, from: encoded) == settings)
}

@Test func menuBarVisibilityAndTargetLimitsSurviveMutationAndDecoding() throws {
    var configuration = MenuBarConfiguration(showLogo: false, showLatency: false, showOfficialStatusIndicator: false)
    #expect(configuration.showLogo)
    configuration.showLogo = false
    #expect(configuration.showLogo)
    configuration.showOfficialStatusIndicator = true
    configuration.showLogo = false
    #expect(!configuration.showLogo)
    configuration.showOfficialStatusIndicator = false
    #expect(configuration.showLogo)

    let enterprise = StatusTargetRef.antigravityEnterprise
    configuration.matrixTargets = [.provider(.openai), .provider(.anthropic), .provider(.googleGemini), enterprise]
    #expect(configuration.matrixTargets.last == enterprise)
    configuration.multiDotTargets = MenuBarConfiguration.defaultTargets + [enterprise]
    #expect(configuration.multiDotTargets == MenuBarConfiguration.defaultTargets)

    let fixture = Data("""
    {"showLogo":false,"showLatency":false,"showOfficialStatusIndicator":false,"matrixTargets":[]}
    """.utf8)
    let decoded = try JSONDecoder().decode(MenuBarConfiguration.self, from: fixture)
    #expect(decoded.showLogo)
    #expect(decoded.matrixTargets == MenuBarConfiguration.defaultTargets)
}

@Test func officialTargetsAndLocalLatencySettingsRemainIndependent() throws {
    let work = StatusTargetRef.component(providerID: .openai, productID: "chatgpt", componentID: "fixture-work")
    let code = StatusTargetRef.component(providerID: .anthropic, productID: nil, componentID: "fixture-claude-code")
    let codex = StatusTargetRef.component(providerID: .openai, productID: "codex", componentID: "fixture-codex")
    var settings = AppSettings(
        enabledServices: [.claude],
        menuBarConfiguration: .init(latencyTarget: .claude, officialStatusScope: .component(work)),
        officialNotificationSubscription: .init(enabled: true, subscribedTargets: [code, codex])
    )
    settings.enabledServices = []
    #expect(settings.menuBarConfiguration.officialStatusScope == .component(work))
    #expect(settings.menuBarDisplayMode == .iconAndClaude)
    #expect(settings.officialNotificationSubscription.subscribedTargets == [code, codex])
    settings.menuBarDisplayMode = .iconAndGemini
    #expect(settings.menuBarConfiguration.latencyTarget == .gemini)
    #expect(settings.menuBarConfiguration.officialStatusScope == .component(work))
    #expect(settings.officialNotificationSubscription.subscribedTargets == [code, codex])
    #expect(try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings)) == settings)
}

@Test func unknownMenuBarEnumsFallBackWithoutResettingSettings() throws {
    let fixture = Data("""
    {
      "launchAtLogin":true, "menuBarDisplayMode":"futureMode", "officialStatusHistoryRange":45,
      "menuBarConfiguration":{"density":"futureDensity","latencyTarget":"claude"},
      "officialNotificationSubscription":{"enabled":true,"minimumHealthImpact":"futureImpact"}
    }
    """.utf8)
    let decoded = try JSONDecoder().decode(AppSettings.self, from: fixture)
    #expect(decoded.launchAtLogin)
    #expect(decoded.menuBarDisplayMode == .iconAndClaude)
    #expect(decoded.menuBarConfiguration.density == .compact)
    #expect(decoded.officialStatusHistoryRange == .thirtyDays)
    #expect(decoded.officialNotificationSubscription.enabled)
    #expect(decoded.officialNotificationSubscription.minimumHealthImpact == .degradedPerformance)
}

@Test func unknownEnumAndMenuBarFieldsFallBackIndividuallyWithoutResettingOtherSettings() throws {
    let fixture = Data("""
    {
      "launchAtLogin":true,
      "menuBarDisplayMode":"futureMode",
      "menuBarConfiguration":"broken",
      "retentionPolicy":"forever",
      "proxyDiscoveryPreference":"quantum",
      "antigravityChannel":"staging",
      "appearancePreference":"sepia",
      "officialStatusHistoryRange":45,
      "enabledServices":["claude"],
      "notificationsEnabled":true,
      "notifyOnRateLimit":true,
      "expandedProbeIntervalSeconds":19,
      "officialNotificationSubscription":"broken"
    }
    """.utf8)
    let decoded = try JSONDecoder().decode(AppSettings.self, from: fixture)
    #expect(decoded.launchAtLogin)
    #expect(decoded.menuBarDisplayMode == .iconAndAggregate)
    #expect(decoded.menuBarConfiguration == MenuBarConfiguration(legacyMode: .iconAndAggregate))
    #expect(decoded.retentionPolicy == .sevenDays)
    #expect(decoded.proxyDiscoveryPreference == .autoDiscover)
    #expect(decoded.antigravityChannel == .production)
    #expect(decoded.appearancePreference == .system)
    #expect(decoded.officialStatusHistoryRange == .thirtyDays)
    #expect(decoded.enabledServices == [.claude])
    #expect(decoded.notificationsEnabled)
    #expect(decoded.notifyOnRateLimit)
    #expect(decoded.expandedProbeIntervalSeconds == 19)
    #expect(decoded.officialNotificationSubscription == OfficialNotificationSubscription())
}

@Test func componentUptimeDefaultsToUnsupportedOfficialData() {
    let component = ServiceComponent(
        id: "fixture-component", providerID: .openai, groupID: "fixture-group",
        displayName: "Fixture", officialName: "Fixture", currentStatus: .noActiveIncident,
        dataSource: .officialStatuspageJSON
    )
    #expect(component.uptime30d == .unavailable(reason: .unsupported, coverageRatio: nil))
    #expect(component.uptime90d == .unavailable(reason: .unsupported, coverageRatio: nil))
}

@Test func officialHealthStatesHaveExplicitSeverityAndIndicators() {
    #expect(OfficialHealthState.allCases.sorted() == [
        .operational, .noActiveIncident, .unsupportedSource, .unknown, .unavailable,
        .underMaintenance, .degradedPerformance, .partialOutage, .majorOutage,
    ])
    #expect(OfficialHealthState.operational.indicator == .solidGreen)
    #expect(OfficialHealthState.noActiveIncident.indicator == .greenRing)
    for state in [OfficialHealthState.unknown, .unavailable, .unsupportedSource] {
        #expect(state != .operational)
        #expect(state.indicator == .grayRing)
    }
    #expect(!IncidentLifecycleStage.monitoring.isTerminal)
    #expect(IncidentLifecycleStage.resolved.isTerminal)
}

@Test func partialCoveragePreservesTheObservedOutageInHistory() throws {
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    let end = start.addingTimeInterval(86_400)
    let bucket = ServiceHistoryBucket(
        id: "fixture-day", dayStart: start, dayEnd: end, effectiveEnd: end,
        coverageState: .partial, observedHealth: .majorOutage, sourceMethod: .localObserved,
        incidentIDs: ["fixture-outage"], outageDurationSeconds: 3_600, observedDurationSeconds: 79_200
    )
    var decoded = try JSONDecoder().decode(ServiceHistoryBucket.self, from: JSONEncoder().encode(bucket))
    #expect(decoded == bucket)
    #expect(decoded.coverageState == .partial)
    #expect(decoded.observedHealth == .majorOutage)
    #expect(decoded.coveredFraction == 79_200.0 / 86_400.0)
    decoded.effectiveEnd = start
    #expect(decoded.coveredFraction == nil)
}

@Test func targetIdentifierSurvivesRenameAndRegrouping() throws {
    let original = StatusTargetRef.component(
        providerID: .openai, productID: "old-group", componentID: "fixture-id", displayNameSnapshot: "Old"
    )
    let moved = StatusTargetRef.component(
        providerID: .openai, productID: "new-group", componentID: "fixture-id", displayNameSnapshot: "New"
    )
    let sameName = StatusTargetRef.component(
        providerID: .openai, productID: "old-group", componentID: "another-id", displayNameSnapshot: "Old"
    )
    #expect(original.id == moved.id)
    #expect(original.id != sameName.id)
    #expect(try JSONDecoder().decode(StatusTargetRef.self, from: JSONEncoder().encode(original)) == original)
}

@Test func cachedSnapshotHealthExpiresFromValidationAndKeepsItsDetail() {
    let fetched = Date(timeIntervalSince1970: 1_800_000_000)
    let validated = fetched.addingTimeInterval(1_500)
    var snapshot = StatusProviderSnapshot(
        id: .anthropic, displayName: "Claude", officialURL: StatusProviderID.anthropic.officialURL,
        statusSource: .officialStatuspageJSON, sourceConfidence: .componentLevelVerified,
        overallStatus: .operational, lastSuccessfulFetch: fetched, lastValidatedAt: validated,
        freshness: .fresh, lastPayloadChangedAt: fetched
    )
    #expect(snapshot.liveHealth(at: validated.addingTimeInterval(900)) == .operational)
    #expect(snapshot.liveHealth(at: validated.addingTimeInterval(901)) == .unknown)
    snapshot.lastFailureSummary = "Source unavailable"
    #expect(snapshot.liveHealth(at: validated) == .unknown)
    #expect(snapshot.overallStatus == .operational)
}

@Test func officialObservationRecordsRoundTripWithoutLocalProbeState() throws {
    let time = Date(timeIntervalSince1970: 1_800_000_000)
    let records = [
        OfficialObservationEvent(
            timestamp: time,
            kind: .snapshot(providerID: .openai, componentStates: ["fixture-id": .majorOutage], sourceKind: .officialStatuspageJSON)
        ),
        OfficialObservationEvent(
            timestamp: time.addingTimeInterval(30), kind: .sessionBoundary(reason: .sourceError),
            boundaryProviderID: .openai
        ),
        OfficialObservationEvent(timestamp: time.addingTimeInterval(60), kind: .sessionBoundary(reason: .sleep)),
    ]
    let roundTrip = try JSONDecoder().decode([OfficialObservationEvent].self, from: JSONEncoder().encode(records))
    #expect(roundTrip == records)
}

@Test func legacySettingsWithoutInterfaceLanguageDefaultToSimplifiedChinese() throws {
    // v0.1.0 / 1.1.0 settings JSON never wrote an `interfaceLanguage` field.
    let fixture = Data("""
    {
      "menuBarDisplayMode":"iconAndClaude",
      "launchAtLogin":true,
      "enabledServices":["claude"],
      "appearancePreference":"dark"
    }
    """.utf8)
    let decoded = try JSONDecoder().decode(AppSettings.self, from: fixture)
    #expect(decoded.interfaceLanguage == .simplifiedChinese)
    #expect(decoded.launchAtLogin)
    #expect(decoded.enabledServices == [.claude])
    #expect(decoded.appearancePreference == .dark)

    // Unknown future values fall back to the same default without disturbing
    // any other setting.
    let unknown = Data("""
    { "launchAtLogin":true, "interfaceLanguage":"futureLanguage" }
    """.utf8)
    let fallback = try JSONDecoder().decode(AppSettings.self, from: unknown)
    #expect(fallback.interfaceLanguage == .simplifiedChinese)
    #expect(fallback.launchAtLogin)
}

@Test func interfaceLanguageRoundTripsThroughSettingsEncoding() throws {
    for preference in InterfaceLanguagePreference.allCases {
        var settings = AppSettings()
        settings.interfaceLanguage = preference
        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: data)
        #expect(decoded.interfaceLanguage == preference)
        #expect(decoded == settings)
    }
}
