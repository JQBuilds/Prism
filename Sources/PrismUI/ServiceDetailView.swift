import SwiftUI
import PrismCore
import PrismMetrics

public struct ServiceDetailView: View {
    private let model: PrismUIModel
    private let serviceID: ServiceID
    @Environment(\.prismStrings) private var strings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AccessibilityFocusState private var titleFocused: Bool

    public init(model: PrismUIModel, serviceID: ServiceID) {
        self.model = model
        self.serviceID = serviceID
    }

    public var body: some View {
        let window = model.serviceWindows[serviceID]
        let route = model.proxySnapshot?.serviceRoutes[serviceID]
        let endpoint = model.periodicEndpoint(for: serviceID)
        let samples = currentSamples(window: window, route: route, endpoint: endpoint)
        let latest = samples.max { $0.timestamp < $1.timestamp }
        let failure = samples.filter { $0.category.isMenuBarAbnormal }.max { $0.timestamp < $1.timestamp }
        VStack(alignment: .leading, spacing: 0) {
            header(window: window)
            PrismSectionDivider()
            probeActions
            if let result = model.coldConnectResults[serviceID] {
                PrismSectionDivider()
                probeResult(result, title: .freshProbe)
            }
            if let result = model.auxiliaryResults[serviceID] {
                PrismSectionDivider()
                probeResult(result, title: .auxProbe)
            }
            PrismSectionDivider()
            scoring(window)
            PrismSectionDivider()
            timing(latest)
            PrismSectionDivider()
            statistics(window, failure: failure)
            PrismSectionDivider()
            path(route: route, sample: latest, endpoint: endpoint, window: window)
        }
        .onAppear { titleFocused = true }
    }

    private func currentSamples(
        window: ServiceWindowStats?, route: ResolvedRoute?, endpoint: ProbeEndpoint?
    ) -> [ProbeSample] {
        let endpointID = window?.endpointID ?? endpoint?.id
        let epoch = window?.routeEpochID ?? route?.routeEpochID
        return (model.recentSamples[serviceID] ?? []).filter {
            $0.endpointID == endpointID && (epoch == nil || $0.routeEpochID == epoch)
        }
    }

