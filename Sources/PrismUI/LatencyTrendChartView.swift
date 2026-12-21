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
    @Environment(\.prismStrings) private var strings
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(model: PrismUIModel, now: Date = .now) {
        self.model = model
        self.now = now
    }

    public var body: some View {
        let enabled = StatusProviderID.independentlyReported.map(\.relatedServiceID)
            .filter(model.settings.enabledServices.contains)
        let selection = model.selectedChartService.flatMap { enabled.contains($0) ? $0 : nil }
        let visible = selection.map { [$0] } ?? enabled
        let range = model.selectedTimeRange
        let series = visible.map { model.plotSeries(for: $0, range: range, now: now) }
        let domain = now - Double(range.duration.components.seconds)...now

        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                PrismSectionTitle(title: strings(.sectionTrend))
                Spacer(minLength: 4)
                GlassEffectContainer(spacing: 5) {
                    HStack(spacing: 6) {
                        filterMenu(strings.range(range), label: strings(.range)) {
                            Picker(strings(.range), selection: $model.selectedTimeRange) {
                                ForEach(ChartTimeRange.allCases, id: \.self) { option in
                                    Text(strings.range(option)).tag(option)
                                }
                            }
                        }
                        filterMenu(selection.map(strings.service) ?? strings(.allServices), label: strings(.filter)) {
                            Picker(strings(.filter), selection: $model.selectedChartService) {
                                Text(strings(.allServices)).tag(nil as ServiceID?)
                                ForEach(enabled, id: \.self) { service in
                                    Text(strings.service(service)).tag(Optional(service))
                                }
                            }
                        }
                    }
                }
            }

            if series.allSatisfy({ $0.readings.isEmpty }) {
                Text(strings(.chartEmpty))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 118)
                    .modifier(PrismChartBackdrop())
            } else {
                PrismChartPlot(series: series, domain: domain, range: range)
                    .id(ChartSelection(range: range, service: selection))
            }
        }
    }

    private struct ChartSelection: Hashable {
        let range: ChartTimeRange
        let service: ServiceID?
    }

    private func filterMenu<MenuContent: View>(
        _ value: String, label: String, @ViewBuilder content: () -> MenuContent
    ) -> some View {
        Menu(content: content) {
            Text(value)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.visible)
        .fixedSize()
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background {
            if reduceTransparency {
                Capsule().strokeBorder(.secondary, lineWidth: 1)
            }
        }
        .glassEffect(reduceTransparency ? .identity : .regular.interactive(!reduceMotion), in: Capsule())
        .accessibilityLabel(label)
        .accessibilityValue(value)
    }
}

private struct PrismChartPlot: View {
    let series: [PrismPlotSeries]
    let domain: ClosedRange<Date>
    let range: ChartTimeRange
    @Environment(\.prismStrings) private var strings
    @Environment(\.colorSchemeContrast) private var contrast

    private var yMaximum: Double {
        let maxLatency = series.compactMap(\.trend.peakLatencyMs).max() ?? 0
        return max(100, maxLatency * 1.09)
    }

