import Foundation
import PrismCore

public struct OfficialStatusSearchMatch: Sendable, Hashable, Identifiable {
    public var id: String { "\(providerID.rawValue):\(groupID):\(component.id)" }
    public var providerID: StatusProviderID
    public var providerName: String
    public var groupID: String
    public var groupDisplayName: String
    public var component: ServiceComponent

    public init(
        providerID: StatusProviderID,
        providerName: String,
        groupID: String,
        groupDisplayName: String,
        component: ServiceComponent
    ) {
        self.providerID = providerID
        self.providerName = providerName
        self.groupID = groupID
        self.groupDisplayName = groupDisplayName
        self.component = component
    }
}

public struct OfficialStatusAggregator: OfficialStatusAggregatorProtocol {
    public init() {}

    public func aggregate(
        targets: [StatusTargetRef],
        snapshots: [StatusProviderID: StatusProviderSnapshot],
        now: Date
    ) -> AggregatedOfficialStatus {
        struct Resolution {
            let target: StatusTargetRef
            let state: OfficialHealthState
            let missing: Bool
        }

        var resolutions: [Resolution] = []
        var missingTargetIDs: [String] = []
        var missingSet = Set<String>()
        var targetedSnapshots: [StatusProviderID: StatusProviderSnapshot] = [:]
        var hasMissingProvider = false

        func recordMissing(_ target: StatusTargetRef) {
            if missingSet.insert(target.id).inserted {
                missingTargetIDs.append(target.id)
            }
        }

        for target in targets {
            let providerID = target.providerID
            guard let snapshot = snapshots[providerID] else {
                hasMissingProvider = true
                recordMissing(target)
                resolutions.append(Resolution(target: target, state: .unknown, missing: true))
                continue
            }
            targetedSnapshots[providerID] = snapshot
            let fresh = isLiveFresh(snapshot, now: now)

            let state: OfficialHealthState
            switch target {
            case .provider:
                if snapshot.overallStatus == .unsupportedSource {
                    state = .unsupportedSource
                } else if !fresh {
                    state = .unknown
                } else {
                    state = normalizedAggregateState(snapshot.overallStatus)
                }
            case let .product(_, productID):
                if let group = snapshot.productGroups.first(where: { $0.id == productID }) {
                    state = group.aggregateStatus == .unsupportedSource ? .unsupportedSource
                        : fresh ? normalizedAggregateState(group.aggregateStatus) : .unknown
                } else if let component = findComponent(id: productID, in: snapshot) {
                    state = resolveComponentState(component, fresh: fresh)
                } else {
                    recordMissing(target)
                    state = .unknown
                }
            case let .component(_, _, componentID, _):
                if let component = findComponent(id: componentID, in: snapshot) {
                    state = resolveComponentState(component, fresh: fresh)
                } else {
                    recordMissing(target)
                    state = .unknown
                }
            }
            resolutions.append(Resolution(target: target, state: state, missing: false))
        }

        let counts = StatusAdapterSupport.counts(from: resolutions.map(\.state))
        var worstFault: OfficialHealthState?
        for resolution in resolutions {
            switch resolution.state {
            case .underMaintenance, .degradedPerformance, .partialOutage, .majorOutage:
                if worstFault == nil || resolution.state.severityRank > worstFault!.severityRank {
                    worstFault = resolution.state
                }
            default:
                break
            }
        }

        var activeIncidentCount = 0
        var hasAmbiguousGlobalIncident = false
        var hasInformationalNotice = false
        for snapshot in targetedSnapshots.values {
            let snapshotFresh = isLiveFresh(snapshot, now: now)
            for incident in snapshot.activeIncidents where isActiveIncident(incident, now: now) {
                if incident.hasAmbiguousGlobalScope {
                    hasAmbiguousGlobalIncident = true
                }
                if snapshotFresh && incident.isInformational {
                    hasInformationalNotice = true
                }
                if snapshotFresh && snapshot.overallStatus != .unsupportedSource {
                    activeIncidentCount += 1
                }
            }
        }

        let health: OfficialHealthState
        if let worstFault {
            health = worstFault
        } else if counts.unknown > 0 {
            health = .unknown
        } else {
            let coveredHealthy = counts.operational + counts.noActive
            if coveredHealthy == 0 {
                health = counts.unsupported > 0 ? .unsupportedSource : .unknown
            } else if counts.noActive == 0 {
                health = .operational
            } else {
                // Mixed operational + incident-only sources stay a ring, never solid green.
                health = .noActiveIncident
            }
        }

        let hasPartialCoverage = counts.unknown > 0 || !missingTargetIDs.isEmpty
        let freshness = aggregateFreshness(
            targetedSnapshots: Array(targetedSnapshots.values),
            hasMissingProvider: hasMissingProvider,
            now: now
        )
        let summaryText = makeSummaryText(
            health: health,
            counts: counts,
            unknownCount: counts.unknown,
            missingTargetIDs: missingTargetIDs
        )

        return AggregatedOfficialStatus(
            health: health,
            freshness: freshness,
            hasPartialCoverage: hasPartialCoverage,
            hasAmbiguousGlobalIncident: hasAmbiguousGlobalIncident,
            operationalCount: counts.operational,
            noActiveIncidentCount: counts.noActive,
            affectedCount: counts.affected,
            unknownCount: counts.unknown,
            unsupportedCount: counts.unsupported,
            activeIncidentCount: activeIncidentCount,
            summaryText: summaryText,
            missingTargetIDs: missingTargetIDs,
            hasInformationalNotice: hasInformationalNotice
        )
    }

