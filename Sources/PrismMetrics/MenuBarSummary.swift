import Foundation
import PrismCore

public enum MenuBarAlertLevel: String, Sendable, Codable, CaseIterable {
    case normal, warning, critical, offline
}

public struct MenuBarServiceLine: Sendable, Hashable {
    public let serviceID: ServiceID
    public let latencyMs: Double?
    public let category: ProbeOutcomeCategory?
    public let isAbnormal: Bool
    public let reason: String?
    public let consecutiveFailureCount: Int
    /// `true` while the service is still waiting for its very first completed
    /// sample (fresh epoch, staggered first round). This is a neutral sampling
    /// state, never an alert.
    public let isAwaitingFirstSample: Bool

    public init(
        serviceID: ServiceID,
        latencyMs: Double?,
        category: ProbeOutcomeCategory?,
        isAbnormal: Bool,
        reason: String?,
        consecutiveFailureCount: Int,
        isAwaitingFirstSample: Bool = false
    ) {
        self.serviceID = serviceID
        self.latencyMs = latencyMs
        self.category = category
        self.isAbnormal = isAbnormal
        self.reason = reason
        self.consecutiveFailureCount = consecutiveFailureCount
        self.isAwaitingFirstSample = isAwaitingFirstSample
    }
}

public struct MenuBarSummary: Sendable, Hashable {
    public let aggregateLatencyMs: Double?
    public let contributingServiceCount: Int
    public let enabledServiceCount: Int
    public let alertLevel: MenuBarAlertLevel
    public let lines: [MenuBarServiceLine]
    public let compactText: String
    public let tooltipText: String
    public let accessibilityDescription: String

    public init(
        aggregateLatencyMs: Double?,
        contributingServiceCount: Int,
        enabledServiceCount: Int,
        alertLevel: MenuBarAlertLevel,
        lines: [MenuBarServiceLine],
        compactText: String,
        tooltipText: String,
        accessibilityDescription: String
    ) {
        self.aggregateLatencyMs = aggregateLatencyMs
        self.contributingServiceCount = contributingServiceCount
        self.enabledServiceCount = enabledServiceCount
        self.alertLevel = alertLevel
        self.lines = lines
        self.compactText = compactText
        self.tooltipText = tooltipText
        self.accessibilityDescription = accessibilityDescription
    }

    public var hasAlert: Bool { alertLevel != .normal }

    public var abnormalServices: [ServiceID] {
        lines.filter(\.isAbnormal).map(\.serviceID)
    }

    /// Services that have not completed their first probe in the current epoch.
    public var awaitingFirstSampleServices: [ServiceID] {
        lines.filter(\.isAwaitingFirstSample).map(\.serviceID)
    }

    /// All enabled services are still collecting their first sample.
    public var isAwaitingFirstSamples: Bool {
        enabledServiceCount > 0 && awaitingFirstSampleServices.count == enabledServiceCount
    }

    /// Fits the frozen 108–116 pt status item: the icon carries the severity and
    /// the text stays short. Complete wording lives in the tooltip and
    /// accessibility value.
    public var statusSymbolName: String {
        switch alertLevel {
        case .normal: "network"
        case .warning: "exclamationmark.triangle"
        case .critical: "exclamationmark.triangle.fill"
        case .offline: "wifi.slash"
        }
    }

    public func localizedTooltipText(english: Bool) -> String {
        english ? Self.englishTooltipText(
            lines: lines, aggregate: aggregateLatencyMs, level: alertLevel,
            enabledCount: enabledServiceCount, contributingCount: contributingServiceCount
        ) : tooltipText
    }

    public func localizedAccessibilityDescription(english: Bool) -> String {
        english ? Self.englishAccessibilityText(
            lines: lines, aggregate: aggregateLatencyMs, level: alertLevel,
            enabledCount: enabledServiceCount, contributingCount: contributingServiceCount
        ) : accessibilityDescription
    }

