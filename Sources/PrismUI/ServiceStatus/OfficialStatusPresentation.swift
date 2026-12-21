import Foundation
import PrismCore

extension PrismStrings {
    func localized(_ chinese: String, _ english: String) -> String {
        self(.init(zh: chinese, en: english))
    }

    func officialHealth(_ state: OfficialHealthState) -> String {
        switch state {
        case .operational: localized("正常运行", "Operational")
        case .noActiveIncident: localized("未发现官方活动事件", "No active official incidents found")
        case .underMaintenance: localized("维护中", "Under maintenance")
        case .degradedPerformance: localized("性能下降", "Degraded performance")
        case .partialOutage: localized("部分中断", "Partial outage")
        case .majorOutage: localized("重大故障", "Major outage")
        case .unknown: localized("状态未知", "Unknown status")
        case .unavailable: localized("官方来源暂不可用", "Source unavailable")
        case .unsupportedSource: localized("暂无独立官方状态源", "No independent official status source")
        }
    }

    func incidentStage(_ stage: IncidentLifecycleStage) -> String {
        switch stage {
        case .investigating: localized("调查中", "Investigating")
        case .identified: localized("已定位", "Identified")
        case .monitoring: localized("监控中", "Monitoring")
        case .resolved: localized("已恢复", "Resolved")
        case .scheduled: localized("计划维护", "Scheduled")
        case .inProgress: localized("处理中", "In progress")
        case .completed: localized("已完成", "Completed")
        case .unknown: localized("阶段未知", "Stage unknown")
        }
    }

    func statusSource(_ source: StatusSourceKind) -> String {
        switch source {
        case .officialStatuspageJSON: localized("官方状态页", "Official status page")
        case .officialGoogleDashboardJSON: localized("Google 官方状态面板", "Google official status dashboard")
        case .officialRSSFallback: localized("官方 RSS 事件流", "Official RSS feed")
        case .unsupported: localized("暂无独立官方状态源", "No independent official source")
        }
    }

    func historyMethod(_ method: AvailabilityMethod) -> String {
        switch method {
        case .officialReported: localized("官方可用率", "Official availability")
        case .incidentEstimated: localized("事件估算可用率", "Incident-estimated availability")
        case .localObserved: localized("本机观测可用率", "Locally observed availability")
        }
    }

    func historyRange(_ range: StatusHistoryRange) -> String {
        localized("\(range.rawValue) 天", "\(range.rawValue) days")
    }

    func crossDiagnosis(_ diagnosis: OfficialStatusCrossDiagnosis) -> String {
        switch diagnosis {
        case .healthy: localized("本地探测正常，官方未报告异常", "Local probes are healthy and no official issues are reported")
        case .localPathIssue: localized("本地访问异常，官方未报告异常", "Local access is impaired and no official issues are reported")
        case .officialIssueLocallyReachable: localized("官方报告异常，本地仍可访问", "Official issue reported and local access is still available")
        case .corroboratedOfficialIssue: localized("本地访问异常与官方报告一致", "Local access issues align with the official report")
        case .officialIssue: localized("官方报告异常，本地影响待确认", "Official issue reported and local impact is unconfirmed")
        case .officialUnknown: localized("官方状态未知，本地仍可访问", "Official status is unknown and local access is available")
        case .localIssueWithOfficialUnknown: localized("本地访问异常，官方状态未知", "Local access is impaired and official status is unknown")
        case .insufficientEvidence: localized("等待本地探测与官方状态数据", "Waiting for local probe and official status data")
        }
    }

    func statusDuration(_ duration: TimeInterval) -> String {
        let seconds = max(0, duration.rounded(.down))
        let formatter = DateComponentsFormatter()
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        formatter.calendar = calendar
        formatter.allowedUnits = seconds >= 60 ? [.day, .hour, .minute] : [.second]
        formatter.maximumUnitCount = 2
        formatter.unitsStyle = .abbreviated
        return formatter.string(from: seconds) ?? "—"
    }
}

extension OfficialHealthState {
    var hasOfficialImpact: Bool { self >= .underMaintenance }
}

struct OfficialProviderReadout {
    let snapshot: StatusProviderSnapshot
    let now: Date

    var isCurrent: Bool {
        guard snapshot.freshness == .fresh, snapshot.lastFailureSummary == nil,
              let validated = snapshot.lastValidatedAt else { return false }
        return Duration.seconds(now.timeIntervalSince(validated)) <= OfficialStatusContract.freshnessThreshold
    }

    var liveHealth: OfficialHealthState {
        if snapshot.overallStatus == .unsupportedSource { return .unsupportedSource }
        if snapshot.overallStatus == .unavailable { return .unavailable }
        return snapshot.liveHealth(at: now)
    }

    var incidents: [ServiceIncident] {
        snapshot.activeIncidents.filter { !$0.lifecycleStage.isTerminal }
    }

    var currentIncidents: [ServiceIncident] { isCurrent ? incidents : [] }

