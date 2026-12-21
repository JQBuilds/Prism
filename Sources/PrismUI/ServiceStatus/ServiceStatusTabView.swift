import SwiftUI
import PrismCore

public struct ServiceStatusTabView: View {
    private let model: PrismUIModel
    private let now: Date
    @Environment(\.prismStrings) private var strings
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(model: PrismUIModel, now: Date = .now) {
        self.model = model
        self.now = now
    }

    private var providers: [OfficialProviderReadout] {
        StatusProviderID.independentlyReported.compactMap { provider in
            model.providerSnapshots[provider].map { OfficialProviderReadout(snapshot: $0, now: now) }
        }
    }

    public var body: some View {
        let providers = providers
        let affected = providers.filter(\.hasImpact)
        let incidents = providers.flatMap { readout in
            readout.incidents.map { IncidentOverview(incident: $0, cached: !readout.isCurrent) }
        }.sorted { ($0.cached ? 1 : 0, -$0.incident.startedAt.timeIntervalSince1970, $0.id)
            < ($1.cached ? 1 : 0, -$1.incident.startedAt.timeIntervalSince1970, $1.id) }
        VStack(alignment: .leading, spacing: 0) {
            controls(providers: providers, affected: affected)
            if !incidents.isEmpty {
                PrismSectionDivider()
                VStack(alignment: .leading, spacing: 6) {
                    PrismSectionTitle(title: strings.localized("活动事故", "Active incidents"))
                    VStack(spacing: 6) {
                        ForEach(incidents) { item in
                            incidentCard(item)
                        }
                    }
                }
            }
            PrismSectionDivider()
            PrismSectionTitle(title: strings(.sectionProviders))
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(Array(StatusProviderID.independentlyReported.enumerated()), id: \.element) { index, id in
                    if index > 0 {
                        PrismHairline()
                    }
                    Group {
                        if let provider = providers.first(where: { $0.snapshot.id == id }) {
                            if !model.showOnlyAffectedComponents || provider.hasImpact {
                                providerCard(provider)
                            }
                        } else if !model.showOnlyAffectedComponents {
                            unloadedProvider(id)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
            .padding(.top, 4)
        }
        .onChange(of: providers.contains(where: \.isCurrent), initial: true) {
            model.initializeOfficialExpansion(now: now)
        }
    }

    private func controls(providers: [OfficialProviderReadout], affected: [OfficialProviderReadout]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(summary(providers: providers, affected: affected))
                    .font(.system(size: 13, weight: .medium))
                    .accessibilityAddTraits(.isHeader)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if model.isRefreshingOfficialStatus {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel(strings.localized("正在刷新官方状态", "Refreshing official status"))
                }
                Button(strings(.refresh), systemImage: "arrow.clockwise", action: model.actions.onRefreshOfficialStatus)
                    .labelStyle(.iconOnly)
                    .disabled(model.isRefreshingOfficialStatus || !model.settings.officialStatusRefreshEnabled)
                    .help(strings.localized("刷新官方状态", "Refresh official status"))
            }
            if let lastUpdated = model.officialStatusLastUpdatedAt {
                Text(strings.localized("上次更新", "Last updated") + " · " + strings.date(lastUpdated))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 5) {
                Button(model.showOnlyAffectedComponents
                       ? strings.localized("查看全部", "Show all") : strings.localized("仅显异常", "Issues only")) {
                    model.showOnlyAffectedComponents.toggle()
                }
                Button(strings.localized("全部折叠", "Collapse all")) {
                    model.expandedProviderIDs.removeAll()
                    model.expandedGroupIDs.removeAll()
                }
                .disabled(model.expandedProviderIDs.isEmpty && model.expandedGroupIDs.isEmpty)
                Spacer(minLength: 0)
                Picker(strings.localized("历史窗口", "History window"), selection: Binding(
                    get: { model.officialHistoryRange }, set: model.selectOfficialHistoryRange
                )) {
                    ForEach(StatusHistoryRange.allCases, id: \.self) { range in
                        Text(strings.historyRange(range)).tag(range)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            .font(.system(size: 10.5, weight: .regular))
            .controlSize(.small)
        }
    }

    private func summary(providers: [OfficialProviderReadout], affected: [OfficialProviderReadout]) -> String {
        if !affected.isEmpty {
            let components = affected.reduce(0) { $0 + $1.affectedComponentIDs.count }
            let providerLabel = affected.count == 1 ? "provider" : "providers"
            let componentLabel = components == 1 ? "component" : "components"
            return strings.localized("\(affected.count) 个服务商存在异常 · \(components) 个组件受影响",
                                     "\(affected.count) \(providerLabel) with issues · \(components) \(componentLabel) affected")
        }
        let current = providers.filter { $0.isCurrent && [.operational, .noActiveIncident].contains($0.liveHealth) }
        if current.isEmpty { return strings.localized("等待可用的官方状态数据", "Waiting for official status data") }
        let unknown = StatusProviderID.independentlyReported.count - current.count
        if unknown == 0 { return strings.localized("未发现官方服务异常", "No official service issues found") }
        return strings.localized("\(current.count) 个服务商未报告异常 · \(unknown) 个状态未知或无源",
                                 "\(current.count) providers without reported issues · \(unknown) unknown or unsupported")
    }

    private func incidentCard(_ item: IncidentOverview) -> some View {
        let incident = item.incident
        return Button {
            model.selectedIncident = incident
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text(incident.title).font(.system(size: 13, weight: .medium))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 3)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                HStack(spacing: 0) {
                    Text(incident.providerID.displayName + " · " + strings.incidentStage(incident.lifecycleStage) + " · ")
                    PrismIncidentElapsedText(startedAt: incident.startedAt, cached: item.cached)
                }
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                if item.cached {
                    Text(strings.localized("缓存记录 · 当前阶段待确认", "Cached record · Current stage unconfirmed"))
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Text(affectedComponents(incident, strings: strings))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color(nsColor: .systemOrange).opacity(0.08))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }

    private func unloadedProvider(_ id: StatusProviderID) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            statusLabel(id.displayName, health: id == .googleAntigravity ? .unsupportedSource : .unknown)
            if id == .googleAntigravity { personalScopeNote }
        }
        .padding(.vertical, 3)
        .id(id.rawValue)
    }

    private func providerCard(_ provider: OfficialProviderReadout) -> some View {
        let snapshot = provider.snapshot
        let incidents = incidentsByID(provider: provider)
        let isExpanded = model.expandedProviderIDs.contains(snapshot.id)
        return VStack(alignment: .leading, spacing: 0) {
            PrismExpandableRow(isExpanded: isExpanded, onToggle: {
                model.toggleProviderExpansion(snapshot.id)
            }) {
                HStack(spacing: 6) {
                    if let image = PrismVendorIcon.image(for: snapshot.id.relatedServiceID) {
                        Image(nsImage: image).resizable().scaledToFit().frame(width: 18, height: 18)
                            .accessibilityHidden(true)
                    }
                    statusLabel(provider.name, health: provider.liveHealth, override: cachedTitle(provider))
                }
            }
            if isExpanded {
                LazyVStack(alignment: .leading, spacing: 7) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(strings.statusSource(snapshot.statusSource))
                        if let date = snapshot.lastValidatedAt { Text("· " + strings.date(date)) }
                        Spacer(minLength: 3)
                        Button {
                            model.actions.onOpenOfficialURL(snapshot.officialURL)
                        } label: {
                            Label(strings.localized("官方站点", "Official site"), systemImage: "arrow.up.right")
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(Color.accentColor)
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    if snapshot.id == .googleAntigravity { personalScopeNote }
                    if snapshot.sourceConfidence == .incidentFeedOnly {
                        Text(strings.localized("官方事件流", "Official incident feed"))
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    let target = StatusTargetRef.provider(snapshot.id)
                    if let history = model.officialHistoryResults[target.id], history.range == model.officialHistoryRange {
                        historyBar(
                            title: provider.name, source: snapshot.statusSource, result: history,
                            incidents: incidents, targetID: target.id
                        )
                    }
                    ForEach(snapshot.productGroups.filter { provider.parentGroup(of: $0.id) == nil }) { group in
                        let tree = OfficialComponentTree(group: group, affected: provider.affectedComponentIDs)
                        if shows(group: group, tree: tree, provider: provider) {
                            productGroup(group, tree: tree, provider: provider, incidents: incidents, ancestors: [])
                        }
                    }
                }
                .padding(.top, 5)
                .padding(.leading, 15)
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: isExpanded)
        .id(snapshot.id.rawValue)
    }

    private var personalScopeNote: some View {
        Text(strings.localized("个人版暂无独立官方状态源", "Personal edition has no independent official status source"))
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
    }

    private func productGroup(
        _ group: ServiceProductGroup, tree: OfficialComponentTree, provider: OfficialProviderReadout,
        incidents: [String: ServiceIncident], ancestors: Set<String>
    ) -> some View {
        let target = StatusTargetRef.product(providerID: group.providerID, productID: group.id)
        let title = displayName(group.displayName, localized: group.localizedName)
        let health = provider.isCurrent || group.aggregateStatus == .unsupportedSource ? group.aggregateStatus : .unknown
        let isExpanded = model.expandedGroupIDs.contains(target.id)
        return VStack(alignment: .leading, spacing: 4) {
            PrismExpandableRow(isExpanded: isExpanded, onToggle: {
                model.toggleGroupExpansion(target.id)
            }) {
                statusLabel(title, health: health)
            }
            if isExpanded {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(tree.roots) { node in
                        componentRow(node, provider: provider, incidents: incidents, ancestors: ancestors.union([group.id]))
                    }
                }
                .padding(.leading, 15)
                .transition(.opacity)
            }
            if let history = model.officialHistoryResults[target.id], history.range == model.officialHistoryRange {
                historyBar(
                    title: title, source: provider.snapshot.statusSource, result: history,
                    incidents: incidents, targetID: target.id
                )
                    .padding(.leading, 15)
            }
        }
        .padding(.leading, 2)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: isExpanded)
        .id(target.id)
    }

    private func componentRow(
        _ node: OfficialComponentTree.Node, provider: OfficialProviderReadout,
        incidents: [String: ServiceIncident], ancestors: Set<String>
    ) -> AnyView {
        let component = node.component
        let target = StatusTargetRef.component(
            providerID: component.providerID, productID: component.groupID, componentID: component.id
        )
        let title = displayName(component.displayName, localized: component.localizedName)
        let health = if component.isPersonalScopeUnavailable { OfficialHealthState.unsupportedSource }
        else if provider.isCurrent { component.currentStatus }
        else { OfficialHealthState.unknown }
        let history = model.officialHistoryResults[target.id]
        let range = model.officialHistoryRange
        let buckets = range == .ninetyDays && !component.history90d.isEmpty
            ? component.history90d : (component.history30d.isEmpty ? component.history90d : component.history30d)
        let availability: AvailabilityMetric = switch range {
        case .sevenDays: .unavailable(reason: .noData, coverageRatio: nil)
        case .thirtyDays: component.uptime30d
        case .ninetyDays: component.uptime90d
        }
        if !component.isLeaf, !ancestors.contains(component.id),
           let group = provider.snapshot.productGroups.first(where: { $0.id == component.id }) {
            let tree = OfficialComponentTree(group: group, affected: provider.affectedComponentIDs)
            guard shows(group: group, tree: tree, provider: provider) else { return AnyView(EmptyView()) }
            return AnyView(productGroup(group, tree: tree, provider: provider, incidents: incidents, ancestors: ancestors)
                .id(target.id))
        }
        guard !model.showOnlyAffectedComponents || node.isAffected else { return AnyView(EmptyView()) }
        let isExpanded = model.expandedGroupIDs.contains(availabilityKey(target.id))
        let hasHistory = !component.isPersonalScopeUnavailable
            && (component.isLeaf || history?.range == range || !buckets.isEmpty)
        let description: String? = if provider.isCurrent, let value = component.statusDescription,
                                      !value.isEmpty { value } else { nil }

        if node.children.isEmpty {
            return AnyView(VStack(alignment: .leading, spacing: 2) {
                if component.isPersonalScopeUnavailable {
                    statusLabel(title, health: health)
                    personalScopeNote
                } else {
                    PrismHoverRowButton(action: { toggleAvailability(target.id) }) {
                        statusLabel(title, health: health)
                    }
                    .accessibilityLabel(title)
                    .accessibilityValue(strings.officialHealth(health))
                    .accessibilityHint(isExpanded
                        ? strings.localized("收起可用率明细", "Hide availability details")
                        : strings.localized("展开三口径可用率明细", "Show availability details"))
                    if isExpanded, let description {
                        Text(description)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if hasHistory {
                        historyBar(
                            title: title, source: component.dataSource, result: history,
                            fallbackBuckets: buckets, fallbackAvailability: availability,
                            incidents: incidents, targetID: target.id
                        )
                    }
                }
            }
            .padding(.leading, 10)
            .padding(.vertical, 2)
            .id(target.id))
        }

        let isGroupExpanded = model.expandedGroupIDs.contains(target.id)
        return AnyView(VStack(alignment: .leading, spacing: 2) {
            PrismExpandableRow(isExpanded: isGroupExpanded, onToggle: {
                model.toggleGroupExpansion(target.id)
            }) {
                statusLabel(title, health: health)
            }
            if isGroupExpanded {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(node.children) { child in
                        componentRow(child, provider: provider, incidents: incidents, ancestors: ancestors)
                    }
                }
                .padding(.leading, 15)
                .transition(.opacity)
            }
            if component.isPersonalScopeUnavailable {
                personalScopeNote
            } else {
                if isExpanded, let description {
                    Text(description)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if hasHistory {
                    historyBar(
                        title: title, source: component.dataSource, result: history,
                        fallbackBuckets: buckets, fallbackAvailability: availability,
                        incidents: incidents, targetID: target.id
                    )
                }
            }
        }
        .padding(.leading, 10)
        .padding(.vertical, 2)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: isGroupExpanded)
        .id(target.id))
    }

    private func shows(group: ServiceProductGroup, tree: OfficialComponentTree, provider: OfficialProviderReadout) -> Bool {
        guard model.showOnlyAffectedComponents else { return true }
        if group.aggregateStatus.hasOfficialImpact && provider.isCurrent || tree.roots.contains(where: \.isAffected) { return true }
        let affected = provider.affectedComponentIDs
        return provider.snapshot.productGroups.contains { candidate in
            candidate.components.contains { affected.contains($0.id) }
                && provider.groupPath(to: candidate.id).contains { $0.id == group.id }
        }
    }

    private func historyBar(
        title: String, source: StatusSourceKind, result: StatusHistoryResult?,
        fallbackBuckets: [ServiceHistoryBucket] = [],
        fallbackAvailability: AvailabilityMetric = .unavailable(reason: .noData, coverageRatio: nil),
        incidents: [String: ServiceIncident],
        targetID: String
    ) -> some View {
        let expanded = model.expandedGroupIDs.contains(availabilityKey(targetID))
        return StatusHistoryBarCanvas(
            title: title, source: source, range: model.officialHistoryRange, now: now, result: result,
            fallbackBuckets: fallbackBuckets, fallbackAvailability: fallbackAvailability,
            availabilityByMethod: model.officialHistoryByMethod[targetID] ?? [:],
            incidentsByID: incidents,
            layout: .compact(expanded: expanded),
            onBackgroundTap: { toggleAvailability(targetID) }
        ) { model.selectedIncident = $0 }
    }

    private func availabilityKey(_ id: String) -> String { "availability:\(id)" }

    private func toggleAvailability(_ id: String) {
        let key = availabilityKey(id)
        if model.expandedGroupIDs.contains(key) {
            model.expandedGroupIDs.remove(key)
        } else {
            model.expandedGroupIDs.insert(key)
        }
    }

    private func statusLabel(_ title: String, health: OfficialHealthState, override: String? = nil) -> some View {
        let tint = statusTint(health)
        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(title).font(.system(size: 13, weight: .medium))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            HStack(spacing: 4) {
                Image(systemName: statusSymbol(health))
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(tint)
                    .accessibilityHidden(true)
                Text(override ?? strings.officialHealth(health))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.trailing)
            }
            .accessibilityElement(children: .combine)
        }
    }

