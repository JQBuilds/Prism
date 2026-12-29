import Charts
import SwiftUI
import PrismCore
import PrismMetrics

struct PrismPlotSeriesCacheKey: Hashable {
    let service: ServiceID
    let range: ChartTimeRange
    let sampleCount: Int
    let lastSampleID: UUID?
    let endpointID: String?
    let cadence: TimeInterval
}

struct PrismPlotSeries: Identifiable, Equatable {
    let id: ServiceID
    let trend: TrendChartSeries
    let strokes: [[TrendChartPoint]]
    let readings: [Reading]
    let nodeSwitches: [TrendChartEvent]
    let issues: [TrendChartEvent]
    let issueCategories: [Date: ProbeOutcomeCategory]

    struct Reading {
        let timestamp: Date
        let latency: Double?
        let event: TrendChartEvent?
    }

    init(service: ServiceID, trend: TrendChartSeries) {
        id = service
        self.trend = trend
        var strokes: [[TrendChartPoint]] = []
        var readings: [Reading] = []
        var categories: [Date: ProbeOutcomeCategory] = [:]
        var switches = trend.nodeSwitchEvents
        var markedSwitchEpochs = Set(switches.compactMap(\.routeEpochID))
        var previousEpoch: RouteEpochID?
        for segment in trend.segments {
            // An epoch can change at the end of an interruption, where the builder
            // emits the gap before considering any separate route marker.
            if let previousEpoch, previousEpoch != segment.routeEpochID,
               let first = segment.points.first,
               markedSwitchEpochs.insert(segment.routeEpochID).inserted {
                switches.append(.init(
                    timestamp: first.timestamp, kind: .nodeSwitch,
                    routeEpochID: segment.routeEpochID, label: ""
                ))
            }
            previousEpoch = segment.routeEpochID
            var stroke: [TrendChartPoint] = []
            for point in segment.points {
                if let latency = point.latencyMs {
                    stroke.append(point)
                    readings.append(Reading(timestamp: point.timestamp, latency: latency, event: nil))
                } else {
                    categories[point.timestamp] = point.category
                    if !stroke.isEmpty {
                        strokes.append(stroke)
                        stroke = []
                    }
                }
            }
            if !stroke.isEmpty { strokes.append(stroke) }
        }
        self.strokes = strokes
        nodeSwitches = switches
        issues = trend.timeoutAndFailureEvents
        issueCategories = categories
        let events = trend.events.filter { $0.kind != .nodeSwitch } + switches
        let eventsAtTime = Dictionary(grouping: events, by: \.timestamp)
        let latencyTimes = Set(readings.map(\.timestamp))
        readings = readings.map { reading in
            Reading(timestamp: reading.timestamp, latency: reading.latency, event: eventsAtTime[reading.timestamp]?.first)
        }
        for (time, events) in eventsAtTime where !latencyTimes.contains(time) {
            readings.append(Reading(timestamp: time, latency: nil, event: events.first))
        }
        self.readings = readings.sorted { $0.timestamp < $1.timestamp }
    }

    func nearest(to time: Date) -> Reading? {
        guard !readings.isEmpty else { return nil }
        var lower = 0
        var upper = readings.endIndex
        while lower < upper {
            let mid = (lower + upper) / 2
            if readings[mid].timestamp < time { lower = mid + 1 } else { upper = mid }
        }
        guard lower < readings.endIndex else { return readings.last }
        guard lower > 0 else { return readings[lower] }
        let earlier = readings[lower - 1]
        let later = readings[lower]
        return time.timeIntervalSince(earlier.timestamp) <= later.timestamp.timeIntervalSince(time) ? earlier : later
    }

    func label(for event: TrendChartEvent, strings: PrismStrings) -> String {
        switch event.kind {
        case .nodeSwitch: strings(.chartNodeSwitch)
        case .timeout: strings(.chartTimeOut)
        case .failure: issueCategories[event.timestamp].map(strings.category) ?? strings(.chartFailure)
        case .gap: strings(.chartGap)
        }
    }

