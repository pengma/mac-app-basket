import Foundation
import AppKit

enum AppScanner {
    private static let excludedBundleIDs: Set<String> = [
        "com.appbasket.app",
        "com.pinchpad.app"
    ]

    static func scanAllApps() -> (mainApps: [AppItem], utilityApps: [AppItem]) {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path

        let primaryDirs = [
            "/System/Applications",
            "/Applications",
            "\(home)/Applications",
            "\(home)/Applications/Chrome Apps.localized",
            "\(home)/Applications/Safari Web Apps"
        ]

        let utilityDirs = [
            "/System/Applications/Utilities",
            "/Applications/Utilities"
        ]

        var seenPaths = Set<String>()
        var seenBundleIDs = Set<String>()

        func collectApps(in directory: String, recursiveDepth: Int = 1) -> [AppItem] {
            var results: [AppItem] = []
            guard fm.fileExists(atPath: directory) else { return results }
            guard let items = try? fm.contentsOfDirectory(atPath: directory) else { return results }

            for item in items {
                if item.hasPrefix(".") { continue }
                let fullPath = (directory as NSString).appendingPathComponent(item)

                if item.hasSuffix(".app") {
                    if let app = makeAppItem(at: fullPath) {
                        if !seenPaths.contains(app.bundlePath) &&
                           (app.bundleIdentifier.isEmpty || !seenBundleIDs.contains(app.bundleIdentifier)) &&
                           !excludedBundleIDs.contains(app.bundleIdentifier) {
                            seenPaths.insert(app.bundlePath)
                            if !app.bundleIdentifier.isEmpty {
                                seenBundleIDs.insert(app.bundleIdentifier)
                            }
                            results.append(app)
                        }
                    }
                } else if recursiveDepth > 0 {
                    var isDir: ObjCBool = false
                    if fm.fileExists(atPath: fullPath, isDirectory: &isDir), isDir.boolValue {
                        // Skip Utilities here if scanning primaryDirs, we handle Utilities separately
                        if fullPath == "/System/Applications/Utilities" || fullPath == "/Applications/Utilities" {
                            continue
                        }
                        results.append(contentsOf: collectApps(in: fullPath, recursiveDepth: recursiveDepth - 1))
                    }
                }
            }
            return results
        }

        var mainApps: [AppItem] = []
        for dir in primaryDirs {
            mainApps.append(contentsOf: collectApps(in: dir, recursiveDepth: 1))
        }

        var utilityApps: [AppItem] = []
        for dir in utilityDirs {
            utilityApps.append(contentsOf: collectApps(in: dir, recursiveDepth: 0))
        }

        // Sort: System/Apple apps or localized alphabetical
        mainApps.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        utilityApps.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

        return (mainApps, utilityApps)
    }

    private static func makeAppItem(at path: String) -> AppItem? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: path) else { return nil }

        let bundle = Bundle(path: path)
        let bundleID = bundle?.bundleIdentifier ?? ""

        // Localized display name (matches Finder & Launchpad)
        var displayName = fm.displayName(atPath: path)
        if displayName.hasSuffix(".app") {
            displayName = String(displayName.dropLast(4))
        }

        let infoDict = bundle?.infoDictionary
        let rawName = (infoDict?["CFBundleDisplayName"] as? String)
            ?? (infoDict?["CFBundleName"] as? String)
            ?? ((path as NSString).lastPathComponent as NSString).deletingPathExtension

        let category = infoDict?["LSApplicationCategoryType"] as? String

        return AppItem(
            name: displayName,
            englishName: rawName,
            bundlePath: path,
            bundleIdentifier: bundleID,
            category: category
        )
    }
}
