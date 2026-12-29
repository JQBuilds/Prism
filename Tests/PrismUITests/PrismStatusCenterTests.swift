import AppKit
import Foundation
import PrismCore
import PrismMetrics
import Testing
@testable import PrismUI

private func menuSummary(
    _ latency: Double?, alert: MenuBarAlertLevel = .normal, enabled: Bool = true
) -> MenuBarSummary {
    let lines = enabled ? ServiceID.allCases.map {
        MenuBarServiceLine(serviceID: $0, latencyMs: latency,
                          category: alert == .offline ? .localOffline : nil, isAbnormal: alert != .normal,
                          reason: nil, consecutiveFailureCount: 0, isAwaitingFirstSample: latency == nil)
    } : []
    return MenuBarSummary(
        aggregateLatencyMs: latency, contributingServiceCount: latency == nil ? 0 : lines.count,
        enabledServiceCount: lines.count, alertLevel: alert, lines: lines, compactText: "",
        tooltipText: "local tooltip", accessibilityDescription: "local accessibility"
    )
}

@MainActor
@Test func menuBarLayoutMeasuresAllCombinationsWithoutClipping() {
    let modes: [(String, Bool, Bool, Bool, MenuBarIndicatorStyle, Int, ClosedRange<CGFloat>?)] = [
        ("Logo", true, false, false, .singleDot, 0, 22...28),
        ("Latency", false, true, false, .singleDot, 0, 42...60),
        ("Logo + latency", true, true, false, .singleDot, 0, 64...78),
        ("Logo + light", true, false, true, .singleDot, 1, nil),
        ("Logo + latency + light", true, true, true, .singleDot, 1, 70...84),
        ("Logo + latency + horizontal", true, true, true, .multiDot, 4, nil),
        ("Logo + latency + matrix", true, true, true, .matrix2x2, 4, 76...92),
        ("Official light", false, false, true, .singleDot, 1, nil),
        ("Latency + matrix", false, true, true, .matrix2x2, 2, nil),
    ]
    let cases: [(Double?, MenuBarAlertLevel, Bool, Bool)] = [
        (9, .normal, false, true), (99, .normal, false, true), (100, .normal, false, true),
        (189, .normal, false, true), (190, .normal, false, true), (389, .normal, false, true),
        (999, .normal, false, true), (1000, .normal, false, true), (9999, .normal, false, true),
        (10_000, .normal, false, true), (Double.greatestFiniteMagnitude, .normal, false, true),
        (nil, .normal, false, true), (-4, .normal, false, true), (.infinity, .normal, false, true),
        (900, .normal, true, true), (nil, .offline, false, true), (389, .warning, false, true),
        (nil, .critical, false, true), (nil, .normal, false, false),
    ]
    let status = AggregatedOfficialStatus(health: .noActiveIncident, freshness: .fresh)
    let readings = [OfficialHealthState.operational, .noActiveIncident, .majorOutage, .unsupportedSource]
    for (name, logo, latency, official, style, count, threeDigitWidth) in modes {
        for density in MenuBarDensity.allCases {
            let configuration = MenuBarConfiguration(showLogo: logo, showLatency: latency,
                                                     showOfficialStatusIndicator: official, density: density, indicatorStyle: style)
            let dots = readings.prefix(count).map { MenuBarIndicatorDotModel(label: "Status", health: $0) }
            var measured: [Int: CGFloat] = [:]
            for language: PrismLanguage in [.simplifiedChinese, .english] {
                for (value, alert, paused, enabled) in cases {
                    let presentation = PrismMenuBarPresentation(summary: menuSummary(value, alert: alert, enabled: enabled),
                                                              configuration: configuration, officialStatus: status,
                                                              dots: dots, isPaused: paused, language: language)
                    for scale: CGFloat in [1, 2] {
                        let layout = PrismMenuBarLayoutEngine.measure(
                            configuration: configuration, tier: presentation.latencyTier,
                            dotCount: presentation.dots.count, backingScaleFactor: scale
                        )
                        #expect(layout.width == presentation.width)
                        #expect(layout.width < (presentation.latencyTier == .capped ? 108 : 100))
                        #expect((layout.logoFrame != nil) == logo)
                        #expect(layout.dotFrames.count == min(count, 3))
                        for dot in layout.dotFrames {
                            #expect((dot.minX * scale).rounded() == dot.minX * scale)
                            #expect(dot.maxX <= layout.width)
                        }
                        if let frame = layout.latencyFrame {
                            let textWidth = PrismMenuBarTypography.bounds(of: PrismMenuBarTypography.line(presentation.text)).width
                            #expect(textWidth + 0.5 <= frame.width, "\(name) · \(presentation.text)")
                            #expect(frame.minX >= (layout.logoFrame?.maxX ?? 0))
                            if let firstDot = layout.dotFrames.first { #expect(firstDot.minX >= frame.maxX) }
                        }
                        if presentation.latencyTier == .threeDigits, let threeDigitWidth {
                            #expect(threeDigitWidth.contains(layout.width), "\(name): \(layout.width)")
                        }
                        if name == "Logo + latency", presentation.latencyTier == .fourDigits {
                            #expect((72...88).contains(layout.width))
                        }
                    }
                    if let value, value.isFinite, value < 10_001, value >= 0, alert == .normal, !paused {
                        measured[Int(value)] = presentation.width
                    }
                }
            }
            #expect(measured[99] == measured[100])
            #expect(measured[189] == measured[190])
            if latency {
                #expect(measured[999] != measured[1000])
                #expect(measured[1000] == measured[9999])
            }
            let width: (Int) -> String = { measured[$0].map { String(format: "%.0f", Double($0)) } ?? "–" }
            print("P2-C WIDTH | \(name) | \(density.rawValue) | \(width(999)) / \(width(9999)) / \(width(10_000))")
        }
    }
}

@Test func menuBarWidthUsesDistinctSamplesAndDefersShrinkDuringTracking() {
    var state = PrismMenuBarWidthState()
    func update(_ latency: Double?, _ revision: UInt64, tracking: Bool = false) -> PrismMenuBarLatencyTier {
        state.update(latencyMs: latency, sampleRevision: revision, source: "aggregate-epoch", deferShrink: tracking)
    }
    #expect(update(999, 1) == .threeDigits)
    #expect(update(999.5, 2) == .fourDigits)
    #expect(update(974, 3) == .fourDigits)
    #expect(update(974, 3) == .fourDigits)
    #expect(update(999, 4) == .fourDigits)
    #expect(update(974, 5) == .fourDigits)
    #expect(update(960, 6) == .fourDigits)
    #expect(update(973, 7, tracking: true) == .fourDigits)
    #expect(update(973, 7) == .threeDigits)
    #expect(update(9999.5, 8) == .capped)
    #expect(update(9749, 9) == .capped)
    #expect(update(nil, 10) == .capped)
    #expect(update(9749, 11) == .capped)
    #expect(update(9749, 12) == .capped)
    #expect(update(9749, 13) == .fourDigits)
    #expect(state.update(latencyMs: 100, sampleRevision: 1, source: "chatgpt-epoch") == .threeDigits)
}

@MainActor
@Test func sharedMenuBarViewIsNonInterceptingAndUsesTemplateBrand() {
    let sample = PrismMenuBarPresentation(summary: menuSummary(389, alert: .warning), configuration: .init(),
                                         officialStatus: .init(health: .operational, freshness: .fresh))
    let statusItem = NSStatusBar.system.statusItem(withLength: sample.width)
    defer { NSStatusBar.system.removeStatusItem(statusItem) }
    guard let button = statusItem.button else {
        Issue.record("The native status item did not provide a button")
        return
    }
    let content = PrismStatusBarContentView(frame: button.bounds)
    button.addSubview(content)
    content.apply(sample, selected: true)
    #expect(content.hitTest(CGPoint(x: 10, y: 10)) == nil)
    #expect(statusItem.length == sample.width)
    #expect(content.intrinsicContentSize.width == sample.width)
    #expect(PrismBrandMark.templateImage(size: 16).isTemplate)
    #expect(PrismBrandMark.templateImage(size: 17).isTemplate)
    #expect(PrismBrandMark.templateImage(size: 18).isTemplate)
    let path = PrismBrandMark.path(in: CGRect(x: 0, y: 0, width: 16, height: 16))
    #expect(path.boundingBox == CGRect(x: 0, y: 0, width: 16, height: 16))
    // Minimalist B&W geometric prism: solid left lit face & central ridge,
    // negative-space right shaded cavity, solid right geometric rim.
    #expect(path.contains(CGPoint(x: 4.5, y: 6.0), using: .evenOdd))
    #expect(path.contains(CGPoint(x: 8.0, y: 8.0), using: .evenOdd))
    #expect(!path.contains(CGPoint(x: 10.5, y: 5.0), using: .evenOdd))
    #expect(path.contains(CGPoint(x: 13.5, y: 4.5), using: .evenOdd))
    #expect(PrismBrandMark.outerContour.count == 4)
    #expect(PrismBrandMark.shadedFacetCutout.count == 3)
    #expect(sample.warnsOnLatency)
    #expect(sample.dots.first?.indicator == .solidGreen)
}

@MainActor
@Test func everyNumericLatencyFitsItsCoreTextTier() {
    let widths = (0...9_999).reduce(into: [CGFloat.zero, CGFloat.zero]) { maximum, reading in
        let tier = PrismMenuBarLatencyTier(latencyMs: Double(reading))
        let width = PrismMenuBarTypography.bounds(of: PrismMenuBarTypography.line("\(reading) ms")).width
        maximum[tier.rawValue] = max(maximum[tier.rawValue], width)
    }
    #expect(widths[0] + 0.5 <= PrismMenuBarTypography.width(for: .threeDigits))
    #expect(widths[1] + 0.5 <= PrismMenuBarTypography.width(for: .fourDigits))
    let capped = PrismMenuBarTypography.bounds(of: PrismMenuBarTypography.line("9999+ ms"))
    #expect(capped.width + 0.5 <= PrismMenuBarTypography.width(for: .capped))
}

@MainActor
@Test func menuBarFreshnessAndOfficialIndicatorRemainIndependent() {
    let states: [(OfficialHealthState, OfficialStatusIndicator)] = [
        (.operational, .solidGreen), (.noActiveIncident, .greenRing), (.degradedPerformance, .solidYellow),
        (.partialOutage, .solidOrange), (.majorOutage, .solidRed), (.underMaintenance, .solidBlue),
        (.unknown, .grayRing), (.unavailable, .grayRing), (.unsupportedSource, .grayRing),
    ]
    for (health, indicator) in states {
        #expect(MenuBarIndicatorDotModel(label: "Status", health: health).indicator == indicator)
        #expect(MenuBarIndicatorDotModel(label: "Status", health: health, freshness: .stale).indicator == .grayRing)
    }
    let configuration = MenuBarConfiguration(indicatorStyle: .matrix2x2)
    let preview = PrismMenuBarLivePreview.presentation(for: configuration, scenario: .normal,
                                                       strings: PrismStrings(language: .simplifiedChinese))
    #expect(preview.dots.map(\.indicator) == [.solidGreen, .solidGreen, .greenRing])
    for count in 0...4 {
        let layout = PrismMenuBarLayoutEngine.measure(configuration: configuration, tier: .threeDigits, dotCount: count)
        #expect(layout.dotFrames.count == min(max(count, 1), 3))
        #expect(layout.dotFrames.allSatisfy { $0.width == 4 })
        #expect(layout.width == preview.width)
    }
}

@Test func historyPadsMissingDaysAndUsesItsDeclaredTimeZone() throws {
    let zone = try #require(TimeZone(identifier: "America/New_York"))
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 2, hour: 9)))
    let today = calendar.startOfDay(for: now)
    let yesterday = try #require(calendar.date(byAdding: .day, value: -1, to: today))
    let dayEnd = try #require(calendar.date(byAdding: .day, value: 1, to: today))
    let buckets = [
        ServiceHistoryBucket(id: "today", dayStart: today, dayEnd: dayEnd, effectiveEnd: now,
                             coverageState: .uncovered, observedHealth: .operational, isToday: true),
        ServiceHistoryBucket(id: "yesterday", dayStart: yesterday, dayEnd: today, effectiveEnd: today,
                             coverageState: .partial, observedHealth: .partialOutage,
                             sourceMethod: .localObserved, incidentIDs: ["issue"], incidentTitles: ["Original title"],
                             partialOutageDurationSeconds: 600, observedDurationSeconds: 900),
    ]
    let result = StatusHistoryResult(target: .provider(.openai), range: .sevenDays, method: .localObserved,
                                     timeZoneIdentifier: zone.identifier, buckets: buckets,
                                     availability: .available(percentage: 98, method: .localObserved, coverageRatio: 0.42,
                                                              affectedDurationSeconds: 0, degradedDurationSeconds: 0,
                                                              maintenanceDurationSeconds: 0, windowDays: 7))
    let history = StatusHistoryDisplay(range: .sevenDays, now: now, result: result)
    #expect(history.days.count == 7)
    #expect(history.days.last?.date == today)
    #expect(history.days.last?.health == nil)
    #expect(history.days[5].health == .partialOutage)
    #expect(history.days.prefix(5).allSatisfy { $0.bucket == nil })
    #expect(today.timeIntervalSince(yesterday) == 25 * 3600)
    let strings = PrismStrings(language: .simplifiedChinese)
    #expect(history.availabilityLabel(strings).contains("本机观测可用率（覆盖 42%）"))
    #expect(history.description(at: 5, title: "Work", source: .officialStatuspageJSON, strings: strings).contains("Original title"))
    #expect(history.description(at: 6, title: "Work", source: .officialStatuspageJSON, strings: strings)
        .contains("暂无该日期的公开历史数据"))
}

