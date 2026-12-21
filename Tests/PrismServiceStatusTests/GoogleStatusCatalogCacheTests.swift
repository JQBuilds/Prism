import Foundation
import PrismCore
import PrismServiceStatus
import Testing

@Suite(.timeLimit(.minutes(1)))
struct GoogleStatusCatalogCacheTests {
    @Test func reusesProductsCatalogAcrossRoutineAndManualPolls() async throws {
        let now = pbDate("2026-12-14T12:00:00Z")
        let validators = StatusConditionalHeaders(lastModified: "Mon, 14 Dec 2026 12:00:00 GMT")
        let workspaceIncidents = pbJSON([] as [Any])
        let cloudIncidents = pbJSON([] as [Any])
        let client = PBTestHTTPClient(replies: [
            pbGoogleWorkspaceProductsURL: .payload(pbGoogleProductsJSON(pbGoogleWorkspaceCatalog), validators),
            pbGoogleWorkspaceIncidentsURL: .payload(workspaceIncidents, validators),
            pbGoogleCloudProductsURL: .payload(pbGoogleProductsJSON(pbGoogleCloudCatalog), validators),
            pbGoogleCloudIncidentsURL: .payload(cloudIncidents, validators),
        ])
        let adapter = GoogleStatusAdapter(providerID: .googleGemini)

        let first = try await adapter.fetch(
            purpose: .routine, cached: nil, client: client, transport: .systemObservation, now: now
        )
        var requests = await client.requests
        func count(_ url: URL) -> Int { requests.filter { $0.url == url }.count }
        #expect(count(pbGoogleWorkspaceProductsURL) == 1)
        #expect(count(pbGoogleCloudProductsURL) == 1)
        #expect(count(pbGoogleWorkspaceIncidentsURL) == 1)
        #expect(count(pbGoogleCloudIncidentsURL) == 1)

        let second = try await adapter.fetch(
            purpose: .manual, cached: first, client: client, transport: .systemObservation,
            now: now.addingTimeInterval(60)
        )
        requests = await client.requests
        #expect(count(pbGoogleWorkspaceProductsURL) == 1)
        #expect(count(pbGoogleCloudProductsURL) == 1)
        #expect(count(pbGoogleWorkspaceIncidentsURL) == 2)
        #expect(count(pbGoogleCloudIncidentsURL) == 2)
        #expect(second.conditionalHeaders[pbGoogleCloudProductsURL]?.lastModified == validators.lastModified)
        #expect(second.snapshot.productGroups == first.snapshot.productGroups)

        let third = try await adapter.fetch(
            purpose: .routine, cached: second, client: client, transport: .systemObservation,
            now: now.addingTimeInterval(120)
        )
        requests = await client.requests
        #expect(count(pbGoogleCloudProductsURL) == 1)
        #expect(count(pbGoogleCloudIncidentsURL) == 3)

        // .history is the six-hour sync cycle and forces a catalog refresh.
        let history = try await adapter.fetch(
            purpose: .history, cached: third, client: client, transport: .systemObservation,
            now: now.addingTimeInterval(180)
        )
        requests = await client.requests
        #expect(count(pbGoogleWorkspaceProductsURL) == 2)
        #expect(count(pbGoogleCloudProductsURL) == 2)
        #expect(count(pbGoogleWorkspaceIncidentsURL) == 4)
        #expect(count(pbGoogleCloudIncidentsURL) == 4)
        #expect(history.conditionalHeaders[pbGoogleCloudProductsURL]?.lastModified == validators.lastModified)

        // The cached directory also expires after six hours on routine polls.
        _ = try await adapter.fetch(
            purpose: .routine, cached: history, client: client, transport: .systemObservation,
            now: now.addingTimeInterval(180 + 6 * 60 * 60 + 1)
        )
        requests = await client.requests
        #expect(count(pbGoogleWorkspaceProductsURL) == 3)
        #expect(count(pbGoogleCloudProductsURL) == 3)
        #expect(count(pbGoogleCloudIncidentsURL) == 5)
    }

