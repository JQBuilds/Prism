import Foundation
import PrismCore
import PrismStorage
import Testing

// MARK: - Fixtures

private func makeSample(
    service: ServiceID = .chatgpt,
    endpoint: String = "chatgpt.website",
    epoch: RouteEpochID = RouteEpochID(),
    category: ProbeOutcomeCategory = .success2xx,
    latencyMs: Double? = 500,
    at timestamp: Date,
    pathID: String = "hashed-path",
    failureReason: String? = nil,
    displayNodeName: String? = "secret-node-name"
) -> ProbeSample {
    ProbeSample(
        timestamp: timestamp,
        serviceID: service,
        endpointID: endpoint,
        endpointRole: .website,
        routeEpochID: epoch,
        pathID: pathID,
        displayNodeName: displayNodeName,
        evidenceLevel: .verifiedConnection,
        httpStatusCode: category.countsAsSuccess ? 200 : nil,
        category: category,
        timing: ProbeTimingBreakdown(
            totalDurationMs: latencyMs,
            dnsMs: 10,
            dnsOrigin: .directMeasured,
            tcpMs: 20,
            tcpOrigin: .localProxyHopOnly,
            tlsMs: 30,
            tlsOrigin: .directMeasured,
            ttfbMs: latencyMs,
            isConnectionReused: false
        ),
        connectionMode: .freshConnection,
        failureReasonSummary: failureReason
    )
}

private func makeTempDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("PrismStorageTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func permissions(at url: URL) throws -> Int {
    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
    return (attributes[.posixPermissions] as? NSNumber)?.intValue ?? -1
}

// MARK: - LocalHistoryStore

@Test func historyStorePersistsSanitizedProjectionAndQueriesByScope() async throws {
    let directory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try LocalHistoryStore(directoryURL: directory)
    let now = Date()
    let epoch = RouteEpochID()
    let otherEpoch = RouteEpochID()

    for index in 0..<3 {
        try await store.append(makeSample(
            epoch: epoch, at: now.addingTimeInterval(Double(index) * 10)
        ))
    }
    for index in 0..<2 {
        try await store.append(makeSample(
            service: .claude, endpoint: "claude.messages", epoch: epoch,
            latencyMs: 700, at: now.addingTimeInterval(Double(index) * 10 + 1)
        ))
    }
    try await store.append(makeSample(
        endpoint: "chatgpt.models", epoch: epoch, latencyMs: 900,
        at: now.addingTimeInterval(30)
    ))
    try await store.append(makeSample(
        epoch: otherEpoch, latencyMs: 1_000,
        at: now.addingTimeInterval(31)
    ))
    try await store.append(makeSample(
        epoch: epoch, category: .serverError5xx, latencyMs: nil,
        at: now.addingTimeInterval(32), pathID: "203.0.113.9",
        failureReason: "token=sk-synthetic-secret 203.0.113.9"
    ))

    let fullRange = now.addingTimeInterval(-300)...now.addingTimeInterval(300)
    let chatgpt = try await store.samples(
        for: .chatgpt, endpointID: nil, routeEpochID: nil, in: fullRange
    )
    #expect(chatgpt.count == 6)
    #expect(chatgpt.allSatisfy { $0.displayNodeName == nil })
    #expect(chatgpt.allSatisfy { $0.serviceID == .chatgpt })

    let websiteOnly = try await store.samples(
        for: .chatgpt, endpointID: "chatgpt.website", routeEpochID: epoch, in: fullRange
    )
    #expect(websiteOnly.count == 4)
    #expect(websiteOnly.allSatisfy { $0.endpointID == "chatgpt.website" })

    let otherEpochSamples = try await store.samples(
        for: .chatgpt, endpointID: nil, routeEpochID: otherEpoch, in: fullRange
    )
    #expect(otherEpochSamples.count == 1)

    let narrow = try await store.samples(
        for: .chatgpt, endpointID: nil, routeEpochID: nil,
        in: now.addingTimeInterval(28)...now.addingTimeInterval(33)
    )
    #expect(narrow.count == 3)

    let failure = try #require(chatgpt.first { $0.category == .serverError5xx })
    #expect(failure.pathID == "[已脱敏]")
    #expect(failure.failureReasonSummary?.contains("sk-synthetic-secret") != true)
    #expect(failure.failureReasonSummary?.contains("203.0.113.9") != true)
    #expect(failure.timing.totalDurationMs == nil)
    #expect(failure.timing.dnsOrigin == .directMeasured)
    #expect(failure.timing.tcpOrigin == .localProxyHopOnly)
    #expect(failure.timing.tlsOrigin == .directMeasured)

    let directoryPermissions = try permissions(at: directory)
    let databasePermissions = try permissions(at: store.databaseURL)
    #expect(directoryPermissions == 0o700)
    #expect(databasePermissions == 0o600)

    // The display node name must never reach the database bytes.
    for path in [store.databaseURL.path, store.databaseURL.path + "-wal"] {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { continue }
        let text = String(decoding: data, as: UTF8.self)
        #expect(!text.contains("secret-node-name"))
    }
}

