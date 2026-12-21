import Foundation
import PrismCore

public struct AnthropicStatusAdapter: StatusProviderAdapterProtocol {
    public let providerID: StatusProviderID = .anthropic
    public init() {}

    static let baseURL = URL(string: "https://status.claude.com/")!
    static let summaryURL = URL(string: "https://status.claude.com/api/v2/summary.json")!
    static let componentsURL = URL(string: "https://status.claude.com/api/v2/components.json")!
    static let incidentsURL = URL(string: "https://status.claude.com/api/v2/incidents.json")!
    static let rssURL = URL(string: "https://status.claude.com/history.rss")!

    static let rootGroupID = "anthropic.root"
    static let otherGroupID = "anthropic.other"

    public func fetch(
        purpose: StatusProviderFetchPurpose,
        cached: OfficialStatusCacheEntry?,
        client: any StatusSourceHTTPClientProtocol,
        transport: ProbeTransportRoute,
        now: Date
    ) async throws -> OfficialStatusCacheEntry {
        let cachedUsable = cached.map { entry in
            !entry.snapshot.productGroups.flatMap(\.components).isEmpty
        } ?? false
        var validators = cached?.conditionalHeaders ?? [:]
        var firstError: Error?

        var summary: StatuspageRawSummary?
        var summaryFrom304 = false

        // 1. Routine poll uses summary.json with ETag validation.
        do {
            let conditional = cachedUsable ? cached?.conditionalHeaders[Self.summaryURL] : nil
            let response = try await client.fetch(
                Self.summaryURL, providerID: .anthropic, resource: .summary,
                conditionalHeaders: conditional, transport: transport
            )
            switch response {
            case let .payload(data, responseValidators):
                validators = StatusAdapterSupport.mergeValidators(
                    base: validators, url: Self.summaryURL, response: responseValidators, wasNotModified: false
                )
                summary = try StatusAdapterSupport.decode(StatuspageRawSummary.self, from: data)
            case let .notModified(responseValidators):
                validators = StatusAdapterSupport.mergeValidators(
                    base: validators, url: Self.summaryURL, response: responseValidators, wasNotModified: true
                )
                if cachedUsable, let cached {
                    summaryFrom304 = true
                    _ = cached
                } else {
                    // An unusable cache cannot validate a 304; retry without validators.
                    let retry = try await client.fetch(
                        Self.summaryURL, providerID: .anthropic, resource: .summary,
                        conditionalHeaders: nil, transport: transport
                    )
                    switch retry {
                    case let .payload(data, responseValidators):
                        validators = StatusAdapterSupport.mergeValidators(
                            base: validators, url: Self.summaryURL, response: responseValidators, wasNotModified: false
                        )
                        summary = try StatusAdapterSupport.decode(StatuspageRawSummary.self, from: data)
                    case let .notModified(responseValidators):
                        validators = StatusAdapterSupport.mergeValidators(
                            base: validators, url: Self.summaryURL, response: responseValidators, wasNotModified: true
                        )
                        firstError = StatusAdapterSupport.preferredError(firstError, new: StatusAdapterError.invalidPayload)
                    }
                }
            }
        } catch {
            firstError = StatusAdapterSupport.preferredError(firstError, new: error)
        }

        if summaryFrom304, let cached {
            return try await reuseCachedAfterSummary304(
                cached: cached, purpose: purpose, client: client, transport: transport,
                now: now, validators: &validators, firstError: &firstError
            )
        }

        guard let rawSummary = summary else {
            // Summary failed: try components.json as a degraded JSON source, then RSS.
            if let fallback = try await tryComponentsFallback(
                cached: cached, cachedUsable: cachedUsable, client: client, transport: transport,
                now: now, validators: &validators, firstError: &firstError
            ) {
                return fallback
            }
            return try await fetchRSSFallback(
                cached: cached, cachedUsable: cachedUsable, client: client, transport: transport,
                now: now, validators: validators, priorError: firstError
            )
        }

        // 2. Build summary incidents.
        let summaryComponentList = rawSummary.components ?? []
        var summaryActive: [ServiceIncident] = []
        var summaryResolved: [ServiceIncident] = []
        for raw in rawSummary.incidents ?? [] {
            guard let incident = StatusAdapterSupport.mapStatuspageIncident(
                raw, providerID: .anthropic, sourceKind: .officialStatuspageJSON,
                baseURL: Self.baseURL, extraAllowedHosts: ["stspg.io"], now: now
            ) else { continue }
            if isActive(incident, now: now) {
                summaryActive.append(incident)
            } else {
                summaryResolved.append(incident)
            }
        }
        var summaryScheduled: [ServiceIncident] = []
        for raw in rawSummary.scheduledMaintenances ?? [] {
            if let maintenance = StatusAdapterSupport.mapStatuspageIncident(
                raw, providerID: .anthropic, sourceKind: .officialStatuspageJSON,
                baseURL: Self.baseURL, extraAllowedHosts: ["stspg.io"], asMaintenance: true, now: now
            ) {
                summaryScheduled.append(maintenance)
            }
        }

        // 3. Fetch components.json when starting, on explicit history demand, or when summary lacks components.
        var rawComponents: [StatuspageRawComponent] = summaryComponentList
        var componentsFromSummary = !summaryComponentList.isEmpty
        var cachedGroupsReuse: [ServiceProductGroup]?
        let needsComponentsFetch = purpose == .startup
            || purpose == .history
            || cached == nil
            || summaryComponentList.isEmpty

        if needsComponentsFetch {
            do {
                let conditional = cachedUsable ? cached?.conditionalHeaders[Self.componentsURL] : nil
                let response = try await client.fetch(
                    Self.componentsURL, providerID: .anthropic, resource: .catalog,
                    conditionalHeaders: conditional, transport: transport
                )
                switch response {
                case let .payload(data, responseValidators):
                    validators = StatusAdapterSupport.mergeValidators(
                        base: validators, url: Self.componentsURL, response: responseValidators, wasNotModified: false
                    )
                    let decoded = try StatusAdapterSupport.decode(StatuspageRawComponentsResponse.self, from: data)
                    let list = decoded.components ?? []
                    if list.isEmpty {
                        firstError = StatusAdapterSupport.preferredError(firstError, new: StatusAdapterError.emptyComponentCatalog)
                    } else {
                        rawComponents = list
                        componentsFromSummary = false
                    }
                case let .notModified(responseValidators):
                    validators = StatusAdapterSupport.mergeValidators(
                        base: validators, url: Self.componentsURL, response: responseValidators, wasNotModified: true
                    )
                    if cachedUsable, let cached {
                        cachedGroupsReuse = cached.snapshot.productGroups
                    } else {
                        let retry = try await client.fetch(
                            Self.componentsURL, providerID: .anthropic, resource: .catalog,
                            conditionalHeaders: nil, transport: transport
                        )
                        switch retry {
                        case let .payload(data, responseValidators):
                            validators = StatusAdapterSupport.mergeValidators(
                                base: validators, url: Self.componentsURL, response: responseValidators, wasNotModified: false
                            )
                            let decoded = try StatusAdapterSupport.decode(StatuspageRawComponentsResponse.self, from: data)
                            let list = decoded.components ?? []
                            if list.isEmpty {
                                firstError = StatusAdapterSupport.preferredError(firstError, new: StatusAdapterError.emptyComponentCatalog)
                            } else {
                                rawComponents = list
                                componentsFromSummary = false
                            }
                        case let .notModified(responseValidators):
                            validators = StatusAdapterSupport.mergeValidators(
                                base: validators, url: Self.componentsURL, response: responseValidators, wasNotModified: true
                            )
                            firstError = StatusAdapterSupport.preferredError(firstError, new: StatusAdapterError.invalidPayload)
                        }
                    }
                }
            } catch {
                firstError = StatusAdapterSupport.preferredError(firstError, new: error)
            }
        }

        // 4. Incidents.json on startup / history / active change.
        let cachedActiveIDs = Set(cached?.snapshot.activeIncidents.map(\.id) ?? [])
        let summaryActiveIDs = Set(summaryActive.map(\.id))
        let shouldFetchIncidents = purpose == .startup
            || purpose == .history
            || cached == nil
            || summaryActiveIDs != cachedActiveIDs

        var activeIncidents = summaryActive
        var resolvedIncidents = summaryResolved
        var scheduledMaintenances = rawSummary.scheduledMaintenances != nil
            ? summaryScheduled
            : (cached?.snapshot.scheduledMaintenances ?? [])

        if shouldFetchIncidents {
            do {
                let conditional = cachedUsable ? cached?.conditionalHeaders[Self.incidentsURL] : nil
                let response = try await client.fetch(
                    Self.incidentsURL, providerID: .anthropic, resource: .incidents,
                    conditionalHeaders: conditional, transport: transport
                )
                switch response {
                case let .payload(data, responseValidators):
                    validators = StatusAdapterSupport.mergeValidators(
                        base: validators, url: Self.incidentsURL, response: responseValidators, wasNotModified: false
                    )
                    let mapped = try StatusAdapterSupport.decodeStatuspageIncidentList(
                        data, providerID: .anthropic, sourceKind: .officialStatuspageJSON,
                        baseURL: Self.baseURL, extraAllowedHosts: ["stspg.io"], now: now
                    )
                    let deduped = deduplicateIncidents(mapped)
                    activeIncidents = deduped.filter { isActive($0, now: now) }
                    resolvedIncidents = deduped.filter { !isActive($0, now: now) }
                case let .notModified(responseValidators):
                    validators = StatusAdapterSupport.mergeValidators(
                        base: validators, url: Self.incidentsURL, response: responseValidators, wasNotModified: true
                    )
                    if let cached {
                        activeIncidents = cached.snapshot.activeIncidents
                        resolvedIncidents = cached.snapshot.recentResolvedIncidents
                        if rawSummary.scheduledMaintenances == nil {
                            scheduledMaintenances = cached.snapshot.scheduledMaintenances
                        }
                    } else {
                        firstError = StatusAdapterSupport.preferredError(firstError, new: StatusAdapterError.invalidPayload)
                    }
                }
            } catch {
                firstError = StatusAdapterSupport.preferredError(firstError, new: error)
                if resolvedIncidents.isEmpty, let cached {
                    resolvedIncidents = cached.snapshot.recentResolvedIncidents
                }
            }
        } else if resolvedIncidents.isEmpty, let cached {
            let activeAndSummaryIDs = Set(activeIncidents.map(\.id)).union(summaryResolved.map(\.id))
            resolvedIncidents = cached.snapshot.recentResolvedIncidents.filter { !activeAndSummaryIDs.contains($0.id) }
        }

        // 5. Build the nested component tree.
        let allIncidentsForLinks = activeIncidents + resolvedIncidents
        var summaryMissingIDs: [String] = []
        if !componentsFromSummary && !summaryComponentList.isEmpty {
            let summaryIDs = Set(summaryComponentList.compactMap { $0.id?.trimmingCharacters(in: .whitespacesAndNewlines) })
            summaryMissingIDs = rawComponents
                .compactMap { $0.id?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && !summaryIDs.contains($0) }
        }

        var productGroups: [ServiceProductGroup] = []
        var allComponents: [ServiceComponent] = []
        var unknownComponentIDs: [String] = []

        if let cachedGroupsReuse, rawComponents.isEmpty {
            productGroups = cachedGroupsReuse.map { group in
                var refreshed = group
                refreshed.components = group.components.map { component in
                    var updated = component
                    updated.relatedIncidentIDs = allIncidentsForLinks
                        .filter { $0.affectedComponentIDs.contains(component.id) }
                        .map(\.id)
                    return updated
                }
                return StatusAdapterSupport.makeProductGroup(
                    id: refreshed.id,
                    providerID: refreshed.providerID,
                    displayName: refreshed.displayName,
                    localizedName: refreshed.localizedName,
                    components: refreshed.components,
                    officialGroupStatus: refreshed.officialGroupStatus,
                    isOtherFallbackGroup: refreshed.isOtherFallbackGroup,
                    aggregateOverride: StatusAdapterSupport.aggregateState(for: refreshed.components.map(\.currentStatus))
                )
            }
            allComponents = productGroups.flatMap(\.components)
            unknownComponentIDs = cached?.snapshot.schemaDiagnostics?.unknownComponentIDs ?? []
        } else if !rawComponents.isEmpty {
            let built = ClaudeTreeBuilder.build(
                rawComponents: rawComponents,
                allIncidents: allIncidentsForLinks,
                providerID: .anthropic
            )
            productGroups = built.groups
            allComponents = built.allComponents
            unknownComponentIDs = built.unknownComponentIDs
        } else {
            // Empty 200 component list is a data anomaly; try RSS rather than showing healthy.
            return try await fetchRSSFallback(
                cached: cached, cachedUsable: cachedUsable, client: client, transport: transport,
                now: now, validators: validators,
                priorError: firstError ?? StatusAdapterError.emptyComponentCatalog
            )
        }

        // 6. Overall health: worst component, active incident or indicator.
        var worst = StatusAdapterSupport.aggregateState(for: allComponents.map(\.currentStatus))
        for incident in activeIncidents where !incident.lifecycleStage.isTerminal {
            if incident.healthImpact.severityRank > worst.severityRank {
                worst = incident.healthImpact
            }
        }
        let indicatorMapped = rawSummary.status?.indicator.flatMap { StatuspageMapping.indicatorHealth($0) }
        if let indicatorMapped, indicatorMapped.severityRank > worst.severityRank {
            worst = indicatorMapped
        }
        if allComponents.isEmpty {
            worst = .unknown
        }
        summaryMissingIDs.sort()
        unknownComponentIDs.sort()
        let diagnostics = StatusSchemaDiagnostics(
            summaryMissingIDs: summaryMissingIDs,
            unknownComponentIDs: unknownComponentIDs,
            missingWhitelistProductIDs: []
        )
        let snapshot = StatusProviderSnapshot(
            id: .anthropic,
            displayName: StatusProviderID.anthropic.displayName,
            officialURL: StatusProviderID.anthropic.officialURL,
            statusSource: .officialStatuspageJSON,
            sourceConfidence: .componentLevelVerified,
            overallStatus: worst,
            officialReportedOverallStatus: indicatorMapped,
            productGroups: productGroups,
            activeIncidents: activeIncidents,
            recentResolvedIncidents: resolvedIncidents,
            scheduledMaintenances: scheduledMaintenances,
            freshness: .fresh,
            schemaDiagnostics: diagnostics,
            isIncidentSummaryUnavailable: false
        )
        return StatusAdapterSupport.finalize(candidate: snapshot, cached: cached, now: now, validators: validators)
    }

