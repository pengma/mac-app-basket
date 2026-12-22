import SwiftUI
import ServiceManagement
import UniformTypeIdentifiers

private enum DropIntent: Equatable {
    case none
    case insertBefore
    case insertAfter
    case combineFolder
}

@MainActor
private final class LaunchpadDragState: ObservableObject {
    static let shared = LaunchpadDragState()

    // Legacy folder-modal drag state
    var draggedEntryID: String? = nil
    var draggedFolderApp: (app: AppItem, folderID: UUID)? = nil
    var pendingEdgeFlipWorkItem: DispatchWorkItem? = nil
    private var pendingRevealWorkItem: DispatchWorkItem? = nil
    var hasPendingLayoutSave: Bool = false
    private var lastLiveMoveTime: TimeInterval = 0

    // Pure-SwiftUI custom grid drag state (zero AppKit NSDraggingSession -> zero landing ghost)
    var pagerFrameInRoot: CGRect = .zero
    var pageTileFrames: [Int: [String: CGRect]] = [:]
    var scrollTileFrames: [String: CGRect] = [:]
    private var isPagedDrag: Bool = true
    private var grabOffset: CGSize = .zero
    private var localEventMonitor: Any? = nil
    private var settleWorkItem: DispatchWorkItem? = nil
    private var currentEdgeDirection: Int = 0
    private weak var activeStore: LayoutStore? = nil
    private weak var activeOverlayState: OverlayState? = nil
    private var onNewFolderCreated: ((UUID) -> Void)? = nil

    @Published var isDragging: Bool = false
    @Published var activeDraggedID: String? = nil
    @Published var activeDropTargetID: String? = nil
    @Published var activeDropIntent: DropIntent = .none

    // Floating single-icon overlay state (observed ONLY by FloatingDraggedTileOverlay)
    @Published var floatingEntry: GridEntry? = nil
    @Published var floatingIconSize: CGFloat = 108
    @Published var floatingIsWindowMode: Bool = false
    @Published var floatingCenter: CGPoint = .zero
    @Published var floatingScale: CGFloat = 1.0
    @Published var isSettlingDrop: Bool = false

    func registerTileFrame(entryID: String, page: Int?, frame: CGRect) {
        guard frame.width > 1, frame.height > 1 else { return }
        if let page {
            if pageTileFrames[page] == nil {
                pageTileFrames[page] = [:]
            }
            pageTileFrames[page]?[entryID] = frame
        } else {
            scrollTileFrames[entryID] = frame
        }
    }

    func unregisterTileFrame(entryID: String, page: Int?) {
        if let page {
            pageTileFrames[page]?.removeValue(forKey: entryID)
        } else {
            scrollTileFrames.removeValue(forKey: entryID)
        }
    }

    func currentFrameInRoot(for entryID: String, page: Int?) -> CGRect? {
        if let page {
            guard let local = pageTileFrames[page]?[entryID] else { return nil }
            return local.offsetBy(dx: pagerFrameInRoot.minX, dy: pagerFrameInRoot.minY)
        } else {
            return scrollTileFrames[entryID]
        }
    }

    private func currentCursorInRoot() -> CGPoint? {
        guard let window = NSApp.keyWindow
            ?? NSApp.windows.first(where: { $0.isVisible && ($0 is NSPanel) })
            ?? NSApp.windows.first(where: { $0.isVisible }) else {
            return nil
        }
        let winPt = window.convertPoint(fromScreen: NSEvent.mouseLocation)
        let rootH = window.contentView?.bounds.height ?? window.frame.height
        return CGPoint(x: winPt.x, y: rootH - winPt.y)
    }

    func beginCustomDrag(
        entry: GridEntry,
        iconSize: CGFloat,
        isWindowMode: Bool,
        initialPage: Int?,
        store: LayoutStore,
        state: OverlayState,
        onNewFolderCreated: @escaping (UUID) -> Void
    ) {
        cancelCustomDragArtifacts()
        cancelEdgeFlip()
        pendingRevealWorkItem?.cancel()
        pendingRevealWorkItem = nil

        let cursor = currentCursorInRoot() ?? .zero
        let tileRect = currentFrameInRoot(for: entry.id, page: initialPage)
        let tileCenter = tileRect.map { CGPoint(x: $0.midX, y: $0.midY) } ?? cursor

        draggedEntryID = entry.id
        draggedFolderApp = nil
        hasPendingLayoutSave = false
        lastLiveMoveTime = 0
        isPagedDrag = (initialPage != nil)
        activeStore = store
        activeOverlayState = state
        self.onNewFolderCreated = onNewFolderCreated
        currentEdgeDirection = 0

        if let tileRect {
            let rawDx = cursor.x - tileRect.midX
            let rawDy = cursor.y - tileRect.midY
            grabOffset = CGSize(
                width: min(tileRect.width * 0.5, max(-tileRect.width * 0.5, rawDx)),
                height: min(tileRect.height * 0.5, max(-tileRect.height * 0.5, rawDy))
            )
        } else {
            grabOffset = .zero
        }

        var noAnim = Transaction()
        noAnim.disablesAnimations = true
        withTransaction(noAnim) {
            isDragging = true
            isSettlingDrop = false
            activeDraggedID = entry.id
            activeDropTargetID = nil
            activeDropIntent = .none
            floatingEntry = entry
            floatingIconSize = iconSize
            floatingIsWindowMode = isWindowMode
            floatingCenter = tileCenter
            floatingScale = 1.0
        }

        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        withAnimation(.spring(response: 0.20, dampingFraction: 0.78)) {
            floatingScale = 1.08
        }

        localEventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDragged, .leftMouseUp]) { [weak self] event in
            guard let self else { return event }
            if event.type == .leftMouseDragged {
                self.handleCustomDragMoved()
            } else if event.type == .leftMouseUp {
                self.finishCustomDrag()
            }
            return event
        }
    }

    private func handleCustomDragMoved() {
        guard let sourceID = draggedEntryID,
              floatingEntry != nil,
              !isSettlingDrop,
              let store = activeStore,
              let state = activeOverlayState,
              let cursor = currentCursorInRoot() else {
            return
        }

        floatingCenter = CGPoint(
            x: cursor.x - grabOffset.width,
            y: cursor.y - grabOffset.height
        )

        // 1. Cross-page edge flip in paged mode
        if isPagedDrag && pagerFrameInRoot.width > 1 {
            let displayedPages = store.displayedPages()
            let safePage = min(max(0, state.currentPage), max(0, displayedPages.count - 1))
            let currentPageCount = displayedPages.indices.contains(safePage) ? displayedPages[safePage].count : 0
            let edgeWidth: CGFloat = floatingIsWindowMode ? 44 : 64
            let newEdgeDir: Int
            if cursor.x <= pagerFrameInRoot.minX + edgeWidth && safePage > 0 {
                newEdgeDir = -1
            } else if cursor.x >= pagerFrameInRoot.maxX - edgeWidth && (safePage < displayedPages.count - 1 || currentPageCount > 1) {
                newEdgeDir = 1
            } else {
                newEdgeDir = 0
            }

            if newEdgeDir != currentEdgeDirection {
                currentEdgeDirection = newEdgeDir
                cancelEdgeFlip()
                if newEdgeDir != 0 {
                    let targetPage = max(0, safePage + newEdgeDir)
                    let work = DispatchWorkItem { [weak self] in
                        guard let self,
                              let srcID = self.draggedEntryID,
                              let store = self.activeStore,
                              let state = self.activeOverlayState,
                              !self.isSettlingDrop else { return }
                        if store.config.sortOption != .custom {
                            store.pages = store.displayedPages()
                            store.config.sortOption = .custom
                        }
                        withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                            if store.moveEntry(id: srcID, toPage: targetPage, persist: false) {
                                self.recordLiveMove()
                            }
                            let resolvedPage = store.findLocation(ofEntryID: srcID)?.page
                                ?? min(targetPage, max(0, store.pages.count - 1))
                            if state.currentPage != resolvedPage {
                                state.currentPage = resolvedPage
                            }
                        }
                        // Allow another edge flip after a short pause if still holding at the edge
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) { [weak self] in
                            self?.currentEdgeDirection = 0
                        }
                    }
                    pendingEdgeFlipWorkItem = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.32, execute: work)
                }
            }
            if newEdgeDir != 0 {
                clearAllDropIntent()
                return
            }
        }

        // 2. Hit-test against visible tiles on the current page (or scroll grid)
        let activePage: Int? = isPagedDrag ? state.currentPage : nil
        let candidates: [(id: String, frame: CGRect)]
        if let activePage {
            let displayedPages = store.displayedPages()
            let liveIDs: Set<String> = displayedPages.indices.contains(activePage)
                ? Set(displayedPages[activePage].map(\.id))
                : []
            let pageMap = pageTileFrames[activePage] ?? [:]
            candidates = pageMap.compactMap { id, rect in
                guard liveIDs.contains(id) else { return nil }
                return (id, rect.offsetBy(dx: pagerFrameInRoot.minX, dy: pagerFrameInRoot.minY))
            }
        } else {
            let liveIDs = Set(store.displayedFlatEntries().map(\.id))
            candidates = scrollTileFrames.compactMap { id, rect in
                guard liveIDs.contains(id) else { return nil }
                return (id, rect)
            }
        }

        let probe = floatingCenter
        guard let hit = candidates.first(where: { $0.id != sourceID && $0.frame.insetBy(dx: -4, dy: -4).contains(probe) }) else {
            clearAllDropIntent()
            return
        }

        let localX = probe.x - hit.frame.minX
        let tileW = max(1, hit.frame.width)
        let isSourceApp = sourceID.hasPrefix("app:")
        let edgeMargin = max(22, tileW * 0.34)
        let intent: DropIntent
        if isSourceApp && localX > edgeMargin && localX < (tileW - edgeMargin) {
            intent = .combineFolder
        } else if localX <= tileW * 0.5 {
            intent = .insertBefore
        } else {
            intent = .insertAfter
        }

        switch intent {
        case .combineFolder:
            updateDrop(targetID: hit.id, intent: .combineFolder)
        case .insertBefore, .insertAfter:
            clearDrop(for: hit.id)
            guard canPerformLiveMove(cooldown: 0.14) else { return }
            if store.config.sortOption != .custom {
                store.pages = store.displayedPages()
                store.config.sortOption = .custom
            }
            guard let targetLoc = store.findLocation(ofEntryID: hit.id) else { return }
            let destIdx = (intent == .insertBefore) ? targetLoc.index : (targetLoc.index + 1)
            withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                if store.moveEntry(id: sourceID, toPage: targetLoc.page, targetIndex: destIdx, persist: false) {
                    recordLiveMove()
                }
            }
        case .none:
            clearDrop(for: hit.id)
        }
    }

    private func finishCustomDrag() {
        removeLocalMonitor()
        cancelEdgeFlip()
        currentEdgeDirection = 0

        guard let sourceID = draggedEntryID,
              let store = activeStore,
              let state = activeOverlayState else {
            endDrag()
            return
        }

        // Case 1: Dropped squarely onto another icon -> combine into folder immediately
        if activeDropIntent == .combineFolder, let targetID = activeDropTargetID {
            let folderCallback = onNewFolderCreated
            if store.config.sortOption != .custom {
                store.pages = store.displayedPages()
                store.config.sortOption = .custom
            }
            var createdFolderID: UUID? = nil
            withAnimation(.spring(response: 0.32, dampingFraction: 0.84)) {
                if let outcome = store.combineAppsIntoFolder(sourceAppID: sourceID, targetEntryID: targetID),
                   outcome.isNew {
                    createdFolderID = outcome.folderID
                }
            }
            hasPendingLayoutSave = false
            clearCustomDragStateImmediately()
            if let folderID = createdFolderID {
                folderCallback?(folderID)
            }
            return
        }

        // Case 2: Normal reorder / landing -> smoothly glide single floating icon into destination slot,
        // then swap atomically with the hidden grid slot in the exact same non-animated frame (zero ghost!).
        if hasPendingLayoutSave {
            hasPendingLayoutSave = false
            store.saveLayout()
        }

        let targetPage: Int? = isPagedDrag ? (store.findLocation(ofEntryID: sourceID)?.page ?? state.currentPage) : nil
        let destRect = currentFrameInRoot(for: sourceID, page: targetPage)
        draggedEntryID = nil
        activeDropTargetID = nil
        activeDropIntent = .none

        if let destRect {
            let destCenter = CGPoint(x: destRect.midX, y: destRect.midY)
            isSettlingDrop = true
            withAnimation(.easeOut(duration: 0.15)) {
                floatingCenter = destCenter
                floatingScale = 1.0
            }
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.clearCustomDragStateImmediately()
            }
            settleWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.155, execute: work)
        } else {
            clearCustomDragStateImmediately()
        }
    }

    private func clearCustomDragStateImmediately() {
        settleWorkItem?.cancel()
        settleWorkItem = nil
        var noAnim = Transaction()
        noAnim.disablesAnimations = true
        withTransaction(noAnim) {
            draggedEntryID = nil
            draggedFolderApp = nil
            isDragging = false
            isSettlingDrop = false
            activeDraggedID = nil
            activeDropTargetID = nil
            activeDropIntent = .none
            floatingEntry = nil
            floatingScale = 1.0
        }
        onNewFolderCreated = nil
    }

    private func removeLocalMonitor() {
        if let monitor = localEventMonitor {
            NSEvent.removeMonitor(monitor)
            localEventMonitor = nil
        }
    }

    private func cancelCustomDragArtifacts() {
        removeLocalMonitor()
        settleWorkItem?.cancel()
        settleWorkItem = nil
    }

    private func clearAllDropIntent() {
        if activeDropTargetID != nil { activeDropTargetID = nil }
        if activeDropIntent != .none { activeDropIntent = .none }
    }

    func beginFolderAppDrag(_ app: AppItem, folderID: UUID) {
        cancelCustomDragArtifacts()
        cancelEdgeFlip()
        pendingRevealWorkItem?.cancel()
        pendingRevealWorkItem = nil
        let id = "app:\(app.bundlePath)"
        draggedFolderApp = (app, folderID)
        draggedEntryID = id
        hasPendingLayoutSave = false
        lastLiveMoveTime = 0
        if !isDragging { isDragging = true }
        if activeDropTargetID != nil { activeDropTargetID = nil }
        if activeDropIntent != .none { activeDropIntent = .none }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.draggedEntryID == id else { return }
            if self.activeDraggedID != id {
                self.activeDraggedID = id
            }
        }
    }

    func canPerformLiveMove(cooldown: TimeInterval = 0.14) -> Bool {
        (ProcessInfo.processInfo.systemUptime - lastLiveMoveTime) >= cooldown
    }

    func recordLiveMove() {
        lastLiveMoveTime = ProcessInfo.processInfo.systemUptime
        hasPendingLayoutSave = true
    }

    func updateDrop(targetID: String, intent: DropIntent) {
        if activeDropTargetID == targetID && activeDropIntent == intent { return }
        activeDropTargetID = targetID
        activeDropIntent = intent
    }

    func clearDrop(for targetID: String) {
        guard activeDropTargetID == targetID else { return }
        activeDropTargetID = nil
        activeDropIntent = .none
    }

    func cancelEdgeFlip() {
        pendingEdgeFlipWorkItem?.cancel()
        pendingEdgeFlipWorkItem = nil
    }

    func endDrag(store: LayoutStore? = nil, afterDrop: Bool = false) {
        cancelCustomDragArtifacts()
        cancelEdgeFlip()
        pendingRevealWorkItem?.cancel()
        pendingRevealWorkItem = nil
        currentEdgeDirection = 0
        if hasPendingLayoutSave {
            hasPendingLayoutSave = false
            (store ?? LayoutStore.shared).saveLayout()
        }
        let revealedID = activeDraggedID
        let hadFolderDrag = (draggedFolderApp != nil)
        draggedEntryID = nil
        draggedFolderApp = nil
        onNewFolderCreated = nil

        if afterDrop && hadFolderDrag, let revealedID {
            var noAnim = Transaction()
            noAnim.disablesAnimations = true
            withTransaction(noAnim) {
                if isDragging { isDragging = false }
                if isSettlingDrop { isSettlingDrop = false }
                if floatingEntry != nil { floatingEntry = nil }
                if activeDropTargetID != nil { activeDropTargetID = nil }
                if activeDropIntent != .none { activeDropIntent = .none }
            }
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.activeDraggedID == revealedID else { return }
                var noAnim = Transaction()
                noAnim.disablesAnimations = true
                withTransaction(noAnim) {
                    self.activeDraggedID = nil
                }
                self.pendingRevealWorkItem = nil
            }
            pendingRevealWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: work)
        } else {
            clearCustomDragStateImmediately()
        }
    }

    func intent(for entryID: String) -> DropIntent {
        activeDropTargetID == entryID ? activeDropIntent : .none
    }
}