@Test func historyStoreAppliesTwentyFourHourRetention() async throws {
    let directory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try LocalHistoryStore(directoryURL: directory)
    let now = Date()
    let epoch = RouteEpochID()

    try await store.append(makeSample(
        epoch: epoch, at: now.addingTimeInterval(-2 * 86_400)
    ))
    try await store.append(makeSample(
        epoch: epoch, at: now.addingTimeInterval(-3_600)
    ))
    try await store.applyRetention(.twentyFourHours, now: now)

    let remaining = try await store.samples(
        for: .chatgpt, endpointID: nil, routeEpochID: nil,
        in: now.addingTimeInterval(-10 * 86_400)...now.addingTimeInterval(60)
    )
    #expect(remaining.count == 1)
    #expect(abs(remaining[0].timestamp.timeIntervalSince(now.addingTimeInterval(-3_600))) < 1)

    let aggregates = try await store.aggregates(
        for: .chatgpt, in: now.addingTimeInterval(-10 * 86_400)...now.addingTimeInterval(60)
    )
    #expect(aggregates.isEmpty)
}

@Test func historyStoreDownsamplesOlderDetailsAndPreservesPeakAndFailures() async throws {
    let directory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try LocalHistoryStore(directoryURL: directory)
    let now = Date()
    let epoch = RouteEpochID()
    let old = now.addingTimeInterval(-3 * 86_400)
    let bucketStart = (old.timeIntervalSince1970 / 300).rounded(.down) * 300

    let latencies: [Double] = [100, 200, 300, 400, 500]
    for (index, latency) in latencies.enumerated() {
        try await store.append(makeSample(
            epoch: epoch, latencyMs: latency,
            at: Date(timeIntervalSince1970: bucketStart + Double(index + 1))
        ))
    }
    try await store.append(makeSample(
        epoch: epoch, category: .serverError5xx, latencyMs: nil,
        at: Date(timeIntervalSince1970: bucketStart + 6)
    ))
    try await store.append(makeSample(
        epoch: epoch, category: .timeout, latencyMs: nil,
        at: Date(timeIntervalSince1970: bucketStart + 7)
    ))
    try await store.append(makeSample(
        epoch: epoch, latencyMs: 150, at: now.addingTimeInterval(-3_600)
    ))

    try await store.applyRetention(.sevenDays, now: now)

    let oldDetails = try await store.samples(
        for: .chatgpt, endpointID: nil, routeEpochID: nil,
        in: Date(timeIntervalSince1970: bucketStart)...Date(timeIntervalSince1970: bucketStart + 300)
    )
    #expect(oldDetails.isEmpty)

    let recent = try await store.samples(
        for: .chatgpt, endpointID: nil, routeEpochID: nil,
        in: now.addingTimeInterval(-7_200)...now.addingTimeInterval(60)
    )
    #expect(recent.count == 1)

    let aggregates = try await store.aggregates(
        for: .chatgpt, endpointID: nil, routeEpochID: epoch,
        in: Date(timeIntervalSince1970: bucketStart)...Date(timeIntervalSince1970: bucketStart + 300)
    )
    let bucket = try #require(aggregates.first)
    #expect(aggregates.count == 1)
    #expect(bucket.bucketStart == Date(timeIntervalSince1970: bucketStart))
    #expect(bucket.sampleCount == 7)
    #expect(bucket.successCount == 5)
    #expect(bucket.failureCount == 1)
    #expect(bucket.timeoutCount == 1)
    #expect(bucket.minLatencyMs == 100)
    #expect(bucket.maxLatencyMs == 500)
    #expect(bucket.p50LatencyMs == 300)
    #expect(abs((bucket.p95LatencyMs ?? 0) - 480) < 1e-6)
}