    // MARK: - Summary 304 reuse

    private func reuseCachedAfterSummary304(
        cached: OfficialStatusCacheEntry,
        purpose: StatusProviderFetchPurpose,
        client: any StatusSourceHTTPClientProtocol,
        transport: ProbeTransportRoute,
        now: Date,
        validators: inout [URL: StatusConditionalHeaders],
        firstError: inout Error?
    ) async throws -> OfficialStatusCacheEntry {
        var snapshot = cached.snapshot
        var changedIncidents = false
        let shouldFetchIncidents = purpose == .startup || purpose == .history
        if shouldFetchIncidents {
            do {
                let conditional = cached.snapshot.productGroups.isEmpty ? nil : cached.conditionalHeaders[Self.incidentsURL]
                let response = try await client.fetch(
                    Self.incidentsURL, providerID: .anthropic, resource: .incidents,
                    conditionalHeaders: conditional, transport: transport
                )
                switch response {
                case let .payload(data, responseValidators):
                    validators = StatusAdapterSupport.mergeValidators(
                        base: validators, url: Self.incidentsURL, response: responseValidators, wasNotModified: false
                    )
                    let mapped = try StatusAdapterSupport.decodeStatuspageIncidentList(
                        data, providerID: .anthropic, sourceKind: .officialStatuspageJSON,
                        baseURL: Self.baseURL, extraAllowedHosts: ["stspg.io"], now: now
                    )
                    let deduped = deduplicateIncidents(mapped)
                    let active = deduped.filter { isActive($0, now: now) }
                    let resolved = deduped.filter { !isActive($0, now: now) }
                    if active != snapshot.activeIncidents || resolved != snapshot.recentResolvedIncidents {
                        snapshot.activeIncidents = active
                        snapshot.recentResolvedIncidents = resolved
                        changedIncidents = true
                    }
                case let .notModified(responseValidators):
                    validators = StatusAdapterSupport.mergeValidators(
                        base: validators, url: Self.incidentsURL, response: responseValidators, wasNotModified: true
                    )
                }
            } catch {
                firstError = StatusAdapterSupport.preferredError(firstError, new: error)
            }
        }
        if !changedIncidents {
            return StatusAdapterSupport.reusedAfterNotModified(
                cached: snapshot, now: now, validators: validators
            )
        }
        var worst = StatusAdapterSupport.aggregateState(
            for: snapshot.productGroups.flatMap(\.components).map(\.currentStatus)
        )
        for incident in snapshot.activeIncidents where !incident.lifecycleStage.isTerminal {
            if incident.healthImpact.severityRank > worst.severityRank {
                worst = incident.healthImpact
            }
        }
        if let indicator = snapshot.officialReportedOverallStatus, indicator.severityRank > worst.severityRank {
            worst = indicator
        }
        snapshot.overallStatus = worst
        return StatusAdapterSupport.finalize(candidate: snapshot, cached: cached, now: now, validators: validators)
    }

