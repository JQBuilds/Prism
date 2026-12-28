import AppKit
import Darwin
import PrismCore
import PrismServiceStatus
import PrismUI

@main
@MainActor
struct PrismMain {
    static func main() async {
        PrismUpdateInstaller.confirmLaunchIfPending()
        if CommandLine.arguments.dropFirst().first == "--check-github-preview" {
            guard CommandLine.arguments.count == 3,
                  let current = PrismSemanticVersion(CommandLine.arguments[2]) else {
                print("Usage: Prism --check-github-preview CURRENT_SEMVER")
                exit(2)
            }
            do {
                let release = try await PrismUpdateService().checkPreview(newerThan: current, using: .systemObservation)
                if let release {
                    print("preview-verified \(release.tagName) (SHA-256 matched; manual download only)")
                    print(release.htmlURL.absoluteString)
                } else { print("no-newer-installable-preview") }
            } catch {
                print("preview-check-failed: \(error)")
                exit(1)
            }
            return
        }
        let launch = VisualLaunch(arguments: ProcessInfo.processInfo.arguments)
        if !launch.allowsParallelLaunch, let bundleID = Bundle.main.bundleIdentifier,
           NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).contains(where: {
               $0.processIdentifier != getpid() && !$0.isTerminated
           }) { return }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = PrismAppDelegate(launch: launch)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
final class PrismAppDelegate: NSObject, NSApplicationDelegate {
    private let launch: VisualLaunch
    private var statusBar: StatusBarController?
    private var monitor: PrismMonitorCoordinator?
    private var startup: Task<Void, Never>?
    private var terminationSignal: DispatchSourceSignal?
    private var isTerminating = false
    private var terminationReplySent = false

    fileprivate init(launch: VisualLaunch) {
        self.launch = launch
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        installTerminationSignalHandler()
        if let scenario = launch.demoScenario {
            startup = Task { [weak self] in
                let model = await PrismVisualDemoFactory.makeModel(scenario: scenario)
                guard let self, !Task.isCancelled else { return }
                self.launch.apply(to: model)
                let aggregator = OfficialStatusAggregator()
                PrismOfficialStatusPresentation.updateMenuBar(model, aggregator: aggregator, now: .now)
                let statusBar = StatusBarController(model: model, isVisualDemo: true)
                self.statusBar = statusBar
                model.actions.onOpenSettings = { [weak statusBar] in statusBar?.openSettings() }
                model.actions.onQuit = { NSApp.terminate(nil) }
                model.actions.onOpenOfficialURL = { PrismOfficialLinks.open($0) }
                model.actions.onSettingsChanged = { [weak model, weak statusBar] _ in
                    guard let model else { return }
                    PrismOfficialStatusPresentation.updateMenuBar(model, aggregator: aggregator, now: .now)
                    statusBar?.update()
                }
                if self.launch.demoContextMenu {
                    for _ in 0..<12 {
                        if statusBar.isAnchorReady { break }
                        try? await Task.sleep(for: .milliseconds(25))
                    }
                    guard !Task.isCancelled else { return }
                    statusBar.openVisualDemoContextMenu()
                } else if self.launch.tab == nil && (scenario == .settings || scenario == .menuBarPreview) {
                    statusBar.openSettings()
                } else {
                    Self.openDemoPanel(statusBar)
                }
            }
            return
        }

        let monitor = PrismMonitorCoordinator(isParallelLaunch: launch.allowsParallelLaunch)
        launch.apply(to: monitor.model)
        self.monitor = monitor
        let statusBar = StatusBarController(model: monitor.model)
        self.statusBar = statusBar
        monitor.didUpdate = { [weak statusBar] in statusBar?.update() }
        statusBar.visibilityChanged = { [weak monitor] in monitor?.setExpanded($0) }
        monitor.model.actions.onOpenSettings = { [weak statusBar] in statusBar?.openSettings() }
        monitor.model.actions.onQuit = { NSApp.terminate(nil) }
        startup = Task { await monitor.start() }
        if launch.tab != nil { Self.openDemoPanel(statusBar) }
    }