    private static func englishTooltipText(
        lines: [MenuBarServiceLine],
        aggregate: Double?,
        level: MenuBarAlertLevel,
        enabledCount: Int,
        contributingCount: Int
    ) -> String {
        var parts: [String] = [
            "Combined latency \(PrismFormat.milliseconds(aggregate)) (\(contributingCount)/\(enabledCount) services with valid samples)",
        ]
        for line in lines {
            let serviceName = line.serviceID.displayName
            var text = "\(serviceName): \(PrismFormat.milliseconds(line.latencyMs))"
            if line.isAwaitingFirstSample {
                text += " · Sampling (waiting for first sample)"
            } else if line.isAbnormal {
                text += " · ⚠ \(englishMenuBarReason(for: line))"
            } else if let category = line.category {
                text += " · \(category.displayNameEN)"
            }
            parts.append(text)
        }
        let abnormal = lines.filter(\.isAbnormal)
        let awaiting = lines.filter(\.isAwaitingFirstSample)
        if !abnormal.isEmpty {
            let names = abnormal.map { line in
                "\(line.serviceID.displayName) (\(englishMenuBarReason(for: line)))"
            }.joined(separator: "; ")
            parts.append("Abnormal services (\(abnormal.count)): \(names)")
        } else if !awaiting.isEmpty {
            parts.append(awaiting.count == enabledCount
                ? "All enabled services are sampling"
                : "Sampled services are healthy; \(awaiting.count) more services are sampling")
        } else {
            parts.append("All enabled services are healthy")
        }
        if !awaiting.isEmpty, !abnormal.isEmpty {
            parts.append("\(awaiting.count) more services are still awaiting their first sample")
        }
        if level == .critical {
            parts.append("Overall status: Issue")
        } else if level == .offline {
            parts.append("Overall status: Offline")
        } else if level == .warning {
            parts.append("Overall status: Needs attention")
        }
        return parts.joined(separator: "\n")
    }

    private static func englishAccessibilityText(
        lines: [MenuBarServiceLine],
        aggregate: Double?,
        level: MenuBarAlertLevel,
        enabledCount: Int,
        contributingCount: Int
    ) -> String {
        var sentences: [String] = [
            "Combined latency \(PrismFormat.milliseconds(aggregate)); \(contributingCount) of \(enabledCount) enabled services have valid latency samples.",
        ]
        let awaiting = lines.filter(\.isAwaitingFirstSample)
        for line in lines {
            if line.isAbnormal, line.reason != nil {
                sentences.append("\(line.serviceID.displayName), abnormal, \(englishMenuBarReason(for: line)).")
            } else if line.isAwaitingFirstSample {
                sentences.append("\(line.serviceID.displayName), sampling, waiting for the first probe sample.")
            } else {
                sentences.append("\(line.serviceID.displayName), \(PrismFormat.milliseconds(line.latencyMs)).")
            }
        }
        switch level {
        case .normal:
            if !awaiting.isEmpty {
                sentences.append(awaiting.count == enabledCount
                    ? "Waiting for initial probe samples from all enabled services; no issues found yet."
                    : "Sampled services are healthy; \(awaiting.count) more services are still sampling.")
            } else {
                sentences.append("All enabled services are healthy.")
            }
        case .warning:
            sentences.append("Network needs attention; open Prism for details.")
        case .critical:
            sentences.append("Critical network issue detected; open Prism for details.")
        case .offline:
            sentences.append("Local network or local proxy is currently unavailable.")
        }
        return sentences.joined()
    }
}

public extension MenuBarServiceLine {
    func localizedReason(english: Bool) -> String? {
        guard let reason else { return nil }
        return english ? englishMenuBarReason(for: self) : reason
    }
}

private func englishMenuBarReason(for line: MenuBarServiceLine) -> String {
    if let category = line.category, category.isMenuBarAbnormal {
        return category.displayNameEN
    }
    switch line.reason {
    case "样本过期（>300 秒）":
        return "Samples stale (>300 s)"
    case "无有效样本":
        return "No valid samples"
    case "异常":
        return "Issue"
    case let reason?:
        if let category = ProbeOutcomeCategory.allCases.first(where: { $0.displayNameZH == reason }) {
            return category.displayNameEN
        }
        return "Issue"
    case nil:
        return "Issue"
    }
}

/// Computes the compact menu-bar presentation from the latest window of every
/// enabled service. C-5 is enforced by construction: any failure, timeout,
/// rate-limit, interception, policy block, edge challenge, endpoint drift,
/// redirect anomaly or stale service is surfaced as an alert level and a
/// per-service reason. A healthy-looking median can never hide it.
public struct MenuBarSummaryCalculator: Sendable {
    public static let compactWidthRange: ClosedRange<Double> = 108...116