    // MARK: - Components-only JSON fallback

    private func tryComponentsFallback(
        cached: OfficialStatusCacheEntry?,
        cachedUsable: Bool,
        client: any StatusSourceHTTPClientProtocol,
        transport: ProbeTransportRoute,
        now: Date,
        validators: inout [URL: StatusConditionalHeaders],
        firstError: inout Error?
    ) async throws -> OfficialStatusCacheEntry? {
        do {
            let conditional = cachedUsable ? cached?.conditionalHeaders[Self.componentsURL] : nil
            let response = try await client.fetch(
                Self.componentsURL, providerID: .anthropic, resource: .catalog,
                conditionalHeaders: conditional, transport: transport
            )
            switch response {
            case let .payload(data, responseValidators):
                validators = StatusAdapterSupport.mergeValidators(
                    base: validators, url: Self.componentsURL, response: responseValidators, wasNotModified: false
                )
                let decoded = try StatusAdapterSupport.decode(StatuspageRawComponentsResponse.self, from: data)
                let list = decoded.components ?? []
                guard !list.isEmpty else {
                    firstError = StatusAdapterSupport.preferredError(firstError, new: StatusAdapterError.emptyComponentCatalog)
                    return nil
                }
                let cachedIncidents = cached?.snapshot.activeIncidents ?? []
                let cachedResolved = cached?.snapshot.recentResolvedIncidents ?? []
                let built = ClaudeTreeBuilder.build(
                    rawComponents: list,
                    allIncidents: cachedIncidents + cachedResolved,
                    providerID: .anthropic
                )
                var worst = StatusAdapterSupport.aggregateState(for: built.allComponents.map(\.currentStatus))
                for incident in cachedIncidents where !incident.lifecycleStage.isTerminal {
                    if incident.healthImpact.severityRank > worst.severityRank { worst = incident.healthImpact }
                }
                if built.allComponents.isEmpty { worst = .unknown }
                let snapshot = StatusProviderSnapshot(
                    id: .anthropic,
                    displayName: StatusProviderID.anthropic.displayName,
                    officialURL: StatusProviderID.anthropic.officialURL,
                    statusSource: .officialStatuspageJSON,
                    sourceConfidence: .componentLevelVerified,
                    overallStatus: worst,
                    officialReportedOverallStatus: nil,
                    productGroups: built.groups,
                    activeIncidents: cachedIncidents,
                    recentResolvedIncidents: cachedResolved,
                    scheduledMaintenances: cached?.snapshot.scheduledMaintenances ?? [],
                    freshness: .fresh,
                    schemaDiagnostics: StatusSchemaDiagnostics(
                        summaryMissingIDs: [],
                        unknownComponentIDs: built.unknownComponentIDs.sorted(),
                        missingWhitelistProductIDs: []
                    ),
                    isIncidentSummaryUnavailable: true
                )
                return StatusAdapterSupport.finalize(candidate: snapshot, cached: cached, now: now, validators: validators)
            case let .notModified(responseValidators):
                validators = StatusAdapterSupport.mergeValidators(
                    base: validators, url: Self.componentsURL, response: responseValidators, wasNotModified: true
                )
                // components 304 alone cannot validate a failed summary; retry without validators.
                let retry = try await client.fetch(
                    Self.componentsURL, providerID: .anthropic, resource: .catalog,
                    conditionalHeaders: nil, transport: transport
                )
                if case let .payload(data, responseValidators) = retry {
                    validators = StatusAdapterSupport.mergeValidators(
                        base: validators, url: Self.componentsURL, response: responseValidators, wasNotModified: false
                    )
                    let decoded = try StatusAdapterSupport.decode(StatuspageRawComponentsResponse.self, from: data)
                    let list = decoded.components ?? []
                    guard !list.isEmpty else {
                        firstError = StatusAdapterSupport.preferredError(firstError, new: StatusAdapterError.emptyComponentCatalog)
                        return nil
                    }
                    let cachedIncidents = cached?.snapshot.activeIncidents ?? []
                    let cachedResolved = cached?.snapshot.recentResolvedIncidents ?? []
                    let built = ClaudeTreeBuilder.build(
                        rawComponents: list, allIncidents: cachedIncidents + cachedResolved, providerID: .anthropic
                    )
                    var worst = StatusAdapterSupport.aggregateState(for: built.allComponents.map(\.currentStatus))
                    for incident in cachedIncidents where !incident.lifecycleStage.isTerminal {
                        if incident.healthImpact.severityRank > worst.severityRank { worst = incident.healthImpact }
                    }
                    if built.allComponents.isEmpty { worst = .unknown }
                    let snapshot = StatusProviderSnapshot(
                        id: .anthropic,
                        displayName: StatusProviderID.anthropic.displayName,
                        officialURL: StatusProviderID.anthropic.officialURL,
                        statusSource: .officialStatuspageJSON,
                        sourceConfidence: .componentLevelVerified,
                        overallStatus: worst,
                        officialReportedOverallStatus: nil,
                        productGroups: built.groups,
                        activeIncidents: cachedIncidents,
                        recentResolvedIncidents: cachedResolved,
                        scheduledMaintenances: cached?.snapshot.scheduledMaintenances ?? [],
                        freshness: .fresh,
                        schemaDiagnostics: StatusSchemaDiagnostics(
                            summaryMissingIDs: [],
                            unknownComponentIDs: built.unknownComponentIDs.sorted(),
                            missingWhitelistProductIDs: []
                        ),
                        isIncidentSummaryUnavailable: true
                    )
                    return StatusAdapterSupport.finalize(candidate: snapshot, cached: cached, now: now, validators: validators)
                }
                return nil
            }
        } catch {
            firstError = StatusAdapterSupport.preferredError(firstError, new: error)
            return nil
        }
    }

