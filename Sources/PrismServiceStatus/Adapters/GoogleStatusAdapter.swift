import Foundation
import PrismCore
import Synchronization

public struct GoogleStatusAdapter: StatusProviderAdapterProtocol {
    public let providerID: StatusProviderID
    private let catalogCache: ProductCatalogCache

    public init(providerID: StatusProviderID = .googleGemini) {
        self.providerID = providerID
        self.catalogCache = ProductCatalogCache()
    }

    static let catalogTTL: TimeInterval = 6 * 60 * 60

    /// Per-adapter-instance cache of the static products.json directories. Keeping
    /// it on the instance prevents cross-test or cross-provider state sharing.
    final class ProductCatalogCache: @unchecked Sendable {
        struct Entry: Sendable {
            let products: [GoogleProductDTO]
            let byID: [String: GoogleProductDTO]
            let fetchedAt: Date
        }

        private let entries = Mutex<[URL: Entry]>([:])

        func entry(for url: URL) -> Entry? {
            entries.withLock { $0[url] }
        }

        func store(_ products: [GoogleProductDTO], for url: URL, at date: Date) {
            var byID: [String: GoogleProductDTO] = [:]
            for product in products {
                if let id = product.id?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !id.isEmpty, byID[id] == nil {
                    byID[id] = product
                }
            }
            entries.withLock { $0[url] = Entry(products: products, byID: byID, fetchedAt: date) }
        }

        func touch(_ url: URL, at date: Date) {
            entries.withLock { entries in
                guard let entry = entries[url] else { return }
                entries[url] = Entry(products: entry.products, byID: entry.byID, fetchedAt: date)
            }
        }
    }

    static let workspaceBaseURL = URL(string: "https://www.google.com/appsstatus/dashboard/")!
    static let workspaceProductsURL = URL(string: "https://www.google.com/appsstatus/dashboard/products.json")!
    static let workspaceIncidentsURL = URL(string: "https://www.google.com/appsstatus/dashboard/incidents.json")!
    static let cloudBaseURL = URL(string: "https://status.cloud.google.com/")!
    static let cloudProductsURL = URL(string: "https://status.cloud.google.com/products.json")!
    static let cloudIncidentsURL = URL(string: "https://status.cloud.google.com/incidents.json")!

    public static let personalComponentID = "google.antigravity.personal"
    static let dependencyNote = "依赖候选（产品目录项，未确认与 oauth2.googleapis.com 逐端点映射）"

    struct WhitelistEntry: Sendable {
        let id: String
        let title: String
        let currentTitle: String?
        let isDependency: Bool
    }

    struct SourceDescriptor: Sendable {
        let key: String
        let groupID: String
        let displayName: String
        let baseURL: URL
        let productsURL: URL
        let incidentsURL: URL
        let entries: [WhitelistEntry]
    }

    // MARK: Whitelists (stable product IDs only; never title substring matching)

    static let workspaceGemini: [WhitelistEntry] = [
        WhitelistEntry(id: "npdyhgECDJ6tB66MxXyo", title: "Gemini", currentTitle: nil, isDependency: false),
        WhitelistEntry(id: "sqTm5ZmzCmb66kvyzcNS", title: "Gemini Notebook", currentTitle: nil, isDependency: false),
    ]

    static let cloudGemini: [WhitelistEntry] = [
        WhitelistEntry(id: "Z0FZJAMvEB4j3NbCJs6B", title: "Vertex Gemini API", currentTitle: "Gemini on Agent Platform", isDependency: false),
        WhitelistEntry(id: "cxUh24jPxEXgyRlaVhuk", title: "Gemini Enterprise", currentTitle: "Gemini Enterprise", isDependency: false),
        WhitelistEntry(id: "deUeOEPYanfJ9w8cpyBJ", title: "Gemini Code Assist", currentTitle: "Gemini Code Assist", isDependency: false),
        WhitelistEntry(id: "31MAJAj2bIaPSuXmLUQ1", title: "Gemini Notebook Enterprise", currentTitle: "Gemini Notebook for business", isDependency: false),
    ]

    static let workspaceAntigravity: [WhitelistEntry] = [
        WhitelistEntry(id: "TKCGxL5V9653G1XwH6nw", title: "Google Sign In", currentTitle: nil, isDependency: true),
    ]

