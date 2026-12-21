import Foundation
import PrismCore
@testable import PrismServiceStatus
import Synchronization
import Testing

private let fixtureURL = URL(string: "https://status.openai.com/prism-test/summary")!
private let fixtureDate = Date(timeIntervalSince1970: 1_800_000_000)
private let fixtureTransport = ProbeTransportRoute.socks5(host: "localhost", port: 7890)

private final class TestDate: Sendable {
    private let value = Mutex(fixtureDate)
    var now: Date { value.withLock { $0 } }
    func advance(_ seconds: TimeInterval) { value.withLock { $0 = $0.addingTimeInterval(seconds) } }
}

private func makeEntry(
    providerID: StatusProviderID = .openai,
    validatedAt: Date = fixtureDate,
    activeIncidents: [ServiceIncident] = [],
    overallStatus: OfficialHealthState? = nil
) -> OfficialStatusCacheEntry {
    let provider = providerID
    let leaf = ServiceComponent(
        id: "work-fixture", providerID: provider, groupID: "chatgpt-fixture",
        displayName: "ChatGPT Work", officialName: "ChatGPT Work", currentStatus: .operational,
        dataSource: .officialStatuspageJSON
    )
    return OfficialStatusCacheEntry(snapshot: StatusProviderSnapshot(
        id: provider, displayName: provider.displayName, officialURL: provider.officialURL,
        statusSource: .officialStatuspageJSON, sourceConfidence: .componentLevelVerified,
        overallStatus: overallStatus ?? .operational,
        productGroups: [ServiceProductGroup(
            id: "chatgpt-fixture", providerID: provider, displayName: "ChatGPT",
            components: [leaf], aggregateStatus: .operational, operationalCount: 1
        )],
        activeIncidents: activeIncidents,
        lastSuccessfulFetch: validatedAt, lastValidatedAt: validatedAt, lastAttemptAt: validatedAt,
        freshness: .fresh, lastPayloadChangedAt: validatedAt
    ), conditionalHeaders: [fixtureURL: StatusConditionalHeaders(eTag: "\"fixture\"")])
}

private actor MockStatusClient: StatusSourceHTTPClientProtocol {
    struct Call: Sendable {
        var validators: StatusConditionalHeaders?
        var transport: ProbeTransportRoute
    }

    private let results: [Result<StatusSourceHTTPResponse, any Error>]
    private let firstDelay: Duration
    private var waiters: [(Int, CheckedContinuation<Void, Never>)] = []
    private(set) var calls: [Call] = []
    private(set) var cancelled = 0

    init(_ results: [Result<StatusSourceHTTPResponse, any Error>], firstDelay: Duration = .zero) {
        self.results = results
        self.firstDelay = firstDelay
    }

    func fetch(
        _ url: URL, providerID: StatusProviderID, resource: StatusSourceResourceKind,
        conditionalHeaders: StatusConditionalHeaders?, transport: ProbeTransportRoute
    ) async throws -> StatusSourceHTTPResponse {
        let index = calls.count
        calls.append(Call(validators: conditionalHeaders, transport: transport))
        for (threshold, waiter) in waiters where calls.count >= threshold { waiter.resume() }
        waiters.removeAll { calls.count >= $0.0 }
        if index == 0 {
            do { try await Task.sleep(for: firstDelay) } catch {
                cancelled += 1
                throw error
            }
        }
        return try results[min(index, results.count - 1)].get()
    }

    func waitForCalls(_ count: Int) async {
        if calls.count >= count { return }
        await withCheckedContinuation { waiters.append((count, $0)) }
    }
}

private actor MockStatusAdapter: StatusProviderAdapterProtocol {
    nonisolated let providerID: StatusProviderID
    private(set) var purposes: [StatusProviderFetchPurpose] = []
    private let entryForFetch: @Sendable (StatusProviderID, Date) -> OfficialStatusCacheEntry

    init(
        providerID: StatusProviderID = .openai,
        entryForFetch: @escaping @Sendable (StatusProviderID, Date) -> OfficialStatusCacheEntry = { id, date in
            makeEntry(providerID: id, validatedAt: date)
        }
    ) {
        self.providerID = providerID
        self.entryForFetch = entryForFetch
    }

    func fetch(
        purpose: StatusProviderFetchPurpose, cached: OfficialStatusCacheEntry?,
        client: any StatusSourceHTTPClientProtocol, transport: ProbeTransportRoute, now: Date
    ) async throws -> OfficialStatusCacheEntry {
        purposes.append(purpose)
        switch try await client.fetch(fixtureURL, providerID: providerID, resource: .summary,
                                      conditionalHeaders: cached?.conditionalHeaders[fixtureURL], transport: transport) {
        case let .payload(_, validators):
            var entry = entryForFetch(providerID, now)
            entry.conditionalHeaders[fixtureURL] = validators
            return entry
        case let .notModified(validators):
            var entry = try #require(cached)
            entry.conditionalHeaders[fixtureURL] = validators
            entry.snapshot.lastValidatedAt = now
            return entry
        }
    }
}

