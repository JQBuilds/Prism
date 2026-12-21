import Foundation
import PrismCore

/// A shared downloader uses the HTTPS route selected by PrismProxyInspector.
/// It uses no Cookie, credential or URL cache storage and never bypasses an explicit proxy.
/// Validate both the initial request and each redirect as HTTPS against the provider's
/// exact official host allowlist. Reject credential-bearing URLs and private/loopback redirects.
/// Validate HTTP status and content type before streaming. Count both compressed bytes and
/// decoded bytes and stop at the appropriate limits. Preserve Retry-After for 429 backoff.
public protocol StatusSourceHTTPClientProtocol: Sendable {
    func fetch(
        _ url: URL,
        providerID: StatusProviderID,
        resource: StatusSourceResourceKind,
        conditionalHeaders: StatusConditionalHeaders?,
        transport: ProbeTransportRoute
    ) async throws -> StatusSourceHTTPResponse
}

public enum StatusSourceResourceKind: String, Sendable, Hashable {
    case catalog, summary, incidents, rss

    public var compressedByteLimit: Int {
        switch self {
        case .catalog, .summary: 128 * 1_024
        case .incidents, .rss: 1_024 * 1_024
        }
    }

    public var decodedByteLimit: Int {
        switch self {
        case .catalog, .summary: 512 * 1_024
        case .incidents, .rss: 4 * 1_024 * 1_024
        }
    }
}

public enum StatusSourceHTTPResponse: Sendable {
    case payload(Data, validators: StatusConditionalHeaders)
    case notModified(validators: StatusConditionalHeaders)
}

public enum StatusSourceHTTPError: Error, Sendable {
    case unsafeURL, unexpectedContentType, payloadTooLarge
    case httpStatus(Int, retryAfter: Date?)
}

public enum StatusProviderFetchPurpose: Sendable, Hashable {
    case startup, routine, manual, history
}

public protocol StatusProviderAdapterProtocol: Sendable {
    var providerID: StatusProviderID { get }

    /// Return normalized data only. A valid 304 advances lastValidatedAt and reuses the payload.
    /// An unusable cache cannot validate a 304; retry without validators in that case.
    /// Keep lastPayloadChangedAt independent of lastValidatedAt and lastAttemptAt.
    ///
    /// OpenAI uses components.json as the leaf authority; overall health takes the worst
    /// confirmed component, active incident or indicator. Losing summary preserves the tree
    /// and marks the summary unavailable without failing component validation. Claude routine polls use summary.json. Fetch incident
    /// history at startup, after active incidents change, or on explicit history demand.
    /// Claude group_id is authoritative, group.components provides order, and grouping must
    /// reject cycles, attach orphans to Other and count leaves once. RSS preserves incident-only
    /// confidence; collapse repeated slashes only in link paths and validate the HTTPS host.
    /// Use Google product IDs to verify directory presence. A verified event-only source
    /// with no active incident yields noActiveIncident, including for explicitly watched
    /// enterprise products. Antigravity personal targets remain unsupported.
    ///
    /// Map Statuspage full_outage and major_outage to majorOutage, partial_outage to
    /// partialOutage, degraded_performance to degradedPerformance and under_maintenance to
    /// underMaintenance. A Google status_impact takes precedence; only absent impact can fall
    /// back to severity. Map SERVICE_OUTAGE to majorOutage and SERVICE_DISRUPTION to
    /// degradedPerformance. Map SERVICE_INFORMATION to blue with isInformational set.
    /// Keep unfamiliar source tokens unknown in the normalized health. Decode them at the
    /// adapter edge. An explicit Google end wins; otherwise latest AVAILABLE closes at its
    /// timestamp. Open events end at now for calculations. Reject ends earlier than begin.
    func fetch(
        purpose: StatusProviderFetchPurpose,
        cached: OfficialStatusCacheEntry?,
        client: any StatusSourceHTTPClientProtocol,
        transport: ProbeTransportRoute,
        now: Date
    ) async throws -> OfficialStatusCacheEntry
}

public protocol StatusHistoryEngineProtocol: Sendable {
    /// Process one target and one method per calculation; callers can present all three
    /// side by side. Official percentages need an explicit authority for this target and window.
    /// Estimated percentages require a guaranteed complete window. Local observation uses
    /// validated official snapshots, bounded by the next observation, twice the cadence and
    /// session boundaries. Unknown periods provide no coverage. Zero observed time means
    /// noData; positive coverage below 80% means insufficientCoverage. Compare integer
    /// time units before rounding: observed * 5 >= elapsed * 4.
    ///
    /// The calendar defines days and DST. End windows at now, using the previous N completed
    /// calendar days at exact midnight. Keep missing coverage separate from observed health.
    /// Deduplicate by provider and incident ID; sweep mutually exclusive intervals in order:
    /// major, partial, degraded, maintenance, informational. Deduct only major outage.
    func history(
        for target: StatusTargetRef,
        range: StatusHistoryRange,
        method: AvailabilityMethod,
        incidents: OfficialIncidentHistory,
        observations: [OfficialObservationEvent],
        officialReported: AvailabilityMetric?,
        observationCadence: Duration,
        calendar: Calendar,
        now: Date
    ) -> StatusHistoryResult
}

public protocol OfficialStatusAggregatorProtocol: Sendable {
    /// A fault outranks coverage gaps. A mix of healthy enumerated and incident-only sources
    /// yields noActiveIncident. Operational requires explicit confirmation from all covered
    /// sources. Temporary unknowns yield partial coverage and a gray ring in the absence of
    /// higher impact. Unsupported personal Antigravity counts separately and leaves supported
    /// aggregate health alone. Its default matrix cell is gray; enterprise is explicit.
    ///
    /// Compute live freshness from lastValidatedAt. On source failure, offline, or a stale
    /// validation, withhold cached live health while keeping the cached detail projection.
    /// Resolve components by provider and stable component ID; report missing targets.
    /// An ambiguously scoped event can affect the provider projection; component attribution
    /// requires a matching ID. Carry coverage and scope warnings alongside the observed health.
    func aggregate(
        targets: [StatusTargetRef],
        snapshots: [StatusProviderID: StatusProviderSnapshot],
        now: Date
    ) -> AggregatedOfficialStatus
}

public protocol OfficialStatusCrossDiagnoserProtocol: Sendable {
    /// Interpretation for display only. Keep official health and local evidence intact;
    /// neither the official observation store nor StabilityScoringPolicy consumes the result.
    func diagnose(
        local: ServiceWindowStats?,
        official: AggregatedOfficialStatus
    ) -> OfficialStatusCrossDiagnosis
}