    @Test func refreshesCatalogOnlyForSourceWithUnknownProductID() async throws {
        let now = pbDate("2026-12-14T12:00:00Z")
        let unknownID = "newUnknownProduct0001"
        let empty = pbJSON([] as [Any])
        let incidentWithUnknown = pbJSON([
            pbGoogleIncidentDict(
                id: "cloud-new-product",
                begin: "2026-12-14T09:00:00Z",
                statusImpact: "SERVICE_DISRUPTION",
                severity: "medium",
                affected: [
                    ("Z0FZJAMvEB4j3NbCJs6B", "Vertex Gemini API"),
                    (unknownID, "New Product"),
                ],
                uri: "incidents/cloud-new-product"
            ),
        ])
        let client = PBTestHTTPClient(sequences: [
            pbGoogleWorkspaceProductsURL: [.payload(pbGoogleProductsJSON(pbGoogleWorkspaceCatalog), StatusConditionalHeaders())],
            pbGoogleWorkspaceIncidentsURL: [.payload(empty, StatusConditionalHeaders())],
            pbGoogleCloudProductsURL: [.payload(pbGoogleProductsJSON(pbGoogleCloudCatalog), StatusConditionalHeaders())],
            pbGoogleCloudIncidentsURL: [
                .payload(empty, StatusConditionalHeaders()),
                .payload(incidentWithUnknown, StatusConditionalHeaders()),
            ],
        ])
        let adapter = GoogleStatusAdapter(providerID: .googleGemini)
        let first = try await adapter.fetch(
            purpose: .routine, cached: nil, client: client, transport: .systemObservation, now: now
        )
        let second = try await adapter.fetch(
            purpose: .routine, cached: first, client: client, transport: .systemObservation,
            now: now.addingTimeInterval(60)
        )
        let requests = await client.requests
        #expect(requests.filter { $0.url == pbGoogleCloudProductsURL }.count == 2)
        #expect(requests.filter { $0.url == pbGoogleWorkspaceProductsURL }.count == 1)
        #expect(requests.filter { $0.url == pbGoogleCloudIncidentsURL }.count == 2)
        #expect(requests.filter { $0.url == pbGoogleWorkspaceIncidentsURL }.count == 2)
        #expect(second.snapshot.activeIncidents.map(\.id) == ["cloud-new-product"])
    }

    @Test func newAdapterInstancePopulatesCatalogAfter304Validation() async throws {
        let now = pbDate("2026-12-14T12:00:00Z")
        let lastModified = StatusConditionalHeaders(lastModified: "Mon, 14 Dec 2026 12:00:00 GMT")
        let workspaceProducts = pbGoogleProductsJSON(pbGoogleWorkspaceCatalog)
        let cloudProducts = pbGoogleProductsJSON(pbGoogleCloudCatalog)
        let empty = pbJSON([] as [Any])
        let firstClient = PBTestHTTPClient(replies: [
            pbGoogleWorkspaceProductsURL: .payload(workspaceProducts, lastModified),
            pbGoogleWorkspaceIncidentsURL: .payload(empty, lastModified),
            pbGoogleCloudProductsURL: .payload(cloudProducts, lastModified),
            pbGoogleCloudIncidentsURL: .payload(empty, lastModified),
        ])
        let first = try await GoogleStatusAdapter(providerID: .googleGemini).fetch(
            purpose: .routine, cached: nil, client: firstClient, transport: .systemObservation, now: now
        )

        let secondClient = PBTestHTTPClient(sequences: [
            pbGoogleWorkspaceProductsURL: [
                .notModified(lastModified),
                .payload(workspaceProducts, lastModified),
            ],
            pbGoogleWorkspaceIncidentsURL: [.notModified(lastModified)],
            pbGoogleCloudProductsURL: [
                .notModified(lastModified),
                .payload(cloudProducts, lastModified),
            ],
            pbGoogleCloudIncidentsURL: [.notModified(lastModified)],
        ])
        let adapter = GoogleStatusAdapter(providerID: .googleGemini)
        let second = try await adapter.fetch(
            purpose: .routine, cached: first, client: secondClient, transport: .systemObservation,
            now: now.addingTimeInterval(60)
        )
        #expect(second.snapshot.productGroups == first.snapshot.productGroups)
        let secondRequests = await secondClient.requests
        let wsProductRequests = secondRequests.filter { $0.url == pbGoogleWorkspaceProductsURL }
        #expect(wsProductRequests.count == 2)
        #expect(wsProductRequests.first?.conditionalHeaders == lastModified)
        #expect(wsProductRequests.last?.conditionalHeaders == nil)

        let thirdClient = PBTestHTTPClient(replies: [
            pbGoogleWorkspaceIncidentsURL: .payload(empty, lastModified),
            pbGoogleCloudIncidentsURL: .payload(empty, lastModified),
        ])
        let third = try await adapter.fetch(
            purpose: .routine, cached: second, client: thirdClient, transport: .systemObservation,
            now: now.addingTimeInterval(120)
        )
        let thirdRequests = await thirdClient.requests
        #expect(thirdRequests.count == 2)
        #expect(!thirdRequests.contains {
            $0.url == pbGoogleWorkspaceProductsURL || $0.url == pbGoogleCloudProductsURL
        })
        #expect(third.snapshot.productGroups.flatMap(\.components).count
            == first.snapshot.productGroups.flatMap(\.components).count)
    }
}
