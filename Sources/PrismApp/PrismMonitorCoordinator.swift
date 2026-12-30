import AppKit
import CryptoKit
import Foundation
import Network
import PrismCore
import PrismMetrics
import PrismNetworking
import PrismProxy
import PrismServiceStatus
import PrismStorage
import PrismUI
import UniformTypeIdentifiers

@MainActor
final class PrismMonitorCoordinator {
    private static let keyAccount = "path-hmac-key-v1"
    private static let controllerAccount = "manual-controller-v1"
    private static let optionsKey = "prism.notifications.v1"
    private static let chartLookback: TimeInterval = 86_400
    private static let lastAutoCheckKey = "prism.updates.lastAutoCheckAt"

    let model: PrismUIModel
    var didUpdate: (() -> Void)?

    private let settingsStore = SettingsStore()
    private let defaults = UserDefaults.standard
    private let secrets: any KeychainSecretStoreProtocol
    private let metrics = PrismMetricsCalculator()
    private let icmp = UnprivilegedICMPProber()
    private let notifications = PrismNotificationManager()
    private lazy var loginItems = PrismLoginItemManager()
    private var loginItemNotice: String?
    private let updates = PrismUpdateService()
    private var updateTask: (id: UUID, task: Task<Void, Never>, automatic: Bool)?
    private let isParallelLaunch: Bool
    private let officialAggregator = OfficialStatusAggregator()
    private let officialCrossDiagnoser = OfficialStatusCrossDiagnoser()
    private let officialHistoryEngine = StatusHistoryEngine()
    private var officialStore: (any OfficialStatusStoreProtocol)?
    private var officialService: OfficialStatusService?
    private var officialPollingTask: Task<Void, Never>?
    private var officialHistoryTask: Task<Void, Never>?
    private var officialRefreshTask: Task<Void, Never>?
    private var requestedOfficialMode: OfficialStatusPollingMode = .paused
    private var officialStartupPending = true
    private var completedProbeRevision: UInt64 = 0

    private var inspector: PrismProxyInspector?
    private var engine: PrismProbeEngine?
    private var scheduler: ProbeScheduler?
    private var history: LocalHistoryStore?
    private var pathObserver: NetworkPathObserver?
    private var path: NetworkPathState?

    private var jobs: [ServiceID: ProbeScheduler.Job] = [:]
    private var expectedEpochs: [ServiceID: RouteEpochID] = [:]
    private var pendingNodeChanges: [ServiceID: ResolvedRoute] = [:]
    private var samples: [ServiceID: [ProbeSample]] = [:]
    private var appliedSettings: AppSettings
    private var stateVersion: UInt64 = 0
    private var historyVersion: UInt64 = 0
    private var needsSnapshot = false
    private var needsJobs = false

    private var isExpanded = false
    private var isSleeping = false
    private var isStopped = false
    private var refreshingServices = Set<ServiceID>()
    private var highFrequencyUntil: ContinuousClock.Instant?
    private var icmpEpoch = UUID()
    private var icmpResolutionKey: String?
    private var entryVerifiedReachable = false
    private var lastRetention = Date.distantPast

    private var streams: [Task<Void, Never>] = []
    private var workspaceObservers: [any NSObjectProtocol] = []
    private var reconcileTask: Task<Void, Never>?
    private var settingsTask: Task<Void, Never>?
    private var settingsPending = false
    private var retentionPending = false
    private var secretTask: Task<Void, Never>?
    private var wakeTask: Task<Void, Never>?
    private var refreshTimeout: Task<Void, Never>?
    private var highFrequencyExpiry: Task<Void, Never>?
    private var countdownTask: Task<Void, Never>?
    private var openRefreshTask: Task<Void, Never>?
    private var lastOpenRefreshAt = Date.distantPast
    private var icmpLoop: Task<Void, Never>?
    private var manualRuns: [ServiceID: (id: UUID, task: Task<Void, Never>)] = [:]

    init(isParallelLaunch: Bool = false) {
        self.isParallelLaunch = isParallelLaunch
        // A separately signed test instance must not prompt for or replace the installed app's secrets.
        secrets = isParallelLaunch ? InMemoryKeychainSecretStore() : KeychainSecretStore()
        let settings = settingsStore.load()
        let options = defaults.data(forKey: Self.optionsKey)
            .flatMap { try? JSONDecoder().decode(PrismNotificationOptions.self, from: $0) } ?? .init()
        appliedSettings = settings
        model = PrismUIModel(settings: settings, notificationOptions: options)
        model.updateTrustStatus = PrismUpdateService.evaluateRunningAppTrust()
        PrismUpdateService.cleanupStaleUpdateFiles()
        if model.updateRepository == nil { model.updateState = .notConfigured }
        model.icmpStatus = .unavailable(settings.isICMPEnabled ? .entryHostUnidentified : .disabled)
        bindActions()
    }