    /// `--ui-demo-capture` used to race the status item: `openPopover()` was
    /// called before the button had a window, so nothing opened. Wait (briefly)
    /// for the anchor, then open. The panel's own visibleFrame fallback still
    /// guarantees a fully on-screen presentation if the anchor never appears.
    private static func openDemoPanel(_ statusBar: StatusBarController) {
        Task { @MainActor in
            for _ in 0..<10 {
                if statusBar.isAnchorReady { break }
                try? await Task.sleep(for: .milliseconds(30))
            }
            guard !Task.isCancelled, !statusBar.isPanelOpen else { return }
            statusBar.openPopover()
            // A capture launch has no user behind it: if the activation churn of
            // the launch dismissed the panel, reopen once so the screenshot path
            // is deterministic.
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, !statusBar.isPanelOpen else { return }
            statusBar.openPopover()
        }
    }

    private func installTerminationSignalHandler() {
        // GUI quit already funnels through applicationShouldTerminate; forward
        // command-line `kill` (SIGTERM) to the same graceful shutdown path.
        _ = signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        let signalGate = OneShotFlag()
        source.setEventHandler {
            // Coalesced or repeated signals must not re-enter `NSApp.terminate`
            // while AppKit is already waiting for the one terminating reply.
            guard signalGate.claim() else { return }
            // This handler is itself running inside `_dispatch_main_queue_drain`.
            // Calling `NSApp.terminate(nil)` synchronously here nests
            // `_shouldTerminate` inside the drain, and its `.terminateLater`
            // reply is delivered by a @MainActor task that can only run once the
            // drain returns — a re-entrant main-queue deadlock. Hand the call to
            // the main RunLoop top level instead, so AppKit's terminating modal
            // loop starts outside the drain and the reply can be scheduled.
            MainActor.assumeIsolated { PrismTermination.request() }
        }
        source.resume()
        terminationSignal = source
    }

    func applicationWillTerminate(_ notification: Notification) {
        terminationSignal?.cancel()
        terminationSignal = nil
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        statusBar?.openPopover()
        return false
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        monitor?.syncLaunchAtLoginStatus()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !isTerminating else { return .terminateLater }
        startup?.cancel()
        statusBar?.stop()
        guard let monitor else { return .terminateNow }
        isTerminating = true
        Task { [weak self] in
            guard let self else { return }
            await self.stopMonitorBounded(monitor, within: .seconds(3))
            self.replyToTermination(sender)
        }
        return .terminateLater
    }

    /// `withTaskGroup` cannot enforce the deadline by itself: it waits for every
    /// child before returning, so a `monitor.stop()` stuck in a non-cancellable
    /// await would still keep AppKit waiting forever. Race an unstructured stop
    /// task against a deadline timer and release AppKit on whichever finishes
    /// first. The stop task is left to wind down; the process is exiting anyway.
    private func stopMonitorBounded(_ monitor: PrismMonitorCoordinator, within deadline: Duration) async {
        let gate = ResumeOnce()
        let stop = Task { @MainActor in
            await monitor.stop()
            gate.fire()
        }
        let timeout = Task {
            try? await Task.sleep(for: deadline)
            gate.fire()
        }
        await gate.wait()
        timeout.cancel()
        _ = stop
    }

    /// AppKit must receive exactly one reply for this termination request.
    private func replyToTermination(_ sender: NSApplication) {
        guard !terminationReplySent else { return }
        terminationReplySent = true
        sender.reply(toApplicationShouldTerminate: true)
    }
}

/// Requests a graceful AppKit termination from the main RunLoop top level.
/// Never call `NSApp.terminate(nil)` from inside a dispatch/main-actor drain or
/// an update task: `applicationShouldTerminate` returns `.terminateLater` and
/// its reply needs the main actor to run again, which deadlocks when terminate
/// is nested inside that same drain (observed during in-app update install).
@MainActor
enum PrismTermination {
    static func request() {
        CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) {
            MainActor.assumeIsolated { NSApp.terminate(nil) }
        }
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }
}