    static let cloudAntigravity: [WhitelistEntry] = [
        WhitelistEntry(id: "hZpxrZf6wIdajCN6y30V", title: "Google Antigravity for enterprises", currentTitle: "Google Antigravity for enterprises", isDependency: false),
        WhitelistEntry(id: "adnGEDEt9zWzs8uF1oKA", title: "Identity and Access Management", currentTitle: "Identity and Access Management", isDependency: true),
        WhitelistEntry(id: "LE1X2BHYANNsHtG1NM1M", title: "Identity Platform", currentTitle: "Identity Platform", isDependency: true),
        WhitelistEntry(id: "tgA7cGBbPQWAbzVdyixN", title: "Google Cloud Identity-Aware Proxy", currentTitle: "Google Cloud Identity-Aware Proxy", isDependency: true),
        WhitelistEntry(id: "uAWwkob8rYyzVKgQ8jCH", title: "Firebase Authentication", currentTitle: "Firebase Authentication", isDependency: true),
    ]

    private func sources() -> [SourceDescriptor] {
        switch providerID {
        case .googleGemini:
            return [
                SourceDescriptor(
                    key: "workspace", groupID: "google.gemini.workspace", displayName: "Google Workspace",
                    baseURL: Self.workspaceBaseURL, productsURL: Self.workspaceProductsURL,
                    incidentsURL: Self.workspaceIncidentsURL, entries: Self.workspaceGemini
                ),
                SourceDescriptor(
                    key: "cloud", groupID: "google.gemini.cloud", displayName: "Google Cloud",
                    baseURL: Self.cloudBaseURL, productsURL: Self.cloudProductsURL,
                    incidentsURL: Self.cloudIncidentsURL, entries: Self.cloudGemini
                ),
            ]
        case .googleAntigravity:
            return [
                SourceDescriptor(
                    key: "workspace", groupID: "google.antigravity.dependencies", displayName: "依赖服务",
                    baseURL: Self.workspaceBaseURL, productsURL: Self.workspaceProductsURL,
                    incidentsURL: Self.workspaceIncidentsURL, entries: Self.workspaceAntigravity
                ),
                SourceDescriptor(
                    key: "cloud", groupID: "google.antigravity.enterprise", displayName: "Google Antigravity 企业版",
                    baseURL: Self.cloudBaseURL, productsURL: Self.cloudProductsURL,
                    incidentsURL: Self.cloudIncidentsURL, entries: Self.cloudAntigravity
                ),
            ]
        default:
            return []
        }
    }

