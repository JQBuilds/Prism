import Foundation
import PrismCore
import PrismServiceStatus
import Testing

// MARK: - Aggregation test helpers

func pbAggregateState(_ states: [OfficialHealthState]) -> OfficialHealthState {
    let relevant = states.filter { $0 != .unsupportedSource }
    guard !states.isEmpty else { return .unknown }
    guard !relevant.isEmpty else { return .unsupportedSource }
    let faults = relevant.filter { $0.severityRank >= OfficialHealthState.underMaintenance.severityRank }
    if let worst = faults.max(by: { $0.severityRank < $1.severityRank }) { return worst }
    if relevant.contains(where: { $0 == .unknown || $0 == .unavailable }) { return .unknown }
    if relevant.contains(.noActiveIncident) { return .noActiveIncident }
    if relevant.allSatisfy({ $0 == .operational }) { return .operational }
    return .unknown
}

func pbAggComponent(
    id: String,
    name: String? = nil,
    providerID: StatusProviderID = .openai,
    groupID: String = "test.group",
    state: OfficialHealthState = .operational,
    isLeaf: Bool = true,
    isPersonal: Bool = false,
    sourceKind: StatusSourceKind = .officialStatuspageJSON,
    parentGroupComponentID: String? = nil
) -> ServiceComponent {
    ServiceComponent(
        id: id,
        providerID: providerID,
        groupID: groupID,
        displayName: name ?? id,
        officialName: name ?? id,
        currentStatus: state,
        dataSource: isPersonal ? .unsupported : sourceKind,
        isLeaf: isLeaf,
        parentGroupComponentID: parentGroupComponentID,
        isPersonalScopeUnavailable: isPersonal
    )
}

func pbAggSnapshot(
    providerID: StatusProviderID = .openai,
    components: [ServiceComponent],
    groupID: String = "test.group",
    groupName: String = "Test Group",
    overallStatus: OfficialHealthState? = nil,
    freshness: StatusFreshness = .fresh,
    lastValidatedAt: Date?,
    lastFailureSummary: String? = nil,
    activeIncidents: [ServiceIncident] = [],
    sourceKind: StatusSourceKind = .officialStatuspageJSON,
    sourceConfidence: StatusSourceConfidence = .componentLevelVerified
) -> StatusProviderSnapshot {
    let states = components.map(\.currentStatus)
    let aggregate = overallStatus ?? pbAggregateState(states)
    let counts = pbAggCounts(states)
    let group = ServiceProductGroup(
        id: groupID,
        providerID: providerID,
        displayName: groupName,
        components: components,
        aggregateStatus: pbAggregateState(states),
        operationalCount: counts.operational,
        noActiveIncidentCount: counts.noActive,
        affectedCount: counts.affected,
        unknownCount: counts.unknown,
        unsupportedCount: counts.unsupported
    )
    return StatusProviderSnapshot(
        id: providerID,
        displayName: providerID.displayName,
        officialURL: providerID.officialURL,
        statusSource: sourceKind,
        sourceConfidence: sourceConfidence,
        overallStatus: aggregate,
        officialReportedOverallStatus: aggregate == .unsupportedSource ? nil : aggregate,
        productGroups: [group],
        activeIncidents: activeIncidents,
        lastSuccessfulFetch: lastValidatedAt,
        lastValidatedAt: lastValidatedAt,
        lastAttemptAt: lastValidatedAt,
        lastFailureSummary: lastFailureSummary,
        freshness: freshness
    )
}

func pbAggCounts(_ states: [OfficialHealthState]) -> (operational: Int, noActive: Int, affected: Int, unknown: Int, unsupported: Int) {
    var operational = 0
    var noActive = 0
    var affected = 0
    var unknown = 0
    var unsupported = 0
    for state in states {
        switch state {
        case .operational: operational += 1
        case .noActiveIncident: noActive += 1
        case .underMaintenance, .degradedPerformance, .partialOutage, .majorOutage: affected += 1
        case .unsupportedSource: unsupported += 1
        case .unknown, .unavailable: unknown += 1
        }
    }
    return (operational, noActive, affected, unknown, unsupported)
}

func pbAggComponentTarget(_ providerID: StatusProviderID, _ componentID: String, productID: String? = nil, name: String? = nil) -> StatusTargetRef {
    .component(providerID: providerID, productID: productID, componentID: componentID, displayNameSnapshot: name)
}

