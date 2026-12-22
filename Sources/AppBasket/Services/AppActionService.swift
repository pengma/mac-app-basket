import Foundation
import AppKit

enum UninstallError: Error {
    case systemAppProtected
    case permissionDenied
    case userCancelled
    case failed(String)
}

enum UninstallFileCategory: String, CaseIterable, Identifiable {
    case appBundle
    case support
    case cache

    var id: String { rawValue }

    var title: String {
        switch self {
        case .appBundle: return L10n.uninstallCatApp
        case .support: return L10n.uninstallCatSupport
        case .cache: return L10n.uninstallCatCache
        }
    }
}

struct UninstallCandidateItem: Identifiable, Hashable {
    var id: String { url.path }
    let url: URL
    let name: String
    let displayPath: String
    let sizeBytes: Int64
    let category: UninstallFileCategory
}

enum AppActionService {
    /// Returns true if the app is a user-installed app that can be moved to Trash.
    /// Pure in-memory check (avoids synchronous stat() syscalls per tile during SwiftUI layout);
    /// `uninstallItems` validates on-disk existence before trashing.
    static func isUninstallable(_ app: AppItem) -> Bool {
        let path = app.bundlePath
        if path.hasPrefix("/System/") || path.hasPrefix("/usr/") {
            return false
        }
        if app.bundleIdentifier == "com.apple.Safari"
            || app.bundleIdentifier == Bundle.main.bundleIdentifier
            || app.bundleIdentifier == "com.appbasket.app" {
            return false
        }
        return !path.isEmpty
    }

    /// Scans the app bundle plus related Support Files and Caches for thorough clean uninstallation.
    static func scanRelatedFiles(for app: AppItem) -> [UninstallCandidateItem] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        var results: [UninstallCandidateItem] = []
        var seenPaths = Set<String>()

        func abbreviate(_ path: String) -> String {
            if path.hasPrefix(home) {
                return "~" + path.dropFirst(home.count)
            }
            return path
        }

        func addItem(at path: String, category: UninstallFileCategory) {
            let std = URL(fileURLWithPath: path).standardizedFileURL
            guard !seenPaths.contains(std.path), fm.fileExists(atPath: std.path) else { return }
            seenPaths.insert(std.path)
            let size = computeDiskSize(of: std)
            results.append(UninstallCandidateItem(
                url: std,
                name: std.lastPathComponent,
                displayPath: abbreviate(std.path),
                sizeBytes: size,
                category: category
            ))
        }

        // 1. Main .app bundle
        addItem(at: app.bundlePath, category: .appBundle)

        // Build safe matching tokens (bundle ID + exact app name if >= 4 chars)
        let bundleID = app.bundleIdentifier.lowercased()
        let rawName = app.englishName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let compactName = rawName.replacingOccurrences(of: " ", with: "")
        let bundleLast = bundleID.split(separator: ".").last.map(String.init) ?? ""

        // Generic / shared names that must NEVER match loosely by name or last bundle component
        let blockedGenericTokens: Set<String> = [
            "apple", "icloud", "cloudkit", "webkit", "safari", "finder", "system", "macos",
            "darwin", "spotlight", "dock", "keychain", "preferences", "shared", "default",
            "helper", "client", "desktop", "player", "reader", "studio", "manager", "launcher",
            "assistant", "service", "viewer", "editor", "browser", "updater", "installer",
            "driver", "plugin", "extension", "widget", "daemon", "agent", "utility", "utilities",
            "tools", "toolbox", "center", "control", "monitor", "cleaner", "search",
            "music", "video", "audio", "photo", "photos", "notes", "mail", "calendar",
            "contacts", "messages", "books", "podcasts", "weather", "stocks", "clock",
            "files", "drive", "cloud", "google", "microsoft", "adobe", "tencent", "bytedance",
            "alibaba", "baidu", "amazon", "meta"
        ]

        let allowRawName = rawName.count >= 4 && !blockedGenericTokens.contains(rawName)
        let allowCompactName = compactName.count >= 5 && !blockedGenericTokens.contains(compactName)
        let allowBundleLast = bundleLast.count >= 6 && !blockedGenericTokens.contains(bundleLast)

        func matchesApp(_ entryName: String) -> Bool {
            let lower = entryName.lowercased()
            // Never match Apple / macOS system entries when uninstalling a third-party app
            if !bundleID.hasPrefix("com.apple.") {
                if lower.hasPrefix("com.apple.") || lower.hasPrefix("group.com.apple.") || lower.hasPrefix("system.") {
                    return false
                }
            }
            if !bundleID.isEmpty && (
                lower == bundleID
                || lower.hasPrefix(bundleID + ".")
                || lower.hasPrefix(bundleID + "-")
                || lower.hasSuffix("." + bundleID)
            ) {
                return true
            }
            if allowRawName && (lower == rawName || lower == rawName + ".plist") {
                return true
            }
            if allowCompactName && (lower == compactName || lower == compactName + ".plist") {
                return true
            }
            if allowBundleLast && lower == bundleLast {
                return true
            }
            return false
        }