@Test func componentTargetSearchWorksBeforeTheFirstRefresh() {
    let options = OfficialStatusTargetOption.catalog(snapshots: [:])
    #expect(OfficialStatusTargetOption.search("Work", in: options, allowing: [.component]).first?.title
        == "OpenAI → ChatGPT → ChatGPT Work")
    #expect(OfficialStatusTargetOption.search("Dots", in: options, allowing: [.component]).map(\.title)
        == ["OpenAI → ChatGPT → Dots"])
    #expect(OfficialStatusTargetOption.search("Codex", in: options, allowing: [.component]).count == 4)
    #expect(OfficialStatusTargetOption.search("Cowork", in: options, allowing: [.component]).count == 1)
}

@MainActor
@Test func statusPanelJumpExpandsAncestorGroupsAndRefreshRespectsUserCollapse() {
    let now = Date()
    let model = PrismUIModel()
    let parent = ServiceComponent(id: "cloud", providerID: .anthropic, groupID: "root", displayName: "Cloud",
                                  officialName: "Cloud", currentStatus: .operational, dataSource: .officialStatuspageJSON,
                                  isLeaf: false)
    let leaf = ServiceComponent(id: "child", providerID: .anthropic, groupID: "cloud", displayName: "AWS",
                                officialName: "AWS", currentStatus: .partialOutage, dataSource: .officialStatuspageJSON,
                                parentGroupComponentID: "cloud")
    model.providerSnapshots[.anthropic] = StatusProviderSnapshot(
        id: .anthropic, displayName: "Claude", officialURL: StatusProviderID.anthropic.officialURL,
        statusSource: .officialStatuspageJSON, sourceConfidence: .componentLevelVerified, overallStatus: .partialOutage,
        productGroups: [
            ServiceProductGroup(id: "root", providerID: .anthropic, displayName: "Claude",
                                components: [parent], aggregateStatus: .partialOutage),
            ServiceProductGroup(id: "cloud", providerID: .anthropic, displayName: "Cloud",
                                components: [leaf], aggregateStatus: .partialOutage),
        ], lastValidatedAt: now, freshness: .fresh
    )
    model.initializeOfficialExpansion(now: now)
    #expect(model.expandedProviderIDs == [.anthropic])
    #expect(model.expandedGroupIDs == ["anthropic:product:root", "anthropic:product:cloud"])
    model.expandedProviderIDs = []
    model.expandedGroupIDs = []
    model.initializeOfficialExpansion(now: now)
    #expect(model.expandedProviderIDs.isEmpty)
    #expect(model.expandedGroupIDs.isEmpty)
    model.jumpToOfficialStatus(.anthropic, componentID: leaf.id)
    #expect(model.selectedMainTab == .serviceStatus)
    #expect(model.officialJump?.anchorID == "anthropic:component:child")
    #expect(model.expandedGroupIDs.isSuperset(of: ["anthropic:product:root", "anthropic:product:cloud"]))
}

