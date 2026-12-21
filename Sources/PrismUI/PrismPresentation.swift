import AppKit
import SwiftUI
import PrismCore
import PrismMetrics

public enum PrismPresentation {
    public static let popoverWidth: CGFloat = 392
    /// Hard ceiling for the floating panel, further clamped by the screen.
    ///
    /// 724 pt (instead of 680 pt) keeps the tallest legal overview — the anomaly
    /// demo with its top "演示模式" strip and the 403 diagnostic banner — fully on
    /// screen without slicing the footer line in half. On shorter screens the
    /// `visibleFrame.height - heightMargin` clamp still wins.
    public static let defaultPopoverMaximumHeight: CGFloat = 724
    public static let floatingPanelCornerRadius: CGFloat = 22
    public static let settingsWidth: CGFloat = 660
    public static let settingsHeight: CGFloat = 500
    public static let settingsMinimumWidth: CGFloat = 620
    public static let settingsMinimumHeight: CGFloat = 440

    public static func windowAppearance(for preference: AppearancePreference) -> NSAppearance? {
        switch preference {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }

    static func colorScheme(for preference: AppearancePreference) -> ColorScheme? {
        switch preference {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

/// Pure geometry for the arrow-less floating panel that replaces `NSPopover`.
///
/// All rects use AppKit screen coordinates (origin bottom-left). The math is
/// deliberately total: whatever the anchor or the screen, the returned frame is
/// always fully inside `visibleFrame`, so the panel can never end up above the
/// menu bar or off the left/right/bottom screen edges. Keeping it a pure value
/// type makes the clamping rules directly unit-testable.
public enum PrismFloatingPanelLayout {
    /// Gap between the menu bar bottom line and the top edge of the panel.
    ///
    /// 0 pt places the borderless panel flush against the menu bar bottom line,
    /// matching macOS System Sound / Control Center dropdowns (no arrow, no
    /// downward ~6 pt gap). Window shadow renders outside `panel.frame`.
    public static let topGap: CGFloat = 0
    /// Minimum breathing room from the left and right screen edges.
    public static let horizontalInset: CGFloat = 10
    /// Minimum breathing room above the bottom screen edge.
    public static let bottomInset: CGFloat = 12
    /// Fallback inset from the top-right corner when no anchor window exists.
    public static let fallbackInset: CGFloat = 16
    /// Trim that keeps the clamped height clear of the bottom screen edge.
    public static let heightMargin: CGFloat = 24
    /// Smallest useful panel height; the content scrolls below it.
    public static let minimumHeight: CGFloat = 220

    /// Resolves the exact AppKit Y coordinate of the menu bar bottom line.
    ///
    /// AppKit screen coordinates place the origin at the bottom-left of the
    /// primary display (+Y upward):
    /// - With a permanently visible menu bar (`screenFrame.maxY > visibleFrame.maxY + 1`),
    ///   `visibleFrame.maxY` is the menu bar bottom line, even if the status item
    ///   window sits higher inside a notched menu bar or extends ~1–2 pt below it.
    /// - With an auto-hidden menu bar (`screenFrame.maxY == visibleFrame.maxY`),
    ///   a revealed status item's `anchorFrame.minY` defines the menu bar bottom line.
    public static func menuBarBottomY(
        anchorFrame: CGRect?,
        visibleFrame: CGRect,
        screenFrame: CGRect? = nil
    ) -> CGFloat {
        if let screenFrame, screenFrame.maxY - visibleFrame.maxY > 1 {
            return visibleFrame.maxY
        }
        guard let anchorFrame else { return visibleFrame.maxY }
        if anchorFrame.minY >= visibleFrame.maxY - 2 {
            return visibleFrame.maxY
        }
        return max(visibleFrame.minY, min(anchorFrame.minY, visibleFrame.maxY))
    }

    /// Largest panel height that still fits below the menu bar bottom line.
    public static func maximumHeight(
        fitting visibleFrame: CGRect,
        anchorFrame: CGRect? = nil,
        screenFrame: CGRect? = nil
    ) -> CGFloat {
        let topY = menuBarBottomY(anchorFrame: anchorFrame, visibleFrame: visibleFrame, screenFrame: screenFrame) - topGap
        let availableFromTop = topY - (visibleFrame.minY + bottomInset)
        let screenBudget = min(visibleFrame.height - heightMargin, availableFromTop)
        return max(minimumHeight, min(PrismPresentation.defaultPopoverMaximumHeight, screenBudget))
    }

    /// Measured content height, clamped to the screen budget.
    public static func panelHeight(
        contentHeight: CGFloat,
        fitting visibleFrame: CGRect,
        anchorFrame: CGRect? = nil,
        screenFrame: CGRect? = nil
    ) -> CGFloat {
        let ceiling = maximumHeight(fitting: visibleFrame, anchorFrame: anchorFrame, screenFrame: screenFrame)
        guard contentHeight.isFinite, contentHeight > 0 else { return ceiling }
        return max(minimumHeight, min(contentHeight, ceiling))
    }

    /// - Parameters:
    ///   - panelSize: desired panel size; width is `popoverWidth`, height is the
    ///     measured content height already clamped by `panelHeight(…)`.
    ///   - anchorFrame: menu bar status item button rect in AppKit screen
    ///     coordinates, or `nil` when the status item window is not attached yet.
    ///   - visibleFrame: target screen `visibleFrame`.
    ///   - screenFrame: optional full target `screen.frame` to distinguish a
    ///     visible menu bar from an auto-hidden one.
    public static func frame(
        panelSize: CGSize,
        anchorFrame: CGRect?,
        visibleFrame: CGRect,
        screenFrame: CGRect? = nil
    ) -> CGRect {
        let width = min(max(panelSize.width, 1), max(visibleFrame.width, 1))
        let topY = menuBarBottomY(anchorFrame: anchorFrame, visibleFrame: visibleFrame, screenFrame: screenFrame) - topGap
        let maxHeightBelowTop = max(1, topY - visibleFrame.minY)
        let height = min(max(panelSize.height, 1), min(max(visibleFrame.height, 1), maxHeightBelowTop))

        let hasHorizontalRoom = visibleFrame.width >= width + horizontalInset * 2
        let minimumX = hasHorizontalRoom ? visibleFrame.minX + horizontalInset : visibleFrame.minX
        let maximumX = hasHorizontalRoom
            ? visibleFrame.maxX - width - horizontalInset
            : max(visibleFrame.minX, visibleFrame.maxX - width)
        let lastX = max(visibleFrame.minX, visibleFrame.maxX - width)

        let originX: CGFloat
        if let anchorFrame {
            // Align the panel's leading edge with the status item so it expands
            // down-and-right like macOS System Sound, clamping cleanly inside
            // narrow or edge-adjacent screens.
            originX = min(max(anchorFrame.minX, minimumX), max(minimumX, maximumX))
        } else {
            // Early launch (`--ui-demo-capture`) has no status item window yet:
            // pin flush under the menu bar near the top-right corner.
            let fallbackX = visibleFrame.maxX - width - fallbackInset
            originX = min(max(fallbackX, visibleFrame.minX), lastX)
        }

        // Keep `maxY == topY` invariant whenever the panel fits above the bottom
        // edge; never lift the panel up across the menu bar bottom line.
        let idealY = topY - height
        let minimumY = min(idealY, visibleFrame.minY + bottomInset)
        let originY = max(visibleFrame.minY, max(minimumY, idealY))

        return CGRect(
            x: min(max(originX, visibleFrame.minX), lastX),
            y: min(originY, max(visibleFrame.minY, topY - height)),
            width: width,
            height: height
        )
    }
}

// MARK: - Floating panel AppKit shell

/// Rounded clipping wrapper so the SwiftUI content never paints over the glass
/// corners. One layer, no nested glass.
///
/// Geometry is owned by an explicit frame assignment only: `autoresizesSubviews`
/// is off and the hosting view has an empty `autoresizingMask`, so AppKit can
/// never add a parent height delta to the content a second time (V-R1-P1).
@MainActor
private final class PrismRoundedClipView: NSView {
    private let content: NSView

    init(content: NSView, cornerRadius: CGFloat) {
        self.content = content
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = cornerRadius
        layer?.masksToBounds = true
        autoresizesSubviews = false
        translatesAutoresizingMaskIntoConstraints = true
        autoresizingMask = []
        content.translatesAutoresizingMaskIntoConstraints = true
        content.autoresizingMask = []
        addSubview(content)
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        content.frame = bounds
    }
}

/// The single Liquid Glass shell. Exactly one glass layer wraps the whole panel:
/// the content cards and the chart stay glass-free. When the user enables
/// Reduce Transparency it degrades to an opaque semantic background with a
/// hairline 22 pt rounded stroke.
///
/// The shell is the floating panel's single geometry authority. Every wrapper
/// (`glass`, the rounded clip, and the hosting content view) has automatic
/// subview resizing disabled, and `syncFrames(to:)` writes all four frames from
/// the outside in. That makes the resize idempotent: growing `H_old → H_new`
/// yields exactly `H_new`, never `H_new + (H_new - H_old)`.
@MainActor
public final class PrismPanelShellView: NSView {
    private let content: NSView
    private let clip: PrismRoundedClipView
    private let glass: NSGlassEffectView?

    public init(content: NSView, cornerRadius: CGFloat, usesGlass: Bool, appearance: NSAppearance?) {
        self.content = content
        clip = PrismRoundedClipView(content: content, cornerRadius: cornerRadius)
        glass = usesGlass ? NSGlassEffectView() : nil
        super.init(frame: .zero)
        if let appearance { self.appearance = appearance }
        wantsLayer = true
        layer?.cornerRadius = cornerRadius
        if let glass {
            glass.style = .regular
            glass.cornerRadius = cornerRadius
            addSubview(glass)
            glass.contentView = clip
        } else {
            layer?.masksToBounds = true
            addSubview(clip)
            updateOpaqueSurface()
        }
        // Disable every automatic resize path after the hierarchy exists, so
        // nothing AppKit does while parenting can re-enable a mask behind us.
        autoresizesSubviews = false
        glass?.autoresizesSubviews = false
        glass?.translatesAutoresizingMaskIntoConstraints = true
        glass?.autoresizingMask = []
        clip.autoresizesSubviews = false
        clip.translatesAutoresizingMaskIntoConstraints = true
        clip.autoresizingMask = []
        content.translatesAutoresizingMaskIntoConstraints = true
        content.autoresizingMask = []
    }

    public required init?(coder: NSCoder) { nil }

    /// AppKit's private `NSNextStepFrame` (`contentView`'s superview in a real
    /// window) resizes its subviews with the *old superview size* after a
    /// deferred `setFrameSize:`. Applying that delta would stack a second time
    /// on a shell that `syncFrames(to:)` already moved to `H_new`, bloating it
    /// to `H_new + Δ` (V-R1-P1). The shell therefore ignores `oldSize` entirely
    /// and re-pins itself to the live parent bounds, which is the only size the
    /// window actually has when this runs.
    public override func resize(withOldSuperviewSize oldSize: NSSize) {
        if let superview, frame != superview.bounds {
            frame = superview.bounds
        }
        pinChildren(to: bounds)
    }

    /// Pins the shell and every wrapper to exactly `size`, outermost first.
    ///
    /// Once the shell is a window `contentView`, the live parent bounds — not
    /// the caller's not-yet-applied `size` — is the single source of truth.
    /// Pre-writing `self.frame = size` there is exactly what let AppKit's
    /// delayed superview resize add the same delta again. Only the off-screen
    /// unit-test path (`superview == nil`) honours `size` directly.
    public func syncFrames(to size: NSSize) {
        let rect: NSRect
        if let superview {
            rect = superview.bounds
            if frame != rect { frame = rect }
        } else {
            rect = NSRect(origin: .zero, size: size)
            frame = rect
        }
        pinChildren(to: rect)
    }

    public override func layout() {
        if let superview, frame != superview.bounds {
            frame = superview.bounds
        }
        super.layout()
        pinChildren(to: bounds)
    }

    /// Writes the three wrappers to an absolute rect so nothing is ever derived
    /// from a previous height: grow/shrink cycles cannot accumulate a drift.
    private func pinChildren(to rect: NSRect) {
        glass?.frame = rect
        clip.frame = rect
        content.frame = rect
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateOpaqueSurface()
    }

    private func updateOpaqueSurface() {
        guard glass == nil, let layer else { return }
        // `NSColor.windowBackgroundColor` resolves against this view's effective
        // appearance, so light/dark and high contrast both stay legible.
        layer.backgroundColor = NSColor.windowBackgroundColor.cgColor
        layer.borderColor = NSColor.separatorColor.cgColor
        layer.borderWidth = 1 / max(window?.backingScaleFactor ?? 2, 1)
    }
}

/// Closes the floating panel on any click outside its frame and on app
/// deactivation, while leaving clicks inside the panel or on the status item
/// button to the panel and the button's own `toggle`.
@MainActor
public final class PrismPopoverDismissalMonitor {
    public typealias AnchorFrameProvider = @MainActor () -> CGRect?

    private var localMonitor: Any?
    private var globalMonitor: Any?
    private var resignObserver: (any NSObjectProtocol)?
    private var dismissAction: (@MainActor () -> Void)?
    private var generation: UInt64 = 0

    public init() {}

    public func start(
        panel: NSPanel,
        anchorFrameProvider: @escaping AnchorFrameProvider,
        onDismiss: @escaping @MainActor () -> Void
    ) {
        stop()
        let currentGeneration = generation
        dismissAction = onDismiss

        // A click belongs to the panel surface (so SwiftUI can handle it) when it
        // lands inside the panel frame or on the status item button rectangle.
        let isOwnedClick: @MainActor (CGPoint) -> Bool = {
            guard panel.isVisible else { return true }
            if panel.frame.contains($0) { return true }
            if let anchor = anchorFrameProvider(), anchor.contains($0) { return true }
            return false
        }

        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self, weak panel] event in
            guard let self, panel?.isVisible == true, self.generation == currentGeneration else { return event }
            // Clicks inside the panel, or on the status item button, must reach
            // their own control so the button toggles instead of double-toggling.
            guard !isOwnedClick(NSEvent.mouseLocation) else { return event }
            self.dismissAction?()
            return event
        }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.generation == currentGeneration else { return }
                guard !isOwnedClick(NSEvent.mouseLocation) else { return }
                self.dismissAction?()
            }
        }
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: NSApp, queue: nil
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.generation == currentGeneration else { return }
                self.dismissAction?()
            }
        }
    }

    public func stop() {
        generation &+= 1
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        localMonitor = nil
        globalMonitor = nil
        resignObserver = nil
        dismissAction = nil
    }

    isolated deinit { stop() }
}