    private var hasFailures: Bool { series.contains { !$0.issues.isEmpty } }
    private var hasSwitches: Bool { series.contains { !$0.nodeSwitches.isEmpty } }
    private var yMinimum: Double { hasFailures ? -yMaximum * 0.16 : 0 }
    private var lineWidth: CGFloat { contrast == .increased ? 2 : 1.35 }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Chart {
                ForEach(series) { item in
                    ForEach(Array(item.strokes.enumerated()), id: \.offset) { index, stroke in
                        if stroke.count == 1, let point = stroke.first, let latency = point.latencyMs {
                            PointMark(x: timeValue(point.timestamp), y: latencyValue(latency))
                                .foregroundStyle(item.id.prismColor)
                                .symbolSize(16)
                        } else {
                            ForEach(stroke, id: \.self) { point in
                                if let latency = point.latencyMs {
                                    LineMark(
                                        x: timeValue(point.timestamp), y: latencyValue(latency),
                                        series: .value(strings(.serviceList), "\(item.id.rawValue)-\(index)")
                                    )
                                    .interpolationMethod(.linear)
                                    .foregroundStyle(item.id.prismColor)
                                    .lineStyle(StrokeStyle(lineWidth: lineWidth, dash: dash(for: item.id)))
                                }
                            }
                        }
                    }
                    ForEach(item.nodeSwitches, id: \.timestamp) { event in
                        RuleMark(x: timeValue(event.timestamp))
                            .foregroundStyle(item.id.prismColor.opacity(contrast == .increased ? 1 : 0.65))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                            .accessibilityLabel(strings(.chartNodeSwitch))
                            .accessibilityValue(strings.date(event.timestamp))
                    }
                    ForEach(item.issues, id: \.timestamp) { event in
                        PointMark(x: timeValue(event.timestamp), y: latencyValue(eventLane(item.id)))
                            .foregroundStyle(item.id.prismColor)
                            .symbol { eventImage(event.kind).font(.system(size: 7, weight: .bold)) }
                            .accessibilityLabel(item.label(for: event, strings: strings))
                            .accessibilityValue(strings.date(event.timestamp))
                    }
                }
            }
            .chartXScale(domain: domain)
            .chartYScale(domain: yMinimum...yMaximum)
            // Keep the newest timestamp label inside the plot: without trailing
            // plot padding the last label is clipped to "1…".
            .chartPlotStyle { $0.padding(.trailing, 12) }
            .chartXAxis {
                AxisMarks(preset: .aligned, values: .automatic(desiredCount: 4)) { mark in
                    AxisGridLine()
                    AxisValueLabel {
                        if let date = mark.as(Date.self) {
                            Text(date.formatted(axisDateStyle))
                                .monospacedDigit()
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { mark in
                    if let value = mark.as(Double.self), value >= 0 {
                        AxisGridLine()
                        AxisValueLabel { Text(PrismFormat.milliseconds(value)).monospacedDigit() }
                    }
                }
            }
            .chartOverlay { proxy in
                PrismChartHoverOverlay(proxy: proxy, series: series, domain: domain)
            }
            .frame(height: 119)
            .accessibilityLabel(strings(.trend))

            HStack(spacing: 10) {
                ForEach(series) { item in
                    HStack(spacing: 3) {
                        Path { path in
                            path.move(to: CGPoint(x: 0, y: 3))
                            path.addLine(to: CGPoint(x: 12, y: 3))
                        }
                        .stroke(item.id.prismColor, style: StrokeStyle(lineWidth: lineWidth, dash: dash(for: item.id)))
                        .frame(width: 12, height: 6)
                        .accessibilityHidden(true)
                        Text(strings.service(item.id)).lineLimit(1)
                    }
                    .help(item.trend.peakLatencyMs.map { strings(.chartPeak, PrismFormat.milliseconds($0)) } ?? strings(.noSamples))
                }
            }
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(.secondary)

            if hasFailures || hasSwitches {
                HStack(spacing: 10) {
                    if hasFailures {
                        Label(strings(.chartTimeOut), systemImage: "clock")
                        Label(strings(.chartFailure), systemImage: "multiply")
                    }
                    if hasSwitches {
                        HStack(spacing: 4) {
                            PrismRouteSwitchGlyph()
                            Text(strings(.chartNodeSwitch))
                        }
                    }
                }
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .help(strings(.chartMarkers))
            }
        }
        .padding(9)
        .modifier(PrismChartBackdrop())
    }

    private func timeValue(_ date: Date) -> PlottableValue<Date> { .value(strings(.chartTime), date) }
    private func latencyValue(_ latency: Double) -> PlottableValue<Double> { .value(strings(.chartLatency), latency) }

    private var axisDateStyle: Date.FormatStyle {
        let time = Date.FormatStyle(locale: strings.locale).hour().minute()
        return range == .twentyFourHours ? time.day() : time
    }

    private func eventLane(_ service: ServiceID) -> Double {
        let index = series.firstIndex { $0.id == service } ?? 0
        return -yMaximum * (0.034 + Double(index) * 0.034)
    }

    private func eventImage(_ kind: TrendChartEventKind) -> Image {
        Image(systemName: kind == .timeout ? "clock" : "multiply")
    }

    private func dash(for service: ServiceID) -> [CGFloat] {
        switch service {
        case .chatgpt: []
        case .claude: [5, 2]
        case .gemini: [2, 2]
        case .antigravity: [7, 2, 2, 2]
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
    let series: PrismPlotSeries
    let domain: ClosedRange<Date>
    @Environment(\.colorSchemeContrast) private var contrast

    static func == (lhs: PrismSparkline, rhs: PrismSparkline) -> Bool {
        lhs.series == rhs.series && lhs.domain == rhs.domain
    }

    var body: some View {
        Canvas { context, size in
            let peak = max(series.trend.peakLatencyMs ?? 0, 1)
            let duration = max(domain.upperBound.timeIntervalSince(domain.lowerBound), 1)
            let style = GraphicsContext.Shading.color(series.id.prismColor)
            for stroke in series.strokes {
                let points = stroke.compactMap { sample -> CGPoint? in
                    guard let latency = sample.latencyMs else { return nil }
                    return CGPoint(
                        x: 2 + (size.width - 4) * sample.timestamp.timeIntervalSince(domain.lowerBound) / duration,
                        y: size.height - 2 - (size.height - 4) * latency / peak
                    )
                }
                guard let first = points.first else { continue }
                if points.count == 1 {
                    context.fill(Path(ellipseIn: CGRect(x: first.x - 1.5, y: first.y - 1.5, width: 3, height: 3)), with: style)
                } else {
                    var line = Path()
                    line.addLines(points)
                    context.stroke(line, with: style, style: StrokeStyle(lineWidth: contrast == .increased ? 1.75 : 1.15, lineCap: .round))
                }
            }
        }
        .accessibilityHidden(true)
    }
}
