import CryptoKit
import Darwin
import Foundation
import PrismCore
import PrismProxy
import Security
import Synchronization

/// Inspects macOS code signatures and Gatekeeper notarization status without
/// modifying quarantine attributes or bypassing Gatekeeper.
enum PrismCodeSignatureInspector {
    /// Evaluates whether the currently running bundle is eligible to perform
    /// verified in-place updates (requires a packaged `.app` signed with a
    /// valid Apple Developer ID Application certificate and non-empty Team ID).
    static func evaluateRunningAppTrust(bundleURL: URL) -> PrismUpdateTrustStatus {
        guard bundleURL.pathExtension == "app" else {
            return .manualGitHubDownloadOnly(reason: .unpackagedBuild)
        }
        guard let inspection = inspect(bundleURL: bundleURL, checkGatekeeper: false) else {
            return .manualGitHubDownloadOnly(reason: .verificationUnavailable)
        }
        guard inspection.isStrictlyValid else {
            return .manualGitHubDownloadOnly(reason: .adHocOrUnsignedBuild)
        }
        if inspection.isAdHoc {
            return .adHocSigned
        }
        guard inspection.isDeveloperIDApplication, let teamID = inspection.teamID, !teamID.isEmpty else {
            return .manualGitHubDownloadOnly(reason: .missingDeveloperIDAuthority)
        }
        return .developerIDSigned(teamID: teamID)
    }

    static func inspect(bundleURL: URL, checkGatekeeper: Bool = true) -> PrismCodeSignatureInspection? {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(bundleURL as CFURL, [], &staticCode) == errSecSuccess,
              let code = staticCode else {
            return nil
        }

        let validationFlags = SecCSFlags(
            rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate
        )
        let isStrictlyValid = SecStaticCodeCheckValidityWithErrors(code, validationFlags, nil, nil) == errSecSuccess

        var infoCF: CFDictionary?
        let infoFlags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySigningInformation(code, infoFlags, &infoCF) == errSecSuccess,
              let info = infoCF as? [String: Any] else {
            return PrismCodeSignatureInspection(
                isStrictlyValid: false, isAdHoc: true, isDeveloperIDApplication: false,
                teamID: nil, bundleIdentifier: nil, shortVersion: nil, passesGatekeeperAssessment: false
            )
        }

        let rawFlags = (info[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
        let isAdHoc = (rawFlags & SecCodeSignatureFlags.adhoc.rawValue) != 0
        let teamID = (info[kSecCodeInfoTeamIdentifier as String] as? String).flatMap { $0.isEmpty ? nil : $0 }

        var isDeveloperID = false
        if let certificates = info[kSecCodeInfoCertificates as String] as? [SecCertificate],
           let leaf = certificates.first {
            var commonName: CFString?
            if SecCertificateCopyCommonName(leaf, &commonName) == errSecSuccess,
               let name = commonName as String? {
                isDeveloperID = name.hasPrefix("Developer ID Application:")
            }
        }

        let plistURL = bundleURL.appending(path: "Contents/Info.plist")
        let plist = (try? Data(contentsOf: plistURL))
            .flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }
        let bundleIdentifier = plist?["CFBundleIdentifier"] as? String
        let shortVersion = (plist?["CFBundleShortVersionString"] as? String).flatMap(PrismSemanticVersion.init)

        let passesGatekeeper: Bool
        if checkGatekeeper, isStrictlyValid, !isAdHoc, isDeveloperID {
            passesGatekeeper = assessGatekeeper(bundleURL: bundleURL)
        } else {
            passesGatekeeper = false
        }

        return PrismCodeSignatureInspection(
            isStrictlyValid: isStrictlyValid,
            isAdHoc: isAdHoc,
            isDeveloperIDApplication: isDeveloperID,
            teamID: teamID,
            bundleIdentifier: bundleIdentifier,
            shortVersion: shortVersion,
            passesGatekeeperAssessment: passesGatekeeper
        )
    }

    /// Read-only Gatekeeper / notarization assessment (`spctl --assess`).
    /// Never modifies quarantine attributes or Gatekeeper policy.
    private static func assessGatekeeper(bundleURL: URL) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/spctl")
        process.arguments = ["--assess", "--type", "execute", bundleURL.path]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            return false
        }
    }
}