@MainActor
private final class RenameDialogState: ObservableObject {
    @Published var text: String = ""
}

@MainActor
private final class LaunchpadFocusState: ObservableObject {
    static let shared = LaunchpadFocusState()
    @Published var isSearchFocused: Bool = false
    @Published var isModalTextFocused: Bool = false
    var pendingFocusWorkItem: DispatchWorkItem?
}

/// Isolates focus-state observation so toggling search/modal focus NEVER re-renders LaunchpadView.body
/// or its 100+ icon tiles mid-animation.
private struct IsolatedNoAutoFillTextField: View {
    @ObservedObject var focusState: LaunchpadFocusState
    let focusKeyPath: ReferenceWritableKeyPath<LaunchpadFocusState, Bool>
    let placeholder: String
    @Binding var text: String
    var isFocusable: Bool = true
    var font: NSFont = .systemFont(ofSize: 15)
    var textColor: NSColor = .white
    var placeholderColor: NSColor = NSColor.white.withAlphaComponent(0.45)
    var alignment: NSTextAlignment = .natural
    var onSubmit: (() -> Void)? = nil
    var onPageDelta: ((Int) -> Void)? = nil

    var body: some View {
        NoAutoFillTextField(
            placeholder: placeholder,
            text: $text,
            isFocused: Binding(
                get: { focusState[keyPath: focusKeyPath] },
                set: { newValue in
                    if focusState[keyPath: focusKeyPath] != newValue {
                        focusState[keyPath: focusKeyPath] = newValue
                    }
                }
            ),
            isFocusable: isFocusable,
            font: font,
            textColor: textColor,
            placeholderColor: placeholderColor,
            alignment: alignment,
            onSubmit: onSubmit,
            onPageDelta: onPageDelta
        )
    }
}

struct LaunchpadView: View {
    @ObservedObject var store: LayoutStore
    @ObservedObject var state: OverlayState
    let onDismiss: () -> Void
    let onLaunchApp: (AppItem) -> Void
    let onOpenSettings: () -> Void
    let onOpenAbout: () -> Void
    let onOpenPermissionGuide: () -> Void
    let onRestartApp: () -> Void
    let onQuitApp: () -> Void

    // Held as plain references (not @ObservedObject/@StateObject) so 120Hz drag hover and focus toggles
    // NEVER re-render LaunchpadView.body or rebuild 100+ tiles mid-animation.
    private let dragState = LaunchpadDragState.shared
    private let focusState = LaunchpadFocusState.shared
    private let pagerDragController = NativePagedDragController()
    @StateObject private var renameState = RenameDialogState()

    private var isWindowMode: Bool {
        store.config.displayMode == .window
    }

    private var iconSize: CGFloat {
        if isWindowMode {
            switch store.config.gridDensity {
            case .spacious: return 78
            case .classic: return 70
            case .compact: return 62
            }
        }
        switch store.config.gridDensity {
        case .spacious: return 118
        case .classic: return 108
        case .compact: return 94
        }
    }

    private var activeOpenFolder: FolderItem? {
        guard let id = state.openFolderID else { return nil }
        return store.folder(withID: id)
    }

    private var hasActiveModal: Bool {
        activeOpenFolder != nil
            || state.creatingFolderApps != nil
            || state.renamingFolder != nil
            || state.renamingApp != nil
            || state.uninstallingApp != nil
            || state.uninstallPermissionErrorApp != nil
    }

