import Foundation
import Network
import PrismCore

public enum ProbeCancellationReason: Sendable {
    case userCancelled, systemSleeping, routeSwitchCancelled, localOffline

    var category: ProbeOutcomeCategory {
        switch self {
        case .userCancelled: .userCancelled
        case .systemSleeping: .systemSleeping
        case .routeSwitchCancelled: .routeSwitchCancelled
        case .localOffline: .localOffline
        }
    }
}

/// One application-level HTTP/1.1 exchange at a time on each pooled tunnel.
public actor PrismProbeEngine: ProbeEngineProtocol {
    private struct PoolKey: Equatable {
        let endpointID: String
        let epoch: RouteEpochID
        let pathID: String
        let url: URL
        let transport: ProbeTransportRoute
    }

    private struct IdleTunnel {
        let key: PoolKey
        let connection: ProbeConnection
        let expiry: Task<Void, Never>
    }

    private struct ActiveProbe {
        let service: ServiceID
        let epoch: RouteEpochID
        let task: Task<ProbeSample, Never>
        var connection: ProbeConnection?
        var stop: ProbeOutcomeCategory?
    }

    private struct PoolWaiter {
        let id: UUID
        let continuation: CheckedContinuation<Bool, Never>
    }

    private struct Measurement {
        var route: ResolvedRoute
        var status: Int?
        var retryAfter: TimeInterval?
        var finishedAt: ContinuousClock.Instant?
        var ttfb: Double?
        var tcp: Double?
        var tls: Double?
        var dns: Double?
        var reused = false
        var ready = false
    }

    private let inspector: (any ProxyInspectorProtocol)?
    private let idleTimeout: Duration
    private let anchorOverride: [Data]?
    private var active: [UUID: ActiveProbe] = [:]
    private var idle: [ServiceID: IdleTunnel] = [:]
    private var poolOwners: [ServiceID: UUID] = [:]
    private var poolWaiters: [ServiceID: [PoolWaiter]] = [:]

    public init(inspector: (any ProxyInspectorProtocol)? = nil, keepAliveIdleTimeout: Duration = .seconds(20)) {
        self.inspector = inspector
        self.idleTimeout = max(.zero, keepAliveIdleTimeout)
        self.anchorOverride = nil
    }

    // The loopback fixture uses an ephemeral CA, without installing it in Keychain.
    init(testAnchors: [Data], inspector: (any ProxyInspectorProtocol)? = nil,
         keepAliveIdleTimeout: Duration = .seconds(20)) {
        self.inspector = inspector
        self.idleTimeout = max(.zero, keepAliveIdleTimeout)
        self.anchorOverride = testAnchors
    }

    deinit {
        for tunnel in idle.values {
            tunnel.expiry.cancel()
            tunnel.connection.cancel()
        }
    }

    public func probe(endpoint: ProbeEndpoint, transport: ProbeTransportRoute, route: ResolvedRoute,
                      connectionMode: ProbeConnectionMode, timeout: Duration) async -> ProbeSample {
        let id = UUID()
        let started = ContinuousClock.now
        let timestamp = Date.now
        let deadline = started.advanced(by: max(.zero, timeout))
        let worker = Task {
            await run(id: id, endpoint: endpoint, transport: transport, route: route, mode: connectionMode,
                      started: started, timestamp: timestamp, deadline: deadline)
        }
        active[id] = .init(service: endpoint.serviceID, epoch: route.routeEpochID, task: worker)
        if Task.isCancelled { stop(id, category: .userCancelled) }
        let watchdog = Task {
            do {
                try await ContinuousClock().sleep(until: deadline)
                stop(id, category: .timeout)
            } catch {}
        }
        defer {
            watchdog.cancel()
            active[id] = nil
        }
        return await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            Task { await self.stop(id, category: .userCancelled) }
        }
    }

    public func invalidateConnections(for serviceID: ServiceID, routeEpochID: RouteEpochID) {
        if idle[serviceID]?.key.epoch == routeEpochID { closeIdle(for: serviceID) }
        let matching = active.filter { $0.value.service == serviceID && $0.value.epoch == routeEpochID }
        for id in matching.keys { stop(id, category: .routeSwitchCancelled) }
    }

    /// Call for a path-wide interruption or an explicit pause.
    public func cancelProbes(reason: ProbeCancellationReason) {
        for service in Array(idle.keys) { closeIdle(for: service) }
        for id in Array(active.keys) { stop(id, category: reason.category) }
    }

    private func stop(_ id: UUID, category: ProbeOutcomeCategory) {
        guard let probe = active[id], probe.stop == nil || probe.stop == .timeout && category != .timeout else { return }
        active[id]?.stop = category
        probe.connection?.cancel()
        probe.task.cancel()
        if let index = poolWaiters[probe.service]?.firstIndex(where: { $0.id == id }),
           let waiter = poolWaiters[probe.service]?.remove(at: index) {
            waiter.continuation.resume(returning: false)
        }
    }

    private func acquirePool(for service: ServiceID, id: UUID) async -> Bool {
        guard !Task.isCancelled else { return false }
        if poolOwners[service] == nil {
            poolOwners[service] = id
            return true
        }
        return await withCheckedContinuation { continuation in
            poolWaiters[service, default: []].append(.init(id: id, continuation: continuation))
        }
    }

    private func releasePool(for service: ServiceID) {
        guard var queue = poolWaiters.removeValue(forKey: service), !queue.isEmpty else {
            poolOwners[service] = nil
            return
        }
        let first = queue.removeFirst()
        if !queue.isEmpty { poolWaiters[service] = queue }
        poolOwners[service] = first.id
        first.continuation.resume(returning: true)
    }

    private func closeIdle(for service: ServiceID) {
        guard let tunnel = idle.removeValue(forKey: service) else { return }
        tunnel.expiry.cancel()
        tunnel.connection.cancel()
    }

    private func takeIdle(for service: ServiceID, key: PoolKey) -> ProbeConnection? {
        guard let tunnel = idle.removeValue(forKey: service) else { return nil }
        tunnel.expiry.cancel()
        guard tunnel.key == key, tunnel.connection.isReady else {
            tunnel.connection.cancel()
            return nil
        }
        return tunnel.connection
    }

    private func returnToPool(_ connection: ProbeConnection, service: ServiceID, key: PoolKey) {
        let expiry = Task { [weak self, idleTimeout] in
            do {
                try await Task.sleep(for: idleTimeout)
                await self?.expire(connection, for: service)
            } catch {}
        }
        idle[service] = .init(key: key, connection: connection, expiry: expiry)
    }

    private func expire(_ connection: ProbeConnection, for service: ServiceID) {
        if idle[service]?.connection === connection { closeIdle(for: service) }
    }

    private func run(id: UUID, endpoint: ProbeEndpoint, transport: ProbeTransportRoute, route: ResolvedRoute,
                     mode: ProbeConnectionMode, started: ContinuousClock.Instant, timestamp: Date,
                     deadline: ContinuousClock.Instant) async -> ProbeSample {
        let service = endpoint.serviceID
        let pooled = mode == .keepAlivePool
        var measurement = Measurement(route: route)
        let ownsPool = pooled ? await acquirePool(for: service, id: id) : false
        defer {
            active[id]?.connection?.cancel()
            active[id]?.connection = nil
            if ownsPool { releasePool(for: service) }
        }
        var category: ProbeOutcomeCategory
        do {
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else {
                return sample(endpoint, mode, transport, timestamp, started, measurement, .timeout)
            }
            let target = try ProbeTarget(endpoint.url)
            let key = PoolKey(endpointID: endpoint.id, epoch: route.routeEpochID, pathID: route.pathID,
                              url: endpoint.url, transport: transport)
            if pooled, let connection = takeIdle(for: service, key: key) {
                active[id]?.connection = connection
                measurement.reused = true
                measurement.ready = true
            }
            var method = endpoint.method
            var fallbackUsesExistingTunnel = false
            // A stale keep-alive tunnel may be replaced once before any response.
            // Only the explicitly allowed HEAD -> GET fallback sends a second
            // request after headers have arrived.
            while true {
                try Task.checkCancellation()
                if active[id]?.connection == nil {
                    let connection = try ProbeConnection(target: target, transport: transport, anchorOverride: anchorOverride)
                    active[id]?.connection = connection
                    measurement.ready = false
                    measurement.reused = false
                    fallbackUsesExistingTunnel = false
                    let readyAt = try await connection.open()
                    let phases = connection.times.withLock { $0 }
                    measurement.ready = true
                    let report = await connection.establishmentReport()
                    let tls = report?.handshakes.first { $0.definition == NWProtocolTLS.definition }?.handshakeDuration
                    measurement.tls = phases.tlsStarted.map { $0.duration(to: readyAt).milliseconds }
                        ?? tls.flatMap { $0 > 0 ? $0 * 1_000 : nil }
                    let tcp = report?.handshakes.first { $0.definition == NWProtocolTCP.definition }?.handshakeDuration
                    if transport == .systemObservation {
                        measurement.dns = report?.resolutions.first.map { $0.duration * 1_000 }
                    }
                    let connectTime = phases.tcpReady.map { phases.started.duration(to: $0).milliseconds }
                    if let tcp, tcp > 0 {
                        measurement.tcp = tcp * 1_000
                    } else if let connectTime, connection.hasNumericPeer {
                        measurement.tcp = connectTime
                    } else {
                        measurement.tcp = nil
                    }
                }
                guard let connection = active[id]?.connection else { throw CancellationError() }
                let context = connection.routeContext()
                let atTLS = RouteLookup(inspector, service, context, deadline)
                let requestAt = ContinuousClock.now
                let response: HTTPResponseStart
                do {
                    try await connection.writeRequest(method: method, keepAlive: pooled || endpoint.fallbackToGetWhenUnexpectedMethodNotAllowed)
                    response = try await connection.readResponseStart()
                } catch {
                    atTLS.cancel()
                    if measurement.reused || fallbackUsesExistingTunnel, measurement.finishedAt == nil,
                       !Task.isCancelled, staleTunnel(error) {
                        connection.cancel()
                        active[id]?.connection = nil
                        continue
                    }
                    throw error
                }
                guard response.headersAt <= deadline else {
                    atTLS.cancel()
                    let reason = active[id]?.stop ?? .timeout
                    return sample(endpoint, mode, transport, timestamp, started, measurement, reason)
                }
                let framing = response.head.bodyFraming(for: method)
                category = ProbeHTTPClassification.category(for: response.head, prefix: Data(), endpoint: endpoint)
                if method == .head, endpoint.shouldFallbackToGet(afterStatusCode: response.head.status),
                   category == .endpointDrift || category == .serverError5xx {
                    mergeRoute(await atTLS.value(), into: &measurement)
                    if measurement.route.evidenceLevel != .verifiedConnection {
                        let atHeaders = RouteLookup(inspector, service, connection.routeContext() ?? context, deadline)
                        mergeRoute(await atHeaders.value(), into: &measurement)
                    }
                    if response.eof || !response.head.canKeepAlive || !connection.isReady {
                        connection.cancel()
                        active[id]?.connection = nil
                    } else {
                        fallbackUsesExistingTunnel = true
                    }
                    method = .get
                    continue
                }
                measurement.status = response.head.status
                measurement.finishedAt = response.headersAt
                measurement.ttfb = requestAt.duration(to: response.firstByteAt).milliseconds
                if category == .rateLimited429 {
                    measurement.retryAfter = ProbeHTTPClassification.retryAfter(response.head.value("retry-after"), now: .now)
                }

                var reusable = response.head.canKeepAlive && !response.eof
                switch framing {
                case .none:
                    break
                default:
                    // Expected 403 is scanned for evidence of a policy/challenge page.
                    // For other expected successes, stop at the response headers.
                    let suspiciousType = (200...299).contains(response.head.status) && endpoint.role == .apiGateway
                        && response.head.value("content-type")?.lowercased().hasPrefix("text/html") == true
                    let inspectBody = !category.countsAsSuccess || response.head.status == 403 || suspiciousType
                    let limit = min(max(0, endpoint.maxResponseBodyBytes), ProbeEndpoint.defaultMaxResponseBodyBytes)
                    if inspectBody, limit > 0, !response.eof {
                        let scanDeadline = min(deadline, ContinuousClock.now.advanced(by: .milliseconds(250)))
                        let scanTimer = Task {
                            do {
                                try await ContinuousClock().sleep(until: scanDeadline)
                                connection.cancel()
                            } catch {}
                        }
                        let scan = await connection.readBodyPrefix(framing: framing, limit: limit)
                        scanTimer.cancel()
                        category = ProbeHTTPClassification.category(for: response.head, prefix: scan.bytes, endpoint: endpoint)
                        reusable = reusable && scan.complete
                    } else {
                        reusable = false
                    }
                }
                mergeRoute(await atTLS.value(), into: &measurement)
                if measurement.route.evidenceLevel != .verifiedConnection {
                    let atHeaders = RouteLookup(inspector, service, connection.routeContext() ?? context, deadline)
                    mergeRoute(await atHeaders.value(), into: &measurement)
                }
                if pooled, reusable, !Task.isCancelled, connection.isReady, idleTimeout > .zero,
                   measurement.route.routeEpochID == key.epoch, measurement.route.pathID == key.pathID {
                    returnToPool(connection, service: service, key: key)
                    active[id]?.connection = nil
                }
                break
            }
        } catch {
            category = errorCategory(error, transport: transport, connection: active[id]?.connection, ready: measurement.ready)
        }
        if let stopped = active[id]?.stop, stopped != .timeout || measurement.finishedAt == nil {
            category = stopped
        }
        return sample(endpoint, mode, transport, timestamp, started, measurement, category)
    }

    private func mergeRoute(_ observed: ResolvedRoute?, into measurement: inout Measurement) {
        guard let observed, observed.serviceID == measurement.route.serviceID else { return }
        if observed.evidenceLevel == .verifiedConnection || measurement.route.evidenceLevel == .unknown
            && observed.evidenceLevel == .inferredRule {
            measurement.route = observed
        }
    }

    private func staleTunnel(_ error: Error) -> Bool {
        if case ProbeWireError.endOfStream = error { return true }
        if case NWError.posix(let code) = error {
            return [.ECONNRESET, .ENOTCONN, .EPIPE, .ECONNABORTED].contains(code)
        }
        return false
    }

    private func errorCategory(_ error: Error, transport: ProbeTransportRoute,
                               connection: ProbeConnection?, ready: Bool) -> ProbeOutcomeCategory {
        if error is CancellationError { return .userCancelled }
        if case ProbeWireError.invalidEndpoint = error { return .endpointDrift }
        let phases = connection?.times.withLock { $0 }
        if phases?.interception == true { return .intercepted }
        if phases?.trustRejected == true { return .tlsFailed }
        if case NWError.posix(.ETIMEDOUT) = error { return .timeout }
        if transport != .systemObservation, !ready,
           phases?.tlsStarted == nil || phases?.proxyRejected == true { return .proxyConnectionFailed }
        if case NWError.dns = error { return .dnsFailed }
        if case NWError.tls = error { return .tlsFailed }
        if !ready, phases?.tlsStarted != nil { return .tlsFailed }
        return .tcpFailed
    }

    private func sample(_ endpoint: ProbeEndpoint, _ mode: ProbeConnectionMode, _ transport: ProbeTransportRoute,
                        _ timestamp: Date, _ started: ContinuousClock.Instant, _ measurement: Measurement,
                        _ category: ProbeOutcomeCategory) -> ProbeSample {
        let proxied = transport != .systemObservation
        let reused = measurement.reused
        let dnsOrigin: TimingOriginNote = proxied ? .handledByProxy
            : reused ? .connectionReused : measurement.dns == nil ? .unavailable : .directMeasured
        let tcpOrigin: TimingOriginNote = reused ? .connectionReused
            : measurement.tcp == nil ? .unavailable : proxied ? .localProxyHopOnly : .directMeasured
        let tlsOrigin: TimingOriginNote = reused ? .connectionReused
            : measurement.tls == nil ? .unavailable : .directMeasured
        let timing = ProbeTimingBreakdown(
            totalDurationMs: measurement.finishedAt.map { started.duration(to: $0).milliseconds },
            dnsMs: reused ? nil : measurement.dns, dnsOrigin: dnsOrigin,
            tcpMs: reused ? nil : measurement.tcp, tcpOrigin: tcpOrigin,
            tlsMs: reused ? nil : measurement.tls, tlsOrigin: tlsOrigin,
            ttfbMs: measurement.ttfb, isConnectionReused: reused
        )
        let route = measurement.route
        return ProbeSample(timestamp: timestamp, serviceID: endpoint.serviceID, endpointID: endpoint.id,
                           endpointRole: endpoint.role, routeEpochID: route.routeEpochID, pathID: route.pathID,
                           displayNodeName: PrivacySanitizer.redact(route.displayNodeName), evidenceLevel: route.evidenceLevel,
                           httpStatusCode: measurement.status, category: category, timing: timing, connectionMode: mode,
                           retryAfterSeconds: category == .rateLimited429 ? measurement.retryAfter : nil)
    }
}

