import SwiftUI
import PrismCore
import PrismMetrics

/// Opt-in data for previews and a clearly labeled UI demonstration.
@MainActor
public enum PrismVisualDemoFactory {
    public enum Scenario: String, Sendable {
        case normal, anomaly, detail, settings
        case serviceStatusNormal, serviceStatusDegraded, serviceStatusIncident, menuBarPreview
    }

    public static func makeModel(now: Date = .now, scenario: Scenario = .anomaly) async -> PrismUIModel {
        let model = PrismUIModel()
        model.isVisualDemo = true
        let catalog = DefaultProbeCatalog.endpoints()
        let metrics = PrismMetricsCalculator()
        let currentNode = "洛杉矶 · 演示出口"
        let alternateNode = "加拿大 · 演示出口"
        var routes: [ServiceID: ResolvedRoute] = [:]

        for (index, service) in ServiceID.allCases.enumerated() {
            guard let endpoint = catalog.first(where: { $0.serviceID == service && !$0.isAuxiliary }) else { continue }
            let epoch = RouteEpochID()
            let previousEpoch = RouteEpochID()
            let node = service == .claude ? alternateNode : currentNode
            let previousNode = service == .claude ? currentNode : alternateNode
            let route = ResolvedRoute(
                serviceID: service, routeEpochID: epoch, pathID: "preview-\(index)-current",
                displayNodeName: node, displayGroupChain: ["演示策略", node],
                mode: .rule, sourceKind: .mihomoUnixSocket, evidenceLevel: .verifiedConnection,
                isDirect: false, isMultiHop: false, resolvedAt: now
            )
            let samples: [ProbeSample] = (0..<45).map { position in
                let current = position >= 29
                let timestamp = now.addingTimeInterval(Double((position - 44) * 15 - 5))
                let category: ProbeOutcomeCategory = switch position {
                case 35, 36: .localOffline
                case 39 where service == .chatgpt: .timeout
                case 44 where service == .claude && scenario == .anomaly: .policyBlocked403
                default: .success2xx
                }
                let variation = [11, 38, 15, 4, 40, 55, 21, 2, 17][(position + index * 2) % 9]
                let peak = position == 41 && service == .gemini ? 395 : 0
                let latency = Double(265 + 73 * index + variation + peak)
                return ProbeSample(
                    timestamp: timestamp, serviceID: service, endpointID: endpoint.id, endpointRole: endpoint.role,
                    routeEpochID: current ? epoch : previousEpoch,
                    pathID: current ? route.pathID : "preview-\(index)-previous",
                    displayNodeName: current ? node : previousNode, evidenceLevel: .verifiedConnection,
                    httpStatusCode: category == .policyBlocked403 ? 403 : nil,
                    category: category, timing: category.countsAsSuccess ? demoTiming(latency) : .init(),
                    connectionMode: .freshConnection
                )
            }
            routes[service] = route
            model.recentSamples[service] = samples
            model.serviceWindows[service] = await metrics.statistics(
                for: service, endpointID: endpoint.id, routeEpochID: epoch, pathID: route.pathID,
                samples: samples, now: now, probeInterval: .seconds(15), isLocalNetworkOffline: false
            )
        }

        model.proxySnapshot = ProxySnapshot(
            capturedAt: now, sourceKind: .mihomoUnixSocket, mode: .rule,
            isControllerReachable: true, isProxyPortConfigured: true, primaryDisplayNode: currentNode,
            isMultiNodeSplit: true, serviceRoutes: routes, statusSummary: "演示控制器已连接"
        )
        model.icmpStatus = .unavailable(.entryNotPermitted)
        model.lastUpdatedAt = now.addingTimeInterval(-5)
        model.diagnostics = await metrics.diagnostics(
            for: Array(model.serviceWindows.values), proxy: model.proxySnapshot, icmp: model.icmpStatus
        )
        if scenario == .detail { model.selectedDetailService = .chatgpt }
        if [.serviceStatusNormal, .serviceStatusDegraded, .serviceStatusIncident, .menuBarPreview].contains(scenario) {
            populateOfficialStatus(model, scenario: scenario, now: now)
        }
        model.actions = PrismUIActions(
            onRefreshNow: { [weak model] in model?.lastUpdatedAt = .now },
            onTogglePause: { [weak model] in model?.isPaused.toggle() },
            onToggleHighFrequency: { [weak model] in
                guard let model else { return }
                model.isHighFrequencyMode.toggle()
                model.highFrequencyRemainingSeconds = model.isHighFrequencyMode ? 120 : nil
            },
            onColdConnectProbe: { [weak model] service in
                guard let endpoint = model?.periodicEndpoint(for: service), let route = routes[service] else { return }
                model?.coldConnectResults[service] = demoResult(for: endpoint, route: route)
            },
            onAuxiliaryProbe: { [weak model] service in
                guard let endpoint = catalog.first(where: { $0.serviceID == service && $0.isAuxiliary }),
                      let route = routes[service] else { return }
                model?.auxiliaryResults[service] = demoResult(for: endpoint, route: route)
            },
            onClearHistory: { [weak model] in
                model?.recentSamples.removeAll()
                model?.serviceWindows.removeAll()
                model?.diagnostics.removeAll()
                model?.coldConnectResults.removeAll()
                model?.auxiliaryResults.removeAll()
            },
            onResetSettings: { [weak model] in
                model?.settings = AppSettings()
                model?.notificationOptions = PrismNotificationOptions()
            },
            onRefreshOfficialStatus: { [weak model] in
                model?.officialStatusLastUpdatedAt = .now
            }
        )
        return model
    }

