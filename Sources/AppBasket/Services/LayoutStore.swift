import Foundation
import Combine

@MainActor
final class LayoutStore: ObservableObject {
    static let shared = LayoutStore()

    @Published var pages: [[GridEntry]] = []
    @Published var config: PinchPadConfig = PinchPadConfig() {
        didSet {
            saveConfig()
            if oldValue.gridDensity != config.gridDensity {
                rebalancePages()
            }
        }
    }

    private var allScannedByPath: [String: AppItem] = [:]
    private var addedDateCache: [String: TimeInterval] = [:]
    private var accessDateCache: [String: TimeInterval] = [:]
    let appSupportDir: URL
    private let layoutFileURL: URL
    private let configFileURL: URL

    private init() {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        appSupportDir = base.appendingPathComponent("AppBasket", isDirectory: true)
        try? fm.createDirectory(at: appSupportDir, withIntermediateDirectories: true)

        layoutFileURL = appSupportDir.appendingPathComponent("layout.json")
        configFileURL = appSupportDir.appendingPathComponent("config.json")

        loadConfig()
        loadOrInitializeLayout()
    }

    // MARK: - Persistence

    private func loadConfig() {
        guard let data = try? Data(contentsOf: configFileURL),
              let decoded = try? JSONDecoder().decode(PinchPadConfig.self, from: data) else {
            return
        }
        config = decoded
    }

    private func saveConfig() {
        guard let data = try? JSONEncoder().encode(config) else { return }
        try? data.write(to: configFileURL, options: .atomic)
    }

    func saveLayout() {
        pages = pages.filter { !$0.isEmpty }
        if pages.isEmpty { pages = [[]] }
        guard let data = try? JSONEncoder().encode(pages) else { return }
        try? data.write(to: layoutFileURL, options: .atomic)
    }

    // MARK: - Usage Tracking & Dynamic Sorting

    func recordLaunch(of app: AppItem) {
        let path = app.bundlePath
        config.launchCounts[path] = (config.launchCounts[path] ?? 0) + 1
        config.lastLaunchedAt[path] = Date().timeIntervalSince1970
    }

    private func addedTimestamp(for entry: GridEntry) -> TimeInterval {
        switch entry {
        case .app(let app):
            return addedTimestamp(forPath: app.bundlePath)
        case .folder(let folder):
            return folder.apps.map { addedTimestamp(forPath: $0.bundlePath) }.max() ?? 0
        }
    }

    private func addedTimestamp(forPath path: String) -> TimeInterval {
        if let cached = addedDateCache[path] { return cached }
        let url = URL(fileURLWithPath: path)
        let values = try? url.resourceValues(forKeys: [.addedToDirectoryDateKey, .creationDateKey, .contentModificationDateKey])
        let date = values?.addedToDirectoryDate ?? values?.creationDate ?? values?.contentModificationDate ?? .distantPast
        let ts = date.timeIntervalSince1970
        addedDateCache[path] = ts
        return ts
    }

    private func lastUsedTimestamp(for entry: GridEntry) -> TimeInterval {
        switch entry {
        case .app(let app):
            if let ts = config.lastLaunchedAt[app.bundlePath] { return ts }
            if let cached = accessDateCache[app.bundlePath] { return cached }
            let url = URL(fileURLWithPath: app.bundlePath)
            let values = try? url.resourceValues(forKeys: [.contentAccessDateKey])
            let ts = values?.contentAccessDate?.timeIntervalSince1970 ?? 0
            accessDateCache[app.bundlePath] = ts
            return ts
        case .folder(let folder):
            return folder.apps.map { config.lastLaunchedAt[$0.bundlePath] ?? 0 }.max() ?? 0
        }
    }

    private func usageCount(for entry: GridEntry) -> Int {
        switch entry {
        case .app(let app):
            return config.launchCounts[app.bundlePath] ?? 0
        case .folder(let folder):
            return folder.apps.reduce(0) { $0 + (config.launchCounts[$1.bundlePath] ?? 0) }
        }
    }