    var body: some View {
        GeometryReader { geo in
            let winW = min(980, max(680, geo.size.width - 72))
            let winH = min(680, max(500, geo.size.height - 72))
            let folderContainerSize = isWindowMode ? CGSize(width: winW, height: winH) : geo.size

            ZStack {
                // Backdrop (explicitly framed to geo.size so wider wallpapers never push ZStack off-center!)
                if !isWindowMode {
                    WallpaperBackdropView()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                        .ignoresSafeArea()
                        .onTapGesture { handleBackdropTap() }
                } else {
                    Color.black.opacity(0.001)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .ignoresSafeArea()
                        .onTapGesture { handleBackdropTap() }
                }

                // Main Surface (Fullscreen vs Floating Liquid Glass Window)
                Group {
                    if !isWindowMode {
                        fullscreenContent
                    } else {
                        windowContent
                            .frame(width: winW, height: winH)
                            .background(
                                ZStack {
                                    VisualEffectView(
                                        material: .popover,
                                        blendingMode: .behindWindow
                                    )
                                    Color(nsColor: .windowBackgroundColor).opacity(0.64)
                                }
                            )
                            .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
                            .contentShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 26, style: .continuous)
                                    .stroke(Color.primary.opacity(0.14), lineWidth: 0.9)
                            )
                            .shadow(color: .black.opacity(0.22), radius: 34, y: 14)
                            .scaleEffect(state.isAppearing ? 1.0 : 0.96)
                            .opacity(state.isAppearing ? 1.0 : 0.0)
                    }
                }
                .blur(radius: hasActiveModal ? 10 : 0)
                .allowsHitTesting(!hasActiveModal)

                // Folder Modal Overlay + Outside Drag-Out Drop Catcher
                if let folderID = state.openFolderID,
                   let folder = store.folder(withID: folderID) {
                    Color.black.opacity(0.001)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            handleBackdropTap()
                        }
                        .onDrop(
                            of: [.text],
                            delegate: FolderOutsideDropDelegate(
                                folderID: folder.id,
                                currentPage: state.currentPage,
                                dragState: dragState,
                                store: store,
                                state: state
                            )
                        )
                        .zIndex(9)

                    FolderModalView(
                        folder: folder,
                        store: store,
                        state: state,
                        dragState: dragState,
                        currentPage: state.currentPage,
                        isWindowMode: isWindowMode,
                        containerSize: folderContainerSize,
                        onClose: {
                            withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
                                state.openFolderID = nil
                                state.autoFocusFolderTitle = false
                            }
                        },
                        onDismissOverlay: onDismiss,
                        onLaunchApp: onLaunchApp,
                        onRequestRename: { app in
                            renameState.text = store.displayName(for: app)
                            state.renamingApp = app
                        },
                        onRequestUninstall: { app in
                            state.uninstallingApp = app
                        }
                    )
                    .transition(.scale(scale: 0.88).combined(with: .opacity))
                    .zIndex(10)
                }

                // Create Custom Folder Modal (from long-press multi-select or context menu)
                if let apps = state.creatingFolderApps {
                    createFolderModal(for: apps)
                        .transition(.scale(scale: 0.92).combined(with: .opacity))
                        .zIndex(18)
                }

                // Rename Folder Modal
                if let folder = state.renamingFolder {
                    renameFolderModal(for: folder)
                        .transition(.scale(scale: 0.92).combined(with: .opacity))
                        .zIndex(19)
                }

                // Rename App Modal
                if let app = state.renamingApp {
                    renameModal(for: app)
                        .transition(.scale(scale: 0.92).combined(with: .opacity))
                        .zIndex(20)
                }

                // Smart Clean Uninstaller Modal
                if let app = state.uninstallingApp {
                    SmartUninstallModalView(
                        app: app,
                        displayName: store.displayName(for: app),
                        onCancel: { state.uninstallingApp = nil },
                        onRestartApp: onRestartApp,
                        onConfirmUninstall: { selectedURLs in
                            performSmartUninstall(app: app, urls: selectedURLs)
                        }
                    )
                    .id(app.bundlePath)
                    .transition(.scale(scale: 0.92).combined(with: .opacity))
                    .zIndex(25)
                }

                // Uninstall Permission Guide Modal
                if let app = state.uninstallPermissionErrorApp {
                    uninstallPermissionModal(for: app)
                        .transition(.scale(scale: 0.92).combined(with: .opacity))
                        .zIndex(30)
                }

                // Pure-SwiftUI floating dragged icon overlay (zero AppKit NSDraggingSession -> zero landing ghost)
                FloatingDraggedTileOverlay(dragState: dragState, store: store)
                    .frame(width: geo.size.width, height: geo.size.height)
                    .zIndex(50)
            }
            .coordinateSpace(name: "launchpadRoot")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onChange(of: state.isAppearing) { _, appearing in
            focusState.pendingFocusWorkItem?.cancel()
            focusState.pendingFocusWorkItem = nil
            if appearing {
                let work = DispatchWorkItem {
                    if state.isAppearing && !hasActiveModal {
                        focusState.isSearchFocused = true
                    }
                }
                focusState.pendingFocusWorkItem = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.04, execute: work)
            } else {
                focusState.isSearchFocused = false
                focusState.isModalTextFocused = false
                dragState.endDrag()
            }
        }
        .onChange(of: hasActiveModal) { _, active in
            if active {
                focusState.isSearchFocused = false
            } else {
                focusState.isModalTextFocused = false
            }
        }
    }

    private func handleBackdropTap() {
        dragState.endDrag()
        if state.uninstallPermissionErrorApp != nil {
            state.uninstallPermissionErrorApp = nil
        } else if state.uninstallingApp != nil {
            state.uninstallingApp = nil
        } else if state.creatingFolderApps != nil {
            state.creatingFolderApps = nil
        } else if state.renamingFolder != nil {
            state.renamingFolder = nil
        } else if state.renamingApp != nil {
            state.renamingApp = nil
        } else if state.openFolderID != nil {
            withAnimation(.spring(response: 0.25, dampingFraction: 0.88)) {
                state.openFolderID = nil
                state.autoFocusFolderTitle = false
            }
        } else if state.isJiggleMode {
            withAnimation(.easeOut(duration: 0.18)) {
                state.isJiggleMode = false
                state.selectedAppPathsForFolder = []
            }
        } else {
            onDismiss()
        }
    }

    private func handleGridEmptySpaceTap() {
        dragState.endDrag()
        if hasActiveModal || state.isJiggleMode || !isWindowMode {
            handleBackdropTap()
        }
    }


    private func openCreateFolderModalForSelection() {
        let apps = state.selectedAppPathsForFolder.compactMap { store.app(withBundlePath: $0) }
        guard !apps.isEmpty else { return }
        renameState.text = L10n.newFolder
        state.creatingFolderApps = apps
    }

    // MARK: - Fullscreen Layout

    private var fullscreenContent: some View {
        let displayedPages = store.displayedPages()
        let safePage = min(max(0, state.currentPage), max(0, displayedPages.count - 1))

        return VStack(spacing: 0) {
            ZStack {
                fullscreenSearchBar
                if state.isJiggleMode && state.selectedAppPathsForFolder.count >= 2 {
                    HStack(spacing: 10) {
                        Spacer()
                        Button {
                            openCreateFolderModalForSelection()
                        } label: {
                            Label("\(L10n.mergeToFolder) (\(state.selectedAppPathsForFolder.count))", systemImage: "folder.badge.plus")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 8)
                                .background(
                                    LiquidGlassSurface(
                                        cornerRadius: 16,
                                        style: .regular,
                                        tintColor: NSColor.systemGreen.withAlphaComponent(0.38),
                                        isInteractive: true
                                    )
                                )
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.trailing, 56)
                }
            }
            .padding(.top, 42)
            .padding(.bottom, 18)
            .offset(y: state.isAppearing ? 0 : (state.isExiting ? -34 : -16))
            .scaleEffect(state.isAppearing ? 1.0 : (state.isExiting ? 1.10 : 1.04))
            .opacity(state.isAppearing ? 1.0 : 0.0)
            .animation(
                state.isAppearing
                    ? .spring(response: 0.26, dampingFraction: 0.88)
                    : .timingCurve(0.22, 0.0, 0.36, 1.0, duration: 0.20),
                value: state.isAppearing
            )
            .zIndex(20)

            if !state.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                searchResultsGrid
            } else {
                // Fullscreen mode always uses paged browsing (scroll mode is restricted to Window mode)
                pagedGrid(displayedPages: displayedPages, safePage: safePage)
            }

            if state.searchText.isEmpty && displayedPages.count > 1 {
                pageIndicator(pageCount: displayedPages.count, activePage: safePage)
                    .padding(.top, 6)
                    .padding(.bottom, 28)
                    .offset(y: state.isAppearing ? 0 : (state.isExiting ? 34 : 24))
                    .opacity(state.isAppearing ? 1.0 : 0.0)
                    .animation(
                        state.isAppearing
                            ? .spring(response: 0.26, dampingFraction: 0.88)
                            : .timingCurve(0.22, 0.0, 0.36, 1.0, duration: 0.19),
                        value: state.isAppearing
                    )
            } else {
                Spacer().frame(height: 24)
            }
        }
        .background(
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { handleBackdropTap() }
        )
    }

    // MARK: - Floating Window Layout (LaunchOS-style)

    private var windowContent: some View {
        let displayedPages = store.displayedPages()
        let safePage = min(max(0, state.currentPage), max(0, displayedPages.count - 1))

        return VStack(spacing: 0) {
            // Integrated full-width top search header bar
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 17, weight: .regular))
                    .foregroundColor(.secondary)

                IsolatedNoAutoFillTextField(
                    focusState: focusState,
                    focusKeyPath: \.isSearchFocused,
                    placeholder: L10n.searchPlaceholder,
                    text: $state.searchText,
                    isFocusable: state.isAppearing && !hasActiveModal,
                    font: .systemFont(ofSize: 17),
                    textColor: .labelColor,
                    placeholderColor: .placeholderTextColor,
                    onSubmit: {
                        let matches = store.searchApps(query: state.searchText)
                        if let first = matches.first {
                            onLaunchApp(first)
                        }
                    },
                    onPageDelta: { delta in
                        OverlayWindowController.shared.stepPage(delta: delta)
                    }
                )

                if !state.searchText.isEmpty {
                    Button {
                        state.searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 15))
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain)
                }

                if state.isJiggleMode && state.selectedAppPathsForFolder.count >= 2 {
                    Button {
                        openCreateFolderModalForSelection()
                    } label: {
                        Label("\(L10n.mergeToFolder) (\(state.selectedAppPathsForFolder.count))", systemImage: "folder.badge.plus")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 5)
                            .background(Color.green)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }

                HStack(spacing: 6) {
                    browseStyleToggleButton(iconColor: .secondary, buttonSize: 26, symbolSize: 15.5)
                    displayModeToggleButton(iconColor: .secondary, buttonSize: 26, symbolSize: 15.5)
                    moreOptionsMenu(iconColor: .secondary, buttonSize: 26, symbolSize: 19)
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 14)
            .offset(y: state.isAppearing ? 0 : -14)
            .opacity(state.isAppearing ? 1.0 : 0.0)
            .zIndex(20)

            Rectangle()
                .fill(Color.primary.opacity(0.09))
                .frame(height: 1)

            // App Grid Content
            if !state.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                searchResultsGrid
                    .padding(.top, 10)
            } else if store.config.browseStyle == .scroll {
                scrollableGrid
                    .padding(.top, 8)
            } else {
                pagedGrid(displayedPages: displayedPages, safePage: safePage)
                    .padding(.top, 16)
            }

            Spacer(minLength: 4)

            // Minimal Page Indicator Dots at bottom
            if state.searchText.isEmpty && store.config.browseStyle == .paged && displayedPages.count > 1 {
                HStack(spacing: 8) {
                    ForEach(0..<displayedPages.count, id: \.self) { idx in
                        Circle()
                            .fill(idx == safePage ? Color.primary.opacity(0.75) : Color.primary.opacity(0.22))
                            .frame(width: 7, height: 7)
                            .onTapGesture {
                                withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) {
                                    state.currentPage = idx
                                }
                            }
                    }
                }
                .padding(.bottom, 16)
                .offset(y: state.isAppearing ? 0 : 12)
                .opacity(state.isAppearing ? 1.0 : 0.0)
            } else {
                Spacer().frame(height: 14)
            }
        }
        .background(
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture {
                    if state.isJiggleMode || hasActiveModal {
                        handleBackdropTap()
                    }
                }
        )
    }


    // MARK: - Fullscreen Search Bar + Right "..." Settings Menu

    private var fullscreenSearchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(.white.opacity(0.78))

            IsolatedNoAutoFillTextField(
                focusState: focusState,
                focusKeyPath: \.isSearchFocused,
                placeholder: L10n.searchPlaceholder,
                text: $state.searchText,
                isFocusable: state.isAppearing && !hasActiveModal,
                font: .systemFont(ofSize: 15),
                textColor: .white,
                placeholderColor: NSColor.white.withAlphaComponent(0.45),
                onSubmit: {
                    let matches = store.searchApps(query: state.searchText)
                    if let first = matches.first {
                        onLaunchApp(first)
                    }
                },
                onPageDelta: { delta in
                    OverlayWindowController.shared.stepPage(delta: delta)
                }
            )

            if !state.searchText.isEmpty {
                Button {
                    state.searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundColor(.white.opacity(0.68))
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 4) {
                displayModeToggleButton(iconColor: .white.opacity(0.78), buttonSize: 22, symbolSize: 13)
                moreOptionsMenu(iconColor: .white.opacity(0.78), buttonSize: 22, symbolSize: 16.5)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .frame(width: 400)
        .contentShape(Capsule(style: .continuous))
        .onTapGesture {
            if state.isAppearing && !hasActiveModal {
                focusState.isSearchFocused = true
            }
        }
        .background(
            // GPU-composited dark frosted capsule avoids NSGlassEffectView's 1-frame cold-launch white backing flash
            Capsule(style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color.black.opacity(0.36), Color.black.opacity(0.26)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .overlay(
                    Capsule(style: .continuous)
                        .fill(Color.white.opacity(0.08))
                )
                .overlay(
                    Capsule(style: .continuous)
                        .stroke(Color.white.opacity(0.22), lineWidth: 0.8)
                )
                .shadow(color: .black.opacity(0.24), radius: 16, y: 6)
        )
    }


    private func browseStyleToggleButton(iconColor: Color, buttonSize: CGFloat, symbolSize: CGFloat) -> some View {
        let isScroll = (store.config.browseStyle == .scroll)
        let targetStyle: BrowseStyle = isScroll ? .paged : .scroll
        let symbolName = isScroll ? "rectangle.split.2x1" : "rectangle.grid.1x2"
        let helpText = isScroll
            ? L10n.t("切换到分页浏览", "Switch to Paged Mode")
            : L10n.t("切换到滚动浏览", "Switch to Scroll Mode")

        return Button {
            withAnimation(.easeInOut(duration: 0.2)) {
                store.config.browseStyle = targetStyle
            }
        } label: {
            Image(systemName: symbolName)
                .font(.system(size: symbolSize, weight: .medium))
                .foregroundColor(iconColor)
                .frame(width: buttonSize, height: buttonSize)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .modifier(InstantHoverTooltip(text: helpText, isWindowMode: isWindowMode, alignment: .bottom))
        .accessibilityLabel(helpText)
    }

    private func displayModeToggleButton(iconColor: Color, buttonSize: CGFloat, symbolSize: CGFloat) -> some View {
        let targetMode: DisplayMode = isWindowMode ? .fullscreen : .window
        let symbolName = isWindowMode
            ? "arrow.up.left.and.arrow.down.right"
            : "arrow.down.right.and.arrow.up.left"
        let helpText = isWindowMode
            ? L10n.t("切换全屏模式", "Switch to Fullscreen Mode")
            : L10n.t("切换窗口模式", "Switch to Window Mode")

        return Button {
            OverlayWindowController.shared.switchDisplayMode(to: targetMode)
        } label: {
            Image(systemName: symbolName)
                .font(.system(size: symbolSize, weight: .medium))
                .foregroundColor(iconColor)
                .frame(width: buttonSize, height: buttonSize)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .modifier(InstantHoverTooltip(text: helpText, isWindowMode: isWindowMode, alignment: .bottom))
        .accessibilityLabel(helpText)
    }

    private func moreOptionsMenu(iconColor: Color, buttonSize: CGFloat, symbolSize: CGFloat) -> some View {
        MoreOptionsMenuButton(
            iconColor: iconColor,
            buttonSize: buttonSize,
            symbolSize: symbolSize,
            isWindowMode: isWindowMode,
            tooltipText: L10n.t("更多选项与设置", "More Options & Settings"),
            buildMenu: { buildMoreOptionsNSMenu() }
        )
    }

    private func buildMoreOptionsNSMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        if !isWindowMode {
            menu.appearance = NSAppearance(named: .darkAqua)
        }

        let aboutItem = ActionMenuItem(
            title: L10n.t("关于 App Basket", "About App Basket"),
            symbolName: "info.circle",
            handler: { onOpenAbout() }
        )
        menu.addItem(aboutItem)

        let settingsItem = ActionMenuItem(
            title: L10n.settings,
            symbolName: "gearshape",
            keyEquivalent: ",",
            modifiers: [.command],
            handler: { onOpenSettings() }
        )
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        // Sort By Submenu
        let sortRoot = NSMenuItem(title: "\(L10n.sortBy) (\(store.config.sortOption.shortTitle))", action: nil, keyEquivalent: "")
        let sortMenu = NSMenu()
        sortMenu.addItem(makeSortMenuItem(.custom, title: L10n.sortCustom))

        let sortNameRoot = NSMenuItem(title: L10n.sortName, action: nil, keyEquivalent: "")
        let sortNameMenu = NSMenu()
        sortNameMenu.addItem(makeSortMenuItem(.nameAsc, title: L10n.sortNameAsc))
        sortNameMenu.addItem(makeSortMenuItem(.nameDesc, title: L10n.sortNameDesc))
        sortNameRoot.submenu = sortNameMenu
        sortMenu.addItem(sortNameRoot)

        let sortDateRoot = NSMenuItem(title: L10n.sortDateAdded, action: nil, keyEquivalent: "")
        let sortDateMenu = NSMenu()
        sortDateMenu.addItem(makeSortMenuItem(.dateAddedDesc, title: L10n.sortDateNewest))
        sortDateMenu.addItem(makeSortMenuItem(.dateAddedAsc, title: L10n.sortDateOldest))
        sortDateRoot.submenu = sortDateMenu
        sortMenu.addItem(sortDateRoot)

        let sortLastUsedRoot = NSMenuItem(title: L10n.sortLastUsed, action: nil, keyEquivalent: "")
        let sortLastUsedMenu = NSMenu()
        sortLastUsedMenu.addItem(makeSortMenuItem(.lastUsedDesc, title: L10n.sortLastUsedRecent))
        sortLastUsedMenu.addItem(makeSortMenuItem(.lastUsedAsc, title: L10n.sortLastUsedOldest))
        sortLastUsedRoot.submenu = sortLastUsedMenu
        sortMenu.addItem(sortLastUsedRoot)

        let sortMostUsedRoot = NSMenuItem(title: L10n.sortMostUsed, action: nil, keyEquivalent: "")
        let sortMostUsedMenu = NSMenu()
        sortMostUsedMenu.addItem(makeSortMenuItem(.mostUsedDesc, title: L10n.sortMostUsedHigh))
        sortMostUsedMenu.addItem(makeSortMenuItem(.mostUsedAsc, title: L10n.sortMostUsedLow))
        sortMostUsedRoot.submenu = sortMostUsedMenu
        sortMenu.addItem(sortMostUsedRoot)

        sortRoot.submenu = sortMenu
        menu.addItem(sortRoot)

        menu.addItem(.separator())

        // Display Mode Submenu
        let displayRoot = NSMenuItem(title: L10n.displayMode, action: nil, keyEquivalent: "")
        let displayMenu = NSMenu()
        for mode in DisplayMode.allCases {
            let item = ActionMenuItem(title: mode.title) {
                OverlayWindowController.shared.switchDisplayMode(to: mode)
            }
            item.state = (store.config.displayMode == mode) ? .on : .off
            displayMenu.addItem(item)
        }
        displayRoot.submenu = displayMenu
        menu.addItem(displayRoot)

        // Browse Style Submenu (Window mode only; Fullscreen is always Paged)
        if isWindowMode {
            let browseRoot = NSMenuItem(title: L10n.browseStyle, action: nil, keyEquivalent: "")
            let browseMenu = NSMenu()
            for style in BrowseStyle.allCases {
                let item = ActionMenuItem(title: style.title) {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        store.config.browseStyle = style
                    }
                }
                item.state = (store.config.browseStyle == style) ? .on : .off
                browseMenu.addItem(item)
            }
            browseRoot.submenu = browseMenu
            menu.addItem(browseRoot)
        }

        menu.addItem(.separator())

        // Tidy Layout Submenu
        let tidyRoot = NSMenuItem(title: L10n.tidyLayout, action: nil, keyEquivalent: "")
        let tidyMenu = NSMenu()
        tidyMenu.autoenablesItems = false
        let tidyTips = [
            L10n.t("默认已开启自由拖拽排序：", "Drag-to-reorder is always on:"),
            L10n.t("• 轻按住应用图标片刻即可提起并拖动排序", "• Press and hold an app briefly to lift and reorder"),
            L10n.t("• 拖动到图标正中央可合并为文件夹", "• Drop onto the center of an icon to create a folder"),
            L10n.t("• 拖动到屏幕左/右边缘可自动翻页跨页移动", "• Drag to the left/right screen edge to move across pages"),
            L10n.t("• 直接左右拖动鼠标可顺滑切换应用页面", "• Click and drag left/right anywhere to switch pages")
        ]
        for tip in tidyTips {
            let tipItem = NSMenuItem(title: tip, action: nil, keyEquivalent: "")
            tipItem.isEnabled = false
            tidyMenu.addItem(tipItem)
        }
        tidyMenu.addItem(.separator())
        tidyMenu.addItem(ActionMenuItem(title: L10n.t("压缩空位并整理各页", "Compact Empty Slots Across Pages")) {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) {
                store.tidyLayout()
                state.currentPage = 0
            }
        })
        tidyRoot.submenu = tidyMenu
        menu.addItem(tidyRoot)

        // Reset to Default Order (plain text, no left icon)
        menu.addItem(ActionMenuItem(title: L10n.t("恢复默认排序", "Reset to Default Order")) {
            resetToDefaultOrder()
        })

        menu.addItem(.separator())

        // Launch at Login (no left icon, classic Apple Settings NSSwitch on the right)
        let currentLaunchAtLogin = (SMAppService.mainApp.status == .enabled)
        state.launchAtLogin = currentLaunchAtLogin
        let launchItem = NSMenuItem()
        launchItem.view = MenuSwitchRowView(
            title: L10n.launchAtLogin,
            isOn: currentLaunchAtLogin,
            onToggle: { _ in
                toggleLaunchAtLogin()
                return state.launchAtLogin
            }
        )
        menu.addItem(launchItem)

        menu.addItem(ActionMenuItem(title: L10n.permissionsGuide) {
            onOpenPermissionGuide()
        })

        menu.addItem(ActionMenuItem(title: L10n.rescanApps) {
            IconCache.shared.clear()
            store.rescanApps(preserveLayout: true)
        })

        menu.addItem(.separator())

        menu.addItem(ActionMenuItem(title: L10n.restart) {
            onRestartApp()
        })

        menu.addItem(ActionMenuItem(
            title: L10n.quit,
            keyEquivalent: "q",
            modifiers: [.command],
            handler: { onQuitApp() }
        ))

        return menu
    }

    private func makeSortMenuItem(_ option: SortOption, title: String) -> NSMenuItem {
        let item = ActionMenuItem(title: title) {
            withAnimation(.easeInOut(duration: 0.2)) {
                store.config.sortOption = option
                state.currentPage = 0
            }
        }
        item.state = (store.config.sortOption == option) ? .on : .off
        return item
    }

    private func resetToDefaultOrder() {
        IconCache.shared.clear()
        dragState.endDrag()
        withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) {
            store.resetToDefaultLayout()
            state.openFolderID = nil
            state.autoFocusFolderTitle = false
            state.isJiggleMode = false
            state.selectedAppPathsForFolder = []
            state.currentPage = 0
        }
    }

    private func toggleLaunchAtLogin() {
        let currentlyEnabled = (SMAppService.mainApp.status == .enabled)
        do {
            if currentlyEnabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            // Registration requires the app bundle to be in /Applications on some macOS versions
        }
        state.launchAtLogin = (SMAppService.mainApp.status == .enabled)
    }



    // MARK: - Paged Grid (Native Apple NSScrollView + ViewAligned ScrollTargetBehavior)

    private func pagedGrid(displayedPages: [[GridEntry]], safePage: Int) -> some View {
        let colCount = store.config.gridDensity.columns
        let rowCount = max(1, store.config.gridDensity.rows)
        let columns = Array(
            repeating: GridItem(.flexible(minimum: isWindowMode ? 76 : 108, maximum: isWindowMode ? 136 : 210), spacing: isWindowMode ? 8 : 16),
            count: colCount
        )

        return GeometryReader { pagerGeo in
            let pageW = max(1, pagerGeo.size.width)
            let pageH = max(1, pagerGeo.size.height)
            let verticalInset: CGFloat = isWindowMode ? 4 : max(10, min(26, pageH * 0.025))
            let usableH = max(1, pageH - verticalInset * 2)
            let labelAllowance: CGFloat = isWindowMode ? 30 : 32
            let effectiveIconSize: CGFloat = {
                guard !isWindowMode else { return iconSize }
                let minRowGap: CGFloat = 14
                let maxByHeight = floor((usableH - CGFloat(max(0, rowCount - 1)) * minRowGap) / CGFloat(rowCount) - labelAllowance)
                return min(iconSize, max(64, maxByHeight))
            }()
            let approxTileH = effectiveIconSize + labelAllowance
            let rowSpacing: CGFloat = {
                if isWindowMode { return 14 }
                guard rowCount > 1 else { return 24 }
                let ideal = (usableH - CGFloat(rowCount) * approxTileH) / CGFloat(rowCount - 1)
                return min(38, max(16, ideal))
            }()
            let gridBlockHeight = CGFloat(rowCount) * approxTileH + CGFloat(max(0, rowCount - 1)) * rowSpacing
            let horizontalPadding: CGFloat = isWindowMode ? 28 : max(60, pageW * 0.068)
            let gridMaxWidth: CGFloat = isWindowMode ? .infinity : min(pageW, 1560)

            let contentSignature: Int = {
                var h = Hasher()
                h.combine(store.layoutMutationCount)
                h.combine(store.iconRefreshGeneration)
                h.combine(store.config.gridDensity)
                h.combine(store.config.sortOption)
                h.combine(store.config.displayMode)
                h.combine(state.isJiggleMode)
                h.combine(state.selectedAppPathsForFolder)
                h.combine(hasActiveModal)
                h.combine(Int(pageW.rounded()))
                h.combine(Int(pageH.rounded()))
                h.combine(displayedPages.count)
                return h.finalize()
            }()
            let activeAnimationToken = (state.isAppearing ? 1 : 0) | (state.isExiting ? 2 : 0)

            ZStack(alignment: .center) {
                NativePagedContainer(
                    pageCount: displayedPages.count,
                    currentPage: safePage,
                    layoutRevision: store.layoutMutationCount,
                    contentSignature: contentSignature,
                    activeAnimationToken: activeAnimationToken,
                    isInteractionEnabled: !hasActiveModal,
                    dragController: pagerDragController,
                    onPageChanged: { newPage in
                        if state.currentPage != newPage {
                            state.currentPage = newPage
                        }
                    }
                ) { pageIdx in
                    let pageEntries = displayedPages.indices.contains(pageIdx) ? displayedPages[pageIdx] : []
                    ZStack(alignment: isWindowMode ? .top : .center) {
                        Color.clear
                            .frame(width: pageW, height: pageH)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                handleGridEmptySpaceTap()
                            }
                            .gesture(
                                DragGesture(minimumDistance: 6, coordinateSpace: .global)
                                    .onChanged { value in
                                        guard !dragState.isDragging, displayedPages.count > 1 else { return }
                                        pagerDragController.handleMouseDragChanged(
                                            translationX: value.translation.width,
                                            translationY: value.translation.height
                                        )
                                    }
                                    .onEnded { value in
                                        guard !dragState.isDragging, displayedPages.count > 1 else { return }
                                        pagerDragController.handleMouseDragEnded(
                                            translationX: value.translation.width,
                                            predictedEndTranslationX: value.predictedEndTranslation.width
                                        )
                                    }
                            )

                        LazyVGrid(columns: columns, spacing: rowSpacing) {
                            ForEach(Array(pageEntries.enumerated()), id: \.element.id) { index, entry in
                                makeTile(
                                    entry: entry,
                                    page: pageIdx,
                                    activePage: safePage,
                                    totalPages: displayedPages.count,
                                    index: index,
                                    tileIconSize: effectiveIconSize
                                )
                            }
                        }
                        .animation(.spring(response: 0.36, dampingFraction: 0.84), value: pageEntries.map(\.id))
                        .padding(.horizontal, horizontalPadding)
                        .frame(maxWidth: gridMaxWidth)
                        .frame(height: isWindowMode ? pageH : min(pageH, gridBlockHeight), alignment: .top)
                    }
                    .coordinateSpace(name: "pageCanvas")
                    .frame(width: pageW, height: pageH, alignment: isWindowMode ? .top : .center)
                }
                .frame(width: pageW, height: pageH)
            }
            .background(PagerFrameReporter(frame: pagerGeo.frame(in: .named("launchpadRoot")), dragState: dragState))
            .frame(width: pageW, height: pageH, alignment: .center)
        }
        .clipped()
        .contentShape(Rectangle())
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }

    // MARK: - Scrollable Grid (Browse Style: Scroll)

    private var scrollableGrid: some View {
        let entries = store.displayedFlatEntries()
        let colCount = store.config.gridDensity.columns
        let columns = Array(
            repeating: GridItem(.flexible(minimum: isWindowMode ? 76 : 108, maximum: isWindowMode ? 136 : 210), spacing: isWindowMode ? 8 : 16),
            count: colCount
        )

        return ScrollView {
            ZStack(alignment: .top) {
                Color.clear
                    .frame(maxWidth: .infinity, minHeight: 520)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        handleGridEmptySpaceTap()
                    }

                LazyVGrid(columns: columns, spacing: isWindowMode ? 14 : 24) {
                    ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                        makeTile(entry: entry, page: nil, index: index)
                    }
                }
                .animation(.spring(response: 0.36, dampingFraction: 0.84), value: entries.map(\.id))
                .padding(.horizontal, isWindowMode ? 28 : 88)
                .padding(.vertical, 12)
                .frame(maxWidth: isWindowMode ? .infinity : 1480)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func makeTile(
        entry: GridEntry,
        page: Int?,
        activePage: Int? = nil,
        totalPages: Int = 1,
        index: Int,
        tileIconSize: CGFloat? = nil
    ) -> some View {
        let resolvedIconSize = tileIconSize ?? iconSize
        let isSelectedForFolder: Bool = {
            if case .app(let app) = entry {
                return state.selectedAppPathsForFolder.contains(app.bundlePath)
            }
            return false
        }()

        // Only animate tiles on the currently visible page in Fullscreen mode.
        // Off-screen pages and Window mode (which already animates its floating glass container cleanly)
        // skip per-tile radial transforms, slashing open/exit CPU & GPU animation cost by ~75%.
        let colCount = max(1, store.config.gridDensity.columns)
        let rowCount = max(1, store.config.gridDensity.rows)
        let shouldAnimateEntry: Bool = !isWindowMode && ((page != nil) ? (page == activePage) : (index < colCount * rowCount))
        let col = index % colCount
        let row = min(index / colCount, rowCount - 1)
        let centerCol = CGFloat(colCount - 1) / 2.0
        let centerRow = CGFloat(rowCount - 1) / 2.0
        let nx = CGFloat(col) - centerCol
        let ny = CGFloat(row) - centerRow
        let radialDist = hypot(nx, ny)
        let isFullscreenExit = (!isWindowMode && state.isExiting)
        let spreadX: CGFloat = isFullscreenExit ? 96 : 42
        let spreadY: CGFloat = isFullscreenExit ? 78 : 36
        let initialScale: CGFloat = isFullscreenExit
            ? (1.24 + min(0.14, radialDist * 0.032))
            : (1.14 + min(0.08, radialDist * 0.02))
        let maxDist = hypot(centerCol, centerRow)
        let entryDelay = state.isAppearing ? Double(radialDist) * 0.0035 : 0.0
        let exitDelay = isFullscreenExit ? Double(max(0, maxDist - radialDist)) * 0.003 : 0.0
        let isVisible = state.isAppearing || !shouldAnimateEntry

        return GridEntryTile(
            entry: entry,
            store: store,
            currentPage: page,
            iconSize: resolvedIconSize,
            isWindowMode: isWindowMode,
            isJiggleMode: state.isJiggleMode,
            isSelectedForFolder: isSelectedForFolder,
            jigglePhase: index % 2 == 0 ? 1.0 : -1.0,
            dragState: dragState,
            pagerDragController: page != nil ? pagerDragController : nil,
            pageCount: totalPages,
            onBeginCustomDrag: {
                dragState.beginCustomDrag(
                    entry: entry,
                    iconSize: resolvedIconSize,
                    isWindowMode: isWindowMode,
                    initialPage: page,
                    store: store,
                    state: state,
                    onNewFolderCreated: { folderID in
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                            state.selectedAppPathsForFolder = []
                            state.autoFocusFolderTitle = true
                            state.openFolderID = folderID
                        }
                    }
                )
            },
            onTap: {
                dragState.endDrag()
                if state.isJiggleMode {
                    switch entry {
                    case .app(let app):
                        state.toggleSelectionForFolder(bundlePath: app.bundlePath)
                    case .folder(let folder):
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                            state.openFolderID = folder.id
                        }
                    }
                    return
                }
                switch entry {
                case .app(let app):
                    onLaunchApp(app)
                case .folder(let folder):
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                        state.openFolderID = folder.id
                    }
                }
            },
            onDismissOverlay: onDismiss,
            onRequestRename: { app in
                renameState.text = store.displayName(for: app)
                state.renamingApp = app
            },
            onRequestRenameFolder: { folder in
                renameState.text = folder.name
                state.renamingFolder = folder
            },
            onRequestCreateFolderWithApp: { app in
                renameState.text = L10n.newFolder
                state.creatingFolderApps = [app]
            },
            onRequestUninstall: { app in
                state.uninstallingApp = app
            }
        )
        .background(TileFrameReporter(entryID: entry.id, page: page, dragState: dragState))
        .scaleEffect(isVisible ? 1.0 : initialScale)
        .offset(
            x: isVisible ? 0 : nx * spreadX,
            y: isVisible ? 0 : ny * spreadY
        )
        .opacity(isVisible ? 1.0 : 0.0)
        .animation(
            shouldAnimateEntry
                ? (state.isAppearing
                    ? .spring(response: 0.25, dampingFraction: 0.88).delay(entryDelay)
                    : (isFullscreenExit
                        ? .timingCurve(0.22, 0.0, 0.36, 1.0, duration: 0.20).delay(exitDelay)
                        : .easeIn(duration: 0.14)))
                : nil,
            value: state.isAppearing
        )
    }


    // MARK: - Search Results Grid

    private var searchResultsGrid: some View {
        let matches = store.searchApps(query: state.searchText)
        let columns = Array(
            repeating: GridItem(.flexible(minimum: isWindowMode ? 76 : 108, maximum: isWindowMode ? 136 : 210), spacing: isWindowMode ? 8 : 16),
            count: store.config.gridDensity.columns
        )

        return Group {
            if matches.isEmpty {
                VStack(spacing: 12) {
                    Spacer()
                    Image(systemName: "app.dashed")
                        .font(.system(size: 44, weight: .thin))
                        .foregroundColor(isWindowMode ? .secondary.opacity(0.6) : .white.opacity(0.45))
                    Text(L10n.noMatchingApps)
                        .font(.system(size: 16))
                        .foregroundColor(isWindowMode ? .secondary : .white.opacity(0.65))
                    Spacer()
                }
            } else {
                ScrollView {
                    ZStack(alignment: .top) {
                        Color.clear
                            .frame(maxWidth: .infinity, minHeight: 520)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                handleGridEmptySpaceTap()
                            }

                        LazyVGrid(columns: columns, spacing: isWindowMode ? 14 : 26) {
                            ForEach(Array(matches.enumerated()), id: \.element.id) { idx, app in
                                GridEntryTile(
                                    entry: .app(app),
                                    store: store,
                                    currentPage: nil,
                                    iconSize: iconSize,
                                    isWindowMode: isWindowMode,
                                    isJiggleMode: state.isJiggleMode,
                                    isSelectedForFolder: state.selectedAppPathsForFolder.contains(app.bundlePath),
                                    jigglePhase: idx % 2 == 0 ? 1.0 : -1.0,
                                    dragState: nil,
                                    onTap: {
                                        if state.isJiggleMode {
                                            state.toggleSelectionForFolder(bundlePath: app.bundlePath)
                                        } else {
                                            onLaunchApp(app)
                                        }
                                    },
                                    onDismissOverlay: onDismiss,
                                    onRequestRename: { a in
                                        renameState.text = store.displayName(for: a)
                                        state.renamingApp = a
                                    },
                                    onRequestRenameFolder: { _ in },
                                    onRequestCreateFolderWithApp: { a in
                                        renameState.text = L10n.newFolder
                                        state.creatingFolderApps = [a]
                                    },
                                    onRequestUninstall: { a in
                                        state.uninstallingApp = a
                                    }
                                )
                            }
                        }
                        .padding(.horizontal, isWindowMode ? 28 : 88)
                        .padding(.vertical, 12)
                        .frame(maxWidth: isWindowMode ? .infinity : 1480)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Fullscreen Page Indicator

    private func pageIndicator(pageCount: Int, activePage: Int) -> some View {
        HStack(spacing: 10) {
            ForEach(0..<pageCount, id: \.self) { idx in
                Circle()
                    .fill(idx == activePage ? Color.white : Color.white.opacity(0.38))
                    .frame(width: 7.5, height: 7.5)
                    .scaleEffect(idx == activePage ? 1.18 : 1.0)
                    .shadow(color: .black.opacity(0.30), radius: 3, y: 1)
                    .onTapGesture {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) {
                            state.currentPage = idx
                        }
                    }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
    }

    // MARK: - Create Custom Folder Modal

    private func createFolderModal(for apps: [AppItem]) -> some View {
        VStack(spacing: 16) {
            // Preview of apps being grouped
            HStack(spacing: -8) {
                ForEach(Array(apps.prefix(4))) { app in
                    Image(nsImage: IconCache.shared.icon(for: app.bundlePath))
                        .resizable()
                        .frame(width: 44, height: 44)
                        .shadow(color: .black.opacity(0.28), radius: 4, y: 2)
                }
            }

            Text(L10n.newFolder)
                .font(.system(size: 17, weight: .semibold))
                .foregroundColor(.white)

            IsolatedNoAutoFillTextField(
                focusState: focusState,
                focusKeyPath: \.isModalTextFocused,
                placeholder: L10n.folderNamePlaceholder,
                text: $renameState.text,
                font: .systemFont(ofSize: 15),
                textColor: .white,
                placeholderColor: NSColor.white.withAlphaComponent(0.45),
                onSubmit: {
                    confirmCreateFolder(apps: apps)
                }
            )
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.white.opacity(0.14))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(Color.white.opacity(0.28), lineWidth: 0.8)
                    )
            )

            Text(L10n.createFolderHint)
                .font(.system(size: 11.5))
                .foregroundColor(.white.opacity(0.68))
                .multilineTextAlignment(.center)

            HStack(spacing: 12) {
                Spacer()
                Button(L10n.cancel) {
                    state.creatingFolderApps = nil
                }
                .buttonStyle(.bordered)

                Button(L10n.confirm) {
                    confirmCreateFolder(apps: apps)
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(24)
        .frame(width: 360)
        .background(
            LiquidGlassSurface(
                cornerRadius: 24,
                style: .regular,
                tintColor: NSColor.black.withAlphaComponent(0.30),
                isInteractive: false
            )
            .shadow(color: .black.opacity(0.45), radius: 30, y: 12)
        )
        .onAppear {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                focusState.isModalTextFocused = true
            }
        }
    }

    private func confirmCreateFolder(apps: [AppItem]) {
        store.createFolder(name: renameState.text, apps: apps)
        state.creatingFolderApps = nil
        state.selectedAppPathsForFolder = []
        state.isJiggleMode = false
    }

    // MARK: - Rename Folder Modal

    private func renameFolderModal(for folder: FolderItem) -> some View {
        VStack(spacing: 16) {
            FolderPreviewIcon(folder: folder, size: 58, isWindowMode: false)

            Text(L10n.renameFolderTitle)
                .font(.system(size: 17, weight: .semibold))
                .foregroundColor(.white)

            IsolatedNoAutoFillTextField(
                focusState: focusState,
                focusKeyPath: \.isModalTextFocused,
                placeholder: L10n.folderNamePlaceholder,
                text: $renameState.text,
                font: .systemFont(ofSize: 15),
                textColor: .white,
                placeholderColor: NSColor.white.withAlphaComponent(0.45),
                onSubmit: {
                    store.renameFolder(folderID: folder.id, newName: renameState.text)
                    state.renamingFolder = nil
                }
            )
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.white.opacity(0.14))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(Color.white.opacity(0.28), lineWidth: 0.8)
                    )
            )

            HStack(spacing: 12) {
                Spacer()
                Button(L10n.cancel) {
                    state.renamingFolder = nil
                }
                .buttonStyle(.bordered)

                Button(L10n.save) {
                    store.renameFolder(folderID: folder.id, newName: renameState.text)
                    state.renamingFolder = nil
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(24)
        .frame(width: 360)
        .background(
            LiquidGlassSurface(
                cornerRadius: 24,
                style: .regular,
                tintColor: NSColor.black.withAlphaComponent(0.30),
                isInteractive: false
            )
            .shadow(color: .black.opacity(0.45), radius: 30, y: 12)
        )
        .onAppear {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                focusState.isModalTextFocused = true
            }
        }
    }

    // MARK: - Rename App Modal

    private func renameModal(for app: AppItem) -> some View {
        VStack(spacing: 16) {
            Image(nsImage: IconCache.shared.icon(for: app.bundlePath))
                .resizable()
                .frame(width: 56, height: 56)

            Text(L10n.renameAppTitle)
                .font(.system(size: 17, weight: .semibold))
                .foregroundColor(.white)

            IsolatedNoAutoFillTextField(
                focusState: focusState,
                focusKeyPath: \.isModalTextFocused,
                placeholder: app.name,
                text: $renameState.text,
                font: .systemFont(ofSize: 15),
                textColor: .white,
                placeholderColor: NSColor.white.withAlphaComponent(0.45),
                onSubmit: {
                    store.renameApp(app, to: renameState.text)
                    state.renamingApp = nil
                }
            )
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.white.opacity(0.14))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(Color.white.opacity(0.28), lineWidth: 0.8)
                    )
            )

            Text(L10n.renameAppHint)
                .font(.system(size: 11.5))
                .foregroundColor(.white.opacity(0.65))
                .multilineTextAlignment(.center)

            HStack(spacing: 12) {
                Button(L10n.restoreDefaultName) {
                    store.renameApp(app, to: nil)
                    state.renamingApp = nil
                }
                .buttonStyle(.plain)
                .foregroundColor(.white.opacity(0.75))
                .font(.system(size: 13))

                Spacer()

                Button(L10n.cancel) {
                    state.renamingApp = nil
                }
                .buttonStyle(.bordered)

                Button(L10n.save) {
                    store.renameApp(app, to: renameState.text)
                    state.renamingApp = nil
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(24)
        .frame(width: 360)
        .background(
            LiquidGlassSurface(
                cornerRadius: 24,
                style: .regular,
                tintColor: NSColor.black.withAlphaComponent(0.28),
                isInteractive: false
            )
            .shadow(color: .black.opacity(0.45), radius: 30, y: 12)
        )
        .onAppear {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                focusState.isModalTextFocused = true
            }
        }
    }

    // MARK: - Uninstall Permission Guide Modal (Full Disk Access + Restart)

    private func uninstallPermissionModal(for app: AppItem) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "lock.shield.fill")
                .font(.system(size: 40))
                .foregroundStyle(.orange)

            Text(L10n.fullDiskAccessRequiredTitle)
                .font(.system(size: 17, weight: .semibold))
                .foregroundColor(.primary)

            Text(L10n.fullDiskAccessRequiredMessage)
                .font(.system(size: 12.5))
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            VStack(spacing: 9) {
                Button {
                    PermissionManager.shared.openFullDiskAccessSettings()
                } label: {
                    Text(L10n.openFullDiskAccess)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

                Button {
                    state.uninstallPermissionErrorApp = nil
                    onRestartApp()
                } label: {
                    Text(L10n.restartToApply)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)

                HStack(spacing: 14) {
                    Button(L10n.openAppManagementSettings) {
                        PermissionManager.shared.openAppManagementSettings()
                    }
                    .buttonStyle(.plain)
                    .foregroundColor(.accentColor)
                    .font(.system(size: 12))

                    Button(L10n.showInFinder) {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: app.bundlePath)])
                        state.uninstallPermissionErrorApp = nil
                        onDismiss()
                    }
                    .buttonStyle(.plain)
                    .foregroundColor(.secondary)
                    .font(.system(size: 12))

                    Spacer()

                    Button(L10n.cancel) {
                        state.uninstallPermissionErrorApp = nil
                    }
                    .buttonStyle(.plain)
                    .foregroundColor(.secondary)
                    .font(.system(size: 12.5))
                }
                .padding(.top, 4)
            }
        }
        .padding(24)
        .frame(width: 420)
        .background(
            LiquidGlassSurface(
                cornerRadius: 22,
                style: .regular,
                tintColor: nil,
                isInteractive: false
            )
        )
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(Color.primary.opacity(0.14), lineWidth: 0.9)
        )
        .shadow(color: .black.opacity(0.32), radius: 30, y: 12)
    }

    private func performSmartUninstall(app: AppItem, urls: [URL]) {
        state.uninstallingApp = nil
        guard !urls.isEmpty else { return }
        let appBundleStdPath = URL(fileURLWithPath: app.bundlePath).standardizedFileURL.path
        let includesAppBundle = urls.contains { $0.standardizedFileURL.path == appBundleStdPath }
        let store = self.store
        let state = self.state

        DispatchQueue.global(qos: .userInitiated).async {
            let result = AppActionService.uninstallItems(urls, app: app)
            let bundleStillExists = FileManager.default.fileExists(atPath: app.bundlePath)
            DispatchQueue.main.async {
                // Always remove the app from the grid if its main .app bundle was trashed,
                // even when a secondary cache/support file encountered a permission error.
                if includesAppBundle && !bundleStillExists {
                    store.removeAppPermanently(bundlePath: app.bundlePath)
                    if let openID = state.openFolderID, store.folder(withID: openID) == nil {
                        state.openFolderID = nil
                        state.autoFocusFolderTitle = false
                    }
                }
                if case .failure(let error) = result {
                    if case .userCancelled = error {
                        // User cancelled Touch ID / Admin password prompt; stay silent
                    } else {
                        state.uninstallPermissionErrorApp = app
                    }
                }
            }
        }
    }
}

