import AppKit
import SwiftUI

public enum PrismBrandMark {
    /// Minimalist geometric 3D triangular prism in a 16 × 16 pt bottom-left space.
    ///
    /// Two closed polygons rendered with even-odd fill:
    /// 1. Outer 3D triangular prism contour (solid lit left face + outer frame)
    /// 2. Right shaded facet cavity (negative space), inset uniformly so the
    ///    silhouette stays crisp and unmistakable at 16–18 pt as well as 1024 px.
    ///
    /// `Scripts/GenerateAppIcon.swift` uses these exact normalized coordinates so
    /// `AppIcon.icns`, the popover header glyph, and the menu bar template icon
    /// share the identical silhouette.
    public static let outerContour: [CGPoint] = [
        .init(x: 8.0, y: 16.0),
        .init(x: 0.0, y: 2.6),
        .init(x: 8.0, y: 0.0),
        .init(x: 16.0, y: 2.6),
    ]

    public static let shadedFacetCutout: [CGPoint] = [
        .init(x: 8.90, y: 11.66),
        .init(x: 8.90, y: 1.82),
        .init(x: 13.82, y: 3.42),
    ]

    private static let geometry: [[CGPoint]] = [outerContour, shadedFacetCutout]

    public static func path(in rect: CGRect, flipped: Bool = false) -> CGPath {
        let size = min(rect.width, rect.height)
        let origin = CGPoint(x: rect.midX - size / 2, y: rect.midY - size / 2)
        let path = CGMutablePath()
        for polygon in geometry {
            path.addLines(between: polygon.map { point in
                CGPoint(
                    x: origin.x + point.x * size / 16,
                    y: origin.y + (flipped ? 16 - point.y : point.y) * size / 16
                )
            })
            path.closeSubpath()
        }
        return path
    }

    @MainActor
    public static func templateImage(size: CGFloat = 16) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            context.addPath(path(in: rect))
            context.fillPath(using: .evenOdd)
            return true
        }
        image.isTemplate = true
        return image
    }
}
