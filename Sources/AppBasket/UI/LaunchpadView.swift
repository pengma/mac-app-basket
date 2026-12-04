import SwiftUI
import UniformTypeIdentifiers

private enum DropIntent: Equatable {
    case none
    case insertBefore
    case insertAfter
    case combineFolder
}

@MainActor
private final class LaunchpadDragState: ObservableObject {
    @Published var draggedEntryID: String?
    @Published var dropTargets: [String: DropIntent] = [:]
}

@MainActor
private final class RenameDialogState: ObservableObject {
    @Published var text: String = ""
}

struct LaunchpadView: View {
    @ObservedObject var store: LayoutStore
    @ObservedObject var state: OverlayState
    let onDismiss: () -> Void
    let onLaunchApp: (AppItem) -> Void
    let onOpenSettings: () -> Void
    let onOpenPermissionGuide: () -> Void
    let onRestartApp: () -> Void
    let onQuitApp: () -> Void

    @ObservedObject private var dragState = LaunchpadDragState()
    @ObservedObject private var renameState = RenameDialogState()
    @FocusState private var isSearchFocused: Bool

    private var iconSize: CGFloat {
        let base: CGFloat
        switch store.config.gridDensity {
        case .spacious: base = 96
        case .classic: base = 86
        case .compact: base = 76
        }
        return store.config.displayMode == .window ? base * 0.86 : base
    }

    private var hasActiveModal: Bool {
        state.openFolderID != nil
            || state.renamingApp != nil
            || state.uninstallingApp != nil
            || state.uninstallPermissionErrorApp != nil
    }

