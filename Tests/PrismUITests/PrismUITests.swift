import AppKit
import CoreGraphics
import Foundation
import PrismCore
import PrismMetrics
import SwiftUI
import Testing
@testable import PrismUI

// MARK: - Fixtures

private func makeWindow(
    service: ServiceID,
    endpointID: String? = nil,
    latencyMs: Double? = 500,
    valid: Int = 20,
    success: Int = 20,
    failure: Int = 0,
    timeout: Int = 0,
    category: ProbeOutcomeCategory? = .success2xx,
    lastSuccessAt: Date? = nil,
    consecutiveFailureCount: Int = 0,
    isStale: Bool = false
) -> ServiceWindowStats {
    ServiceWindowStats(
        serviceID: service,
        endpointID: endpointID ?? "\(service.rawValue).primary",
        routeEpochID: RouteEpochID(),
        pathID: "fixture-\(service.rawValue)",
        windowDescription: "fixture",
        validSampleCount: valid,
        successSampleCount: success,
        nonTimeoutFailureCount: failure,
        timeoutCount: timeout,
        latestLatencyMs: success > 0 ? latencyMs : nil,
        meanLatencyMs: success > 0 ? latencyMs : nil,
        p50LatencyMs: success > 0 ? latencyMs : nil,
        p95LatencyMs: success >= 10 ? latencyMs : nil,
        minLatencyMs: success > 0 ? latencyMs : nil,
        maxLatencyMs: success > 0 ? latencyMs : nil,
        jitterMs: 0,
        adjacentPairCount: success > 1 ? 1 : 0,
        consecutiveFailureCount: consecutiveFailureCount,
        maxBurstFailureStreak: max(consecutiveFailureCount, failure + timeout),
        lastSuccessAt: lastSuccessAt,
        latestCategory: category,
        latestFailureReason: category?.countsAsSuccess == false ? "fixture" : nil,
        scoreState: .sampling(collected: valid, required: 10),
        isRateLimited: category == .rateLimited429,
        isStale: isStale
    )
}

private func makeWaitingWindow(service: ServiceID) -> ServiceWindowStats {
    makeWindow(
        service: service, latencyMs: nil, valid: 0, success: 0,
        category: nil, lastSuccessAt: nil
    )
}

private func makeSample(
    service: ServiceID = .chatgpt,
    endpointID: String = "chatgpt.website",
    epoch: RouteEpochID,
    latencyMs: Double?,
    category: ProbeOutcomeCategory = .success2xx,
    at timestamp: Date
) -> ProbeSample {
    ProbeSample(
        timestamp: timestamp,
        serviceID: service,
        endpointID: endpointID,
        endpointRole: .website,
        routeEpochID: epoch,
        pathID: "fixture-path",
        evidenceLevel: .verifiedConnection,
        httpStatusCode: category.countsAsSuccess ? 200 : nil,
        category: category,
        timing: ProbeTimingBreakdown(totalDurationMs: latencyMs, ttfbMs: latencyMs),
        connectionMode: .freshConnection
    )
}

private let allServices = Set(ServiceID.allCases)

// MARK: - Menu bar presentation

@MainActor
@Test func menuBarPresentationShowsSamplingWhileEveryServiceWaitsForItsFirstSample() {
    let now = Date()
    let windows = ServiceID.allCases.map { service in
        makeWindow(
            service: service, latencyMs: nil, valid: 0, success: 0,
            category: nil, lastSuccessAt: nil
        )
    }
    let summary = MenuBarSummaryCalculator().summary(
        for: windows, enabledServices: allServices, now: now
    )
    let presentation = PrismMenuBarPresentation(
        summary: summary, mode: .iconAndAggregate, language: .simplifiedChinese
    )

    #expect(summary.alertLevel == .normal)
    #expect(!summary.hasAlert)
    #expect(summary.isAwaitingFirstSamples)
    #expect(presentation.configuration.showLogo)
    #expect(presentation.text == "— ms")
    #expect((70...84).contains(presentation.width))
    #expect(presentation.tooltip.contains("采样中"))
    #expect(presentation.tooltip.contains("所有启用服务均在采样中"))
    #expect(!presentation.tooltip.contains("异常"))
    #expect(presentation.accessibilityValue.contains("正在等待所有启用服务的首批探测样本"))
}

@Test func menuBarPresentationPartialFirstCompletionStaysNormalWithKnownLatency() {
    let now = Date()
    let windows = [
        makeWindow(service: .chatgpt, latencyMs: 480, lastSuccessAt: now),
    ] + [ServiceID.claude, .gemini, .antigravity].map(makeWaitingWindow)
    let summary = MenuBarSummaryCalculator().summary(
        for: windows, enabledServices: allServices, now: now
    )
    let presentation = PrismMenuBarPresentation(
        summary: summary, mode: .iconAndAggregate, language: .simplifiedChinese
    )

    #expect(summary.alertLevel == .normal)
    #expect(!summary.hasAlert)
    #expect(summary.abnormalServices.isEmpty)
    #expect(summary.compactText == "480 ms")
    #expect(summary.aggregateLatencyMs == 480)
    #expect(summary.awaitingFirstSampleServices == [.claude, .gemini, .antigravity])
    #expect(presentation.configuration.showLogo)
    #expect(presentation.text == "480 ms")
    #expect(presentation.tooltip.contains("其余 3 个服务采样中"))
    #expect(presentation.tooltip.contains("ChatGPT：480 ms"))
    #expect(!presentation.tooltip.contains("异常"))
    #expect(presentation.accessibilityValue.contains("其余 3 个服务仍在采样中"))

    // A per-service mode that points at a still-waiting service shows the
    // sampling placeholder instead of an alert.
    let claudeMode = PrismMenuBarPresentation(
        summary: summary, mode: .iconAndClaude, language: .simplifiedChinese
    )
    #expect(claudeMode.text == "— ms")
    #expect(claudeMode.configuration.showLogo)
}

@Test func menuBarPresentationNeverMasksRealAbnormalitiesWhileOtherServicesSample() {
    let now = Date()
    let windows = [
        makeWindow(
            service: .chatgpt, latencyMs: nil, valid: 1, success: 0,
            failure: 1, category: .serverError5xx, lastSuccessAt: nil
        ),
        makeWindow(
            service: .claude, latencyMs: nil, valid: 1, success: 0,
            timeout: 1, category: .timeout, lastSuccessAt: nil
        ),
        makeWindow(service: .gemini, latencyMs: 700, lastSuccessAt: now),
        makeWaitingWindow(service: .antigravity),
    ]
    let summary = MenuBarSummaryCalculator().summary(
        for: windows, enabledServices: allServices, now: now
    )
    let presentation = PrismMenuBarPresentation(
        summary: summary, mode: .iconAndAggregate, language: .simplifiedChinese
    )

    #expect(summary.alertLevel == .critical)
    #expect(summary.hasAlert)
    #expect(summary.abnormalServices == [.chatgpt, .claude])
    #expect(summary.compactText == "异常")
    #expect(presentation.configuration.showLogo)
    #expect(presentation.warnsOnLatency)
    #expect(presentation.text == "异常")
    #expect(presentation.tooltip.contains("服务端错误"))
    #expect(presentation.tooltip.contains("请求超时"))
    #expect(presentation.tooltip.contains("另有 1 个服务仍在等待首个样本"))
    #expect(presentation.accessibilityValue.contains("异常"))
    #expect(presentation.accessibilityValue.contains("存在严重网络异常"))
}

