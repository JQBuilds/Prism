import Foundation
import PrismCore
import PrismServiceStatus
import Testing

// MARK: - History test helpers

func pbIncident(
    id: String,
    providerID: StatusProviderID = .openai,
    title: String? = nil,
    start: Date,
    end: Date? = nil,
    health: OfficialHealthState = .majorOutage,
    isInformational: Bool = false,
    affectedComponentIDs: [String] = ["comp"],
    updatedAt: Date? = nil
) -> ServiceIncident {
    ServiceIncident(
        id: id,
        providerID: providerID,
        title: title ?? "Incident \(id)",
        summary: "summary",
        severity: .major,
        lifecycleStage: end == nil ? .monitoring : .resolved,
        healthImpact: health,
        affectedComponentIDs: affectedComponentIDs,
        hasAmbiguousGlobalScope: false,
        startedAt: start,
        updatedAt: updatedAt ?? end ?? start,
        resolvedAt: end,
        sourceKind: .officialStatuspageJSON,
        isInformational: isInformational
    )
}

func pbMetricPercent(_ metric: AvailabilityMetric) -> Double? {
    if case let .available(percentage, _, _, _, _, _, _, _) = metric { return percentage }
    return nil
}

func pbMetricMethod(_ metric: AvailabilityMetric) -> AvailabilityMethod? {
    if case let .available(_, method, _, _, _, _, _, _) = metric { return method }
    return nil
}

func pbMetricOutageDuration(_ metric: AvailabilityMetric) -> TimeInterval? {
    if case let .available(_, _, _, affected, _, _, _, _) = metric { return affected }
    return nil
}

func pbMetricDegradedDuration(_ metric: AvailabilityMetric) -> TimeInterval? {
    if case let .available(_, _, _, _, degraded, _, _, _) = metric { return degraded }
    return nil
}

func pbMetricMaintenanceDuration(_ metric: AvailabilityMetric) -> TimeInterval? {
    if case let .available(_, _, _, _, _, maintenance, _, _) = metric { return maintenance }
    return nil
}

func pbMetricPartialDuration(_ metric: AvailabilityMetric) -> TimeInterval? {
    if case let .available(_, _, _, _, _, _, _, partial) = metric { return partial }
    return nil
}

func pbMetricUnavailableReason(_ metric: AvailabilityMetric) -> AvailabilityUnavailableReason? {
    if case let .unavailable(reason, _) = metric { return reason }
    return nil
}

func pbMetricCoverage(_ metric: AvailabilityMetric) -> Double? {
    switch metric {
    case let .available(_, _, coverage, _, _, _, _, _):
        return coverage
    case let .unavailable(_, coverage):
        return coverage
    }
}

func pbRound2(_ value: Double) -> Double {
    (value * 100).rounded() / 100
}

func pbRequire<T>(_ value: T?) -> T {
    guard let value else { fatalError("Required value was nil") }
    return value
}

func pbDayPercent(_ bucket: ServiceHistoryBucket) -> Double? {
    let duration = bucket.effectiveEnd.timeIntervalSince(bucket.dayStart)
    guard duration > 0 else { return nil }
    return pbRound2((duration - bucket.outageDurationSeconds) / duration * 100)
}

func pbSnapshotEvent(
    at date: Date,
    providerID: StatusProviderID = .openai,
    state: OfficialHealthState = .operational,
    componentKey: String = "comp"
) -> OfficialObservationEvent {
    OfficialObservationEvent(
        timestamp: date,
        kind: .snapshot(
            providerID: providerID,
            componentStates: [componentKey: state],
            sourceKind: .officialStatuspageJSON
        )
    )
}

func pbSnapshotSeries(
    from start: Date,
    to end: Date,
    step: TimeInterval,
    providerID: StatusProviderID = .openai,
    state: OfficialHealthState = .operational,
    overrides: [Date: OfficialHealthState] = [:]
) -> [OfficialObservationEvent] {
    var events: [OfficialObservationEvent] = []
    var cursor = start
    while cursor < end {
        events.append(
            pbSnapshotEvent(at: cursor, providerID: providerID, state: overrides[cursor] ?? state)
        )
        cursor = cursor.addingTimeInterval(step)
    }
    return events
}

func pbBoundaryEvent(at date: Date, reason: ObservationBoundaryReason, providerID: StatusProviderID? = nil) -> OfficialObservationEvent {
    OfficialObservationEvent(
        timestamp: date,
        kind: .sessionBoundary(reason: reason),
        boundaryProviderID: providerID
    )
}

// MARK: - A. Incident estimated vectors (TV-01 .. TV-09, TV-16)

@Test func tv01_overlappingOutageIntervalsMergeWithoutDoubleCounting() {
    let calendar = pbUTC
    let windowStart = pbDate("2026-01-10T00:00:00Z")
    let windowEnd = pbDate("2026-01-11T00:00:00Z")
    let now = windowEnd
    let incidents = [
        pbIncident(id: "a", start: pbDate("2026-01-10T02:00:00Z"), end: pbDate("2026-01-10T05:00:00Z")),
        pbIncident(id: "b", start: pbDate("2026-01-10T04:00:00Z"), end: pbDate("2026-01-10T07:00:00Z")),
        pbIncident(id: "c", start: pbDate("2026-01-10T06:00:00Z"), end: pbDate("2026-01-10T06:30:00Z")),
    ]
    let history = OfficialIncidentHistory(incidents: incidents, completeWindow: DateInterval(start: windowStart, end: windowEnd))
    let result = StatusHistoryEngine().history(
        for: .provider(.openai), window: DateInterval(start: windowStart, end: windowEnd),
        method: .incidentEstimated, incidents: history, observations: [],
        officialReported: nil, observationCadence: .seconds(300), calendar: calendar, now: now
    )
    #expect(pbMetricPercent(result.availability) == 79.17)
    #expect(pbMetricOutageDuration(result.availability) == 18_000)
    #expect(pbMetricDegradedDuration(result.availability) == 0)
    #expect(pbMetricMaintenanceDuration(result.availability) == 0)
    #expect(pbMetricCoverage(result.availability) == 1.0)
    #expect(result.buckets.count == 1)
    let bucket = result.buckets[0]
    #expect(calendar.startOfDay(for: bucket.dayStart) == windowStart)
    #expect(bucket.outageDurationSeconds == 18_000)
    #expect(bucket.observedDurationSeconds == 86_400)
    #expect(bucket.coverageState == .covered)
    #expect(bucket.observedHealth == .majorOutage)
    #expect(bucket.incidentIDs.count == 3)
}

