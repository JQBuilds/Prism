import Foundation
import PrismCore
import Testing

@Test func semanticVersionsUseNumericAndPrereleasePrecedence() throws {
    func version(_ raw: String) throws -> PrismSemanticVersion { try #require(PrismSemanticVersion(raw)) }

    #expect(try version("1.1.1") < version("1.2.0"))
    #expect(try version("v1.2.0") > version("1.2.0-beta.1"))
    #expect(try version("1.10.0") > version("1.2.0"))
    #expect(try version("v1.2.0") == version("1.2.0"))
    #expect(try version("1.2.0-beta.10") > version("1.2.0-beta.2"))
    #expect(try version("1.2.0-beta.2") < version("1.2.0-beta.rc"))
    #expect(try version("1.2.0-beta") < version("1.2.0-beta.2"))
    for raw in ["", "1.2", "1.2.0-", "01.2.0", "1.2.0-beta.01", "1.2.0-beta..2", "1.2.0\n"] {
        #expect(PrismSemanticVersion(raw) == nil)
    }
}

@Test func updateRepositoryDefaultsToJQBuildsPrismAndRequiresTwoSafePathComponents() throws {
    #expect(PrismUpdateRepository.defaultSlug == "JQBuilds/Prism")
    let defaultRepo = try #require(PrismUpdateRepository(PrismUpdateRepository.defaultSlug))
    #expect(defaultRepo.latestReleaseURL.absoluteString == "https://api.github.com/repos/JQBuilds/Prism/releases/latest")

    let repository = try #require(PrismUpdateRepository("JQBuilds/Prism.test-2_0"))
    #expect(repository.slug == "JQBuilds/Prism.test-2_0")
    #expect(repository.latestReleaseURL.absoluteString == "https://api.github.com/repos/JQBuilds/Prism.test-2_0/releases/latest")
    for raw in ["", "Prism", "JQ Builds/Prism", "JQBuilds/..", "JQBuilds/P..rism", "./Prism",
                "https://github.com/JQBuilds/Prism", "JQBuilds/Prism/", "JQBuilds/%2E", "JQBuilds/Prism\n"] {
        #expect(PrismUpdateRepository(raw) == nil)
    }
}

private func releaseJSON(draft: Bool = false, prerelease: Bool = false, canonicalZip: Bool = true) -> Data {
    let zipAsset = canonicalZip ? """
        {"name":"Prism-macOS.zip","size":123456,"browser_download_url":"https://github.com/example/Prism/releases/download/v1.2.0/Prism-macOS.zip"},
        """ : ""
    return Data("""
    {
      "tag_name":"v1.2.0","name":"Prism 1.2","body":"\(String(repeating: "x", count: 1300))",
      "draft":\(draft),"prerelease":\(prerelease),"published_at":"2026-12-14T10:00:00Z",
      "html_url":"https://github.com/example/Prism/releases/tag/v1.2.0",
      "assets":[
        {"name":"alternate.zip","size":50,"browser_download_url":"https://github.com/example/Prism/releases/download/v1.2.0/alternate.zip"},
        \(zipAsset)
        {"name":"Prism-1.2.0-macOS-arm64.dmg","size":234567,"browser_download_url":"https://objects.githubusercontent.com/disk"},
        {"name":"SHA256SUMS.txt","size":186,"browser_download_url":"https://release-assets.githubusercontent.com/checksums"},
        {"name":"unsafe.zip","size":42,"browser_download_url":"https://updates.example.com/unsafe.zip"}
      ]
    }
    """.utf8)
}

@Test func latestStableReleaseFindsValidatedAssets() throws {
    let parsed = try PrismGitHubReleaseParser.parse(releaseJSON())
    let release = try #require(parsed)
    #expect(release.title == "Prism 1.2")
    #expect(release.version == PrismSemanticVersion("1.2.0"))
    #expect(release.publishedAt != nil)
    #expect(release.notesSummary.count == 1200)
    #expect(release.zipAssetName == "Prism-macOS.zip")
    #expect(release.zipAssetSizeBytes == 123456)
    #expect(release.zipAssetURL?.lastPathComponent == "Prism-macOS.zip")
    #expect(release.dmgAssetURL?.lastPathComponent == "disk")
    #expect(release.checksumsURL?.lastPathComponent == "checksums")
    #expect(try PrismGitHubReleaseParser.parse(releaseJSON(canonicalZip: false))?.zipAssetName == nil)
    #expect(try PrismGitHubReleaseParser.parse(releaseJSON(draft: true)) == nil)
    #expect(try PrismGitHubReleaseParser.parse(releaseJSON(prerelease: true)) == nil)
}

@Test func sourceOnlyOrMissingChecksumReleasesAreNotInstallable() throws {
    let payload = try #require(JSONSerialization.jsonObject(with: releaseJSON()) as? [String: Any])
    let assets = try #require(payload["assets"] as? [[String: Any]])
    for selectedAssets in [[], assets.filter { $0["name"] as? String == "alternate.zip" || $0["name"] as? String == "SHA256SUMS.txt" },
                           assets.filter { $0["name"] as? String != "SHA256SUMS.txt" }] {
        var copy = payload
        copy["assets"] = selectedAssets
        #expect(try PrismGitHubReleaseParser.parse(JSONSerialization.data(withJSONObject: copy)) == nil)
    }
}

@Test func updateChecksumMatchesExactFilenameAndRejectsWrongDigest() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }

    let file = directory.appending(path: "Prism-macOS.zip")
    try Data("abc".utf8).write(to: file)
    let hash = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
    let manifest = "\(hash.uppercased())  Prism-macOS.zip\r\n\(hash) *Prism-1.2.0.dmg\r\n"
    #expect(try PrismChecksumVerifier.expectedSHA256(for: "Prism-macOS.zip", in: manifest) == hash)
    #expect(try PrismChecksumVerifier.expectedSHA256(for: "Prism-1.2.0.dmg", in: manifest) == hash)
    try PrismChecksumVerifier.verify(fileAt: file, expectedSHA256: hash.uppercased())
    #expect(throws: PrismChecksumVerifier.VerificationError.mismatch) {
        try PrismChecksumVerifier.verify(fileAt: file, expectedSHA256: String(repeating: "0", count: 64))
    }
    #expect(throws: PrismChecksumVerifier.VerificationError.missingChecksum) {
        try PrismChecksumVerifier.expectedSHA256(for: "prism-macOS.zip", in: manifest)
    }
    #expect(throws: PrismChecksumVerifier.VerificationError.ambiguousChecksum) {
        try PrismChecksumVerifier.expectedSHA256(for: "Prism-macOS.zip", in: manifest + "\(hash) *Prism-macOS.zip")
    }
}

