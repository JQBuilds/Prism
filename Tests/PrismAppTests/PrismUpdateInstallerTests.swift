import Foundation
import Testing
@testable import PrismApp

private func makeBundle(at parent: URL, name: String, version: String) throws -> URL {
    let app = parent.appending(path: name, directoryHint: .isDirectory)
    let contents = app.appending(path: "Contents", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
    let plist = try PropertyListSerialization.data(fromPropertyList: [
        "CFBundleIdentifier": "com.jqbuilds.Prism",
        "CFBundleShortVersionString": version,
    ], format: .xml, options: 0)
    try plist.write(to: contents.appending(path: "Info.plist"))
    return app
}

private func bundleVersion(of app: URL) throws -> String? {
    let data = try Data(contentsOf: app.appending(path: "Contents/Info.plist"))
    let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
    return plist?["CFBundleShortVersionString"] as? String
}

private func runHelper(
    installed: URL, staged: URL, backupRoot: URL, parentPID: pid_t
) throws -> Int32 {
    let backup = backupRoot.appending(path: "Prism.app")
    let script = staged.deletingLastPathComponent().appending(path: "install.sh")
    try Data(PrismUpdateInstaller.helperScript.utf8).write(to: script)
    let helper = Process()
    helper.executableURL = URL(fileURLWithPath: "/bin/sh")
    helper.arguments = [
        script.path, String(parentPID), installed.path, staged.path, backup.path, "0", backupRoot.path,
    ]
    helper.standardInput = FileHandle.nullDevice
    helper.standardOutput = FileHandle.nullDevice
    helper.standardError = FileHandle.nullDevice
    try helper.run()
    helper.waitUntilExit()
    return helper.terminationStatus
}

@Test func installerSwapReplacesOnlyTheAppBundleAndPreservesUserData() throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appending(path: UUID().uuidString)
    try files.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? files.removeItem(at: root) }

    let installed = try makeBundle(at: root.appending(path: "Applications"), name: "Prism.app", version: "1.2.0")
    let staged = try makeBundle(at: root.appending(path: "Staging/job"), name: "Prism.app", version: "1.3.0")
    let backupRoot = root.appending(path: "Backup/job")
    try files.createDirectory(at: backupRoot, withIntermediateDirectories: true)

    let userData = root.appending(path: "Application Support/Prism")
    try files.createDirectory(at: userData, withIntermediateDirectories: true)
    let settings = userData.appending(path: "settings.json")
    let history = userData.appending(path: "history.sqlite")
    try Data("{\"launchAtLogin\":true}".utf8).write(to: settings)
    try Data("history".utf8).write(to: history)

    try PrismUpdateInstaller.performSwap(
        installedApp: installed, stagedApp: staged, backupApp: backupRoot.appending(path: "Prism.app")
    )

    #expect(try bundleVersion(of: installed) == "1.3.0")
    #expect(try Data(contentsOf: settings) == Data("{\"launchAtLogin\":true}".utf8))
    #expect(try Data(contentsOf: history) == Data("history".utf8))
    #expect(!files.fileExists(atPath: backupRoot.path))
}

@Test func helperScriptWaitsForParentSwapsBundleAndRemovesBackup() throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appending(path: UUID().uuidString)
    try files.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? files.removeItem(at: root) }

    let installed = try makeBundle(at: root.appending(path: "Applications"), name: "Prism.app", version: "1.2.0")
    let staged = try makeBundle(at: root.appending(path: "Staging/job"), name: "Prism.app", version: "1.3.0")
    let backupRoot = root.appending(path: "Backup/job")
    try files.createDirectory(at: backupRoot, withIntermediateDirectories: true)

    let parent = Process()
    parent.executableURL = URL(fileURLWithPath: "/bin/sleep")
    parent.arguments = ["0.2"]
    try parent.run()
    let status = try runHelper(
        installed: installed, staged: staged, backupRoot: backupRoot, parentPID: parent.processIdentifier
    )
    parent.waitUntilExit()

    #expect(status == 0)
    #expect(try bundleVersion(of: installed) == "1.3.0")
    #expect(!files.fileExists(atPath: backupRoot.path))
}

@Test func helperScriptRestoresOriginalBundleWhenStagedAppIsMissing() throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appending(path: UUID().uuidString)
    try files.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? files.removeItem(at: root) }

    let installed = try makeBundle(at: root.appending(path: "Applications"), name: "Prism.app", version: "1.2.0")
    let stageRoot = root.appending(path: "Staging/job")
    try files.createDirectory(at: stageRoot, withIntermediateDirectories: true)
    let missingStaged = stageRoot.appending(path: "Prism.app")
    let backupRoot = root.appending(path: "Backup/job")
    try files.createDirectory(at: backupRoot, withIntermediateDirectories: true)

    let status = try runHelper(
        installed: installed, staged: missingStaged, backupRoot: backupRoot, parentPID: 999_999
    )

    #expect(status == 1)
    #expect(try bundleVersion(of: installed) == "1.2.0")
    #expect(!files.fileExists(atPath: backupRoot.path))
}

@Test func installerRejectsUnpackagedRunningInstance() throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appending(path: UUID().uuidString)
    try files.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? files.removeItem(at: root) }

    let staged = try makeBundle(at: root.appending(path: "Staging/job"), name: "Prism.app", version: "1.3.0")
    #expect(throws: PrismUpdateInstaller.InstallError.notPackagedApp) {
        try PrismUpdateInstaller.scheduleInstall(
            stagedApp: staged, installedApp: root, parentPID: 1, relaunch: false
        )
    }
}
