import Foundation

/// A transport selected explicitly for this probe. Host/port configuration is
/// transient. A failed proxy connection must surface as proxyConnectionFailed.
public enum ProbeTransportRoute: Sendable, Hashable {
    case httpConnect(host: String, port: UInt16)
    case socks5(host: String, port: UInt16)
    case systemObservation
}

public protocol ProxyInspectorProtocol: Sendable {
    /// Project the allowlisted controller responses to safe fields immediately.
    /// Raw /configs, /proxies and /connections bodies stay out of caches,
    /// persisted state, errors and logs.
    func snapshot() async throws -> ProxySnapshot

    /// Call while the socket is live at TLS readiness and at response headers.
    /// The inspector owns per-service epoch rotation when the path changes.
    func route(
        for serviceID: ServiceID,
        context: ProbeRouteContext,
        before deadline: ContinuousClock.Instant
    ) async throws -> ResolvedRoute
}

public protocol ProbeEngineProtocol: Sendable {
    /// Use explicit transport, no automatic redirects and no proxy bypass.
    /// Validate HTTPS Location against the endpoint and reject unsafe hosts,
    /// login pages and loops. At most three manually validated hops are allowed.
    /// Verify TLS and host identity before using optional server-header hints.
    /// Stream at most the endpoint's allowance and at most 4 KiB of any body.
    /// A live route may supersede the provided inferred route.
    func probe(
        endpoint: ProbeEndpoint,
        transport: ProbeTransportRoute,
        route: ResolvedRoute,
        connectionMode: ProbeConnectionMode,
        timeout: Duration
    ) async -> ProbeSample

    /// Cancel old in-flight probes and close pools for this service and epoch.
    /// A pool, when explicitly selected, is scoped by service, endpoint and epoch.
    func invalidateConnections(for serviceID: ServiceID, routeEpochID: RouteEpochID) async
}

public protocol MetricsCalculatorProtocol: Sendable {
    /// Select only the requested endpoint, service and epoch. P95 displayed in
    /// the result needs at least ten latency observations. Calculate jitter
    /// from adjacent successes within two probe intervals. Use F or T for bursts
    /// and apply the staleness cutoff to the last valid completion.
    func statistics(
        for serviceID: ServiceID,
        endpointID: String,
        routeEpochID: RouteEpochID,
        pathID: String,
        samples: [ProbeSample],
        now: Date,
        probeInterval: Duration,
        isLocalNetworkOffline: Bool
    ) async -> ServiceWindowStats

    func diagnostics(
        for windows: [ServiceWindowStats],
        proxy: ProxySnapshot?,
        icmp: IcmpLinkStatus
    ) async -> [DiagnosticFinding]
}

public protocol HistoryStoreProtocol: Sendable {
    /// Persist only the projected, sanitized sample and anonymous path identity.
    func append(_ sample: ProbeSample) async throws

    func samples(
        for serviceID: ServiceID,
        endpointID: String?,
        routeEpochID: RouteEpochID?,
        in range: ClosedRange<Date>
    ) async throws -> [ProbeSample]

    func applyRetention(_ policy: RetentionPolicy, now: Date) async throws
    func clear() async throws
}

public protocol KeychainSecretStoreProtocol: Sendable {
    func readSecret(for account: String) async throws -> Data?
    func storeSecret(_ secret: Data, for account: String) async throws
    func deleteSecret(for account: String) async throws
}

public struct StatusConditionalHeaders: Sendable, Hashable, Codable {
    public var eTag: String?
    public var lastModified: String?

    public init(eTag: String? = nil, lastModified: String? = nil) {
        self.eTag = eTag
        self.lastModified = lastModified
    }
}

/// Validators are scoped to each public official resource, never the network route.
public struct OfficialStatusCacheEntry: Sendable, Hashable, Codable {
    public var snapshot: StatusProviderSnapshot
    public var conditionalHeaders: [URL: StatusConditionalHeaders]

    public init(snapshot: StatusProviderSnapshot, conditionalHeaders: [URL: StatusConditionalHeaders] = [:]) {
        self.snapshot = snapshot
        self.conditionalHeaders = conditionalHeaders
    }
}

public protocol OfficialStatusStoreProtocol: Sendable {
    func cachedEntry(for providerID: StatusProviderID) async throws -> OfficialStatusCacheEntry?

    /// Commit the normalized projection, corresponding validators and optional validation observation atomically.
    /// Persist public IDs, dates, enums and redacted summaries of at most 200 characters. Exclude raw payloads.
    func save(_ entry: OfficialStatusCacheEntry, observation: OfficialObservationEvent?) async throws

    /// Record pause, sleep, offline, source failure, exit and resume boundaries at transition time.
    func append(_ event: OfficialObservationEvent) async throws

    /// Return records in timestamp order for [start, end). Include global boundaries when filtering by provider.
    /// Include the immediately preceding applicable observation and boundary, if retained, for window clipping.
    func observations(
        for providerID: StatusProviderID, from start: Date, to end: Date
    ) async throws -> [OfficialObservationEvent]

    /// Enabled policies give this independent store a 90-day horizon. Disabled clears it and suppresses writes.
    func applyRetention(_ policy: RetentionPolicy, now: Date) async throws
    func clear() async throws
}

public enum OfficialStatusPollingMode: String, Sendable, Hashable, Codable {
    case expanded, collapsed, energySaving, paused, sleeping, offline
}

public enum OfficialStatusRefreshTrigger: Sendable, Hashable {
    case startup, manual, history(StatusProviderID)
}

public protocol OfficialStatusServiceProtocol: Sendable {
    /// Publish persisted snapshots with freshness evaluated at load.
    func loadCachedSnapshots() async

    /// Coalesce in-flight requests and debounce repeated manual refreshes.
    func refresh(_ trigger: OfficialStatusRefreshTrigger) async

    /// Suspend work in paused, sleeping and offline modes. Resume with a single refresh without catch-up.
    func setPollingMode(_ mode: OfficialStatusPollingMode) async

    /// Yield the current projection on subscription, followed by changes including staleness and failure.
    func snapshotUpdates() async -> AsyncStream<[StatusProviderID: StatusProviderSnapshot]>
}