    func start() async {
        syncLaunchAtLoginStatus()
        notifications.configure(settings: model.settings, options: model.notificationOptions, requestAccess: false)
        notifications.onAuthorizationUnavailable = { [weak self] in
            self?.model.operationNotice = "Prism 未获通知权限。可在系统设置中允许通知。"
        }
        notifications.setSuspended(model.isPaused)
        observeWorkspace()
        await startOfficialStatus()
        guard !isStopped, !Task.isCancelled else { return }
        let bootstrap = Task.detached(priority: .utility) { [secrets] in
            let key = try? await Self.installationKey(in: secrets)
            let configured = (try? await secrets.readSecret(for: Self.controllerAccount)) != nil
            let history = try? LocalHistoryStore()
            return (key, configured, history)
        }
        let (key, configured, store) = await bootstrap.value
        guard !isStopped, !Task.isCancelled else { return }
        if key == nil { model.operationNotice = "钥匙串不可用，本次运行使用临时路径标识。" }
        if store == nil { model.operationNotice = "本地历史库不可用，本次运行仅保留内存样本。" }
        if secretTask == nil { model.controllerSecretConfigured = configured }
        history = store
        await maintainHistory()
        if let store, model.settings.retentionPolicy != .disabled {
            let revision = historyVersion
            let now = Date.now
            for service in ServiceID.allCases {
                let recent = try? await store.samples(
                    for: service, endpointID: nil, routeEpochID: nil,
                    in: now.addingTimeInterval(-Self.chartLookback)...now
                )
                guard !isStopped, !Task.isCancelled else { return }
                if historyVersion == revision { samples[service] = recent }
            }
            publishChart()
        }

        let discovery = ProxyDiscoveryCoordinator(secretStore: secrets, secretAccount: Self.controllerAccount)
        let inspector = PrismProxyInspector(settings: model.settings, discovery: discovery, pathKey: key ?? SymmetricKey(size: .bits256))
        let engine = PrismProbeEngine(inspector: inspector)
        let scheduler = ProbeScheduler(engine: engine)
        let changes = await inspector.routeChanges()
        guard !isStopped, !Task.isCancelled else { return }
        self.inspector = inspector
        self.engine = engine
        self.scheduler = scheduler
        await inspector.setPollingInterval(inspectorPollingInterval)
        await scheduler.setPaused(model.isPaused)
        await scheduler.setSleeping(isSleeping)

        let observer = NetworkPathObserver()
        pathObserver = observer
        streams.append(Task { [weak self] in
            for await change in changes { await self?.routeChanged(change) }
        })
        streams.append(Task { [weak self] in
            for await sample in scheduler.samples { await self?.receive(sample) }
        })
        streams.append(Task { [weak self] in
            for await state in observer.updates { await self?.pathChanged(state) }
        })
        streams.append(Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(30)) } catch { break }
                await self?.maintenanceTick()
            }
        })
    }

    func stop() async {
        guard !isStopped else { return }
        isStopped = true
        notifications.setSuspended(true)
        notifications.setOfficialSuspended(true)
        pathObserver?.cancel()
        for observer in workspaceObservers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        workspaceObservers.removeAll()
        let pending = streams + [reconcileTask, wakeTask, refreshTimeout, highFrequencyExpiry, countdownTask,
                                 openRefreshTask, icmpLoop,
                                 officialPollingTask, officialHistoryTask, officialRefreshTask, updateTask?.task].compactMap { $0 }
        for task in pending { task.cancel() }
        cancelManual()
        await officialService?.shutdown()
        await scheduler?.stop()
        await inspector?.stopMonitoring()
        await icmp.reset()
        for task in pending { await task.value }
        await settingsTask?.value
        await secretTask?.value
    }

    func setExpanded(_ expanded: Bool) {
        isExpanded = expanded
        if expanded {
            publishChart()
            updateCountdown()
            refreshForOpenedPanel()
        } else {
            countdownTask?.cancel()
            countdownTask = nil
            requestReconcile(snapshot: false)
        }
        updateInspectorPolling()
        officialTabChanged()
    }

    /// Opening the panel must feel live. Reconcile only shortens the cadence
    /// (collapsed 60 s → expanded 15 s), but existing jobs keep a due time up to
    /// 15 s after their last launch; waiting for it left the panel showing
    /// data that could be up to a minute old until the user pressed Refresh.
    /// Kick every idle job immediately, then reconcile the fresh controller
    /// snapshot and expanded cadence in parallel. Throttled so rapid open/close
    /// toggles cannot fire extra probe rounds.
    private func refreshForOpenedPanel() {
        guard canProbe, !model.settings.enabledServices.isEmpty else {
            requestReconcile(snapshot: false)
            return
        }
        guard openRefreshTask == nil else { return }
        let now = Date.now
        guard now.timeIntervalSince(lastOpenRefreshAt) >= 2 else {
            requestReconcile(snapshot: false)
            return
        }
        lastOpenRefreshAt = now
        openRefreshTask = Task { [weak self] in
            guard let self else { return }
            defer { self.openRefreshTask = nil }
            // Kick idle jobs first so a slow controller read can never delay
            // the first fresh readings; show the checking state meanwhile.
            let kicked = await self.scheduler?.refreshNow() ?? []
            self.beginRefreshing(kicked)
            await self.refreshRoutes()
            // If the controller snapshot fetch failed, the jobs still carry the
            // collapsed interval; reconcile against the cached snapshot so the
            // expanded cadence takes effect without another controller read.
            self.requestReconcile(snapshot: false)
        }
    }

    /// Snapshot cadence for the local controller endpoints. Paused monitoring is
    /// handled by stopping `PrismProxyInspector` entirely; this interval only
    /// covers the running states.
    private var inspectorPollingInterval: Duration {
        // Selector/route changes must be detected within 1-2 seconds even when
        // the panel is collapsed. Controller reads are local, tiny, and
        // coalesced; external probe traffic is unchanged.
        if model.settings.isEnergySavingEnabled { return .seconds(2) }
        return .milliseconds(1_500)
    }

    private func updateInspectorPolling() {
        guard let inspector else { return }
        let interval = inspectorPollingInterval
        Task { await inspector.setPollingInterval(interval) }
    }

    private var canProbe: Bool {
        !isStopped && !isSleeping && !model.isPaused && path?.isOnline == true
    }

    private var intervalSeconds: Double {
        let settings = model.settings
        if highFrequencyUntil != nil { return 6 }
        if settings.isEnergySavingEnabled { return Self.interval(settings.energySavingProbeIntervalSeconds, default: 120) }
        return isExpanded
            ? Self.interval(settings.expandedProbeIntervalSeconds, default: 15)
            : Self.interval(settings.collapsedProbeIntervalSeconds, default: 60)
    }

    private static func interval(_ value: Double, default fallback: Double) -> Double {
        value.isFinite && value > 0 ? max(1, min(value, 3_600)) : fallback
    }

    private func requestReconcile(snapshot: Bool) {
        guard !isStopped, !isSleeping, path?.isOnline == true, inspector != nil else { return }
        needsJobs = true
        needsSnapshot = snapshot || needsSnapshot
        guard reconcileTask == nil else { return }
        reconcileTask = Task { [weak self] in await self?.reconcile() }
    }

    private func reconcile() async {
        defer { reconcileTask = nil }
        guard let inspector, let scheduler else { return }
        while needsJobs, !isStopped, !isSleeping, path?.isOnline == true, !Task.isCancelled {
            let refreshSnapshot = needsSnapshot
            let version = stateVersion
            let settings = model.settings
            let timeout = Duration.seconds(Self.interval(settings.probeTimeoutSeconds, default: 8))
            needsJobs = false
            needsSnapshot = false
            var snapshot = model.proxySnapshot
            if refreshSnapshot || snapshot == nil {
                await inspector.updateSettings(settings)
                guard let fresh = try? await inspector.snapshot() else { continue }
                snapshot = fresh
            }
            guard let snapshot else { continue }
            let interval = Duration.seconds(intervalSeconds)
            let catalog = DefaultProbeCatalog.endpoints(antigravityChannel: settings.antigravityChannel)
            var replacements: [ServiceID: ProbeScheduler.Job] = [:]
            for endpoint in catalog where !endpoint.isAuxiliary && settings.enabledServices.contains(endpoint.serviceID) {
                let service = endpoint.serviceID
                guard let route = snapshot.serviceRoutes[service],
                      expectedEpochs[service].map({ $0 == route.routeEpochID }) != false else { continue }
                let transport: ProbeTransportRoute
                if !refreshSnapshot, let existing = jobs[service] {
                    transport = existing.transport
                } else {
                    transport = await inspector.resolveTransportRoute(for: endpoint, settings: settings, snapshot: snapshot)
                }
                replacements[service] = .init(endpoint: endpoint, transport: transport, route: route, interval: interval, timeout: timeout)
            }
            guard version == stateVersion, !isStopped, !isSleeping, path?.isOnline == true else {
                needsSnapshot = needsSnapshot || refreshSnapshot
                continue
            }
            let routesChanged = replacements.count != jobs.count || replacements.contains { service, job in
                jobs[service]?.route.routeEpochID != job.route.routeEpochID || jobs[service]?.endpoint.id != job.endpoint.id
            }
            let snapshotChanged = model.proxySnapshot.map { Self.snapshotChanged($0, snapshot) } ?? true
            jobs = replacements
            if model.proxySnapshot != snapshot && snapshotChanged { model.proxySnapshot = snapshot }
            for (service, previous) in pendingNodeChanges {
                guard let current = replacements[service]?.route, current.evidenceLevel != .unknown else { continue }
                pendingNodeChanges[service] = nil
                notifications.routeChanged(service: service, confirmed: current.pathID != previous.pathID)
            }
            await scheduler.replaceJobs(Array(replacements.values))
            if routesChanged || snapshotChanged || !refreshSnapshot { await updateWindows() }
        }
    }

    private static func snapshotChanged(_ old: ProxySnapshot, _ new: ProxySnapshot) -> Bool {
        old.sourceKind != new.sourceKind || old.mode != new.mode || old.controllerVersion != new.controllerVersion
            || old.isProxyPortConfigured != new.isProxyPortConfigured || old.isControllerReachable != new.isControllerReachable
            || old.tunEnabled != new.tunEnabled || old.tunStack != new.tunStack
            || old.mixedPort != new.mixedPort || old.httpPort != new.httpPort || old.socksPort != new.socksPort
            || old.statusSummary != new.statusSummary || old.primaryDisplayNode != new.primaryDisplayNode
            || old.isMultiNodeSplit != new.isMultiNodeSplit || old.serviceRoutes.keys != new.serviceRoutes.keys
            || new.serviceRoutes.contains { service, route in
                guard let before = old.serviceRoutes[service] else { return true }
                return before.routeEpochID != route.routeEpochID || before.pathID != route.pathID
                    || before.evidenceLevel != route.evidenceLevel || before.displayNodeName != route.displayNodeName
                    || before.displayGroupChain != route.displayGroupChain || before.note != route.note
            }
    }

    private func routeChanged(_ event: RouteChangeEvent) async {
        guard !isStopped else { return }
        let service = event.serviceID
        stateVersion &+= 1
        expectedEpochs[service] = event.routeEpochID
        if let old = jobs[service]?.route, old.routeEpochID == event.previousEpochID,
           event.reason == .pathChanged, old.evidenceLevel != .unknown, model.settings.enabledServices.contains(service) {
            pendingNodeChanges[service] = old
        } else if event.reason != .pathChanged {
            pendingNodeChanges[service] = nil
        }
        if model.serviceWindows[service]?.routeEpochID == event.previousEpochID { model.serviceWindows[service] = nil }
        if jobs[service]?.route.routeEpochID == event.previousEpochID { jobs[service] = nil }
        model.coldConnectResults[service] = nil
        model.auxiliaryResults[service] = nil
        notifications.routeChanged(service: service, confirmed: false)
        await scheduler?.invalidateRoute(for: service, epoch: event.previousEpochID)
        cancelManual(service)
        if refreshingServices.remove(service) != nil, refreshingServices.isEmpty { stopRefreshing() }
        await resetICMP()
        requestReconcile(snapshot: true)
        didUpdate?()
    }

    private func pathChanged(_ next: NetworkPathState) async {
        let old = path
        path = next
        model.localNetworkOnline = next.isOnline
        guard !isSleeping, !isStopped else { return }
        let identityChanged = old.map {
            $0.isOnline != next.isOnline || $0.interfaces != next.interfaces
                || $0.supportsIPv4 != next.supportsIPv4 || $0.supportsIPv6 != next.supportsIPv6
        } ?? true
        guard identityChanged else { return }
        stateVersion &+= 1
        if !next.isOnline {
            updateOfficialPolling()
            await scheduler?.updateNetworkPath(next)
            guard path == next, !isSleeping, !isStopped else { return }
            await inspector?.stopMonitoring()
            notifications.networkChanged(online: false)
            stopRefreshing()
            cancelManual()
            await resetICMP()
        } else {
            if old != nil { await inspector?.networkDidChange() }
            guard path == next, !isSleeping, !isStopped else { return }
            updateOfficialPolling()
            await scheduler?.updateNetworkPath(next) { [weak self] in
                await self?.refreshRoutes()
            }
            guard path == next, !isSleeping, !isStopped else { return }
            if !model.isPaused {
                await inspector?.setPollingInterval(inspectorPollingInterval)
                await inspector?.startMonitoring(observesNetworkPath: false)
            }
            notifications.networkChanged(online: true)
            requestReconcile(snapshot: true)
            startICMPLoop()
            checkForUpdates(automatic: true)
        }
        await updateWindows()
    }

    private func refreshRoutes() async {
        requestReconcile(snapshot: true)
        await reconcileTask?.value
    }

    private func observeWorkspace() {
        let center = NSWorkspace.shared.notificationCenter
        workspaceObservers = [
            center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: nil) { [weak self] _ in
                Task { @MainActor [weak self] in await self?.sleep() }
            },
            center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: nil) { [weak self] _ in
                Task { @MainActor [weak self] in self?.wake() }
            },
        ]
    }

    private func sleep() async {
        guard !isStopped else { return }
        wakeTask?.cancel()
        isSleeping = true
        updateOfficialPolling()
        stateVersion &+= 1
        notifications.setSuspended(true)
        stopRefreshing()
        await scheduler?.setSleeping(true)
        cancelManual()
        await inspector?.stopMonitoring()
        await resetICMP()
    }

    private func wake() {
        guard isSleeping, !isStopped else { return }
        wakeTask?.cancel()
        wakeTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            guard let self, !self.isStopped else { return }
            await self.inspector?.networkDidChange()
            guard !Task.isCancelled, !self.isStopped else { return }
            let current = self.pathObserver?.currentState ?? self.path
            self.path = nil
            self.isSleeping = false
            if let current { await self.pathChanged(current) }
            await self.refreshRoutes()
            guard !Task.isCancelled, !self.isStopped, !self.isSleeping else { return }
            self.notifications.setSuspended(self.model.isPaused)
            await self.scheduler?.setSleeping(false)
        }
    }

    /// Reject late results from a cancelled/previous route generation before
    /// they can enter the chart cache, local history, or service windows.
    nonisolated static func acceptsSample(
        _ sample: ProbeSample, endpointID: String, routeEpochID: RouteEpochID
    ) -> Bool {
        sample.endpointID == endpointID && sample.routeEpochID == routeEpochID
    }

    private func receive(_ sample: ProbeSample) async {
        guard !isStopped else { return }
        let service = sample.serviceID
        guard let currentJob = jobs[service],
              Self.acceptsSample(sample, endpointID: currentJob.endpoint.id, routeEpochID: currentJob.route.routeEpochID)
        else {
            // Stale generation result: drop it silently and reconcile to the
            // current route. Offline/sleep markers are generated by the
            // scheduler for the current generation only.
            if sample.category != .localOffline, sample.category != .systemSleeping {
                requestReconcile(snapshot: true)
            }
            return
        }
        let revision = historyVersion
        let cutoff = Date.now.addingTimeInterval(-Self.chartLookback)
        samples[service, default: []].removeAll { $0.timestamp < cutoff }
        samples[service, default: []].append(sample)
        publishChart()
        if let history, model.settings.retentionPolicy != .disabled {
            do { try await history.append(sample) }
            catch { model.operationNotice = "无法写入本地历史。" }
        }
        guard revision == historyVersion, !isStopped else { return }
        guard ![.localOffline, .systemSleeping, .routeSwitchCancelled, .userCancelled].contains(sample.category) else { return }
        refreshingServices.remove(service)
        if refreshingServices.isEmpty { stopRefreshing() }
        guard let job = jobs[service], job.endpoint.id == sample.endpointID,
              job.route.routeEpochID == sample.routeEpochID else {
            requestReconcile(snapshot: true)
            return
        }
        if model.lastUpdatedAt.map({ $0 < sample.timestamp }) ?? true { model.lastUpdatedAt = sample.timestamp }
        if sample.category.countsAsSuccess { entryVerifiedReachable = true }
        let window = await statistics(for: job, now: .now)
        guard revision == historyVersion, !isStopped,
              jobs[service]?.route.routeEpochID == sample.routeEpochID,
              jobs[service]?.endpoint.id == sample.endpointID else { return }
        model.serviceWindows[service] = window
        completedProbeRevision &+= 1
        model.menuBarSampleRevisions[.aggregate] = completedProbeRevision
        if let target = MenuBarLatencyTarget(rawValue: service.rawValue) {
            model.menuBarSampleRevisions[target] = completedProbeRevision
        }
        if canProbe { notifications.observe(sample, window: window, intervalSeconds: intervalSeconds) }
        if sample.evidenceLevel == .verifiedConnection && job.route.evidenceLevel != .verifiedConnection {
            requestReconcile(snapshot: true)
        }
        await updateDiagnostics()
    }

    private func statistics(for job: ProbeScheduler.Job, now: Date) async -> ServiceWindowStats {
        let service = job.endpoint.serviceID
        let input = samples[service, default: []].filter {
            ![.localOffline, .systemSleeping, .routeSwitchCancelled, .userCancelled].contains($0.category)
        }
        let pathID = input.last(where: { $0.routeEpochID == job.route.routeEpochID && $0.endpointID == job.endpoint.id })?.pathID
            ?? job.route.pathID
        return await metrics.statistics(
            for: service, endpointID: job.endpoint.id, routeEpochID: job.route.routeEpochID,
            pathID: pathID, samples: input, now: now, probeInterval: job.interval,
            isLocalNetworkOffline: path?.isOnline == false
        )
    }

    private func updateWindows() async {
        let now = Date.now
        let version = stateVersion
        let revision = historyVersion
        for (service, job) in jobs {
            let window = await statistics(for: job, now: now)
            guard version == stateVersion, revision == historyVersion, !isStopped else { return }
            if jobs[service]?.route.routeEpochID == job.route.routeEpochID {
                let existing = model.serviceWindows[service]
                if window != existing { model.serviceWindows[service] = window }
            }
        }
        await updateDiagnostics()
    }

    private func updateDiagnostics() async {
        let windows = Array(model.serviceWindows.values)
        let snapshot = model.proxySnapshot
        let icmp = model.icmpStatus
        let findings = await metrics.diagnostics(for: windows, proxy: snapshot, icmp: icmp)
        guard !isStopped, model.icmpStatus == icmp, model.proxySnapshot == snapshot,
              Set(windows) == Set(model.serviceWindows.values) else { return }
        if model.diagnostics != findings { model.diagnostics = findings }
        updateCrossDiagnoses()
        didUpdate?()
    }

    private func publishChart() {
        if isExpanded { model.recentSamples = samples }
    }

    private func maintenanceTick() async {
        guard !isStopped, !isSleeping else { return }
        checkForUpdates(automatic: true)
        if Date.now.timeIntervalSince(lastRetention) >= 3_600 { await maintainHistory() }
        guard !model.isPaused else { return }
        requestReconcile(snapshot: true)
        await updateWindows()
    }

    private func maintainHistory() async {
        lastRetention = .now
        let policy = model.settings.retentionPolicy
        await officialService?.applyRetention(policy)
        do { try await history?.applyRetention(policy, now: lastRetention) }
        catch { model.operationNotice = "无法清理本地历史。" }
    }

    private func resetICMP() async {
        icmpEpoch = UUID()
        icmpResolutionKey = nil
        icmpLoop?.cancel()
        icmpLoop = nil
        entryVerifiedReachable = false
        let settings = model.settings
        let next: IcmpLinkStatus
        if path?.isOnline == false {
            next = .unavailable(.localOffline)
        } else if settings.isICMPEnabled {
            if settings.icmpProbeMode == .manualAuthorized,
               IcmpEntryAddress.normalizedRemoteIPv4(settings.authorizedICMPEntryHost ?? "") == nil {
                next = .unavailable(.manualEndpointInvalid)
            } else {
                next = .unavailable(.entryHostUnidentified)
            }
        } else {
            next = .unavailable(.disabled)
        }
        if model.icmpScope != nil { model.icmpScope = nil }
        if model.icmpStatus != next { model.icmpStatus = next }
        await icmp.reset()
        startICMPLoop()
    }

    private func startICMPLoop() {
        guard icmpLoop == nil, canProbe, model.settings.isICMPEnabled else { return }
        icmpLoop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.pollICMP()
                do { try await Task.sleep(for: IcmpLinkStatus.defaultProbeInterval) } catch { break }
            }
        }
    }

    private func pollICMP() async {
        guard canProbe, !jobs.isEmpty else { return }
        let epoch = icmpEpoch
        let settings = model.settings
        let transports = jobs.values.map(\.transport)
        let controllerEntry: IcmpControllerEntry
        var trustedConfigEntry: IcmpControllerEntry = .unavailable(.trustedConfigUnavailable)
        if let inspector {
            controllerEntry = await inspector.icmpEntryResolution()
            if settings.icmpTrustLocalConfig, settings.icmpProbeMode == .automatic {
                trustedConfigEntry = await inspector.trustedConfigICMPEntry()
            }
        } else {
            controllerEntry = .unavailable(.entryHostUnidentified)
        }
        guard icmpEpoch == epoch, canProbe, !Task.isCancelled else { return }
        let resolution = PrismICMPEntryPolicy.resolve(
            mode: settings.icmpProbeMode,
            enabled: settings.isICMPEnabled,
            online: path?.isOnline != false,
            authorizedHost: settings.authorizedICMPEntryHost,
            transports: transports,
            controllerEntry: controllerEntry,
            trustLocalConfig: settings.icmpTrustLocalConfig,
            trustedConfigEntry: trustedConfigEntry
        )
        var pollEpoch = epoch
        if icmpResolutionKey != resolution.sampleKey {
            await icmp.reset()
            guard icmpEpoch == epoch, canProbe, !Task.isCancelled else { return }
            pollEpoch = UUID()
            icmpEpoch = pollEpoch
            icmpResolutionKey = resolution.sampleKey
            entryVerifiedReachable = false
        }
        let status: IcmpLinkStatus
        if let reason = resolution.unavailable {
            status = .unavailable(reason)
        } else {
            status = await icmp.poll(
                entryIPv4: resolution.entryIPv4,
                approvedIPv4: resolution.approvedIPv4,
                entryID: resolution.entryID,
                pathEpoch: pollEpoch,
                httpsReachable: entryVerifiedReachable
            )
        }
        guard icmpEpoch == pollEpoch, canProbe, !Task.isCancelled else { return }
        let scope = resolution.isResolved ? resolution.scope : nil
        if model.icmpScope != scope { model.icmpScope = scope }
        if model.icmpStatus != status {
            model.icmpStatus = status
            await updateDiagnostics()
        }
    }

    private nonisolated static func installationKey(in store: any KeychainSecretStoreProtocol) async throws -> SymmetricKey {
        if let existing = try await store.readSecret(for: keyAccount), existing.count == 32 {
            return SymmetricKey(data: existing)
        }
        let key = SymmetricKey(size: .bits256)
        try await store.storeSecret(key.withUnsafeBytes { Data($0) }, for: keyAccount)
        return key
    }
}

