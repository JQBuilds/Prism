import Darwin
import Foundation
import Network
import os
import PrismCore
import Security

enum ProbeWireError: Error {
    case invalidEndpoint, invalidProxy, endOfStream, malformedHTTP
}

struct ProbeTarget: Sendable {
    let host: String
    let port: UInt16
    let authority: String
    let requestPath: String

    init(_ url: URL) throws {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: true),
              parts.scheme?.lowercased() == "https", parts.user == nil, parts.password == nil,
              !(parts.queryItems ?? []).contains(where: Self.isCredential),
              let host = parts.encodedHost?.trimmingCharacters(in: CharacterSet(charactersIn: "[]")),
              !host.isEmpty, !host.contains("%"),
              host.utf8.allSatisfy({ $0.isASCIIHostByte }),
              let port = UInt16(exactly: parts.port ?? 443), port != 0
        else { throw ProbeWireError.invalidEndpoint }
        self.host = host
        self.port = port
        let displayHost = host.contains(":") ? "[\(host)]" : host
        authority = parts.port == nil ? displayHost : "\(displayHost):\(port)"
        let path = parts.percentEncodedPath.isEmpty ? "/" : parts.percentEncodedPath
        requestPath = path + (parts.percentEncodedQuery.map { "?" + $0 } ?? "")
        guard requestPath.hasPrefix("/"), requestPath.utf8.allSatisfy({ (33...126).contains($0) })
        else { throw ProbeWireError.invalidEndpoint }
    }

    var connectAuthority: String {
        (host.contains(":") ? "[\(host)]" : host) + ":\(port)"
    }

    private static func isCredential(_ item: URLQueryItem) -> Bool {
        let name = String(item.name.lowercased().filter { $0.isLetter || $0.isNumber })
        return ["key", "apikey", "token", "accesstoken", "refreshtoken", "idtoken", "password",
                "passwd", "authorization", "cookie", "clientsecret", "signature", "sig",
                "xamzsignature", "xamzcredential", "xgoogsignature", "xgoogcredential"].contains(name)
    }
}

private extension UInt8 {
    var isASCIIHostByte: Bool {
        (48...57).contains(self) || (65...90).contains(self) || (97...122).contains(self)
            || self == 45 || self == 46 || self == 58
    }
}

private enum ProxyHandshake: Sendable {
    case httpConnect, socks5
}

struct HandshakeTimes: Sendable {
    let started: ContinuousClock.Instant
    var tcpReady: ContinuousClock.Instant?
    var tlsStarted: ContinuousClock.Instant?
    var proxyRejected = false
    var trustRejected = false
    var interception = false
}

private struct TunnelConfiguration: Sendable {
    let proxy: ProxyHandshake
    let target: ProbeTarget
    let tls: NWProtocolTLS.Options
    let times: OSAllocatedUnfairLock<HandshakeTimes>

    init(proxy: ProxyHandshake, target: ProbeTarget, tls: NWProtocolTLS.Options,
         times: OSAllocatedUnfairLock<HandshakeTimes>) {
        self.proxy = proxy
        self.target = target
        self.tls = tls
        self.times = times
    }
}

/// Network runs the framer on its connection queue. It sends the proxy handshake
/// over the TCP stream and places TLS above that same stream after acceptance.
private final class TunnelFramer: NWProtocolFramerImplementation {
    static let label = "Prism HTTPS Tunnel"
    static let definition = NWProtocolFramer.Definition(implementation: TunnelFramer.self)
    static let configurationKey = "configuration"
    let configuration: TunnelConfiguration?

    private enum State {
        case connect, socksMethod, socksReply, socksDomainLength, socksAddress(Int), open
    }

    private var state: State = .connect
    private var connectHead = Data()
    private var informationalResponses = 0

    init(framer: NWProtocolFramer.Instance) {
        configuration = framer.options[Self.configurationKey] as? TunnelConfiguration
    }

    func start(framer: NWProtocolFramer.Instance) -> NWProtocolFramer.StartResult {
        guard let configuration else {
            fail(framer)
            return .willMarkReady
        }
        configuration.times.withLock { $0.tcpReady = .now }
        switch configuration.proxy {
        case .httpConnect:
            let authority = configuration.target.connectAuthority
            framer.writeOutput(data: Data("CONNECT \(authority) HTTP/1.1\r\nHost: \(authority)\r\n\r\n".utf8))
        case .socks5:
            state = .socksMethod
            framer.writeOutput(data: Data([5, 1, 0]))
        }
        return .willMarkReady
    }