    private func statusTint(_ health: OfficialHealthState) -> Color {
        Color(nsColor: PrismOfficialPalette.color(health.indicator, dark: colorScheme == .dark))
    }

    private func statusSymbol(_ health: OfficialHealthState) -> String {
        switch health {
        case .operational: "checkmark.circle"
        case .noActiveIncident: "circle"
        case .underMaintenance: "wrench"
        case .degradedPerformance, .partialOutage, .majorOutage: "exclamationmark.triangle"
        case .unknown, .unavailable, .unsupportedSource: "questionmark.circle"
        }
    }

    private func cachedTitle(_ provider: OfficialProviderReadout) -> String? {
        guard provider.liveHealth == .unknown else { return nil }
        if provider.snapshot.freshness == .stale || provider.snapshot.freshness == .cachedOffline
            || provider.snapshot.freshness == .fresh && provider.snapshot.lastValidatedAt != nil && !provider.isCurrent {
            return strings.localized("数据过期", "Stale data")
        }
        return nil
    }

    private func displayName(_ name: String, localized: String?) -> String {
        strings.locale.identifier == "en" ? name : (localized ?? name)
    }

    private func incidentsByID(provider: OfficialProviderReadout) -> [String: ServiceIncident] {
        let snapshot = provider.snapshot
        let historical = model.officialHistoryIncidents.filter { $0.providerID == snapshot.id }
        let records = historical + snapshot.recentResolvedIncidents + snapshot.scheduledMaintenances + snapshot.activeIncidents
        return Dictionary(records.flatMap { [($0.id, $0), ($0.scopedID, $0)] }, uniquingKeysWith: { _, latest in latest })
    }

