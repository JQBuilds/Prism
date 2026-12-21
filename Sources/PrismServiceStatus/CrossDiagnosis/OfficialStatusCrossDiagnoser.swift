import PrismCore

/// Interprets the two independent inputs for presentation.
public struct OfficialStatusCrossDiagnoser: OfficialStatusCrossDiagnoserProtocol {
    public init() {}

    public func diagnose(local: ServiceWindowStats?, official: AggregatedOfficialStatus) -> OfficialStatusCrossDiagnosis {
        let evidence = Self.localEvidence(local)
        let officialIssue = official.freshness == .fresh && official.health >= .underMaintenance
        let officialHealthy = official.freshness == .fresh && !official.hasPartialCoverage
            && (official.health == .operational || official.health == .noActiveIncident)

        switch (evidence, officialIssue, officialHealthy) {
        case (.reachable, true, _): return .officialIssueLocallyReachable
        case (.failing, true, _): return .corroboratedOfficialIssue
        case (.unknown, true, _): return .officialIssue
        case (.reachable, false, true): return .healthy
        case (.failing, false, true): return .localPathIssue
        case (.unknown, false, true): return .insufficientEvidence
        case (.reachable, false, false): return .officialUnknown
        case (.failing, false, false): return .localIssueWithOfficialUnknown
        case (.unknown, false, false): return .insufficientEvidence
        }
    }

    /// A focused view can supply confirmed component names. Peer windows allow
    /// the text to distinguish a single-service failure from a shared path issue.
    public func explanation(
        local: ServiceWindowStats?,
        official: AggregatedOfficialStatus,
        otherLocal: [ServiceWindowStats] = [],
        affectedComponentNames: [String] = [],
        english: Bool = false
    ) -> String {
        if local?.serviceID == .antigravity, Self.localEvidence(local) == .reachable,
           official.health == .unsupportedSource ||
            (official.unsupportedCount > 0 && official.freshness == .fresh
             && (official.health == .operational || official.health == .noActiveIncident)) {
            return english
                ? "Local connection is healthy; the personal edition has no independent official status source."
                : "本地连接正常，个人版暂无独立官方状态数据。"
        }

        let service = local?.serviceID
        let serviceName = Self.serviceName(service, english: english)
        let peers = otherLocal.filter { $0.serviceID != service }.map(Self.localEvidence)
        let affected = Set(affectedComponentNames.filter { !$0.isEmpty })
        let singleConfirmedComponent = affected.count == 1 && official.affectedCount == 1
            && !official.hasAmbiguousGlobalIncident
        switch diagnose(local: local, official: official) {
        case .healthy:
            if english {
                return official.health == .noActiveIncident
                    ? "Local connection is healthy, and no official active incident is reported."
                    : "Local connection is healthy, and official status is normal."
            }
            return official.health == .noActiveIncident
                ? "本地连接正常，官方暂未报告活动事故。" : "本地连接正常，官方状态正常。"
        case .localPathIssue:
            if !peers.isEmpty, peers.allSatisfy({ $0 == .failing }) {
                return english
                    ? "Multiple local services are unreachable, while no official incident is reported. Check your current network or proxy route."
                    : "多项本地服务访问异常，官方暂未报告故障，建议检查当前网络或代理线路。"
            }
            return english
                ? "\(serviceName) is failing locally, while no official incident is reported. Check your current proxy route."
                : "\(serviceName)本地访问异常，官方暂未报告故障，建议检查当前代理线路。"
        case .officialIssueLocallyReachable:
            if service == .chatgpt, singleConfirmedComponent, affected.contains("ChatGPT Work") {
                return english
                    ? "The current proxy connection is healthy, while OpenAI reports a partial issue with ChatGPT Work."
                    : "当前代理连接正常，OpenAI 报告 ChatGPT Work 部分服务异常。"
            }
            if singleConfirmedComponent {
                return english
                    ? "\(serviceName) reports a partial issue with 1 affected component."
                    : "\(serviceName)部分组件异常，1 个组件受影响。"
            }
            return english
                ? "Network connection is healthy, while the provider has a reported incident."
                : "网络连接正常，服务商存在已公布故障。"
        case .corroboratedOfficialIssue:
            if singleConfirmedComponent {
                return english
                    ? "\(serviceName) is failing locally, and the provider reports 1 affected component."
                    : "\(serviceName)本地访问异常，官方报告 1 个组件受影响。"
            }
            return english
                ? "\(serviceName) is failing locally, and the provider also reports an incident."
                : "\(serviceName)本地访问异常，服务商也报告了故障。"
        case .officialIssue:
            if singleConfirmedComponent {
                return english
                    ? "\(serviceName) reports a partial issue with 1 affected component."
                    : "\(serviceName)部分组件异常，1 个组件受影响。"
            }
            return english
                ? "The provider has a reported incident, but there are not enough local samples."
                : "服务商存在已公布故障，本地访问样本不足。"
        case .officialUnknown:
            return english
                ? "Local connection is healthy, but the latest official status is unavailable."
                : "本地连接正常，暂时无法获取最新官方状态。"
        case .localIssueWithOfficialUnknown:
            return english
                ? "Your local network or proxy may be having issues, and the latest official status is unavailable."
                : "本地网络或代理可能异常，暂时无法获取最新官方状态。"
        case .insufficientEvidence:
            return english
                ? "Not enough samples yet to cross-check local connectivity and official status."
                : "当前样本不足，暂时无法交叉判断本地连接和官方状态。"
        }
    }

    private enum LocalEvidence { case reachable, failing, unknown }

    private static func localEvidence(_ stats: ServiceWindowStats?) -> LocalEvidence {
        guard let stats, !stats.isStale else { return .unknown }
        if case .unavailable = stats.scoreState { return .failing }
        if stats.latestCategory == .localOffline || stats.consecutiveFailureCount >= 3 { return .failing }
        if stats.validSampleCount >= 3, stats.successSampleCount == 0 { return .failing }
        if stats.latestCategory?.countsAsSuccess == true { return .reachable }
        if stats.latestCategory == nil, stats.successSampleCount > 0,
           stats.successSampleCount == stats.validSampleCount { return .reachable }
        return .unknown
    }

    private static func serviceName(_ service: ServiceID?, english: Bool) -> String {
        if english {
            switch service {
            case .chatgpt: return "ChatGPT"
            case .claude: return "Claude"
            case .gemini: return "Gemini"
            case .antigravity: return "Google Antigravity"
            case nil: return "The service"
            }
        }
        return switch service {
        case .chatgpt: "ChatGPT "
        case .claude: "Claude "
        case .gemini: "Gemini "
        case .antigravity: "Google Antigravity "
        case nil: "服务"
        }
    }
}
