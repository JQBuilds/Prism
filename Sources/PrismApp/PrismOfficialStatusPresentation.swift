import AppKit
import PrismCore
import PrismServiceStatus
import PrismUI

enum PrismMenuBarMode: String, CaseIterable {
    case logoOnly, logoLatency, logoSingleDot, singleDot, multiDot, matrix2x2, belowLatency

    func title(english: Bool) -> String {
        switch self {
        case .logoOnly: english ? "Logo only" : "仅 Logo"
        case .logoLatency: english ? "Logo + Latency" : "Logo + 延迟"
        case .logoSingleDot: english ? "Logo + Official status light" : "Logo + 官方状态灯"
        case .singleDot: english ? "Logo + Latency + Single light" : "Logo + 延迟 + 单灯"
        case .multiDot: english ? "Logo + Latency + Row lights" : "Logo + 延迟 + 横排灯"
        case .belowLatency: english ? "Logo + Latency over Lights" : "标志 + 延迟下方三灯"
        case .matrix2x2: english ? "Logo + Latency + 2×2 matrix" : "Logo + 延迟 + 2×2 矩阵"
        }
    }

    var showsLatency: Bool { self != .logoOnly && self != .logoSingleDot }
    var showsStatus: Bool { self != .logoOnly && self != .logoLatency }
    var indicatorStyle: MenuBarIndicatorStyle {
        switch self {
        case .multiDot: .multiDot
        case .matrix2x2: .matrix2x2
        case .belowLatency: .belowLatency
        default: .singleDot
        }
    }

    func apply(to configuration: inout MenuBarConfiguration) {
        configuration.showLogo = true
        configuration.showLatency = showsLatency
        configuration.showOfficialStatusIndicator = showsStatus
        if showsStatus { configuration.indicatorStyle = indicatorStyle }
    }

    func matches(_ configuration: MenuBarConfiguration) -> Bool {
        configuration.showLogo && configuration.showLatency == showsLatency
            && configuration.showOfficialStatusIndicator == showsStatus
            && (!showsStatus || configuration.indicatorStyle == indicatorStyle)
    }
}

enum PrismOfficialTargets {
    static func provider(for service: ServiceID) -> StatusProviderID {
        switch service {
        case .chatgpt: .openai
        case .claude: .anthropic
        case .gemini: .googleGemini
        case .antigravity: .googleAntigravity
        }
    }

    static func singleDotTargets(_ configuration: MenuBarConfiguration) -> [StatusTargetRef] {
        switch configuration.officialStatusScope {
        case .followLatencyTarget:
            configuration.latencyTarget.serviceID.map { [.provider(provider(for: $0))] }
                ?? MenuBarConfiguration.defaultTargets
        case .allWatchedServices: MenuBarConfiguration.defaultTargets
        case let .provider(id): [.provider(id)]
        case let .product(id, product): [.product(providerID: id, productID: product)]
        case let .component(target): [target]
        case let .customTargets(targets): targets
        }
    }

    static func displayedTargets(_ configuration: MenuBarConfiguration) -> [StatusTargetRef] {
        switch configuration.indicatorStyle {
        case .singleDot: singleDotTargets(configuration)
        case .multiDot, .belowLatency: configuration.multiDotTargets
        case .matrix2x2: configuration.matrixTargets
        }
    }

    static func focusedTargets(_ configuration: MenuBarConfiguration) -> [StatusTargetRef] {
        switch configuration.officialStatusScope {
        case .followLatencyTarget:
            if configuration.showOfficialStatusIndicator && configuration.indicatorStyle != .singleDot {
                return displayedTargets(configuration)
            }
            return singleDotTargets(configuration)
        default: return singleDotTargets(configuration)
        }
    }

    static func componentIDs(for target: StatusTargetRef, in snapshot: StatusProviderSnapshot) -> Set<String> {
        switch target {
        case .provider: return []
        case let .component(_, _, id, _): return [id]
        case let .product(_, id):
            // Nested groups are represented by a wrapper component whose ID is the child group ID.
            var matches: Set<String> = [id]
            var groups = [id]
            while let groupID = groups.popLast() {
                guard let group = snapshot.productGroups.first(where: { $0.id == groupID }) else { continue }
                for component in group.components where matches.insert(component.id).inserted && !component.isLeaf {
                    groups.append(component.id)
                }
            }
            return matches
        }
    }

