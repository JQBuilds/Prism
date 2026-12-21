import Foundation
import Network
import Security

public enum MihomoClientError: Error, Equatable, Sendable {
    case invalidController
    case unavailable
    case timedOut
    case secretUnavailable
    case unauthorized
    case unexpectedStatus(Int)
    case invalidHTTP
    case responseTooLarge
    case invalidJSON
}

enum MihomoEndpoint: String, CaseIterable, Sendable {
    case version = "/version"
    case configs = "/configs"
    case proxies = "/proxies"
    case rules = "/rules"
    case connections = "/connections"
}

enum MihomoController: Hashable, Sendable {
    case unix(String)
    case loopback(host: String, port: UInt16, tls: Bool)

    init(url: URL) throws {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = parts.scheme?.lowercased(), scheme == "http" || scheme == "https",
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              parts.percentEncodedPath.isEmpty || parts.percentEncodedPath == "/",
              let host = parts.host?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]")),
              ["127.0.0.1", "localhost", "::1"].contains(host),
              let port = UInt16(exactly: parts.port ?? (scheme == "https" ? 443 : 80)), port > 0
        else { throw MihomoClientError.invalidController }
        self = .loopback(host: host, port: port, tls: scheme == "https")
    }

    var hostHeader: String {
        switch self {
        case .unix: "localhost"
        case let .loopback(host, port, _): "\(host == "::1" ? "[::1]" : host):\(port)"
        }
    }

    func connection(useIPv6ForLocalhost: Bool = false) -> NWConnection {
        let parameters: NWParameters
        let endpoint: NWEndpoint
        switch self {
        case let .unix(path):
            parameters = .tcp
            endpoint = .unix(path: path)
        case let .loopback(host, port, tls):
            if tls {
                let options = NWProtocolTLS.Options()
                if host == "localhost" {
                    sec_protocol_options_set_tls_server_name(options.securityProtocolOptions, host)
                }
                parameters = NWParameters(tls: options, tcp: NWProtocolTCP.Options())
            } else {
                parameters = .tcp
            }
            let literal = host == "localhost" ? (useIPv6ForLocalhost ? "::1" : "127.0.0.1") : host
            endpoint = .hostPort(host: NWEndpoint.Host(literal), port: NWEndpoint.Port(rawValue: port)!)
        }
        parameters.preferNoProxies = true
        return NWConnection(to: endpoint, using: parameters)
    }
}

enum MihomoHTTP {
    private static let queue = DispatchQueue(label: "com.jqbuilds.Prism.mihomo")

    static func get(
        _ endpoint: MihomoEndpoint, from controller: MihomoController, secret: String?,
        before deadline: ContinuousClock.Instant
    ) async throws -> Data {
        var headers = "GET \(endpoint.rawValue) HTTP/1.1\r\nHost: \(controller.hostHeader)\r\n"
        headers += "Accept: application/json\r\nAccept-Encoding: identity\r\nConnection: close\r\n"
        if let secret { headers += "Authorization: Bearer \(secret)\r\n" }
        let request = Data((headers + "\r\n").utf8)
        return try await withMihomoDeadline(deadline) {
            do {
                return try await exchange(request, on: controller.connection())
            } catch MihomoClientError.unavailable {
                guard case .loopback(host: "localhost", port: _, tls: _) = controller else {
                    throw MihomoClientError.unavailable
                }
                return try await exchange(request, on: controller.connection(useIPv6ForLocalhost: true))
            }
        }
    }