@Test func updateURLsRequireAllowlistedHTTPSOrigins() throws {
    for host in ["api.github.com", "github.com", "objects.githubusercontent.com", "release-assets.githubusercontent.com"] {
        #expect(PrismUpdateURLPolicy.isAllowed(try #require(URL(string: "https://\(host)/release"))))
    }
    for raw in ["http://github.com/release", "https://evil.github.com/release", "https://github.com.example.com/release",
                "https://github.com:8443/release", "https://user@github.com/release", "file:///tmp/github.com"] {
        #expect(!PrismUpdateURLPolicy.isAllowed(try #require(URL(string: raw))))
    }
}

@Test func updateSettingsDecodeLegacyAndMalformedFieldsAndRoundTrip() throws {
    let decoder = JSONDecoder()
    for json in [#"{"launchAtLogin":true}"#, #"{"launchAtLogin":true,"updateRepository":99,"automaticallyCheckForUpdates":"yes"}"#] {
        let settings = try decoder.decode(AppSettings.self, from: Data(json.utf8))
        #expect(settings.launchAtLogin)
        #expect(settings.updateRepository == nil)
        #expect(settings.automaticallyCheckForUpdates)
    }

    let optedOut = AppSettings(updateRepository: "JQBuilds/Prism", automaticallyCheckForUpdates: false)
    let restoredOptOut = try decoder.decode(AppSettings.self, from: JSONEncoder().encode(optedOut))
    #expect(restoredOptOut == optedOut)
    #expect(!restoredOptOut.automaticallyCheckForUpdates)

    let settings = AppSettings(updateRepository: "JQBuilds/Prism", automaticallyCheckForUpdates: true)
    let restored = try decoder.decode(AppSettings.self, from: JSONEncoder().encode(settings))
    #expect(restored == settings)
}

