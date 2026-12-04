import AppKit
import ImageIO
import UniformTypeIdentifiers

let outputPath = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "build/AppIcon.icns"
let previewPath = CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : nil

struct MiniAppStyle {
    let topColor: CGColor
    let bottomColor: CGColor
    let glyphColor: CGColor
    let glyph: Int
}

func drawGlyph(_ glyph: Int, in rect: CGRect, ctx: CGContext, color: CGColor) {
    ctx.saveGState()
    ctx.setFillColor(color)
    ctx.setStrokeColor(color)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)

    let cx = rect.midX
    let cy = rect.midY
    let r = rect.width * 0.28
    let lw = max(1.0, rect.width * 0.085)
    ctx.setLineWidth(lw)

    switch glyph {
    case 0:
        // Navigation compass / paper plane diamond
        let path = CGMutablePath()
        path.move(to: CGPoint(x: cx + r * 0.95, y: cy + r * 0.95))
        path.addLine(to: CGPoint(x: cx - r * 0.95, y: cy + r * 0.12))
        path.addLine(to: CGPoint(x: cx - r * 0.12, y: cy - r * 0.12))
        path.addLine(to: CGPoint(x: cx + r * 0.12, y: cy - r * 0.95))
        path.closeSubpath()
        ctx.addPath(path)
        ctx.fillPath()

    case 1:
        // Play triangle (Video / Media)
        let path = CGMutablePath()
        path.move(to: CGPoint(x: cx - r * 0.55, y: cy + r * 0.85))
        path.addLine(to: CGPoint(x: cx + r * 0.92, y: cy))
        path.addLine(to: CGPoint(x: cx - r * 0.55, y: cy - r * 0.85))
        path.closeSubpath()
        ctx.addPath(path)
        ctx.fillPath()

    case 2:
        // Chat bubble (Messages)
        let bubbleRect = CGRect(x: cx - r * 0.95, y: cy - r * 0.62, width: r * 1.9, height: r * 1.48)
        ctx.fillEllipse(in: bubbleRect)
        let tail = CGMutablePath()
        tail.move(to: CGPoint(x: cx - r * 0.55, y: cy - r * 0.45))
        tail.addLine(to: CGPoint(x: cx - r * 0.95, y: cy - r * 0.95))
        tail.addLine(to: CGPoint(x: cx - r * 0.05, y: cy - r * 0.60))
        tail.closeSubpath()
        ctx.addPath(tail)
        ctx.fillPath()

    case 3:
        // Sun / Starburst (Notes / Weather / Creative)
        ctx.fillEllipse(in: CGRect(x: cx - r * 0.5, y: cy - r * 0.5, width: r, height: r))
        for i in 0..<8 {
            let angle = CGFloat(i) * .pi / 4.0
            let p1 = CGPoint(x: cx + cos(angle) * r * 0.72, y: cy + sin(angle) * r * 0.72)
            let p2 = CGPoint(x: cx + cos(angle) * r * 1.02, y: cy + sin(angle) * r * 1.02)
            ctx.move(to: p1)
            ctx.addLine(to: p2)
        }
        ctx.strokePath()

    case 4:
        // Camera lens / Aperture
        let outer = CGRect(x: cx - r * 0.9, y: cy - r * 0.9, width: r * 1.8, height: r * 1.8)
        ctx.strokeEllipse(in: outer)
        let inner = CGRect(x: cx - r * 0.42, y: cy - r * 0.42, width: r * 0.84, height: r * 0.84)
        ctx.fillEllipse(in: inner)

    case 5:
        // Envelope / Mail
        let envRect = CGRect(x: cx - r * 0.98, y: cy - r * 0.68, width: r * 1.96, height: r * 1.36)
        let envPath = CGPath(roundedRect: envRect, cornerWidth: r * 0.22, cornerHeight: r * 0.22, transform: nil)
        ctx.addPath(envPath)
        ctx.strokePath()
        ctx.move(to: CGPoint(x: envRect.minX + r * 0.14, y: envRect.maxY - r * 0.16))
        ctx.addLine(to: CGPoint(x: cx, y: cy - r * 0.06))
        ctx.addLine(to: CGPoint(x: envRect.maxX - r * 0.14, y: envRect.maxY - r * 0.16))
        ctx.strokePath()

    case 6:
        // Four-point sparkle (AI / Magic)
        let path = CGMutablePath()
        path.move(to: CGPoint(x: cx, y: cy + r * 1.05))
        path.addQuadCurve(to: CGPoint(x: cx + r * 1.05, y: cy), control: CGPoint(x: cx + r * 0.18, y: cy + r * 0.18))
        path.addQuadCurve(to: CGPoint(x: cx, y: cy - r * 1.05), control: CGPoint(x: cx + r * 0.18, y: cy - r * 0.18))
        path.addQuadCurve(to: CGPoint(x: cx - r * 1.05, y: cy), control: CGPoint(x: cx - r * 0.18, y: cy - r * 0.18))
        path.addQuadCurve(to: CGPoint(x: cx, y: cy + r * 1.05), control: CGPoint(x: cx - r * 0.18, y: cy + r * 0.18))
        path.closeSubpath()
        ctx.addPath(path)
        ctx.fillPath()

    case 7:
        // Equalizer / Sliders (Tools / Music)
        let barW = r * 0.36
        let xs = [cx - r * 0.72, cx, cx + r * 0.72]
        let hs = [r * 1.15, r * 1.75, r * 0.85]
        for i in 0..<3 {
            let bRect = CGRect(x: xs[i] - barW / 2, y: cy - r * 0.85, width: barW, height: hs[i])
            let bPath = CGPath(roundedRect: bRect, cornerWidth: barW / 2, cornerHeight: barW / 2, transform: nil)
            ctx.addPath(bPath)
            ctx.fillPath()
        }

    default:
        // Minimalist Clock (Utilities)
        let clockRect = CGRect(x: cx - r * 0.92, y: cy - r * 0.92, width: r * 1.84, height: r * 1.84)
        ctx.strokeEllipse(in: clockRect)
        ctx.move(to: CGPoint(x: cx, y: cy + r * 0.55))
        ctx.addLine(to: CGPoint(x: cx, y: cy))
        ctx.addLine(to: CGPoint(x: cx + r * 0.45, y: cy - r * 0.22))
        ctx.strokePath()
    }

    ctx.restoreGState()
}