@Test func tv02_crossDayOutageSplitsThreeBuckets() {
    let calendar = pbUTC
    let windowStart = pbDate("2026-03-10T00:00:00Z")
    let windowEnd = pbDate("2026-03-13T00:00:00Z")
    let incidents = [
        pbIncident(id: "cross", start: pbDate("2026-03-10T18:00:00Z"), end: pbDate("2026-03-12T18:00:00Z")),
    ]
    let history = OfficialIncidentHistory(incidents: incidents, completeWindow: DateInterval(start: windowStart, end: windowEnd))
    let result = StatusHistoryEngine().history(
        for: .provider(.openai), window: DateInterval(start: windowStart, end: windowEnd),
        method: .incidentEstimated, incidents: history, observations: [],
        officialReported: nil, observationCadence: .seconds(300), calendar: calendar, now: windowEnd
    )
    #expect(pbMetricOutageDuration(result.availability) == 172_800)
    #expect(pbMetricPercent(result.availability) == 33.33)
    #expect(result.buckets.count == 3)
    #expect(result.buckets.map(\.outageDurationSeconds) == [21_600, 86_400, 64_800])
    #expect(result.buckets.map(pbDayPercent) == [75.00, 0.00, 25.00])
    #expect(result.buckets.allSatisfy { $0.effectiveEnd.timeIntervalSince($0.dayStart) == 86_400 })
    // No bucket for 2026-03-13.
    #expect(!result.buckets.contains { calendar.startOfDay(for: $0.dayStart) == windowEnd })
}

@Test func tv03_crossMonthOutageSplitsPrecisely() {
    let calendar = pbUTC
    let windowStart = pbDate("2026-01-30T00:00:00Z")
    let windowEnd = pbDate("2026-02-03T00:00:00Z")
    let incidents = [
        pbIncident(id: "month", start: pbDate("2026-01-31T23:00:00Z"), end: pbDate("2026-02-01T03:00:00Z")),
    ]
    let history = OfficialIncidentHistory(incidents: incidents, completeWindow: DateInterval(start: windowStart, end: windowEnd))
    let result = StatusHistoryEngine().history(
        for: .provider(.openai), window: DateInterval(start: windowStart, end: windowEnd),
        method: .incidentEstimated, incidents: history, observations: [],
        officialReported: nil, observationCadence: .seconds(300), calendar: calendar, now: windowEnd
    )
    #expect(pbMetricOutageDuration(result.availability) == 14_400)
    #expect(pbMetricPercent(result.availability) == 95.83)
    #expect(result.buckets.count == 4)
    #expect(result.buckets.map(\.outageDurationSeconds) == [0, 3_600, 10_800, 0])
    #expect(result.buckets.map(pbDayPercent) == [100.00, 95.83, 87.50, 100.00])
}

@Test func tv04_crossYearOutageSplitsBucketsAcrossYearBoundary() {
    let calendar = pbUTC
    let windowStart = pbDate("2025-12-30T00:00:00Z")
    let windowEnd = pbDate("2026-01-03T00:00:00Z")
    let incidents = [
        pbIncident(id: "year", start: pbDate("2025-12-31T22:00:00Z"), end: pbDate("2026-01-01T02:00:00Z")),
    ]
    let history = OfficialIncidentHistory(incidents: incidents, completeWindow: DateInterval(start: windowStart, end: windowEnd))
    let result = StatusHistoryEngine().history(
        for: .provider(.openai), window: DateInterval(start: windowStart, end: windowEnd),
        method: .incidentEstimated, incidents: history, observations: [],
        officialReported: nil, observationCadence: .seconds(300), calendar: calendar, now: windowEnd
    )
    #expect(pbMetricOutageDuration(result.availability) == 14_400)
    #expect(pbMetricPercent(result.availability) == 95.83)
    #expect(result.buckets.count == 4)
    #expect(result.buckets.map(\.outageDurationSeconds) == [0, 7_200, 7_200, 0])
    #expect(result.buckets.map(pbDayPercent) == [100.00, 91.67, 91.67, 100.00])
    #expect(calendar.component(.year, from: result.buckets[1].dayStart) == 2025)
    #expect(calendar.component(.year, from: result.buckets[2].dayStart) == 2026)
}

@Test func tv05_dstSpringForward23HourDay() {
    let calendar = pbLosAngeles
    let windowStart = pbDate("2026-03-08T08:00:00Z")
    let windowEnd = pbDate("2026-03-09T07:00:00Z")
    let incidents = [
        pbIncident(id: "dst-spring", start: pbDate("2026-03-08T09:30:00Z"), end: pbDate("2026-03-08T10:30:00Z")),
    ]
    let history = OfficialIncidentHistory(incidents: incidents, completeWindow: DateInterval(start: windowStart, end: windowEnd))
    let result = StatusHistoryEngine().history(
        for: .provider(.openai), window: DateInterval(start: windowStart, end: windowEnd),
        method: .incidentEstimated, incidents: history, observations: [],
        officialReported: nil, observationCadence: .seconds(300), calendar: calendar, now: windowEnd
    )
    #expect(pbMetricOutageDuration(result.availability) == 3_600)
    #expect(pbMetricPercent(result.availability) == 95.65)
    #expect(result.buckets.count == 1)
    let bucket = result.buckets[0]
    #expect(bucket.dayStart == windowStart)
    #expect(bucket.dayEnd == windowEnd)
    #expect(bucket.effectiveEnd.timeIntervalSince(bucket.dayStart) == 82_800)
    #expect(bucket.outageDurationSeconds == 3_600)
    #expect(pbDayPercent(bucket) == 95.65)
}

