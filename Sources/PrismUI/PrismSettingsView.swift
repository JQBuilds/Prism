import Darwin
import SwiftUI
import PrismCore
import PrismMetrics

/// macOS-native settings sections. A left source list replaces the old top
/// `TabView`, whose seven tabs all collapsed into a `>>` overflow chevron.
public enum PrismSettingsSection: String, CaseIterable, Hashable, Identifiable {
    case general, menuBar, monitoring, proxy, notifications, privacy, about

    public var id: String { rawValue }

    var title: PrismStrings.Entry {
        switch self {
        case .general: .general
        case .menuBar: .menuBar
        case .monitoring: .monitoring
        case .proxy: .proxy
        case .notifications: .notifications
        case .privacy: .privacy
        case .about: .about
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .menuBar: "menubar.rectangle"
        case .monitoring: "waveform.path"
        case .proxy: "network"
        case .notifications: "bell"
        case .privacy: "hand.raised"
        case .about: "info.circle"
        }
    }
}

public struct PrismSettingsView: View {
    private let model: PrismUIModel
    private let isVisualDemo: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @PrismViewState private var section: PrismSettingsSection? = .general
    @PrismViewState private var confirmReset = false
    @PrismViewState private var confirmClearHistory = false
    @PrismViewState private var previewScenario: PrismMenuBarPreviewScenario = .normal

    private var strings: PrismStrings { PrismStrings(language: model.effectiveLanguage) }

    public init(model: PrismUIModel, isVisualDemo: Bool = false) {
        self.model = model
        self.isVisualDemo = isVisualDemo
        _section = PrismViewState(initialValue: model.requestedSettingsSection ?? .general)
    }

