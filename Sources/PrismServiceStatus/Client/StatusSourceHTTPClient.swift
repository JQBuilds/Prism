import Foundation
import PrismCore
import PrismProxy
import Synchronization

public struct StatusSourceHTTPClient: StatusSourceHTTPClientProtocol {
    private let makeSessionConfiguration: @Sendable () -> URLSessionConfiguration
    private let responseCacheTTL: TimeInterval
    private let now: @Sendable () -> Date
    private let sharedCache: SharedResponseCache

    /// A shared short-lived response cache and in-flight coalescer. It is scoped to
    /// one client instance so independently injected test clients remain isolated.
    public init(responseCacheTTL: TimeInterval = 90) {
        makeSessionConfiguration = { .ephemeral }
        self.responseCacheTTL = max(0, responseCacheTTL)
        now = Date.init
        sharedCache = SharedResponseCache()
    }

    init(
        makeSessionConfiguration: @escaping @Sendable () -> URLSessionConfiguration,
        responseCacheTTL: TimeInterval = 90,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.makeSessionConfiguration = makeSessionConfiguration
        self.responseCacheTTL = max(0, responseCacheTTL)
        self.now = now
        sharedCache = SharedResponseCache()
    }

    public func fetch(
        _ url: URL,
        providerID: StatusProviderID,
        resource: StatusSourceResourceKind,
        conditionalHeaders: StatusConditionalHeaders?,
        transport: ProbeTransportRoute
    ) async throws -> StatusSourceHTTPResponse {
        try await fetchWithMetadata(
            url, providerID: providerID, resource: resource,
            conditionalHeaders: conditionalHeaders, transport: transport
        ).response
    }

    /// Cache-Control is HTTP metadata. The shared validators contain only ETag and Last-Modified.
    public func fetchWithMetadata(
        _ url: URL,
        providerID: StatusProviderID,
        resource: StatusSourceResourceKind,
        conditionalHeaders: StatusConditionalHeaders?,
        transport: ProbeTransportRoute,
        cacheControl: String? = nil,
        bypassSharedCache: Bool = false
    ) async throws -> (response: StatusSourceHTTPResponse, cacheControl: String?) {
        try Self.validate(url, for: providerID)
        let key = SharedResponseCache.Key(
            url: url.absoluteURL,
            resource: resource,
            transport: transport,
            conditionalHeaders: conditionalHeaders ?? StatusConditionalHeaders(),
            cacheControl: cacheControl
        )
        let ttl = responseCacheTTL
        let now = self.now
        return try await sharedCache.fetch(key: key, ttl: ttl, now: now, bypassCache: bypassSharedCache) {
            try await performFetchWithMetadata(
                url, providerID: providerID, resource: resource,
                conditionalHeaders: conditionalHeaders, transport: transport, cacheControl: cacheControl
            )
        }
    }

    private func performFetchWithMetadata(
        _ url: URL,
        providerID: StatusProviderID,
        resource: StatusSourceResourceKind,
        conditionalHeaders: StatusConditionalHeaders?,
        transport: ProbeTransportRoute,
        cacheControl: String?
    ) async throws -> (response: StatusSourceHTTPResponse, cacheControl: String?) {
        let configuration = try configuration(for: transport)
        var request = URLRequest(url: url, cachePolicy: configuration.requestCachePolicy)
        request.httpMethod = "GET"
        request.setValue(resource == .rss ? "application/atom+xml, application/rss+xml, application/xml, text/xml" : "application/json",
                         forHTTPHeaderField: "Accept")
        request.setValue("gzip, identity", forHTTPHeaderField: "Accept-Encoding")
        Self.setHeader("If-None-Match", conditionalHeaders?.eTag, on: &request)
        Self.setHeader("If-Modified-Since", conditionalHeaders?.lastModified, on: &request)
        Self.setHeader("Cache-Control", cacheControl, on: &request)

        do {
            return try await Transfer(provider: providerID, resource: resource)
                .run(request, configuration: configuration)
        } catch TransferError.unframedCompression {
            // URLSession reports decoded byte progress. A compressed response with
            // no trustworthy Content-Length is retried as identity on the same route.
            request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            do {
                return try await Transfer(provider: providerID, resource: resource)
                    .run(request, configuration: configuration)
            } catch TransferError.unframedCompression {
                throw StatusSourceHTTPError.payloadTooLarge
            }
        }
    }