extension PrismMonitorCoordinator {
    private func bindActions() {
        model.actions = PrismUIActions(
            onRefreshNow: { [weak self] in self?.refreshNow() },
            onTogglePause: { [weak self] in self?.togglePause() },
            onToggleHighFrequency: { [weak self] in self?.toggleHighFrequency() },
            onColdConnectProbe: { [weak self] in self?.manualProbe(service: $0, auxiliary: false) },
            onAuxiliaryProbe: { [weak self] in self?.manualProbe(service: $0, auxiliary: true) },
            onSettingsChanged: { [weak self] in self?.settingsChanged($0) },
            onNotificationOptionsChanged: { [weak self] _ in self?.persistOptions() },
            onSaveControllerSecret: { [weak self] secret in self?.updateSecret(Data(secret.utf8)) },
            onDeleteControllerSecret: { [weak self] in self?.updateSecret(nil) },
            onClearHistory: { [weak self] in self?.clearHistory() },
            onExportDiagnostics: { [weak self] in self?.exportDiagnostics() },
            onResetSettings: { [weak self] in self?.resetSettings() },
            onRefreshOfficialStatus: { [weak self] in self?.refreshOfficialStatus() },
            onOpenOfficialURL: { PrismOfficialLinks.open($0) },
            onSelectMainTab: { [weak self] _ in self?.officialTabChanged() },
            onHistoryRangeChanged: { [weak self] _ in self?.loadOfficialHistory() },
            onJumpToOfficialStatus: { [weak self] _, _ in self?.officialTabChanged() },
            onCheckForUpdates: { [weak self] in self?.checkForUpdates() },
            onInstallUpdate: { [weak self] in self?.installUpdate($0) },
            onOpenReleasePage: { url in
                if PrismUpdateURLPolicy.isAllowed(url), url.host?.lowercased() == "github.com" {
                    NSWorkspace.shared.open(url)
                }
            }
        )
    }