    static func matches(_ incident: ServiceIncident, target: StatusTargetRef, in snapshot: StatusProviderSnapshot) -> Bool {
        guard target.providerID == incident.providerID else { return false }
        if case .provider(.googleAntigravity) = target { return false }
        if case .provider = target { return true }
        return !componentIDs(for: target, in: snapshot).isDisjoint(with: incident.affectedComponentIDs)
    }

    static func label(
        _ target: StatusTargetRef,
        snapshots: [StatusProviderID: StatusProviderSnapshot],
        english: Bool = false
    ) -> String {
        let snapshot = snapshots[target.providerID]
        switch target {
        case .provider(.googleAntigravity):
            return english ? "Google Antigravity Personal" : "Google Antigravity 个人版"
        case .provider: return snapshot?.displayName ?? target.providerID.displayName
        case let .product(provider, id):
            if target == .antigravityEnterprise {
                return english ? "Google Antigravity Enterprise" : "Google Antigravity 企业版"
            }
            if let group = snapshot?.productGroups.first(where: { $0.id == id }) { return group.displayName }
            return snapshot?.productGroups.lazy.flatMap(\.components).first { $0.id == id }?.displayName
                ?? (id == "openai.codex" ? "Codex" : provider.displayName)
        case let .component(provider, _, id, name):
            return snapshot?.productGroups.lazy.flatMap(\.components).first { $0.id == id }?.displayName
                ?? name ?? provider.displayName
        }
    }
}

@MainActor
enum PrismOfficialStatusPresentation {
    static func updateMenuBar(_ model: PrismUIModel, aggregator: OfficialStatusAggregator, now: Date) {
        let snapshots = model.providerSnapshots
        let configuration = model.settings.menuBarConfiguration
        let english = model.effectiveLanguage == .english
        let focused = PrismOfficialTargets.singleDotTargets(configuration).filter { StatusProviderID.independentlyReported.contains($0.providerID) }
        model.menuBarOfficialStatus = aggregate(focused, snapshots: snapshots, aggregator: aggregator, now: now)
        switch configuration.indicatorStyle {
        case .singleDot:
            let target = focused.count == 1 ? focused.first : nil
            let status = model.menuBarOfficialStatus
            model.menuBarDotStatuses = [MenuBarIndicatorDotModel(
                target: target,
                label: target.map { PrismOfficialTargets.label($0, snapshots: snapshots, english: english) }
                    ?? (english ? "Official status" : "官方状态"),
                health: status.health, freshness: status.freshness, hasInformationalNotice: status.hasInformationalNotice
            )]
        case .multiDot, .matrix2x2, .belowLatency:
            model.menuBarDotStatuses = PrismOfficialTargets.displayedTargets(configuration).filter { StatusProviderID.independentlyReported.contains($0.providerID) }.prefix(3).map { target in
                let status = aggregate([target], snapshots: snapshots, aggregator: aggregator, now: now)
                return MenuBarIndicatorDotModel(
                    target: target,
                    label: PrismOfficialTargets.label(target, snapshots: snapshots, english: english),
                    health: status.health, freshness: status.freshness, hasInformationalNotice: status.hasInformationalNotice
                )
            }
        }
    }