@Test func historyStoreDisabledModeWritesNothingAndClearRemovesHistory() async throws {
    let directory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try LocalHistoryStore(directoryURL: directory)
    let now = Date()
    let epoch = RouteEpochID()

    try await store.append(makeSample(epoch: epoch, at: now))
    try await store.applyRetention(.disabled, now: now)

    let range = now.addingTimeInterval(-3_600)...now.addingTimeInterval(60)
    let afterDisable = try await store.samples(
        for: .chatgpt, endpointID: nil, routeEpochID: nil, in: range
    )
    let aggregatesAfterDisable = try await store.aggregates(for: .chatgpt, in: range)
    #expect(afterDisable.isEmpty)
    #expect(aggregatesAfterDisable.isEmpty)

    // Disabled mode must keep rejecting writes until explicitly re-enabled.
    try await store.append(makeSample(epoch: epoch, at: now))
    let stillDisabled = try await store.samples(
        for: .chatgpt, endpointID: nil, routeEpochID: nil, in: range
    )
    #expect(stillDisabled.isEmpty)

    try await store.applyRetention(.sevenDays, now: now)
    try await store.append(makeSample(epoch: epoch, at: now))
    let afterReenable = try await store.samples(
        for: .chatgpt, endpointID: nil, routeEpochID: nil, in: range
    )
    #expect(afterReenable.count == 1)

    try await store.clear()
    let afterClear = try await store.samples(
        for: .chatgpt, endpointID: nil, routeEpochID: nil, in: range
    )
    let aggregatesAfterClear = try await store.aggregates(for: .chatgpt, in: range)
    #expect(afterClear.isEmpty)
    #expect(aggregatesAfterClear.isEmpty)
}

// MARK: - SettingsStore

@Test func settingsStorePersistsAndRestoresDefaultsInIsolatedSuite() throws {
    let suite = "PrismStorageTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let store = SettingsStore(suiteName: suite)
    #expect(store.load() == AppSettings())

    var settings = AppSettings()
    settings.launchAtLogin = true
    settings.retentionPolicy = .thirtyDays
    settings.menuBarDisplayMode = .latencyOnly
    settings.enabledServices = [.chatgpt, .claude]
    settings.notificationsEnabled = true
    settings.antigravityChannel = .daily
    settings.manualProxyHost = "192.168.1.20"
    settings.manualProxyPort = 7890
    try store.save(settings)

    let reloaded = SettingsStore(suiteName: suite)
    #expect(reloaded.load() == settings)
    #expect(reloaded.storedData != nil)

    let forbidden = ["secret", "token", "password", "credential", "keychain"]
    for key in reloaded.allKeys.map({ $0.lowercased() }) {
        #expect(!forbidden.contains { key.contains($0) }, "\(key)")
    }

    let restored = store.resetToDefaults()
    #expect(restored == AppSettings())
    #expect(store.storedData == nil)
    #expect(store.load() == AppSettings())
}

