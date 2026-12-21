import Foundation
import Network
import os
import Security

struct FixtureResponse: Sendable {
    let status: Int
    var headers: [String: String] = [:]
    var body: Data = Data()
    var waitBeforeHeaders: Duration = .zero
    var sendHeadersOnly = false

    func encode(for method: String) -> Data {
        var fields = headers
        if fields["Content-Length"] == nil, fields["Transfer-Encoding"] == nil {
            fields["Content-Length"] = String(body.count)
        }
        let headers = fields.sorted(by: { $0.key < $1.key }).map { "\($0.key): \($0.value)\r\n" }.joined()
        let head = Data("HTTP/1.1 \(status) Fixture\r\n\(headers)\r\n".utf8)
        return method == "HEAD" || sendHeadersOnly ? head : head + body
    }
}

actor FixtureTraffic {
    private(set) var requests: [String] = []
    private(set) var proxyPorts: [UInt16] = []
    private(set) var authorities: [String] = []

    func request(_ value: String) -> Int {
        requests.append(value)
        return requests.count - 1
    }

    func proxyConnected(_ port: UInt16) { proxyPorts.append(port) }
    func authority(_ value: String) { authorities.append(value) }
}

final class LoopbackProbeFixture: Sendable {
    enum ProxyStyle: Sendable { case connect, socks5, reject, hang }

    let anchor: Data
    let origin: LoopbackListener
    let proxy: LoopbackListener
    let traffic: FixtureTraffic

    init(host: String = "chatgpt.com", proxyStyle: ProxyStyle = .connect,
         response: @escaping @Sendable (String, Int) -> FixtureResponse) async throws {
        let trust = try LoopbackTLSIdentity.make(host: host)
        anchor = trust.anchor
        let tls = NWProtocolTLS.Options()
        guard let identity = sec_identity_create(trust.identity) else { throw LoopbackTLSIdentity.FixtureError.certificate }
        sec_protocol_options_set_local_identity(tls.securityProtocolOptions, identity)
        sec_protocol_options_add_tls_application_protocol(tls.securityProtocolOptions, "http/1.1")
        let traffic = FixtureTraffic()
        self.traffic = traffic
        let origin = try await LoopbackListener(parameters: NWParameters(tls: tls, tcp: NWProtocolTCP.Options())) { peer in
            while !Task.isCancelled {
                let request = try await peer.readHead()
                let index = await traffic.request(request)
                let method = request.split(separator: " ").first.map(String.init) ?? ""
                let reply = response(method, index)
                if reply.waitBeforeHeaders > .zero { try await Task.sleep(for: reply.waitBeforeHeaders) }
                try await peer.send(reply.encode(for: method))
                if reply.headers["Connection"]?.lowercased() == "close" {
                    await peer.finishSending()
                    return
                }
            }
        }
        self.origin = origin
        do {
            proxy = try await LoopbackListener { peer in
                if case let .hostPort(_, port) = peer.connection.endpoint { await traffic.proxyConnected(port.rawValue) }
                switch proxyStyle {
                case .connect, .reject, .hang:
                    let request = try await peer.readHead()
                    if let authority = request.split(separator: " ").dropFirst().first { await traffic.authority(String(authority)) }
                    if proxyStyle == .reject {
                        try await peer.send(Data("HTTP/1.1 407 Proxy Authentication Required\r\nContent-Length: 0\r\n\r\n".utf8))
                        await peer.finishSending()
                        return
                    }
                    if proxyStyle == .hang {
                        _ = try await peer.receive(maximum: 1)
                        return
                    }
                    // Split the CONNECT response to exercise incremental parsing.
                    try await peer.send(Data("HTTP/1.1 200 Connec".utf8))
                    try await peer.send(Data("tion Established\r\n\r\n".utf8))
                case .socks5:
                    guard try await peer.readExactly(3) == Data([5, 1, 0])
                    else { throw LoopbackTLSIdentity.FixtureError.protocolMismatch }
                    try await peer.send(Data([5, 0]))
                    let prefix = try await peer.readExactly(5)
                    guard Array(prefix.prefix(4)) == [5, 1, 0, 3], let length = prefix.last
                    else { throw LoopbackTLSIdentity.FixtureError.protocolMismatch }
                    let name = String(decoding: try await peer.readExactly(Int(length)), as: UTF8.self)
                    let port = Array(try await peer.readExactly(2))
                    await traffic.authority("\(name):\(UInt16(port[0]) << 8 | UInt16(port[1]))")
                    try await peer.send(Data([5, 0, 0, 4, 0, 0, 0]))
                    try await peer.send(Data(repeating: 0, count: 15))
                }
                let upstream = FixturePeer(NWConnection(host: .ipv4(.loopback), port: origin.port, using: .tcp))
                upstream.connection.start(queue: LoopbackListener.queue)
                await withTaskGroup(of: Void.self) { group in
                    group.addTask { await peer.relay(to: upstream) }
                    group.addTask { await upstream.relay(to: peer) }
                    _ = await group.next()
                    upstream.connection.cancel()
                    peer.connection.cancel()
                    group.cancelAll()
                }
            }
        } catch {
            origin.close()
            throw error
        }
    }

