import Foundation
import PrismCore

// MARK: - Google raw DTOs

public struct GoogleProductDTO: Sendable, Decodable {
    public var id: String?
    public var title: String?
    public var currentTitle: String?

    enum CodingKeys: String, CodingKey {
        case id, title
        case currentTitle = "current_title"
    }

    public init(id: String?, title: String?, currentTitle: String? = nil) {
        self.id = id
        self.title = title
        self.currentTitle = currentTitle
    }
}

public struct GoogleProductsResponse: Sendable, Decodable {
    public var products: [GoogleProductDTO]?

    public init(products: [GoogleProductDTO]?) {
        self.products = products
    }
}

public struct GoogleIncidentDTO: Sendable, Decodable {
    public struct ProductReference: Sendable, Decodable {
        public var id: String?
        public var title: String?
        public var currentTitle: String?

        enum CodingKeys: String, CodingKey {
            case id, title
            case currentTitle = "current_title"
        }

        public init(id: String?, title: String?, currentTitle: String? = nil) {
            self.id = id
            self.title = title
            self.currentTitle = currentTitle
        }
    }

    public struct Update: Sendable, Decodable {
        public var created: String?
        public var modified: String?
        public var when: String?
        public var text: String?
        public var status: String?

        public init(created: String? = nil, modified: String? = nil, when: String? = nil, text: String? = nil, status: String? = nil) {
            self.created = created
            self.modified = modified
            self.when = when
            self.text = text
            self.status = status
        }
    }

    public var id: String?
    public var begin: String?
    public var end: String?
    public var created: String?
    public var modified: String?
    public var statusImpact: String?
    public var severity: String?
    public var externalDesc: String?
    public var affectedProducts: [ProductReference]?
    public var updates: [Update]?
    public var mostRecentUpdate: Update?
    public var uri: String?

    enum CodingKeys: String, CodingKey {
        case id, begin, end, created, modified, severity, updates, uri
        case statusImpact = "status_impact"
        case externalDesc = "external_desc"
        case affectedProducts = "affected_products"
        case mostRecentUpdate = "most_recent_update"
    }

    public init(
        id: String? = nil,
        begin: String? = nil,
        end: String? = nil,
        created: String? = nil,
        modified: String? = nil,
        statusImpact: String? = nil,
        severity: String? = nil,
        externalDesc: String? = nil,
        affectedProducts: [ProductReference]? = nil,
        updates: [Update]? = nil,
        mostRecentUpdate: Update? = nil,
        uri: String? = nil
    ) {
        self.id = id
        self.begin = begin
        self.end = end
        self.created = created
        self.modified = modified
        self.statusImpact = statusImpact
        self.severity = severity
        self.externalDesc = externalDesc
        self.affectedProducts = affectedProducts
        self.updates = updates
        self.mostRecentUpdate = mostRecentUpdate
        self.uri = uri
    }
}

// MARK: - Shared Google incident normalizer

/// Shared normalizer for Google Workspace and Google Cloud incident feeds.
/// `status_impact` is strictly authoritative: an unknown impact is preserved as
/// `.unknown` and never overwritten by `severity`.
public struct GoogleIncidentNormalizer: Sendable {
    public struct ImpactClassification: Sendable, Hashable {
        public var health: OfficialHealthState
        public var isInformational: Bool
        public var severity: IncidentSeverity
    }

    public init() {}

    public func classify(statusImpact: String?, severity: String?) -> ImpactClassification {
        let impact = statusImpact?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let sevToken = severity?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let severityValue: (OfficialHealthState) -> IncidentSeverity = { health in
            switch sevToken {
            case "high": return .major
            case "medium": return .minor
            case "low": return .none
            case "none": return .none
            default:
                switch health {
                case .majorOutage: return .major
                case .partialOutage: return .major
                case .degradedPerformance: return .minor
                case .underMaintenance: return .maintenance
                case .unknown, .unavailable, .unsupportedSource:
                    return .unknown
                default:
                    return .unknown
                }
            }
        }
        if let impact, !impact.isEmpty {
            switch impact {
            case "SERVICE_OUTAGE":
                return ImpactClassification(health: .majorOutage, isInformational: false, severity: severityValue(.majorOutage))
            case "SERVICE_DISRUPTION":
                return ImpactClassification(health: .degradedPerformance, isInformational: false, severity: severityValue(.degradedPerformance))
            case "SERVICE_INFORMATION":
                return ImpactClassification(health: .underMaintenance, isInformational: true, severity: severityValue(.underMaintenance))
            case "AVAILABLE":
                return ImpactClassification(health: .underMaintenance, isInformational: true, severity: severityValue(.underMaintenance))
            default:
                return ImpactClassification(health: .unknown, isInformational: false, severity: .unknown)
            }
        }
        switch sevToken {
        case "high":
            return ImpactClassification(health: .majorOutage, isInformational: false, severity: .major)
        case "medium":
            return ImpactClassification(health: .degradedPerformance, isInformational: false, severity: .minor)
        case "low":
            return ImpactClassification(health: .underMaintenance, isInformational: true, severity: .none)
        default:
            return ImpactClassification(health: .unknown, isInformational: false, severity: .unknown)
        }
    }