    private struct IncidentOverview: Identifiable {
        let incident: ServiceIncident
        let cached: Bool
        var id: String { incident.scopedID }
    }
}

extension PrismUIModel {
    func toggleProviderExpansion(_ id: StatusProviderID) {
        if expandedProviderIDs.contains(id) {
            expandedProviderIDs.remove(id)
        } else {
            expandedProviderIDs.insert(id)
        }
    }

    func toggleGroupExpansion(_ id: String) {
        if expandedGroupIDs.contains(id) {
            expandedGroupIDs.remove(id)
        } else {
            expandedGroupIDs.insert(id)
        }
    }
}

/// Whole-header hit target for the three-level official status tree. Every
/// point of the row — chevron, title, empty space and trailing status badge —
/// toggles expansion with Control Center–style hover feedback.
private struct PrismExpandableRow<Label: View>: View {
    let isExpanded: Bool
    let onToggle: () -> Void
    let label: Label
    @Environment(\.prismStrings) private var strings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @PrismViewState private var hovered = false

    init(isExpanded: Bool, onToggle: @escaping () -> Void, @ViewBuilder label: () -> Label) {
        self.isExpanded = isExpanded
        self.onToggle = onToggle
        self.label = label()
    }

    var body: some View {
        Button(action: onToggle) {
            HStack(spacing: 5) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: isExpanded)
                    .frame(width: 10)
                    .accessibilityHidden(true)
                label
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .padding(.vertical, 5)
            .background {
                if hovered {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.primary.opacity(0.055))
                        .padding(.horizontal, -6)
                }
            }
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .onHover { hovered = $0 }
        .accessibilityAddTraits(.isButton)
        .accessibilityValue(isExpanded
            ? strings.localized("已展开", "Expanded")
            : strings.localized("已折叠", "Collapsed"))
    }
}

/// Full-width leaf row with the same soft hover highlight as the expandable
/// headers, used for availability detail toggles.
private struct PrismHoverRowButton<Label: View>: View {
    let action: () -> Void
    let label: Label
    @PrismViewState private var hovered = false

    init(action: @escaping () -> Void, @ViewBuilder label: () -> Label) {
        self.action = action
        self.label = label()
    }

    var body: some View {
        Button(action: action) {
            label
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .padding(.vertical, 4)
                .background {
                    if hovered {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color.primary.opacity(0.055))
                            .padding(.horizontal, -6)
                    }
                }
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .onHover { hovered = $0 }
    }
}

/// Small relative-time leaf for active incident rows.
private struct PrismIncidentElapsedText: View {
    let startedAt: Date
    let cached: Bool
    @Environment(\.prismStrings) private var strings

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { timeline in
            let duration = strings.statusDuration(timeline.date.timeIntervalSince(startedAt))
            Text(cached
                ? strings.localized("开始于 \(duration)前", "Started \(duration) ago")
                : strings.localized("持续 \(duration)", "Ongoing for \(duration)"))
        }
    }
}