@Test func menuBarPresentationStillAlertsForGenuinelyStaleSamples() {
    let now = Date()
    let stale = now.addingTimeInterval(-400)
    let windows = ServiceID.allCases.map { service in
        makeWindow(
            service: service, latencyMs: 500, category: .success2xx,
            lastSuccessAt: stale, isStale: true
        )
    }
    let summary = MenuBarSummaryCalculator().summary(
        for: windows, enabledServices: allServices, now: now
    )
    let presentation = PrismMenuBarPresentation(
        summary: summary, mode: .iconAndAggregate, language: .simplifiedChinese
    )

    #expect(summary.alertLevel == .critical)
    #expect(summary.abnormalServices.count == 4)
    #expect(presentation.configuration.showLogo)
    #expect(presentation.warnsOnLatency)
    #expect(presentation.text == "异常")
    #expect(presentation.tooltip.contains("样本过期（>300 秒）"))
    #expect(!presentation.tooltip.contains("采样中"))
}

@MainActor
@Test func menuBarPresentationUsesMeasuredWidthAndPreservesTextForEveryLegacyMode() {
    let now = Date()
    let windows = [
        makeWindow(service: .chatgpt, latencyMs: 100, lastSuccessAt: now),
        makeWindow(service: .claude, latencyMs: 200, lastSuccessAt: now),
        makeWindow(service: .gemini, latencyMs: 300, lastSuccessAt: now),
        makeWindow(service: .antigravity, latencyMs: 400, lastSuccessAt: now),
    ]
    let summary = MenuBarSummaryCalculator().summary(
        for: windows, enabledServices: allServices, now: now
    )
    #expect(summary.alertLevel == .normal)
    #expect(summary.aggregateLatencyMs == 250)

    let expectations: [(MenuBarDisplayMode, ClosedRange<CGFloat>, String, Bool)] = [
        (.iconOnly, 22...28, "", true),
        (.iconAndAggregate, 70...84, "250 ms", true),
        (.iconAndChatGPT, 70...84, "100 ms", true),
        (.iconAndClaude, 70...84, "200 ms", true),
        (.iconAndGemini, 70...84, "300 ms", true),
        (.iconAndAntigravity, 70...84, "400 ms", true),
        (.latencyOnly, 42...60, "250 ms", false),
    ]
    for (mode, widthRange, text, showsLogo) in expectations {
        let presentation = PrismMenuBarPresentation(
            summary: summary, mode: mode, language: .simplifiedChinese
        )
        #expect(widthRange.contains(presentation.width), "\(mode)")
        #expect(presentation.text == text, "\(mode)")
        #expect(presentation.configuration.showLogo == showsLogo, "\(mode)")
        #expect(presentation.tooltip.contains(summary.tooltipText), "\(mode)")
        #expect(presentation.accessibilityValue.contains(summary.accessibilityDescription), "\(mode)")
    }
}

// MARK: - PrismUIModel / PrismPlotSeries

@MainActor
@Test func uiModelMenuBarSummaryHonorsEnabledServicesAndWaitingSamples() {
    var settings = AppSettings()
    settings.enabledServices = [.chatgpt, .claude]
    let model = PrismUIModel(settings: settings)
    let now = Date()
    model.serviceWindows = [
        .chatgpt: makeWindow(service: .chatgpt, latencyMs: 100, lastSuccessAt: now),
        .claude: makeWindow(service: .claude, latencyMs: 300, lastSuccessAt: now),
        .gemini: makeWindow(service: .gemini, latencyMs: 700, lastSuccessAt: now),
        .antigravity: makeWaitingWindow(service: .antigravity),
    ]

    let summary = model.menuBarSummary(now: now)
    #expect(summary.enabledServiceCount == 2)
    #expect(summary.contributingServiceCount == 2)
    #expect(summary.abnormalServices.isEmpty)
    #expect(summary.alertLevel == .normal)
    #expect(summary.compactText == "200 ms")

    let disabled = MenuBarSummaryCalculator().summary(
        for: [], enabledServices: [], now: now
    )
    #expect(disabled.enabledServiceCount == 0)
}

@MainActor
@Test func uiModelPlotSeriesKeepsLatencyReadingsAndTimeoutEventsSeparate() {
    var settings = AppSettings()
    settings.enabledServices = [.chatgpt]
    let model = PrismUIModel(settings: settings)
    let now = Date()
    let epoch = RouteEpochID()
    model.serviceWindows = [
        .chatgpt: makeWindow(
            service: .chatgpt, endpointID: "chatgpt.website",
            latencyMs: 240, lastSuccessAt: now
        ),
    ]
    model.recentSamples[.chatgpt] = [
        makeSample(epoch: epoch, latencyMs: 120, at: now.addingTimeInterval(-30)),
        makeSample(epoch: epoch, latencyMs: 240, at: now.addingTimeInterval(-20)),
        makeSample(
            epoch: epoch, latencyMs: nil, category: .timeout,
            at: now.addingTimeInterval(-10)
        ),
    ]

    let series = model.plotSeries(for: .chatgpt, range: .fiveMinutes, now: now)
    #expect(series.id == .chatgpt)
    #expect(series.strokes.count == 1)
    #expect(series.strokes.first?.count == 2)
    #expect(series.readings.count == 3)
    #expect(series.readings.contains { $0.latency == 120 })
    #expect(series.readings.contains { $0.latency == 240 })
    #expect(series.issues.contains { $0.kind == .timeout })
    #expect(series.issueCategories.values.contains(.timeout))
    #expect(series.nearest(to: now.addingTimeInterval(-20))?.latency == 240)
    #expect(series.nearest(to: now.addingTimeInterval(-10))?.event?.kind == .timeout)
}

// MARK: - Floating panel layout

// The reference display from the Phase 6 audit: 2048 × 1152 with a 30 pt menu
// bar, so `visibleFrame = (0, 67, 2048, 1055)`.
private let referenceVisibleFrame = CGRect(x: 0, y: 67, width: 2_048, height: 1_055)
private let referencePanelSize = CGSize(width: PrismPresentation.popoverWidth, height: 648)