// MARK: - Keychain test double

@Test func inMemoryKeychainStoreRoundTripsSecrets() async throws {
    let store = InMemoryKeychainSecretStore()
    #expect(KeychainSecretStore.service == "com.jqbuilds.Prism.controller")

    let initiallyEmpty = try await store.readSecret(for: "controller")
    #expect(initiallyEmpty == nil)
    try await store.storeSecret(Data("first".utf8), for: "controller")
    let first = try await store.readSecret(for: "controller")
    #expect(first == Data("first".utf8))
    try await store.storeSecret(Data("second".utf8), for: "controller")
    let second = try await store.readSecret(for: "controller")
    #expect(second == Data("second".utf8))
    try await store.deleteSecret(for: "controller")
    let deleted = try await store.readSecret(for: "controller")
    #expect(deleted == nil)
    try await store.deleteSecret(for: "controller")
}

// MARK: - Sanitized diagnostics exporter

@Test func diagnosticsExporterRedactsSecretsPublicIPsAndNodeNames() throws {
    let epoch = RouteEpochID()
    let now = Date()
    var settings = AppSettings()
    settings.manualProxyHost = "203.0.113.9"
    settings.isICMPEnabled = true
    settings.allowedICMPEntryHost = "203.0.113.9"
    settings.icmpProbeMode = .manualAuthorized
    settings.icmpTrustLocalConfig = true

    let proxy = ProxySnapshot(
        capturedAt: now,
        sourceKind: .mihomoUnixSocket,
        controllerVersion: "1.2.3",
        mode: .rule,
        mixedPort: 7890,
        isControllerReachable: true,
        isProxyPortConfigured: true,
        primaryDisplayNode: "secret-node-name",
        isMultiNodeSplit: false,
        serviceRoutes: [:],
        statusSummary: "token=sk-synthetic-secret 203.0.113.9 password=hunter2"
    )
    let window = ServiceWindowStats(
        serviceID: .chatgpt,
        endpointID: "chatgpt.website",
        routeEpochID: epoch,
        pathID: "203.0.113.9",
        windowDescription: "fixture",
        validSampleCount: 20,
        successSampleCount: 18,
        nonTimeoutFailureCount: 2,
        timeoutCount: 0,
        latestLatencyMs: 480,
        meanLatencyMs: 500,
        p50LatencyMs: 500,
        p95LatencyMs: 900,
        minLatencyMs: 300,
        maxLatencyMs: 900,
        jitterMs: 20,
        adjacentPairCount: 10,
        consecutiveFailureCount: 0,
        maxBurstFailureStreak: 1,
        lastSuccessAt: now,
        latestCategory: .success2xx,
        latestFailureReason: "Authorization: Bearer synthetic-token 203.0.113.9",
        scoreState: .scored(
            score: 90, grade: .excellent,
            breakdown: ScoreBreakdown(
                c1NonTimeoutSuccess: 90, c2P95Latency: 100, c3Jitter: 90,
                c4BurstStreak: 100, c5Timeout: 100, rawWeightedScore: 92,
                reliabilityCapApplied: false, unavailabilityRate: 0.1
            ),
            lowP95Confidence: false
        ),
        isRateLimited: false,
        isStale: false
    )
    let sample = makeSample(
        epoch: epoch, latencyMs: 480, at: now,
        pathID: "203.0.113.9",
        failureReason: "password=hunter2 203.0.113.9",
        displayNodeName: "secret-node-name"
    )
    let exporter = SanitizedDiagnosticsExporter()
    let arguments = (
        settings: settings, proxy: proxy, windows: [window],
        samples: [sample], diagnostics: [
            DiagnosticFinding(
                code: "fixture", severity: .warning,
                title: "fixture", detail: "token=sk-synthetic-secret 203.0.113.9",
                affectedServices: [.chatgpt],
                evidenceSummary: "password=hunter2"
            ),
        ]
    )

    let json = exporter.export(
        format: .json,
        appVersion: "1.0.0",
        systemVersion: "macOS 27.0",
        settings: arguments.settings,
        proxy: arguments.proxy,
        windows: arguments.windows,
        diagnostics: arguments.diagnostics,
        recentSamples: arguments.samples,
        now: now
    )
    let markdown = exporter.export(
        format: .markdown,
        appVersion: "1.0.0",
        systemVersion: "macOS 27.0",
        settings: arguments.settings,
        proxy: arguments.proxy,
        windows: arguments.windows,
        diagnostics: arguments.diagnostics,
        recentSamples: arguments.samples,
        now: now
    )

    let secrets = [
        "203.0.113.9", "2001:db8", "sk-synthetic-secret", "hunter2",
        "secret-node-name", "Bearer synthetic-token",
    ]
    for secret in secrets {
        #expect(!json.contains(secret), "json leaked \(secret)")
        #expect(!markdown.contains(secret), "markdown leaked \(secret)")
    }
    #expect(json.contains("Prism") || json.contains("appVersion"))
    #expect(json.contains("[已脱敏]"))
    #expect(markdown.contains("# Prism 诊断报告"))
    #expect(markdown.contains("[已脱敏]"))
    let parsed = try JSONSerialization.jsonObject(with: Data(json.utf8))
    #expect(parsed is [String: Any])
    #expect(!json.contains("\"token\""))
    #expect(!json.contains("manualProxyHost"))
    #expect(!json.contains("manualControllerURL"))
    #expect(json.contains("\"icmpProbeMode\" : \"manualAuthorized\""))
    #expect(json.contains("\"icmpEntryAuthorized\" : true"))
    #expect(json.contains("\"icmpTrustLocalConfig\" : true"))
    #expect(markdown.contains("manualAuthorized"))
    #expect(markdown.contains("本机可信配置授权：是"))
}

