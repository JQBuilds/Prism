import CryptoKit
import Foundation
import PrismCore
import Testing

@Test func catalogMatchesFrozenEndpoints() throws {
    let endpoints = DefaultProbeCatalog.endpoints()
    #expect(endpoints.count == 9)
    #expect(Set(endpoints.map(\.id)).count == endpoints.count)
    for service in ServiceID.allCases {
        #expect(endpoints.filter { $0.serviceID == service && !$0.isAuxiliary }.count == 1)
    }
    #expect(endpoints.allSatisfy {
        $0.url.scheme == "https" && $0.maxResponseBodyBytes == 4_096
    })

    let chatgpt = try #require(endpoints.first { $0.id == "chatgpt.website" })
    let gemini = try #require(endpoints.first { $0.id == "gemini.website" })
    for website in [chatgpt, gemini] {
        #expect(website.method == .head)
        #expect(website.role == .website)
        #expect(website.expectedStatusCodes == Set(300...399).union([200]))
        #expect(website.acceptsSameRegistrableDomainRedirects)
        #expect(website.shouldFallbackToGet(afterStatusCode: 405))
        #expect(website.shouldFallbackToGet(afterStatusCode: 501))
        #expect(!website.shouldFallbackToGet(afterStatusCode: 404))
    }

    let claude = try #require(endpoints.first { $0.id == "claude.messages" })
    #expect(claude.url.absoluteString == "https://api.anthropic.com/v1/messages")
    #expect(claude.method == .head)
    #expect(claude.expectedStatusCodes == [401, 405])
    #expect(!claude.fallbackToGetWhenUnexpectedMethodNotAllowed)
    #expect(!claude.shouldFallbackToGet(afterStatusCode: 405))

    let auxiliaryEndpoints: [(String, String, ProbeHTTPMethod, Int)] = [
        ("chatgpt.models", "https://api.openai.com/v1/models", .head, 401),
        ("claude.gateway", "https://api.anthropic.com", .head, 404),
        ("gemini.models", "https://generativelanguage.googleapis.com/v1beta/models", .get, 403),
        ("antigravity.oauth", "https://oauth2.googleapis.com", .head, 404),
        ("antigravity.website", "https://antigravity.google", .head, 200),
    ]
    for (id, url, method, status) in auxiliaryEndpoints {
        let endpoint = try #require(endpoints.first { $0.id == id })
        #expect(endpoint.url.absoluteString == url)
        #expect(endpoint.method == method)
        #expect(endpoint.expectedStatusCodes == [status])
        #expect(endpoint.isAuxiliary)
        #expect(!endpoint.acceptsSameRegistrableDomainRedirects)
    }
}

@Test func antigravityChannelChangesOnlyThePrimaryEndpoint() throws {
    let production = DefaultProbeCatalog.endpoints()
    let daily = DefaultProbeCatalog.endpoints(antigravityChannel: .daily)
    let productionPrimary = try #require(production.first { $0.serviceID == .antigravity && !$0.isAuxiliary })
    let dailyPrimary = try #require(daily.first { $0.serviceID == .antigravity && !$0.isAuxiliary })
    #expect(productionPrimary.url.host() == "cloudcode-pa.googleapis.com")
    #expect(dailyPrimary.url.host() == "daily-cloudcode-pa.googleapis.com")
    #expect(dailyPrimary.id != productionPrimary.id)
    for endpoint in [productionPrimary, dailyPrimary] {
        #expect(endpoint.method == .head)
        #expect(endpoint.expectedStatusCodes == [404])
    }
    #expect(production.filter { $0 != productionPrimary } == daily.filter { $0 != dailyPrimary })
}