// MARK: - Grid Entry Tile

@MainActor
private final class TileVisualState: ObservableObject {
    @Published var isHovering = false
}

/// Instant (0ms delay) hover tooltip pill for toolbar action buttons in both Fullscreen and Window modes.
/// Automatically dismisses on mouse-down so clicking a button or opening an AppKit menu never leaves a stale tooltip.
private struct InstantHoverTooltipContent<Content: View>: View {
    let content: Content
    let text: String
    let isWindowMode: Bool
    let alignment: Alignment
    @ObservedObject var hover: TileVisualState

    var body: some View {
        content
            .background(
                Circle()
                    .fill(
                        hover.isHovering
                            ? (isWindowMode ? Color.primary.opacity(0.09) : Color.white.opacity(0.16))
                            : Color.clear
                    )
            )
            .onHover { hovering in
                withAnimation(.easeOut(duration: 0.10)) {
                    hover.isHovering = hovering
                }
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        if hover.isHovering {
                            hover.isHovering = false
                        }
                    }
            )
            .overlay(alignment: alignment) {
                if hover.isHovering {
                    Text(text)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(.white)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(
                            Capsule(style: .continuous)
                                .fill(Color(nsColor: .black).opacity(isWindowMode ? 0.84 : 0.78))
                                .overlay(
                                    Capsule(style: .continuous)
                                        .stroke(Color.white.opacity(0.18), lineWidth: 0.6)
                                )
                                .shadow(color: .black.opacity(0.28), radius: 8, y: 3)
                        )
                        .offset(y: isWindowMode ? 32 : 28)
                        .allowsHitTesting(false)
                        .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .top)))
                        .zIndex(200)
                }
            }
    }
}