    func close() {
        proxy.close()
        origin.close()
    }
}

final class LoopbackListener: Sendable {
    static let queue = DispatchQueue(label: "com.jqbuilds.Prism.test-loopback")
    let port: NWEndpoint.Port
    private let listener: NWListener
    private let connections: OSAllocatedUnfairLock<[UUID: NWConnection]>

    init(parameters: NWParameters = .tcp,
         handler: @escaping @Sendable (FixturePeer) async throws -> Void) async throws {
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: parameters)
        let connections = OSAllocatedUnfairLock(initialState: [UUID: NWConnection]())
        self.connections = connections
        let (ready, continuation) = AsyncThrowingStream<Void, Error>.makeStream()
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready: continuation.yield(()); continuation.finish()
            case let .failed(error): continuation.finish(throwing: error)
            case .cancelled: continuation.finish()
            default: break
            }
        }
        listener.newConnectionHandler = { connection in
            let id = UUID()
            connections.withLock { $0[id] = connection }
            connection.start(queue: Self.queue)
            Task {
                defer {
                    connection.cancel()
                    connections.withLock { $0[id] = nil }
                }
                try? await handler(FixturePeer(connection))
            }
        }
        listener.start(queue: Self.queue)
        var iterator = ready.makeAsyncIterator()
        guard try await iterator.next() != nil, let port = listener.port
        else { throw LoopbackTLSIdentity.FixtureError.listener }
        self.port = port
    }

    func close() {
        listener.cancel()
        connections.withLock { open in
            for connection in open.values { connection.cancel() }
            open.removeAll()
        }
    }

    deinit { close() }
}

struct FixturePeer: Sendable {
    let connection: NWConnection
    init(_ connection: NWConnection) { self.connection = connection }

    func readExactly(_ count: Int) async throws -> Data {
        var bytes = Data()
        while bytes.count < count {
            let next = try await receive(maximum: count - bytes.count)
            guard !next.isEmpty else { throw LoopbackTLSIdentity.FixtureError.protocolMismatch }
            bytes.append(next)
        }
        return bytes
    }

    func readHead() async throws -> String {
        var bytes = Data()
        while bytes.count < 16_384 {
            bytes.append(try await readExactly(1))
            if bytes.suffix(4) == [13, 10, 13, 10] { return String(decoding: bytes, as: UTF8.self) }
        }
        throw LoopbackTLSIdentity.FixtureError.protocolMismatch
    }

    func receive(maximum: Int) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: maximum) { data, _, _, error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume(returning: data ?? Data()) }
            }
        }
    }

    func send(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume() }
            })
        }
    }

    func finishSending() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            connection.send(content: nil, contentContext: .finalMessage, isComplete: true,
                            completion: .contentProcessed { _ in continuation.resume() })
        }
    }

    func relay(to peer: FixturePeer) async {
        while !Task.isCancelled {
            do {
                let bytes = try await receive(maximum: 16_384)
                if bytes.isEmpty {
                    await peer.finishSending()
                    return
                }
                try await peer.send(bytes)
            } catch { return }
        }
    }
}
