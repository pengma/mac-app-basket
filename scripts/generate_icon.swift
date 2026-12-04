import AppKit
import ImageIO
import UniformTypeIdentifiers

let outputPath = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "build/AppIcon.icns"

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

    // Outer drop shadow
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.015), blur: s * 0.03, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.35))
    ctx.addPath(bgPath)
    ctx.setFillColor(CGColor(red: 0.10, green: 0.13, blue: 0.21, alpha: 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    // Deep midnight-blue & warm-slate gradient inside squircle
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

    // Colorful glossy app cards tucked inside the basket
    let cardColors: [(CGColor, CGColor)] = [
        (CGColor(red: 0.30, green: 0.68, blue: 1.00, alpha: 1.0), CGColor(red: 0.15, green: 0.48, blue: 0.92, alpha: 1.0)), // Blue
        (CGColor(red: 1.00, green: 0.44, blue: 0.42, alpha: 1.0), CGColor(red: 0.90, green: 0.26, blue: 0.30, alpha: 1.0)), // Coral
        (CGColor(red: 0.38, green: 0.88, blue: 0.56, alpha: 1.0), CGColor(red: 0.18, green: 0.72, blue: 0.42, alpha: 1.0)), // Mint
        (CGColor(red: 1.00, green: 0.76, blue: 0.28, alpha: 1.0), CGColor(red: 0.94, green: 0.56, blue: 0.12, alpha: 1.0)), // Amber
        (CGColor(red: 0.74, green: 0.48, blue: 1.00, alpha: 1.0), CGColor(red: 0.54, green: 0.28, blue: 0.90, alpha: 1.0)), // Violet
        (CGColor(red: 0.96, green: 0.97, blue: 1.00, alpha: 1.0), CGColor(red: 0.82, green: 0.86, blue: 0.94, alpha: 1.0))  // Pearl
    ]

    // Basket body geometry
    let basketW = rect.width * 0.68
    let basketH = rect.height * 0.44
    let basketX = rect.midX - basketW * 0.5
    let basketY = rect.minY + rect.height * 0.16
    let basketRect = CGRect(x: basketX, y: basketY, width: basketW, height: basketH)

    // Back cards row (3 cards peeking above basket)
    let cardW = basketW * 0.26
    let cardH = rect.height * 0.34
    let cardGap = basketW * 0.055
    let startX = rect.midX - (cardW * 3 + cardGap * 2) * 0.5
    let backCardY = basketY + basketH * 0.42

    for i in 0..<3 {
        let cx = startX + CGFloat(i) * (cardW + cardGap)
        let cRect = CGRect(x: cx, y: backCardY, width: cardW, height: cardH)
        let cPath = CGPath(roundedRect: cRect, cornerWidth: cardW * 0.24, cornerHeight: cardW * 0.24, transform: nil)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.008), blur: s * 0.015, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.35))
        ctx.addPath(cPath)
        ctx.clip()
        let grad = CGGradient(colorsSpace: colorSpace, colors: [cardColors[i].0, cardColors[i].1] as CFArray, locations: [0.0, 1.0])!
        ctx.drawLinearGradient(grad, start: CGPoint(x: cRect.midX, y: cRect.maxY), end: CGPoint(x: cRect.midX, y: cRect.minY), options: [])
        ctx.restoreGState()
    }

    // Front cards row (slightly lower, offset forward)
    let frontCardY = basketY + basketH * 0.20
    for i in 0..<3 {
        let cx = startX + CGFloat(i) * (cardW + cardGap)
        let cRect = CGRect(x: cx, y: frontCardY, width: cardW, height: cardH)
        let cPath = CGPath(roundedRect: cRect, cornerWidth: cardW * 0.24, cornerHeight: cardW * 0.24, transform: nil)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.01), blur: s * 0.02, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.4))
        ctx.addPath(cPath)
        ctx.clip()
        let grad = CGGradient(colorsSpace: colorSpace, colors: [cardColors[i + 3].0, cardColors[i + 3].1] as CFArray, locations: [0.0, 1.0])!
        ctx.drawLinearGradient(grad, start: CGPoint(x: cRect.midX, y: cRect.maxY), end: CGPoint(x: cRect.midX, y: cRect.minY), options: [])
        ctx.restoreGState()
    }

    // Frosted glass basket front wall
    let basketPath = CGPath(roundedRect: basketRect, cornerWidth: basketW * 0.16, cornerHeight: basketW * 0.16, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.015), blur: s * 0.025, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.45))
    ctx.addPath(basketPath)
    ctx.setFillColor(CGColor(red: 0.78, green: 0.84, blue: 0.94, alpha: 0.34))
    ctx.fillPath()
    ctx.restoreGState()

    // Frosted glass sheen + anodized silver top rim
    ctx.saveGState()
    ctx.addPath(basketPath)
    ctx.clip()
    let glassColors = [
        CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.32),
        CGColor(red: 0.65, green: 0.75, blue: 0.90, alpha: 0.14)
    ] as CFArray
    let glassGrad = CGGradient(colorsSpace: colorSpace, colors: glassColors, locations: [0.0, 1.0])!
    ctx.drawLinearGradient(glassGrad, start: CGPoint(x: basketRect.midX, y: basketRect.maxY), end: CGPoint(x: basketRect.midX, y: basketRect.minY), options: [])
    ctx.restoreGState()

    // Metallic rim border around basket
    ctx.addPath(basketPath)
    ctx.setStrokeColor(CGColor(red: 0.92, green: 0.95, blue: 1.0, alpha: 0.75))
    ctx.setLineWidth(max(1.4, s * 0.024))
    ctx.strokePath()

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
for (code, px) in icnsChunks {
    if let png = renderPNG(size: px) {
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
print("Generated \(outputPath) (\(icnsData.count) bytes)")