struct PrismUpdateService: Sendable {
    static let jsonLimit = 512 * 1_024
    static let checksumsLimit = 64 * 1_024
    static let zipLimit = 64 * 1_024 * 1_024

    private let makeSessionConfiguration: @Sendable () -> URLSessionConfiguration

    init(
        makeSessionConfiguration: @escaping @Sendable () -> URLSessionConfiguration = { .ephemeral }
    ) {
        self.makeSessionConfiguration = makeSessionConfiguration
    }

    enum Failure: Error, Equatable {
        case unsafeURL, response(Int), invalidResponse, payloadTooLarge, invalidVersion
        case proxyUnavailable, checksum, unpackFailed, invalidArchive, invalidAppMetadata, invalidSignature
        case developerIDSigningRequired
    }

    enum ManualReason: Sendable, Equatable {
        case developerIDSigningRequired(PrismUpdateTrustRestriction)
        case missingAssets
    }

    enum VerificationResult: Sendable, Equatable {
        case manualDownloadOnly(ManualReason)
        /// A verified, unpacked `.app` ready to be moved into place by `PrismUpdateInstaller`.
        case verifiedArchive(stagedAppURL: URL, teamID: String?, isAdHoc: Bool, version: PrismSemanticVersion)
    }

    static func evaluateRunningAppTrust(bundleURL: URL = Bundle.main.bundleURL) -> PrismUpdateTrustStatus {
        PrismCodeSignatureInspector.evaluateRunningAppTrust(bundleURL: bundleURL)
    }

    @concurrent
    func latestRelease(
        in repository: PrismUpdateRepository, using transport: ProbeTransportRoute
    ) async throws -> PrismReleaseInfo? {
        do {
            let data = try await fetch(
                repository.latestReleaseURL, limit: Self.jsonLimit, accept: "application/vnd.github+json",
                using: transport
            )
            return try PrismGitHubReleaseParser.parse(data)
        } catch Failure.response(404) {
            return nil
        }
    }

    // Disposable QA only. Never enters the production update/installation flow.
    @concurrent
    func checkPreview(
        newerThan current: PrismSemanticVersion, using transport: ProbeTransportRoute
    ) async throws -> PrismReleaseInfo? {
        let repository = PrismUpdateRepository(PrismUpdateRepository.defaultSlug)!
        let url = URL(string: "https://api.github.com/repos/\(repository.slug)/releases")!
            .appending(queryItems: [URLQueryItem(name: "per_page", value: "20")])
        let data: Data
        do {
            data = try await fetch(url, limit: Self.jsonLimit, accept: "application/vnd.github+json", using: transport)
        } catch Failure.response(404) { return nil }
        guard let release = try PrismGitHubReleaseParser.latestPreview(data, repository: repository),
              release.version > current else { return nil }
        guard let manifestURL = release.checksumsURL,
              let name = release.dmgAssetName ?? release.zipAssetName,
              let artifactURL = release.dmgAssetURL ?? release.zipAssetURL else { return nil }
        let manifest = try await fetch(manifestURL, limit: Self.checksumsLimit,
                                       accept: "text/plain, application/octet-stream", using: transport)
        guard let text = String(data: manifest, encoding: .utf8),
              let expected = try? PrismChecksumVerifier.expectedSHA256(for: name, in: text) else {
            throw Failure.checksum
        }
        let artifact = try await fetch(artifactURL, limit: Self.zipLimit, accept: "application/octet-stream", using: transport)
        guard SHA256.hash(data: artifact).map({ String(format: "%02x", $0) }).joined() == expected else {
            throw Failure.checksum
        }
        return release
    }

