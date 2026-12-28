import AppKit
import Foundation
import PrismCore
import PrismMetrics
import SwiftUI
import Testing
@testable import PrismUI

@MainActor
@Test(arguments: [InterfaceLanguagePreference.simplifiedChinese, .english])
func icmpModeScopeAndReasonLabelsAreLocalized(language: InterfaceLanguagePreference) throws {
    let strings = PrismStrings(language: language == .simplifiedChinese ? .simplifiedChinese : .english)
    let zh = language == .simplifiedChinese
    #expect(strings(.icmpProbeMode) == (zh ? "探测模式" : "Probe mode"))
    #expect(strings(.icmpModeAutomatic) == (zh ? "自动识别实际入口" : "Automatic (verified entry)"))
    #expect(strings(.icmpModeManual).contains(zh ? "仅测配置端点" : "configured endpoint only"))
    #expect(strings(.icmpScopeVerified) == (zh ? "实际入口" : "Verified entry"))
    #expect(strings(.icmpScopeConfigured).contains(zh ? "未核验路由" : "route not verified"))
    #expect(strings(.icmpMappingAmbiguous) == (zh ? "入口映射不唯一" : "Entry mapping ambiguous"))
    #expect(strings(.icmpDirectRoute) == (zh ? "直连路径无代理入口" : "Direct route has no proxy entry"))
    #expect(strings(.icmpManualInvalid) == (zh ? "手动端点无效或未填写" : "Manual endpoint missing or invalid"))
    #expect(strings(.icmpTrustedConfigUnavailable) == (zh ? "本机可信配置不可用" : "Trusted local config unavailable"))
    #expect(strings(.icmpTrustedConfigAmbiguous) == (zh ? "本机配置映射不唯一" : "Trusted local config mapping ambiguous"))
    #expect(strings(.icmpTrustLocalConfig).contains(zh ? "只读" : "read-only"))
    #expect(strings(.icmpTrustLocalConfigNote).contains(zh ? "不保存公网 IP" : "raw public IPs are not"))
    #expect(strings(.icmpSamplesWithScope, "12", strings(.icmpScopeConfigured)).contains("12"))
    #expect(strings(.icmpSamplingWithScope, "2", "5", strings(.icmpScopeVerified)).contains("2/5"))
    #expect(strings(.icmpStatusAuthorized, "203.0.113.10").contains("203.0.113.10"))
    #expect(strings(.icmpDetailEntryUnknown).contains(zh ? "回环" : "loopback"))
    #expect(strings(.icmpModeManualNote).contains(zh ? "不代表已核验实际代理路由" : "does not verify the actual proxy route"))
    #expect(strings(.badICMPEntryIPv4).contains("127.0.0.1"))
}

@MainActor
private func renderSettings(_ model: PrismUIModel) {
    let host = NSHostingView(rootView: PrismSettingsView(model: model))
    host.frame = NSRect(
        x: 0, y: 0, width: PrismPresentation.settingsWidth, height: PrismPresentation.settingsHeight
    )
    host.layoutSubtreeIfNeeded()
    #expect(host.bounds.size.width == PrismPresentation.settingsWidth)
    #expect(host.fittingSize.height > 0)
}

@MainActor
@Test func icmpSettingsRenderAutomaticAndManualStatesWithScope() throws {
    let model = PrismUIModel(settings: AppSettings(
        isICMPEnabled: true, allowedICMPEntryHost: "203.0.113.10", icmpProbeMode: .automatic
    ))
    model.requestedSettingsSection = .proxy
    model.icmpStatus = .unavailable(.entryHostUnidentified)
    model.icmpScope = nil
    renderSettings(model)

    model.icmpStatus = .sampling(entryID: "verified-entry", sentCount: 2, minSamples: 5)
    model.icmpScope = .verifiedEntry
    renderSettings(model)

    model.icmpStatus = .available(
        entryID: "verified-entry", lossRate: 0, rttP50Ms: 12, sampleCount: 6, updatedAt: .now
    )
    model.icmpScope = .verifiedEntry
    renderSettings(model)

    var settings = model.settings
    settings.icmpProbeMode = .manualAuthorized
    model.updateSettings(settings)
    model.icmpScope = .configuredEndpoint
    model.icmpStatus = .available(
        entryID: "configured-endpoint", lossRate: 0.2, rttP50Ms: 20, sampleCount: 8, updatedAt: .now
    )
    renderSettings(model)

    model.icmpStatus = .unavailable(.manualEndpointInvalid)
    model.icmpScope = nil
    renderSettings(model)

    model.icmpStatus = .unavailable(.entryMappingAmbiguous)
    renderSettings(model)

    var trusted = model.settings
    trusted.icmpProbeMode = .automatic
    trusted.icmpTrustLocalConfig = true
    model.updateSettings(trusted)
    model.icmpStatus = .available(
        entryID: "verified-entry", lossRate: 0, rttP50Ms: 18, sampleCount: 10, updatedAt: .now
    )
    model.icmpScope = .verifiedEntry
    renderSettings(model)
    model.icmpStatus = .unavailable(.trustedConfigUnavailable)
    model.icmpScope = nil
    renderSettings(model)
    model.icmpStatus = .unavailable(.trustedConfigAmbiguous)
    renderSettings(model)
}

@MainActor
@Test func icmpReadingRendersScopeAndEveryUnavailableReason() {
    let statuses: [IcmpLinkStatus] = [
        .available(entryID: "verified-entry", lossRate: 0.1, rttP50Ms: 15, sampleCount: 20, updatedAt: .now),
        .sampling(entryID: "configured-endpoint", sentCount: 3, minSamples: 5),
        .unavailable(.disabled), .unavailable(.entryHostUnidentified), .unavailable(.entryMappingAmbiguous),
        .unavailable(.directRoute), .unavailable(.entryNotPermitted), .unavailable(.manualEndpointInvalid),
        .unavailable(.trustedConfigUnavailable), .unavailable(.trustedConfigAmbiguous),
        .unavailable(.socketPermissionDenied), .unavailable(.icmpFilteredOrRateLimited), .unavailable(.localOffline),
    ]
    let scopes: [IcmpMeasurementScope?] = [.verifiedEntry, .configuredEndpoint, nil]
    for scope in scopes {
        for status in statuses {
            let host = NSHostingView(rootView: PrismICMPReading(status: status, scope: scope))
            host.frame = NSRect(x: 0, y: 0, width: 320, height: 44)
            host.layoutSubtreeIfNeeded()
            #expect(host.fittingSize.width > 0)
            #expect(host.fittingSize.height > 0)
        }
    }
}
