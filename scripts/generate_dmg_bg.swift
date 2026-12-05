#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

// Usage: swift scripts/generate_dmg_bg.swift <output.png> [preview.png]
guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: generate_dmg_bg.swift <output.png> [preview.png]\n", stderr)
    exit(1)
}

let outputPath = CommandLine.arguments[1]
let previewPath = CommandLine.arguments.count >= 3 ? CommandLine.arguments[2] : nil

// Logical Finder content size: 660 x 412 pt (matches 660 x 440 window minus 28pt titlebar)
// Rendered at 2x Retina: 1320 x 824 px with 144 DPI metadata so Finder displays it razor-sharp at 660 x 412 pt.
let logicalW: CGFloat = 660
let logicalH: CGFloat = 412
let scale: CGFloat = 2.0
let pxW = Int(logicalW * scale)
let pxH = Int(logicalH * scale)

// Exact coordinates in Finder's top-left coordinate system (matching .DS_Store Iloc)
let leftIconCenter = CGPoint(x: 205, y: 196)
let rightIconCenter = CGPoint(x: 455, y: 196)
let arrowCenter = CGPoint(x: 330, y: 196)

func flippedY(_ topY: CGFloat) -> CGFloat {
    return logicalH - topY
}

func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1.0) -> CGColor {
    CGColor(srgbRed: r / 255.0, green: g / 255.0, blue: b / 255.0, alpha: a)
}

func roundedRectPath(_ rect: CGRect, radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
guard let ctx = CGContext(
    data: nil,
    width: pxW,
    height: pxH,
    bitsPerComponent: 8,
    bytesPerRow: pxW * 4,
    space: colorSpace,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
) else {
    fputs("Failed to create CGContext\n", stderr)
    exit(1)
}

ctx.setAllowsAntialiasing(true)
ctx.setShouldAntialias(true)
ctx.interpolationQuality = .high
ctx.scaleBy(x: scale, y: scale)

func drawBloom(center: CGPoint, radius: CGFloat, inner: CGColor, outer: CGColor) {
    let grad = CGGradient(colorsSpace: colorSpace, colors: [inner, outer] as CFArray, locations: [0.0, 1.0])!
    ctx.drawRadialGradient(
        grad,
        startCenter: center,
        startRadius: 0,
        endCenter: center,
        endRadius: radius,
        options: []
    )
}

// MARK: - 1. Studio Pearl-Titanium Base Canvas

do {
    let baseColors = [
        color(247, 249, 253, 1.0),
        color(239, 243, 250, 1.0),
        color(231, 237, 247, 1.0),
    ] as CFArray
    let locations: [CGFloat] = [0.0, 0.52, 1.0]
    let grad = CGGradient(colorsSpace: colorSpace, colors: baseColors, locations: locations)!
    ctx.drawLinearGradient(
        grad,
        start: CGPoint(x: 0, y: logicalH),
        end: CGPoint(x: logicalW, y: 0),
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
    )
}

// Sculptural ambient aurora light washes (subtle, refined, Apple-studio feel)
drawBloom(
    center: CGPoint(x: 110, y: flippedY(55)),
    radius: 340,
    inner: color(98, 162, 255, 0.17),
    outer: color(98, 162, 255, 0.0)
)
drawBloom(
    center: CGPoint(x: 565, y: flippedY(70)),
    radius: 320,
    inner: color(162, 134, 255, 0.14),
    outer: color(162, 134, 255, 0.0)
)
drawBloom(
    center: CGPoint(x: 330, y: flippedY(380)),
    radius: 300,
    inner: color(92, 206, 236, 0.12),
    outer: color(92, 206, 236, 0.0)
)
drawBloom(
    center: CGPoint(x: 590, y: flippedY(370)),
    radius: 260,
    inner: color(255, 192, 224, 0.10),
    outer: color(255, 192, 224, 0.0)
)

// Ultra-subtle architectural concentric rings radiating from the center stage
ctx.saveGState()
let ringCenter = CGPoint(x: logicalW / 2, y: flippedY(206))
for (idx, radius) in [155.0, 225.0, 305.0, 390.0].enumerated() {
    let r = CGFloat(radius)
    let alpha: CGFloat = max(0.025, 0.055 - CGFloat(idx) * 0.008)
    ctx.setStrokeColor(color(72, 102, 160, alpha))
    ctx.setLineWidth(0.9)
    ctx.strokeEllipse(in: CGRect(x: ringCenter.x - r, y: ringCenter.y - r, width: r * 2, height: r * 2))
}
ctx.restoreGState()

// MARK: - 2. Elevated Frosted-Glass Stage Card

let stageRect = CGRect(
    x: 78,
    y: flippedY(316),
    width: 504,
    height: 204
)
let stagePath = roundedRectPath(stageRect, radius: 30)

// Soft diffused studio shadow
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 32, color: color(26, 46, 88, 0.10))
ctx.addPath(stagePath)
ctx.setFillColor(color(255, 255, 255, 0.56))
ctx.fillPath()
ctx.restoreGState()