    func displayedFlatEntries() -> [GridEntry] {
        let flat = pages.flatMap { $0 }
        switch config.sortOption {
        case .custom:
            return flat
        case .nameAsc:
            return flat.sorted { PinyinSort.isEntryAscending($0, $1) { displayName(for: $0) } }
        case .nameDesc:
            return flat.sorted { PinyinSort.isDescending(displayName(for: $0), displayName(for: $1)) }
        case .dateAddedDesc:
            return flat.sorted { addedTimestamp(for: $0) > addedTimestamp(for: $1) }
        case .dateAddedAsc:
            return flat.sorted { addedTimestamp(for: $0) < addedTimestamp(for: $1) }
        case .lastUsedDesc:
            return flat.sorted { lastUsedTimestamp(for: $0) > lastUsedTimestamp(for: $1) }
        case .lastUsedAsc:
            return flat.sorted { lastUsedTimestamp(for: $0) < lastUsedTimestamp(for: $1) }
        case .mostUsedDesc:
            return flat.sorted {
                let c0 = usageCount(for: $0), c1 = usageCount(for: $1)
                if c0 != c1 { return c0 > c1 }
                return PinyinSort.isAscending(displayName(for: $0), displayName(for: $1))
            }
        case .mostUsedAsc:
            return flat.sorted {
                let c0 = usageCount(for: $0), c1 = usageCount(for: $1)
                if c0 != c1 { return c0 < c1 }
                return PinyinSort.isAscending(displayName(for: $0), displayName(for: $1))
            }
        }
    }

    func displayedPages() -> [[GridEntry]] {
        if config.sortOption == .custom {
            return pages.isEmpty ? [[]] : pages
        }
        if config.sortOption == .nameAsc {
            return arrangePinnedPages(from: displayedFlatEntries())
        }
        return chunk(displayedFlatEntries(), capacity: config.gridDensity.pageCapacity)
    }

    /// Compacts sparse pages into full pages while preserving order and folders.
    func tidyLayout() {
        let allEntries = displayedFlatEntries()
        config.sortOption = .custom
        pages = chunk(allEntries, capacity: config.gridDensity.pageCapacity)
        saveLayout()
    }

    // MARK: - Display Names & Custom Renaming

    func displayName(for app: AppItem) -> String {
        if let custom = config.customNames[app.bundlePath], !custom.isEmpty {
            return custom
        }
        return app.name
    }

    func displayName(for entry: GridEntry) -> String {
        switch entry {
        case .app(let app):
            return displayName(for: app)
        case .folder(let folder):
            return folder.name
        }
    }

    func renameApp(_ app: AppItem, to newName: String?) {
        let trimmed = newName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty || trimmed == app.name {
            config.customNames.removeValue(forKey: app.bundlePath)
        } else {
            config.customNames[app.bundlePath] = trimmed
        }
        objectWillChange.send()
    }

    // MARK: - Hide / Unhide / Uninstall

    func hideApp(_ app: AppItem) {
        config.hiddenBundlePaths.insert(app.bundlePath)
        removeAppFromPages(bundlePath: app.bundlePath)
        saveLayout()
    }

    func unhideApp(bundlePath: String) {
        config.hiddenBundlePaths.remove(bundlePath)
        rescanApps(preserveLayout: true)
    }

    func unhideAllApps() {
        config.hiddenBundlePaths.removeAll()
        rescanApps(preserveLayout: true)
    }

    func hiddenApps() -> [AppItem] {
        config.hiddenBundlePaths
            .compactMap { allScannedByPath[$0] }
            .sorted { displayName(for: $0).localizedStandardCompare(displayName(for: $1)) == .orderedAscending }
    }

