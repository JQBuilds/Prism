import SwiftUI
import PrismCore

struct StatusHistoryAvailabilityRow: Identifiable, Equatable {
    let method: AvailabilityMethod?
    let label: String
    let value: String

    var id: String { method?.rawValue ?? "combined" }
}

struct StatusHistoryDisplay: Equatable {
    struct Day: Equatable {
        let date: Date
        let bucket: ServiceHistoryBucket?

        var health: OfficialHealthState? {
            guard let bucket, bucket.coverageState != .uncovered else { return nil }
            return bucket.observedHealth
        }
    }

    let days: [Day]
    let availability: AvailabilityMetric
    let calendar: Calendar

    init(
        range: StatusHistoryRange, now: Date, result: StatusHistoryResult?,
        fallbackBuckets: [ServiceHistoryBucket] = [],
        fallbackAvailability: AvailabilityMetric = .unavailable(reason: .noData, coverageRatio: nil)
    ) {
        let matching = result.flatMap { $0.range == range ? $0 : nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = matching.flatMap { TimeZone(identifier: $0.timeZoneIdentifier) } ?? .current
        self.calendar = calendar
        availability = matching?.availability ?? fallbackAvailability
        let buckets = matching?.buckets ?? fallbackBuckets
        let byDate = Dictionary(buckets.map { (calendar.startOfDay(for: $0.dayStart), $0) },
                                uniquingKeysWith: { first, second in
            first.effectiveEnd >= second.effectiveEnd ? first : second
        })
        let today = calendar.startOfDay(for: now)
        let offset = now == today ? 1 : 0
        days = (offset..<(range.rawValue + offset)).reversed().compactMap { age in
            guard let day = calendar.date(byAdding: .day, value: -age, to: today) else { return nil }
            return Day(date: day, bucket: byDate[day])
        }
    }

    func availabilityLabel(_ strings: PrismStrings) -> String {
        guard case let .available(percentage, method, coverage, _, _, _, _, _) = availability else { return "N/A" }
        let value = (percentage / 100).formatted(.percent.locale(strings.locale).precision(.fractionLength(0...2)))
        let title = strings.historyMethod(method)
        if method == .localObserved, let coverage {
            let percent = coverage.formatted(.percent.locale(strings.locale).precision(.fractionLength(0)))
            return strings.localized("\(title)（覆盖 \(percent)） · \(value)", "\(title) (\(percent) coverage) · \(value)")
        }
        return "\(title) · \(value)"
    }

    /// A single compact metric for the trailing edge of a collapsed row.
    func primaryAvailabilityText(_ strings: PrismStrings) -> String {
        switch availability {
        case let .available(percentage, _, _, _, _, _, _, _):
            return (percentage / 100).formatted(.percent.locale(strings.locale).precision(.fractionLength(0...1)))
        case .unavailable:
            return "N/A"
        }
    }

    func primaryAvailabilityHelp(_ strings: PrismStrings) -> String {
        switch availability {
        case .available:
            return availabilityLabel(strings)
        case .unavailable:
            return strings.localized("可用率", "Availability") + " · "
                + availabilityText(availability, strings: strings)
        }
    }

    func availabilityText(_ metric: AvailabilityMetric, strings: PrismStrings) -> String {
        switch metric {
        case let .available(percentage, _, coverage, _, _, _, _, _):
            let value = (percentage / 100).formatted(.percent.locale(strings.locale).precision(.fractionLength(0...2)))
            if let coverage {
                let ratio = coverage.formatted(.percent.locale(strings.locale).precision(.fractionLength(0)))
                return strings.localized("\(value) · 覆盖 \(ratio)", "\(value) · \(ratio) coverage")
            }
            return value
        case let .unavailable(reason, coverage):
            return availabilityReasonText(reason, coverage: coverage, strings: strings)
        }
    }

    func availabilityReasonText(
        _ reason: AvailabilityUnavailableReason, coverage: Double?, strings: PrismStrings
    ) -> String {
        switch reason {
        case .unsupported: return strings.localized("暂无官方数据", "No official data")
        case .sourceIncomplete: return strings.localized("事故记录覆盖不完整", "Incomplete incident coverage")
        case .noData: return strings.localized("暂无观测", "No observations")
        case .insufficientCoverage:
            let ratio = (coverage ?? 0).formatted(.percent.locale(strings.locale).precision(.fractionLength(0...1)))
            return strings.localized("覆盖不足（\(ratio)）", "Insufficient coverage (\(ratio))")
        }
    }

    func availabilityRows(
        byMethod: [AvailabilityMethod: StatusHistoryResult],
        strings: PrismStrings
    ) -> [StatusHistoryAvailabilityRow] {
        let methods: [AvailabilityMethod] = [.officialReported, .incidentEstimated, .localObserved]
        let resolved: [(method: AvailabilityMethod, value: String, unavailable: Bool)] = methods.compactMap { method in
            guard let result = byMethod[method] else { return nil }
            let unavailable: Bool
            if case .unavailable = result.availability {
                unavailable = true
            } else {
                unavailable = false
            }
            return (method, availabilityText(result.availability, strings: strings), unavailable)
        }
        if resolved.isEmpty {
            let method: AvailabilityMethod?
            if case let .available(_, availableMethod, _, _, _, _, _, _) = availability {
                method = availableMethod
            } else {
                method = nil
            }
            return [StatusHistoryAvailabilityRow(
                method: method,
                label: method.map(strings.historyMethod) ?? strings.localized("可用率", "Availability"),
                value: availabilityText(availability, strings: strings)
            )]
        }
        if resolved.count > 1, resolved.allSatisfy({ $0.unavailable }),
           Set(resolved.map(\.value)).count == 1 {
            return [StatusHistoryAvailabilityRow(
                method: nil,
                label: strings.localized("三口径可用率", "Availability (all methods)"),
                value: resolved[0].value
            )]
        }
        return resolved.map { entry in
            StatusHistoryAvailabilityRow(
                method: entry.method,
                label: strings.historyMethod(entry.method),
                value: entry.value
            )
        }
    }

    func description(at index: Int, title: String, source: StatusSourceKind, strings: PrismStrings) -> String {
        let day = days[index]
        let date = day.date.formatted(Date.FormatStyle(date: .abbreviated, locale: strings.locale, timeZone: calendar.timeZone))
        guard let bucket = day.bucket, let health = day.health else {
            return "\(title) · \(date)\n" + strings.localized(
                "暂无该日期的公开历史数据", "No public history for this date"
            )
        }
        let count = Set(bucket.incidentIDs).count
        let impact = bucket.outageDurationSeconds + bucket.partialOutageDurationSeconds + bucket.degradedDurationSeconds
        var lines = [
            "\(title) · \(date)",
            strings.officialHealth(health),
            strings.localized("故障 \(count) 起 · 影响 \(strings.statusDuration(impact))",
                              "\(count) incidents · Impact \(strings.statusDuration(impact))"),
            strings.statusSource(source),
        ]
        if bucket.maintenanceDurationSeconds > 0 {
            let duration = strings.statusDuration(bucket.maintenanceDurationSeconds)
            lines.append(strings.localized("维护 \(duration)", "Maintenance \(duration)"))
        }
        if let method = bucket.sourceMethod { lines.append(strings.historyMethod(method)) }
        if bucket.coverageState == .partial { lines.append(strings.localized("仅部分覆盖", "Partial coverage")) }
        lines += bucket.incidentTitles
        return lines.joined(separator: "\n")
    }
}

public struct StatusHistoryBarCanvas: View {
    public enum Layout: Equatable {
        case full
        case compact(expanded: Bool)
    }

