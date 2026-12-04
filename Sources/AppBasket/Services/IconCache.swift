import AppKit

final class IconCache {
    static let shared = IconCache()
    private let cache = NSCache<NSString, NSImage>()

    private init() {
        cache.countLimit = 220
    }

    func icon(for path: String, size: CGFloat = 128) -> NSImage {
        let key = path as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }
        // Resolve symlinks (e.g. macOS Cryptex Safari.app) so macOS does not draw an alias arrow badge
        let resolvedPath = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        let img = NSWorkspace.shared.icon(forFile: resolvedPath)
        img.size = NSSize(width: size, height: size)
        cache.setObject(img, forKey: key)
        return img
    }

    func clear() {
        cache.removeAllObjects()
    }
}
