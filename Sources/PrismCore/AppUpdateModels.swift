import CryptoKit
import Foundation

public struct PrismSemanticVersion: Sendable, Hashable, Comparable {
    public let major: Int
    public let minor: Int
    public let patch: Int
    public let prerelease: [String]

    public init?(_ value: String) {
        let trimmed = value.hasPrefix("v") ? value.dropFirst() : value[...]
        let parts = trimmed.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        guard let core = parts.first else { return nil }
        let numbers = core.split(separator: ".", omittingEmptySubsequences: false)
        guard numbers.count == 3,
              numbers.allSatisfy({ Self.isNumeric($0) && ($0.count == 1 || $0.first != "0") }),
              let major = Int(numbers[0]), let minor = Int(numbers[1]), let patch = Int(numbers[2])
        else { return nil }

        let prerelease = parts.count == 2
            ? parts[1].split(separator: ".", omittingEmptySubsequences: false) : []
        guard prerelease.allSatisfy({ part in
            !part.isEmpty && part.utf8.allSatisfy { Self.isDigit($0) || Self.isLetter($0) || $0 == 45 }
                && (!Self.isNumeric(part) || part.count == 1 || part.first != "0")
        }) else { return nil }

        self.major = major
        self.minor = minor
        self.patch = patch
        self.prerelease = prerelease.map(String.init)
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        let left = (lhs.major, lhs.minor, lhs.patch)
        let right = (rhs.major, rhs.minor, rhs.patch)
        if left != right { return left < right }
        if lhs.prerelease.isEmpty || rhs.prerelease.isEmpty {
            return !lhs.prerelease.isEmpty && rhs.prerelease.isEmpty
        }
        for (a, b) in zip(lhs.prerelease, rhs.prerelease) where a != b {
            let aNumeric = isNumeric(a)
            let bNumeric = isNumeric(b)
            if aNumeric != bNumeric { return aNumeric }
            if aNumeric, a.count != b.count { return a.count < b.count }
            return a < b
        }
        return lhs.prerelease.count < rhs.prerelease.count
    }

    private static func isNumeric(_ value: some StringProtocol) -> Bool {
        !value.isEmpty && value.utf8.allSatisfy(isDigit)
    }

    private static func isDigit(_ byte: UInt8) -> Bool { (48...57).contains(byte) }
    private static func isLetter(_ byte: UInt8) -> Bool {
        (65...90).contains(byte) || (97...122).contains(byte)
    }
}

public struct PrismUpdateRepository: Sendable, Hashable {
    public static let defaultSlug = "JQBuilds/Prism"

    public let owner: String
    public let name: String
    public var slug: String { owner + "/" + name }

    public init?(_ value: String) {
        let parts = value.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, !value.contains(".."), parts.allSatisfy({
            $0 != "." && $0.wholeMatch(of: #/[A-Za-z0-9_.-]+/#) != nil
        }) else { return nil }
        owner = String(parts[0])
        name = String(parts[1])
    }

    public var latestReleaseURL: URL {
        URL(string: "https://api.github.com/repos/\(slug)/releases/latest")!
    }
}

public struct PrismReleaseInfo: Sendable, Hashable {
    public let tagName: String
    public let version: PrismSemanticVersion
    public let title: String
    public let notesSummary: String
    public let publishedAt: Date?
    public let htmlURL: URL
    public let zipAssetURL: URL?
    public let zipAssetName: String?
    public let zipAssetSizeBytes: Int64?
    public let dmgAssetURL: URL?
    public let dmgAssetName: String?
    public let checksumsURL: URL?

