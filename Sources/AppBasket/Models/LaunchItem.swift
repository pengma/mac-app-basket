import Foundation
import AppKit

struct AppItem: Identifiable, Codable, Hashable {
    var id: String { bundlePath }
    let name: String
    let englishName: String
    let bundlePath: String
    let bundleIdentifier: String
    var category: String?

    func matches(_ query: String, customName: String? = nil) -> Bool {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty { return true }
        if let customName, customName.lowercased().contains(q) {
            return true
        }
        return name.lowercased().contains(q)
            || englishName.lowercased().contains(q)
            || bundleIdentifier.lowercased().contains(q)
            || (bundlePath as NSString).lastPathComponent.lowercased().contains(q)
    }
}

struct FolderItem: Identifiable, Codable, Hashable {
    let id: UUID
    var name: String
    var apps: [AppItem]

    init(id: UUID = UUID(), name: String, apps: [AppItem]) {
        self.id = id
        self.name = name
        self.apps = apps
    }
}

enum GridEntry: Identifiable, Codable, Hashable {
    case app(AppItem)
    case folder(FolderItem)

    var id: String {
        switch self {
        case .app(let app): return "app:\(app.bundlePath)"
        case .folder(let folder): return "folder:\(folder.id.uuidString)"
        }
    }

    var displayName: String {
        switch self {
        case .app(let app): return app.name
        case .folder(let folder): return folder.name
        }
    }
}

enum ShortcutOption: String, Codable, CaseIterable, Identifiable {
    case optionSpace = "option_space"
    case f4 = "f4"
    case commandShiftL = "cmd_shift_l"
    case none = "none"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .optionSpace: return "⌥ Space"
        case .f4: return "F4"
        case .commandShiftL: return "⌘ ⇧ L"
        case .none: return L10n.shortcutNone
        }
    }
}

enum GridDensity: String, Codable, CaseIterable, Identifiable {
    case spacious = "spacious"   // 6 x 4
    case classic = "classic"     // 7 x 5
    case compact = "compact"     // 8 x 5

    var id: String { rawValue }

    var columns: Int {
        switch self {
        case .spacious: return 6
        case .classic: return 7
        case .compact: return 8
        }
    }

    var rows: Int {
        switch self {
        case .spacious: return 4
        case .classic: return 5
        case .compact: return 5
        }
    }

    var pageCapacity: Int { columns * rows }

    var title: String {
        switch self {
        case .spacious: return L10n.densitySpacious
        case .classic: return L10n.densityClassic
        case .compact: return L10n.densityCompact
        }
    }
}

enum SortOption: String, Codable, CaseIterable, Identifiable {
    case custom
    case nameAsc
    case nameDesc
    case dateAddedDesc
    case dateAddedAsc
    case lastUsedDesc
    case lastUsedAsc
    case mostUsedDesc
    case mostUsedAsc

    var id: String { rawValue }

    var shortTitle: String {
        switch self {
        case .custom: return L10n.sortCustom
        case .nameAsc: return L10n.sortNameAsc
        case .nameDesc: return L10n.sortNameDesc
        case .dateAddedDesc: return "\(L10n.sortDateAdded) · \(L10n.sortDateNewest)"
        case .dateAddedAsc: return "\(L10n.sortDateAdded) · \(L10n.sortDateOldest)"
        case .lastUsedDesc: return "\(L10n.sortLastUsed) · \(L10n.sortLastUsedRecent)"
        case .lastUsedAsc: return "\(L10n.sortLastUsed) · \(L10n.sortLastUsedOldest)"
        case .mostUsedDesc: return "\(L10n.sortMostUsed) · \(L10n.sortMostUsedHigh)"
        case .mostUsedAsc: return "\(L10n.sortMostUsed) · \(L10n.sortMostUsedLow)"
        }
    }
}

enum DisplayMode: String, Codable, CaseIterable, Identifiable {
    case fullscreen
    case window

    var id: String { rawValue }

    var title: String {
        switch self {
        case .fullscreen: return L10n.displayFullscreen
        case .window: return L10n.displayWindow
        }
    }
}

enum BrowseStyle: String, Codable, CaseIterable, Identifiable {
    case paged
    case scroll

    var id: String { rawValue }

    var title: String {
        switch self {
        case .paged: return L10n.browsePaged
        case .scroll: return L10n.browseScroll
        }
    }
}

enum HotCornerOption: String, Codable, CaseIterable, Identifiable {
    case off
    case topLeft
    case topRight
    case bottomLeft
    case bottomRight

    var id: String { rawValue }

    var title: String {
        switch self {
        case .off: return L10n.cornerOff
        case .topLeft: return L10n.cornerTopLeft
        case .topRight: return L10n.cornerTopRight
        case .bottomLeft: return L10n.cornerBottomLeft
        case .bottomRight: return L10n.cornerBottomRight
        }
    }
}

enum MenuBarIconStyle: String, Codable, CaseIterable, Identifiable {
    case grid
    case basket
    case hidden

    var id: String { rawValue }

    var title: String {
        switch self {
        case .grid: return L10n.menuBarGrid
        case .basket: return L10n.menuBarBasket
        case .hidden: return L10n.menuBarHidden
        }
    }

