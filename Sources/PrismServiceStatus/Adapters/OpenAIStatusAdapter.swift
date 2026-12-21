import Foundation
import PrismCore

public enum StatusAdapterError: Error, Sendable, Equatable {
    case invalidPayload
    case emptyComponentCatalog
    case noUsableSource
    case unsupportedProvider
}

// MARK: - Shared raw Statuspage-compatible DTOs

struct StatuspageRawComponent: Sendable, Decodable {
    var id: String?
    var name: String?
    var status: String?
    var position: Int?
    var createdAt: String?
    var updatedAt: String?
    var group: Bool?
    var groupID: String?
    var components: [String]?
    var description: String?
    var showcase: Bool?
    var startDate: String?
    var onlyShowIfDegraded: Bool?

    enum CodingKeys: String, CodingKey {
        case id, name, status, position, group, description, showcase, components
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case groupID = "group_id"
        case startDate = "start_date"
        case onlyShowIfDegraded = "only_show_if_degraded"
    }
}

struct StatuspageRawStatus: Sendable, Decodable {
    var indicator: String?
    var description: String?
}

struct StatuspageRawPage: Sendable, Decodable {
    var id: String?
    var name: String?
    var url: String?
    var updatedAt: String?
    var timeZone: String?

    enum CodingKeys: String, CodingKey {
        case id, name, url
        case updatedAt = "updated_at"
        case timeZone = "time_zone"
    }
}

struct StatuspageRawIncidentComponent: Sendable, Decodable {
    var id: String?
    var name: String?
    var status: String?
    var group: Bool?
    var groupID: String?

    enum CodingKeys: String, CodingKey {
        case id, name, status, group
        case groupID = "group_id"
    }
}

struct StatuspageRawIncidentUpdate: Sendable, Decodable {
    var id: String?
    var status: String?
    var body: String?
    var createdAt: String?
    var updatedAt: String?
    var displayAt: String?

    enum CodingKeys: String, CodingKey {
        case id, status, body
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case displayAt = "display_at"
    }
}

struct StatuspageRawIncident: Sendable, Decodable {
    var id: String?
    var name: String?
    var status: String?
    var impact: String?
    var createdAt: String?
    var updatedAt: String?
    var startedAt: String?
    var resolvedAt: String?
    var monitoringAt: String?
    var shortlink: String?
    var components: [StatuspageRawIncidentComponent]?
    var incidentUpdates: [StatuspageRawIncidentUpdate]?

    enum CodingKeys: String, CodingKey {
        case id, name, status, impact, components, shortlink
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case startedAt = "started_at"
        case resolvedAt = "resolved_at"
        case monitoringAt = "monitoring_at"
        case incidentUpdates = "incident_updates"
    }
}

struct StatuspageRawSummary: Sendable, Decodable {
    var page: StatuspageRawPage?
    var status: StatuspageRawStatus?
    var components: [StatuspageRawComponent]?
    var incidents: [StatuspageRawIncident]?
    var scheduledMaintenances: [StatuspageRawIncident]?

    enum CodingKeys: String, CodingKey {
        case page, status, components, incidents
        case scheduledMaintenances = "scheduled_maintenances"
    }
}

struct StatuspageRawComponentsResponse: Sendable, Decodable {
    var components: [StatuspageRawComponent]?
}

struct StatuspageRawIncidentsResponse: Sendable, Decodable {
    var page: StatuspageRawPage?
    var incidents: [StatuspageRawIncident]?
}

// MARK: - Shared adapter support

enum StatusAdapterSupport {
    static let statuspagePublicHosts: Set<String> = ["status.openai.com", "status.claude.com"]

