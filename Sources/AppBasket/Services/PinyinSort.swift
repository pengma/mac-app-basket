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

    /// Default Page 1 pinned slot identifiers (used only for default layout, never for explicit A-Z / Z-A sort).
    enum DefaultPage1Pin {
        case appStore       // Row 1, slot 0
        case calendar       // Row 1, slot 1
        case clock          // Row 1, slot 2
        case notes          // Row 1, slot 3
        case maps           // Row 1, slot 4
        case calculator     // Row 1, second-to-last (cols - 2)
        case photos         // Row 1, last (cols - 1)
        case phone          // Row 2, slot 0 (cols + 0)
        case mail           // Row 2, slot 1 (cols + 1)
        case safari         // Row 2, slot 2 (cols + 2)
        case utilities      // Row 5, slot 0
        case other          // Row 5, slot 1
        case games          // Row 5, slot 2
        case systemSettings // Page 1, last slot (cap - 1)
    }

    static func defaultPage1Pin(for entry: GridEntry) -> DefaultPage1Pin? {
        switch entry {
        case .folder(let folder):
            let n = folder.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let lower = n.lowercased()
            if n == "实用工具" || lower == "utilities" { return .utilities }
            if n == "其他" || lower == "other" { return .other }
            if n == "游戏" || lower == "games" { return .games }
            return nil
        case .app(let app):
            let bid = app.bundleIdentifier.lowercased()
            let en = app.englishName.lowercased()
            let name = app.name.lowercased()
            if bid == "com.apple.appstore" || en == "app store" || name == "app store" {
                return .appStore
            }
            if bid == "com.apple.ical" || en == "calendar" || name == "日历" {
                return .calendar
            }
            if bid == "com.apple.clock" || en == "clock" || name == "时钟" {
                return .clock
            }
            if bid == "com.apple.notes" || en == "notes" || name == "备忘录" {
                return .notes
            }
            if bid == "com.apple.maps" || en == "maps" || name == "地图" {
                return .maps
            }
            if bid == "com.apple.calculator" || en == "calculator" || name == "计算器" {
                return .calculator
            }
            if bid == "com.apple.photos" || en == "photos" || name == "照片" {
                return .photos
            }
            if bid == "com.apple.phone" || bid == "com.apple.mobilephone" || en == "phone" || name == "电话" {
                return .phone
            }
            if bid == "com.apple.mail" || en == "mail" || name == "邮件" {
                return .mail
            }
            if bid == "com.apple.safari" || en == "safari" || name == "safari" || name == "safari 浏览器" || name == "safari浏览器" {
                return .safari
            }
            if bid == "com.apple.systempreferences" || en == "system settings" || en == "system preferences" || name == "系统设置" || name == "系统偏好设置" {
                return .systemSettings
            }
            return nil
        }
    }

    static func isSystemSettings(_ entry: GridEntry) -> Bool {
        defaultPage1Pin(for: entry) == .systemSettings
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