func pbAggIncident(
    id: String,
    providerID: StatusProviderID = .openai,
    health: OfficialHealthState = .degradedPerformance,
    isInformational: Bool = false,
    affectedIDs: [String] = [],
    ambiguous: Bool = true,
    startedAt: Date,
    resolvedAt: Date? = nil,
    stage: IncidentLifecycleStage = .monitoring
) -> ServiceIncident {
    ServiceIncident(
        id: id,
        providerID: providerID,
        title: "Incident \(id)",
        summary: "summary",
        severity: .minor,
        lifecycleStage: stage,
        healthImpact: health,
        affectedComponentIDs: affectedIDs,
        hasAmbiguousGlobalScope: ambiguous,
        startedAt: startedAt,
        updatedAt: resolvedAt ?? startedAt,
        resolvedAt: resolvedAt,
        sourceKind: .officialStatuspageJSON,
        isInformational: isInformational
    )
}

// MARK: - Mixed health aggregation (C1.1-1 + TV-18/TV-19)

@Test func tv18_threeHealthyPlusUnknownIsPartialCoverage() {
    let now = pbDate("2026-12-14T12:00:00Z")
    let components = [
        pbAggComponent(id: "c1", name: "One", state: .operational),
        pbAggComponent(id: "c2", name: "Two", state: .operational),
        pbAggComponent(id: "c3", name: "Three", state: .operational),
        pbAggComponent(id: "c4", name: "Four", state: .unknown),
    ]
    let snapshot = pbAggSnapshot(components: components, overallStatus: .operational, lastValidatedAt: now)
    let targets = components.map { pbAggComponentTarget(.openai, $0.id, name: $0.officialName) }
    let aggregated = OfficialStatusAggregator().aggregate(targets: targets, snapshots: [.openai: snapshot], now: now)
    #expect(aggregated.health == .unknown)
    #expect(aggregated.hasPartialCoverage == true)
    #expect(aggregated.operationalCount == 3)
    #expect(aggregated.unknownCount == 1)
    #expect(aggregated.affectedCount == 0)
    #expect(aggregated.summaryText.contains("3 项正常，1 项状态未知"))
    #expect(aggregated.health != .operational)
    #expect(aggregated.health.indicator == .grayRing)

    // Incident-only mix with one unknown also stays partial coverage, not green ring.
    let eventComponents = [
        pbAggComponent(id: "g1", providerID: .googleGemini, state: .noActiveIncident),
        pbAggComponent(id: "g2", providerID: .googleGemini, state: .noActiveIncident),
        pbAggComponent(id: "g3", providerID: .googleGemini, state: .noActiveIncident),
        pbAggComponent(id: "g4", providerID: .googleGemini, state: .unknown),
    ]
    let eventSnapshot = pbAggSnapshot(
        providerID: .googleGemini, components: eventComponents,
        overallStatus: .noActiveIncident, lastValidatedAt: now,
        sourceKind: .officialGoogleDashboardJSON, sourceConfidence: .incidentFeedOnly
    )
    let eventTargets = eventComponents.map { pbAggComponentTarget(.googleGemini, $0.id) }
    let eventAggregated = OfficialStatusAggregator().aggregate(
        targets: eventTargets, snapshots: [.googleGemini: eventSnapshot], now: now
    )
    #expect(eventAggregated.health == .unknown)
    #expect(eventAggregated.hasPartialCoverage == true)
    #expect(eventAggregated.unknownCount == 1)
    #expect(eventAggregated.noActiveIncidentCount == 3)
    #expect(eventAggregated.health != .noActiveIncident)
}