    private static func populateOfficialStatus(_ model: PrismUIModel, scenario: Scenario, now: Date) {
        let affected = scenario == .serviceStatusDegraded || scenario == .serviceStatusIncident
        let health: OfficialHealthState = scenario == .serviceStatusIncident ? .partialOutage : .degradedPerformance
        let workID = "01KX45G1SH21AX5DT93D4HMF0P"
        let incident = ServiceIncident(
            id: "demo-work", providerID: .openai, title: "Elevated errors for ChatGPT Work (demo)",
            severity: .major, lifecycleStage: .monitoring, healthImpact: health,
            affectedComponentIDs: [workID], affectedComponentNames: ["ChatGPT Work"],
            startedAt: now.addingTimeInterval(-4_200), updatedAt: now.addingTimeInterval(-600),
            updates: [
                IncidentUpdateEntry(id: "demo-monitoring", stage: .monitoring,
                                    body: "Demo update: We are monitoring for recovery.", createdAt: now.addingTimeInterval(-600)),
                IncidentUpdateEntry(id: "demo-start", stage: .investigating,
                                    body: "Demo update: We are investigating reports of elevated errors.",
                                    createdAt: now.addingTimeInterval(-4_200)),
            ], sourceKind: .officialStatuspageJSON
        )
        let calendar = Calendar.current
        let history: [ServiceHistoryBucket] = (0..<90).reversed().compactMap { age in
            guard let day = calendar.date(byAdding: .day, value: -age, to: calendar.startOfDay(for: now)),
                  let end = calendar.date(byAdding: .day, value: 1, to: day) else { return nil }
            let uncovered = age > 24 || age == 4
            let hasIncident = affected && age == 0
            return ServiceHistoryBucket(
                id: "demo-\(age)", dayStart: day, dayEnd: end, effectiveEnd: age == 0 ? now : end,
                coverageState: uncovered ? .uncovered : .covered,
                observedHealth: uncovered ? .unknown : (hasIncident ? health : .operational),
                sourceMethod: uncovered ? nil : .incidentEstimated,
                incidentIDs: hasIncident ? [incident.id] : [], incidentTitles: hasIncident ? [incident.title] : [],
                degradedDurationSeconds: hasIncident && health == .degradedPerformance ? 4_200 : 0,
                isToday: age == 0,
                partialOutageDurationSeconds: hasIncident && health == .partialOutage ? 4_200 : 0
            )
        }
        let work = ServiceComponent(
            id: workID, providerID: .openai, groupID: "openai.chatgpt", displayName: "ChatGPT Work",
            officialName: "ChatGPT Work", position: 0, currentStatus: affected ? health : .operational,
            lastUpdated: now, relatedIncidentIDs: affected ? [incident.id] : [],
            history30d: Array(history.suffix(30)), history90d: history, dataSource: .officialStatuspageJSON
        )
        let dots = ServiceComponent(
            id: "01M3Q6NERHVE2WPPAQRHBAC6XB", providerID: .openai, groupID: "openai.chatgpt",
            displayName: "Dots", officialName: "Dots", position: 1, currentStatus: .operational,
            dataSource: .officialStatuspageJSON
        )
        let chatGPT = ServiceProductGroup(id: "openai.chatgpt", providerID: .openai, displayName: "ChatGPT",
                                         components: [work, dots], aggregateStatus: work.currentStatus,
                                         operationalCount: affected ? 1 : 2, affectedCount: affected ? 1 : 0)
        model.providerSnapshots = Dictionary(uniqueKeysWithValues: StatusProviderID.allCases.map { id in
            let state: OfficialHealthState = switch id {
            case .openai: work.currentStatus
            case .anthropic: .operational
            case .googleGemini: .noActiveIncident
            case .googleAntigravity: .unsupportedSource
            }
            let source: StatusSourceKind = switch id {
            case .openai, .anthropic: .officialStatuspageJSON
            case .googleGemini: .officialGoogleDashboardJSON
            case .googleAntigravity: .unsupported
            }
            let confidence: StatusSourceConfidence = switch id {
            case .openai, .anthropic: .componentLevelVerified
            case .googleGemini: .incidentFeedOnly
            case .googleAntigravity: .unsupported
            }
            return (id, StatusProviderSnapshot(
                id: id, displayName: id.displayName, officialURL: id.officialURL,
                statusSource: source, sourceConfidence: confidence, overallStatus: state,
                productGroups: id == .openai ? [chatGPT] : [],
                activeIncidents: id == .openai && affected ? [incident] : [],
                lastValidatedAt: now, freshness: .fresh
            ))
        })
        model.menuBarOfficialStatus = AggregatedOfficialStatus(
            health: affected ? health : .noActiveIncident, freshness: .fresh, hasPartialCoverage: true,
            affectedCount: affected ? 1 : 0, unsupportedCount: 1, activeIncidentCount: affected ? 1 : 0
        )
        model.menuBarDotStatuses = StatusProviderID.independentlyReported.compactMap { id in
            model.providerSnapshots[id].map { MenuBarIndicatorDotModel(target: .provider(id), label: id.displayName,
                                                                        health: $0.overallStatus) }
        }
        model.crossDiagnoses = [.chatgpt: affected ? .officialIssueLocallyReachable : .healthy]
        model.officialStatusLastUpdatedAt = now
        if scenario == .menuBarPreview {
            model.demoOpensMenuBarSettings = true
        } else {
            model.selectedMainTab = .serviceStatus
            if scenario == .serviceStatusIncident { model.selectedIncident = incident }
        }
    }

