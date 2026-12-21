import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Deterministic vector build for Prism's minimalist black-and-white geometric AppIcon.
// Uses the exact 16x16 normalized prism contour and negative-space cutout as
// `Sources/PrismUI/MenuBar/PrismBrandMark.swift`.
//
// Usage:
//   swift Scripts/GenerateAppIcon.swift <directory ending in .iconset>
//   iconutil -c icns <iconset> -o Resources/AppIcon.icns
guard CommandLine.arguments.count == 2 else {
    fatalError("Usage: GenerateAppIcon.swift <iconset>")
}
let output = URL(filePath: CommandLine.arguments[1], directoryHint: .isDirectory)
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
let space = CGColorSpace(name: CGColorSpace.sRGB)!

// Exact shared 16x16 bottom-left normalized geometry from PrismBrandMark.
let outerContour: [CGPoint] = [
    .init(x: 8.0, y: 16.0),
    .init(x: 0.0, y: 2.6),
    .init(x: 8.0, y: 0.0),
    .init(x: 16.0, y: 2.6),
]

let shadedFacetCutout: [CGPoint] = [
    .init(x: 8.90, y: 11.66),
    .init(x: 8.90, y: 1.82),
    .init(x: 13.82, y: 3.42),
]

func prismPath(in rect: CGRect) -> CGPath {
    let size = min(rect.width, rect.height)
    let origin = CGPoint(x: rect.midX - size / 2, y: rect.midY - size / 2)
    let path = CGMutablePath()
    for polygon in [outerContour, shadedFacetCutout] {
        path.addLines(between: polygon.map { point in
            CGPoint(x: origin.x + point.x * size / 16, y: origin.y + point.y * size / 16)
        })
        path.closeSubpath()
    }
    return path
}

func render(size: Int, filename: String) throws {
    let context = CGContext(
        data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    let scale = CGFloat(size) / 1024
    context.scaleBy(x: scale, y: scale)

    // macOS squircle tile: flat obsidian black with subtle monochrome rim for dark-mode separation.
    let tileRect = CGRect(x: 100, y: 100, width: 824, height: 824)
    let cornerRadius: CGFloat = 185
    let tile = CGPath(roundedRect: tileRect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
    context.setFillColor(CGColor(gray: 0.06, alpha: 1))
    context.addPath(tile)
    context.fillPath()

    if size >= 64 {
        let rim = CGPath(
            roundedRect: tileRect.insetBy(dx: 3, dy: 3),
            cornerWidth: cornerRadius - 3, cornerHeight: cornerRadius - 3, transform: nil
        )
        context.setStrokeColor(CGColor(gray: 1, alpha: 0.11))
        context.setLineWidth(6)
        context.addPath(rim)
        context.strokePath()
    }

    // Optically centered triangular prism (lifted slightly above geometric midpoint).
    let markSide: CGFloat = 536
    let markRect = CGRect(
        x: (1024 - markSide) / 2,
        y: (1024 - markSide) / 2 + 16,
        width: markSide,
        height: markSide
    )
    context.setFillColor(CGColor(gray: 0.98, alpha: 1))
    context.addPath(prismPath(in: markRect))
    context.fillPath(using: .evenOdd)

    let url = output.appending(path: filename)
    let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, nil)
    guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
}

for side in [16, 32, 128, 256, 512] {
    try render(size: side, filename: "icon_\(side)x\(side).png")
    try render(size: side * 2, filename: "icon_\(side)x\(side)@2x.png")
}