    /// Downloads and verifies an update archive's SHA-256 digest, bundle
    /// structure, metadata, and Developer ID / Gatekeeper signature.
    ///
    /// Security invariant:
    /// - Never clears `com.apple.quarantine` and never bypasses Gatekeeper.
    /// - Never executes a self-replacement script when Developer ID signing and
    ///   Apple notarization are unavailable.
    /// - Immediately removes temporary staging files on completion or error so
    ///   failures never affect the currently running app.
    @concurrent
    func verifyReleaseArchive(
        _ release: PrismReleaseInfo,
        currentVersion: PrismSemanticVersion,
        runningAppTrust: PrismUpdateTrustStatus,
        using transport: ProbeTransportRoute,
        onProgress: @escaping @Sendable (Double?) -> Void = { _ in },
        onVerifying: @escaping @Sendable () async -> Void = {}
    ) async throws -> VerificationResult {
        if case let .manualGitHubDownloadOnly(restriction) = runningAppTrust {
            return .manualDownloadOnly(.developerIDSigningRequired(restriction))
        }
        guard let zipURL = release.zipAssetURL, let zipName = release.zipAssetName,
              let checksumsURL = release.checksumsURL else {
            return .manualDownloadOnly(.missingAssets)
        }
        if let size = release.zipAssetSizeBytes, size > Self.zipLimit { throw Failure.payloadTooLarge }

        let files = FileManager.default
        let stage = try Self.makeStagingDirectory()
        var keepStage = false
        defer { if !keepStage { try? files.removeItem(at: stage) } }

        let checksumData = try await fetch(
            checksumsURL, limit: Self.checksumsLimit, accept: "text/plain, application/octet-stream", using: transport
        )
        guard let manifest = String(data: checksumData, encoding: .utf8),
              let checksum = try? PrismChecksumVerifier.expectedSHA256(for: zipName, in: manifest) else {
            throw Failure.checksum
        }

        let download = stage.appending(path: "download", directoryHint: .isDirectory)
        try files.createDirectory(at: download, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let zip = download.appending(path: "Prism-update.zip")
        guard files.createFile(atPath: zip.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw Failure.unpackFailed
        }
        let output = try FileHandle(forWritingTo: zip)
        do {
            defer { try? output.close() }
            _ = try await fetch(
                zipURL, limit: Self.zipLimit, accept: "application/octet-stream", using: transport,
                output: output, expectedSize: release.zipAssetSizeBytes, onProgress: onProgress
            )
        }

        await onVerifying()
        do { try PrismChecksumVerifier.verify(fileAt: zip, expectedSHA256: checksum) }
        catch is CancellationError { throw CancellationError() }
        catch { throw Failure.checksum }

        let extracted = stage.appending(path: "extracted", directoryHint: .isDirectory)
        let app = try extractAndInspectApp(zip: zip, extracted: extracted)
        let inspection = try inspectApp(at: app)
        try Task.checkCancellation()

        let decision = PrismUpdateInstallPolicy.evaluate(
            runningAppTrust: runningAppTrust,
            candidate: inspection,
            expectedBundleIdentifier: PrismApplicationBundle.identifier,
            currentVersion: currentVersion,
            releaseVersion: release.version
        )
        switch decision {
        case .allowVerifiedAutomaticReplacement:
            guard let version = inspection.shortVersion else { throw Failure.invalidSignature }
            // Keep only the verified app bundle; the downloaded archive and
            // extracted duplicates are removed immediately.
            try? files.removeItem(at: download)
            keepStage = true
            return .verifiedArchive(
                stagedAppURL: app, teamID: inspection.teamID, isAdHoc: inspection.isAdHoc, version: version
            )
        case .requireManualGitHubDownload(let reason):
            switch reason {
            case .runningAppNotDeveloperIDSigned(let restriction):
                return .manualDownloadOnly(.developerIDSigningRequired(restriction))
            case .bundleIdentifierMismatch, .versionNotNewer:
                throw Failure.invalidAppMetadata
            case .candidateSignatureInvalid, .candidateAdHocOrNotDeveloperID,
                 .teamIdentifierMismatch, .gatekeeperNotarizationRequired:
                throw Failure.invalidSignature
            }
        }
    }

    /// Root for in-flight update staging and rollback backups. It lives under
    /// `Application Support/Prism/Updates`, separate from the user's history
    /// database, settings, and keychain items, which are never modified.
    static func updatesRootDirectory() throws -> URL {
        let files = FileManager.default
        let base = try files.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )
        let root = base.appending(path: "Prism/Updates", directoryHint: .isDirectory)
        try files.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return root
    }

    static func makeStagingDirectory() throws -> URL {
        let root = try updatesRootDirectory().appending(path: "Staging", directoryHint: .isDirectory)
        let files = FileManager.default
        try files.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let stage = root.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try files.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        return stage
    }