    private static func demoResult(for endpoint: ProbeEndpoint, route: ResolvedRoute) -> ProbeSample {
        ProbeSample(
            timestamp: .now, serviceID: endpoint.serviceID, endpointID: endpoint.id, endpointRole: endpoint.role,
            routeEpochID: route.routeEpochID, pathID: route.pathID, displayNodeName: route.displayNodeName,
            evidenceLevel: route.evidenceLevel, category: .nonStandardReachable,
            timing: demoTiming(486.271), connectionMode: .freshConnection
        )
    }

    private static func demoTiming(_ latency: Double) -> ProbeTimingBreakdown {
        ProbeTimingBreakdown(
            totalDurationMs: latency, dnsOrigin: .handledByProxy, tcpMs: 1.2, tcpOrigin: .localProxyHopOnly,
            tlsMs: latency * 0.45, tlsOrigin: .directMeasured, ttfbMs: latency * 0.35
        )
    }
}

private struct PrismDemoPreview: View {
    enum Panel { case overview, detail, settings, serviceStatus, incident, menuBar }

    let panel: Panel
    @PrismViewState private var model: PrismUIModel?

    var body: some View {
        Group {
            if let model {
                if panel == .settings || panel == .menuBar {
                    PrismSettingsView(model: model, isVisualDemo: true)
                } else {
                    PrismPopoverView(model: model, isVisualDemo: true)
                }
            } else {
                ProgressView()
            }
        }
        .task {
            guard model == nil else { return }
            let scenario: PrismVisualDemoFactory.Scenario = switch panel {
            case .serviceStatus: .serviceStatusDegraded
            case .incident: .serviceStatusIncident
            case .menuBar: .menuBarPreview
            default: .anomaly
            }
            let demo = await PrismVisualDemoFactory.makeModel(scenario: scenario)
            if panel == .detail { demo.selectedDetailService = .chatgpt }
            model = demo
        }
    }
}

struct PrismUI_Previews: PreviewProvider {
    static var previews: some View {
        Group {
            PrismDemoPreview(panel: .overview).previewDisplayName("Prism · 演示概览")
            PrismDemoPreview(panel: .detail).previewDisplayName("Prism · 演示详情")
            PrismDemoPreview(panel: .settings).previewDisplayName("Prism · 演示设置")
            PrismDemoPreview(panel: .serviceStatus).previewDisplayName("Prism · 演示服务状态")
            PrismDemoPreview(panel: .incident).previewDisplayName("Prism · 演示事故详情")
            PrismDemoPreview(panel: .menuBar).previewDisplayName("Prism · 演示菜单栏预览")
        }
    }
}
