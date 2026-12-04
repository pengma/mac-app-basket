import SwiftUI
import AppKit

@MainActor
private final class SmartUninstallViewModel: ObservableObject {
    @Published var items: [UninstallCandidateItem] = []
    @Published var selectedPaths: Set<String> = []
    @Published var expandedCategories: Set<UninstallFileCategory> = Set(UninstallFileCategory.allCases)
    @Published var isScanning: Bool = true
    @Published var hasFullDiskAccess: Bool = PermissionManager.shared.hasFullDiskAccess

    func startScan(for app: AppItem) {
        isScanning = true
        PermissionManager.shared.refresh()
        hasFullDiskAccess = PermissionManager.shared.hasFullDiskAccess

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let scanned = AppActionService.scanRelatedFiles(for: app)
            DispatchQueue.main.async {
                guard let self else { return }
                self.items = scanned
                self.selectedPaths = Set(scanned.map(\.id))
                self.isScanning = false
            }
        }
    }

    func items(in category: UninstallFileCategory) -> [UninstallCandidateItem] {
        items.filter { $0.category == category }
    }

    func totalBytes(for list: [UninstallCandidateItem]) -> Int64 {
        list.reduce(0) { $0 + $1.sizeBytes }
    }

    var totalBytes: Int64 {
        totalBytes(for: items)
    }

    var selectedBytes: Int64 {
        items.filter { selectedPaths.contains($0.id) }.reduce(0) { $0 + $1.sizeBytes }
    }

    var allSelected: Bool {
        !items.isEmpty && selectedPaths.count == items.count
    }

    func isAllSelected(in category: UninstallFileCategory) -> Bool {
        let catItems = items(in: category)
        guard !catItems.isEmpty else { return false }
        return catItems.allSatisfy { selectedPaths.contains($0.id) }
    }

    func isSomeSelected(in category: UninstallFileCategory) -> Bool {
        let catItems = items(in: category)
        let count = catItems.filter { selectedPaths.contains($0.id) }.count
        return count > 0 && count < catItems.count
    }

    func toggleAll() {
        if allSelected {
            selectedPaths.removeAll()
        } else {
            selectedPaths = Set(items.map(\.id))
        }
    }

    func toggleCategory(_ category: UninstallFileCategory) {
        let catIDs = Set(items(in: category).map(\.id))
        if isAllSelected(in: category) {
            selectedPaths.subtract(catIDs)
        } else {
            selectedPaths.formUnion(catIDs)
        }
    }

    func toggleItem(_ item: UninstallCandidateItem) {
        if selectedPaths.contains(item.id) {
            selectedPaths.remove(item.id)
        } else {
            selectedPaths.insert(item.id)
        }
    }

    func toggleExpanded(_ category: UninstallFileCategory) {
        if expandedCategories.contains(category) {
            expandedCategories.remove(category)
        } else {
            expandedCategories.insert(category)
        }
    }

    var selectedURLs: [URL] {
        items.filter { selectedPaths.contains($0.id) }.map(\.url)
    }
}

struct SmartUninstallModalView: View {
    let app: AppItem
    let displayName: String
    let onCancel: () -> Void
    let onRestartApp: () -> Void
    let onConfirmUninstall: ([URL]) -> Void

    @StateObject private var vm = SmartUninstallViewModel()

