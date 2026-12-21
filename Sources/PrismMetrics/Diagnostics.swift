import Foundation
import PrismCore

/// Evidence-first cross validation. The order is intentionally local network →
/// proxy → target transport → target HTTP → shared path. A higher-confidence
/// finding suppresses lower-confidence per-service findings, so one root cause
/// does not fan out into an alert storm.
public extension PrismMetricsCalculator {
    func diagnostics(
        for windows: [ServiceWindowStats],
        proxy: ProxySnapshot?,
        icmp: IcmpLinkStatus
    ) async -> [DiagnosticFinding] {
        let services = Self.latestWindows(windows)
        guard !services.isEmpty else {
            return [Self.finding(
                code: "awaitingSamples", severity: .info,
                title: "等待有效样本",
                detail: "尚无启用服务的有效完成样本，Prism 正在采样。",
                affected: [], evidence: "windows=0"
            )]
        }

        let allLocalOffline = services.allSatisfy {
            $0.latestCategory == .localOffline || $0.scoreState == .unavailable(reason: .localNetworkOffline)
        }
        let icmpOffline: Bool = {
            if case .unavailable(.localOffline) = icmp { return true }
            return false
        }()
        let localOffline = allLocalOffline
            || (icmpOffline && services.allSatisfy {
                $0.latestCategory == .localOffline || $0.isStale
            })
        if localOffline {
            return [Self.finding(
                code: "localNetworkOffline", severity: .critical,
                title: "本机网络已断开",
                detail: "Prism 已暂停探测，联网后自动恢复；当前失败不会归因给任何 AI 服务。",
                affected: services.map(\.serviceID),
                evidence: "全部服务为 localOffline；ICMP=\(Self.icmpLabel(icmp))"
            )]
        }

        let proxyFailures = services.filter {
            $0.latestCategory == .proxyConnectionFailed
                || $0.scoreState == .unavailable(reason: .proxyUnavailable)
        }
        let majorityProxyFailure = proxyFailures.count * 2 > services.count
        if majorityProxyFailure {
            return [Self.finding(
                code: "proxyUnavailable", severity: .critical,
                title: "本地代理不可用",
                detail: "显式代理探测失败，请检查代理进程与端口。",
                affected: proxyFailures.map(\.serviceID),
                evidence: "controllerReachable=\(proxy?.isControllerReachable.description ?? "unknown"), "
                    + "proxyPortConfigured=\(proxy?.isProxyPortConfigured.description ?? "unknown"), "
                    + "proxyFailureWindows=\(proxyFailures.count)/\(services.count)"
            )]
        }

        var findings: [DiagnosticFinding] = []
        for window in services {
            let service = window.serviceID
            guard let category = window.latestCategory else { continue }
            let evidence = Self.evidenceLabel(window, category: category)
            switch category {
            case .rateLimited429:
                findings.append(Self.finding(
                    code: "serviceRateLimited", severity: .warning,
                    title: "\(service.displayNameZH) 返回 429 限流",
                    detail: "该服务已按 Retry-After 退避；429 不计入有效样本或失败率，也不会触发节点切换。",
                    affected: [service], evidence: evidence
                ))
            case .tlsFailed, .dnsFailed, .tcpFailed:
                findings.append(Self.finding(
                    code: "serviceTransportFailure", severity: .warning,
                    title: "\(service.displayNameZH) 传输层失败",
                    detail: "仅该服务出现 \(category.displayNameZH)，其他服务正常；疑似该域名链路受干扰或证书校验异常。",
                    affected: [service], evidence: evidence
                ))
            case .serverError5xx:
                findings.append(Self.finding(
                    code: "serviceServerError", severity: .warning,
                    title: "\(service.displayNameZH) 服务端返回 5xx",
                    detail: "网络可达，但目标服务端异常；建议退避重试，暂不自动切换节点。",
                    affected: [service], evidence: evidence
                ))
            case .proxyConnectionFailed:
                findings.append(Self.finding(
                    code: "serviceProxyConnectionFailure", severity: .warning,
                    title: "\(service.displayNameZH) 代理连接失败",
                    detail: "到本地代理的显式连接失败；未发生直连回落，需检查代理进程与端口。",
                    affected: [service], evidence: evidence
                ))
            case .policyBlocked403:
                findings.append(Self.finding(
                    code: "servicePolicyBlocked", severity: .warning,
                    title: "\(service.displayNameZH) 被区域策略阻断（403）",
                    detail: "目标边缘返回 403。该响应可达但被策略拒绝，不计为底层网络丢包；可尝试其他出口节点复核。",
                    affected: [service], evidence: evidence
                ))
            case .edgeChallenge:
                findings.append(Self.finding(
                    code: "serviceEdgeChallenge", severity: .warning,
                    title: "\(service.displayNameZH) 触发人机挑战",
                    detail: "目标站点启用 Cloudflare/边缘挑战，探测被拦截；网络可达，不能据此判定服务故障。",
                    affected: [service], evidence: evidence
                ))
            case .intercepted:
                findings.append(Self.finding(
                    code: "serviceIntercepted", severity: .warning,
                    title: "\(service.displayNameZH) 疑似被拦截或认证门户接管",
                    detail: "响应来源不是目标服务，可能存在代理 MITM、认证门户或 ISP 拦截页；请先完成网络认证。",
                    affected: [service], evidence: evidence
                ))
            case .endpointDrift:
                findings.append(Self.finding(
                    code: "serviceEndpointDrift", severity: .warning,
                    title: "\(service.displayNameZH) 端点契约漂移",
                    detail: "收到响应但状态不在端点契约内；网络可达，需要复核探测端点定义。",
                    affected: [service], evidence: evidence
                ))
            case .redirectAnomaly:
                findings.append(Self.finding(
                    code: "serviceRedirectAnomaly", severity: .warning,
                    title: "\(service.displayNameZH) 重定向异常",
                    detail: "跳转循环、未知主机或登录页被拦截，已排除出失败率；请检查代理与端点配置。",
                    affected: [service], evidence: evidence
                ))
            case .timeout where window.consecutiveFailureCount >= 2
                || (window.timeoutRate ?? 0) >= 0.2:
                findings.append(Self.finding(
                    code: "serviceTimeout", severity: .warning,
                    title: "\(service.displayNameZH) 连续或高频超时",
                    detail: "截止前未收到响应头；超时仅计入超时率，不计为非超时错误。",
                    affected: [service], evidence: evidence
                ))
            default:
                break
            }
        }

        let reachable = services.filter {
            $0.latestCategory?.countsAsSuccess == true
                || ($0.requestSuccessRate ?? 0) >= 0.8
        }
        let elevated = reachable.filter { window in
            let p95Elevated = (window.p95LatencyMs ?? 0) > window.serviceID.baselineMs * 2
            let jitterElevated = (window.jitterMs ?? 0) > window.serviceID.jitterBaselineMs * 2
            return p95Elevated || jitterElevated
        }
        if elevated.count >= 3 {
            findings.append(Self.finding(
                code: "sharedLinkCongestion", severity: .warning,
                title: "多个服务延迟同时升高",
                detail: "疑似共享出口链路拥塞，请求仍然可达；建议进一步检查当前节点、出口带宽与 ICMP 丢包，不武断归因。",
                affected: elevated.map(\.serviceID),
                evidence: "elevatedServices=\(elevated.count)/\(services.count)"
            ))
        }

        let aggregateFailureRate = Self.aggregateFailureRate(services)
        if case let .available(_, lossRate, _, sampleCount, _) = icmp,
           sampleCount >= IcmpLinkStatus.minimumSampleCount,
           lossRate >= 0.2 {
            if aggregateFailureRate >= 0.1 {
                findings.append(Self.finding(
                    code: "icmpPacketLoss", severity: .warning,
                    title: "底层链路疑似丢包",
                    detail: "入口 ICMP 丢包率偏高且应用层失败率上升；ICMP 与 HTTP 指标独立测量，不能互相替代。",
                    affected: services.map(\.serviceID),
                    evidence: "icmpLoss=\(PrismFormat.percent(lossRate)), samples=\(sampleCount), "
                        + "requestFailureRate=\(PrismFormat.percent(aggregateFailureRate))"
                ))
            } else {
                findings.append(Self.finding(
                    code: "icmpLossAmbiguous", severity: .warning,
                    title: "ICMP 丢包偏高，但应用层正常",
                    detail: "可能是路径上的 ICMP 限速或阻断，而非真实业务链路丢包；请结合 HTTP 指标判断。",
                    affected: services.map(\.serviceID),
                    evidence: "icmpLoss=\(PrismFormat.percent(lossRate)), samples=\(sampleCount), "
                        + "requestFailureRate=\(PrismFormat.percent(aggregateFailureRate))"
                ))
            }
        } else if case .unavailable(.icmpFilteredOrRateLimited) = icmp {
            findings.append(Self.finding(
                code: "icmpRateLimited", severity: .info,
                title: "ICMP 探测被限速或阻断",
                detail: "无法区分真实丢包与 ICMP 策略阻断，底层丢包率显示为 N/A；应用层指标仍然有效。",
                affected: services.map(\.serviceID), evidence: "ICMP=\(Self.icmpLabel(icmp))"
            ))
        }

        let distinctPaths = Set(proxy?.serviceRoutes.values.map(\.pathID) ?? [])
        if proxy?.isMultiNodeSplit == true || distinctPaths.count > 1 {
            findings.append(Self.finding(
                code: "multiNodeSplit", severity: .info,
                title: "多个服务走不同节点",
                detail: "当前分流包含多条路径，服务之间的延迟差异可能来自不同出口节点，请分别判断。",
                affected: services.map(\.serviceID),
                evidence: "distinctPaths=\(distinctPaths.count), isMultiNodeSplit=\(proxy?.isMultiNodeSplit.description ?? "unknown")"
            ))
        }

        if !findings.contains(where: { $0.severity != .info }) {
            let allHealthy = services.allSatisfy { window in
                !window.isStale
                    && window.latestCategory?.countsAsSuccess == true
                    && window.consecutiveFailureCount == 0
            }
            if allHealthy {
                let hadFailures = services.contains {
                    $0.nonTimeoutFailureCount + $0.timeoutCount > 0
                }
                findings.append(Self.finding(
                    code: hadFailures ? "networkRecovered" : "networkHealthy",
                    severity: .info,
                    title: hadFailures ? "网络已恢复" : "网络健康",
                    detail: hadFailures
                        ? "近期失败已结束，当前全部服务可达；Prism 会继续采样确认稳定性。"
                        : "全部启用服务均为预期响应，未发现传输、代理或拦截异常。",
                    affected: services.map(\.serviceID),
                    evidence: "healthyServices=\(services.count)"
                ))
            }
        }

        if findings.isEmpty {
            findings.append(Self.finding(
                code: "awaitingSamples", severity: .info,
                title: "等待有效样本",
                detail: "当前窗口尚无足够的有效完成样本，Prism 正在采样；不会把未知状态显示为正常。",
                affected: services.map(\.serviceID),
                evidence: "services=\(services.count)"
            ))
        }

        return findings.sorted { lhs, rhs in
            Self.severityRank(lhs.severity) == Self.severityRank(rhs.severity)
                ? lhs.code < rhs.code
                : Self.severityRank(lhs.severity) > Self.severityRank(rhs.severity)
        }
    }

