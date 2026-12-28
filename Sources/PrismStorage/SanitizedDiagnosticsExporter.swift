import Foundation
import PrismCore
import PrismMetrics

public enum DiagnosticsExportFormat: String, Sendable, Codable, CaseIterable {
    case json, markdown
}

public struct SanitizedProxySummary: Codable, Sendable, Hashable {
    public let mode: String
    public let sourceKind: String
    public let controllerReachable: Bool
    public let proxyPortConfigured: Bool
    public let tunEnabled: Bool?
    public let tunStack: String?
    public let isMultiNodeSplit: Bool
    public let statusSummary: String
}

public struct SanitizedSettingsSummary: Codable, Sendable, Hashable {
    public let menuBarDisplayMode: String
    public let retentionPolicy: String
    public let enabledServices: [String]
    public let expandedProbeIntervalSeconds: Double
    public let collapsedProbeIntervalSeconds: Double
    public let probeTimeoutSeconds: Double
    public let energySavingEnabled: Bool
    public let notificationsEnabled: Bool
    public let antigravityChannel: String
    public let icmpEnabled: Bool
    public let icmpProbeMode: String
    public let icmpEntryAuthorized: Bool
    public let icmpTrustLocalConfig: Bool
    public let appearancePreference: String
}

public struct SanitizedServiceSummary: Codable, Sendable, Hashable {
    public let serviceID: String
    public let endpointID: String
    public let pathID: String
    public let windowDescription: String
    public let validSampleCount: Int
    public let successSampleCount: Int
    public let nonTimeoutFailureCount: Int
    public let timeoutCount: Int
    public let requestSuccessRate: String
    public let requestFailureRate: String
    public let nonTimeoutErrorRate: String
    public let timeoutRate: String
    public let latestLatencyMs: Double?
    public let meanLatencyMs: Double?
    public let p50LatencyMs: Double?
    public let p95LatencyMs: Double?
    public let minLatencyMs: Double?
    public let maxLatencyMs: Double?
    public let jitterMs: Double?
    public let adjacentPairCount: Int
    public let consecutiveFailureCount: Int
    public let maxBurstFailureStreak: Int
    public let latestCategory: String?
    public let latestFailureReason: String?
    public let score: String
    public let isRateLimited: Bool
    public let isStale: Bool
}

public struct SanitizedFindingSummary: Codable, Sendable, Hashable {
    public let code: String
    public let severity: String
    public let title: String
    public let detail: String
    public let affectedServices: [String]
    public let evidenceSummary: String
}

public struct SanitizedSampleSummary: Codable, Sendable, Hashable {
    public let timestamp: Date
    public let serviceID: String
    public let endpointID: String
    public let pathID: String
    public let category: String
    public let httpStatusCode: Int?
    public let totalDurationMs: Double?
    public let failureReasonSummary: String?
    public let connectionMode: String
    public let isConnectionReused: Bool
}

public struct SanitizedDiagnosticsReport: Codable, Sendable, Hashable {
    public let generatedAt: Date
    public let appVersion: String
    public let systemVersion: String
    public let proxy: SanitizedProxySummary?
    public let settings: SanitizedSettingsSummary
    public let services: [SanitizedServiceSummary]
    public let findings: [SanitizedFindingSummary]
    public let recentSamples: [SanitizedSampleSummary]
    public let statusSchemaDiagnostics: [String: StatusSchemaDiagnostics]?
}

/// Produces a fully redacted JSON or Markdown report. Every string is passed
/// through `PrivacySanitizer`, the serialized document is redacted once more,
/// and real node names, proxy hosts, controller URLs, settings credentials and
/// raw sample bodies never enter the report.
public struct SanitizedDiagnosticsExporter: Sendable {
    public init() {}

    public func report(
        appVersion: String,
        systemVersion: String,
        settings: AppSettings,
        proxy: ProxySnapshot?,
        windows: [ServiceWindowStats],
        diagnostics: [DiagnosticFinding],
        recentSamples: [ProbeSample],
        now: Date = Date()
    ) -> SanitizedDiagnosticsReport {
        report(appVersion: appVersion, systemVersion: systemVersion, settings: settings, proxy: proxy,
               windows: windows, diagnostics: diagnostics, recentSamples: recentSamples,
               statusSchemaDiagnostics: [:], now: now)
    }