    func removeAppPermanently(bundlePath: String) {
        config.hiddenBundlePaths.remove(bundlePath)
        config.customNames.removeValue(forKey: bundlePath)
        config.launchCounts.removeValue(forKey: bundlePath)
        config.lastLaunchedAt.removeValue(forKey: bundlePath)
        allScannedByPath.removeValue(forKey: bundlePath)
        removeAppFromPages(bundlePath: bundlePath)
        saveLayout()
    }

    private func removeAppFromPages(bundlePath: String) {
        for pIdx in pages.indices {
            var newPage: [GridEntry] = []
            for entry in pages[pIdx] {
                switch entry {
                case .app(let app):
                    if app.bundlePath != bundlePath {
                        newPage.append(.app(app))
                    }
                case .folder(var folder):
                    folder.apps.removeAll { $0.bundlePath == bundlePath }
                    if folder.apps.count == 1 {
                        newPage.append(.app(folder.apps[0]))
                    } else if folder.apps.count > 1 {
                        newPage.append(.folder(folder))
                    }
                }
            }
            pages[pIdx] = newPage
        }
    }

    // MARK: - Load & Sync

    func loadOrInitializeLayout() {
        if let data = try? Data(contentsOf: layoutFileURL),
           let savedPages = try? JSONDecoder().decode([[GridEntry]].self, from: data),
           !savedPages.isEmpty {
            self.pages = savedPages
            // Preserve all user folders, custom names, hidden apps & settings across DMG upgrades
            rescanApps(preserveLayout: true)
            // One-time non-destructive pinned Page 1 (top 3 + Row 5 folders + System Settings last) + A-Z Pinyin migration
            if config.defaultFoldersVersion < 5 {
                config.defaultFoldersVersion = 5
                sortExistingLayoutByPinyinAZ()
            }
        } else {
            config.hasMigratedDefaultFolders = true
            config.defaultFoldersVersion = 5
            rescanApps(preserveLayout: false)
        }
    }

    private func sortExistingLayoutByPinyinAZ() {
        let flat: [GridEntry] = pages.flatMap { $0 }.map { entry in
            switch entry {
            case .app: return entry
            case .folder(var folder):
                folder.apps.sort { PinyinSort.isAscending(displayName(for: $0), displayName(for: $1)) }
                return .folder(folder)
            }
        }.sorted { PinyinSort.isEntryAscending($0, $1) { displayName(for: $0) } }
        pages = arrangePinnedPages(from: flat)
        saveLayout()
    }

    /// Arranges entries so Page 1 pins:
    /// - Slots 0..2: App Store, 日历, 时钟
    /// - Row 5 cols 0..2: 实用工具, 其他, 游戏
    /// - Page 1 last slot: 系统设置
    /// All remaining apps/folders fill open slots on Page 1 and subsequent pages in A–Z Pinyin order.
    private func arrangePinnedPages(from sortedEntries: [GridEntry]) -> [[GridEntry]] {
        let cols = max(1, config.gridDensity.columns)
        let rows = max(1, config.gridDensity.rows)
        let cap = max(1, config.gridDensity.pageCapacity)

        var topPinned: [GridEntry] = []
        var row5Folders: [(rank: Int, entry: GridEntry)] = []
        var systemSettings: GridEntry?
        var normal: [GridEntry] = []

        for entry in sortedEntries {
            let rank = PinyinSort.priorityRank(for: entry)
            if rank < 3 {
                topPinned.append(entry)
            } else if rank == 4 && systemSettings == nil {
                systemSettings = entry
            } else if let fRank = PinyinSort.pinnedRow5FolderRank(for: entry) {
                row5Folders.append((fRank, entry))
            } else {
                normal.append(entry)
            }
        }

        topPinned.sort { PinyinSort.priorityRank(for: $0) < PinyinSort.priorityRank(for: $1) }
        row5Folders.sort { $0.rank < $1.rank }
        let orderedRow5 = row5Folders.map { $0.entry }

        let totalCount = topPinned.count + orderedRow5.count + normal.count + (systemSettings != nil ? 1 : 0)
        guard totalCount > 0 else { return [[]] }

        if totalCount < cap {
            var page1: [GridEntry] = []
            page1.append(contentsOf: topPinned)
            page1.append(contentsOf: normal)
            page1.append(contentsOf: orderedRow5)
            if let settings = systemSettings {
                page1.append(settings)
            }
            return [page1]
        }

        var slots = Array<GridEntry?>(repeating: nil, count: cap)
        for (i, entry) in topPinned.enumerated() where i < cap {
            slots[i] = entry
        }

        let row5Start = min(4, max(0, rows - 1)) * cols
        let lastSlot = cap - 1
        if let settings = systemSettings {
            slots[lastSlot] = settings
        }

        for (i, folderEntry) in orderedRow5.enumerated() {
            let target = row5Start + i
            if target < lastSlot, slots[target] == nil {
                slots[target] = folderEntry
            } else {
                normal.append(folderEntry)
            }
        }

        var normalIdx = 0
        for idx in 0..<cap where slots[idx] == nil {
            if normalIdx < normal.count {
                slots[idx] = normal[normalIdx]
                normalIdx += 1
            }
        }

        let page1 = slots.compactMap { $0 }
        var result: [[GridEntry]] = [page1]
        if normalIdx < normal.count {
            let rest = Array(normal[normalIdx...])
            result.append(contentsOf: chunk(rest, capacity: cap))
        }
        return result
    }

