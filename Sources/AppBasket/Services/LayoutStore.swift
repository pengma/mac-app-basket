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

    private let appSupportDir: URL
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
        // Remove empty pages except keep at least 1
        pages = pages.filter { !$0.isEmpty }
        if pages.isEmpty { pages = [[]] }
        guard let data = try? JSONEncoder().encode(pages) else { return }
        try? data.write(to: layoutFileURL, options: .atomic)
    }

    // MARK: - Load & Sync

    func loadOrInitializeLayout() {
        if let data = try? Data(contentsOf: layoutFileURL),
           let savedPages = try? JSONDecoder().decode([[GridEntry]].self, from: data),
           !savedPages.isEmpty {
            self.pages = savedPages
            rescanApps(preserveLayout: true)
        } else {
            rescanApps(preserveLayout: false)
        }
    }

    func rescanApps(preserveLayout: Bool = true) {
        let (mainApps, utilityApps) = AppScanner.scanAllApps()
        let allScanned = mainApps + utilityApps
        let scannedByPath = Dictionary(uniqueKeysWithValues: allScanned.map { ($0.bundlePath, $0) })

        if !preserveLayout || pages.isEmpty {
            var entries: [GridEntry] = mainApps.map { .app($0) }
            if !utilityApps.isEmpty {
                entries.append(.folder(FolderItem(name: "实用工具", apps: utilityApps)))
            }
            pages = chunk(entries, capacity: config.gridDensity.pageCapacity)
            saveLayout()
            return
        }

        // Preserve existing order & folders, update app metadata, prune deleted apps
        var existingPaths = Set<String>()
        var updatedPages: [[GridEntry]] = []

        for page in pages {
            var newPage: [GridEntry] = []
            for entry in page {
                switch entry {
                case .app(let app):
                    if let fresh = scannedByPath[app.bundlePath] {
                        newPage.append(.app(fresh))
                        existingPaths.insert(fresh.bundlePath)
                    }
                case .folder(var folder):
                    var freshApps: [AppItem] = []
                    for app in folder.apps {
                        if let fresh = scannedByPath[app.bundlePath] {
                            freshApps.append(fresh)
                            existingPaths.insert(fresh.bundlePath)
                        }
                    }
                    if freshApps.count == 1 {
                        newPage.append(.app(freshApps[0]))
                    } else if freshApps.count > 1 {
                        folder.apps = freshApps
                        newPage.append(.folder(folder))
                    }
                }
            }
            if !newPage.isEmpty {
                updatedPages.append(newPage)
            }
        }

        // Append newly discovered apps
        let newApps = allScanned.filter { !existingPaths.contains($0.bundlePath) }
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

        if updatedPages.isEmpty {
            updatedPages = [[]]
        }
        pages = updatedPages
        saveLayout()
    }

    func resetToDefaultLayout() {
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

    // MARK: - Search

    func searchApps(query: String) -> [AppItem] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }
        var results: [AppItem] = []
        for page in pages {
            for entry in page {
                switch entry {
                case .app(let app):
                    if app.matches(q) { results.append(app) }
                case .folder(let folder):
                    for app in folder.apps where app.matches(q) {
                        results.append(app)
                    }
                }
            }
        }
        return results
    }

    // MARK: - Drag, Reorder & Folder Operations

    func findLocation(ofEntryID id: String) -> (page: Int, index: Int)? {
        for (pIdx, page) in pages.enumerated() {
            if let iIdx = page.firstIndex(where: { $0.id == id }) {
                return (pIdx, iIdx)
            }
        }
        return nil
    }

    func moveEntry(id: String, toPage targetPage: Int, targetIndex: Int) {
        guard let source = findLocation(ofEntryID: id),
              targetPage >= 0 && targetPage < pages.count else { return }

        let entry = pages[source.page].remove(at: source.index)
        var destIdx = max(0, min(targetIndex, pages[targetPage].count))
        if source.page == targetPage && source.index < destIdx {
            // already removed earlier element
            destIdx = min(destIdx, pages[targetPage].count)
        }
        pages[targetPage].insert(entry, at: destIdx)

        // Overflow handling if targetPage exceeds capacity
        let cap = config.gridDensity.pageCapacity
        if pages[targetPage].count > cap {
            let overflow = pages[targetPage].removeLast()
            if targetPage + 1 < pages.count {
                pages[targetPage + 1].insert(overflow, at: 0)
            } else {
                pages.append([overflow])
            }
        }
        saveLayout()
    }

    func moveEntryToAdjacentPage(id: String, delta: Int) {
        guard let source = findLocation(ofEntryID: id) else { return }
        let destPage = source.page + delta
        guard destPage >= 0 else { return }
        let entry = pages[source.page].remove(at: source.index)
        if destPage >= pages.count {
            pages.append([entry])
        } else {
            let cap = config.gridDensity.pageCapacity
            pages[destPage].append(entry)
            if pages[destPage].count > cap {
                let overflow = pages[destPage].removeLast()
                pages.append([overflow])
            }
        }
        saveLayout()
    }

    func combineAppsIntoFolder(sourceAppID: String, targetEntryID: String) {
        guard sourceAppID != targetEntryID,
              let srcLoc = findLocation(ofEntryID: sourceAppID),
              case .app(let srcApp) = pages[srcLoc.page][srcLoc.index],
              let dstLoc = findLocation(ofEntryID: targetEntryID) else { return }

        switch pages[dstLoc.page][dstLoc.index] {
        case .app(let dstApp):
            let newFolder = FolderItem(name: "新建文件夹", apps: [dstApp, srcApp])
            pages[dstLoc.page][dstLoc.index] = .folder(newFolder)
            // Remove source app (adjust index if same page)
            if let freshSrc = findLocation(ofEntryID: sourceAppID) {
                pages[freshSrc.page].remove(at: freshSrc.index)
            }
        case .folder(var folder):
            if !folder.apps.contains(where: { $0.bundlePath == srcApp.bundlePath }) {
                folder.apps.append(srcApp)
                pages[dstLoc.page][dstLoc.index] = .folder(folder)
                if let freshSrc = findLocation(ofEntryID: sourceAppID) {
                    pages[freshSrc.page].remove(at: freshSrc.index)
                }
            }
        }
        saveLayout()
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

    func moveAppInFolder(folderID: UUID, from sourceIndex: Int, to destIndex: Int) {
        for pIdx in pages.indices {
            for eIdx in pages[pIdx].indices {
                if case .folder(var folder) = pages[pIdx][eIdx], folder.id == folderID {
                    guard sourceIndex >= 0, sourceIndex < folder.apps.count,
                          destIndex >= 0, destIndex < folder.apps.count,
                          sourceIndex != destIndex else { return }
                    let item = folder.apps.remove(at: sourceIndex)
                    folder.apps.insert(item, at: destIndex)
                    pages[pIdx][eIdx] = .folder(folder)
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
