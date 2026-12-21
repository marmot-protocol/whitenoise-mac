#!/usr/bin/env swift
// Renders the 1x (660x400) and 2x (1320x800) monochrome DMG installer background PNGs.
//
// Usage: swift scripts/ci/render-dmg-background.swift [output-dir]
// Default output-dir: Config/dmg

import AppKit
import CoreGraphics
import Foundation

let width: CGFloat = 660
let height: CGFloat = 400

let outputDir = CommandLine.arguments.count > 1
    ? URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    : URL(fileURLWithPath: "Config/dmg", isDirectory: true)

try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

/// Draws the White Noise geometric mark inside the given flipped (top-left origin) rect.
func drawWhiteNoiseMark(in ctx: CGContext, rect: CGRect, color: NSColor) {
    // Source viewBox: 0 0 171 132 (from whitenoise-mac/Assets.xcassets/WhiteNoiseMark.imageset/white-noise-mark.svg)
    let sx = rect.width / 171.0
    let sy = rect.height / 132.0

    ctx.saveGState()
    ctx.translateBy(x: rect.minX, y: rect.minY)
    ctx.scaleBy(x: sx, y: sy)

    let path = CGMutablePath()
    // Outer contour
    path.move(to: CGPoint(x: 0.789, y: 131.163))
    path.addLine(to: CGPoint(x: 0.789, y: 0.837))
    path.addLine(to: CGPoint(x: 44.419, y: 0.837))
    path.addLine(to: CGPoint(x: 44.419, y: 40.757))
    path.addLine(to: CGPoint(x: 63.685, y: 0.837))
    path.addLine(to: CGPoint(x: 107.315, y: 0.837))
    path.addLine(to: CGPoint(x: 107.315, y: 40.757))
    path.addLine(to: CGPoint(x: 126.581, y: 0.837))
    path.addLine(to: CGPoint(x: 170.211, y: 0.837))
    path.addLine(to: CGPoint(x: 170.211, y: 131.163))
    path.addLine(to: CGPoint(x: 126.581, y: 131.163))
    path.addLine(to: CGPoint(x: 126.581, y: 91.243))
    path.addLine(to: CGPoint(x: 107.315, y: 131.163))
    path.addLine(to: CGPoint(x: 63.685, y: 131.163))
    path.addLine(to: CGPoint(x: 63.685, y: 91.243))
    path.addLine(to: CGPoint(x: 44.419, y: 131.163))
    path.closeSubpath()

    // Inner cutouts (even-odd)
    let cutouts: [[CGPoint]] = [
        [
            CGPoint(x: 37.620, y: 7.637),
            CGPoint(x: 7.588, y: 7.637),
            CGPoint(x: 7.588, y: 117.073),
            CGPoint(x: 37.620, y: 54.846),
        ],
        [
            CGPoint(x: 133.380, y: 124.363),
            CGPoint(x: 163.412, y: 124.363),
            CGPoint(x: 163.412, y: 14.927),
            CGPoint(x: 133.380, y: 77.154),
        ],
        [
            CGPoint(x: 103.047, y: 124.363),
            CGPoint(x: 159.380, y: 7.637),
            CGPoint(x: 130.849, y: 7.637),
            CGPoint(x: 74.516, y: 124.363),
        ],
        [
            CGPoint(x: 96.484, y: 7.637),
            CGPoint(x: 67.953, y: 7.637),
            CGPoint(x: 11.620, y: 124.363),
            CGPoint(x: 40.151, y: 124.363),
        ],
        [
            CGPoint(x: 100.516, y: 14.927),
            CGPoint(x: 70.484, y: 77.154),
            CGPoint(x: 70.484, y: 117.073),
            CGPoint(x: 100.516, y: 54.846),
        ],
    ]
    for poly in cutouts {
        path.move(to: poly[0])
        for pt in poly.dropFirst() { path.addLine(to: pt) }
        path.closeSubpath()
    }

    ctx.addPath(path)
    ctx.setFillColor(color.cgColor)
    ctx.fillPath(using: .evenOdd)
    ctx.restoreGState()
}