    public init(
        tagName: String, version: PrismSemanticVersion, title: String, notesSummary: String, publishedAt: Date?,
        htmlURL: URL, zipAssetURL: URL? = nil, zipAssetName: String? = nil, zipAssetSizeBytes: Int64? = nil,
        dmgAssetURL: URL? = nil, dmgAssetName: String? = nil, checksumsURL: URL? = nil
    ) {
        self.tagName = tagName
        self.version = version
        self.title = title
        self.notesSummary = String(notesSummary.prefix(1_200))
        self.publishedAt = publishedAt
        self.htmlURL = htmlURL
        self.zipAssetURL = zipAssetURL
        self.zipAssetName = zipAssetName
        self.zipAssetSizeBytes = zipAssetSizeBytes
        self.dmgAssetURL = dmgAssetURL
        self.dmgAssetName = dmgAssetName
        self.checksumsURL = checksumsURL
    }
}

public enum PrismUpdateTrustRestriction: Sendable, Equatable {
    case unpackagedBuild
    case adHocOrUnsignedBuild
    case missingDeveloperIDAuthority
    case verificationUnavailable
}

public enum PrismUpdateTrustStatus: Sendable, Equatable {
    case developerIDSigned(teamID: String)
    /// A packaged `.app` signed with a valid ad-hoc signature (`codesign --sign -`).
    /// In-app installation is allowed when the downloaded release archive carries
    /// the same signing class, a matching bundle identifier, a strictly newer
    /// version, and a SHA-256 digest that matches the published `SHA256SUMS.txt`.
    case adHocSigned
    case manualGitHubDownloadOnly(reason: PrismUpdateTrustRestriction)

    public var allowsAutomaticInstall: Bool {
        switch self {
        case let .developerIDSigned(teamID): return !teamID.isEmpty
        case .adHocSigned: return true
        case .manualGitHubDownloadOnly: return false
        }
    }

    public var isAdHocSigned: Bool {
        if case .adHocSigned = self { return true }
        return false
    }
}

public struct PrismCodeSignatureInspection: Sendable, Equatable {
    public let isStrictlyValid: Bool
    public let isAdHoc: Bool
    public let isDeveloperIDApplication: Bool
    public let teamID: String?
    public let bundleIdentifier: String?
    public let shortVersion: PrismSemanticVersion?
    public let passesGatekeeperAssessment: Bool

    public init(
        isStrictlyValid: Bool,
        isAdHoc: Bool,
        isDeveloperIDApplication: Bool,
        teamID: String?,
        bundleIdentifier: String?,
        shortVersion: PrismSemanticVersion?,
        passesGatekeeperAssessment: Bool
    ) {
        self.isStrictlyValid = isStrictlyValid
        self.isAdHoc = isAdHoc
        self.isDeveloperIDApplication = isDeveloperIDApplication
        self.teamID = teamID
        self.bundleIdentifier = bundleIdentifier
        self.shortVersion = shortVersion
        self.passesGatekeeperAssessment = passesGatekeeperAssessment
    }
}

/// Enforces the requirement that automatic in-place replacement is permitted
/// ONLY when both the running app and the candidate update carry a valid Apple
/// Developer ID Application signature with the same Team ID, pass strict code
/// signature and Gatekeeper/notarization assessment (without stripping
/// quarantine), and advance the version strictly forward.
public enum PrismUpdateInstallPolicy {
    public enum Decision: Sendable, Equatable {
        case allowVerifiedAutomaticReplacement
        case requireManualGitHubDownload(reason: RejectionReason)
    }

    public enum RejectionReason: Sendable, Equatable {
        case runningAppNotDeveloperIDSigned(PrismUpdateTrustRestriction)
        case candidateSignatureInvalid
        case candidateAdHocOrNotDeveloperID
        case teamIdentifierMismatch
        case gatekeeperNotarizationRequired
        case bundleIdentifierMismatch
        case versionNotNewer
    }