    private func refreshNow() {
        guard canProbe, !model.settings.enabledServices.isEmpty else { return }
        Task { [weak self] in
            guard let self else { return }
            await self.refreshRoutes()
            guard self.canProbe, !self.jobs.isEmpty else { return }
            let kicked = await self.scheduler?.refreshNow() ?? []
            self.beginRefreshing(kicked)
        }
    }

    /// Marks the services of an explicit refresh round as refreshing so the
    /// header shows the checking state and the safety timeout only covers
    /// services that were actually kicked (cooling-down or in-flight jobs are
    /// not counted, otherwise the state would linger).
    private func beginRefreshing(_ services: Set<ServiceID>, timeout: Duration = .seconds(25)) {
        guard !services.isEmpty else { return }
        refreshingServices.formUnion(services)
        if !model.isRefreshing { model.isRefreshing = true }
        refreshTimeout?.cancel()
        refreshTimeout = Task { [weak self] in
            do { try await Task.sleep(for: timeout) } catch { return }
            self?.stopRefreshing()
        }
    }

    private func stopRefreshing() {
        refreshingServices.removeAll()
        model.isRefreshing = false
        refreshTimeout?.cancel()
        refreshTimeout = nil
    }

    private func togglePause() {
        guard !isStopped else { return }
        let paused = !model.isPaused
        model.isPaused = paused
        notifications.setSuspended(paused || isSleeping)
        updateOfficialPolling()
        if paused { stopRefreshing() }
        didUpdate?()
        Task { [weak self] in
            guard let self else { return }
            await self.scheduler?.setPaused(self.model.isPaused)
            if self.model.isPaused {
                self.cancelManual()
                await self.inspector?.stopMonitoring()
                await self.resetICMP()
            } else {
                if self.path?.isOnline == false { self.notifications.networkChanged(online: false) }
                if self.path?.isOnline == true {
                    await self.inspector?.setPollingInterval(self.inspectorPollingInterval)
                    await self.inspector?.startMonitoring(observesNetworkPath: false)
                }
                self.requestReconcile(snapshot: true)
                self.startICMPLoop()
            }
        }
    }