    /// The derived arrays are deterministic functions of `trend`; comparing the
    /// source trend keeps sparkline equality cheap.
    static func == (lhs: PrismPlotSeries, rhs: PrismPlotSeries) -> Bool {
        lhs.id == rhs.id && lhs.trend == rhs.trend
    }
}

extension PrismUIModel {
    func plotSeries(for service: ServiceID, range: ChartTimeRange, now: Date) -> PrismPlotSeries {
        let samples = recentSamples[service] ?? []
        let endpoint = serviceWindows[service]?.endpointID ?? periodicEndpoint(for: service)?.id
        let cadence = [
            settings.expandedProbeIntervalSeconds,
            settings.collapsedProbeIntervalSeconds,
            settings.isEnergySavingEnabled ? settings.energySavingProbeIntervalSeconds : 0,
        ].filter { $0.isFinite && $0 > 0 }.max() ?? 60
        let key = PrismPlotSeriesCacheKey(
            service: service,
            range: range,
            sampleCount: samples.count,
            lastSampleID: samples.last?.id,
            endpointID: endpoint,
            cadence: cadence
        )
        if let cached = plotSeriesCache[key] {
            plotSeriesCacheHits += 1
            return cached
        }
        // Samples are appended chronologically, so the newest sample is the
        // canonical clock for the series. With no samples, floor to a 15 s
        // bucket so repeated empty renders stay identical.
        let canonicalNow: Date
        if let lastTimestamp = samples.last?.timestamp {
            canonicalNow = lastTimestamp
        } else {
            canonicalNow = Date(timeIntervalSince1970: (now.timeIntervalSince1970 / 15).rounded(.down) * 15)
        }
        plotSeriesBuilds += 1
        let trend = TrendChartSeriesBuilder().build(
            serviceID: service, endpointID: endpoint, samples: samples, range: range,
            now: canonicalNow, probeInterval: .seconds(cadence)
        )
        let series = PrismPlotSeries(service: service, trend: trend)
        plotSeriesCache = plotSeriesCache.filter { !($0.key.service == service && $0.key.range == range) }
        plotSeriesCache[key] = series
        return series
    }
}

public struct LatencyTrendChartView: View {
    @Bindable private var model: PrismUIModel
    private let now: Date
    private let cardTint: Color?
    @Environment(\.prismStrings) private var strings
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @PrismViewState private var openFilter: FilterKind?
    @PrismViewState private var headerHeight: CGFloat = 24
    @PrismViewState private var serviceButtonWidth: CGFloat = 0

    public init(model: PrismUIModel, now: Date = .now, cardTint: Color? = nil) {
        self.model = model
        self.now = now
        self.cardTint = cardTint
    }

    private enum FilterKind: Hashable {
        case range
        case service
    }

    private struct FilterOption: Identifiable {
        let id: String
        let title: String
        let isSelected: Bool
    }