/// Lock-protected single-shot continuation that lets a graceful shutdown race a
/// hard deadline without a structured task group (which would wait on a stuck
/// child). Resuming more than once is a no-op, so `sender.reply` can never be
/// reached twice through this gate.
private final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?
    private var fired = false

    func wait() async {
        await withCheckedContinuation { continuation in
            lock.lock()
            if fired {
                lock.unlock()
                continuation.resume()
            } else {
                self.continuation = continuation
                lock.unlock()
            }
        }
    }

    func fire() {
        lock.lock()
        guard !fired else {
            lock.unlock()
            return
        }
        fired = true
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume()
    }
}

/// Thread-safe one-shot flag so duplicate or coalesced `SIGTERM` events only
/// ever start one termination request.
private final class OneShotFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false

    /// Returns true exactly once.
    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !claimed else { return false }
        claimed = true
        return true
    }
}

private struct VisualLaunch {
    let demoScenario: PrismVisualDemoFactory.Scenario?
    let appearance: AppearancePreference?
    let tab: PrismMainTab?
    let menuBarMode: PrismMenuBarMode?
    let legacyMenuBarMode: MenuBarDisplayMode?
    let allowsParallelLaunch: Bool
    let demoContextMenu: Bool
    let demoLanguage: InterfaceLanguagePreference?

    init(arguments: [String]) {
        tab = Self.value(after: "--tab", in: arguments).flatMap(PrismMainTab.init)
        appearance = Self.value(after: "--appearance", in: arguments).flatMap(AppearancePreference.init)
        let mode = Self.value(after: "--menubar-mode", in: arguments)
        menuBarMode = mode.flatMap(Self.menuBarMode)
        legacyMenuBarMode = mode.flatMap(MenuBarDisplayMode.init)
        let isDemo = arguments.contains("--ui-demo-capture")
        demoContextMenu = isDemo && arguments.contains("--ui-demo-context-menu")
        demoLanguage = isDemo ? Self.value(after: "--ui-demo-language", in: arguments)
            .flatMap(InterfaceLanguagePreference.init) : nil
        allowsParallelLaunch = isDemo || arguments.contains("--allow-multiple-instances")
        demoScenario = isDemo ? Self.value(after: "--ui-demo-capture", in: arguments)
            .flatMap(PrismVisualDemoFactory.Scenario.init) ?? (tab == .serviceStatus ? .serviceStatusNormal : .anomaly) : nil
    }

    @MainActor
    func apply(to model: PrismUIModel) {
        if let appearance { model.settings.appearancePreference = appearance }
        if let demoLanguage { model.settings.interfaceLanguage = demoLanguage }
        if let menuBarMode { menuBarMode.apply(to: &model.settings.menuBarConfiguration) }
        else if let legacyMenuBarMode { model.settings.menuBarDisplayMode = legacyMenuBarMode }
        if let tab, model.selectedMainTab != tab {
            model.selectedDetailService = nil
            model.selectedIncident = nil
            model.selectMainTab(tab)
        }
    }

    private static func menuBarMode(_ argument: String) -> PrismMenuBarMode? {
        if let mode = PrismMenuBarMode(rawValue: argument) { return mode }
        switch argument {
        case "logo-only": return .logoOnly
        case "logo-latency": return .logoLatency
        case "logo-single-dot": return .logoSingleDot
        case "single-dot", "logo-latency-single-dot": return .singleDot
        case "multi-dot", "logo-latency-multi-dot": return .multiDot
        case "matrix", "logo-latency-matrix": return .matrix2x2
        case "stacked", "below-latency": return .belowLatency
        default: return nil
        }
    }

    private static func value(after flag: String, in arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else { return nil }
        let value = arguments[index + 1]
        return value.hasPrefix("--") ? nil : value
    }
}
