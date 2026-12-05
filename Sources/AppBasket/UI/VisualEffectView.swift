import SwiftUI
import AppKit
import CoreImage
import ImageIO

struct VisualEffectView: NSViewRepresentable {
    var material: NSVisualEffectView.Material
    var blendingMode: NSVisualEffectView.BlendingMode
    var state: NSVisualEffectView.State = .active
    var appearanceName: NSAppearance.Name? = nil

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        configure(view)
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        configure(nsView)
    }

    private func configure(_ view: NSVisualEffectView) {
        view.material = material
        view.blendingMode = blendingMode
        view.state = state
        if let appearanceName {
            view.appearance = NSAppearance(named: appearanceName)
        } else {
            view.appearance = nil
        }
    }
}

/// Loads, downscales, and pre-bakes a CoreImage Gaussian blur + color adjustment of the current
/// desktop wallpaper once per wallpaper change so fullscreen mode renders at 0ms shader cost per frame
/// (eliminating 120Hz swipe stutter and first-open lag).
@MainActor
final class WallpaperCache {
    static let shared = WallpaperCache()

    private var cachedURL: URL?
    private var cachedImage: NSImage?
    private var prewarmingURL: URL?
    private nonisolated static let sharedCIContext = CIContext(options: [.useSoftwareRenderer: false])

    private init() {}

    /// Pre-decodes and blurs the active desktop wallpaper off the main thread at app startup
    /// so the very first fullscreen open is instantaneous.
    func prewarm(for screen: NSScreen? = NSScreen.main ?? NSScreen.screens.first) {
        guard let screen,
              let url = NSWorkspace.shared.desktopImageURL(for: screen) else {
            return
        }
        if cachedURL == url && cachedImage != nil { return }
        if prewarmingURL == url { return }
        prewarmingURL = url

        DispatchQueue.global(qos: .userInitiated).async {
            let baked = Self.decodeAndBakeWallpaper(at: url)
            DispatchQueue.main.async {
                if Self.shared.prewarmingURL == url {
                    Self.shared.prewarmingURL = nil
                }
                if let baked {
                    Self.shared.cachedURL = url
                    Self.shared.cachedImage = baked
                }
            }
        }
    }

    func blurredSourceImage(for screen: NSScreen? = NSScreen.main ?? NSScreen.screens.first) -> NSImage? {
        guard let screen,
              let url = NSWorkspace.shared.desktopImageURL(for: screen) else {
            return nil
        }
        if cachedURL == url, let cachedImage {
            return cachedImage
        }

        guard let baked = Self.decodeAndBakeWallpaper(at: url) else {
            return nil
        }
        cachedURL = url
        cachedImage = baked
        return baked
    }

