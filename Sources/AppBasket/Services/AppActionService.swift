import Foundation
import AppKit

enum UninstallError: Error {
    case systemAppProtected
    case permissionDenied
    case failed(String)
}

enum AppActionService {
    /// Returns true if the app is a user-installed app that can be moved to Trash.
    static func isUninstallable(_ app: AppItem) -> Bool {
        let path = app.bundlePath
        if path.hasPrefix("/System/") || path.hasPrefix("/usr/") {
            return false
        }
        // Protect Safari & core Apple system apps if somehow symlinked
        if app.bundleIdentifier == "com.apple.Safari" {
            return false
        }
        return FileManager.default.fileExists(atPath: path)
    }

    /// Checks whether the app is currently pinned in the Dock.
    static func isInDock(_ app: AppItem) -> Bool {
        guard let dockDefaults = UserDefaults(suiteName: "com.apple.dock"),
              let persistentApps = dockDefaults.array(forKey: "persistent-apps") as? [[String: Any]] else {
            return false
        }
        let targetURL = URL(fileURLWithPath: app.bundlePath).standardizedFileURL.path
        for item in persistentApps {
            if let tileData = item["tile-data"] as? [String: Any],
               let fileData = tileData["file-data"] as? [String: Any],
               let urlString = fileData["_CFURLString"] as? String,
               let url = URL(string: urlString) {
                let normalized = url.standardizedFileURL.path
                if normalized == targetURL || normalized == targetURL + "/" {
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
            try? proc.run()
            proc.waitUntilExit()

            let killProc = Process()
            killProc.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
            killProc.arguments = ["Dock"]
            try? killProc.run()
        }
    }

    /// Opens Finder's native "Get Info" inspector window for the app.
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
        if let appleScript = NSAppleScript(source: scriptSource) {
            var errorInfo: NSDictionary?
            appleScript.executeAndReturnError(&errorInfo)
        }
    }

    /// Moves a user-installed app bundle to the Trash.
    static func uninstallApp(_ app: AppItem) -> Result<Void, UninstallError> {
        guard isUninstallable(app) else {
            return .failure(.systemAppProtected)
        }

        // Terminate running instances of this app gracefully if running
        if !app.bundleIdentifier.isEmpty {
            let running = NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleIdentifier)
            for instance in running {
                instance.terminate()
            }
        }

        let url = URL(fileURLWithPath: app.bundlePath)
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            return .success(())
        } catch let error as NSError {
            // Check POSIX EACCES (13), EPERM (1), Cocoa NSFileWriteNoPermissionError (513)
            let isPermError =
                (error.domain == NSCocoaErrorDomain && (error.code == NSFileWriteNoPermissionError || error.code == NSFileReadNoPermissionError || error.code == 513 || error.code == 642))
                || (error.domain == NSPOSIXErrorDomain && (error.code == Int(EACCES) || error.code == Int(EPERM)))
                || (error.underlyingErrors.contains {
                    let ns = $0 as NSError
                    return (ns.domain == NSPOSIXErrorDomain && (ns.code == Int(EACCES) || ns.code == Int(EPERM)))
                        || (ns.domain == NSCocoaErrorDomain && ns.code == NSFileWriteNoPermissionError)
                })
            if isPermError {
                return .failure(.permissionDenied)
            }
            return .failure(.failed(error.localizedDescription))
        }
    }
}