    public func report(
        appVersion: String,
        systemVersion: String,
        settings: AppSettings,
        proxy: ProxySnapshot?,
        windows: [ServiceWindowStats],
        diagnostics: [DiagnosticFinding],
        recentSamples: [ProbeSample],
        statusSchemaDiagnostics: [StatusProviderID: StatusSchemaDiagnostics],
        now: Date = Date()
    ) -> SanitizedDiagnosticsReport {
        let redact = PrivacySanitizer.redact
        let proxySummary = proxy.map { snapshot in
            SanitizedProxySummary(
                mode: redact(snapshot.mode.rawValue),
                sourceKind: redact(snapshot.sourceKind.rawValue),
                controllerReachable: snapshot.isControllerReachable,
                proxyPortConfigured: snapshot.isProxyPortConfigured,
                tunEnabled: snapshot.tunEnabled,
                tunStack: snapshot.tunStack.map(redact),
                isMultiNodeSplit: snapshot.isMultiNodeSplit,
                statusSummary: redact(snapshot.statusSummary)
            )
        }
        let settingsSummary = SanitizedSettingsSummary(
            menuBarDisplayMode: redact(settings.menuBarDisplayMode.rawValue),
            retentionPolicy: redact(settings.retentionPolicy.rawValue),
            enabledServices: settings.enabledServices.map(\.rawValue).sorted(),
            expandedProbeIntervalSeconds: settings.expandedProbeIntervalSeconds,
            collapsedProbeIntervalSeconds: settings.collapsedProbeIntervalSeconds,
            probeTimeoutSeconds: settings.probeTimeoutSeconds,
            energySavingEnabled: settings.isEnergySavingEnabled,
            notificationsEnabled: settings.notificationsEnabled,
            antigravityChannel: redact(settings.antigravityChannel.rawValue),
            icmpEnabled: settings.isICMPEnabled,
            icmpProbeMode: redact(settings.icmpProbeMode.rawValue),
            icmpEntryAuthorized: IcmpEntryAddress.isValidRemoteIPv4(settings.authorizedICMPEntryHost ?? ""),
            icmpTrustLocalConfig: settings.icmpTrustLocalConfig,
            appearancePreference: redact(settings.appearancePreference.rawValue)
        )
        let serviceSummaries = windows
            .sorted { lhs, rhs in
                if lhs.serviceID == rhs.serviceID {
                    return lhs.endpointID < rhs.endpointID
                }
                return lhs.serviceID.rawValue < rhs.serviceID.rawValue
            }
            .map { window in
                SanitizedServiceSummary(
                    serviceID: window.serviceID.rawValue,
                    endpointID: redact(window.endpointID),
                    pathID: redact(window.pathID),
                    windowDescription: redact(window.windowDescription),
                    validSampleCount: window.validSampleCount,
                    successSampleCount: window.successSampleCount,
                    nonTimeoutFailureCount: window.nonTimeoutFailureCount,
                    timeoutCount: window.timeoutCount,
                    requestSuccessRate: PrismFormat.percent(window.requestSuccessRate),
                    requestFailureRate: PrismFormat.percent(window.requestFailureRate),
                    nonTimeoutErrorRate: PrismFormat.percent(window.nonTimeoutErrorRate),
                    timeoutRate: PrismFormat.percent(window.timeoutRate),
                    latestLatencyMs: window.latestLatencyMs,
                    meanLatencyMs: window.meanLatencyMs,
                    p50LatencyMs: window.p50LatencyMs,
                    p95LatencyMs: window.p95LatencyMs,
                    minLatencyMs: window.minLatencyMs,
                    maxLatencyMs: window.maxLatencyMs,
                    jitterMs: window.jitterMs,
                    adjacentPairCount: window.adjacentPairCount,
                    consecutiveFailureCount: window.consecutiveFailureCount,
                    maxBurstFailureStreak: window.maxBurstFailureStreak,
                    latestCategory: window.latestCategory.map { redact($0.rawValue) },
                    latestFailureReason: window.latestFailureReason.map(redact),
                    score: redact(PrismFormat.scoreDescription(window.scoreState)),
                    isRateLimited: window.isRateLimited,
                    isStale: window.isStale
                )
            }
        let findingSummaries = diagnostics.map { finding in
            SanitizedFindingSummary(
                code: redact(finding.code),
                severity: finding.severity.rawValue,
                title: redact(finding.title),
                detail: redact(finding.detail),
                affectedServices: finding.affectedServices.map(\.rawValue),
                evidenceSummary: redact(finding.evidenceSummary)
            )
        }
        let sampleSummaries = recentSamples
            .sorted { $0.timestamp > $1.timestamp }
            .prefix(20)
            .map { sample in
                SanitizedSampleSummary(
                    timestamp: sample.timestamp,
                    serviceID: sample.serviceID.rawValue,
                    endpointID: redact(sample.endpointID),
                    pathID: redact(sample.pathID),
                    category: sample.category.rawValue,
                    httpStatusCode: sample.httpStatusCode,
                    totalDurationMs: sample.timing.totalDurationMs,
                    failureReasonSummary: sample.failureReasonSummary.map(redact),
                    connectionMode: sample.connectionMode.rawValue,
                    isConnectionReused: sample.timing.isConnectionReused
                )
            }

        let schema = Dictionary(uniqueKeysWithValues: statusSchemaDiagnostics.map { provider, diagnostics in
            let publicID = LocalOfficialStatusStore.isPublicID
            return (provider.rawValue, StatusSchemaDiagnostics(
                summaryMissingIDs: diagnostics.summaryMissingIDs.filter(publicID),
                unknownComponentIDs: diagnostics.unknownComponentIDs.filter(publicID),
                missingWhitelistProductIDs: diagnostics.missingWhitelistProductIDs.filter(publicID)
            ))
        })
        return SanitizedDiagnosticsReport(
            generatedAt: now,
            appVersion: redact(appVersion),
            systemVersion: redact(systemVersion),
            proxy: proxySummary,
            settings: settingsSummary,
            services: serviceSummaries,
            findings: findingSummaries,
            recentSamples: sampleSummaries,
            statusSchemaDiagnostics: schema.isEmpty ? nil : schema
        )
    }