    /// Uses CGImageSourceCreateThumbnailAtIndex to decode 5K/6K wallpapers directly at ~560px
    /// (~5-10ms instead of ~300ms full-resolution decode), then bakes Gaussian blur + color polish once.
    private nonisolated static func decodeAndBakeWallpaper(at url: URL) -> NSImage? {
        let cgThumb: CGImage?
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil) {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 560,
                kCGImageSourceShouldCacheImmediately: false
            ]
            cgThumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        } else {
            cgThumb = nil
        }

        let resolvedCG: CGImage
        if let cgThumb {
            resolvedCG = cgThumb
        } else if let fallback = NSImage(contentsOf: url) {
            let targetW: CGFloat = 480
            let aspect = fallback.size.width > 0 ? (fallback.size.height / fallback.size.width) : 0.625
            let targetH = max(240, round(targetW * aspect))
            let thumbSize = NSSize(width: targetW, height: targetH)
            let thumb = NSImage(size: thumbSize, flipped: false) { rect in
                NSGraphicsContext.current?.imageInterpolation = .high
                fallback.draw(
                    in: rect,
                    from: NSRect(origin: .zero, size: fallback.size),
                    operation: .copy,
                    fraction: 1.0
                )
                return true
            }
            var rect = NSRect(origin: .zero, size: thumbSize)
            guard let cg = thumb.cgImage(forProposedRect: &rect, context: nil, hints: nil) else {
                return thumb
            }
            resolvedCG = cg
        } else {
            return nil
        }

        let size = NSSize(width: resolvedCG.width, height: resolvedCG.height)
        return bakeBlur(onto: resolvedCG, size: size) ?? NSImage(cgImage: resolvedCG, size: size)
    }

    private nonisolated static func bakeBlur(onto cgSource: CGImage, size: NSSize) -> NSImage? {
        let ciInput = CIImage(cgImage: cgSource)
        let extent = ciInput.extent

        guard let blurFilter = CIFilter(name: "CIGaussianBlur") else { return nil }
        blurFilter.setValue(ciInput.clampedToExtent(), forKey: kCIInputImageKey)
        blurFilter.setValue(22.0, forKey: kCIInputRadiusKey)
        guard let blurred = blurFilter.outputImage?.cropped(to: extent) else { return nil }

        let finalCI: CIImage
        if let colorFilter = CIFilter(name: "CIColorControls") {
            colorFilter.setValue(blurred, forKey: kCIInputImageKey)
            colorFilter.setValue(1.22, forKey: kCIInputSaturationKey)
            colorFilter.setValue(-0.04, forKey: kCIInputBrightnessKey)
            finalCI = colorFilter.outputImage ?? blurred
        } else {
            finalCI = blurred
        }

        guard let cgResult = sharedCIContext.createCGImage(finalCI, from: extent) else {
            return nil
        }
        return NSImage(cgImage: cgResult, size: size)
    }
}

struct WallpaperBackdropView: View {
    var body: some View {
        ZStack {
            if let wallpaper = WallpaperCache.shared.blurredSourceImage() {
                Image(nsImage: wallpaper)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .scaleEffect(1.04)
                Color.black.opacity(0.28)
            } else {
                VisualEffectView(
                    material: .hudWindow,
                    blendingMode: .behindWindow,
                    appearanceName: .vibrantDark
                )
                Color.black.opacity(0.34)
            }
        }
        .clipped()
    }
}

/// Native macOS 26/27 Liquid Glass surface with graceful fallback for macOS 14–15.
struct LiquidGlassSurface: View {
    enum Style {
        case regular
        case clear
    }

    var cornerRadius: CGFloat = 16
    var style: Style = .regular
    var tintColor: NSColor? = nil
    var isInteractive: Bool = false
    var appearanceName: NSAppearance.Name? = nil

    var body: some View {
        if #available(macOS 26.0, *) {
            LiquidGlassNSView(
                cornerRadius: cornerRadius,
                style: style,
                tintColor: tintColor,
                isInteractive: isInteractive,
                appearanceName: appearanceName
            )
        } else {
            ZStack {
                VisualEffectView(
                    material: style == .regular ? .hudWindow : .popover,
                    blendingMode: .withinWindow,
                    appearanceName: appearanceName
                )
                Color.white.opacity(style == .regular ? 0.14 : 0.10)
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(Color.white.opacity(0.24), lineWidth: 0.9)
            )
        }
    }
}

@available(macOS 26.0, *)
private struct LiquidGlassNSView: NSViewRepresentable {
    var cornerRadius: CGFloat
    var style: LiquidGlassSurface.Style
    var tintColor: NSColor?
    var isInteractive: Bool
    var appearanceName: NSAppearance.Name?

    func makeNSView(context: Context) -> NSGlassEffectView {
        let view = NSGlassEffectView()
        configure(view)
        return view
    }

    func updateNSView(_ nsView: NSGlassEffectView, context: Context) {
        configure(nsView)
    }

    private func configure(_ view: NSGlassEffectView) {
        view.cornerRadius = cornerRadius
        view.style = (style == .regular) ? .regular : .clear
        view.tintColor = tintColor
        if let appearanceName {
            view.appearance = NSAppearance(named: appearanceName)
        } else {
            view.appearance = nil
        }
        if #available(macOS 27.0, *) {
            view.effectIsInteractive = isInteractive
        }
    }
}