func renderPNG(size: Int) -> Data? {
    let s = CGFloat(size)
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(
        data: nil,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return nil }

    let pad = s * 0.09
    let rect = CGRect(x: pad, y: pad, width: s - pad * 2, height: s - pad * 2)
    let cornerRadius = rect.width * 0.225
    let bgPath = CGPath(roundedRect: rect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

    // Keep exact same outer drop shadow & midnight-blue squircle background
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.015), blur: s * 0.03, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.35))
    ctx.addPath(bgPath)
    ctx.setFillColor(CGColor(red: 0.10, green: 0.13, blue: 0.21, alpha: 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(bgPath)
    ctx.clip()

    let bgColors = [
        CGColor(red: 0.14, green: 0.19, blue: 0.32, alpha: 1.0),
        CGColor(red: 0.07, green: 0.09, blue: 0.16, alpha: 1.0)
    ] as CFArray
    let bgGradient = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 1.0])!
    ctx.drawLinearGradient(bgGradient, start: CGPoint(x: rect.midX, y: rect.maxY), end: CGPoint(x: rect.midX, y: rect.minY), options: [])

    // Subtle metallic rim on outer squircle
    ctx.addPath(bgPath)
    ctx.setStrokeColor(CGColor(red: 0.85, green: 0.89, blue: 0.96, alpha: 0.32))
    ctx.setLineWidth(max(1.2, s * 0.018))
    ctx.strokePath()

    // 9 distinct colorful mini apps arranged in 3 rows x 3 columns
    let whiteGlyph = CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.95)
    let darkGlyph = CGColor(red: 0.16, green: 0.20, blue: 0.30, alpha: 0.92)

    let apps: [MiniAppStyle] = [
        // Row 1: Sky Blue, Coral Red, Emerald Green
        MiniAppStyle(
            topColor: CGColor(red: 0.28, green: 0.70, blue: 1.00, alpha: 1.0),
            bottomColor: CGColor(red: 0.10, green: 0.44, blue: 0.94, alpha: 1.0),
            glyphColor: whiteGlyph,
            glyph: 0
        ),
        MiniAppStyle(
            topColor: CGColor(red: 1.00, green: 0.42, blue: 0.42, alpha: 1.0),
            bottomColor: CGColor(red: 0.88, green: 0.18, blue: 0.26, alpha: 1.0),
            glyphColor: whiteGlyph,
            glyph: 1
        ),
        MiniAppStyle(
            topColor: CGColor(red: 0.34, green: 0.90, blue: 0.54, alpha: 1.0),
            bottomColor: CGColor(red: 0.12, green: 0.70, blue: 0.36, alpha: 1.0),
            glyphColor: whiteGlyph,
            glyph: 2
        ),
        // Row 2: Warm Tangerine, Vivid Purple, Bright Cyan
        MiniAppStyle(
            topColor: CGColor(red: 1.00, green: 0.74, blue: 0.24, alpha: 1.0),
            bottomColor: CGColor(red: 0.96, green: 0.48, blue: 0.08, alpha: 1.0),
            glyphColor: whiteGlyph,
            glyph: 3
        ),
        MiniAppStyle(
            topColor: CGColor(red: 0.76, green: 0.46, blue: 1.00, alpha: 1.0),
            bottomColor: CGColor(red: 0.50, green: 0.22, blue: 0.90, alpha: 1.0),
            glyphColor: whiteGlyph,
            glyph: 4
        ),
        MiniAppStyle(
            topColor: CGColor(red: 0.24, green: 0.88, blue: 0.94, alpha: 1.0),
            bottomColor: CGColor(red: 0.06, green: 0.62, blue: 0.78, alpha: 1.0),
            glyphColor: whiteGlyph,
            glyph: 5
        ),
        // Row 3: Rose Pink, Indigo, Pearlescent Silver-White
        MiniAppStyle(
            topColor: CGColor(red: 1.00, green: 0.44, blue: 0.74, alpha: 1.0),
            bottomColor: CGColor(red: 0.86, green: 0.18, blue: 0.54, alpha: 1.0),
            glyphColor: whiteGlyph,
            glyph: 6
        ),
        MiniAppStyle(
            topColor: CGColor(red: 0.46, green: 0.52, blue: 1.00, alpha: 1.0),
            bottomColor: CGColor(red: 0.28, green: 0.30, blue: 0.86, alpha: 1.0),
            glyphColor: whiteGlyph,
            glyph: 7
        ),
        MiniAppStyle(
            topColor: CGColor(red: 0.98, green: 0.99, blue: 1.00, alpha: 1.0),
            bottomColor: CGColor(red: 0.82, green: 0.86, blue: 0.92, alpha: 1.0),
            glyphColor: darkGlyph,
            glyph: 8
        )
    ]

    let gridPad = rect.width * 0.145
    let gridArea = rect.insetBy(dx: gridPad, dy: gridPad)
    let gap = gridArea.width * 0.095
    let tileSize = (gridArea.width - gap * 2) / 3.0
    let tileRadius = tileSize * 0.24

    for row in 0..<3 {
        for col in 0..<3 {
            let idx = row * 3 + col
            let app = apps[idx]
            let x = gridArea.minX + CGFloat(col) * (tileSize + gap)
            let y = gridArea.maxY - CGFloat(row + 1) * tileSize - CGFloat(row) * gap
            let tileRect = CGRect(x: x, y: y, width: tileSize, height: tileSize)
            let tilePath = CGPath(roundedRect: tileRect, cornerWidth: tileRadius, cornerHeight: tileRadius, transform: nil)

            // Drop shadow behind each mini app icon
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.01), blur: s * 0.018, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.42))
            ctx.addPath(tilePath)
            ctx.setFillColor(app.bottomColor)
            ctx.fillPath()
            ctx.restoreGState()

            // Gradient fill + subtle inner rim highlight
            ctx.saveGState()
            ctx.addPath(tilePath)
            ctx.clip()
            let grad = CGGradient(colorsSpace: colorSpace, colors: [app.topColor, app.bottomColor] as CFArray, locations: [0.0, 1.0])!
            ctx.drawLinearGradient(grad, start: CGPoint(x: tileRect.midX, y: tileRect.maxY), end: CGPoint(x: tileRect.midX, y: tileRect.minY), options: [])

            // Top gloss highlight
            ctx.addPath(tilePath)
            ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.28))
            ctx.setLineWidth(max(0.8, s * 0.008))
            ctx.strokePath()

            // Draw distinct mini app glyph inside tile (skip fine glyph details at 16px)
            if size >= 32 {
                drawGlyph(app.glyph, in: tileRect, ctx: ctx, color: app.glyphColor)
            }
            ctx.restoreGState()
        }
    }

    ctx.restoreGState()

    guard let cgImage = ctx.makeImage() else { return nil }
    let mutableData = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(mutableData, UTType.png.identifier as CFString, 1, nil) else {
        return nil
    }
    CGImageDestinationAddImage(dest, cgImage, nil)
    guard CGImageDestinationFinalize(dest) else { return nil }
    return mutableData as Data
}

let icnsChunks: [(String, Int)] = [
    ("icp4", 16),
    ("icp5", 32),
    ("icp6", 64),
    ("ic07", 128),
    ("ic08", 256),
    ("ic09", 512),
    ("ic10", 1024)
]

var body = Data()
var previewPNG: Data?
for (code, px) in icnsChunks {
    if let png = renderPNG(size: px) {
        if px == 512 { previewPNG = png }
        body.append(contentsOf: code.utf8)
        var chunkLen = UInt32(8 + png.count).bigEndian
        body.append(Data(bytes: &chunkLen, count: 4))
        body.append(png)
    }
}

var icnsData = Data("icns".utf8)
var totalLen = UInt32(8 + body.count).bigEndian
icnsData.append(Data(bytes: &totalLen, count: 4))
icnsData.append(body)

let outURL = URL(fileURLWithPath: outputPath)
try? FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
try icnsData.write(to: outURL)

if let previewPath, let previewPNG {
    try? previewPNG.write(to: URL(fileURLWithPath: previewPath))
}

print("Generated \(outputPath) (\(icnsData.count) bytes)")
