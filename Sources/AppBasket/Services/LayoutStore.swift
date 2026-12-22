import Foundation
import Combine
import CoreServices

@MainActor
final class LayoutStore: ObservableObject {
    static let shared = LayoutStore()

    @Published var pages: [[GridEntry]] = [] {
        didSet {
            layoutMutationCount &+= 1
            invalidateDisplayCache()
        }
    }
    @Published private(set) var iconRefreshGeneration: Int = 0
    @Published var config: PinchPadConfig = PinchPadConfig() {
        didSet {
            invalidateDisplayCache()
            guard !isLoadingConfig else { return }
            saveConfig()
            if oldValue.gridDensity != config.gridDensity {
                rebalancePages()
            }
            if oldValue.sortOption != config.sortOption {
                switch config.sortOption {
                case .lastUsedDesc, .lastUsedAsc, .mostUsedDesc, .mostUsedAsc:
                    refreshUsageMetadata()
                default:
                    break
                }
            }
        }
    }

    private var cachedDisplayedFlat: [GridEntry]?
    private var cachedDisplayedPages: [[GridEntry]]?

    private func invalidateDisplayCache() {
        cachedDisplayedFlat = nil
        cachedDisplayedPages = nil
    }

    private var isLoadingConfig = false
    private var allScannedByPath: [String: AppItem] = [:]
    private var addedDateCache: [String: TimeInterval] = [:]
    private var spotlightLastUsedCache: [String: TimeInterval] = [:]
    private var spotlightUseCountCache: [String: Int] = [:]
    private var recentDirectLaunchTimestamps: [String: TimeInterval] = [:]
    private var directoryWatcherSources: [DispatchSourceFileSystemObject] = []
    private var watchedDirectoryPaths: Set<String> = []
    private let watcherQueue = DispatchQueue(label: "com.appbasket.appdir.watcher", qos: .utility)
    private var pendingWatcherRescanWorkItem: DispatchWorkItem?
    private var pendingDeferredScanWorkItem: DispatchWorkItem?
    private var recentlyAddedAppTimestamps: [String: TimeInterval] = [:]
    private var pendingIconRefreshWorkItems: [DispatchWorkItem] = []
    private var backgroundScanGeneration: Int = 0
    private var lastBackgroundScanTime: TimeInterval = 0
    private(set) var layoutMutationCount: Int = 0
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
        startDirectoryWatchers()
    }

    // MARK: - Persistence

    private func loadConfig() {
        guard let data = try? Data(contentsOf: configFileURL),
              let decoded = try? JSONDecoder().decode(PinchPadConfig.self, from: data) else {
            return
        }
        isLoadingConfig = true
        config = decoded
        isLoadingConfig = false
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

    func saveAll() {
        saveConfig()
        saveLayout()
    }

    // MARK: - Usage Tracking & Dynamic Sorting

    func recordLaunch(of app: AppItem) {
        let path = app.bundlePath
        let now = Date().timeIntervalSince1970
        recentDirectLaunchTimestamps[path] = now
        let currentBest = max(config.launchCounts[path] ?? 0, spotlightUseCountCache[path] ?? 0)
        config.launchCounts[path] = currentBest + 1
        config.lastLaunchedAt[path] = now
    }

    /// Records launches triggered outside App Basket (Dock, Spotlight, Finder) while App Basket is running.
    func recordExternalLaunch(bundlePath: String) {
        guard !bundlePath.isEmpty else { return }
        let standardized = URL(fileURLWithPath: bundlePath).standardizedFileURL.path
        let resolved = URL(fileURLWithPath: bundlePath).resolvingSymlinksInPath().path
        let matchedPath: String?
        if allScannedByPath[standardized] != nil {
            matchedPath = standardized
        } else if allScannedByPath[resolved] != nil {
            matchedPath = resolved
        } else {
            matchedPath = allScannedByPath.keys.first {
                URL(fileURLWithPath: $0).resolvingSymlinksInPath().path == resolved
            }
        }
        guard let path = matchedPath else { return }

        let now = Date().timeIntervalSince1970
        if let directTs = recentDirectLaunchTimestamps[path], (now - directTs) < 2.5 {
            return
        }
        let currentBest = max(config.launchCounts[path] ?? 0, spotlightUseCountCache[path] ?? 0)
        config.launchCounts[path] = currentBest + 1
        config.lastLaunchedAt[path] = now
    }

    private var usageRefreshGeneration: Int = 0

    /// Reads system-wide Spotlight usage metadata (kMDItemLastUsedDate & kMDItemUseCount) asynchronously off the main thread.
    func refreshUsageMetadata() {
        let paths = Array(allScannedByPath.keys)
        guard !paths.isEmpty else { return }
        usageRefreshGeneration &+= 1
        let gen = usageRefreshGeneration

        Task.detached(priority: .userInitiated) {
            var newLastUsed: [String: TimeInterval] = [:]
            var newUseCount: [String: Int] = [:]

            for path in paths {
                let (lastUsed, useCount) = Self.readSpotlightUsage(forPath: path)
                if lastUsed > 0 {
                    newLastUsed[path] = lastUsed
                }
                if useCount > 0 {
                    newUseCount[path] = useCount
                }
            }

            let finalLastUsed = newLastUsed
            let finalUseCount = newUseCount
            await MainActor.run { [weak self] in
                guard let self, self.usageRefreshGeneration == gen else { return }
                let changed = (self.spotlightLastUsedCache != finalLastUsed) || (self.spotlightUseCountCache != finalUseCount)
                self.spotlightLastUsedCache = finalLastUsed
                self.spotlightUseCountCache = finalUseCount
                if changed {
                    self.invalidateDisplayCache()
                    self.layoutMutationCount &+= 1
                    self.objectWillChange.send()
                }
            }
        }
    }

    private nonisolated static func readSpotlightUsage(forPath path: String) -> (lastUsed: TimeInterval, useCount: Int) {
        guard let mdItem = MDItemCreate(kCFAllocatorDefault, path as CFString) else {
            return (0, 0)
        }
        var lastUsed: TimeInterval = 0
        if let date = MDItemCopyAttribute(mdItem, kMDItemLastUsedDate) as? Date {
            let ts = date.timeIntervalSince1970
            if ts > 0 {
                lastUsed = ts
            }
        }
        var useCount = 0
        if let num = MDItemCopyAttribute(mdItem, "kMDItemUseCount" as CFString) as? NSNumber {
            useCount = max(0, num.intValue)
        } else if let dates = MDItemCopyAttribute(mdItem, "kMDItemUsedDates" as CFString) as? [Date] {
            useCount = dates.count
        }
        return (lastUsed, useCount)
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

    private func lastUsedTimestamp(forPath path: String) -> TimeInterval {
        max(config.lastLaunchedAt[path] ?? 0, spotlightLastUsedCache[path] ?? 0)
    }

    private func usageCount(forPath path: String) -> Int {
        max(config.launchCounts[path] ?? 0, spotlightUseCountCache[path] ?? 0)
    }

    private func lastUsedTimestamp(for entry: GridEntry) -> TimeInterval {
        switch entry {
        case .app(let app):
            return lastUsedTimestamp(forPath: app.bundlePath)
        case .folder(let folder):
            return folder.apps.map { lastUsedTimestamp(forPath: $0.bundlePath) }.max() ?? 0
        }
    }

    private func usageCount(for entry: GridEntry) -> Int {
        switch entry {
        case .app(let app):
            return usageCount(forPath: app.bundlePath)
        case .folder(let folder):
            return folder.apps.map { usageCount(forPath: $0.bundlePath) }.max() ?? 0
        }
    }

    private func sortApps(_ apps: [AppItem], by option: SortOption) -> [AppItem] {
        switch option {
        case .custom:
            return apps
        case .nameAsc:
            return apps.sorted { PinyinSort.isAscending(displayName(for: $0), displayName(for: $1)) }
        case .nameDesc:
            return apps.sorted { PinyinSort.isDescending(displayName(for: $0), displayName(for: $1)) }
        case .dateAddedDesc:
            return apps.sorted {
                let t0 = addedTimestamp(forPath: $0.bundlePath), t1 = addedTimestamp(forPath: $1.bundlePath)
                if t0 != t1 { return t0 > t1 }
                return PinyinSort.isAscending(displayName(for: $0), displayName(for: $1))
            }
        case .dateAddedAsc:
            return apps.sorted {
                let t0 = addedTimestamp(forPath: $0.bundlePath), t1 = addedTimestamp(forPath: $1.bundlePath)
                if t0 != t1 { return t0 < t1 }
                return PinyinSort.isAscending(displayName(for: $0), displayName(for: $1))
            }
        case .lastUsedDesc:
            return apps.sorted {
                let t0 = lastUsedTimestamp(forPath: $0.bundlePath), t1 = lastUsedTimestamp(forPath: $1.bundlePath)
                if t0 != t1 { return t0 > t1 }
                let c0 = usageCount(forPath: $0.bundlePath), c1 = usageCount(forPath: $1.bundlePath)
                if c0 != c1 { return c0 > c1 }
                return PinyinSort.isAscending(displayName(for: $0), displayName(for: $1))
            }
        case .lastUsedAsc:
            return apps.sorted {
                let t0 = lastUsedTimestamp(forPath: $0.bundlePath), t1 = lastUsedTimestamp(forPath: $1.bundlePath)
                if t0 != t1 { return t0 < t1 }
                let c0 = usageCount(forPath: $0.bundlePath), c1 = usageCount(forPath: $1.bundlePath)
                if c0 != c1 { return c0 < c1 }
                return PinyinSort.isAscending(displayName(for: $0), displayName(for: $1))
            }
        case .mostUsedDesc:
            return apps.sorted {
                let c0 = usageCount(forPath: $0.bundlePath), c1 = usageCount(forPath: $1.bundlePath)
                if c0 != c1 { return c0 > c1 }
                let t0 = lastUsedTimestamp(forPath: $0.bundlePath), t1 = lastUsedTimestamp(forPath: $1.bundlePath)
                if t0 != t1 { return t0 > t1 }
                return PinyinSort.isAscending(displayName(for: $0), displayName(for: $1))
            }
        case .mostUsedAsc:
            return apps.sorted {
                let c0 = usageCount(forPath: $0.bundlePath), c1 = usageCount(forPath: $1.bundlePath)
                if c0 != c1 { return c0 < c1 }
                let t0 = lastUsedTimestamp(forPath: $0.bundlePath), t1 = lastUsedTimestamp(forPath: $1.bundlePath)
                if t0 != t1 { return t0 < t1 }
                return PinyinSort.isAscending(displayName(for: $0), displayName(for: $1))
            }
        }
    }

    func displayedFlatEntries() -> [GridEntry] {
        if let cached = cachedDisplayedFlat {
            return cached
        }
        let option = config.sortOption
        if option == .custom {
            let flat = pages.flatMap { $0 }
            cachedDisplayedFlat = flat
            return flat
        }

        let flat: [GridEntry] = pages.flatMap { $0 }.map { entry in
            switch entry {
            case .app:
                return entry
            case .folder(var folder):
                folder.apps = sortApps(folder.apps, by: option)
                return .folder(folder)
            }
        }

        let sorted: [GridEntry]
        switch option {
        case .custom:
            sorted = flat
        case .nameAsc:
            sorted = flat.sorted { PinyinSort.isAscending(displayName(for: $0), displayName(for: $1)) }
        case .nameDesc:
            sorted = flat.sorted { PinyinSort.isDescending(displayName(for: $0), displayName(for: $1)) }
        case .dateAddedDesc:
            sorted = flat.sorted {
                let t0 = addedTimestamp(for: $0), t1 = addedTimestamp(for: $1)
                if t0 != t1 { return t0 > t1 }
                return PinyinSort.isAscending(displayName(for: $0), displayName(for: $1))
            }
        case .dateAddedAsc:
            sorted = flat.sorted {
                let t0 = addedTimestamp(for: $0), t1 = addedTimestamp(for: $1)
                if t0 != t1 { return t0 < t1 }
                return PinyinSort.isAscending(displayName(for: $0), displayName(for: $1))
            }
        case .lastUsedDesc:
            sorted = flat.sorted {
                let t0 = lastUsedTimestamp(for: $0), t1 = lastUsedTimestamp(for: $1)
                if t0 != t1 { return t0 > t1 }
                let c0 = usageCount(for: $0), c1 = usageCount(for: $1)
                if c0 != c1 { return c0 > c1 }
                return PinyinSort.isAscending(displayName(for: $0), displayName(for: $1))
            }
        case .lastUsedAsc:
            sorted = flat.sorted {
                let t0 = lastUsedTimestamp(for: $0), t1 = lastUsedTimestamp(for: $1)
                if t0 != t1 { return t0 < t1 }
                let c0 = usageCount(for: $0), c1 = usageCount(for: $1)
                if c0 != c1 { return c0 < c1 }
                return PinyinSort.isAscending(displayName(for: $0), displayName(for: $1))
            }
        case .mostUsedDesc:
            sorted = flat.sorted {
                let c0 = usageCount(for: $0), c1 = usageCount(for: $1)
                if c0 != c1 { return c0 > c1 }
                let t0 = lastUsedTimestamp(for: $0), t1 = lastUsedTimestamp(for: $1)
                if t0 != t1 { return t0 > t1 }
                return PinyinSort.isAscending(displayName(for: $0), displayName(for: $1))
            }
        case .mostUsedAsc:
            sorted = flat.sorted {
                let c0 = usageCount(for: $0), c1 = usageCount(for: $1)
                if c0 != c1 { return c0 < c1 }
                let t0 = lastUsedTimestamp(for: $0), t1 = lastUsedTimestamp(for: $1)
                if t0 != t1 { return t0 < t1 }
                return PinyinSort.isAscending(displayName(for: $0), displayName(for: $1))
            }
        }
        cachedDisplayedFlat = sorted
        return sorted
    }

    func displayedPages() -> [[GridEntry]] {
        if config.sortOption == .custom {
            return pages.isEmpty ? [[]] : pages
        }
        if let cached = cachedDisplayedPages {
            return cached
        }
        let result = chunk(displayedFlatEntries(), capacity: config.gridDensity.pageCapacity)
        cachedDisplayedPages = result
        return result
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
        layoutMutationCount &+= 1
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
            // One-time non-destructive pinned Page 1 layout migration while keeping every folder & setting intact
            if config.defaultFoldersVersion < 8 {
                config.defaultFoldersVersion = 8
                config.sortOption = .custom
                sortExistingLayoutByPinyinAZ()
            }
        } else {
            config.hasMigratedDefaultFolders = true
            config.defaultFoldersVersion = 8
            config.sortOption = .custom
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
        }.sorted { PinyinSort.isAscending(displayName(for: $0), displayName(for: $1)) }
        pages = arrangePinnedPages(from: flat)
        saveLayout()
    }

    /// Arranges default layout so Page 1 pins:
    /// - Row 1: App Store (0), 日历 (1), 时钟 (2), 备忘录 (3), 地图 (4), 计算器 (cols-2), 照片 (cols-1)
    /// - Row 2: 电话 (cols), 邮件 (cols+1), Safari 浏览器 (cols+2)
    /// - Row 5 cols 0..2: 实用工具, 其他, 游戏
    /// - Page 1 last slot (cap-1): 系统设置
    /// All remaining apps/folders fill open slots on Page 1 and subsequent pages in A–Z Pinyin order.
    private func arrangePinnedPages(from sortedEntries: [GridEntry]) -> [[GridEntry]] {
        let cols = max(1, config.gridDensity.columns)
        let rows = max(1, config.gridDensity.rows)
        let cap = max(1, config.gridDensity.pageCapacity)

        var pinnedMap: [PinyinSort.DefaultPage1Pin: GridEntry] = [:]
        var normal: [GridEntry] = []

        for entry in sortedEntries {
            if let pin = PinyinSort.defaultPage1Pin(for: entry), pinnedMap[pin] == nil {
                pinnedMap[pin] = entry
            } else {
                normal.append(entry)
            }
        }

        let totalCount = pinnedMap.count + normal.count
        guard totalCount > 0 else { return [[]] }

        if totalCount < cap {
            var page1: [GridEntry] = []
            for pin in [PinyinSort.DefaultPage1Pin.appStore, .calendar, .clock, .notes, .maps, .calculator, .photos, .phone, .mail, .safari] {
                if let e = pinnedMap[pin] { page1.append(e) }
            }
            page1.append(contentsOf: normal)
            for pin in [PinyinSort.DefaultPage1Pin.utilities, .other, .games, .systemSettings] {
                if let e = pinnedMap[pin] { page1.append(e) }
            }
            return [page1]
        }

        var slots = Array<GridEntry?>(repeating: nil, count: cap)
        let row5Start = min(4, max(0, rows - 1)) * cols
        let lastSlot = cap - 1

        func place(_ pin: PinyinSort.DefaultPage1Pin, at index: Int) {
            guard let entry = pinnedMap[pin] else { return }
            if index >= 0 && index < cap && slots[index] == nil {
                slots[index] = entry
            } else {
                normal.append(entry)
            }
        }

        place(.appStore, at: 0)
        place(.calendar, at: 1)
        place(.clock, at: 2)
        place(.notes, at: 3)
        if cols >= 5 {
            place(.maps, at: 4)
        }
        if cols >= 2 {
            place(.calculator, at: cols - 2)
            place(.photos, at: cols - 1)
        }
        if rows >= 2 {
            place(.phone, at: cols)
            if cols >= 2 { place(.mail, at: cols + 1) }
            if cols >= 3 { place(.safari, at: cols + 2) }
        }
        place(.systemSettings, at: lastSlot)
        place(.utilities, at: row5Start)
        place(.other, at: row5Start + 1)
        place(.games, at: row5Start + 2)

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

    /// Watches standard macOS Applications folders with zero-CPU kernel kqueue notifications
    /// so newly installed or uninstalled apps appear automatically.
    private func startDirectoryWatchers() {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let dirs = [
            "/Applications",
            "/Applications/Utilities",
            "\(home)/Applications",
            "\(home)/Applications/Chrome Apps.localized",
            "\(home)/Applications/Safari Web Apps"
        ]
        for dir in dirs {
            guard !watchedDirectoryPaths.contains(dir) else { continue }
            let fd = open(dir, O_EVTONLY)
            guard fd >= 0 else { continue }
            watchedDirectoryPaths.insert(dir)

            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd,
                eventMask: [.write, .rename, .delete, .extend],
                queue: watcherQueue
            )
            source.setEventHandler { [weak self] in
                Task { @MainActor [weak self] in
                    self?.scheduleWatcherRescan()
                }
            }
            source.setCancelHandler {
                close(fd)
            }
            source.resume()
            directoryWatcherSources.append(source)
        }
    }

    private func scheduleWatcherRescan() {
        pendingWatcherRescanWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.refreshInstalledAppsInBackground(force: true)
        }
        pendingWatcherRescanWorkItem = work
        // 1.5s debounce gives small/medium installs time to finish before scanning;
        // large DMG copies are additionally covered by staggered icon refreshes below.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
    }

    /// Schedules staggered icon cache invalidations (+3s, +8s, +18s) for newly installed apps.
    /// kqueue on `/Applications` only fires when the `.app` directory is created, not when Finder finishes
    /// copying large `Contents/Resources` inside it—so without this, large installs can stay stuck on ⊘.
    private func scheduleDelayedIconRefresh(for addedPaths: Set<String>) {
        guard !addedPaths.isEmpty else { return }
        let now = ProcessInfo.processInfo.systemUptime
        for path in addedPaths {
            recentlyAddedAppTimestamps[path] = now
        }
        // Prune stale entries older than 60s
        recentlyAddedAppTimestamps = recentlyAddedAppTimestamps.filter { (now - $0.value) < 60.0 }

        for item in pendingIconRefreshWorkItems {
            item.cancel()
        }
        pendingIconRefreshWorkItems.removeAll()

        let delays: [TimeInterval] = [3.0, 8.0, 18.0]
        for delay in delays {
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.invalidateRecentlyAddedIcons()
            }
            pendingIconRefreshWorkItems.append(work)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }

    private func invalidateRecentlyAddedIcons() {
        let now = ProcessInfo.processInfo.systemUptime
        let activePaths = recentlyAddedAppTimestamps.filter { (now - $0.value) < 60.0 }
        recentlyAddedAppTimestamps = activePaths
        guard !activePaths.isEmpty else { return }

        for path in activePaths.keys {
            IconCache.shared.remove(for: path)
        }
        iconRefreshGeneration &+= 1
    }

    /// Scans installed apps off the main thread and updates pages only when apps were added, removed, or renamed.
    /// Throttled to at most once per 30s on routine opens and deferred 500ms past the open animation so
    /// periodic rescans never cause frame hitches during 4-finger pinch opens (kqueue watchers pass `force: true`).
    func refreshInstalledAppsInBackground(force: Bool = false) {
        // Refresh any recently installed apps in case their copy just completed before the user opened the overlay
        if !recentlyAddedAppTimestamps.isEmpty {
            invalidateRecentlyAddedIcons()
        }

        let now = ProcessInfo.processInfo.systemUptime
        if !force && (now - lastBackgroundScanTime) < 30.0 {
            return
        }
        lastBackgroundScanTime = now
        pendingDeferredScanWorkItem?.cancel()
        pendingDeferredScanWorkItem = nil

        if force {
            executeBackgroundAppScan()
        } else {
            let work = DispatchWorkItem { [weak self] in
                Task { @MainActor in
                    self?.pendingDeferredScanWorkItem = nil
                    self?.executeBackgroundAppScan()
                }
            }
            pendingDeferredScanWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.50, execute: work)
        }
    }

    private func executeBackgroundAppScan() {
        // Attach watchers for any user Applications folders created after launch (throttled with scan)
        startDirectoryWatchers()

        backgroundScanGeneration &+= 1
        let gen = backgroundScanGeneration

        Task.detached(priority: .utility) {
            let scanned = AppScanner.scanAllApps()
            await MainActor.run { [weak self] in
                guard let self, self.backgroundScanGeneration == gen else { return }
                let freshByPath = Dictionary(uniqueKeysWithValues: scanned.allApps.map { ($0.bundlePath, $0) })
                let oldKeys = Set(self.allScannedByPath.keys)
                let newKeys = Set(freshByPath.keys)
                let addedPaths = newKeys.subtracting(oldKeys)
                let removedPaths = oldKeys.subtracting(newKeys)
                let renamedPaths = newKeys.intersection(oldKeys).filter {
                    self.allScannedByPath[$0]?.name != freshByPath[$0]?.name
                }
                guard !addedPaths.isEmpty || !removedPaths.isEmpty || !renamedPaths.isEmpty else {
                    return
                }
                for path in addedPaths.union(removedPaths).union(renamedPaths) {
                    IconCache.shared.remove(for: path)
                }
                self.applyScannedResult(scanned, preserveLayout: true)
                self.iconRefreshGeneration &+= 1
                if !addedPaths.isEmpty {
                    self.scheduleDelayedIconRefresh(for: addedPaths)
                }
            }
        }
    }

    func rescanApps(preserveLayout: Bool = true) {
        let scanned = AppScanner.scanAllApps()
        applyScannedResult(scanned, preserveLayout: preserveLayout)
        iconRefreshGeneration &+= 1
    }

    private func applyScannedResult(_ scanned: ScannedAppsResult, preserveLayout: Bool) {
        addedDateCache.removeAll()
        let allScanned = scanned.allApps
        allScannedByPath = Dictionary(uniqueKeysWithValues: allScanned.map { ($0.bundlePath, $0) })
        refreshUsageMetadata()

        let hidden = config.hiddenBundlePaths
        let visibleMain = scanned.mainApps.filter { !hidden.contains($0.bundlePath) }
        let visibleUtilities = scanned.utilityApps.filter { !hidden.contains($0.bundlePath) }
        let visibleOther = scanned.otherApps.filter { !hidden.contains($0.bundlePath) }
        let visibleGames = scanned.gameApps.filter { !hidden.contains($0.bundlePath) }
        let visibleAll = visibleMain + visibleUtilities + visibleOther + visibleGames
        let visibleByPath = Dictionary(uniqueKeysWithValues: visibleAll.map { ($0.bundlePath, $0) })

        if !preserveLayout || pages.isEmpty {
            // Default unified A-Z sort (English + Chinese Pinyin initials A-Z) with Page 1 pinned slots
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
            entries.sort { PinyinSort.isAscending(displayName(for: $0), displayName(for: $1)) }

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

        updatedPages = updatedPages.filter { !$0.isEmpty }
        if updatedPages.isEmpty {
            updatedPages = [[]]
        }
        pages = updatedPages
        saveLayout()
    }

    func resetToDefaultLayout() {
        config.sortOption = .custom
        config.lastPage = 0
        pages = []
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

    @discardableResult
    func moveEntry(id: String, toPage targetPage: Int, targetIndex: Int, persist: Bool = true) -> Bool {
        if config.sortOption != .custom {
            pages = displayedPages()
            config.sortOption = .custom
        }
        guard let source = findLocation(ofEntryID: id),
              targetPage >= 0 && targetPage < pages.count else { return false }

        var destIdx = targetIndex
        if source.page == targetPage && source.index < destIdx {
            destIdx -= 1
        }
        destIdx = max(0, min(destIdx, pages[targetPage].count - (source.page == targetPage ? 1 : 0)))
        if source.page == targetPage && source.index == destIdx {
            return false
        }

        let entry = pages[source.page].remove(at: source.index)
        destIdx = max(0, min(destIdx, pages[targetPage].count))
        pages[targetPage].insert(entry, at: destIdx)

        cascadeOverflow(from: targetPage)
        layoutMutationCount &+= 1
        if persist {
            saveLayout()
        }
        return true
    }

    @discardableResult
    func moveEntry(id: String, toPage targetPage: Int, persist: Bool = true) -> Bool {
        if config.sortOption != .custom {
            pages = displayedPages()
            config.sortOption = .custom
        }
        guard let source = findLocation(ofEntryID: id), targetPage >= 0 else { return false }
        if source.page == targetPage && targetPage < pages.count { return false }

        let entry = pages[source.page].remove(at: source.index)
        if targetPage >= pages.count {
            pages.append([entry])
        } else {
            pages[targetPage].append(entry)
            cascadeOverflow(from: targetPage)
        }
        layoutMutationCount &+= 1
        if persist {
            saveLayout()
        }
        return true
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
        if config.sortOption != .custom {
            pages = displayedPages()
            config.sortOption = .custom
        }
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

    @discardableResult
    func reorderAppInFolder(sourceBundlePath: String, targetBundlePath: String, folderID: UUID, persist: Bool = true) -> Bool {
        guard sourceBundlePath != targetBundlePath else { return false }
        for pIdx in pages.indices {
            for eIdx in pages[pIdx].indices {
                if case .folder(var folder) = pages[pIdx][eIdx], folder.id == folderID {
                    guard let srcIdx = folder.apps.firstIndex(where: { $0.bundlePath == sourceBundlePath }),
                          let dstIdx = folder.apps.firstIndex(where: { $0.bundlePath == targetBundlePath }),
                          srcIdx != dstIdx else { return false }
                    let app = folder.apps.remove(at: srcIdx)
                    folder.apps.insert(app, at: dstIdx)
                    pages[pIdx][eIdx] = .folder(folder)
                    if persist {
                        saveLayout()
                    }
                    return true
                }
            }
        }
        return false
    }

    func removeAppFromFolder(app: AppItem, folderID: UUID, preferredPage: Int) {
        if config.sortOption != .custom {
            pages = displayedPages()
            config.sortOption = .custom
        }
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

                    if pages.isEmpty { pages = [[]] }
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
                if case .folder(var f) = entry, f.id == id {
                    if config.sortOption != .custom {
                        f.apps = sortApps(f.apps, by: config.sortOption)
                    }
                    return f
                }
            }
        }
        return nil
    }
}