@Test func diagnosticsExporterIncludesStatisticsAndDiagnosisSections() throws {
    let window = ServiceWindowStats(
        serviceID: .claude,
        endpointID: "claude.messages",
        routeEpochID: RouteEpochID(),
        pathID: "hashed-path",
        windowDescription: "最近 20 个样本",
        validSampleCount: 20,
        successSampleCount: 18,
        nonTimeoutFailureCount: 2,
        timeoutCount: 0,
        latestLatencyMs: 320,
        meanLatencyMs: 340,
        p50LatencyMs: 330,
        p95LatencyMs: 500,
        minLatencyMs: 280,
        maxLatencyMs: 520,
        jitterMs: 12,
        adjacentPairCount: 10,
        consecutiveFailureCount: 0,
        maxBurstFailureStreak: 1,
        lastSuccessAt: Date(),
        latestCategory: .success2xx,
        scoreState: .scored(
            score: 88, grade: .good,
            breakdown: ScoreBreakdown(
                c1NonTimeoutSuccess: 90, c2P95Latency: 100, c3Jitter: 88,
                c4BurstStreak: 100, c5Timeout: 100, rawWeightedScore: 92,
                reliabilityCapApplied: false, unavailabilityRate: 0.1
            ),
            lowP95Confidence: false
        )
    )
    let exporter = SanitizedDiagnosticsExporter()
    let json = exporter.export(
        format: .json, appVersion: "1.0.0", systemVersion: "macOS 27.0",
        settings: AppSettings(), proxy: nil, windows: [window],
        diagnostics: [
            DiagnosticFinding(
                code: "serviceServerError", severity: .warning,
                title: "Claude 服务端返回 5xx",
                detail: "网络可达但服务端异常。",
                affectedServices: [.claude], evidenceSummary: "failure=2"
            ),
        ],
        recentSamples: []
    )
    let markdown = exporter.export(
        format: .markdown, appVersion: "1.0.0", systemVersion: "macOS 27.0",
        settings: AppSettings(), proxy: nil, windows: [window],
        diagnostics: [
            DiagnosticFinding(
                code: "serviceServerError", severity: .warning,
                title: "Claude 服务端返回 5xx",
                detail: "网络可达但服务端异常。",
                affectedServices: [.claude], evidenceSummary: "failure=2"
            ),
        ],
        recentSamples: []
    )
    #expect(json.contains("\"services\""))
    #expect(json.contains("\"findings\""))
    #expect(json.contains("\"requestFailureRate\""))
    #expect(markdown.contains("## 服务统计"))
    #expect(markdown.contains("## 诊断结论"))
    #expect(markdown.contains("claude"))
    #expect(markdown.contains("88 分"))
}

