import Foundation
import PrismCore

public struct StatusHistoryEngine: StatusHistoryEngineProtocol {
    public init() {}

    // MARK: Protocol entry point (calendar-based 7/30/90-day windows)

    public func history(
        for target: StatusTargetRef,
        range: StatusHistoryRange,
        method: AvailabilityMethod,
        incidents: OfficialIncidentHistory,
        observations: [OfficialObservationEvent],
        officialReported: AvailabilityMetric?,
        observationCadence: Duration,
        calendar: Calendar,
        now: Date
    ) -> StatusHistoryResult {
        let todayStart = calendar.startOfDay(for: now)
        let dayCount = range.rawValue
        let specs: [BucketSpec]
        let startDate: Date
        if now == todayStart {
            // Exact midnight: previous N completed calendar days.
            guard let start = calendar.date(byAdding: .day, value: -dayCount, to: todayStart) else {
                return emptyResult(target: target, range: range, method: method, calendar: calendar)
            }
            startDate = start
            var built: [BucketSpec] = []
            for index in 0..<dayCount {
                guard let dayStart = calendar.date(byAdding: .day, value: index, to: start),
                      let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart) else { continue }
                built.append(BucketSpec(dayStart: dayStart, dayEnd: dayEnd, effectiveEnd: dayEnd, isToday: false))
            }
            specs = built
        } else {
            guard let start = calendar.date(byAdding: .day, value: -(dayCount - 1), to: todayStart) else {
                return emptyResult(target: target, range: range, method: method, calendar: calendar)
            }
            startDate = start
            var built: [BucketSpec] = []
            for index in 0..<dayCount {
                guard let dayStart = calendar.date(byAdding: .day, value: index, to: start),
                      let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart) else { continue }
                if index == dayCount - 1 {
                    built.append(BucketSpec(dayStart: dayStart, dayEnd: dayEnd, effectiveEnd: now, isToday: true))
                } else {
                    built.append(BucketSpec(dayStart: dayStart, dayEnd: dayEnd, effectiveEnd: dayEnd, isToday: false))
                }
            }
            specs = built
        }
        return compute(
            target: target,
            range: range,
            windowStart: startDate,
            windowEnd: now,
            specs: specs,
            method: method,
            incidents: incidents,
            observations: observations,
            officialReported: officialReported,
            observationCadence: observationCadence,
            calendar: calendar,
            now: now
        )
    }

    /// Explicit window overload used for exact mathematical vectors (DST, month/year
    /// boundaries, and single-day windows).
    public func history(
        for target: StatusTargetRef,
        window: DateInterval,
        method: AvailabilityMethod,
        incidents: OfficialIncidentHistory,
        observations: [OfficialObservationEvent],
        officialReported: AvailabilityMetric?,
        observationCadence: Duration,
        calendar: Calendar,
        now: Date
    ) -> StatusHistoryResult {
        let clampedEnd = min(window.end, now)
        guard clampedEnd > window.start else {
            let rangeGuess = StatusHistoryRange.sevenDays
            return compute(
                target: target, range: rangeGuess, windowStart: window.start, windowEnd: clampedEnd,
                specs: [], method: method, incidents: incidents, observations: observations,
                officialReported: officialReported, observationCadence: observationCadence,
                calendar: calendar, now: now
            )
        }
        let todayStart = calendar.startOfDay(for: now)
        var specs: [BucketSpec] = []
        var cursor = calendar.startOfDay(for: window.start)
        while cursor < clampedEnd {
            guard let dayEnd = calendar.date(byAdding: .day, value: 1, to: cursor) else { break }
            let effectiveEnd = min(dayEnd, clampedEnd)
            let isToday = cursor == todayStart && effectiveEnd < dayEnd
            specs.append(BucketSpec(dayStart: cursor, dayEnd: dayEnd, effectiveEnd: effectiveEnd, isToday: isToday))
            cursor = dayEnd
        }
        let rangeGuess: StatusHistoryRange
        if let exact = StatusHistoryRange.allCases.first(where: { $0.rawValue == specs.count }) {
            rangeGuess = exact
        } else {
            rangeGuess = .sevenDays
        }
        return compute(
            target: target, range: rangeGuess, windowStart: window.start, windowEnd: clampedEnd,
            specs: specs, method: method, incidents: incidents, observations: observations,
            officialReported: officialReported, observationCadence: observationCadence,
            calendar: calendar, now: now
        )
    }

    // MARK: Core computation

    private struct BucketSpec {
        let dayStart: Date
        let dayEnd: Date
        let effectiveEnd: Date
        let isToday: Bool
    }

    private struct BucketBounds {
        let spec: BucketSpec
        let start: Int64
        let end: Int64
    }

    private struct Interval: Hashable {
        let start: Int64
        let end: Int64
    }

    private enum IncidentCategory: Int, CaseIterable {
        case major, partial, degraded, maintenance, informational, unknown
    }

    private func compute(
        target: StatusTargetRef,
        range: StatusHistoryRange,
        windowStart: Date,
        windowEnd: Date,
        specs: [BucketSpec],
        method: AvailabilityMethod,
        incidents: OfficialIncidentHistory,
        observations: [OfficialObservationEvent],
        officialReported: AvailabilityMetric?,
        observationCadence: Duration,
        calendar: Calendar,
        now: Date
    ) -> StatusHistoryResult {
        let ws = epochSeconds(windowStart)
        let we = max(ws, epochSeconds(windowEnd))
        let bounds = specs.map { spec in
            BucketBounds(spec: spec, start: epochSeconds(spec.dayStart), end: epochSeconds(spec.effectiveEnd))
        }
        let timeZoneIdentifier = calendar.timeZone.identifier

        func makeResult(_ buckets: [ServiceHistoryBucket], _ availability: AvailabilityMetric) -> StatusHistoryResult {
            StatusHistoryResult(
                target: target,
                range: range,
                method: method,
                timeZoneIdentifier: timeZoneIdentifier,
                buckets: buckets,
                availability: availability
            )
        }

        if bounds.isEmpty || we <= ws {
            let availability: AvailabilityMetric
            switch method {
            case .officialReported:
                availability = officialReported ?? .unavailable(reason: .unsupported, coverageRatio: nil)
            case .incidentEstimated:
                availability = .unavailable(reason: .noData, coverageRatio: nil)
            case .localObserved:
                availability = .unavailable(reason: .noData, coverageRatio: nil)
            }
            return makeResult([], availability)
        }

        switch method {
        case .officialReported:
            return computeOfficialReported(
                target: target, range: range, bounds: bounds, timeZoneIdentifier: timeZoneIdentifier,
                officialReported: officialReported, specList: specs, makeResult: makeResult
            )
        case .incidentEstimated:
            return computeIncidentEstimated(
                target: target, range: range, windowStart: windowStart, windowEnd: windowEnd,
                ws: ws, we: we, bounds: bounds, incidents: incidents, now: now,
                makeResult: makeResult
            )
        case .localObserved:
            return computeLocalObserved(
                target: target, range: range, ws: ws, we: we, bounds: bounds,
                observations: observations, observationCadence: observationCadence,
                now: now, makeResult: makeResult
            )
        }
    }

    // MARK: officialReported

    private func computeOfficialReported(
        target: StatusTargetRef,
        range: StatusHistoryRange,
        bounds: [BucketBounds],
        timeZoneIdentifier: String,
        officialReported: AvailabilityMetric?,
        specList: [BucketSpec],
        makeResult: ([ServiceHistoryBucket], AvailabilityMetric) -> StatusHistoryResult
    ) -> StatusHistoryResult {
        // Official daily values are not invented; buckets stay uncovered/unknown gray.
        let buckets = bounds.map { bound in
            ServiceHistoryBucket(
                id: bucketID(target: target, dayStart: bound.spec.dayStart),
                dayStart: bound.spec.dayStart,
                dayEnd: bound.spec.dayEnd,
                effectiveEnd: bound.spec.effectiveEnd,
                coverageState: .uncovered,
                observedHealth: .unknown,
                sourceMethod: .officialReported,
                incidentIDs: [],
                incidentTitles: [],
                outageDurationSeconds: 0,
                degradedDurationSeconds: 0,
                maintenanceDurationSeconds: 0,
                isToday: bound.spec.isToday,
                partialOutageDurationSeconds: 0,
                informationalDurationSeconds: 0,
                observedDurationSeconds: 0
            )
        }
        let availability: AvailabilityMetric
        if let officialReported {
            switch officialReported {
            case .unavailable:
                availability = officialReported
            case let .available(_, method, _, _, _, _, windowDays, _):
                if method == .officialReported && (windowDays == 0 || windowDays == range.rawValue) {
                    availability = officialReported
                } else {
                    availability = .unavailable(reason: .unsupported, coverageRatio: nil)
                }
            }
        } else {
            availability = .unavailable(reason: .unsupported, coverageRatio: nil)
        }
        return makeResult(buckets, availability)
    }

    // MARK: incidentEstimated

    private func computeIncidentEstimated(
        target: StatusTargetRef,
        range: StatusHistoryRange,
        windowStart: Date,
        windowEnd: Date,
        ws: Int64,
        we: Int64,
        bounds: [BucketBounds],
        incidents: OfficialIncidentHistory,
        now: Date,
        makeResult: ([ServiceHistoryBucket], AvailabilityMetric) -> StatusHistoryResult
    ) -> StatusHistoryResult {
        let uncoveredBuckets = bounds.map { bound in
            ServiceHistoryBucket(
                id: bucketID(target: target, dayStart: bound.spec.dayStart),
                dayStart: bound.spec.dayStart,
                dayEnd: bound.spec.dayEnd,
                effectiveEnd: bound.spec.effectiveEnd,
                coverageState: .uncovered,
                observedHealth: .unknown,
                sourceMethod: .incidentEstimated,
                incidentIDs: [],
                incidentTitles: [],
                outageDurationSeconds: 0,
                degradedDurationSeconds: 0,
                maintenanceDurationSeconds: 0,
                isToday: bound.spec.isToday,
                partialOutageDurationSeconds: 0,
                informationalDurationSeconds: 0,
                observedDurationSeconds: 0
            )
        }
        let elapsed = we - ws
        guard let completeWindow = incidents.completeWindow,
              completeWindow.start <= windowStart,
              completeWindow.end >= windowEnd,
              elapsed > 0 else {
            return makeResult(uncoveredBuckets, .unavailable(reason: .sourceIncomplete, coverageRatio: nil))
        }

        let relevant = deduplicatedIncidents(for: target, from: incidents.incidents, now: now)
        var rawByCategory: [IncidentCategory: [Interval]] = [:]
        var incidentIntervals: [(incident: ServiceIncident, interval: Interval)] = []

        for incident in relevant {
            guard let category = incidentCategory(for: incident) else { continue }
            let startDate = incident.startedAt
            let endDate = min(incident.resolvedAt ?? now, now)
            let start = max(epochSeconds(startDate), ws)
            let end = min(epochSeconds(endDate), we)
            guard start < end else { continue }
            let interval = Interval(start: start, end: end)
            rawByCategory[category, default: []].append(interval)
            incidentIntervals.append((incident, interval))
        }

        let order: [IncidentCategory] = [.major, .partial, .degraded, .maintenance, .informational, .unknown]
        var claimed: [Interval] = []
        var exclusive: [IncidentCategory: [Interval]] = [:]
        for category in order {
            let merged = mergeIntervals(rawByCategory[category] ?? [])
            let exclusiveIntervals = subtractIntervals(merged, minus: claimed)
            exclusive[category] = exclusiveIntervals
            claimed = mergeIntervals(claimed + exclusiveIntervals)
        }

        let majorSeconds = totalLength(exclusive[.major] ?? [])
        let partialSeconds = totalLength(exclusive[.partial] ?? [])
        let degradedSeconds = totalLength(exclusive[.degraded] ?? [])
        let maintenanceSeconds = totalLength(exclusive[.maintenance] ?? [])
        let normalSeconds = elapsed - majorSeconds
        let percentage = roundedPercent(normalSeconds, elapsed)

        var buckets: [ServiceHistoryBucket] = []
        for bound in bounds {
            let major = intersectDuration(exclusive[.major] ?? [], start: bound.start, end: bound.end)
            let partial = intersectDuration(exclusive[.partial] ?? [], start: bound.start, end: bound.end)
            let degraded = intersectDuration(exclusive[.degraded] ?? [], start: bound.start, end: bound.end)
            let maintenance = intersectDuration(exclusive[.maintenance] ?? [], start: bound.start, end: bound.end)
            let informational = intersectDuration(exclusive[.informational] ?? [], start: bound.start, end: bound.end)
            let unknown = intersectDuration(exclusive[.unknown] ?? [], start: bound.start, end: bound.end)

            let health: OfficialHealthState
            if major > 0 {
                health = .majorOutage
            } else if partial > 0 {
                health = .partialOutage
            } else if degraded > 0 {
                health = .degradedPerformance
            } else if maintenance > 0 || informational > 0 {
                health = .underMaintenance
            } else if unknown > 0 {
                health = .unknown
            } else {
                health = StatusAdapterSupport.healthyState(for: target.providerID)
            }

            let overlapping = incidentIntervals.filter { $0.interval.start < bound.end && $0.interval.end > bound.start }
            var ids: [String] = []
            var titles: [String] = []
            var seen = Set<String>()
            for item in overlapping where seen.insert(item.incident.id).inserted {
                ids.append(item.incident.id)
                titles.append(item.incident.title)
            }
            let observedDuration = max(0, bound.end - bound.start)
            buckets.append(
                ServiceHistoryBucket(
                    id: bucketID(target: target, dayStart: bound.spec.dayStart),
                    dayStart: bound.spec.dayStart,
                    dayEnd: bound.spec.dayEnd,
                    effectiveEnd: bound.spec.effectiveEnd,
                    coverageState: observedDuration > 0 ? .covered : .uncovered,
                    observedHealth: observedDuration > 0 ? health : .unknown,
                    sourceMethod: .incidentEstimated,
                    incidentIDs: ids,
                    incidentTitles: titles,
                    outageDurationSeconds: Double(major),
                    degradedDurationSeconds: Double(degraded),
                    maintenanceDurationSeconds: Double(maintenance),
                    isToday: bound.spec.isToday,
                    partialOutageDurationSeconds: Double(partial),
                    informationalDurationSeconds: Double(informational),
                    observedDurationSeconds: Double(observedDuration)
                )
            )
        }

        let availability: AvailabilityMetric = .available(
            percentage: percentage,
            method: .incidentEstimated,
            coverageRatio: 1.0,
            affectedDurationSeconds: Double(majorSeconds),
            degradedDurationSeconds: Double(degradedSeconds),
            maintenanceDurationSeconds: Double(maintenanceSeconds),
            windowDays: bounds.count,
            partialOutageDurationSeconds: Double(partialSeconds)
        )
        return makeResult(buckets, availability)
    }

    // MARK: localObserved

    private func computeLocalObserved(
        target: StatusTargetRef,
        range: StatusHistoryRange,
        ws: Int64,
        we: Int64,
        bounds: [BucketBounds],
        observations: [OfficialObservationEvent],
        observationCadence: Duration,
        now: Date,
        makeResult: ([ServiceHistoryBucket], AvailabilityMetric) -> StatusHistoryResult
    ) -> StatusHistoryResult {
        let elapsed = we - ws
        let lease = leaseSeconds(from: observationCadence)

        let boundaries: [(time: Int64, reason: ObservationBoundaryReason)] = observations.compactMap { event in
            guard case let .sessionBoundary(reason) = event.kind else { return nil }
            if let provider = event.boundaryProviderID, provider != target.providerID { return nil }
            return (epochSeconds(event.timestamp), reason)
        }.sorted { $0.time < $1.time }

        struct SnapshotObservation {
            let time: Int64
            let state: OfficialHealthState?
            let lease: Int64
        }
        let snapshots: [SnapshotObservation] = observations.compactMap { event in
            guard case let .snapshot(providerID, componentStates, _) = event.kind,
                  providerID == target.providerID else { return nil }
            return SnapshotObservation(
                time: epochSeconds(event.timestamp),
                state: resolveObservedState(componentStates, for: target),
                lease: event.observationCadenceSeconds.flatMap { (1...720).contains($0) ? Int64($0) * 2 : nil } ?? lease
            )
        }.sorted { $0.time < $1.time }

        var segments: [(interval: Interval, state: OfficialHealthState)] = []
        let nowSeconds = epochSeconds(now)
        if snapshots.contains(where: { $0.lease > 0 }) {
            for (index, snapshot) in snapshots.enumerated() {
                guard snapshot.lease > 0, let rawState = snapshot.state,
                      let state = observedCategoryState(rawState) else { continue }
                let startTime = snapshot.time
                guard startTime < we else { continue }
                var nextObservationTime: Int64?
                var cursor = index + 1
                while cursor < snapshots.count {
                    if snapshots[cursor].time > startTime {
                        nextObservationTime = snapshots[cursor].time
                        break
                    }
                    cursor += 1
                }
                var boundaryCap: Int64?
                for boundary in boundaries {
                    if boundary.reason == .resume {
                        if boundary.time > startTime {
                            boundaryCap = boundary.time
                            break
                        }
                    } else if boundary.time >= startTime {
                        boundaryCap = boundary.time
                        break
                    }
                }
                var endTime = startTime + snapshot.lease
                if let nextObservationTime { endTime = min(endTime, nextObservationTime) }
                if let boundaryCap { endTime = min(endTime, boundaryCap) }
                endTime = min(endTime, min(nowSeconds, we))
                let start = max(startTime, ws)
                let end = min(endTime, we)
                guard start < end else { continue }
                segments.append((Interval(start: start, end: end), state))
            }
        }

        // Mutually exclusive priority: major > partial > degraded > maintenance > healthy states.
        let priority: [OfficialHealthState] = [
            .majorOutage, .partialOutage, .degradedPerformance, .underMaintenance,
            .noActiveIncident, .operational,
        ]
        var rawByState: [OfficialHealthState: [Interval]] = [:]
        for segment in segments {
            rawByState[segment.state, default: []].append(segment.interval)
        }
        var claimed: [Interval] = []
        var exclusive: [OfficialHealthState: [Interval]] = [:]
        for state in priority {
            let merged = mergeIntervals(rawByState[state] ?? [])
            let only = subtractIntervals(merged, minus: claimed)
            exclusive[state] = only
            claimed = mergeIntervals(claimed + only)
        }

        let covered = totalLength(claimed)
        let majorSeconds = totalLength(exclusive[.majorOutage] ?? [])
        let partialSeconds = totalLength(exclusive[.partialOutage] ?? [])
        let degradedSeconds = totalLength(exclusive[.degradedPerformance] ?? [])
        let maintenanceSeconds = totalLength(exclusive[.underMaintenance] ?? [])
        let normalSeconds = covered - majorSeconds
        let ratio: Double? = elapsed > 0 ? Double(covered) / Double(elapsed) : nil

        let availability: AvailabilityMetric
        if covered == 0 {
            availability = .unavailable(reason: .noData, coverageRatio: elapsed > 0 ? 0.0 : nil)
        } else if covered * 5 < elapsed * 4 {
            availability = .unavailable(reason: .insufficientCoverage, coverageRatio: ratio ?? 0.0)
        } else {
            availability = .available(
                percentage: roundedPercent(normalSeconds, covered),
                method: .localObserved,
                coverageRatio: ratio,
                affectedDurationSeconds: Double(majorSeconds),
                degradedDurationSeconds: Double(degradedSeconds),
                maintenanceDurationSeconds: Double(maintenanceSeconds),
                windowDays: bounds.count,
                partialOutageDurationSeconds: Double(partialSeconds)
            )
        }

        var buckets: [ServiceHistoryBucket] = []
        for bound in bounds {
            let observed = intersectDuration(claimed, start: bound.start, end: bound.end)
            let major = intersectDuration(exclusive[.majorOutage] ?? [], start: bound.start, end: bound.end)
            let partial = intersectDuration(exclusive[.partialOutage] ?? [], start: bound.start, end: bound.end)
            let degraded = intersectDuration(exclusive[.degradedPerformance] ?? [], start: bound.start, end: bound.end)
            let maintenance = intersectDuration(exclusive[.underMaintenance] ?? [], start: bound.start, end: bound.end)
            let effectiveDuration = max(0, bound.end - bound.start)

            let coverage: DayCoverageState
            if observed <= 0 {
                coverage = .uncovered
            } else if observed >= effectiveDuration {
                coverage = .covered
            } else {
                coverage = .partial
            }
            var observedHealth: OfficialHealthState = .unknown
            if observed > 0 {
                for state in priority {
                    if intersectDuration(exclusive[state] ?? [], start: bound.start, end: bound.end) > 0 {
                        observedHealth = state
                        break
                    }
                }
            }
            buckets.append(
                ServiceHistoryBucket(
                    id: bucketID(target: target, dayStart: bound.spec.dayStart),
                    dayStart: bound.spec.dayStart,
                    dayEnd: bound.spec.dayEnd,
                    effectiveEnd: bound.spec.effectiveEnd,
                    coverageState: coverage,
                    observedHealth: observedHealth,
                    sourceMethod: .localObserved,
                    incidentIDs: [],
                    incidentTitles: [],
                    outageDurationSeconds: Double(major),
                    degradedDurationSeconds: Double(degraded),
                    maintenanceDurationSeconds: Double(maintenance),
                    isToday: bound.spec.isToday,
                    partialOutageDurationSeconds: Double(partial),
                    informationalDurationSeconds: 0,
                    observedDurationSeconds: Double(observed)
                )
            )
        }
        return makeResult(buckets, availability)
    }

    // MARK: Helpers

    private func emptyResult(
        target: StatusTargetRef,
        range: StatusHistoryRange,
        method: AvailabilityMethod,
        calendar: Calendar
    ) -> StatusHistoryResult {
        StatusHistoryResult(
            target: target,
            range: range,
            method: method,
            timeZoneIdentifier: calendar.timeZone.identifier,
            buckets: [],
            availability: .unavailable(reason: .noData, coverageRatio: nil)
        )
    }

    private func bucketID(target: StatusTargetRef, dayStart: Date) -> String {
        "\(target.id):\(epochSeconds(dayStart))"
    }

    private func epochSeconds(_ date: Date) -> Int64 {
        Int64(date.timeIntervalSince1970.rounded())
    }

    private func roundedPercent(_ numerator: Int64, _ denominator: Int64) -> Double {
        guard denominator > 0 else { return 0 }
        var value = Decimal(numerator) * 100 / Decimal(denominator)
        var rounded = Decimal()
        NSDecimalRound(&rounded, &value, 2, .plain)
        let text = NSDecimalNumber(decimal: rounded).stringValue
        return Double(text) ?? NSDecimalNumber(decimal: rounded).doubleValue
    }

    private func leaseSeconds(from cadence: Duration) -> Int64 {
        let components = cadence.components
        let seconds = Double(components.seconds) + Double(components.attoseconds) / 1e18
        guard seconds > 0 else { return 0 }
        return max(0, Int64((seconds * 2).rounded()))
    }

    private func deduplicatedIncidents(for target: StatusTargetRef, from incidents: [ServiceIncident], now: Date) -> [ServiceIncident] {
        var order: [String] = []
        var byID: [String: ServiceIncident] = [:]
        func applies(_ incident: ServiceIncident) -> Bool {
            guard incident.providerID == target.providerID else { return false }
            switch target {
            case .provider:
                return true
            case let .product(_, productID):
                return incident.affectedComponentIDs.contains(productID)
            case let .component(_, _, componentID, _):
                // Component history must not inherit parent-group or sibling incidents.
                return incident.affectedComponentIDs.contains(componentID)
            }
        }
        for incident in incidents where applies(incident) {
            if let existing = byID[incident.id] {
                let existingDate = existing.updatedAt ?? existing.startedAt
                let newDate = incident.updatedAt ?? incident.startedAt
                if newDate >= existingDate {
                    byID[incident.id] = incident
                }
            } else {
                byID[incident.id] = incident
                order.append(incident.id)
            }
        }
        return order.compactMap { byID[$0] }
    }

    private func incidentCategory(for incident: ServiceIncident) -> IncidentCategory? {
        switch incident.healthImpact {
        case .majorOutage:
            return .major
        case .partialOutage:
            return .partial
        case .degradedPerformance:
            return .degraded
        case .underMaintenance:
            return incident.isInformational ? .informational : .maintenance
        case .unknown, .unavailable:
            return .unknown
        case .operational, .noActiveIncident, .unsupportedSource:
            return nil
        }
    }

    private func resolveObservedState(_ states: [String: OfficialHealthState], for target: StatusTargetRef) -> OfficialHealthState? {
        switch target {
        case let .provider(providerID):
            if let direct = states[providerID.rawValue] { return direct }
            guard !states.isEmpty else { return nil }
            let values = states.values.filter { $0 != .unsupportedSource }
            guard !values.isEmpty else { return nil }
            return StatusAdapterSupport.aggregateState(for: Array(states.values))
        case let .product(_, productID):
            return states[productID]
        case let .component(_, _, componentID, _):
            // Component observations match only their own stable component ID.
            return states[componentID]
        }
    }

    private func observedCategoryState(_ state: OfficialHealthState) -> OfficialHealthState? {
        switch state {
        case .operational, .noActiveIncident, .underMaintenance,
             .degradedPerformance, .partialOutage, .majorOutage:
            return state
        case .unknown, .unavailable, .unsupportedSource:
            return nil
        }
    }

    private func mergeIntervals(_ intervals: [Interval]) -> [Interval] {
        let filtered = intervals.filter { $0.start < $0.end }
        guard !filtered.isEmpty else { return [] }
        let sorted = filtered.sorted { lhs, rhs in
            if lhs.start != rhs.start { return lhs.start < rhs.start }
            return lhs.end > rhs.end
        }
        var merged: [Interval] = []
        for interval in sorted {
            if var last = merged.last, interval.start <= last.end {
                if interval.end > last.end {
                    last = Interval(start: last.start, end: interval.end)
                    merged[merged.count - 1] = last
                }
            } else {
                merged.append(interval)
            }
        }
        return merged
    }

    private func subtractIntervals(_ base: [Interval], minus claimed: [Interval]) -> [Interval] {
        guard !base.isEmpty else { return [] }
        guard !claimed.isEmpty else { return base }
        var result: [Interval] = []
        var claimedIndex = 0
        for interval in base {
            var cursor = interval.start
            while claimedIndex < claimed.count && claimed[claimedIndex].end <= cursor {
                claimedIndex += 1
            }
            var scan = claimedIndex
            while scan < claimed.count && claimed[scan].start < interval.end {
                let cut = claimed[scan]
                if cut.start > cursor {
                    let end = min(cut.start, interval.end)
                    if cursor < end { result.append(Interval(start: cursor, end: end)) }
                }
                cursor = max(cursor, cut.end)
                if cursor >= interval.end { break }
                scan += 1
            }
            if cursor < interval.end {
                result.append(Interval(start: cursor, end: interval.end))
            }
            claimedIndex = scan
        }
        return result
    }

    private func totalLength(_ intervals: [Interval]) -> Int64 {
        intervals.reduce(Int64(0)) { $0 + max(0, $1.end - $1.start) }
    }

    private func intersectDuration(_ intervals: [Interval], start: Int64, end: Int64) -> Int64 {
        guard start < end else { return 0 }
        var total: Int64 = 0
        for interval in intervals {
            let lower = max(interval.start, start)
            let upper = min(interval.end, end)
            if lower < upper { total += upper - lower }
        }
        return total
    }
}
