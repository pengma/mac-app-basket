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
// Rendered at 2x Retina: 1320 x 824 px with 144 DPI metadata so Finder displays it crisp at 660 x 412 pt.
let logicalW: CGFloat = 660
let logicalH: CGFloat = 412
let scale: CGFloat = 2.0
let pxW = Int(logicalW * scale)
let pxH = Int(logicalH * scale)

// Coordinates in Finder's top-left system (matching .DS_Store Iloc)
let leftIconCenter = CGPoint(x: 205, y: 196)
let rightIconCenter = CGPoint(x: 455, y: 196)
let arrowCenter = CGPoint(x: 332, y: 190)

func flippedY(_ topY: CGFloat) -> CGFloat {
    return logicalH - topY
}

func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1.0) -> CGColor {
    CGColor(srgbRed: r / 255.0, green: g / 255.0, blue: b / 255.0, alpha: a)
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

let canvasRect = CGRect(x: 0, y: 0, width: logicalW, height: logicalH)

// 1. Base dreamy pastel mesh gradient (aurora sky-blue -> periwinkle -> lavender -> soft blush peach)
do {
    let baseColors = [
        color(142, 186, 255, 1.0),
        color(134, 168, 252, 1.0),
        color(186, 178, 252, 1.0),
        color(246, 206, 232, 1.0),
    ] as CFArray
    let locations: [CGFloat] = [0.0, 0.34, 0.68, 1.0]
    let grad = CGGradient(colorsSpace: colorSpace, colors: baseColors, locations: locations)!
    ctx.drawLinearGradient(
        grad,
        start: CGPoint(x: 0, y: logicalH),
        end: CGPoint(x: logicalW, y: 0),
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
    )
}

// Soft layered radial mesh blooms for rich macOS wallpaper depth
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

// Luminous ice-cyan glow top-left
drawBloom(
    center: CGPoint(x: 80, y: flippedY(40)),
    radius: 320,
    inner: color(198, 232, 255, 0.72),
    outer: color(198, 232, 255, 0.0)
)
// Rich periwinkle-cobalt depth in center-left behind the app icon
drawBloom(
    center: CGPoint(x: 245, y: flippedY(210)),
    radius: 260,
    inner: color(104, 152, 255, 0.62),
    outer: color(104, 152, 255, 0.0)
)
// Warm pastel pink/lavender mist on right
drawBloom(
    center: CGPoint(x: 560, y: flippedY(260)),
    radius: 310,
    inner: color(255, 212, 234, 0.78),
    outer: color(255, 212, 234, 0.0)
)
// Soft apricot-pearl warmth bottom-right
drawBloom(
    center: CGPoint(x: 610, y: flippedY(390)),
    radius: 240,
    inner: color(255, 224, 218, 0.65),
    outer: color(255, 224, 218, 0.0)
)
// Subtle mint-aqua lift bottom-left
drawBloom(
    center: CGPoint(x: 65, y: flippedY(380)),
    radius: 210,
    inner: color(146, 224, 245, 0.45),
    outer: color(146, 224, 245, 0.0)
)

// Helper: rounded squircle-like path
func roundedRectPath(_ rect: CGRect, radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

// 2. Subtle floating translucent app-icon tiles peeking around the edges (echoing a Launchpad grid)
enum TileMotif {
    case appStore
    case compass
    case photoLens
    case clock
    case listNotes
    case calendar
    case videoCam
    case notepad
    case gear
    case miniGrid
}

func drawGlassTile(centerTopLeft: CGPoint, size: CGFloat, tint: CGColor, alpha: CGFloat, motif: TileMotif) {
    ctx.saveGState()
    let rect = CGRect(
        x: centerTopLeft.x - size / 2,
        y: flippedY(centerTopLeft.y) - size / 2,
        width: size,
        height: size
    )
    let corner = size * 0.235
    let path = roundedRectPath(rect, radius: corner)

    // Soft ambient shadow
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -4), blur: 14, color: color(40, 62, 120, 0.14 * alpha))
    ctx.addPath(path)
    ctx.setFillColor(tint)
    ctx.fillPath()
    ctx.restoreGState()

    // Clip interior for sheen + motif
    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()

    // Frosted top-to-bottom glass sheen
    let sheen = CGGradient(
        colorsSpace: colorSpace,
        colors: [color(255, 255, 255, 0.42 * alpha), color(255, 255, 255, 0.06 * alpha)] as CFArray,
        locations: [0.0, 1.0]
    )!
    ctx.drawLinearGradient(
        sheen,
        start: CGPoint(x: rect.midX, y: rect.maxY),
        end: CGPoint(x: rect.midX, y: rect.minY),
        options: []
    )

    // Minimal geometric motif
    let cx = rect.midX
    let cy = rect.midY
    switch motif {
    case .appStore:
        ctx.setStrokeColor(color(255, 255, 255, 0.55 * alpha))
        ctx.setLineWidth(7)
        ctx.setLineCap(.round)
        ctx.move(to: CGPoint(x: cx - 22, y: cy - 20))
        ctx.addLine(to: CGPoint(x: cx, y: cy + 22))
        ctx.addLine(to: CGPoint(x: cx + 22, y: cy - 20))
        ctx.strokePath()
        ctx.move(to: CGPoint(x: cx - 26, y: cy - 6))
        ctx.addLine(to: CGPoint(x: cx + 26, y: cy - 6))
        ctx.strokePath()

    case .compass:
        let r: CGFloat = size * 0.34
        ctx.setFillColor(color(88, 178, 255, 0.55 * alpha))
        ctx.fillEllipse(in: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
        ctx.setStrokeColor(color(255, 255, 255, 0.55 * alpha))
        ctx.setLineWidth(2)
        ctx.strokeEllipse(in: CGRect(x: cx - r * 0.86, y: cy - r * 0.86, width: r * 1.72, height: r * 1.72))
        // Compass needle
        ctx.setFillColor(color(255, 108, 108, 0.65 * alpha))
        ctx.beginPath()
        ctx.move(to: CGPoint(x: cx + 18, y: cy + 18))
        ctx.addLine(to: CGPoint(x: cx - 5, y: cy + 5))
        ctx.addLine(to: CGPoint(x: cx + 5, y: cy - 5))
        ctx.closePath()
        ctx.fillPath()
        ctx.setFillColor(color(255, 255, 255, 0.7 * alpha))
        ctx.beginPath()
        ctx.move(to: CGPoint(x: cx - 18, y: cy - 18))
        ctx.addLine(to: CGPoint(x: cx - 5, y: cy + 5))
        ctx.addLine(to: CGPoint(x: cx + 5, y: cy - 5))
        ctx.closePath()
        ctx.fillPath()

    case .photoLens:
        let r: CGFloat = size * 0.25
        ctx.setFillColor(color(120, 152, 232, 0.45 * alpha))
        ctx.fillEllipse(in: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
        ctx.setStrokeColor(color(255, 255, 255, 0.65 * alpha))
        ctx.setLineWidth(5)
        ctx.strokeEllipse(in: CGRect(x: cx - r * 0.72, y: cy - r * 0.72, width: r * 1.44, height: r * 1.44))

    case .clock:
        let r: CGFloat = size * 0.36
        ctx.setStrokeColor(color(110, 122, 150, 0.35 * alpha))
        ctx.setLineWidth(2)
        for i in 0..<12 {
            let ang = CGFloat(i) * .pi / 6.0
            let p1 = CGPoint(x: cx + cos(ang) * (r * 0.76), y: cy + sin(ang) * (r * 0.76))
            let p2 = CGPoint(x: cx + cos(ang) * r, y: cy + sin(ang) * r)
            ctx.move(to: p1)
            ctx.addLine(to: p2)
        }
        ctx.strokePath()
        ctx.setStrokeColor(color(95, 108, 136, 0.55 * alpha))
        ctx.setLineWidth(3.5)
        ctx.setLineCap(.round)
        ctx.move(to: CGPoint(x: cx, y: cy))
        ctx.addLine(to: CGPoint(x: cx + 22, y: cy + 16))
        ctx.move(to: CGPoint(x: cx, y: cy))
        ctx.addLine(to: CGPoint(x: cx - 16, y: cy + 12))
        ctx.strokePath()

    case .listNotes:
        ctx.setStrokeColor(color(150, 170, 210, 0.42 * alpha))
        ctx.setLineWidth(3)
        ctx.setLineCap(.round)
        for row in 0..<3 {
            let y = cy + CGFloat(1 - row) * 20
            ctx.move(to: CGPoint(x: cx - 22, y: y))
            ctx.addLine(to: CGPoint(x: cx + 26, y: y))
        }
        ctx.strokePath()

    case .calendar:
        // Pink top header band
        ctx.setFillColor(color(255, 132, 154, 0.58 * alpha))
        ctx.fill(CGRect(x: rect.minX, y: rect.maxY - 26, width: size, height: 26))
        // Dot grid
        for r in 0..<3 {
            for c in 0..<4 {
                let dx = rect.minX + 22 + CGFloat(c) * 16
                let dy = rect.minY + 20 + CGFloat(r) * 16
                let isAccent = (r == 1 && c == 2)
                ctx.setFillColor(isAccent ? color(255, 126, 148, 0.7 * alpha) : color(130, 142, 165, 0.42 * alpha))
                let dotR: CGFloat = isAccent ? 4.5 : 2.6
                ctx.fillEllipse(in: CGRect(x: dx - dotR, y: dy - dotR, width: dotR * 2, height: dotR * 2))
            }
        }

    case .videoCam:
        ctx.setFillColor(color(255, 255, 255, 0.55 * alpha))
        let body = roundedRectPath(CGRect(x: cx - 24, y: cy - 15, width: 34, height: 30), radius: 7)
        ctx.addPath(body)
        ctx.fillPath()
        ctx.beginPath()
        ctx.move(to: CGPoint(x: cx + 12, y: cy))
        ctx.addLine(to: CGPoint(x: cx + 26, y: cy + 12))
        ctx.addLine(to: CGPoint(x: cx + 26, y: cy - 12))
        ctx.closePath()
        ctx.fillPath()

    case .notepad:
        ctx.setFillColor(color(238, 206, 122, 0.58 * alpha))
        ctx.fill(CGRect(x: rect.minX, y: rect.maxY - 24, width: size, height: 24))
        ctx.setStrokeColor(color(160, 170, 195, 0.36 * alpha))
        ctx.setLineWidth(1.8)
        for row in 0..<3 {
            let y = rect.minY + 18 + CGFloat(row) * 16
            ctx.move(to: CGPoint(x: rect.minX + 12, y: y))
            ctx.addLine(to: CGPoint(x: rect.maxX - 12, y: y))
        }
        ctx.strokePath()

    case .gear:
        let outerR: CGFloat = 24
        let innerR: CGFloat = 11
        ctx.setStrokeColor(color(255, 255, 255, 0.58 * alpha))
        ctx.setLineWidth(5)
        ctx.strokeEllipse(in: CGRect(x: cx - outerR * 0.72, y: cy - outerR * 0.72, width: outerR * 1.44, height: outerR * 1.44))
        ctx.setLineWidth(3)
        for i in 0..<12 {
            let ang = CGFloat(i) * .pi / 6.0
            ctx.move(to: CGPoint(x: cx + cos(ang) * (outerR * 0.78), y: cy + sin(ang) * (outerR * 0.78)))
            ctx.addLine(to: CGPoint(x: cx + cos(ang) * outerR, y: cy + sin(ang) * outerR))
        }
        ctx.strokePath()
        ctx.setFillColor(color(255, 255, 255, 0.25 * alpha))
        ctx.fillEllipse(in: CGRect(x: cx - innerR, y: cy - innerR, width: innerR * 2, height: innerR * 2))

    case .miniGrid:
        let cell: CGFloat = 18
        let gap: CGFloat = 7
        let startX = cx - (cell * 3 + gap * 2) / 2
        let startY = cy - (cell * 2 + gap) / 2
        let tileTints: [CGColor] = [
            color(116, 178, 255, 0.6 * alpha),
            color(160, 134, 255, 0.6 * alpha),
            color(255, 148, 178, 0.6 * alpha),
            color(104, 212, 186, 0.6 * alpha),
            color(255, 188, 122, 0.6 * alpha),
            color(134, 158, 245, 0.6 * alpha),
        ]
        for r in 0..<2 {
            for c in 0..<3 {
                let tr = CGRect(
                    x: startX + CGFloat(c) * (cell + gap),
                    y: startY + CGFloat(r) * (cell + gap),
                    width: cell,
                    height: cell
                )
                ctx.addPath(roundedRectPath(tr, radius: 5))
                ctx.setFillColor(tileTints[r * 3 + c])
                ctx.fillPath()
            }
        }
    }
    ctx.restoreGState()

    // Specular glass border
    ctx.addPath(path)
    ctx.setStrokeColor(color(255, 255, 255, 0.52 * alpha))
    ctx.setLineWidth(1.2)
    ctx.strokePath()
    ctx.restoreGState()
}

// Top row (peeking in from top edge)
drawGlassTile(centerTopLeft: CGPoint(x: 24, y: 20), size: 96, tint: color(118, 176, 255, 0.44), alpha: 0.72, motif: .appStore)
drawGlassTile(centerTopLeft: CGPoint(x: 224, y: 20), size: 96, tint: color(242, 248, 255, 0.48), alpha: 0.72, motif: .compass)
drawGlassTile(centerTopLeft: CGPoint(x: 432, y: 20), size: 96, tint: color(218, 228, 255, 0.44), alpha: 0.70, motif: .photoLens)
drawGlassTile(centerTopLeft: CGPoint(x: 636, y: 20), size: 96, tint: color(246, 244, 252, 0.48), alpha: 0.72, motif: .clock)

// Middle side edges (left & right)
drawGlassTile(centerTopLeft: CGPoint(x: 18, y: 210), size: 96, tint: color(236, 244, 255, 0.44), alpha: 0.68, motif: .listNotes)
drawGlassTile(centerTopLeft: CGPoint(x: 642, y: 210), size: 96, tint: color(255, 246, 250, 0.50), alpha: 0.72, motif: .calendar)

// Bottom row (peeking in from bottom edge)
drawGlassTile(centerTopLeft: CGPoint(x: 24, y: 398), size: 96, tint: color(96, 214, 188, 0.45), alpha: 0.72, motif: .videoCam)
drawGlassTile(centerTopLeft: CGPoint(x: 224, y: 398), size: 96, tint: color(244, 246, 252, 0.48), alpha: 0.72, motif: .notepad)
drawGlassTile(centerTopLeft: CGPoint(x: 432, y: 398), size: 96, tint: color(184, 188, 208, 0.46), alpha: 0.70, motif: .gear)
drawGlassTile(centerTopLeft: CGPoint(x: 636, y: 398), size: 96, tint: color(255, 238, 248, 0.50), alpha: 0.74, motif: .miniGrid)

// 3. Soft glowing frosted glass halo around left App Basket icon position (205, 196)
do {
    let haloSize: CGFloat = 138
    let haloRect = CGRect(
        x: leftIconCenter.x - haloSize / 2,
        y: flippedY(leftIconCenter.y) - haloSize / 2,
        width: haloSize,
        height: haloSize
    )
    let haloPath = roundedRectPath(haloRect, radius: 34)

    // Outer luminous bloom
    drawBloom(
        center: CGPoint(x: leftIconCenter.x, y: flippedY(leftIconCenter.y)),
        radius: 108,
        inner: color(255, 255, 255, 0.34),
        outer: color(255, 255, 255, 0.0)
    )

    // Frosted squircle fill
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -4), blur: 18, color: color(76, 118, 224, 0.22))
    ctx.addPath(haloPath)
    ctx.setFillColor(color(255, 255, 255, 0.22))
    ctx.fillPath()
    ctx.restoreGState()

    // Crisp luminous rim
    ctx.saveGState()
    ctx.addPath(haloPath)
    ctx.setStrokeColor(color(255, 255, 255, 0.64))
    ctx.setLineWidth(1.6)
    ctx.strokePath()
    ctx.restoreGState()
}