    var affectedComponentIDs: Set<String> {
        guard isCurrent else { return [] }
        let componentIDs = snapshot.productGroups.flatMap(\.components)
            .filter { $0.isLeaf && $0.currentStatus.hasOfficialImpact && !$0.isPersonalScopeUnavailable }
            .map(\.id)
        return Set(componentIDs).union(currentIncidents.filter { !$0.isInformational }.flatMap(\.affectedComponentIDs))
    }

    var impactHealth: OfficialHealthState? {
        guard isCurrent else { return nil }
        let components = snapshot.productGroups.flatMap(\.components).filter { !$0.isPersonalScopeUnavailable }
        let states = [liveHealth] + components.map(\.currentStatus)
            + snapshot.productGroups.map(\.aggregateStatus)
            + currentIncidents.filter { !$0.isInformational }.map(\.healthImpact)
        return states.filter(\.hasOfficialImpact).max()
    }

    var hasImpact: Bool { impactHealth != nil }

    var firstAffectedComponentID: String? {
        let affected = affectedComponentIDs
        return snapshot.productGroups.lazy.flatMap {
            $0.components.sorted(by: ServiceComponent.isOrderedBefore)
        }.first { $0.isLeaf && affected.contains($0.id) }?.id
    }

    var name: String {
        snapshot.displayName.isEmpty ? snapshot.id.displayName : snapshot.displayName
    }

    func parentGroup(of groupID: String) -> ServiceProductGroup? {
        snapshot.productGroups.first { group in
            group.id != groupID && group.components.contains { !$0.isLeaf && $0.id == groupID }
        }
    }

    func groupPath(to groupID: String) -> [ServiceProductGroup] {
        var groups: [ServiceProductGroup] = []
        var seen: Set<String> = []
        var next = snapshot.productGroups.first { $0.id == groupID }
        while let group = next, seen.insert(group.id).inserted {
            groups.insert(group, at: 0)
            next = parentGroup(of: group.id)
        }
        return groups
    }

    func hint(_ strings: PrismStrings) -> String {
        let updated = snapshot.lastValidatedAt.map(strings.date) ?? "—"
        let status = impactHealth ?? liveHealth
        let scope = if snapshot.id == .googleAntigravity {
            strings.localized("企业版或依赖服务 · 个人版暂无独立官方状态源",
                              "Enterprise or dependencies · No independent source for personal edition")
        } else { "" }
        return [
            strings.localized("官方状态", "Official status") + " · " + name + " · " + strings.officialHealth(status),
            strings.statusSource(snapshot.statusSource) + " · " + updated,
            strings.localized("\(affectedComponentIDs.count) 个组件受影响", "\(affectedComponentIDs.count) components affected"),
            scope,
        ].filter { !$0.isEmpty }.joined(separator: "\n")
    }
}

extension PrismUIModel {
    func initializeOfficialExpansion(now: Date) {
        guard !initializedOfficialExpansion else { return }
        let providers = providerSnapshots.values.map { OfficialProviderReadout(snapshot: $0, now: now) }
        guard providers.contains(where: \.isCurrent) else { return }
        initializedOfficialExpansion = true
        for readout in providers where readout.hasImpact {
            let snapshot = readout.snapshot
            expandedProviderIDs.insert(snapshot.id)
            let affected = readout.affectedComponentIDs
            for group in snapshot.productGroups {
                let tree = OfficialComponentTree(group: group, affected: affected)
                if group.aggregateStatus.hasOfficialImpact || tree.roots.contains(where: \.isAffected) {
                    for ancestor in readout.groupPath(to: group.id) {
                        expandedGroupIDs.insert(StatusTargetRef.product(providerID: snapshot.id, productID: ancestor.id).id)
                    }
                    for row in group.components where !row.isLeaf && tree.affectedBranches.contains(row.id) {
                        expandedGroupIDs.insert(StatusTargetRef.component(
                            providerID: snapshot.id, productID: group.id, componentID: row.id
                        ).id)
                    }
                }
            }
        }
    }
}

struct OfficialComponentTree {
    struct Node: Identifiable {
        let component: ServiceComponent
        let children: [Node]
        let isAffected: Bool
        var id: String { component.id }
    }

    let roots: [Node]
    let affectedBranches: Set<String>

    init(group: ServiceProductGroup, affected: Set<String>) {
        var seen: Set<String> = []
        let ordered = group.components.sorted(by: ServiceComponent.isOrderedBefore).filter { seen.insert($0.id).inserted }
        let parents = Set(ordered.filter { !$0.isLeaf }.map(\.id))
        let nested = Dictionary(grouping: ordered) { component in
            component.parentGroupComponentID.flatMap { parents.contains($0) ? $0 : nil }
        }
        var visited: Set<String> = []
        var branches: Set<String> = []
        func node(_ component: ServiceComponent) -> Node? {
            guard visited.insert(component.id).inserted else { return nil }
            let children = (nested[component.id] ?? []).compactMap(node)
            let isAffected = affected.contains(component.id) || children.contains(where: \.isAffected)
            if isAffected, !children.isEmpty { branches.insert(component.id) }
            return Node(component: component, children: children, isAffected: isAffected)
        }
        let topLevel = (nested[nil] ?? []).compactMap(node)
        roots = topLevel + ordered.compactMap(node)
        affectedBranches = branches
    }
}
