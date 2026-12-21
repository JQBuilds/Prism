import Foundation
import PrismCore
import PrismUI
import UserNotifications

enum PrismApplicationBundle {
    static let identifier = "com.jqbuilds.Prism"

    static var isPackaged: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
            && Bundle.main.bundleIdentifier == identifier
    }
}

@MainActor
final class PrismNotificationManager {
    private enum Kind: String {
        case proxy, service, allServices, latency, failureRate, recovery, node
    }

    private struct Observation {
        let epoch: RouteEpochID
        let completedAt: Date
        let failures: Int
        let proxyFailures: Int
        let highLatencies: Int
        let highFailureRates: Int
    }

    private struct OfficialObservation {
        var stage: IncidentLifecycleStage
        var reachedStages: Set<IncidentLifecycleStage>
        var maxAffectedCount: Int
        var highestImpact: OfficialHealthState
        var wasEligible: Bool
    }

    private enum OfficialChange: String {
        case newIncident = "官方新事故"
        case expanded = "官方事故影响扩大"
        case stage = "官方事故进展"
        case resolved = "官方事故已恢复"
        case maintenance = "官方计划维护"
    }

    private var center: UNUserNotificationCenter?
    private var settings = AppSettings()
    private var options = PrismNotificationOptions()
    private var suspended = true
    private var localOffline = false
    private var latest: [ServiceID: Observation] = [:]
    private var delivered = Set<Kind>()
    private var lastDelivery: [Kind: ContinuousClock.Instant] = [:]
    private var changedServices = Set<ServiceID>()
    private var nodeDelivery: Task<Void, Never>?
    private var deliveryTasks: [Kind: Task<Void, Never>] = [:]
    private var generation: UInt64 = 0
    private var officialSuspended = true
    private var officialBaselines = Set<StatusProviderID>()
    private var officialObservations: [String: OfficialObservation] = [:]
    private var officialGeneration: UInt64 = 0

    var onAuthorizationUnavailable: (() -> Void)?

    func configure(settings: AppSettings, options: PrismNotificationOptions, requestAccess: Bool) {
        let subscription = self.settings.officialNotificationSubscription
        self.settings = settings
        self.options = options
        if subscription.enabled != settings.officialNotificationSubscription.enabled
            || Set(subscription.subscribedTargets.map(\.id)) != Set(settings.officialNotificationSubscription.subscribedTargets.map(\.id)) {
            resetOfficialBaseline()
        }
        if !settings.notificationsEnabled { reset() }
        guard settings.notificationsEnabled || settings.officialNotificationSubscription.enabled else {
            center = nil
            return
        }
        guard PrismApplicationBundle.isPackaged else { return }
        let center = UNUserNotificationCenter.current()
        self.center = center
        if requestAccess {
            Task { [weak self] in
                let allowed = (try? await center.requestAuthorization(options: [.alert])) == true
                guard let self, !allowed,
                      self.settings.notificationsEnabled || self.settings.officialNotificationSubscription.enabled else { return }
                self.onAuthorizationUnavailable?()
            }
        }
    }

    func setOfficialSuspended(_ value: Bool) {
        guard officialSuspended != value else { return }
        officialSuspended = value
        if value { resetOfficialBaseline() }
    }

    func observeOfficial(_ snapshots: [StatusProviderID: StatusProviderSnapshot], now: Date) {
        let subscription = settings.officialNotificationSubscription
        guard !officialSuspended, subscription.enabled, !subscription.subscribedTargets.isEmpty else { return }
        for (id, snapshot) in snapshots {
            guard snapshot.freshness == .fresh, snapshot.lastFailureSummary == nil,
                  snapshot.overallStatus != .unavailable, snapshot.statusSource != .unsupported,
                  snapshot.lastValidatedAt.map({
                      now.timeIntervalSince($0) <= Double(OfficialStatusContract.freshnessThreshold.components.seconds)
                  }) == true,
                  !snapshot.isIncidentSummaryUnavailable else { continue }
            let targets = subscription.subscribedTargets.filter { $0.providerID == id }
            guard !targets.isEmpty else { continue }
            let isFirstReading = officialBaselines.insert(id).inserted
            let incidents = snapshot.activeIncidents + snapshot.scheduledMaintenances + snapshot.recentResolvedIncidents
            var seen = Set<String>()
            for incident in incidents where seen.insert(incident.scopedID).inserted {
                let wasTracked = officialObservations[incident.scopedID] != nil
                guard (wasTracked && incident.lifecycleStage.isTerminal)
                    || targets.contains(where: { PrismOfficialTargets.matches(incident, target: $0, in: snapshot) }) else { continue }
                observeIncident(incident, subscription: subscription, baseline: isFirstReading)
            }
        }
    }