@Test func tv19_faultOutranksUnknownCoverageGap() {
    let now = pbDate("2026-12-14T12:00:00Z")
    let components = [
        pbAggComponent(id: "major", state: .majorOutage),
        pbAggComponent(id: "ok1", state: .operational),
        pbAggComponent(id: "ok2", state: .operational),
        pbAggComponent(id: "unk", state: .unknown),
    ]
    let snapshot = pbAggSnapshot(components: components, overallStatus: .majorOutage, lastValidatedAt: now)
    let targets = components.map { pbAggComponentTarget(.openai, $0.id) }
    let aggregated = OfficialStatusAggregator().aggregate(targets: targets, snapshots: [.openai: snapshot], now: now)
    #expect(aggregated.health == .majorOutage)
    #expect(aggregated.affectedCount == 1)
    #expect(aggregated.operationalCount == 2)
    #expect(aggregated.unknownCount == 1)
    #expect(aggregated.hasPartialCoverage == true)
    #expect(aggregated.summaryText.contains("另有 1 项未知"))
    #expect(aggregated.health.indicator == .solidRed)

    func aggregateStates(_ states: [OfficialHealthState]) -> AggregatedOfficialStatus {
        let comps = states.enumerated().map { index, state in
            pbAggComponent(id: "c\(index)", state: state)
        }
        let snap = pbAggSnapshot(components: comps, overallStatus: states.max(by: { $0.severityRank < $1.severityRank }), lastValidatedAt: now)
        return OfficialStatusAggregator().aggregate(
            targets: comps.map { pbAggComponentTarget(.openai, $0.id) },
            snapshots: [.openai: snap], now: now
        )
    }
    #expect(aggregateStates([.degradedPerformance, .unknown]).health == .degradedPerformance)
    #expect(aggregateStates([.partialOutage, .unknown]).health == .partialOutage)
    #expect(aggregateStates([.underMaintenance, .unknown]).health == .underMaintenance)
    #expect(aggregateStates([.unknown]).health == .unknown)
    #expect(aggregateStates([.unknown]).hasPartialCoverage == true)
}

@Test func mixedHealthyOperationalAndEventOnlySourcesNeverUpgradeToSolidGreen() {
    let now = pbDate("2026-12-14T12:00:00Z")
    let openAI = pbAggSnapshot(components: [pbAggComponent(id: "openai-1", state: .operational)], lastValidatedAt: now)
    let claude = pbAggSnapshot(providerID: .anthropic, components: [pbAggComponent(id: "claude-1", providerID: .anthropic, state: .operational)], lastValidatedAt: now)
    let gemini = pbAggSnapshot(
        providerID: .googleGemini,
        components: [pbAggComponent(id: "gemini-1", providerID: .googleGemini, state: .noActiveIncident)],
        overallStatus: .noActiveIncident, lastValidatedAt: now,
        sourceKind: .officialGoogleDashboardJSON, sourceConfidence: .incidentFeedOnly
    )
    let snapshots: [StatusProviderID: StatusProviderSnapshot] = [
        .openai: openAI, .anthropic: claude, .googleGemini: gemini,
    ]
    let targets: [StatusTargetRef] = [.provider(.openai), .provider(.anthropic), .provider(.googleGemini)]
    let aggregated = OfficialStatusAggregator().aggregate(targets: targets, snapshots: snapshots, now: now)
    #expect(aggregated.health == .noActiveIncident)
    #expect(aggregated.health.indicator == .greenRing)
    #expect(aggregated.operationalCount == 2)
    #expect(aggregated.noActiveIncidentCount == 1)
    #expect(aggregated.unknownCount == 0)
    #expect(aggregated.hasPartialCoverage == false)

    // All operational sources → solid green, not ring.
    let allOperational = OfficialStatusAggregator().aggregate(
        targets: [.provider(.openai), .provider(.anthropic)],
        snapshots: [.openai: openAI, .anthropic: claude], now: now
    )
    #expect(allOperational.health == .operational)
    #expect(allOperational.health.indicator == .solidGreen)
    #expect(allOperational.hasPartialCoverage == false)

    // All event-only sources with no incident → green ring.
    let allEvent = OfficialStatusAggregator().aggregate(
        targets: [.provider(.googleGemini)],
        snapshots: [.googleGemini: gemini], now: now
    )
    #expect(allEvent.health == .noActiveIncident)
    #expect(allEvent.health.indicator == .greenRing)
}