    private func toggleHighFrequency() {
        if highFrequencyUntil != nil {
            endHighFrequency()
            return
        }
        highFrequencyUntil = .now.advanced(by: .seconds(180))
        model.isHighFrequencyMode = true
        model.highFrequencyRemainingSeconds = 180
        highFrequencyExpiry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(180)) } catch { return }
            self?.endHighFrequency()
        }
        updateCountdown()
        requestReconcile(snapshot: false)
    }

    private func endHighFrequency() {
        highFrequencyUntil = nil
        model.isHighFrequencyMode = false
        model.highFrequencyRemainingSeconds = nil
        highFrequencyExpiry?.cancel()
        highFrequencyExpiry = nil
        countdownTask?.cancel()
        countdownTask = nil
        requestReconcile(snapshot: false)
    }

    private func updateCountdown() {
        guard isExpanded, let deadline = highFrequencyUntil else { return }
        countdownTask?.cancel()
        countdownTask = Task { [weak self] in
            while !Task.isCancelled {
                let remaining = ContinuousClock.now.duration(to: deadline).components
                let seconds = max(0, Int(remaining.seconds) + (remaining.attoseconds > 0 ? 1 : 0))
                self?.model.highFrequencyRemainingSeconds = seconds
                if seconds == 0 { break }
                do { try await Task.sleep(for: .seconds(1)) } catch { break }
            }
        }
    }

    private func manualProbe(service: ServiceID, auxiliary: Bool) {
        guard canProbe, manualRuns[service] == nil, manualRuns.count < 2,
              let job = jobs[service], let inspector, let engine, let scheduler else { return }
        let endpoint = auxiliary
            ? DefaultProbeCatalog.endpoints(antigravityChannel: model.settings.antigravityChannel)
                .first { $0.serviceID == service && $0.isAuxiliary }
            : job.endpoint
        guard let endpoint else { return }
        let id = UUID()
        let task = Task { [weak self] in
            defer { self?.finishManual(service, id: id) }
            if await scheduler.cooldownRemaining(for: service) != nil { return }
            let route = auxiliary ? await inspector.estimatedRoute(for: endpoint) : job.route
            guard self?.canProbe == true, !Task.isCancelled,
                  self?.jobs[service]?.route.routeEpochID == route.routeEpochID else { return }
            let result = await engine.probe(
                endpoint: endpoint, transport: job.transport, route: route,
                connectionMode: .freshConnection, timeout: job.timeout
            )
            guard let self, self.manualRuns[service]?.id == id, self.canProbe, !Task.isCancelled,
                  self.jobs[service]?.route.routeEpochID == result.routeEpochID,
                  ![.localOffline, .systemSleeping, .routeSwitchCancelled, .userCancelled].contains(result.category)
            else { return }
            if auxiliary { self.model.auxiliaryResults[service] = result }
            else { self.model.coldConnectResults[service] = result }
        }
        manualRuns[service] = (id, task)
        if auxiliary { model.auxiliaryInProgress.insert(service) } else { model.coldConnectInProgress.insert(service) }
    }

    private func finishManual(_ service: ServiceID, id: UUID) {
        guard manualRuns[service]?.id == id else { return }
        manualRuns[service] = nil
        model.auxiliaryInProgress.remove(service)
        model.coldConnectInProgress.remove(service)
    }

    private func cancelManual(_ service: ServiceID? = nil) {
        for (key, run) in manualRuns where service == nil || key == service {
            run.task.cancel()
            finishManual(key, id: run.id)
        }
    }

    private func settingsChanged(_ settings: AppSettings) {
        let previous = appliedSettings
        appliedSettings = settings
        updatePreferencesChanged(from: previous)
        var previousWithUpdatePreferences = previous
        previousWithUpdatePreferences.updateRepository = settings.updateRepository
        previousWithUpdatePreferences.automaticallyCheckForUpdates = settings.automaticallyCheckForUpdates
        if previous != settings, previousWithUpdatePreferences == settings {
            saveSettings()
            return
        }
        stateVersion &+= 1
        model.serviceWindows = model.serviceWindows.filter { settings.enabledServices.contains($0.key) }
        if let service = model.selectedDetailService, !settings.enabledServices.contains(service) { model.selectedDetailService = nil }
        if let service = model.selectedChartService, !settings.enabledServices.contains(service) { model.selectedChartService = nil }
        for service in previous.enabledServices.subtracting(settings.enabledServices) { cancelManual(service) }
        if settings.launchAtLogin != previous.launchAtLogin {
            applyLoginItem(enabled: settings.launchAtLogin)
        }
        notifications.configure(
            settings: settings, options: model.notificationOptions,
            requestAccess: (settings.notificationsEnabled && !previous.notificationsEnabled)
                || (settings.officialNotificationSubscription.enabled && !previous.officialNotificationSubscription.enabled)
        )
        updateOfficialPolling()
        publishOfficialMenuBar()
        updateCrossDiagnoses()
        notifications.observeOfficial(model.providerSnapshots, now: .now)
        if settings.retentionPolicy != previous.retentionPolicy {
            retentionPending = true
            if settings.retentionPolicy == .disabled {
                let cutoff = Date.now.addingTimeInterval(-PrismMetricsCalculator.windowDurationSeconds)
                historyVersion &+= 1
                samples = samples.mapValues { $0.filter { $0.timestamp >= cutoff } }
                publishChart()
                resetOfficialHistoryProjection()
            }
        }
        if previous.isICMPEnabled != settings.isICMPEnabled
            || previous.allowedICMPEntryHost != settings.allowedICMPEntryHost
            || previous.icmpProbeMode != settings.icmpProbeMode
            || previous.icmpTrustLocalConfig != settings.icmpTrustLocalConfig {
            Task { [weak self] in await self?.resetICMP() }
        }
        if previous.isEnergySavingEnabled != settings.isEnergySavingEnabled {
            updateInspectorPolling()
        }
        let discoveryChanged = previous.proxyDiscoveryPreference != settings.proxyDiscoveryPreference
            || previous.manualControllerURL != settings.manualControllerURL
            || previous.manualProxyHost != settings.manualProxyHost || previous.manualProxyPort != settings.manualProxyPort
        let channelChanged = previous.antigravityChannel != settings.antigravityChannel
        if discoveryChanged || channelChanged {
            let affected = discoveryChanged ? Array(jobs.keys) : [.antigravity]
            let removed = affected.compactMap { jobs.removeValue(forKey: $0) }
            for service in affected {
                cancelManual(service)
                model.serviceWindows[service] = nil
            }
            Task { [weak self] in
                guard let self else { return }
                if discoveryChanged {
                    await self.inspector?.updateSettings(self.model.settings)
                    await self.officialService?.transportChanged()
                }
                for job in removed {
                    await self.scheduler?.invalidateRoute(for: job.endpoint.serviceID, epoch: job.route.routeEpochID)
                }
                self.requestReconcile(snapshot: true)
            }
        } else {
            if previous.enabledServices != settings.enabledServices {
                Task { [weak self] in await self?.inspector?.updateSettings(settings) }
            }
            requestReconcile(snapshot: previous.enabledServices != settings.enabledServices)
        }
        saveSettings()
        didUpdate?()
    }

    private func saveSettings() {
        settingsPending = true
        guard settingsTask == nil else { return }
        settingsTask = Task { [weak self, settingsStore] in
            guard let self else { return }
            while self.settingsPending {
                self.settingsPending = false
                let settings = self.model.settings
                let retention = self.retentionPending
                self.retentionPending = false
                let saved = await Task.detached(priority: .utility) {
                    (try? settingsStore.save(settings)) != nil
                }.value
                if !saved { self.model.operationNotice = self.localized("无法保存 Prism 设置。", "Couldn’t save Prism settings.") }
                if retention {
                    await self.maintainHistory()
                    self.loadOfficialHistory()
                }
            }
            self.settingsTask = nil
        }
    }

    private func persistOptions() {
        if let data = try? JSONEncoder().encode(model.notificationOptions) {
            defaults.set(data, forKey: Self.optionsKey)
        }
        notifications.configure(settings: model.settings, options: model.notificationOptions, requestAccess: false)
    }

    /// Reconcile the persisted toggle with what `SMAppService` actually reports
    /// so a failed registration or a revoked approval cannot leave the switch on.
    func syncLaunchAtLoginStatus() {
        guard !isParallelLaunch, PrismApplicationBundle.isPackaged else { return }
        let state = loginItems.currentState()
        presentLoginItemState(state, clearNotice: false)
        guard model.settings.launchAtLogin != state.isEnabled else { return }
        model.settings.launchAtLogin = state.isEnabled
        appliedSettings.launchAtLogin = state.isEnabled
        saveSettings()
        didUpdate?()
    }

    private func applyLoginItem(enabled: Bool) {
        let state = isParallelLaunch
            ? PrismLoginItemManager.State(isEnabled: false, notice: enabled ? .requiresPackagedApp : nil)
            : loginItems.setEnabled(enabled)
        model.settings.launchAtLogin = state.isEnabled
        appliedSettings.launchAtLogin = state.isEnabled
        presentLoginItemState(state, clearNotice: true)
    }

    private func presentLoginItemState(_ state: PrismLoginItemManager.State, clearNotice: Bool) {
        let notice = switch state.notice {
        case .requiresPackagedApp: localized("请从 Prism.app 启用登录时启动。", "Enable Launch at Login from Prism.app.")
        case .requiresApproval: localized(
            "请在系统设置的登录项中批准 Prism。", "Approve Prism in System Settings → Login Items."
        )
        case .couldNotUpdate: localized(
            "无法更新登录项。请在系统设置中查看 Prism 的状态。",
            "Couldn’t update the login item. Check Prism’s status in System Settings."
        )
        case nil: nil as String?
        }
        if notice != nil || clearNotice || model.operationNotice == loginItemNotice { model.operationNotice = notice }
        loginItemNotice = notice
    }

    private func updateSecret(_ data: Data?) {
        if let data, data.isEmpty || data.count > 4_096 || data.contains(10) || data.contains(13) {
            model.operationNotice = "控制器密钥格式无效。"
            return
        }
        let previous = secretTask
        secretTask = Task { [weak self, secrets] in
            await previous?.value
            do {
                if let data { try await secrets.storeSecret(data, for: Self.controllerAccount) }
                else { try await secrets.deleteSecret(for: Self.controllerAccount) }
                self?.model.controllerSecretConfigured = data != nil
                self?.model.operationNotice = nil
                await self?.officialService?.transportChanged()
                self?.requestReconcile(snapshot: true)
            } catch {
                self?.model.operationNotice = "无法更新钥匙串中的控制器密钥。"
            }
        }
    }

    private func resetSettings() {
        let settings = AppSettings()
        model.settings = settings
        model.notificationOptions = .init()
        defaults.removeObject(forKey: Self.optionsKey)
        settingsChanged(settings)
    }

    private func clearHistory() {
        historyVersion &+= 1
        samples.removeAll()
        model.recentSamples.removeAll()
        model.serviceWindows.removeAll()
        model.coldConnectResults.removeAll()
        model.auxiliaryResults.removeAll()
        model.lastUpdatedAt = nil
        resetOfficialHistoryProjection()
        cancelManual()
        let revision = historyVersion
        Task { [weak self] in
            guard let self else { return }
            do { try await self.history?.clear() }
            catch { self.model.operationNotice = "无法清空本地历史库。" }
            await self.officialService?.clearHistory()
            if revision == self.historyVersion {
                self.loadOfficialHistory()
                await self.updateDiagnostics()
            }
        }
    }

    private func exportDiagnostics() {
        let panel = NSSavePanel()
        panel.title = "导出脱敏诊断报告"
        panel.nameFieldStringValue = "Prism-Diagnostics.json"
        panel.allowedContentTypes = [.json, UTType(filenameExtension: "md") ?? .plainText]
        panel.canCreateDirectories = true
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor [weak self] in await self?.writeReport(to: url) }
        }
    }

    private func writeReport(to url: URL) async {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "开发构建"
        let system = ProcessInfo.processInfo.operatingSystemVersionString
        let settings = model.settings
        let proxy = model.proxySnapshot
        let windows = Array(model.serviceWindows.values)
        let diagnostics = model.diagnostics
        let recent = samples.values.flatMap { $0.suffix(150) }
        let schemaDiagnostics = model.providerSnapshots.compactMapValues(\.schemaDiagnostics)
        let success = await Task.detached(priority: .utility) {
            let format: DiagnosticsExportFormat = url.pathExtension.lowercased() == "md" ? .markdown : .json
            let report = SanitizedDiagnosticsExporter().export(
                format: format, appVersion: version, systemVersion: system, settings: settings,
                proxy: proxy, windows: windows, diagnostics: diagnostics, recentSamples: recent,
                statusSchemaDiagnostics: schemaDiagnostics
            )
            return (try? Data(report.utf8).write(to: url, options: .atomic)) != nil
        }.value
        model.operationNotice = success ? "已导出脱敏诊断报告。" : "无法保存脱敏诊断报告。"
    }

    private func startOfficialStatus() async {
        let retention = model.settings.retentionPolicy
        let local = await Task.detached(priority: .utility) {
            try? LocalOfficialStatusStore(retentionPolicy: retention)
        }.value
        guard !isStopped, !Task.isCancelled else { return }
        let store: any OfficialStatusStoreProtocol
        if let local {
            store = local
            if retention != model.settings.retentionPolicy {
                try? await local.applyRetention(model.settings.retentionPolicy, now: .now)
            }
        } else {
            store = TransientOfficialStatusStore()
            model.operationNotice = "官方状态历史库不可用，本次运行仅保留内存状态。"
        }
        guard !isStopped, !Task.isCancelled else { return }
        let service = OfficialStatusService(
            adapters: [OpenAIStatusAdapter(), AnthropicStatusAdapter(), GoogleStatusAdapter(providerID: .googleGemini),
                       GoogleStatusAdapter(providerID: .googleAntigravity)],
            client: StatusSourceHTTPClient(), store: store, historyEngine: officialHistoryEngine,
            initialMode: .paused
        ) { [weak self] provider in
            guard let self else { throw CancellationError() }
            return try await self.officialTransport(for: provider)
        }
        officialStore = store
        officialService = service
        await service.loadCachedSnapshots()
        guard !isStopped, !Task.isCancelled else { return }
        let snapshots = await service.snapshotUpdates()
        streams.append(Task { [weak self] in
            for await update in snapshots {
                guard !Task.isCancelled else { break }
                self?.receiveOfficial(update)
            }
        })
    }

    private func officialTransport(for provider: StatusProviderID) async throws -> ProbeTransportRoute {
        let endpoint = ProbeEndpoint(
            id: provider.rawValue, serviceID: provider.relatedServiceID, url: provider.officialURL,
            role: .website, method: .get, expectedStatusCodes: [200]
        )
        do {
            return try await resolvedHTTPTransport(for: endpoint, allowSystemProxy: false)
        } catch PrismUpdateService.Failure.proxyUnavailable {
            throw URLError(.cannotConnectToHost)
        }
    }

    private func updateOfficialPolling() {
        guard let service = officialService, !isStopped else { return }
        let mode: OfficialStatusPollingMode
        if isSleeping { mode = .sleeping }
        else if model.isPaused || !model.settings.officialStatusRefreshEnabled { mode = .paused }
        else if path?.isOnline != true { mode = .offline }
        else if model.settings.isEnergySavingEnabled { mode = .energySaving }
        else if isExpanded && model.selectedMainTab == .serviceStatus { mode = .expanded }
        else { mode = .collapsed }
        let suspended = mode == .paused || mode == .sleeping || mode == .offline
        notifications.setOfficialSuspended(suspended)
        guard mode != requestedOfficialMode else { return }
        requestedOfficialMode = mode
        let previous = officialPollingTask
        officialPollingTask = Task { [weak self] in
            await previous?.value
            guard let self, !self.isStopped, !Task.isCancelled else { return }
            await service.setPollingMode(mode)
            if !suspended, self.officialStartupPending {
                self.officialStartupPending = false
                self.streams.append(Task { await service.refresh(.startup) })
            }
        }
    }

    private func receiveOfficial(_ snapshots: [StatusProviderID: StatusProviderSnapshot]) {
        guard !isStopped else { return }
        let changed = model.providerSnapshots != snapshots
        if changed { model.providerSnapshots = snapshots }
        let lastUpdated = snapshots.values.compactMap(\.lastValidatedAt).max()
        if model.officialStatusLastUpdatedAt != lastUpdated { model.officialStatusLastUpdatedAt = lastUpdated }
        publishOfficialMenuBar()
        updateCrossDiagnoses()
        notifications.observeOfficial(snapshots, now: .now)
        if changed { loadOfficialHistory() }
        didUpdate?()
    }

    private func publishOfficialMenuBar() {
        let now = Date.now
        let snapshots = model.providerSnapshots
        let configuration = model.settings.menuBarConfiguration
        let english = model.effectiveLanguage == .english
        let focused = PrismOfficialTargets.singleDotTargets(configuration)
        func aggregate(_ targets: [StatusTargetRef]) -> AggregatedOfficialStatus {
            var status = officialAggregator.aggregate(targets: targets, snapshots: snapshots, now: now)
            if status.health >= .underMaintenance { status.freshness = .fresh }
            return status
        }
        let status = aggregate(focused)
        if model.menuBarOfficialStatus != status { model.menuBarOfficialStatus = status }
        let dots: [MenuBarIndicatorDotModel]
        switch configuration.indicatorStyle {
        case .singleDot:
            let target = focused.count == 1 ? focused.first : nil
            dots = [MenuBarIndicatorDotModel(
                target: target,
                label: target.map { PrismOfficialTargets.label($0, snapshots: snapshots, english: english) }
                    ?? (english ? "Official status" : "官方状态"),
                health: status.health, freshness: status.freshness, hasInformationalNotice: status.hasInformationalNotice
            )]
        case .multiDot, .matrix2x2, .belowLatency:
            dots = PrismOfficialTargets.displayedTargets(configuration).map { target in
                let targetStatus = aggregate([target])
                return MenuBarIndicatorDotModel(
                    target: target,
                    label: PrismOfficialTargets.label(target, snapshots: snapshots, english: english),
                    health: targetStatus.health, freshness: targetStatus.freshness,
                    hasInformationalNotice: targetStatus.hasInformationalNotice
                )
            }
        }
        if model.menuBarDotStatuses != dots { model.menuBarDotStatuses = dots }
    }

    private func updateCrossDiagnoses() {
        let now = Date.now
        let presentation = PrismOfficialStatusPresentation.crossDiagnosisPresentation(
            model: model, aggregator: officialAggregator, diagnoser: officialCrossDiagnoser, now: now
        )
        if presentation.diagnoses != model.crossDiagnoses { model.crossDiagnoses = presentation.diagnoses }
        PrismCrossDiagnosisStore.update(model, lines: presentation.lines)
    }

    private func officialTabChanged() {
        updateOfficialPolling()
        if isExpanded && model.selectedMainTab == .serviceStatus {
            loadOfficialHistory()
        } else {
            officialHistoryTask?.cancel()
        }
    }

    private func refreshOfficialStatus() {
        guard officialRefreshTask == nil, let service = officialService, !isStopped,
              !isSleeping, !model.isPaused, model.settings.officialStatusRefreshEnabled, path?.isOnline == true else { return }
        model.isRefreshingOfficialStatus = true
        officialRefreshTask = Task { [weak self] in
            await service.refresh(.manual)
            self?.model.isRefreshingOfficialStatus = false
            self?.officialRefreshTask = nil
        }
    }

    private func resetOfficialHistoryProjection() {
        officialHistoryTask?.cancel()
        model.officialHistoryResults.removeAll()
        model.officialHistoryByMethod.removeAll()
        model.officialHistoryIncidents.removeAll()
    }

    private func loadOfficialHistory() {
        guard isExpanded, model.selectedMainTab == .serviceStatus, !isStopped,
              let service = officialService, let store = officialStore else { return }
        officialHistoryTask?.cancel()
        let snapshots = model.providerSnapshots
        let range = model.officialHistoryRange
        officialHistoryTask = Task.detached(priority: .utility) { [weak self, officialHistoryEngine] in
            await service.waitForHistoryWrites()
            guard !Task.isCancelled else { return }
            let result = await PrismOfficialHistory.load(
                store: store, engine: officialHistoryEngine, snapshots: snapshots, range: range,
                cadence: await service.observationCadence
            )
            guard !Task.isCancelled else { return }
            await self?.applyOfficialHistory(result, range: range)
        }
    }

    private func applyOfficialHistory(_ result: PrismOfficialHistory, range: StatusHistoryRange) {
        guard !Task.isCancelled, !isStopped, isExpanded, model.officialHistoryRange == range else { return }
        model.officialHistoryResults = result.preferred
        model.officialHistoryByMethod = result.results
        model.officialHistoryIncidents = result.incidents
    }
}