    public func effectiveEnd(
        begin: Date,
        explicitEnd: String?,
        updates: [GoogleIncidentDTO.Update],
        mostRecentUpdate: GoogleIncidentDTO.Update?,
        modified: Date?,
        now: Date
    ) -> Date? {
        let trimmedEnd = explicitEnd?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmedEnd.isEmpty, let explicit = OfficialDateParser.parse(trimmedEnd) {
            guard explicit >= begin else { return nil }
            return explicit
        }
        var candidates = updates
        if let mostRecentUpdate { candidates.append(mostRecentUpdate) }
        var recovery: Date?
        for update in candidates {
            guard update.status?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() == "AVAILABLE" else {
                continue
            }
            let stamp = OfficialDateParser.parse(update.when ?? update.created ?? update.modified)
            guard let stamp else { continue }
            if recovery == nil || stamp > recovery! {
                recovery = stamp
            }
        }
        if let recovery {
            guard recovery >= begin else { return nil }
            return min(recovery, now)
        }
        guard now >= begin else { return nil }
        return now
    }

    public func normalize(
        incidents: [GoogleIncidentDTO],
        providerID: StatusProviderID,
        baseURL: URL,
        now: Date
    ) -> [ServiceIncident] {
        // Deduplicate by stable incident id, keeping the greatest `modified`
        // (then the larger update set / later occurrence on ties).
        var order: [String] = []
        var deduped: [String: (dto: GoogleIncidentDTO, modified: Date, updateCount: Int, index: Int)] = [:]
        for (index, dto) in incidents.enumerated() {
            guard let id = dto.id?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else {
                continue
            }
            let modified = OfficialDateParser.parse(dto.modified) ?? Date.distantPast
            let updateCount = dto.updates?.count ?? 0
            if let existing = deduped[id] {
                if modified > existing.modified
                    || (modified == existing.modified && updateCount >= existing.updateCount) {
                    deduped[id] = (dto, modified, updateCount, index)
                }
            } else {
                deduped[id] = (dto, modified, updateCount, index)
                order.append(id)
            }
        }

        let baseHost = baseURL.host?.lowercased() ?? ""
        let allowedHosts = baseHost.isEmpty ? [] : ["www.google.com", "status.cloud.google.com", baseHost]
        let allowedHostSet = Set(allowedHosts)

        var result: [ServiceIncident] = []
        for id in order {
            guard let entry = deduped[id] else { continue }
            let dto = entry.dto
            guard let beginString = dto.begin, let begin = OfficialDateParser.parse(beginString) else {
                continue
            }
            let trimmedEnd = dto.end?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !trimmedEnd.isEmpty,
               let explicit = OfficialDateParser.parse(trimmedEnd),
               explicit < begin {
                // Reject dirty data with end earlier than begin.
                continue
            }
            let updates = normalizedUpdates(dto.updates ?? [], fallback: dto.mostRecentUpdate, begin: begin)
            // A missing end with no AVAILABLE recovery update is an open event:
            // it stays active (resolvedAt nil) and is truncated at `now` for calculations.
            let resolvedAt: Date?
            if !trimmedEnd.isEmpty, let explicit = OfficialDateParser.parse(trimmedEnd) {
                guard explicit >= begin else { continue }
                resolvedAt = explicit <= now ? explicit : nil
            } else {
                var candidates = dto.updates ?? []
                if let mostRecentUpdate = dto.mostRecentUpdate { candidates.append(mostRecentUpdate) }
                var recovery: Date?
                for update in candidates {
                    guard update.status?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() == "AVAILABLE" else {
                        continue
                    }
                    guard let stamp = OfficialDateParser.parse(update.when ?? update.created ?? update.modified) else {
                        continue
                    }
                    if recovery == nil || stamp > recovery! { recovery = stamp }
                }
                if let recovery {
                    guard recovery >= begin else { continue }
                    resolvedAt = recovery <= now ? recovery : nil
                } else {
                    guard now >= begin else { continue }
                    resolvedAt = nil
                }
            }
            let classification = classify(statusImpact: dto.statusImpact, severity: dto.severity)

            let references = dto.affectedProducts ?? []
            var ids: [String] = []
            var names: [String] = []
            var seenIDs = Set<String>()
            for ref in references {
                guard let productID = ref.id?.trimmingCharacters(in: .whitespacesAndNewlines), !productID.isEmpty else {
                    continue
                }
                if seenIDs.insert(productID).inserted {
                    ids.append(productID)
                    let display = ref.currentTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
                    let title = ref.title?.trimmingCharacters(in: .whitespacesAndNewlines)
                    if let display, !display.isEmpty {
                        names.append(display)
                    } else if let title, !title.isEmpty {
                        names.append(title)
                    } else {
                        names.append(productID)
                    }
                }
            }

            let description = dto.externalDesc ?? ""
            let plain = RSSContentInterpreter.strippedText(description)
            let title: String
            if plain.isEmpty {
                title = id
            } else {
                let firstChunk = plain.split(separator: "\n").first.map(String.init) ?? plain
                title = StatusAdapterSupport.truncate(firstChunk, limit: 120)
            }
            let summary = StatusAdapterSupport.truncate(plain.isEmpty ? dto.externalDesc ?? "" : plain)
            let updatedAt = OfficialDateParser.parse(dto.modified)
                ?? updates.last?.updatedAt
                ?? updates.last?.createdAt
                ?? begin
            let officialURL = resolveOfficialURL(uri: dto.uri, baseURL: baseURL, allowedHosts: allowedHostSet)

            result.append(
                ServiceIncident(
                    id: id,
                    providerID: providerID,
                    title: title,
                    summary: summary,
                    severity: classification.severity,
                    lifecycleStage: resolvedAt == nil ? .monitoring : .resolved,
                    healthImpact: classification.health,
                    affectedComponentIDs: ids,
                    affectedComponentNames: names,
                    hasAmbiguousGlobalScope: ids.isEmpty,
                    startedAt: begin,
                    updatedAt: updatedAt,
                    resolvedAt: resolvedAt,
                    officialURL: officialURL,
                    updates: updates,
                    sourceKind: .officialGoogleDashboardJSON,
                    isInformational: classification.isInformational
                )
            )
        }
        return result.sorted { lhs, rhs in
            if lhs.startedAt != rhs.startedAt { return lhs.startedAt > rhs.startedAt }
            return lhs.id < rhs.id
        }
    }