    public var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            detail
        }
        .frame(
            minWidth: PrismPresentation.settingsMinimumWidth, idealWidth: PrismPresentation.settingsWidth,
            minHeight: PrismPresentation.settingsMinimumHeight, idealHeight: PrismPresentation.settingsHeight
        )
        .safeAreaInset(edge: .top, spacing: 0) {
            if isVisualDemo || model.isVisualDemo {
                Label(strings(.demo), systemImage: "eye")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let notice = model.operationNotice {
                Label(notice, systemImage: "info.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(8)
            }
        }
        .preferredColorScheme(PrismPresentation.colorScheme(for: model.settings.appearancePreference))
        .environment(\.prismStrings, PrismStrings(language: model.effectiveLanguage))
        .environment(\.locale, Locale(identifier: model.effectiveLanguage == .english ? "en" : "zh-Hans"))
        .onChange(of: model.requestedSettingsSection, initial: true) { _, request in
            if let request {
                section = request
                model.requestedSettingsSection = nil
            } else if model.demoOpensMenuBarSettings && section == .general {
                section = .menuBar
            }
        }
        .transaction {
            if reduceMotion {
                $0.animation = nil
                $0.disablesAnimations = true
            }
        }
    }

    private var sidebar: some View {
        List(selection: $section) {
            ForEach(PrismSettingsSection.allCases) { item in
                Label(strings(item.title), systemImage: item.symbol)
                    .tag(item)
            }
        }
        .listStyle(.sidebar)
        .frame(width: 174)
        .accessibilityLabel(strings(.settings))
    }

    private var detail: some View {
        ScrollView {
            Group {
                switch section ?? .general {
                case .general: general
                case .menuBar: menuBar
                case .monitoring: monitoring
                case .proxy: PrismProxySettings(model: model)
                case .notifications: notifications
                case .privacy: privacy
                case .about: about
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, 22)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var general: some View {
        Form {
            Section(strings(.appearanceLanguage)) {
                Picker(strings(.language), selection: setting(\.interfaceLanguage)) {
                    Text(strings(.languageFollowSystem)).tag(InterfaceLanguagePreference.system)
                    Text(strings(.languageSimplifiedChinese)).tag(InterfaceLanguagePreference.simplifiedChinese)
                    Text(strings(.languageEnglish)).tag(InterfaceLanguagePreference.english)
                }
                Picker(strings(.appearance), selection: setting(\.appearancePreference)) {
                    Text(strings(.system)).tag(AppearancePreference.system)
                    Text(strings(.light)).tag(AppearancePreference.light)
                    Text(strings(.dark)).tag(AppearancePreference.dark)
                }
            }
            Section {
                Toggle(strings(.launchAtLogin), isOn: setting(\.launchAtLogin))
            }
            Section {
                Button(strings(.restoreDefaults)) { confirmReset = true }
                Button(strings(.quit)) { model.actions.onQuit() }
            }
        }
        .formStyle(.grouped)
        .alert(strings(.restoreQuestion), isPresented: $confirmReset) {
            Button(strings(.cancel), role: .cancel) {}
            Button(strings(.restoreConfirm), role: .destructive) { model.actions.onResetSettings() }
        }
    }

    private var menuBar: some View {
        let configuration = model.settings.menuBarConfiguration
        let choices = OfficialStatusTargetOption.catalog(snapshots: model.providerSnapshots)
        return Form {
            Section(strings(.displayMode)) {
                menuBarToggle(strings.localized("显示 Prism Logo", "Show Prism logo"), \.showLogo)
                menuBarToggle(strings.localized("显示实时延迟", "Show live latency"), \.showLatency)
                menuBarToggle(strings.localized("显示官方状态灯", "Show official status lights"), \.showOfficialStatusIndicator)
                Picker(strings.localized("菜单栏密度", "Menu bar density"), selection: setting(\.menuBarConfiguration.density)) {
                    Text(strings.localized("紧凑", "Compact")).tag(MenuBarDensity.compact)
                    Text(strings.localized("标准", "Standard")).tag(MenuBarDensity.standard)
                }
                Picker(strings.localized("延迟监测对象", "Latency target"), selection: setting(\.menuBarConfiguration.latencyTarget)) {
                    ForEach(MenuBarLatencyTarget.allCases, id: \.self) { target in
                        Text(target.serviceID.map(strings.service) ?? strings.localized("综合延迟", "Aggregate latency")).tag(target)
                    }
                }
                .disabled(!configuration.showLatency)
            }
            Section(strings.localized("官方状态灯", "Official status lights")) {
                Picker(strings.localized("指示方式", "Indicator style"), selection: setting(\.menuBarConfiguration.indicatorStyle)) {
                    Text(strings.localized("单个指示灯", "Single light")).tag(MenuBarIndicatorStyle.singleDot)
                    Text(strings.localized("横向多个指示灯", "Horizontal lights")).tag(MenuBarIndicatorStyle.multiDot)
                    Text(strings.localized("2×2 矩阵", "2×2 matrix")).tag(MenuBarIndicatorStyle.matrix2x2)
                    Text(strings.localized("延迟下方三灯", "Lights below latency")).tag(MenuBarIndicatorStyle.belowLatency)
                }
                Picker(strings.localized("官方状态监测对象", "Official status scope"), selection: scopeKind(choices)) {
                    ForEach(OfficialScopeKind.allCases, id: \.self) { kind in
                        Text(kind.title(strings)).tag(kind)
                    }
                }
                if let kind = OfficialScopeKind(configuration.officialStatusScope).targetKind {
                    OfficialTargetControl(
                        title: strings.localized("选择监测对象", "Choose target"), options: choices, kinds: [kind],
                        selection: scopeSelection(), immediate: true
                    )
                }
                if case .customTargets = configuration.officialStatusScope {
                    OfficialTargetControl(
                        title: strings.localized("编辑自定义组合", "Edit custom targets"), options: choices,
                        selection: scopeSelection()
                    )
                }
                if configuration.indicatorStyle == .multiDot || configuration.indicatorStyle == .belowLatency {
                    OfficialTargetControl(
                        title: strings.localized("选择状态灯（最多 3 个）", "Choose status lights (up to 3)"),
                        options: choices, selection: setting(\.menuBarConfiguration.multiDotTargets), maximum: 3
                    )
                }
                if configuration.indicatorStyle == .matrix2x2 {
                    let positions = [
                        strings.localized("左上", "Top left"), strings.localized("右上", "Top right"),
                        strings.localized("左下", "Bottom left"),
                    ]
                    ForEach(positions.indices, id: \.self) { index in
                        OfficialTargetControl(title: positions[index], options: choices, selection: matrixSelection(index),
                                              immediate: true)
                    }
                }
            }
            .disabled(!configuration.showOfficialStatusIndicator)
            Section {
                Picker(strings.localized("预览状态", "Preview status"), selection: $previewScenario) {
                    ForEach(PrismMenuBarPreviewScenario.allCases, id: \.self) { scenario in
                        Text(scenario.name(strings)).tag(scenario)
                    }
                }
                PrismMenuBarLivePreview(configuration: configuration, scenario: previewScenario)
            }
        }
        .formStyle(.grouped)
    }

    private func menuBarToggle(_ title: String, _ key: WritableKeyPath<MenuBarConfiguration, Bool>) -> some View {
        let configuration = model.settings.menuBarConfiguration
        let configurationPath: WritableKeyPath<AppSettings, MenuBarConfiguration> = \.menuBarConfiguration
        let binding = setting(configurationPath.appending(path: key))
        let enabledCount = [configuration.showLogo, configuration.showLatency, configuration.showOfficialStatusIndicator]
            .filter { $0 }.count
        return Toggle(title, isOn: binding).disabled(enabledCount == 1 && configuration[keyPath: key])
    }

    private func scopeKind(_ choices: [OfficialStatusTargetOption]) -> Binding<OfficialScopeKind> {
        Binding(get: { OfficialScopeKind(model.settings.menuBarConfiguration.officialStatusScope) }, set: { kind in
            switch kind {
            case .follow: setting(\.menuBarConfiguration.officialStatusScope).wrappedValue = .followLatencyTarget
            case .all: setting(\.menuBarConfiguration.officialStatusScope).wrappedValue = .allWatchedServices
            case .custom: setting(\.menuBarConfiguration.officialStatusScope).wrappedValue = .customTargets([])
            case .provider, .product, .component:
                if let targetKind = kind.targetKind,
                   let target = choices.first(where: { OfficialStatusTargetOption.Kind($0.target) == targetKind }) {
                    setting(\.menuBarConfiguration.officialStatusScope).wrappedValue = scope(for: target.target)
                }
            }
        })
    }

    private func scopeSelection() -> Binding<[StatusTargetRef]> {
        Binding(get: {
            switch model.settings.menuBarConfiguration.officialStatusScope {
            case let .provider(id): [.provider(id)]
            case let .product(provider, product): [.product(providerID: provider, productID: product)]
            case let .component(ref): [ref]
            case let .customTargets(targets): targets
            default: []
            }
        }, set: { targets in
            let scope: OfficialStatusWatchScope
            if case .customTargets = model.settings.menuBarConfiguration.officialStatusScope {
                scope = .customTargets(targets)
            } else if let target = targets.first {
                scope = self.scope(for: target)
            } else {
                return
            }
            setting(\.menuBarConfiguration.officialStatusScope).wrappedValue = scope
        })
    }

    private func scope(for target: StatusTargetRef) -> OfficialStatusWatchScope {
        switch target {
        case let .provider(id): .provider(id)
        case let .product(provider, product): .product(providerID: provider, productID: product)
        case .component: .component(target)
        }
    }

    private func matrixSelection(_ index: Int) -> Binding<[StatusTargetRef]> {
        Binding(get: { [model.settings.menuBarConfiguration.matrixTargets[index]] }, set: { targets in
            guard let target = targets.first else { return }
            var positions = model.settings.menuBarConfiguration.matrixTargets
            positions[index] = target
            setting(\.menuBarConfiguration.matrixTargets).wrappedValue = positions
        })
    }

    private var monitoring: some View {
        Form {
            Section(strings(.enabledServices)) {
                ForEach(ServiceID.allCases, id: \.self) { service in
                    Toggle(strings.service(service), isOn: enabled(service))
                }
            }
            Section(strings(.schedule)) {
                interval(.expandedInterval, key: \.expandedProbeIntervalSeconds, bounds: 1...3_600)
                interval(.collapsedInterval, key: \.collapsedProbeIntervalSeconds, bounds: 1...3_600)
                interval(.savingInterval, key: \.energySavingProbeIntervalSeconds, bounds: 1...3_600)
                interval(.timeout, key: \.probeTimeoutSeconds, bounds: 1...60)
                Toggle(strings(.energySaving), isOn: setting(\.isEnergySavingEnabled))
            }
            Section {
                Picker(strings(.channel), selection: setting(\.antigravityChannel)) {
                    Text(strings(.production)).tag(AntigravityChannel.production)
                    Text(strings(.daily)).tag(AntigravityChannel.daily)
                }
            }
        }
        .formStyle(.grouped)
    }

    private var notifications: some View {
        Form {
            Section {
                Toggle(strings(.enableNotifications), isOn: setting(\.notificationsEnabled))
            }
            Section(strings(.alerts)) {
                Toggle(strings(.proxyUnavailable), isOn: setting(\.notifyOnProxyUnavailable))
                Toggle(strings(.serviceFailure), isOn: setting(\.notifyOnServiceFailure))
                Toggle(strings(.allFailure), isOn: notificationOption(\.notifyOnAllServicesFailure))
                Toggle(strings(.highLatency), isOn: notificationOption(\.notifyOnHighLatency))
                Toggle(strings(.highFailure), isOn: notificationOption(\.notifyOnHighFailureRate))
                Toggle(strings(.catRateLimit), isOn: setting(\.notifyOnRateLimit))
                Toggle(strings(.recovery), isOn: setting(\.notifyOnRecovery))
                Toggle(strings(.nodeChange), isOn: setting(\.notifyOnNodeChange))
                Stepper(
                    value: notificationOption(\.cooldownSeconds), in: 60...3_600, step: 30
                ) {
                    LabeledContent(strings(.cooldown), value: strings(.seconds, String(model.notificationOptions.cooldownSeconds)))
                        .monospacedDigit()
                }
            }
            .disabled(!model.settings.notificationsEnabled)
            Section(strings.localized("官方服务故障通知", "Official service incident notifications")) {
                Toggle(strings.localized("启用官方通知", "Enable official notifications"),
                       isOn: setting(\.officialNotificationSubscription.enabled))
                Group {
                    OfficialTargetControl(
                        title: strings.localized("编辑订阅对象", "Edit subscriptions"),
                        options: OfficialStatusTargetOption.catalog(snapshots: model.providerSnapshots),
                        selection: setting(\.officialNotificationSubscription.subscribedTargets)
                    )
                    Toggle(strings.localized("新事故", "New incidents"),
                           isOn: setting(\.officialNotificationSubscription.notifyOnNewIncident))
                    Toggle(strings.localized("影响扩大", "Escalating impact"),
                           isOn: setting(\.officialNotificationSubscription.notifyOnImpactEscalation))
                    Toggle(strings.localized("阶段重大变化", "Major stage changes"),
                           isOn: setting(\.officialNotificationSubscription.notifyOnMajorStageChange))
                    Toggle(strings.localized("恢复", "Recovery"),
                           isOn: setting(\.officialNotificationSubscription.notifyOnResolved))
                    Toggle(strings.localized("计划维护", "Scheduled maintenance"),
                           isOn: setting(\.officialNotificationSubscription.notifyOnScheduledMaintenance))
                }
                .disabled(!model.settings.officialNotificationSubscription.enabled)
            }
        }
        .formStyle(.grouped)
    }

    private var privacy: some View {
        Form {
            Section(strings(.history)) {
                Picker(strings(.retention), selection: setting(\.retentionPolicy)) {
                    Text(strings(.twentyFourHours)).tag(RetentionPolicy.twentyFourHours)
                    Text(strings(.sevenDays)).tag(RetentionPolicy.sevenDays)
                    Text(strings(.thirtyDays)).tag(RetentionPolicy.thirtyDays)
                    Text(strings(.noPersistence)).tag(RetentionPolicy.disabled)
                }
                Button(strings(.clearHistory)) { confirmClearHistory = true }
                Button(strings(.exportDiagnostics)) { model.actions.onExportDiagnostics() }
            }
            Section {
                Text(strings(.privacyNote)).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .alert(strings(.clearQuestion), isPresented: $confirmClearHistory) {
            Button(strings(.cancel), role: .cancel) {}
            Button(strings(.clearConfirm), role: .destructive) { model.actions.onClearHistory() }
        } message: {
            Text(strings(.clearWarning))
        }
    }

    private var about: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    PrismAppGlyph(size: 34)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(strings(.appIdentity)).font(.title2.weight(.semibold))
                        Text(strings(.bundleID) + " · " + PrismLogger.subsystem)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                    Spacer()
                }
                LabeledContent(
                    strings(.version),
                    value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? strings(.noData)
                )
                LabeledContent(
                    strings.localized("构建号", "Build"),
                    value: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? strings(.noData)
                )
            }
            PrismSoftwareUpdateSection(model: model)
            Section {
                PrismScoreExplanation()
                Text(strings(.pathNote)).font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func setting<Value>(_ key: WritableKeyPath<AppSettings, Value>) -> Binding<Value> {
        Binding {
            model.settings[keyPath: key]
        } set: { value in
            var settings = model.settings
            settings[keyPath: key] = value
            model.updateSettings(settings)
        }
    }

    private func notificationOption<Value>(
        _ key: WritableKeyPath<PrismNotificationOptions, Value>
    ) -> Binding<Value> {
        Binding {
            model.notificationOptions[keyPath: key]
        } set: { value in
            var options = model.notificationOptions
            options[keyPath: key] = value
            model.updateNotificationOptions(options)
        }
    }

    private func enabled(_ service: ServiceID) -> Binding<Bool> {
        Binding {
            model.settings.enabledServices.contains(service)
        } set: { enabled in
            var settings = model.settings
            if enabled {
                settings.enabledServices.insert(service)
            } else {
                settings.enabledServices.remove(service)
            }
            model.updateSettings(settings)
        }
    }

    private func interval(
        _ title: PrismStrings.Entry, key: WritableKeyPath<AppSettings, TimeInterval>, bounds: ClosedRange<Double>
    ) -> some View {
        let interval = model.settings[keyPath: key]
        let value = interval.isFinite ? interval.formatted(.number.locale(strings.locale)) : strings(.noData)
        return Stepper(value: setting(key), in: bounds, step: 1) {
            LabeledContent(strings(title), value: strings(.seconds, value)).monospacedDigit()
        }
    }
}

private enum OfficialScopeKind: CaseIterable {
    case follow, all, provider, product, component, custom

    init(_ scope: OfficialStatusWatchScope) {
        switch scope {
        case .followLatencyTarget: self = .follow
        case .allWatchedServices: self = .all
        case .provider: self = .provider
        case .product: self = .product
        case .component: self = .component
        case .customTargets: self = .custom
        }
    }

    var targetKind: OfficialStatusTargetOption.Kind? {
        switch self {
        case .provider: .provider
        case .product: .product
        case .component: .component
        default: nil
        }
    }

    func title(_ strings: PrismStrings) -> String {
        switch self {
        case .follow: strings.localized("跟随延迟对象", "Follow latency target")
        case .all: strings.localized("全部已关注", "All watched services")
        case .provider: strings.localized("指定服务商", "Provider")
        case .product: strings.localized("指定产品", "Product")
        case .component: strings.localized("指定独立组件", "Component")
        case .custom: strings.localized("自定义组合", "Custom targets")
        }
    }
}

private struct OfficialTargetControl: View {
    let title: String
    let options: [OfficialStatusTargetOption]
    var kinds: Set<OfficialStatusTargetOption.Kind> = [.provider, .product, .component]
    @Binding var selection: [StatusTargetRef]
    var maximum: Int?
    var immediate = false
    @PrismViewState private var showPicker = false
    @Environment(\.prismStrings) private var strings

    var body: some View {
        LabeledContent(title) {
            let names = selection.map { OfficialStatusTargetOption.title(for: $0, in: options) }
            let label = if immediate { names.first ?? strings.localized("选择", "Choose") }
            else { strings.localized("已选 \(names.count) 项", "\(names.count) selected") }
            Button(label + "…") { showPicker = true }
                .help(names.joined(separator: "\n"))
                .popover(isPresented: $showPicker) {
                    OfficialStatusTargetPicker(options: options, kinds: kinds, selection: $selection,
                                               maximum: maximum, immediate: immediate)
                }
        }
    }
}

private struct PrismProxySettings: View {
    private let model: PrismUIModel
    @PrismViewState private var controllerAddress: String
    @PrismViewState private var proxyHost: String
    @PrismViewState private var proxyPort: String
    @PrismViewState private var icmpAddress: String
    @PrismViewState private var secret = ""
    @PrismViewState private var confirmDeleteSecret = false
    @Environment(\.prismStrings) private var strings

    init(model: PrismUIModel) {
        self.model = model
        _controllerAddress = State(initialValue: model.settings.manualControllerURL?.absoluteString ?? "")
        _proxyHost = State(initialValue: model.settings.manualProxyHost ?? "")
        _proxyPort = State(initialValue: model.settings.manualProxyPort.map(String.init) ?? "")
        _icmpAddress = State(initialValue: model.settings.allowedICMPEntryHost ?? "")
    }

    var body: some View {
        Form {
            Section {
                Picker(strings(.proxySource), selection: setting(\.proxyDiscoveryPreference)) {
                    Text(strings(.autoDiscover)).tag(ProxyDiscoveryPreference.autoDiscover)
                    Text(strings(.manualController)).tag(ProxyDiscoveryPreference.manualController)
                    Text(strings(.systemProxy)).tag(ProxyDiscoveryPreference.systemProxyOnly)
                    Text(strings(.manualPort)).tag(ProxyDiscoveryPreference.manualProxyPort)
                    Text(strings(.observation)).tag(ProxyDiscoveryPreference.observationOnly)
                }
            }
            controllerSection
            if model.settings.proxyDiscoveryPreference == .manualProxyPort {
                Section(strings(.manualPort)) {
                    let rawHost = trimmed(proxyHost)
                    let rawPort = trimmed(proxyPort)
                    let port = UInt16(rawPort)
                    let validPort = rawPort.isEmpty || (port ?? 0) > 0
                    let validHost = rawHost.isEmpty || Self.isProxyHost(rawHost)
                    let hasChanges = rawHost != (model.settings.manualProxyHost ?? "")
                        || rawPort != (model.settings.manualProxyPort.map(String.init) ?? "")
                    TextField(strings(.proxyHost), text: $proxyHost, prompt: Text("127.0.0.1"))
                        .autocorrectionDisabled()
                    TextField(strings(.proxyPort), text: $proxyPort, prompt: Text("7890"))
                        .monospacedDigit()
                    if !validHost { validation(.badProxyHost) }
                    if !validPort { validation(.badProxyPort) }
                    Button(strings(.apply)) {
                        var settings = model.settings
                        settings.manualProxyHost = rawHost.isEmpty ? nil : rawHost
                        settings.manualProxyPort = port
                        model.updateSettings(settings)
                    }
                    .disabled(!validHost || !validPort || !hasChanges)
                }
            }
            icmpSection
        }
        .formStyle(.grouped)
        .onChange(of: model.settings.manualControllerURL) { _, url in controllerAddress = url?.absoluteString ?? "" }
        .onChange(of: model.settings.manualProxyHost) { _, host in proxyHost = host ?? "" }
        .onChange(of: model.settings.manualProxyPort) { _, port in proxyPort = port.map(String.init) ?? "" }
        .onChange(of: model.settings.allowedICMPEntryHost) { _, address in icmpAddress = address ?? "" }
        .onDisappear { secret.removeAll() }
        .alert(strings(.deleteSecretQuestion), isPresented: $confirmDeleteSecret) {
            Button(strings(.cancel), role: .cancel) {}
            Button(strings(.deleteSecretConfirm), role: .destructive) {
                secret.removeAll()
                model.actions.onDeleteControllerSecret()
            }
        }
    }

    private var controllerSection: some View {
        Section {
            if model.settings.proxyDiscoveryPreference == .manualController {
                let raw = trimmed(controllerAddress)
                let checked = AppSettings(manualControllerURL: URL(string: raw, encodingInvalidCharacters: false)).manualControllerURL
                let invalid = !raw.isEmpty && checked == nil
                TextField(strings(.controllerAddress), text: $controllerAddress, prompt: Text("http://127.0.0.1:9090"))
                    .autocorrectionDisabled()
                if invalid { validation(.badController) }
                Button(strings(.apply)) { setting(\.manualControllerURL).wrappedValue = checked }
                    .disabled(invalid || checked == model.settings.manualControllerURL)
                    .help(strings(.controllerNote))
            }
            SecureField(strings(.secret), text: $secret)
            HStack {
                Text(strings(model.controllerSecretConfigured ? .secretConfigured : .secretMissing))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if model.controllerSecretConfigured {
                    Button(strings(.deleteSecret)) { confirmDeleteSecret = true }
                }
                Button(strings(.saveSecret)) {
                    let submitted = secret
                    secret.removeAll()
                    model.actions.onSaveControllerSecret(submitted)
                }
                .disabled(secret.isEmpty)
            }
        } header: {
            Text(strings(.manualController))
        } footer: {
            if model.settings.proxyDiscoveryPreference == .manualController { Text(strings(.controllerNote)) }
            Text(strings(.secretNote))
        }
    }

    private var icmpSection: some View {
        Section {
            Toggle(strings(.enableICMP), isOn: setting(\.isICMPEnabled))
            Picker(strings(.icmpProbeMode), selection: setting(\.icmpProbeMode)) {
                Text(strings(.icmpModeAutomatic)).tag(IcmpProbeMode.automatic)
                Text(strings(.icmpModeManual)).tag(IcmpProbeMode.manualAuthorized)
            }
            Toggle(strings(.icmpTrustLocalConfig), isOn: setting(\.icmpTrustLocalConfig))
            if model.settings.icmpTrustLocalConfig {
                Text(strings(.icmpTrustLocalConfigNote))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            let raw = trimmed(icmpAddress)
            let invalid = !raw.isEmpty && !IcmpEntryAddress.isValidRemoteIPv4(raw)
            TextField(
                model.settings.icmpProbeMode == .manualAuthorized
                    ? strings(.icmpManualEndpointIPv4) : strings(.entryIPv4),
                text: $icmpAddress
            )
            .monospacedDigit()
            .autocorrectionDisabled()
            if invalid { validation(.badICMPEntryIPv4) }
            Button(strings(.apply)) { setting(\.allowedICMPEntryHost).wrappedValue = raw.isEmpty ? nil : raw }
                .disabled(invalid || raw == (model.settings.allowedICMPEntryHost ?? ""))
            LabeledContent(strings(.icmpStatus)) {
                Text(icmpStatusSummary).multilineTextAlignment(.trailing)
            }
            Text(icmpScopeSummary)
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text(icmpAuthorizationSummary)
                .font(.caption).foregroundStyle(.secondary)
            Text(icmpStatusDetail)
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } header: {
            Text(strings(.icmp))
        } footer: {
            Text(model.settings.icmpProbeMode == .automatic ? strings(.icmpModeAutomaticNote) : strings(.icmpModeManualNote))
            Text(strings(.icmpSessionNote))
        }
    }

    private var icmpScopeShort: String {
        let scope = model.icmpScope
            ?? (model.settings.icmpProbeMode == .manualAuthorized ? .configuredEndpoint : .verifiedEntry)
        return strings(scope == .verifiedEntry ? .icmpScopeVerified : .icmpScopeConfigured)
    }

    private var icmpStatusSummary: String {
        switch model.icmpStatus {
        case let .available(_, loss, _, samples, _):
            return strings(.icmpStatusAvailable, PrismFormat.percent(loss), String(samples), icmpScopeShort)
        case let .sampling(_, samples, minimum):
            return strings(.icmpSamplingWithScope, String(samples), String(minimum), icmpScopeShort)
        case let .unavailable(reason):
            return strings(icmpReasonLabel(reason))
        }
    }

    private func icmpReasonLabel(_ reason: IcmpUnavailableReason) -> PrismStrings.Entry {
        switch reason {
        case .disabled: .icmpDisabled
        case .entryHostUnidentified: .icmpEntryUnknown
        case .entryMappingAmbiguous: .icmpMappingAmbiguous
        case .directRoute: .icmpDirectRoute
        case .entryNotPermitted: .icmpNotAllowed
        case .manualEndpointInvalid: .icmpManualInvalid
        case .trustedConfigUnavailable: .icmpTrustedConfigUnavailable
        case .trustedConfigAmbiguous: .icmpTrustedConfigAmbiguous
        case .socketPermissionDenied: .icmpPermission
        case .icmpFilteredOrRateLimited: .icmpFiltered
        case .localOffline: .offline
        }
    }

    private var icmpScopeSummary: String {
        strings(model.settings.icmpProbeMode == .manualAuthorized ? .icmpScopeConfiguredFull : .icmpScopeVerifiedFull)
    }

    private var icmpAuthorizationSummary: String {
        let raw = model.settings.authorizedICMPEntryHost ?? ""
        let hostLine = IcmpEntryAddress.isValidRemoteIPv4(raw)
            ? strings(.icmpStatusAuthorized, raw) : strings(.icmpStatusUnauthorized)
        if model.settings.icmpTrustLocalConfig, model.settings.icmpProbeMode == .automatic {
            return strings(.icmpAuthorizationConfig) + " · " + hostLine
        }
        return hostLine
    }

    private var icmpStatusDetail: String {
        guard model.settings.isICMPEnabled else { return strings(.icmpDetailDisabled) }
        switch model.icmpStatus {
        case .available, .sampling:
            return strings(.icmpDetailAvailable)
        case let .unavailable(reason):
            switch reason {
            case .disabled: return strings(.icmpDetailDisabled)
            case .entryHostUnidentified: return strings(.icmpDetailEntryUnknown)
            case .entryMappingAmbiguous: return strings(.icmpDetailAmbiguous)
            case .directRoute: return strings(.icmpDetailDirect)
            case .entryNotPermitted: return strings(.icmpDetailNotPermitted)
            case .manualEndpointInvalid: return strings(.icmpDetailManualInvalid)
            case .trustedConfigUnavailable: return strings(.icmpDetailTrustedConfigUnavailable)
            case .trustedConfigAmbiguous: return strings(.icmpDetailTrustedConfigAmbiguous)
            case .socketPermissionDenied: return strings(.icmpDetailPermission)
            case .icmpFilteredOrRateLimited: return strings(.icmpDetailFiltered)
            case .localOffline: return strings(.icmpDetailOffline)
            }
        }
    }

    private func validation(_ title: PrismStrings.Entry) -> some View {
        Label(strings(title), systemImage: "exclamationmark.circle")
            .font(.caption)
            .foregroundStyle(.red)
    }

    private func trimmed(_ value: String) -> String { value.trimmingCharacters(in: .whitespacesAndNewlines) }

    private static func isIPv4(_ value: String) -> Bool {
        var address = in_addr()
        return value.withCString { inet_pton(AF_INET, $0, &address) == 1 }
    }

    private static func isProxyHost(_ value: String) -> Bool {
        if isIPv4(value) { return true }
        var address = in6_addr()
        if value.withCString({ inet_pton(AF_INET6, $0, &address) == 1 }) { return true }
        return value.wholeMatch(of: #/[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*\.?/#) != nil
            && value.split(separator: ".").last?.first?.isLetter == true
    }

    private func setting<Value>(_ key: WritableKeyPath<AppSettings, Value>) -> Binding<Value> {
        Binding {
            model.settings[keyPath: key]
        } set: { value in
            var settings = model.settings
            settings[keyPath: key] = value
            model.updateSettings(settings)
        }
    }
}