@Test func updateInstallPolicyRequiresDeveloperIDMatchingTeamAndNotarization() throws {
    let current = try #require(PrismSemanticVersion("1.2.0"))
    let next = try #require(PrismSemanticVersion("1.3.0"))
    let bundleID = "com.jqbuilds.Prism"

    let validCandidate = PrismCodeSignatureInspection(
        isStrictlyValid: true, isAdHoc: false, isDeveloperIDApplication: true,
        teamID: "TEAM123456", bundleIdentifier: bundleID, shortVersion: next,
        passesGatekeeperAssessment: true
    )

    // Current ad-hoc build must never allow automatic replacement.
    #expect(
        PrismUpdateInstallPolicy.evaluate(
            runningAppTrust: .manualGitHubDownloadOnly(reason: .adHocOrUnsignedBuild),
            candidate: validCandidate, expectedBundleIdentifier: bundleID,
            currentVersion: current, releaseVersion: next
        ) == .requireManualGitHubDownload(reason: .runningAppNotDeveloperIDSigned(.adHocOrUnsignedBuild))
    )

    // Running Developer ID build still rejects ad-hoc, unnotarized, wrong-team, wrong-bundle, or non-newer candidates.
    let signedHost = PrismUpdateTrustStatus.developerIDSigned(teamID: "TEAM123456")
    #expect(
        PrismUpdateInstallPolicy.evaluate(
            runningAppTrust: signedHost, candidate: validCandidate,
            expectedBundleIdentifier: bundleID, currentVersion: current, releaseVersion: next
        ) == .allowVerifiedAutomaticReplacement
    )

    let adHocCandidate = PrismCodeSignatureInspection(
        isStrictlyValid: true, isAdHoc: true, isDeveloperIDApplication: false,
        teamID: nil, bundleIdentifier: bundleID, shortVersion: next,
        passesGatekeeperAssessment: false
    )
    #expect(
        PrismUpdateInstallPolicy.evaluate(
            runningAppTrust: signedHost, candidate: adHocCandidate,
            expectedBundleIdentifier: bundleID, currentVersion: current, releaseVersion: next
        ) == .requireManualGitHubDownload(reason: .candidateAdHocOrNotDeveloperID)
    )

    // An ad-hoc signed packaged app may install a matching ad-hoc signed candidate.
    #expect(
        PrismUpdateInstallPolicy.evaluate(
            runningAppTrust: .adHocSigned, candidate: adHocCandidate,
            expectedBundleIdentifier: bundleID, currentVersion: current, releaseVersion: next
        ) == .allowVerifiedAutomaticReplacement
    )
    // It may also upgrade to a properly notarized Developer ID build of the same app.
    #expect(
        PrismUpdateInstallPolicy.evaluate(
            runningAppTrust: .adHocSigned, candidate: validCandidate,
            expectedBundleIdentifier: bundleID, currentVersion: current, releaseVersion: next
        ) == .allowVerifiedAutomaticReplacement
    )
    // Unnotarized, wrongly identified, or non-newer candidates are rejected for ad-hoc hosts too.
    let unnotarizedDevIDCandidate = PrismCodeSignatureInspection(
        isStrictlyValid: true, isAdHoc: false, isDeveloperIDApplication: true,
        teamID: "TEAM123456", bundleIdentifier: bundleID, shortVersion: next,
        passesGatekeeperAssessment: false
    )
    #expect(
        PrismUpdateInstallPolicy.evaluate(
            runningAppTrust: .adHocSigned, candidate: unnotarizedDevIDCandidate,
            expectedBundleIdentifier: bundleID, currentVersion: current, releaseVersion: next
        ) == .requireManualGitHubDownload(reason: .candidateAdHocOrNotDeveloperID)
    )
    let wrongBundleAdHoc = PrismCodeSignatureInspection(
        isStrictlyValid: true, isAdHoc: true, isDeveloperIDApplication: false,
        teamID: nil, bundleIdentifier: "com.example.Other", shortVersion: next,
        passesGatekeeperAssessment: false
    )
    #expect(
        PrismUpdateInstallPolicy.evaluate(
            runningAppTrust: .adHocSigned, candidate: wrongBundleAdHoc,
            expectedBundleIdentifier: bundleID, currentVersion: current, releaseVersion: next
        ) == .requireManualGitHubDownload(reason: .bundleIdentifierMismatch)
    )
    let sameVersionAdHoc = PrismCodeSignatureInspection(
        isStrictlyValid: true, isAdHoc: true, isDeveloperIDApplication: false,
        teamID: nil, bundleIdentifier: bundleID, shortVersion: current,
        passesGatekeeperAssessment: false
    )
    #expect(
        PrismUpdateInstallPolicy.evaluate(
            runningAppTrust: .adHocSigned, candidate: sameVersionAdHoc,
            expectedBundleIdentifier: bundleID, currentVersion: current, releaseVersion: current
        ) == .requireManualGitHubDownload(reason: .versionNotNewer)
    )

    let wrongTeam = PrismCodeSignatureInspection(
        isStrictlyValid: true, isAdHoc: false, isDeveloperIDApplication: true,
        teamID: "OTHER99999", bundleIdentifier: bundleID, shortVersion: next,
        passesGatekeeperAssessment: true
    )
    #expect(
        PrismUpdateInstallPolicy.evaluate(
            runningAppTrust: signedHost, candidate: wrongTeam,
            expectedBundleIdentifier: bundleID, currentVersion: current, releaseVersion: next
        ) == .requireManualGitHubDownload(reason: .teamIdentifierMismatch)
    )

    let unnotarized = PrismCodeSignatureInspection(
        isStrictlyValid: true, isAdHoc: false, isDeveloperIDApplication: true,
        teamID: "TEAM123456", bundleIdentifier: bundleID, shortVersion: next,
        passesGatekeeperAssessment: false
    )
    #expect(
        PrismUpdateInstallPolicy.evaluate(
            runningAppTrust: signedHost, candidate: unnotarized,
            expectedBundleIdentifier: bundleID, currentVersion: current, releaseVersion: next
        ) == .requireManualGitHubDownload(reason: .gatekeeperNotarizationRequired)
    )

    let downgrade = PrismCodeSignatureInspection(
        isStrictlyValid: true, isAdHoc: false, isDeveloperIDApplication: true,
        teamID: "TEAM123456", bundleIdentifier: bundleID, shortVersion: current,
        passesGatekeeperAssessment: true
    )
    #expect(
        PrismUpdateInstallPolicy.evaluate(
            runningAppTrust: signedHost, candidate: downgrade,
            expectedBundleIdentifier: bundleID, currentVersion: current, releaseVersion: current
        ) == .requireManualGitHubDownload(reason: .versionNotNewer)
    )
}

