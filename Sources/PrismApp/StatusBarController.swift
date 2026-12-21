import AppKit
import PrismCore
import PrismUI
import SwiftUI

/// Arrow-less, screen-clamped replacement for the old `NSPopover` container.
///
/// `borderless` + `nonactivatingPanel` keeps the panel a pure floating surface:
/// no title bar, no anchor arrow, no dock/app activation, and it can still
/// become key so buttons, toggles and `Esc` keep working.
@MainActor
final class PrismFloatingPanel: NSPanel {
    /// Invoked when the user presses `Esc` while the panel is key.
    var onCancel: (@MainActor () -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }
}

@MainActor
final class StatusBarController: NSObject {
    private let model: PrismUIModel
    private let isVisualDemo: Bool
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let statusContent = PrismStatusBarContentView(frame: .zero)
    private let panel: PrismFloatingPanel
    private let dismissal = PrismPopoverDismissalMonitor()
    private lazy var settings = SettingsWindowController(model: model, isVisualDemo: isVisualDemo)
    private var appearancePreference: AppearancePreference?
    private var widthState = PrismMenuBarWidthState()
    private var isTrackingMenu = false
    private var hosting: NSHostingController<PrismPopoverView>?
    /// Last content height reported by SwiftUI, kept even while the panel is
    /// still opening so the first frame can be sized from real content.
    private var lastReportedContentHeight: CGFloat = 0
    /// Coalesced height waiting for the next main-runloop turn. SwiftUI reports
    /// geometry from inside a layout commit, where calling `panel.setFrame`
    /// hands the resize to `NSNextStepFrame` for later and re-enters the same
    /// race the shell's `resize(withOldSuperviewSize:)` invariant guards.
    private var pendingContentHeight: CGFloat?
    private var contentHeightApplyScheduled = false
    private var isSynchronizingPanelContent = false
    private var escapeMonitor: Any?
    private var panelAnchorFrame: CGRect?
    private var panelVisibleFrame: CGRect?
    private var panelScreenFrame: CGRect?
    private var isStopped = false
    private var isPanelVisible = false
    var visibilityChanged: ((Bool) -> Void)?

    init(model: PrismUIModel, isVisualDemo: Bool = false) {
        self.model = model
        self.isVisualDemo = isVisualDemo
        panel = PrismFloatingPanel(
            contentRect: NSRect(
                x: 0, y: 0,
                width: PrismPresentation.popoverWidth,
                height: PrismPresentation.defaultPopoverMaximumHeight
            ),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        super.init()

        panel.isFloatingPanel = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.animationBehavior = .none
        panel.isReleasedWhenClosed = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.onCancel = { [weak self] in self?.closePanel() }

        item.button?.target = self
        item.button?.action = #selector(statusItemClicked)
        // Respond on mouse-down for the left button: the old `leftMouseUp` mask
        // closed the panel on down and reopened it on up, so the icon could never
        // collapse the panel. Right-click still opens the context menu.
        item.button?.sendAction(on: [.leftMouseDown, .rightMouseUp])
        if let button = item.button {
            button.setAccessibilityTitle("Prism")
            statusContent.frame = button.bounds
            statusContent.autoresizingMask = [.width, .height]
            button.addSubview(statusContent)
        }

        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(accessibilityDisplayOptionsChanged),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(screenParametersDidChange),
            name: NSApplication.didChangeScreenParametersNotification, object: nil
        )
        update()
    }

    /// True once the status item button is attached to its menu bar window *and*
    /// that window reports a real on-screen menu bar frame.
    var isAnchorReady: Bool {
        guard let button = item.button else { return false }
        return presentationAnchorFrame(button: button, screen: anchorScreen(button: button)) != nil
    }

    var isPanelOpen: Bool { isPanelVisible }