@Test func floatingPanelAlignsLeadingEdgeDownAndRightUnderAnchor() {
    let anchor = CGRect(x: 1_200, y: 1_122, width: 82, height: 30)
    let frame = PrismFloatingPanelLayout.frame(
        panelSize: referencePanelSize, anchorFrame: anchor, visibleFrame: referenceVisibleFrame
    )

    #expect(frame.width == PrismPresentation.popoverWidth)
    #expect(frame.height == referencePanelSize.height)
    #expect(frame.minX == anchor.minX)
    #expect(frame.maxY == anchor.minY - PrismFloatingPanelLayout.topGap)
    #expect(frame.minY >= referenceVisibleFrame.minY + PrismFloatingPanelLayout.bottomInset)
    #expect(referenceVisibleFrame.contains(frame))
}

@Test func floatingPanelSitsUnderTheMenuBar() {
    let menuBar = CGRect(x: 0, y: 1_122, width: 2_048, height: 30)
    let frame = PrismFloatingPanelLayout.frame(
        panelSize: referencePanelSize, anchorFrame: menuBar, visibleFrame: referenceVisibleFrame
    )

    #expect(frame.width == PrismPresentation.popoverWidth)
    #expect(frame.height == referencePanelSize.height)
    #expect(frame.maxY == menuBar.minY - PrismFloatingPanelLayout.topGap)
    #expect(frame.minY >= referenceVisibleFrame.minY + PrismFloatingPanelLayout.bottomInset)
    #expect(referenceVisibleFrame.contains(frame))
}

@Test func floatingPanelFallsBackInsideTheRightEdge() {
    // Anchor near the right edge: centring would push 196 pt past the screen.
    let anchor = CGRect(x: 1_900, y: 1_122, width: 148, height: 30)
    let frame = PrismFloatingPanelLayout.frame(
        panelSize: referencePanelSize, anchorFrame: anchor, visibleFrame: referenceVisibleFrame
    )

    #expect(frame.maxX == referenceVisibleFrame.maxX - PrismFloatingPanelLayout.horizontalInset)
    #expect(frame.minX >= referenceVisibleFrame.minX)
    #expect(referenceVisibleFrame.contains(frame))
}

@Test func floatingPanelFallsBackInsideTheLeftEdge() {
    let anchor = CGRect(x: 0, y: 1_122, width: 40, height: 30)
    let frame = PrismFloatingPanelLayout.frame(
        panelSize: referencePanelSize, anchorFrame: anchor, visibleFrame: referenceVisibleFrame
    )

    #expect(frame.minX == referenceVisibleFrame.minX + PrismFloatingPanelLayout.horizontalInset)
    #expect(referenceVisibleFrame.contains(frame))
}

@Test func floatingPanelNeverCrossesTheMenuBarOnAShortScreen() {
    let visible = CGRect(x: 0, y: 25, width: 1_280, height: 430)
    let anchor = CGRect(x: 400, y: 455, width: 1_280, height: 24)
    let height = PrismFloatingPanelLayout.panelHeight(contentHeight: 648, fitting: visible)
    let frame = PrismFloatingPanelLayout.frame(
        panelSize: CGSize(width: PrismPresentation.popoverWidth, height: height),
        anchorFrame: anchor, visibleFrame: visible
    )

    #expect(visible.contains(frame))
    #expect(frame.maxY <= anchor.minY - PrismFloatingPanelLayout.topGap)
    #expect(frame.minY >= visible.minY)
    // A panel taller than the whole screen is still forced inside the frame.
    let oversized = PrismFloatingPanelLayout.frame(
        panelSize: CGSize(width: PrismPresentation.popoverWidth, height: 648),
        anchorFrame: anchor, visibleFrame: visible
    )
    #expect(visible.contains(oversized))
}

@Test func floatingPanelHeightIsClampedToTheScreen() {
    let visible = CGRect(x: 0, y: 0, width: 1_440, height: 400)
    let maximum = PrismFloatingPanelLayout.maximumHeight(fitting: visible)
    #expect(maximum == 376)
    #expect(PrismFloatingPanelLayout.panelHeight(contentHeight: 9_000, fitting: visible) == maximum)
    #expect(PrismFloatingPanelLayout.panelHeight(contentHeight: 240, fitting: visible) == 240)
    // A measly visibleFrame can never push the panel below the minimum height.
    let tiny = CGRect(x: 0, y: 0, width: 900, height: 180)
    #expect(PrismFloatingPanelLayout.maximumHeight(fitting: tiny) == PrismFloatingPanelLayout.minimumHeight)
}

@Test func floatingPanelKeepsTheTallestOverviewIntactOnLargeScreens() {
    // The reference 2048 × 1152 display (30 pt menu bar, 67 pt Dock) leaves a
    // 1055 pt visible frame: the raised hard ceiling must apply in full.
    let maximum = PrismFloatingPanelLayout.maximumHeight(fitting: referenceVisibleFrame)
    #expect(maximum == referenceVisibleFrame.height - PrismFloatingPanelLayout.heightMargin)
    #expect(maximum <= referenceVisibleFrame.height - PrismFloatingPanelLayout.heightMargin)
    // The anomaly overview (demo strip + 403 banner + footer) measures ~700 pt;
    // it now fits without slicing the footer line, while taller content is
    // still capped at the new ceiling.
    #expect(PrismFloatingPanelLayout.panelHeight(contentHeight: 700, fitting: referenceVisibleFrame) == 700)
    #expect(PrismFloatingPanelLayout.panelHeight(contentHeight: 9_000, fitting: referenceVisibleFrame) == maximum)
}

@Test func floatingPanelMaximumHeightStillHugsSmallerScreens() {
    // A 876 pt visible frame affords 724 pt (876 − 24), so the hard cap is the
    // binding constraint rather than the screen trim.
    let medium = CGRect(x: 0, y: 0, width: 1_440, height: 876)
    #expect(PrismFloatingPanelLayout.maximumHeight(fitting: medium) == 852)
    // Short screens keep the `visibleFrame.height - heightMargin` clamp.
    let compact = CGRect(x: 0, y: 0, width: 1_440, height: 700)
    #expect(PrismFloatingPanelLayout.maximumHeight(fitting: compact) == 676)
}

@Test func floatingPanelUsesTheTopRightCornerWhenTheAnchorWindowIsMissing() {
    let frame = PrismFloatingPanelLayout.frame(
        panelSize: referencePanelSize, anchorFrame: nil, visibleFrame: referenceVisibleFrame
    )

    #expect(frame.maxX == referenceVisibleFrame.maxX - PrismFloatingPanelLayout.fallbackInset)
    #expect(
        frame.maxY
            == referenceVisibleFrame.maxY - PrismFloatingPanelLayout.topGap
    )
    #expect(referenceVisibleFrame.contains(frame))
}

