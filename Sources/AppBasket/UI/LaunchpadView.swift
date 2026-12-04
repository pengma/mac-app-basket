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

struct LaunchpadView: View {
    @ObservedObject var store: LayoutStore
    @ObservedObject var state: OverlayState
    let onDismiss: () -> Void
    let onLaunchApp: (AppItem) -> Void

    @ObservedObject private var dragState = LaunchpadDragState()
    @FocusState private var isSearchFocused: Bool

    private var iconSize: CGFloat {
        switch store.config.gridDensity {
        case .spacious: return 96
        case .classic: return 86
        case .compact: return 76
        }
    }

    var body: some View {
        ZStack {
            // Fullscreen blurred backdrop
            VisualEffectView(material: .fullScreenUI, blendingMode: .behindWindow)
                .ignoresSafeArea()
            Color.black.opacity(0.26)
                .ignoresSafeArea()
                .onTapGesture {
                    if state.openFolderID != nil {
                        withAnimation(.spring(response: 0.25, dampingFraction: 0.88)) {
                            state.openFolderID = nil
                        }
                    } else {
                        onDismiss()
                    }
                }

            VStack(spacing: 0) {
                // Top Search Bar
                searchBar
                    .padding(.top, 38)
                    .padding(.bottom, 24)

                // Main Content Area
                if !state.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    searchResultsGrid
                } else {
                    pagedGrid
                }

                Spacer(minLength: 12)

                // Page Indicator Dots
                if state.searchText.isEmpty && store.pages.count > 1 {
                    pageIndicator
                        .padding(.bottom, 28)
                } else {
                    Spacer().frame(height: 28)
                }
            }
            .scaleEffect(state.isAppearing ? 1.0 : 1.06)
            .opacity(state.isAppearing ? 1.0 : 0.0)
            .blur(radius: state.openFolderID != nil ? 12 : 0)
            .allowsHitTesting(state.openFolderID == nil)

            // Folder Modal Overlay
            if let folderID = state.openFolderID,
               let folder = store.folder(withID: folderID) {
                FolderModalView(
                    folder: folder,
                    store: store,
                    currentPage: state.currentPage,
                    onClose: {
                        withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
                            state.openFolderID = nil
                        }
                    },
                    onLaunchApp: onLaunchApp
                )
                .transition(.scale(scale: 0.88).combined(with: .opacity))
                .zIndex(10)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            isSearchFocused = true
        }
    }

    // MARK: - Search Bar

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(.white.opacity(0.75))

            TextField("搜索", text: $state.searchText)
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
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .frame(width: 260)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.white.opacity(0.14))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color.white.opacity(0.25), lineWidth: 0.8)
                )
        )
    }

    // MARK: - Paged Grid

    private var pagedGrid: some View {
        let safePage = min(max(0, state.currentPage), max(0, store.pages.count - 1))
        let entries = store.pages.indices.contains(safePage) ? store.pages[safePage] : []
        let colCount = store.config.gridDensity.columns
        let columns = Array(repeating: GridItem(.flexible(minimum: 100, maximum: 170), spacing: 16), count: colCount)

        return HStack(spacing: 0) {
            // Left edge page-flip zone
            pageEdgeButton(direction: -1, enabled: safePage > 0)

            LazyVGrid(columns: columns, spacing: 26) {
                ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                    GridEntryTile(
                        entry: entry,
                        iconSize: iconSize,
                        dropIntent: dragState.dropTargets[entry.id] ?? .none,
                        onTap: {
                            switch entry {
                            case .app(let app):
                                onLaunchApp(app)
                            case .folder(let folder):
                                withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                                    state.openFolderID = folder.id
                                }
                            }
                        },
                        onRevealInFinder: { app in
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: app.bundlePath)])
                            onDismiss()
                        },
                        onMovePage: { delta in
                            store.moveEntryToAdjacentPage(id: entry.id, delta: delta)
                        },
                        canMovePrev: safePage > 0,
                        canMoveNext: true
                    )
                    .onDrag {
                        self.dragState.draggedEntryID = entry.id
                        return NSItemProvider(object: entry.id as NSString)
                    }
                    .onDrop(
                        of: [.text],
                        delegate: GridEntryDropDelegate(
                            targetEntry: entry,
                            targetPage: safePage,
                            targetIndex: index,
                            dragState: dragState,
                            store: store
                        )
                    )
                }
            }
            .padding(.horizontal, 44)
            .frame(maxWidth: 1280)
            .id(safePage)
            .transition(.opacity)

            // Right edge page-flip zone
            pageEdgeButton(direction: 1, enabled: safePage < store.pages.count - 1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func pageEdgeButton(direction: Int, enabled: Bool) -> some View {
        Button {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) {
                state.currentPage = min(max(0, state.currentPage + direction), max(0, store.pages.count - 1))
            }
        } label: {
            Image(systemName: direction < 0 ? "chevron.compact.left" : "chevron.compact.right")
                .font(.system(size: 32, weight: .light))
                .foregroundColor(.white.opacity(enabled ? 0.35 : 0.0))
                .frame(width: 44, height: 220)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }

    // MARK: - Search Results Grid

    private var searchResultsGrid: some View {
        let matches = store.searchApps(query: state.searchText)
        let columns = Array(repeating: GridItem(.flexible(minimum: 100, maximum: 170), spacing: 16), count: store.config.gridDensity.columns)

        return Group {
            if matches.isEmpty {
                VStack(spacing: 12) {
                    Spacer()
                    Image(systemName: "app.dashed")
                        .font(.system(size: 44, weight: .thin))
                        .foregroundColor(.white.opacity(0.45))
                    Text("未找到匹配的应用")
                        .font(.system(size: 16))
                        .foregroundColor(.white.opacity(0.65))
                    Spacer()
                }
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 26) {
                        ForEach(matches) { app in
                            GridEntryTile(
                                entry: .app(app),
                                iconSize: iconSize,
                                dropIntent: .none,
                                onTap: { onLaunchApp(app) },
                                onRevealInFinder: { a in
                                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: a.bundlePath)])
                                    onDismiss()
                                },
                                onMovePage: nil,
                                canMovePrev: false,
                                canMoveNext: false
                            )
                        }
                    }
                    .padding(.horizontal, 72)
                    .padding(.vertical, 12)
                    .frame(maxWidth: 1280)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Page Indicator

    private var pageIndicator: some View {
        HStack(spacing: 10) {
            ForEach(0..<store.pages.count, id: \.self) { idx in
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
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }
}

// MARK: - Grid Entry Tile

@MainActor
private final class TileHoverState: ObservableObject {
    @Published var isHovering = false
}

private struct GridEntryTile: View {
    let entry: GridEntry
    let iconSize: CGFloat
    let dropIntent: DropIntent
    let onTap: () -> Void
    let onRevealInFinder: (AppItem) -> Void
    let onMovePage: ((Int) -> Void)?
    let canMovePrev: Bool
    let canMoveNext: Bool

    @ObservedObject private var hoverState = TileHoverState()

    var body: some View {
        ZStack {
            VStack(spacing: 8) {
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
                .scaleEffect(dropIntent == .combineFolder ? 1.12 : (hoverState.isHovering ? 1.05 : 1.0))
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .stroke(Color.white.opacity(dropIntent == .combineFolder ? 0.85 : 0), lineWidth: 3)
                        .padding(-4)
                )
                .animation(.easeOut(duration: 0.14), value: hoverState.isHovering)
                .animation(.easeOut(duration: 0.14), value: dropIntent)

                Text(entry.displayName)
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
                hoverState.isHovering = hovering
            }
            .onTapGesture {
                onTap()
            }
            .contextMenu {
                if case .app(let app) = entry {
                    Button("打开") { onTap() }
                    Button("在 Finder 中显示") { onRevealInFinder(app) }
                    Divider()
                }
                if let onMovePage {
                    if canMovePrev {
                        Button("移到上一页") { onMovePage(-1) }
                    }
                    if canMoveNext {
                        Button("移到下一页") { onMovePage(1) }
                    }
                }
            }

            // Reorder insertion bar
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
            RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
                .fill(Color.white.opacity(0.22))
                .overlay(
                    RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
                        .stroke(Color.white.opacity(0.28), lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.25), radius: 8, y: 4)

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
        // Approximate cell width ~140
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
    let currentPage: Int
    let onClose: () -> Void
    let onLaunchApp: (AppItem) -> Void

    @ObservedObject private var editState = FolderEditState()

    var body: some View {
        VStack(spacing: 20) {
            // Folder Title
            if editState.isEditingTitle {
                TextField("文件夹名称", text: $editState.folderName, onCommit: {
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

            // Apps Grid inside Folder
            ScrollView {
                let columns = Array(repeating: GridItem(.fixed(118), spacing: 18), count: 4)
                LazyVGrid(columns: columns, spacing: 22) {
                    ForEach(folder.apps) { app in
                        VStack(spacing: 8) {
                            Image(nsImage: IconCache.shared.icon(for: app.bundlePath))
                                .resizable()
                                .interpolation(.high)
                                .aspectRatio(contentMode: .fit)
                                .frame(width: 78, height: 78)
                                .shadow(color: .black.opacity(0.28), radius: 6, y: 3)

                            Text(app.name)
                                .font(.system(size: 13))
                                .foregroundColor(.white)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .frame(maxWidth: 112)
                        }
                        .padding(6)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            onLaunchApp(app)
                        }
                        .contextMenu {
                            Button("打开") { onLaunchApp(app) }
                            Button("在 Finder 中显示") {
                                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: app.bundlePath)])
                                onClose()
                            }
                            Divider()
                            Button("移出文件夹") {
                                store.removeAppFromFolder(app: app, folderID: folder.id, preferredPage: currentPage)
                                if folder.apps.count <= 2 {
                                    onClose()
                                }
                            }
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
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .fill(Color.white.opacity(0.18))
                .background(
                    VisualEffectView(material: .hudWindow, blendingMode: .withinWindow)
                        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 28, style: .continuous)
                        .stroke(Color.white.opacity(0.28), lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.45), radius: 32, y: 12)
        )
        .onAppear {
            editState.folderName = folder.name
        }
    }
}