@MainActor
@Test func officialDemoScenariosStayExplicitlyLabeled() async {
    let regular = PrismUIModel()
    #expect(!regular.isVisualDemo)
    #expect(regular.selectedMainTab == .network)
    #expect(regular.providerSnapshots.isEmpty)
    #expect(!regular.settings.officialNotificationSubscription.enabled)
    let demo = await PrismVisualDemoFactory.makeModel(scenario: .serviceStatusIncident)
    #expect(demo.isVisualDemo)
    #expect(demo.selectedMainTab == .serviceStatus)
    #expect(demo.selectedIncident?.title.contains("(demo)") == true)
}

@MainActor
private final class RefreshProbe: @unchecked Sendable {
    var lastUpdatedAt: Date?
    var officialRefreshCount = 0
}

@Test func crossDiagnosisSummaryCollapsesToSingleLineWhenAllServicesAreHealthy() {
    let strings = PrismStrings(language: .simplifiedChinese)
    let lines = [
        PrismCrossDiagnosisLine(service: .chatgpt, diagnosis: .healthy,
                                explanation: "本地连接正常，官方状态正常。"),
        PrismCrossDiagnosisLine(service: .claude, diagnosis: .healthy,
                                explanation: "本地连接正常，官方状态正常。"),
        PrismCrossDiagnosisLine(service: .gemini, diagnosis: .healthy,
                                explanation: "本地连接正常，官方暂未报告活动事故。"),
        PrismCrossDiagnosisLine(service: .antigravity, diagnosis: .officialUnknown,
                                explanation: "本地连接正常，个人版暂无独立官方状态数据。"),
    ]
    let summary = PrismCrossDiagnosisSummary(lines: lines, strings: strings)
    #expect(summary.isCompact)
    #expect(summary.details.isEmpty)
    #expect(summary.compactSummary == "本地网络与官方状态均正常")
    #expect(!summary.compactSummary.contains("官方未报告异常"))

    let congestion = DiagnosticFinding(
        code: "sharedLinkCongestion", severity: .warning,
        title: "多个服务延迟同时升高", detail: "detail",
        affectedServices: [.chatgpt, .claude, .gemini], evidenceSummary: "elevated=3/3"
    )
    let zhCongestion = PrismCrossDiagnosisSummary(
        lines: lines, strings: strings, localWarning: congestion, isLocalDegraded: true
    )
    #expect(zhCongestion.isCompact)
    #expect(zhCongestion.compactSummary == "本地可达但延迟偏高，官方状态正常")
    #expect(!zhCongestion.compactSummary.contains("均正常"))

    let enStrings = PrismStrings(language: .english)
    let enCongestion = PrismCrossDiagnosisSummary(
        lines: lines, strings: enStrings, localWarning: congestion, isLocalDegraded: true
    )
    #expect(enCongestion.compactSummary == "High latency; official status healthy")

    let degradedOnly = PrismCrossDiagnosisSummary(
        lines: lines, strings: strings, localWarning: nil, isLocalDegraded: true
    )
    #expect(degradedOnly.compactSummary == "本地可达但需关注，官方状态正常")
}