    actor SharedResponseCache {
        struct Key: Hashable, Sendable {
            let url: URL
            let resource: StatusSourceResourceKind
            let transport: ProbeTransportRoute
            let conditionalHeaders: StatusConditionalHeaders
            let cacheControl: String?
        }

        private struct Entry: Sendable {
            let response: StatusSourceHTTPResponse
            let cacheControl: String?
            let expiresAt: Date
        }

        private var entries: [Key: Entry] = [:]
        private var flights: [Key: Task<(response: StatusSourceHTTPResponse, cacheControl: String?), any Error>] = [:]
        private let maximumEntries = 64

        func fetch(
            key: Key,
            ttl: TimeInterval,
            now: @Sendable () -> Date,
            bypassCache: Bool,
            operation: @escaping @Sendable () async throws -> (response: StatusSourceHTTPResponse, cacheControl: String?)
        ) async throws -> (response: StatusSourceHTTPResponse, cacheControl: String?) {
            let current = now()
            if !bypassCache {
                if let entry = entries[key] {
                    if entry.expiresAt > current {
                        return (entry.response, entry.cacheControl)
                    }
                    entries[key] = nil
                }
            }
            if let flight = flights[key] {
                let result = try await flight.value
                try Task.checkCancellation()
                return result
            }
            let flight = Task<(response: StatusSourceHTTPResponse, cacheControl: String?), any Error> {
                try await operation()
            }
            flights[key] = flight
            do {
                let result = try await flight.value
                flights[key] = nil
                if ttl > 0, case .payload = result.response {
                    entries[key] = Entry(
                        response: result.response,
                        cacheControl: result.cacheControl,
                        expiresAt: current.addingTimeInterval(ttl)
                    )
                    prune(at: current)
                }
                try Task.checkCancellation()
                return result
            } catch {
                flights[key] = nil
                throw error
            }
        }

        private func prune(at date: Date) {
            guard entries.count > maximumEntries else { return }
            for (key, entry) in entries where entry.expiresAt <= date {
                entries[key] = nil
            }
            if entries.count > maximumEntries {
                let ordered = entries.sorted { $0.value.expiresAt < $1.value.expiresAt }
                for (key, _) in ordered.prefix(entries.count - maximumEntries) {
                    entries[key] = nil
                }
            }
        }
    }

