import Foundation
import PrismCore
import PrismServiceStatus

struct PrismOfficialHistory: Sendable {
    var preferred: [String: StatusHistoryResult] = [:]
    var results: [String: [AvailabilityMethod: StatusHistoryResult]] = [:]
    var incidents: [ServiceIncident] = []

    static func load(
        store: any OfficialStatusStoreProtocol, engine: StatusHistoryEngine,
        snapshots: [StatusProviderID: StatusProviderSnapshot], range: StatusHistoryRange,
        cadence: Duration, now: Date = .now, calendar: Calendar = .current
    ) async -> Self {
        let today = calendar.startOfDay(for: now)
        let days = now == today ? range.rawValue : range.rawValue - 1
        let start = calendar.date(byAdding: .day, value: -days, to: today) ?? today
        var projection = Self()
        for provider in StatusProviderID.allCases {
            guard !Task.isCancelled else { return .init() }
            let snapshot = snapshots[provider]
            let groups = snapshot?.productGroups ?? []
            let publicIncidents = (snapshot?.activeIncidents ?? []) + (snapshot?.recentResolvedIncidents ?? [])
                + (snapshot?.scheduledMaintenances ?? [])
            projection.incidents.append(contentsOf: publicIncidents.filter {
                $0.startedAt < now && ($0.resolvedAt ?? now) > start
            })
            let observations = (try? await store.observations(for: provider, from: start, to: now)) ?? []
            var targets: [(StatusTargetRef, ServiceComponent?)] = [(.provider(provider), nil)]
            for group in groups {
                targets.append((.product(providerID: provider, productID: group.id), nil))
                targets.append(contentsOf: group.components.filter(\.isLeaf).map {
                    (.component(providerID: provider, productID: group.id, componentID: $0.id), $0)
                })
            }
            for (target, component) in targets {
                guard !Task.isCancelled else { return .init() }
                let official: AvailabilityMetric? = switch range {
                case .sevenDays: nil
                case .thirtyDays: component?.uptime30d
                case .ninetyDays: component?.uptime90d
                }
                // Provider projections do not attest to a complete incident window.
                let history = OfficialIncidentHistory(incidents: publicIncidents)
                let methods = [AvailabilityMethod.officialReported, .incidentEstimated, .localObserved].map { method in
                    (method, engine.history(
                        for: target, range: range, method: method, incidents: history, observations: observations,
                        officialReported: official, observationCadence: cadence, calendar: calendar, now: now
                    ))
                }
                projection.results[target.id] = Dictionary(uniqueKeysWithValues: methods)
                projection.preferred[target.id] = methods.first {
                    $0.1.buckets.contains { $0.coverageState != .uncovered }
                }?.1 ?? methods.last?.1
            }
        }
        return projection
    }
}

/// Keep the live service usable even if the Application Support directory is unavailable.
struct TransientOfficialStatusStore: OfficialStatusStoreProtocol {
    func cachedEntry(for providerID: StatusProviderID) async throws -> OfficialStatusCacheEntry? { nil }
    func save(_ entry: OfficialStatusCacheEntry, observation: OfficialObservationEvent?) async throws {}
    func append(_ event: OfficialObservationEvent) async throws {}
    func observations(for providerID: StatusProviderID, from start: Date, to end: Date) async throws -> [OfficialObservationEvent] { [] }
    func applyRetention(_ policy: RetentionPolicy, now: Date) async throws {}
    func clear() async throws {}
}