@Test func crossDiagnosisSummaryExpandsOnlyAffectedServices() {
    let strings = PrismStrings(language: .simplifiedChinese)
    let lines = [
        PrismCrossDiagnosisLine(service: .chatgpt, diagnosis: .officialIssueLocallyReachable,
                                explanation: "当前代理连接正常，OpenAI 报告 ChatGPT Work 部分服务异常。"),
        PrismCrossDiagnosisLine(service: .claude, diagnosis: .healthy,
                                explanation: "本地连接正常，官方状态正常。"),
        PrismCrossDiagnosisLine(service: .gemini, diagnosis: .healthy,
                                explanation: "本地连接正常，官方状态正常。"),
        PrismCrossDiagnosisLine(service: .antigravity, diagnosis: .officialUnknown,
                                explanation: "本地连接正常，个人版暂无独立官方状态数据。"),
    ]
    let summary = PrismCrossDiagnosisSummary(lines: lines, strings: strings)
    #expect(!summary.isCompact)
    #expect(summary.details.map(\.service) == [.chatgpt])
    #expect(summary.details.first?.explanation.contains("ChatGPT Work") == true)
}

@Test func crossDiagnosisSummaryHidesUnsupportedProvidersEvenWhenTheyReportImpact() {
    let strings = PrismStrings(language: .simplifiedChinese)
    let shared = "多项本地服务访问异常，官方暂未报告故障，建议检查当前网络或代理线路。"
    let lines = [
        PrismCrossDiagnosisLine(service: .chatgpt, diagnosis: .localPathIssue, explanation: shared),
        PrismCrossDiagnosisLine(service: .claude, diagnosis: .localPathIssue, explanation: shared),
        PrismCrossDiagnosisLine(service: .gemini, diagnosis: .localPathIssue, explanation: shared),
        PrismCrossDiagnosisLine(
            service: .antigravity, diagnosis: .officialUnknown,
            explanation: "本地连接正常，个人版暂无独立官方状态数据。企业版或依赖服务存在官方异常，仅作辅助参考。",
            hasAuxiliaryImpact: true
        ),
    ]
    let summary = PrismCrossDiagnosisSummary(lines: lines, strings: strings)
    #expect(!summary.isCompact)
    #expect(summary.details.map(\.service) == [.chatgpt, .claude, .gemini])
    #expect(summary.details.allSatisfy { !$0.hasAuxiliaryImpact })
    #expect(summary.details.last?.explanation.contains("官方未报告异常") == false)
}

