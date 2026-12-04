import Foundation

/// Unified A–Z comparator that interleaves English names and Chinese names by Pinyin initials (A–Z),
/// while pinning App Store, Calendar, and Clock first, and System Settings always last.
enum PinyinSort {
    private static let lock = NSLock()
    private static var keyCache: [String: String] = [:]

    static func sortKey(for name: String) -> String {
        lock.lock()
        if let cached = keyCache[name] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let mutable = NSMutableString(string: trimmed) as CFMutableString
        CFStringTransform(mutable, nil, kCFStringTransformToLatin, false)
        CFStringTransform(mutable, nil, kCFStringTransformStripCombiningMarks, false)
        let latin = (mutable as String)
            .lowercased()
            .replacingOccurrences(of: " ", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let key = latin.isEmpty ? trimmed.lowercased() : latin

        lock.lock()
        keyCache[name] = key
        lock.unlock()
        return key
    }

    /// Priority rank for grid entries:
    /// 0: App Store, 1: 日历/Calendar, 2: 时钟/Clock, 3: normal A-Z entries, 4: 系统设置/System Settings.
    static func priorityRank(for entry: GridEntry) -> Int {
        switch entry {
        case .folder:
            return 3
        case .app(let app):
            return priorityRank(for: app)
        }
    }

    /// Identifies the 3 folders pinned to the start of Row 5 on Page 1:
    /// 0: 实用工具 (Utilities), 1: 其他 (Other), 2: 游戏 (Games).
    static func pinnedRow5FolderRank(for entry: GridEntry) -> Int? {
        guard case .folder(let folder) = entry else { return nil }
        let n = folder.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = n.lowercased()
        if n == "实用工具" || lower == "utilities" { return 0 }
        if n == "其他" || lower == "other" { return 1 }
        if n == "游戏" || lower == "games" { return 2 }
        return nil
    }

    static func isSystemSettings(_ entry: GridEntry) -> Bool {
        priorityRank(for: entry) == 4
    }

    static func priorityRank(for app: AppItem) -> Int {
        let bid = app.bundleIdentifier.lowercased()
        let en = app.englishName.lowercased()
        let name = app.name.lowercased()

        if bid == "com.apple.appstore" || en == "app store" || name == "app store" {
            return 0
        }
        if bid == "com.apple.ical" || en == "calendar" || name == "日历" {
            return 1
        }
        if bid == "com.apple.clock" || en == "clock" || name == "时钟" {
            return 2
        }
        if bid == "com.apple.systempreferences" || en == "system settings" || en == "system preferences" || name == "系统设置" || name == "系统偏好设置" {
            return 4
        }
        return 3
    }

    static func isEntryAscending(_ lhs: GridEntry, _ rhs: GridEntry, nameOf: (GridEntry) -> String) -> Bool {
        let r0 = priorityRank(for: lhs)
        let r1 = priorityRank(for: rhs)
        if r0 != r1 {
            return r0 < r1
        }
        return isAscending(nameOf(lhs), nameOf(rhs))
    }

    static func isAscending(_ lhs: String, _ rhs: String) -> Bool {
        let k0 = sortKey(for: lhs)
        let k1 = sortKey(for: rhs)
        let cmp = k0.localizedStandardCompare(k1)
        if cmp != .orderedSame {
            return cmp == .orderedAscending
        }
        return lhs.localizedStandardCompare(rhs) == .orderedAscending
    }

    static func isDescending(_ lhs: String, _ rhs: String) -> Bool {
        let k0 = sortKey(for: lhs)
        let k1 = sortKey(for: rhs)
        let cmp = k0.localizedStandardCompare(k1)
        if cmp != .orderedSame {
            return cmp == .orderedDescending
        }
        return lhs.localizedStandardCompare(rhs) == .orderedDescending
    }
}