    private static func exchange(_ request: Data, on connection: NWConnection) async throws -> Data {
        try await withTaskCancellationHandler {
            defer { connection.cancel() }
            let states = AsyncStream<NWConnection.State> { continuation in
                connection.stateUpdateHandler = { continuation.yield($0) }
                continuation.onTermination = { _ in connection.stateUpdateHandler = nil }
            }
            try Task.checkCancellation()
            connection.start(queue: queue)
            for await state in states {
                try Task.checkCancellation()
                switch state {
                case .ready:
                    try await send(request, on: connection)
                    var reader = HTTPResponseReader { try await receive(on: connection) }
                    return try await reader.body()
                case .failed, .waiting, .cancelled:
                    throw MihomoClientError.unavailable
                default:
                    continue
                }
            }
            try Task.checkCancellation()
            throw MihomoClientError.unavailable
        } onCancel: {
            connection.cancel()
        }
    }

    private static func send(_ request: Data, on connection: NWConnection) async throws {
        let completion = AsyncStream<Bool> { continuation in
            connection.send(content: request, completion: .contentProcessed { error in
                continuation.yield(error == nil)
                continuation.finish()
            })
        }
        var iterator = completion.makeAsyncIterator()
        let sent = await iterator.next()
        try Task.checkCancellation()
        guard sent == true else { throw MihomoClientError.unavailable }
    }

    private static func receive(on connection: NWConnection) async throws -> HTTPResponseReader.Fragment {
        let completion = AsyncThrowingStream<HTTPResponseReader.Fragment, any Error> { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { bytes, _, eof, error in
                if error != nil {
                    continuation.finish(throwing: MihomoClientError.unavailable)
                } else {
                    continuation.yield(.init(bytes: bytes ?? Data(), eof: eof))
                    continuation.finish()
                }
            }
        }
        var iterator = completion.makeAsyncIterator()
        let fragment = try await iterator.next()
        try Task.checkCancellation()
        guard let fragment else { throw MihomoClientError.unavailable }
        return fragment
    }
}

func withMihomoDeadline<T: Sendable>(
    _ deadline: ContinuousClock.Instant, operation: @escaping @Sendable () async throws -> T
) async throws -> T {
    try Task.checkCancellation()
    guard ContinuousClock.now < deadline else { throw MihomoClientError.timedOut }
    return try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask(operation: operation)
        group.addTask {
            try await ContinuousClock().sleep(until: deadline)
            throw MihomoClientError.timedOut
        }
        defer { group.cancelAll() }
        guard let value = try await group.next() else { throw CancellationError() }
        try Task.checkCancellation()
        guard ContinuousClock.now < deadline else { throw MihomoClientError.timedOut }
        return value
    }
}

struct HTTPResponseReader {
    struct Fragment: Sendable {
        let bytes: Data
        let eof: Bool
    }

    private static let bodyLimit = 32 * 1_024 * 1_024
    private static let headerLimit = 64 * 1_024
    private static let lineLimit = 8 * 1_024
    private static let crlf = Data([13, 10])

    private let receive: @Sendable () async throws -> Fragment
    private var buffer = Data()
    private var eof = false

    init(receive: @escaping @Sendable () async throws -> Fragment) {
        self.receive = receive
    }

    mutating func body() async throws -> Data {
        for _ in 0..<9 {
            let statusLine = try await line().split(separator: " ", omittingEmptySubsequences: false)
            guard statusLine.count >= 2, ["HTTP/1.0", "HTTP/1.1"].contains(statusLine[0]),
                  statusLine[1].count == 3, let status = Int(statusLine[1]), (100...599).contains(status)
            else { throw MihomoClientError.invalidHTTP }

            let headers = try await headerFields()
            if (100..<200).contains(status), status != 101 { continue }
            if status == 401 || status == 403 { throw MihomoClientError.unauthorized }
            guard status == 200 else { throw MihomoClientError.unexpectedStatus(status) }
            guard headers["content-encoding"]?.allSatisfy({ $0.lowercased() == "identity" }) ?? true else {
                throw MihomoClientError.invalidHTTP
            }
            if let encodings = headers["transfer-encoding"] {
                guard encodings.map({ $0.lowercased() }) == ["chunked"], headers["content-length"] == nil
                else { throw MihomoClientError.invalidHTTP }
                return try await chunkedBody()
            }
            if let lengths = headers["content-length"] {
                let values = lengths.flatMap { $0.split(separator: ",", omittingEmptySubsequences: false) }
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                guard let first = values.first, !first.isEmpty,
                      first.utf8.allSatisfy({ (48...57).contains($0) }),
                      let length = Int(first), values.allSatisfy({ $0 == first })
                else { throw MihomoClientError.invalidHTTP }
                guard length <= Self.bodyLimit else { throw MihomoClientError.responseTooLarge }
                return try await take(length)
            }
            while !eof {
                guard buffer.count <= Self.bodyLimit else { throw MihomoClientError.responseTooLarge }
                try await readMore()
            }
            guard buffer.count <= Self.bodyLimit else { throw MihomoClientError.responseTooLarge }
            return buffer
        }
        throw MihomoClientError.invalidHTTP
    }