    public init() {}

    public func summary(
        for windows: [ServiceWindowStats],
        enabledServices: Set<ServiceID>,
        now: Date = Date()
    ) -> MenuBarSummary {
        let enabled = enabledServices.isEmpty
            ? Set(windows.map(\.serviceID))
            : enabledServices
        let orderedServices = ServiceID.allCases.filter(enabled.contains)
        let selected = latestWindowsByService(windows)

        var lines: [MenuBarServiceLine] = []
        for serviceID in orderedServices {
            guard let window = selected[serviceID] else {
                lines.append(.init(
                    serviceID: serviceID, latencyMs: nil, category: nil,
                    isAbnormal: true, reason: "无有效样本", consecutiveFailureCount: 0
                ))
                continue
            }

            let category = window.latestCategory
            // A brand-new epoch has no completed sample yet. The staggered
            // first round deliberately spaces the four services out, so this is
            // a normal sampling state, not a stale or abnormal service. Real
            // stale (>300 s since a completion) and real failure categories
            // still alert below.
            let isAwaitingFirstSample = category == nil && window.validSampleCount == 0
            var isAbnormal = false
            var reason: String?

            if !isAwaitingFirstSample {
                if window.isStale {
                    isAbnormal = true
                    reason = "样本过期（>300 秒）"
                }
                if let category, category.isMenuBarAbnormal {
                    isAbnormal = true
                    reason = category.displayNameZH
                }
            }

            let successIsFresh = window.lastSuccessAt.map {
                now.timeIntervalSince($0) <= ServiceWindowStats.staleAfterSeconds
            } ?? false
            let latencyIsUsable = successIsFresh
                && category?.isExcludedFromFailureStats != true
                && category != .proxyConnectionFailed
            let latency = latencyIsUsable ? window.latestLatencyMs : nil

            lines.append(.init(
                serviceID: serviceID,
                latencyMs: latency,
                category: category,
                isAbnormal: isAbnormal,
                reason: isAbnormal ? reason : nil,
                consecutiveFailureCount: window.consecutiveFailureCount,
                isAwaitingFirstSample: isAwaitingFirstSample
            ))
        }

        let latencies = lines.compactMap(\.latencyMs)
        // While the remaining services wait for their staggered first sample,
        // keep showing the latency of the services that already answered. A
        // single sampled service has a valid median (itself).
        let aggregate = latencies.count == 1
            ? latencies[0]
            : PrismMetricsCalculator.median(latencies)
        let abnormalLines = lines.filter(\.isAbnormal)

        let allOffline = !lines.isEmpty && lines.allSatisfy { line in
            if let window = selected[line.serviceID] {
                return window.latestCategory == .localOffline
                    || window.scoreState == .unavailable(reason: .localNetworkOffline)
            }
            return false
        }
        let proxyUnavailable = selected.values.contains {
            $0.scoreState == .unavailable(reason: .proxyUnavailable)
        }
        let hasLongFailureStreak = lines.contains { $0.consecutiveFailureCount >= 3 }

        let level: MenuBarAlertLevel
        if allOffline {
            level = .offline
        } else if abnormalLines.count >= 2 || hasLongFailureStreak || proxyUnavailable {
            level = .critical
        } else if !abnormalLines.isEmpty {
            level = .warning
        } else {
            // No real anomaly. Services still awaiting their first sample are a
            // normal sampling state and must never raise a warning/critical
            // menu-bar alert on an otherwise healthy network.
            level = .normal
        }

        let compactText: String
        switch level {
        case .offline:
            compactText = "离线"
        case .critical:
            compactText = "异常"
        case .normal, .warning:
            compactText = aggregate.map { PrismFormat.milliseconds($0) } ?? "— ms"
        }

        let tooltip = tooltipText(
            lines: lines, aggregate: aggregate, level: level,
            enabledCount: enabled.count, contributingCount: latencies.count
        )
        let accessibility = accessibilityText(
            lines: lines, aggregate: aggregate, level: level,
            enabledCount: enabled.count, contributingCount: latencies.count
        )

        return MenuBarSummary(
            aggregateLatencyMs: aggregate,
            contributingServiceCount: latencies.count,
            enabledServiceCount: enabled.count,
            alertLevel: level,
            lines: lines,
            compactText: compactText,
            tooltipText: tooltip,
            accessibilityDescription: accessibility
        )
    }