    static func tooltip(_ model: PrismUIModel, isDemo: Bool, now: Date) -> String {
        let configuration = model.settings.menuBarConfiguration
        let english = model.effectiveLanguage == .english
        let summary = model.menuBarSummary(now: now)
        let service = configuration.latencyTarget.serviceID
        let latency = service.map { selected in summary.lines.first { $0.serviceID == selected }?.latencyMs }
            ?? summary.aggregateLatencyMs
        let locale = Locale(identifier: english ? "en" : "zh-Hans")
        let latencyText = latency.map {
            $0.formatted(.number.precision(.fractionLength(0)).locale(locale)) + " ms"
        } ?? (english ? "No reading" : "暂无读数")
        let network = switch model.localNetworkOnline {
        case .some(true): english ? "Network connected" : "网络已连接"
        case .some(false): english ? "Network offline" : "网络离线"
        case nil: isDemo ? (english ? "Network connected" : "网络已连接") : (english ? "Waiting for network status" : "等待网络状态")
        }
        let targetName = service?.displayName ?? (english ? "Combined" : "综合")
        var lines = if english {
            ["Prism", "Current latency · \(latencyText)",
             "Monitoring target · \(targetName)", "Local network · \(network)"]
        } else {
            ["Prism", "当前延迟 · \(latencyText)",
             "监测对象 · \(targetName)", "本地网络 · \(network)"]
        }
        if isDemo { lines.insert(english ? "Demo" : "演示模式", at: 1) }
        if model.isPaused { lines.append(english ? "Monitoring paused" : "监测已暂停") }
        lines.append(contentsOf: summary.lines.filter(\.isAbnormal).map {
            let issue = $0.category?.rawValue == "policyBlocked403"
                ? (english ? "Access blocked (403)" : "访问受限 (403)")
                : (english ? "Local probe issue" : "本地探测异常")
            return "\($0.serviceID.displayName) · \(issue)"
        })

        let visible = PrismOfficialTargets.displayedTargets(configuration)
        let focused = PrismOfficialTargets.focusedTargets(configuration)
        var included = Set<String>()
        let targets = (focused + visible).filter { included.insert($0.id).inserted }
        lines.append("")
        lines.append(english ? "Official service status" : "官方服务状态")
        if targets.isEmpty { lines.append(english ? "No watched targets" : "暂无关注目标") }
        let snapshots = model.providerSnapshots
        let aggregator = OfficialStatusAggregator()
        for target in targets {
            let snapshot = snapshots[target.providerID]
            let status = aggregate([target], snapshots: snapshots, aggregator: aggregator, now: now)
            let label = PrivacySanitizer.redact(
                PrismOfficialTargets.label(target, snapshots: snapshots, english: english)
            )
            let date = snapshot?.lastValidatedAt
            let updatedLabel = english ? "updated" : "更新"
            let dateText = date.map { shortDate($0, english: english) } ?? "—"
            lines.append("\(label) · \(healthText(status.health, english: english)) · \(updatedLabel) \(dateText)")
            guard let snapshot else { continue }
            let ids = PrismOfficialTargets.componentIDs(for: target, in: snapshot)
            let isProvider: Bool
            if case .provider = target { isProvider = true } else { isProvider = false }
            if case .component = target {
                let active = snapshot.activeIncidents.filter {
                    PrismOfficialTargets.matches($0, target: target, in: snapshot) && !$0.lifecycleStage.isTerminal
                }.count
                let count = status.freshness == .fresh && !snapshot.isIncidentSummaryUnavailable
                    ? String(active) : (english ? "Unknown" : "未知")
                lines.append(english ? "  Active incidents · \(count)" : "  活动事件 · \(count)")
                continue
            }
            let leaves = snapshot.productGroups.flatMap(\.components).filter {
                $0.isLeaf && (ids.contains($0.id) || (isProvider && (target.providerID != .googleAntigravity || $0.isPersonalScopeUnavailable)))
            }
            for component in leaves {
                let health = status.freshness == .fresh || component.isPersonalScopeUnavailable ? component.currentStatus : .unknown
                let componentDate = (component.lastUpdated ?? date).map { shortDate($0, english: english) } ?? "—"
                lines.append("  \(PrivacySanitizer.redact(component.displayName)) · \(healthText(health, english: english)) · \(componentDate)")
            }
        }
        lines.append(english
            ? "○ Hollow green ring: no active official incidents   ● Solid green: officially confirmed healthy"
            : "○ 空心绿环：暂无官方活动事件　● 实心绿：官方确认正常")
        return lines.joined(separator: "\n")
    }

    private static func aggregate(
        _ targets: [StatusTargetRef], snapshots: [StatusProviderID: StatusProviderSnapshot],
        aggregator: OfficialStatusAggregator, now: Date
    ) -> AggregatedOfficialStatus {
        var status = aggregator.aggregate(targets: targets, snapshots: snapshots, now: now)
        // A confirmed fault still applies when a different target's source is unavailable.
        if status.health >= .underMaintenance { status.freshness = .fresh }
        return status
    }

