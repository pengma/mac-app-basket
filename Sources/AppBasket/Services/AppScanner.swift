import Foundation
import AppKit

struct ScannedAppsResult {
    let mainApps: [AppItem]
    let utilityApps: [AppItem]
    let otherApps: [AppItem]
    let gameApps: [AppItem]

    var allApps: [AppItem] {
        mainApps + utilityApps + otherApps + gameApps
    }
}

enum AppScanner {
    private static let excludedBundleIDs: Set<String> = [
        "com.appbasket.app",
        "com.pinchpad.app",
        "com.apple.launchpad.launcher"
    ]

    /// Standard macOS "Utilities" folder bundle identifiers (LaunchOS Fig 1 + Voice Memos).
    private static let utilitiesFolderBundleIDs: Set<String> = [
        "com.apple.VoiceMemos",
        "com.apple.Magnifier",
        "com.apple.DigitalLoupe",
        "com.apple.airport.airportutility",
        "com.apple.grapher",
        "com.apple.ScreenSharing",
        "com.apple.screenshot.launcher",
        "com.apple.printcenter",
        "com.apple.Console",
        "com.apple.DigitalColorMeter",
        "com.apple.VoiceOverUtility",
        "com.apple.ActivityMonitor",
        "com.apple.DiskUtility",
        "com.apple.SystemProfiler",
        "com.apple.Terminal",
        "com.apple.ScriptEditor2",
        "com.apple.ColorSyncUtility",
        "com.apple.BluetoothFileExchange",
        "com.apple.MigrateAssistant",
        "com.apple.audio.AudioMIDISetup"
    ]

    private static let utilitiesFolderNames: Set<String> = [
        "Voice Memos",
        "语音备忘录",
        "Magnifier",
        "放大器",
        "AirPort Utility",
        "Grapher",
        "Screen Sharing",
        "Screenshot",
        "Print Center",
        "Console",
        "Digital Color Meter",
        "VoiceOver Utility",
        "Activity Monitor",
        "Disk Utility",
        "System Information",
        "Terminal",
        "Script Editor",
        "ColorSync Utility",
        "Bluetooth File Exchange",
        "Migration Assistant",
        "Audio MIDI Setup"
    ]

    /// Standard macOS "Other" folder bundle identifiers (matching LaunchOS Fig 2, minus Voice Memos).
    private static let otherFolderBundleIDs: Set<String> = [
        "com.apple.Apps",
        "com.apple.appcenter",
        "com.apple.QuickTimePlayerX",
        "com.apple.Siri.launcher",
        "com.apple.siri.launcher",
        "com.apple.Siri",
        "com.apple.Stickies",
        "com.apple.Image_Capture",
        "com.apple.weather",
        "com.apple.FontBook",
        "com.apple.shortcuts",
        "com.apple.tips",
        "com.apple.podcasts",
        "com.apple.TextEdit",
        "com.apple.backup.launcher",
        "com.apple.stocks",
        "com.apple.Automator",
        "com.apple.Dictionary",
        "com.apple.exposelauncher",
        "com.apple.Preview",
        "com.apple.DVDPlayer"
    ]

    private static let otherFolderNames: Set<String> = [
        "App",
        "Apps",
        "QuickTime Player",
        "Siri",
        "Stickies",
        "Image Capture",
        "Weather",
        "Font Book",
        "Shortcuts",
        "Tips",
        "Podcasts",
        "TextEdit",
        "Time Machine",
        "Stocks",
        "Automator",
        "Dictionary",
        "Mission Control",
        "Preview"
    ]

    private static let gameBundleIDs: Set<String> = [
        "com.apple.Chess",
        "com.apple.Games"
    ]

    static func scanAllApps() -> ScannedAppsResult {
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
        var seenNamesInSystem = Set<String>()

        func collectApps(in directory: String, recursiveDepth: Int = 1) -> [AppItem] {
            var results: [AppItem] = []
            guard fm.fileExists(atPath: directory) else { return results }
            guard let items = try? fm.contentsOfDirectory(atPath: directory) else { return results }

            for item in items {
                if item.hasPrefix(".") { continue }
                let fullPath = (directory as NSString).appendingPathComponent(item)

                if item.hasSuffix(".app") {
                    if let app = makeAppItem(at: fullPath) {
                        let resolvedPath = URL(fileURLWithPath: fullPath).resolvingSymlinksInPath().path
                        let isSystemDupName = fullPath.hasPrefix("/System/") && seenNamesInSystem.contains(app.name)

                        if !seenPaths.contains(app.bundlePath) &&
                           !seenPaths.contains(resolvedPath) &&
                           !isSystemDupName &&
                           (app.bundleIdentifier.isEmpty || !seenBundleIDs.contains(app.bundleIdentifier)) &&
                           !excludedBundleIDs.contains(app.bundleIdentifier) {
                            seenPaths.insert(app.bundlePath)
                            seenPaths.insert(resolvedPath)
                            if fullPath.hasPrefix("/System/") {
                                seenNamesInSystem.insert(app.name)
                            }
                            if !app.bundleIdentifier.isEmpty {
                                seenBundleIDs.insert(app.bundleIdentifier)
                            }
                            results.append(app)
                        }
                    }
                } else if recursiveDepth > 0 {
                    var isDir: ObjCBool = false
                    if fm.fileExists(atPath: fullPath, isDirectory: &isDir), isDir.boolValue {
                        if fullPath == "/System/Applications/Utilities" || fullPath == "/Applications/Utilities" {
                            continue
                        }
                        results.append(contentsOf: collectApps(in: fullPath, recursiveDepth: recursiveDepth - 1))
                    }
                }
            }
            return results
        }

        var rawMain: [AppItem] = []
        for dir in primaryDirs {
            rawMain.append(contentsOf: collectApps(in: dir, recursiveDepth: 1))
        }

        var utilityApps: [AppItem] = []
        for dir in utilityDirs {
            utilityApps.append(contentsOf: collectApps(in: dir, recursiveDepth: 0))
        }

        var mainApps: [AppItem] = []
        var otherApps: [AppItem] = []
        var gameApps: [AppItem] = []

        for app in rawMain {
            let isUtility = utilitiesFolderBundleIDs.contains(app.bundleIdentifier)
                || utilitiesFolderNames.contains(app.englishName)
                || utilitiesFolderNames.contains(app.name)

            let isGame = gameBundleIDs.contains(app.bundleIdentifier)
                || (app.category?.hasPrefix("public.app-category.games") == true)
                || app.englishName == "Chess"
                || app.englishName == "Games"

            let isOther = otherFolderBundleIDs.contains(app.bundleIdentifier)
                || otherFolderNames.contains(app.englishName)

            if isUtility {
                utilityApps.append(app)
            } else if isGame {
                gameApps.append(app)
            } else if isOther {
                otherApps.append(app)
            } else {
                mainApps.append(app)
            }
        }

        mainApps.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        utilityApps.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        otherApps.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        gameApps.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

        return ScannedAppsResult(
            mainApps: mainApps,
            utilityApps: utilityApps,
            otherApps: otherApps,
            gameApps: gameApps
        )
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