@Test func tv06_dstFallBack25HourDay() {
    let calendar = pbLosAngeles
    let windowStart = pbDate("2026-11-01T07:00:00Z")
    let windowEnd = pbDate("2026-11-02T08:00:00Z")
    let incidents = [
        pbIncident(id: "dst-fall", start: pbDate("2026-11-01T08:30:00Z"), end: pbDate("2026-11-01T09:30:00Z")),
    ]
    let history = OfficialIncidentHistory(incidents: incidents, completeWindow: DateInterval(start: windowStart, end: windowEnd))
    let result = StatusHistoryEngine().history(
        for: .provider(.openai), window: DateInterval(start: windowStart, end: windowEnd),
        method: .incidentEstimated, incidents: history, observations: [],
        officialReported: nil, observationCadence: .seconds(300), calendar: calendar, now: windowEnd
    )
    #expect(pbMetricOutageDuration(result.availability) == 3_600)
    #expect(pbMetricPercent(result.availability) == 96.00)
    #expect(result.buckets.count == 1)
    let bucket = result.buckets[0]
    #expect(bucket.dayStart == windowStart)
    #expect(bucket.dayEnd == windowEnd)
    #expect(bucket.effectiveEnd.timeIntervalSince(bucket.dayStart) == 90_000)
    #expect(bucket.outageDurationSeconds == 3_600)
    #expect(pbDayPercent(bucket) == 96.00)
}

@Test func tv07_multipleEventsSameDay() {
    let calendar = pbUTC
    let windowStart = pbDate("2026-04-15T00:00:00Z")
    let windowEnd = pbDate("2026-04-16T00:00:00Z")
    let incidents = [
        pbIncident(id: "e1", start: pbDate("2026-04-15T01:00:00Z"), end: pbDate("2026-04-15T02:00:00Z")),
        pbIncident(id: "e2", start: pbDate("2026-04-15T06:00:00Z"), end: pbDate("2026-04-15T06:45:00Z")),
        pbIncident(id: "e3", start: pbDate("2026-04-15T23:30:00Z"), end: pbDate("2026-04-15T23:50:00Z")),
    ]
    let history = OfficialIncidentHistory(incidents: incidents, completeWindow: DateInterval(start: windowStart, end: windowEnd))
    let result = StatusHistoryEngine().history(
        for: .provider(.openai), window: DateInterval(start: windowStart, end: windowEnd),
        method: .incidentEstimated, incidents: history, observations: [],
        officialReported: nil, observationCadence: .seconds(300), calendar: calendar, now: windowEnd
    )
    #expect(pbMetricOutageDuration(result.availability) == 7_500)
    #expect(pbMetricPercent(result.availability) == 91.32)
    #expect(result.buckets.count == 1)
    #expect(result.buckets[0].outageDurationSeconds == 7_500)
    #expect(pbDayPercent(result.buckets[0]) == 91.32)
}

@Test func tv08_ongoingEventTruncatesAtNow() {
    let calendar = pbUTC
    let windowStart = pbDate("2026-05-01T00:00:00Z")
    let windowEnd = pbDate("2026-05-01T12:00:00Z")
    let incidents = [
        pbIncident(id: "ongoing", start: pbDate("2026-05-01T10:00:00Z"), end: nil),
    ]
    let history = OfficialIncidentHistory(incidents: incidents, completeWindow: DateInterval(start: windowStart, end: windowEnd))
    let result = StatusHistoryEngine().history(
        for: .provider(.openai), window: DateInterval(start: windowStart, end: windowEnd),
        method: .incidentEstimated, incidents: history, observations: [],
        officialReported: nil, observationCadence: .seconds(300), calendar: calendar, now: windowEnd
    )
    #expect(pbMetricOutageDuration(result.availability) == 7_200)
    #expect(pbMetricPercent(result.availability) == 83.33)
    #expect(result.buckets.count == 1)
    let bucket = result.buckets[0]
    #expect(bucket.observedDurationSeconds == 43_200)
    #expect(bucket.outageDurationSeconds == 7_200)
    #expect(bucket.isToday == true)
    #expect(pbDayPercent(bucket) == 83.33)
}

@Test func tv09_duplicateIncidentVersionsAndUpdatesDeduplicatedByID() {
    let calendar = pbUTC
    let windowStart = pbDate("2026-06-01T00:00:00Z")
    let windowEnd = pbDate("2026-06-02T00:00:00Z")
    let begin = pbDate("2026-06-01T08:00:00Z")
    let old = pbIncident(
        id: "inc-dup-1", start: begin, end: pbDate("2026-06-01T09:30:00Z"),
        updatedAt: pbDate("2026-06-01T08:30:00Z")
    )
    let new = pbIncident(
        id: "inc-dup-1", start: begin, end: pbDate("2026-06-01T10:00:00Z"),
        updatedAt: pbDate("2026-06-01T09:05:00Z")
    )
    let duplicates = [old, new, new, new]
    let history = OfficialIncidentHistory(incidents: duplicates, completeWindow: DateInterval(start: windowStart, end: windowEnd))
    let result = StatusHistoryEngine().history(
        for: .provider(.openai), window: DateInterval(start: windowStart, end: windowEnd),
        method: .incidentEstimated, incidents: history, observations: [],
        officialReported: nil, observationCadence: .seconds(300), calendar: calendar, now: windowEnd
    )
    #expect(pbMetricOutageDuration(result.availability) == 7_200)
    #expect(pbMetricPercent(result.availability) == 91.67)
    let bucket = result.buckets[0]
    #expect(bucket.outageDurationSeconds == 7_200)
    #expect(bucket.incidentIDs == ["inc-dup-1"])
    #expect(bucket.incidentTitles.count == 1)
}