    public var body: some View {
        let enabled = StatusProviderID.independentlyReported.map(\.relatedServiceID)
            .filter(model.settings.enabledServices.contains)
        let selection = model.selectedChartService.flatMap { enabled.contains($0) ? $0 : nil }
        let visible = selection.map { [$0] } ?? enabled
        let range = model.selectedTimeRange
        let series = visible.map { model.plotSeries(for: $0, range: range, now: now) }
        let domain = now - Double(range.duration.components.seconds)...now
        let hasFailures = series.contains { !$0.issues.isEmpty }
        let hasSwitches = series.contains { !$0.nodeSwitches.isEmpty }

        ZStack(alignment: .topTrailing) {
            VStack(alignment: .leading, spacing: 6) {
                // The event key sits right after the section title, out of the
                // plot so it never covers the latency lines. Chinese labels are
                // short enough to fit beside the title and filters; English falls
                // back to the icon-only form with the same tooltip.
                headerRow(range: range, selection: selection, enabled: enabled,
                          hasFailures: hasFailures, hasSwitches: hasSwitches,
                          labeledKey: !strings.isEnglish)
                    .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { height in
                        MainActor.assumeIsolated { headerHeight = height }
                    }

                if series.allSatisfy({ $0.readings.isEmpty }) {
                    Text(strings(.chartEmpty))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 118)
                        .modifier(PrismChartBackdrop(tint: cardTint))
                } else {
                    PrismChartPlot(series: series, domain: domain, range: range, cardTint: cardTint)
                        .id(ChartSelection(range: range, service: selection))
                }
            }

            // Filter dropdowns render inside the panel instead of NSMenu: the
            // native menu's NSPopUpButton changes its title width on selection,
            // which during NSMenu tracking made AppKit abort with an update-
            // constraints pass overflow.
            if let openFilter {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { self.openFilter = nil }
                    .accessibilityHidden(true)
                filterDropdown(openFilter, range: range, selection: selection, enabled: enabled)
                    .padding(.top, headerHeight + 4)
                    .padding(.trailing, openFilter == .range ? serviceButtonWidth + 6 : 0)
            }
        }
        .zIndex(2)
        .onChange(of: range) { _, _ in openFilter = nil }
        .onChange(of: selection) { _, _ in openFilter = nil }
    }

    private struct ChartSelection: Hashable {
        let range: ChartTimeRange
        let service: ServiceID?
    }

    /// Section header: title, optional event key right after it, then the
    /// range/service filter capsules pinned to the trailing edge.
    @ViewBuilder
    private func headerRow(
        range: ChartTimeRange, selection: ServiceID?, enabled: [ServiceID],
        hasFailures: Bool, hasSwitches: Bool, labeledKey: Bool
    ) -> some View {
        HStack(spacing: 6) {
            PrismSectionTitle(title: strings(.sectionTrend), expands: false)
            if hasFailures || hasSwitches {
                eventKey(hasFailures: hasFailures, hasSwitches: hasSwitches, labeled: labeledKey)
            }
            Spacer(minLength: 4)
            GlassEffectContainer(spacing: 5) {
                HStack(spacing: 6) {
                    filterButton(
                        kind: .range,
                        value: strings.range(range),
                        label: strings(.range),
                        reserves: ChartTimeRange.allCases.map { strings.range($0) }
                    )
                    filterButton(
                        kind: .service,
                        value: selection.map(strings.service) ?? strings(.allServices),
                        label: strings(.filter),
                        maxLabelWidth: 49
                    )
                    .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width in
                        MainActor.assumeIsolated { serviceButtonWidth = width }
                    }
                }
            }
        }
    }

    /// Compact event-marker key shown beside the section title. `labeled`
    /// renders the full words; the icon-only fallback keeps the same meaning
    /// via tooltip and accessibility label when the localized words do not fit.
    private func eventKey(hasFailures: Bool, hasSwitches: Bool, labeled: Bool) -> some View {
        HStack(spacing: labeled ? 7 : 6) {
            if hasFailures {
                if labeled {
                    Label(strings(.chartTimeOut), systemImage: "clock")
                    Label(strings(.chartFailure), systemImage: "multiply")
                } else {
                    Image(systemName: "clock")
                    Image(systemName: "multiply")
                }
            }
            if hasSwitches {
                HStack(spacing: 4) {
                    PrismRouteSwitchGlyph(height: 9)
                    if labeled { Text(strings(.chartNodeSwitch)) }
                }
            }
        }
        .font(.system(size: 9.5, weight: .medium))
        .foregroundStyle(.secondary)
        .labelStyle(.titleAndIcon)
        .imageScale(.small)
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, labeled ? 5 : 5)
        .padding(.vertical, 2.5)
        .background(Color.primary.opacity(0.05), in: Capsule())
        .overlay { Capsule().strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5) }
        .help(strings(.chartMarkers))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(strings(.chartMarkers))
    }

    /// Glass capsule that toggles the in-panel filter dropdown. `reserves`
    /// lists every label of the menu so the capsule keeps a constant width
    /// while the selected value changes.
    private func filterButton(
        kind: FilterKind, value: String, label: String,
        reserves: [String] = [], maxLabelWidth: CGFloat? = nil
    ) -> some View {
        let isOpen = openFilter == kind
        return Button {
            openFilter = isOpen ? nil : kind
        } label: {
            HStack(spacing: 2) {
                ZStack(alignment: .leading) {
                    ForEach(reserves, id: \.self) { text in
                        Text(text)
                            .font(.system(size: 11, weight: .medium))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .hidden()
                            .accessibilityHidden(true)
                    }
                    Text(value)
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .fixedSize(horizontal: maxLabelWidth == nil, vertical: false)
                        .frame(width: maxLabelWidth, alignment: .leading)
                }
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(isOpen ? 180 : 0))
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .background {
            if reduceTransparency {
                Capsule().fill(Color(nsColor: .controlBackgroundColor))
            } else {
                Capsule().fill(Color.primary.opacity(isOpen ? 0.09 : 0.055))
            }
        }
        .overlay {
            Capsule().strokeBorder(
                Color.primary.opacity(reduceTransparency ? 0.25 : (isOpen ? 0.16 : 0.07)),
                lineWidth: reduceTransparency ? 1 : 0.5
            )
        }
        .glassEffect(reduceTransparency ? .identity : .regular.interactive(!reduceMotion), in: Capsule())
        .accessibilityLabel(label)
        .accessibilityValue(value)
    }

    /// In-panel option list anchored under the active filter capsule.
    private func filterDropdown(
        _ kind: FilterKind, range: ChartTimeRange, selection: ServiceID?, enabled: [ServiceID]
    ) -> some View {
        let options: [FilterOption]
        let width: CGFloat
        switch kind {
        case .range:
            options = ChartTimeRange.allCases.map {
                FilterOption(id: $0.rawValue, title: strings.range($0), isSelected: $0 == range)
            }
            width = 126
        case .service:
            options = [FilterOption(id: "all", title: strings(.allServices), isSelected: selection == nil)]
                + enabled.map {
                    FilterOption(id: $0.rawValue, title: strings.service($0), isSelected: selection == $0)
                }
            width = 152
        }
        return VStack(alignment: .leading, spacing: 1) {
            ForEach(options) { option in
                Button {
                    select(kind, optionID: option.id)
                } label: {
                    HStack(spacing: 6) {
                        Text(option.title)
                            .font(.system(size: 11.5, weight: option.isSelected ? .semibold : .regular))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        if option.isSelected {
                            Image(systemName: "checkmark")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .background {
                        if option.isSelected {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color.primary.opacity(0.07))
                        }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(option.title)
                .accessibilityAddTraits(option.isSelected ? [.isButton, .isSelected] : .isButton)
            }
        }
        .padding(4)
        .frame(width: width)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.75)
        }
        .shadow(color: Color.black.opacity(0.20), radius: 10, x: 0, y: 4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(kind == .range ? strings(.range) : strings(.filter))
    }

    private func select(_ kind: FilterKind, optionID: String) {
        switch kind {
        case .range:
            if let newRange = ChartTimeRange(rawValue: optionID), model.selectedTimeRange != newRange {
                model.selectedTimeRange = newRange
            }
        case .service:
            let newService = optionID == "all" ? nil : ServiceID(rawValue: optionID)
            if model.selectedChartService != newService {
                model.selectedChartService = newService
            }
        }
        openFilter = nil
    }
}

private struct PrismChartPlot: View {
    let series: [PrismPlotSeries]
    let domain: ClosedRange<Date>
    let range: ChartTimeRange
    var cardTint: Color? = nil
    @Environment(\.prismStrings) private var strings
    @Environment(\.colorSchemeContrast) private var contrast

    private var yMaximum: Double {
        let maxLatency = series.compactMap(\.trend.peakLatencyMs).max() ?? 0
        return max(100, maxLatency * 1.12)
    }

    private var hasFailures: Bool { series.contains { !$0.issues.isEmpty } }
    private var yMinimum: Double { hasFailures ? -yMaximum * 0.20 : 0 }
    private var lineWidth: CGFloat { contrast == .increased ? 2.4 : 1.9 }
    private var chartHeight: CGFloat { 148 }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Chart {
                ForEach(series) { item in
                    ForEach(Array(item.strokes.enumerated()), id: \.offset) { index, stroke in
                        let points = stroke.compactMap { point -> (Date, Double)? in
                            guard let latency = point.latencyMs else { return nil }
                            return (point.timestamp, latency)
                        }
                        if points.count >= 2 {
                            ForEach(points.indices, id: \.self) { pointIndex in
                                AreaMark(
                                    x: timeValue(points[pointIndex].0),
                                    yStart: .value(strings(.chartLatency), 0),
                                    yEnd: latencyValue(points[pointIndex].1),
                                    series: .value(strings(.serviceList), "\(item.id.rawValue)-area-\(index)")
                                )
                                .interpolationMethod(.linear)
                                .foregroundStyle(
                                    LinearGradient(
                                        colors: [
                                            item.id.prismColor.opacity(contrast == .increased ? 0.20 : 0.13),
                                            item.id.prismColor.opacity(0.01),
                                        ],
                                        startPoint: .top, endPoint: .bottom
                                    )
                                )
                            }
                        }
                        if points.count == 1, let point = points.first {
                            PointMark(x: timeValue(point.0), y: latencyValue(point.1))
                                .foregroundStyle(item.id.prismColor)
                                .symbolSize(22)
                        } else {
                            ForEach(points.indices, id: \.self) { pointIndex in
                                LineMark(
                                    x: timeValue(points[pointIndex].0), y: latencyValue(points[pointIndex].1),
                                    series: .value(strings(.serviceList), "\(item.id.rawValue)-\(index)")
                                )
                                .interpolationMethod(.linear)
                                .foregroundStyle(item.id.prismColor)
                                .lineStyle(StrokeStyle(
                                    lineWidth: lineWidth, lineCap: .round, lineJoin: .round,
                                    dash: dash(for: item.id)
                                ))
                            }
                        }
                    }
                    if let latest = item.readings.last(where: { $0.latency != nil }),
                       let latency = latest.latency {
                        PointMark(x: timeValue(latest.timestamp), y: latencyValue(latency))
                            .symbol {
                                Circle()
                                    .fill(item.id.prismColor)
                                    .frame(width: 7, height: 7)
                                    .overlay {
                                        Circle().stroke(
                                            Color(nsColor: .windowBackgroundColor).opacity(0.95), lineWidth: 1.5
                                        )
                                    }
                            }
                            .accessibilityLabel(strings.service(item.id))
                            .accessibilityValue(PrismFormat.milliseconds(latency))
                    }
                    ForEach(item.nodeSwitches, id: \.timestamp) { event in
                        RuleMark(x: timeValue(event.timestamp))
                            .foregroundStyle(item.id.prismColor.opacity(contrast == .increased ? 0.85 : 0.42))
                            .lineStyle(StrokeStyle(lineWidth: 1, lineCap: .round, dash: [2.5, 3]))
                            .accessibilityLabel(strings(.chartNodeSwitch))
                            .accessibilityValue(strings.date(event.timestamp))
                    }
                    ForEach(item.issues, id: \.timestamp) { event in
                        PointMark(x: timeValue(event.timestamp), y: latencyValue(eventLane(item.id)))
                            .foregroundStyle(item.id.prismColor.opacity(0.85))
                            .symbol { eventImage(event.kind).font(.system(size: 6.5, weight: .bold)) }
                            .accessibilityLabel(item.label(for: event, strings: strings))
                            .accessibilityValue(strings.date(event.timestamp))
                    }
                }
            }
            .chartXScale(domain: domain)
            .chartYScale(domain: yMinimum...yMaximum)
            // Keep the newest timestamp label inside the plot: without trailing
            // plot padding the last label is clipped to "1…".
            .chartPlotStyle { $0.padding(.trailing, 12).padding(.top, 4) }
            .chartXAxis {
                AxisMarks(preset: .aligned, values: .automatic(desiredCount: 4)) { mark in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 1, dash: [2, 4]))
                        .foregroundStyle(Color.primary.opacity(0.07))
                    AxisTick(length: 3, stroke: StrokeStyle(lineWidth: 1))
                        .foregroundStyle(Color.primary.opacity(0.24))
                    AxisValueLabel {
                        if let date = mark.as(Date.self) {
                            Text(date.formatted(axisDateStyle))
                                .font(.system(size: 10, weight: .medium))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { mark in
                    if let value = mark.as(Double.self), value >= 0 {
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 1, dash: value == 0 ? [] : [2, 3]))
                            .foregroundStyle(Color.primary.opacity(value == 0 ? 0.16 : 0.08))
                        AxisValueLabel {
                            Text(PrismFormat.milliseconds(value))
                                .font(.system(size: 10, weight: .medium))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .chartOverlay { proxy in
                PrismChartHoverOverlay(proxy: proxy, series: series, domain: domain)
            }
            .frame(height: chartHeight)
            .accessibilityLabel(strings(.trend))

            legendGrid
        }
        .padding(10)
        .modifier(PrismChartBackdrop(tint: cardTint))
    }

    @ViewBuilder
    private var legendGrid: some View {
        if series.count == 3 {
            // Three equal compact two-line chips eliminate the orphan second row.
            HStack(spacing: 6) {
                ForEach(series) { item in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 5) {
                            legendSwatch(for: item.id, width: 16)
                            Text(strings.service(item.id))
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Text(item.trend.latestLatencyMs.map { PrismFormat.milliseconds($0) } ?? strings(.noData))
                            .font(.system(size: 11.5, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background { legendChipBackdrop }
                    .help(item.trend.peakLatencyMs.map { strings(.chartPeak, PrismFormat.milliseconds($0)) } ?? strings(.noSamples))
                    .accessibilityElement(children: .combine)
                }
            }
        } else {
            let columns = series.count == 1
                ? [GridItem(.flexible(), spacing: 7, alignment: .leading)]
                : [GridItem(.flexible(), spacing: 7, alignment: .leading),
                   GridItem(.flexible(), spacing: 7, alignment: .leading)]
            LazyVGrid(columns: columns, alignment: .leading, spacing: 7) {
                ForEach(series) { item in
                    HStack(spacing: 6) {
                        legendSwatch(for: item.id)
                        Text(strings.service(item.id))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer(minLength: 3)
                        Text(item.trend.latestLatencyMs.map { PrismFormat.milliseconds($0) } ?? strings(.noData))
                            .font(.system(size: 10.5, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4.5)
                    .background { legendChipBackdrop }
                    .help(item.trend.peakLatencyMs.map { strings(.chartPeak, PrismFormat.milliseconds($0)) } ?? strings(.noSamples))
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private var legendChipBackdrop: some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(Color.primary.opacity(contrast == .increased ? 0.08 : 0.045))
    }

    private func legendSwatch(for service: ServiceID, width: CGFloat = 20) -> some View {
        Canvas { context, size in
            var line = Path()
            line.move(to: CGPoint(x: 1, y: size.height / 2))
            line.addLine(to: CGPoint(x: size.width - 5, y: size.height / 2))
            context.stroke(
                line, with: .color(service.prismColor),
                style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, dash: dash(for: service))
            )
            let dot = Path(ellipseIn: CGRect(x: size.width - 6, y: size.height / 2 - 2.5, width: 5, height: 5))
            context.fill(dot, with: .color(service.prismColor))
        }
        .frame(width: width, height: 8)
        .accessibilityHidden(true)
    }

    private func timeValue(_ date: Date) -> PlottableValue<Date> { .value(strings(.chartTime), date) }
    private func latencyValue(_ latency: Double) -> PlottableValue<Double> { .value(strings(.chartLatency), latency) }

    private var axisDateStyle: Date.FormatStyle {
        let time = Date.FormatStyle(locale: strings.locale).hour().minute()
        return range == .twentyFourHours ? time.day() : time
    }

    private func eventLane(_ service: ServiceID) -> Double {
        let index = series.firstIndex { $0.id == service } ?? 0
        return -yMaximum * (0.048 + Double(index) * 0.052)
    }

    private func eventImage(_ kind: TrendChartEventKind) -> Image {
        Image(systemName: kind == .timeout ? "clock" : "multiply")
    }

    private func dash(for service: ServiceID) -> [CGFloat] {
        switch service {
        case .chatgpt: []
        case .claude: [6, 3]
        case .gemini: [2, 2.5]
        case .antigravity: [8, 2.5, 2, 2.5]
        }
    }
}

/// Miniature vertical dashed rule that mirrors the chart's `RuleMark` node-switch
/// marker, replacing the misleading `/` glyph in the legend.
struct PrismRouteSwitchGlyph: View {
    var height: CGFloat = 11

    var body: some View {
        Path { path in
            path.move(to: CGPoint(x: 0.75, y: 0))
            path.addLine(to: CGPoint(x: 0.75, y: height))
        }
        .stroke(Color.secondary, style: StrokeStyle(lineWidth: 1.5, dash: [2.5, 2]))
        .frame(width: 1.5, height: height)
        .accessibilityHidden(true)
    }
}

private struct PrismChartHoverOverlay: View {
    let proxy: ChartProxy
    let series: [PrismPlotSeries]
    let domain: ClosedRange<Date>
    @PrismViewState private var hoverTime: Date?
    @Environment(\.prismStrings) private var strings
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        GeometryReader { geometry in
            if let frame = proxy.plotFrame {
                let plot = geometry[frame]
                Rectangle()
                    .fill(.clear)
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case let .active(point) where plot.contains(point):
                            hoverTime = proxy.value(atX: point.x - plot.minX)
                        default:
                            hoverTime = nil
                        }
                    }
                if let hoverTime, let offset = proxy.position(forX: hoverTime) {
                    let x = plot.minX + offset
                    Rectangle()
                        .fill(.secondary)
                        .frame(width: 1 / max(displayScale, 1), height: plot.height)
                        .position(x: x, y: plot.midY)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    let tooltipWidth: CGFloat = 166
                    let targetX = x < geometry.size.width / 2 ? x + 91 : x - 91
                    readout(at: hoverTime, plotWidth: plot.width)
                        .frame(width: tooltipWidth)
                        .position(
                            x: min(max(targetX, tooltipWidth / 2), geometry.size.width - tooltipWidth / 2),
                            y: plot.midY
                        )
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
        }
    }

    private func readout(at time: Date, plotWidth: CGFloat) -> some View {
        let tolerance = domain.upperBound.timeIntervalSince(domain.lowerBound) * 12 / max(plotWidth, 1)
        let nearby = series.compactMap { item -> (PrismPlotSeries, PrismPlotSeries.Reading)? in
            guard let reading = item.nearest(to: time), abs(reading.timestamp.timeIntervalSince(time)) <= tolerance else { return nil }
            return (item, reading)
        }
        return VStack(alignment: .leading, spacing: 4) {
            Text(strings.date(time))
                .fontWeight(.semibold)
            ForEach(nearby, id: \.0.id) { item, reading in
                let precise = reading.latency.map {
                    "\($0.formatted(.number.locale(strings.locale).precision(.fractionLength(0...3)))) ms"
                }
                let event = reading.event.map { item.label(for: $0, strings: strings) }
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(strings.service(item.id)).fontWeight(.medium)
                    Spacer(minLength: 0)
                    Text([precise, event].compactMap { $0 }.joined(separator: " · "))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Text(reading.timestamp.formatted(Date.FormatStyle(locale: strings.locale).hour().minute().second()))
                    .foregroundStyle(.secondary)
            }
            if nearby.isEmpty {
                Text(strings(.noSamples)).foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 10))
        .monospacedDigit()
        .padding(7)
        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
        .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(.secondary.opacity(0.45), lineWidth: 1) }
    }
}

struct PrismSparkline: View, @MainActor Equatable {
    static let rowWidth: CGFloat = 82
    static let rowHeight: CGFloat = 18

    let series: PrismPlotSeries
    let domain: ClosedRange<Date>
    @Environment(\.colorSchemeContrast) private var contrast

    static func == (lhs: PrismSparkline, rhs: PrismSparkline) -> Bool {
        lhs.series == rhs.series && lhs.domain == rhs.domain
    }

    var body: some View {
        Canvas { context, size in
            let values = series.strokes.flatMap { $0.compactMap(\.latencyMs) }
            guard let minimum = values.min(), let maximum = values.max() else { return }
            let span = max(maximum - minimum, max(maximum * 0.18, 1))
            let lower = max(0, minimum - span * 0.16)
            let upper = maximum + span * 0.16
            let range = max(upper - lower, 1)
            let duration = max(domain.upperBound.timeIntervalSince(domain.lowerBound), 1)
            let insetX: CGFloat = 4
            let insetTop: CGFloat = 3.5
            let insetBottom: CGFloat = 4
            let color = series.id.prismColor
            let lineWidth: CGFloat = contrast == .increased ? 1.9 : 1.45

            func point(_ timestamp: Date, _ latency: Double) -> CGPoint {
                let fraction = min(max(timestamp.timeIntervalSince(domain.lowerBound) / duration, 0), 1)
                let normalized = (latency - lower) / range
                return CGPoint(
                    x: insetX + (size.width - insetX * 2) * fraction,
                    y: size.height - insetBottom - (size.height - insetTop - insetBottom) * normalized
                )
            }

            var latestPoint: CGPoint?
            for stroke in series.strokes {
                let points = stroke.compactMap { sample -> CGPoint? in
                    guard let latency = sample.latencyMs else { return nil }
                    return point(sample.timestamp, latency)
                }
                guard let first = points.first, let last = points.last else { continue }
                if points.count == 1 {
                    let halo = Path(ellipseIn: CGRect(x: first.x - 2.5, y: first.y - 2.5, width: 5, height: 5))
                    context.fill(halo, with: .color(color.opacity(0.22)))
                    let dot = Path(ellipseIn: CGRect(x: first.x - 1.25, y: first.y - 1.25, width: 2.5, height: 2.5))
                    context.fill(dot, with: .color(color))
                } else {
                    var area = Path()
                    area.move(to: CGPoint(x: first.x, y: size.height - 0.5))
                    for item in points { area.addLine(to: item) }
                    area.addLine(to: CGPoint(x: last.x, y: size.height - 0.5))
                    area.closeSubpath()
                    context.fill(area, with: .linearGradient(
                        Gradient(colors: [color.opacity(contrast == .increased ? 0.24 : 0.17), color.opacity(0.015)]),
                        startPoint: CGPoint(x: 0, y: 0), endPoint: CGPoint(x: 0, y: size.height)
                    ))
                    var line = Path()
                    line.addLines(points)
                    context.stroke(line, with: .color(color), style: StrokeStyle(
                        lineWidth: lineWidth, lineCap: .round, lineJoin: .round
                    ))
                }
                latestPoint = last
            }
            if let latestPoint {
                let halo = Path(ellipseIn: CGRect(
                    x: latestPoint.x - 3, y: latestPoint.y - 3, width: 6, height: 6
                ))
                context.fill(halo, with: .color(color.opacity(0.20)))
                let dot = Path(ellipseIn: CGRect(
                    x: latestPoint.x - 1.6, y: latestPoint.y - 1.6, width: 3.2, height: 3.2
                ))
                context.fill(dot, with: .color(color))
            }
        }
        .accessibilityHidden(true)
    }
}