    public func export(
        format: DiagnosticsExportFormat,
        appVersion: String,
        systemVersion: String,
        settings: AppSettings,
        proxy: ProxySnapshot?,
        windows: [ServiceWindowStats],
        diagnostics: [DiagnosticFinding],
        recentSamples: [ProbeSample],
        now: Date = Date()
    ) -> String {
        export(format: format, appVersion: appVersion, systemVersion: systemVersion, settings: settings, proxy: proxy,
               windows: windows, diagnostics: diagnostics, recentSamples: recentSamples,
               statusSchemaDiagnostics: [:], now: now)
    }

    public func export(
        format: DiagnosticsExportFormat,
        appVersion: String,
        systemVersion: String,
        settings: AppSettings,
        proxy: ProxySnapshot?,
        windows: [ServiceWindowStats],
        diagnostics: [DiagnosticFinding],
        recentSamples: [ProbeSample],
        statusSchemaDiagnostics: [StatusProviderID: StatusSchemaDiagnostics],
        now: Date = Date()
    ) -> String {
        let report = report(
            appVersion: appVersion,
            systemVersion: systemVersion,
            settings: settings,
            proxy: proxy,
            windows: windows,
            diagnostics: diagnostics,
            recentSamples: recentSamples,
            statusSchemaDiagnostics: statusSchemaDiagnostics,
            now: now
        )
        switch format {
        case .json:
            return Self.json(report)
        case .markdown:
            return Self.markdown(report)
        }
    }