private actor MockOfficialStore: OfficialStatusStoreProtocol {
    private(set) var entry: OfficialStatusCacheEntry?
    private(set) var events: [OfficialObservationEvent] = []
    private var saveWaiters: [(Int, CheckedContinuation<Void, Never>)] = []
    private var saveCount = 0

    init(_ entry: OfficialStatusCacheEntry? = nil) { self.entry = entry }

    func cachedEntry(for providerID: StatusProviderID) async throws -> OfficialStatusCacheEntry? { entry }

    func save(_ entry: OfficialStatusCacheEntry, observation: OfficialObservationEvent?) async throws {
        self.entry = entry
        if let observation { events.append(observation) }
        saveCount += 1
        for (threshold, waiter) in saveWaiters where saveCount >= threshold { waiter.resume() }
        saveWaiters.removeAll { saveCount >= $0.0 }
    }

    func append(_ event: OfficialObservationEvent) async throws { events.append(event) }

    func observations(for providerID: StatusProviderID, from start: Date, to end: Date) async throws
        -> [OfficialObservationEvent] {
        events.filter { $0.timestamp >= start && $0.timestamp < end }
    }

    func applyRetention(_ policy: RetentionPolicy, now: Date) async throws {}

    func clear() async throws {
        entry = nil
        events = []
    }

    func waitForSaves(_ count: Int) async {
        if saveCount >= count { return }
        await withCheckedContinuation { saveWaiters.append((count, $0)) }
    }
}