    public static func evaluate(
        runningAppTrust: PrismUpdateTrustStatus,
        candidate: PrismCodeSignatureInspection,
        expectedBundleIdentifier: String,
        currentVersion: PrismSemanticVersion,
        releaseVersion: PrismSemanticVersion
    ) -> Decision {
        guard runningAppTrust.allowsAutomaticInstall else {
            let restriction: PrismUpdateTrustRestriction
            if case let .manualGitHubDownloadOnly(reason) = runningAppTrust {
                restriction = reason
            } else {
                restriction = .missingDeveloperIDAuthority
            }
            return .requireManualGitHubDownload(reason: .runningAppNotDeveloperIDSigned(restriction))
        }
        guard candidate.isStrictlyValid else {
            return .requireManualGitHubDownload(reason: .candidateSignatureInvalid)
        }
        guard candidate.bundleIdentifier == expectedBundleIdentifier else {
            return .requireManualGitHubDownload(reason: .bundleIdentifierMismatch)
        }
        guard let candidateVersion = candidate.shortVersion,
              candidateVersion >= releaseVersion,
              candidateVersion > currentVersion else {
            return .requireManualGitHubDownload(reason: .versionNotNewer)
        }
        switch runningAppTrust {
        case let .developerIDSigned(runningTeamID):
            guard !candidate.isAdHoc, candidate.isDeveloperIDApplication else {
                return .requireManualGitHubDownload(reason: .candidateAdHocOrNotDeveloperID)
            }
            guard candidate.teamID == runningTeamID else {
                return .requireManualGitHubDownload(reason: .teamIdentifierMismatch)
            }
            guard candidate.passesGatekeeperAssessment else {
                return .requireManualGitHubDownload(reason: .gatekeeperNotarizationRequired)
            }
        case .adHocSigned:
            // The candidate must either be a validly sealed ad-hoc build of the
            // same app, or a properly notarized Developer ID build of it.
            let validAdHocCandidate = candidate.isAdHoc && !candidate.isDeveloperIDApplication
            let validNotarizedCandidate = candidate.isDeveloperIDApplication && candidate.passesGatekeeperAssessment
            guard validAdHocCandidate || validNotarizedCandidate else {
                return .requireManualGitHubDownload(reason: .candidateAdHocOrNotDeveloperID)
            }
        case .manualGitHubDownloadOnly:
            return .requireManualGitHubDownload(reason: .runningAppNotDeveloperIDSigned(.adHocOrUnsignedBuild))
        }
        return .allowVerifiedAutomaticReplacement
    }
}

public enum PrismUpdateState: Sendable, Equatable {
    case idle
    case notConfigured
    case checking
    case upToDate(currentVersion: String, checkedAt: Date)
    case available(PrismReleaseInfo)
    case downloading(PrismReleaseInfo, progress: Double?)
    case verifying(PrismReleaseInfo)
    case installing(PrismReleaseInfo)
    case readyManualInstall(PrismReleaseInfo, downloadedFileURL: URL?, reason: String)
    case failed(String)

    public var isBusy: Bool {
        switch self {
        case .checking, .downloading, .verifying, .installing: true
        default: false
        }
    }
}

public enum PrismGitHubReleaseParser {
    public enum ParseError: Error { case invalidVersion, unsafeReleasePage }

    public static func parse(_ data: Data) throws -> PrismReleaseInfo? {
        try parse(JSONDecoder().decode(Release.self, from: data))
    }

    public static func latestPreview(_ data: Data, repository: PrismUpdateRepository) throws -> PrismReleaseInfo? {
        try JSONDecoder().decode([Release].self, from: data)
            .compactMap { try parse($0, previewRepository: repository) }
            .max { $0.version < $1.version }
    }