private struct InstantHoverTooltip: ViewModifier {
    let text: String
    let isWindowMode: Bool
    var alignment: Alignment = .bottom
    var externalHover: TileVisualState? = nil

    @StateObject private var ownedHover = TileVisualState()

    func body(content: Content) -> some View {
        InstantHoverTooltipContent(
            content: content,
            text: text,
            isWindowMode: isWindowMode,
            alignment: alignment,
            hover: externalHover ?? ownedHover
        )
    }
}

// MARK: - Native AppKit More Options Menu (with Classic Apple Settings NSSwitch)

@MainActor
private final class MenuAnchorBox: ObservableObject {
    weak var view: NSView?
}

private final class FlippedAnchorNSView: NSView {
    override var isFlipped: Bool { true }
}

private struct MenuAnchorView: NSViewRepresentable {
    let box: MenuAnchorBox

    func makeNSView(context: Context) -> NSView {
        let view = FlippedAnchorNSView()
        box.view = view
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        box.view = nsView
    }
}

private struct MoreOptionsMenuButton: View {
    let iconColor: Color
    let buttonSize: CGFloat
    let symbolSize: CGFloat
    let isWindowMode: Bool
    let tooltipText: String
    let buildMenu: () -> NSMenu

    @StateObject private var anchorBox = MenuAnchorBox()
    @StateObject private var hoverState = TileVisualState()