// MARK: - P1-1 / P2-2 / P3-3 regressions

@Test func settingsStoreDefaultsToStandardDefaultsAndRejectsItsOwnBundleDomain() throws {
    let standardStore = SettingsStore()
    #expect(standardStore.resolvedSuiteName == nil)

    // The app's own bundle identifier (and the legacy default suite constant)
    // must never reach UserDefaults(suiteName:). Foundation rejects that domain
    // for a packaged app, and retaining it would let removePersistentDomain wipe
    // the whole standard preference domain.
    #expect(SettingsStore(suiteName: SettingsStore.defaultSuiteName).resolvedSuiteName == nil)
    if let bundleIdentifier = Bundle.main.bundleIdentifier {
        #expect(SettingsStore(suiteName: bundleIdentifier).resolvedSuiteName == nil)
    }
    #expect(SettingsStore(suiteName: "").resolvedSuiteName == nil)
    #expect(SettingsStore(suiteName: "   ").resolvedSuiteName == nil)

    let suite = "PrismStorageTests.\(UUID().uuidString)"
    let injected = SettingsStore(suiteName: suite)
    defer { injected.removePersistentDomain() }
    #expect(injected.resolvedSuiteName == suite)
}

@Test func settingsStoreDefaultInstancePersistsToStandardDomain() throws {
    let defaults = UserDefaults.standard
    let backup = defaults.data(forKey: SettingsStore.settingsKey)
    defer {
        if let backup {
            defaults.set(backup, forKey: SettingsStore.settingsKey)
        } else {
            defaults.removeObject(forKey: SettingsStore.settingsKey)
        }
    }

    var settings = AppSettings()
    settings.menuBarDisplayMode = .iconAndClaude
    settings.notificationsEnabled = true
    settings.notifyOnRateLimit = true

    let store = SettingsStore()
    try store.save(settings)
    #expect(SettingsStore().load() == settings)
    #expect(SettingsStore(suiteName: SettingsStore.defaultSuiteName).load() == settings)

    store.removePersistentDomain()
    #expect(store.storedData == nil)
    #expect(SettingsStore().storedData == nil)
}

@Test func settingsStoreStandardPathOnlyRemovesItsOwnKey() throws {
    let suite = "PrismStorageTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set("keep-me", forKey: "unrelated.app.preference")

    let store = SettingsStore(defaults: defaults)
    try store.save(AppSettings())
    #expect(store.storedData != nil)

    // Bound to a standard-style domain: only prism.settings.v1 may be removed.
    store.removePersistentDomain()
    #expect(store.storedData == nil)
    #expect(defaults.string(forKey: "unrelated.app.preference") == "keep-me")
}