@Test(arguments: ProbeOutcomeCategory.allCases)
func outcomeProperties(_ category: ProbeOutcomeCategory) {
    let success: Set<ProbeOutcomeCategory> = [
        .success2xx, .redirect3xx, .authRequired401, .notFound404, .methodNotAllowed405,
        .nonStandardReachable,
    ]
    let failure: Set<ProbeOutcomeCategory> = [
        .serverError5xx, .dnsFailed, .tlsFailed, .tcpFailed, .proxyConnectionFailed,
    ]
    let timeout: Set<ProbeOutcomeCategory> = [.timeout]
    let excluded: Set<ProbeOutcomeCategory> = [
        .localOffline, .systemSleeping, .userCancelled, .routeSwitchCancelled, .rateLimited429,
        .policyBlocked403, .intercepted, .edgeChallenge, .endpointDrift, .redirectAnomaly,
    ]
    let reachable = success.union([
        .policyBlocked403, .rateLimited429, .serverError5xx, .edgeChallenge, .endpointDrift,
        .redirectAnomaly,
    ])
    let alerts = failure.union(timeout).union([
        .rateLimited429, .policyBlocked403, .intercepted, .edgeChallenge, .endpointDrift,
        .redirectAnomaly,
    ])

    #expect(category.countsAsSuccess == success.contains(category))
    #expect(category.countsAsNonTimeoutFailure == failure.contains(category))
    #expect(category.countsAsTimeout == timeout.contains(category))
    #expect(category.isExcludedFromFailureStats == excluded.contains(category))
    #expect(category.countsAsValidCompletedSample == !excluded.contains(category))
    #expect(category.isReachableAtApplicationLayer == reachable.contains(category))
    #expect(category.triggersMenuBarAlert == alerts.contains(category))
    #expect([success, failure, timeout, excluded].filter { $0.contains(category) }.count == 1)
}

@Test(arguments: [
    "203.0.113.9", "2001:db8::1", "[fe80::1%en0]:8080", "::ffff:192.0.2.8",
    "https://alice:synthetic-password@example.test/access?token=synthetic-query",
    "ss://synthetic-secret@example.test:8443", "token = 'synthetic token'", "password=synthetic",
    "Authorization: Bearer synthetic.header.token", "Cookie: id=synthetic; session=synthetic",
    "01234567-89ab-cdef-0123-456789abcdef", "sk-synthetic-test-key",
])
func redactsSensitiveText(_ sensitive: String) {
    let redacted = PrivacySanitizer.redact("prefix \(sensitive)")
    #expect(!redacted.contains(sensitive))
    #expect(redacted.contains("[已脱敏]"))
    #expect(redacted.hasPrefix("prefix"))
}

@Test func redactsAllSensitivePartsWithoutChangingSafeDiagnostics() {
    let raw = "09:17:32 route 192.0.2.1, [2001:db8::2]:443 password=\"fixture secret\""
    #expect(PrivacySanitizer.redact(raw) == "09:17:32 route [已脱敏], [[已脱敏]]:443 [已脱敏]")
    #expect(PrivacySanitizer.redact("gateway.example.test 405") == "gateway.example.test 405")
}

@Test func pathHashIsKeyedStableAndPreservesChainBoundaries() {
    let key = SymmetricKey(data: Data(repeating: 1, count: 32))
    let otherKey = SymmetricKey(data: Data(repeating: 2, count: 32))
    let chain = ["upstream", "exit"]
    let id = PrivacySanitizer.pathID(for: chain, key: key)
    #expect(id.count == 64)
    #expect(id == PrivacySanitizer.pathID(for: chain, key: key))
    #expect(id != PrivacySanitizer.pathID(for: chain, key: otherKey))
    #expect(id != PrivacySanitizer.pathID(for: ["upstrea", "mexit"], key: key))
    #expect(id != PrivacySanitizer.pathID(for: ["exit", "upstream"], key: key))
    #expect(id != PrivacySanitizer.pathID(for: ["other upstream", "exit"], key: key))
}

@Test func routeEpochRoundTripAndUniqueness() throws {
    let id = RouteEpochID()
    let roundTrip = try JSONDecoder().decode(RouteEpochID.self, from: JSONEncoder().encode(id))
    #expect(roundTrip == id)
    #expect(RouteEpochID(rawValue: id.rawValue) == id)
    #expect(Set((0..<128).map { _ in RouteEpochID() }).count == 128)
}

@Test func settingsDefaultsAndRoundTrip() throws {
    let settings = AppSettings()
    #expect(!settings.launchAtLogin)
    #expect(!settings.notificationsEnabled)
    #expect(settings.retentionPolicy == .sevenDays)
    #expect(settings.probeTimeoutSeconds == 8)
    #expect(settings.antigravityChannel == .production)
    #expect(settings.enabledServices == Set(ServiceID.allCases))
    #expect(settings.allowedICMPEntryHost == nil)
    #expect(settings.authorizedICMPEntryHost == nil)
    #expect(try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8)) == settings)
    #expect(try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings)) == settings)
}