    func handleInput(framer: NWProtocolFramer.Instance) -> Int {
        guard let configuration else { return 0 }
        while true {
            switch state {
            case .connect:
                let limit = 16_384
                var status: Int?
                var invalid = false
                var consumed = 0
                _ = framer.parseInput(minimumIncompleteLength: 1, maximumLength: limit - connectHead.count) { buffer, complete in
                    guard let buffer else {
                        invalid = complete
                        return 0
                    }
                    for byte in buffer {
                        connectHead.append(byte)
                        consumed += 1
                        if connectHead.suffix(4) == HTTPHead.terminator {
                            status = try? HTTPHead(data: connectHead).status
                            invalid = status == nil
                            connectHead.removeAll(keepingCapacity: true)
                            return consumed
                        }
                    }
                    invalid = complete || connectHead.count == limit
                    return consumed
                }
                if invalid { return fail(framer) }
                guard let status else {
                    if consumed > 0 { continue }
                    return 1
                }
                if (100..<200).contains(status), status != 101, informationalResponses < 4 {
                    informationalResponses += 1
                    continue
                }
                guard (200..<300).contains(status) else { return fail(framer) }
                upgrade(framer, configuration)
            case .socksMethod:
                let result = read(2, framer)
                guard let bytes = result.bytes else { return result.eof ? fail(framer) : 0 }
                guard bytes == [5, 0], let request = socksRequest(configuration.target) else { return fail(framer) }
                state = .socksReply
                framer.writeOutput(data: request)
            case .socksReply:
                let result = read(4, framer)
                guard let bytes = result.bytes else { return result.eof ? fail(framer) : 0 }
                guard bytes[0...2].elementsEqual([5, 0, 0]) else { return fail(framer) }
                switch bytes[3] {
                case 1: state = .socksAddress(6)
                case 3: state = .socksDomainLength
                case 4: state = .socksAddress(18)
                default: return fail(framer)
                }
            case .socksDomainLength:
                let result = read(1, framer)
                guard let count = result.bytes?.first else { return result.eof ? fail(framer) : 0 }
                guard count > 0 else { return fail(framer) }
                state = .socksAddress(Int(count) + 2)
            case let .socksAddress(count):
                let result = read(count, framer)
                guard result.bytes != nil else { return result.eof ? fail(framer) : 0 }
                upgrade(framer, configuration)
            case .open:
                framer.passThroughInput()
                return 0
            }
        }
    }

    private func read(_ count: Int, _ framer: NWProtocolFramer.Instance) -> (bytes: [UInt8]?, eof: Bool) {
        var bytes: [UInt8]?
        var eof = false
        _ = framer.parseInput(minimumIncompleteLength: count, maximumLength: count) { buffer, complete in
            guard let buffer, buffer.count >= count else {
                eof = complete
                return 0
            }
            bytes = Array(buffer.prefix(count))
            return count
        }
        return (bytes, eof)
    }

    private func socksRequest(_ target: ProbeTarget) -> Data? {
        var request = Data([5, 1, 0])
        if let address = IPv4Address(target.host) {
            request.append(1)
            request.append(address.rawValue)
        } else if let address = IPv6Address(target.host) {
            request.append(4)
            request.append(address.rawValue)
        } else {
            let name = Data(target.host.utf8)
            guard let count = UInt8(exactly: name.count) else { return nil }
            request.append(contentsOf: [3, count])
            request.append(name)
        }
        request.append(contentsOf: [UInt8(target.port >> 8), UInt8(truncatingIfNeeded: target.port)])
        return request
    }

    @discardableResult
    private func fail(_ framer: NWProtocolFramer.Instance) -> Int {
        if let configuration {
            configuration.times.withLock { $0.proxyRejected = true }
        }
        framer.markFailed(error: .posix(.EPROTO))
        return 0
    }

    private func upgrade(_ framer: NWProtocolFramer.Instance, _ configuration: TunnelConfiguration) {
        do {
            try framer.prependApplicationProtocol(options: configuration.tls)
            configuration.times.withLock { $0.tlsStarted = .now }
            state = .open
            framer.passThroughOutput()
            framer.markReady()
        } catch {
            fail(framer)
        }
    }

    func handleOutput(framer: NWProtocolFramer.Instance, message: NWProtocolFramer.Message,
                      messageLength: Int, isComplete: Bool) {
        framer.passThroughOutput()
    }
    func wakeup(framer: NWProtocolFramer.Instance) {}
    func stop(framer: NWProtocolFramer.Instance) -> Bool { true }
    func cleanup(framer: NWProtocolFramer.Instance) {}
}

/// Block-oriented read buffer for one HTTP/1.1 exchange. Reading 4 KiB chunks
/// avoids one `NWConnection.receive` continuation per response-header byte and
/// keeps any surplus body bytes that arrived together with the header so the
/// body-prefix scan can consume them without a second wait.
final class ProbeReadBuffer: Sendable {
    private struct Chunk: Sendable {
        let end: Int
        let at: ContinuousClock.Instant
    }