@Test func floatingPanelSitsFlushAgainstMenuBarBottomEliminatingGap() {
    #expect(PrismFloatingPanelLayout.topGap == 0)

    let screen = CGRect(x: 0, y: 0, width: 1_512, height: 982)
    let visible = CGRect(x: 0, y: 74, width: 1_512, height: 870) // menu bar bottom = 944 (38 pt notched bar)
    // Case 1: Status bar button sits centered higher inside the 38 pt notched bar.
    let notchedAnchor = CGRect(x: 1_000, y: 951, width: 82, height: 24)
    let notchedFrame = PrismFloatingPanelLayout.frame(
        panelSize: referencePanelSize, anchorFrame: notchedAnchor, visibleFrame: visible, screenFrame: screen
    )
    #expect(notchedFrame.maxY == visible.maxY)
    #expect(notchedFrame.minX == notchedAnchor.minX)

    // Case 2: macOS status bar window extends 1 pt below visibleFrame.maxY;
    // panel still aligns flush with the menu bar bottom line (no extra downward gap).
    let overhangAnchor = CGRect(x: 1_000, y: 943, width: 82, height: 39)
    let overhangFrame = PrismFloatingPanelLayout.frame(
        panelSize: referencePanelSize, anchorFrame: overhangAnchor, visibleFrame: visible, screenFrame: screen
    )
    #expect(overhangFrame.maxY == visible.maxY)
    #expect(overhangFrame.minX == overhangAnchor.minX)
}

@Test func floatingPanelRespectsAutoHiddenMenuBarWithoutCrossingIt() {
    let screen = CGRect(x: 0, y: 0, width: 1_280, height: 500)
    let visible = screen // Auto-hidden menu bar and Dock.
    let revealedAnchor = CGRect(x: 820, y: 476, width: 76, height: 24)
    let height = PrismFloatingPanelLayout.panelHeight(
        contentHeight: 724, fitting: visible, anchorFrame: revealedAnchor, screenFrame: screen
    )
    let frame = PrismFloatingPanelLayout.frame(
        panelSize: CGSize(width: PrismPresentation.popoverWidth, height: height),
        anchorFrame: revealedAnchor, visibleFrame: visible, screenFrame: screen
    )

    #expect(frame.maxY == revealedAnchor.minY)
    #expect(frame.minY >= visible.minY + PrismFloatingPanelLayout.bottomInset)
    #expect(visible.contains(frame))
}

@Test func floatingPanelDoesNotDriftAcrossDetailLoadingAndLiveRefreshResizes() {
    let screen = CGRect(x: 0, y: 0, width: 2_048, height: 1_152)
    let visible = referenceVisibleFrame
    let anchor = CGRect(x: 1_200, y: 1_122, width: 82, height: 30)

    // Simulate: loading (260) -> populated overview (618) -> anomaly banner (702)
    // -> detail view (724) -> service status expanded (900 clamped to 724) -> overview (618).
    let heights: [CGFloat] = [260, 618, 702, 724, 900, 618, 310]
    let frames = heights.map { contentHeight -> CGRect in
        let h = PrismFloatingPanelLayout.panelHeight(
            contentHeight: contentHeight, fitting: visible, anchorFrame: anchor, screenFrame: screen
        )
        return PrismFloatingPanelLayout.frame(
            panelSize: CGSize(width: PrismPresentation.popoverWidth, height: h),
            anchorFrame: anchor, visibleFrame: visible, screenFrame: screen
        )
    }

    for frame in frames {
        #expect(frame.minX == anchor.minX)
        #expect(frame.maxY == visible.maxY)
        #expect(frame.width == PrismPresentation.popoverWidth)
        #expect(visible.contains(frame))
    }
}

@Test func floatingPanelHandlesNarrowAndRotatedScreensWithoutClippingOrDrift() {
    // Rotated portrait display (900 x 1440) with anchor near right edge.
    let portraitScreen = CGRect(x: 0, y: 0, width: 900, height: 1_440)
    let portraitVisible = CGRect(x: 0, y: 68, width: 900, height: 1_342) // maxY = 1410
    let portraitAnchor = CGRect(x: 780, y: 1_410, width: 80, height: 30)
    let portraitFrame = PrismFloatingPanelLayout.frame(
        panelSize: referencePanelSize, anchorFrame: portraitAnchor,
        visibleFrame: portraitVisible, screenFrame: portraitScreen
    )
    #expect(portraitVisible.contains(portraitFrame))
    #expect(portraitFrame.maxX == portraitVisible.maxX - PrismFloatingPanelLayout.horizontalInset)
    #expect(portraitFrame.maxY == portraitVisible.maxY)

    // Ultra-narrow viewport smaller than popoverWidth clamps width inside visibleFrame.
    let ultraNarrow = CGRect(x: 0, y: 0, width: 360, height: 700)
    let narrowAnchor = CGRect(x: 280, y: 700, width: 60, height: 24)
    let narrowFrame = PrismFloatingPanelLayout.frame(
        panelSize: referencePanelSize, anchorFrame: narrowAnchor, visibleFrame: ultraNarrow
    )
    #expect(narrowFrame.width == 360)
    #expect(narrowFrame.minX == 0)
    #expect(narrowFrame.maxY == ultraNarrow.maxY)
    #expect(ultraNarrow.contains(narrowFrame))
}

@Test func floatingPanelStaysInsideASecondaryScreenOffsetFromTheMainOne() {
    // Secondary display to the left of the main one: negative origin, same rules.
    let leftScreen = CGRect(x: -1_920, y: 0, width: 1_920, height: 1_104)
    let visible = CGRect(x: -1_920, y: 0, width: 1_920, height: 1_080)
    let anchor = CGRect(x: -1_600, y: 1_080, width: 80, height: 24)
    let frame = PrismFloatingPanelLayout.frame(
        panelSize: referencePanelSize, anchorFrame: anchor, visibleFrame: visible, screenFrame: leftScreen
    )

    #expect(visible.contains(frame))
    #expect(frame.minX == anchor.minX)
    #expect(frame.maxY == visible.maxY)

    // Secondary display to the right and shifted vertically with negative Y.
    let rightScreen = CGRect(x: 1_512, y: -240, width: 2_560, height: 1_440)
    let rightVisible = CGRect(x: 1_512, y: -240, width: 2_560, height: 1_410) // maxY = 1170
    let rightAnchor = CGRect(x: 3_980, y: 1_170, width: 80, height: 30)
    let rightFrame = PrismFloatingPanelLayout.frame(
        panelSize: referencePanelSize, anchorFrame: rightAnchor, visibleFrame: rightVisible, screenFrame: rightScreen
    )
    #expect(rightVisible.contains(rightFrame))
    #expect(rightFrame.maxX == rightVisible.maxX - PrismFloatingPanelLayout.horizontalInset)
    #expect(rightFrame.maxY == rightVisible.maxY)
}