@MainActor
@Test func crossDiagnosisStoreKeepsDetailedLinesPerModel() {
    let model = PrismUIModel()
    let line = PrismCrossDiagnosisLine(service: .chatgpt, diagnosis: .healthy, explanation: "本地连接正常，官方状态正常。")
    PrismCrossDiagnosisStore.update(model, lines: [line])
    defer { PrismCrossDiagnosisStore.reset() }
    #expect(PrismCrossDiagnosisStore.lines(for: model) == [line])
}

@MainActor
@Test func toolbarRefreshRoutesToOfficialStatusOnServiceStatusTab() {
    let probe = RefreshProbe()
    let stamp = Date(timeIntervalSince1970: 1_234)
    let model = PrismUIModel(actions: PrismUIActions(
        onRefreshNow: { probe.lastUpdatedAt = stamp },
        onRefreshOfficialStatus: { probe.officialRefreshCount += 1 }
    ))
    model.selectedMainTab = .network
    PrismToolbarRefresh.perform(model)
    #expect(probe.lastUpdatedAt == stamp)
    #expect(probe.officialRefreshCount == 0)

    probe.lastUpdatedAt = nil
    model.selectedMainTab = .serviceStatus
    PrismToolbarRefresh.perform(model)
    #expect(probe.lastUpdatedAt == stamp)
    #expect(probe.officialRefreshCount == 1)
}