// Interior vertical glass sheen
ctx.saveGState()
ctx.addPath(stagePath)
ctx.clip()
let stageGrad = CGGradient(
    colorsSpace: colorSpace,
    colors: [
        color(255, 255, 255, 0.78),
        color(250, 252, 255, 0.52),
        color(244, 248, 255, 0.44),
    ] as CFArray,
    locations: [0.0, 0.45, 1.0]
)!
ctx.drawLinearGradient(
    stageGrad,
    start: CGPoint(x: stageRect.midX, y: stageRect.maxY),
    end: CGPoint(x: stageRect.midX, y: stageRect.minY),
    options: []
)

// Subtle ambient glow under left icon inside the glass stage
drawBloom(
    center: CGPoint(x: leftIconCenter.x, y: flippedY(leftIconCenter.y)),
    radius: 112,
    inner: color(86, 152, 255, 0.14),
    outer: color(86, 152, 255, 0.0)
)
// Subtle ambient glow under right Applications target
drawBloom(
    center: CGPoint(x: rightIconCenter.x, y: flippedY(rightIconCenter.y)),
    radius: 112,
    inner: color(120, 146, 255, 0.10),
    outer: color(120, 146, 255, 0.0)
)
ctx.restoreGState()

// Crisp specular glass rim around stage card
ctx.saveGState()
ctx.addPath(stagePath)
ctx.setStrokeColor(color(255, 255, 255, 0.92))
ctx.setLineWidth(1.25)
ctx.strokePath()
ctx.restoreGState()

// MARK: - 3. Left & Right Balanced Icon Wells

let wellSize: CGFloat = 138
let wellRadius: CGFloat = 33

// Left Icon Pedestal (frames App Basket.app)
do {
    let rect = CGRect(
        x: leftIconCenter.x - wellSize / 2,
        y: flippedY(leftIconCenter.y) - wellSize / 2,
        width: wellSize,
        height: wellSize
    )
    let path = roundedRectPath(rect, radius: wellRadius)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -4), blur: 16, color: color(44, 78, 156, 0.08))
    ctx.addPath(path)
    ctx.setFillColor(color(255, 255, 255, 0.72))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(path)
    ctx.setStrokeColor(color(255, 255, 255, 0.95))
    ctx.setLineWidth(1.2)
    ctx.strokePath()
    ctx.restoreGState()
}

// Right Applications Drop Target (inviting dashed sapphire-glass well)
do {
    let rect = CGRect(
        x: rightIconCenter.x - wellSize / 2,
        y: flippedY(rightIconCenter.y) - wellSize / 2,
        width: wellSize,
        height: wellSize
    )
    let path = roundedRectPath(rect, radius: wellRadius)

    ctx.saveGState()
    ctx.addPath(path)
    ctx.setFillColor(color(59, 130, 246, 0.045))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(path)
    ctx.setStrokeColor(color(59, 130, 246, 0.34))
    ctx.setLineWidth(1.5)
    ctx.setLineDash(phase: 0, lengths: [6.0, 5.0])
    ctx.strokePath()
    ctx.restoreGState()
}

// MARK: - 4. Center Sculptural Transfer Indicator

