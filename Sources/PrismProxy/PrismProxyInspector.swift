import CryptoKit
import Foundation
import Network
import PrismCore

public struct RouteChangeEvent: Sendable, Hashable {
    public enum Reason: String, Sendable, Hashable { case pathChanged, configurationChanged, networkChanged }

    public let serviceID: ServiceID
    public let previousEpochID: RouteEpochID
    public let routeEpochID: RouteEpochID
    public let reason: Reason
}

public actor PrismProxyInspector: ProxyInspectorProtocol {
    private static let rulesRefreshInterval: TimeInterval = 60
    private static let versionRefreshInterval: TimeInterval = 300

    private struct Target: Hashable, Sendable {
        let host: String
        let port: UInt16

        init(host: String, port: UInt16) {
            self.host = normalizedHost(host)
            self.port = port
        }

        init(_ endpoint: ProbeEndpoint) {
            self.init(host: endpoint.url.host() ?? "", port: UInt16(exactly: endpoint.url.port ?? 443) ?? 443)
        }
    }

    private struct EpochState {
        var id = RouteEpochID()
        var changedAt: Date?
        var primary: Target?
        var inferred: [Target: String] = [:]
        var verified: [Target: String] = [:]
        var verifiedPrimary: ResolvedRoute?
        var verifiedTerminal: [Data]?
        var verifiedEntry: [Target: IcmpControllerEntry] = [:]
        var verifiedPath: [Target: MihomoRoutePath] = [:]
    }

    private struct TransportState: Equatable {
        let mixedPort: UInt16?
        let httpPort: UInt16?
        let socksPort: UInt16?
        let http: ProbeTransportRoute
        let https: ProbeTransportRoute

        var isExplicit: Bool { https != .systemObservation || http != .systemObservation }
    }

    private struct Environment: Equatable {
        let source: ProxySourceKind
        let controller: MihomoController?
        let transport: TransportState
        let mode: ProxyMode
        let interfaceName: String?
        let tun: Bool?
        let tunDevice: String?
        let tunStack: String?
    }

    private struct ControllerCache: Sendable {
        let source: ProxySourceKind
        let controller: MihomoController?
        var version: String
        var versionFetchedAt: Date
        var rules: MihomoRules
        var rulesFetchedAt: Date
        var mode: ProxyMode
        var proxiesSignature: Data?
        var hasProxiesBaseline: Bool

        func matches(_ selection: ProxyDiscoveryCoordinator.Selection) -> Bool {
            source == selection.source && controller == selection.client?.controller
        }
    }

    private struct NetworkPath: Equatable, Sendable {
        let status: NWPath.Status
        let interfaces: [String]
        let supportsIPv4: Bool
        let supportsIPv6: Bool

        init(_ path: NWPath) {
            status = path.status
            interfaces = path.availableInterfaces.filter { path.usesInterfaceType($0.type) }.map(\.name)
            supportsIPv4 = path.supportsIPv4
            supportsIPv6 = path.supportsIPv6
        }
    }

    private let discovery: ProxyDiscoveryCoordinator
    private let pathKey: SymmetricKey
    private let now: @Sendable () -> Date
    private var settings: AppSettings
    private var epochs = Dictionary(uniqueKeysWithValues: ServiceID.allCases.map { ($0, EpochState()) })
    private var selection: ProxyDiscoveryCoordinator.Selection?
    private var environment: Environment?
    private var lastExplicitTransport: TransportState?
    private var recentTransports: [(capturedAt: Date, transport: TransportState)] = []
    private var refreshTask: (id: UUID, task: Task<ProxySnapshot, any Error>)?
    private var monitoringTask: Task<Void, Never>?
    private var pollingInterval: Duration = .seconds(2)
    private var hasCustomPollingInterval = false
    private var pollWait: (id: UUID, task: Task<Void, Never>)?
    private var pathMonitor: NWPathMonitor?
    private var networkPath: NetworkPath?
    private var listeners: [UUID: AsyncStream<RouteChangeEvent>.Continuation] = [:]
    private var controllerCache: ControllerCache?
    private var selectiveRefreshUnsupported = false
    private var consecutiveRefreshFailures = 0

    /// Use the same installation-specific Keychain key across app launches.
    public init(
        settings: AppSettings = AppSettings(), discovery: ProxyDiscoveryCoordinator = ProxyDiscoveryCoordinator(),
        pathKey: SymmetricKey, now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.settings = settings
        self.discovery = discovery
        self.pathKey = pathKey
        self.now = now
    }

    deinit {
        pathMonitor?.cancel()
        monitoringTask?.cancel()
        refreshTask?.task.cancel()
        for listener in listeners.values { listener.finish() }
    }

    public func routeChanges() -> AsyncStream<RouteChangeEvent> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: RouteChangeEvent.self)
        listeners[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeListener(id) }
        }
        return stream
    }

    private func removeListener(_ id: UUID) { listeners[id] = nil }

    public func startMonitoring(every interval: Duration = .seconds(2), observesNetworkPath: Bool = true) {
        if !hasCustomPollingInterval {
            pollingInterval = Self.normalizedPollingInterval(interval)
        }
        guard monitoringTask == nil else { return }
        let (changes, continuation) = AsyncStream<NetworkPath>.makeStream(bufferingPolicy: .bufferingNewest(1))
        if observesNetworkPath {
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { continuation.yield(NetworkPath($0)) }
            pathMonitor = monitor
            monitor.start(queue: DispatchQueue(label: "com.jqbuilds.Prism.network-changes"))
        } else {
            continuation.finish()
        }
        monitoringTask = Task { [weak self] in
            await withTaskGroup(of: Void.self) { group in
                group.addTask { [weak self] in
                    for await path in changes {
                        await self?.networkPathChanged(to: path)
                    }
                }
                while !Task.isCancelled {
                    _ = try? await self?.snapshot()
                    await self?.waitForNextPoll()
                }
                group.cancelAll()
            }
        }
    }

    /// Change the background snapshot cadence while monitoring is active. The
    /// pending sleep is restarted so a shorter interval takes effect immediately.
    public func setPollingInterval(_ interval: Duration) {
        hasCustomPollingInterval = true
        let normalized = Self.normalizedPollingInterval(interval)
        guard normalized != pollingInterval else { return }
        pollingInterval = normalized
        pollWait?.task.cancel()
    }

    private static func normalizedPollingInterval(_ interval: Duration) -> Duration {
        max(interval, .milliseconds(100))
    }

    private func waitForNextPoll() async {
        let id = UUID()
        let interval = pollingInterval
        let task: Task<Void, Never> = Task {
            do { try await Task.sleep(for: interval) } catch {}
        }
        pollWait = (id: id, task: task)
        await task.value
        if pollWait?.id == id { pollWait = nil }
    }

    public func stopMonitoring() {
        pollWait?.task.cancel()
        pollWait = nil
        pathMonitor?.cancel()
        pathMonitor = nil
        networkPath = nil
        monitoringTask?.cancel()
        monitoringTask = nil
    }

    /// Also callable after a system wake or an interface change detected by the app.
    public func networkDidChange() {
        invalidateEnvironment(reason: .networkChanged)
    }

    public func updateSettings(_ newSettings: AppSettings) {
        let transportChanged = settings.proxyDiscoveryPreference != newSettings.proxyDiscoveryPreference
            || settings.manualControllerURL != newSettings.manualControllerURL
            || settings.manualProxyHost != newSettings.manualProxyHost
            || settings.manualProxyPort != newSettings.manualProxyPort
        let channelChanged = settings.antigravityChannel != newSettings.antigravityChannel
        settings = newSettings
        if transportChanged {
            lastExplicitTransport = nil
            invalidateEnvironment(reason: .configurationChanged)
        } else if channelChanged {
            rotate(.antigravity, reason: .configurationChanged)
            epochs[.antigravity]?.primary = nil
            epochs[.antigravity]?.inferred = [:]
        }
    }

    public func snapshot() async throws -> ProxySnapshot {
        try await refresh(before: .now.advanced(by: .seconds(3)))
    }

    public func resolveTransportRoute(
        for endpoint: ProbeEndpoint, settings: AppSettings, snapshot: ProxySnapshot
    ) -> ProbeTransportRoute {
        if let transport = recentTransports.last(where: { $0.capturedAt == snapshot.capturedAt })?.transport {
            return endpoint.url.scheme?.lowercased() == "https" ? transport.https : transport.http
        }
        return discovery.resolveTransportRoute(for: endpoint, settings: settings, snapshot: snapshot)
    }

    public func estimatedRoute(for endpoint: ProbeEndpoint) -> ResolvedRoute {
        fallback(for: endpoint.serviceID, target: Target(endpoint))
    }

    public func route(
        for serviceID: ServiceID, context: ProbeRouteContext, before deadline: ContinuousClock.Instant
    ) async throws -> ResolvedRoute {
        try Task.checkCancellation()
        if selection == nil, ContinuousClock.now < deadline {
            do { _ = try await refresh(before: deadline) }
            catch { try Task.checkCancellation() }
        }
        let target = Target(host: context.targetHost, port: context.targetPort)
        let prior = epochs[serviceID]!
        if let changedAt = prior.changedAt, context.startedAt < changedAt {
            throw CancellationError()
        }
        guard ContinuousClock.now < deadline, let client = selection?.client else {
            return fallback(for: serviceID, target: target)
        }
        let chains: [String]?
        do {
            chains = try await client.matchingChains(for: context, before: deadline)
        } catch {
            try Task.checkCancellation()
            guard epochs[serviceID]?.id == prior.id else { throw CancellationError() }
            return fallback(for: serviceID, target: target)
        }
        guard epochs[serviceID]?.id == prior.id else { throw CancellationError() }
        guard let chains, let state = selection?.state else {
            return fallback(for: serviceID, target: target)
        }
        let resolver = MihomoRouteResolver(state: state)
        guard let (path, upstreamInferred) = resolver.verified(chains: chains) else {
            return fallback(for: serviceID, target: target)
        }
        let inferred = resolver.infer(host: target.host, port: target.port)
        let identity = path.pathID(key: pathKey)
        let previousIdentity = prior.verified[target] ?? inferred.pathID(key: pathKey)
        if previousIdentity != identity {
            rotate(serviceID, reason: .pathChanged)
            // The live socket triggered this transition and remains valid for this epoch.
            epochs[serviceID]?.changedAt = context.startedAt
        }
        if !prior.verified.keys.contains(target), prior.verified.count >= 16 {
            epochs[serviceID]?.verified.removeAll()
        }
        epochs[serviceID]?.verified[target] = identity
        let resolved = path.resolved(
            service: serviceID, epoch: epochs[serviceID]!.id, key: pathKey, mode: state.config.mode,
            source: selection!.source, verified: true, upstreamInferred: upstreamInferred
        )
        epochs[serviceID]?.verifiedEntry[target] = resolver.entryResolution(for: path)
        epochs[serviceID]?.verifiedPath[target] = path
        if target == epochs[serviceID]?.primary {
            epochs[serviceID]?.verifiedPrimary = resolved
            epochs[serviceID]?.verifiedTerminal = path.terminalIdentity
        }
        return resolved
    }

    /// Resolves the current upstream entry IPv4 for enabled probe services from
    /// read-only controller metadata. Returns an unavailable reason when no
    /// controller state exists, a route is direct, or the mapping is ambiguous.
    /// The returned literal is only passed in memory to the ICMP policy.
    public func icmpEntryResolution() -> IcmpControllerEntry {
        guard let state = selection?.state else { return .unavailable(.entryHostUnidentified) }
        let resolver = MihomoRouteResolver(state: state)
        let endpoints = DefaultProbeCatalog.endpoints(antigravityChannel: settings.antigravityChannel)
        var results: [IcmpControllerEntry] = []
        for service in ServiceID.allCases where settings.enabledServices.contains(service) {
            guard let endpoint = endpoints.first(where: { $0.serviceID == service && !$0.isAuxiliary }) else { continue }
            let target = Target(endpoint)
            if let verified = epochs[service]?.verifiedEntry[target] {
                results.append(verified)
            } else {
                results.append(resolver.entryResolution(for: resolver.infer(host: target.host, port: target.port)))
            }
        }
        guard !results.isEmpty else { return .unavailable(.entryHostUnidentified) }
        return Self.combine(results, ambiguousReason: .entryMappingAmbiguous)
    }

    /// Resolves the active upstream entry by exact-matching the controller's
    /// current effective first hop against an explicitly trusted local config.
    /// Returns only an in-memory IPv4 literal or a conservative N/A reason.
    public func trustedConfigICMPEntry(
        configURL: URL = PrismTrustedConfig.clashVergeConfigURL
    ) -> IcmpControllerEntry {
        guard let state = selection?.state, let config = MihomoTrustedConfig.load(from: configURL) else {
            return .unavailable(.trustedConfigUnavailable)
        }
        let resolver = MihomoRouteResolver(state: state)
        let endpoints = DefaultProbeCatalog.endpoints(antigravityChannel: settings.antigravityChannel)
        var results: [IcmpControllerEntry] = []
        for service in ServiceID.allCases where settings.enabledServices.contains(service) {
            guard let endpoint = endpoints.first(where: { $0.serviceID == service && !$0.isAuxiliary }) else { continue }
            let target = Target(endpoint)
            let path: MihomoRoutePath
            if let verified = epochs[service]?.verifiedPath[target] {
                path = verified
            } else {
                path = resolver.infer(host: target.host, port: target.port)
            }
            results.append(resolver.trustedConfigEntry(for: path, config: config))
        }
        guard !results.isEmpty else { return .unavailable(.trustedConfigUnavailable) }
        return Self.combine(results, ambiguousReason: .trustedConfigAmbiguous)
    }

    private static func combine(
        _ results: [IcmpControllerEntry], ambiguousReason: IcmpUnavailableReason
    ) -> IcmpControllerEntry {
        let resolved = Set(results.compactMap { entry -> String? in
            if case let .resolved(ipv4) = entry { return ipv4 }
            return nil
        })
        if resolved.count > 1 { return .unavailable(ambiguousReason) }
        if let address = resolved.first {
            guard results.allSatisfy({
                if case .resolved = $0 { return true }
                return false
            }) else { return .unavailable(ambiguousReason) }
            return .resolved(entryIPv4: address)
        }
        let reasons = Set(results.compactMap { entry -> IcmpUnavailableReason? in
            if case let .unavailable(reason) = entry { return reason }
            return nil
        })
        if reasons.count == 1, let only = reasons.first { return .unavailable(only) }
        if reasons.contains(ambiguousReason) || reasons.contains(.entryMappingAmbiguous) {
            return .unavailable(ambiguousReason)
        }
        if reasons.contains(.trustedConfigUnavailable) { return .unavailable(.trustedConfigUnavailable) }
        return .unavailable(.entryHostUnidentified)
    }

    private func refresh(before deadline: ContinuousClock.Instant) async throws -> ProxySnapshot {
        let task: Task<ProxySnapshot, any Error>
        if let current = refreshTask {
            task = current.task
        } else {
            let discovery = self.discovery
            let settings = self.settings
            let id = UUID()
            task = Task { [weak self] in
                do {
                    guard let self else { throw CancellationError() }
                    let next = try await self.nextSelection(
                        discovery: discovery, settings: settings, before: deadline
                    )
                    try Task.checkCancellation()
                    return try await self.finishRefresh(id, selection: next.selection, cache: next.cache)
                } catch {
                    await self?.clearRefresh(id)
                    throw error
                }
            }
            refreshTask = (id, task)
        }
        return try await withMihomoDeadline(deadline) {
            let result = AsyncThrowingStream<ProxySnapshot, any Error> { continuation in
                Task {
                    do {
                        continuation.yield(try await task.value)
                        continuation.finish()
                    } catch {
                        continuation.finish(throwing: error)
                    }
                }
            }
            var iterator = result.makeAsyncIterator()
            guard let snapshot = try await iterator.next() else { throw CancellationError() }
            return snapshot
        }
    }

    private func clearRefresh(_ id: UUID) {
        if refreshTask?.id == id { refreshTask = nil }
    }

    private func finishRefresh(
        _ id: UUID, selection: ProxyDiscoveryCoordinator.Selection, cache: ControllerCache?
    ) throws -> ProxySnapshot {
        guard refreshTask?.id == id else { throw CancellationError() }
        clearRefresh(id)
        controllerCache = cache
        return apply(selection)
    }

    /// Reuse the last successful controller selection when its source and
    /// controller endpoint are unchanged. In steady state only /configs and
    /// /proxies are fetched; /version and /rules reuse their session caches.
    private func nextSelection(
        discovery: ProxyDiscoveryCoordinator, settings: AppSettings, before deadline: ContinuousClock.Instant
    ) async throws -> (selection: ProxyDiscoveryCoordinator.Selection, cache: ControllerCache?) {
        if let selected = selection, let client = selected.client, client.controller != nil,
           !selectiveRefreshUnsupported, let cache = controllerCache, cache.matches(selected) {
            do {
                let updated = try await refreshSelectively(client: client, cache: cache, before: deadline)
                consecutiveRefreshFailures = 0
                var next = selected
                next.state = updated.state
                return (next, updated.cache)
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as MihomoClientError where error == .unauthorized {
                // A protected manual controller needs the client's Keychain
                // readResponse closure for Authorization; keep full discovery.
                selectiveRefreshUnsupported = true
            } catch {
                try Task.checkCancellation()
                consecutiveRefreshFailures += 1
                // A single transient local controller hiccup must not rotate
                // route epochs or reset samples. Keep the last successful
                // selection for a short grace window before falling back.
                if consecutiveRefreshFailures < 3 {
                    return (selected, cache)
                }
                selection = nil
                controllerCache = nil
            }
        }

        let discovered = try await discovery.discover(settings: settings, before: deadline)
        try Task.checkCancellation()
        consecutiveRefreshFailures = 0
        let sourceChanged = selection.map {
            $0.source != discovered.source || $0.client?.controller != discovered.client?.controller
        } ?? false
        if sourceChanged {
            controllerCache = nil
            selectiveRefreshUnsupported = false
        }
        if let state = discovered.state {
            let date = now()
            controllerCache = ControllerCache(
                source: discovered.source, controller: discovered.client?.controller,
                version: state.version, versionFetchedAt: date,
                rules: state.rules, rulesFetchedAt: date, mode: state.config.mode,
                proxiesSignature: nil, hasProxiesBaseline: false
            )
        } else {
            controllerCache = nil
        }
        return (discovered, controllerCache)
    }

    private func refreshSelectively(
        client: MihomoReadOnlyClient, cache: ControllerCache, before deadline: ContinuousClock.Instant
    ) async throws -> (state: MihomoState, cache: ControllerCache) {
        guard let controller = client.controller else { throw MihomoClientError.unavailable }
        let cutoff = min(deadline, .now.advanced(by: client.timeout))
        guard ContinuousClock.now < cutoff else { throw MihomoClientError.timedOut }

        async let configTask = Self.fetchSelectiveData(.configs, controller: controller, cutoff: cutoff)
        async let proxiesTask = Self.fetchSelectiveData(.proxies, controller: controller, cutoff: cutoff)
        let configData = try await configTask
        let proxiesData = try await proxiesTask
        let config = try Self.decodeSelective(MihomoConfig.self, from: configData)
        let proxies: MihomoProxies
        do {
            proxies = try MihomoProxies(proxiesData)
        } catch {
            if let error = error as? MihomoClientError { throw error }
            throw MihomoClientError.invalidJSON
        }
        let signature = try Self.proxiesSignature(proxiesData)
        let date = now()

        var version = cache.version
        var versionFetchedAt = cache.versionFetchedAt
        var rules = cache.rules
        var rulesFetchedAt = cache.rulesFetchedAt
        let modeChanged = config.mode != cache.mode
        let proxiesChanged = cache.hasProxiesBaseline && signature != cache.proxiesSignature
        let rulesDue = modeChanged || proxiesChanged
            || date.timeIntervalSince(cache.rulesFetchedAt) >= Self.rulesRefreshInterval
        let versionDue = date.timeIntervalSince(cache.versionFetchedAt) >= Self.versionRefreshInterval

        if rulesDue {
            let data = try await Self.fetchSelectiveData(.rules, controller: controller, cutoff: cutoff)
            rules = try Self.decodeSelective(MihomoRules.self, from: data)
            rulesFetchedAt = date
        }
        if versionDue {
            let data = try await Self.fetchSelectiveData(.version, controller: controller, cutoff: cutoff)
            version = try Self.decodeVersion(data)
            versionFetchedAt = date
        }

        let state = MihomoState(version: version, config: config, proxies: proxies, rules: rules)
        let updated = ControllerCache(
            source: cache.source, controller: cache.controller,
            version: version, versionFetchedAt: versionFetchedAt,
            rules: rules, rulesFetchedAt: rulesFetchedAt,
            mode: config.mode, proxiesSignature: signature, hasProxiesBaseline: true
        )
        return (state, updated)
    }

    private static func fetchSelectiveData(
        _ endpoint: MihomoEndpoint, controller: MihomoController, cutoff: ContinuousClock.Instant
    ) async throws -> Data {
        do {
            let data = try await MihomoHTTP.get(endpoint, from: controller, secret: nil, before: cutoff)
            try Task.checkCancellation()
            guard ContinuousClock.now < cutoff else { throw MihomoClientError.timedOut }
            return data
        } catch {
            try Task.checkCancellation()
            if let error = error as? MihomoClientError { throw error }
            throw MihomoClientError.unavailable
        }
    }

    private static func decodeSelective<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            if error is DecodingError { throw MihomoClientError.invalidJSON }
            throw MihomoClientError.unavailable
        }
    }

    private static func decodeVersion(_ data: Data) throws -> String {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let version = object["version"] as? String else {
            throw MihomoClientError.invalidJSON
        }
        return safeLabel(version)
    }

    /// Stable signature of proxy membership and policy selections. It keeps
    /// canonically distinct proxy names distinct by encoding raw UTF-8 names.
    private static func proxiesSignature(_ data: Data) throws -> Data {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? NSDictionary,
              let proxies = root["proxies"] as? NSDictionary else {
            throw MihomoClientError.invalidJSON
        }
        var rows: [(name: Data, fields: [String: Any])] = []
        for (key, value) in proxies {
            guard let name = key as? String, let entry = value as? NSDictionary else { continue }
            var fields: [String: Any] = [:]
            if let type = entry["type"] as? String { fields["type"] = type }
            if let selected = entry["now"] as? String { fields["now"] = selected }
            if let all = entry["all"] as? [String] { fields["all"] = all }
            if let dialer = entry["dialer-proxy"] as? String { fields["dialer"] = dialer }
            if let fallback = entry["emptyFallback"] as? String { fields["emptyFallback"] = fallback }
            if let server = entry["server"] as? String { fields["server"] = server }
            rows.append((Data(name.utf8), fields))
        }
        rows.sort { $0.name.lexicographicallyPrecedes($1.name) }
        let payload: [[String: Any]] = rows.map { row in
            var fields = row.fields
            fields["name"] = row.name.base64EncodedString()
            return fields
        }
        guard let encoded = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]) else {
            throw MihomoClientError.invalidJSON
        }
        return encoded
    }

    private func apply(_ selected: ProxyDiscoveryCoordinator.Selection) -> ProxySnapshot {
        let config = selected.state?.config
        let transport = TransportState(
            mixedPort: config?.mixedPort, httpPort: config?.httpPort ?? selected.systemProxy?.https?.port
                ?? selected.systemProxy?.http?.port ?? selected.manualProxy?.port,
            socksPort: config?.socksPort ?? selected.systemProxy?.socks?.port,
            http: selected.transport(scheme: "http"), https: selected.transport(scheme: "https")
        )
        if transport.isExplicit { lastExplicitTransport = transport }
        let effectiveTransport = selected.source == .systemObservationDegraded
            ? lastExplicitTransport ?? transport : transport
        let nextEnvironment = Environment(
            source: selected.source, controller: selected.client?.controller, transport: effectiveTransport,
            mode: config?.mode ?? .unknown, interfaceName: config?.interfaceName,
            tun: config?.tun?.enable, tunDevice: config?.tun?.device, tunStack: config?.tun?.stack
        )
        let environmentChanged = environment.map { $0 != nextEnvironment } ?? false
        let capturedAt = Date()
        let resolver = selected.state.map(MihomoRouteResolver.init)
        let catalog = DefaultProbeCatalog.endpoints(antigravityChannel: settings.antigravityChannel)
        var routes: [ServiceID: ResolvedRoute] = [:]
        var terminals: Set<[Data]> = []
        for service in ServiceID.allCases {
            let endpoints = catalog.filter { $0.serviceID == service }
            guard let primary = endpoints.first(where: { !$0.isAuxiliary }).map(Target.init) else { continue }
            let targets = Set(endpoints.map(Target.init))
            let paths = targets.map { target in
                (target, resolver?.infer(host: target.host, port: target.port) ?? .unknown)
            }
            let inferred = Dictionary(uniqueKeysWithValues: paths.map { ($0.0, $0.1.pathID(key: pathKey)) })
            let previous = epochs[service]!
            if environmentChanged {
                rotate(service, reason: .configurationChanged, at: capturedAt)
            } else if let oldPrimary = previous.primary,
                      oldPrimary != primary || inferred.contains(where: { target, identity in
                          previous.inferred[target] != identity && previous.verified[target] != identity
                      }) {
                rotate(service, reason: .pathChanged, at: capturedAt)
            }
            epochs[service]?.inferred = inferred
            epochs[service]?.primary = primary
            if let verified = epochs[service]?.verifiedPrimary {
                routes[service] = verified
                if let terminal = epochs[service]?.verifiedTerminal { terminals.insert(terminal) }
                continue
            }
            let path = paths.first { $0.0 == primary }?.1 ?? .unknown
            let projected = consistentInference(path, service: service, target: primary)
            if let terminal = projected.terminalIdentity { terminals.insert(terminal) }
            routes[service] = projected.resolved(
                service: service, epoch: epochs[service]!.id, key: pathKey, mode: nextEnvironment.mode,
                source: selected.source, at: capturedAt
            )
        }
        selection = selected
        environment = nextEnvironment
        let knownRoutes = routes.values.filter { $0.evidenceLevel != .unknown }
        let primaryNode = terminals.count == 1 && knownRoutes.count == ServiceID.allCases.count
            ? knownRoutes.first?.displayNodeName : nil
        let result = ProxySnapshot(
            capturedAt: capturedAt, sourceKind: selected.source, controllerVersion: selected.state?.version,
            mode: nextEnvironment.mode, mixedPort: effectiveTransport.mixedPort, httpPort: effectiveTransport.httpPort,
            socksPort: effectiveTransport.socksPort, tunEnabled: config?.tun?.enable,
            tunStack: config?.tun?.stack.map(safeLabel), isControllerReachable: selected.state != nil,
            isProxyPortConfigured: effectiveTransport.isExplicit, primaryDisplayNode: primaryNode,
            isMultiNodeSplit: terminals.count > 1, serviceRoutes: routes, statusSummary: summary(for: selected.source)
        )
        recentTransports.append((capturedAt, effectiveTransport))
        if recentTransports.count > 4 { recentTransports.removeFirst() }
        return result
    }

    private func consistentInference(_ path: MihomoRoutePath, service: ServiceID, target: Target) -> MihomoRoutePath {
        guard let observed = epochs[service]?.verified[target], observed != path.pathID(key: pathKey) else { return path }
        return .unknown
    }

    private func fallback(for service: ServiceID, target: Target) -> ResolvedRoute {
        let path = selection?.state.map { MihomoRouteResolver(state: $0).infer(host: target.host, port: target.port) }
            ?? .unknown
        return consistentInference(path, service: service, target: target).resolved(
            service: service, epoch: epochs[service]!.id, key: pathKey, mode: environment?.mode ?? .unknown,
            source: selection?.source ?? .systemObservationDegraded
        )
    }

    private func invalidateEnvironment(reason: RouteChangeEvent.Reason) {
        let now = Date()
        for service in ServiceID.allCases {
            rotate(service, reason: reason, at: now)
            epochs[service]?.primary = nil
            epochs[service]?.inferred = [:]
        }
        refreshTask?.task.cancel()
        refreshTask = nil
        selection = nil
        environment = nil
        controllerCache = nil
        selectiveRefreshUnsupported = false
        recentTransports.removeAll()
    }

    private func rotate(_ service: ServiceID, reason: RouteChangeEvent.Reason, at time: Date = Date()) {
        let previous = epochs[service]!.id
        let next = RouteEpochID()
        epochs[service]?.id = next
        epochs[service]?.changedAt = time
        epochs[service]?.verified = [:]
        epochs[service]?.verifiedPrimary = nil
        epochs[service]?.verifiedTerminal = nil
        epochs[service]?.verifiedEntry = [:]
        epochs[service]?.verifiedPath = [:]
        let event = RouteChangeEvent(serviceID: service, previousEpochID: previous, routeEpochID: next, reason: reason)
        for listener in listeners.values { listener.yield(event) }
    }

    private func networkPathChanged(to path: NetworkPath) async {
        let changed = networkPath.map { $0 != path } ?? false
        networkPath = path
        if changed {
            networkDidChange()
            _ = try? await snapshot()
        }
    }

    private func summary(for source: ProxySourceKind) -> String {
        switch source {
        case .mihomoUnixSocket: "Mihomo 本机 Unix Socket"
        case .manualController: "手动配置的本机控制器"
        case .systemProxy: "macOS 系统代理，出口路径未知"
        case .manualProxyPort: "手动配置的代理端口，出口路径未知"
        case .systemObservationDegraded:
            lastExplicitTransport == nil ? "系统网络观察（降级），出口路径未知" : "代理来源不可用，保留上次代理入口"
        }
    }
}
