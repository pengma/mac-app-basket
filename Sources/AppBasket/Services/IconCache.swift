import AppKit

final class IconCache {
    static let shared = IconCache()
    private let cache = NSCache<NSString, NSImage>()
    private let menuCache = NSCache<NSString, NSImage>()

    private init() {
        cache.countLimit = 400
        cache.totalCostLimit = 64 * 1024 * 1024 // 64 MB cap so 100-300+ apps never thrash NSCache on open/swipe
        menuCache.countLimit = 400
        menuCache.totalCostLimit = 4 * 1024 * 1024 // 4 MB cap for 16pt menu icons
    }

    func icon(for path: String, size: CGFloat = 108) -> NSImage {
        let key = path as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }
        // Resolve symlinks (e.g. macOS Cryptex Safari.app) so macOS does not draw an alias arrow badge
        let resolvedPath = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        // Pre-rasterize into a single 2x Retina bitmap (216x216px) inside autoreleasepool so SwiftUI &
        // CoreAnimation never re-decode multi-representation 1024x1024 .icns bundles or retain temp buffers.
        let rasterized: NSImage = autoreleasepool {
            let raw = NSWorkspace.shared.icon(forFile: resolvedPath)
            return Self.rasterize(source: raw, size: size)
        }
        // Never pin an in-progress copy's temporary ⊘ icon in memory; re-fetch once copy finishes.
        if !Self.isBundleLikelyCopying(at: resolvedPath) {
            let px = Int(size * 2)
            cache.setObject(rasterized, forKey: key, cost: px * px * 4)
        }
        return rasterized
    }

    /// Returns a cached 16pt @2x single-bitmap NSImage tailored for NSMenu so menu scrolling & XPC stay silky-smooth.
    /// Avoids allocating full 256x256 grid bitmaps when prewarming Dock menu icons (~64x lower RAM).
    func menuIcon(for path: String) -> NSImage {
        let key = path as NSString
        if let cached = menuCache.object(forKey: key) {
            return cached
        }
        let resolvedPath = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        let source: NSImage
        if let existing = cache.object(forKey: key) {
            source = existing
        } else {
            source = NSWorkspace.shared.icon(forFile: resolvedPath)
        }
        let out = Self.rasterize(source: source, size: 16)
        if !Self.isBundleLikelyCopying(at: resolvedPath) {
            menuCache.setObject(out, forKey: key, cost: 32 * 32 * 4)
        }
        return out
    }

    /// Detects `.app` bundles that are still being copied/extracted (Finder 1984 sentinel date,
    /// missing Contents/WrappedBundle, missing Info.plist, or missing main executable) so we never
    /// cache macOS's transient ⊘ prohibited icon during large DMG/archive installs.
    static func isBundleLikelyCopying(at path: String) -> Bool {
        guard path.hasSuffix(".app") else { return false }
        let fm = FileManager.default
        let url = URL(fileURLWithPath: path)
        if let values = try? url.resourceValues(forKeys: [.creationDateKey]),
           let created = values.creationDate {
            let year = Calendar(identifier: .gregorian).component(.year, from: created)
            if year <= 1984 {
                return true
            }
        }
        let contentsURL = url.appendingPathComponent("Contents", isDirectory: true)
        let wrappedURL = url.appendingPathComponent("WrappedBundle", isDirectory: true)
        let hasContents = fm.fileExists(atPath: contentsURL.path)
        let hasWrapped = fm.fileExists(atPath: wrappedURL.path)
        if !hasContents && !hasWrapped {
            return true
        }
        if hasContents {
            let infoURL = contentsURL.appendingPathComponent("Info.plist")
            guard fm.fileExists(atPath: infoURL.path) else { return true }
            if let dict = NSDictionary(contentsOf: infoURL) as? [String: Any],
               let execName = dict["CFBundleExecutable"] as? String,
               !execName.isEmpty {
                let execPath = contentsURL.appendingPathComponent("MacOS").appendingPathComponent(execName).path
                if !fm.fileExists(atPath: execPath) {
                    return true
                }
            }
        }
        return false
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