// MARK: - Panel shell AppKit geometry (V-R1-P1)

// `openPopover` pre-measures the SwiftUI tree at the screen ceiling (724 pt)
// before the real content height is known, so the first real sync can shrink
// the child. Any wrapper that resizes its subviews automatically would then
// apply the same height delta twice — the double-height/negative-origin bug.
@MainActor
private func expectPanelShellTracksExactHeight(usesGlass: Bool) {
    let width = PrismPresentation.popoverWidth
    let child = NSView(frame: NSRect(x: 0, y: 0, width: width, height: 724))
    let shell = PrismPanelShellView(
        content: child,
        cornerRadius: PrismPresentation.floatingPanelCornerRadius,
        usesGlass: usesGlass,
        appearance: nil
    )

    for height in [CGFloat(570), 627, 724, 627, 703, 724] {
        shell.syncFrames(to: NSSize(width: width, height: height))
        shell.layoutSubtreeIfNeeded()

        let expected = NSRect(x: 0, y: 0, width: width, height: height)
        #expect(shell.frame == expected, "shell frame drifted at \(height) pt (glass: \(usesGlass))")
        #expect(shell.frame.origin == .zero, "shell origin drifted at \(height) pt (glass: \(usesGlass))")
        #expect(shell.frame.height == height, "shell height drifted at \(height) pt (glass: \(usesGlass))")
        #expect(child.frame == expected, "content frame drifted at \(height) pt (glass: \(usesGlass))")
        #expect(child.frame.origin == .zero, "content origin drifted at \(height) pt (glass: \(usesGlass))")
        #expect(child.frame.height == height, "content height drifted at \(height) pt (glass: \(usesGlass))")
    }
}

@MainActor
@Test func panelShellTracksExactHeightAcrossRepeatedResizesWithGlass() {
    expectPanelShellTracksExactHeight(usesGlass: true)
}

@MainActor
@Test func panelShellTracksExactHeightAcrossRepeatedResizesWithoutGlass() {
    expectPanelShellTracksExactHeight(usesGlass: false)
}

// A real window wraps `contentView` in AppKit's private `NSNextStepFrame`,
// whose `autoresizesSubviews = true` (and a forced `autoresizingMask = 18` on
// the content view) re-applies a deferred *old* superview delta after
// `panel.setFrame`. `T6-Fix3` only covered the off-screen path, so a shell that
// pre-wrote `self.frame = newSize` inside `syncFrames(to:)` still inflated to
// `newSize + Δ` and pushed the top bar and 22 pt top corners out of the panel.
// This test mounts the shell into a genuine `NSPanel` and replays that exact
// race: sync first, then `resize(withOldSuperviewSize: oldSize)`.
@MainActor
private func expectPanelContentShellPinsToParentBounds(usesGlass: Bool) {
    let width = PrismPresentation.popoverWidth
    let initialHeight: CGFloat = 568
    let child = NSView(frame: NSRect(x: 0, y: 0, width: width, height: initialHeight))
    let shell = PrismPanelShellView(
        content: child,
        cornerRadius: PrismPresentation.floatingPanelCornerRadius,
        usesGlass: usesGlass,
        appearance: nil
    )
    let panel = NSPanel(
        contentRect: NSRect(x: 0, y: 0, width: width, height: initialHeight),
        styleMask: [.borderless, .nonactivatingPanel],
        backing: .buffered,
        defer: false
    )
    panel.isReleasedWhenClosed = false
    panel.level = .statusBar
    panel.contentView = shell
    // The V-R1-P1 stack capture shows `-[NSWindow setContentView:]` stamping
    // `[.width, .height]` (rawValue 18) on the content view, which is what turns
    // `NSNextStepFrame`'s old-size delta into a second height increment. Stamp
    // it here too so the repro keeps its teeth on builds where the private
    // frame view skips that step.
    shell.autoresizingMask = [.width, .height]
    panel.setFrame(NSRect(x: 0, y: 0, width: width, height: initialHeight), display: false)
    shell.layoutSubtreeIfNeeded()

    #expect(panel.contentView === shell)

    var oldHeight = initialHeight
    for newHeight in [CGFloat(568), 724, 568, 703, 724] {
        let newSize = NSSize(width: width, height: newHeight)
        let expected = NSRect(origin: .zero, size: newSize)
        panel.setFrame(expected, display: false)
        // Replay `NSNextStepFrame`'s deferred pass: `syncFrames` runs to the
        // new size first, then the parent re-announces its resize with the old
        // size. The override must ignore that delta and pin to live bounds.
        shell.syncFrames(to: newSize)
        shell.resize(withOldSuperviewSize: NSSize(width: width, height: oldHeight))
        let context = "at \(newHeight) pt (glass: \(usesGlass), old: \(oldHeight))"
        // The deferred pass itself must already be pinned: a default AppKit
        // resize would momentarily report `H_new + Δ` here, and the window's
        // layout engine only repairs `shell.frame` afterwards — by then the
        // wrappers and the hosting view have already been synced to the bloat.
        #expect(shell.frame == expected, "shell inflated during the deferred resize \(context)")
        #expect(child.frame == expected, "content inflated during the deferred resize \(context)")
        shell.layoutSubtreeIfNeeded()

        #expect(shell.frame == expected, "shell frame inflated into H_new + Δ \(context)")
        #expect(shell.frame.origin == .zero, "shell origin drifted \(context)")
        #expect(shell.frame.height == newHeight, "shell height drifted \(context)")
        #expect(child.frame == expected, "content frame inflated into H_new + Δ \(context)")
        #expect(child.frame.origin.y == 0, "content pushed off the top edge \(context)")
        #expect(child.frame.height == newHeight, "content height drifted \(context)")
        oldHeight = newHeight
    }
    panel.contentView = nil
}

@MainActor
@Test func panelContentShellPinsToParentBoundsWithGlass() {
    expectPanelContentShellPinsToParentBounds(usesGlass: true)
}

@MainActor
@Test func panelContentShellPinsToParentBoundsWithoutGlass() {
    expectPanelContentShellPinsToParentBounds(usesGlass: false)
}

// MARK: - 1.1.1 UI language, caching, expansion and rendering regressions