    /// Removes leftover staging directories and backups from earlier update
    /// attempts without touching user configuration or history.
    static func cleanupStaleUpdateFiles(olderThan age: TimeInterval = 3_600, now: Date = .now) {
        let files = FileManager.default
        guard let root = try? updatesRootDirectory() else { return }
        for name in ["Staging", "Backup"] {
            let directory = root.appending(path: name, directoryHint: .isDirectory)
            guard let entries = try? files.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: [.contentModificationDateKey]
            ) else { continue }
            for entry in entries {
                let modified = (try? entry.resourceValues(forKeys: [.contentModificationDateKey])
                    .contentModificationDate) ?? .distantPast
                if now.timeIntervalSince(modified) > age { try? files.removeItem(at: entry) }
            }
        }
    }

    private func fetch(
        _ url: URL, limit: Int, accept: String, using transport: ProbeTransportRoute,
        output: FileHandle? = nil, expectedSize: Int64? = nil,
        onProgress: @escaping @Sendable (Double?) -> Void = { _ in }
    ) async throws -> Data {
        guard PrismUpdateURLPolicy.isAllowed(url) else { throw Failure.unsafeURL }
        let configuration = makeSessionConfiguration()
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = output == nil ? 40 : 300
        try transport.configureHTTPSProxy(in: configuration)

        var request = URLRequest(url: url)
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        return try await Transfer(
            limit: limit, output: output, expectedSize: expectedSize, onProgress: onProgress
        ).run(request, configuration: configuration)
    }

    private func extractAndInspectApp(zip: URL, extracted: URL) throws -> URL {
        let files = FileManager.default
        try files.createDirectory(at: extracted, withIntermediateDirectories: false)
        // Sandbox paths use the kernel spelling, including /private for /var.
        guard let kernelPath = extracted.path.withCString({ realpath($0, nil) }) else { throw Failure.unpackFailed }
        let sandboxPath = String(cString: kernelPath)
        free(kernelPath)
        // Limit ditto and archive metadata to the private extraction tree.
        let profile = """
        (version 1)
        (allow default)
        (deny network*)
        (deny file-write*)
        (allow file-write* (subpath (param "EXTRACTED")))
        """
        if Self.canUseSandboxExec() {
            try Self.run(
                "/usr/bin/sandbox-exec", ["-D", "EXTRACTED=" + sandboxPath, "-p", profile,
                                         "/usr/bin/ditto", "-x", "-k", zip.path, extracted.path],
                failure: .unpackFailed
            )
        } else {
            // Some managed environments deny nested sandbox creation. The archive
            // was already checked against the published SHA-256 and every entry
            // is validated below before the app is inspected.
            try Self.run("/usr/bin/ditto", ["-x", "-k", zip.path, extracted.path], failure: .unpackFailed)
        }
        let app = extracted.appending(path: "Prism.app", directoryHint: .isDirectory)
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey]
        let root = try? app.resourceValues(forKeys: keys)
        guard root?.isDirectory == true, root?.isSymbolicLink == false,
              let entries = files.enumerator(at: app, includingPropertiesForKeys: Array(keys))
        else { throw Failure.invalidArchive }

        for case let entry as URL in entries {
            try Task.checkCancellation()
            let values = try entry.resourceValues(forKeys: keys)
            if values.isSymbolicLink == true {
                guard entry.resolvingSymlinksInPath().path.hasPrefix(app.path + "/") else {
                    throw Failure.invalidArchive
                }
                entries.skipDescendants()
            } else if values.isDirectory != true && values.isRegularFile != true {
                throw Failure.invalidArchive
            }
        }

        return app
    }

    private func inspectApp(at app: URL) throws -> PrismCodeSignatureInspection {
        guard let inspection = PrismCodeSignatureInspector.inspect(bundleURL: app, checkGatekeeper: true) else {
            throw Failure.invalidSignature
        }
        return inspection
    }

    private static func canUseSandboxExec() -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        process.arguments = ["-p", "(version 1)(allow default)", "/usr/bin/true"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            return false
        }
    }

    fileprivate static func run(_ executable: String, _ arguments: [String], failure: Failure) throws {
        try Task.checkCancellation()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { throw failure }
        process.waitUntilExit()
        try Task.checkCancellation()
        guard process.terminationStatus == 0 else { throw failure }
    }

    fileprivate static func privateDirectory(in parent: URL, prefix: String) throws -> URL {
        let template = parent.resolvingSymlinksInPath().appending(path: ".\(prefix).XXXXXX")
        var path = Array(template.path.utf8CString)
        return try path.withUnsafeMutableBufferPointer { buffer in
            guard let rawPath = buffer.baseAddress, mkdtemp(rawPath) != nil else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            return URL(fileURLWithPath: String(cString: rawPath), isDirectory: true)
        }
    }
}

