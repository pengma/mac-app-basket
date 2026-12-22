import SwiftUI
import AppKit
import CoreImage
import ImageIO
import AVFoundation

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

/// Resolves the active Space + Display wallpaper from macOS's `com.apple.wallpaper/Store/Index.plist`
/// (using `CGSCopyManagedDisplaySpaces` to identify the exact active Space UUID on Desktop 1, Desktop 2, etc.)
/// and falls back to `NSWorkspace.shared.desktopImageURL(for:)` or live `.hudWindow` behind-window blur
/// for procedural/shader wallpapers.
@MainActor
final class WallpaperCache: ObservableObject {
    static let shared = WallpaperCache()

    @Published private(set) var currentImage: NSImage?
    @Published private(set) var revision: Int = 0

    private struct CacheKey: Equatable {
        let screenUUID: String
        let activeSpaceUUID: String
        let indexPlistModDate: Date?
        let indexPlistSize: Int64?
        let legacyURL: URL?
        let legacyModDate: Date?
        let fillColorRGBA: String?
        let isDarkAppearance: Bool
    }

    private var cachedKey: CacheKey?
    private var inFlightKey: CacheKey?
    private var refreshGeneration: Int = 0
    private var lastScreen: NSScreen?
    private var needsValidation: Bool = true
    private var lastValidatedTime: TimeInterval = 0
    private var pendingRefreshWorkItem: DispatchWorkItem?
    private var pendingValidationWorkItem: DispatchWorkItem?
    private var storeDirWatcher: DispatchSourceFileSystemObject?
    private var storeDirFD: Int32 = -1
    private var pendingReadyCallbacks: [() -> Void] = []
    private nonisolated static let sharedCIContext = CIContext(options: [
        .useSoftwareRenderer: false,
        .cacheIntermediates: false
    ])