@Test func tv16_degradedMaintenancePartialTrackedSeparatelyAndNotDeductedAsOutage() {
    let calendar = pbUTC
    let windowStart = pbDate("2026-09-01T00:00:00Z")
    let windowEnd = pbDate("2026-09-02T00:00:00Z")
    let incidents = [
        pbIncident(id: "red", start: pbDate("2026-09-01T01:00:00Z"), end: pbDate("2026-09-01T02:00:00Z"), health: .majorOutage),
        pbIncident(id: "blue", start: pbDate("2026-09-01T04:00:00Z"), end: pbDate("2026-09-01T05:00:00Z"), health: .underMaintenance),
        pbIncident(id: "yellow", start: pbDate("2026-09-01T10:00:00Z"), end: pbDate("2026-09-01T12:00:00Z"), health: .degradedPerformance),
        pbIncident(id: "orange", start: pbDate("2026-09-01T14:00:00Z"), end: pbDate("2026-09-01T15:00:00Z"), health: .partialOutage),
        pbIncident(id: "info", start: pbDate("2026-09-01T16:00:00Z"), end: pbDate("2026-09-01T17:00:00Z"), health: .underMaintenance, isInformational: true),
    ]
    let history = OfficialIncidentHistory(incidents: incidents, completeWindow: DateInterval(start: windowStart, end: windowEnd))
    let result = StatusHistoryEngine().history(
        for: .provider(.openai), window: DateInterval(start: windowStart, end: windowEnd),
        method: .incidentEstimated, incidents: history, observations: [],
        officialReported: nil, observationCadence: .seconds(300), calendar: calendar, now: windowEnd
    )
    #expect(pbMetricOutageDuration(result.availability) == 3_600)
    #expect(pbMetricDegradedDuration(result.availability) == 7_200)
    #expect(pbMetricMaintenanceDuration(result.availability) == 3_600)
    #expect(pbMetricPartialDuration(result.availability) == 3_600)
    // 86,400 - 3,600 = 82,800 normal → 95.83%; degraded/maintenance/partial are NOT deducted as outage.
    #expect(pbMetricPercent(result.availability) == 95.83)
    let bucket = result.buckets[0]
    #expect(bucket.outageDurationSeconds == 3_600)
    #expect(bucket.degradedDurationSeconds == 7_200)
    #expect(bucket.maintenanceDurationSeconds == 3_600)
    #expect(bucket.partialOutageDurationSeconds == 3_600)
    #expect(bucket.informationalDurationSeconds == 3_600)
    #expect(bucket.observedDurationSeconds == 86_400)
    #expect(bucket.coverageState == .covered)
    #expect(bucket.observedHealth == .majorOutage)

    // Only degraded: 100% availability with a separate 2h degraded duration.
    let degradedOnly = [
        pbIncident(id: "yellow-only", start: pbDate("2026-09-01T10:00:00Z"), end: pbDate("2026-09-01T12:00:00Z"), health: .degradedPerformance),
    ]
    let degradedResult = StatusHistoryEngine().history(
        for: .provider(.openai), window: DateInterval(start: windowStart, end: windowEnd),
        method: .incidentEstimated,
        incidents: OfficialIncidentHistory(incidents: degradedOnly, completeWindow: DateInterval(start: windowStart, end: windowEnd)),
        observations: [], officialReported: nil, observationCadence: .seconds(300), calendar: calendar, now: windowEnd
    )
    #expect(pbMetricOutageDuration(degradedResult.availability) == 0)
    #expect(pbMetricDegradedDuration(degradedResult.availability) == 7_200)
    #expect(pbMetricPercent(degradedResult.availability) == 100.00)
    #expect(degradedResult.buckets[0].observedHealth == .degradedPerformance)

    // Overlapping categories are mutually exclusive with priority major > partial > degraded > maintenance > info.
    let overlap = [
        pbIncident(id: "major-overlap", start: pbDate("2026-09-01T01:00:00Z"), end: pbDate("2026-09-01T03:00:00Z"), health: .majorOutage),
        pbIncident(id: "degraded-overlap", start: pbDate("2026-09-01T02:00:00Z"), end: pbDate("2026-09-01T04:00:00Z"), health: .degradedPerformance),
        pbIncident(id: "maintenance-overlap", start: pbDate("2026-09-01T03:00:00Z"), end: pbDate("2026-09-01T05:00:00Z"), health: .underMaintenance),
    ]
    let overlapResult = StatusHistoryEngine().history(
        for: .provider(.openai), window: DateInterval(start: windowStart, end: windowEnd),
        method: .incidentEstimated,
        incidents: OfficialIncidentHistory(incidents: overlap, completeWindow: DateInterval(start: windowStart, end: windowEnd)),
        observations: [], officialReported: nil, observationCadence: .seconds(300), calendar: calendar, now: windowEnd
    )
    #expect(pbMetricOutageDuration(overlapResult.availability) == 7_200)
    #expect(pbMetricDegradedDuration(overlapResult.availability) == 3_600)
    #expect(pbMetricMaintenanceDuration(overlapResult.availability) == 3_600)
    #expect(pbMetricPercent(overlapResult.availability) == 91.67)
}

// MARK: - B. Local observed vectors (TV-10 .. TV-12, TV-14, TV-15, TV-17)

@Test func tv10_uncoveredHistoryDaysStayGrayAnd7DayWindowIsNotAutoGreen() {
    let calendar = pbUTC
    let now = pbDate("2026-07-07T12:00:00Z")
    let step: TimeInterval = 6 * 3600
    let observations = pbSnapshotSeries(
        from: pbDate("2026-07-05T00:00:00Z"),
        to: now,
        step: step,
        state: .operational
    )
    let result = StatusHistoryEngine().history(
        for: .provider(.openai), range: .sevenDays, method: .localObserved,
        incidents: OfficialIncidentHistory(incidents: []), observations: observations,
        officialReported: nil, observationCadence: .seconds(3 * 3600), calendar: calendar, now: now
    )
    #expect(pbMetricUnavailableReason(result.availability) == .insufficientCoverage)
    let coverage = pbRequire(pbMetricCoverage(result.availability))
    #expect(abs(coverage - 216_000.0 / 561_600.0) < 1e-9)
    #expect(pbMetricPercent(result.availability) == nil)
    #expect(result.buckets.count == 7)
    #expect(result.buckets.map { calendar.component(.day, from: $0.dayStart) } == [1, 2, 3, 4, 5, 6, 7])
    for bucket in result.buckets.prefix(4) {
        #expect(bucket.coverageState == .uncovered)
        #expect(bucket.observedHealth == .unknown)
        #expect(bucket.observedDurationSeconds == 0)
    }
    for bucket in result.buckets[4...5] {
        #expect(bucket.coverageState == .covered)
        #expect(bucket.observedHealth == .operational)
        #expect(bucket.observedDurationSeconds == 86_400)
    }
    let today = result.buckets[6]
    #expect(today.isToday == true)
    #expect(today.coverageState == .covered)
    #expect(today.observedDurationSeconds == 43_200)
    #expect(today.effectiveEnd == now)
    #expect(today.dayEnd == pbDate("2026-07-08T00:00:00Z"))
}