    // MARK: - Search / filter

    public func searchComponents(
        matching query: String,
        in snapshots: [StatusProviderID: StatusProviderSnapshot]
    ) -> [OfficialStatusSearchMatch] {
        let queryTokens = tokenize(query)
        guard !queryTokens.isEmpty else { return [] }
        var results: [OfficialStatusSearchMatch] = []
        for providerID in StatusProviderID.allCases {
            guard let snapshot = snapshots[providerID] else { continue }
            for group in snapshot.productGroups {
                for component in group.components {
                    var fields: [String] = [
                        providerID.displayName,
                        snapshot.displayName,
                        group.displayName,
                        group.id,
                        component.id,
                        component.displayName,
                        component.officialName,
                    ]
                    if let localized = component.localizedName { fields.append(localized) }
                    if matches(tokens: queryTokens, fields: fields) {
                        results.append(
                            OfficialStatusSearchMatch(
                                providerID: providerID,
                                providerName: providerID.displayName,
                                groupID: group.id,
                                groupDisplayName: group.displayName,
                                component: component
                            )
                        )
                    }
                }
            }
        }
        return results
    }

    public func search(
        matching query: String,
        in snapshots: [StatusProviderID: StatusProviderSnapshot]
    ) -> [OfficialStatusSearchMatch] {
        searchComponents(matching: query, in: snapshots)
    }

    public func filterComponents(
        matching query: String,
        in snapshots: [StatusProviderID: StatusProviderSnapshot]
    ) -> [OfficialStatusSearchMatch] {
        searchComponents(matching: query, in: snapshots)
    }

    // MARK: - Resolution helpers

    private func findComponent(id: String, in snapshot: StatusProviderSnapshot) -> ServiceComponent? {
        for group in snapshot.productGroups {
            if let component = group.components.first(where: { $0.id == id }) {
                return component
            }
        }
        return nil
    }

    private func resolveComponentState(_ component: ServiceComponent, fresh: Bool) -> OfficialHealthState {
        if component.isPersonalScopeUnavailable || component.currentStatus == .unsupportedSource {
            return .unsupportedSource
        }
        guard fresh else { return .unknown }
        return normalizedAggregateState(component.currentStatus)
    }

    private func normalizedAggregateState(_ state: OfficialHealthState) -> OfficialHealthState {
        state == .unavailable ? .unknown : state
    }

    private func isLiveFresh(_ snapshot: StatusProviderSnapshot, now: Date) -> Bool {
        if snapshot.overallStatus == .unsupportedSource {
            return snapshot.freshness == .fresh
        }
        guard snapshot.freshness == .fresh,
              snapshot.lastFailureSummary == nil,
              let lastValidatedAt = snapshot.lastValidatedAt else {
            return false
        }
        let threshold = Double(OfficialStatusContract.freshnessThreshold.components.seconds)
        let age = now.timeIntervalSince(lastValidatedAt)
        return age <= threshold
    }