func render(scale: Int, to url: URL) throws {
    let pixelW = Int(width) * scale
    let pixelH = Int(height) * scale

    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixelW,
        pixelsHigh: pixelH,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else {
        fatalError("Failed to create bitmap representation")
    }
    rep.size = NSSize(width: width, height: height)

    guard let baseCtx = NSGraphicsContext(bitmapImageRep: rep) else {
        fatalError("Failed to create NSGraphicsContext")
    }
    let ctx = baseCtx.cgContext
    // Flip to top-left origin so coordinates match Finder's Iloc directly,
    // and wrap in a flipped NSGraphicsContext so NSAttributedString draws right-side up.
    ctx.translateBy(x: 0, y: height)
    ctx.scaleBy(x: 1, y: -1)
    let flippedCtx = NSGraphicsContext(cgContext: ctx, flipped: true)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = flippedCtx

    let colorSpace = CGColorSpaceCreateDeviceRGB()

    // 1. Subtle monochrome vertical gradient surface (#FAFAFB -> #EAEAEF)
    let bgColors = [
        NSColor(srgbRed: 0.980, green: 0.980, blue: 0.984, alpha: 1).cgColor,
        NSColor(srgbRed: 0.922, green: 0.922, blue: 0.933, alpha: 1).cgColor,
    ] as CFArray
    if let grad = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0, 1]) {
        ctx.drawLinearGradient(
            grad,
            start: CGPoint(x: 0, y: 0),
            end: CGPoint(x: 0, y: height),
            options: []
        )
    }

    // 2. Subtle top header: White Noise mark + wordmark
    let titleFont = NSFont.systemFont(ofSize: 15, weight: .semibold)
    let titleAttrs: [NSAttributedString.Key: Any] = [
        .font: titleFont,
        .foregroundColor: NSColor(srgbRed: 0.11, green: 0.11, blue: 0.12, alpha: 0.88),
        .kern: -0.2,
    ]
    let titleStr = NSAttributedString(string: "White Noise", attributes: titleAttrs)
    let titleSize = titleStr.size()
    let markW: CGFloat = 20
    let markH: CGFloat = markW * (132.0 / 171.0)
    let headerGap: CGFloat = 8
    let totalHeaderW = markW + headerGap + titleSize.width
    let headerStartX = (width - totalHeaderW) / 2.0
    let headerCenterY: CGFloat = 52

    drawWhiteNoiseMark(
        in: ctx,
        rect: CGRect(
            x: headerStartX,
            y: headerCenterY - markH / 2.0,
            width: markW,
            height: markH
        ),
        color: NSColor(srgbRed: 0.08, green: 0.08, blue: 0.09, alpha: 0.90)
    )
    titleStr.draw(
        at: NSPoint(
            x: headerStartX + markW + headerGap,
            y: headerCenterY - titleSize.height / 2.0 - 0.5
        )
    )

    // 3. Subtle rounded drop-zone frame enclosing the Applications icon + label at (480, 190)
    let dropRect = CGRect(x: 480 - 84, y: 110, width: 168, height: 186)
    let dropPath = CGPath(roundedRect: dropRect, cornerWidth: 28, cornerHeight: 28, transform: nil)
    ctx.saveGState()
    ctx.addPath(dropPath)
    ctx.setFillColor(NSColor(srgbRed: 0.0, green: 0.0, blue: 0.0, alpha: 0.025).cgColor)
    ctx.fillPath()
    ctx.addPath(dropPath)
    ctx.setStrokeColor(NSColor(srgbRed: 0.0, green: 0.0, blue: 0.0, alpha: 0.09).cgColor)
    ctx.setLineWidth(1.5)
    ctx.setLineDash(phase: 0, lengths: [6, 5])
    ctx.strokePath()
    ctx.restoreGState()

    // 4. Clean geometric right arrow centered between (180, 190) and (480, 190)
    let arrowCenterX: CGFloat = 330
    let arrowY: CGFloat = 190
    let shaftHalf: CGFloat = 28
    let headSize: CGFloat = 12

    ctx.saveGState()
    ctx.setStrokeColor(NSColor(srgbRed: 0.45, green: 0.45, blue: 0.48, alpha: 0.85).cgColor)
    ctx.setLineWidth(3.0)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)

    // Shaft
    ctx.move(to: CGPoint(x: arrowCenterX - shaftHalf, y: arrowY))
    ctx.addLine(to: CGPoint(x: arrowCenterX + shaftHalf, y: arrowY))
    // Chevron head
    ctx.move(to: CGPoint(x: arrowCenterX + shaftHalf - headSize, y: arrowY - headSize))
    ctx.addLine(to: CGPoint(x: arrowCenterX + shaftHalf, y: arrowY))
    ctx.addLine(to: CGPoint(x: arrowCenterX + shaftHalf - headSize, y: arrowY + headSize))
    ctx.strokePath()
    ctx.restoreGState()

    // 5. Understated footer hint
    let hintFont = NSFont.systemFont(ofSize: 12.5, weight: .regular)
    let hintAttrs: [NSAttributedString.Key: Any] = [
        .font: hintFont,
        .foregroundColor: NSColor(srgbRed: 0.42, green: 0.42, blue: 0.45, alpha: 1.0),
    ]
    let hintStr = NSAttributedString(string: "Drag White Noise to Applications", attributes: hintAttrs)
    let hintSize = hintStr.size()
    hintStr.draw(
        at: NSPoint(
            x: (width - hintSize.width) / 2.0,
            y: 344
        )
    )

    NSGraphicsContext.restoreGraphicsState()

    guard let pngData = rep.representation(using: .png, properties: [:]) else {
        fatalError("Failed to encode PNG")
    }
    try pngData.write(to: url)
    print("✓ Wrote \(url.path) (\(pixelW)x\(pixelH))")
}

try render(scale: 1, to: outputDir.appendingPathComponent("background.png"))
try render(scale: 2, to: outputDir.appendingPathComponent("background@2x.png"))
