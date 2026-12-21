import Foundation
import PrismCore
import PrismStorage
import Testing

@Suite
struct OfficialStatusStoreTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let sourceURL = URL(string: "https://status.openai.com/api/v2/components.json")!
    private let provider: StatusProviderID = .openai

    private func makeDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func entry() -> OfficialStatusCacheEntry {
        let incident = ServiceIncident(
            id: "incident-fixture", providerID: provider, title: "<p>Example incident</p>",
            summary: "password=fixture-example " + String(repeating: "公", count: 300),
            severity: .minor, lifecycleStage: .investigating, healthImpact: .degradedPerformance,
            affectedComponentIDs: ["fixture-component"],
            startedAt: now.addingTimeInterval(-60),
            officialURL: URL(string: "https://status.openai.com/incidents/example?token=fixture-example"),
            updates: [IncidentUpdateEntry(
                id: "update-fixture", stage: .investigating, body: "Original source body", createdAt: now
            )],
            sourceKind: .officialStatuspageJSON
        )
        let snapshot = StatusProviderSnapshot(
            id: provider, displayName: "OpenAI", officialURL: provider.officialURL,
            statusSource: .officialStatuspageJSON, sourceConfidence: .componentLevelVerified,
            overallStatus: .degradedPerformance, activeIncidents: [incident], lastSuccessfulFetch: now,
            lastValidatedAt: now, lastAttemptAt: now, freshness: .fresh
        )
        return OfficialStatusCacheEntry(snapshot: snapshot, conditionalHeaders: [
            sourceURL: StatusConditionalHeaders(eTag: #"W/"fixture-42""#, lastModified: "Wed, 01 Jan 2025 00:00:00 GMT"),
            URL(string: "https://status.openai.com/private?token=fixture-example")!: StatusConditionalHeaders(eTag: "\"bad\""),
        ])
    }

    private func observation(at date: Date, provider: StatusProviderID = .openai) -> OfficialObservationEvent {
        OfficialObservationEvent(timestamp: date, kind: .snapshot(
            providerID: provider, componentStates: ["fixture-component": .degradedPerformance],
            sourceKind: .officialStatuspageJSON
        ))
    }

    private func boundary(
        _ reason: ObservationBoundaryReason, at date: Date, provider: StatusProviderID? = nil
    ) -> OfficialObservationEvent {
        OfficialObservationEvent(timestamp: date, kind: .sessionBoundary(reason: reason), boundaryProviderID: provider)
    }

    @Test func cacheAndValidatorsRoundTripWithSanitizedIncidents() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let date = now
        let original = entry()
        let store = try LocalOfficialStatusStore(directoryURL: directory, now: { date })
        let event = observation(at: now)
        try await store.save(original, observation: event)
        let reopened = try LocalOfficialStatusStore(directoryURL: directory, now: { date })
        let loaded = try #require(await reopened.cachedEntry(for: provider))
        #expect(loaded.snapshot.lastValidatedAt == now)
        #expect(loaded.snapshot.liveHealth(at: now) == .degradedPerformance)
        #expect(loaded.conditionalHeaders == [sourceURL: original.conditionalHeaders[sourceURL]!])

        let incident = try #require(loaded.snapshot.activeIncidents.first)
        #expect(incident.title == "Example incident")
        #expect(incident.summary.contains("[已脱敏]"))
        #expect(!incident.summary.contains("fixture-example"))
        #expect(incident.title.count + incident.summary.count <= 200)
        #expect(incident.officialURL?.query == nil)
        #expect(incident.updates.isEmpty)

        #expect(try await reopened.observations(for: provider, from: now, to: now.addingTimeInterval(1)) == [event])
        let directoryMode = try FileManager.default.attributesOfItem(atPath: directory.path)[.posixPermissions] as? Int
        #expect(directoryMode == 0o700)
        for suffix in ["", "-wal", "-shm"] {
            let path = store.databaseURL.path + suffix
            let mode = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int
            #expect(mode == 0o600)
        }
    }

    @Test func observationsPruneAtNinetyDaysAndRetainApplicablePrecedingRecords() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let date = now
        let store = try LocalOfficialStatusStore(directoryURL: directory, now: { date.addingTimeInterval(-60) })
        let cutoff = now.addingTimeInterval(-90 * 86_400)
        let expired = observation(at: cutoff.addingTimeInterval(-1))
        let oldestRetained = observation(at: cutoff)
        let precedingSnapshot = observation(at: now.addingTimeInterval(-4))
        let precedingBoundary = boundary(.sleep, at: now.addingTimeInterval(-3))
        let unrelatedBoundary = boundary(.sourceError, at: now.addingTimeInterval(-2), provider: .anthropic)
        let next = observation(at: now)
        let end = boundary(.pause, at: now.addingTimeInterval(1))

        for event in [end, expired, oldestRetained, next, precedingSnapshot, unrelatedBoundary, precedingBoundary] {
            try await store.append(event)
        }

        let pruned = try LocalOfficialStatusStore(directoryURL: directory, now: { date })
        let all = try await pruned.observations(for: provider, from: .distantPast, to: .distantFuture)
        #expect(all == [oldestRetained, precedingSnapshot, precedingBoundary, next, end])
        #expect(try await pruned.observations(
            for: provider, from: now, to: end.timestamp
        ) == [precedingSnapshot, precedingBoundary, next])
        #expect(try await pruned.observations(
            for: .anthropic, from: now, to: end.timestamp
        ) == [unrelatedBoundary])
    }

    @Test func disabledRemovesFilesAndNeverCreatesThemUntilEnabled() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let date = now
        let cache = entry()
        let event = observation(at: now)
        let store = try LocalOfficialStatusStore(directoryURL: directory, now: { date })
        try await store.save(cache, observation: event)
        try await store.applyRetention(.disabled, now: now)
        try await store.save(cache, observation: event)
        try await store.append(event)
        #expect(try await store.cachedEntry(for: provider) == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)

        try await store.applyRetention(.twentyFourHours, now: now)
        try await store.save(cache, observation: event)
        #expect(FileManager.default.fileExists(atPath: store.databaseURL.path))
        try await store.clear()
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
        #expect(try await store.cachedEntry(for: provider) == nil)
        #expect(try await store.observations(for: provider, from: .distantPast, to: .distantFuture).isEmpty)

        try await store.save(cache, observation: event)
        let disabled = try LocalOfficialStatusStore(directoryURL: directory, retentionPolicy: .disabled, now: { date })
        try await disabled.save(cache, observation: event)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    @Test func corruptDatabaseIsRebuiltWithoutTouchingLocalHistory() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let history = try LocalHistoryStore(directoryURL: directory)
        let sample = ProbeSample(
            timestamp: now, serviceID: .chatgpt, endpointID: "chatgpt.website", endpointRole: .website,
            routeEpochID: RouteEpochID(), pathID: "test-path", evidenceLevel: .verifiedConnection,
            httpStatusCode: 200, category: .success2xx, timing: ProbeTimingBreakdown(totalDurationMs: 80),
            connectionMode: .freshConnection
        )
        try await history.append(sample)

        let officialURL = directory.appendingPathComponent(LocalOfficialStatusStore.databaseFilename)
        try Data("invalid SQLite fixture".utf8).write(to: officialURL)
        let date = now
        let store = try LocalOfficialStatusStore(directoryURL: directory, now: { date })
        #expect(try await store.cachedEntry(for: provider) == nil)
        try await store.save(entry(), observation: observation(at: now))
        #expect(try await store.cachedEntry(for: provider)?.snapshot.id == provider)
        try await store.clear()
        let local = try await history.samples(for: .chatgpt, endpointID: sample.endpointID, routeEpochID: sample.routeEpochID,
                                              in: now...now.addingTimeInterval(1))
        #expect(local.map(\.id) == [sample.id])
    }

    @Test func exportsOnlyPublicSchemaIDsAndPreservesLegacyReport() throws {
        let exporter = SanitizedDiagnosticsExporter()
        let diagnostics: [StatusProviderID: StatusSchemaDiagnostics] = [.openai: StatusSchemaDiagnostics(
            summaryMissingIDs: ["missing-component"], unknownComponentIDs: ["unknown-component", "password=fixture-example"],
            missingWhitelistProductIDs: ["missing-product"]
        )]
        let json = exporter.export(
            format: .json, appVersion: "1.1", systemVersion: "test", settings: AppSettings(),
            proxy: nil, windows: [], diagnostics: [], recentSamples: [], statusSchemaDiagnostics: diagnostics
        )
        #expect(json.contains("statusSchemaDiagnostics"))
        for value in ["missing-component", "unknown-component", "missing-product"] { #expect(json.contains(value)) }
        #expect(!json.contains("fixture-example"))
        let report = exporter.report(
            appVersion: "1.1", systemVersion: "test", settings: AppSettings(),
            proxy: nil, windows: [], diagnostics: [], recentSamples: []
        )
        #expect(report.statusSchemaDiagnostics == nil)
    }

    @Test func componentDescriptionsDropPublicLinksAndRedactionOnlyPlaceholders() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let date = now
        func component(_ id: String, _ description: String?) -> ServiceComponent {
            ServiceComponent(
                id: id, providerID: .anthropic, groupID: "claude-group",
                displayName: id, officialName: id, currentStatus: .operational,
                statusDescription: description, dataSource: .officialStatuspageJSON
            )
        }
        let components = [
            component("docs-url", "https://docs.anthropic.com/en/docs/claude-code"),
            component("plain-url", "https://example.com/status"),
            component("www-url", "www.example.com/help"),
            component("whitespace", "   "),
            component("punctuation", " — · ... "),
            component("placeholder", "[已脱敏]"),
            component("redacted-only", "password=fixture-example"),
            component("meaningful-with-url", "See https://docs.anthropic.com/en/docs for details"),
            component("plain", "Official docs"),
        ]
        let group = ServiceProductGroup(
            id: "claude-group", providerID: .anthropic, displayName: "Claude",
            components: components, aggregateStatus: .operational
        )
        let snapshot = StatusProviderSnapshot(
            id: .anthropic, displayName: StatusProviderID.anthropic.displayName,
            officialURL: StatusProviderID.anthropic.officialURL,
            statusSource: .officialStatuspageJSON, sourceConfidence: .componentLevelVerified,
            overallStatus: .operational, productGroups: [group],
            lastSuccessfulFetch: now, lastValidatedAt: now, lastAttemptAt: now, freshness: .fresh
        )
        let store = try LocalOfficialStatusStore(directoryURL: directory, now: { date })
        try await store.save(OfficialStatusCacheEntry(snapshot: snapshot), observation: nil)

        let reopened = try LocalOfficialStatusStore(directoryURL: directory, now: { date })
        let loaded = try #require(await reopened.cachedEntry(for: .anthropic))
        let byID = Dictionary(
            uniqueKeysWithValues: loaded.snapshot.productGroups[0].components.map { ($0.id, $0) }
        )
        for id in ["docs-url", "plain-url", "www-url", "whitespace", "punctuation", "placeholder", "redacted-only"] {
            #expect(byID[id]?.statusDescription == nil, "Expected nil description for \(id)")
        }
        #expect(byID["meaningful-with-url"]?.statusDescription == "See for details")
        #expect(byID["plain"]?.statusDescription == "Official docs")
    }
}