    private func observeIncident(_ incident: ServiceIncident, subscription: OfficialNotificationSubscription, baseline: Bool) {
        let key = incident.scopedID
        let stage = incident.lifecycleStage
        let maintenance = stage == .scheduled || incident.severity == .maintenance
        let terminal = stage.isTerminal || incident.resolvedAt.map { $0 <= .now } == true
        let eligible = !incident.isInformational && incident.healthImpact != .unknown && incident.healthImpact != .unavailable
            && (maintenance ? subscription.notifyOnScheduledMaintenance : incident.healthImpact >= subscription.minimumHealthImpact)
        let count = Set(incident.affectedComponentIDs).count
        let previous = officialObservations[key]
        var change: OfficialChange?
        if !baseline, let previous, !previous.stage.isTerminal {
            if terminal {
                if previous.wasEligible && subscription.notifyOnResolved { change = .resolved }
            } else if eligible {
                if !previous.wasEligible && !maintenance && subscription.notifyOnNewIncident {
                    change = .newIncident
                } else if subscription.notifyOnImpactEscalation
                            && (count > previous.maxAffectedCount || incident.healthImpact > previous.highestImpact) {
                    change = .expanded
                } else if subscription.notifyOnMajorStageChange, !previous.reachedStages.contains(stage),
                          [.identified, .monitoring, .inProgress].contains(stage) {
                    change = .stage
                }
            }
        } else if !baseline, previous == nil, eligible, !terminal {
            if maintenance { change = .maintenance }
            else if subscription.notifyOnNewIncident { change = .newIncident }
        }
        officialObservations[key] = OfficialObservation(
            stage: terminal ? .resolved : stage,
            reachedStages: (previous?.reachedStages ?? []).union([stage]),
            maxAffectedCount: max(previous?.maxAffectedCount ?? 0, count),
            highestImpact: max(previous?.highestImpact ?? .operational, incident.healthImpact),
            wasEligible: eligible || previous?.wasEligible == true
        )
        if let change { emitOfficial(change, incident: incident) }
    }

    private func emitOfficial(_ change: OfficialChange, incident: ServiceIncident) {
        guard let center else { return }
        let ticket = officialGeneration
        Task { [weak self] in
            let status = await center.notificationSettings().authorizationStatus
            guard let self, self.officialGeneration == ticket, !self.officialSuspended,
                  self.settings.officialNotificationSubscription.enabled,
                  status == .authorized || status == .provisional else { return }
            let content = UNMutableNotificationContent()
            content.title = "\(incident.providerID.displayName) · \(change.rawValue)"
            content.body = String(PrivacySanitizer.redact(incident.title).prefix(200))
            content.threadIdentifier = "prism.notification.official.\(incident.providerID.rawValue)"
            let request = UNNotificationRequest(
                identifier: "\(content.threadIdentifier).\(incident.id)", content: content, trigger: nil
            )
            try? await center.add(request)
        }
    }

    private func resetOfficialBaseline() {
        officialGeneration &+= 1
        officialBaselines.removeAll()
        officialObservations.removeAll()
    }

    func setSuspended(_ value: Bool) {
        guard suspended != value else { return }
        suspended = value
        if value { reset() }
    }

    func networkChanged(online: Bool) {
        guard !suspended else { return }
        if online {
            if localOffline && settings.notifyOnRecovery { emit(.recovery, title: "网络已恢复", body: "Prism 已恢复监测。") }
            localOffline = false
        } else {
            reset()
            localOffline = true
        }
    }

