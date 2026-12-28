import CryptoKit
import Foundation
import Network
import PrismCore
import Testing
@testable import PrismProxy

private actor SwitchHTTPServer {
    private let queue = DispatchQueue(label: "prism.route-switch-tests")
    private var listener: NWListener?
    private var connections: [NWConnection] = []
    private var proxies: Data
    private var proxyReads = 0
    private var failNextProxies = false

    init(proxies: Data) { self.proxies = proxies }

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
                guard let port = listener.port?.rawValue else { throw MihomoClientError.unavailable }
                return URL(string: "http://127.0.0.1:\(port)")!
            case .failed, .cancelled, .waiting: throw MihomoClientError.unavailable
            default: continue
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

    func setProxies(_ data: Data) { proxies = data }
    func failNextProxiesRead() { failNextProxies = true }
    func proxyReadCount() -> Int { proxyReads }

    private func accept(_ connection: NWConnection) {
        connections.append(connection)
        connection.start(queue: queue)
        receive(connection, prior: Data())
    }

    private nonisolated func receive(_ connection: NWConnection, prior: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4_096) { data, _, eof, error in
            let bytes = prior + (data ?? Data())
            guard error == nil, bytes.count < 65_536 else { connection.cancel(); return }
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
        guard let line = text.split(separator: "\r\n").first else { connection.cancel(); return }
        let parts = line.split(separator: " ")
        guard parts.count >= 2 else { connection.cancel(); return }
        let path = String(parts[1])
        var body: Data?
        var status = "200 OK"
        switch path {
        case "/version": body = Data(#"{"version":"v1.fixture","meta":true}"#.utf8)
        case "/configs": body = Data(#"{"mode":"Rule","mixed-port":8123,"port":0,"socks-port":0,"tun":{"enable":false}}"#.utf8)
        case "/rules": body = Data(#"{"rules":[{"type":"Match","proxy":"Select"}]}"#.utf8)
        case "/connections": body = Data(#"{"connections":null}"#.utf8)
        case "/proxies":
            proxyReads += 1
            if failNextProxies {
                failNextProxies = false
                status = "503 Service Unavailable"
                body = Data()
            } else {
                body = proxies
            }
        default:
            status = "404 Not Found"
            body = Data()
        }
        let payload = body ?? Data()
        let head = "HTTP/1.1 \(status)\r\nContent-Type: application/json\r\n"
            + "Content-Length: \(payload.count)\r\nConnection: close\r\n\r\n"
        var response = Data(head.utf8)
        response.append(payload)
        connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
    }
}

private actor RouteEventLog {
    private(set) var events: [RouteChangeEvent] = []
    func append(_ event: RouteChangeEvent) { events.append(event) }
    func count(for service: ServiceID) -> Int { events.filter { $0.serviceID == service }.count }
    func events(for service: ServiceID) -> [RouteChangeEvent] { events.filter { $0.serviceID == service } }
}

private let switchKey = SymmetricKey(data: Data(repeating: 5, count: 32))

private func switchProxies(now: String) -> Data {
    Data("""
    {"proxies":{
      "Select":{"type":"Selector","now":"\(now)","all":["Node A","Node B"]},
      "Node A":{"type":"Vless"},"Node B":{"type":"Vless"}
    }}
    """.utf8)
}

private func makeSwitchInspector(server: SwitchHTTPServer, url: URL) -> PrismProxyInspector {
    let discovery = ProxyDiscoveryCoordinator(
        systemProxyReader: SystemProxyReader { .init() },
        autoClients: { [] },
        manualClient: { _ in try? MihomoReadOnlyClient(controllerURL: url, timeout: .seconds(2)) }
    )
    return PrismProxyInspector(
        settings: AppSettings(proxyDiscoveryPreference: .manualController),
        discovery: discovery, pathKey: switchKey
    )
}

private func waitUntil(
    timeout: Duration = .seconds(4), _ condition: @escaping @Sendable () async -> Bool
) async throws {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while ContinuousClock.now < deadline {
        if await condition() { return }
        try await Task.sleep(for: .milliseconds(20))
    }
    Issue.record("Timed out waiting for condition")
}

@Test func selectorSwitchAtoBtoADetectedWithinTwoSecondsAndWithoutFalseResets() async throws {
    let server = SwitchHTTPServer(proxies: switchProxies(now: "Node A"))
    let url = try await server.start()
    defer { Task { await server.stop() } }
    let inspector = makeSwitchInspector(server: server, url: url)
    await inspector.setPollingInterval(.milliseconds(1_500))
    let changes = await inspector.routeChanges()
    let log = RouteEventLog()
    let consumer = Task { for await event in changes { await log.append(event) } }
    await inspector.startMonitoring(observesNetworkPath: false)
    try await waitUntil { await server.proxyReadCount() >= 1 }

    let firstSnapshot = try await inspector.snapshot()
    let initialEpoch = try #require(firstSnapshot.serviceRoutes[.chatgpt]?.routeEpochID)

    await server.setProxies(switchProxies(now: "Node B"))
    let started = ContinuousClock.now
    try await waitUntil(timeout: .seconds(4)) { await log.count(for: .chatgpt) >= 1 }
    let detection = started.duration(to: .now)
    #expect(detection < .milliseconds(2_500), "selector switch detection took \(detection)")
    let chatGPTEvents = await log.events(for: .chatgpt)
    let firstEvent = try #require(chatGPTEvents.first)
    #expect(firstEvent.previousEpochID == initialEpoch)
    #expect(firstEvent.routeEpochID != initialEpoch)
    #expect(firstEvent.reason == .pathChanged)

    await server.setProxies(switchProxies(now: "Node A"))
    try await waitUntil(timeout: .seconds(4)) { await log.count(for: .chatgpt) >= 2 }
    let chatGPTEventsAfter = await log.events(for: .chatgpt)
    let secondEvent = try #require(chatGPTEventsAfter.dropFirst().first)
    #expect(secondEvent.previousEpochID == firstEvent.routeEpochID)
    #expect(secondEvent.routeEpochID != firstEvent.routeEpochID)
    #expect(secondEvent.routeEpochID != initialEpoch)

    // No further changes while the selection stays the same: no false resets.
    try await Task.sleep(for: .milliseconds(1_800))
    #expect(await log.count(for: .chatgpt) == 2)

    await inspector.stopMonitoring()
    consumer.cancel()
}

@Test func transientControllerReadFailureDoesNotRotateRouteOrResetSamples() async throws {
    let server = SwitchHTTPServer(proxies: switchProxies(now: "Node A"))
    let url = try await server.start()
    defer { Task { await server.stop() } }
    let inspector = makeSwitchInspector(server: server, url: url)
    await inspector.setPollingInterval(.milliseconds(150))
    let changes = await inspector.routeChanges()
    let log = RouteEventLog()
    let consumer = Task { for await event in changes { await log.append(event) } }
    await inspector.startMonitoring(observesNetworkPath: false)
    try await waitUntil { await server.proxyReadCount() >= 1 }
    let before = try await inspector.snapshot()
    let initialEpoch = try #require(before.serviceRoutes[.chatgpt]?.routeEpochID)

    await server.failNextProxiesRead()
    let readsBefore = await server.proxyReadCount()
    try await waitUntil { await server.proxyReadCount() >= readsBefore + 3 }
    #expect(await log.count(for: .chatgpt) == 0)
    let after = try await inspector.snapshot()
    #expect(after.serviceRoutes[.chatgpt]?.routeEpochID == initialEpoch)
    #expect(after.sourceKind == .manualController)

    await inspector.stopMonitoring()
    consumer.cancel()
}