extension PrismMonitorCoordinator {
    private func localized(_ chinese: String, _ english: String) -> String {
        model.effectiveLanguage == .english ? english : chinese
    }

    private func updatePreferencesChanged(from previous: AppSettings) {
        let settings = model.settings
        let repositoryChanged = previous.updateRepository != settings.updateRepository
        let automaticChanged = previous.automaticallyCheckForUpdates != settings.automaticallyCheckForUpdates
        if (repositoryChanged || (automaticChanged && !settings.automaticallyCheckForUpdates && updateTask?.automatic == true)),
           !model.updateState.isBusy || model.updateState == .checking {
            updateTask?.task.cancel()
            updateTask = nil
            model.updateState = model.updateRepository == nil ? .notConfigured : .idle
        }
        if repositoryChanged || automaticChanged { checkForUpdates(automatic: true) }
    }

    private func checkForUpdates(automatic: Bool = false) {
        guard !isStopped, updateTask == nil, !model.updateState.isBusy else { return }
        if automatic {
            guard !isParallelLaunch, !isSleeping, path?.isOnline == true,
                  model.settings.automaticallyCheckForUpdates, inspector != nil else { return }
        }
        guard let repository = model.updateRepository else {
            model.updateState = .notConfigured
            return
        }
        let rawVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
        guard let current = PrismSemanticVersion(rawVersion) else {
            model.updateState = .failed(updateErrorMessage(PrismUpdateService.Failure.invalidVersion))
            return
        }

        let now = Date.now
        if automatic {
            if let last = defaults.object(forKey: Self.lastAutoCheckKey) as? Date,
               now.timeIntervalSince(last) < 86_400 { return }
            defaults.set(now, forKey: Self.lastAutoCheckKey)
        }

        let id = UUID()
        let previousState = model.updateState
        if !automatic { model.updateState = .checking }
        let task = Task { [weak self] in
            guard let self else { return }
            defer { if self.updateTask?.id == id { self.updateTask = nil } }
            do {
                let transport = try await self.updateTransport(for: repository.latestReleaseURL)
                let release = try await self.updates.latestRelease(in: repository, using: transport)
                guard self.updateTask?.id == id, !Task.isCancelled else { return }
                if let release, release.version > current { self.model.updateState = .available(release) }
                else { self.model.updateState = .upToDate(currentVersion: rawVersion, checkedAt: .now) }
            } catch {
                guard self.updateTask?.id == id, !Task.isCancelled else { return }
                if automatic {
                    // Background check failures must never disrupt the running app
                    // or leave stale error banners when the user did not trigger it.
                    if self.model.updateState == .checking { self.model.updateState = previousState }
                } else {
                    self.model.updateState = .failed(self.updateErrorMessage(error))
                }
            }
        }
        updateTask = (id, task, automatic)
    }

