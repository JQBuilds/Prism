import Foundation
import PrismCore
import Synchronization
import Testing
@testable import PrismServiceStatus

private final class CachedResponseURLProtocol: URLProtocol, @unchecked Sendable {
    private struct State {
        var counts: [String: Int] = [:]
        var delays: [String: Duration] = [:]
    }

    private static let state = Mutex(State())

    static func configure(path: String, delay: Duration = .zero) {
        state.withLock {
            $0.counts[path] = 0
            $0.delays[path] = delay
        }
    }

    static func count(_ path: String) -> Int {
        state.withLock { $0.counts[path] ?? 0 }
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "status.cloud.google.com"
            && request.url?.path.hasPrefix("/prism-test/cache/") == true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        let path = url.path
        let delay = Self.state.withLock { state -> Duration in
            state.counts[path, default: 0] += 1
            return state.delays[path] ?? .zero
        }
        if delay > .zero {
            let seconds = Double(delay.components.seconds)
                + Double(delay.components.attoseconds) / 1e18
            Thread.sleep(forTimeInterval: seconds)
        }
        let status: Int
        var headers = ["Content-Type": "application/json", "Cache-Control": "max-age=60"]
        var body = Data("{\"ok\":true}".utf8)
        if request.value(forHTTPHeaderField: "If-None-Match") == "\"cache-etag\"" {
            status = 304
            headers["ETag"] = "\"cache-etag\""
            body = Data()
        } else {
            status = 200
            headers["ETag"] = "\"cache-etag\""
            headers["Content-Length"] = String(body.count)
        }
        let response = HTTPURLResponse(
            url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !body.isEmpty { client?.urlProtocol(self, didLoad: body) }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private final class HTTPCacheTestClock: @unchecked Sendable {
    private let value = Mutex(Date(timeIntervalSince1970: 1_800_000_000))

    var now: Date { value.withLock { $0 } }

    func advance(_ seconds: TimeInterval) {
        value.withLock { $0 = $0.addingTimeInterval(seconds) }
    }
}

private func cachedResponseClient(_ clock: HTTPCacheTestClock) -> StatusSourceHTTPClient {
    StatusSourceHTTPClient(
        makeSessionConfiguration: {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [CachedResponseURLProtocol.self]
            return configuration
        },
        responseCacheTTL: 90,
        now: { clock.now }
    )
}

@Suite(.serialized, .timeLimit(.minutes(1)))
struct StatusSourceHTTPCacheTests {
    @Test func coalescesConcurrentRequestsAndReusesSuccessfulResponsesWithinTTL() async throws {
        let path = "/prism-test/cache/\(UUID().uuidString)/incidents.json"
        let url = URL(string: "https://status.cloud.google.com\(path)")!
        CachedResponseURLProtocol.configure(path: path, delay: .milliseconds(200))
        let clock = HTTPCacheTestClock()
        let client = cachedResponseClient(clock)

        async let gemini = client.fetch(
            url, providerID: .googleGemini, resource: .incidents,
            conditionalHeaders: nil, transport: .systemObservation
        )
        async let antigravity = client.fetch(
            url, providerID: .googleAntigravity, resource: .incidents,
            conditionalHeaders: nil, transport: .systemObservation
        )
        let (first, second) = try await (gemini, antigravity)
        guard case let .payload(firstData, firstValidators) = first,
              case let .payload(secondData, secondValidators) = second else {
            Issue.record("Expected coalesced payload responses")
            return
        }
        #expect(firstData == secondData)
        #expect(firstValidators.eTag == secondValidators.eTag)
        #expect(CachedResponseURLProtocol.count(path) == 1)

        // A sequential poll inside the short TTL reuses the same response.
        _ = try await client.fetch(
            url, providerID: .googleGemini, resource: .incidents,
            conditionalHeaders: nil, transport: .systemObservation
        )
        #expect(CachedResponseURLProtocol.count(path) == 1)

        // A different transport is an isolated cache key.
        _ = try await client.fetch(
            url, providerID: .googleGemini, resource: .incidents,
            conditionalHeaders: nil, transport: .socks5(host: "127.0.0.1", port: 7_890)
        )
        #expect(CachedResponseURLProtocol.count(path) == 2)

        // After the TTL expires a fresh network request is issued.
        clock.advance(91)
        _ = try await client.fetch(
            url, providerID: .googleGemini, resource: .incidents,
            conditionalHeaders: nil, transport: .systemObservation
        )
        #expect(CachedResponseURLProtocol.count(path) == 3)
    }

    @Test func conditionalValidatorsAreIsolatedAndOnlySuccessfulPayloadsAreCached() async throws {
        let path = "/prism-test/cache/\(UUID().uuidString)/incidents.json"
        let url = URL(string: "https://status.cloud.google.com\(path)")!
        CachedResponseURLProtocol.configure(path: path)
        let client = cachedResponseClient(HTTPCacheTestClock())

        let initial = try await client.fetch(
            url, providerID: .googleGemini, resource: .incidents,
            conditionalHeaders: nil, transport: .systemObservation
        )
        guard case .payload = initial else {
            Issue.record("Expected initial payload")
            return
        }
        #expect(CachedResponseURLProtocol.count(path) == 1)

        let conditional = try await client.fetch(
            url, providerID: .googleGemini, resource: .incidents,
            conditionalHeaders: StatusConditionalHeaders(eTag: "\"cache-etag\""),
            transport: .systemObservation
        )
        guard case let .notModified(validators) = conditional else {
            Issue.record("Expected 304 validation response")
            return
        }
        #expect(validators.eTag == "\"cache-etag\"")
        #expect(CachedResponseURLProtocol.count(path) == 2)

        // The unconditional 200 entry remains reusable.
        _ = try await client.fetch(
            url, providerID: .googleGemini, resource: .incidents,
            conditionalHeaders: nil, transport: .systemObservation
        )
        #expect(CachedResponseURLProtocol.count(path) == 2)
    }

    @Test func bypassSharedCacheForcesFreshRequestWhileStillCoalescingInFlight() async throws {
        let path = "/prism-test/cache/\(UUID().uuidString)/incidents.json"
        let url = URL(string: "https://status.cloud.google.com\(path)")!
        CachedResponseURLProtocol.configure(path: path, delay: .milliseconds(120))
        let client = cachedResponseClient(HTTPCacheTestClock())

        _ = try await client.fetch(
            url, providerID: .googleGemini, resource: .incidents,
            conditionalHeaders: nil, transport: .systemObservation
        )
        #expect(CachedResponseURLProtocol.count(path) == 1)

        async let first = client.fetchWithMetadata(
            url, providerID: .googleGemini, resource: .incidents,
            conditionalHeaders: nil, transport: .systemObservation,
            bypassSharedCache: true
        )
        async let second = client.fetchWithMetadata(
            url, providerID: .googleAntigravity, resource: .incidents,
            conditionalHeaders: nil, transport: .systemObservation,
            bypassSharedCache: true
        )
        _ = try await (first, second)
        #expect(CachedResponseURLProtocol.count(path) == 2)
    }
}