    private func normalizedUpdates(
        _ rawUpdates: [GoogleIncidentDTO.Update],
        fallback: GoogleIncidentDTO.Update?,
        begin: Date
    ) -> [IncidentUpdateEntry] {
        var updates = rawUpdates
        if updates.isEmpty, let fallback { updates = [fallback] }
        var seen = Set<String>()
        var mapped: [(date: Date, entry: IncidentUpdateEntry)] = []
        for (index, update) in updates.enumerated() {
            let key = [
                update.when ?? "", update.created ?? "", update.status ?? "", update.text ?? "",
            ].joined(separator: "|")
            guard seen.insert(key).inserted else { continue }
            let issued = OfficialDateParser.parse(update.when ?? update.created ?? update.modified) ?? begin
            let updated = OfficialDateParser.parse(update.modified)
            let stage: IncidentLifecycleStage
            switch update.status?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() {
            case "AVAILABLE":
                stage = .resolved
            case "SERVICE_OUTAGE", "SERVICE_DISRUPTION", "SERVICE_INFORMATION":
                stage = .monitoring
            default:
                stage = .unknown
            }
            let entry = IncidentUpdateEntry(
                id: "\(update.when ?? update.created ?? "update")-\(index)",
                stage: stage,
                body: StatusAdapterSupport.truncate(update.text ?? ""),
                createdAt: issued,
                updatedAt: updated
            )
            mapped.append((issued, entry))
        }
        mapped.sort { lhs, rhs in
            if lhs.date != rhs.date { return lhs.date < rhs.date }
            return lhs.entry.id < rhs.entry.id
        }
        return mapped.map(\.entry)
    }

    private func resolveOfficialURL(uri: String?, baseURL: URL, allowedHosts: Set<String>) -> URL? {
        guard let uri = uri?.trimmingCharacters(in: .whitespacesAndNewlines), !uri.isEmpty else {
            return nil
        }
        if let absolute = URL(string: uri), absolute.scheme != nil {
            return OfficialURLValidator.normalizedHTTPSURL(absolute, allowedHosts: allowedHosts)
        }
        if let resolved = URL(string: uri, relativeTo: baseURL)?.absoluteURL {
            return OfficialURLValidator.normalizedHTTPSURL(resolved, allowedHosts: allowedHosts)
        }
        return nil
    }
}