    private func installUpdate(_ release: PrismReleaseInfo) {
        guard !isStopped, !isParallelLaunch, updateTask == nil, model.updateState == .available(release) else { return }
        guard model.updateTrustStatus.allowsAutomaticInstall else {
            if case let .manualGitHubDownloadOnly(restriction) = model.updateTrustStatus {
                presentManualUpdate(release, file: nil, reason: .developerIDSigningRequired(restriction))
            } else {
                presentManualUpdate(release, file: nil, reason: .developerIDSigningRequired(.missingDeveloperIDAuthority))
            }
            return
        }
        let rawVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
        guard let current = PrismSemanticVersion(rawVersion) else {
            model.updateState = .failed(updateErrorMessage(PrismUpdateService.Failure.invalidVersion))
            return
        }

        let id = UUID()
        model.updateState = .downloading(release, progress: nil)
        let task = Task { [weak self] in
            guard let self else { return }
            defer { if self.updateTask?.id == id { self.updateTask = nil } }
            var stagingDirectory: URL?
            do {
                let transport = try await self.updateTransport(for: release.zipAssetURL ?? release.htmlURL)
                let result = try await self.updates.verifyReleaseArchive(
                    release,
                    currentVersion: current,
                    runningAppTrust: self.model.updateTrustStatus,
                    using: transport,
                    onProgress: { [weak self] progress in
                        Task { @MainActor [weak self] in
                            guard let self, self.updateTask?.id == id,
                                  case .downloading = self.model.updateState else { return }
                            self.model.updateState = .downloading(release, progress: progress)
                        }
                    },
                    onVerifying: { [weak self] in
                        await MainActor.run {
                            guard let self, self.updateTask?.id == id,
                                  case .downloading = self.model.updateState else { return }
                            self.model.updateState = .verifying(release)
                        }
                    }
                )
                guard self.updateTask?.id == id, !Task.isCancelled else {
                    if case let .verifiedArchive(stagedApp, _, _, _) = result {
                        try? FileManager.default.removeItem(at: stagedApp.deletingLastPathComponent())
                    }
                    return
                }
                switch result {
                case .manualDownloadOnly(let reason):
                    self.presentManualUpdate(release, file: nil, reason: reason)
                case .verifiedArchive(let stagedApp, _, _, _):
                    stagingDirectory = stagedApp.deletingLastPathComponent()
                    self.model.updateState = .installing(release)
                    do {
                        try PrismUpdateInstaller.scheduleInstall(stagedApp: stagedApp)
                    } catch {
                        if let stagingDirectory { try? FileManager.default.removeItem(at: stagingDirectory) }
                        self.model.updateState = .readyManualInstall(
                            release, downloadedFileURL: nil, reason: self.updateErrorMessage(error)
                        )
                        return
                    }
                    // The helper waits for this process to exit, swaps the app
                    // bundle, and relaunches the new version. User settings and
                    // history live outside the bundle and are preserved.
                    // Schedule termination at the main RunLoop top level so
                    // AppKit's `.terminateLater` reply can run on the main actor
                    // instead of deadlocking inside the update task/drain.
                    PrismTermination.request()
                }
            } catch is CancellationError {
                if let stagingDirectory { try? FileManager.default.removeItem(at: stagingDirectory) }
            } catch {
                guard self.updateTask?.id == id else { return }
                self.model.updateState = .failed(self.updateErrorMessage(error))
            }
        }
        updateTask = (id, task, false)
    }