    var body: some View {
        Button {
            hoverState.isHovering = false
            guard let anchorView = anchorBox.view else { return }
            let menu = buildMenu()
            // Yield one runloop tick so SwiftUI removes the tooltip pill before AppKit's modal NSMenu tracking loop starts
            DispatchQueue.main.async {
                menu.popUp(
                    positioning: nil,
                    at: NSPoint(x: 0, y: anchorView.bounds.height + 6),
                    in: anchorView
                )
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: symbolSize, weight: .regular))
                .foregroundColor(iconColor)
                .frame(width: buttonSize, height: buttonSize)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .background(MenuAnchorView(box: anchorBox))
        .modifier(InstantHoverTooltip(text: tooltipText, isWindowMode: isWindowMode, alignment: .bottomTrailing, externalHover: hoverState))
        .accessibilityLabel(tooltipText)
    }
}

private final class ActionMenuItem: NSMenuItem {
    private var handler: (() -> Void)?

    init(
        title: String,
        symbolName: String? = nil,
        keyEquivalent: String = "",
        modifiers: NSEvent.ModifierFlags = [],
        handler: @escaping () -> Void
    ) {
        self.handler = handler
        super.init(title: title, action: #selector(invoke), keyEquivalent: keyEquivalent)
        self.target = self
        if !modifiers.isEmpty {
            self.keyEquivalentModifierMask = modifiers
        }
        if let symbolName {
            self.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)
        }
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func invoke() {
        handler?()
    }
}

private final class MenuSwitchRowView: NSView {
    private let titleLabel: NSTextField
    private let switchControl: NSSwitch
    private let highlightLayer = CALayer()
    private let onToggle: (Bool) -> Bool
    private var trackingAreaRef: NSTrackingArea?
    private var isHovered = false

    init(title: String, isOn: Bool, onToggle: @escaping (Bool) -> Bool) {
        self.onToggle = onToggle
        self.titleLabel = NSTextField(labelWithString: title)
        self.switchControl = NSSwitch()
        super.init(frame: NSRect(x: 0, y: 0, width: 224, height: 28))

        wantsLayer = true
        autoresizingMask = [.width]

        highlightLayer.cornerRadius = 5
        highlightLayer.backgroundColor = NSColor.clear.cgColor
        layer?.addSublayer(highlightLayer)

        titleLabel.font = NSFont.menuFont(ofSize: 0)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        switchControl.controlSize = .small
        switchControl.state = isOn ? .on : .off
        switchControl.target = self
        switchControl.action = #selector(switchChanged(_:))
        switchControl.translatesAutoresizingMaskIntoConstraints = false

        addSubview(titleLabel)
        addSubview(switchControl)

        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: switchControl.leadingAnchor, constant: -16),

            switchControl.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            switchControl.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        highlightLayer.frame = bounds.insetBy(dx: 5, dy: 1)
        CATransaction.commit()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        isHovered = true
        updateHighlight()
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        isHovered = false
        updateHighlight()
    }

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard bounds.contains(point) else {
            super.mouseUp(with: event)
            return
        }
        if !switchControl.frame.contains(point) {
            switchControl.performClick(nil)
        }
    }

    private func updateHighlight() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        highlightLayer.backgroundColor = isHovered
            ? NSColor.labelColor.withAlphaComponent(0.11).cgColor
            : NSColor.clear.cgColor
        CATransaction.commit()
    }

    @objc private func switchChanged(_ sender: NSSwitch) {
        let actualState = onToggle(sender.state == .on)
        sender.state = actualState ? .on : .off
    }
}

private struct JiggleModifier: ViewModifier {
    let isActive: Bool
    let phase: Double

    func body(content: Content) -> some View {
        if isActive {
            TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { timeline in
                let t = timeline.date.timeIntervalSinceReferenceDate
                let angle = sin(t * 24.0 + (phase > 0 ? 0.0 : .pi)) * 2.2
                content.rotationEffect(.degrees(angle))
            }
        } else {
            content.rotationEffect(.degrees(0))
        }
    }
}

/// Arbitrates tap vs. immediate horizontal mouse page-swipe vs. deliberate brief press-and-hold (0.20s) app drag.
/// Prevents accidental app moves when swiping pages with a mouse, especially in compact Window mode.
@MainActor
private final class TileInteractionController: ObservableObject {
    private var isPressed = false
    private var didCancelHold = false
    private var didTriggerCustomDrag = false
    private var didStartPageSwipe = false
    private var maxDragDistance: CGFloat = 0
    private var holdWorkItem: DispatchWorkItem?

    func handleChanged(
        translation: CGSize,
        dragState: LaunchpadDragState,
        pagerDragController: NativePagedDragController?,
        pageCount: Int,
        onBeginCustomDrag: @escaping () -> Void
    ) {
        if !isPressed {
            isPressed = true
            didCancelHold = false
            didTriggerCustomDrag = false
            didStartPageSwipe = false
            maxDragDistance = 0
            holdWorkItem?.cancel()

            let work = DispatchWorkItem { [weak self] in
                guard let self,
                      self.isPressed,
                      !self.didCancelHold,
                      !self.didStartPageSwipe,
                      !dragState.isDragging,
                      (NSEvent.pressedMouseButtons & 1) != 0 else {
                    return
                }
                self.didTriggerCustomDrag = true
                onBeginCustomDrag()
            }
            holdWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.20, execute: work)
        }

        guard !didTriggerCustomDrag else { return }

        let dx = translation.width
        let dy = translation.height
        let dist = hypot(dx, dy)
        maxDragDistance = max(maxDragDistance, dist)

        // Moving >= 6pt before the 0.20s hold threshold immediately cancels app drag
        // and routes horizontal drags directly to the page switcher.
        if dist >= 6 {
            didCancelHold = true
            holdWorkItem?.cancel()
            holdWorkItem = nil

            if !didStartPageSwipe,
               let pager = pagerDragController,
               pageCount > 1,
               !dragState.isDragging,
               abs(dx) >= abs(dy) * 0.65 {
                didStartPageSwipe = true
                pager.handleMouseDragChanged(translationX: dx, translationY: dy)
                return
            }
        }

        if didStartPageSwipe, let pager = pagerDragController, !dragState.isDragging {
            pager.handleMouseDragChanged(translationX: dx, translationY: dy)
        }
    }

    func handleEnded(
        translation: CGSize,
        predictedEndTranslation: CGSize,
        pagerDragController: NativePagedDragController?,
        onTap: () -> Void
    ) {
        holdWorkItem?.cancel()
        holdWorkItem = nil

        let wasCustomDrag = didTriggerCustomDrag
        let wasPageSwipe = didStartPageSwipe
        let dist = maxDragDistance

        reset()

        if wasCustomDrag {
            return
        }
        if wasPageSwipe, let pager = pagerDragController {
            pager.handleMouseDragEnded(
                translationX: translation.width,
                predictedEndTranslationX: predictedEndTranslation.width
            )
            return
        }
        if dist < 6 {
            onTap()
        }
    }

    func reset() {
        holdWorkItem?.cancel()
        holdWorkItem = nil
        isPressed = false
        didCancelHold = false
        didTriggerCustomDrag = false
        didStartPageSwipe = false
        maxDragDistance = 0
    }
}

private struct GridEntryTile: View {
    let entry: GridEntry
    @ObservedObject var store: LayoutStore
    let currentPage: Int?
    let iconSize: CGFloat
    let isWindowMode: Bool
    let isJiggleMode: Bool
    let isSelectedForFolder: Bool
    let jigglePhase: Double
    let dragState: LaunchpadDragState?
    var pagerDragController: NativePagedDragController? = nil
    var pageCount: Int = 1
    var onBeginCustomDrag: (() -> Void)? = nil
    let onTap: () -> Void
    let onDismissOverlay: () -> Void
    let onRequestRename: (AppItem) -> Void
    let onRequestRenameFolder: (FolderItem) -> Void
    let onRequestCreateFolderWithApp: (AppItem) -> Void
    let onRequestUninstall: (AppItem) -> Void

    @StateObject private var visual = TileVisualState()
    @StateObject private var interaction = TileInteractionController()

    private var canUninstall: Bool {
        if case .app(let app) = entry {
            return AppActionService.isUninstallable(app)
        }
        return false
    }

    var body: some View {
        ZStack {
            tileBody
                .modifier(OptionalTileDragAppearanceModifier(entryID: entry.id, dragState: dragState))

            if let dragState {
                TileDropHighlightOverlay(
                    entryID: entry.id,
                    dragState: dragState,
                    iconSize: iconSize,
                    isWindowMode: isWindowMode
                )
            }
        }
    }

    @ViewBuilder
    private var tileBody: some View {
        // Restrict click, hover, drag & context-menu hit-testing strictly to the visible icon squircle
        // (~86% of iconSize matches macOS .icns squircle bounds), so clicking beside an app icon never launches it.
        let hitSide = iconSize * 0.86
        let hitInset = (iconSize - hitSide) * 0.5
        let hitShape = RoundedRectangle(cornerRadius: hitSide * 0.225, style: .continuous).inset(by: hitInset)

        let iconCore = ZStack {
            Group {
                switch entry {
                case .app(let app):
                    Image(nsImage: IconCache.shared.icon(for: app.bundlePath))
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: iconSize, height: iconSize)
                        .shadow(color: .black.opacity(isWindowMode ? 0.14 : 0.28), radius: isWindowMode ? 5 : 8, y: isWindowMode ? 2 : 4)
                case .folder(let folder):
                    FolderPreviewIcon(folder: folder, size: iconSize, isWindowMode: isWindowMode)
                }
            }
            .scaleEffect(visual.isHovering && !isJiggleMode ? 1.05 : 1.0)
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .stroke(isSelectedForFolder ? Color.accentColor : Color.clear, lineWidth: 2.5)
                    .padding(-4)
            )
            .animation(.easeOut(duration: 0.14), value: visual.isHovering)