private final class OfficialStatusURLFixture: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { request.url?.path.hasPrefix("/prism-test/") == true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        if url.lastPathComponent == "unsafe-redirect" {
            let target = URL(string: "https://127.0.0.1/prism-test/round-trip")!
            let redirect = HTTPURLResponse(url: url, statusCode: 302, httpVersion: "HTTP/1.1",
                                           headerFields: ["Location": target.absoluteString])!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: redirect)
            return
        }
        let status: Int
        var headers = ["Cache-Control": "max-age=60"]
        var data = Data()
        switch url.lastPathComponent {
        case "round-trip":
            status = 200
            headers["Content-Type"] = "application/json"
            data = Data((request.value(forHTTPHeaderField: "Cache-Control") ?? "").utf8)
            headers["Content-Length"] = String(data.count)
        case "conditional":
            if request.value(forHTTPHeaderField: "If-None-Match") == "\"fixture\"",
               request.value(forHTTPHeaderField: "If-Modified-Since") == "Wed, 01 Jan 2025 00:00:00 GMT" {
                status = 304
                headers["ETag"] = "\"refreshed-fixture\""
            } else {
                status = 412
            }
        case "rate":
            status = 429
            headers["Retry-After"] = "120"
            headers["Content-Type"] = "text/html"
        case "html":
            status = 200
            headers["Content-Type"] = "text/html"
        case "large":
            status = 200
            headers["Content-Type"] = "application/json"
            data = Data(repeating: 0, count: StatusSourceResourceKind.summary.compressedByteLimit + 1)
        default:
            status = 404
            headers["Content-Type"] = "text/html"
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        for offset in stride(from: 0, to: data.count, by: 32_768) {
            client?.urlProtocol(self, didLoad: data.subdata(in: offset..<min(offset + 32_768, data.count)))
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite(.timeLimit(.minutes(1)))
struct OfficialStatusEngineTests {
    private let success = Result<StatusSourceHTTPResponse, any Error>.success(
        .payload(Data("{}".utf8), validators: StatusConditionalHeaders(eTag: "\"fixture\""))
    )

    private func service(
        _ client: MockStatusClient, _ store: MockOfficialStore, _ clock: TestDate,
        adapter: MockStatusAdapter = MockStatusAdapter()
    ) -> OfficialStatusService {
        OfficialStatusService(
            adapters: [adapter], client: client, store: store,
            transport: { _ in fixtureTransport }, now: { clock.now }, jitter: { 1 }
        )
    }

    private func service(
        adapters: [any StatusProviderAdapterProtocol], client: MockStatusClient,
        store: MockOfficialStore, clock: TestDate
    ) -> OfficialStatusService {
        OfficialStatusService(
            adapters: adapters, client: client, store: store,
            transport: { _ in fixtureTransport }, now: { clock.now }, jitter: { 1 }
        )
    }

    @Test func startupAndConcurrentManualRefreshesShareOneRequestAndSnapshot() async throws {
        let client = MockStatusClient([success], firstDelay: .milliseconds(150))
        let store = MockOfficialStore()
        let clock = TestDate()
        let service = service(client, store, clock)
        let firstSubscriber = await service.snapshotUpdates()
        let secondSubscriber = await service.snapshotUpdates()
        await service.loadCachedSnapshots()
        await client.waitForCalls(1)
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<12 { group.addTask { await service.refresh(.manual) } }
        }
        await store.waitForSaves(1)
        #expect(await client.calls.count == 1)
        #expect(await client.calls.first?.transport == fixtureTransport)
        var first = firstSubscriber.makeAsyncIterator()
        var second = secondSubscriber.makeAsyncIterator()
        #expect(await first.next()?[.openai]?.overallStatus == .operational)
        #expect(await second.next()?[.openai]?.overallStatus == .operational)
        await service.refresh(.manual)
        #expect(await client.calls.count == 1)
        await service.shutdown()
    }

    @Test func cacheStreamsBeforeStartupAnd304OnlyAdvancesValidation() async throws {
        let original = makeEntry(validatedAt: fixtureDate.addingTimeInterval(-901))
        let validators = StatusConditionalHeaders(eTag: "\"refreshed-fixture\"")
        let client = MockStatusClient([.success(.notModified(validators: validators))], firstDelay: .milliseconds(150))
        let store = MockOfficialStore(original)
        let service = service(client, store, TestDate())
        let stream = await service.snapshotUpdates()
        var iterator = stream.makeAsyncIterator()
        #expect(await iterator.next()?.isEmpty == true)
        await service.loadCachedSnapshots()
        let cached = try #require(await iterator.next()?[.openai])
        #expect(cached.freshness == .stale)
        #expect(cached.liveHealth(at: fixtureDate) == .unknown)

        await store.waitForSaves(1)
        let validated = try #require(await store.entry)
        #expect(validated.snapshot.productGroups == original.snapshot.productGroups)
        #expect(validated.snapshot.lastPayloadChangedAt == original.snapshot.lastPayloadChangedAt)
        #expect(validated.snapshot.lastSuccessfulFetch == original.snapshot.lastSuccessfulFetch)
        #expect(validated.snapshot.lastValidatedAt == fixtureDate)
        #expect(validated.snapshot.lastAttemptAt == fixtureDate)
        #expect(validated.snapshot.freshness == .fresh)
        #expect(validated.conditionalHeaders[fixtureURL] == validators)
        #expect(await client.calls.first?.validators == original.conditionalHeaders[fixtureURL])
        let observation = try #require(await store.events.first)
        guard case let .snapshot(provider, states, _) = observation.kind else {
            Issue.record("Expected validated observation")
            return
        }
        #expect(provider == .openai)
        #expect(states["work-fixture"] == .operational)
        await service.shutdown()
    }

    @Test func retryAfterSuppressesManualRequestsAndRetainsStaleCache() async throws {
        let original = makeEntry(validatedAt: fixtureDate.addingTimeInterval(-5))
        let retryDate = fixtureDate.addingTimeInterval(120)
        let client = MockStatusClient([.failure(StatusSourceHTTPError.httpStatus(429, retryAfter: retryDate)), success])
        let clock = TestDate()
        let store = MockOfficialStore(original)
        let service = service(client, store, clock)
        await service.loadCachedSnapshots()
        await store.waitForSaves(1)

        let failed = try #require(await store.entry?.snapshot)
        #expect(failed.overallStatus == .operational)
        #expect(failed.productGroups == original.snapshot.productGroups)
        #expect(failed.lastValidatedAt == original.snapshot.lastValidatedAt)
        #expect(failed.lastAttemptAt == fixtureDate)
        #expect(failed.freshness == .stale)
        #expect(failed.liveHealth(at: fixtureDate) == .unknown)
        #expect(failed.lastFailureSummary?.contains("429") == true)
        #expect(await store.events.first?.kind == .sessionBoundary(reason: .sourceError))
        #expect(await store.events.first?.boundaryProviderID == .openai)

        clock.advance(110)
        await service.refresh(.manual)
        await service.refresh(.history(.openai))
        #expect(await client.calls.count == 1)
        clock.advance(11)
        await service.refresh(.manual)
        #expect(await client.calls.count == 2)
        #expect(await store.entry?.snapshot.freshness == .fresh)
        await service.shutdown()
    }

    @Test func suspensionCancelsRequestsAndRecordsBoundariesWithoutCatchUp() async throws {
        let client = MockStatusClient([success], firstDelay: .seconds(60))
        let clock = TestDate()
        let store = MockOfficialStore(makeEntry())
        let adapter = MockStatusAdapter()
        let service = service(client, store, clock, adapter: adapter)
        await service.loadCachedSnapshots()
        await client.waitForCalls(1)
        await service.setPollingMode(.paused)
        await service.setPollingMode(.sleeping)
        await service.setPollingMode(.offline)
        await service.refresh(.history(.openai))
        let stream = await service.snapshotUpdates()
        var iterator = stream.makeAsyncIterator()
        #expect(await iterator.next()?[.openai]?.freshness == .cachedOffline)
        #expect(await client.calls.count == 1)

        clock.advance(12 * 60 * 60)
        await service.setPollingMode(.expanded)
        await store.waitForSaves(1)
        #expect(await client.cancelled == 1)
        #expect(await client.calls.count == 2)
        let purposes = await adapter.purposes
        #expect(purposes.count == 2)
        #expect(!purposes.contains(.history))
        await service.shutdown()
        let boundaries = await store.events.compactMap { event -> ObservationBoundaryReason? in
            if case let .sessionBoundary(reason) = event.kind { return reason }
            return nil
        }
        #expect(boundaries == [.pause, .sleep, .offline, .resume, .appExit])
    }

    @Test func manualHistoryDebouncesIndependentlyOfStartupAndRoutine() async {
        let client = MockStatusClient([success])
        let store = MockOfficialStore()
        let adapter = MockStatusAdapter()
        let service = service(client, store, TestDate(), adapter: adapter)
        await service.loadCachedSnapshots()
        await store.waitForSaves(1)
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<10 { group.addTask { await service.refresh(.history(.openai)) } }
        }
        #expect(await adapter.purposes == [.startup, .history])
        await service.shutdown()
    }

    @Test func validatesProviderURLsAndRedirectLocation() throws {
        for address in [
            "http://status.openai.com/summary.json",
            "https://status.openai.com@127.0.0.1/summary.json",
            "https://user@status.openai.com/summary.json",
            "https://status.openai.com.evil.example/summary.json",
            "https://status.openai.com:444/summary.json",
            "https://127.0.0.1/summary.json",
            "https://[::1]/summary.json",
        ] {
            #expect(throws: StatusSourceHTTPError.self) {
                try StatusSourceHTTPClient.validate(URL(string: address)!, for: .openai)
            }
        }

        let base = URL(string: "https://www.google.com/appsstatus/dashboard/products.json")!
        try StatusSourceHTTPClient.validate(base, for: .googleGemini)
        #expect(try StatusSourceHTTPClient.redirectURL("incidents.json", relativeTo: base, provider: .googleGemini)
                == URL(string: "https://www.google.com/appsstatus/dashboard/incidents.json"))
        for location in ["//192.168.1.1/", "/search", "/appsstatus/dashboard/../search",
                         "/appsstatus/dashboard/%2e%2e/search", "//status.claude.com/api/v2/summary.json"] {
            #expect(throws: StatusSourceHTTPError.self) {
                try StatusSourceHTTPClient.redirectURL(location, relativeTo: base, provider: .googleGemini)
            }
        }
        let legacy = URL(string: "https://status.anthropic.com/api/v2/summary.json")!
        let claude = try StatusSourceHTTPClient.redirectURL(
            "https://status.claude.com/api/v2/summary.json", relativeTo: legacy, provider: .anthropic
        )
        #expect(claude.host == "status.claude.com")
    }

    @Test func checksIndependentEncodedAndDecodedLimits() throws {
        let resource = StatusSourceResourceKind.summary
        func headers(length: Int) -> HTTPURLResponse {
            HTTPURLResponse(url: fixtureURL, statusCode: 200, httpVersion: "HTTP/1.1",
                            headerFields: ["Content-Encoding": "gzip", "Content-Length": String(length)])!
        }
        var oversized = StatusSourceHTTPClient.BodyBudget(resource: resource)
        #expect(throws: StatusSourceHTTPError.self) {
            try oversized.acceptHeaders(headers(length: resource.compressedByteLimit + 1))
        }

        var compressed = StatusSourceHTTPClient.BodyBudget(resource: resource)
        try compressed.acceptHeaders(headers(length: 1_024))
        try compressed.append(Data(repeating: 0, count: resource.decodedByteLimit))
        #expect(compressed.decoded.count == resource.decodedByteLimit)
        #expect(throws: StatusSourceHTTPError.self) { try compressed.append(Data([0])) }
        try compressed.verify(wireBytes: 1_024)
        try compressed.verify(wireBytes: 1_042)
        #expect(throws: URLError.self) { try compressed.verify(wireBytes: 1_023) }
        #expect(throws: StatusSourceHTTPError.self) {
            try compressed.verify(wireBytes: Int64(resource.compressedByteLimit + 1))
        }
    }

    @Test func downloaderChecksStatusHeadersAndStreamingBody() async throws {
        let downloader = StatusSourceHTTPClient {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [OfficialStatusURLFixture.self]
            return configuration
        }
        func url(_ name: String) -> URL { fixtureURL.deletingLastPathComponent().appendingPathComponent(name) }
        let received = try await downloader.fetchWithMetadata(
            url("round-trip"), providerID: .openai, resource: .summary,
            conditionalHeaders: nil, transport: .systemObservation, cacheControl: "no-cache"
        )
        guard case let .payload(data, _) = received.response else {
            Issue.record("Expected payload")
            return
        }
        #expect(data == Data("no-cache".utf8))
        #expect(received.cacheControl == "max-age=60")

        let conditional = try await downloader.fetch(
            url("conditional"), providerID: .openai, resource: .summary,
            conditionalHeaders: StatusConditionalHeaders(eTag: "\"fixture\"", lastModified: "Wed, 01 Jan 2025 00:00:00 GMT"),
            transport: .systemObservation
        )
        guard case let .notModified(validators) = conditional else {
            Issue.record("Expected 304")
            return
        }
        #expect(validators.eTag == "\"refreshed-fixture\"")
        #expect(validators.lastModified == "Wed, 01 Jan 2025 00:00:00 GMT")

        let minimumRetryDate = Date().addingTimeInterval(120)
        do {
            _ = try await downloader.fetch(url("rate"), providerID: .openai, resource: .summary,
                                           conditionalHeaders: nil, transport: .systemObservation)
            Issue.record("Expected HTTP 429")
        } catch let StatusSourceHTTPError.httpStatus(429, retryAfter) {
            #expect(try #require(retryAfter) >= minimumRetryDate)
        }
        #expect(StatusSourceHTTPClient.retryAfter("Fri, 15 Jan 2027 08:00:00 GMT", now: .now) != nil)
        do {
            _ = try await downloader.fetch(url("html"), providerID: .openai, resource: .summary,
                                           conditionalHeaders: nil, transport: .systemObservation)
            Issue.record("Expected HTML rejection")
        } catch StatusSourceHTTPError.unexpectedContentType {}
        do {
            _ = try await downloader.fetch(url("large"), providerID: .openai, resource: .summary,
                                           conditionalHeaders: nil, transport: .systemObservation)
            Issue.record("Expected body byte limit rejection")
        } catch StatusSourceHTTPError.payloadTooLarge {}
        do {
            _ = try await downloader.fetch(url("unsafe-redirect"), providerID: .openai, resource: .summary,
                                           conditionalHeaders: nil, transport: .systemObservation)
            Issue.record("Expected redirect rejection")
        } catch StatusSourceHTTPError.unsafeURL {}
    }

    @Test func diagnosesAllSixCrossEvidenceScenarios() {
        func local(_ service: ServiceID, failing: Bool = false) -> ServiceWindowStats {
            ServiceWindowStats(
                serviceID: service, endpointID: "test-endpoint", routeEpochID: RouteEpochID(), pathID: "test-path",
                windowDescription: "test-window", validSampleCount: 3, successSampleCount: failing ? 0 : 3,
                nonTimeoutFailureCount: failing ? 3 : 0, timeoutCount: 0, consecutiveFailureCount: failing ? 3 : 0,
                latestCategory: failing ? .tcpFailed : .success2xx, scoreState: .sampling(collected: 3, required: 10)
            )
        }
        let diagnoser = OfficialStatusCrossDiagnoser()
        let chatGPT = local(.chatgpt)
        let claude = local(.claude, failing: true)
        let outages = AggregatedOfficialStatus(health: .partialOutage, freshness: .fresh, affectedCount: 4)
        let oneOutage = AggregatedOfficialStatus(health: .partialOutage, freshness: .fresh, affectedCount: 1)
        let healthy = AggregatedOfficialStatus(health: .operational, freshness: .fresh, operationalCount: 3)
        let stale = AggregatedOfficialStatus(health: .operational, freshness: .stale)
        let enterpriseHealthy = AggregatedOfficialStatus(
            health: .noActiveIncident, freshness: .fresh, noActiveIncidentCount: 1, unsupportedCount: 1
        )

        #expect(diagnoser.diagnose(local: chatGPT, official: oneOutage) == .officialIssueLocallyReachable)
        #expect(diagnoser.explanation(local: chatGPT, official: oneOutage, affectedComponentNames: ["ChatGPT Work"])
                == "当前代理连接正常，OpenAI 报告 ChatGPT Work 部分服务异常。")
        #expect(diagnoser.diagnose(local: claude, official: healthy) == .localPathIssue)
        #expect(diagnoser.explanation(local: claude, official: healthy, otherLocal: [chatGPT, local(.gemini)])
                == "Claude 本地访问异常，官方暂未报告故障，建议检查当前代理线路。")
        #expect(diagnoser.diagnose(local: claude, official: stale) == .localIssueWithOfficialUnknown)
        #expect(diagnoser.explanation(local: claude, official: stale,
                                     otherLocal: [local(.chatgpt, failing: true), local(.gemini, failing: true)])
                == "本地网络或代理可能异常，暂时无法获取最新官方状态。")
        #expect(diagnoser.explanation(local: chatGPT, official: outages) == "网络连接正常，服务商存在已公布故障。")
        #expect(diagnoser.explanation(local: chatGPT, official: oneOutage, affectedComponentNames: ["Dots"])
                == "ChatGPT 部分组件异常，1 个组件受影响。")
        #expect(diagnoser.explanation(local: local(.antigravity), official: enterpriseHealthy)
                == "本地连接正常，个人版暂无独立官方状态数据。")
    }

    @Test func englishCrossDiagnosisExplanationsCoverEveryBranchWithoutChinese() {
        func local(_ service: ServiceID, failing: Bool = false, stale: Bool = false) -> ServiceWindowStats {
            ServiceWindowStats(
                serviceID: service, endpointID: "test-endpoint", routeEpochID: RouteEpochID(), pathID: "test-path",
                windowDescription: "test-window", validSampleCount: 3, successSampleCount: failing ? 0 : 3,
                nonTimeoutFailureCount: failing ? 3 : 0, timeoutCount: 0, consecutiveFailureCount: failing ? 3 : 0,
                latestCategory: failing ? .tcpFailed : .success2xx,
                scoreState: .sampling(collected: 3, required: 10), isStale: stale
            )
        }
        let diagnoser = OfficialStatusCrossDiagnoser()
        let chatGPT = local(.chatgpt)
        let claudeFailing = local(.claude, failing: true)
        let unknownLocal = local(.gemini, stale: true)
        let oneOutage = AggregatedOfficialStatus(health: .partialOutage, freshness: .fresh, affectedCount: 1)
        let multiOutage = AggregatedOfficialStatus(health: .partialOutage, freshness: .fresh, affectedCount: 4)
        let healthy = AggregatedOfficialStatus(health: .operational, freshness: .fresh, operationalCount: 3)
        let healthyNoIncident = AggregatedOfficialStatus(
            health: .noActiveIncident, freshness: .fresh, noActiveIncidentCount: 3
        )
        let stale = AggregatedOfficialStatus(health: .operational, freshness: .stale)
        let enterpriseHealthy = AggregatedOfficialStatus(
            health: .noActiveIncident, freshness: .fresh, noActiveIncidentCount: 1, unsupportedCount: 1
        )

        let explanations = [
            diagnoser.explanation(local: local(.antigravity), official: enterpriseHealthy, english: true),
            diagnoser.explanation(local: chatGPT, official: healthy, english: true),
            diagnoser.explanation(local: chatGPT, official: healthyNoIncident, english: true),
            diagnoser.explanation(local: claudeFailing, official: healthy, english: true),
            diagnoser.explanation(
                local: claudeFailing, official: healthy,
                otherLocal: [local(.chatgpt, failing: true), local(.gemini, failing: true)], english: true
            ),
            diagnoser.explanation(
                local: chatGPT, official: oneOutage, affectedComponentNames: ["ChatGPT Work"], english: true
            ),
            diagnoser.explanation(
                local: chatGPT, official: oneOutage, affectedComponentNames: ["Dots"], english: true
            ),
            diagnoser.explanation(local: chatGPT, official: multiOutage, english: true),
            diagnoser.explanation(
                local: claudeFailing, official: oneOutage, affectedComponentNames: ["Claude API"], english: true
            ),
            diagnoser.explanation(local: claudeFailing, official: multiOutage, english: true),
            diagnoser.explanation(
                local: unknownLocal, official: oneOutage, affectedComponentNames: ["Gemini"], english: true
            ),
            diagnoser.explanation(local: unknownLocal, official: multiOutage, english: true),
            diagnoser.explanation(local: chatGPT, official: stale, english: true),
            diagnoser.explanation(local: claudeFailing, official: stale, english: true),
            diagnoser.explanation(local: unknownLocal, official: healthy, english: true),
        ]

        for explanation in explanations {
            #expect(!explanation.isEmpty)
            #expect(!explanation.unicodeScalars.contains { scalar in
                (0x4E00...0x9FFF).contains(scalar.value) || (0x3400...0x4DBF).contains(scalar.value)
                    || (0x3000...0x303F).contains(scalar.value) || (0xFF00...0xFFEF).contains(scalar.value)
            }, "Expected pure English: \(explanation)")
        }
        #expect(diagnoser.explanation(local: chatGPT, official: multiOutage, english: true)
            == "Network connection is healthy, while the provider has a reported incident.")
        #expect(diagnoser.explanation(local: unknownLocal, official: healthy, english: true)
            == "Not enough samples yet to cross-check local connectivity and official status.")
    }

    @Test func antigravityObservationKeepsPersonalTopLevelUnsupported() async throws {
        let client = MockStatusClient([success])
        let store = MockOfficialStore()
        let clock = TestDate()
        let personal = ServiceComponent(
            id: GoogleStatusAdapter.personalComponentID, providerID: .googleAntigravity,
            groupID: "google.antigravity.personal", displayName: "Google Antigravity（个人版）",
            officialName: "Google Antigravity Personal", currentStatus: .unsupportedSource,
            statusDescription: "个人版暂无独立官方状态源", dataSource: .unsupported,
            isPersonalScopeUnavailable: true
        )
        let enterprise = ServiceComponent(
            id: "hZpxrZf6wIdajCN6y30V", providerID: .googleAntigravity,
            groupID: "google.antigravity.enterprise", displayName: "Google Antigravity for enterprises",
            officialName: "Google Antigravity for enterprises", currentStatus: .noActiveIncident,
            dataSource: .officialGoogleDashboardJSON
        )
        let dependency = ServiceComponent(
            id: "TKCGxL5V9653G1XwH6nw", providerID: .googleAntigravity,
            groupID: "google.antigravity.dependencies", displayName: "Google Sign In",
            officialName: "Google Sign In", currentStatus: .noActiveIncident,
            dataSource: .officialGoogleDashboardJSON
        )
        let adapter = MockStatusAdapter(providerID: .googleAntigravity) { _, date in
            let snapshot = StatusProviderSnapshot(
                id: .googleAntigravity,
                displayName: StatusProviderID.googleAntigravity.displayName,
                officialURL: StatusProviderID.googleAntigravity.officialURL,
                statusSource: .officialGoogleDashboardJSON,
                sourceConfidence: .mixedWithEnterpriseOrDependencies,
                overallStatus: .noActiveIncident,
                productGroups: [
                    ServiceProductGroup(
                        id: "google.antigravity.personal", providerID: .googleAntigravity,
                        displayName: "Google Antigravity 个人版", components: [personal],
                        aggregateStatus: .unsupportedSource, unsupportedCount: 1
                    ),
                    ServiceProductGroup(
                        id: "google.antigravity.enterprise", providerID: .googleAntigravity,
                        displayName: "Google Antigravity 企业版", components: [enterprise],
                        aggregateStatus: .noActiveIncident, noActiveIncidentCount: 1
                    ),
                    ServiceProductGroup(
                        id: "google.antigravity.dependencies", providerID: .googleAntigravity,
                        displayName: "依赖服务", components: [dependency],
                        aggregateStatus: .noActiveIncident, noActiveIncidentCount: 1
                    ),
                ],
                lastSuccessfulFetch: date, lastValidatedAt: date, lastAttemptAt: date,
                freshness: .fresh, lastPayloadChangedAt: date
            )
            return OfficialStatusCacheEntry(snapshot: snapshot)
        }
        let service = service(
            adapters: [adapter], client: client, store: store, clock: clock
        )
        await service.loadCachedSnapshots()
        await service.refresh(.startup)
        await store.waitForSaves(1)
        let observation = try #require(await store.events.first)
        guard case let .snapshot(provider, states, _) = observation.kind else {
            Issue.record("Expected snapshot observation")
            return
        }
        #expect(provider == .googleAntigravity)
        #expect(states["googleAntigravity"] == .unsupportedSource)
        #expect(states["google.antigravity.personal"] == .unsupportedSource)
        #expect(states["google.antigravity.enterprise"] == .noActiveIncident)
        #expect(states["google.antigravity.dependencies"] == .noActiveIncident)
        #expect(states["hZpxrZf6wIdajCN6y30V"] == .noActiveIncident)
        #expect(states["TKCGxL5V9653G1XwH6nw"] == .noActiveIncident)
        await service.shutdown()
    }

    @Test func activeIncidentEscalatesCadenceOnlyForAffectedProvider() async throws {
        let incident = ServiceIncident(
            id: "fixture-active-incident", providerID: .openai, title: "Active incident",
            severity: .major, lifecycleStage: .investigating, healthImpact: .degradedPerformance,
            startedAt: fixtureDate.addingTimeInterval(-60), sourceKind: .officialStatuspageJSON
        )
        let client = MockStatusClient([success])
        let store = MockOfficialStore()
        let clock = TestDate()
        let openAI = MockStatusAdapter(providerID: .openai) { id, date in
            var active = incident
            active.providerID = id
            return makeEntry(
                providerID: id, validatedAt: date, activeIncidents: [active],
                overallStatus: .degradedPerformance
            )
        }
        let claude = MockStatusAdapter(providerID: .anthropic)
        let service = service(
            adapters: [openAI, claude], client: client, store: store, clock: clock
        )
        await service.loadCachedSnapshots()
        await service.refresh(.startup)
        await store.waitForSaves(2)

        func cadence(for provider: StatusProviderID, in events: [OfficialObservationEvent]) -> Int? {
            events.compactMap { event -> Int? in
                guard case let .snapshot(providerID, _, _) = event.kind, providerID == provider else { return nil }
                return event.observationCadenceSeconds
            }.last
        }
        var events = await store.events
        #expect(cadence(for: .openai, in: events) == 60)
        #expect(cadence(for: .anthropic, in: events) == 300)

        await service.setPollingMode(.expanded)
        clock.advance(4)
        await service.refresh(.manual)
        await store.waitForSaves(4)
        events = await store.events
        #expect(cadence(for: .openai, in: events) == 60)
        #expect(cadence(for: .anthropic, in: events) == 120)

        await service.setPollingMode(.collapsed)
        clock.advance(4)
        await service.refresh(.manual)
        await store.waitForSaves(6)
        events = await store.events
        #expect(cadence(for: .openai, in: events) == 60)
        #expect(cadence(for: .anthropic, in: events) == 300)

        await service.setPollingMode(.energySaving)
        clock.advance(4)
        await service.refresh(.manual)
        await store.waitForSaves(8)
        events = await store.events
        #expect(cadence(for: .openai, in: events) == 720)
        #expect(cadence(for: .anthropic, in: events) == 720)
        await service.shutdown()
    }

    @Test func monitoringOnlyIncidentRelaxesCollapsedCadenceTo120Seconds() async throws {
        func observe(stage: IncidentLifecycleStage, mode: OfficialStatusPollingMode) async throws -> Int? {
            let incident = ServiceIncident(
                id: "fixture-active-incident", providerID: .openai, title: "Active incident",
                severity: .major, lifecycleStage: stage, healthImpact: .degradedPerformance,
                startedAt: fixtureDate.addingTimeInterval(-60), sourceKind: .officialStatuspageJSON
            )
            let client = MockStatusClient([success])
            let store = MockOfficialStore()
            let clock = TestDate()
            let adapter = MockStatusAdapter(providerID: .openai) { id, date in
                var active = incident
                active.providerID = id
                return makeEntry(
                    providerID: id, validatedAt: date, activeIncidents: [active],
                    overallStatus: .degradedPerformance
                )
            }
            let service = OfficialStatusService(
                adapters: [adapter], client: client, store: store, initialMode: mode,
                transport: { _ in fixtureTransport }, now: { clock.now }, jitter: { 1 }
            )
            await service.loadCachedSnapshots()
            await service.refresh(.startup)
            await store.waitForSaves(1)
            let events = await store.events
            let cadence = events.compactMap { event -> Int? in
                guard case let .snapshot(providerID, _, _) = event.kind, providerID == .openai else { return nil }
                return event.observationCadenceSeconds
            }.last
            await service.shutdown()
            return cadence
        }

        #expect(try await observe(stage: .monitoring, mode: .collapsed) == 120)
        #expect(try await observe(stage: .monitoring, mode: .expanded) == 60)
        #expect(try await observe(stage: .monitoring, mode: .energySaving) == 720)
        #expect(try await observe(stage: .investigating, mode: .collapsed) == 60)
        #expect(try await observe(stage: .identified, mode: .collapsed) == 60)
    }
}
