import CryptoKit
import Foundation
import PrismCore
import Synchronization
import Testing
@testable import PrismApp

private final class ReleaseHTTPFixture: URLProtocol, @unchecked Sendable {
    private static let responses = Mutex<[URL: (status: Int, body: Data)]>([:])

    static func use(_ body: Data?, status: Int = 200, for url: URL) {
        responses.withLock { store in
            if let body { store[url] = (status, body) } else { store.removeValue(forKey: url) }
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url,
              let entry = Self.responses.withLock({ $0[url] }),
              let response = HTTPURLResponse(
                url: url, statusCode: entry.status, httpVersion: "HTTP/1.1",
                headerFields: ["Content-Length": String(entry.body.count)]
              )
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.resourceUnavailable))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: entry.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Test func updateServiceReturnsNoReleaseFor404() async throws {
    let repository = try #require(PrismUpdateRepository("example/NoPrismRelease"))
    let service = PrismUpdateService(makeSessionConfiguration: {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ReleaseHTTPFixture.self]
        return configuration
    })
    ReleaseHTTPFixture.use(Data(), status: 404, for: repository.latestReleaseURL)
    defer { ReleaseHTTPFixture.use(nil, for: repository.latestReleaseURL) }
    #expect(try await service.latestRelease(in: repository, using: .systemObservation) == nil)
}

@Test func adHocSignedAppIsMarkedManualGitHubDownloadOnly() throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appending(path: UUID().uuidString)
    try files.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? files.removeItem(at: root) }

    let app = try createAdHocSignedApp(in: root, version: "1.2.0")
    let trust = PrismUpdateService.evaluateRunningAppTrust(bundleURL: app)
    #expect(trust == .manualGitHubDownloadOnly(reason: .adHocOrUnsignedBuild))
    #expect(!trust.allowsAutomaticInstall)

    let unpackaged = PrismUpdateService.evaluateRunningAppTrust(bundleURL: root)
    #expect(unpackaged == .manualGitHubDownloadOnly(reason: .unpackagedBuild))

    let inspection = try #require(PrismCodeSignatureInspector.inspect(bundleURL: app, checkGatekeeper: false))
    #expect(inspection.isStrictlyValid)
    #expect(inspection.isAdHoc)
    #expect(!inspection.isDeveloperIDApplication)
    #expect(inspection.teamID == nil)
    #expect(inspection.bundleIdentifier == "com.jqbuilds.Prism")
    #expect(inspection.shortVersion == PrismSemanticVersion("1.2.0"))
}