    func update() {
        let appearance = model.settings.appearancePreference
        if appearancePreference != appearance {
            appearancePreference = appearance
            let native = PrismPresentation.windowAppearance(for: appearance)
            panel.appearance = native
            settings.window?.appearance = native
            if isPanelVisible { rebuildShellIfNeeded() }
        }

        guard let button = item.button else { return }
        let now = Date.now
        let language = model.effectiveLanguage
        let target = model.settings.menuBarConfiguration.latencyTarget
        let reading = model.menuBarPresentation(now: now, language: language)
        let tier = widthState.update(
            latencyMs: reading.latencyMs, sampleRevision: model.menuBarSampleRevisions[target],
            source: target.rawValue, deferShrink: isTrackingMenu
        )
        let presentation = tier == reading.latencyTier
            ? reading
            : model.menuBarPresentation(now: now, minimumTier: tier, language: language)
        if item.length != presentation.width { item.length = presentation.width }
        applyHighlight(presentation)
        let tooltip = PrismOfficialStatusPresentation.tooltip(model, isDemo: isVisualDemo, now: now)
        if button.toolTip != tooltip { button.toolTip = tooltip }
        let demoPrefix = isVisualDemo ? (language == .english ? "Demo · " : "演示模式 · ") : ""
        let accessibility = demoPrefix + presentation.accessibilityValue
        button.setAccessibilityValue(accessibility)
        settings.updateTitle()
    }

    @objc private func statusItemClicked() {
        defer { DispatchQueue.main.async { [weak self] in self?.applyHighlight() } }
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || (event?.type == .leftMouseDown && event?.modifierFlags.contains(.control) == true) {
            showContextMenu()
        } else if event?.type == .leftMouseDown, event?.modifierFlags.contains(.option) == true {
            if let url = PrismOfficialLinks.preferredURL(for: model) { model.actions.onOpenOfficialURL(url) }
        } else if isPanelVisible {
            closePanel()
        } else {
            openPopover()
        }
    }

    private func applyHighlight(_ presentation: PrismMenuBarPresentation? = nil) {
        guard !isStopped, let button = item.button else { return }
        let selected = isPanelVisible || isTrackingMenu
        button.highlight(selected)
        statusContent.apply(
            presentation ?? model.menuBarPresentation(
                minimumTier: widthState.tier, language: model.effectiveLanguage
            ),
            selected: selected
        )
    }

    func openPopover() {
        guard !isStopped, !isPanelVisible, let button = item.button else { return }
        let screen = anchorScreen(button: button)
        let screenFrame = screen?.frame
        let visibleFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1_440, height: 900)
        // macOS 27 briefly reports the status bar window at the screen origin
        // (or below it) before placing it in the menu bar. Anchoring to that
        // provisional rect is exactly what pushed the old popover to y = -220,
        // so only a menu-bar-resident frame counts as an anchor.
        let anchorFrame = presentationAnchorFrame(button: button, screen: screen)
        let maximumHeight = PrismFloatingPanelLayout.maximumHeight(
            fitting: visibleFrame, anchorFrame: anchorFrame, screenFrame: screenFrame
        )

        lastReportedContentHeight = 0
        pendingContentHeight = nil
        let host = NSHostingController(rootView: PrismPopoverView(
            model: model,
            isVisualDemo: isVisualDemo,
            onContentHeightChange: { [weak self] height in self?.contentHeightChanged(height) }
        ))
        // The window shell is the single height authority. Leaving
        // `NSHostingController.sizingOptions` at its default lets the hosting
        // controller advertise and drive its own ideal size, which then gets
        // centred inside a resized hosting view — the exact source of the
        // `-(newHeight - oldHeight) / 2` ScrollView drift.
        host.sizingOptions = []
        host.view.translatesAutoresizingMaskIntoConstraints = true
        // `PrismPanelShellView.syncFrames(to:)` is the only height authority.
        // A non-empty mask here would let both the clip resize and the explicit
        // sync apply the same delta — the V-R1-P1 double-height bug.
        host.view.autoresizingMask = []
        hosting = host
        panelAnchorFrame = anchorFrame
        panelVisibleFrame = visibleFrame
        panelScreenFrame = screenFrame