    private struct State: Sendable {
        var bytes = Data()
        var eof = false
        var chunks: [Chunk] = []
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    var bytes: Data { state.withLock { $0.bytes } }
    var isEOF: Bool { state.withLock { $0.eof } }

    func append(_ data: Data, at instant: ContinuousClock.Instant, eof: Bool) {
        state.withLock { state in
            if !data.isEmpty {
                state.bytes.append(data)
                state.chunks.append(Chunk(end: state.bytes.count, at: instant))
            }
            if eof { state.eof = true }
        }
    }

    /// Arrival time of the wire chunk that delivered the byte at `offset`.
    func arrival(at offset: Int) -> ContinuousClock.Instant? {
        state.withLock { state in
            state.chunks.first { $0.end > offset }?.at
        }
    }

    /// Removes and returns at most `count` buffered bytes.
    func take(upTo count: Int) -> Data {
        state.withLock { state in
            guard count > 0, !state.bytes.isEmpty else { return Data() }
            let taken = min(count, state.bytes.count)
            let result = Data(state.bytes.prefix(taken))
            // `Data.removeFirst` keeps a non-zero startIndex; re-base the stored
            // buffer so header/body offsets always start at zero.
            state.bytes = Data(state.bytes.dropFirst(taken))
            state.chunks = state.chunks.compactMap { chunk in
                let end = chunk.end - taken
                return end > 0 ? Chunk(end: end, at: chunk.at) : nil
            }
            return result
        }
    }

    func consume(_ count: Int) {
        _ = take(upTo: count)
    }
}

final class ProbeConnection: Sendable {
    let wire: NWConnection
    let times: OSAllocatedUnfairLock<HandshakeTimes>
    let startedAt = Date.now
    let transport: ProbeTransportRoute
    let target: ProbeTarget
    let hasNumericPeer: Bool
    let readBuffer = ProbeReadBuffer()
    private let queue = DispatchQueue(label: "com.jqbuilds.Prism.probe")

    init(target: ProbeTarget, transport: ProbeTransportRoute, anchorOverride: [Data]?) throws {
        self.transport = transport
        self.target = target
        let times = OSAllocatedUnfairLock(initialState: HandshakeTimes(started: .now))
        self.times = times
        let peer: NWEndpoint
        let proxy: ProxyHandshake?
        switch transport {
        case let .httpConnect(host, port):
            peer = try Self.peer(host, port)
            proxy = .httpConnect
        case let .socks5(host, port):
            peer = try Self.peer(host, port)
            proxy = .socks5
        case .systemObservation:
            peer = try Self.peer(target.host, target.port)
            proxy = nil
        }
        if case let .hostPort(host, _) = peer {
            switch host {
            case .ipv4, .ipv6: hasNumericPeer = true
            default: hasNumericPeer = false
            }
        } else {
            hasNumericPeer = false
        }
        let tls = NWProtocolTLS.Options()
        let security = tls.securityProtocolOptions
        target.host.withCString { sec_protocol_options_set_tls_server_name(security, $0) }
        sec_protocol_options_set_min_tls_protocol_version(security, .TLSv12)
        sec_protocol_options_set_tls_resumption_enabled(security, false)
        sec_protocol_options_add_tls_application_protocol(security, "http/1.1")
        sec_protocol_options_set_verify_block(security, { _, secTrust, complete in
            let trust = sec_trust_copy_ref(secTrust).takeRetainedValue()
            let policy = SecPolicyCreateSSL(true, target.host as CFString)
            guard SecTrustSetPolicies(trust, policy) == errSecSuccess,
                  SecTrustSetNetworkFetchAllowed(trust, false) == errSecSuccess
            else {
                complete(false)
                return
            }
            var anchors: CFArray?
            if let anchorOverride {
                anchors = anchorOverride.compactMap { SecCertificateCreateWithData(nil, $0 as CFData) } as CFArray
            } else {
                _ = SecTrustCopyAnchorCertificates(&anchors)
            }
            guard let anchors, CFArrayGetCount(anchors) > 0,
                  SecTrustSetAnchorCertificates(trust, anchors) == errSecSuccess,
                  SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess
            else {
                complete(false)
                return
            }
            let verified = SecTrustEvaluateWithError(trust, nil)
            if !verified {
                let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate] ?? []
                let knownLocalIssuer = chain.dropFirst().contains {
                    guard let name = SecCertificateCopySubjectSummary($0) as String? else { return false }
                    return ["mitmproxy", "mihomo", "clash", "charles proxy"].contains {
                        name.localizedCaseInsensitiveContains($0)
                    }
                }
                times.withLock {
                    $0.trustRejected = true
                    $0.interception = knownLocalIssuer
                }
            }
            complete(verified)
        }, Self.trustQueue)
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let parameters = NWParameters(tls: proxy == nil ? tls : nil, tcp: tcp)
        if proxy != nil {
            // An explicit proxy hop must never be silently bypassed by a system
            // proxy configuration for this connection.
            parameters.preferNoProxies = true
        }
        if let proxy {
            let framer = NWProtocolFramer.Options(definition: TunnelFramer.definition)
            framer[TunnelFramer.configurationKey] = TunnelConfiguration(
                proxy: proxy, target: target, tls: tls, times: times
            )
            parameters.defaultProtocolStack.applicationProtocols.insert(framer, at: 0)
        }
        wire = NWConnection(to: peer, using: parameters)
    }

