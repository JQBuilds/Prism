import Foundation

public enum ServiceID: String, Sendable, Hashable, Codable, CaseIterable {
    case chatgpt, claude, gemini, antigravity

    public var displayName: String {
        switch self {
        case .chatgpt: "ChatGPT"
        case .claude: "Claude"
        case .gemini: "Gemini"
        case .antigravity: "Google Antigravity"
        }
    }

    public var displayNameZH: String {
        switch self {
        case .chatgpt: "ChatGPT"
        case .claude: "Claude"
        case .gemini: "Gemini（双子座）"
        case .antigravity: "Google Antigravity（反重力）"
        }
    }

    public var symbolName: String {
        switch self {
        case .chatgpt: "bubble.left.and.bubble.right"
        case .claude: "asterisk"
        case .gemini: "sparkles"
        case .antigravity: "paperplane"
        }
    }

    public var baselineMs: Double {
        switch self {
        case .chatgpt, .antigravity: 1_200
        case .claude, .gemini: 1_000
        }
    }

    public var jitterBaselineMs: Double { baselineMs / 10 }
}

public enum EndpointRole: String, Sendable, Codable {
    case website, apiGateway, authService
}

public enum ProbeHTTPMethod: String, Sendable, Codable {
    case head, get
}

public enum AntigravityChannel: String, Sendable, Codable, CaseIterable {
    case production, daily

    public var host: String {
        switch self {
        case .production: "cloudcode-pa.googleapis.com"
        case .daily: "daily-cloudcode-pa.googleapis.com"
        }
    }
}

public struct ProbeEndpoint: Sendable, Hashable, Codable, Identifiable {
    public static let defaultMaxResponseBodyBytes = 4_096

    public let id: String
    public let serviceID: ServiceID
    public let url: URL
    public let role: EndpointRole
    public let method: ProbeHTTPMethod
    public let expectedStatusCodes: Set<Int>
    public let fallbackToGetWhenUnexpectedMethodNotAllowed: Bool
    public let maxResponseBodyBytes: Int
    public let isAuxiliary: Bool
    public let acceptsSameRegistrableDomainRedirects: Bool

    public init(
        id: String,
        serviceID: ServiceID,
        url: URL,
        role: EndpointRole,
        method: ProbeHTTPMethod,
        expectedStatusCodes: Set<Int>,
        fallbackToGetWhenUnexpectedMethodNotAllowed: Bool = false,
        maxResponseBodyBytes: Int = Self.defaultMaxResponseBodyBytes,
        isAuxiliary: Bool = false,
        acceptsSameRegistrableDomainRedirects: Bool = false
    ) {
        self.id = id
        self.serviceID = serviceID
        self.url = url
        self.role = role
        self.method = method
        self.expectedStatusCodes = expectedStatusCodes
        self.fallbackToGetWhenUnexpectedMethodNotAllowed = fallbackToGetWhenUnexpectedMethodNotAllowed
        self.maxResponseBodyBytes = maxResponseBodyBytes
        self.isAuxiliary = isAuxiliary
        self.acceptsSameRegistrableDomainRedirects = acceptsSameRegistrableDomainRedirects
    }

    public func shouldFallbackToGet(afterStatusCode statusCode: Int) -> Bool {
        method == .head && fallbackToGetWhenUnexpectedMethodNotAllowed
            && (statusCode == 405 || statusCode == 501) && !expectedStatusCodes.contains(statusCode)
    }
}

public enum DefaultProbeCatalog: Sendable {
    public static func endpoints(
        antigravityChannel: AntigravityChannel = .production
    ) -> [ProbeEndpoint] {
        let websiteStatuses = Set(300...399).union([200])
        return [
            .init(id: "chatgpt.website", serviceID: .chatgpt, url: https("chatgpt.com"),
                  role: .website, method: .head, expectedStatusCodes: websiteStatuses,
                  fallbackToGetWhenUnexpectedMethodNotAllowed: true,
                  acceptsSameRegistrableDomainRedirects: true),
            .init(id: "chatgpt.models", serviceID: .chatgpt, url: https("api.openai.com/v1/models"),
                  role: .apiGateway, method: .head, expectedStatusCodes: [401], isAuxiliary: true),
            .init(id: "claude.messages", serviceID: .claude, url: https("api.anthropic.com/v1/messages"),
                  role: .apiGateway, method: .head, expectedStatusCodes: [405, 401]),
            .init(id: "claude.gateway", serviceID: .claude, url: https("api.anthropic.com"),
                  role: .apiGateway, method: .head, expectedStatusCodes: [404], isAuxiliary: true),
            .init(id: "gemini.website", serviceID: .gemini, url: https("gemini.google.com"),
                  role: .website, method: .head, expectedStatusCodes: websiteStatuses,
                  fallbackToGetWhenUnexpectedMethodNotAllowed: true,
                  acceptsSameRegistrableDomainRedirects: true),
            .init(id: "gemini.models", serviceID: .gemini,
                  url: https("generativelanguage.googleapis.com/v1beta/models"),
                  role: .apiGateway, method: .get, expectedStatusCodes: [403], isAuxiliary: true),
            .init(id: "antigravity.gateway.\(antigravityChannel.rawValue)", serviceID: .antigravity,
                  url: https(antigravityChannel.host), role: .apiGateway, method: .head,
                  expectedStatusCodes: [404]),
            .init(id: "antigravity.oauth", serviceID: .antigravity, url: https("oauth2.googleapis.com"),
                  role: .authService, method: .head, expectedStatusCodes: [404], isAuxiliary: true),
            .init(id: "antigravity.website", serviceID: .antigravity, url: https("antigravity.google"),
                  role: .website, method: .head, expectedStatusCodes: [200], isAuxiliary: true),
        ]
    }

    // Every input is an HTTPS host and optional path defined by this catalog.
    private static func https(_ hostAndPath: String) -> URL {
        URL(string: "https://\(hostAndPath)")!
    }
}
