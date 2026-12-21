import CryptoKit
import Foundation
import Network
import PrismCore
import Synchronization
import Testing
@testable import PrismProxy

private final class InspectorPollingClock: @unchecked Sendable {
    private let value = Mutex(Date(timeIntervalSince1970: 1_800_000_000))

    var now: Date { value.withLock { $0 } }

    func advance(_ seconds: TimeInterval) {
        value.withLock { $0 = $0.addingTimeInterval(seconds) }
    }
}

private actor MihomoPollingServer {
    private let queue = DispatchQueue(label: "prism.proxy.polling-tests")
    private var listener: NWListener?
    private var connections: [NWConnection] = []
    private var responses: [MihomoEndpoint: Data]
    private var counts: [MihomoEndpoint: Int] = [:]

    init(responses: [MihomoEndpoint: Data]) {
        self.responses = responses
    }

    func start() async throws -> URL {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        self.listener = listener
        listener.newConnectionHandler = { [weak self] connection in
            Task { await self?.accept(connection) }
        }
        let states = AsyncStream<NWListener.State> { continuation in
            listener.stateUpdateHandler = { continuation.yield($0) }
            continuation.onTermination = { _ in listener.stateUpdateHandler = nil }
        }
        listener.start(queue: queue)
        for await state in states {
            switch state {
            case .ready:
                guard let rawPort = listener.port?.rawValue else { throw MihomoClientError.unavailable }
                return URL(string: "http://127.0.0.1:\(rawPort)")!
            case .failed, .cancelled, .waiting:
                throw MihomoClientError.unavailable
            default:
                continue
            }
        }
        throw MihomoClientError.unavailable
    }

    func stop() {
        listener?.cancel()
        listener = nil
        for connection in connections { connection.cancel() }
        connections.removeAll()
    }

    func set(_ endpoint: MihomoEndpoint, to data: Data) {
        responses[endpoint] = data
    }

    func count(_ endpoint: MihomoEndpoint) -> Int {
        counts[endpoint] ?? 0
    }

    private func accept(_ connection: NWConnection) {
        connections.append(connection)
        connection.start(queue: queue)
        receive(connection, prior: Data())
    }

    private nonisolated func receive(_ connection: NWConnection, prior: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4_096) { data, _, eof, error in
            let bytes = prior + (data ?? Data())
            guard error == nil, bytes.count < 65_536 else {
                connection.cancel()
                return
            }
            if bytes.range(of: Data("\r\n\r\n".utf8)) != nil {
                Task { await self.respond(connection, request: bytes) }
            } else if !eof {
                self.receive(connection, prior: bytes)
            } else {
                connection.cancel()
            }
        }
    }

    private func respond(_ connection: NWConnection, request: Data) {
        let text = String(decoding: request, as: UTF8.self)
        guard let requestLine = text.split(separator: "\r\n").first else {
            connection.cancel()
            return
        }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else {
            connection.cancel()
            return
        }
        let endpoint = MihomoEndpoint(rawValue: String(parts[1]))
        if let endpoint { counts[endpoint, default: 0] += 1 }
        let body = endpoint.flatMap { responses[$0] }
        let status = body == nil ? "404 Not Found" : "200 OK"
        let payload = body ?? Data()
        let head = "HTTP/1.1 \(status)\r\nContent-Type: application/json\r\n"
            + "Content-Length: \(payload.count)\r\nConnection: close\r\n\r\n"
        var response = Data(head.utf8)
        response.append(payload)
        connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
    }
}