@Test func tv11_inProgressTodayUsesElapsedDayNot24Hours() {
    let calendar = pbUTC
    let windowStart = pbDate("2026-08-10T00:00:00Z")
    let now = pbDate("2026-08-10T09:00:00Z")
    let observations = pbSnapshotSeries(
        from: windowStart,
        to: now,
        step: 3600,
        state: .operational,
        overrides: [pbDate("2026-08-10T04:00:00Z"): .majorOutage]
    )
    let result = StatusHistoryEngine().history(
        for: .provider(.openai), window: DateInterval(start: windowStart, end: now),
        method: .localObserved, incidents: OfficialIncidentHistory(incidents: []),
        observations: observations, officialReported: nil,
        observationCadence: .seconds(1800), calendar: calendar, now: now
    )
    #expect(pbMetricPercent(result.availability) == 88.89)
    #expect(pbMetricOutageDuration(result.availability) == 3_600)
    #expect(pbMetricCoverage(result.availability) == 1.0)
    #expect(result.buckets.count == 1)
    let bucket = result.buckets[0]
    #expect(bucket.isToday == true)
    #expect(bucket.dayStart == windowStart)
    #expect(bucket.effectiveEnd == now)
    #expect(bucket.dayEnd == pbDate("2026-08-11T00:00:00Z"))
    #expect(bucket.observedDurationSeconds == 32_400)
    #expect(bucket.outageDurationSeconds == 3_600)
    #expect(bucket.coverageState == .covered)
    #expect(bucket.observedHealth == .majorOutage)
}

@Test func tv12_newInstall90DaysAllUnknownNeverInitializedTo100Percent() {
    let calendar = pbUTC
    let now = pbDate("2026-12-15T00:00:00Z")
    let result = StatusHistoryEngine().history(
        for: .provider(.openai), range: .ninetyDays, method: .localObserved,
        incidents: OfficialIncidentHistory(incidents: []), observations: [],
        officialReported: nil, observationCadence: .seconds(300), calendar: calendar, now: now
    )
    #expect(pbMetricUnavailableReason(result.availability) == .noData)
    #expect(pbMetricCoverage(result.availability) == 0.0)
    #expect(result.buckets.count == 90)
    #expect(result.buckets.allSatisfy { $0.coverageState == .uncovered && $0.observedHealth == .unknown && $0.observedDurationSeconds == 0 })
    #expect(calendar.startOfDay(for: result.buckets.first!.dayStart) == pbDate("2026-09-16T00:00:00Z"))
    #expect(calendar.startOfDay(for: result.buckets.last!.dayStart) == pbDate("2026-12-14T00:00:00Z"))
    #expect(result.buckets.allSatisfy { $0.isToday == false })
}

@Test func tv13_incompleteOfficialHistoryDegradesIncidentEstimatedToUnavailable() {
    let calendar = pbUTC
    let now = pbDate("2026-12-15T00:00:00Z")
    let incidents = [
        pbIncident(
            id: "limited", providerID: .googleGemini,
            start: pbDate("2026-10-20T06:00:00Z"), end: pbDate("2026-10-20T12:00:00Z"),
            health: .majorOutage, affectedComponentIDs: ["Gemini"]
        ),
    ]
    // No completeWindow guarantee: finite feed cannot declare a complete 90-day window.
    let incomplete = OfficialIncidentHistory(incidents: incidents, completeWindow: nil)
    let result = StatusHistoryEngine().history(
        for: .provider(.googleGemini), range: .ninetyDays, method: .incidentEstimated,
        incidents: incomplete, observations: [], officialReported: nil,
        observationCadence: .seconds(300), calendar: calendar, now: now
    )
    #expect(pbMetricUnavailableReason(result.availability) == .sourceIncomplete)
    #expect(pbMetricPercent(result.availability) == nil)
    #expect(result.buckets.count == 90)
    #expect(result.buckets.allSatisfy { $0.coverageState == .uncovered && $0.observedHealth == .unknown })
    // A partial completeWindow that starts too late also fails completeness.
    let partialWindow = OfficialIncidentHistory(
        incidents: incidents,
        completeWindow: DateInterval(start: pbDate("2026-10-20T00:00:00Z"), end: now)
    )
    let partialResult = StatusHistoryEngine().history(
        for: .provider(.googleGemini), range: .ninetyDays, method: .incidentEstimated,
        incidents: partialWindow, observations: [], officialReported: nil,
        observationCadence: .seconds(300), calendar: calendar, now: now
    )
    #expect(pbMetricUnavailableReason(partialResult.availability) == .sourceIncomplete)
    #expect(partialResult.buckets.allSatisfy { $0.coverageState == .uncovered && $0.observedHealth == .unknown })
}

@Test func tv14_localCoverageBelowThresholdReturnsInsufficientCoverage() {
    let calendar = pbUTC
    let now = pbDate("2026-08-31T00:00:00Z")
    let observations = pbSnapshotSeries(
        from: pbDate("2026-08-01T00:00:00Z"),
        to: pbDate("2026-08-13T00:00:00Z"),
        step: 6 * 3600,
        state: .operational
    )
    let result = StatusHistoryEngine().history(
        for: .provider(.openai), range: .thirtyDays, method: .localObserved,
        incidents: OfficialIncidentHistory(incidents: []), observations: observations,
        officialReported: nil, observationCadence: .seconds(3 * 3600), calendar: calendar, now: now
    )
    #expect(pbMetricUnavailableReason(result.availability) == .insufficientCoverage)
    let coverage = pbRequire(pbMetricCoverage(result.availability))
    #expect(abs(coverage - 0.4) < 1e-9)
    #expect(pbMetricPercent(result.availability) == nil)
    #expect(result.buckets.count == 30)
    let covered = result.buckets.filter { $0.coverageState == .covered }
    let uncovered = result.buckets.filter { $0.coverageState == .uncovered }
    #expect(covered.count == 12)
    #expect(uncovered.count == 18)
    #expect(uncovered.allSatisfy { $0.observedHealth == .unknown && $0.observedDurationSeconds == 0 })
    #expect(covered.allSatisfy { $0.observedDurationSeconds == 86_400 && $0.observedHealth == .operational })
}