do {
    let cx = arrowCenter.x
    let cy = flippedY(arrowCenter.y)

    // Subtle trailing guide dots from left well to badge
    for (idx, dx) in [-38.0, -29.0].enumerated() {
        let dotR: CGFloat = idx == 0 ? 1.8 : 2.2
        let alpha: CGFloat = idx == 0 ? 0.24 : 0.40
        ctx.setFillColor(color(59, 130, 246, alpha))
        ctx.fillEllipse(in: CGRect(x: cx + CGFloat(dx) - dotR, y: cy - dotR, width: dotR * 2, height: dotR * 2))
    }

    // Subtle leading guide dots from badge to right well
    for (idx, dx) in [29.0, 38.0].enumerated() {
        let dotR: CGFloat = idx == 0 ? 2.2 : 1.8
        let alpha: CGFloat = idx == 0 ? 0.40 : 0.24
        ctx.setFillColor(color(59, 130, 246, alpha))
        ctx.fillEllipse(in: CGRect(x: cx + CGFloat(dx) - dotR, y: cy - dotR, width: dotR * 2, height: dotR * 2))
    }

    // Center floating circular glass pill
    let pillR: CGFloat = 21
    let pillRect = CGRect(x: cx - pillR, y: cy - pillR, width: pillR * 2, height: pillR * 2)

    // Soft sapphire ambient halo behind the circular pill
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -4), blur: 16, color: color(44, 114, 246, 0.34))
    ctx.setFillColor(color(54, 128, 250, 1.0))
    ctx.fillEllipse(in: pillRect)
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addEllipse(in: pillRect)
    ctx.clip()
    let pillGrad = CGGradient(
        colorsSpace: colorSpace,
        colors: [
            color(76, 154, 255, 1.0),
            color(42, 112, 246, 1.0),
        ] as CFArray,
        locations: [0.0, 1.0]
    )!
    ctx.drawLinearGradient(
        pillGrad,
        start: CGPoint(x: cx, y: pillRect.maxY),
        end: CGPoint(x: cx, y: pillRect.minY),
        options: []
    )
    ctx.restoreGState()

    // Crisp inner top rim highlight
    ctx.saveGState()
    ctx.setStrokeColor(color(255, 255, 255, 0.36))
    ctx.setLineWidth(1.0)
    ctx.strokeEllipse(in: pillRect.insetBy(dx: 0.6, dy: 0.6))
    ctx.restoreGState()

    // Clean SF-style right arrow inside the circle
    ctx.saveGState()
    ctx.setStrokeColor(color(255, 255, 255, 0.98))
    ctx.setLineWidth(2.4)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    // Shaft
    ctx.move(to: CGPoint(x: cx - 7.5, y: cy))
    ctx.addLine(to: CGPoint(x: cx + 7.5, y: cy))
    // Arrowhead
    ctx.move(to: CGPoint(x: cx + 1.5, y: cy + 6.0))
    ctx.addLine(to: CGPoint(x: cx + 7.8, y: cy))
    ctx.addLine(to: CGPoint(x: cx + 1.5, y: cy - 6.0))
    ctx.strokePath()
    ctx.restoreGState()
}

// MARK: - 5. Minimal Editorial Typography (Header & Footer)

NSGraphicsContext.saveGraphicsState()
let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
NSGraphicsContext.current = nsCtx

func drawCenteredText(
    _ string: String,
    topY: CGFloat,
    font: NSFont,
    textColor: NSColor,
    kern: CGFloat = 0
) {
    let attrs: [NSAttributedString.Key: Any] = [
        .font: font,
        .foregroundColor: textColor,
        .kern: kern,
    ]
    let nsStr = string as NSString
    let size = nsStr.size(withAttributes: attrs)
    let drawPoint = NSPoint(
        x: (logicalW - size.width) / 2.0,
        y: flippedY(topY) - size.height / 2.0
    )
    nsStr.draw(at: drawPoint, withAttributes: attrs)
}

// Top Title
drawCenteredText(
    "App Basket",
    topY: 46,
    font: NSFont.systemFont(ofSize: 22, weight: .semibold),
    textColor: NSColor(srgbRed: 0.11, green: 0.14, blue: 0.21, alpha: 0.94),
    kern: -0.3
)

// Concise Installation Prompt
drawCenteredText(
    "拖动应用图标至右侧「应用程序」即可完成安装",
    topY: 76,
    font: NSFont.systemFont(ofSize: 12.5, weight: .regular),
    textColor: NSColor(srgbRed: 0.34, green: 0.39, blue: 0.49, alpha: 0.90),
    kern: 0.2
)

// Subtle Studio Footer
drawCenteredText(
    "DESIGNED FOR MACOS  ·  YOUR LAUNCHPAD, REIMAGINED",
    topY: 364,
    font: NSFont.systemFont(ofSize: 10.0, weight: .medium),
    textColor: NSColor(srgbRed: 0.42, green: 0.47, blue: 0.57, alpha: 0.65),
    kern: 1.4
)

NSGraphicsContext.restoreGraphicsState()

// MARK: - 6. Encode 144 DPI Retina PNG

guard let cgImage = ctx.makeImage() else {
    fputs("Failed to make CGImage\n", stderr)
    exit(1)
}

let rep = NSBitmapImageRep(cgImage: cgImage)
rep.size = NSSize(width: logicalW, height: logicalH) // Sets 144 DPI (2x Retina) in PNG pHYs chunk

guard let pngData = rep.representation(using: .png, properties: [:]) else {
    fputs("Failed to encode PNG\n", stderr)
    exit(1)
}

func writeFile(_ data: Data, to path: String) throws {
    let url = URL(fileURLWithPath: path)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: url)
}

do {
    try writeFile(pngData, to: outputPath)
    if let previewPath {
        try writeFile(pngData, to: previewPath)
    }
    print("Generated DMG background (\(pxW)x\(pxH) px @2x -> \(Int(logicalW))x\(Int(logicalH)) pt) at \(outputPath)")
} catch {
    fputs("Failed to write DMG background: \(error)\n", stderr)
    exit(1)
}