// 4. Center glowing double-chevron (>>) + "drag to" prompt
do {
    let cx = arrowCenter.x
    let cy = flippedY(arrowCenter.y)

    func drawChevron(offsetX: CGFloat, strokeColor: CGColor, glowColor: CGColor) {
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: 10, color: glowColor)
        ctx.setStrokeColor(strokeColor)
        ctx.setLineWidth(3.2)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        let x0 = cx + offsetX - 4.5
        let x1 = cx + offsetX + 4.5
        ctx.move(to: CGPoint(x: x0, y: cy + 8.5))
        ctx.addLine(to: CGPoint(x: x1, y: cy))
        ctx.addLine(to: CGPoint(x: x0, y: cy - 8.5))
        ctx.strokePath()
        ctx.restoreGState()
    }

    drawChevron(offsetX: -6.5, strokeColor: color(255, 255, 255, 0.94), glowColor: color(180, 255, 220, 0.85))
    drawChevron(offsetX: 4.5, strokeColor: color(220, 255, 198, 0.96), glowColor: color(152, 255, 186, 0.95))

    // Draw "drag to" label cleanly below the chevrons
    let text = "drag to" as NSString
    let font = NSFont.systemFont(ofSize: 13.5, weight: .medium)
    let shadow = NSShadow()
    shadow.shadowColor = NSColor(srgbRed: 0.14, green: 0.22, blue: 0.45, alpha: 0.28)
    shadow.shadowBlurRadius = 4
    shadow.shadowOffset = NSSize(width: 0, height: -1)
    let attrs: [NSAttributedString.Key: Any] = [
        .font: font,
        .foregroundColor: NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.92),
        .shadow: shadow,
    ]
    let textSize = text.size(withAttributes: attrs)

    NSGraphicsContext.saveGraphicsState()
    let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
    NSGraphicsContext.current = nsCtx
    text.draw(
        at: NSPoint(x: cx - textSize.width / 2, y: cy - 35),
        withAttributes: attrs
    )
    NSGraphicsContext.restoreGraphicsState()
}

// 5. Encode PNG with 144 DPI metadata so Finder renders 1320x824 px at exact 660x412 pt Retina!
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