    var symbolName: String {
        switch self {
        case .grid: return "square.grid.3x3.fill"
        case .basket: return "basket.fill"
        case .hidden: return ""
        }
    }
}

enum DockMenuMode: String, Codable, CaseIterable, Identifiable {
    case allApps
    case systemDefault

    var id: String { rawValue }

    var title: String {
        switch self {
        case .allApps: return L10n.dockMenuAllApps
        case .systemDefault: return L10n.dockMenuSystemDefault
        }
    }
}

enum TrackpadGestureMode: String, Codable, CaseIterable, Identifiable {
    case off
    case fourOrFiveFingerPinch
    case threeFingerPinch
    case fiveFingerPinch

    var id: String { rawValue }

    var title: String {
        switch self {
        case .off: return L10n.trackpadOff
        case .fourOrFiveFingerPinch: return L10n.trackpadFourOrFive
        case .threeFingerPinch: return L10n.trackpadThree
        case .fiveFingerPinch: return L10n.trackpadFive
        }
    }

    var subtitle: String? {
        switch self {
        case .fourOrFiveFingerPinch: return L10n.trackpadSystemDefault
        default: return nil
        }
    }
}

struct PinchPadConfig: Codable, Equatable {
    var enableTrackpadPinch: Bool = true
    var trackpadGestureMode: TrackpadGestureMode = .fourOrFiveFingerPinch
    var pinchSensitivity: Double = 0.72
    var shortcutOption: ShortcutOption = .optionSpace
    var gridDensity: GridDensity = .classic
    var showDockIcon: Bool = true
    var hiddenBundlePaths: Set<String> = []
    var customNames: [String: String] = [:]
    var hasShownPermissionGuide: Bool = false
    var hasInitializedLaunchAtLogin: Bool = false
    var hasMigratedDefaultFolders: Bool = false
    var defaultFoldersVersion: Int = 0

    // LaunchOS-parity options (100% free)
    var sortOption: SortOption = .custom
    var displayMode: DisplayMode = .fullscreen
    var browseStyle: BrowseStyle = .paged
    var hotCorner: HotCornerOption = .off
    var menuBarIconStyle: MenuBarIconStyle = .grid
    var dockMenuMode: DockMenuMode = .allApps
    var lastPage: Int = 0
    var launchCounts: [String: Int] = [:]
    var lastLaunchedAt: [String: TimeInterval] = [:]

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let legacyEnabled = try c.decodeIfPresent(Bool.self, forKey: .enableTrackpadPinch) ?? true
        if let decodedMode = try c.decodeIfPresent(TrackpadGestureMode.self, forKey: .trackpadGestureMode) {
            trackpadGestureMode = decodedMode
            enableTrackpadPinch = (decodedMode != .off)
        } else {
            enableTrackpadPinch = legacyEnabled
            trackpadGestureMode = legacyEnabled ? .fourOrFiveFingerPinch : .off
        }
        pinchSensitivity = try c.decodeIfPresent(Double.self, forKey: .pinchSensitivity) ?? 0.72
        shortcutOption = try c.decodeIfPresent(ShortcutOption.self, forKey: .shortcutOption) ?? .optionSpace
        gridDensity = try c.decodeIfPresent(GridDensity.self, forKey: .gridDensity) ?? .classic
        showDockIcon = try c.decodeIfPresent(Bool.self, forKey: .showDockIcon) ?? true
        hiddenBundlePaths = try c.decodeIfPresent(Set<String>.self, forKey: .hiddenBundlePaths) ?? []
        customNames = try c.decodeIfPresent([String: String].self, forKey: .customNames) ?? [:]
        hasShownPermissionGuide = try c.decodeIfPresent(Bool.self, forKey: .hasShownPermissionGuide) ?? false
        hasInitializedLaunchAtLogin = try c.decodeIfPresent(Bool.self, forKey: .hasInitializedLaunchAtLogin) ?? false
        hasMigratedDefaultFolders = try c.decodeIfPresent(Bool.self, forKey: .hasMigratedDefaultFolders) ?? false
        defaultFoldersVersion = try c.decodeIfPresent(Int.self, forKey: .defaultFoldersVersion) ?? 0

        sortOption = try c.decodeIfPresent(SortOption.self, forKey: .sortOption) ?? .custom
        displayMode = try c.decodeIfPresent(DisplayMode.self, forKey: .displayMode) ?? .fullscreen
        browseStyle = try c.decodeIfPresent(BrowseStyle.self, forKey: .browseStyle) ?? .paged
        hotCorner = try c.decodeIfPresent(HotCornerOption.self, forKey: .hotCorner) ?? .off
        menuBarIconStyle = try c.decodeIfPresent(MenuBarIconStyle.self, forKey: .menuBarIconStyle) ?? .grid
        dockMenuMode = try c.decodeIfPresent(DockMenuMode.self, forKey: .dockMenuMode) ?? .allApps
        lastPage = try c.decodeIfPresent(Int.self, forKey: .lastPage) ?? 0
        launchCounts = try c.decodeIfPresent([String: Int].self, forKey: .launchCounts) ?? [:]
        lastLaunchedAt = try c.decodeIfPresent([String: TimeInterval].self, forKey: .lastLaunchedAt) ?? [:]
    }
}
