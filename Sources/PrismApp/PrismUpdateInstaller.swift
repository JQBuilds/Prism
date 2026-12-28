import Foundation

/// Installs a verified, unpacked update bundle by handing the swap to a small
/// detached shell helper. The helper waits for the running app to exit, moves
/// the current bundle aside, moves the verified bundle into place, relaunches
/// the app, and only then removes the rollback copy.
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
    /// path, relaunch flag, backup root directory.
    static let helperScript = """
    #!/bin/sh
    set -u
    parent="$1"
    target="$2"
    staged="$3"
    backup="$4"
    relaunch="$5"
    backup_root="$6"

    waited=0
    while kill -0 "$parent" 2>/dev/null; do
        if [ "$waited" -ge 600 ]; then exit 1; fi
        waited=$((waited + 1))
        sleep 0.1
    done

    /bin/mv "$target" "$backup" || exit 1
    if /bin/mv "$staged" "$target"; then
        /bin/rm -rf "$backup_root"
        if [ "$relaunch" = "1" ]; then /usr/bin/open "$target"; fi
        exit 0
    fi
    /bin/rm -rf "$target"
    /bin/mv "$backup" "$target"
    /bin/rm -rf "$backup_root"
    if [ "$relaunch" = "1" ]; then /usr/bin/open "$target"; fi
    exit 1
    """

    @discardableResult
    static func scheduleInstall(
        stagedApp: URL,
        installedApp: URL = Bundle.main.bundleURL,
        parentPID: pid_t = getpid(),
        relaunch: Bool = true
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

        let backupRoot = try makeBackupDirectory()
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

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [
            scriptURL.path, String(parentPID), installedApp.path, stagedApp.path,
            backupApp.path, relaunch ? "1" : "0", backupRoot.path,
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

    /// Synchronous swap used by the helper script logic and unit tests.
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

    static func makeBackupDirectory() throws -> URL {
        let root = try PrismUpdateService.updatesRootDirectory()
            .appending(path: "Backup", directoryHint: .isDirectory)
        let files = FileManager.default
        try files.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let backup = root.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try files.createDirectory(at: backup, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        return backup
    }
}
