import Foundation
import Testing
@testable import PrismApp

private let fixtureAppSource = #"""
import AppKit
import Foundation

final class FixtureDelegate: NSObject, NSApplicationDelegate {
    private var started = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard !started else { return }
        started = true
        let bundle = Bundle.main.bundleURL
        let data = bundle.deletingLastPathComponent().appendingPathComponent("Data", isDirectory: true)
        try? FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let state: [String: Any] = ["pid": Int(ProcessInfo.processInfo.processIdentifier), "version": version]
        if let bytes = try? JSONSerialization.data(withJSONObject: state) {
            try? bytes.write(to: data.appendingPathComponent("state-\(version).json"), options: .atomic)
        }
        let marker = bundle.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Updates/Launch/pending")
        if let pending = try? String(contentsOf: marker, encoding: .utf8), pending == "pending" {
            try? Data(version.utf8).write(to: marker, options: .atomic)
        }
        // Version 1.0.0 is the old app: terminate through the main RunLoop top
        // level with a delayed AppKit reply, mirroring PrismTermination and the
        // terminateLater deadlock regression. Version 2.0.0 stays running.
        if version == "1.0.0" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) {
                    NSApp.terminate(nil)
                }
                CFRunLoopWakeUp(CFRunLoopGetMain())
            }
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(150))
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = FixtureDelegate()
app.delegate = delegate
app.run()
"""#

private struct FixtureState: Decodable, Equatable {
    let pid: Int32
    let version: String
}

private func runProcess(_ executable: String, _ arguments: [String]) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
    #expect(process.terminationStatus == 0)
}

private func buildFixtureBinary(in root: URL) throws -> URL {
    let source = root.appending(path: "Fixture.swift")
    let binary = root.appending(path: "FixtureApp")
    try Data(fixtureAppSource.utf8).write(to: source)
    try runProcess("/usr/bin/swiftc", ["-O", "-framework", "AppKit", "-o", binary.path, source.path])
    return binary
}

private func makeFixtureApp(
    named name: String, version: String, build: String, binary: URL, in directory: URL, includeExecutable: Bool = true
) throws -> URL {
    let app = directory.appending(path: name, directoryHint: .isDirectory)
    let macOS = app.appending(path: "Contents/MacOS", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
    if includeExecutable {
        let executable = macOS.appending(path: "FixtureApp")
        try FileManager.default.copyItem(at: binary, to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
    }
    let plist: [String: Any] = [
        "CFBundleIdentifier": "com.jqbuilds.PrismUpdateFixture",
        "CFBundleExecutable": "FixtureApp",
        "CFBundlePackageType": "APPL",
        "CFBundleShortVersionString": version,
        "CFBundleVersion": build,
    ]
    let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
    try data.write(to: app.appending(path: "Contents/Info.plist"))
    try runProcess("/usr/bin/codesign", ["--force", "--sign", "-", app.path])
    return app
}

private func readState(_ url: URL) -> FixtureState? {
    guard let data = try? Data(contentsOf: url) else { return nil }
    return try? JSONDecoder().decode(FixtureState.self, from: data)
}

private func waitFor(
    timeout: Duration = .seconds(10), _ condition: @escaping @Sendable () async -> Bool
) async throws {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while ContinuousClock.now < deadline {
        if await condition() { return }
        try await Task.sleep(for: .milliseconds(40))
    }
    Issue.record("Timed out waiting for fixture condition")
}

private func processAlive(_ pid: Int32) -> Bool {
    kill(pid, 0) == 0
}

private func bundleVersion(_ app: URL) throws -> String? {
    let data = try Data(contentsOf: app.appending(path: "Contents/Info.plist"))
    let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
    return plist?["CFBundleShortVersionString"] as? String
}

private func backupEntries(_ root: URL) -> [String] {
    let backup = root.appending(path: "Updates/Backup", directoryHint: .isDirectory)
    return (try? FileManager.default.contentsOfDirectory(atPath: backup.path)) ?? []
}

private func launchOldFixture(at app: URL) throws -> (process: Process, pid: Int32, stateURL: URL, dataDirectory: URL) {
    let process = Process()
    process.executableURL = app.appending(path: "Contents/MacOS/FixtureApp")
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    let dataDirectory = app.deletingLastPathComponent().appending(path: "Data", directoryHint: .isDirectory)
    let stateURL = dataDirectory.appending(path: "state-1.0.0.json")
    let deadline = Date().addingTimeInterval(5)
    while Date() < deadline {
        if let state = readState(stateURL) { return (process, state.pid, stateURL, dataDirectory) }
        Thread.sleep(forTimeInterval: 0.02)
    }
    throw NSError(domain: "Fixture", code: 1, userInfo: [NSLocalizedDescriptionKey: "old fixture did not write state"])
}

private func cleanupFixture(root: URL, pids: [Int32]) {
    for pid in pids where pid > 0 && processAlive(pid) {
        kill(pid, SIGKILL)
    }
    try? FileManager.default.removeItem(at: root)
}

/// Real packaged A→B test with an isolated fixture bundle ID, isolated data
/// directory, mock Info.plist versions, and the actual helper script. It
/// validates old process exit, swap, relaunch, new PID/version, settings
/// preservation and backup cleanup.
@Test func realPackagedAtoBSwapRelaunchesNewVersionAndPreservesSettings() async throws {
    let root = URL(fileURLWithPath: "/private/tmp/prism-update-real-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let binary = try buildFixtureBinary(in: root)
    let applications = root.appending(path: "Applications", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: applications, withIntermediateDirectories: true)
    let oldApp = try makeFixtureApp(named: "Fixture.app", version: "1.0.0", build: "1", binary: binary, in: applications)
    let staging = root.appending(path: "Staging/job", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
    let newApp = try makeFixtureApp(named: "Fixture.app", version: "2.0.0", build: "2", binary: binary, in: staging)

    let launched = try launchOldFixture(at: oldApp)
    let settingsURL = launched.dataDirectory.appending(path: "settings.json")
    try Data("{\"fixtureSetting\":\"preserved\"}".utf8).write(to: settingsURL)
    var cleanupPIDs = [launched.pid]

    _ = try PrismUpdateInstaller.scheduleInstall(
        stagedApp: newApp, installedApp: oldApp, parentPID: launched.pid, relaunch: true,
        launchTimeout: .seconds(10), backupParentDirectory: root.appending(path: "Updates", directoryHint: .isDirectory)
    )
    launched.process.waitUntilExit()
    #expect(launched.process.terminationStatus == 0)

    let newStateURL = launched.dataDirectory.appending(path: "state-2.0.0.json")
    try await waitFor { readState(newStateURL) != nil }
    let newState = try #require(readState(newStateURL))
    cleanupPIDs.append(newState.pid)
    #expect(newState.version == "2.0.0")
    #expect(newState.pid != launched.pid)
    #expect(try bundleVersion(oldApp) == "2.0.0")
    #expect(processAlive(newState.pid))
    #expect(!processAlive(launched.pid))
    #expect(try Data(contentsOf: settingsURL) == Data("{\"fixtureSetting\":\"preserved\"}".utf8))
    try await waitFor { backupEntries(root).isEmpty }

    cleanupFixture(root: root, pids: cleanupPIDs)
}

/// Real packaged rollback test: the staged app cannot launch, so the helper
/// must restore and reopen the old bundle, clean the backup, and leave the
/// settings file intact.
@Test func realPackagedFailedLaunchRollsBackToOldBundle() async throws {
    let root = URL(fileURLWithPath: "/private/tmp/prism-update-rollback-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let binary = try buildFixtureBinary(in: root)
    let applications = root.appending(path: "Applications", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: applications, withIntermediateDirectories: true)
    let oldApp = try makeFixtureApp(named: "Fixture.app", version: "1.0.0", build: "1", binary: binary, in: applications)
    let staging = root.appending(path: "Staging/job", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
    let brokenNewApp = try makeFixtureApp(
        named: "Fixture.app", version: "2.0.0", build: "2", binary: binary, in: staging, includeExecutable: false
    )

    let launched = try launchOldFixture(at: oldApp)
    let settingsURL = launched.dataDirectory.appending(path: "settings.json")
    try Data("{\"fixtureSetting\":\"rollback\"}".utf8).write(to: settingsURL)
    var cleanupPIDs = [launched.pid]

    _ = try PrismUpdateInstaller.scheduleInstall(
        stagedApp: brokenNewApp, installedApp: oldApp, parentPID: launched.pid, relaunch: true,
        launchTimeout: .seconds(2), backupParentDirectory: root.appending(path: "Updates", directoryHint: .isDirectory)
    )
    launched.process.waitUntilExit()

    // The helper must restore the old bundle and reopen it with a new PID.
    try await waitFor(timeout: .seconds(8)) {
        guard let state = readState(launched.stateURL) else { return false }
        return state.version == "1.0.0" && state.pid != launched.pid
    }
    let restored = try #require(readState(launched.stateURL))
    cleanupPIDs.append(restored.pid)
    #expect(try bundleVersion(oldApp) == "1.0.0")
    #expect(try Data(contentsOf: settingsURL) == Data("{\"fixtureSetting\":\"rollback\"}".utf8))
    try await waitFor { backupEntries(root).isEmpty }

    cleanupFixture(root: root, pids: cleanupPIDs)
}