    private func presentManualUpdate(
        _ release: PrismReleaseInfo, file: URL?, reason: PrismUpdateService.ManualReason
    ) {
        let message = switch reason {
        case .missingAssets: localized(
            "此版本缺少可校验的发布包。请在 GitHub 发布页下载并核对 SHA256SUMS。",
            "This release is missing verifiable release assets. Open GitHub Releases to download and verify SHA256SUMS."
        )
        case .developerIDSigningRequired: localized(
            "当前版本未持有 Apple Developer ID 签名与公证，不执行下载后自动替换。请前往 GitHub Releases 手动下载并校验 SHA256SUMS。",
            "This build is not signed with Apple Developer ID and notarized, so automatic replacement is disabled. Download manually from GitHub Releases and verify SHA256SUMS."
        )
        }
        model.updateState = .readyManualInstall(release, downloadedFileURL: file, reason: message)
    }

    private func updateErrorMessage(_ error: any Error) -> String {
        switch error {
        case PrismUpdateService.Failure.response(404):
            localized("未找到公开仓库或正式发布。请确认仓库名称和发布状态。", "No public repository or stable release was found. Check the repository name and release status.")
        case PrismUpdateService.Failure.response(403), PrismUpdateService.Failure.response(429):
            localized("GitHub 暂时拒绝了更新请求，请稍后重试。", "GitHub refused the update request. Try again later.")
        case PrismUpdateService.Failure.checksum:
            localized("更新 SHA-256 校验失败，已移除下载文件。", "The update failed SHA-256 verification. The download was removed.")
        case PrismUpdateService.Failure.unpackFailed, PrismUpdateService.Failure.invalidArchive:
            localized("无法安全解压更新安装包。", "The update archive could not be unpacked safely.")
        case PrismUpdateService.Failure.invalidAppMetadata, PrismUpdateService.Failure.invalidSignature:
            localized("安装包未通过应用身份、版本或签名校验。", "The update archive failed app identity, version, or signature verification.")
        case PrismUpdateService.Failure.developerIDSigningRequired:
            localized("安全自动安装需要有效的 Apple Developer ID 签名与公证，请前往 GitHub 下载。", "Automatic installation requires a valid Apple Developer ID signature and notarization. Download from GitHub instead.")
        case PrismUpdateService.Failure.unsafeURL, PrismGitHubReleaseParser.ParseError.unsafeReleasePage:
            localized("更新链接或重定向不符合安全要求。", "The update link or redirect failed the URL safety check.")
        case PrismUpdateService.Failure.payloadTooLarge:
            localized("更新文件超过大小上限。", "The update file exceeds the download limit.")
        case PrismUpdateService.Failure.proxyUnavailable:
            localized("当前配置的代理不可用。请检查 Prism 的代理设置。", "The configured proxy is unavailable. Check Prism’s proxy settings.")
        case PrismUpdateService.Failure.invalidVersion, PrismGitHubReleaseParser.ParseError.invalidVersion:
            localized("无法识别更新版本号。", "The update version could not be recognized.")
        case PrismUpdateInstaller.InstallError.notPackagedApp:
            localized("当前不是已安装的 Prism.app，无法在软件内替换。请前往 GitHub Releases 下载。", "This instance is not a packaged Prism.app, so it cannot be replaced in place. Download the update from GitHub Releases.")
        case PrismUpdateInstaller.InstallError.destinationNotWritable:
            localized("没有写入应用程序所在目录的权限，无法自动安装。请前往 GitHub Releases 手动下载并拖入“应用程序”。", "Prism cannot write to the folder containing the app, so automatic installation is unavailable. Download manually from GitHub Releases and move it to Applications.")
        case PrismUpdateInstaller.InstallError.invalidStagedApp, PrismUpdateInstaller.InstallError.helperFailedToLaunch:
            localized("无法启动更新安装程序，请稍后重试或前往 GitHub Releases 下载。", "The update installer could not be started. Try again later or download from GitHub Releases.")
        case let urlError as URLError:
            switch urlError.code {
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff:
                localized("当前网络不可用，请检查网络连接后重试。", "The network is unavailable. Check your connection and try again.")
            case .timedOut:
                localized("更新请求超时，请稍后重试。", "The update request timed out. Try again later.")
            case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
                localized("无法连接 GitHub，请检查网络或代理设置后重试。", "Could not reach GitHub. Check your network or proxy settings and try again.")
            default:
                localized("网络请求失败，请检查网络或稍后重试。", "The network request failed. Check your connection or try again later.")
            }
        default:
            localized("更新请求未能完成。请检查网络或稍后重试。", "The update request could not be completed. Check your connection or try again later.")
        }
    }

    private func updateTransport(for url: URL) async throws -> ProbeTransportRoute {
        let endpoint = ProbeEndpoint(
            id: "github-update", serviceID: .chatgpt, url: url, role: .website,
            method: .get, expectedStatusCodes: [200]
        )
        return try await resolvedHTTPTransport(for: endpoint, allowSystemProxy: true)
    }

    private func resolvedHTTPTransport(for endpoint: ProbeEndpoint, allowSystemProxy: Bool) async throws -> ProbeTransportRoute {
        guard let inspector, !isStopped else { throw PrismUpdateService.Failure.proxyUnavailable }
        let settings = model.settings
        await inspector.updateSettings(settings)
        let snapshot = try await inspector.snapshot()
        let transport = await inspector.resolveTransportRoute(for: endpoint, settings: settings, snapshot: snapshot)
        try Task.checkCancellation()
        if transport == .systemObservation {
            switch settings.proxyDiscoveryPreference {
            case .manualController, .manualProxyPort:
                throw PrismUpdateService.Failure.proxyUnavailable
            case .systemProxyOnly where !allowSystemProxy:
                throw PrismUpdateService.Failure.proxyUnavailable
            case .autoDiscover where settings.manualProxyPort != nil || settings.manualControllerURL != nil:
                throw PrismUpdateService.Failure.proxyUnavailable
            default: break
            }
        }
        return transport
    }
}
