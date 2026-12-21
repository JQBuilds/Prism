import AppKit
import CoreText
import QuartzCore
import PrismCore

/// Install as a child of the original NSStatusBarButton. The host retains
/// target/action, accessibility, native highlight and status item length.
@MainActor
public final class PrismStatusBarContentView: NSView {
    private let logo = NSImageView()
    private let lightLayers = (0..<4).map { _ in LightLayers() }
    private var presentation: PrismMenuBarPresentation?
    private var selected = false
    private var layoutScale: CGFloat { window?.backingScaleFactor ?? 2 }
    private var geometry: PrismMenuBarLayout? {
        presentation.map {
            PrismMenuBarLayoutEngine.measure(configuration: $0.configuration, tier: $0.latencyTier,
                                             dotCount: $0.dots.count, height: bounds.height, backingScaleFactor: layoutScale)
        }
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configure()
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    private func configure() {
        wantsLayer = true
        setAccessibilityElement(false)
        logo.imageScaling = .scaleNone
        logo.setAccessibilityElement(false)
        addSubview(logo)
        for layers in lightLayers {
            for shape in layers.shapes { layer?.addSublayer(shape) }
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(accessibilityAppearanceChanged),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil
        )
    }

    public override func hitTest(_ point: NSPoint) -> NSView? { nil }

    public override var intrinsicContentSize: NSSize {
        NSSize(width: presentation?.width ?? 22, height: 22)
    }

    public func apply(_ presentation: PrismMenuBarPresentation, selected: Bool = false) {
        guard self.presentation != presentation || self.selected != selected else { return }
        let previous = self.presentation
        let geometryChanged = previous?.width != presentation.width
        let densityChanged = previous?.configuration.density != presentation.configuration.density
        let selectionChanged = self.selected != selected
        self.presentation = presentation
        self.selected = selected
        if densityChanged {
            logo.image = PrismBrandMark.templateImage(size: presentation.configuration.density == .standard ? 17 : 16)
        }
        if geometryChanged { invalidateIntrinsicContentSize() }
        if geometryChanged || previous?.configuration != presentation.configuration
            || previous?.dots.count != presentation.dots.count || previous?.latencyTier != presentation.latencyTier {
            needsLayout = true
        }
        if previous?.text != presentation.text || previous?.warnsOnLatency != presentation.warnsOnLatency
            || selectionChanged {
            needsDisplay = true
        }
        if selectionChanged || previous?.dimsLogo != presentation.dimsLogo { updateLogoStyle() }
        if previous?.dots != presentation.dots || geometryChanged || selectionChanged
            || previous?.configuration != presentation.configuration || previous?.latencyTier != presentation.latencyTier {
            updateLights(animate: previous != nil && !geometryChanged && !selectionChanged)
        }
    }

    public override func layout() {
        super.layout()
        logo.isHidden = geometry?.logoFrame == nil
        if let frame = geometry?.logoFrame { logo.frame = frame }
        updateLights(animate: false)
        needsDisplay = true
    }

    public override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        accessibilityAppearanceChanged()
    }

    @objc private func accessibilityAppearanceChanged() {
        updateLogoStyle()
        updateLights(animate: false)
        needsDisplay = true
    }