    // MARK: - RSS fallback

    private func fetchRSSFallback(
        cached: OfficialStatusCacheEntry?,
        cachedUsable: Bool,
        client: any StatusSourceHTTPClientProtocol,
        transport: ProbeTransportRoute,
        now: Date,
        validators: [URL: StatusConditionalHeaders],
        priorError: Error?
    ) async throws -> OfficialStatusCacheEntry {
        var mergedValidators = validators
        let cachedIsRSS = cached?.snapshot.statusSource == .officialRSSFallback
        let rssValidator = cachedIsRSS ? cached?.conditionalHeaders[Self.rssURL] : nil
        do {
            let response = try await client.fetch(
                Self.rssURL, providerID: .anthropic, resource: .rss,
                conditionalHeaders: rssValidator, transport: transport
            )
            var feed: RSSAtomFeed
            switch response {
            case let .payload(data, responseValidators):
                mergedValidators = StatusAdapterSupport.mergeValidators(
                    base: mergedValidators, url: Self.rssURL, response: responseValidators, wasNotModified: false
                )
                feed = try RSSAtomParser().parse(data: data, allowedHTTPSHosts: ["status.claude.com"])
            case let .notModified(responseValidators):
                mergedValidators = StatusAdapterSupport.mergeValidators(
                    base: mergedValidators, url: Self.rssURL, response: responseValidators, wasNotModified: true
                )
                if let cached, cachedIsRSS {
                    return StatusAdapterSupport.reusedAfterNotModified(
                        cached: cached.snapshot, now: now, validators: mergedValidators
                    )
                }
                let retry = try await client.fetch(
                    Self.rssURL, providerID: .anthropic, resource: .rss,
                    conditionalHeaders: nil, transport: transport
                )
                switch retry {
                case let .payload(data, responseValidators):
                    mergedValidators = StatusAdapterSupport.mergeValidators(
                        base: mergedValidators, url: Self.rssURL, response: responseValidators, wasNotModified: false
                    )
                    feed = try RSSAtomParser().parse(data: data, allowedHTTPSHosts: ["status.claude.com"])
                case let .notModified(responseValidators):
                    mergedValidators = StatusAdapterSupport.mergeValidators(
                        base: mergedValidators, url: Self.rssURL, response: responseValidators, wasNotModified: true
                    )
                    throw StatusAdapterError.invalidPayload
                }
            }
            var incidents: [ServiceIncident] = []
            for item in feed.items {
                if let incident = mapRSSItem(item, now: now) {
                    incidents.append(incident)
                }
            }
            let deduped = deduplicateIncidents(incidents)
            let active = deduped.filter { isActive($0, now: now) }
            let resolved = deduped.filter { !isActive($0, now: now) }
            var worst: OfficialHealthState = active.isEmpty ? .noActiveIncident : .operational
            for incident in active where incident.healthImpact.severityRank > worst.severityRank {
                worst = incident.healthImpact
            }
            if active.isEmpty { worst = .noActiveIncident }
            let snapshot = StatusProviderSnapshot(
                id: .anthropic,
                displayName: StatusProviderID.anthropic.displayName,
                officialURL: StatusProviderID.anthropic.officialURL,
                statusSource: .officialRSSFallback,
                sourceConfidence: .incidentFeedOnly,
                overallStatus: worst,
                officialReportedOverallStatus: nil,
                productGroups: [],
                activeIncidents: active,
                recentResolvedIncidents: resolved,
                scheduledMaintenances: [],
                freshness: .fresh,
                schemaDiagnostics: nil,
                isIncidentSummaryUnavailable: true
            )
            return StatusAdapterSupport.finalize(candidate: snapshot, cached: cached, now: now, validators: mergedValidators)
        } catch {
            if let priorError { throw priorError }
            throw error
        }
    }

