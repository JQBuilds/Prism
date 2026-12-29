import AppKit
import CoreText
import PrismCore

public enum PrismMenuBarLatencyTier: Int, Sendable, Hashable {
    case threeDigits, fourDigits, capped

    public init(latencyMs: Double?) {
        guard let latencyMs, latencyMs.isFinite else {
            self = .threeDigits
            return
        }
        if latencyMs >= 9_999.5 { self = .capped }
        else if latencyMs >= 999.5 { self = .fourDigits }
        else { self = .threeDigits }
    }
}

/// Feed one monotonically increasing revision per new completed reading within a source.
/// Appearance, settings redraws and repeated revisions never count as samples.
public struct PrismMenuBarWidthState: Sendable {
    public private(set) var tier: PrismMenuBarLatencyTier = .threeDigits
    private var source: String?
    private var lastRevision: UInt64?
    private var belowThresholdCount = 0

    public init() {}

    @discardableResult
    public mutating func update(
        latencyMs: Double?, sampleRevision: UInt64?, source: String, deferShrink: Bool = false
    ) -> PrismMenuBarLatencyTier {
        let required = PrismMenuBarLatencyTier(latencyMs: latencyMs)
        if self.source != source {
            self.source = source
            lastRevision = sampleRevision
            belowThresholdCount = 0
            tier = required
            return tier
        }
        let isNew = sampleRevision.map { revision in lastRevision.map { revision > $0 } ?? true } ?? false
        if isNew { lastRevision = sampleRevision }
        if required.rawValue > tier.rawValue {
            tier = required
            belowThresholdCount = 0
            return tier
        }
        let limit: Double = tier == .capped ? 9749 : 974
        guard tier != .threeDigits, let latencyMs, latencyMs.isFinite, latencyMs >= 0,
              latencyMs.rounded() <= limit else {
            belowThresholdCount = 0
            return tier
        }
        if isNew { belowThresholdCount = min(3, belowThresholdCount + 1) }
        if belowThresholdCount == 3, !deferShrink {
            tier = tier == .capped ? .fourDigits : .threeDigits
            belowThresholdCount = 0
        }
        return tier
    }
}

public struct PrismMenuBarLayout: Sendable, Equatable {
    /// Assign this width to NSStatusItem.length. AppKit supplies its own outer margins.
    public let width: CGFloat
    public let height: CGFloat
    public let logoFrame: CGRect?
    public let latencyFrame: CGRect?
    public let dotFrames: [CGRect]
}

@MainActor
public enum PrismMenuBarLayoutEngine {
    public static func measure(
        configuration: MenuBarConfiguration, tier: PrismMenuBarLatencyTier,
        dotCount: Int, height: CGFloat = 22, backingScaleFactor: CGFloat = 2
    ) -> PrismMenuBarLayout {
        let standard = configuration.density == .standard
        let horizontalLights = configuration.showOfficialStatusIndicator && configuration.indicatorStyle == .multiDot
        let padding: CGFloat = (standard ? 4 : 3) - (horizontalLights ? 1 : 0)
        let scale = max(1, backingScaleFactor)
        func aligned(_ value: CGFloat) -> CGFloat { (value * scale).rounded() / scale }
        func centeredFrame(x: CGFloat, size: CGFloat, centerY: CGFloat = 0) -> CGRect {
            CGRect(x: aligned(x), y: aligned(height / 2 + centerY - size / 2), width: size, height: size)
        }

        let stacked = configuration.showLatency && configuration.showOfficialStatusIndicator && configuration.indicatorStyle == .belowLatency
        let stackPad = max(3.0, aligned((height - 15.0) / 2))
        let stackDotDiameter: CGFloat = 3.5
        var x = padding
        var logo: CGRect?
        var latency: CGRect?
        var lights: [CGRect] = []
        if configuration.showLogo {
            let size: CGFloat = standard ? 17 : 16
            logo = centeredFrame(x: x, size: size)
            x += size
        }
        if configuration.showLatency {
            if logo != nil { x += stacked ? 1.5 : 3 }
            let width = PrismMenuBarTypography.width(for: tier, compactStack: stacked)
            let stackedY = stackPad + stackDotDiameter
            let stackedHeight = max(12, height - stackedY - max(1.0, stackPad - 2.0))
            latency = CGRect(
                x: x, y: stacked ? stackedY : 0, width: width,
                height: stacked ? stackedHeight : height
            )
            x += width
        }
        if configuration.showOfficialStatusIndicator {
            let count = min(max(dotCount, 1), configuration.indicatorStyle == .singleDot ? 1 : 3)
            if !stacked && (logo != nil || latency != nil) { x += 2 }
            if stacked {
                let pitch: CGFloat = 5.5
                let diameter = stackDotDiameter
                lights = (0..<count).map {
                    centeredFrame(x: x - 0.5 - diameter - CGFloat(count - 1 - $0) * pitch,
                                  size: diameter, centerY: stackPad + diameter / 2 - height / 2)
                }
            } else if configuration.indicatorStyle == .matrix2x2 {
                let box: CGFloat = standard ? 12 : 11
                let pitch: CGFloat = 6.5
                if dotCount == 0 {
                    lights = [centeredFrame(x: x + (box - 4) / 2, size: 4)]
                } else {
                    lights = (0..<count).map { index in
                        centeredFrame(x: x + (box - 10.5) / 2 + CGFloat(index % 2) * pitch,
                                      size: 4, centerY: index < 2 ? pitch / 2 : -pitch / 2)
                    }
                }
                x += box
            } else {
                let diameter: CGFloat = configuration.indicatorStyle == .singleDot ? 5.5 : 4
                let gap: CGFloat = standard ? 2 : 1.5
                lights = (0..<count).map { centeredFrame(x: x + CGFloat($0) * (diameter + gap), size: diameter) }
                x += CGFloat(count) * diameter + CGFloat(count - 1) * gap
            }
        }
        return PrismMenuBarLayout(width: ceil(x + padding), height: height, logoFrame: logo,
                                  latencyFrame: latency, dotFrames: lights)
    }
}