    private var emphasize: Bool { selected || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast }
    private var darkPalette: Bool {
        selected || effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    private func updateLogoStyle() {
        logo.contentTintColor = selected ? .white : .labelColor
        logo.alphaValue = !emphasize && presentation?.dimsLogo == true ? 0.82 : 1
    }

    public override func draw(_ dirtyRect: NSRect) {
        guard let presentation, let frame = geometry?.latencyFrame, !presentation.text.isEmpty,
              let context = NSGraphicsContext.current?.cgContext else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let color = if selected { NSColor.white }
            else if presentation.warnsOnLatency { PrismOfficialPalette.color(.solidYellow, dark: darkPalette) }
            else { NSColor.labelColor }
            let compactStack = presentation.configuration.showOfficialStatusIndicator
                && presentation.configuration.indicatorStyle == .belowLatency
            let line = PrismMenuBarTypography.line(presentation.text, color: color.cgColor, compactStack: compactStack)
            let ink = PrismMenuBarTypography.bounds(of: line)
            let x = frame.maxX - CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)) - 0.5
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            CTLineGetTypographicBounds(line, &ascent, &descent, nil)
            let baseline = (frame.midY - (ascent - descent) / 2) * layoutScale
            let y = baseline.rounded() / layoutScale
            context.saveGState()
            context.textMatrix = .identity
            context.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(line, context)
            if presentation.warnsOnLatency {
                let stroke = 1 / layoutScale
                context.setFillColor(color.cgColor)
                context.fill(CGRect(x: x + ink.minX, y: y + ink.minY - stroke * 2,
                                    width: ink.width, height: stroke))
            }
            context.restoreGState()
        }
    }

    private func updateLights(animate: Bool) {
        guard let presentation, let geometry else { return }
        let shouldAnimate = animate && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let outline = MenuBarStatusPresentation.lightOutlineWidth(backingScaleFactor: layoutScale, emphasize: emphasize)
        let neutral = CGColor(gray: darkPalette ? 0.95 : 0.14, alpha: 1)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, layers) in lightLayers.enumerated() {
            guard index < geometry.dotFrames.count else {
                for shape in layers.shapes { shape.isHidden = true }
                continue
            }
            let dot = presentation.dots.indices.contains(index) ? presentation.dots[index] : nil
            let indicator = dot?.indicator ?? .grayRing
            let color = PrismOfficialPalette.color(indicator, dark: darkPalette).cgColor
            let ring = indicator == .grayRing || indicator == .greenRing
            let unavailable = dot?.visibleHealth == .unavailable
            let frame = geometry.dotFrames[index]
            let mainFrame = unavailable
                ? CGRect(x: frame.minX, y: frame.minY + 0.5, width: frame.width - 0.5, height: frame.height - 0.5)
                : frame
            let rim = min(outline, mainFrame.width / 4)
            let inside = mainFrame.insetBy(dx: rim, dy: rim)
            let aperture = inside.insetBy(dx: 0.65, dy: 0.65)
            layers.neutral.path = LightLayers.ellipse(mainFrame, hole: ring ? inside : nil)
            layers.semantic.path = LightLayers.ellipse(inside, hole: ring ? aperture : nil)
            layers.auxiliary.path = CGPath(ellipseIn: CGRect(x: frame.maxX - 1.2, y: frame.minY,
                                                           width: 1.2, height: 1.2), transform: nil)
            layers.neutral.fillColor = neutral
            layers.auxiliary.fillColor = color
            layers.neutral.isHidden = false
            layers.semantic.isHidden = false
            layers.auxiliary.isHidden = !unavailable
            let oldColor = layers.semantic.presentation()?.fillColor ?? layers.semantic.fillColor
            if shouldAnimate, let oldColor, layers.semantic.fillColor != color {
                let transition = CABasicAnimation(keyPath: "fillColor")
                transition.fromValue = oldColor
                transition.toValue = color
                transition.duration = 0.18
                transition.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                layers.semantic.add(transition, forKey: "statusColor")
            } else if !shouldAnimate {
                layers.semantic.removeAnimation(forKey: "statusColor")
            }
            layers.semantic.fillColor = color
        }
        CATransaction.commit()
    }

    private struct LightLayers {
        let neutral = CAShapeLayer()
        let semantic = CAShapeLayer()
        let auxiliary = CAShapeLayer()

        var shapes: [CAShapeLayer] { [neutral, semantic, auxiliary] }

        init() {
            for layer in shapes {
                layer.fillRule = .evenOdd
                layer.isHidden = true
            }
        }

        static func ellipse(_ rect: CGRect, hole: CGRect?) -> CGPath {
            let path = CGMutablePath()
            path.addEllipse(in: rect)
            if let hole, !hole.isEmpty { path.addEllipse(in: hole) }
            return path
        }
    }
}

enum PrismOfficialPalette {
    static func color(_ indicator: OfficialStatusIndicator, dark: Bool) -> NSColor {
        let rgb: UInt32 = switch indicator {
        case .solidGreen, .greenRing: dark ? 0x52D97A : 0x15783C
        case .solidYellow: dark ? 0xF2CD55 : 0x8A6500
        case .solidOrange: dark ? 0xFFA85A : 0xA34A00
        case .solidRed: dark ? 0xFF6978 : 0xB62836
        case .solidBlue: dark ? 0x70B3FF : 0x185CB5
        case .grayRing: dark ? 0xB1B7C3 : 0x696E78
        }
        return NSColor(srgbRed: Double((rgb >> 16) & 255) / 255, green: Double((rgb >> 8) & 255) / 255,
                       blue: Double(rgb & 255) / 255, alpha: 1)
    }
}