    private func mapRSSItem(_ item: RSSAtomItem, now: Date) -> ServiceIncident? {
        let body = item.bodyText
        // Explicit structured stage labels take priority over narrative keywords.
        let stageLabel = RSSContentInterpreter.firstStrongStage(in: body)
            ?? RSSContentInterpreter.firstStatusLabel(in: body)
        let stage: IncidentLifecycleStage
        if let stageLabel {
            stage = StatuspageMapping.lifecycleStage(stageLabel)
        } else {
            stage = .unknown
        }
        let active = !stage.isTerminal
        let published = item.publishedAt ?? item.updatedAt ?? now
        let id: String
        if let link = item.link, let last = link.pathComponents.last, !last.isEmpty {
            id = last
        } else if let guid = item.guid, !guid.isEmpty {
            id = guid.components(separatedBy: "/").last ?? guid
        } else {
            id = "anthropic-rss-\(abs(item.title.hashValue))"
        }
        let health: OfficialHealthState = .degradedPerformance
        return ServiceIncident(
            id: id,
            providerID: .anthropic,
            title: StatusAdapterSupport.truncate(item.title.isEmpty ? "Claude incident" : item.title, limit: 120),
            summary: StatusAdapterSupport.truncate(body),
            severity: .minor,
            lifecycleStage: stage,
            healthImpact: health,
            affectedComponentIDs: [],
            affectedComponentNames: [],
            hasAmbiguousGlobalScope: active,
            startedAt: published,
            updatedAt: published,
            resolvedAt: active ? nil : published,
            officialURL: item.link,
            updates: [],
            sourceKind: .officialRSSFallback,
            isInformational: false
        )
    }