    private static func latestWindows(_ windows: [ServiceWindowStats]) -> [ServiceWindowStats] {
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
        return ServiceID.allCases.compactMap { selected[$0] }
    }

    private static func finding(
        code: String,
        severity: DiagnosticSeverity,
        title: String,
        detail: String,
        affected: [ServiceID],
        evidence: String
    ) -> DiagnosticFinding {
        DiagnosticFinding(
            code: code,
            severity: severity,
            title: PrivacySanitizer.redact(title),
            detail: PrivacySanitizer.redact(detail),
            affectedServices: affected,
            evidenceSummary: PrivacySanitizer.redact(evidence)
        )
    }

    private static func evidenceLabel(
        _ window: ServiceWindowStats,
        category: ProbeOutcomeCategory
    ) -> String {
        "latest=\(category.rawValue), valid=\(window.validSampleCount), "
            + "success=\(window.successSampleCount), failure=\(window.nonTimeoutFailureCount), "
            + "timeout=\(window.timeoutCount), failureRate=\(PrismFormat.percent(window.requestFailureRate)), "
            + "timeoutRate=\(PrismFormat.percent(window.timeoutRate)), "
            + "consecutiveFailures=\(window.consecutiveFailureCount), stale=\(window.isStale)"
    }

    private static func aggregateFailureRate(_ windows: [ServiceWindowStats]) -> Double {
        let valid = windows.reduce(0) { $0 + $1.validSampleCount }
        guard valid > 0 else { return 0 }
        let failed = windows.reduce(0) {
            $0 + $1.nonTimeoutFailureCount + $1.timeoutCount
        }
        return Double(failed) / Double(valid)
    }

    private static func icmpLabel(_ status: IcmpLinkStatus) -> String {
        switch status {
        case let .available(entryID, lossRate, rtt, samples, _):
            return "available(entry=\(entryID), loss=\(PrismFormat.percent(lossRate)), "
                + "rtt=\(PrismFormat.milliseconds(rtt)), samples=\(samples))"
        case let .sampling(entryID, sent, minimum):
            return "sampling(entry=\(entryID), sent=\(sent), minimum=\(minimum))"
        case let .unavailable(reason):
            return "unavailable(\(reason.rawValue))"
        }
    }

    private static func severityRank(_ severity: DiagnosticSeverity) -> Int {
        switch severity {
        case .critical: 3
        case .warning: 2
        case .info: 1
        }
    }
}