extension PrismUpdateService {
    /// URLSession delivers transfer callbacks on its serial delegate queue.
    /// Cancellation shares only the task handle with that queue.
    private final class Transfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private struct State {
            var task: URLSessionDataTask?
            var continuation: CheckedContinuation<Data, any Error>?
            var cancelled = false
        }

        private let state = Mutex(State())
        private let limit: Int
        private let output: FileHandle?
        private let expectedSize: Int64?
        private let onProgress: @Sendable (Double?) -> Void
        private var bytesReceived = 0
        private var progressTotal: Int64?
        private var lastProgress = -1.0
        private var redirects = 0
        private var body = Data()
        private var failure: (any Error)?

        init(limit: Int, output: FileHandle?, expectedSize: Int64?, onProgress: @escaping @Sendable (Double?) -> Void) {
            self.limit = limit
            self.output = output
            self.expectedSize = expectedSize
            self.onProgress = onProgress
        }

        func run(_ request: URLRequest, configuration: URLSessionConfiguration) async throws -> Data {
            let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
            defer { session.finishTasksAndInvalidate() }
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    state.withLock { state in
                        guard !state.cancelled else { continuation.resume(throwing: CancellationError()); return }
                        let task = session.dataTask(with: request)
                        state.continuation = continuation
                        state.task = task
                        task.resume()
                    }
                }
            } onCancel: {
                self.state.withLock { state in
                    state.cancelled = true
                    state.task?.cancel()
                }
            }
        }

        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            guard redirects < 5, let proposed = request.url, PrismUpdateURLPolicy.isAllowed(proposed),
                  let location = response.value(forHTTPHeaderField: "Location"),
                  let actual = URL(string: location, relativeTo: response.url)?.absoluteURL,
                  PrismUpdateURLPolicy.isAllowed(actual), actual == proposed else {
                failure = Failure.unsafeURL
                task.cancel()
                completionHandler(nil)
                return
            }
            redirects += 1
            completionHandler(request)
        }

        func urlSession(
            _ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
            completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
        ) {
            let isServerTrust = challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
            completionHandler(isServerTrust ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
        }

        func urlSession(
            _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
            completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
        ) {
            do {
                guard let http = response as? HTTPURLResponse else { throw Failure.invalidResponse }
                guard let url = http.url, PrismUpdateURLPolicy.isAllowed(url) else { throw Failure.unsafeURL }
                guard http.statusCode == 200 else { throw Failure.response(http.statusCode) }
                if let encoding = http.value(forHTTPHeaderField: "Content-Encoding"),
                   encoding.lowercased() != "identity" { throw Failure.invalidResponse }
                let length = http.expectedContentLength
                guard length <= limit else { throw Failure.payloadTooLarge }
                progressTotal = length > 0 ? length : expectedSize.flatMap { $0 > 0 ? $0 : nil }
                if output != nil { onProgress(progressTotal == nil ? nil : 0) }
                completionHandler(.allow)
            } catch {
                if failure == nil { failure = error }
                completionHandler(.cancel)
            }
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            guard failure == nil else { return }
            guard data.count <= limit - bytesReceived else {
                failure = Failure.payloadTooLarge
                dataTask.cancel()
                return
            }
            bytesReceived += data.count
            do {
                if let output {
                    try output.write(contentsOf: data)
                    if let progressTotal {
                        let progress = min(1, Double(bytesReceived) / Double(progressTotal))
                        if progress - lastProgress >= 0.01 || (progress == 1 && lastProgress != 1) {
                            lastProgress = progress
                            onProgress(progress)
                        }
                    }
                } else {
                    body.append(data)
                }
            } catch {
                failure = error
                dataTask.cancel()
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
            state.withLock { state in
                let transferError = state.cancelled ? CancellationError() : (failure ?? error)
                if let transferError { state.continuation?.resume(throwing: transferError) }
                else { state.continuation?.resume(returning: body) }
                state.continuation = nil
                state.task = nil
            }
        }
    }
}