    static func truncate(_ raw: String, limit: Int = OfficialStatusContract.persistedSummaryCharacterLimit) -> String {
        let collapsed = raw
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard collapsed.count > limit else { return collapsed }
        return String(collapsed.prefix(limit))
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw StatusAdapterError.invalidPayload
        }
    }

    static func preferredError(_ current: Error?, new: Error) -> Error {
        if let current {
            if current is StatusAdapterError, !(new is StatusAdapterError) { return new }
            return current
        }
        return new
    }

    static func contentFingerprint(of snapshot: StatusProviderSnapshot) -> Data? {
        var copy = snapshot
        copy.lastSuccessfulFetch = nil
        copy.lastValidatedAt = nil
        copy.lastAttemptAt = nil
        copy.lastFailureSummary = nil
        copy.freshness = .fresh
        copy.lastPayloadChangedAt = nil
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(copy)
    }

    static func finalize(
        candidate: StatusProviderSnapshot,
        cached: OfficialStatusCacheEntry?,
        now: Date,
        validators: [URL: StatusConditionalHeaders]
    ) -> OfficialStatusCacheEntry {
        var snapshot = candidate
        let newFingerprint = contentFingerprint(of: snapshot)
        let oldFingerprint = cached.flatMap { contentFingerprint(of: $0.snapshot) }
        let changed: Bool
        if let newFingerprint, let oldFingerprint {
            changed = newFingerprint != oldFingerprint
        } else {
            changed = cached == nil
        }
        snapshot.lastSuccessfulFetch = now
        snapshot.lastValidatedAt = now
        snapshot.lastAttemptAt = now
        snapshot.lastFailureSummary = nil
        snapshot.freshness = .fresh
        if changed {
            snapshot.lastPayloadChangedAt = now
        } else {
            snapshot.lastPayloadChangedAt = cached?.snapshot.lastPayloadChangedAt ?? now
        }
        return OfficialStatusCacheEntry(snapshot: snapshot, conditionalHeaders: validators)
    }

    static func reusedAfterNotModified(
        cached: StatusProviderSnapshot,
        now: Date,
        validators: [URL: StatusConditionalHeaders]
    ) -> OfficialStatusCacheEntry {
        var snapshot = cached
        snapshot.lastValidatedAt = now
        snapshot.lastAttemptAt = now
        snapshot.lastFailureSummary = nil
        snapshot.freshness = .fresh
        return OfficialStatusCacheEntry(snapshot: snapshot, conditionalHeaders: validators)
    }

    static func mergeValidators(
        base: [URL: StatusConditionalHeaders],
        url: URL,
        response: StatusConditionalHeaders,
        wasNotModified: Bool
    ) -> [URL: StatusConditionalHeaders] {
        var merged = base
        if response.eTag != nil || response.lastModified != nil {
            merged[url] = response
        } else if !wasNotModified {
            merged.removeValue(forKey: url)
        }
        return merged
    }

    static func aggregateState(for states: [OfficialHealthState]) -> OfficialHealthState {
        guard !states.isEmpty else { return .unknown }
        let covered = states.filter { $0 != .unsupportedSource }
        guard !covered.isEmpty else { return .unsupportedSource }
        let faults = covered.filter { $0.severityRank >= OfficialHealthState.underMaintenance.severityRank }
        if let worst = faults.max(by: { $0.severityRank < $1.severityRank }) {
            return worst
        }
        if covered.contains(where: { $0 == .unknown || $0 == .unavailable }) {
            return .unknown
        }
        if covered.contains(.noActiveIncident) {
            return .noActiveIncident
        }
        if covered.allSatisfy({ $0 == .operational }) {
            return .operational
        }
        return .unknown
    }

    static func healthyState(for providerID: StatusProviderID) -> OfficialHealthState {
        switch providerID {
        case .googleGemini, .googleAntigravity:
            return .noActiveIncident
        case .openai, .anthropic:
            return .operational
        }
    }

    static func counts(from states: [OfficialHealthState]) -> (operational: Int, noActive: Int, affected: Int, unknown: Int, unsupported: Int) {
        var operational = 0
        var noActive = 0
        var affected = 0
        var unknown = 0
        var unsupported = 0
        for state in states {
            switch state {
            case .operational: operational += 1
            case .noActiveIncident: noActive += 1
            case .underMaintenance, .degradedPerformance, .partialOutage, .majorOutage: affected += 1
            case .unsupportedSource: unsupported += 1
            case .unknown, .unavailable: unknown += 1
            }
        }
        return (operational, noActive, affected, unknown, unsupported)
    }

    static func makeProductGroup(
        id: String,
        providerID: StatusProviderID,
        displayName: String,
        localizedName: String? = nil,
        components: [ServiceComponent],
        officialGroupStatus: OfficialHealthState? = nil,
        isOtherFallbackGroup: Bool = false,
        aggregateOverride: OfficialHealthState? = nil
    ) -> ServiceProductGroup {
        let leafStates = components.filter(\.isLeaf).map(\.currentStatus)
        let countStates = leafStates.isEmpty ? components.map(\.currentStatus) : leafStates
        let counts = counts(from: countStates)
        let aggregate = aggregateOverride ?? aggregateState(for: countStates)
        return ServiceProductGroup(
            id: id,
            providerID: providerID,
            displayName: displayName,
            localizedName: localizedName,
            components: components,
            aggregateStatus: aggregate,
            officialGroupStatus: officialGroupStatus,
            operationalCount: counts.operational,
            noActiveIncidentCount: counts.noActive,
            affectedCount: counts.affected,
            unknownCount: counts.unknown,
            unsupportedCount: counts.unsupported,
            isOtherFallbackGroup: isOtherFallbackGroup
        )
    }

    static func mapStatuspageIncident(
        _ raw: StatuspageRawIncident,
        providerID: StatusProviderID,
        sourceKind: StatusSourceKind,
        baseURL: URL,
        extraAllowedHosts: Set<String> = [],
        asMaintenance: Bool = false,
        now: Date
    ) -> ServiceIncident? {
        guard let id = raw.id?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else {
            return nil
        }
        let stage = StatuspageMapping.lifecycleStage(raw.status)
        let started = OfficialDateParser.parse(raw.startedAt ?? raw.createdAt) ?? OfficialDateParser.parse(raw.updatedAt) ?? now
        let updated = OfficialDateParser.parse(raw.updatedAt)
        let explicitResolved = OfficialDateParser.parse(raw.resolvedAt)
        let resolvedAt: Date?
        if stage.isTerminal {
            resolvedAt = explicitResolved ?? updated ?? started
        } else {
            resolvedAt = nil
        }
        let healthAndInfo: (state: OfficialHealthState, isInformational: Bool)
        let severity: IncidentSeverity
        if asMaintenance {
            healthAndInfo = (.underMaintenance, false)
            severity = .maintenance
        } else {
            healthAndInfo = StatuspageMapping.incidentHealth(fromImpact: raw.impact)
            severity = StatuspageMapping.severity(fromImpact: raw.impact)
        }
        return makeMappedIncident(
            raw: raw, id: id, providerID: providerID, sourceKind: sourceKind,
            stage: stage, started: started, updated: updated, resolvedAt: resolvedAt,
            health: healthAndInfo.state, isInformational: healthAndInfo.isInformational,
            severity: severity, baseURL: baseURL, extraAllowedHosts: extraAllowedHosts
        )
    }

    private static func makeMappedIncident(
        raw: StatuspageRawIncident,
        id: String,
        providerID: StatusProviderID,
        sourceKind: StatusSourceKind,
        stage: IncidentLifecycleStage,
        started: Date,
        updated: Date?,
        resolvedAt: Date?,
        health: OfficialHealthState,
        isInformational: Bool,
        severity: IncidentSeverity,
        baseURL: URL,
        extraAllowedHosts: Set<String>
    ) -> ServiceIncident {
        let title = truncate(raw.name ?? "Incident", limit: 120)
        let rawUpdates = raw.incidentUpdates ?? []
        var updates: [IncidentUpdateEntry] = []
        for (index, update) in rawUpdates.enumerated() {
            let body = truncate(update.body ?? "")
            let stage = StatuspageMapping.lifecycleStage(update.status)
            let created = OfficialDateParser.parse(update.createdAt ?? update.displayAt ?? update.updatedAt) ?? started
            let updated = OfficialDateParser.parse(update.updatedAt)
            updates.append(
                IncidentUpdateEntry(
                    id: update.id ?? "\(id)-update-\(index)",
                    stage: stage,
                    body: body,
                    createdAt: created,
                    updatedAt: updated
                )
            )
        }
        let summary = truncate(updates.first?.body ?? rawUpdates.first?.body ?? raw.name ?? title)
        let componentIDs = (raw.components ?? []).compactMap { $0.id?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let componentNames = (raw.components ?? []).compactMap { $0.name?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let officialURL: URL?
        if let shortlink = raw.shortlink,
           let parsed = OfficialURLValidator.normalizedHTTPSLink(
               shortlink,
               allowedHosts: Set([baseURL.host?.lowercased() ?? ""]).union(extraAllowedHosts)
           ) {
            officialURL = parsed
        } else {
            let host = baseURL.host?.lowercased() ?? "status.claude.com"
            let allowed: Set<String> = Set([host]).union(extraAllowedHosts)
            officialURL = OfficialURLValidator.normalizedHTTPSLink(
                "https://\(host)/incidents/\(id)",
                allowedHosts: allowed
            )
        }
        return ServiceIncident(
            id: id,
            providerID: providerID,
            title: title,
            summary: summary,
            severity: severity,
            lifecycleStage: stage,
            healthImpact: health,
            affectedComponentIDs: componentIDs,
            affectedComponentNames: componentNames,
            hasAmbiguousGlobalScope: componentIDs.isEmpty,
            startedAt: started,
            updatedAt: updated,
            resolvedAt: resolvedAt,
            officialURL: officialURL,
            updates: updates,
            sourceKind: sourceKind,
            isInformational: isInformational
        )
    }

    static func decodeStatuspageIncidentList(_ data: Data, providerID: StatusProviderID, sourceKind: StatusSourceKind, baseURL: URL, extraAllowedHosts: Set<String> = [], now: Date) throws -> [ServiceIncident] {
        let response = try decode(StatuspageRawIncidentsResponse.self, from: data)
        return (response.incidents ?? []).compactMap {
            mapStatuspageIncident(
                $0, providerID: providerID, sourceKind: sourceKind,
                baseURL: baseURL, extraAllowedHosts: extraAllowedHosts, now: now
            )
        }
    }
}

// MARK: - OpenAI adapter

public struct OpenAIStatusAdapter: StatusProviderAdapterProtocol {
    public let providerID: StatusProviderID = .openai
    public init() {}

    static let baseURL = URL(string: "https://status.openai.com/")!
    static let componentsURL = URL(string: "https://status.openai.com/api/v2/components.json")!
    static let summaryURL = URL(string: "https://status.openai.com/api/v2/summary.json")!
    static let incidentsURL = URL(string: "https://status.openai.com/api/v2/incidents.json")!
    static let rssURL = URL(string: "https://status.openai.com/history.rss")!

    struct GroupDefinition: Sendable {
        let key: String
        let displayName: String
        let officialGroupID: String
    }

    static let groupDefinitions: [GroupDefinition] = [
        GroupDefinition(key: "openai.apis", displayName: "APIs", officialGroupID: "01K5H8S53SY1KMS4GQMNMQM1K5"),
        GroupDefinition(key: "openai.chatgpt", displayName: "ChatGPT", officialGroupID: "01K5H8S53SY1KMS4GQMNMZXTR1"),
        GroupDefinition(key: "openai.codex", displayName: "Codex", officialGroupID: "01KMKF9EBTCD8BN9PG8DJZXRSQ"),
        GroupDefinition(key: "openai.fedramp", displayName: "FedRAMP", officialGroupID: "01KKACDSZF5G5JTBJY83GF176Z"),
        GroupDefinition(key: "openai.ads", displayName: "Ads Platform", officialGroupID: "01KTQBYDGR2AKA7D6HW6RVAGZC"),
    ]

    static let otherGroupKey = "openai.other"

    /// Stable component ULID -> local official group key. Keyed only by ID, never by name.
    static let componentGroupMap: [String: String] = [
        // APIs (14)
        "01JMXBRMFE6N2NNT7DG6XZQ6PW": "openai.apis", // Chat Completions
        "01JP8CD9JR3HR6Y7G4Q75N4DVW": "openai.apis", // Responses
        "01M3Q6W0264T1RJS1YEM47CAQJ": "openai.apis", // Agents
        "01M3Q6W0262E8VW5DE1MJMMN0T": "openai.apis", // Decisions
        "01JMXBRMFEMZK0HPK19RYET250": "openai.apis", // Fine-tuning
        "01JMXBRMFEV0AJ0VVS68N9CD6R": "openai.apis", // Embeddings
        "01JMXBRMFE4MAP2BHSJNZ787WX": "openai.apis", // Images
        "01JMXBRMFE5ESNNV8JDHVCGSRD": "openai.apis", // Batch
        "01JMXBRMFEKVBWKK82B44QFMCE": "openai.apis", // Audio
        "01JMXBRMFEVZ7E0X9GD9FWR9WX": "openai.apis", // Moderations
        "01JMXBRMFEQW613TFE89F45035": "openai.apis", // Realtime
        "01JMXBRMFESJCBGJR10PDD3WCQ": "openai.apis", // Files
        "01JSM5RTJWHRWDTS6Q604VEW3B": "openai.apis", // Login (APIs)
        "01M534EG9N1SYV22NNJPRGYESP": "openai.apis", // Live
        // ChatGPT (15)
        "01JMXBNJXGV1T5GT2M9XA83XNG": "openai.chatgpt", // Conversations
        "01JMXBNJXG1S2D9V65P1ZZTD94": "openai.chatgpt", // Login (ChatGPT)
        "01KX45G1SH21AX5DT93D4HMF0P": "openai.chatgpt", // ChatGPT Work
        "01KMKFAMWKQ81YWSE1Z18R6VHR": "openai.chatgpt", // Codex in ChatGPT Desktop
        "01JNKS9D9S72PMP1938PVFFQN4": "openai.chatgpt", // Compliance API
        "01JMXBNJXGKKP51D4DEJ2HZJ8Q": "openai.chatgpt", // Search
        "01JMXBNJXG1YMQPPCPCQX3MPA2": "openai.chatgpt", // File uploads
        "01JMXBNJXGGT5SR5DB9J7GYY48": "openai.chatgpt", // Voice mode
        "01JQ7EKW990MSPSWVXC7VPV2ZJ": "openai.chatgpt", // Image Generation
        "01JSYVYQSWMJ9QG35XHP08BHA7": "openai.chatgpt", // Deep Research
        "01JSG1XMJ9RVJJQ0E85NVSJ2AZ": "openai.chatgpt", // Agent
        "01M3Q6NERHVE2WPPAQRHBAC6XB": "openai.chatgpt", // Dots
        "01M3Q6NERHS4BG0HQ85VAR1SRH": "openai.chatgpt", // Space
        "01KX45G1SHQQ9DTAX9S4W7FV8G": "openai.chatgpt", // Sites
        "01K6TVGGGDCP0PPGCHXAG3AQX8": "openai.chatgpt", // Plugins
        // Codex (4)
        "01JVCV8YSWZFRSM1G5CVP253SK": "openai.codex", // Codex on Web
        "01KMP3KP5MGE23B80K1EK4S8PV": "openai.codex", // Codex API
        "01KMKFAMWKNQ84Z1766MV08ZDE": "openai.codex", // CLI
        "01KMP3KP5M8X0EBTVW6KN327EE": "openai.codex", // VS Code extension
        // FedRAMP (1)
        "01KKAD7C71MCCH3FTREMJH4AAS": "openai.fedramp",
        // Ads Platform (2)
        "01KTQBYVARFJ5KMCSECM06VKCF": "openai.ads", // Ads Manager
        "01KVR95C58GGWHV7RYBT32NP11": "openai.ads", // Ads API
    ]

    public func fetch(
        purpose: StatusProviderFetchPurpose,
        cached: OfficialStatusCacheEntry?,
        client: any StatusSourceHTTPClientProtocol,
        transport: ProbeTransportRoute,
        now: Date
    ) async throws -> OfficialStatusCacheEntry {
        var validators = cached?.conditionalHeaders ?? [:]
        var firstError: Error?

        // 1. components.json is the leaf authority. OpenAI sends no conditional validators.
        var rawComponents: [StatuspageRawComponent]?
        var cachedGroupsReuse: [ServiceProductGroup]?
        do {
            let response = try await client.fetch(
                Self.componentsURL, providerID: .openai, resource: .catalog,
                conditionalHeaders: nil, transport: transport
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
                }
            case let .notModified(responseValidators):
                validators = StatusAdapterSupport.mergeValidators(
                    base: validators, url: Self.componentsURL, response: responseValidators, wasNotModified: true
                )
                if let cached, !cached.snapshot.productGroups.isEmpty {
                    cachedGroupsReuse = cached.snapshot.productGroups
                } else {
                    // An unusable cache cannot validate a 304; retry without validators.
                    let retry = try await client.fetch(
                        Self.componentsURL, providerID: .openai, resource: .catalog,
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

        // 2. summary.json provides indicator and active incidents; losing it preserves the component tree.
        var rawSummary: StatuspageRawSummary?
        var summaryFromCache = false
        var summaryAvailable = false
        do {
            let response = try await client.fetch(
                Self.summaryURL, providerID: .openai, resource: .summary,
                conditionalHeaders: nil, transport: transport
            )
            switch response {
            case let .payload(data, responseValidators):
                validators = StatusAdapterSupport.mergeValidators(
                    base: validators, url: Self.summaryURL, response: responseValidators, wasNotModified: false
                )
                let decoded = try StatusAdapterSupport.decode(StatuspageRawSummary.self, from: data)
                rawSummary = decoded
                summaryAvailable = true
            case let .notModified(responseValidators):
                validators = StatusAdapterSupport.mergeValidators(
                    base: validators, url: Self.summaryURL, response: responseValidators, wasNotModified: true
                )
                if let cached, !cached.snapshot.productGroups.isEmpty {
                    summaryFromCache = true
                    summaryAvailable = true
                } else {
                    // An unusable cache cannot validate a 304; retry without validators.
                    let retry = try await client.fetch(
                        Self.summaryURL, providerID: .openai, resource: .summary,
                        conditionalHeaders: nil, transport: transport
                    )
                    switch retry {
                    case let .payload(data, responseValidators):
                        validators = StatusAdapterSupport.mergeValidators(
                            base: validators, url: Self.summaryURL, response: responseValidators, wasNotModified: false
                        )
                        rawSummary = try StatusAdapterSupport.decode(StatuspageRawSummary.self, from: data)
                        summaryAvailable = true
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

        // Choose component source: components.json -> cached tree reuse -> summary components.
        var componentList: [StatuspageRawComponent]?
        var reusedGroups: [ServiceProductGroup]?
        var usedCachedComponents = false
        if let rawComponents {
            componentList = rawComponents
        } else if let cachedGroupsReuse {
            reusedGroups = cachedGroupsReuse
            usedCachedComponents = true
        } else if let summaryComponents = rawSummary?.components, !summaryComponents.isEmpty {
            componentList = summaryComponents
        } else if summaryFromCache, let cached, !cached.snapshot.productGroups.isEmpty {
            reusedGroups = cached.snapshot.productGroups
        }

        guard componentList != nil || reusedGroups != nil else {
            // JSON sources unusable; fall back to history.rss.
            return try await fetchRSSFallback(
                cached: cached, client: client, transport: transport, now: now,
                validators: validators, priorError: firstError
            )
        }

        // Parse summary incidents before deciding whether incidents.json is needed.
        var summaryActive: [ServiceIncident] = []
        var summaryResolved: [ServiceIncident] = []
        var summaryScheduled: [ServiceIncident] = []
        if let rawSummary {
            for raw in rawSummary.incidents ?? [] {
                guard let incident = StatusAdapterSupport.mapStatuspageIncident(
                    raw, providerID: .openai, sourceKind: .officialStatuspageJSON,
                    baseURL: Self.baseURL, now: now
                ) else { continue }
                if let resolvedAt = incident.resolvedAt, resolvedAt <= now {
                    summaryResolved.append(incident)
                } else if incident.lifecycleStage.isTerminal && incident.resolvedAt != nil {
                    summaryResolved.append(incident)
                } else {
                    summaryActive.append(incident)
                }
            }
            for raw in rawSummary.scheduledMaintenances ?? [] {
                if let maintenance = StatusAdapterSupport.mapStatuspageIncident(
                    raw, providerID: .openai, sourceKind: .officialStatuspageJSON,
                    baseURL: Self.baseURL, asMaintenance: true, now: now
                ) {
                    summaryScheduled.append(maintenance)
                }
            }
        } else if summaryFromCache, let cached {
            summaryActive = cached.snapshot.activeIncidents
            summaryResolved = cached.snapshot.recentResolvedIncidents
            summaryScheduled = cached.snapshot.scheduledMaintenances
        }

        let cachedActiveIDs = Set(cached?.snapshot.activeIncidents.map(\.id) ?? [])
        let summaryActiveIDs = Set(summaryActive.map(\.id))
        let shouldFetchIncidents = purpose == .startup
            || purpose == .history
            || cached == nil
            || summaryActiveIDs != cachedActiveIDs

        var activeIncidents = summaryActive
        var resolvedIncidents = summaryResolved
        let scheduledMaintenances = summaryScheduled
        if shouldFetchIncidents {
            do {
                let response = try await client.fetch(
                    Self.incidentsURL, providerID: .openai, resource: .incidents,
                    conditionalHeaders: nil, transport: transport
                )
                switch response {
                case let .payload(data, responseValidators):
                    validators = StatusAdapterSupport.mergeValidators(
                        base: validators, url: Self.incidentsURL, response: responseValidators, wasNotModified: false
                    )
                    let decoded = try StatusAdapterSupport.decode(StatuspageRawIncidentsResponse.self, from: data)
                    let mapped = (decoded.incidents ?? []).compactMap {
                        StatusAdapterSupport.mapStatuspageIncident(
                            $0, providerID: .openai, sourceKind: .officialStatuspageJSON,
                            baseURL: Self.baseURL, now: now
                        )
                    }
                    let deduped = deduplicateIncidents(mapped)
                    activeIncidents = deduped.filter { isActive($0, now: now) }
                    resolvedIncidents = deduped.filter { !isActive($0, now: now) }
                case let .notModified(responseValidators):
                    validators = StatusAdapterSupport.mergeValidators(
                        base: validators, url: Self.incidentsURL, response: responseValidators, wasNotModified: true
                    )
                    if let cached, !cached.snapshot.activeIncidents.isEmpty || !cached.snapshot.recentResolvedIncidents.isEmpty {
                        activeIncidents = cached.snapshot.activeIncidents
                        resolvedIncidents = cached.snapshot.recentResolvedIncidents
                    } else {
                        let retry = try await client.fetch(
                            Self.incidentsURL, providerID: .openai, resource: .incidents,
                            conditionalHeaders: nil, transport: transport
                        )
                        if case let .payload(data, responseValidators) = retry {
                            validators = StatusAdapterSupport.mergeValidators(
                                base: validators, url: Self.incidentsURL, response: responseValidators, wasNotModified: false
                            )
                            let decoded = try StatusAdapterSupport.decode(StatuspageRawIncidentsResponse.self, from: data)
                            let mapped = (decoded.incidents ?? []).compactMap {
                                StatusAdapterSupport.mapStatuspageIncident(
                                    $0, providerID: .openai, sourceKind: .officialStatuspageJSON,
                                    baseURL: Self.baseURL, now: now
                                )
                            }
                            let deduped = deduplicateIncidents(mapped)
                            activeIncidents = deduped.filter { isActive($0, now: now) }
                            resolvedIncidents = deduped.filter { !isActive($0, now: now) }
                        } else {
                            firstError = StatusAdapterSupport.preferredError(firstError, new: StatusAdapterError.invalidPayload)
                        }
                    }
                }
            } catch {
                // Incident history failure must not fail a valid component/summary refresh.
                firstError = StatusAdapterSupport.preferredError(firstError, new: error)
            }
        } else if let cached {
            // Keep cached resolved history when summary only carries active incidents.
            if resolvedIncidents.isEmpty && summaryAvailable && !summaryFromCache {
                resolvedIncidents = cached.snapshot.recentResolvedIncidents
            } else if resolvedIncidents.isEmpty && summaryFromCache {
                resolvedIncidents = cached.snapshot.recentResolvedIncidents
            }
        }

        // Build product groups.
        let allIncidentsForLinks = activeIncidents + resolvedIncidents
        var unknownComponentIDs: [String] = []
        var summaryMissingIDs: [String] = []
        var productGroups: [ServiceProductGroup] = []
        var allComponents: [ServiceComponent] = []

        if let reusedGroups {
            // Cached component tree reused after a 304; refresh incident links and aggregate.
            productGroups = reusedGroups.map { group in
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
            summaryMissingIDs = cached?.snapshot.schemaDiagnostics?.summaryMissingIDs ?? []
            unknownComponentIDs = cached?.snapshot.schemaDiagnostics?.unknownComponentIDs ?? []
        } else if let componentList {
            let summaryComponentIDs = Set((rawSummary?.components ?? []).compactMap(\.id))
            var grouped: [String: [ServiceComponent]] = [:]
            for raw in componentList {
                guard let id = raw.id?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty,
                      let name = raw.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
                    continue
                }
                let mappedStatus = StatuspageMapping.health(fromRawStatus: raw.status)
                let groupKey = Self.componentGroupMap[id] ?? Self.otherGroupKey
                if Self.componentGroupMap[id] == nil {
                    unknownComponentIDs.append(id)
                }
                if summaryAvailable && !summaryComponentIDs.isEmpty && !summaryComponentIDs.contains(id) {
                    summaryMissingIDs.append(id)
                }
                let rawStatus = raw.status?.trimmingCharacters(in: .whitespacesAndNewlines)
                let statusDescription: String?
                if mappedStatus == .unknown, let rawStatus, !rawStatus.isEmpty {
                    statusDescription = rawStatus
                } else {
                    statusDescription = nil
                }
                let component = ServiceComponent(
                    id: id,
                    providerID: .openai,
                    groupID: groupKey,
                    displayName: name,
                    officialName: name,
                    position: raw.position,
                    currentStatus: mappedStatus,
                    statusDescription: statusDescription,
                    lastUpdated: OfficialDateParser.parse(raw.updatedAt),
                    relatedIncidentIDs: allIncidentsForLinks
                        .filter { $0.affectedComponentIDs.contains(id) }
                        .map(\.id),
                    dataSource: .officialStatuspageJSON
                )
                grouped[groupKey, default: []].append(component)
                allComponents.append(component)
            }
            for definition in Self.groupDefinitions {
                var components = grouped[definition.key] ?? []
                guard !components.isEmpty else { continue }
                components.sort { lhs, rhs in
                    (lhs.position ?? Int.max, lhs.officialName, lhs.id) < (rhs.position ?? Int.max, rhs.officialName, rhs.id)
                }
                productGroups.append(
                    StatusAdapterSupport.makeProductGroup(
                        id: definition.key,
                        providerID: .openai,
                        displayName: definition.displayName,
                        components: components
                    )
                )
            }
            if var others = grouped[Self.otherGroupKey], !others.isEmpty {
                others.sort { lhs, rhs in
                    (lhs.position ?? Int.max, lhs.officialName, lhs.id) < (rhs.position ?? Int.max, rhs.officialName, rhs.id)
                }
                productGroups.append(
                    StatusAdapterSupport.makeProductGroup(
                        id: Self.otherGroupKey,
                        providerID: .openai,
                        displayName: "其他组件",
                        components: others,
                        isOtherFallbackGroup: true
                    )
                )
            }
        }

        unknownComponentIDs.sort()
        summaryMissingIDs.sort()

        // Overall health takes the worst confirmed component, active incident or indicator.
        var worst = StatusAdapterSupport.aggregateState(for: allComponents.map(\.currentStatus))
        for incident in activeIncidents where !incident.lifecycleStage.isTerminal {
            if incident.healthImpact.severityRank > worst.severityRank {
                worst = incident.healthImpact
            }
        }
        let indicatorMapped: OfficialHealthState?
        if let rawSummary {
            indicatorMapped = rawSummary.status?.indicator.flatMap { StatuspageMapping.indicatorHealth($0) }
        } else if summaryFromCache {
            indicatorMapped = cached?.snapshot.officialReportedOverallStatus
        } else {
            indicatorMapped = nil
        }
        if let indicatorMapped, indicatorMapped.severityRank > worst.severityRank {
            worst = indicatorMapped
        }
        if allComponents.isEmpty {
            worst = .unknown
        }

        let diagnostics = StatusSchemaDiagnostics(
            summaryMissingIDs: summaryMissingIDs,
            unknownComponentIDs: unknownComponentIDs,
            missingWhitelistProductIDs: []
        )
        let snapshot = StatusProviderSnapshot(
            id: .openai,
            displayName: StatusProviderID.openai.displayName,
            officialURL: StatusProviderID.openai.officialURL,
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
            isIncidentSummaryUnavailable: !summaryAvailable
        )
        if summaryFromCache, rawComponents == nil, let cached,
           let newFingerprint = StatusAdapterSupport.contentFingerprint(of: snapshot),
           let oldFingerprint = StatusAdapterSupport.contentFingerprint(of: cached.snapshot),
           newFingerprint == oldFingerprint {
            return StatusAdapterSupport.reusedAfterNotModified(
                cached: cached.snapshot, now: now, validators: validators
            )
        }
        if summaryFromCache && !usedCachedComponents && componentList == nil && activeIncidents == cached?.snapshot.activeIncidents && resolvedIncidents == cached?.snapshot.recentResolvedIncidents,
           let cached {
            return StatusAdapterSupport.reusedAfterNotModified(cached: cached.snapshot, now: now, validators: validators)
        }
        return StatusAdapterSupport.finalize(candidate: snapshot, cached: cached, now: now, validators: validators)
    }

    // MARK: OpenAI RSS fallback

    private func fetchRSSFallback(
        cached: OfficialStatusCacheEntry?,
        client: any StatusSourceHTTPClientProtocol,
        transport: ProbeTransportRoute,
        now: Date,
        validators: [URL: StatusConditionalHeaders],
        priorError: Error?
    ) async throws -> OfficialStatusCacheEntry {
        var mergedValidators = validators
        let rssValidator = cached?.conditionalHeaders[Self.rssURL]
        do {
            let response = try await client.fetch(
                Self.rssURL, providerID: .openai, resource: .rss,
                conditionalHeaders: rssValidator, transport: transport
            )
            var feed: RSSAtomFeed
            switch response {
            case let .payload(data, responseValidators):
                mergedValidators = StatusAdapterSupport.mergeValidators(
                    base: mergedValidators, url: Self.rssURL, response: responseValidators, wasNotModified: false
                )
                let parser = RSSAtomParser()
                feed = try parser.parse(data: data, allowedHTTPSHosts: ["status.openai.com"])
            case let .notModified(responseValidators):
                mergedValidators = StatusAdapterSupport.mergeValidators(
                    base: mergedValidators, url: Self.rssURL, response: responseValidators, wasNotModified: true
                )
                if let cached, cached.snapshot.statusSource == .officialRSSFallback, !cached.snapshot.productGroups.isEmpty || !cached.snapshot.activeIncidents.isEmpty || !cached.snapshot.recentResolvedIncidents.isEmpty {
                    return StatusAdapterSupport.reusedAfterNotModified(cached: cached.snapshot, now: now, validators: mergedValidators)
                }
                // Unusable cache cannot validate a 304; retry without validators.
                let retry = try await client.fetch(
                    Self.rssURL, providerID: .openai, resource: .rss,
                    conditionalHeaders: nil, transport: transport
                )
                switch retry {
                case let .payload(data, responseValidators):
                    mergedValidators = StatusAdapterSupport.mergeValidators(
                        base: mergedValidators, url: Self.rssURL, response: responseValidators, wasNotModified: false
                    )
                    let parser = RSSAtomParser()
                    feed = try parser.parse(data: data, allowedHTTPSHosts: ["status.openai.com"])
                case let .notModified(responseValidators):
                    mergedValidators = StatusAdapterSupport.mergeValidators(
                        base: mergedValidators, url: Self.rssURL, response: responseValidators, wasNotModified: true
                    )
                    throw StatusAdapterError.invalidPayload
                }
            }
            var incidents: [ServiceIncident] = []
            for item in feed.items {
                if let incident = self.mapRSSItem(item, now: now) {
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
                id: .openai,
                displayName: StatusProviderID.openai.displayName,
                officialURL: StatusProviderID.openai.officialURL,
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
        let stageLabel = RSSContentInterpreter.firstStatusLabel(in: body)
            ?? RSSContentInterpreter.firstStrongStage(in: body)
        let stage = StatuspageMapping.lifecycleStage(stageLabel)
        let active = !stage.isTerminal
        let affected = RSSContentInterpreter.affectedComponents(in: body)
        var health: OfficialHealthState = active ? .degradedPerformance : .degradedPerformance
        if !affected.isEmpty {
            var worst = OfficialHealthState.operational
            for entry in affected {
                let state = RSSContentInterpreter.health(fromComponentStatus: entry.status)
                if state.severityRank > worst.severityRank { worst = state }
            }
            if worst == .unknown && active { worst = .degradedPerformance }
            if worst == .operational && active { worst = .degradedPerformance }
            health = worst
        }
        if !active && affected.isEmpty {
            health = .degradedPerformance
        }
        let published = item.publishedAt ?? item.updatedAt ?? now
        let id: String
        if let link = item.link, let last = link.pathComponents.last, !last.isEmpty {
            id = last
        } else if let guid = item.guid, !guid.isEmpty {
            id = guid.components(separatedBy: "/").last ?? guid
        } else {
            id = "openai-rss-\(abs(item.title.hashValue))"
        }
        let affectedNames = affected.map(\.name)
        let title = item.title.isEmpty ? "OpenAI incident" : item.title
        let severity: IncidentSeverity
        switch health {
        case .majorOutage: severity = .major
        case .partialOutage: severity = .major
        case .degradedPerformance: severity = .minor
        case .underMaintenance: severity = .maintenance
        default: severity = .unknown
        }
        return ServiceIncident(
            id: id,
            providerID: .openai,
            title: StatusAdapterSupport.truncate(title, limit: 120),
            summary: StatusAdapterSupport.truncate(body),
            severity: severity,
            lifecycleStage: stage,
            healthImpact: health,
            affectedComponentIDs: [],
            affectedComponentNames: affectedNames,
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