@MainActor
@Test func uiModelEffectiveLanguageResolvesPreferenceAndStringsAreComplete() {
    var settings = AppSettings()
    settings.interfaceLanguage = .simplifiedChinese
    let model = PrismUIModel(settings: settings)
    #expect(model.effectiveLanguage == .simplifiedChinese)

    settings.interfaceLanguage = .english
    model.updateSettings(settings)
    #expect(model.effectiveLanguage == .english)

    settings.interfaceLanguage = .system
    model.updateSettings(settings)
    let expectedSystem: PrismLanguage = Locale.preferredLanguages.first?.lowercased().hasPrefix("zh") == true
        ? .simplifiedChinese : .english
    #expect(model.effectiveLanguage == expectedSystem)

    let entries: [PrismStrings.Entry] = [
        .appName, .live, .sectionProxy, .sectionServices, .sectionHealth, .sectionTrend, .sectionProviders,
        .metricJitter, .metricLoss, .metricUptime, .metricAlerts, .lossShort,
        .officialDegraded, .officialOutage, .officialMaintenance, .officialJumpHint, .officialStatus,
        .appearanceLanguage, .language, .languageFollowSystem, .languageSimplifiedChinese, .languageEnglish,
        .updated, .detail, .refresh, .settings, .trend, .health, .score,
    ]
    for language: PrismLanguage in [.simplifiedChinese, .english] {
        let strings = PrismStrings(language: language)
        for entry in entries {
            #expect(!strings(entry).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        #expect(!strings(.lossShort, "0%").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
    let zh = PrismStrings(language: .simplifiedChinese)
    let en = PrismStrings(language: .english)
    #expect(zh(.sectionProviders) == "服务商")
    #expect(en(.sectionProviders) == "Providers")
    #expect(zh(.officialDegraded) == "官方降级")
    #expect(en(.officialDegraded) == "Degraded")
    #expect(zh(.lossShort, "0%") == "0% 失败")
    #expect(en(.lossShort, "0%") == "0% loss")
}

@MainActor
@Test func englishMenuBarPresentationLocalizesTooltipAndAccessibility() {
    func containsChinese(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            (0x4E00...0x9FFF).contains(scalar.value) || (0x3400...0x4DBF).contains(scalar.value)
                || (0x3000...0x303F).contains(scalar.value) || (0xFF00...0xFFEF).contains(scalar.value)
        }
    }
    let now = Date()
    let windows = [
        makeWindow(service: .chatgpt, latencyMs: 480, lastSuccessAt: now),
        makeWindow(
            service: .claude, latencyMs: nil, valid: 1, success: 0,
            timeout: 1, category: .timeout, lastSuccessAt: nil
        ),
        makeWaitingWindow(service: .gemini),
        makeWaitingWindow(service: .antigravity),
    ]
    let summary = MenuBarSummaryCalculator().summary(
        for: windows, enabledServices: allServices, now: now
    )
    let official = AggregatedOfficialStatus(
        health: .operational, freshness: .fresh, operationalCount: 4,
        summaryText: "全部 4 项官方确认正常"
    )
    let configuration = MenuBarConfiguration(
        showLogo: true, showLatency: true, showOfficialStatusIndicator: true,
        indicatorStyle: .singleDot
    )
    let presentation = PrismMenuBarPresentation(
        summary: summary, configuration: configuration, officialStatus: official,
        dots: [MenuBarIndicatorDotModel(label: "OpenAI", health: .operational)],
        language: .english
    )

    #expect(!containsChinese(presentation.tooltip))
    #expect(!containsChinese(presentation.accessibilityValue))
    #expect(presentation.tooltip.contains("Combined latency"))
    #expect(presentation.tooltip.contains("Sampling"))
    #expect(presentation.tooltip.contains("All 4 officially confirmed healthy"))
    #expect(presentation.tooltip.contains("OpenAI · Operational"))
    #expect(presentation.accessibilityValue.contains("Combined latency"))
    #expect(presentation.accessibilityValue.contains("1 of 4 enabled services"))
    #expect(presentation.accessibilityValue.contains("All 4 officially confirmed healthy"))
    #expect(presentation.accessibilityValue.contains("OpenAI · Operational"))
}

@Test func englishSamplingProgressCopyIsCompactForSingleLineHealthHeader() {
    let en = PrismStrings(language: .english)
    let progress = en(.samplingProgress, "0", "10")
    #expect(progress == "Sampling (0/10)")
    #expect(!progress.contains("\n"))
    #expect(progress.count <= 16)
    let zh = PrismStrings(language: .simplifiedChinese)
    #expect(zh(.samplingProgress, "0", "10") == "采样中（0/10）")
}

@MainActor
@Test func uiModelPlotSeriesCacheHitsAndInvalidatesWhenSamplesChange() {
    var settings = AppSettings()
    settings.enabledServices = [.chatgpt]
    let model = PrismUIModel(settings: settings)
    let now = Date()
    let epoch = RouteEpochID()
    model.serviceWindows = [
        .chatgpt: makeWindow(
            service: .chatgpt, endpointID: "chatgpt.website", latencyMs: 240, lastSuccessAt: now
        ),
    ]
    model.recentSamples[.chatgpt] = [
        makeSample(epoch: epoch, latencyMs: 120, at: now.addingTimeInterval(-30)),
        makeSample(epoch: epoch, latencyMs: 240, at: now.addingTimeInterval(-20)),
    ]

    let first = model.plotSeries(for: .chatgpt, range: .fiveMinutes, now: now)
    #expect(model.plotSeriesBuilds == 1)
    #expect(model.plotSeriesCacheHits == 0)

    // Same samples, later `now`: O(1) cache hit, identical result.
    let second = model.plotSeries(for: .chatgpt, range: .fiveMinutes, now: now.addingTimeInterval(7))
    #expect(model.plotSeriesBuilds == 1)
    #expect(model.plotSeriesCacheHits == 1)
    #expect(second.trend == first.trend)
    #expect(second.strokes.count == first.strokes.count)
    #expect(second.readings.count == first.readings.count)

    // A new sample invalidates the cache and rebuilds with the new sample.
    model.recentSamples[.chatgpt]?.append(
        makeSample(epoch: epoch, latencyMs: 300, at: now.addingTimeInterval(-5))
    )
    let third = model.plotSeries(for: .chatgpt, range: .fiveMinutes, now: now)
    #expect(model.plotSeriesBuilds == 2)
    #expect(third.trend != first.trend)
    #expect(third.readings.count == first.readings.count + 1)
    #expect(third.trend.latestLatencyMs == 300)
}

@MainActor
@Test func serviceStatusExpansionTogglesAndPopoverRendersOfficialImpact() {
    let now = Date()
    var settings = AppSettings()
    settings.enabledServices = Set(ServiceID.allCases)
    let model = PrismUIModel(settings: settings)
    model.serviceWindows = Dictionary(uniqueKeysWithValues: ServiceID.allCases.map { service in
        (service, makeWindow(service: service, latencyMs: 180, lastSuccessAt: now))
    })
    let component = ServiceComponent(
        id: "chatgpt", providerID: .openai, groupID: "chatgpt",
        displayName: "ChatGPT", officialName: "ChatGPT",
        currentStatus: .degradedPerformance, dataSource: .officialStatuspageJSON
    )
    let group = ServiceProductGroup(
        id: "chatgpt", providerID: .openai, displayName: "ChatGPT",
        components: [component], aggregateStatus: .degradedPerformance
    )
    model.providerSnapshots[.openai] = StatusProviderSnapshot(
        id: .openai, displayName: "OpenAI", officialURL: StatusProviderID.openai.officialURL,
        statusSource: .officialStatuspageJSON, sourceConfidence: .componentLevelVerified,
        overallStatus: .degradedPerformance, productGroups: [group],
        lastValidatedAt: now, freshness: .fresh
    )

    // Full-row expansion helpers used by the custom header controls.
    model.expandedProviderIDs = []
    model.expandedGroupIDs = []
    model.toggleProviderExpansion(.openai)
    #expect(model.expandedProviderIDs == [.openai])
    model.toggleProviderExpansion(.openai)
    #expect(model.expandedProviderIDs.isEmpty)
    model.toggleGroupExpansion("openai:product:chatgpt")
    #expect(model.expandedGroupIDs == ["openai:product:chatgpt"])
    model.toggleGroupExpansion("openai:product:chatgpt")
    #expect(model.expandedGroupIDs.isEmpty)

    let panelSize = CGSize(
        width: PrismPresentation.popoverWidth,
        height: PrismPresentation.defaultPopoverMaximumHeight
    )
    // Network overview with an official degraded badge on the ChatGPT row.
    model.selectedMainTab = .network
    let networkHost = NSHostingView(rootView: PrismPopoverView(model: model))
    networkHost.frame = NSRect(origin: .zero, size: panelSize)
    networkHost.layoutSubtreeIfNeeded()
    #expect(networkHost.bounds.width == panelSize.width)

    // Service status tab with every level expanded.
    model.selectedMainTab = .serviceStatus
    model.expandedProviderIDs = [.openai]
    model.expandedGroupIDs = ["openai:product:chatgpt"]
    let statusHost = NSHostingView(rootView: PrismPopoverView(model: model))
    statusHost.frame = NSRect(origin: .zero, size: panelSize)
    statusHost.layoutSubtreeIfNeeded()
    #expect(statusHost.bounds.height == panelSize.height)

    // English mode renders the same surfaces without crashing.
    var english = model.settings
    english.interfaceLanguage = .english
    model.updateSettings(english)
    #expect(model.effectiveLanguage == .english)
    let settingsHost = NSHostingView(rootView: PrismSettingsView(model: model))
    settingsHost.frame = NSRect(
        origin: .zero,
        size: CGSize(width: PrismPresentation.settingsWidth, height: PrismPresentation.settingsHeight)
    )
    settingsHost.layoutSubtreeIfNeeded()
    #expect(settingsHost.bounds.width == PrismPresentation.settingsWidth)
}

@MainActor
@Test func heightReportCoordinatorClampsAndOnlyReportsMeaningfulChanges() {
    var reports: [CGFloat] = []
    let coordinator = HeightReportCoordinator(maximumTrackedHeight: PrismPresentation.defaultPopoverMaximumHeight + 32, onContentHeightChange: { reports.append($0) })
    coordinator.updateToolbarHeight(100)
    #expect(reports.isEmpty)
    coordinator.updateScrollContentHeight(300)
    #expect(reports == [400])

    coordinator.updateScrollContentHeight(300.4)
    #expect(reports == [400])
    coordinator.updateScrollContentHeight(301)
    #expect(reports == [400, 401])

    coordinator.updateScrollContentHeight(10_000)
    #expect(reports == [400, 401, PrismPresentation.defaultPopoverMaximumHeight + 32])
    coordinator.updateScrollContentHeight(12_000)
    coordinator.updateToolbarHeight(120)
    #expect(reports.count == 3)
}

@MainActor
@Test(arguments: [InterfaceLanguagePreference.english, .simplifiedChinese])
func aboutPageRendersSoftwareUpdateStates(language: InterfaceLanguagePreference) throws {
    let model = PrismUIModel(settings: AppSettings(interfaceLanguage: language), defaultUpdateRepository: "")
    let stable = try #require(PrismSemanticVersion("1.2.0"))
    let release = PrismReleaseInfo(
        tagName: "v1.2.0", version: stable, title: "Prism 1.2", notesSummary: "Release notes",
        publishedAt: .now, htmlURL: try #require(URL(string: "https://github.com/example/Prism/releases/tag/v1.2.0"))
    )
    let strings = PrismStrings(language: model.effectiveLanguage)
    let english = language == .english
    #expect(strings(.softwareUpdates) == (english ? "Software Updates" : "软件更新"))
    #expect(strings(.updateDownloadOnGitHub) == (english ? "Download on GitHub" : "前往 GitHub 下载"))
    #expect(strings(.updateManualSigningNote).contains("Prism.app"))
    #expect(strings(.updateInstallNote).contains("SHA-256"))
    #expect(strings(.updateInstall) == (english ? "Download & Install" : "下载并安装更新"))
    #expect(strings(.updateCurrent) == (english ? "You’re up to date" : "已是最新版本"))
    #expect(strings(.updateConfigure).contains("owner/repo"))
    #expect(strings(.updateCheck) == (english ? "Check for Updates" : "检查更新"))
    #expect(PrismUIModel().defaultUpdateRepository == "JQBuilds/Prism")

    let states: [PrismUpdateState] = [
        .notConfigured, .idle, .checking, .upToDate(currentVersion: "1.1.1", checkedAt: .now),
        .available(release), .downloading(release, progress: 0.5), .downloading(release, progress: nil),
        .verifying(release), .installing(release),
        .readyManualInstall(release, downloadedFileURL: nil, reason: "Manual fallback"),
        .failed("Network unavailable"),
    ]
    for trust in [PrismUpdateTrustStatus.adHocSigned, .manualGitHubDownloadOnly(reason: .unpackagedBuild)] {
        model.updateTrustStatus = trust
        for state in states {
            model.updateState = state
            model.requestedSettingsSection = .about
            let settings = NSHostingView(rootView: PrismSettingsView(model: model))
            settings.frame = NSRect(
                x: 0, y: 0, width: PrismPresentation.settingsWidth, height: PrismPresentation.settingsHeight
            )
            settings.layoutSubtreeIfNeeded()
            #expect(settings.bounds.size.width == PrismPresentation.settingsWidth)
            #expect(settings.fittingSize.height > 0)
        }
    }
}

@MainActor
@Test func panelUsesAvailableHeightAndStackedStatusStaysAligned() throws {
    let screen = CGRect(x: 0, y: 0, width: 2048, height: 1200)
    let visible = CGRect(x: 0, y: 0, width: 2048, height: 1170)
    let h = PrismFloatingPanelLayout.panelHeight(contentHeight: 950, fitting: visible, screenFrame: screen)
    #expect(h == 950)
    let clamped = PrismFloatingPanelLayout.panelHeight(contentHeight: 1500, fitting: visible, screenFrame: screen)
    #expect(clamped < 1170)
    let config = MenuBarConfiguration(indicatorStyle: .belowLatency)
    let a = PrismMenuBarLayoutEngine.measure(configuration: config, tier: .threeDigits, dotCount: 4)
    let b = PrismMenuBarLayoutEngine.measure(configuration: config, tier: .capped, dotCount: 4)
    #expect(a.width < b.width)
    #expect(a.dotFrames.count == 3)
    let latency = try #require(a.latencyFrame)
    let logo = try #require(a.logoFrame)
    #expect(latency.minX - logo.maxX <= 2)
    let sameTier = PrismMenuBarLayoutEngine.measure(
        configuration: config, tier: PrismMenuBarLatencyTier(latencyMs: 947), dotCount: 3
    )
    #expect(sameTier == a)
    for reading in ["396 ms", "947 ms", "999 ms"] {
        let line = PrismMenuBarTypography.line(reading, compactStack: true)
        #expect(PrismMenuBarTypography.bounds(of: line).width + 0.5 <= latency.width)
    }
    let rightmost = try #require(a.dotFrames.last)
    #expect(rightmost.midY < latency.midY)
    #expect(abs(rightmost.maxX - latency.maxX) <= 0.5)
    #expect(rightmost.minY >= 3.0)
    #expect(latency.maxY <= 22.0)

    let tall = PrismMenuBarLayoutEngine.measure(configuration: config, tier: .fourDigits, dotCount: 3, height: 24)
    let tallLatency = try #require(tall.latencyFrame)
    let tallDot = try #require(tall.dotFrames.last)
    #expect(tallDot.minY >= 4.0)
    #expect(tallDot.maxY <= tallLatency.minY + 0.5)
    #expect(tallLatency.maxY <= 24.0)

    #expect(PrismStrings(language: .simplifiedChinese)(.metricAlerts) == "异常服务")
    #expect(PrismStrings(language: .english)(.metricAlerts) == "Affected")
}

@MainActor
@Test(arguments: [
    (InterfaceLanguagePreference.simplifiedChinese, AppearancePreference.light),
    (.simplifiedChinese, .dark),
    (.english, .light),
    (.english, .dark),
])
func providerOverviewSparklinesUseWiderConsistentWidthAcrossEdgeCases(
    language: InterfaceLanguagePreference,
    appearance: AppearancePreference
) {
    // 1.6x-1.8x of the previous 50 pt width while keeping an 18 pt row height and 392 pt panel width.
    #expect(PrismSparkline.rowWidth == 82)
    #expect((80...90).contains(PrismSparkline.rowWidth))
    #expect(PrismSparkline.rowHeight == 18)
    #expect(PrismPresentation.popoverWidth == 392)

    let now = Date()
    let longNode = "超长本地化演示出口节点 · Tokyo-West-Edge-01 (Relay)"
    let epoch = RouteEpochID()
    var settings = AppSettings()
    settings.interfaceLanguage = language
    settings.appearancePreference = appearance
    settings.enabledServices = [.chatgpt, .claude] // Gemini disabled to cover empty slot

    let model = PrismUIModel(settings: settings)
    model.recentSamples[.chatgpt] = []
    model.recentSamples[.claude] = [
        makeSample(service: .claude, endpointID: "claude.primary", epoch: epoch, latencyMs: 280, at: now.addingTimeInterval(-30)),
        makeSample(service: .claude, endpointID: "claude.primary", epoch: epoch, latencyMs: 360, at: now.addingTimeInterval(-10)),
    ]
    model.serviceWindows = [
        .chatgpt: makeWaitingWindow(service: .chatgpt),
        .claude: makeWindow(service: .claude, endpointID: "claude.primary", latencyMs: 360, valid: 2, success: 2, lastSuccessAt: now),
    ]
    model.proxySnapshot = ProxySnapshot(
        capturedAt: now, sourceKind: .mihomoUnixSocket, mode: .rule,
        isControllerReachable: true, isProxyPortConfigured: true, primaryDisplayNode: longNode,
        isMultiNodeSplit: true,
        serviceRoutes: [
            .chatgpt: ResolvedRoute(
                serviceID: .chatgpt, routeEpochID: epoch, pathID: "p0",
                displayNodeName: longNode, displayGroupChain: ["演示策略", longNode],
                mode: .rule, sourceKind: .mihomoUnixSocket, evidenceLevel: .verifiedConnection,
                isDirect: false, isMultiHop: false, resolvedAt: now
            ),
            .claude: ResolvedRoute(
                serviceID: .claude, routeEpochID: epoch, pathID: "p1",
                displayNodeName: longNode, displayGroupChain: ["演示策略", longNode],
                mode: .rule, sourceKind: .mihomoUnixSocket, evidenceLevel: .verifiedConnection,
                isDirect: false, isMultiHop: false, resolvedAt: now
            ),
        ],
        statusSummary: "ok"
    )
    let component = ServiceComponent(
        id: "chatgpt", providerID: .openai, groupID: "chatgpt",
        displayName: "ChatGPT", officialName: "ChatGPT",
        currentStatus: .degradedPerformance, dataSource: .officialStatuspageJSON
    )
    model.providerSnapshots[.openai] = StatusProviderSnapshot(
        id: .openai, displayName: "OpenAI", officialURL: StatusProviderID.openai.officialURL,
        statusSource: .officialStatuspageJSON, sourceConfidence: .componentLevelVerified,
        overallStatus: .degradedPerformance,
        productGroups: [ServiceProductGroup(id: "chatgpt", providerID: .openai, displayName: "ChatGPT",
                                            components: [component], aggregateStatus: .degradedPerformance)],
        lastValidatedAt: now, freshness: .fresh
    )

    let panelSize = CGSize(
        width: PrismPresentation.popoverWidth,
        height: PrismPresentation.defaultPopoverMaximumHeight
    )
    let host = NSHostingView(rootView: PrismPopoverView(model: model))
    host.appearance = PrismPresentation.windowAppearance(for: appearance)
    host.frame = NSRect(origin: .zero, size: panelSize)
    host.layoutSubtreeIfNeeded()
    #expect(host.bounds.width == PrismPresentation.popoverWidth)
    #expect(host.fittingSize.height > 0)
}