    private func deduplicateIncidents(_ incidents: [ServiceIncident]) -> [ServiceIncident] {
        var order: [String] = []
        var byID: [String: ServiceIncident] = [:]
        for incident in incidents {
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

    private func isActive(_ incident: ServiceIncident, now: Date) -> Bool {
        if let resolvedAt = incident.resolvedAt {
            return resolvedAt > now
        }
        return !incident.lifecycleStage.isTerminal
    }
}

// MARK: - Claude nested component tree builder

private struct ClaudeTreeBuilder {
    struct Result {
        var groups: [ServiceProductGroup]
        var allComponents: [ServiceComponent]
        var unknownComponentIDs: [String]
    }

    struct Node {
        let id: String
        let name: String
        let isGroup: Bool
        let officialStatus: OfficialHealthState
        let rawStatus: String?
        let position: Int?
        let rawDescription: String?
        let rawUpdatedAt: Date?
        let rawGroupID: String?
        let childIDs: [String]
    }

    static func build(
        rawComponents: [StatuspageRawComponent],
        allIncidents: [ServiceIncident],
        providerID: StatusProviderID
    ) -> Result {
        var order: [String] = []
        var nodes: [String: Node] = [:]
        for raw in rawComponents {
            guard let id = raw.id?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else { continue }
            if nodes[id] != nil { continue }
            let name = raw.name?.trimmingCharacters(in: .whitespacesAndNewlines)
            let node = Node(
                id: id,
                name: (name?.isEmpty ?? true) ? id : name!,
                isGroup: raw.group ?? false,
                officialStatus: StatuspageMapping.health(fromRawStatus: raw.status),
                rawStatus: raw.status,
                position: raw.position,
                rawDescription: raw.description,
                rawUpdatedAt: OfficialDateParser.parse(raw.updatedAt),
                rawGroupID: raw.groupID?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty,
                childIDs: raw.components ?? []
            )
            nodes[id] = node
            order.append(id)
        }
        guard !nodes.isEmpty else {
            return Result(groups: [], allComponents: [], unknownComponentIDs: [])
        }

        // Parent assignment uses group_id as the authority; group.components is only an order reference.
        var parent: [String: String] = [:]
        var orphanIDs: [String] = []
        var cycleIDs: [String] = []
        for id in order {
            guard let node = nodes[id], let groupID = node.rawGroupID else { continue }
            if groupID == id {
                cycleIDs.append(id)
                continue
            }
            if let parentNode = nodes[groupID], parentNode.isGroup {
                parent[id] = groupID
            } else {
                orphanIDs.append(id)
            }
        }
        // Cycle protection: detach any node participating in a parent cycle.
        for id in order {
            var seen = Set<String>()
            var current: String? = id
            while let cur = current, let par = parent[cur] {
                if seen.contains(par) {
                    parent.removeValue(forKey: cur)
                    cycleIDs.append(cur)
                    break
                }
                seen.insert(cur)
                if seen.contains(cur) && par == cur {
                    parent.removeValue(forKey: cur)
                    cycleIDs.append(cur)
                    break
                }
                current = par
            }
        }
        var orphanSet = Set(orphanIDs)
        for id in order {
            guard let node = nodes[id], !node.isGroup, let groupID = node.rawGroupID else { continue }
            if parent[id] == nil {
                orphanSet.insert(id)
                _ = groupID
            }
        }
        // Group nodes that lost their parent (missing / cycle) remain top-level containers.
        let orphanList = order.filter { orphanSet.contains($0) && nodes[$0]?.isGroup == false }

        func sortedIDs(_ ids: [String], parent parentID: String?) -> [String] {
            var referenceOrder: [String: Int] = [:]
            if let parentID, let parentNode = nodes[parentID] {
                for (index, childID) in parentNode.childIDs.enumerated() where referenceOrder[childID] == nil {
                    referenceOrder[childID] = index
                }
            }
            return ids.sorted { lhs, rhs in
                let lhsOrder = referenceOrder[lhs] ?? Int.max
                let rhsOrder = referenceOrder[rhs] ?? Int.max
                if lhsOrder != rhsOrder { return lhsOrder < rhsOrder }
                let lnode = nodes[lhs]!
                let rnode = nodes[rhs]!
                let lpos = lnode.position ?? Int.max
                let rpos = rnode.position ?? Int.max
                if lpos != rpos { return lpos < rpos }
                if lnode.name != rnode.name { return lnode.name < rnode.name }
                return lhs < rhs
            }
        }

        var childrenByParent: [String: [String]] = [:]
        var rootIDs: [String] = []
        for id in order {
            if orphanSet.contains(id) && nodes[id]?.isGroup == false { continue }
            if let par = parent[id], nodes[par] != nil {
                childrenByParent[par, default: []].append(id)
            } else {
                rootIDs.append(id)
            }
        }

        func derivedState(_ id: String, path: inout Set<String>) -> OfficialHealthState {
            guard let node = nodes[id] else { return .unknown }
            guard !path.contains(id) else { return .unknown }
            path.insert(id)
            defer { path.remove(id) }
            let childIDs = sortedIDs(childrenByParent[id] ?? [], parent: id)
            if childIDs.isEmpty {
                let status = node.officialStatus
                return status == .unknown ? .unknown : status
            }
            var states: [OfficialHealthState] = [node.officialStatus]
            for childID in childIDs {
                states.append(derivedState(childID, path: &path))
            }
            return StatusAdapterSupport.aggregateState(for: states)
        }

        let incidentMap: [String: [String]] = {
            var map: [String: [String]] = [:]
            for incident in allIncidents {
                for componentID in incident.affectedComponentIDs where !componentID.isEmpty {
                    map[componentID, default: []].append(incident.id)
                }
            }
            return map
        }()

        func makeComponent(
            id: String,
            groupID: String,
            parentGroupComponentID: String?
        ) -> ServiceComponent {
            let node = nodes[id]!
            var description: String?
            if node.isGroup {
                let childIDs = sortedIDs(childrenByParent[id] ?? [], parent: id)
                var states: [OfficialHealthState] = []
                for childID in childIDs {
                    var path = Set<String>()
                    states.append(derivedState(childID, path: &path))
                }
                let derived = StatusAdapterSupport.aggregateState(for: states)
                if !childIDs.isEmpty, derived.severityRank >= OfficialHealthState.underMaintenance.severityRank {
                    description = "子组件异常（派生）"
                } else if let raw = node.rawDescription, !raw.isEmpty {
                    description = StatusAdapterSupport.truncate(raw)
                }
            } else if let raw = node.rawDescription, !raw.isEmpty {
                description = StatusAdapterSupport.truncate(raw)
            } else if node.officialStatus == .unknown, let raw = node.rawStatus, !raw.isEmpty {
                description = raw
            }
            return ServiceComponent(
                id: id,
                providerID: providerID,
                groupID: groupID,
                displayName: node.name,
                officialName: node.name,
                position: node.position,
                currentStatus: node.officialStatus,
                statusDescription: description,
                lastUpdated: node.rawUpdatedAt,
                relatedIncidentIDs: incidentMap[id] ?? [],
                dataSource: .officialStatuspageJSON,
                isLeaf: !node.isGroup,
                parentGroupComponentID: parentGroupComponentID,
                isPersonalScopeUnavailable: false
            )
        }

        var groups: [ServiceProductGroup] = []
        var allComponents: [ServiceComponent] = []

        let sortedRoots = sortedIDs(rootIDs, parent: nil)
        if !sortedRoots.isEmpty {
            let rootComponents = sortedRoots.map { id in
                makeComponent(id: id, groupID: AnthropicStatusAdapter.rootGroupID, parentGroupComponentID: nil)
            }
            allComponents.append(contentsOf: rootComponents)
            var rootStates: [OfficialHealthState] = []
            for id in sortedRoots {
                var path = Set<String>()
                rootStates.append(derivedState(id, path: &path))
            }
            let rootGroup = StatusAdapterSupport.makeProductGroup(
                id: AnthropicStatusAdapter.rootGroupID,
                providerID: providerID,
                displayName: "Claude",
                components: rootComponents,
                officialGroupStatus: nil,
                aggregateOverride: StatusAdapterSupport.aggregateState(for: rootStates)
            )
            groups.append(rootGroup)

            // Append nested product groups for every group node with children.
            func appendNestedGroups(forGroupNodeID groupNodeID: String) {
                guard let node = nodes[groupNodeID], node.isGroup else { return }
                let childIDs = sortedIDs(childrenByParent[groupNodeID] ?? [], parent: groupNodeID)
                guard !childIDs.isEmpty else { return }
                let childComponents = childIDs.map { childID in
                    makeComponent(id: childID, groupID: groupNodeID, parentGroupComponentID: groupNodeID)
                }
                allComponents.append(contentsOf: childComponents)
                var childStates: [OfficialHealthState] = []
                for childID in childIDs {
                    var path = Set<String>()
                    childStates.append(derivedState(childID, path: &path))
                }
                let derivedGroupStatus = StatusAdapterSupport.aggregateState(for: childStates)
                let nestedGroup = StatusAdapterSupport.makeProductGroup(
                    id: groupNodeID,
                    providerID: providerID,
                    displayName: node.name,
                    components: childComponents,
                    officialGroupStatus: node.officialStatus,
                    aggregateOverride: derivedGroupStatus
                )
                groups.append(nestedGroup)
                for childID in childIDs where nodes[childID]?.isGroup == true {
                    appendNestedGroups(forGroupNodeID: childID)
                }
            }
            for id in sortedRoots where nodes[id]?.isGroup == true {
                appendNestedGroups(forGroupNodeID: id)
            }
        }

        if !orphanList.isEmpty {
            let sortedOrphans = sortedIDs(orphanList, parent: nil)
            let orphanComponents = sortedOrphans.map { id in
                makeComponent(id: id, groupID: AnthropicStatusAdapter.otherGroupID, parentGroupComponentID: nil)
            }
            allComponents.append(contentsOf: orphanComponents)
            let otherGroup = StatusAdapterSupport.makeProductGroup(
                id: AnthropicStatusAdapter.otherGroupID,
                providerID: providerID,
                displayName: "其他组件",
                components: orphanComponents,
                officialGroupStatus: nil,
                isOtherFallbackGroup: true
            )
            groups.append(otherGroup)
        }

        var unknown = Set<String>()
        for id in orphanList { unknown.insert(id) }
        for id in cycleIDs { unknown.insert(id) }
        return Result(
            groups: groups,
            allComponents: allComponents,
            unknownComponentIDs: Array(unknown)
        )
    }
}

private extension String {
    var nonEmpty: String? {
        guard !isEmpty else { return nil }
        return self
    }
}
