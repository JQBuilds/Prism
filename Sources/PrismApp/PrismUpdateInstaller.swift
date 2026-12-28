import Foundation

/// Installs a verified, unpacked update bundle by handing the swap to a small
/// detached shell helper. The helper waits (bounded) for the running app to
/// exit, moves the current bundle aside, moves the verified bundle into place,
/// launches it, verifies the new process and version, and only then removes the
/// rollback copy. If launch verification fails it restores the old bundle and
/// reopens it.
///
/// Only the `.app` bundle at the installed location is replaced. User settings,
/// history databases, and keychain items live outside the bundle and are never
/// touched, so they remain intact across updates.
enum PrismUpdateInstaller {
    enum InstallError: Error, Equatable {
        case notPackagedApp
        case invalidStagedApp
        case destinationNotWritable
        case helperFailedToLaunch
    }

    /// Arguments: parent pid, installed app path, staged app path, backup app
    /// path, relaunch flag, backup root directory, launch verification ticks
    /// (tenths of a second).
    static let helperScript = """
    #!/bin/sh
    set -u
    parent="$1"
    target="$2"
    staged="$3"
    backup="$4"
    relaunch="$5"
    backup_root="$6"
    launch_ticks="${7:-150}"
    marker="${8:-}"

    # Bounded wait (60 s) for the old app to finish its graceful shutdown.
    waited=0
    while kill -0 "$parent" 2>/dev/null; do
        if [ "$waited" -ge 600 ]; then /bin/rm -rf "$backup_root"; exit 1; fi
        waited=$((waited + 1))
        sleep 0.1
    done

    expected_version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$staged/Contents/Info.plist" 2>/dev/null || true)
    if [ -z "$expected_version" ]; then /bin/rm -rf "$backup_root"; exit 1; fi

    /bin/mv "$target" "$backup" || exit 1
    if ! /bin/mv "$staged" "$target"; then
        /bin/rm -rf "$target"
        /bin/mv "$backup" "$target"
        /bin/rm -rf "$backup_root"
        exit 1
    fi
    if [ "$relaunch" != "1" ]; then
        /bin/rm -rf "$backup_root"
        exit 0
    fi

    if [ -n "$marker" ]; then
        printf 'pending' > "$marker" 2>/dev/null || true
    fi
    /usr/bin/open -n "$target" >/dev/null 2>&1
    verified=0
    ticks=0
    while [ "$ticks" -lt "$launch_ticks" ]; do
        actual_version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$target/Contents/Info.plist" 2>/dev/null || true)
        if [ "$actual_version" = "$expected_version" ]; then
            if [ -z "$marker" ]; then
                verified=1
                break
            fi
            if [ "$(/bin/cat "$marker" 2>/dev/null || true)" = "$expected_version" ]; then
                verified=1
                break
            fi
        fi
        ticks=$((ticks + 1))
        sleep 0.1
    done

    if [ -n "$marker" ]; then /bin/rm -f "$marker"; fi
    if [ "$verified" = "1" ]; then
        /bin/rm -rf "$backup_root"
        exit 0
    fi

    # Launch verification failed: restore the original bundle and reopen it.
    /bin/rm -rf "$target"
    /bin/mv "$backup" "$target"
    /bin/rm -rf "$backup_root"
    /usr/bin/open -n "$target" >/dev/null 2>&1
    exit 1
    """

    @discardableResult
    static func scheduleInstall(
        stagedApp: URL,
        installedApp: URL = Bundle.main.bundleURL,
        parentPID: pid_t = getpid(),
        relaunch: Bool = true,
        launchTimeout: Duration = .seconds(15),
        backupParentDirectory: URL? = nil
    ) throws -> URL {
        let files = FileManager.default
        guard installedApp.pathExtension == "app", files.fileExists(atPath: installedApp.path) else {
            throw InstallError.notPackagedApp
        }
        guard files.fileExists(atPath: stagedApp.appending(path: "Contents/Info.plist").path) else {
            throw InstallError.invalidStagedApp
        }
        guard files.isWritableFile(atPath: installedApp.deletingLastPathComponent().path) else {
            throw InstallError.destinationNotWritable
        }

        let backupRoot = try makeBackupDirectory(parent: backupParentDirectory)
        let backupApp = backupRoot.appending(path: installedApp.lastPathComponent, directoryHint: .isDirectory)
        let stageRoot = stagedApp.deletingLastPathComponent()
        let scriptURL = stageRoot.appending(path: "install.sh")
        try Data(helperScript.utf8).write(to: scriptURL, options: .atomic)
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)

        let logURL = stageRoot.appending(path: "install.log")
        guard files.createFile(atPath: logURL.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw InstallError.helperFailedToLaunch
        }
        let log = try FileHandle(forWritingTo: logURL)
        let components = launchTimeout.components
        let tenths = max(1, Int(components.seconds * 10 + components.attoseconds / 100_000_000_000_000_000))
        let markerBase = try? (backupParentDirectory ?? PrismUpdateService.updatesRootDirectory())
        let markerDirectory = markerBase?.appending(path: "Launch", directoryHint: .isDirectory)
        if let markerDirectory {
            try? files.createDirectory(at: markerDirectory, withIntermediateDirectories: true)
        }
        let markerURL = markerDirectory?.appending(path: "pending")

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [
            scriptURL.path, String(parentPID), installedApp.path, stagedApp.path,
            backupApp.path, relaunch ? "1" : "0", backupRoot.path, String(tenths),
            markerURL?.path ?? "",
        ]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = log
        process.standardError = log
        process.currentDirectoryURL = stageRoot
        do {
            try process.run()
        } catch {
            try? log.close()
            try? files.removeItem(at: backupRoot)
            throw InstallError.helperFailedToLaunch
        }
        try? log.close()
        return scriptURL
    }

    /// Synchronous swap used by unit tests.
    static func performSwap(installedApp: URL, stagedApp: URL, backupApp: URL) throws {
        let files = FileManager.default
        let backupRoot = backupApp.deletingLastPathComponent()
        try files.moveItem(at: installedApp, to: backupApp)
        do {
            try files.moveItem(at: stagedApp, to: installedApp)
        } catch {
            try? files.moveItem(at: backupApp, to: installedApp)
            throw error
        }
        try? files.removeItem(at: backupRoot)
    }

    /// Called once at app startup. When the update helper launches the new
    /// bundle it passes a marker path via environment; writing the bundle
    /// version there lets the helper verify a real launch before deleting the
    /// rollback backup. Normal launches are a no-op.
    static func confirmLaunchIfPending(markerURL: URL? = nil) {
        let url = markerURL ?? ((try? PrismUpdateService.updatesRootDirectory())?
            .appending(path: "Launch/pending"))
        guard let url, let pending = try? String(contentsOf: url, encoding: .utf8),
              pending == "pending" else { return }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        guard !version.isEmpty else { return }
        try? Data(version.utf8).write(to: url, options: .atomic)
    }

    static func makeBackupDirectory(parent: URL? = nil) throws -> URL {
        let base = try parent ?? PrismUpdateService.updatesRootDirectory()
        let root = base.appending(path: "Backup", directoryHint: .isDirectory)
        let files = FileManager.default
        try files.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let backup = root.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try files.createDirectory(at: backup, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        return backup
    }
}
