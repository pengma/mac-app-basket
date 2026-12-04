import Foundation

/// Unified A–Z comparator that interleaves English names and Chinese names by Pinyin initials (A–Z).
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
        // Convert Chinese (and other non-Latin scripts) to Latin Pinyin without tone diacritics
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