@Test func unsupportedPersonalAntigravityCountsSeparatelyAndDoesNotGrayOtherServices() {
    let now = pbDate("2026-12-14T12:00:00Z")
    let openAI = pbAggSnapshot(components: [pbAggComponent(id: "o1", state: .operational)], lastValidatedAt: now)
    let claude = pbAggSnapshot(providerID: .anthropic, components: [pbAggComponent(id: "c1", providerID: .anthropic, state: .operational)], lastValidatedAt: now)
    let gemini = pbAggSnapshot(
        providerID: .googleGemini,
        components: [pbAggComponent(id: "g1", providerID: .googleGemini, state: .noActiveIncident)],
        overallStatus: .noActiveIncident, lastValidatedAt: now,
        sourceKind: .officialGoogleDashboardJSON, sourceConfidence: .incidentFeedOnly
    )
    let personal = pbAggComponent(
        id: GoogleStatusAdapter.personalComponentID,
        name: "Google Antigravity（个人版）",
        providerID: .googleAntigravity,
        groupID: "google.antigravity.personal",
        state: .unsupportedSource,
        isPersonal: true,
        sourceKind: .unsupported
    )
    let enterprise = pbAggComponent(
        id: "hZpxrZf6wIdajCN6y30V",
        name: "Google Antigravity for enterprises",
        providerID: .googleAntigravity,
        groupID: "google.antigravity.enterprise",
        state: .noActiveIncident,
        sourceKind: .officialGoogleDashboardJSON
    )
    let antigravitySnapshot = StatusProviderSnapshot(
        id: .googleAntigravity,
        displayName: StatusProviderID.googleAntigravity.displayName,
        officialURL: StatusProviderID.googleAntigravity.officialURL,
        statusSource: .officialGoogleDashboardJSON,
        sourceConfidence: .mixedWithEnterpriseOrDependencies,
        overallStatus: .noActiveIncident,
        officialReportedOverallStatus: nil,
        productGroups: [
            ServiceProductGroup(
                id: "google.antigravity.personal", providerID: .googleAntigravity,
                displayName: "Google Antigravity 个人版", components: [personal],
                aggregateStatus: .unsupportedSource, unsupportedCount: 1
            ),
            ServiceProductGroup(
                id: "google.antigravity.enterprise", providerID: .googleAntigravity,
                displayName: "Google Antigravity 企业版", components: [enterprise],
                aggregateStatus: .noActiveIncident, noActiveIncidentCount: 1
            ),
        ],
        lastSuccessfulFetch: now, lastValidatedAt: now, lastAttemptAt: now,
        freshness: .fresh
    )
    let snapshots: [StatusProviderID: StatusProviderSnapshot] = [
        .openai: openAI, .anthropic: claude, .googleGemini: gemini, .googleAntigravity: antigravitySnapshot,
    ]
    let targets: [StatusTargetRef] = [
        .provider(.openai),
        .provider(.anthropic),
        .provider(.googleGemini),
        .component(providerID: .googleAntigravity, productID: nil, componentID: GoogleStatusAdapter.personalComponentID),
    ]
    let aggregated = OfficialStatusAggregator().aggregate(targets: targets, snapshots: snapshots, now: now)
    #expect(aggregated.unsupportedCount == 1)
    #expect(aggregated.unknownCount == 0)
    #expect(aggregated.operationalCount == 2)
    #expect(aggregated.noActiveIncidentCount == 1)
    #expect(aggregated.affectedCount == 0)
    #expect(aggregated.hasPartialCoverage == false)
    #expect(aggregated.health == .noActiveIncident)
    #expect(aggregated.health != .unknown)
    #expect(aggregated.health.indicator == .greenRing)
    // Default personal matrix cell is gray, enterprise is explicit.
    #expect(personal.currentStatus == .unsupportedSource)
    #expect(personal.currentStatus.indicator == .grayRing)
    #expect(enterprise.currentStatus == .noActiveIncident)

    // Explicit enterprise target alone keeps event-only semantics.
    let enterpriseOnly = OfficialStatusAggregator().aggregate(
        targets: [.product(providerID: .googleAntigravity, productID: "hZpxrZf6wIdajCN6y30V")],
        snapshots: snapshots, now: now
    )
    #expect(enterpriseOnly.health == .noActiveIncident)
    #expect(enterpriseOnly.noActiveIncidentCount == 1)
    #expect(enterpriseOnly.unsupportedCount == 0)
    #expect(enterpriseOnly.health.indicator == .greenRing)
}

// MARK: - Freshness and source failure