    private let title: String
    private let source: StatusSourceKind
    private let display: StatusHistoryDisplay
    private let availabilityByMethod: [AvailabilityMethod: StatusHistoryResult]
    private let incidentsByID: [String: ServiceIncident]
    private let layout: Layout
    private let onBackgroundTap: (() -> Void)?
    private let onIncident: (ServiceIncident) -> Void
    @Environment(\.prismStrings) private var strings
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @PrismViewState private var focusedDayFromToday = 0
    @PrismViewState private var hoveredDayFromToday: Int?
    @PrismViewState private var barWidth: CGFloat = 0

    public init(
        title: String, source: StatusSourceKind, range: StatusHistoryRange, now: Date,
        result: StatusHistoryResult?, fallbackBuckets: [ServiceHistoryBucket] = [],
        fallbackAvailability: AvailabilityMetric = .unavailable(reason: .noData, coverageRatio: nil),
        availabilityByMethod: [AvailabilityMethod: StatusHistoryResult] = [:],
        incidentsByID: [String: ServiceIncident] = [:],
        layout: Layout = .full,
        onBackgroundTap: (() -> Void)? = nil,
        onIncident: @escaping (ServiceIncident) -> Void
    ) {
        self.title = title
        self.source = source
        display = StatusHistoryDisplay(range: range, now: now, result: result, fallbackBuckets: fallbackBuckets,
                                       fallbackAvailability: fallbackAvailability)
        self.availabilityByMethod = availabilityByMethod.filter { $0.value.range == range }
        self.incidentsByID = incidentsByID
        self.layout = layout
        self.onBackgroundTap = onBackgroundTap
        self.onIncident = onIncident
    }

