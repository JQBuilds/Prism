import AppKit
import Foundation
import PrismCore
import PrismMetrics
import SwiftUI
import Testing
@testable import PrismUI

@MainActor
private func appKitPopupButtons(in view: NSView) -> [NSPopUpButton] {
    var found: [NSPopUpButton] = []
    if let button = view as? NSPopUpButton { found.append(button) }
    for subview in view.subviews { found += appKitPopupButtons(in: subview) }
    return found
}

@MainActor
@Test func overviewPanelUsesNoNativePopupMenus() async throws {
    // The trend range/service filters used SwiftUI `Menu` (NSPopUpButton).
    // Selecting another range changed the popup title width while NSMenu was
    // still tracking; SwiftUI then updated the hosting view's content-size
    // constraints inside AppKit's update-constraints pass and AppKit aborted
    // with "more Update Constraints passes than views" (Prism 1.2.9 crash).
    // The filters now render as in-panel dropdowns with no popup button.
    for language in [InterfaceLanguagePreference.simplifiedChinese, .english] {
        let model = await PrismVisualDemoFactory.makeModel(scenario: .normal)
        model.settings.interfaceLanguage = language
        let host = NSHostingView(rootView: PrismPopoverView(model: model, isVisualDemo: true))
        host.frame = NSRect(x: 0, y: 0, width: PrismPresentation.popoverWidth, height: 900)
        host.layoutSubtreeIfNeeded()
        host.displayIfNeeded()
        #expect(appKitPopupButtons(in: host).isEmpty)
    }
}

@MainActor
@Test func rangeSwitchingRebuildsSeriesForEveryWindow() async throws {
    let model = await PrismVisualDemoFactory.makeModel(scenario: .anomaly)
    let services = StatusProviderID.independentlyReported.map(\.relatedServiceID)
    let sequence: [ChartTimeRange] = [
        .fiveMinutes, .fifteenMinutes, .twentyFourHours, .fifteenMinutes,
        .oneHour, .fiveMinutes, .twentyFourHours, .fifteenMinutes,
    ]
    for range in sequence {
        model.selectedTimeRange = range
        let series = services.map { model.plotSeries(for: $0, range: range, now: .now) }
        #expect(series.count == services.count)
    }
    #expect(model.selectedTimeRange == .fifteenMinutes)
}
