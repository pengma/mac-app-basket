import Foundation
import AppKit

struct AppItem: Identifiable, Codable, Hashable {
    var id: String { bundlePath }
    let name: String
    let englishName: String
    let bundlePath: String
    let bundleIdentifier: String
    var category: String?

    func matches(_ query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty { return true }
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
        case .none: return "关闭快捷键"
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
        case .spacious: return "宽松 (6 × 4)"
        case .classic: return "经典 (7 × 5)"
        case .compact: return "紧凑 (8 × 5)"
        }
    }
}

struct PinchPadConfig: Codable, Equatable {
    var enableTrackpadPinch: Bool = true
    var pinchSensitivity: Double = 0.72 // 0.3 (less sensitive) ... 1.0 (very sensitive)
    var shortcutOption: ShortcutOption = .optionSpace
    var gridDensity: GridDensity = .classic
    var showDockIcon: Bool = true
}