    private static func json(_ report: SanitizedDiagnosticsReport) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        let encoded = (try? encoder.encode(report)).flatMap {
            String(data: $0, encoding: .utf8)
        } ?? "{}"
        return PrivacySanitizer.redact(encoded)
    }

    private static func markdown(_ report: SanitizedDiagnosticsReport) -> String {
        var lines: [String] = [
            "# Prism 诊断报告",
            "",
            "- 生成时间：\(ISO8601DateFormatter().string(from: report.generatedAt))",
            "- 应用版本：\(report.appVersion)",
            "- 系统版本：\(report.systemVersion)",
            "",
            "## 设置摘要",
            "- 菜单栏显示：\(report.settings.menuBarDisplayMode)",
            "- 历史保留：\(report.settings.retentionPolicy)",
            "- 启用服务：\(report.settings.enabledServices.joined(separator: ", "))",
            "- 展开/收起探测间隔：\(Int(report.settings.expandedProbeIntervalSeconds))s / \(Int(report.settings.collapsedProbeIntervalSeconds))s",
            "- 探测超时：\(Int(report.settings.probeTimeoutSeconds))s",
            "- 节能模式：\(report.settings.energySavingEnabled ? "开启" : "关闭")",
            "- 通知：\(report.settings.notificationsEnabled ? "开启" : "关闭")",
            "- Antigravity 渠道：\(report.settings.antigravityChannel)",
            "- ICMP：\(report.settings.icmpEnabled ? "开启" : "关闭") · 模式：\(report.settings.icmpProbeMode) · 已授权端点：\(report.settings.icmpEntryAuthorized ? "是" : "否") · 本机可信配置授权：\(report.settings.icmpTrustLocalConfig ? "是" : "否")",
            "- 外观：\(report.settings.appearancePreference)",
            "",
            "## 代理摘要",
        ]
        if let proxy = report.proxy {
            lines.append("- 模式：\(proxy.mode) · 来源：\(proxy.sourceKind)")
            lines.append("- 控制器可达：\(proxy.controllerReachable ? "是" : "否") · 代理端口已配置：\(proxy.proxyPortConfigured ? "是" : "否")")
            lines.append("- TUN：\(proxy.tunEnabled.map { $0 ? "开启" : "关闭" } ?? "未知") · 节点分流：\(proxy.isMultiNodeSplit ? "是" : "否")")
            lines.append("- 状态：\(proxy.statusSummary)")
        } else {
            lines.append("- 尚未获取代理快照")
        }

        lines.append(contentsOf: ["", "## 服务统计"])
        if report.services.isEmpty {
            lines.append("- 暂无服务统计")
        }
        for service in report.services {
            lines.append("")
            lines.append("### \(service.serviceID) · \(service.endpointID)")
            lines.append("- 窗口：\(service.windowDescription)")
            lines.append("- 有效样本：\(service.validSampleCount)（成功 \(service.successSampleCount) · 错误 \(service.nonTimeoutFailureCount) · 超时 \(service.timeoutCount)）")
            lines.append("- 请求成功率：\(service.requestSuccessRate) · 总失败率：\(service.requestFailureRate)（错误 \(service.nonTimeoutErrorRate) · 超时 \(service.timeoutRate)）")
            lines.append("- 延迟：最新 \(PrismFormat.milliseconds(service.latestLatencyMs)) · P50 \(PrismFormat.milliseconds(service.p50LatencyMs)) · P95 \(PrismFormat.milliseconds(service.p95LatencyMs))")
            lines.append("- 抖动：\(PrismFormat.milliseconds(service.jitterMs))（\(service.adjacentPairCount) 个相邻对）")
            lines.append("- 连续失败：\(service.consecutiveFailureCount) · 最长突发：\(service.maxBurstFailureStreak)")
            lines.append("- 最新状态：\(service.latestCategory ?? "无")\(service.isStale ? " · 已过期" : "")")
            lines.append("- 评分：\(service.score)")
        }

        lines.append(contentsOf: ["", "## 诊断结论"])
        if report.findings.isEmpty {
            lines.append("- 暂无诊断结论")
        }
        for finding in report.findings {
            lines.append("- [\(finding.severity)] \(finding.title)（\(finding.code)）")
            lines.append("  - \(finding.detail)")
            lines.append("  - 证据：\(finding.evidenceSummary)")
        }

        lines.append(contentsOf: ["", "## 最近样本"])
        if report.recentSamples.isEmpty {
            lines.append("- 暂无样本")
        }
        for sample in report.recentSamples {
            let reason = sample.failureReasonSummary.map { " · \($0)" } ?? ""
            lines.append("- \(ISO8601DateFormatter().string(from: sample.timestamp)) · \(sample.serviceID) · \(sample.endpointID) · \(sample.category) · \(PrismFormat.milliseconds(sample.totalDurationMs))\(reason)")
        }

        if let schema = report.statusSchemaDiagnostics {
            lines.append(contentsOf: ["", "## 官方状态 Schema"])
            for (provider, diagnostics) in schema.sorted(by: { $0.key < $1.key }) {
                lines.append("- \(provider)")
                lines.append("  - 摘要缺失组件：\(diagnostics.summaryMissingIDs.joined(separator: ", "))")
                lines.append("  - 未识别组件：\(diagnostics.unknownComponentIDs.joined(separator: ", "))")
                lines.append("  - 白名单中缺失的产品：\(diagnostics.missingWhitelistProductIDs.joined(separator: ", "))")
            }
        }
        return PrivacySanitizer.redact(lines.joined(separator: "\n"))
    }
}