        // 2. Support files directories
        let supportDirs = [
            "\(home)/Library/Application Support",
            "\(home)/Library/Containers",
            "\(home)/Library/Group Containers",
            "\(home)/Library/Preferences",
            "\(home)/Library/Saved Application State",
            "\(home)/Library/Logs",
            "\(home)/Library/WebKit",
            "\(home)/Library/HTTPStorages",
            "\(home)/Library/Application Scripts",
            "\(home)/Library/LaunchAgents"
        ]

        for dir in supportDirs {
            guard let items = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for item in items where matchesApp(item) {
                addItem(at: (dir as NSString).appendingPathComponent(item), category: .support)
            }
        }

        // 3. Cache directories
        var cacheDirs = [
            "\(home)/Library/Caches"
        ]
        // Also check user's /var/folders/.../C/ cache directory
        let tempDir = NSTemporaryDirectory()
        let varParent = ((tempDir as NSString).deletingLastPathComponent as NSString)
        let varCaches = varParent.appendingPathComponent("C")
        if fm.fileExists(atPath: varCaches) {
            cacheDirs.append(varCaches)
        }

        for dir in cacheDirs {
            guard let items = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for item in items where matchesApp(item) {
                addItem(at: (dir as NSString).appendingPathComponent(item), category: .cache)
            }
        }