@Test func historyStoreDownsampleAlignsBucketBoundaryAcrossRetentionRuns() async throws {
    let directory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try LocalHistoryStore(directoryURL: directory)
    let epoch = RouteEpochID()

    // 1_800_000_000 is exactly divisible by the 300 s bucket width. The first
    // retention run's 24 h cutoff therefore lands 150 s into this bucket.
    let bucketStartSeconds = 1_800_000_000.0
    let bucketStart = Date(timeIntervalSince1970: bucketStartSeconds)
    let now = Date(timeIntervalSince1970: bucketStartSeconds + 86_400 + 150)

    try await store.append(makeSample(
        epoch: epoch, latencyMs: 110, at: bucketStart.addingTimeInterval(-240)
    ))
    let firstHalf = [(10.0, 200.0), (100.0, 300.0)]
    for (offset, latency) in firstHalf {
        try await store.append(makeSample(
            epoch: epoch, latencyMs: latency, at: bucketStart.addingTimeInterval(offset)
        ))
    }
    let secondHalf = [(200.0, 400.0), (290.0, 500.0)]
    for (offset, latency) in secondHalf {
        try await store.append(makeSample(
            epoch: epoch, latencyMs: latency, at: bucketStart.addingTimeInterval(offset)
        ))
    }

    try await store.applyRetention(.sevenDays, now: now)
    // A bucket straddling the 24 h boundary must stay raw, not become a partial
    // aggregate.
    let afterFirstRun = try await store.aggregates(
        for: .chatgpt, endpointID: nil, routeEpochID: epoch,
        in: bucketStart.addingTimeInterval(-600)...Date(timeIntervalSince1970: bucketStartSeconds + 900)
    )
    #expect(afterFirstRun.contains { $0.bucketStart == bucketStart } == false)

    // The next run sees the whole bucket as old enough and aggregates it once.
    try await store.applyRetention(.sevenDays, now: now.addingTimeInterval(300))
    let aggregates = try await store.aggregates(
        for: .chatgpt, endpointID: nil, routeEpochID: epoch,
        in: bucketStart.addingTimeInterval(-600)...Date(timeIntervalSince1970: bucketStartSeconds + 900)
    )
    let bucket = try #require(aggregates.first { $0.bucketStart == bucketStart })
    #expect(bucket.sampleCount == 4)
    #expect(bucket.successCount == 4)
    #expect(bucket.minLatencyMs == 200)
    #expect(bucket.maxLatencyMs == 500)
    #expect(aggregates.map(\.sampleCount).reduce(0, +) == 5)
}

@Test func historyStoreDownsampleExcludesFailureLatencyFromPercentiles() async throws {
    let directory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try LocalHistoryStore(directoryURL: directory)
    let epoch = RouteEpochID()

    let bucketStartSeconds = 1_800_000_000.0
    let bucketStart = Date(timeIntervalSince1970: bucketStartSeconds)
    let now = Date(timeIntervalSince1970: bucketStartSeconds + 86_400 + 600)

    try await store.append(makeSample(
        epoch: epoch, latencyMs: 120, at: bucketStart.addingTimeInterval(10)
    ))
    // A 5xx duration can be dominated by error handling; it must not enter the
    // aggregate latency percentiles (only successful completions may).
    try await store.append(makeSample(
        epoch: epoch, category: .serverError5xx, latencyMs: 900,
        at: bucketStart.addingTimeInterval(20)
    ))
    try await store.append(makeSample(
        epoch: epoch, category: .timeout, latencyMs: nil,
        at: bucketStart.addingTimeInterval(30)
    ))
    try await store.append(makeSample(
        epoch: epoch, latencyMs: 180, at: bucketStart.addingTimeInterval(40)
    ))

    try await store.applyRetention(.sevenDays, now: now)

    let aggregates = try await store.aggregates(
        for: .chatgpt, endpointID: nil, routeEpochID: epoch,
        in: bucketStart...bucketStart.addingTimeInterval(300)
    )
    let bucket = try #require(aggregates.first)
    #expect(bucket.sampleCount == 4)
    #expect(bucket.successCount == 2)
    #expect(bucket.failureCount == 1)
    #expect(bucket.timeoutCount == 1)
    #expect(bucket.minLatencyMs == 120)
    #expect(bucket.maxLatencyMs == 180)
    #expect(bucket.p50LatencyMs == 150)
    #expect(abs((bucket.p95LatencyMs ?? 0) - 177) < 1e-6)
}