        // Lay the SwiftUI tree out once off screen so the first measured height is
        // the real content height, not the provisional screen ceiling.
        host.view.frame = NSRect(
            x: 0, y: 0, width: PrismPresentation.popoverWidth, height: maximumHeight
        )
        host.view.layoutSubtreeIfNeeded()
        let height = measuredPanelHeight(
            host: host, visibleFrame: visibleFrame, anchorFrame: anchorFrame,
            screenFrame: screenFrame, maximumHeight: maximumHeight
        )
        let target = PrismFloatingPanelLayout.frame(
            panelSize: CGSize(width: PrismPresentation.popoverWidth, height: height),
            anchorFrame: anchorFrame,
            visibleFrame: visibleFrame,
            screenFrame: screenFrame
        )

        let shell = PrismPanelShellView(
            content: host.view,
            cornerRadius: PrismPresentation.floatingPanelCornerRadius,
            usesGlass: !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency,
            appearance: PrismPresentation.windowAppearance(for: model.settings.appearancePreference)
        )
        panel.contentView = shell
        applyPanelFrame(target, display: false)

        isPanelVisible = true
        applyHighlight()
        panel.alphaValue = 0
        panel.makeKeyAndOrderFront(nil)
        // One layout pass with the panel on screen settles any remaining
        // difference (e.g. scroll-indicator measurement) before the fade-in.
        panel.displayIfNeeded()
        host.view.layoutSubtreeIfNeeded()
        let settled = measuredPanelHeight(
            host: host, visibleFrame: visibleFrame, anchorFrame: anchorFrame,
            screenFrame: screenFrame, maximumHeight: maximumHeight
        )
        if abs(settled - panel.frame.height) > 0.5 {
            applyPanelFrame(
                PrismFloatingPanelLayout.frame(
                    panelSize: CGSize(width: PrismPresentation.popoverWidth, height: settled),
                    anchorFrame: anchorFrame,
                    visibleFrame: visibleFrame,
                    screenFrame: screenFrame
                ),
                display: false
            )
        }
        dismissal.start(
            panel: panel,
            anchorFrameProvider: { [weak self] in self?.statusItemScreenFrame() },
            onDismiss: { [weak self] in self?.closePanel() }
        )
        installEscapeMonitor()
        fadeInPanel()
        visibilityChanged?(true)
    }

    private func measuredPanelHeight(
        host: NSHostingController<PrismPopoverView>,
        visibleFrame: CGRect,
        anchorFrame: CGRect?,
        screenFrame: CGRect?,
        maximumHeight: CGFloat
    ) -> CGFloat {
        // `PrismPopoverView` no longer fixes its own height (that fought the
        // hosting view), so prefer the height SwiftUI reported while laying the
        // tree out off screen and only fall back to `sizeThatFits`.
        let measured: CGFloat
        if lastReportedContentHeight > 1 {
            measured = lastReportedContentHeight
        } else {
            let fitted = host.sizeThatFits(
                in: NSSize(width: PrismPresentation.popoverWidth, height: maximumHeight)
            )
            measured = fitted.height > 1 ? fitted.height : maximumHeight
        }
        return PrismFloatingPanelLayout.panelHeight(
            contentHeight: measured, fitting: visibleFrame,
            anchorFrame: anchorFrame, screenFrame: screenFrame
        )
    }

    /// Applies a window frame and pins the AppKit shell to it in the same turn.
    ///
    /// `NSWindow` resizes its content view, but the clip/glass wrappers and the
    /// `NSHostingView` keep their previous frames until the next layout pass.
    /// During that gap the hosting view is taller than its SwiftUI root, which
    /// centres the content and moves the AX scroll area up by
    /// `(newHeight - oldHeight) / 2`. Syncing explicitly eliminates the drift.
    private func applyPanelFrame(_ frame: NSRect, display: Bool) {
        panel.setFrame(frame, display: display)
        synchronizePanelContent(to: frame.size)
    }

    private func synchronizePanelContent(to size: NSSize) {
        guard let shell = panel.contentView as? PrismPanelShellView else { return }
        // The shell writes every frame (shell, glass, clip, hosting view) from
        // the outside in and never derives a rect from the previous height, so
        // a grow/shrink can never stack AppKit's automatic delta on top.
        shell.syncFrames(to: size)
        // A SwiftUI geometry callback can fire while this method is already
        // driving a layout pass; re-entering `layoutSubtreeIfNeeded` there would
        // be re-entrant, and the frames above are already final.
        guard !isSynchronizingPanelContent else { return }
        isSynchronizingPanelContent = true
        defer { isSynchronizingPanelContent = false }
        shell.layoutSubtreeIfNeeded()
        hosting?.view.layoutSubtreeIfNeeded()
        panel.layoutIfNeeded()
        // A child layout pass may still have nudged the clip or the hosting
        // view (e.g. a glass content view relayout); re-pin the exact rect so
        // the settled state is always the requested size.
        shell.syncFrames(to: size)
    }

    /// Light 0.12 s fade-in, skipped entirely when Reduce Motion is on.
    private func fadeInPanel() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            panel.alphaValue = 1
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            panel.animator().alphaValue = 1
        }
    }

    /// SwiftUI reports its real content height once laid out; resize the panel to
    /// it (never past the screen ceiling) while the top edge stays anchored.
    ///
    /// The actual `setFrame` is deliberately deferred to the next main-runloop
    /// turn: running it inside the `.onGeometryChange` commit is what made
    /// `NSNextStepFrame` defer its own resize and re-apply the height delta on
    /// top of an already-synced shell. Repeated reports coalesce into a single
    /// pending height so a burst of geometry changes only sizes the panel once.
    private func contentHeightChanged(_ height: CGFloat) {
        guard height.isFinite, height > 0 else { return }
        // Keep the measurement for the next open even if the panel is not on
        // screen yet: the off-screen sizing pass reports the real content height
        // before `isPanelVisible` flips to true.
        lastReportedContentHeight = height
        guard isPanelVisible, let visible = panelVisibleFrame else { return }
        // Skip the main-queue hop entirely when the clamped target height is
        // already what the panel shows.
        let targetHeight = PrismFloatingPanelLayout.panelHeight(
            contentHeight: height, fitting: visible,
            anchorFrame: panelAnchorFrame, screenFrame: panelScreenFrame
        )
        guard abs(targetHeight - panel.frame.height) > 0.5 else {
            pendingContentHeight = nil
            return
        }
        pendingContentHeight = height
        guard !contentHeightApplyScheduled else { return }
        contentHeightApplyScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.contentHeightApplyScheduled = false
            self.applyPendingContentHeight()
        }
    }

    /// Applies the last coalesced height on a clean runloop turn, when the window
    /// can resize synchronously instead of racing the deferred superview pass.
    private func applyPendingContentHeight() {
        guard let height = pendingContentHeight else { return }
        pendingContentHeight = nil
        guard isPanelVisible, let visible = panelVisibleFrame else { return }
        let targetHeight = PrismFloatingPanelLayout.panelHeight(
            contentHeight: height, fitting: visible,
            anchorFrame: panelAnchorFrame, screenFrame: panelScreenFrame
        )
        guard abs(targetHeight - panel.frame.height) > 0.5 else { return }
        // `frame(panelSize:anchorFrame:visibleFrame:screenFrame:)` already falls back
        // to the top-right corner when the status item window is not attached yet,
        // so a missing anchor must not drop the resize.
        let target = PrismFloatingPanelLayout.frame(
            panelSize: CGSize(width: PrismPresentation.popoverWidth, height: targetHeight),
            anchorFrame: panelAnchorFrame,
            visibleFrame: visible,
            screenFrame: panelScreenFrame
        )
        applyPanelFrame(target, display: true)
    }

    @objc private func screenParametersDidChange() {
        guard isPanelVisible, !isStopped, let button = item.button else { return }
        let screen = anchorScreen(button: button)
        let screenFrame = screen?.frame
        let visibleFrame = screen?.visibleFrame ?? panelVisibleFrame ?? NSRect(x: 0, y: 0, width: 1_440, height: 900)
        let anchorFrame = presentationAnchorFrame(button: button, screen: screen)
        panelScreenFrame = screenFrame
        panelVisibleFrame = visibleFrame
        panelAnchorFrame = anchorFrame

        let desiredHeight = lastReportedContentHeight > 1 ? lastReportedContentHeight : panel.frame.height
        let clampedHeight = PrismFloatingPanelLayout.panelHeight(
            contentHeight: desiredHeight, fitting: visibleFrame,
            anchorFrame: anchorFrame, screenFrame: screenFrame
        )
        let target = PrismFloatingPanelLayout.frame(
            panelSize: CGSize(width: PrismPresentation.popoverWidth, height: clampedHeight),
            anchorFrame: anchorFrame,
            visibleFrame: visibleFrame,
            screenFrame: screenFrame
        )
        if panel.frame != target {
            applyPanelFrame(target, display: true)
        }
    }

    private func rebuildShellIfNeeded() {
        guard let host = hosting, isPanelVisible else { return }
        // Detach first: the new shell's initialiser re-parents `host.view` into
        // its clip view, so a later `removeFromSuperview()` would empty it.
        host.view.removeFromSuperview()
        let shell = PrismPanelShellView(
            content: host.view,
            cornerRadius: PrismPresentation.floatingPanelCornerRadius,
            usesGlass: !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency,
            appearance: PrismPresentation.windowAppearance(for: model.settings.appearancePreference)
        )
        panel.contentView = shell
        synchronizePanelContent(to: panel.frame.size)
    }

    @objc private func accessibilityDisplayOptionsChanged() {
        if isPanelVisible { rebuildShellIfNeeded() }
    }

    private func statusItemScreenFrame() -> CGRect? {
        guard let button = item.button else { return nil }
        let screen = anchorScreen(button: button)
        if presentationAnchorFrame(button: button, screen: screen) != nil,
           let window = button.window {
            return window.convertToScreen(button.convert(button.bounds, to: nil))
        }
        // The window has not settled yet: the button's accessibility frame is
        // still a usable hit rect, so the dismissal filter keeps working.
        let fallback = button.accessibilityFrame()
        return fallback.width >= 1 && fallback.height >= 1 ? fallback : nil
    }

    private func anchorScreen(button: NSStatusBarButton) -> NSScreen? {
        if let window = button.window {
            let frame = window.frame
            if frame.width >= 1, frame.height >= 1 {
                let center = CGPoint(x: frame.midX, y: frame.midY)
                if let containing = NSScreen.screens.first(where: { $0.frame.contains(center) }) {
                    return containing
                }
                if let bestOverlap = NSScreen.screens.max(by: { lhs, rhs in
                    let left = lhs.frame.intersection(frame)
                    let right = rhs.frame.intersection(frame)
                    return (left.isNull ? 0 : left.width * left.height) < (right.isNull ? 0 : right.width * right.height)
                }), !bestOverlap.frame.intersection(frame).isNull {
                    return bestOverlap
                }
            }
            if let windowScreen = window.screen { return windowScreen }
        }
        return NSScreen.main ?? NSScreen.screens.first
    }

    /// The status item button's screen frame, only once it actually sits in the
    /// menu bar strip of `screen`. Returns nil for provisional off-screen frames
    /// so the caller falls back to the guaranteed top-right visible-frame anchor.
    private func presentationAnchorFrame(
        button: NSStatusBarButton, screen: NSScreen?
    ) -> CGRect? {
        guard let window = button.window, let screen else { return nil }
        let buttonRect = window.convertToScreen(button.convert(button.bounds, to: nil))
        let frame = (buttonRect.width >= 1 && buttonRect.height >= 1) ? buttonRect : window.frame
        guard frame.width >= 1, frame.height >= 1 else { return nil }
        guard frame.midX >= screen.frame.minX, frame.midX <= screen.frame.maxX else { return nil }
        guard frame.minY >= screen.visibleFrame.maxY - 64,
              frame.maxY <= screen.frame.maxY + 2 else { return nil }
        return frame
    }

    private func installEscapeMonitor() {
        removeEscapeMonitor()
        escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.keyCode == 53, self.isPanelVisible else { return event }
            self.closePanel()
            return nil
        }
    }

    private func removeEscapeMonitor() {
        if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
        escapeMonitor = nil
    }

    private func closePanel() {
        guard isPanelVisible || hosting != nil else { return }
        isPanelVisible = false
        applyHighlight()
        pendingContentHeight = nil
        dismissal.stop()
        removeEscapeMonitor()
        panel.orderOut(nil)
        // Drop the SwiftUI hierarchy so the closed panel never keeps refreshing.
        hosting?.view.removeFromSuperview()
        hosting = nil
        panel.contentView = nil
        panelAnchorFrame = nil
        panelVisibleFrame = nil
        panelScreenFrame = nil
        visibilityChanged?(false)
    }

    func openSettings() {
        closePanel()
        settings.open()
    }

    func openVisualDemoContextMenu() {
        guard isVisualDemo else { return }
        showContextMenu()
    }

    private func showContextMenu() {
        guard let button = item.button else { return }
        isTrackingMenu = true
        defer { isTrackingMenu = false; update() }
        closePanel()
        applyHighlight()
        let english = model.effectiveLanguage == .english
        func t(_ chinese: String, _ englishText: String) -> String {
            english ? englishText : chinese
        }
        let menu = NSMenu()
        menu.autoenablesItems = false
        let heading = NSMenuItem(title: "Prism", action: nil, keyEquivalent: "")
        heading.isEnabled = false
        menu.addItem(heading)
        menu.addItem(.separator())
        addCommand(t("显示网络监控", "Show Network Monitor"), to: menu) { $0.show(.network) }
        addCommand(t("显示服务状态", "Show Service Status"), to: menu) { $0.show(.serviceStatus) }
        menu.addItem(.separator())

        let configuration = model.settings.menuBarConfiguration
        let latency = addSubmenu(t("延迟监测对象", "Latency Target"), to: menu)
        for target in MenuBarLatencyTarget.allCases {
            addCommand(
                target.serviceID?.displayName ?? t("综合", "Combined"),
                to: latency,
                checked: configuration.latencyTarget == target
            ) {
                $0.changeMenuBar { $0.latencyTarget = target }
            }
        }
        let scope = addSubmenu(t("官方状态关注对象", "Official Status Scope"), to: menu)
        let providers: [(String, OfficialStatusWatchScope)] = [
            (t("跟随延迟", "Follow Latency"), .followLatencyTarget),
            (t("全部关注", "All Watched Services"), .allWatchedServices),
        ] + StatusProviderID.independentlyReported.map { ($0.displayName, .provider($0)) }
        for (label, choice) in providers { addScope(label, choice: choice, to: scope) }
        scope.addItem(.separator())
        let shortcuts = OfficialStatusTargetOption.catalog(snapshots: [:])
        for name in ["ChatGPT Work", "Dots", "Codex", "Claude Code", "Claude Cowork"] {
            guard let target = shortcuts.first(where: { $0.path.last == name })?.target else { continue }
            switch target {
            case let .product(provider, id):
                addScope(name, choice: .product(providerID: provider, productID: id), to: scope)
            default:
                addScope(name, choice: .component(target), to: scope)
            }
        }
        let display = addSubmenu(t("菜单栏显示方式", "Menu Bar Style"), to: menu)
        for mode in PrismMenuBarMode.allCases {
            addCommand(mode.title(english: english), to: display, checked: mode.matches(configuration)) {
                $0.changeMenuBar { mode.apply(to: &$0) }
            }
        }
        display.addItem(.separator())
        for density in MenuBarDensity.allCases {
            addCommand(
                density == .compact ? t("紧凑", "Compact") : t("标准", "Standard"),
                to: display,
                checked: configuration.density == density
            ) {
                $0.changeMenuBar { $0.density = density }
            }
        }
        menu.addItem(.separator())
        addCommand(t("立即刷新", "Refresh Now"), to: menu) {
            $0.model.actions.onRefreshNow()
            $0.model.actions.onRefreshOfficialStatus()
        }
        addCommand(
            model.isPaused ? t("恢复监测", "Resume Monitoring") : t("暂停监测", "Pause Monitoring"),
            to: menu
        ) { $0.model.actions.onTogglePause() }
        menu.addItem(.separator())
        addCommand(t("设置…", "Settings…"), to: menu) { $0.openSettings() }
        addCommand(t("检查更新…", "Check for Updates…"), to: menu) {
            $0.model.requestedSettingsSection = .about
            $0.openSettings()
            $0.model.actions.onCheckForUpdates()
        }
        addCommand(t("退出 Prism", "Quit Prism"), to: menu) { $0.model.actions.onQuit() }
        let screen = anchorScreen(button: button)
        if let screen, let anchor = presentationAnchorFrame(button: button, screen: screen) {
            let top = PrismFloatingPanelLayout.menuBarBottomY(
                anchorFrame: anchor, visibleFrame: screen.visibleFrame, screenFrame: screen.frame
            )
            // AppKit positions the menu content, while the glass menu window
            // extends 5 points above that origin on the supported macOS style.
            // Reserve that chrome so the first visible frame clears the bar.
            menu.popUp(positioning: nil, at: NSPoint(x: anchor.minX, y: top - 5), in: nil)
        } else {
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.minY), in: button)
        }
    }

    private func show(_ tab: PrismMainTab) {
        model.selectedDetailService = nil
        model.selectedIncident = nil
        model.selectMainTab(tab)
        openPopover()
    }

    private func addScope(_ title: String, choice: OfficialStatusWatchScope, to menu: NSMenu) {
        let scope = model.settings.menuBarConfiguration.officialStatusScope
        let checked: Bool
        if case let .component(first) = scope, case let .component(second) = choice {
            checked = first.id == second.id
        } else {
            checked = scope == choice
        }
        addCommand(title, to: menu, checked: checked) {
            $0.changeMenuBar { $0.officialStatusScope = choice }
        }
    }

    private func changeMenuBar(_ change: (inout MenuBarConfiguration) -> Void) {
        var settings = model.settings
        change(&settings.menuBarConfiguration)
        model.updateSettings(settings)
        update()
    }

    private func addSubmenu(_ title: String, to menu: NSMenu) -> NSMenu {
        let entry = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let submenu = NSMenu(title: title)
        submenu.autoenablesItems = false
        entry.submenu = submenu
        menu.addItem(entry)
        return submenu
    }

    private typealias MenuCommand = @MainActor (StatusBarController) -> Void

    private func addCommand(_ title: String, to menu: NSMenu, checked: Bool = false, perform: @escaping MenuCommand) {
        let entry = NSMenuItem(title: title, action: #selector(runCommand(_:)), keyEquivalent: "")
        entry.target = self
        entry.state = checked ? .on : .off
        entry.representedObject = perform
        menu.addItem(entry)
    }

    @objc private func runCommand(_ sender: NSMenuItem) {
        (sender.representedObject as? MenuCommand)?(self)
    }

    func stop() {
        guard !isStopped else { return }
        isStopped = true
        visibilityChanged = nil
        dismissal.stop()
        removeEscapeMonitor()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        NotificationCenter.default.removeObserver(self)
        closePanel()
        panel.onCancel = nil
        settings.close()
        NSStatusBar.system.removeStatusItem(item)
    }
}