            // Top-left uninstall X badge in jiggle mode (matches macOS Launchpad / LaunchOS)
            if isJiggleMode && canUninstall, case .app(let app) = entry {
                VStack {
                    HStack {
                        Button {
                            onRequestUninstall(app)
                        } label: {
                            ZStack {
                                Circle()
                                    .fill(Color.white.opacity(0.92))
                                    .frame(width: 24, height: 24)
                                    .shadow(color: .black.opacity(0.30), radius: 4, y: 2)
                                Image(systemName: "xmark")
                                    .font(.system(size: 10.5, weight: .bold))
                                    .foregroundColor(.black.opacity(0.78))
                            }
                        }
                        .buttonStyle(.plain)
                        .offset(x: -6, y: -6)
                        Spacer()
                    }
                    Spacer()
                }
                .frame(width: iconSize, height: iconSize)
                .transition(.scale.combined(with: .opacity))
            }

            // Top-right selection checkmark badge in jiggle mode (for multi-select folder merging)
            if isJiggleMode && isSelectedForFolder, case .app = entry {
                VStack {
                    HStack {
                        Spacer()
                        ZStack {
                            Circle()
                                .fill(Color.accentColor)
                                .frame(width: 22, height: 22)
                                .shadow(color: .black.opacity(0.28), radius: 3, y: 1)
                            Image(systemName: "checkmark")
                                .font(.system(size: 10.5, weight: .bold))
                                .foregroundColor(.white)
                        }
                        .offset(x: 6, y: -6)
                    }
                    Spacer()
                }
                .frame(width: iconSize, height: iconSize)
                .transition(.scale.combined(with: .opacity))
            }
        }
        .frame(width: iconSize, height: iconSize)
        .modifier(JiggleModifier(isActive: isJiggleMode, phase: jigglePhase))
        .contentShape(hitShape)
        .onHover { hovering in
            visual.isHovering = hovering
            if hovering, let dragState, dragState.isDragging, !dragState.isSettlingDrop, NSEvent.pressedMouseButtons == 0 {
                dragState.endDrag()
            }
        }
        .contextMenu {
            contextMenuContent
        }

        VStack(spacing: isWindowMode ? 5 : 4) {
            if let dragState, let onBeginCustomDrag {
                iconCore
                    .gesture(
                        DragGesture(minimumDistance: 0, coordinateSpace: .global)
                            .onChanged { value in
                                interaction.handleChanged(
                                    translation: value.translation,
                                    dragState: dragState,
                                    pagerDragController: pagerDragController,
                                    pageCount: pageCount,
                                    onBeginCustomDrag: onBeginCustomDrag
                                )
                            }
                            .onEnded { value in
                                interaction.handleEnded(
                                    translation: value.translation,
                                    predictedEndTranslation: value.predictedEndTranslation,
                                    pagerDragController: pagerDragController,
                                    onTap: onTap
                                )
                            }
                    )
                    .onDisappear {
                        interaction.reset()
                    }
            } else {
                iconCore
                    .onTapGesture {
                        onTap()
                    }
            }

            Text(store.displayName(for: entry))
                .font(.system(size: isWindowMode ? 12.5 : 13.5, weight: isWindowMode ? .regular : .medium))
                .foregroundColor(isWindowMode ? .primary : .white)
                .lineLimit(1)
                .truncationMode(.tail)
                .shadow(color: isWindowMode ? .clear : .black.opacity(0.65), radius: 3, y: 1)
                .frame(maxWidth: isWindowMode ? 116 : 144)
                .allowsHitTesting(false)
        }
        .padding(.vertical, isWindowMode ? 4 : 3)
        .padding(.horizontal, isWindowMode ? 2 : 4)
    }

    @ViewBuilder
    private var contextMenuContent: some View {
        switch entry {
        case .app(let app):
            Button(L10n.open) { onTap() }
            Button(L10n.showInFinder) {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: app.bundlePath)])
                onDismissOverlay()
            }
            Button(L10n.addToDock) {
                AppActionService.addToDock(app)
            }
            .disabled(AppActionService.isInDock(app))

            Divider()

            Menu(L10n.moveTo) {
                ForEach(0..<store.pages.count, id: \.self) { pageIdx in
                    let isCurrent = (currentPage == pageIdx)
                    Button {
                        store.moveEntry(id: entry.id, toPage: pageIdx)
                    } label: {
                        if isCurrent {
                            Label(L10n.pageTitle(pageIdx + 1), systemImage: "checkmark")
                        } else {
                            Text(L10n.pageTitle(pageIdx + 1))
                        }
                    }
                    .disabled(isCurrent)
                }

                Button("+ \(L10n.newPage)") {
                    store.moveEntry(id: entry.id, toPage: store.pages.count)
                }

                Divider()

                Button("+ \(L10n.newFolderEllipsis)") {
                    onRequestCreateFolderWithApp(app)
                }

                let folders = store.allFolders()
                if !folders.isEmpty {
                    ForEach(folders) { folder in
                        Button(folder.name) {
                            store.moveApp(app, toFolder: folder.id)
                        }
                    }
                }
            }

            Button(L10n.hide) {
                store.hideApp(app)
            }

            Divider()

            Button(L10n.getInfo) {
                AppActionService.showGetInfo(app)
                onDismissOverlay()
            }

            Button(L10n.rename) {
                onRequestRename(app)
            }

            Divider()

            Button(L10n.uninstall, role: .destructive) {
                onRequestUninstall(app)
            }
            .disabled(!AppActionService.isUninstallable(app))

        case .folder(let folder):
            Button(L10n.open) { onTap() }
            Button(L10n.rename) {
                onRequestRenameFolder(folder)
            }
            Divider()
            Menu(L10n.moveTo) {
                ForEach(0..<store.pages.count, id: \.self) { pageIdx in
                    let isCurrent = (currentPage == pageIdx)
                    Button {
                        store.moveEntry(id: entry.id, toPage: pageIdx)
                    } label: {
                        if isCurrent {
                            Label(L10n.pageTitle(pageIdx + 1), systemImage: "checkmark")
                        } else {
                            Text(L10n.pageTitle(pageIdx + 1))
                        }
                    }
                    .disabled(isCurrent)
                }
                Button("+ \(L10n.newPage)") {
                    store.moveEntry(id: entry.id, toPage: store.pages.count)
                }
            }
        }
    }
}

// MARK: - Folder Preview Icon (3x3 Mini Grid)

private struct FolderPreviewIcon: View {
    let folder: FolderItem
    let size: CGFloat
    let isWindowMode: Bool

    var body: some View {
        let previewApps = Array(folder.apps.prefix(9))
        // macOS .icns icons have ~8% transparent outer margin around the squircle;
        // sizing the folder glass squircle to ~84% aligns it visually with app icons.
        let visualSize = isWindowMode ? size * 0.86 : size * 0.84
        let cornerRadius = visualSize * 0.225
        let miniSize = visualSize * 0.24
        let spacing = visualSize * 0.05

        ZStack {
            if isWindowMode {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color.primary.opacity(0.06))
                    .overlay(
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .stroke(Color.primary.opacity(0.14), lineWidth: 0.9)
                    )
                    .shadow(color: .black.opacity(0.08), radius: 5, y: 2)
            } else {
                // Lightweight GPU-composited frosted squircle (avoids live NSGlassEffectView
                // per-frame WindowServer backdrop re-sampling that causes swipe stutter & ghosting)
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color.white.opacity(0.24), Color.white.opacity(0.14)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .stroke(Color.white.opacity(0.28), lineWidth: 0.8)
                    )
                    .shadow(color: .black.opacity(0.24), radius: 8, y: 4)
            }

            LazyVGrid(
                columns: Array(repeating: GridItem(.fixed(miniSize), spacing: spacing), count: 3),
                spacing: spacing
            ) {
                ForEach(previewApps) { app in
                    Image(nsImage: IconCache.shared.icon(for: app.bundlePath))
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: miniSize, height: miniSize)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(visualSize * 0.115)
        }
        .frame(width: visualSize, height: visualSize)
        .frame(width: size, height: size)
    }
}

// MARK: - Drop Delegate for Reordering & Folder Creation

/// Completely hides the underlying grid slot while dragging (zero ghost/double-image)
/// and applies subtle inward shrink when another app hovers squarely to form a folder.
private struct TileDragAppearanceModifier: ViewModifier {
    let entryID: String
    @ObservedObject var dragState: LaunchpadDragState

    func body(content: Content) -> some View {
        let isDragged = (dragState.activeDraggedID == entryID)
        let isCombineTarget = (dragState.activeDropTargetID == entryID && dragState.activeDropIntent == .combineFolder)
        content
            .opacity(isDragged ? 0.0 : 1.0)
            .scaleEffect(isCombineTarget ? 0.90 : 1.0)
            .animation(nil, value: isDragged)
            .animation(.spring(response: 0.22, dampingFraction: 0.82), value: isCombineTarget)
    }
}

private struct OptionalTileDragAppearanceModifier: ViewModifier {
    let entryID: String
    let dragState: LaunchpadDragState?

    func body(content: Content) -> some View {
        if let dragState {
            content.modifier(TileDragAppearanceModifier(entryID: entryID, dragState: dragState))
        } else {
            content
        }
    }
}

/// Isolated lightweight overlay for iOS-style frosted folder-combine halo (reorder uses live displacement).
private struct TileDropHighlightOverlay: View {
    let entryID: String
    @ObservedObject var dragState: LaunchpadDragState
    let iconSize: CGFloat
    let isWindowMode: Bool

    var body: some View {
        let isCombining = (dragState.intent(for: entryID) == .combineFolder)
        let haloSize = iconSize + (isWindowMode ? 12 : 16)
        let cornerRadius = haloSize * 0.24
        let strokeColor = isWindowMode ? Color.accentColor.opacity(0.82) : Color.white.opacity(0.65)
        let fillColor = isWindowMode ? Color.accentColor.opacity(0.14) : Color.white.opacity(0.18)

        ZStack {
            if isCombining {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(fillColor)
                    .overlay(
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .stroke(strokeColor, lineWidth: 2.2)
                    )
                    .frame(width: haloSize, height: haloSize)
                    .offset(y: isWindowMode ? -10 : -11)
                    .transition(.scale(scale: 0.86).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.24, dampingFraction: 0.82), value: isCombining)
        .allowsHitTesting(false)
    }
}

/// Lightweight frame reporter for the paged grid viewport in launchpadRoot coordinates (zero re-renders).
private struct PagerFrameReporter: View {
    let frame: CGRect
    let dragState: LaunchpadDragState

    var body: some View {
        Color.clear
            .onAppear {
                if frame.width > 1, frame.height > 1 {
                    dragState.pagerFrameInRoot = frame
                }
            }
            .onChange(of: frame) { _, newFrame in
                if newFrame.width > 1, newFrame.height > 1 {
                    dragState.pagerFrameInRoot = newFrame
                }
            }
            .allowsHitTesting(false)
    }
}

/// Lightweight per-tile geometry reporter for pure-SwiftUI hit-testing & exact landing glide (zero re-renders).
private struct TileFrameReporter: View {
    let entryID: String
    let page: Int?
    let dragState: LaunchpadDragState

    var body: some View {
        GeometryReader { geo in
            let frame = geo.frame(in: page != nil ? .named("pageCanvas") : .named("launchpadRoot"))
            Color.clear
                .onAppear {
                    dragState.registerTileFrame(entryID: entryID, page: page, frame: frame)
                }
                .onChange(of: frame) { _, newFrame in
                    dragState.registerTileFrame(entryID: entryID, page: page, frame: newFrame)
                }
                .onDisappear {
                    dragState.unregisterTileFrame(entryID: entryID, page: page)
                }
        }
        .allowsHitTesting(false)
    }
}

/// Isolated 120Hz floating dragged tile overlay. Renders the single lifted icon & label directly in SwiftUI
/// without AppKit NSDraggingSession, then glides cleanly into its destination slot and swaps atomically (zero ghost).
private struct FloatingDraggedTileOverlay: View {
    @ObservedObject var dragState: LaunchpadDragState
    @ObservedObject var store: LayoutStore

    var body: some View {
        if let entry = dragState.floatingEntry {
            let iconSize = dragState.floatingIconSize
            let isWindowMode = dragState.floatingIsWindowMode
            VStack(spacing: isWindowMode ? 5 : 4) {
                Group {
                    switch entry {
                    case .app(let app):
                        Image(nsImage: IconCache.shared.icon(for: app.bundlePath))
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .frame(width: iconSize, height: iconSize)
                            .shadow(color: .black.opacity(isWindowMode ? 0.22 : 0.36), radius: isWindowMode ? 10 : 14, y: isWindowMode ? 5 : 7)
                    case .folder(let folder):
                        FolderPreviewIcon(folder: folder, size: iconSize, isWindowMode: isWindowMode)
                    }
                }

                Text(store.displayName(for: entry))
                    .font(.system(size: isWindowMode ? 12.5 : 13.5, weight: isWindowMode ? .regular : .medium))
                    .foregroundColor(isWindowMode ? .primary : .white)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .shadow(color: isWindowMode ? .clear : .black.opacity(0.65), radius: 3, y: 1)
                    .frame(maxWidth: isWindowMode ? 116 : 144)
            }
            .padding(.vertical, isWindowMode ? 4 : 3)
            .padding(.horizontal, isWindowMode ? 2 : 4)
            .scaleEffect(dragState.floatingScale)
            .position(dragState.floatingCenter)
            .allowsHitTesting(false)
        }
    }
}

// MARK: - Folder Modal View

@MainActor
private final class FolderEditState: ObservableObject {
    @Published var folderName: String = ""
    @Published var isEditingTitle = false
    @Published var isTitleFocused = false
}

/// Handles dragging an app from inside an open folder out onto the blurred backdrop.
/// As soon as the dragged app leaves the folder card, it pops out onto the current page
/// and seamlessly transitions into a normal grid drag so the user can drop it anywhere.
private struct FolderOutsideDropDelegate: DropDelegate {
    let folderID: UUID
    let currentPage: Int
    let dragState: LaunchpadDragState
    let store: LayoutStore
    let state: OverlayState