@MainActor
enum PrismMenuBarTypography {
    private static let digitFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
    private static let unitFont = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium)
    private static let statusFont = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)

    private static let compactDigitFont = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
    private static let compactUnitFont = NSFont.monospacedDigitSystemFont(ofSize: 8.5, weight: .medium)
    private static let compactStatusFont = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .medium)

    static func line(_ text: String, color: CGColor = CGColor(gray: 0, alpha: 1), compactStack: Bool = false) -> CTLine {
        let numeric = text.hasSuffix(" ms")
        let string = NSMutableAttributedString(string: text, attributes: [
            .font: numeric ? (compactStack ? compactDigitFont : digitFont) : (compactStack ? compactStatusFont : statusFont),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
        ])
        if numeric {
            let start = string.length - 3
            string.addAttribute(.font, value: compactStack ? compactUnitFont : unitFont,
                                range: NSRange(location: start, length: 3))
            string.addAttribute(NSAttributedString.Key(kCTKernAttributeName as String), value: compactStack ? -1.6 : -1.8,
                                range: NSRange(location: start, length: 1))
        }
        return CTLineCreateWithAttributedString(string)
    }

    static func bounds(of line: CTLine) -> CGRect {
        let advance = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        let ink = CTLineGetBoundsWithOptions(line, [.useGlyphPathBounds])
        let left = min(0, ink.minX)
        return CGRect(x: left, y: ink.minY, width: max(advance, ink.maxX) - left, height: ink.height)
    }

    private static let regularWidths = tierWidths(compactStack: false)
    private static let compactWidths = tierWidths(compactStack: true)

    private static func tierWidths(compactStack: Bool) -> [CGFloat] {
        let shortStates = ["— ms", "异常", "离线", "已关闭", "已暂停", "Issue", "Offline", "Off", "Paused"]
        let stateWidth = shortStates.map { bounds(of: line($0, compactStack: compactStack)).width }.max() ?? 0
        return (3...5).map { count in
            let numericWidth = (0...9).map { digit in
                let reading = String(repeating: String(digit), count: min(count, 4))
                return bounds(of: line(reading + (count == 5 ? "+ ms" : " ms"), compactStack: compactStack)).width
            }.max() ?? 0
            return ceil(max(stateWidth, numericWidth)) + 1
        }
    }

    static func width(for tier: PrismMenuBarLatencyTier, compactStack: Bool = false) -> CGFloat {
        (compactStack ? compactWidths : regularWidths)[tier.rawValue]
    }
}
