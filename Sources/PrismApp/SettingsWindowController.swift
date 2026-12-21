import AppKit
import PrismUI
import SwiftUI

@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    private let model: PrismUIModel
    private let isVisualDemo: Bool

    init(model: PrismUIModel, isVisualDemo: Bool) {
        self.model = model
        self.isVisualDemo = isVisualDemo
        super.init(window: nil)
    }

    required init?(coder: NSCoder) { nil }

    private var localizedTitle: String {
        model.effectiveLanguage == .english ? "Prism Settings" : "Prism 设置"
    }

    func updateTitle() {
        window?.title = localizedTitle
    }

    func open() {
        if window == nil {
            let window = NSWindow(
                contentRect: NSRect(
                    x: 0, y: 0,
                    width: PrismPresentation.settingsWidth,
                    height: PrismPresentation.settingsHeight
                ),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered, defer: false
            )
            window.delegate = self
            window.title = localizedTitle
            window.titleVisibility = .visible
            window.isReleasedWhenClosed = false
            window.contentMinSize = NSSize(
                width: PrismPresentation.settingsMinimumWidth,
                height: PrismPresentation.settingsMinimumHeight
            )
            window.toolbarStyle = .preference
            window.center()
            self.window = window
        }
        guard let window else { return }
        updateTitle()
        if window.contentViewController == nil {
            window.contentViewController = NSHostingController(
                rootView: PrismSettingsView(model: model, isVisualDemo: isVisualDemo)
            )
            // Attaching the hosting controller shrinks the window to the view's
            // fitting size; restore the intended 660 × 500 default.
            window.setContentSize(NSSize(
                width: PrismPresentation.settingsWidth,
                height: PrismPresentation.settingsHeight
            ))
            window.center()
        }
        window.appearance = PrismPresentation.windowAppearance(for: model.settings.appearancePreference)
        showWindow(nil)
        window.makeKeyAndOrderFront(nil)
        // The app is `.accessory` and the floating panel never activates it, so
        // the settings window must explicitly take focus after being ordered in.
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        window?.contentViewController = nil
    }
}