    private mutating func headerFields() async throws -> [String: [String]] {
        var size = 0
        var fields: [String: [String]] = [:]
        while true {
            let field = try await line()
            size += field.utf8.count + 2
            guard size <= Self.headerLimit else { throw MihomoClientError.responseTooLarge }
            if field.isEmpty { return fields }
            guard let colon = field.firstIndex(of: ":") else { throw MihomoClientError.invalidHTTP }
            let name = field[..<colon].lowercased()
            guard !name.isEmpty, name.utf8.allSatisfy({
                (97...122).contains($0) || (48...57).contains($0) || "!#$%&'*+-.^`_|~".utf8.contains($0)
            }) else { throw MihomoClientError.invalidHTTP }
            if ["transfer-encoding", "content-length", "content-encoding"].contains(name) {
                fields[name, default: []].append(field[field.index(after: colon)...].trimmingCharacters(in: .whitespaces))
            }
        }
    }

    private mutating func chunkedBody() async throws -> Data {
        var body = Data()
        var framingBytes = 0
        while true {
            let chunkLine = try await line()
            framingBytes += chunkLine.utf8.count + 4
            guard framingBytes <= Self.bodyLimit else { throw MihomoClientError.responseTooLarge }
            let digits = chunkLine.prefix(while: { $0 != ";" })
            guard !digits.isEmpty,
                  digits.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }),
                  let length = Int(digits, radix: 16)
            else { throw MihomoClientError.invalidHTTP }
            guard length <= Self.bodyLimit - body.count else { throw MihomoClientError.responseTooLarge }
            if length == 0 {
                _ = try await headerFields()
                return body
            }
            body.append(try await take(length))
            guard try await take(2) == Self.crlf else { throw MihomoClientError.invalidHTTP }
        }
    }

    private mutating func line() async throws -> String {
        while true {
            if let end = buffer.range(of: Self.crlf) {
                let length = end.lowerBound - buffer.startIndex
                guard length <= Self.lineLimit else { throw MihomoClientError.responseTooLarge }
                let data = try await take(length + 2)
                guard let result = String(data: data.dropLast(2), encoding: .utf8),
                      result.utf8.allSatisfy({ $0 == 9 || ($0 >= 32 && $0 != 127) })
                else { throw MihomoClientError.invalidHTTP }
                return result
            }
            guard buffer.count <= Self.lineLimit + 1 else { throw MihomoClientError.responseTooLarge }
            try await readMore()
        }
    }

    private mutating func take(_ length: Int) async throws -> Data {
        while buffer.count < length { try await readMore() }
        let bytes = buffer.prefix(length)
        buffer = buffer.dropFirst(length)
        if buffer.isEmpty { buffer = Data() }
        return bytes
    }

    private mutating func readMore() async throws {
        try Task.checkCancellation()
        guard !eof else { throw MihomoClientError.invalidHTTP }
        let fragment = try await receive()
        guard fragment.eof || !fragment.bytes.isEmpty else { throw MihomoClientError.invalidHTTP }
        buffer.append(fragment.bytes)
        eof = fragment.eof
    }
}