    private func latestWindowsByService(_ windows: [ServiceWindowStats]) -> [ServiceID: ServiceWindowStats] {
        var selected: [ServiceID: ServiceWindowStats] = [:]
        for window in windows {
            guard let existing = selected[window.serviceID] else {
                selected[window.serviceID] = window
                continue
            }
            let newRank = (window.lastSuccessAt ?? .distantPast, window.validSampleCount)
            let oldRank = (existing.lastSuccessAt ?? .distantPast, existing.validSampleCount)
            if newRank > oldRank {
                selected[window.serviceID] = window
            }
        }
        return selected
    }

    private func tooltipText(
        lines: [MenuBarServiceLine],
        aggregate: Double?,
        level: MenuBarAlertLevel,
        enabledCount: Int,
        contributingCount: Int
    ) -> String {
        var parts: [String] = [
            "综合延迟 \(PrismFormat.milliseconds(aggregate))（\(contributingCount)/\(enabledCount) 个服务有有效样本）",
        ]
        for line in lines {
            var text = "\(line.serviceID.displayNameZH)：\(PrismFormat.milliseconds(line.latencyMs))"
            if line.isAwaitingFirstSample {
                text += " · 采样中（等待首个样本）"
            } else if line.isAbnormal, let reason = line.reason {
                text += " · ⚠ \(reason)"
            } else if let category = line.category {
                text += " · \(category.displayNameZH)"
            }
            parts.append(text)
        }
        let abnormal = lines.filter(\.isAbnormal)
        let awaiting = lines.filter(\.isAwaitingFirstSample)
        if !abnormal.isEmpty {
            let names = abnormal.map { line in
                "\(line.serviceID.displayNameZH)（\(line.reason ?? "异常")）"
            }.joined(separator: "；")
            parts.append("异常服务 \(abnormal.count) 个：\(names)")
        } else if !awaiting.isEmpty {
            parts.append(awaiting.count == enabledCount
                ? "所有启用服务均在采样中"
                : "已采样服务正常，其余 \(awaiting.count) 个服务采样中")
        } else {
            parts.append("所有启用服务正常")
        }
        if !awaiting.isEmpty, !abnormal.isEmpty {
            parts.append("另有 \(awaiting.count) 个服务仍在等待首个样本")
        }
        if level == .critical {
            parts.append("整体状态：异常")
        } else if level == .offline {
            parts.append("整体状态：离线")
        } else if level == .warning {
            parts.append("整体状态：需要关注")
        }
        return parts.joined(separator: "\n")
    }

    private func accessibilityText(
        lines: [MenuBarServiceLine],
        aggregate: Double?,
        level: MenuBarAlertLevel,
        enabledCount: Int,
        contributingCount: Int
    ) -> String {
        var sentences: [String] = [
            "综合延迟 \(PrismFormat.milliseconds(aggregate))，\(enabledCount) 个启用服务中有 \(contributingCount) 个有有效延迟样本。",
        ]
        let awaiting = lines.filter(\.isAwaitingFirstSample)
        for line in lines {
            if let reason = line.reason, line.isAbnormal {
                sentences.append("\(line.serviceID.displayNameZH)，异常，\(reason)。")
            } else if line.isAwaitingFirstSample {
                sentences.append("\(line.serviceID.displayNameZH)，采样中，正在等待首个探测样本。")
            } else {
                sentences.append("\(line.serviceID.displayNameZH)，\(PrismFormat.milliseconds(line.latencyMs))。")
            }
        }
        switch level {
        case .normal:
            if !awaiting.isEmpty {
                sentences.append(awaiting.count == enabledCount
                    ? "正在等待所有启用服务的首批探测样本，尚未发现异常。"
                    : "已采样服务网络正常，其余 \(awaiting.count) 个服务仍在采样中。")
            } else {
                sentences.append("所有启用服务网络正常。")
            }
        case .warning:
            sentences.append("存在需要关注的网络状态，请打开 Prism 查看详情。")
        case .critical:
            sentences.append("存在严重网络异常，请打开 Prism 查看详情。")
        case .offline:
            sentences.append("本机网络或本地代理当前不可用。")
        }
        return sentences.joined()
    }
}