@Test func updateServiceChecksLatestReleaseAndRejectsAdHocAndBadChecksumArchives() async throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appending(path: UUID().uuidString)
    try files.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? files.removeItem(at: root) }
    let app = try createAdHocSignedApp(in: root, version: "1.3.0")
    let zip = root.appending(path: "Prism-1.3.0-macOS-arm64.zip")
    try runFixtureCommand("/usr/bin/ditto", ["-c", "-k", "--keepParent", "--norsrc", app.path, zip.path])
    let zipData = try Data(contentsOf: zip)
    let hash = SHA256.hash(data: zipData).map { String(format: "%02x", $0) }.joined()

    let repository = try #require(PrismUpdateRepository("JQBuilds/Prism"))
    let base = try #require(URL(string: "https://github.com/JQBuilds/Prism/releases"))
    let zipURL = base.appending(path: "download/v1.3.0/Prism-1.3.0-macOS-arm64.zip")
    let dmgURL = base.appending(path: "download/v1.3.0/Prism-1.3.0-macOS-arm64.dmg")
    let checksumURL = base.appending(path: "download/v1.3.0/SHA256SUMS.txt")
    let json = """
    {"tag_name":"v1.3.0","name":"Prism 1.3.0","draft":false,"prerelease":false,
     "html_url":"\(base.absoluteString)/tag/v1.3.0",
     "assets":[
       {"name":"Prism-1.3.0-macOS-arm64.zip","size":\(zipData.count),"browser_download_url":"\(zipURL.absoluteString)"},
       {"name":"Prism-1.3.0-macOS-arm64.dmg","size":2048,"browser_download_url":"\(dmgURL.absoluteString)"},
       {"name":"SHA256SUMS.txt","browser_download_url":"\(checksumURL.absoluteString)"}
     ]}
    """
    ReleaseHTTPFixture.use(Data(json.utf8), for: repository.latestReleaseURL)
    ReleaseHTTPFixture.use(zipData, for: zipURL)
    ReleaseHTTPFixture.use(Data("\(hash)  Prism-1.3.0-macOS-arm64.zip\n".utf8), for: checksumURL)
    defer {
        for url in [repository.latestReleaseURL, zipURL, checksumURL] { ReleaseHTTPFixture.use(nil, for: url) }
    }

    let service = PrismUpdateService(
        makeSessionConfiguration: {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [ReleaseHTTPFixture.self]
            return configuration
        }
    )

    let release = try #require(try await service.latestRelease(in: repository, using: .systemObservation))
    #expect(release.tagName == "v1.3.0")
    #expect(release.zipAssetName == "Prism-1.3.0-macOS-arm64.zip")
    #expect(release.dmgAssetName == "Prism-1.3.0-macOS-arm64.dmg")

    let current = try #require(PrismSemanticVersion("1.2.0"))

    // 1. Running app is ad-hoc signed -> refuses automatic install immediately, returns manual GitHub download.
    let adHocOutcome = try await service.verifyReleaseArchive(
        release,
        currentVersion: current,
        runningAppTrust: .manualGitHubDownloadOnly(reason: .adHocOrUnsignedBuild),
        using: .systemObservation
    )
    #expect(adHocOutcome == .manualDownloadOnly(.developerIDSigningRequired(.adHocOrUnsignedBuild)))

    // 2. Even if running app were Developer ID signed, an ad-hoc signed candidate archive MUST be rejected.
    let progress = Mutex<[Double?]>([])
    await #expect(throws: PrismUpdateService.Failure.invalidSignature) {
        try await service.verifyReleaseArchive(
            release,
            currentVersion: current,
            runningAppTrust: .developerIDSigned(teamID: "TEAM123456"),
            using: .systemObservation,
            onProgress: { value in progress.withLock { $0.append(value) } }
        )
    }
    #expect(progress.withLock { $0.contains(1) })

    // 3. Corrupted ZIP fails SHA-256 verification before unpacking.
    ReleaseHTTPFixture.use(Data("tampered archive".utf8), for: zipURL)
    await #expect(throws: PrismUpdateService.Failure.checksum) {
        try await service.verifyReleaseArchive(
            release,
            currentVersion: current,
            runningAppTrust: .developerIDSigned(teamID: "TEAM123456"),
            using: .systemObservation
        )
    }

    // 4. HTTP 503 remains a structured service failure.
    ReleaseHTTPFixture.use(Data(), status: 503, for: repository.latestReleaseURL)
    await #expect(throws: PrismUpdateService.Failure.response(503)) {
        try await service.latestRelease(in: repository, using: .systemObservation)
    }
}

private func createAdHocSignedApp(in directory: URL, version: String) throws -> URL {
    let app = directory.appending(path: "Prism.app")
    let macOS = app.appending(path: "Contents/MacOS")
    try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
    try FileManager.default.copyItem(
        at: URL(fileURLWithPath: "/usr/bin/true"), to: macOS.appending(path: "Prism")
    )
    let values = [
        "CFBundleIdentifier": "com.jqbuilds.Prism",
        "CFBundleExecutable": "Prism",
        "CFBundlePackageType": "APPL",
        "CFBundleShortVersionString": version,
        "CFBundleVersion": "5",
    ]
    let plist = try PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0)
    try plist.write(to: app.appending(path: "Contents/Info.plist"))
    try runFixtureCommand("/usr/bin/codesign", ["--force", "--sign", "-", app.path])
    return app
}

private func runFixtureCommand(_ executable: String, _ arguments: [String], expectedStatus: Int32 = 0) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    try process.run()
    process.waitUntilExit()
    try #require(process.terminationStatus == expectedStatus)
}