    func rescanApps(preserveLayout: Bool = true) {
        addedDateCache.removeAll()
        accessDateCache.removeAll()
        let scanned = AppScanner.scanAllApps()
        let allScanned = scanned.allApps
        allScannedByPath = Dictionary(uniqueKeysWithValues: allScanned.map { ($0.bundlePath, $0) })

        let hidden = config.hiddenBundlePaths
        let visibleMain = scanned.mainApps.filter { !hidden.contains($0.bundlePath) }
        let visibleUtilities = scanned.utilityApps.filter { !hidden.contains($0.bundlePath) }
        let visibleOther = scanned.otherApps.filter { !hidden.contains($0.bundlePath) }
        let visibleGames = scanned.gameApps.filter { !hidden.contains($0.bundlePath) }
        let visibleAll = visibleMain + visibleUtilities + visibleOther + visibleGames
        let visibleByPath = Dictionary(uniqueKeysWithValues: visibleAll.map { ($0.bundlePath, $0) })

        if !preserveLayout || pages.isEmpty {
            // Default unified A-Z sort (English + Chinese Pinyin initials A-Z)
            var entries: [GridEntry] = visibleMain.map { .app($0) }
            if !visibleUtilities.isEmpty {
                entries.append(.folder(FolderItem(name: L10n.utilitiesFolder, apps: visibleUtilities)))
            }
            if !visibleOther.isEmpty {
                entries.append(.folder(FolderItem(name: L10n.otherFolder, apps: visibleOther)))
            }
            if !visibleGames.isEmpty {
                entries.append(.folder(FolderItem(name: L10n.gamesFolder, apps: visibleGames)))
            }
            entries.sort { PinyinSort.isEntryAscending($0, $1) { displayName(for: $0) } }

            pages = arrangePinnedPages(from: entries)
            saveLayout()
            return
        }

        var existingPaths = Set<String>()
        var updatedPages: [[GridEntry]] = []

        for page in pages {
            var newPage: [GridEntry] = []
            for entry in page {
                switch entry {
                case .app(let app):
                    if let fresh = visibleByPath[app.bundlePath] {
                        newPage.append(.app(fresh))
                        existingPaths.insert(fresh.bundlePath)
                    }
                case .folder(var folder):
                    var freshApps: [AppItem] = []
                    for app in folder.apps {
                        if let fresh = visibleByPath[app.bundlePath] {
                            freshApps.append(fresh)
                            existingPaths.insert(fresh.bundlePath)
                        }
                    }
                    if !freshApps.isEmpty {
                        folder.apps = freshApps
                        newPage.append(.folder(folder))
                    }
                }
            }
            if !newPage.isEmpty {
                updatedPages.append(newPage)
            }
        }

        let newApps = visibleAll.filter { !existingPaths.contains($0.bundlePath) }
        let capacity = config.gridDensity.pageCapacity
        for app in newApps {
            if updatedPages.isEmpty {
                updatedPages.append([.app(app)])
            } else if updatedPages[updatedPages.count - 1].count < capacity {
                updatedPages[updatedPages.count - 1].append(.app(app))
            } else {
                updatedPages.append([.app(app)])
            }
        }

        // Always keep System Settings (priorityRank == 4) at the last slot of Page 1
        var pinnedSettings: GridEntry?
        for idx in updatedPages.indices {
            if pinnedSettings == nil, let foundIdx = updatedPages[idx].firstIndex(where: { PinyinSort.isSystemSettings($0) }) {
                pinnedSettings = updatedPages[idx].remove(at: foundIdx)
            }
        }
        updatedPages = updatedPages.filter { !$0.isEmpty }
        if let settings = pinnedSettings {
            if updatedPages.isEmpty {
                updatedPages = [[settings]]
            } else if updatedPages[0].count < capacity {
                updatedPages[0].append(settings)
            } else {
                let displaced = updatedPages[0].removeLast()
                updatedPages[0].append(settings)
                if updatedPages.count > 1 {
                    updatedPages[1].insert(displaced, at: 0)
                } else {
                    updatedPages.append([displaced])
                }
                var p = 1
                while p < updatedPages.count && updatedPages[p].count > capacity {
                    let overflow = updatedPages[p].removeLast()
                    if p + 1 < updatedPages.count {
                        updatedPages[p + 1].insert(overflow, at: 0)
                    } else {
                        updatedPages.append([overflow])
                    }
                    p += 1
                }
            }
        }

        if updatedPages.isEmpty {
            updatedPages = [[]]
        }
        pages = updatedPages
        saveLayout()
    }