@Test func tv15_localCoverageExactly80PercentPassesWithIntegerCrossMultiplication() {
    let calendar = pbUTC
    let now = pbDate("2026-08-31T00:00:00Z")
    var observations = pbSnapshotSeries(
        from: pbDate("2026-08-01T00:00:00Z"),
        to: pbDate("2026-08-25T00:00:00Z"),
        step: 6 * 3600,
        state: .operational
    )
    // Add a 1-hour fully observed outage on 2026-08-10 [04:00, 05:00).
    observations.append(pbSnapshotEvent(at: pbDate("2026-08-10T04:00:00Z"), state: .majorOutage))
    observations.append(pbSnapshotEvent(at: pbDate("2026-08-10T05:00:00Z"), state: .operational))
    let result = StatusHistoryEngine().history(
        for: .provider(.openai), range: .thirtyDays, method: .localObserved,
        incidents: OfficialIncidentHistory(incidents: []), observations: observations,
        officialReported: nil, observationCadence: .seconds(3 * 3600), calendar: calendar, now: now
    )
    #expect(pbMetricPercent(result.availability) == 99.83)
    let coverage = pbRequire(pbMetricCoverage(result.availability))
    #expect(abs(coverage - 0.8) < 1e-9)
    #expect(pbMetricOutageDuration(result.availability) == 3_600)
    let covered = result.buckets.filter { $0.coverageState == .covered }
    let uncovered = result.buckets.filter { $0.coverageState == .uncovered }
    #expect(covered.count == 24)
    #expect(uncovered.count == 6)
    #expect(uncovered.allSatisfy { $0.observedHealth == .unknown })
    let outageDay = pbRequire(covered.first { calendar.component(.day, from: $0.dayStart) == 10 })
    #expect(outageDay.outageDurationSeconds == 3_600)
    #expect(outageDay.observedHealth == .majorOutage)
    #expect(outageDay.coverageState == .covered)
}

@Test func tv17_sleepPauseAndSourceGapsAreExcludedAndPartialFaultDayNotMasked() {
    let calendar = pbUTC
    let windowStart = pbDate("2026-10-01T00:00:00Z")
    let windowEnd = pbDate("2026-10-02T00:00:00Z")
    let observations: [OfficialObservationEvent] = [
        pbSnapshotEvent(at: pbDate("2026-10-01T00:00:00Z"), state: .operational),
        pbBoundaryEvent(at: pbDate("2026-10-01T08:00:00Z"), reason: .sleep),
        pbSnapshotEvent(at: pbDate("2026-10-01T09:00:00Z"), state: .operational),
        pbBoundaryEvent(at: pbDate("2026-10-01T17:00:00Z"), reason: .pause),
        pbSnapshotEvent(at: pbDate("2026-10-01T18:00:00Z"), state: .operational),
        pbSnapshotEvent(at: pbDate("2026-10-01T20:00:00Z"), state: .majorOutage),
        pbSnapshotEvent(at: pbDate("2026-10-01T21:00:00Z"), state: .operational),
    ]
    let result = StatusHistoryEngine().history(
        for: .provider(.openai), window: DateInterval(start: windowStart, end: windowEnd),
        method: .localObserved, incidents: OfficialIncidentHistory(incidents: []),
        observations: observations, officialReported: nil,
        observationCadence: .seconds(12 * 3600), calendar: calendar, now: windowEnd
    )
    #expect(pbMetricPercent(result.availability) == 95.45)
    #expect(pbMetricCoverage(result.availability) == 79_200.0 / 86_400.0)
    #expect(pbMetricOutageDuration(result.availability) == 3_600)
    #expect(pbMetricDegradedDuration(result.availability) == 0)
    let bucket = result.buckets[0]
    #expect(bucket.coverageState == .partial)
    #expect(bucket.observedHealth == .majorOutage)
    #expect(bucket.observedDurationSeconds == 79_200)
    #expect(bucket.outageDurationSeconds == 3_600)
}

@Test func localObservedCoverageGateUsesIntegerCrossMultiplicationAt79Point9Vs80() {
    let calendar = pbUTC
    let start = pbDate("2026-01-01T00:00:00Z")
    let now = start.addingTimeInterval(1_000)
    let window = DateInterval(start: start, end: now)
    let observation = [pbSnapshotEvent(at: start, state: .operational)]

    // 79.9% coverage: 799 * 5 = 3995 < 4000 = 1000 * 4 → must fail.
    let below = StatusHistoryEngine().history(
        for: .provider(.openai), window: window, method: .localObserved,
        incidents: OfficialIncidentHistory(incidents: []), observations: observation,
        officialReported: nil, observationCadence: .milliseconds(399_500), calendar: calendar, now: now
    )
    #expect(pbMetricUnavailableReason(below.availability) == .insufficientCoverage)
    let belowCoverage = pbRequire(pbMetricCoverage(below.availability))
    #expect(abs(belowCoverage - 0.799) < 1e-9)

    // 80.0% coverage: 800 * 5 = 4000 >= 4000 → passes.
    let exact = StatusHistoryEngine().history(
        for: .provider(.openai), window: window, method: .localObserved,
        incidents: OfficialIncidentHistory(incidents: []), observations: observation,
        officialReported: nil, observationCadence: .seconds(400), calendar: calendar, now: now
    )
    #expect(pbMetricPercent(exact.availability) == 100.00)
    let exactCoverage = pbRequire(pbMetricCoverage(exact.availability))
    #expect(abs(exactCoverage - 0.8) < 1e-9)
    #expect(exact.buckets[0].coverageState == .partial)
    #expect(exact.buckets[0].observedHealth == .operational)
}

// MARK: - C. Official / incident-only / isolation vectors (TV-18 .. TV-21)

@Test func tv18_tv19_aggregationIsCoveredInStatusAggregationTests() {
    // Cross-reference marker: TV-18/TV-19 aggregate semantics are asserted in StatusAggregationTests.swift.
    #expect(Bool(true))
}

