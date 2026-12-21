import Foundation
import PrismCore

/// The status light, panel and notifications subscribe to the same live projection.
public actor OfficialStatusService: OfficialStatusServiceProtocol {
    private static let historyInterval: TimeInterval = 6 * 60 * 60
    private static let manualInterval: TimeInterval = 3
    private static let freshnessInterval = TimeInterval(OfficialStatusContract.freshnessThreshold.components.seconds)

    private struct ProviderState {
        var entry: OfficialStatusCacheEntry?
        var nextRegular: Date = .distantPast
        var nextHistory: Date = .distantFuture
        var lastRegular: Date?
        var regularFailed = false
        var regularJitter: Double = 1
        var nextStartup = true
        var failures = 0
        var retryUntil: Date = .distantPast
        var lastManualHistory: Date?
    }

    private struct Flight {
        let id: UUID
        let purpose: StatusProviderFetchPurpose
        let task: Task<Void, Never>
    }

    private let adapters: [StatusProviderID: any StatusProviderAdapterProtocol]
    private let client: any StatusSourceHTTPClientProtocol
    private let store: any OfficialStatusStoreProtocol
    private let historyEngine: (any StatusHistoryEngineProtocol)?
    private let transport: @Sendable (StatusProviderID) async throws -> ProbeTransportRoute
    private let now: @Sendable () -> Date
    private let jitter: @Sendable () -> Double
    private var mode: OfficialStatusPollingMode
    private var stopped = false
    private var providers: [StatusProviderID: ProviderState]
    private var subscribers: [UUID: AsyncStream<[StatusProviderID: StatusProviderSnapshot]>.Continuation] = [:]
    private var loading: Task<Void, Never>?
    private var loaded = false
    private var timer: Task<Void, Never>?
    private var timerID = UUID()
    private var persistence: Task<Void, Never>?
    private var flights: [StatusProviderID: Flight] = [:]
    private var manualRefresh: Task<Void, Never>?
    private var manualHistories: [StatusProviderID: Task<Void, Never>] = [:]
    private var lastManual: Date?
    private var generation = 0
    private let logger = PrismLogger(category: .storage)

    public init(
        adapters: [any StatusProviderAdapterProtocol],
        client: any StatusSourceHTTPClientProtocol,
        store: any OfficialStatusStoreProtocol,
        historyEngine: (any StatusHistoryEngineProtocol)? = nil,
        initialMode: OfficialStatusPollingMode = .collapsed,
        transport: @escaping @Sendable (StatusProviderID) async throws -> ProbeTransportRoute,
        now: @escaping @Sendable () -> Date = { .now },
        jitter: @escaping @Sendable () -> Double = { Double.random(in: 0.9...1.1) }
    ) {
        self.adapters = Dictionary(adapters.map { ($0.providerID, $0) }, uniquingKeysWith: { first, _ in first })
        self.providers = Dictionary(adapters.map { ($0.providerID, ProviderState()) }, uniquingKeysWith: { first, _ in first })
        self.client = client
        self.store = store
        self.historyEngine = historyEngine
        self.mode = initialMode
        self.transport = transport
        self.now = now
        self.jitter = jitter
    }

    public func loadCachedSnapshots() async {
        guard !loaded, !stopped else { return }
        if let loading {
            await loading.value
            return
        }

        let ids = Array(adapters.keys)
        let store = self.store
        let loading = Task { [weak self] in
            let entries = await withTaskGroup(of: OfficialStatusCacheEntry?.self) { group in
                for id in ids {
                    group.addTask { try? await store.cachedEntry(for: id) }
                }
                var entries: [OfficialStatusCacheEntry] = []
                for await entry in group {
                    if let entry { entries.append(entry) }
                }
                return entries
            }
            await self?.didLoad(entries)
        }
        self.loading = loading
        await loading.value
    }

    private func didLoad(_ entries: [OfficialStatusCacheEntry]) {
        guard !stopped else { return }
        loaded = true
        loading = nil
        let date = now()
        for id in providers.keys {
            providers[id]?.nextHistory = date.addingTimeInterval(Self.historyInterval * jitterMultiplier())
        }
        for var entry in entries {
            entry.snapshot.freshness = freshness(of: entry.snapshot, at: date)
            if entry.snapshot.id == .googleAntigravity {
                entry.snapshot.overallStatus = .unsupportedSource
            }
            providers[entry.snapshot.id]?.entry = entry
        }
        publish()
        schedule()
    }

    public func snapshotUpdates() async -> AsyncStream<[StatusProviderID: StatusProviderSnapshot]> {
        expireSnapshots(at: now())
        let id = UUID()
        let (stream, continuation) = AsyncStream<[StatusProviderID: StatusProviderSnapshot]>
            .makeStream(bufferingPolicy: .bufferingNewest(1))
        continuation.yield(snapshots)
        guard !stopped else {
            continuation.finish()
            return stream
        }
        subscribers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeSubscriber(id) }
        }
        return stream
    }

    public func refresh(_ trigger: OfficialStatusRefreshTrigger) async {
        await loadCachedSnapshots()
        guard canPoll, !Task.isCancelled else { return }
        let date = now()
        expireSnapshots(at: date)
        switch trigger {
        case .startup:
            let ids = providers.filter { $0.value.nextStartup }.map(\.key)
            let commandGeneration = generation
            await withTaskGroup(of: Void.self) { group in
                for id in ids {
                    group.addTask { await self.refreshProvider(id, purpose: .startup, generation: commandGeneration) }
                }
            }
        case .manual:
            if let manualRefresh {
                await manualRefresh.value
                return
            }
            if let lastManual, date.timeIntervalSince(lastManual) < Self.manualInterval { return }
            lastManual = date
            let ids = Array(adapters.keys)
            let commandGeneration = generation
            let task = Task {
                await withTaskGroup(of: Void.self) { group in
                    for id in ids {
                        group.addTask { await self.refreshProvider(id, purpose: .manual, generation: commandGeneration) }
                    }
                }
            }
            manualRefresh = task
            await task.value
            manualRefresh = nil
        case let .history(id):
            if let pending = manualHistories[id] {
                await pending.value
                return
            }
            guard let state = providers[id] else { return }
            if let last = state.lastManualHistory, date.timeIntervalSince(last) < Self.manualInterval { return }
            providers[id]?.lastManualHistory = date
            let commandGeneration = generation
            let task = Task { await refreshProvider(id, purpose: .history, generation: commandGeneration) }
            manualHistories[id] = task
            await task.value
            manualHistories[id] = nil
        }
    }

    private func refreshProvider(
        _ id: StatusProviderID, purpose: StatusProviderFetchPurpose, generation commandGeneration: Int
    ) async {
        while canPoll, commandGeneration == generation, !Task.isCancelled, let active = flights[id] {
            if (active.purpose == .history) == (purpose == .history) {
                await active.task.value
                return
            }
            // History and current status share validators and a cache row. Allow
            // the active writer to finish before reading its cache for the next fetch.
            await active.task.value
        }
        guard canPoll, commandGeneration == generation, !Task.isCancelled,
              let state = providers[id], state.retryUntil <= now(),
              purpose != .startup || state.nextStartup else { return }
        let effectivePurpose = state.nextStartup && purpose != .history ? .startup : purpose
        await begin(id, purpose: effectivePurpose)?.value
    }

    public func setPollingMode(_ mode: OfficialStatusPollingMode) async {
        guard mode != self.mode, !stopped else { return }
        let wasSuspended = !canPoll
        self.mode = mode
        let date = now()
        var boundary: ObservationBoundaryReason?

        if let reason = suspensionReason {
            generation += 1
            for flight in flights.values { flight.task.cancel() }
            boundary = reason
        } else if wasSuspended {
            boundary = .resume
            for id in providers.keys {
                providers[id]?.lastRegular = nil
                providers[id]?.nextRegular = date
                if let due = providers[id]?.nextHistory, due <= date {
                    providers[id]?.nextHistory = date.addingTimeInterval(Self.historyInterval * jitterMultiplier())
                }
            }
        } else {
            recalculateRegularDeadlines()
        }

        expireSnapshots(at: date)
        let write = boundary.map { enqueueBoundary($0, at: date) }
        schedule()
        await write?.value
    }

    public func transportChanged() {
        guard !stopped else { return }
        generation += 1
        for flight in flights.values { flight.task.cancel() }
        for id in providers.keys {
            providers[id]?.nextRegular = now()
            providers[id]?.retryUntil = .distantPast
            providers[id]?.lastRegular = nil
        }
        schedule()
    }

    public func applyRetention(_ policy: RetentionPolicy) async {
        let date = now()
        await persist { try await $0.applyRetention(policy, now: date) }.value
    }

    public func clearHistory() async {
        for id in providers.keys {
            providers[id]?.entry?.snapshot.recentResolvedIncidents = []
        }
        let write = persist { try await $0.clear() }
        publish()
        await write.value
    }

    public func waitForHistoryWrites() async {
        await persistence?.value
    }

    public var observationCadence: Duration { .seconds(baseRegularInterval) }

    /// Called by the application's lifecycle owner before terminating the process.
    public func shutdown() async {
        guard !stopped else {
            await persistence?.value
            return
        }
        stopped = true
        generation += 1
        loading?.cancel()
        timer?.cancel()
        for flight in flights.values { flight.task.cancel() }
        for continuation in subscribers.values { continuation.finish() }
        subscribers.removeAll()
        await enqueueBoundary(.appExit, at: now()).value
    }

    /// Completeness and published percentages originate with the caller's source
    /// metadata. They cannot be inferred from a truncated incident list.
    public func history(
        for target: StatusTargetRef,
        range: StatusHistoryRange,
        method: AvailabilityMethod,
        completeWindow: DateInterval? = nil,
        officialReported: AvailabilityMetric? = nil,
        calendar: Calendar = .current
    ) async throws -> StatusHistoryResult? {
        guard let historyEngine else { return nil }
        await loadCachedSnapshots()
        let date = now()
        let snapshot = providers[target.providerID]?.entry?.snapshot
        let incidents = (snapshot?.activeIncidents ?? []) + (snapshot?.recentResolvedIncidents ?? [])
            + (snapshot?.scheduledMaintenances ?? [])
        let startOfToday = calendar.startOfDay(for: date)
        let completedDays = date == startOfToday ? range.rawValue : range.rawValue - 1
        let start = calendar.date(byAdding: .day, value: -completedDays, to: startOfToday) ?? startOfToday
        let observations = method == .localObserved
            ? try await store.observations(for: target.providerID, from: start, to: date) : []
        return historyEngine.history(
            for: target, range: range, method: method,
            incidents: OfficialIncidentHistory(incidents: incidents, completeWindow: completeWindow),
            observations: observations, officialReported: officialReported,
            observationCadence: .seconds(regularInterval(for: target.providerID)), calendar: calendar, now: date
        )
    }

    private var suspensionReason: ObservationBoundaryReason? {
        switch mode {
        case .paused: .pause
        case .sleeping: .sleep
        case .offline: .offline
        case .expanded, .collapsed, .energySaving: nil
        }
    }

    private var canPoll: Bool { !stopped && suspensionReason == nil }

    private var baseRegularInterval: TimeInterval {
        if mode == .energySaving { return 720 }
        return mode == .expanded ? 120 : 300
    }

    /// Polling cadence is decided per provider: only a provider with its own
    /// active official incidents escalates to 60s.
    private func regularInterval(for snapshot: StatusProviderSnapshot?) -> TimeInterval {
        if mode == .energySaving { return 720 }
        if let snapshot, snapshot.freshness == .fresh, !snapshot.activeIncidents.isEmpty {
            // A collapsed panel does not need 60s polling once every active
            // incident has entered the long recovery-monitoring phase.
            if mode == .collapsed,
               snapshot.activeIncidents.allSatisfy({ $0.lifecycleStage == .monitoring }) {
                return 120
            }
            return 60
        }
        return mode == .expanded ? 120 : 300
    }

    private func regularInterval(for id: StatusProviderID) -> TimeInterval {
        regularInterval(for: providers[id]?.entry?.snapshot)
    }

    private func jitterMultiplier() -> Double {
        let multiplier = jitter()
        return multiplier.isFinite ? min(1.1, max(0.9, multiplier)) : 1
    }

    private func recalculateRegularDeadlines() {
        for id in providers.keys {
            if let state = providers[id], let last = state.lastRegular {
                let interval = regularInterval(for: id)
                providers[id]?.nextRegular = state.regularFailed
                    ? max(last, state.retryUntil) : last.addingTimeInterval(interval * state.regularJitter)
            }
        }
    }

    private func schedule() {
        timer?.cancel()
        timer = nil
        timerID = UUID()
        guard loaded, !stopped else { return }

        var deadlines = providers.values.compactMap { state -> Date? in
            guard let snapshot = state.entry?.snapshot, snapshot.freshness == .fresh else { return nil }
            return snapshot.lastValidatedAt?.addingTimeInterval(Self.freshnessInterval + 0.001)
        }
        if canPoll {
            for (id, state) in providers where flights[id] == nil {
                deadlines.append(max(state.retryUntil, min(state.nextRegular, state.nextHistory)))
            }
        }
        guard let due = deadlines.min() else { return }
        let id = timerID
        // Long Retry-After dates are preserved, but the timer reevaluates daily.
        let delay = min(86_400, max(0, due.timeIntervalSince(now())))
        timer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            await self?.wake(id)
        }
    }

    private func wake(_ id: UUID) {
        guard id == timerID, !stopped else { return }
        let date = now()
        expireSnapshots(at: date)
        if canPoll {
            for (id, state) in providers where flights[id] == nil && state.retryUntil <= date {
                if state.nextRegular <= date {
                    _ = begin(id, purpose: state.nextStartup ? .startup : .routine)
                } else if state.nextHistory <= date {
                    _ = begin(id, purpose: .history)
                }
            }
        }
        schedule()
    }

    private func begin(_ id: StatusProviderID, purpose: StatusProviderFetchPurpose) -> Task<Void, Never>? {
        guard flights[id] == nil, let adapter = adapters[id], let state = providers[id] else { return nil }
        let flightID = UUID()
        let generation = self.generation
        let attempt = now()
        let client = RateLimitReportingClient(client: self.client)
        let transport = self.transport
        let task = Task { [weak self] in
            let result: Result<OfficialStatusCacheEntry, any Error>
            do {
                try Task.checkCancellation()
                let route = try await transport(id)
                try Task.checkCancellation()
                let entry = try await adapter.fetch(
                    purpose: purpose, cached: state.entry, client: client, transport: route, now: attempt
                )
                try Task.checkCancellation()
                guard entry.snapshot.id == id else { throw URLError(.badServerResponse) }
                result = .success(entry)
            } catch {
                result = .failure(error)
            }
            let retryAfter = await client.retryAfter
            await self?.finish(id, flightID: flightID, generation: generation, attempt: attempt,
                               result: result, retryAfter: retryAfter)
        }
        flights[id] = Flight(id: flightID, purpose: purpose, task: task)
        return task
    }

    private func finish(
        _ id: StatusProviderID, flightID: UUID, generation: Int, attempt: Date,
        result: Result<OfficialStatusCacheEntry, any Error>, retryAfter: Date?
    ) async {
        guard let flight = flights[id], flight.id == flightID, var state = providers[id] else { return }
        flights[id] = nil
        guard generation == self.generation, canPoll, !Task.isCancelled else {
            schedule()
            return
        }

        let date = now()
        let isHistory = flight.purpose == .history
        let cached = state.entry
        let write: Task<Void, Never>?
        switch result {
        case var .success(entry):
            entry.snapshot.lastAttemptAt = attempt
            let validatedCurrent = !isHistory || entry.snapshot.lastValidatedAt != cached?.snapshot.lastValidatedAt
            if validatedCurrent {
                entry.snapshot.lastValidatedAt = entry.snapshot.lastValidatedAt ?? attempt
                entry.snapshot.lastFailureSummary = nil
                entry.snapshot.freshness = .fresh
            } else if let cached, let failure = cached.snapshot.lastFailureSummary {
                entry.snapshot.lastAttemptAt = cached.snapshot.lastAttemptAt
                entry.snapshot.lastFailureSummary = failure
                entry.snapshot.freshness = cached.snapshot.freshness
            }
            entry.snapshot.freshness = freshness(of: entry.snapshot, at: date)
            state.entry = entry
            state.failures = 0
            state.retryUntil = retryAfter ?? .distantPast
            let observation = validatedCurrent
                ? Self.observation(for: entry.snapshot, cadence: regularInterval(for: entry.snapshot)) : nil
            write = persist { [entry] in try await $0.save(entry, observation: observation) }
        case let .failure(error):
            var entry = cached ?? OfficialStatusCacheEntry(snapshot: StatusProviderSnapshot(
                id: id, displayName: id.displayName, officialURL: id.officialURL,
                statusSource: .unsupported, sourceConfidence: .unsupported,
                overallStatus: id == .googleAntigravity ? .unsupportedSource : .unknown, freshness: .neverFetched
            ))
            entry.snapshot.lastAttemptAt = attempt
            entry.snapshot.lastFailureSummary = Self.failureSummary(error)
            entry.snapshot.freshness = (error as? URLError)?.code == .notConnectedToInternet ? .cachedOffline : .stale
            state.entry = entry

            state.failures = min(6, state.failures + 1)
            let delay = min(900, 30 * pow(2, Double(state.failures - 1))) * jitterMultiplier()
            state.retryUntil = date.addingTimeInterval(delay)
            if case let StatusSourceHTTPError.httpStatus(_, adapterRetryAfter) = error, let adapterRetryAfter {
                state.retryUntil = max(state.retryUntil, adapterRetryAfter)
            }
            if let retryAfter { state.retryUntil = max(state.retryUntil, retryAfter) }
            let boundary = OfficialObservationEvent(timestamp: date, kind: .sessionBoundary(reason: .sourceError),
                                                    boundaryProviderID: id)
            write = persist { [entry] in try await $0.save(entry, observation: boundary) }
        }

        if isHistory {
            state.nextHistory = state.failures > 0
                ? state.retryUntil : date.addingTimeInterval(Self.historyInterval * jitterMultiplier())
        } else {
            state.nextStartup = false
            state.lastRegular = date
            state.regularFailed = state.failures > 0
            state.regularJitter = jitterMultiplier()
        }
        providers[id] = state
        recalculateRegularDeadlines()
        publish()
        schedule()
        await write?.value
    }

    private static func observation(for snapshot: StatusProviderSnapshot, cadence: TimeInterval) -> OfficialObservationEvent? {
        guard let date = snapshot.lastValidatedAt, snapshot.freshness == .fresh,
              snapshot.statusSource != .unsupported else { return nil }
        // The personal Antigravity provider key never carries enterprise or
        // dependency status; those remain on their own group and component keys.
        let topLevel = snapshot.id == .googleAntigravity ? .unsupportedSource : snapshot.overallStatus
        var states = [snapshot.id.rawValue: topLevel]
        for group in snapshot.productGroups {
            states[group.id] = group.aggregateStatus
            for component in group.components where component.isLeaf {
                states[component.id] = component.currentStatus
            }
        }
        return OfficialObservationEvent(
            timestamp: date, kind: .snapshot(providerID: snapshot.id, componentStates: states, sourceKind: snapshot.statusSource),
            observationCadenceSeconds: Int(cadence)
        )
    }

    private static func failureSummary(_ error: any Error) -> String {
        switch error {
        case let StatusSourceHTTPError.httpStatus(status, _): "官方状态源返回 HTTP \(status)"
        case StatusSourceHTTPError.unsafeURL: "官方状态地址未通过校验"
        case StatusSourceHTTPError.unexpectedContentType: "官方状态源返回了非预期的内容类型"
        case StatusSourceHTTPError.payloadTooLarge: "官方状态响应超过大小上限"
        default: "暂时无法更新官方状态"
        }
    }

    private func freshness(of snapshot: StatusProviderSnapshot, at date: Date) -> StatusFreshness {
        if mode == .offline { return .cachedOffline }
        guard let validatedAt = snapshot.lastValidatedAt else {
            return snapshot.lastFailureSummary == nil ? .neverFetched : snapshot.freshness
        }
        if snapshot.lastFailureSummary != nil {
            return snapshot.freshness == .cachedOffline ? .cachedOffline : .stale
        }
        guard canPoll, date.timeIntervalSince(validatedAt) <= Self.freshnessInterval else { return .stale }
        return snapshot.freshness == .fresh ? .fresh : .stale
    }

    private func expireSnapshots(at date: Date) {
        let previousIntervals = Dictionary(uniqueKeysWithValues: providers.map { id, state in
            (id, regularInterval(for: state.entry?.snapshot))
        })
        var changed = false
        for (id, state) in providers {
            guard var snapshot = state.entry?.snapshot else { continue }
            let evaluated = freshness(of: snapshot, at: date)
            if evaluated != snapshot.freshness {
                snapshot.freshness = evaluated
                providers[id]?.entry?.snapshot = snapshot
                changed = true
            }
        }
        if providers.contains(where: { id, state in
            regularInterval(for: state.entry?.snapshot) != previousIntervals[id]
        }) { recalculateRegularDeadlines() }
        if changed { publish() }
    }

    private var snapshots: [StatusProviderID: StatusProviderSnapshot] {
        providers.compactMapValues { $0.entry?.snapshot }
    }

    private func publish() {
        let snapshots = self.snapshots
        for continuation in subscribers.values { continuation.yield(snapshots) }
    }

    private func removeSubscriber(_ id: UUID) {
        subscribers[id] = nil
    }

    private func enqueueBoundary(_ reason: ObservationBoundaryReason, at date: Date) -> Task<Void, Never> {
        let event = OfficialObservationEvent(timestamp: date, kind: .sessionBoundary(reason: reason))
        return persist { try await $0.append(event) }
    }

    private func persist(
        _ operation: @escaping @Sendable (any OfficialStatusStoreProtocol) async throws -> Void
    ) -> Task<Void, Never> {
        let previous = persistence
        let store = self.store
        let logger = self.logger
        let task = Task {
            await previous?.value
            do { try await operation(store) } catch {
                logger.warning("Unable to write official status history")
            }
        }
        persistence = task
        return task
    }
}

/// A provider can validate its main status while an optional resource is rate
/// limited. Preserve the source's cooldown even when the adapter returns data.
private actor RateLimitReportingClient: StatusSourceHTTPClientProtocol {
    let client: any StatusSourceHTTPClientProtocol
    private(set) var retryAfter: Date?

    init(client: any StatusSourceHTTPClientProtocol) { self.client = client }

    func fetch(
        _ url: URL, providerID: StatusProviderID, resource: StatusSourceResourceKind,
        conditionalHeaders: StatusConditionalHeaders?, transport: ProbeTransportRoute
    ) async throws -> StatusSourceHTTPResponse {
        do {
            try Task.checkCancellation()
            return try await client.fetch(url, providerID: providerID, resource: resource,
                                          conditionalHeaders: conditionalHeaders, transport: transport)
        } catch let error as StatusSourceHTTPError {
            if case let .httpStatus(_, retryAfter?) = error {
                self.retryAfter = max(self.retryAfter ?? .distantPast, retryAfter)
            }
            throw error
        }
    }
}
