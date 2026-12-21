import Foundation
import Network
import PrismCore
import Testing
@testable import PrismProxy

@Suite struct MihomoHTTPTests {
    @Test(arguments: [
        "HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhello",
        "HTTP/1.1 100 Continue\r\n\r\nHTTP/1.1 200 OK\r\nTransfer-Encoding: Chunked\r\n\r\n2;x=y\r\nhe\r\n3\r\nllo\r\n0\r\nIgnored: x\r\n\r\n",
        "HTTP/1.0 200 OK\r\nConnection: close\r\n\r\nhello",
    ])
    func segmentedResponses(response: String) async throws {
        let source = FragmentSource(response)
        var reader = HTTPResponseReader { await source.next() }
        #expect(try await reader.body() == Data("hello".utf8))
    }

    @Test(arguments: [
        "Content-Length: 5\r\n\r\nabc",
        "Content-Length: 5\r\nContent-Length: 6\r\n\r\nhello",
        "Content-Length: 5\r\nTransfer-Encoding: chunked\r\n\r\nhello",
        "Transfer-Encoding: chunked\r\n\r\nZ\r\nhello\r\n0\r\n\r\n",
        "Transfer-Encoding: chunked\r\n\r\n5\r\nhello!\n0\r\n\r\n",
        "Transfer-Encoding: gzip\r\n\r\n",
    ])
    func invalidFrames(body: String) async {
        let source = FragmentSource("HTTP/1.1 200 OK\r\n" + body)
        var reader = HTTPResponseReader { await source.next() }
        await #expect(throws: MihomoClientError.invalidHTTP) { try await reader.body() }
    }

    @Test func bearerIsSentOnlyToExplicitControllerAndRedirectIsRejected() async throws {
        let observed = RequestFixture(checkAuthorization: true)
        let listener = try await observed.listen()
        defer { listener.cancel() }
        let port = try #require(listener.port?.rawValue)
        let url = try #require(URL(string: "http://127.0.0.1:\(port)"))
        let client = try MihomoReadOnlyClient(
            controllerURL: url, secretStore: FixtureSecretStore(value: "fixture-controller-value"),
            secretAccount: "fixture"
        )
        await #expect(throws: MihomoClientError.unexpectedStatus(302)) { try await client.version() }
        let matchingRequest = await observed.matches()
        #expect(matchingRequest == true)
    }

    @Test func controllerDeadlineAndTaskCancellationTerminateSocketWait() async throws {
        let listener = try await RequestFixture(checkAuthorization: false).listen()
        defer { listener.cancel() }
        let port = try #require(listener.port?.rawValue)
        let url = try #require(URL(string: "http://127.0.0.1:\(port)"))
        let client = try MihomoReadOnlyClient(controllerURL: url, timeout: .milliseconds(100))
        await #expect(throws: MihomoClientError.timedOut) { try await client.version() }
        let longClient = try MihomoReadOnlyClient(controllerURL: url, timeout: .seconds(5))
        let task = Task { try await longClient.version() }
        try await Task.sleep(for: .milliseconds(30))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func unsafeKeychainValueIsNotSentOrIncludedInError() async throws {
        let url = try #require(URL(string: "http://127.0.0.1:9090"))
        let client = try MihomoReadOnlyClient(
            controllerURL: url, secretStore: FixtureSecretStore(value: "fixture\r\nX-Extra: value"),
            secretAccount: "fixture"
        )
        await #expect(throws: MihomoClientError.secretUnavailable) { try await client.version() }
    }
}

private actor FragmentSource {
    private let bytes: [UInt8]
    private var offset = 0

    init(_ response: String) { bytes = Array(response.utf8) }

    func next() -> HTTPResponseReader.Fragment {
        guard offset < bytes.count else { return .init(bytes: Data(), eof: true) }
        defer { offset += 1 }
        return .init(bytes: Data([bytes[offset]]), eof: false)
    }
}

private struct FixtureSecretStore: KeychainSecretStoreProtocol {
    let value: String
    func readSecret(for account: String) async throws -> Data? { Data(value.utf8) }
    func storeSecret(_ secret: Data, for account: String) async throws {}
    func deleteSecret(for account: String) async throws {}
}

private actor RequestFixture {
    private let checkAuthorization: Bool
    private let queue = DispatchQueue(label: "prism.proxy.tests.loopback")
    private var connections: [NWConnection] = []
    private var matchingRequest: Bool?

    init(checkAuthorization: Bool) { self.checkAuthorization = checkAuthorization }

    deinit { connections.forEach { $0.cancel() } }

    func listen() async throws -> NWListener {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [self] connection in Task { await accept(connection) } }
        let states = AsyncStream<NWListener.State> { continuation in
            listener.stateUpdateHandler = { continuation.yield($0) }
            continuation.onTermination = { _ in listener.stateUpdateHandler = nil }
        }
        listener.start(queue: queue)
        for await state in states {
            switch state {
            case .ready: return listener
            case .failed, .cancelled, .waiting: throw MihomoClientError.unavailable
            default: continue
            }
        }
        throw MihomoClientError.unavailable
    }

    func matches() -> Bool? { matchingRequest }

    private func accept(_ connection: NWConnection) {
        connections.append(connection)
        connection.start(queue: queue)
        if checkAuthorization { receive(connection, prior: Data()) }
    }

    private nonisolated func receive(_ connection: NWConnection, prior: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, eof, error in
            let bytes = prior + (data ?? Data())
            guard error == nil, bytes.count < 4096 else { connection.cancel(); return }
            if bytes.range(of: Data("\r\n\r\n".utf8)) != nil {
                Task { await self.respond(connection, request: bytes) }
            } else if !eof {
                self.receive(connection, prior: bytes)
            }
        }
    }

    private func respond(_ connection: NWConnection, request: Data) {
        let text = String(decoding: request, as: UTF8.self)
        matchingRequest = text.hasPrefix("GET /version HTTP/1.1\r\n")
            && text.contains("\r\nAuthorization: Bearer fixture-controller-value\r\n")
        let response = "HTTP/1.1 302 Found\r\nLocation: /configs\r\nContent-Length: 0\r\n\r\n"
        connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
    }
}