        return results
    }

    static func computeDiskSize(of url: URL) -> Int64 {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }
        if !isDir.boolValue {
            let vals = try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileSizeKey])
            return Int64(vals?.totalFileAllocatedSize ?? vals?.fileSize ?? 0)
        }
        var total: Int64 = 0
        if let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) {
            for case let fileURL as URL in enumerator {
                if let vals = try? fileURL.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileSizeKey, .isRegularFileKey]),
                   vals.isRegularFile == true {
                    total += Int64(vals.totalFileAllocatedSize ?? vals.fileSize ?? 0)
                }
            }
        }
        return total
    }

    private static let byteFormatterLock = NSLock()
    private static let byteFormatter: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.allowedUnits = [.useKB, .useMB, .useGB]
        f.countStyle = .file
        return f
    }()

    static func formatBytes(_ bytes: Int64) -> String {
        byteFormatterLock.lock()
        defer { byteFormatterLock.unlock() }
        return byteFormatter.string(fromByteCount: bytes)
    }

    private static func normalizedDockPath(from urlString: String) -> String? {
        if urlString.hasPrefix("file://") {
            return URL(string: urlString)?.standardizedFileURL.path
        }
        return URL(fileURLWithPath: urlString).standardizedFileURL.path
    }

    /// Checks whether the app is currently pinned in the Dock.
    static func isInDock(_ app: AppItem) -> Bool {
        guard let dockDefaults = UserDefaults(suiteName: "com.apple.dock"),
              let persistentApps = dockDefaults.array(forKey: "persistent-apps") as? [[String: Any]] else {
            return false
        }
        let targetPath = URL(fileURLWithPath: app.bundlePath).standardizedFileURL.path
        for item in persistentApps {
            if let tileData = item["tile-data"] as? [String: Any],
               let fileData = tileData["file-data"] as? [String: Any],
               let urlString = fileData["_CFURLString"] as? String,
               let normalized = normalizedDockPath(from: urlString) {
                if normalized == targetPath || normalized == targetPath + "/" {
                    return true
                }
            }
        }
        return false
    }

    /// Adds the app to macOS Dock and restarts Dock so it appears immediately.
    static func addToDock(_ app: AppItem) {
        guard !isInDock(app) else { return }
        let escapedPath = app.bundlePath
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")

        let dictEntry = """
        <dict><key>tile-data</key><dict><key>file-data</key><dict><key>_CFURLString</key><string>\(escapedPath)</string><key>_CFURLStringType</key><integer>0</integer></dict></dict></dict>
        """

        DispatchQueue.global(qos: .userInitiated).async {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
            proc.arguments = ["write", "com.apple.dock", "persistent-apps", "-array-add", dictEntry]
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = FileHandle.nullDevice
            try? proc.run()
            proc.waitUntilExit()

            let killProc = Process()
            killProc.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
            killProc.arguments = ["Dock"]
            killProc.standardOutput = FileHandle.nullDevice
            killProc.standardError = FileHandle.nullDevice
            try? killProc.run()
            killProc.waitUntilExit()
        }
    }

    /// Removes ONLY App Basket's own pinned Dock tile (if present) when the app bundle is trashed,
    /// without altering any other Dock items or macOS system settings.
    static func removeSelfFromDockIfPinned(bundlePath: String, bundleIdentifier: String?) {
        let dockDomain = "com.apple.dock" as CFString
        guard let rawApps = CFPreferencesCopyAppValue("persistent-apps" as CFString, dockDomain) as? [[String: Any]] else {
            return
        }

        let stdTarget = URL(fileURLWithPath: bundlePath).standardizedFileURL.path
        let targetBundleID = bundleIdentifier?.lowercased() ?? "com.appbasket.app"

        let filtered = rawApps.filter { item in
            guard let tileData = item["tile-data"] as? [String: Any] else { return true }
            if let bid = (tileData["bundle-identifier"] as? String)?.lowercased(), bid == targetBundleID {
                return false
            }
            if let fileData = tileData["file-data"] as? [String: Any],
               let urlString = fileData["_CFURLString"] as? String,
               let normalized = normalizedDockPath(from: urlString) {
                let lastComp = (normalized as NSString).lastPathComponent
                if normalized == stdTarget || normalized == stdTarget + "/" || lastComp == "App Basket.app" {
                    return false
                }
            }
            return true
        }

        guard filtered.count != rawApps.count else { return }

        CFPreferencesSetAppValue("persistent-apps" as CFString, filtered as CFArray, dockDomain)
        CFPreferencesAppSynchronize(dockDomain)

        let killProc = Process()
        killProc.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        killProc.arguments = ["Dock"]
        try? killProc.run()
        killProc.waitUntilExit()
    }

    /// Opens Finder's native "Get Info" inspector window for the app off the main thread.
    static func showGetInfo(_ app: AppItem) {
        let escapedPath = app.bundlePath
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let scriptSource = """
        tell application "Finder"
            activate
            open information window of (POSIX file "\(escapedPath)" as alias)
        end tell
        """
        DispatchQueue.global(qos: .userInitiated).async {
            if let appleScript = NSAppleScript(source: scriptSource) {
                var errorInfo: NSDictionary?
                appleScript.executeAndReturnError(&errorInfo)
            }
        }
    }

    /// Moves a user-installed app bundle and any selected related support/cache files to the Trash.
    /// Uses a 3-stage pipeline:
    /// 1. Direct `FileManager.trashItem` (zero-prompt fast path for user-owned apps)
    /// 2. `NSWorkspace.shared.recycle` (Finder/FileCoordination path)
    /// 3. Native macOS Administrator authentication (`osascript` with administrator privileges)
    ///    for root-owned App Store / `.pkg` apps in `/Applications` or App-Management-protected bundles.
    /// Hard safety allowlist ensuring uninstall can NEVER touch macOS system paths
    /// or arbitrary directories outside the app bundle and per-user app data folders.
    private static func isSafeToTrash(_ url: URL, for app: AppItem) -> Bool {
        let stdPath = url.standardizedFileURL.path
        let protectedSystemPrefixes = ["/System/", "/usr/", "/bin/", "/sbin/", "/private/etc/", "/Library/Apple/"]
        if protectedSystemPrefixes.contains(where: { stdPath.hasPrefix($0) }) {
            return false
        }
        let appBundleStdPath = URL(fileURLWithPath: app.bundlePath).standardizedFileURL.path
        if stdPath == appBundleStdPath {
            return true
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let allowedParents: [String] = [
            "\(home)/Library/Application Support",
            "\(home)/Library/Containers",
            "\(home)/Library/Group Containers",
            "\(home)/Library/Preferences",
            "\(home)/Library/Saved Application State",
            "\(home)/Library/Logs",
            "\(home)/Library/WebKit",
            "\(home)/Library/HTTPStorages",
            "\(home)/Library/Application Scripts",
            "\(home)/Library/LaunchAgents",
            "\(home)/Library/Caches",
            ((NSTemporaryDirectory() as NSString).deletingLastPathComponent as NSString).appendingPathComponent("C")
        ]
        let parent = (stdPath as NSString).deletingLastPathComponent
        let nameLower = (stdPath as NSString).lastPathComponent.lowercased()
        guard allowedParents.contains(parent) else { return false }
        if !app.bundleIdentifier.lowercased().hasPrefix("com.apple.") {
            if nameLower.hasPrefix("com.apple.") || nameLower.hasPrefix("group.com.apple.") {
                return false
            }
        }
        return true
    }

    static func uninstallItems(_ urls: [URL], app: AppItem) -> Result<Void, UninstallError> {
        guard isUninstallable(app) else {
            return .failure(.systemAppProtected)
        }

        let fm = FileManager.default
        let safeURLs = urls.filter { isSafeToTrash($0, for: app) }
        guard !safeURLs.isEmpty else {
            return .failure(.systemAppProtected)
        }

        if !app.bundleIdentifier.isEmpty {
            let running = NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleIdentifier)
            if !running.isEmpty {
                for instance in running {
                    instance.terminate()
                }
                // Give the app a brief moment to exit and release file handles
                let deadline = Date().addingTimeInterval(0.35)
                while Date() < deadline && running.contains(where: { !$0.isTerminated }) {
                    Thread.sleep(forTimeInterval: 0.05)
                }
            }
        }

        // Stage 1: Direct FileManager.trashItem
        var remainingURLs: [URL] = []
        for url in safeURLs {
            guard fm.fileExists(atPath: url.path) else { continue }
            do {
                try fm.trashItem(at: url, resultingItemURL: nil)
            } catch {
                remainingURLs.append(url)
            }
        }

        // Stage 2: NSWorkspace.recycle (handles Finder file coordination & Trash sound)
        if !remainingURLs.isEmpty {
            let semaphore = DispatchSemaphore(value: 0)
            NSWorkspace.shared.recycle(remainingURLs) { _, _ in
                semaphore.signal()
            }
            _ = semaphore.wait(timeout: .now() + 8.0)
            remainingURLs = remainingURLs.filter { fm.fileExists(atPath: $0.path) }
        }

        // Stage 3: Native macOS Admin auth (Touch ID / password) for root-owned App Store / .pkg apps
        if !remainingURLs.isEmpty {
            let adminResult = moveItemsToTrashWithAdminPrivileges(remainingURLs)
            switch adminResult {
            case .success:
                remainingURLs = remainingURLs.filter { fm.fileExists(atPath: $0.path) }
            case .failure(let err):
                if case .userCancelled = err {
                    return .failure(.userCancelled)
                }
            }
        }

        let appBundleStdPath = URL(fileURLWithPath: app.bundlePath).standardizedFileURL.path
        let requestedMainBundle = urls.contains { $0.standardizedFileURL.path == appBundleStdPath }
        let mainBundleStillExists = requestedMainBundle && fm.fileExists(atPath: app.bundlePath)

        if mainBundleStillExists {
            return .failure(.permissionDenied)
        }
        // If the main app bundle was removed (or wasn't requested and all targets were removed), succeed
        if requestedMainBundle || remainingURLs.isEmpty {
            return .success(())
        }
        return .failure(.permissionDenied)
    }

    private static func shellSingleQuoted(_ s: String) -> String {
        return "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Prompts macOS's native SecurityAgent (Touch ID / Admin password) and moves protected items
    /// safely into the current user's `~/.Trash`.
    private static func moveItemsToTrashWithAdminPrivileges(_ urls: [URL]) -> Result<Void, UninstallError> {
        guard !urls.isEmpty else { return .success(()) }
        let userTrashPath = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".Trash", isDirectory: true).path
        let quotedTrash = shellSingleQuoted(userTrashPath)
        let stamp = Int(Date().timeIntervalSince1970)

        var commands: [String] = ["mkdir -p \(quotedTrash)"]
        for url in urls {
            let src = shellSingleQuoted(url.path)
            let baseName = url.lastPathComponent
            let dst = shellSingleQuoted((userTrashPath as NSString).appendingPathComponent(baseName))
            let ext = url.pathExtension
            let stem = (baseName as NSString).deletingPathExtension
            let fallbackName = ext.isEmpty ? "\(stem) \(stamp)" : "\(stem) \(stamp).\(ext)"
            let dstFallback = shellSingleQuoted((userTrashPath as NSString).appendingPathComponent(fallbackName))
            commands.append("if [ -e \(src) ]; then if [ -e \(dst) ]; then mv -f \(src) \(dstFallback); else mv -f \(src) \(dst); fi; fi")
        }
        let shellScript = commands.joined(separator: "; ")
        let appleScriptEscaped = shellScript
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let osaScript = "do shell script \"\(appleScriptEscaped)\" with administrator privileges"

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        proc.arguments = ["-e", osaScript]
        let errPipe = Pipe()
        proc.standardError = errPipe
        proc.standardOutput = FileHandle.nullDevice

        do {
            try proc.run()
            proc.waitUntilExit()
        } catch {
            return .failure(.failed(error.localizedDescription))
        }

        if proc.terminationStatus == 0 {
            return .success(())
        }
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        let errStr = String(data: errData, encoding: .utf8) ?? ""
        if errStr.contains("-128") || errStr.localizedCaseInsensitiveContains("User canceled") || errStr.contains("用户已取消") {
            return .failure(.userCancelled)
        }
        return .failure(.permissionDenied)
    }

    static func uninstallApp(_ app: AppItem) -> Result<Void, UninstallError> {
        uninstallItems([URL(fileURLWithPath: app.bundlePath)], app: app)
    }
}