    private func isActiveIncident(_ incident: ServiceIncident, now: Date) -> Bool {
        guard !incident.lifecycleStage.isTerminal else { return false }
        if let resolvedAt = incident.resolvedAt {
            return resolvedAt > now
        }
        return true
    }

    private func aggregateFreshness(
        targetedSnapshots: [StatusProviderSnapshot],
        hasMissingProvider: Bool,
        now: Date
    ) -> StatusFreshness {
        if targetedSnapshots.isEmpty && !hasMissingProvider {
            return .neverFetched
        }
        var hasFresh = false
        var hasStale = false
        var hasCachedOffline = false
        var hasNever = false
        for snapshot in targetedSnapshots {
            if isLiveFresh(snapshot, now: now) {
                hasFresh = true
            } else {
                if snapshot.lastFailureSummary != nil {
                    hasStale = true
                } else {
                    switch snapshot.freshness {
                    case .neverFetched:
                        hasNever = true
                    case .cachedOffline:
                        hasCachedOffline = true
                    case .stale, .fresh:
                        hasStale = true
                    }
                }
            }
        }
        if hasMissingProvider {
            if hasFresh { hasStale = true } else { hasNever = true }
        }
        if hasFresh && !hasStale && !hasCachedOffline && !hasNever {
            return .fresh
        }
        if hasFresh {
            return .stale
        }
        if hasCachedOffline && !hasStale && !hasNever {
            return .cachedOffline
        }
        if hasNever && !hasStale && !hasCachedOffline {
            return .neverFetched
        }
        if hasCachedOffline && !hasStale && hasNever {
            return .cachedOffline
        }
        if hasStale {
            return .stale
        }
        return .neverFetched
    }

    private func makeSummaryText(
        health: OfficialHealthState,
        counts: (operational: Int, noActive: Int, affected: Int, unknown: Int, unsupported: Int),
        unknownCount: Int,
        missingTargetIDs: [String]
    ) -> String {
        let healthy = counts.operational + counts.noActive
        var text: String
        switch health {
        case .majorOutage:
            text = "官方报告重大中断"
        case .partialOutage:
            text = "官方报告局部中断"
        case .degradedPerformance:
            text = "官方报告服务降级"
        case .underMaintenance:
            text = "官方维护或信息公告"
        case .operational:
            text = "全部 \(counts.operational) 项官方确认正常"
        case .noActiveIncident:
            if counts.operational > 0 {
                text = "\(healthy) 项正常（\(counts.operational) 项官方确认正常，\(counts.noActive) 项未发现官方活动事件）"
            } else {
                text = "\(counts.noActive) 项未发现官方活动事件"
            }
        case .unknown, .unavailable:
            if healthy == 0 {
                text = unknownCount > 0 ? "全部 \(unknownCount) 项状态未知" : "暂无监控目标"
            } else {
                text = "部分覆盖：\(healthy) 项正常，\(unknownCount) 项状态未知"
            }
        case .unsupportedSource:
            if counts.unsupported > 0 && healthy == 0 && counts.affected == 0 {
                text = "仅含无公开官方状态源的目标（\(counts.unsupported) 项）"
            } else {
                text = "状态未知"
            }
        }
        if counts.affected > 0 && health != .operational && health != .noActiveIncident && health != .unsupportedSource {
            if unknownCount > 0 {
                text += "（\(counts.affected) 项受影响，另有 \(unknownCount) 项未知）"
            } else {
                text += "（\(counts.affected) 项受影响）"
            }
        } else if unknownCount > 0 && health != .unknown && health != .unavailable {
            text += "（另有 \(unknownCount) 项未知）"
        }
        if counts.unsupported > 0 && health != .unsupportedSource {
            text += "；另有 \(counts.unsupported) 项无公开官方状态源"
        }
        if !missingTargetIDs.isEmpty && health != .unknown && health != .unavailable && unknownCount == 0 {
            text += "（缺失目标 \(missingTargetIDs.count) 项）"
        }
        return text
    }

    private func tokenize(_ text: String) -> [String] {
        text.lowercased()
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
    }

    private func matches(tokens queryTokens: [String], fields: [String]) -> Bool {
        var fieldTokens: [String] = []
        for field in fields {
            fieldTokens.append(contentsOf: tokenize(field))
        }
        for token in queryTokens {
            if !fieldTokens.contains(where: { $0 == token || $0.hasPrefix(token) }) {
                return false
            }
        }
        return true
    }
}