@Test func tv20_eventDrivenNoActiveIncidentSemantics() async throws {
    // Build the Google adapter path with no active events and assert noActiveIncident semantics.
    let workspaceProducts = pbGoogleProductsJSON(pbGoogleWorkspaceCatalog)
    let cloudProducts = pbGoogleProductsJSON(pbGoogleCloudCatalog)
    let emptyIncidents = pbJSON([] as [Any])
    let client = PBTestHTTPClient(replies: [
        pbGoogleWorkspaceProductsURL: .payload(workspaceProducts, StatusConditionalHeaders()),
        pbGoogleWorkspaceIncidentsURL: .payload(emptyIncidents, StatusConditionalHeaders()),
        pbGoogleCloudProductsURL: .payload(cloudProducts, StatusConditionalHeaders()),
        pbGoogleCloudIncidentsURL: .payload(emptyIncidents, StatusConditionalHeaders()),
    ])
    let now = pbDate("2026-12-14T12:00:00Z")
    let snapshot = try await GoogleStatusAdapter(providerID: .googleGemini).fetch(
        purpose: .routine, cached: nil, client: client, transport: .systemObservation, now: now
    ).snapshot
    let components = snapshot.productGroups.flatMap(\.components)
    #expect(components.allSatisfy { $0.currentStatus == .noActiveIncident })
    #expect(components.allSatisfy { $0.currentStatus.indicator == .greenRing })
    #expect(components.allSatisfy { $0.currentStatus != .operational })
    #expect(components.allSatisfy { $0.currentStatus.indicator != .solidGreen })
    #expect(snapshot.overallStatus == .noActiveIncident)
    #expect(snapshot.overallStatus.indicator == .greenRing)
    #expect(snapshot.officialReportedOverallStatus == nil)

    // History for the event-driven source: officialReported N/A, incidentEstimated N/A without complete window.
    let calendar = pbUTC
    let official = StatusHistoryEngine().history(
        for: .provider(.googleGemini), range: .ninetyDays, method: .officialReported,
        incidents: OfficialIncidentHistory(incidents: []), observations: [],
        officialReported: nil, observationCadence: .seconds(300), calendar: calendar, now: pbDate("2026-12-15T00:00:00Z")
    )
    #expect(pbMetricUnavailableReason(official.availability) == .unsupported)
    let estimated = StatusHistoryEngine().history(
        for: .provider(.googleGemini), range: .ninetyDays, method: .incidentEstimated,
        incidents: OfficialIncidentHistory(incidents: [], completeWindow: nil), observations: [],
        officialReported: nil, observationCadence: .seconds(300), calendar: calendar, now: pbDate("2026-12-15T00:00:00Z")
    )
    #expect(pbMetricUnavailableReason(estimated.availability) == .sourceIncomplete)
    #expect(official.buckets.allSatisfy { $0.coverageState == .uncovered && $0.observedHealth == .unknown })
}

@Test func componentIncidentHistoryMatchesOnlyItsOwnComponentID() {
    let calendar = pbUTC
    let windowStart = pbDate("2026-06-01T00:00:00Z")
    let windowEnd = pbDate("2026-06-02T00:00:00Z")
    let component = StatusTargetRef.component(
        providerID: .openai, productID: "chatgpt-group",
        componentID: "component-a", displayNameSnapshot: "Component A"
    )
    let unrelated = [
        pbIncident(
            id: "group-wide", start: pbDate("2026-06-01T01:00:00Z"),
            end: pbDate("2026-06-01T03:00:00Z"), affectedComponentIDs: ["chatgpt-group"]
        ),
        pbIncident(
            id: "sibling-outage", start: pbDate("2026-06-01T04:00:00Z"),
            end: pbDate("2026-06-01T06:00:00Z"), affectedComponentIDs: ["component-b"]
        ),
    ]
    let engine = StatusHistoryEngine()
    let baseline = engine.history(
        for: component, window: DateInterval(start: windowStart, end: windowEnd),
        method: .incidentEstimated,
        incidents: OfficialIncidentHistory(
            incidents: unrelated, completeWindow: DateInterval(start: windowStart, end: windowEnd)
        ),
        observations: [], officialReported: nil, observationCadence: .seconds(300),
        calendar: calendar, now: windowEnd
    )
    #expect(pbMetricPercent(baseline.availability) == 100.00)
    #expect(pbMetricOutageDuration(baseline.availability) == 0)
    #expect(baseline.buckets.count == 1)
    #expect(baseline.buckets[0].incidentIDs.isEmpty)
    #expect(baseline.buckets[0].outageDurationSeconds == 0)

    let ownIncident = pbIncident(
        id: "component-a-outage", start: pbDate("2026-06-01T08:00:00Z"),
        end: pbDate("2026-06-01T10:00:00Z"), affectedComponentIDs: ["component-a"]
    )
    let affected = engine.history(
        for: component, window: DateInterval(start: windowStart, end: windowEnd),
        method: .incidentEstimated,
        incidents: OfficialIncidentHistory(
            incidents: unrelated + [ownIncident],
            completeWindow: DateInterval(start: windowStart, end: windowEnd)
        ),
        observations: [], officialReported: nil, observationCadence: .seconds(300),
        calendar: calendar, now: windowEnd
    )
    #expect(pbMetricOutageDuration(affected.availability) == 7_200)
    #expect(affected.buckets[0].incidentIDs == ["component-a-outage"])
}

@Test func componentLocalObservedNeverFallsBackToProductOrSiblingState() {
    let calendar = pbUTC
    let windowStart = pbDate("2026-07-01T00:00:00Z")
    let windowEnd = pbDate("2026-07-02T00:00:00Z")
    let component = StatusTargetRef.component(
        providerID: .openai, productID: "chatgpt-group",
        componentID: "component-a", displayNameSnapshot: "Component A"
    )
    let engine = StatusHistoryEngine()

    let parentOnly = (0..<288).map { index in
        OfficialObservationEvent(
            timestamp: windowStart.addingTimeInterval(Double(index) * 300),
            kind: .snapshot(
                providerID: .openai,
                componentStates: ["chatgpt-group": .majorOutage],
                sourceKind: .officialStatuspageJSON
            )
        )
    }
    let unobserved = engine.history(
        for: component, window: DateInterval(start: windowStart, end: windowEnd),
        method: .localObserved, incidents: OfficialIncidentHistory(incidents: []),
        observations: parentOnly, officialReported: nil, observationCadence: .seconds(300),
        calendar: calendar, now: windowEnd
    )
    #expect(pbMetricUnavailableReason(unobserved.availability) == .noData)
    #expect(unobserved.buckets.allSatisfy { $0.coverageState == .uncovered })
    #expect(unobserved.buckets.allSatisfy { $0.observedHealth == .unknown })

    let ownObservations = (0..<288).map { index in
        OfficialObservationEvent(
            timestamp: windowStart.addingTimeInterval(Double(index) * 300),
            kind: .snapshot(
                providerID: .openai,
                componentStates: [
                    "chatgpt-group": .majorOutage,
                    "component-a": .operational,
                    "component-b": .majorOutage,
                ],
                sourceKind: .officialStatuspageJSON
            )
        )
    }
    let healthy = engine.history(
        for: component, window: DateInterval(start: windowStart, end: windowEnd),
        method: .localObserved, incidents: OfficialIncidentHistory(incidents: []),
        observations: ownObservations, officialReported: nil, observationCadence: .seconds(300),
        calendar: calendar, now: windowEnd
    )
    #expect(pbMetricPercent(healthy.availability) == 100.00)
    #expect(pbMetricOutageDuration(healthy.availability) == 0)
    #expect(healthy.buckets.allSatisfy { $0.observedHealth == .operational })
}