@Test func staleOrFailedSnapshotWithholdsLiveHealthWhileDetailStaysCached() {
    let now = pbDate("2026-12-14T12:00:00Z")
    let staleValidation = now.addingTimeInterval(-16 * 60)
    let cachedOperational = pbAggSnapshot(
        components: [pbAggComponent(id: "c1", state: .operational)],
        overallStatus: .operational, lastValidatedAt: staleValidation
    )
    #expect(cachedOperational.liveHealth(at: now) == .unknown)
    let aggregated = OfficialStatusAggregator().aggregate(
        targets: [.provider(.openai)], snapshots: [.openai: cachedOperational], now: now
    )
    #expect(aggregated.health == .unknown)
    #expect(aggregated.hasPartialCoverage == true)
    #expect(aggregated.unknownCount == 1)
    #expect(aggregated.freshness == .stale)
    #expect(aggregated.health != .operational)

    // Source failure marker also withholds cached live health.
    let failed = pbAggSnapshot(
        components: [pbAggComponent(id: "c1", state: .operational)],
        overallStatus: .operational, lastValidatedAt: now, lastFailureSummary: "HTTP 503"
    )
    let failedAggregated = OfficialStatusAggregator().aggregate(
        targets: [.provider(.openai)], snapshots: [.openai: failed], now: now
    )
    #expect(failedAggregated.health == .unknown)
    #expect(failedAggregated.freshness == .stale)
    #expect(failedAggregated.hasPartialCoverage == true)

    // Stale cached red is also withheld as unknown (failure is not reported as outage).
    let staleOutage = pbAggSnapshot(
        components: [pbAggComponent(id: "c1", state: .majorOutage)],
        overallStatus: .majorOutage, lastValidatedAt: staleValidation
    )
    let staleOutageAggregated = OfficialStatusAggregator().aggregate(
        targets: [.provider(.openai)], snapshots: [.openai: staleOutage], now: now
    )
    #expect(staleOutageAggregated.health == .unknown)
    #expect(staleOutageAggregated.freshness == .stale)

    // Freshness threshold boundary: exactly 15 minutes remains fresh; 15m+1s is stale.
    let exactFresh = pbAggSnapshot(
        components: [pbAggComponent(id: "c1", state: .operational)],
        overallStatus: .operational, lastValidatedAt: now.addingTimeInterval(-15 * 60)
    )
    let exactFreshAggregated = OfficialStatusAggregator().aggregate(
        targets: [.provider(.openai)], snapshots: [.openai: exactFresh], now: now
    )
    #expect(exactFreshAggregated.health == .operational)
    #expect(exactFreshAggregated.freshness == .fresh)
    let justStale = pbAggSnapshot(
        components: [pbAggComponent(id: "c1", state: .operational)],
        overallStatus: .operational, lastValidatedAt: now.addingTimeInterval(-(15 * 60 + 1))
    )
    let justStaleAggregated = OfficialStatusAggregator().aggregate(
        targets: [.provider(.openai)], snapshots: [.openai: justStale], now: now
    )
    #expect(justStaleAggregated.health == .unknown)
    #expect(justStaleAggregated.freshness == .stale)

    // cachedOffline and neverFetched aggregate freshness.
    let offline = pbAggSnapshot(
        components: [pbAggComponent(id: "c1", state: .operational)],
        overallStatus: .operational, freshness: .cachedOffline,
        lastValidatedAt: staleValidation
    )
    let offlineAggregated = OfficialStatusAggregator().aggregate(
        targets: [.provider(.openai)], snapshots: [.openai: offline], now: now
    )
    #expect(offlineAggregated.health == .unknown)
    #expect(offlineAggregated.freshness == .cachedOffline)
    let never = pbAggSnapshot(
        components: [pbAggComponent(id: "c1", state: .unknown)],
        overallStatus: .unknown, freshness: .neverFetched, lastValidatedAt: nil
    )
    let neverAggregated = OfficialStatusAggregator().aggregate(
        targets: [.provider(.openai)], snapshots: [.openai: never], now: now
    )
    #expect(neverAggregated.freshness == .neverFetched)
    #expect(neverAggregated.health == .unknown)
}

// MARK: - Component-level isolation, ambiguity, missing targets