    public func fetch(
        purpose: StatusProviderFetchPurpose,
        cached: OfficialStatusCacheEntry?,
        client: any StatusSourceHTTPClientProtocol,
        transport: ProbeTransportRoute,
        now: Date
    ) async throws -> OfficialStatusCacheEntry {
        guard providerID == .googleGemini || providerID == .googleAntigravity else {
            throw StatusAdapterError.unsupportedProvider
        }
        let descriptors = sources()
        let cachedUsable = cached.map { entry in
            entry.snapshot.statusSource == .officialGoogleDashboardJSON
                && !entry.snapshot.productGroups.flatMap(\.components).isEmpty
        } ?? false
        var validators = cached?.conditionalHeaders ?? [:]
        var firstError: Error?

        enum ResourceOutcome {
            case payload(Data, StatusConditionalHeaders)
            case notModified(StatusConditionalHeaders)
            case failure(Error)
        }

        struct ResourceRequest {
            let url: URL
            let resource: StatusSourceResourceKind
        }

        func fetchOutcome(_ request: ResourceRequest, conditional: StatusConditionalHeaders?) async -> ResourceOutcome {
            do {
                let response = try await client.fetch(
                    request.url, providerID: providerID, resource: request.resource,
                    conditionalHeaders: conditional, transport: transport
                )
                switch response {
                case let .payload(data, responseValidators):
                    return .payload(data, responseValidators)
                case let .notModified(responseValidators):
                    return .notModified(responseValidators)
                }
            } catch {
                return .failure(error)
            }
        }

        var outcomes: [URL: ResourceOutcome] = [:]
        var issuedRequests: [ResourceRequest] = []
        var rawIncidentsByURL: [URL: [GoogleIncidentDTO]] = [:]

        func record(_ outcome: ResourceOutcome, for request: ResourceRequest) {
            outcomes[request.url] = outcome
            switch outcome {
            case let .payload(_, responseValidators):
                validators = StatusAdapterSupport.mergeValidators(
                    base: validators, url: request.url, response: responseValidators, wasNotModified: false
                )
            case let .notModified(responseValidators):
                validators = StatusAdapterSupport.mergeValidators(
                    base: validators, url: request.url, response: responseValidators, wasNotModified: true
                )
                if request.resource == .catalog, catalogCache.entry(for: request.url) != nil {
                    catalogCache.touch(request.url, at: now)
                }
            case .failure:
                break
            }
        }

        func containsUnknownProductID(_ incidents: [GoogleIncidentDTO], known: [String: GoogleProductDTO]) -> Bool {
            incidents.contains { incident in
                (incident.affectedProducts ?? []).contains { reference in
                    guard let id = reference.id?.trimmingCharacters(in: .whitespacesAndNewlines),
                          !id.isEmpty else { return false }
                    return known[id] == nil
                }
            }
        }

        // Incidents are the only always-fetched resource. The static product
        // directory is requested only when its instance cache is missing, stale,
        // explicitly refreshed (.startup/.history), or an unknown product ID appears.
        for source in descriptors {
            let request = ResourceRequest(url: source.incidentsURL, resource: .incidents)
            let conditional = cachedUsable ? cached?.conditionalHeaders[request.url] : nil
            let outcome = await fetchOutcome(request, conditional: conditional)
            issuedRequests.append(request)
            record(outcome, for: request)
            if case let .payload(data, _) = outcome {
                if let decoded = try? StatusAdapterSupport.decode([GoogleIncidentDTO].self, from: data) {
                    rawIncidentsByURL[source.incidentsURL] = decoded
                }
            }
        }

        for source in descriptors {
            let cachedCatalog = catalogCache.entry(for: source.productsURL)
            let initialNeedsProducts: Bool
            if let cachedCatalog {
                initialNeedsProducts = purpose == .startup || purpose == .history
                    || now.timeIntervalSince(cachedCatalog.fetchedAt) >= Self.catalogTTL
            } else {
                initialNeedsProducts = true
            }
            let hasUnknownProductID: Bool
            if let cachedCatalog, let incidents = rawIncidentsByURL[source.incidentsURL] {
                hasUnknownProductID = containsUnknownProductID(incidents, known: cachedCatalog.byID)
            } else {
                hasUnknownProductID = false
            }
            guard initialNeedsProducts || hasUnknownProductID else { continue }
            let request = ResourceRequest(url: source.productsURL, resource: .catalog)
            let conditional = cachedUsable ? cached?.conditionalHeaders[request.url] : nil
            let outcome = await fetchOutcome(request, conditional: conditional)
            issuedRequests.append(request)
            record(outcome, for: request)
        }

        let allNotModified = issuedRequests.allSatisfy {
            if case .notModified = outcomes[$0.url] { return true }
            return false
        }
        if allNotModified, cachedUsable, let cached {
            // A 304 validated the disk cache, but the in-memory parsed product
            // directory is still needed to serve subsequent routine polls.
            for source in descriptors where catalogCache.entry(for: source.productsURL) == nil {
                let request = ResourceRequest(url: source.productsURL, resource: .catalog)
                guard case .notModified = outcomes[source.productsURL] else { continue }
                let retry = await fetchOutcome(request, conditional: nil)
                if case let .payload(data, responseValidators) = retry,
                   let decoded = try? StatusAdapterSupport.decode(GoogleProductsResponse.self, from: data),
                   let list = decoded.products, !list.isEmpty {
                    catalogCache.store(list, for: source.productsURL, at: now)
                    validators = StatusAdapterSupport.mergeValidators(
                        base: validators, url: source.productsURL,
                        response: responseValidators, wasNotModified: false
                    )
                }
            }
            var reused = StatusAdapterSupport.reusedAfterNotModified(
                cached: cached.snapshot, now: now, validators: validators
            )
            if providerID == .googleAntigravity {
                reused.snapshot.overallStatus = .unsupportedSource
            }
            return reused
        }

        // For any 304 mixed with payloads (or with an unusable cache), retry without validators.
        for request in issuedRequests {
            guard case let .notModified(responseValidators) = outcomes[request.url] else { continue }
            _ = responseValidators
            if request.resource == .catalog, catalogCache.entry(for: request.url) != nil {
                // The parsed catalog is already in memory; the 304 only confirms it.
                continue
            }
            let retry = await fetchOutcome(request, conditional: nil)
            switch retry {
            case let .payload(data, responseValidators):
                rawIncidentsByURL.removeValue(forKey: request.url)
                record(.payload(data, responseValidators), for: request)
            case let .notModified(responseValidators):
                record(.notModified(responseValidators), for: request)
                outcomes[request.url] = .failure(StatusAdapterError.invalidPayload)
            case let .failure(error):
                record(.failure(error), for: request)
            }
        }

        // Decode both sources independently; one failing source degrades to unknown components.
        struct SourceResult {
            let descriptor: SourceDescriptor
            let products: [GoogleProductDTO]?
            let incidents: [ServiceIncident]?
            let failure: Error?
        }

        var sourceResults: [SourceResult] = []
        for descriptor in descriptors {
            var sourceError: Error?
            var products: [GoogleProductDTO]?
            var rawIncidents: [GoogleIncidentDTO]?

            let productOutcome = outcomes[descriptor.productsURL]
            if let productOutcome {
                switch productOutcome {
                case let .payload(data, _):
                    do {
                        let decoded = try StatusAdapterSupport.decode(GoogleProductsResponse.self, from: data)
                        let list = decoded.products ?? []
                        if list.isEmpty {
                            sourceError = StatusAdapterSupport.preferredError(sourceError, new: StatusAdapterError.emptyComponentCatalog)
                        } else {
                            products = list
                            catalogCache.store(list, for: descriptor.productsURL, at: now)
                        }
                    } catch {
                        sourceError = StatusAdapterSupport.preferredError(sourceError, new: error)
                    }
                case .notModified:
                    if let cachedCatalog = catalogCache.entry(for: descriptor.productsURL) {
                        products = cachedCatalog.products
                    } else {
                        sourceError = StatusAdapterSupport.preferredError(sourceError, new: StatusAdapterError.invalidPayload)
                    }
                case let .failure(error):
                    sourceError = StatusAdapterSupport.preferredError(sourceError, new: error)
                }
            } else if let cachedCatalog = catalogCache.entry(for: descriptor.productsURL) {
                products = cachedCatalog.products
            } else {
                sourceError = StatusAdapterSupport.preferredError(sourceError, new: StatusAdapterError.invalidPayload)
            }

            switch outcomes[descriptor.incidentsURL] ?? .failure(StatusAdapterError.invalidPayload) {
            case let .payload(data, _):
                do {
                    if let decoded = rawIncidentsByURL[descriptor.incidentsURL] {
                        rawIncidents = decoded
                    } else {
                        rawIncidents = try StatusAdapterSupport.decode([GoogleIncidentDTO].self, from: data)
                    }
                } catch {
                    sourceError = StatusAdapterSupport.preferredError(sourceError, new: error)
                }
            case let .failure(error):
                sourceError = StatusAdapterSupport.preferredError(sourceError, new: error)
            case .notModified:
                sourceError = StatusAdapterSupport.preferredError(sourceError, new: StatusAdapterError.invalidPayload)
            }

            if let sourceError {
                firstError = StatusAdapterSupport.preferredError(firstError, new: sourceError)
                sourceResults.append(SourceResult(descriptor: descriptor, products: nil, incidents: nil, failure: sourceError))
            } else {
                let normalizer = GoogleIncidentNormalizer()
                let normalized = normalizer.normalize(
                    incidents: rawIncidents ?? [],
                    providerID: providerID,
                    baseURL: descriptor.baseURL,
                    now: now
                )
                sourceResults.append(SourceResult(descriptor: descriptor, products: products, incidents: normalized, failure: nil))
            }
        }

        let successfulSources = sourceResults.filter { $0.failure == nil }
        if successfulSources.isEmpty {
            if let firstError { throw firstError }
            throw StatusAdapterError.noUsableSource
        }

        // Combine all normalized incidents across successful sources, filtered to relevant whitelist products.
        var combinedIncidents: [ServiceIncident] = []
        var seenIncidentIDs = Set<String>()
        for result in successfulSources {
            let relevantIDs = Set(result.descriptor.entries.map(\.id))
            for incident in result.incidents ?? [] {
                let relates = incident.affectedComponentIDs.contains(where: { relevantIDs.contains($0) })
                    || incident.hasAmbiguousGlobalScope
                guard relates else { continue }
                if seenIncidentIDs.insert(incident.id).inserted {
                    combinedIncidents.append(incident)
                }
            }
        }
        combinedIncidents.sort { lhs, rhs in
            if lhs.startedAt != rhs.startedAt { return lhs.startedAt > rhs.startedAt }
            return lhs.id < rhs.id
        }

        func isActive(_ incident: ServiceIncident, at date: Date) -> Bool {
            if let resolvedAt = incident.resolvedAt {
                return resolvedAt > date
            }
            return true
        }
        let activeIncidents = combinedIncidents.filter { isActive($0, at: now) }
        let resolvedIncidents = combinedIncidents.filter { !isActive($0, at: now) }

        var allComponents: [ServiceComponent] = []
        var productGroups: [ServiceProductGroup] = []
        var missingWhitelistIDs: [String] = []

        func makeComponent(
            entry: WhitelistEntry,
            catalogProduct: GoogleProductDTO?,
            source: SourceDescriptor,
            groupID: String,
            position: Int,
            sourceFailed: Bool
        ) -> ServiceComponent {
            let officialName: String
            let displayName: String
            var missing = false
            if let product = catalogProduct {
                let productTitle = product.title?.trimmingCharacters(in: .whitespacesAndNewlines)
                let productCurrent = product.currentTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
                officialName = (productTitle?.isEmpty == false ? productTitle! : entry.title)
                let current = productCurrent?.isEmpty == false ? productCurrent : entry.currentTitle
                displayName = Self.composedDisplayName(currentTitle: current, title: officialName)
            } else {
                missing = true
                officialName = entry.title
                displayName = Self.composedDisplayName(currentTitle: entry.currentTitle, title: entry.title)
                missingWhitelistIDs.append(entry.id)
            }
            let activeForProduct = activeIncidents.filter { $0.affectedComponentIDs.contains(entry.id) }
            let status: OfficialHealthState
            let description: String
            if missing {
                status = .unknown
                description = sourceFailed ? "数据源不可用" : "产品目录缺失"
            } else if let worst = activeForProduct.max(by: { $0.healthImpact.severityRank < $1.healthImpact.severityRank }) {
                status = worst.healthImpact
                if worst.isInformational {
                    description = entry.isDependency ? "\(Self.dependencyNote)；官方信息公告" : "官方信息公告"
                } else {
                    description = worst.title
                }
            } else {
                status = .noActiveIncident
                description = entry.isDependency ? "\(Self.dependencyNote)；未发现官方活动事件" : "未发现官方活动事件"
            }
            let related = combinedIncidents.filter { $0.affectedComponentIDs.contains(entry.id) }.map(\.id)
            return ServiceComponent(
                id: entry.id,
                providerID: providerID,
                groupID: groupID,
                displayName: displayName,
                officialName: officialName,
                position: position,
                currentStatus: status,
                statusDescription: description,
                lastUpdated: activeForProduct.first?.updatedAt,
                relatedIncidentIDs: related,
                dataSource: .officialGoogleDashboardJSON,
                isLeaf: true,
                parentGroupComponentID: nil,
                isPersonalScopeUnavailable: false
            )
        }

        var groupedComponents: [String: [ServiceComponent]] = [:]
        var groupNames: [String: String] = [:]
        var groupOrder: [String] = []
        func registerGroup(_ id: String, _ name: String) {
            if groupNames[id] == nil {
                groupNames[id] = name
                groupOrder.append(id)
            }
        }

        for sourceResult in sourceResults {
            let source = sourceResult.descriptor
            let catalog: [String: GoogleProductDTO]
            if let products = sourceResult.products {
                var map: [String: GoogleProductDTO] = [:]
                for product in products {
                    if let id = product.id?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty, map[id] == nil {
                        map[id] = product
                    }
                }
                catalog = map
            } else {
                catalog = [:]
            }
            let sourceFailed = sourceResult.failure != nil

            if providerID == .googleAntigravity {
                for entry in source.entries {
                    let groupID = entry.isDependency ? "google.antigravity.dependencies" : "google.antigravity.enterprise"
                    let groupName = entry.isDependency ? "依赖服务" : "Google Antigravity 企业版"
                    registerGroup(groupID, groupName)
                    let position = groupedComponents[groupID]?.count ?? 0
                    let component = makeComponent(
                        entry: entry,
                        catalogProduct: catalog[entry.id],
                        source: source,
                        groupID: groupID,
                        position: position,
                        sourceFailed: sourceFailed
                    )
                    groupedComponents[groupID, default: []].append(component)
                    allComponents.append(component)
                }
            } else {
                registerGroup(source.groupID, source.displayName)
                for (index, entry) in source.entries.enumerated() {
                    let component = makeComponent(
                        entry: entry,
                        catalogProduct: catalog[entry.id],
                        source: source,
                        groupID: source.groupID,
                        position: index,
                        sourceFailed: sourceFailed
                    )
                    groupedComponents[source.groupID, default: []].append(component)
                    allComponents.append(component)
                }
            }
        }
        for groupID in groupOrder {
            let components = groupedComponents[groupID] ?? []
            guard !components.isEmpty else { continue }
            productGroups.append(
                StatusAdapterSupport.makeProductGroup(
                    id: groupID,
                    providerID: providerID,
                    displayName: groupNames[groupID] ?? groupID,
                    components: components
                )
            )
        }

        if providerID == .googleAntigravity {
            let personalComponent = ServiceComponent(
                id: Self.personalComponentID,
                providerID: .googleAntigravity,
                groupID: "google.antigravity.personal",
                displayName: "Google Antigravity（个人版）",
                officialName: "Google Antigravity Personal",
                position: 0,
                currentStatus: .unsupportedSource,
                statusDescription: "个人版暂无独立官方状态源",
                lastUpdated: nil,
                relatedIncidentIDs: [],
                dataSource: .unsupported,
                isLeaf: true,
                parentGroupComponentID: nil,
                isPersonalScopeUnavailable: true
            )
            let personalGroup = StatusAdapterSupport.makeProductGroup(
                id: "google.antigravity.personal",
                providerID: .googleAntigravity,
                displayName: "Google Antigravity 个人版",
                components: [personalComponent]
            )
            productGroups.insert(personalGroup, at: 0)
            allComponents.append(personalComponent)
        }

        // Order groups deterministically for the instance.
        if providerID == .googleAntigravity {
            let order = [
                "google.antigravity.personal",
                "google.antigravity.enterprise",
                "google.antigravity.dependencies",
            ]
            productGroups.sort { lhs, rhs in
                let li = order.firstIndex(of: lhs.id) ?? Int.max
                let ri = order.firstIndex(of: rhs.id) ?? Int.max
                return li < ri
            }
        } else {
            let order = ["google.gemini.workspace", "google.gemini.cloud"]
            productGroups.sort { lhs, rhs in
                let li = order.firstIndex(of: lhs.id) ?? Int.max
                let ri = order.firstIndex(of: rhs.id) ?? Int.max
                return li < ri
            }
        }

        // The personal edition has no independent official status source. Enterprise
        // and dependency states stay inside their explicit product groups and must
        // never be aggregated into the provider-level personal status.
        let overall: OfficialHealthState = providerID == .googleAntigravity
            ? .unsupportedSource
            : StatusAdapterSupport.aggregateState(for: allComponents.map(\.currentStatus))
        missingWhitelistIDs = Array(Set(missingWhitelistIDs)).sorted()
        let diagnostics = StatusSchemaDiagnostics(
            summaryMissingIDs: [],
            unknownComponentIDs: [],
            missingWhitelistProductIDs: missingWhitelistIDs
        )
        let snapshot = StatusProviderSnapshot(
            id: providerID,
            displayName: providerID.displayName,
            officialURL: providerID.officialURL,
            statusSource: .officialGoogleDashboardJSON,
            sourceConfidence: providerID == .googleAntigravity ? .mixedWithEnterpriseOrDependencies : .incidentFeedOnly,
            overallStatus: overall,
            officialReportedOverallStatus: nil,
            productGroups: productGroups,
            activeIncidents: activeIncidents,
            recentResolvedIncidents: resolvedIncidents,
            scheduledMaintenances: [],
            freshness: .fresh,
            schemaDiagnostics: diagnostics,
            isIncidentSummaryUnavailable: false
        )
        return StatusAdapterSupport.finalize(candidate: snapshot, cached: cached, now: now, validators: validators)
    }

    static func composedDisplayName(currentTitle: String?, title: String) -> String {
        guard let current = currentTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
              !current.isEmpty, current != title else {
            return title
        }
        return "\(current) (\(title))"
    }
}
