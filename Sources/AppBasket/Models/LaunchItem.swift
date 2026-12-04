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
        case .optionSpace: return "Option (⌥) + Space"
        case .f4: return "F4"
        case .commandShiftL: return "Command (⌘) + Shift + L"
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

struct PinchPadConfig: Codable, Equatable {
    var enableTrackpadPinch: Bool = true
    var pinchSensitivity: Double = 0.72
    var shortcutOption: ShortcutOption = .optionSpace
    var gridDensity: GridDensity = .classic
    var showDockIcon: Bool = true
    var hiddenBundlePaths: Set<String> = []
    var customNames: [String: String] = [:]
    var hasShownPermissionGuide: Bool = false

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enableTrackpadPinch = try c.decodeIfPresent(Bool.self, forKey: .enableTrackpadPinch) ?? true
        pinchSensitivity = try c.decodeIfPresent(Double.self, forKey: .pinchSensitivity) ?? 0.72
        shortcutOption = try c.decodeIfPresent(ShortcutOption.self, forKey: .shortcutOption) ?? .optionSpace
        gridDensity = try c.decodeIfPresent(GridDensity.self, forKey: .gridDensity) ?? .classic
        showDockIcon = try c.decodeIfPresent(Bool.self, forKey: .showDockIcon) ?? true
        hiddenBundlePaths = try c.decodeIfPresent(Set<String>.self, forKey: .hiddenBundlePaths) ?? []
        customNames = try c.decodeIfPresent([String: String].self, forKey: .customNames) ?? [:]
        hasShownPermissionGuide = try c.decodeIfPresent(Bool.self, forKey: .hasShownPermissionGuide) ?? false
    }
}
