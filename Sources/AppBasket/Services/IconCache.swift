import AppKit

final class IconCache {
    static let shared = IconCache()
    private let cache = NSCache<NSString, NSImage>()
    private let menuCache = NSCache<NSString, NSImage>()

    private init() {
        cache.countLimit = 220
        menuCache.countLimit = 220
    }

    func icon(for path: String, size: CGFloat = 128) -> NSImage {
        let key = path as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }
        // Resolve symlinks (e.g. macOS Cryptex Safari.app) so macOS does not draw an alias arrow badge
        let resolvedPath = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        let raw = NSWorkspace.shared.icon(forFile: resolvedPath)
        // Pre-rasterize into a single 2x Retina bitmap (256x256px) so SwiftUI & CoreAnimation never
        // re-decode multi-representation 1024x1024 .icns bundles during 120Hz paging or hover.
        let rasterized = Self.rasterize(source: raw, size: size)
        cache.setObject(rasterized, forKey: key)
        return rasterized
    }

    /// Returns a cached 16pt @2x single-bitmap NSImage tailored for NSMenu so menu scrolling & XPC stay silky-smooth.
    func menuIcon(for path: String) -> NSImage {
        let key = path as NSString
        if let cached = menuCache.object(forKey: key) {
            return cached
        }
        let source = icon(for: path)
        let out = Self.rasterize(source: source, size: 16)
        menuCache.setObject(out, forKey: key)
        return out
    }

    static func rasterize(source: NSImage, size: CGFloat = 16) -> NSImage {
        let px = Int(size * 2) // 2x Retina
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: px,
            pixelsHigh: px,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            let fallback = (source.copy() as? NSImage) ?? NSImage(size: NSSize(width: size, height: size))
            fallback.size = NSSize(width: size, height: size)
            return fallback
        }
        rep.size = NSSize(width: size, height: size)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current?.imageInterpolation = .high
        source.draw(in: NSRect(x: 0, y: 0, width: size, height: size), from: .zero, operation: .copy, fraction: 1.0)
        NSGraphicsContext.restoreGraphicsState()

        let out = NSImage(size: NSSize(width: size, height: size))
        out.addRepresentation(rep)
        return out
    }

    func remove(for path: String) {
        let key = path as NSString
        cache.removeObject(forKey: key)
        menuCache.removeObject(forKey: key)
    }

    func clear() {
        cache.removeAllObjects()
        menuCache.removeAllObjects()
    }
}