@Test func availabilityBreakdownCollapsesIdenticalPlaceholdersAndKeepsPrimaryMetric() {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let strings = PrismStrings(language: .simplifiedChinese)
    let target = StatusTargetRef.component(providerID: .openai, productID: "g", componentID: "c")
    let placeholder: [AvailabilityMethod: StatusHistoryResult] = Dictionary(uniqueKeysWithValues:
        [AvailabilityMethod.officialReported, .incidentEstimated, .localObserved].map { method in
            (method, StatusHistoryResult(
                target: target, range: .thirtyDays, method: method, timeZoneIdentifier: "UTC", buckets: [],
                availability: .unavailable(reason: .noData, coverageRatio: nil)
            ))
        })
    let display = StatusHistoryDisplay(
        range: .thirtyDays, now: now, result: nil,
        fallbackAvailability: .unavailable(reason: .noData, coverageRatio: nil)
    )
    #expect(display.primaryAvailabilityText(strings) == "N/A")
    let placeholderRows = display.availabilityRows(byMethod: placeholder, strings: strings)
    #expect(placeholderRows.count == 1)
    #expect(placeholderRows[0].label == "三口径可用率")
    #expect(placeholderRows[0].value == "暂无观测")

    let mixed: [AvailabilityMethod: StatusHistoryResult] = Dictionary(uniqueKeysWithValues:
        [AvailabilityMethod.officialReported, .incidentEstimated, .localObserved].map { method in
            let metric: AvailabilityMetric = switch method {
            case .officialReported:
                .available(percentage: 99.5, method: method, coverageRatio: 1, affectedDurationSeconds: 0,
                           degradedDurationSeconds: 0, maintenanceDurationSeconds: 0, windowDays: 30)
            case .incidentEstimated:
                .available(percentage: 98, method: method, coverageRatio: 1, affectedDurationSeconds: 600,
                           degradedDurationSeconds: 0, maintenanceDurationSeconds: 0, windowDays: 30)
            case .localObserved:
                .unavailable(reason: .insufficientCoverage, coverageRatio: 0.4)
            }
            return (method, StatusHistoryResult(
                target: target, range: .thirtyDays, method: method, timeZoneIdentifier: "UTC", buckets: [],
                availability: metric
            ))
        })
    let rows = display.availabilityRows(byMethod: mixed, strings: strings)
    #expect(rows.map(\.label) == ["官方可用率", "事件估算可用率", "本机观测可用率"])
    #expect(rows[0].value.contains("99.5"))
    #expect(rows[1].value.contains("98"))
    #expect(rows[2].value.contains("覆盖不足"))
}