    private var isCompact: Bool {
        if case .compact = layout { return true }
        return false
    }

    private var showsExpandedDetails: Bool {
        if case let .compact(expanded) = layout { return expanded }
        return true
    }

    private var focusedDay: Int {
        max(0, display.days.count - 1 - focusedDayFromToday)
    }

    public var body: some View {
        VStack(alignment: .trailing, spacing: 2) {
            if isCompact {
                HStack(alignment: .center, spacing: 6) {
                    bar
                    HStack(spacing: 2) {
                        Text(display.primaryAvailabilityText(strings))
                            .font(.system(size: 11))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                        if onBackgroundTap != nil {
                            Image(systemName: showsExpandedDetails ? "chevron.down" : "chevron.right")
                                .font(.system(size: 7, weight: .semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { onBackgroundTap?() }
                    .help(display.primaryAvailabilityHelp(strings))
                }
            } else {
                bar
                fullFooter
            }
            if isCompact, showsExpandedDetails {
                availabilityDetails
            }
        }
    }

    private var bar: some View {
        Canvas { context, size in
            let step = size.width / CGFloat(max(1, display.days.count))
            let gap = min(step / 3, step < 6 ? 0.9 : 2)
            let dark = colorScheme == .dark
            let neutral = Color(nsColor: PrismOfficialPalette.color(.grayRing, dark: dark))
            let neutralOpacity: Double = if contrast == .increased {
                dark ? 0.78 : 0.84
            } else {
                dark ? 0.43 : 0.62
            }
            for (index, day) in display.days.enumerated() {
                let bar = CGRect(x: CGFloat(index) * step + gap / 2, y: 0, width: step - gap, height: size.height)
                let shape = Path(roundedRect: bar, cornerRadius: min(2, bar.width / 2))
                context.fill(shape, with: .color(neutral.opacity(neutralOpacity)))
                guard let health = day.health, health.indicator != .grayRing, let bucket = day.bucket else { continue }
                let color = Color(nsColor: PrismOfficialPalette.color(health.indicator, dark: dark))
                if bucket.coverageState == .partial {
                    let ratio = min(1, max(0, bucket.coveredFraction ?? 0))
                    let height = ratio > 0 ? max(1, bar.height * ratio) : 2
                    let observed = CGRect(x: bar.minX, y: bar.maxY - height, width: bar.width, height: height)
                    var clipped = context
                    clipped.clip(to: shape)
                    clipped.fill(Path(observed), with: .color(color))
                } else {
                    context.fill(shape, with: .color(color))
                }
            }
        }
        .frame(height: isCompact ? 12 : 13)
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width in
            barWidth = width
        }
        .onContinuousHover(coordinateSpace: .local) { phase in
            switch phase {
            case .active(let location):
                hoveredDayFromToday = dayIndex(at: location)
            case .ended:
                hoveredDayFromToday = nil
            }
        }
        .onTapGesture(count: 1, coordinateSpace: .local) { location in
            guard let index = dayIndex(at: location) else { return }
            if let incident = incidents(at: index).first {
                onIncident(incident)
            } else {
                onBackgroundTap?()
            }
        }
        .overlay(alignment: .topLeading) {
            if let index = hoveredDayFromToday, display.days.indices.contains(index) {
                tooltipView(for: index)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(strings.localized("\(title) · 历史状态", "\(title) · status history"))
        .accessibilityValue(display.description(at: focusedDay, title: title, source: source, strings: strings))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: focusedDayFromToday = max(0, focusedDayFromToday - 1)
            case .decrement: focusedDayFromToday = min(display.days.count - 1, focusedDayFromToday + 1)
            @unknown default: break
            }
        }
        .accessibilityAction(named: strings.localized("查看当天事故", "View incident for this day")) {
            if let incident = incidents(at: focusedDay).first { onIncident(incident) }
        }
        .onChange(of: display.days.count) {
            focusedDayFromToday = min(max(0, display.days.count - 1), focusedDayFromToday)
            hoveredDayFromToday = nil
        }
    }

    private func tooltipView(for index: Int) -> some View {
        let step = barWidth / CGFloat(max(1, display.days.count))
        let width: CGFloat = barWidth > 0 ? min(236, max(160, barWidth)) : 236
        let center = step * (CGFloat(index) + 0.5)
        let offsetX = min(max(0, center - width / 2), max(0, barWidth - width))
        return Text(display.description(at: index, title: title, source: source, strings: strings))
            .font(.caption2)
            .foregroundStyle(.primary)
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(width: width, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5)
            }
            .shadow(color: .black.opacity(0.18), radius: 5, y: 2)
            .alignmentGuide(.top) { dimensions in dimensions[.bottom] + 6 }
            .offset(x: offsetX)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private var fullFooter: some View {
        let rows = display.availabilityRows(byMethod: availabilityByMethod, strings: strings)
        return VStack(alignment: .trailing, spacing: 1) {
            HStack {
                Text(strings.localized("最近 \(display.days.count) 天", "Last \(display.days.count) days"))
                Spacer()
                if availabilityByMethod.isEmpty { Text(display.availabilityLabel(strings)) }
            }
            .font(.caption2)
            if !availabilityByMethod.isEmpty {
                ForEach(rows) { row in
                    HStack {
                        Text(row.label)
                        Spacer()
                        Text(row.value)
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                }
            }
        }
    }

    private var availabilityDetails: some View {
        let rows = display.availabilityRows(byMethod: availabilityByMethod, strings: strings)
        return VStack(alignment: .trailing, spacing: 1) {
            ForEach(rows) { row in
                HStack(spacing: 6) {
                    Text(row.label)
                    Spacer(minLength: 4)
                    Text(row.value)
                }
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .monospacedDigit()
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.leading, 4)
    }

    private func dayIndex(at location: CGPoint) -> Int? {
        let count = display.days.count
        guard count > 0, barWidth > 0, location.x >= 0, location.x <= barWidth else { return nil }
        let index = Int(location.x / barWidth * CGFloat(count))
        return min(count - 1, max(0, index))
    }

    private func incidents(at index: Int) -> [ServiceIncident] {
        let day = display.days[index]
        guard let bucket = day.bucket, day.health != nil else { return [] }
        return bucket.incidentIDs.compactMap { incidentsByID[$0] }.sorted {
            if $0.healthImpact != $1.healthImpact { return $0.healthImpact > $1.healthImpact }
            return $0.startedAt > $1.startedAt
        }
    }
}