    private static let trustQueue = DispatchQueue(label: "com.jqbuilds.Prism.trust", attributes: .concurrent)

    private static func peer(_ host: String, _ port: UInt16) throws -> NWEndpoint {
        guard let number = NWEndpoint.Port(rawValue: port), port != 0, !host.isEmpty,
              host.utf8.allSatisfy({ $0.isASCIIHostByte })
        else { throw ProbeWireError.invalidProxy }
        return .hostPort(host: NWEndpoint.Host(host), port: number)
    }

    func open() async throws -> ContinuousClock.Instant {
        let (events, continuation) = AsyncThrowingStream<ContinuousClock.Instant, Error>.makeStream()
        wire.stateUpdateHandler = { state in
            switch state {
            case .ready:
                continuation.yield(.now)
                continuation.finish()
            case let .failed(error), let .waiting(error):
                continuation.finish(throwing: error)
            case .cancelled:
                continuation.finish(throwing: CancellationError())
            default: break
            }
        }
        wire.start(queue: queue)
        var iterator = events.makeAsyncIterator()
        do {
            guard let ready = try await iterator.next() else { throw CancellationError() }
            wire.stateUpdateHandler = nil
            return ready
        } catch {
            wire.stateUpdateHandler = nil
            throw error
        }
    }

    func cancel() {
        wire.stateUpdateHandler = nil
        wire.cancel()
    }
    var isReady: Bool { wire.state == .ready }

    func send(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            wire.send(content: data, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume() }
            })
        }
    }

    func receive(upTo count: Int) async throws -> (data: Data, eof: Bool, at: ContinuousClock.Instant) {
        try await withCheckedThrowingContinuation { continuation in
            wire.receive(minimumIncompleteLength: 1, maximumLength: count) { data, _, complete, error in
                if let data, !data.isEmpty {
                    continuation.resume(returning: (data, complete || error != nil, .now))
                } else if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: (Data(), complete, .now))
                }
            }
        }
    }

    /// Reads one 4 KiB chunk from the wire into the shared read buffer.
    @discardableResult
    func fillReadBuffer() async throws -> ContinuousClock.Instant {
        let next = try await receive(upTo: 4_096)
        readBuffer.append(next.data, at: next.at, eof: next.eof)
        return next.at
    }

    func establishmentReport() async -> NWConnection.EstablishmentReport? {
        await withCheckedContinuation { continuation in
            wire.requestEstablishmentReport(queue: queue) { continuation.resume(returning: $0) }
        }
    }

    func routeContext() -> ProbeRouteContext? {
        guard let path = wire.currentPath,
              case let .hostPort(localHost, localPort)? = path.localEndpoint, localPort.rawValue != 0
        else { return nil }
        let inbound: (ProbeEndpointAddress?, UInt16?)
        switch transport {
        case .systemObservation:
            inbound = (nil, nil)
        case let .httpConnect(host, port), let .socks5(host, port):
            if case let .hostPort(connectedHost, _)? = path.remoteEndpoint {
                inbound = (Self.address(connectedHost), port)
            } else {
                inbound = (Self.address(NWEndpoint.Host(host)), port)
            }
        }
        return ProbeRouteContext(targetHost: target.host, targetPort: target.port,
                                 localAddress: Self.address(localHost), localPort: localPort.rawValue,
                                 inboundAddress: inbound.0, inboundPort: inbound.1, startedAt: startedAt)
    }

    private static func address(_ host: NWEndpoint.Host) -> ProbeEndpointAddress {
        switch host {
        case let .ipv4(ip) where ip.rawValue.first == 127: .loopbackIPv4
        case let .ipv6(ip) where ip == .loopback: .loopbackIPv6
        default: .interfaceIP(String(describing: host))
        }
    }
}

extension Duration {
    var milliseconds: Double {
        Double(components.seconds) * 1_000 + Double(components.attoseconds) / 1e15
    }
}