    /// Builds both the stable diagnosis enum and the detailed explanation
    /// presentation. Antigravity's personal scope is always diagnosed without
    /// an official source; enterprise/dependency health is carried only as an
    /// auxiliary note and never claims that the personal edition is healthy.
    static func crossDiagnosisPresentation(
        model: PrismUIModel,
        aggregator: OfficialStatusAggregator,
        diagnoser: OfficialStatusCrossDiagnoser,
        now: Date
    ) -> (diagnoses: [ServiceID: OfficialStatusCrossDiagnosis], lines: [PrismCrossDiagnosisLine]) {
        var diagnoses: [ServiceID: OfficialStatusCrossDiagnosis] = [:]
        var lines: [PrismCrossDiagnosisLine] = []
        let windows = model.serviceWindows
        let english = model.effectiveLanguage == .english
        for service in ServiceID.allCases {
            let local = windows[service]
            let otherLocal = ServiceID.allCases.compactMap { other in
                other == service ? nil : windows[other]
            }
            let official: AggregatedOfficialStatus
            let affectedNames: [String]
            let auxiliaryImpact: Bool
            if service == .antigravity {
                official = aggregator.aggregate(
                    targets: [.provider(.googleAntigravity)],
                    snapshots: [.googleAntigravity: personalAntigravitySnapshot()],
                    now: now
                )
                affectedNames = []
                auxiliaryImpact = antigravityEnterpriseHasImpact(
                    snapshots: model.providerSnapshots, now: now
                )
            } else {
                let provider = PrismOfficialTargets.provider(for: service)
                official = aggregator.aggregate(
                    targets: [.provider(provider)],
                    snapshots: model.providerSnapshots,
                    now: now
                )
                affectedNames = affectedComponentNames(
                    for: provider, snapshots: model.providerSnapshots, now: now
                )
                auxiliaryImpact = false
            }
            let diagnosis = diagnoser.diagnose(local: local, official: official)
            diagnoses[service] = diagnosis
            var explanation = diagnoser.explanation(
                local: local, official: official, otherLocal: otherLocal,
                affectedComponentNames: affectedNames, english: english
            )
            explanation = enrich(explanation, affectedComponentNames: affectedNames, english: english)
            if auxiliaryImpact {
                explanation += english
                    ? " Enterprise or dependency services have an official issue; for reference only."
                    : " 企业版或依赖服务存在官方异常，仅作辅助参考。"
            }
            lines.append(PrismCrossDiagnosisLine(
                service: service, diagnosis: diagnosis,
                explanation: explanation, hasAuxiliaryImpact: auxiliaryImpact
            ))
        }
        return (diagnoses, lines)
    }

    static func personalAntigravitySnapshot() -> StatusProviderSnapshot {
        let id = StatusProviderID.googleAntigravity
        return StatusProviderSnapshot(
            id: id, displayName: id.displayName, officialURL: id.officialURL,
            statusSource: .unsupported, sourceConfidence: .unsupported,
            overallStatus: .unsupportedSource, freshness: .fresh
        )
    }

    private static func antigravityEnterpriseHasImpact(
        snapshots: [StatusProviderID: StatusProviderSnapshot], now: Date
    ) -> Bool {
        guard let snapshot = snapshots[.googleAntigravity], isCurrent(snapshot, now: now) else { return false }
        let groups = snapshot.productGroups.filter { $0.id != "google.antigravity.personal" }
        if groups.contains(where: { $0.aggregateStatus >= .underMaintenance }) { return true }
        let components = groups.flatMap(\.components).filter { !$0.isPersonalScopeUnavailable }
        if components.contains(where: { $0.currentStatus >= .underMaintenance }) { return true }
        return snapshot.activeIncidents.contains {
            !$0.lifecycleStage.isTerminal && $0.healthImpact >= .underMaintenance
        }
    }

    private static func affectedComponentNames(
        for provider: StatusProviderID,
        snapshots: [StatusProviderID: StatusProviderSnapshot],
        now: Date
    ) -> [String] {
        guard let snapshot = snapshots[provider],
              snapshot.overallStatus != .unsupportedSource,
              snapshot.overallStatus >= .underMaintenance,
              isCurrent(snapshot, now: now) else { return [] }
        let components = snapshot.productGroups.flatMap(\.components)
        var names: [String] = []
        var seen: Set<String> = []
        func add(_ name: String) {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { return }
            names.append(trimmed)
        }
        for component in components.sorted(by: ServiceComponent.isOrderedBefore)
        where component.isLeaf && !component.isPersonalScopeUnavailable
            && component.currentStatus >= .underMaintenance {
            add(component.displayName)
        }
        for incident in snapshot.activeIncidents
        where !incident.lifecycleStage.isTerminal && !incident.isInformational
            && incident.healthImpact >= .underMaintenance {
            if incident.affectedComponentNames.isEmpty {
                for id in incident.affectedComponentIDs {
                    if let component = components.first(where: { $0.id == id }) {
                        add(component.displayName)
                    }
                }
            } else {
                for name in incident.affectedComponentNames { add(name) }
            }
        }
        return names
    }