private struct RouteLookup: Sendable {
    private let stream: AsyncStream<ResolvedRoute>?
    private let request: Task<Void, Never>?
    private let timer: Task<Void, Never>?

    init(_ inspector: (any ProxyInspectorProtocol)?, _ service: ServiceID,
         _ context: ProbeRouteContext?, _ deadline: ContinuousClock.Instant) {
        guard let inspector, let context, !Task.isCancelled else {
            stream = nil
            request = nil
            timer = nil
            return
        }
        let deadline = min(deadline, ContinuousClock.now.advanced(by: .milliseconds(300)))
        let (stream, continuation) = AsyncStream<ResolvedRoute>.makeStream(bufferingPolicy: .bufferingNewest(1))
        self.stream = stream
        request = Task {
            if let route = try? await inspector.route(for: service, context: context, before: deadline),
               ContinuousClock.now <= deadline {
                continuation.yield(route)
            }
            continuation.finish()
        }
        timer = Task {
            do {
                try await ContinuousClock().sleep(until: deadline)
                continuation.finish()
            } catch {}
        }
    }

    func value() async -> ResolvedRoute? {
        defer { cancel() }
        var iterator = stream?.makeAsyncIterator()
        return await iterator?.next()
    }

    func cancel() {
        request?.cancel()
        timer?.cancel()
    }
}