    public static func validate(_ url: URL, for provider: StatusProviderID) throws {
        guard let parts = URLComponents(url: url.absoluteURL, resolvingAgainstBaseURL: true),
              parts.scheme?.lowercased() == "https",
              parts.user == nil, parts.password == nil,
              parts.port == nil || parts.port == 443,
              let host = parts.encodedHost?.lowercased() else {
            throw StatusSourceHTTPError.unsafeURL
        }

        let allowed = switch provider {
        case .openai:
            host == "status.openai.com"
        case .anthropic:
            host == "status.claude.com" || host == "status.anthropic.com"
        case .googleGemini, .googleAntigravity:
            host == "status.cloud.google.com" ||
            (host == "www.google.com"
             && parts.percentEncodedPath.hasPrefix("/appsstatus/dashboard/")
             && parts.percentEncodedPath.utf8.allSatisfy { byte in
                 (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
                     || [45, 46, 47, 95].contains(byte)
             }
             && !parts.path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }))
        }
        guard allowed else { throw StatusSourceHTTPError.unsafeURL }
    }

    static func redirectURL(_ location: String?, relativeTo base: URL?, provider: StatusProviderID) throws -> URL {
        guard let location, !location.isEmpty, let base,
              let url = URL(string: location, relativeTo: base)?.absoluteURL else {
            throw StatusSourceHTTPError.unsafeURL
        }
        try validate(url, for: provider)
        return url
    }

    private func configuration(for transport: ProbeTransportRoute) throws -> URLSessionConfiguration {
        let configuration = makeSessionConfiguration()
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 30

        try transport.configureHTTPSProxy(in: configuration)
        return configuration
    }

    private static func setHeader(_ name: String, _ value: String?, on request: inout URLRequest) {
        guard let value, value.utf8.count <= 4_096,
              !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return }
        request.setValue(value, forHTTPHeaderField: name)
    }

    static func retryAfter(_ value: String?, now: Date) -> Date? {
        guard let value = value?.trimmingCharacters(in: .whitespaces), !value.isEmpty else { return nil }
        if value.utf8.allSatisfy({ (48...57).contains($0) }), let seconds = Int64(value) {
            return now.addingTimeInterval(Double(seconds))
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        for format in ["EEE, dd MMM yyyy HH:mm:ss 'GMT'", "EEEE, dd-MMM-yy HH:mm:ss 'GMT'", "EEE MMM d HH:mm:ss yyyy"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: value) { return date }
        }
        return nil
    }

    private enum TransferError: Error {
        case unframedCompression
    }

    /// URLSession decodes gzip before delivery. For identity, each delivered byte
    /// also counts against the encoded limit. For framed gzip, validate the length
    /// before receiving data and use the actual transaction count at completion.
    struct BodyBudget {
        let resource: StatusSourceResourceKind
        private(set) var decoded = Data()
        private var isCompressed = false
        private var compressedLength: Int64?

        init(resource: StatusSourceResourceKind) { self.resource = resource }

        mutating func acceptHeaders(_ response: HTTPURLResponse) throws {
            let encoding = response.value(forHTTPHeaderField: "Content-Encoding")?
                .trimmingCharacters(in: .whitespaces).lowercased()
            isCompressed = encoding != nil && encoding != "identity"
            let length = response.value(forHTTPHeaderField: "Content-Length").flatMap(Int64.init)
            if let length, length > resource.compressedByteLimit {
                throw StatusSourceHTTPError.payloadTooLarge
            }
            if isCompressed {
                guard encoding == "gzip", let length, length >= 0,
                      response.value(forHTTPHeaderField: "Transfer-Encoding") == nil else {
                    throw TransferError.unframedCompression
                }
                compressedLength = length
            }
        }

        mutating func append(_ chunk: Data) throws {
            let limit = isCompressed ? resource.decodedByteLimit : resource.compressedByteLimit
            guard chunk.count <= limit - decoded.count else {
                throw StatusSourceHTTPError.payloadTooLarge
            }
            decoded.append(chunk)
        }

        func verify(wireBytes: Int64?) throws {
            if let wireBytes, wireBytes > resource.compressedByteLimit {
                throw StatusSourceHTTPError.payloadTooLarge
            }
            if let compressedLength {
                // HTTP/2 transaction metrics can include frame overhead beyond Content-Length.
                // URLSession verifies message framing, and the wire budget above caps the measured total.
                guard let wireBytes, wireBytes >= compressedLength else { throw URLError(.cannotDecodeContentData) }
            }
        }
    }

    static func inspect(
        _ response: HTTPURLResponse, resource: StatusSourceResourceKind, now: Date
    ) throws -> Bool {
        switch response.statusCode {
        case 304:
            return false
        case 200:
            break
        case 429, 503:
            throw StatusSourceHTTPError.httpStatus(
                response.statusCode, retryAfter: retryAfter(response.value(forHTTPHeaderField: "Retry-After"), now: now)
            )
        default:
            throw StatusSourceHTTPError.httpStatus(response.statusCode, retryAfter: nil)
        }

        let mime = response.mimeType?.lowercased() ?? ""
        let allowed = resource == .rss
            ? ["application/rss+xml", "application/atom+xml", "application/xml", "text/xml"].contains(mime)
            : mime == "application/json" || (mime.hasPrefix("application/") && mime.hasSuffix("+json"))
        guard allowed else { throw StatusSourceHTTPError.unexpectedContentType }
        return true
    }

    /// Each transfer owns a session with a serial delegate queue. The mutex is
    /// only for the completion handler shared with task cancellation.
    private final class Transfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        typealias Output = (response: StatusSourceHTTPResponse, cacheControl: String?)

        private struct Completion {
            var continuation: CheckedContinuation<Output, any Error>?
            var task: URLSessionDataTask?
            var result: Result<Output, any Error>?
        }

        private let completion = Mutex(Completion())
        private let provider: StatusProviderID
        private let resource: StatusSourceResourceKind
        private var budget: BodyBudget
        private var redirects = 0
        private var wireBytes: Int64?
        private var validators = StatusConditionalHeaders()
        private var cacheControl: String?

        init(provider: StatusProviderID, resource: StatusSourceResourceKind) {
            self.provider = provider
            self.resource = resource
            self.budget = BodyBudget(resource: resource)
        }

        func run(_ request: URLRequest, configuration: URLSessionConfiguration) async throws -> Output {
            let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
            defer { session.finishTasksAndInvalidate() }
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    completion.withLock { state in
                        if let result = state.result {
                            continuation.resume(with: result)
                        } else {
                            let task = session.dataTask(with: request)
                            state.continuation = continuation
                            state.task = task
                            task.resume()
                        }
                    }
                }
            } onCancel: {
                self.finish(.failure(CancellationError()), cancel: true)
            }
        }

        private func finish(_ result: Result<Output, any Error>, cancel: Bool = false) {
            completion.withLock { state in
                guard state.result == nil else { return }
                state.result = result
                if cancel { state.task?.cancel() }
                state.task = nil
                state.continuation?.resume(with: result)
                state.continuation = nil
            }
        }

        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            do {
                let target = try StatusSourceHTTPClient.redirectURL(
                    response.value(forHTTPHeaderField: "Location"), relativeTo: response.url, provider: provider
                )
                guard redirects < 5, let proposed = request.url else { throw StatusSourceHTTPError.unsafeURL }
                try StatusSourceHTTPClient.validate(proposed, for: provider)
                guard proposed == target else { throw StatusSourceHTTPError.unsafeURL }
                redirects += 1
                var next = request
                if response.url?.host?.lowercased() != target.host?.lowercased() {
                    next.setValue(nil, forHTTPHeaderField: "If-None-Match")
                    next.setValue(nil, forHTTPHeaderField: "If-Modified-Since")
                }
                completionHandler(next)
            } catch {
                finish(.failure(error), cancel: true)
                completionHandler(nil)
            }
        }

        func urlSession(
            _ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
            completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
        ) {
            let useSystemTrust = challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
            completionHandler(useSystemTrust ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
        }

        func urlSession(
            _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
            completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
        ) {
            do {
                guard let response = response as? HTTPURLResponse, let url = response.url else {
                    throw URLError(.badServerResponse)
                }
                try StatusSourceHTTPClient.validate(url, for: provider)
                let hasBody = try StatusSourceHTTPClient.inspect(response, resource: resource, now: .now)
                let original = dataTask.currentRequest
                validators = StatusConditionalHeaders(
                    eTag: response.value(forHTTPHeaderField: "ETag")
                        ?? (hasBody ? nil : original?.value(forHTTPHeaderField: "If-None-Match")),
                    lastModified: response.value(forHTTPHeaderField: "Last-Modified")
                        ?? (hasBody ? nil : original?.value(forHTTPHeaderField: "If-Modified-Since"))
                )
                cacheControl = response.value(forHTTPHeaderField: "Cache-Control")
                guard hasBody else {
                    finish(.success((.notModified(validators: validators), cacheControl)), cancel: true)
                    completionHandler(.cancel)
                    return
                }
                try budget.acceptHeaders(response)
                completionHandler(.allow)
            } catch {
                finish(.failure(error), cancel: true)
                completionHandler(.cancel)
            }
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            do {
                try budget.append(data)
            } catch {
                finish(.failure(error), cancel: true)
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
            wireBytes = metrics.transactionMetrics.last?.countOfResponseBodyBytesReceived
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
            do {
                if let error { throw error }
                try budget.verify(wireBytes: wireBytes)
                finish(.success((.payload(budget.decoded, validators: validators), cacheControl)))
            } catch {
                finish(.failure(error))
            }
        }
    }
}