private let fixtureVersion = Data(#"{"version":"v1.fixture","meta":true}"#.utf8)
private let fixtureRules = Data("""
{"rules":[
  {"type":"DOMAIN","payload":"chatgpt.com","proxy":"会话 🌈"},
  {"type":"DomainSuffix","payload":"anthropic.com","proxy":"Claude lanes"},
  {"type":"DomainKeyword","payload":"gemini","proxy":"北端"},
  {"type":"Match","payload":"","proxy":"北端"}
]}
""".utf8)
private let fixtureProxies = Data("""
{"proxies":{
  "会话 🌈":{"type":"Selector","now":"北端","all":["北端","南端"]},
  "Claude lanes":{"type":"Selector","now":"南端","all":["北端","南端"]},
  "GLOBAL":{"type":"Selector","now":"全局 🌍","all":["全局 🌍"]},
  "全局 🌍":{"type":"Fallback","now":"北端","all":["北端","南端"]},
  "北端":{"type":"Vless","dialer-proxy":""},"南端":{"type":"Socks5"},
  "DIRECT":{"type":"Direct"},"REJECT":{"type":"Reject"}
}}
""".utf8)

private func fixtureConfig(_ mode: String) -> Data {
    Data("""
    {"mode":"\(mode)","interface-name":"","mixed-port":8123,"port":0,"socks-port":0,
     "tun":{"enable":true,"stack":"mixed"}}
    """.utf8)
}

@Suite(.timeLimit(.minutes(1)))
struct InspectorPollingCacheTests {
    @Test func cachesVersionAndRulesAndRefreshesRulesOnPolicySelectionChange() async throws {
        let server = MihomoPollingServer(responses: [
            .version: fixtureVersion,
            .configs: fixtureConfig("Rule"),
            .proxies: fixtureProxies,
            .rules: fixtureRules,
            .connections: Data(#"{"connections":null}"#.utf8),
        ])
        let url = try await server.start()
        do {
            let client = try MihomoReadOnlyClient(controllerURL: url, timeout: .seconds(3))
            let discovery = ProxyDiscoveryCoordinator(
                systemProxyReader: SystemProxyReader { .init() },
                autoClients: { [client] }, manualClient: { _ in nil }
            )
            let clock = InspectorPollingClock()
            let inspector = PrismProxyInspector(
                settings: AppSettings(), discovery: discovery,
                pathKey: SymmetricKey(data: Data(repeating: 42, count: 32)),
                now: { clock.now }
            )

            let first = try await inspector.snapshot()
            #expect(first.controllerVersion == "v1.fixture")
            #expect(await server.count(.version) == 1)
            #expect(await server.count(.configs) == 1)
            #expect(await server.count(.proxies) == 1)
            #expect(await server.count(.rules) == 1)

            let second = try await inspector.snapshot()
            #expect(second.controllerVersion == "v1.fixture")
            #expect(await server.count(.version) == 1)
            #expect(await server.count(.configs) == 2)
            #expect(await server.count(.proxies) == 2)
            #expect(await server.count(.rules) == 1)

            let switched = String(decoding: fixtureProxies, as: UTF8.self)
                .replacingOccurrences(of: #""now":"南端""#, with: #""now":"北端""#)
            await server.set(.proxies, to: Data(switched.utf8))
            let third = try await inspector.snapshot()
            #expect(third.serviceRoutes[.claude]?.displayNodeName == "北端")
            #expect(third.serviceRoutes[.claude]?.routeEpochID != first.serviceRoutes[.claude]?.routeEpochID)
            #expect(await server.count(.version) == 1)
            #expect(await server.count(.rules) == 2)
            #expect(await server.count(.configs) == 3)
            #expect(await server.count(.proxies) == 3)

            await server.set(.configs, to: fixtureConfig("Global"))
            let fourth = try await inspector.snapshot()
            #expect(fourth.mode == .global)
            #expect(await server.count(.version) == 1)
            #expect(await server.count(.rules) == 3)

            clock.advance(61)
            _ = try await inspector.snapshot()
            #expect(await server.count(.rules) == 4)
            #expect(await server.count(.version) == 1)

            clock.advance(301)
            _ = try await inspector.snapshot()
            #expect(await server.count(.version) == 2)
        } catch {
            await server.stop()
            throw error
        }
        await server.stop()
    }
}