    var body: some View {
        ZStack {
            // Backdrop
            if store.config.displayMode == .fullscreen {
                VisualEffectView(material: .fullScreenUI, blendingMode: .behindWindow)
                    .ignoresSafeArea()
                Color.black.opacity(0.26)
                    .ignoresSafeArea()
                    .onTapGesture { handleBackdropTap() }
            } else {
                Color.black.opacity(0.14)
                    .ignoresSafeArea()
                    .onTapGesture { handleBackdropTap() }
            }

            // Main Surface (Fullscreen vs Floating Liquid Glass Window)
            Group {
                if store.config.displayMode == .fullscreen {
                    mainContent
                } else {
                    mainContent
                        .frame(width: 1060, height: 680)
                        .background(
                            LiquidGlassSurface(
                                cornerRadius: 30,
                                style: .regular,
                                tintColor: NSColor.black.withAlphaComponent(0.24),
                                isInteractive: false
                            )
                            .shadow(color: .black.opacity(0.42), radius: 40, y: 18)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 30, style: .continuous))
                }
            }
            .scaleEffect(state.isAppearing ? 1.0 : 1.04)
            .opacity(state.isAppearing ? 1.0 : 0.0)
            .blur(radius: hasActiveModal ? 12 : 0)
            .allowsHitTesting(!hasActiveModal)

            // Folder Modal Overlay
            if let folderID = state.openFolderID,
               let folder = store.folder(withID: folderID) {
                FolderModalView(
                    folder: folder,
                    store: store,
                    state: state,
                    currentPage: state.currentPage,
                    onClose: {
                        withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
                            state.openFolderID = nil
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

            // Rename App Modal
            if let app = state.renamingApp {
                renameModal(for: app)
                    .transition(.scale(scale: 0.92).combined(with: .opacity))
                    .zIndex(20)
            }

            // Uninstall Confirmation Modal
            if let app = state.uninstallingApp {
                uninstallConfirmModal(for: app)
                    .transition(.scale(scale: 0.92).combined(with: .opacity))
                    .zIndex(25)
            }

            // Uninstall Permission Guide Modal
            if let app = state.uninstallPermissionErrorApp {
                uninstallPermissionModal(for: app)
                    .transition(.scale(scale: 0.92).combined(with: .opacity))
                    .zIndex(30)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            isSearchFocused = true
        }
    }

    private func handleBackdropTap() {
        if state.uninstallPermissionErrorApp != nil {
            state.uninstallPermissionErrorApp = nil
        } else if state.uninstallingApp != nil {
            state.uninstallingApp = nil
        } else if state.renamingApp != nil {
            state.renamingApp = nil
        } else if state.openFolderID != nil {
            withAnimation(.spring(response: 0.25, dampingFraction: 0.88)) {
                state.openFolderID = nil
            }
        } else if state.isJiggleMode {
            withAnimation(.easeOut(duration: 0.18)) {
                state.isJiggleMode = false
            }
        } else {
            onDismiss()
        }
    }

    private var mainContent: some View {
        let isWindow = (store.config.displayMode == .window)
        let displayedPages = store.displayedPages()

        return VStack(spacing: 0) {
            // Top Bar: Search Pill with ... Menu + optional Jiggle Done button
            ZStack {
                searchBar
                if state.isJiggleMode {
                    HStack {
                        Spacer()
                        Button {
                            withAnimation(.easeOut(duration: 0.18)) {
                                state.isJiggleMode = false
                            }
                        } label: {
                            Text(L10n.done)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 18)
                                .padding(.vertical, 8)
                                .background(
                                    LiquidGlassSurface(
                                        cornerRadius: 16,
                                        style: .regular,
                                        tintColor: NSColor.systemBlue.withAlphaComponent(0.35),
                                        isInteractive: true
                                    )
                                )
                        }
                        .buttonStyle(.plain)
                        .padding(.trailing, isWindow ? 28 : 56)
                    }
                }
            }
            .padding(.top, isWindow ? 24 : 38)
            .padding(.bottom, isWindow ? 16 : 24)

            // Main Content Area
            if !state.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                searchResultsGrid
            } else if store.config.browseStyle == .scroll {
                scrollableGrid
            } else {
                pagedGrid(displayedPages: displayedPages)
            }

            Spacer(minLength: 8)

            // Page Indicator Dots (only in Paged mode without active search)
            if state.searchText.isEmpty && store.config.browseStyle == .paged && displayedPages.count > 1 {
                pageIndicator(pageCount: displayedPages.count)
                    .padding(.bottom, isWindow ? 18 : 28)
            } else {
                Spacer().frame(height: isWindow ? 14 : 24)
            }
        }
    }

    // MARK: - Search Bar + Right "..." Settings Menu

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(.white.opacity(0.75))

            TextField(L10n.searchPlaceholder, text: $state.searchText)
                .textFieldStyle(.plain)
                .font(.system(size: 15))
                .foregroundColor(.white)
                .focused($isSearchFocused)
                .onSubmit {
                    let matches = store.searchApps(query: state.searchText)
                    if let first = matches.first {
                        onLaunchApp(first)
                    }
                }

            if !state.searchText.isEmpty {
                Button {
                    state.searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundColor(.white.opacity(0.65))
                }
                .buttonStyle(.plain)
            }

            // Three-dot (...) menu matching LaunchOS (100% free, no PRO badges)
            Menu {
                Button {
                    onOpenSettings()
                } label: {
                    Label(L10n.settings, systemImage: "gearshape")
                }

                Divider()

                // Sort By Submenu
                Menu("\(L10n.sortBy) (\(store.config.sortOption.shortTitle))") {
                    sortMenuButton(.custom, title: L10n.sortCustom)

                    Menu(L10n.sortName) {
                        sortMenuButton(.nameAsc, title: L10n.sortNameAsc)
                        sortMenuButton(.nameDesc, title: L10n.sortNameDesc)
                    }

                    Menu(L10n.sortDateAdded) {
                        sortMenuButton(.dateAddedDesc, title: L10n.sortDateNewest)
                        sortMenuButton(.dateAddedAsc, title: L10n.sortDateOldest)
                    }

                    Menu(L10n.sortLastUsed) {
                        sortMenuButton(.lastUsedDesc, title: L10n.sortLastUsedRecent)
                        sortMenuButton(.lastUsedAsc, title: L10n.sortLastUsedOldest)
                    }

                    Menu(L10n.sortMostUsed) {
                        sortMenuButton(.mostUsedDesc, title: L10n.sortMostUsedHigh)
                        sortMenuButton(.mostUsedAsc, title: L10n.sortMostUsedLow)
                    }
                }

                Divider()

                // Display Mode Submenu
                Menu(L10n.displayMode) {
                    ForEach(DisplayMode.allCases) { mode in
                        Button {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                                store.config.displayMode = mode
                            }
                        } label: {
                            if store.config.displayMode == mode {
                                Label(mode.title, systemImage: "checkmark")
                            } else {
                                Text(mode.title)
                            }
                        }
                    }
                }

                // Browse Style Submenu
                Menu(L10n.browseStyle) {
                    ForEach(BrowseStyle.allCases) { style in
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                store.config.browseStyle = style
                            }
                        } label: {
                            if store.config.browseStyle == style {
                                Label(style.title, systemImage: "checkmark")
                            } else {
                                Text(style.title)
                            }
                        }
                    }
                }

                Divider()

                Button(L10n.tidyLayout) {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) {
                        store.tidyLayout()
                        state.currentPage = 0
                    }
                }

                Divider()

                Button(L10n.permissionsGuide) {
                    onOpenPermissionGuide()
                }

                Button(L10n.rescanApps) {
                    IconCache.shared.clear()
                    store.rescanApps(preserveLayout: true)
                }

                Divider()

                Button(L10n.restart) {
                    onRestartApp()
                }

                Button(L10n.quit) {
                    onQuitApp()
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 16, weight: .regular))
                    .foregroundColor(.white.opacity(0.78))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .frame(width: 316)
        .background(
            LiquidGlassSurface(
                cornerRadius: 20,
                style: .regular,
                tintColor: NSColor.white.withAlphaComponent(0.08),
                isInteractive: true
            )
            .shadow(color: .black.opacity(0.22), radius: 14, y: 6)
        )
    }

    private func sortMenuButton(_ option: SortOption, title: String) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) {
                store.config.sortOption = option
                state.currentPage = 0
            }
        } label: {
            if store.config.sortOption == option {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
    }

    // MARK: - Paged Grid

    private func pagedGrid(displayedPages: [[GridEntry]]) -> some View {
        let safePage = min(max(0, state.currentPage), max(0, displayedPages.count - 1))
        let entries = displayedPages.indices.contains(safePage) ? displayedPages[safePage] : []
        let colCount = store.config.gridDensity.columns
        let isWindow = (store.config.displayMode == .window)
        let columns = Array(
            repeating: GridItem(.flexible(minimum: isWindow ? 84 : 100, maximum: isWindow ? 140 : 170), spacing: isWindow ? 10 : 16),
            count: colCount
        )

        return HStack(spacing: 0) {
            pageEdgeButton(direction: -1, enabled: safePage > 0, pageCount: displayedPages.count)

            LazyVGrid(columns: columns, spacing: isWindow ? 18 : 26) {
                ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                    makeTile(entry: entry, page: safePage, index: index)
                }
            }
            .padding(.horizontal, isWindow ? 16 : 44)
            .frame(maxWidth: isWindow ? 960 : 1280)
            .id("\(safePage)-\(store.config.sortOption.rawValue)")
            .transition(.opacity)

            pageEdgeButton(direction: 1, enabled: safePage < displayedPages.count - 1, pageCount: displayedPages.count)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    // MARK: - Scrollable Grid (Browse Style: Scroll)

    private var scrollableGrid: some View {
        let entries = store.displayedFlatEntries()
        let colCount = store.config.gridDensity.columns
        let isWindow = (store.config.displayMode == .window)
        let columns = Array(
            repeating: GridItem(.flexible(minimum: isWindow ? 84 : 100, maximum: isWindow ? 140 : 170), spacing: isWindow ? 10 : 16),
            count: colCount
        )

        return ScrollView {
            LazyVGrid(columns: columns, spacing: isWindow ? 18 : 26) {
                ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                    makeTile(entry: entry, page: nil, index: index)
                }
            }
            .padding(.horizontal, isWindow ? 36 : 72)
            .padding(.vertical, 12)
            .frame(maxWidth: isWindow ? 980 : 1280)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func makeTile(entry: GridEntry, page: Int?, index: Int) -> some View {
        GridEntryTile(
            entry: entry,
            store: store,
            currentPage: page,
            iconSize: iconSize,
            isJiggleMode: state.isJiggleMode,
            jigglePhase: index % 2 == 0 ? 1.0 : -1.0,
            dropIntent: dragState.dropTargets[entry.id] ?? .none,
            onTap: {
                if state.isJiggleMode { return }
                switch entry {
                case .app(let app):
                    onLaunchApp(app)
                case .folder(let folder):
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                        state.openFolderID = folder.id
                    }
                }
            },
            onLongPress: {
                withAnimation(.easeInOut(duration: 0.16)) {
                    state.isJiggleMode = true
                }
            },
            onDismissOverlay: onDismiss,
            onRequestRename: { app in
                renameState.text = store.displayName(for: app)
                state.renamingApp = app
            },
            onRequestUninstall: { app in
                state.uninstallingApp = app
            }
        )
        .onDrag {
            self.dragState.draggedEntryID = entry.id
            return NSItemProvider(object: entry.id as NSString)
        }
        .onDrop(
            of: [.text],
            delegate: GridEntryDropDelegate(
                targetEntry: entry,
                targetPage: page ?? 0,
                targetIndex: index,
                dragState: dragState,
                store: store
            )
        )
    }

    private func pageEdgeButton(direction: Int, enabled: Bool, pageCount: Int) -> some View {
        Button {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) {
                state.currentPage = min(max(0, state.currentPage + direction), max(0, pageCount - 1))
            }
        } label: {
            Image(systemName: direction < 0 ? "chevron.compact.left" : "chevron.compact.right")
                .font(.system(size: 32, weight: .light))
                .foregroundColor(.white.opacity(enabled ? 0.35 : 0.0))
                .frame(width: 40, height: 220)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }

    // MARK: - Search Results Grid

    private var searchResultsGrid: some View {
        let matches = store.searchApps(query: state.searchText)
        let isWindow = (store.config.displayMode == .window)
        let columns = Array(
            repeating: GridItem(.flexible(minimum: isWindow ? 84 : 100, maximum: isWindow ? 140 : 170), spacing: isWindow ? 10 : 16),
            count: store.config.gridDensity.columns
        )

        return Group {
            if matches.isEmpty {
                VStack(spacing: 12) {
                    Spacer()
                    Image(systemName: "app.dashed")
                        .font(.system(size: 44, weight: .thin))
                        .foregroundColor(.white.opacity(0.45))
                    Text(L10n.noMatchingApps)
                        .font(.system(size: 16))
                        .foregroundColor(.white.opacity(0.65))
                    Spacer()
                }
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: isWindow ? 18 : 26) {
                        ForEach(Array(matches.enumerated()), id: \.element.id) { idx, app in
                            GridEntryTile(
                                entry: .app(app),
                                store: store,
                                currentPage: nil,
                                iconSize: iconSize,
                                isJiggleMode: state.isJiggleMode,
                                jigglePhase: idx % 2 == 0 ? 1.0 : -1.0,
                                dropIntent: .none,
                                onTap: {
                                    if !state.isJiggleMode {
                                        onLaunchApp(app)
                                    }
                                },
                                onLongPress: {
                                    withAnimation(.easeInOut(duration: 0.16)) {
                                        state.isJiggleMode = true
                                    }
                                },
                                onDismissOverlay: onDismiss,
                                onRequestRename: { a in
                                    renameState.text = store.displayName(for: a)
                                    state.renamingApp = a
                                },
                                onRequestUninstall: { a in
                                    state.uninstallingApp = a
                                }
                            )
                        }
                    }
                    .padding(.horizontal, isWindow ? 36 : 72)
                    .padding(.vertical, 12)
                    .frame(maxWidth: isWindow ? 980 : 1280)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Page Indicator

    private func pageIndicator(pageCount: Int) -> some View {
        HStack(spacing: 10) {
            ForEach(0..<pageCount, id: \.self) { idx in
                Circle()
                    .fill(idx == state.currentPage ? Color.white : Color.white.opacity(0.35))
                    .frame(width: 8, height: 8)
                    .scaleEffect(idx == state.currentPage ? 1.15 : 1.0)
                    .onTapGesture {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) {
                            state.currentPage = idx
                        }
                    }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 9)
        .background(
            LiquidGlassSurface(
                cornerRadius: 14,
                style: .clear,
                tintColor: NSColor.white.withAlphaComponent(0.06),
                isInteractive: true
            )
        )
    }

    // MARK: - Rename Modal

    private func renameModal(for app: AppItem) -> some View {
        VStack(spacing: 16) {
            Image(nsImage: IconCache.shared.icon(for: app.bundlePath))
                .resizable()
                .frame(width: 56, height: 56)

            Text(L10n.renameAppTitle)
                .font(.system(size: 17, weight: .semibold))
                .foregroundColor(.white)

            TextField(app.name, text: $renameState.text)
                .textFieldStyle(.plain)
                .font(.system(size: 15))
                .foregroundColor(.white)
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
                .onSubmit {
                    store.renameApp(app, to: renameState.text)
                    state.renamingApp = nil
                }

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
    }

    // MARK: - Uninstall Confirmation Modal

    private func uninstallConfirmModal(for app: AppItem) -> some View {
        let displayName = store.displayName(for: app)
        return VStack(spacing: 16) {
            Image(nsImage: IconCache.shared.icon(for: app.bundlePath))
                .resizable()
                .frame(width: 60, height: 60)

            Text(L10n.uninstallConfirmTitle(displayName))
                .font(.system(size: 17, weight: .semibold))
                .foregroundColor(.white)
                .multilineTextAlignment(.center)

            Text(L10n.uninstallConfirmMessage)
                .font(.system(size: 13))
                .foregroundColor(.white.opacity(0.75))
                .multilineTextAlignment(.center)

            HStack(spacing: 12) {
                Button(L10n.cancel) {
                    state.uninstallingApp = nil
                }
                .buttonStyle(.bordered)

                Button(role: .destructive) {
                    performUninstall(app)
                } label: {
                    Text(L10n.moveToTrash)
                        .foregroundColor(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .background(Color.red.opacity(0.85))
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
            }
            .padding(.top, 4)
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
    }

    // MARK: - Uninstall Permission Guide Modal

    private func uninstallPermissionModal(for app: AppItem) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "lock.shield.fill")
                .font(.system(size: 38))
                .foregroundColor(.orange)

            Text(L10n.uninstallPermissionTitle)
                .font(.system(size: 17, weight: .semibold))
                .foregroundColor(.white)

            Text(L10n.uninstallPermissionMessage)
                .font(.system(size: 12.5))
                .foregroundColor(.white.opacity(0.8))
                .multilineTextAlignment(.center)

            VStack(spacing: 8) {
                Button(L10n.openAppManagementSettings) {
                    PermissionManager.shared.openAppManagementSettings()
                    state.uninstallPermissionErrorApp = nil
                    onDismiss()
                }
                .buttonStyle(.borderedProminent)
                .frame(maxWidth: .infinity)

                Button(L10n.openFullDiskAccess) {
                    PermissionManager.shared.openFullDiskAccessSettings()
                    state.uninstallPermissionErrorApp = nil
                    onDismiss()
                }
                .buttonStyle(.bordered)
                .frame(maxWidth: .infinity)

                HStack {
                    Button(L10n.showInFinder) {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: app.bundlePath)])
                        state.uninstallPermissionErrorApp = nil
                        onDismiss()
                    }
                    .buttonStyle(.plain)
                    .foregroundColor(.white.opacity(0.85))
                    .font(.system(size: 12.5))

                    Spacer()

                    Button(L10n.cancel) {
                        state.uninstallPermissionErrorApp = nil
                    }
                    .buttonStyle(.plain)
                    .foregroundColor(.white.opacity(0.7))
                    .font(.system(size: 12.5))
                }
                .padding(.top, 4)
            }
        }
        .padding(24)
        .frame(width: 400)
        .background(
            LiquidGlassSurface(
                cornerRadius: 24,
                style: .regular,
                tintColor: NSColor.black.withAlphaComponent(0.32),
                isInteractive: false
            )
            .shadow(color: .black.opacity(0.45), radius: 30, y: 12)
        )
    }

    private func performUninstall(_ app: AppItem) {
        state.uninstallingApp = nil
        switch AppActionService.uninstallApp(app) {
        case .success:
            store.removeAppPermanently(bundlePath: app.bundlePath)
        case .failure:
            state.uninstallPermissionErrorApp = app
        }
    }
}

// MARK: - Grid Entry Tile

@MainActor
private final class TileVisualState: ObservableObject {
    @Published var isHovering = false
    @Published var jiggleAngle: Double = 0
}

private struct GridEntryTile: View {
    let entry: GridEntry
    @ObservedObject var store: LayoutStore
    let currentPage: Int?
    let iconSize: CGFloat
    let isJiggleMode: Bool
    let jigglePhase: Double
    let dropIntent: DropIntent
    let onTap: () -> Void
    let onLongPress: () -> Void
    let onDismissOverlay: () -> Void
    let onRequestRename: (AppItem) -> Void
    let onRequestUninstall: (AppItem) -> Void

    @ObservedObject private var visual = TileVisualState()

    private var canUninstall: Bool {
        if case .app(let app) = entry {
            return AppActionService.isUninstallable(app)
        }
        return false
    }

    var body: some View {
        ZStack {
            VStack(spacing: 8) {
                ZStack(alignment: .topTrailing) {
                    Group {
                        switch entry {
                        case .app(let app):
                            Image(nsImage: IconCache.shared.icon(for: app.bundlePath))
                                .resizable()
                                .interpolation(.high)
                                .aspectRatio(contentMode: .fit)
                                .frame(width: iconSize, height: iconSize)
                                .shadow(color: .black.opacity(0.28), radius: 8, y: 4)
                        case .folder(let folder):
                            FolderPreviewIcon(folder: folder, size: iconSize)
                        }
                    }
                    .scaleEffect(dropIntent == .combineFolder ? 1.12 : (visual.isHovering && !isJiggleMode ? 1.05 : 1.0))
                    .overlay(
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .stroke(Color.white.opacity(dropIntent == .combineFolder ? 0.85 : 0), lineWidth: 3)
                            .padding(-4)
                    )
                    .animation(.easeOut(duration: 0.14), value: visual.isHovering)
                    .animation(.easeOut(duration: 0.14), value: dropIntent)

                    if isJiggleMode && canUninstall, case .app(let app) = entry {
                        Button {
                            onRequestUninstall(app)
                        } label: {
                            ZStack {
                                Circle()
                                    .fill(Color.white.opacity(0.92))
                                    .frame(width: 24, height: 24)
                                    .shadow(color: .black.opacity(0.35), radius: 4, y: 2)
                                Image(systemName: "xmark")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundColor(.black.opacity(0.8))
                            }
                        }
                        .buttonStyle(.plain)
                        .offset(x: 6, y: -6)
                        .transition(.scale.combined(with: .opacity))
                    }
                }
                .rotationEffect(.degrees(isJiggleMode ? visual.jiggleAngle : 0))

                Text(store.displayName(for: entry))
                    .font(.system(size: 13, weight: .regular))
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .shadow(color: .black.opacity(0.65), radius: 3, y: 1)
                    .frame(maxWidth: 130)
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 8)
            .contentShape(Rectangle())
            .onHover { hovering in
                visual.isHovering = hovering
            }
            .onTapGesture {
                onTap()
            }
            .onLongPressGesture(minimumDuration: 0.45) {
                onLongPress()
            }
            .contextMenu {
                contextMenuContent
            }
            .onChange(of: isJiggleMode) { _, active in
                updateJiggleAnimation(active)
            }
            .onAppear {
                updateJiggleAnimation(isJiggleMode)
            }

            if dropIntent == .insertBefore {
                HStack {
                    Capsule()
                        .fill(Color.white.opacity(0.9))
                        .frame(width: 3.5, height: iconSize * 0.9)
                    Spacer()
                }
            } else if dropIntent == .insertAfter {
                HStack {
                    Spacer()
                    Capsule()
                        .fill(Color.white.opacity(0.9))
                        .frame(width: 3.5, height: iconSize * 0.9)
                }
            }
        }
    }

    private func updateJiggleAnimation(_ active: Bool) {
        if active {
            visual.jiggleAngle = -2.2 * jigglePhase
            withAnimation(.easeInOut(duration: 0.13).repeatForever(autoreverses: true)) {
                visual.jiggleAngle = 2.2 * jigglePhase
            }
        } else {
            withAnimation(.easeOut(duration: 0.12)) {
                visual.jiggleAngle = 0
            }
        }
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

                let folders = store.allFolders()
                if !folders.isEmpty {
                    Divider()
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

        case .folder:
            Button(L10n.open) { onTap() }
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

    var body: some View {
        let previewApps = Array(folder.apps.prefix(9))
        let miniSize = size * 0.22
        let spacing = size * 0.05

        ZStack {
            LiquidGlassSurface(
                cornerRadius: size * 0.22,
                style: .clear,
                tintColor: NSColor.white.withAlphaComponent(0.10),
                isInteractive: true
            )
            .shadow(color: .black.opacity(0.26), radius: 10, y: 4)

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
            .padding(size * 0.12)
        }
        .frame(width: size, height: size)
    }
}

// MARK: - Drop Delegate for Reordering & Folder Creation

private struct GridEntryDropDelegate: DropDelegate {
    let targetEntry: GridEntry
    let targetPage: Int
    let targetIndex: Int
    let dragState: LaunchpadDragState
    let store: LayoutStore

    private func computeIntent(location: CGPoint, sourceID: String) -> DropIntent {
        guard sourceID != targetEntry.id else { return .none }
        let isSourceApp = sourceID.hasPrefix("app:")
        if isSourceApp && location.x > 36 && location.x < 104 {
            return .combineFolder
        } else if location.x <= 36 {
            return .insertBefore
        } else {
            return .insertAfter
        }
    }

    func dropEntered(info: DropInfo) {
        guard let sourceID = dragState.draggedEntryID else { return }
        dragState.dropTargets[targetEntry.id] = computeIntent(location: info.location, sourceID: sourceID)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        guard let sourceID = dragState.draggedEntryID else { return DropProposal(operation: .forbidden) }
        dragState.dropTargets[targetEntry.id] = computeIntent(location: info.location, sourceID: sourceID)
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) {
        dragState.dropTargets[targetEntry.id] = nil
    }

    func performDrop(info: DropInfo) -> Bool {
        defer {
            dragState.dropTargets.removeAll()
            dragState.draggedEntryID = nil
        }
        guard let sourceID = dragState.draggedEntryID, sourceID != targetEntry.id else { return false }
        let intent = computeIntent(location: info.location, sourceID: sourceID)

        switch intent {
        case .combineFolder:
            store.combineAppsIntoFolder(sourceAppID: sourceID, targetEntryID: targetEntry.id)
        case .insertBefore:
            store.moveEntry(id: sourceID, toPage: targetPage, targetIndex: targetIndex)
        case .insertAfter:
            store.moveEntry(id: sourceID, toPage: targetPage, targetIndex: targetIndex + 1)
        case .none:
            return false
        }
        return true
    }
}

// MARK: - Folder Modal View

@MainActor
private final class FolderEditState: ObservableObject {
    @Published var folderName: String = ""
    @Published var isEditingTitle = false
}

private struct FolderModalView: View {
    let folder: FolderItem
    @ObservedObject var store: LayoutStore
    @ObservedObject var state: OverlayState
    let currentPage: Int
    let onClose: () -> Void
    let onDismissOverlay: () -> Void
    let onLaunchApp: (AppItem) -> Void
    let onRequestRename: (AppItem) -> Void
    let onRequestUninstall: (AppItem) -> Void

    @ObservedObject private var editState = FolderEditState()

    var body: some View {
        VStack(spacing: 20) {
            if editState.isEditingTitle {
                TextField(L10n.folderNamePlaceholder, text: $editState.folderName, onCommit: {
                    store.renameFolder(folderID: folder.id, newName: editState.folderName)
                    editState.isEditingTitle = false
                })
                .textFieldStyle(.plain)
                .font(.system(size: 24, weight: .semibold))
                .foregroundColor(.white)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.16)))
                .frame(width: 280)
            } else {
                Text(folder.name)
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundColor(.white)
                    .onTapGesture {
                        editState.folderName = folder.name
                        editState.isEditingTitle = true
                    }
            }

            ScrollView {
                let columns = Array(repeating: GridItem(.fixed(118), spacing: 18), count: 4)
                LazyVGrid(columns: columns, spacing: 22) {
                    ForEach(folder.apps) { app in
                        VStack(spacing: 8) {
                            ZStack(alignment: .topTrailing) {
                                Image(nsImage: IconCache.shared.icon(for: app.bundlePath))
                                    .resizable()
                                    .interpolation(.high)
                                    .aspectRatio(contentMode: .fit)
                                    .frame(width: 78, height: 78)
                                    .shadow(color: .black.opacity(0.28), radius: 6, y: 3)

                                if state.isJiggleMode && AppActionService.isUninstallable(app) {
                                    Button {
                                        onRequestUninstall(app)
                                    } label: {
                                        ZStack {
                                            Circle()
                                                .fill(Color.white.opacity(0.92))
                                                .frame(width: 22, height: 22)
                                            Image(systemName: "xmark")
                                                .font(.system(size: 10, weight: .bold))
                                                .foregroundColor(.black.opacity(0.8))
                                        }
                                    }
                                    .buttonStyle(.plain)
                                    .offset(x: 6, y: -6)
                                }
                            }

                            Text(store.displayName(for: app))
                                .font(.system(size: 13))
                                .foregroundColor(.white)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .frame(maxWidth: 112)
                        }
                        .padding(6)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            if !state.isJiggleMode {
                                onLaunchApp(app)
                            }
                        }
                        .onLongPressGesture(minimumDuration: 0.45) {
                            withAnimation(.easeInOut(duration: 0.16)) {
                                state.isJiggleMode = true
                            }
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
                    }
                }
                .padding(16)
            }
            .frame(maxHeight: 420)
        }
        .padding(.vertical, 28)
        .padding(.horizontal, 36)
        .frame(width: 600)
        .background(
            LiquidGlassSurface(
                cornerRadius: 32,
                style: .regular,
                tintColor: NSColor.white.withAlphaComponent(0.08),
                isInteractive: false
            )
            .shadow(color: .black.opacity(0.42), radius: 36, y: 14)
        )
        .onAppear {
            editState.folderName = folder.name
        }
    }
}