    func resetToDefaultLayout() {
        config.sortOption = .custom
        rescanApps(preserveLayout: false)
    }

    private func rebalancePages() {
        let allEntries = pages.flatMap { $0 }
        pages = chunk(allEntries, capacity: config.gridDensity.pageCapacity)
        saveLayout()
    }

    private func chunk(_ entries: [GridEntry], capacity: Int) -> [[GridEntry]] {
        guard !entries.isEmpty, capacity > 0 else { return [[]] }
        var result: [[GridEntry]] = []
        var idx = 0
        while idx < entries.count {
            let end = min(idx + capacity, entries.count)
            result.append(Array(entries[idx..<end]))
            idx = end
        }
        return result
    }

    // MARK: - Search & Folders Query

    func searchApps(query: String) -> [AppItem] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }
        var results: [AppItem] = []
        for page in pages {
            for entry in page {
                switch entry {
                case .app(let app):
                    if app.matches(q, customName: config.customNames[app.bundlePath]) {
                        results.append(app)
                    }
                case .folder(let folder):
                    for app in folder.apps where app.matches(q, customName: config.customNames[app.bundlePath]) {
                        results.append(app)
                    }
                }
            }
        }
        return results
    }

    func allFolders() -> [FolderItem] {
        var result: [FolderItem] = []
        for page in pages {
            for entry in page {
                if case .folder(let folder) = entry {
                    result.append(folder)
                }
            }
        }
        return result
    }

    // MARK: - Drag, Move, Reorder & Folder Operations

    func findLocation(ofEntryID id: String) -> (page: Int, index: Int)? {
        for (pIdx, page) in pages.enumerated() {
            if let iIdx = page.firstIndex(where: { $0.id == id }) {
                return (pIdx, iIdx)
            }
        }
        return nil
    }

    func moveEntry(id: String, toPage targetPage: Int, targetIndex: Int) {
        if config.sortOption != .custom {
            pages = displayedPages()
            config.sortOption = .custom
        }
        guard let source = findLocation(ofEntryID: id),
              targetPage >= 0 && targetPage < pages.count else { return }

        var destIdx = targetIndex
        if source.page == targetPage && source.index < destIdx {
            destIdx -= 1
        }
        let entry = pages[source.page].remove(at: source.index)
        destIdx = max(0, min(destIdx, pages[targetPage].count))
        pages[targetPage].insert(entry, at: destIdx)

        cascadeOverflow(from: targetPage)
        saveLayout()
    }

    func moveEntry(id: String, toPage targetPage: Int) {
        if config.sortOption != .custom {
            pages = displayedPages()
            config.sortOption = .custom
        }
        guard let source = findLocation(ofEntryID: id), targetPage >= 0 else { return }
        if source.page == targetPage && targetPage < pages.count { return }

        let entry = pages[source.page].remove(at: source.index)
        if targetPage >= pages.count {
            pages.append([entry])
        } else {
            pages[targetPage].append(entry)
            cascadeOverflow(from: targetPage)
        }
        saveLayout()
    }

    private func cascadeOverflow(from startPage: Int) {
        let cap = config.gridDensity.pageCapacity
        var p = startPage
        while p < pages.count && pages[p].count > cap {
            let overflow = pages[p].removeLast()
            if p + 1 < pages.count {
                pages[p + 1].insert(overflow, at: 0)
            } else {
                pages.append([overflow])
            }
            p += 1
        }
    }

    func moveApp(_ app: AppItem, toFolder targetFolderID: UUID) {
        guard let targetFolder = folder(withID: targetFolderID),
              !targetFolder.apps.contains(where: { $0.bundlePath == app.bundlePath }) else { return }

        removeAppFromPages(bundlePath: app.bundlePath)

        for pIdx in pages.indices {
            for eIdx in pages[pIdx].indices {
                if case .folder(var f) = pages[pIdx][eIdx], f.id == targetFolderID {
                    f.apps.append(app)
                    pages[pIdx][eIdx] = .folder(f)
                    saveLayout()
                    return
                }
            }
        }
    }

    func moveEntryToAdjacentPage(id: String, delta: Int) {
        guard let source = findLocation(ofEntryID: id) else { return }
        let destPage = source.page + delta
        guard destPage >= 0 else { return }
        moveEntry(id: id, toPage: destPage)
    }

    @discardableResult
    func combineAppsIntoFolder(sourceAppID: String, targetEntryID: String) -> (folderID: UUID, isNew: Bool)? {
        if config.sortOption != .custom {
            pages = displayedPages()
            config.sortOption = .custom
        }
        guard sourceAppID != targetEntryID,
              let srcLoc = findLocation(ofEntryID: sourceAppID),
              case .app(let srcApp) = pages[srcLoc.page][srcLoc.index],
              let dstLoc = findLocation(ofEntryID: targetEntryID) else { return nil }

        let result: (UUID, Bool)?
        switch pages[dstLoc.page][dstLoc.index] {
        case .app(let dstApp):
            let newFolder = FolderItem(name: L10n.newFolder, apps: [dstApp, srcApp])
            pages[dstLoc.page][dstLoc.index] = .folder(newFolder)
            if let freshSrc = findLocation(ofEntryID: sourceAppID) {
                pages[freshSrc.page].remove(at: freshSrc.index)
            }
            result = (newFolder.id, true)
        case .folder(var folder):
            if !folder.apps.contains(where: { $0.bundlePath == srcApp.bundlePath }) {
                folder.apps.append(srcApp)
                pages[dstLoc.page][dstLoc.index] = .folder(folder)
                if let freshSrc = findLocation(ofEntryID: sourceAppID) {
                    pages[freshSrc.page].remove(at: freshSrc.index)
                }
            }
            result = (folder.id, false)
        }
        saveLayout()
        return result
    }

    @discardableResult
    func createFolder(name: String, apps: [AppItem]) -> UUID? {
        if config.sortOption != .custom {
            pages = displayedPages()
            config.sortOption = .custom
        }
        var seen = Set<String>()
        let uniqueApps = apps.filter { seen.insert($0.bundlePath).inserted }
        guard !uniqueApps.isEmpty else { return nil }

        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let folderName = trimmed.isEmpty ? L10n.newFolder : trimmed
        let newFolder = FolderItem(name: folderName, apps: uniqueApps)

        let firstAnchor = findLocation(ofEntryID: "app:\(uniqueApps[0].bundlePath)")

        let pathsToRemove = Set(uniqueApps.map { $0.bundlePath })
        for pIdx in pages.indices {
            var newPage: [GridEntry] = []
            for entry in pages[pIdx] {
                switch entry {
                case .app(let app):
                    if !pathsToRemove.contains(app.bundlePath) {
                        newPage.append(.app(app))
                    }
                case .folder(var folder):
                    folder.apps.removeAll { pathsToRemove.contains($0.bundlePath) }
                    if folder.apps.count == 1 {
                        newPage.append(.app(folder.apps[0]))
                    } else if folder.apps.count > 1 {
                        newPage.append(.folder(folder))
                    }
                }
            }
            pages[pIdx] = newPage
        }

        if let anchor = firstAnchor, anchor.page < pages.count {
            let insertIdx = min(anchor.index, pages[anchor.page].count)
            pages[anchor.page].insert(.folder(newFolder), at: insertIdx)
            cascadeOverflow(from: anchor.page)
        } else {
            if pages.isEmpty { pages = [[]] }
            pages[0].append(.folder(newFolder))
            cascadeOverflow(from: 0)
        }

        saveLayout()
        return newFolder.id
    }

    func app(withBundlePath path: String) -> AppItem? {
        for page in pages {
            for entry in page {
                switch entry {
                case .app(let app) where app.bundlePath == path:
                    return app
                case .folder(let folder):
                    if let found = folder.apps.first(where: { $0.bundlePath == path }) {
                        return found
                    }
                default:
                    break
                }
            }
        }
        return nil
    }

    func renameFolder(folderID: UUID, newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        for pIdx in pages.indices {
            for eIdx in pages[pIdx].indices {
                if case .folder(var folder) = pages[pIdx][eIdx], folder.id == folderID {
                    folder.name = trimmed
                    pages[pIdx][eIdx] = .folder(folder)
                    saveLayout()
                    return
                }
            }
        }
    }

    func removeAppFromFolder(app: AppItem, folderID: UUID, preferredPage: Int) {
        for pIdx in pages.indices {
            for eIdx in pages[pIdx].indices {
                if case .folder(var folder) = pages[pIdx][eIdx], folder.id == folderID {
                    folder.apps.removeAll { $0.bundlePath == app.bundlePath }
                    if folder.apps.count == 1 {
                        pages[pIdx][eIdx] = .app(folder.apps[0])
                    } else if folder.apps.isEmpty {
                        pages[pIdx].remove(at: eIdx)
                    } else {
                        pages[pIdx][eIdx] = .folder(folder)
                    }

                    let targetPage = min(max(0, preferredPage), pages.count - 1)
                    let cap = config.gridDensity.pageCapacity
                    if pages[targetPage].count < cap {
                        pages[targetPage].append(.app(app))
                    } else {
                        pages.append([.app(app)])
                    }
                    saveLayout()
                    return
                }
            }
        }
    }

    func folder(withID id: UUID) -> FolderItem? {
        for page in pages {
            for entry in page {
                if case .folder(let f) = entry, f.id == id {
                    return f
                }
            }
        }
        return nil
    }
}