@Test func controllerSettingsRequireLoopbackAndNoCredentials() throws {
    var settings = AppSettings(manualControllerURL: URL(string: "https://example.test"))
    #expect(settings.manualControllerURL == nil)
    settings.manualControllerURL = URL(string: "http://localhost:9090")
    #expect(settings.manualControllerURL?.host() == "localhost")
    settings.manualControllerURL = URL(string: "http://user:synthetic@127.0.0.1:9090")
    #expect(settings.manualControllerURL == nil)
    settings.manualControllerURL = URL(string: "http://[::1]:9090")
    #expect(settings.manualControllerURL != nil)
    let injected = Data(#"{"manualControllerURL":"http://127.0.0.1:9090/?token=synthetic"}"#.utf8)
    #expect(try JSONDecoder().decode(AppSettings.self, from: injected).manualControllerURL == nil)
}

@Test func settingsKeepRoutableAddressLiteralsInMemory() throws {
    var settings = AppSettings(manualProxyHost: "203.0.113.9", allowedICMPEntryHost: "2001:db8::1")
    #expect(settings.authorizedICMPEntryHost == nil)
    settings.isICMPEnabled = true
    #expect(settings.authorizedICMPEntryHost == "2001:db8::1")
    let restored = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings))
    #expect(restored.manualProxyHost == nil)
    #expect(restored.allowedICMPEntryHost == nil)
    #expect(restored.authorizedICMPEntryHost == nil)

    settings.manualProxyHost = "192.168.1.2"
    settings.allowedICMPEntryHost = "entry.example.test"
    #expect(try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings)) == settings)
}

@Test func allTimeoutsCountAsTotalRequestFailure() {
    let timestamp = Date(timeIntervalSince1970: 0)
    #expect(!ServiceWindowStats.isSampleStale(timestamp: timestamp, now: timestamp + 300))
    #expect(ServiceWindowStats.isSampleStale(timestamp: timestamp, now: timestamp + 301))

    let stats = ServiceWindowStats(
        serviceID: .claude, endpointID: "claude.messages", routeEpochID: RouteEpochID(),
        pathID: "fixture", windowDescription: "15 min", validSampleCount: 20,
        successSampleCount: 0, nonTimeoutFailureCount: 0, timeoutCount: 20,
        latestCategory: .timeout, scoreState: .sampling(collected: 20, required: 10)
    )
    #expect(stats.requestSuccessRate == 0)
    #expect(stats.requestFailureRate == 1)
    #expect(stats.nonTimeoutErrorRate == 0)
    #expect(stats.timeoutRate == 1)
    #expect(stats.hasAlert)
}


@Test func icmpEntryAddressRejectsLoopbackAndNonUnicastLiterals() {
    #expect(IcmpEntryAddress.normalizedRemoteIPv4("203.0.113.10") == "203.0.113.10")
    #expect(IcmpEntryAddress.normalizedRemoteIPv4(" 198.51.100.7 ") == "198.51.100.7")
    #expect(IcmpEntryAddress.normalizedRemoteIPv4("10.0.0.8") == "10.0.0.8")
    for raw in [
        "127.0.0.1", "127.1.2.3", "localhost", "0.0.0.0", "169.254.1.1", "224.0.0.1",
        "255.255.255.255", "203.0.113", "203.0.113.256", "203.0.113.010", "::1", "",
    ] {
        #expect(IcmpEntryAddress.normalizedRemoteIPv4(raw) == nil, "unexpectedly accepted \(raw)")
    }
}

@Test func icmpProbeModeDefaultsToAutomaticAndRoundTrips() throws {
    let defaults = AppSettings()
    #expect(defaults.icmpProbeMode == .automatic)
    #expect(!defaults.icmpTrustLocalConfig)
    var settings = AppSettings(
        isICMPEnabled: true, allowedICMPEntryHost: "192.168.1.20", icmpProbeMode: .manualAuthorized
    )
    #expect(settings.icmpProbeMode == .manualAuthorized)
    settings.icmpTrustLocalConfig = true
    let restored = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings))
    #expect(restored.icmpProbeMode == .manualAuthorized)
    #expect(restored.icmpTrustLocalConfig)
    #expect(restored.authorizedICMPEntryHost == "192.168.1.20")
    let legacy = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"isICMPEnabled":true}"#.utf8))
    #expect(legacy.icmpProbeMode == .automatic)
    let malformed = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"icmpProbeMode":"bogus"}"#.utf8))
    #expect(malformed.icmpProbeMode == .automatic)
    settings.icmpProbeMode = .automatic
    #expect(try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings)).icmpProbeMode == .automatic)
}