    private func header(window: ServiceWindowStats?) -> some View {
        HStack(spacing: 8) {
            GlassEffectContainer {
                PrismIconButton(title: strings(.back), symbol: "chevron.left") {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                        model.selectedDetailService = nil
                    }
                }
                .keyboardShortcut(.cancelAction)
            }
            ZStack {
                Circle()
                    .fill(serviceID.prismColor.opacity(0.14))
                Image(systemName: serviceID.symbolName)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(serviceID.prismColor)
            }
            .frame(width: 24, height: 24)
            .accessibilityHidden(true)
            Text(strings.service(serviceID))
                .font(.system(size: 15, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
                .accessibilityFocused($titleFocused)
            Spacer(minLength: 3)
            let quality = if !model.settings.enabledServices.contains(serviceID) {
                strings(.disabled)
            } else if let category = window?.latestCategory, category.isMenuBarAbnormal {
                strings.category(category)
            } else if window?.isStale == true, window?.latestCategory != nil {
                strings(.stale)
            } else if let window {
                strings.scoreState(window.scoreState)
            } else {
                strings(.sampling)
            }
            Text(quality)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .help(quality)
        }
    }

    private var probeActions: some View {
        let coldBusy = model.coldConnectInProgress.contains(serviceID)
        let auxiliaryBusy = model.auxiliaryInProgress.contains(serviceID)
        return GlassEffectContainer(spacing: 7) {
            HStack(spacing: 8) {
                Button(
                    strings(coldBusy ? .actionInProgress : .freshProbe),
                    systemImage: coldBusy ? "waveform" : "bolt"
                ) { model.actions.onColdConnectProbe(serviceID) }
                    .modifier(PrismGlassButtonStyle(prominent: true))
                    .disabled(coldBusy)
                    .help(strings(.freshProbe))
                Button(
                    strings(auxiliaryBusy ? .actionInProgress : .auxProbe),
                    systemImage: auxiliaryBusy ? "waveform" : "stethoscope"
                ) { model.actions.onAuxiliaryProbe(serviceID) }
                    .modifier(PrismGlassButtonStyle())
                    .disabled(auxiliaryBusy)
                    .help(strings(.auxProbe))
            }
            .controlSize(.small)
        }
    }

    private func probeResult(_ sample: ProbeSample, title: PrismStrings.Entry) -> some View {
        section(title) {
            PrismKeyValueRow(label: strings(.onDemandResult), value: strings.category(sample.category))
            PrismKeyValueRow(label: strings(.timedAt), value: strings.date(sample.timestamp))
            let catalog = DefaultProbeCatalog.endpoints(antigravityChannel: model.settings.antigravityChannel)
            let endpoint = catalog.first { $0.id == sample.endpointID && $0.serviceID == serviceID }
            PrismKeyValueRow(label: strings(.endpoint), value: endpoint?.url.absoluteString ?? strings(.unknown))
            PrismKeyValueRow(label: strings(.endpointRole), value: strings.role(sample.endpointRole))
            timingRows(sample)
        }
    }

    private func scoring(_ window: ServiceWindowStats?) -> some View {
        section(.score) {
            let state = window?.scoreState ?? .sampling(
                collected: 0, required: StabilityScoringPolicy.minimumCompletedSamples
            )
            Text(strings.scoreState(state))
                .font(.system(size: 13, weight: .medium))
                .monospacedDigit()
            if case let .scored(_, _, breakdown, lowConfidence) = state {
                PrismKeyValueRow(label: strings(.scoreC1), value: points(breakdown.c1NonTimeoutSuccess))
                PrismKeyValueRow(label: strings(.scoreC2), value: points(breakdown.c2P95Latency))
                PrismKeyValueRow(label: strings(.scoreC3), value: points(breakdown.c3Jitter))
                PrismKeyValueRow(label: strings(.scoreC4), value: points(breakdown.c4BurstStreak))
                PrismKeyValueRow(label: strings(.scoreC5), value: points(breakdown.c5Timeout))
                PrismHairline()
                PrismKeyValueRow(label: strings(.scoreRaw), value: points(breakdown.rawWeightedScore))
                Text(strings(lowConfidence ? .scoreLowP95 : .scoreEnoughP95))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                if breakdown.reliabilityCapApplied {
                    Label(strings(.scoreCapped), systemImage: "info.circle")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            PrismKeyValueRow(label: strings(.sampleCount), value: String(window?.validSampleCount ?? 0))
        }
    }

    private func timing(_ sample: ProbeSample?) -> some View {
        section(.timings) {
            if let sample {
                PrismKeyValueRow(label: strings(.timedAt), value: strings.date(sample.timestamp))
            }
            timingRows(sample)
        }
    }

    @ViewBuilder
    private func timingRows(_ sample: ProbeSample?) -> some View {
        let timing = sample?.timing
        PrismKeyValueRow(label: strings(.totalHeader), value: measured(timing?.totalDurationMs))
        PrismKeyValueRow(label: strings(.ttfb), value: measured(timing?.ttfbMs))
        PrismKeyValueRow(label: strings(.dns), value: phase(timing?.dnsMs, origin: timing?.dnsOrigin))
        PrismKeyValueRow(label: strings(.tcp), value: phase(timing?.tcpMs, origin: timing?.tcpOrigin))
        PrismKeyValueRow(label: strings(.tls), value: phase(timing?.tlsMs, origin: timing?.tlsOrigin))
        PrismKeyValueRow(label: strings(.connectionReuse), value: reuse(timing))
    }

    private func statistics(_ window: ServiceWindowStats?, failure: ProbeSample?) -> some View {
        section(.statistics) {
            PrismKeyValueRow(label: "P50", value: PrismFormat.milliseconds(window?.p50LatencyMs))
            PrismKeyValueRow(
                label: "P95",
                value: window?.p95LatencyMs.map { PrismFormat.milliseconds($0) } ?? strings(.insufficient)
            )
            PrismKeyValueRow(label: strings(.min), value: PrismFormat.milliseconds(window?.minLatencyMs))
            PrismKeyValueRow(label: strings(.max), value: PrismFormat.milliseconds(window?.maxLatencyMs))
            PrismKeyValueRow(label: strings(.jitter), value: PrismFormat.milliseconds(window?.jitterMs))
            PrismKeyValueRow(label: strings(.sampleCount), value: window.map { String($0.validSampleCount) } ?? strings(.noData))
            PrismHairline()
            PrismKeyValueRow(label: strings(.requestFailure), value: PrismFormat.percent(window?.requestFailureRate))
            PrismKeyValueRow(label: strings(.nonTimeoutError), value: PrismFormat.percent(window?.nonTimeoutErrorRate))
            PrismKeyValueRow(label: strings(.timeoutRate), value: PrismFormat.percent(window?.timeoutRate))
            PrismKeyValueRow(label: strings(.failureStreak), value: window.map { String($0.consecutiveFailureCount) } ?? strings(.noData))
            PrismKeyValueRow(label: strings(.lastSuccess), value: window?.lastSuccessAt.map(strings.date) ?? strings(.noData))
            let latestFailure = failureReason(window: window, sample: failure)
            PrismKeyValueRow(
                label: strings(.lastFailure), value: latestFailure,
                valueColor: latestFailure == strings(.noData) ? nil : Color(nsColor: .systemOrange)
            )
            PrismHairline()
            PrismICMPReading(status: model.icmpStatus, scope: model.icmpScope)
        }
    }

    private func path(
        route: ResolvedRoute?, sample: ProbeSample?, endpoint: ProbeEndpoint?, window: ServiceWindowStats?
    ) -> some View {
        section(.path) {
            let matchingSample = sample.flatMap { sample in
                route == nil || route?.pathID == sample.pathID ? sample : nil
            }
            let evidence = matchingSample?.evidenceLevel == .verifiedConnection
                ? .verifiedConnection : route?.evidenceLevel ?? matchingSample?.evidenceLevel ?? .unknown
            PrismKeyValueRow(
                label: strings(.node), value: route?.displayNodeName ?? matchingSample?.displayNodeName ?? strings(.unknownNode)
            )
            let chain = route?.displayGroupChain ?? []
            PrismKeyValueRow(label: strings(.groupChain), value: chain.isEmpty ? strings(.noData) : chain.joined(separator: " → "))
            PrismKeyValueRow(label: strings(.evidence), value: strings.evidence(evidence))
            let catalogEndpoint = endpoint.flatMap { endpoint in
                window == nil || window?.endpointID == endpoint.id ? endpoint : nil
            }
            PrismKeyValueRow(label: strings(.endpoint), value: catalogEndpoint?.url.absoluteString ?? strings(.unknown))
            PrismKeyValueRow(label: strings(.endpointRole), value: (sample?.endpointRole ?? catalogEndpoint?.role).map(strings.role) ?? strings(.unknown))
            Text(strings(.pathNote))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func section<Content: View>(
        _ title: PrismStrings.Entry, @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            PrismSectionTitle(title: strings(title))
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func phase(_ value: Double?, origin: TimingOriginNote?) -> String {
        switch origin {
        case .directMeasured: measured(value)
        case .localProxyHopOnly: measured(value) + " · " + strings(.localProxyHop)
        case .handledByProxy: strings(.proxyHandled)
        case .connectionReused: strings(.reused)
        case .unavailable, nil: strings(.notAvailable)
        }
    }

    private func reuse(_ timing: ProbeTimingBreakdown?) -> String {
        guard let timing else { return strings(.notAvailable) }
        if timing.isConnectionReused || timing.tcpOrigin == .connectionReused
            || timing.tlsOrigin == .connectionReused || timing.dnsOrigin == .connectionReused {
            return strings(.reused)
        }
        if timing.totalDurationMs != nil || timing.tcpMs != nil || timing.tlsMs != nil {
            return strings(.fresh)
        }
        return strings(.notAvailable)
    }

    private func measured(_ value: Double?) -> String {
        guard let value, value.isFinite, value >= 0 else { return strings(.notAvailable) }
        return PrismFormat.milliseconds(value)
    }

    private func points(_ value: Double) -> String {
        value.formatted(.number.locale(strings.locale).precision(.fractionLength(0...1))) + "/100"
    }

    private func failureReason(window: ServiceWindowStats?, sample: ProbeSample?) -> String {
        if let sample {
            return sample.failureReasonSummary ?? strings.category(sample.category)
        }
        if let reason = window?.latestFailureReason { return reason }
        if let category = window?.latestCategory, category.isMenuBarAbnormal {
            return strings.category(category)
        }
        return strings(.noData)
    }
}
