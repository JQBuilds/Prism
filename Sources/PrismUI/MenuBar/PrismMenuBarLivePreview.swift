import SwiftUI
import PrismCore
import PrismMetrics

public enum PrismMenuBarPreviewScenario: String, Hashable, CaseIterable, Sendable {
    case normal, degraded, severe, unknown, stale

    func name(_ strings: PrismStrings) -> String {
        switch self {
        case .normal: strings.localized("正常", "Normal")
        case .degraded: strings.localized("性能下降", "Degraded")
        case .severe: strings.localized("严重异常", "Major outage")
        case .unknown: strings.localized("状态未知", "Unknown")
        case .stale: strings.localized("数据过期", "Stale data")
        }
    }
}

public struct PrismMenuBarLivePreview: View {
    let configuration: MenuBarConfiguration
    let scenario: PrismMenuBarPreviewScenario
    let selected: Bool
    @Environment(\.prismStrings) private var strings

    public init(
        configuration: MenuBarConfiguration, scenario: PrismMenuBarPreviewScenario,
        selected: Bool = false
    ) {
        self.configuration = configuration
        self.scenario = scenario
        self.selected = selected
    }

    public var body: some View {
        let presentation = Self.presentation(for: configuration, scenario: scenario, strings: strings)
        HStack {
            Text(strings.localized("外观预览", "Appearance preview"))
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            PreviewContent(presentation: presentation, selected: selected)
                .frame(width: presentation.width, height: 22)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(selected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.regularMaterial),
                            in: RoundedRectangle(cornerRadius: 7))
                .accessibilityHidden(true)
        }
        .help(presentation.tooltip)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(strings.localized("外观预览", "Appearance preview"))
        .accessibilityValue(presentation.accessibilityValue)
    }

    static func presentation(
        for configuration: MenuBarConfiguration, scenario: PrismMenuBarPreviewScenario, strings: PrismStrings
    ) -> PrismMenuBarPresentation {
        let health: OfficialHealthState = switch scenario {
        case .normal, .stale: .operational
        case .degraded: .degradedPerformance
        case .severe: .majorOutage
        case .unknown: .unknown
        }
        let freshness: StatusFreshness = switch scenario {
        case .stale: .stale
        case .unknown: .neverFetched
        default: .fresh
        }
        let latency: Double? = switch scenario {
        case .normal, .stale: 189
        case .degraded: 389
        case .severe, .unknown: nil
        }
        let alert: MenuBarAlertLevel = switch scenario {
        case .degraded: .warning
        case .severe: .critical
        default: .normal
        }
        let lines = ServiceID.allCases.map { service in
            MenuBarServiceLine(serviceID: service, latencyMs: latency,
                               category: scenario == .severe ? .serverError5xx : nil,
                               isAbnormal: alert != .normal, reason: nil, consecutiveFailureCount: 0,
                               isAwaitingFirstSample: scenario == .unknown)
        }
        let scopeTargets: [StatusTargetRef] = switch configuration.officialStatusScope {
        case .followLatencyTarget:
            StatusProviderID.allCases.first { $0.relatedServiceID == configuration.latencyTarget.serviceID }
                .map { [.provider($0)] } ?? MenuBarConfiguration.defaultTargets
        case let .provider(id): [.provider(id)]
        case let .product(provider, product): [.product(providerID: provider, productID: product)]
        case let .component(target): [target]
        case .allWatchedServices: MenuBarConfiguration.defaultTargets
        case let .customTargets(targets): targets
        }
        let catalog = OfficialStatusTargetOption.catalog(snapshots: [:])
        let targets = configuration.indicatorStyle == .matrix2x2 ? configuration.matrixTargets : configuration.multiDotTargets
        func sampleHealth(for target: StatusTargetRef) -> OfficialHealthState {
            let isPersonal = target.id == StatusTargetRef.provider(.googleAntigravity).id
            return if isPersonal { .unsupportedSource }
            else if target.providerID == .googleGemini && scenario == .normal { .noActiveIncident }
            else { health }
        }
        let sampleStates = scopeTargets.map(sampleHealth(for:))
        let status = AggregatedOfficialStatus(
            health: sampleStates.filter { $0 != .unsupportedSource }.max() ?? sampleStates.first ?? .unknown,
            freshness: freshness,
            summaryText: scopeTargets.map { OfficialStatusTargetOption.title(for: $0, in: catalog) }.joined(separator: " · ")
        )
        let dots = targets.filter { StatusProviderID.independentlyReported.contains($0.providerID) }.prefix(3).map { target in
            MenuBarIndicatorDotModel(target: target, label: OfficialStatusTargetOption.title(for: target, in: catalog),
                                     health: sampleHealth(for: target), freshness: freshness)
        }
        return PrismMenuBarPresentation(
            summary: MenuBarSummary(
                aggregateLatencyMs: latency, contributingServiceCount: latency == nil ? 0 : lines.count,
                enabledServiceCount: lines.count, alertLevel: alert, lines: lines, compactText: "",
                tooltipText: scenario.name(strings), accessibilityDescription: scenario.name(strings)
            ),
            configuration: configuration, officialStatus: status, dots: dots, language: strings.language
        )
    }
}

private struct PreviewContent: NSViewRepresentable {
    let presentation: PrismMenuBarPresentation
    let selected: Bool
    @Environment(\.colorScheme) private var colorScheme

    func makeNSView(context: Context) -> PrismStatusBarContentView {
        PrismStatusBarContentView(frame: .zero)
    }

    func updateNSView(_ view: PrismStatusBarContentView, context: Context) {
        view.appearance = NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)
        view.apply(presentation, selected: selected)
    }
}