@Test func componentTargetChatGPTWorkIsUnaffectedByImageGenerationOutage() {
    let now = pbDate("2026-12-14T12:00:00Z")
    let workID = "01KX45G1SH21AX5DT93D4HMF0P"
    let imageID = "01JQ7EKW990MSPSWVXC7VPV2ZJ"
    let components = [
        pbAggComponent(id: workID, name: "ChatGPT Work", groupID: "openai.chatgpt", state: .operational),
        pbAggComponent(id: imageID, name: "Image Generation", groupID: "openai.chatgpt", state: .majorOutage),
    ]
    let snapshot = pbAggSnapshot(
        components: components, groupID: "openai.chatgpt", groupName: "ChatGPT",
        overallStatus: .majorOutage, lastValidatedAt: now
    )
    let workTarget = pbAggComponentTarget(.openai, workID, productID: "openai.chatgpt", name: "ChatGPT Work")
    let workAggregated = OfficialStatusAggregator().aggregate(
        targets: [workTarget], snapshots: [.openai: snapshot], now: now
    )
    #expect(workAggregated.health == .operational)
    #expect(workAggregated.affectedCount == 0)
    #expect(workAggregated.unknownCount == 0)
    #expect(workAggregated.operationalCount == 1)
    #expect(workAggregated.hasPartialCoverage == false)
    #expect(workAggregated.health.indicator == .solidGreen)

    // Watching the whole provider still sees the Image Generation outage.
    let providerAggregated = OfficialStatusAggregator().aggregate(
        targets: [.provider(.openai)], snapshots: [.openai: snapshot], now: now
    )
    #expect(providerAggregated.health == .majorOutage)
    #expect(providerAggregated.affectedCount == 1)

    // But if ChatGPT Work itself is faulty, the focused target reports it.
    let workFaulty = pbAggSnapshot(
        components: [
            pbAggComponent(id: workID, name: "ChatGPT Work", groupID: "openai.chatgpt", state: .degradedPerformance),
            pbAggComponent(id: imageID, name: "Image Generation", groupID: "openai.chatgpt", state: .operational),
        ],
        groupID: "openai.chatgpt", groupName: "ChatGPT",
        overallStatus: .degradedPerformance, lastValidatedAt: now
    )
    let faultyWorkAggregated = OfficialStatusAggregator().aggregate(
        targets: [workTarget], snapshots: [.openai: workFaulty], now: now
    )
    #expect(faultyWorkAggregated.health == .degradedPerformance)
    #expect(faultyWorkAggregated.affectedCount == 1)
}

@Test func ambiguousGlobalIncidentSurfacesWarningWithoutMisattributingComponent() {
    let now = pbDate("2026-12-14T12:00:00Z")
    let workID = "01KX45G1SH21AX5DT93D4HMF0P"
    let incident = pbAggIncident(
        id: "ambiguous-1", providerID: .openai,
        health: .degradedPerformance, affectedIDs: [], ambiguous: true,
        startedAt: now.addingTimeInterval(-600)
    )
    let snapshot = pbAggSnapshot(
        components: [pbAggComponent(id: workID, name: "ChatGPT Work", groupID: "openai.chatgpt", state: .operational)],
        groupID: "openai.chatgpt", groupName: "ChatGPT",
        overallStatus: .degradedPerformance, lastValidatedAt: now,
        activeIncidents: [incident]
    )
    let providerAggregated = OfficialStatusAggregator().aggregate(
        targets: [.provider(.openai)], snapshots: [.openai: snapshot], now: now
    )
    #expect(providerAggregated.health == .degradedPerformance)
    #expect(providerAggregated.hasAmbiguousGlobalIncident == true)
    #expect(providerAggregated.activeIncidentCount == 1)

    let componentAggregated = OfficialStatusAggregator().aggregate(
        targets: [pbAggComponentTarget(.openai, workID)],
        snapshots: [.openai: snapshot], now: now
    )
    // Component attribution requires a matching ID, but the scope warning is carried.
    #expect(componentAggregated.health == .operational)
    #expect(componentAggregated.hasAmbiguousGlobalIncident == true)
    #expect(componentAggregated.activeIncidentCount == 1)

    // Informational active notice is surfaced separately.
    let infoIncident = pbAggIncident(
        id: "info-1", providerID: .openai, health: .underMaintenance, isInformational: true,
        affectedIDs: [workID], ambiguous: false, startedAt: now.addingTimeInterval(-300)
    )
    let infoSnapshot = pbAggSnapshot(
        components: [pbAggComponent(id: workID, name: "ChatGPT Work", groupID: "openai.chatgpt", state: .underMaintenance)],
        overallStatus: .underMaintenance, lastValidatedAt: now, activeIncidents: [infoIncident]
    )
    let infoAggregated = OfficialStatusAggregator().aggregate(
        targets: [.provider(.openai)], snapshots: [.openai: infoSnapshot], now: now
    )
    #expect(infoAggregated.health == .underMaintenance)
    #expect(infoAggregated.hasInformationalNotice == true)
    #expect(infoAggregated.hasAmbiguousGlobalIncident == false)
}