    private func extractAppOutOfFolder() {
        guard let dragged = dragState.draggedFolderApp, dragged.folderID == folderID else { return }
        dragState.draggedFolderApp = nil
        dragState.draggedEntryID = "app:\(dragged.app.bundlePath)"
        withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) {
            store.removeAppFromFolder(app: dragged.app, folderID: folderID, preferredPage: currentPage)
            state.openFolderID = nil
            state.autoFocusFolderTitle = false
        }
    }

    func dropEntered(info: DropInfo) {
        extractAppOutOfFolder()
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        guard dragState.draggedEntryID != nil else { return DropProposal(operation: .forbidden) }
        extractAppOutOfFolder()
        return DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        extractAppOutOfFolder()
        dragState.endDrag(afterDrop: true)
        return true
    }
}

/// Handles reordering apps inside an open folder via drag-and-drop.
private struct FolderInnerDropDelegate: DropDelegate {
    let targetApp: AppItem
    let folderID: UUID
    let dragState: LaunchpadDragState
    let store: LayoutStore

    func dropEntered(info: DropInfo) {
        guard let dragged = dragState.draggedFolderApp,
              dragged.folderID == folderID,
              dragged.app.bundlePath != targetApp.bundlePath,
              dragState.canPerformLiveMove(cooldown: 0.14) else { return }
        withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
            if store.reorderAppInFolder(
                sourceBundlePath: dragged.app.bundlePath,
                targetBundlePath: targetApp.bundlePath,
                folderID: folderID,
                persist: false
            ) {
                dragState.recordLiveMove()
            }
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        guard dragState.draggedFolderApp != nil else { return DropProposal(operation: .forbidden) }
        return DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        dragState.endDrag(store: store, afterDrop: true)
        return true
    }
}

/// Absorbs drags over empty space inside the open folder card so they never fall through
/// to FolderOutsideDropDelegate behind the modal, and cleanly resets drag state on drop.
private struct FolderCardInnerBackgroundDropDelegate: DropDelegate {
    let dragState: LaunchpadDragState

    func dropUpdated(info: DropInfo) -> DropProposal? {
        guard dragState.draggedFolderApp != nil else { return DropProposal(operation: .forbidden) }
        return DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        dragState.endDrag(afterDrop: true)
        return true
    }
}

private struct FolderAppTile: View {
    let app: AppItem
    let folder: FolderItem
    @ObservedObject var store: LayoutStore
    let isWindowMode: Bool
    let isJiggleMode: Bool
    let jigglePhase: Double
    let currentPage: Int
    let dragState: LaunchpadDragState
    let onClose: () -> Void
    let onDismissOverlay: () -> Void
    let onLaunchApp: (AppItem) -> Void
    let onRequestRename: (AppItem) -> Void
    let onRequestUninstall: (AppItem) -> Void

    @StateObject private var visual = TileVisualState()

    var body: some View {
        let tileIconSize: CGFloat = isWindowMode ? 68 : 78
        let hitSide = tileIconSize * 0.86
        let hitInset = (tileIconSize - hitSide) * 0.5
        let hitShape = RoundedRectangle(cornerRadius: hitSide * 0.225, style: .continuous).inset(by: hitInset)

        VStack(spacing: isWindowMode ? 7 : 8) {
            ZStack(alignment: .topLeading) {
                Image(nsImage: IconCache.shared.icon(for: app.bundlePath))
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: tileIconSize, height: tileIconSize)
                    .shadow(color: .black.opacity(0.28), radius: isWindowMode ? 5 : 6, y: isWindowMode ? 2 : 3)
                    .scaleEffect(visual.isHovering && !isJiggleMode ? 1.05 : 1.0)
                    .animation(.easeOut(duration: 0.14), value: visual.isHovering)

                if isJiggleMode && AppActionService.isUninstallable(app) {
                    Button {
                        onRequestUninstall(app)
                    } label: {
                        ZStack {
                            Circle()
                                .fill(Color.white.opacity(0.92))
                                .frame(width: 22, height: 22)
                                .shadow(color: .black.opacity(0.28), radius: 3, y: 1)
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundColor(.black.opacity(0.8))
                        }
                    }
                    .buttonStyle(.plain)
                    .offset(x: -6, y: -6)
                    .transition(.scale.combined(with: .opacity))
                }
            }
            .frame(width: tileIconSize, height: tileIconSize)
            .modifier(JiggleModifier(isActive: isJiggleMode, phase: jigglePhase))
            .contentShape(hitShape)
            .onHover { hovering in
                visual.isHovering = hovering
                if hovering, dragState.isDragging, NSEvent.pressedMouseButtons == 0 {
                    dragState.endDrag()
                }
            }
            .onTapGesture {
                dragState.endDrag()
                if !isJiggleMode {
                    onLaunchApp(app)
                }
            }
            .onDrag {
                dragState.beginFolderAppDrag(app, folderID: folder.id)
                return NSItemProvider(object: "app:\(app.bundlePath)" as NSString)
            }
            .contextMenu {
                Button(L10n.open) { onLaunchApp(app) }
                Button(L10n.showInFinder) {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: app.bundlePath)])
                    onClose()
                    onDismissOverlay()
                }
                Button(L10n.addToDock) {
                    AppActionService.addToDock(app)
                }
                .disabled(AppActionService.isInDock(app))

                Divider()

                Menu(L10n.moveTo) {
                    Button(L10n.removeFromFolder) {
                        store.removeAppFromFolder(app: app, folderID: folder.id, preferredPage: currentPage)
                        if folder.apps.count <= 2 {
                            onClose()
                        }
                    }
                    Divider()
                    ForEach(0..<store.pages.count, id: \.self) { pageIdx in
                        Button(L10n.pageTitle(pageIdx + 1)) {
                            store.removeAppFromFolder(app: app, folderID: folder.id, preferredPage: pageIdx)
                            if folder.apps.count <= 2 {
                                onClose()
                            }
                        }
                    }
                    let otherFolders = store.allFolders().filter { $0.id != folder.id }
                    if !otherFolders.isEmpty {
                        Divider()
                        ForEach(otherFolders) { target in
                            Button(target.name) {
                                store.moveApp(app, toFolder: target.id)
                                if folder.apps.count <= 2 {
                                    onClose()
                                }
                            }
                        }
                    }
                }

                Button(L10n.hide) {
                    store.hideApp(app)
                    if folder.apps.count <= 2 {
                        onClose()
                    }
                }

                Divider()

                Button(L10n.getInfo) {
                    AppActionService.showGetInfo(app)
                    onClose()
                    onDismissOverlay()
                }
                Button(L10n.rename) {
                    onRequestRename(app)
                }

                Divider()

                Button(L10n.uninstall, role: .destructive) {
                    onRequestUninstall(app)
                }
                .disabled(!AppActionService.isUninstallable(app))
            }

            Text(store.displayName(for: app))
                .font(.system(size: isWindowMode ? 12 : 13, weight: .medium))
                .foregroundColor(.white)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: isWindowMode ? 96 : 106)
                .allowsHitTesting(false)
        }
        .padding(isWindowMode ? 4 : 6)
        .modifier(TileDragAppearanceModifier(entryID: "app:\(app.bundlePath)", dragState: dragState))
        .onDrop(
            of: [.text],
            delegate: FolderInnerDropDelegate(
                targetApp: app,
                folderID: folder.id,
                dragState: dragState,
                store: store
            )
        )
    }
}

private struct FolderModalView: View {
    let folder: FolderItem
    @ObservedObject var store: LayoutStore
    @ObservedObject var state: OverlayState
    let dragState: LaunchpadDragState
    let currentPage: Int
    let isWindowMode: Bool
    let containerSize: CGSize
    let onClose: () -> Void
    let onDismissOverlay: () -> Void
    let onLaunchApp: (AppItem) -> Void
    let onRequestRename: (AppItem) -> Void
    let onRequestUninstall: (AppItem) -> Void

    @StateObject private var editState = FolderEditState()

    private var isTitleEditable: Bool {
        state.isJiggleMode || editState.isEditingTitle
    }

    var body: some View {
        let cardMaxWidth: CGFloat = isWindowMode
            ? max(500, min(containerSize.width - 48, 860))
            : min(max(560, containerSize.width - 120), 960)
        let cardMaxHeight: CGFloat = isWindowMode
            ? max(360, min(containerSize.height - 96, 510))
            : 460
        let innerMinHeight: CGFloat = isWindowMode ? max(280, cardMaxHeight - 32) : 410
        let cardCornerRadius: CGFloat = isWindowMode ? 24 : 28

        VStack(spacing: isWindowMode ? 14 : 20) {
            ZStack {
                if isTitleEditable {
                    NoAutoFillTextField(
                        placeholder: L10n.folderNamePlaceholder,
                        text: $editState.folderName,
                        isFocused: $editState.isTitleFocused,
                        font: .systemFont(ofSize: isWindowMode ? 19 : 22, weight: .semibold),
                        textColor: .white,
                        placeholderColor: NSColor.white.withAlphaComponent(0.45),
                        alignment: .center,
                        onSubmit: {
                            commitFolderName()
                            editState.isTitleFocused = false
                        }
                    )
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.white.opacity(0.18))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .stroke(Color.white.opacity(0.32), lineWidth: 0.8)
                            )
                    )
                    .frame(width: isWindowMode ? 220 : 260)
                } else {
                    Text(folder.name)
                        .font(.system(size: isWindowMode ? 20 : 24, weight: .semibold))
                        .foregroundColor(.white)
                        .onTapGesture {
                            editState.folderName = folder.name
                            editState.isEditingTitle = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) {
                                editState.isTitleFocused = true
                            }
                        }
                }
            }
            .frame(maxWidth: cardMaxWidth)

            ScrollView {
                ZStack(alignment: .topLeading) {
                    Color.clear
                        .frame(maxWidth: .infinity, minHeight: innerMinHeight)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            if state.isJiggleMode {
                                commitFolderName()
                                editState.isTitleFocused = false
                                withAnimation(.easeOut(duration: 0.18)) {
                                    state.isJiggleMode = false
                                    state.selectedAppPathsForFolder = []
                                }
                            } else if editState.isEditingTitle {
                                commitFolderName()
                                editState.isTitleFocused = false
                            }
                        }

                    let columns = [GridItem(.adaptive(minimum: isWindowMode ? 94 : 100, maximum: isWindowMode ? 114 : 124), spacing: isWindowMode ? 12 : 14)]
                    LazyVGrid(columns: columns, alignment: .leading, spacing: isWindowMode ? 18 : 24) {
                        ForEach(Array(folder.apps.enumerated()), id: \.element.id) { idx, app in
                            FolderAppTile(
                                app: app,
                                folder: folder,
                                store: store,
                                isWindowMode: isWindowMode,
                                isJiggleMode: state.isJiggleMode,
                                jigglePhase: idx % 2 == 0 ? 1.0 : -1.0,
                                currentPage: currentPage,
                                dragState: dragState,
                                onClose: onClose,
                                onDismissOverlay: onDismissOverlay,
                                onLaunchApp: onLaunchApp,
                                onRequestRename: onRequestRename,
                                onRequestUninstall: onRequestUninstall
                            )
                        }
                    }
                    .animation(.spring(response: 0.34, dampingFraction: 0.84), value: folder.apps.map(\.id))
                    .padding(.horizontal, isWindowMode ? 24 : 26)
                    .padding(.vertical, isWindowMode ? 20 : 24)
                }
            }
            .frame(maxWidth: cardMaxWidth, maxHeight: cardMaxHeight)
            .background(
                ZStack {
                    VisualEffectView(
                        material: .hudWindow,
                        blendingMode: .withinWindow,
                        appearanceName: .vibrantDark
                    )
                    Color.black.opacity(0.18)
                }
            )
            .clipShape(RoundedRectangle(cornerRadius: cardCornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cardCornerRadius, style: .continuous)
                    .stroke(Color.white.opacity(0.22), lineWidth: 0.9)
            )
            .shadow(color: .black.opacity(0.34), radius: isWindowMode ? 24 : 32, y: isWindowMode ? 10 : 12)
            .onDrop(
                of: [.text],
                delegate: FolderCardInnerBackgroundDropDelegate(dragState: dragState)
            )
        }
        .padding(.horizontal, isWindowMode ? 16 : 40)
        .onAppear {
            editState.folderName = folder.name
            if state.autoFocusFolderTitle || state.isJiggleMode {
                editState.isEditingTitle = state.autoFocusFolderTitle
                state.autoFocusFolderTitle = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                    editState.isTitleFocused = true
                }
            }
        }
        .onChange(of: state.isJiggleMode) { _, active in
            if active {
                editState.folderName = folder.name
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
                    editState.isTitleFocused = true
                }
            } else {
                commitFolderName()
                editState.isTitleFocused = false
            }
        }
        .onDisappear {
            if isTitleEditable {
                commitFolderName()
            }
        }
    }

    private func commitFolderName() {
        let trimmed = editState.folderName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty && trimmed != folder.name {
            store.renameFolder(folderID: folder.id, newName: trimmed)
        }
        editState.isEditingTitle = false
    }
}