    private static func enrich(
        _ explanation: String,
        affectedComponentNames: [String],
        english: Bool
    ) -> String {
        guard affectedComponentNames.count == 1, let name = affectedComponentNames.first,
              !name.isEmpty, !explanation.localizedCaseInsensitiveContains(name) else { return explanation }
        if english {
            if explanation.contains("1 affected component") {
                return explanation.replacingOccurrences(of: "1 affected component", with: "\(name) affected")
            }
            return explanation + " (Affected component: \(name))"
        }
        if explanation.contains("1 个组件受影响") {
            return explanation.replacingOccurrences(of: "1 个组件受影响", with: "\(name) 受影响")
        }
        return explanation + "（受影响组件：\(name)）"
    }

    private static func isCurrent(_ snapshot: StatusProviderSnapshot, now: Date) -> Bool {
        guard snapshot.freshness == .fresh, snapshot.lastFailureSummary == nil,
              let validated = snapshot.lastValidatedAt else { return false }
        return Duration.seconds(now.timeIntervalSince(validated)) <= OfficialStatusContract.freshnessThreshold
    }

    private static func healthText(_ health: OfficialHealthState, english: Bool) -> String {
        if english {
            return switch health {
            case .operational: "Officially confirmed healthy"
            case .noActiveIncident: "No active official incidents"
            case .underMaintenance: "Official maintenance"
            case .degradedPerformance: "Official degraded performance reported"
            case .partialOutage: "Official partial outage reported"
            case .majorOutage: "Official major outage reported"
            case .unknown: "Status unknown"
            case .unavailable: "Official status source unavailable"
            case .unsupportedSource: "No independent official status source"
            }
        }
        return switch health {
        case .operational: "官方确认正常"
        case .noActiveIncident: "暂无官方活动事件"
        case .underMaintenance: "官方维护"
        case .degradedPerformance: "官方报告性能下降"
        case .partialOutage: "官方报告局部中断"
        case .majorOutage: "官方报告重大中断"
        case .unknown: "当前状态未知"
        case .unavailable: "官方状态源暂不可用"
        case .unsupportedSource: "暂无独立官方状态源"
        }
    }

    private static func shortDate(_ date: Date, english: Bool) -> String {
        date.formatted(
            .dateTime.month(.twoDigits).day(.twoDigits).hour().minute()
                .locale(Locale(identifier: english ? "en" : "zh-Hans"))
        )
    }
}

@MainActor
enum PrismOfficialLinks {
    static func open(_ url: URL) {
        guard StatusProviderID.allCases.contains(where: { isAllowed(url, for: $0) }) else { return }
        NSWorkspace.shared.open(url)
    }

    static func preferredURL(for model: PrismUIModel, now: Date = .now) -> URL? {
        let configuration = model.settings.menuBarConfiguration
        let targets = PrismOfficialTargets.focusedTargets(configuration)
        let snapshots = model.providerSnapshots
        let aggregator = OfficialStatusAggregator()
        let ranked = targets.enumerated().map { index, target in
            (index, target, aggregator.aggregate(targets: [target], snapshots: snapshots, now: now).health)
        }.sorted {
            let first = $0.2 >= .underMaintenance ? $0.2.severityRank : 0
            let second = $1.2 >= .underMaintenance ? $1.2.severityRank : 0
            return first == second ? $0.0 < $1.0 : first > second
        }
        guard let (_, target, _) = ranked.first else { return nil }
        let provider = target.providerID
        if let snapshot = snapshots[provider], snapshot.freshness == .fresh, snapshot.lastFailureSummary == nil {
            let incident = snapshot.activeIncidents.filter {
                !$0.lifecycleStage.isTerminal && ($0.resolvedAt.map { $0 > now } ?? true)
                    && PrismOfficialTargets.matches($0, target: target, in: snapshot)
                    && ($0.officialURL.map { isAllowed($0, for: provider) } ?? false)
            }.max { ($0.healthImpact, $0.startedAt) < ($1.healthImpact, $1.startedAt) }
            if let url = incident?.officialURL { return url }
        }
        if provider == .googleAntigravity, target != .provider(.googleAntigravity) {
            return URL(string: "https://status.cloud.google.com/")
        }
        return provider.officialURL
    }

    private static func isAllowed(_ url: URL, for provider: StatusProviderID) -> Bool {
        // The personal edition has only its official product page.
        if provider == .googleAntigravity && url == provider.officialURL { return true }
        return (try? StatusSourceHTTPClient.validate(url, for: provider)) != nil
    }
}