@Test func missingComponentIsReportedAndNeverSilentlyReplaced() {
    let now = pbDate("2026-12-14T12:00:00Z")
    let snapshot = pbAggSnapshot(
        components: [
            pbAggComponent(id: "01KX45G1SH21AX5DT93D4HMF0P", name: "ChatGPT Work", groupID: "openai.chatgpt", state: .operational),
            pbAggComponent(id: "01JQ7EKW990MSPSWVXC7VPV2ZJ", name: "Image Generation", groupID: "openai.chatgpt", state: .degradedPerformance),
        ],
        overallStatus: .degradedPerformance, lastValidatedAt: now
    )
    let missingTarget = pbAggComponentTarget(.openai, "01REMOVEDCOMPONENT0000000000", productID: "openai.chatgpt")
    let aggregated = OfficialStatusAggregator().aggregate(
        targets: [missingTarget], snapshots: [.openai: snapshot], now: now
    )
    #expect(aggregated.missingTargetIDs == [missingTarget.id])
    #expect(aggregated.unknownCount == 1)
    #expect(aggregated.affectedCount == 0)
    #expect(aggregated.operationalCount == 0)
    #expect(aggregated.hasPartialCoverage == true)
    #expect(aggregated.health == .unknown)

    // Missing product target is also reported, not substituted with a sibling component.
    let missingProduct = StatusTargetRef.product(providerID: .openai, productID: "01MISSINGPRODUCT00000000000")
    let productAggregated = OfficialStatusAggregator().aggregate(
        targets: [missingProduct], snapshots: [.openai: snapshot], now: now
    )
    #expect(productAggregated.missingTargetIDs == [missingProduct.id])
    #expect(productAggregated.health == .unknown)

    // Missing provider snapshot is reported as never fetched.
    let absentProvider = OfficialStatusAggregator().aggregate(
        targets: [.provider(.anthropic)], snapshots: [.openai: snapshot], now: now
    )
    #expect(absentProvider.missingTargetIDs == [StatusTargetRef.provider(.anthropic).id])
    #expect(absentProvider.health == .unknown)
    #expect(absentProvider.freshness == .neverFetched)
    #expect(absentProvider.hasPartialCoverage == true)
}

// MARK: - Search / filter helper

