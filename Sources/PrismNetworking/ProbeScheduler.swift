import Foundation
import PrismCore

public actor ProbeScheduler {
    public struct Job: Sendable {
        public let endpoint: ProbeEndpoint
        public let transport: ProbeTransportRoute
        public let route: ResolvedRoute
        public let connectionMode: ProbeConnectionMode
        public let interval: Duration
        public let timeout: Duration

        public init(endpoint: ProbeEndpoint, transport: ProbeTransportRoute, route: ResolvedRoute,
                    connectionMode: ProbeConnectionMode = .periodicDefault,
                    interval: Duration = .seconds(60), timeout: Duration = .seconds(8)) {
            self.endpoint = endpoint
            self.transport = transport
            self.route = route
            self.connectionMode = connectionMode
            self.interval = max(.milliseconds(100), interval)
            self.timeout = timeout
        }
    }

    private struct Key: Hashable {
        let service: ServiceID
        let endpoint: String
    }

    private struct Flight {
        let id: UUID
        let job: Job
        let task: Task<Void, Never>
        var cancellation: ProbeCancellationReason?
    }

    private struct Cooldown {
        let until: ContinuousClock.Instant
        let seconds: Double
    }

    public nonisolated let samples: AsyncStream<ProbeSample>
    private let continuation: AsyncStream<ProbeSample>.Continuation
    private let engine: any ProbeEngineProtocol
    private let capacity: Int
    private var jobs: [Key: Job] = [:]
    private var due: [Key: ContinuousClock.Instant] = [:]
    /// Jobs that have not produced their first sample on the current route yet.
    /// Their first launch uses a much shorter stagger so a cold start or a node
    /// switch establishes four initial readings within a few seconds instead of
    /// waiting a full `interval / count` cadence.
    private var coldStartKeys = Set<Key>()
    private var manualCycle = Set<Key>()
    private var flights: [ServiceID: Flight] = [:]
    private var cooldowns: [ServiceID: Cooldown] = [:]
    private var dispatchTimer: Task<Void, Never>?
    private var timerID: UUID?
    private var path: NetworkPathState?
    private var pathRefreshID: UUID?
    private var routeUpdateID: UUID?
    private var isPaused = false
    private var isSleeping = false
    private var isStopped = false
    private var nextStart = ContinuousClock.now
    private var lastStart: ContinuousClock.Instant?

    public init(engine: any ProbeEngineProtocol, maxConcurrentProbes: Int = 2) {
        self.engine = engine
        capacity = max(1, maxConcurrentProbes)
        (samples, continuation) = AsyncStream<ProbeSample>.makeStream(bufferingPolicy: .bufferingNewest(256))
    }

    deinit {
        dispatchTimer?.cancel()
        for flight in flights.values { flight.task.cancel() }
        continuation.finish()
    }

    /// Replace the periodic jobs. A changed epoch invalidates the old engine
    /// connections before the new routes can launch.
    public func replaceJobs(_ replacements: [Job]) async {
        guard !isStopped else { return }
        let update = UUID()
        routeUpdateID = update
        let previous = jobs
        let previousSpacing = spacing
        var replacementJobs: [Key: Job] = [:]
        for job in replacements {
            let key = Key(service: job.endpoint.serviceID, endpoint: job.endpoint.id)
            replacementJobs[key] = job
        }
        jobs = replacementJobs
        if let lastStart, spacing != previousSpacing {
            nextStart = lastStart.advanced(by: spacing)
        }
        due = due.filter { replacementJobs[$0.key] != nil }
        coldStartKeys.formIntersection(replacementJobs.keys)
        manualCycle.formIntersection(replacementJobs.keys)
        var reset = Set<Key>()
        var invalidated: [ServiceID: Set<RouteEpochID>] = [:]
        for (key, old) in previous {
            guard let replacement = jobs[key], Self.sameRouteAndRequest(old, replacement) else {
                invalidated[key.service, default: []].insert(old.route.routeEpochID)
                reset.insert(key)
                continue
            }
            if old.interval != replacement.interval, let oldDue = due[key] {
                due[key] = max(.now, oldDue.advanced(by: replacement.interval - old.interval))
            }
        }
        for (service, epochs) in invalidated where flights[service].map({ epochs.contains($0.job.route.routeEpochID) }) == true {
            cancelAndDetachFlight(service)
        }
        for (service, epochs) in invalidated {
            for epoch in epochs { await engine.invalidateConnections(for: service, routeEpochID: epoch) }
        }
        guard routeUpdateID == update else { return }
        routeUpdateID = nil
        let immediateKeys = Set(jobs.keys.filter { due[$0] == nil }).union(reset).intersection(jobs.keys)
        if !immediateKeys.isEmpty { nextStart = min(nextStart, .now) }
        stagger(keys: immediateKeys, coldStart: true)
        dispatch()
    }

    /// Drop only the jobs and connections that still belong to the old epoch.
    public func invalidateRoute(for service: ServiceID, epoch: RouteEpochID) async {
        for key in Array(jobs.keys) where key.service == service && jobs[key]?.route.routeEpochID == epoch {
            jobs[key] = nil
            due[key] = nil
            coldStartKeys.remove(key)
            manualCycle.remove(key)
        }
        if flights[service]?.job.route.routeEpochID == epoch {
            cancelAndDetachFlight(service)
        }
        await engine.invalidateConnections(for: service, routeEpochID: epoch)
        dispatch()
    }

    /// Start a new cycle immediately for every idle job, honouring concurrency
    /// and 429 backoff. Returns the services that were actually kicked so the
    /// caller can show a "refreshing" state only for them (in-flight jobs are
    /// already probing and cooling-down jobs must not be hammered).
    @discardableResult
    public func refreshNow() -> Set<ServiceID> {
        guard !isPaused, !isSleeping, path?.isOnline != false else { return [] }
        let now = ContinuousClock.now
        nextStart = now
        manualCycle = Set(jobs.keys.filter {
            flights[$0.service] == nil && (cooldowns[$0.service]?.until ?? now) <= now
        })
        let kicked = Set(manualCycle.map(\.service))
        for key in manualCycle { due[key] = now }
        dispatch()
        return kicked
    }

    /// Consume NetworkPathObserver.updates and supply the route-refresh callback
    /// from the application. New jobs wait while the callback is in progress.
    public func updateNetworkPath(_ state: NetworkPathState,
                                  refreshRoutes: @Sendable () async -> Void = {}) async {
        let previous = path
        path = state
        if !state.isOnline {
            pathRefreshID = nil
            await interrupt(.localOffline)
            dispatch()
            return
        }
        let changed = previous.map {
            !$0.isOnline || $0.interfaces != state.interfaces || $0.supportsIPv4 != state.supportsIPv4
                || $0.supportsIPv6 != state.supportsIPv6
        } ?? false
        if changed {
            let refresh = UUID()
            pathRefreshID = refresh
            await interrupt(.routeSwitchCancelled)
            guard pathRefreshID == refresh else { return }
            await refreshRoutes()
            guard pathRefreshID == refresh else { return }
            pathRefreshID = nil
            stagger(keys: Set(jobs.keys), startingAfter: .seconds(1), coldStart: true)
        }
        dispatch()
    }

    public func setPaused(_ paused: Bool) async {
        guard paused != isPaused else { return }
        isPaused = paused
        if paused { await interrupt(.userCancelled) }
        else { stagger(keys: Set(jobs.keys), coldStart: true) }
        dispatch()
    }

    /// Wire to NSWorkspace sleep/wake notifications in the application.
    public func setSleeping(_ sleeping: Bool) async {
        guard sleeping != isSleeping else { return }
        isSleeping = sleeping
        if sleeping { await interrupt(.systemSleeping) }
        else { stagger(keys: Set(jobs.keys), startingAfter: .seconds(4), coldStart: true) }
        dispatch()
    }

    public func stop() async {
        isStopped = true
        await interrupt(.userCancelled)
        dispatch()
        continuation.finish()
    }

    public func cooldownRemaining(for service: ServiceID) -> Duration? {
        guard let cooldown = cooldowns[service], cooldown.until > .now else { return nil }
        return ContinuousClock.now.duration(to: cooldown.until)
    }

    static func backoffSeconds(interval: Duration, previous: Double?, retryAfter: Double?) -> Double {
        let minimum = max(interval.milliseconds / 1_000, previous ?? 0) * 2
        return min(900, max(minimum, retryAfter ?? 0))
    }

    private static func sameRouteAndRequest(_ lhs: Job, _ rhs: Job) -> Bool {
        lhs.route.routeEpochID == rhs.route.routeEpochID && lhs.route.pathID == rhs.route.pathID
            && lhs.transport == rhs.transport && lhs.endpoint == rhs.endpoint && lhs.connectionMode == rhs.connectionMode
    }

    private func interrupt(_ reason: ProbeCancellationReason) async {
        manualCycle.removeAll()
        for service in Array(flights.keys) { cancelFlight(service, reason) }
        if let engine = engine as? PrismProbeEngine { await engine.cancelProbes(reason: reason) }
    }

    /// Route changes detach the old generation immediately: the new node can
    /// launch without waiting for a cancelled probe to unwind, and any late
    /// result from the old flight is dropped because its id no longer matches.
    private func cancelAndDetachFlight(_ service: ServiceID) {
        guard let flight = flights.removeValue(forKey: service) else { return }
        flight.task.cancel()
    }

    private func cancelFlight(_ service: ServiceID, _ reason: ProbeCancellationReason) {
        guard let flight = flights[service], flight.cancellation == nil else { return }
        flights[service]?.cancellation = reason
        flight.task.cancel()
    }

    private func stagger(keys: Set<Key>, startingAfter delay: Duration = .zero, coldStart: Bool = false) {
        let now = ContinuousClock.now
        let fixedStep = coldStart ? firstRoundSpacing : nil
        for (index, key) in sorted(keys).enumerated() {
            if coldStart { coldStartKeys.insert(key) }
            due[key] = now.advanced(by: delay + (fixedStep ?? jittered(spacing)) * index)
        }
    }

    /// Short first-round cadence, capped by the normal low-power spacing so a
    /// test or a very fast configuration never becomes slower than before.
    private var firstRoundSpacing: Duration {
        let normal = spacing
        let target = Duration.milliseconds(600)
        return normal < target ? normal : target
    }

    private var spacing: Duration {
        let interval = jobs.values.map(\.interval).min() ?? .seconds(60)
        return max(.milliseconds(10), interval / max(1, jobs.count))
    }

    private func jittered(_ interval: Duration) -> Duration {
        .seconds(interval.milliseconds / 1_000 * .random(in: 0.9...1.1))
    }

    private func sorted(_ keys: some Sequence<Key>) -> [Key] {
        let order = ServiceID.allCases
        return keys.sorted {
            if $0.service == $1.service { return $0.endpoint < $1.endpoint }
            return order.firstIndex(of: $0.service)! < order.firstIndex(of: $1.service)!
        }
    }

    private func launchTime(_ key: Key) -> ContinuousClock.Instant {
        let planned = due[key] ?? .now
        return max(nextStart, planned, cooldowns[key.service]?.until ?? planned)
    }

    private func dispatch() {
        dispatchTimer?.cancel()
        dispatchTimer = nil
        timerID = nil
        guard !isStopped, !isPaused, !isSleeping, path?.isOnline != false,
              pathRefreshID == nil, routeUpdateID == nil, flights.count < capacity
        else { return }
        let available = sorted(jobs.keys).filter { flights[$0.service] == nil }
        guard let key = available.min(by: { launchTime($0) < launchTime($1) }), let job = jobs[key] else { return }
        let now = ContinuousClock.now
        let launch = launchTime(key)
        if launch > now {
            let id = UUID()
            timerID = id
            dispatchTimer = Task { [weak self] in
                do {
                    try await ContinuousClock().sleep(until: launch)
                    await self?.timerFired(id)
                } catch {}
            }
            return
        }
        let delay: Duration
        if coldStartKeys.remove(key) != nil {
            delay = firstRoundSpacing
        } else if manualCycle.remove(key) != nil {
            // An explicit refresh launches as soon as a slot frees up (the
            // capacity cap still bounds concurrency); no extra stagger.
            delay = .zero
        } else {
            delay = spacing
        }
        nextStart = now.advanced(by: jittered(delay))
        due[key] = now.advanced(by: jittered(job.interval))
        let id = UUID()
        lastStart = now
        let task = Task { [weak self, engine] in
            let result = await engine.probe(endpoint: job.endpoint, transport: job.transport, route: job.route,
                                            connectionMode: job.connectionMode, timeout: job.timeout)
            await self?.completed(result, key: key, id: id)
        }
        flights[key.service] = .init(id: id, job: job, task: task)
        dispatch()
    }

    private func timerFired(_ id: UUID) {
        if id == timerID { dispatch() }
    }

    private func completed(_ result: ProbeSample, key: Key, id: UUID) {
        guard let flight = flights[key.service], flight.id == id else { return }
        flights[key.service] = nil
        if let reason = flight.cancellation {
            continuation.yield(ProbeSample(id: result.id, timestamp: result.timestamp,
                                           serviceID: result.serviceID, endpointID: result.endpointID,
                                           endpointRole: result.endpointRole, routeEpochID: flight.job.route.routeEpochID,
                                           pathID: flight.job.route.pathID,
                                           displayNodeName: PrivacySanitizer.redact(flight.job.route.displayNodeName),
                                           evidenceLevel: flight.job.route.evidenceLevel, category: reason.category,
                                           timing: .init(), connectionMode: result.connectionMode))
        } else {
            if result.category == .rateLimited429 {
                let backoff = Self.backoffSeconds(interval: flight.job.interval, previous: cooldowns[key.service]?.seconds,
                                                  retryAfter: result.retryAfterSeconds)
                cooldowns[key.service] = .init(until: ContinuousClock.now.advanced(by: .seconds(backoff)), seconds: backoff)
            } else if result.category.countsAsSuccess {
                cooldowns[key.service] = nil
            }
            continuation.yield(result)
        }
        dispatch()
    }
}