    private typealias CGSMainConnFn = @convention(c) () -> UInt32
    private typealias CGSCopySpacesFn = @convention(c) (UInt32) -> Unmanaged<CFArray>?
    private static let cgsSymbols: (mainConn: CGSMainConnFn, copySpaces: CGSCopySpacesFn)? = {
        guard let handle = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_LAZY),
              let f1 = dlsym(handle, "CGSMainConnectionID"),
              let f2 = dlsym(handle, "CGSCopyManagedDisplaySpaces") else {
            return nil
        }
        return (unsafeBitCast(f1, to: CGSMainConnFn.self), unsafeBitCast(f2, to: CGSCopySpacesFn.self))
    }()

    private static var wallpaperStoreDirURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/com.apple.wallpaper/Store", isDirectory: true)
    }

    private static var wallpaperIndexPlistURL: URL {
        wallpaperStoreDirURL.appendingPathComponent("Index.plist", isDirectory: false)
    }

    private init() {
        setupObservers()
        startWallpaperStoreWatcher()
    }

    private func setupObservers() {
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.scheduleRefresh(delay: 0.10)
            }
        }

        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.scheduleRefresh(delay: 0.15)
            }
        }

        let dnc = DistributedNotificationCenter.default()
        for name in ["com.apple.desktop.ready", "AppleInterfaceThemeChangedNotification"] {
            dnc.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    self?.scheduleRefresh(delay: 0.15)
                }
            }
        }
    }

    private func startWallpaperStoreWatcher() {
        let dirPath = Self.wallpaperStoreDirURL.path
        let fd = open(dirPath, O_EVTONLY)
        guard fd >= 0 else { return }
        storeDirFD = fd
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .delete, .attrib, .extend],
            queue: .main
        )
        source.setEventHandler { [weak self] in
            Task { @MainActor in
                self?.scheduleRefresh(delay: 0.15)
            }
        }
        source.setCancelHandler { [fd] in
            close(fd)
        }
        source.resume()
        storeDirWatcher = source
    }

    private func scheduleRefresh(delay: TimeInterval) {
        needsValidation = true
        // Skip background wallpaper disk I/O & GPU blur when Window mode is active
        guard LayoutStore.shared.config.displayMode == .fullscreen else { return }
        pendingRefreshWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                guard let self, LayoutStore.shared.config.displayMode == .fullscreen else { return }
                self.refresh(for: self.lastScreen ?? NSScreen.main ?? NSScreen.screens.first)
            }
        }
        pendingRefreshWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Zero-cost fast path for routine overlay opens: skips synchronous CGSCopyManagedDisplaySpaces IPC
    /// and Index.plist stat() when the cached wallpaper for this screen was recently validated and no
    /// Space/display/theme/wallpaper-store notification invalidated it.
    func refreshIfNeeded(for screen: NSScreen? = NSScreen.main ?? NSScreen.screens.first) {
        guard let screen else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let sameScreen = (lastScreen != nil) && ((lastScreen === screen) || (Self.displayUUID(for: screen) == cachedKey?.screenUUID))
        if !needsValidation && cachedKey != nil && sameScreen && (now - lastValidatedTime) < 60.0 {
            return
        }
        if currentImage != nil && sameScreen {
            // Already have a valid blurred wallpaper for this display: defer validation well past the
            // open animation (500ms) so show() never stalls mid-frame on CGSCopyManagedDisplaySpaces or stat().
            pendingValidationWorkItem?.cancel()
            let work = DispatchWorkItem { [weak self] in
                Task { @MainActor in
                    self?.pendingValidationWorkItem = nil
                    self?.refresh(for: screen)
                }
            }
            pendingValidationWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.50, execute: work)
        } else {
            refresh(for: screen)
        }
    }

    func prewarm(for screen: NSScreen? = NSScreen.main ?? NSScreen.screens.first, onReady: (() -> Void)? = nil) {
        refresh(for: screen, onReady: onReady)
    }

    func refresh(for screen: NSScreen? = NSScreen.main ?? NSScreen.screens.first, onReady: (() -> Void)? = nil) {
        pendingValidationWorkItem?.cancel()
        pendingValidationWorkItem = nil
        guard let screen else {
            onReady?()
            return
        }
        lastScreen = screen

        let indexURL = Self.wallpaperIndexPlistURL
        let hasIndexPlist = FileManager.default.fileExists(atPath: indexURL.path)
        let key = buildCacheKey(for: screen, indexURL: indexURL, hasIndexPlist: hasIndexPlist)
        lastValidatedTime = ProcessInfo.processInfo.systemUptime
        needsValidation = false
        if cachedKey == key {
            onReady?()
            return
        }
        if let onReady {
            pendingReadyCallbacks.append(onReady)
        }
        if inFlightKey == key { return }
        inFlightKey = key
        refreshGeneration &+= 1
        let gen = refreshGeneration

        let screenUUID = key.screenUUID
        let spaceUUID = key.activeSpaceUUID
        let preferDark = key.isDarkAppearance
        let legacyURL = key.legacyURL
        let fillColor = (NSWorkspace.shared.desktopImageOptions(for: screen)?[.fillColor] as? NSColor)?
            .usingColorSpace(.sRGB)

        DispatchQueue.global(qos: .userInitiated).async {
            let baked: NSImage? = autoreleasepool {
                if hasIndexPlist {
                    // On macOS 14–27, NEVER fall back to stale legacy NSWorkspace.desktopImageURL
                    return Self.loadWallpaperFromIndexPlist(
                        at: indexURL,
                        screenUUID: screenUUID,
                        activeSpaceUUID: spaceUUID,
                        preferDarkFrame: preferDark
                    )
                } else if let legacyURL {
                    return Self.decodeAndBakeWallpaper(at: legacyURL, preferDarkFrame: preferDark)
                } else if let fillColor {
                    return Self.bakeColorOrGradientWallpaper([fillColor])
                } else {
                    return nil
                }
            }

            DispatchQueue.main.async {
                let cache = Self.shared
                // Discard stale completions if a newer Space/display refresh was started in the meantime
                guard cache.refreshGeneration == gen else { return }
                cache.inFlightKey = nil
                cache.cachedKey = key
                cache.currentImage = baked
                cache.revision &+= 1
                let callbacks = cache.pendingReadyCallbacks
                cache.pendingReadyCallbacks.removeAll()
                for cb in callbacks {
                    cb()
                }
            }
        }
    }

    private func buildCacheKey(for screen: NSScreen, indexURL: URL, hasIndexPlist: Bool) -> CacheKey {
        let screenUUID = Self.displayUUID(for: screen)
        let activeSpaceUUID = Self.activeSpaceUUID(forDisplayUUID: screenUUID)
        var indexMod: Date? = nil
        var indexSize: Int64? = nil
        if hasIndexPlist,
           let vals = try? indexURL.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]) {
            indexMod = vals.contentModificationDate
            if let sz = vals.fileSize {
                indexSize = Int64(sz)
            }
        }

        let legacyURL = hasIndexPlist ? nil : NSWorkspace.shared.desktopImageURL(for: screen)
        let legacyMod = legacyURL.flatMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
        let fillColorRGBA: String?
        if !hasIndexPlist,
           let color = (NSWorkspace.shared.desktopImageOptions(for: screen)?[.fillColor] as? NSColor)?.usingColorSpace(.sRGB) {
            fillColorRGBA = String(
                format: "%.3f,%.3f,%.3f,%.3f",
                color.redComponent, color.greenComponent, color.blueComponent, color.alphaComponent
            )
        } else {
            fillColorRGBA = nil
        }
        let isDark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua

        return CacheKey(
            screenUUID: screenUUID,
            activeSpaceUUID: activeSpaceUUID,
            indexPlistModDate: indexMod,
            indexPlistSize: indexSize,
            legacyURL: legacyURL,
            legacyModDate: legacyMod,
            fillColorRGBA: fillColorRGBA,
            isDarkAppearance: isDark
        )
    }

    private static func displayUUID(for screen: NSScreen) -> String {
        guard let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return ""
        }
        let displayID = CGDirectDisplayID(num.uint32Value)
        guard let cfUUID = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue(),
              let str = CFUUIDCreateString(nil, cfUUID) as String? else {
            return ""
        }
        return str.uppercased()
    }

    /// Queries WindowServer via `CGSCopyManagedDisplaySpaces` for the exact UUID of the active Space
    /// on the given display (so Desktop 1 and Desktop 2 never cross-contaminate).
    private static func activeSpaceUUID(forDisplayUUID displayUUID: String) -> String {
        guard let syms = cgsSymbols else { return "" }
        let cid = syms.mainConn()
        guard cid != 0, let displays = syms.copySpaces(cid)?.takeRetainedValue() as? [[String: Any]] else {
            return ""
        }

        let target = displays.first { dict in
            guard !displayUUID.isEmpty, let id = dict["Display Identifier"] as? String else { return false }
            return id.uppercased() == displayUUID || id == "Main"
        } ?? displays.first

        if let currentSpace = target?["Current Space"] as? [String: Any],
           let uuid = currentSpace["uuid"] as? String {
            return uuid.uppercased()
        }
        return ""
    }

    // MARK: - macOS 14–27 Wallpaper Store (Index.plist) Parser

    private nonisolated static func loadWallpaperFromIndexPlist(
        at indexURL: URL,
        screenUUID: String,
        activeSpaceUUID: String,
        preferDarkFrame: Bool
    ) -> NSImage? {
        guard let data = try? Data(contentsOf: indexURL),
              let root = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else {
            return nil
        }

        // Only evaluate candidates that belong to the ACTIVE Space (or global AllSpacesAndDisplays/Displays).
        // Note: macOS often stores Desktop 1 under the empty string key "" inside `Spaces`.
        var candidates: [(desktop: [String: Any], lastSet: Date, priority: Int)] = []

        func appendDesktop(from container: Any?, priority: Int) {
            guard let dict = container as? [String: Any] else { return }
            let typeStr = (dict["Type"] as? String)?.lowercased()
            let preferredKeys: [String] = (typeStr == "linked")
                ? ["Linked", "Desktop"]
                : ["Desktop", "Linked"]
            for key in preferredKeys {
                if let entry = dict[key] as? [String: Any] {
                    let lastSet = (entry["LastSet"] as? Date) ?? .distantPast
                    candidates.append((entry, lastSet, priority))
                    return
                }
            }
        }

        func appendDisplayOrDefault(from node: [String: Any], displayPriority: Int, defaultPriority: Int) {
            if let displays = node["Displays"] as? [String: Any], !screenUUID.isEmpty {
                if let exact = displays[screenUUID] {
                    appendDesktop(from: exact, priority: displayPriority)
                } else if let match = displays.first(where: { $0.key.uppercased() == screenUUID })?.value {
                    appendDesktop(from: match, priority: displayPriority)
                }
            }
            appendDesktop(from: node["Default"], priority: defaultPriority)
        }

        if let spaces = root["Spaces"] as? [String: Any] {
            var matchedExactSpace = false
            if !activeSpaceUUID.isEmpty {
                if let exactSpace = (spaces[activeSpaceUUID] ?? spaces.first(where: { $0.key.uppercased() == activeSpaceUUID })?.value) as? [String: Any] {
                    appendDisplayOrDefault(from: exactSpace, displayPriority: 5, defaultPriority: 4)
                    matchedExactSpace = true
                }
            }
            if !matchedExactSpace, let emptyKeySpace = spaces[""] as? [String: Any] {
                appendDisplayOrDefault(from: emptyKeySpace, displayPriority: 5, defaultPriority: 4)
            }
        }

        if let displays = root["Displays"] as? [String: Any], !screenUUID.isEmpty {
            if let exact = displays[screenUUID] {
                appendDesktop(from: exact, priority: 3)
            } else if let match = displays.first(where: { $0.key.uppercased() == screenUUID })?.value {
                appendDesktop(from: match, priority: 3)
            }
        }

        appendDesktop(from: root["AllSpacesAndDisplays"], priority: 2)
        appendDesktop(from: root["SystemDefault"], priority: 1)

        guard let chosen = candidates.max(by: { lhs, rhs in
            if lhs.lastSet != rhs.lastSet {
                return lhs.lastSet < rhs.lastSet
            }
            return lhs.priority < rhs.priority
        }) else {
            return nil
        }

        guard let content = chosen.desktop["Content"] as? [String: Any],
              let choices = content["Choices"] as? [[String: Any]],
              let firstChoice = choices.first else {
            return nil
        }

        let provider = (firstChoice["Provider"] as? String ?? "").lowercased()

        if let files = firstChoice["Files"] as? [[String: Any]] {
            for fileDict in files {
                if let rel = fileDict["relative"] as? String,
                   let fileURL = resolveFileURL(from: rel),
                   let img = decodeMediaFileAndBake(at: fileURL, preferDarkFrame: preferDarkFrame) {
                    return img
                }
            }
        }

        if let configData = firstChoice["Configuration"] as? Data,
           let configObj = try? PropertyListSerialization.propertyList(from: configData, options: [], format: nil) {
            if let fileURL = findFirstFileURL(in: configObj),
               let img = decodeMediaFileAndBake(at: fileURL, preferDarkFrame: preferDarkFrame) {
                return img
            }

            let colors = extractNSColors(from: configObj)
            if !colors.isEmpty {
                return bakeColorOrGradientWallpaper(colors)
            }

            if provider.contains("aerial") || findStringValue(forKey: "assetID", in: configObj) != nil,
               let assetID = findStringValue(forKey: "assetID", in: configObj),
               let aerialURL = findAerialAssetURL(for: assetID),
               let img = decodeMediaFileAndBake(at: aerialURL, preferDarkFrame: preferDarkFrame) {
                return img
            }
        }

        return nil
    }

    private nonisolated static func resolveFileURL(from raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("file://") {
            if let url = URL(string: trimmed), url.isFileURL {
                return url
            }
            if let decoded = trimmed.removingPercentEncoding,
               let url = URL(string: decoded), url.isFileURL {
                return url
            }
        }
        if trimmed.hasPrefix("/") {
            return URL(fileURLWithPath: trimmed)
        }
        if let decoded = trimmed.removingPercentEncoding, decoded.hasPrefix("/") {
            return URL(fileURLWithPath: decoded)
        }
        return nil
    }

    private nonisolated static func findFirstFileURL(in obj: Any) -> URL? {
        if let str = obj as? String {
            if str.hasPrefix("file://") || str.hasPrefix("/System/") || str.hasPrefix("/Library/") || str.hasPrefix("/Users/") {
                if let url = resolveFileURL(from: str), FileManager.default.fileExists(atPath: url.path) {
                    return url
                }
            }
            return nil
        }
        if let nestedData = obj as? Data,
           let nestedPlist = try? PropertyListSerialization.propertyList(from: nestedData, options: [], format: nil) {
            return findFirstFileURL(in: nestedPlist)
        }
        if let dict = obj as? [String: Any] {
            if let rel = dict["relative"] as? String,
               let url = resolveFileURL(from: rel),
               FileManager.default.fileExists(atPath: url.path) {
                return url
            }
            for (_, val) in dict {
                if let found = findFirstFileURL(in: val) {
                    return found
                }
            }
        } else if let arr = obj as? [Any] {
            for item in arr {
                if let found = findFirstFileURL(in: item) {
                    return found
                }
            }
        }
        return nil
    }

    private nonisolated static func findStringValue(forKey targetKey: String, in obj: Any) -> String? {
        if let nestedData = obj as? Data,
           let nestedPlist = try? PropertyListSerialization.propertyList(from: nestedData, options: [], format: nil) {
            return findStringValue(forKey: targetKey, in: nestedPlist)
        }
        if let dict = obj as? [String: Any] {
            if let val = dict[targetKey] as? String, !val.isEmpty {
                return val
            }
            for (_, val) in dict {
                if let found = findStringValue(forKey: targetKey, in: val) {
                    return found
                }
            }
        } else if let arr = obj as? [Any] {
            for item in arr {
                if let found = findStringValue(forKey: targetKey, in: item) {
                    return found
                }
            }
        }
        return nil
    }

    private nonisolated static func extractNSColors(from obj: Any) -> [NSColor] {
        var found: [NSColor] = []
        func walk(_ node: Any) {
            if let nestedData = node as? Data,
               let nestedPlist = try? PropertyListSerialization.propertyList(from: nestedData, options: [], format: nil) {
                walk(nestedPlist)
                return
            }
            if let dict = node as? [String: Any] {
                if let comps = dict["components"] as? [NSNumber], comps.count >= 3 {
                    let r = CGFloat(comps[0].doubleValue)
                    let g = CGFloat(comps[1].doubleValue)
                    let b = CGFloat(comps[2].doubleValue)
                    let a = comps.count >= 4 ? CGFloat(comps[3].doubleValue) : 1.0
                    found.append(NSColor(srgbRed: r, green: g, blue: b, alpha: a))
                    return
                }
                for (_, v) in dict {
                    walk(v)
                }
            } else if let arr = node as? [Any] {
                for item in arr {
                    walk(item)
                }
            }
        }
        walk(obj)
        return found
    }

    private nonisolated static func findAerialAssetURL(for assetID: String) -> URL? {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        let directBases = [
            "/Library/Application Support/com.apple.idleassetsd/Snapshots",
            "\(home)/Library/Application Support/com.apple.idleassetsd/Snapshots",
            "\(home)/Library/Application Support/com.apple.wallpaper/aerials/thumbnails",
            "/Library/Application Support/com.apple.wallpaper/aerials/thumbnails",
            "/Library/Application Support/com.apple.idleassetsd/Customer/4KSDR240FPS",
            "/Library/Application Support/com.apple.idleassetsd/Customer/4KSDR",
            "/Library/Application Support/com.apple.idleassetsd/Customer/4KHDR240FPS",
            "\(home)/Library/Application Support/com.apple.idleassetsd/Customer/4KSDR240FPS",
            "\(home)/Library/Application Support/com.apple.idleassetsd/Customer/4KSDR"
        ]
        let imageExts: Set<String> = ["heic", "jpg", "jpeg", "png"]
        let videoExts: Set<String> = ["mov", "mp4"]
        let orderedExts = ["heic", "jpg", "jpeg", "png", "mov", "mp4"]

        for base in directBases {
            for ext in orderedExts {
                let candidate = "\(base)/\(assetID).\(ext)"
                if fm.fileExists(atPath: candidate) {
                    return URL(fileURLWithPath: candidate)
                }
            }
        }

        let recursiveRoots = [
            "/Library/Application Support/com.apple.idleassetsd",
            "\(home)/Library/Application Support/com.apple.idleassetsd",
            "\(home)/Library/Application Support/com.apple.wallpaper",
            "/Library/Application Support/com.apple.wallpaper",
            "/System/Library/AssetsV2/com_apple_MobileAsset_DesktopPicture"
        ]
        var videoFallback: URL? = nil
        for rootPath in recursiveRoots {
            guard fm.fileExists(atPath: rootPath) else { continue }
            let rootURL = URL(fileURLWithPath: rootPath, isDirectory: true)
            guard let enumerator = fm.enumerator(
                at: rootURL,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            for case let fileURL as URL in enumerator {
                let name = fileURL.lastPathComponent
                guard name.localizedCaseInsensitiveContains(assetID) else { continue }
                let ext = fileURL.pathExtension.lowercased()
                if imageExts.contains(ext) {
                    return fileURL
                }
                if videoFallback == nil && videoExts.contains(ext) {
                    videoFallback = fileURL
                }
            }
        }
        return videoFallback
    }

    private nonisolated static func decodeMediaFileAndBake(at url: URL, preferDarkFrame: Bool) -> NSImage? {
        let ext = url.pathExtension.lowercased()
        if ext == "mov" || ext == "mp4" || ext == "m4v" {
            return decodeVideoFrameAndBake(at: url)
        }
        return decodeAndBakeWallpaper(at: url, preferDarkFrame: preferDarkFrame)
    }

    private nonisolated static func decodeVideoFrameAndBake(at url: URL) -> NSImage? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 560, height: 560)
        let times = [CMTime(seconds: 1.0, preferredTimescale: 600), .zero]
        for time in times {
            if let cgFrame = try? generator.copyCGImage(at: time, actualTime: nil) {
                let size = NSSize(width: cgFrame.width, height: cgFrame.height)
                return bakeBlur(onto: cgFrame, size: size) ?? NSImage(cgImage: cgFrame, size: size)
            }
        }
        return nil
    }

    private nonisolated static func decodeAndBakeWallpaper(at url: URL, preferDarkFrame: Bool) -> NSImage? {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue else {
            return nil
        }

        let cgThumb: CGImage?
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil) {
            let frameCount = CGImageSourceGetCount(source)
            let frameIndex = (preferDarkFrame && frameCount == 2) ? 1 : 0
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 560,
                kCGImageSourceShouldCacheImmediately: false
            ]
            cgThumb = CGImageSourceCreateThumbnailAtIndex(source, frameIndex, options as CFDictionary)
                ?? CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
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

    private nonisolated static func bakeColorOrGradientWallpaper(_ colors: [NSColor]) -> NSImage {
        let size = NSSize(width: 320, height: 200)
        return NSImage(size: size, flipped: false) { rect in
            if colors.count == 1, let c = colors.first {
                c.setFill()
                rect.fill()
            } else if let gradient = NSGradient(colors: colors) {
                gradient.draw(in: rect, angle: -45)
            }
            return true
        }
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
    @ObservedObject private var cache = WallpaperCache.shared

    var body: some View {
        ZStack {
            if let wallpaper = cache.currentImage {
                Image(nsImage: wallpaper)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .scaleEffect(1.04)
                Color.black.opacity(0.28)
            } else {
                VisualEffectView(
                    material: .hudWindow,
                    blendingMode: .behindWindow,
                    state: .active,
                    appearanceName: .vibrantDark
                )
                Color.black.opacity(0.32)
            }
        }
        .animation(.easeInOut(duration: 0.22), value: cache.revision)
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