@Test func tv21_threeAvailabilityMethodsStayIsolatedAndNeverAverage() {
    let calendar = pbUTC
    let now = pbDate("2026-10-31T00:00:00Z")
    let windowStart = pbDate("2026-10-01T00:00:00Z")
    let windowEnd = now
    let window = DateInterval(start: windowStart, end: windowEnd)

    // A. Synthetic officialReported direct numeric value: passed through unchanged.
    let officialMetric = AvailabilityMetric.available(
        percentage: 99.95, method: .officialReported, coverageRatio: nil,
        affectedDurationSeconds: 0, degradedDurationSeconds: 0, maintenanceDurationSeconds: 0,
        windowDays: 30
    )
    let officialResult = StatusHistoryEngine().history(
        for: .provider(.openai), range: .thirtyDays, method: .officialReported,
        incidents: OfficialIncidentHistory(incidents: []), observations: [],
        officialReported: officialMetric, observationCadence: .seconds(300),
        calendar: calendar, now: now
    )
    #expect(officialResult.availability == officialMetric)
    #expect(pbMetricPercent(officialResult.availability) == 99.95)
    #expect(pbMetricMethod(officialResult.availability) == .officialReported)
    #expect(officialResult.buckets.count == 30)
    #expect(officialResult.buckets.allSatisfy { $0.coverageState == .uncovered && $0.observedHealth == .unknown })

    // B. Google measured shape: no numeric field → N/A unsupported, never derived as official.
    let googleOfficial = StatusHistoryEngine().history(
        for: .provider(.googleGemini), range: .thirtyDays, method: .officialReported,
        incidents: OfficialIncidentHistory(incidents: []), observations: [],
        officialReported: nil, observationCadence: .seconds(300),
        calendar: calendar, now: now
    )
    #expect(pbMetricUnavailableReason(googleOfficial.availability) == .unsupported)
    #expect(pbMetricPercent(googleOfficial.availability) == nil)
    // Incident-estimated requires complete window; without it remains N/A even if events exist.
    let googleIncident = StatusHistoryEngine().history(
        for: .provider(.googleGemini), range: .thirtyDays, method: .incidentEstimated,
        incidents: OfficialIncidentHistory(
            incidents: [
                pbIncident(
                    id: "g1", providerID: .googleGemini,
                    start: pbDate("2026-10-10T00:00:00Z"), end: pbDate("2026-10-10T06:00:00Z"),
                    affectedComponentIDs: ["Gemini"]
                ),
            ],
            completeWindow: nil
        ),
        observations: [], officialReported: nil, observationCadence: .seconds(300),
        calendar: calendar, now: now
    )
    #expect(pbMetricUnavailableReason(googleIncident.availability) == .sourceIncomplete)

    // C. Same target/window across three methods: each result carries its own method, no averaging.
    // 30-day window elapsed = 2,592,000 s.
    // Incident estimated 98.10% needs 49,248 s of major outage (1.9%).
    let majorDuration: TimeInterval = 49_248
    let estimatedIncidents = OfficialIncidentHistory(
        incidents: [
            pbIncident(
                id: "iso-incident", start: windowStart, end: windowStart.addingTimeInterval(majorDuration),
                health: .majorOutage, affectedComponentIDs: ["comp"]
            ),
        ],
        completeWindow: window
    )
    let estimatedResult = StatusHistoryEngine().history(
        for: .provider(.openai), range: .thirtyDays, method: .incidentEstimated,
        incidents: estimatedIncidents, observations: [], officialReported: nil,
        observationCadence: .seconds(300), calendar: calendar, now: now
    )
    #expect(pbMetricPercent(estimatedResult.availability) == 98.10)
    #expect(pbMetricMethod(estimatedResult.availability) == .incidentEstimated)

    // Local observed 99.20%: full coverage with 20,736 s major outage (0.8%).
    let localOutage: TimeInterval = 20_736
    let localObservations: [OfficialObservationEvent] = [
        pbSnapshotEvent(at: windowStart, state: .majorOutage),
        pbSnapshotEvent(at: windowStart.addingTimeInterval(localOutage), state: .operational),
    ]
    let localResult = StatusHistoryEngine().history(
        for: .provider(.openai), range: .thirtyDays, method: .localObserved,
        incidents: OfficialIncidentHistory(incidents: []), observations: localObservations,
        officialReported: nil, observationCadence: .seconds(30 * 86_400),
        calendar: calendar, now: now
    )
    #expect(pbMetricPercent(localResult.availability) == 99.20)
    #expect(pbMetricMethod(localResult.availability) == .localObserved)
    #expect(pbMetricCoverage(localResult.availability) == 1.0)
    #expect(localResult.target == .provider(.openai))

    // Local observed with no data is N/A and is never replaced by an official value.
    let localNoData = StatusHistoryEngine().history(
        for: .provider(.openai), range: .thirtyDays, method: .localObserved,
        incidents: OfficialIncidentHistory(incidents: []), observations: [],
        officialReported: officialMetric, observationCadence: .seconds(300),
        calendar: calendar, now: now
    )
    #expect(pbMetricUnavailableReason(localNoData.availability) == .noData)
    #expect(pbMetricPercent(localNoData.availability) == nil)

    // Strict isolation: an officialReported call cannot launder an incidentEstimated metric.
    let laundered = StatusHistoryEngine().history(
        for: .provider(.openai), range: .thirtyDays, method: .officialReported,
        incidents: OfficialIncidentHistory(incidents: []), observations: [],
        officialReported: AvailabilityMetric.available(
            percentage: 98.10, method: .incidentEstimated, coverageRatio: 1.0,
            affectedDurationSeconds: 49_248, degradedDurationSeconds: 0,
            maintenanceDurationSeconds: 0, windowDays: 30
        ),
        observationCadence: .seconds(300), calendar: calendar, now: now
    )
    #expect(pbMetricUnavailableReason(laundered.availability) == .unsupported)
    #expect(pbMetricPercent(laundered.availability) == nil)

    // The three computed percentages are distinct and never combined.
    let values = [
        pbMetricPercent(officialResult.availability),
        pbMetricPercent(estimatedResult.availability),
        pbMetricPercent(localResult.availability),
    ].compactMap { $0 }
    #expect(values == [99.95, 98.10, 99.20])
    #expect(Set(values).count == 3)
}