    var body: some View {
        VStack(spacing: 0) {
            // Header: App icon + Title + Selected / Total size
            HStack(spacing: 12) {
                Image(nsImage: IconCache.shared.icon(for: app.bundlePath))
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 44, height: 44)
                    .shadow(color: .black.opacity(0.16), radius: 4, y: 2)

                VStack(alignment: .leading, spacing: 2) {
                    Text(displayName)
                        .font(.system(size: 16.5, weight: .semibold))
                        .foregroundColor(.primary)
                        .lineLimit(1)

                    if vm.isScanning {
                        Text(L10n.scanningRelatedFiles)
                            .font(.system(size: 11.5))
                            .foregroundColor(.secondary)
                    } else {
                        Text("\(AppActionService.formatBytes(vm.selectedBytes)) / \(AppActionService.formatBytes(vm.totalBytes))")
                            .font(.system(size: 12, design: .rounded))
                            .foregroundColor(.secondary)
                    }
                }

                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 12)

            // Full Disk Access guidance banner (when not yet granted)
            if !vm.hasFullDiskAccess {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "externaldrive.badge.exclamationmark")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(.orange)
                            .padding(.top, 1)

                        Text(L10n.fullDiskAccessBanner)
                            .font(.system(size: 11.5))
                            .foregroundColor(.primary.opacity(0.88))
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    HStack(spacing: 8) {
                        Button(L10n.openFullDiskAccess) {
                            PermissionManager.shared.openFullDiskAccessSettings()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)

                        Button(L10n.restartToApply) {
                            onRestartApp()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
                .padding(11)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.orange.opacity(0.12))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(Color.orange.opacity(0.28), lineWidth: 0.8)
                        )
                )
                .padding(.horizontal, 18)
                .padding(.bottom, 10)
            }

            Divider()
                .opacity(0.5)

            // Related files list grouped by category
            if vm.isScanning {
                VStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.regular)
                    Text(L10n.scanningRelatedFiles)
                        .font(.system(size: 12.5))
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 220)
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(UninstallFileCategory.allCases) { category in
                            let catItems = vm.items(in: category)
                            if !catItems.isEmpty {
                                categorySection(category: category, items: catItems)
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
                .frame(minHeight: 160, maxHeight: 300)
            }

            Divider()
                .opacity(0.5)

            // Footer: Select All + Cancel + Move to Trash
            HStack(spacing: 12) {
                Button {
                    vm.toggleAll()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: vm.allSelected ? "checkmark.square.fill" : (vm.selectedPaths.isEmpty ? "square" : "minus.square.fill"))
                            .font(.system(size: 15))
                            .foregroundColor(vm.selectedPaths.isEmpty ? .secondary : .accentColor)
                        Text(L10n.selectAll)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundColor(.primary)
                    }
                }
                .buttonStyle(.plain)
                .disabled(vm.isScanning || vm.items.isEmpty)

                Spacer()

                Button(L10n.cancel) {
                    onCancel()
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)

                Button {
                    onConfirmUninstall(vm.selectedURLs)
                } label: {
                    Text(L10n.moveToTrash)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(vm.selectedPaths.isEmpty || vm.isScanning ? Color.red.opacity(0.35) : Color.red.opacity(0.90))
                        )
                }
                .buttonStyle(.plain)
                .disabled(vm.selectedPaths.isEmpty || vm.isScanning)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .frame(width: 500)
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
        .shadow(color: .black.opacity(0.34), radius: 32, y: 14)
        .onAppear {
            vm.startScan(for: app)
        }
    }

    private func categorySection(category: UninstallFileCategory, items: [UninstallCandidateItem]) -> some View {
        let isExpanded = vm.expandedCategories.contains(category)
        let allChecked = vm.isAllSelected(in: category)
        let partialChecked = vm.isSomeSelected(in: category)
        let catSize = vm.totalBytes(for: items)

        return VStack(spacing: 4) {
            HStack(spacing: 8) {
                Button {
                    vm.toggleCategory(category)
                } label: {
                    Image(systemName: allChecked ? "checkmark.square.fill" : (partialChecked ? "minus.square.fill" : "square"))
                        .font(.system(size: 14))
                        .foregroundColor(allChecked || partialChecked ? .accentColor : .secondary)
                }
                .buttonStyle(.plain)

                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        vm.toggleExpanded(category)
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(.secondary)
                            .frame(width: 12)

                        Text("\(category.title) (\(items.count))")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundColor(.primary)

                        Spacer()

                        Text(AppActionService.formatBytes(catSize))
                            .font(.system(size: 11.5, design: .rounded))
                            .foregroundColor(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.primary.opacity(0.05))
            )

            if isExpanded {
                VStack(spacing: 2) {
                    ForEach(items) { item in
                        itemRow(item)
                    }
                }
                .padding(.leading, 14)
            }
        }
    }

    private func itemRow(_ item: UninstallCandidateItem) -> some View {
        let isSelected = vm.selectedPaths.contains(item.id)
        let icon = IconCache.shared.menuIcon(for: item.url.path)

        return HStack(spacing: 8) {
            Button {
                vm.toggleItem(item)
            } label: {
                Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                    .font(.system(size: 13.5))
                    .foregroundColor(isSelected ? .accentColor : .secondary)
            }
            .buttonStyle(.plain)

            Image(nsImage: icon)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 20, height: 20)

            VStack(alignment: .leading, spacing: 1) {
                Text(item.name)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Text(item.displayPath)
                    .font(.system(size: 10.5))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 6)

            Text(AppActionService.formatBytes(item.sizeBytes))
                .font(.system(size: 11, design: .rounded))
                .foregroundColor(.secondary)
                .fixedSize()

            Button {
                NSWorkspace.shared.activateFileViewerSelecting([item.url])
            } label: {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.secondary)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(Color.primary.opacity(0.06)))
            }
            .buttonStyle(.plain)
            .help(L10n.showInFinder)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.06) : Color.clear)
        )
    }
}