    func routeChanged(service: ServiceID, confirmed: Bool) {
        latest[service] = nil
        guard confirmed, canSend, settings.notifyOnNodeChange else { return }
        changedServices.insert(service)
        guard nodeDelivery == nil else { return }
        nodeDelivery = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            guard let self else { return }
            self.nodeDelivery = nil
            let services = self.changedServices
            self.changedServices.removeAll()
            if self.settings.notifyOnNodeChange {
                self.emit(.node, title: "代理路径有变化", body: Self.names(services))
            }
        }
    }

    func observe(_ sample: ProbeSample, window: ServiceWindowStats, intervalSeconds: Double) {
        guard canSend, settings.enabledServices.contains(sample.serviceID) else { return }
        let failed = sample.category.countsAsNonTimeoutFailure || sample.category.countsAsTimeout
            || sample.category == .rateLimited429 && settings.notifyOnRateLimit
        guard failed || sample.category.countsAsSuccess else { return }
        let now = Date.now
        let maximumGap = max(30, 3 * intervalSeconds)
        latest = latest.filter { settings.enabledServices.contains($0.key) && now.timeIntervalSince($0.value.completedAt) <= maximumGap }
        let previous = latest[sample.serviceID].flatMap { $0.epoch == sample.routeEpochID ? $0 : nil }
        let highLatency = sample.category.countsAsSuccess
            && (sample.timing.totalDurationMs ?? 0) >= sample.serviceID.baselineMs
        let highFailureRate = window.validSampleCount >= 10 && (window.requestFailureRate ?? 0) >= 0.25
        latest[sample.serviceID] = Observation(
            epoch: sample.routeEpochID, completedAt: now,
            failures: failed ? (previous?.failures ?? 0) + 1 : 0,
            proxyFailures: sample.category == .proxyConnectionFailed ? (previous?.proxyFailures ?? 0) + 1 : 0,
            highLatencies: highLatency ? (previous?.highLatencies ?? 0) + 1 : 0,
            highFailureRates: highFailureRate ? (previous?.highFailureRates ?? 0) + 1 : 0
        )

        let failing = services { $0.failures >= 2 }
        let proxy = services { $0.proxyFailures >= 2 }
        let latency = services { $0.highLatencies >= 3 }
        let failureRate = services { $0.highFailureRates >= 3 }
        let everyone = settings.enabledServices.count > 1 && failing == settings.enabledServices
        let sharedProxyFailure = !proxy.isEmpty && proxy.count * 2 > settings.enabledServices.count

        // Report the shared cause once. Lesser symptoms remain visible in Prism.
        if sharedProxyFailure && settings.notifyOnProxyUnavailable {
            alert(.proxy, title: "代理连接持续失败", services: proxy)
        } else if everyone && options.notifyOnAllServicesFailure {
            alert(.allServices, title: "所有启用服务持续异常", services: failing)
        } else if !failing.isEmpty && settings.notifyOnServiceFailure {
            alert(.service, title: "服务连续异常", services: failing)
        } else if !failureRate.isEmpty && options.notifyOnHighFailureRate {
            alert(.failureRate, title: "请求失败率持续偏高", services: failureRate)
        } else if !latency.isEmpty && options.notifyOnHighLatency {
            alert(.latency, title: "请求延迟持续偏高", services: latency)
        }

        if sample.category.countsAsSuccess, failing.isEmpty, latency.isEmpty, failureRate.isEmpty, !delivered.isEmpty {
            delivered.removeAll()
            if settings.notifyOnRecovery { emit(.recovery, title: "监测指标已恢复", body: "Prism 已观测到成功请求。") }
        }
    }

    private var canSend: Bool { !suspended && !localOffline && settings.notificationsEnabled && center != nil }

    private func services(where predicate: (Observation) -> Bool) -> Set<ServiceID> {
        Set(latest.filter { predicate($0.value) }.keys)
    }

    private func alert(_ kind: Kind, title: String, services: Set<ServiceID>) {
        guard !delivered.contains(kind) else { return }
        if emit(kind, title: title, body: Self.names(services)) { delivered.insert(kind) }
    }

    @discardableResult
    private func emit(_ kind: Kind, title: String, body: String) -> Bool {
        guard !suspended, settings.notificationsEnabled, let center else { return false }
        let now = ContinuousClock.now
        let cooldown = Duration.seconds(min(3_600, max(60, options.cooldownSeconds)))
        if let last = lastDelivery[kind], last.duration(to: now) < cooldown { return false }
        lastDelivery[kind] = now
        let id = "prism.notification.\(kind.rawValue)"
        let ticket = generation
        deliveryTasks[kind] = Task { [weak self] in
            let status = await center.notificationSettings().authorizationStatus
            guard let self, self.generation == ticket, !Task.isCancelled else { return }
            defer { self.deliveryTasks[kind] = nil }
            guard status == .authorized || status == .provisional else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.threadIdentifier = id
            try? await center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
        }
        return true
    }

    private func reset() {
        generation &+= 1
        latest.removeAll()
        delivered.removeAll()
        localOffline = false
        changedServices.removeAll()
        nodeDelivery?.cancel()
        nodeDelivery = nil
        for task in deliveryTasks.values { task.cancel() }
        deliveryTasks.removeAll()
        center?.removePendingNotificationRequests(
            withIdentifiers: ["proxy", "service", "allServices", "latency", "failureRate", "recovery", "node"].map { "prism.notification.\($0)" }
        )
    }

    private static func names(_ services: Set<ServiceID>) -> String {
        ServiceID.allCases.filter(services.contains).map(\.displayName).joined(separator: "、")
    }
}