@Test func keywordSearchFindsWorkDotsAndCodex() {
    let workID = "01KX45G1SH21AX5DT93D4HMF0P"
    let dotsID = "01M3Q6NERHVE2WPPAQRHBAC6XB"
    let conversationsID = "01JMXBNJXGV1T5GT2M9XA83XNG"
    let codexWebID = "01JVCV8YSWZFRSM1G5CVP253SK"
    let codexAPID = "01KMP3KP5MGE23B80K1EK4S8PV"
    let codexDesktopID = "01KMKFAMWKQ81YWSE1Z18R6VHR"
    let chatGPTGroup = ServiceProductGroup(
        id: "openai.chatgpt", providerID: .openai, displayName: "ChatGPT",
        components: [
            pbAggComponent(id: conversationsID, name: "Conversations", groupID: "openai.chatgpt", state: .operational),
            pbAggComponent(id: workID, name: "ChatGPT Work", groupID: "openai.chatgpt", state: .degradedPerformance),
            pbAggComponent(id: dotsID, name: "Dots", groupID: "openai.chatgpt", state: .degradedPerformance),
            pbAggComponent(id: codexDesktopID, name: "Codex in ChatGPT Desktop", groupID: "openai.chatgpt", state: .operational),
        ],
        aggregateStatus: .degradedPerformance, affectedCount: 2
    )
    let codexGroup = ServiceProductGroup(
        id: "openai.codex", providerID: .openai, displayName: "Codex",
        components: [
            pbAggComponent(id: codexWebID, name: "Codex on Web", groupID: "openai.codex", state: .degradedPerformance),
            pbAggComponent(id: codexAPID, name: "Codex API", groupID: "openai.codex", state: .operational),
        ],
        aggregateStatus: .degradedPerformance, affectedCount: 1
    )
    let openAISnapshot = StatusProviderSnapshot(
        id: .openai, displayName: "OpenAI", officialURL: StatusProviderID.openai.officialURL,
        statusSource: .officialStatuspageJSON, sourceConfidence: .componentLevelVerified,
        overallStatus: .degradedPerformance,
        productGroups: [chatGPTGroup, codexGroup],
        freshness: .fresh
    )
    // Claude snapshot with "Cowork" to verify "Work" does not match "Cowork".
    let coworkGroup = ServiceProductGroup(
        id: "anthropic.root", providerID: .anthropic, displayName: "Claude",
        components: [
            pbAggComponent(
                id: "bpp5gb3hpjcl", name: "Claude Cowork", providerID: .anthropic,
                groupID: "anthropic.root", state: .operational, sourceKind: .officialStatuspageJSON
            ),
        ],
        aggregateStatus: .operational
    )
    let claudeSnapshot = StatusProviderSnapshot(
        id: .anthropic, displayName: "Claude", officialURL: StatusProviderID.anthropic.officialURL,
        statusSource: .officialStatuspageJSON, sourceConfidence: .componentLevelVerified,
        overallStatus: .operational, productGroups: [coworkGroup], freshness: .fresh
    )
    let snapshots: [StatusProviderID: StatusProviderSnapshot] = [
        .openai: openAISnapshot, .anthropic: claudeSnapshot,
    ]
    let aggregator = OfficialStatusAggregator()

    let workMatches = aggregator.searchComponents(matching: "Work", in: snapshots)
    #expect(workMatches.count == 1)
    #expect(workMatches.first?.providerID == .openai)
    #expect(workMatches.first?.groupDisplayName == "ChatGPT")
    #expect(workMatches.first?.component.id == workID)
    #expect(workMatches.first?.component.officialName == "ChatGPT Work")

    let dotsMatches = aggregator.searchComponents(matching: "Dots", in: snapshots)
    #expect(dotsMatches.map(\.component.id) == [dotsID])
    #expect(dotsMatches.first?.groupDisplayName == "ChatGPT")

    let codexMatches = aggregator.searchComponents(matching: "Codex", in: snapshots)
    #expect(Set(codexMatches.map(\.component.id)) == Set([codexDesktopID, codexWebID, codexAPID]))
    #expect(codexMatches.allSatisfy { $0.groupDisplayName == "ChatGPT" || $0.groupDisplayName == "Codex" })

    let multiToken = aggregator.searchComponents(matching: "ChatGPT Work", in: snapshots)
    #expect(multiToken.map(\.component.id) == [workID])
    #expect(aggregator.searchComponents(matching: "   ", in: snapshots).isEmpty)
    // Convenience aliases agree.
    #expect(aggregator.search(matching: "Dots", in: snapshots).map(\.component.id) == [dotsID])
    #expect(aggregator.filterComponents(matching: "Dots", in: snapshots).map(\.component.id) == [dotsID])
}

@Test func providerAndProductTargetsResolveExactStableIDs() {
    let now = pbDate("2026-12-14T12:00:00Z")
    let enterprise = pbAggComponent(
        id: "hZpxrZf6wIdajCN6y30V",
        name: "Google Antigravity for enterprises",
        providerID: .googleAntigravity,
        groupID: "google.antigravity.enterprise",
        state: .noActiveIncident,
        sourceKind: .officialGoogleDashboardJSON
    )
    let snapshot = pbAggSnapshot(
        providerID: .googleAntigravity,
        components: [enterprise],
        groupID: "google.antigravity.enterprise",
        groupName: "Google Antigravity 企业版",
        overallStatus: .noActiveIncident,
        lastValidatedAt: now,
        sourceKind: .officialGoogleDashboardJSON,
        sourceConfidence: .mixedWithEnterpriseOrDependencies
    )
    let aggregated = OfficialStatusAggregator().aggregate(
        targets: [StatusTargetRef.antigravityEnterprise],
        snapshots: [.googleAntigravity: snapshot],
        now: now
    )
    #expect(aggregated.health == .noActiveIncident)
    #expect(aggregated.missingTargetIDs.isEmpty)
    #expect(aggregated.hasPartialCoverage == false)
    #expect(aggregated.noActiveIncidentCount == 1)
}