    private static func parse(
        _ payload: Release, previewRepository: PrismUpdateRepository? = nil
    ) throws -> PrismReleaseInfo? {
        guard !payload.draft, payload.prerelease == (previewRepository != nil) else { return nil }
        guard let version = PrismSemanticVersion(payload.tagName) else {
            if previewRepository != nil { return nil }
            throw ParseError.invalidVersion
        }
        if previewRepository != nil {
            guard version.prerelease.count == 2, version.prerelease[0] == "preview",
                  let counter = Int(version.prerelease[1]), counter > 0 else { return nil }
        } else if !version.prerelease.isEmpty { return nil }
        guard let page = URL(string: payload.htmlURL), PrismUpdateURLPolicy.isAllowed(page),
              page.host?.lowercased() == "github.com" else {
            if previewRepository != nil { return nil }
            throw ParseError.unsafeReleasePage
        }
        let assets = payload.assets.filter {
            guard let url = $0.safeURL else { return false }
            if let repository = previewRepository {
                return url.absoluteString == "https://github.com/\(repository.slug)/releases/download/\(payload.tagName)/\($0.name)"
            }
            return true
        }
        if let repository = previewRepository {
            guard page.absoluteString == "https://github.com/\(repository.slug)/releases/tag/\(payload.tagName)" else { return nil }
        }
        let tagVersion = payload.tagName.hasPrefix("v") ? String(payload.tagName.dropFirst()) : payload.tagName
        let stem = previewRepository == nil ? "Prism-\(tagVersion)-macOS-arm64"
            : "Prism-\(version.major).\(version.minor).\(version.patch)-macOS-arm64"
        let zip = assets.first { $0.name == stem + ".zip" }
            ?? (previewRepository == nil ? assets.first { $0.name == "Prism-macOS.zip" } : nil)
        let dmg = assets.first { $0.name == stem + ".dmg" }
        let checksums = assets.first { $0.name == "SHA256SUMS.txt" }
            ?? assets.first { $0.name == "SHA256SUMS" }
        // Latest can describe a source-only release, not a macOS update.
        guard checksums != nil, zip != nil || dmg != nil else { return nil }
        return PrismReleaseInfo(
            tagName: payload.tagName, version: version,
            title: payload.name.flatMap { $0.isEmpty ? nil : String($0.prefix(160)) } ?? payload.tagName,
            notesSummary: payload.body?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            publishedAt: payload.publishedAt.flatMap { ISO8601DateFormatter().date(from: $0) }, htmlURL: page,
            zipAssetURL: zip?.safeURL, zipAssetName: zip?.name, zipAssetSizeBytes: zip?.size,
            dmgAssetURL: dmg?.safeURL, dmgAssetName: dmg?.name,
            checksumsURL: checksums?.safeURL
        )
    }

    private struct Release: Decodable {
        let tagName: String
        let name: String?
        let body: String?
        let draft: Bool
        let prerelease: Bool
        let publishedAt: String?
        let htmlURL: String
        let assets: [Asset]

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name", publishedAt = "published_at", htmlURL = "html_url"
            case name, body, draft, prerelease, assets
        }
    }

    private struct Asset: Decodable {
        let name: String
        let size: Int64?
        let browserDownloadURL: String

        enum CodingKeys: String, CodingKey {
            case name, size
            case browserDownloadURL = "browser_download_url"
        }

        var safeURL: URL? {
            guard !name.isEmpty, name.count <= 255, !name.contains("/"), !name.contains("\\"),
                  !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
                  let url = URL(string: browserDownloadURL), PrismUpdateURLPolicy.isAllowed(url) else { return nil }
            return url
        }
    }
}

public enum PrismChecksumVerifier {
    public enum VerificationError: Error, Equatable { case missingChecksum, ambiguousChecksum, mismatch }

    public static func expectedSHA256(for filename: String, in manifest: String) throws -> String {
        let matches = manifest.split(whereSeparator: \.isNewline).compactMap { line -> String? in
            guard let match = line.wholeMatch(of: #/([A-Fa-f0-9]{64}) (?: |\*)(.+)/#),
                  match.2 == filename else { return nil }
            return match.1.lowercased()
        }
        guard let checksum = matches.first else { throw VerificationError.missingChecksum }
        guard matches.count == 1 else { throw VerificationError.ambiguousChecksum }
        return checksum
    }

    public static func verify(fileAt url: URL, expectedSHA256: String) throws {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        while let data = try file.read(upToCount: 128 * 1_024), !data.isEmpty {
            try Task.checkCancellation()
            hash.update(data: data)
        }
        let digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
        guard digest == expectedSHA256.lowercased() else { throw VerificationError.mismatch }
    }
}

public enum PrismUpdateURLPolicy {
    private static let hosts: Set<String> = [
        "api.github.com", "github.com", "objects.githubusercontent.com", "release-assets.githubusercontent.com",
    ]

    public static func isAllowed(_ url: URL) -> Bool {
        guard let parts = URLComponents(url: url.absoluteURL, resolvingAgainstBaseURL: true),
              parts.scheme?.lowercased() == "https", parts.user == nil, parts.password == nil,
              parts.port == nil || parts.port == 443, let host = parts.encodedHost?.lowercased()
        else { return false }
        return hosts.contains(host)
    }
}
