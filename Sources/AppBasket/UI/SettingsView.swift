import SwiftUI
import ServiceManagement

enum SettingsTab: String, CaseIterable, Identifiable {
    case general
    case appearance
    case apps
    case advanced
    case about

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return L10n.tabGeneral
        case .appearance: return L10n.tabAppearance
        case .apps: return L10n.tabApps
        case .advanced: return L10n.tabAdvanced
        case .about: return L10n.tabAbout
        }
    }

    var icon: String {
        switch self {
        case .general: return "gearshape"
        case .appearance: return "sparkles"
        case .apps: return "square.grid.2x2"
        case .advanced: return "slider.horizontal.3"
        case .about: return "info.circle"
        }
    }
}

@MainActor
final class SettingsNavigationState: ObservableObject {
    static let shared = SettingsNavigationState()
    @Published var selectedTab: SettingsTab = .general
}

@MainActor
final class SettingsViewModel: ObservableObject {
    @Published var statusMessage: String?
}

@MainActor
private final class SettingsTabHoverState: ObservableObject {
    @Published var isHovering = false
}

private struct SettingsTabButton: View {
    let tab: SettingsTab
    let isSelected: Bool
    let action: () -> Void

    @StateObject private var hover = SettingsTabHoverState()

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: tab.icon)
                    .font(.system(size: 18, weight: .regular))
                Text(tab.title)
                    .font(.system(size: 11.5, weight: isSelected ? .semibold : .regular))
            }
            .foregroundColor(isSelected ? .accentColor : (hover.isHovering ? .primary : .secondary))
            .frame(maxWidth: .infinity, minHeight: 54)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(
                        isSelected
                            ? Color.accentColor.opacity(0.13)
                            : (hover.isHovering ? Color.primary.opacity(0.06) : Color.clear)
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                hover.isHovering = hovering
            }
        }
    }
}

struct SettingsView: View {
    @ObservedObject var store: LayoutStore
    @ObservedObject var permManager = PermissionManager.shared
    @ObservedObject var nav = SettingsNavigationState.shared
    @ObservedObject var overlayState = OverlayWindowController.shared.state
    @StateObject private var vm = SettingsViewModel()
    let onOpenPermissionGuide: () -> Void
    let onUpdateMenuBarIcon: () -> Void
    let onRestartApp: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            // Top 5-Tab Bar (LaunchOS-style, 100% free)
            HStack(spacing: 6) {
                ForEach(SettingsTab.allCases) { tab in
                    SettingsTabButton(tab: tab, isSelected: nav.selectedTab == tab) {
                        nav.selectedTab = tab
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 8)

            Divider()

            // Tab Content
            Group {
                switch nav.selectedTab {
                case .general:
                    generalTab
                case .appearance:
                    appearanceTab
                case .apps:
                    appsTab
                case .advanced:
                    advancedTab
                case .about:
                    aboutTab
                }
            }
        }
        .frame(width: 500, height: 520)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            overlayState.launchAtLogin = (SMAppService.mainApp.status == .enabled)
            permManager.refresh()
        }
    }

    // MARK: - General Tab

    private var generalTab: some View {
        Form {
            Section(L10n.sectionStartup) {
                Toggle(L10n.launchAtLogin, isOn: Binding(
                    get: { overlayState.launchAtLogin },
                    set: { updateLaunchAtLogin($0) }
                ))

                Picker(L10n.globalShortcut, selection: $store.config.shortcutOption) {
                    ForEach(ShortcutOption.allCases) { option in
                        Text(option.title).tag(option)
                    }
                }
                .onChange(of: store.config.shortcutOption) { _, newOption in
                    GlobalHotkeyManager.shared.apply(option: newOption)
                }

                LabeledContent(L10n.trackpadGesture) {
                    Menu {
                        trackpadModeButton(.off)
                        Divider()
                        trackpadModeButton(.fourOrFiveFingerPinch)
                        trackpadModeButton(.threeFingerPinch)
                        trackpadModeButton(.fiveFingerPinch)
                    } label: {
                        HStack(spacing: 6) {
                            Text(store.config.trackpadGestureMode.title)
                                .foregroundColor(.primary)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundColor(.secondary)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(Color.primary.opacity(0.08))
                        )
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                }

                if store.config.trackpadGestureMode != .off {
                    HStack {
                        Text(L10n.pinchSensitivity)
                        Slider(value: $store.config.pinchSensitivity, in: 0.3...1.0, step: 0.05)
                            .onChange(of: store.config.pinchSensitivity) { _, newValue in
                                TrackpadGestureManager.shared.sensitivity = newValue
                            }
                        Text(sensitivityLabel)
                            .foregroundColor(.secondary)
                            .frame(width: 44, alignment: .trailing)
                    }
                }

                Picker(L10n.hotCorner, selection: $store.config.hotCorner) {
                    ForEach(HotCornerOption.allCases) { option in
                        Text(option.title).tag(option)
                    }
                }
                .onChange(of: store.config.hotCorner) { _, newCorner in
                    HotCornerManager.shared.corner = newCorner
                }
            }

            Section(L10n.sectionAppearance) {
                Picker(L10n.menuBarIcon, selection: $store.config.menuBarIconStyle) {
                    ForEach(MenuBarIconStyle.allCases) { style in
                        Text(style.title).tag(style)
                    }
                }
                .onChange(of: store.config.menuBarIconStyle) { _, _ in
                    onUpdateMenuBarIcon()
                }

                Toggle(L10n.showDockIcon, isOn: $store.config.showDockIcon)
                    .onChange(of: store.config.showDockIcon) { _, show in
                        NSApp.setActivationPolicy(show ? .regular : .accessory)
                        NSApp.activate(ignoringOtherApps: true)
                        let shouldRun = show && (store.config.dockMenuMode == .allApps)
                        DockRightClickManager.shared.isEnabled = shouldRun
                        if shouldRun {
                            DockRightClickManager.shared.start()
                        } else {
                            DockRightClickManager.shared.stop()
                        }
                    }

                Picker(L10n.dockMenu, selection: $store.config.dockMenuMode) {
                    ForEach(DockMenuMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .onChange(of: store.config.dockMenuMode) { _, mode in
                    let shouldRun = (mode == .allApps) && store.config.showDockIcon
                    DockRightClickManager.shared.isEnabled = shouldRun
                    if shouldRun {
                        DockRightClickManager.shared.start()
                    } else {
                        DockRightClickManager.shared.stop()
                    }
                }
            }

            if let statusMessage = vm.statusMessage {
                Text(statusMessage)
                    .font(.caption)
                    .foregroundColor(.green)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    @ViewBuilder
    private func trackpadModeButton(_ mode: TrackpadGestureMode) -> some View {
        Button {
            store.config.trackpadGestureMode = mode
            store.config.enableTrackpadPinch = (mode != .off)
            TrackpadGestureManager.shared.gestureMode = mode
        } label: {
            if let subtitle = mode.subtitle {
                if store.config.trackpadGestureMode == mode {
                    Text("✓ \(mode.title)")
                    Text(subtitle)
                } else {
                    Text(mode.title)
                    Text(subtitle)
                }
            } else {
                if store.config.trackpadGestureMode == mode {
                    Label(mode.title, systemImage: "checkmark")
                } else {
                    Text(mode.title)
                }
            }
        }
    }

    // MARK: - Appearance Tab

    private var appearanceTab: some View {
        Form {
            Section(L10n.sectionGridAppearance) {
                Picker(L10n.displayMode, selection: Binding(
                    get: { store.config.displayMode },
                    set: { OverlayWindowController.shared.switchDisplayMode(to: $0) }
                )) {
                    ForEach(DisplayMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }

                Picker(L10n.browseStyle, selection: $store.config.browseStyle) {
                    ForEach(BrowseStyle.allCases) { style in
                        Text(style.title).tag(style)
                    }
                }
                .disabled(store.config.displayMode == .fullscreen)

                if store.config.displayMode == .fullscreen {
                    Text(L10n.t("全屏模式固定使用分页浏览，浏览方式仅在窗口模式下生效。", "Fullscreen mode always uses Paged browsing; Browse Style applies to Window mode only."))
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                Picker(L10n.gridDensity, selection: $store.config.gridDensity) {
                    ForEach(GridDensity.allCases) { density in
                        Text(density.title).tag(density)
                    }
                }

                Picker(L10n.sortBy, selection: $store.config.sortOption) {
                    ForEach(SortOption.allCases) { opt in
                        Text(opt.shortTitle).tag(opt)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    // MARK: - Apps Tab

    private var appsTab: some View {
        Form {
            Section(L10n.sectionHiddenApps) {
                let hidden = store.hiddenApps()
                if hidden.isEmpty {
                    Text(L10n.noHiddenApps)
                        .foregroundColor(.secondary)
                        .font(.caption)
                } else {
                    ForEach(hidden) { app in
                        HStack {
                            Image(nsImage: IconCache.shared.icon(for: app.bundlePath))
                                .resizable()
                                .frame(width: 20, height: 20)
                            Text(store.displayName(for: app))
                            Spacer()
                            Button(L10n.unhide) {
                                store.unhideApp(bundlePath: app.bundlePath)
                            }
                            .controlSize(.small)
                        }
                    }
                    Button(L10n.unhideAll) {
                        store.unhideAllApps()
                    }
                }
            }

            Section(L10n.sectionSystem) {
                HStack(spacing: 10) {
                    Button(L10n.rescanApps) {
                        IconCache.shared.clear()
                        store.rescanApps(preserveLayout: true)
                        showTransientStatus(L10n.statusUpdatedApps)
                    }

                    Button(L10n.tidyLayout) {
                        store.tidyLayout()
                        showTransientStatus(L10n.statusTidiedLayout)
                    }

                    Button(L10n.resetDefaultLayout, role: .destructive) {
                        IconCache.shared.clear()
                        store.resetToDefaultLayout()
                        overlayState.openFolderID = nil
                        overlayState.autoFocusFolderTitle = false
                        overlayState.isJiggleMode = false
                        overlayState.selectedAppPathsForFolder = []
                        overlayState.currentPage = 0
                        showTransientStatus(L10n.statusResetLayout)
                    }
                }

                if let statusMessage = vm.statusMessage {
                    Text(statusMessage)
                        .font(.caption)
                        .foregroundColor(.green)
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    // MARK: - Advanced Tab

    private var advancedTab: some View {
        Form {
            Section(L10n.sectionPermissions) {
                HStack {
                    Text(L10n.permInputMonitoring)
                    Spacer()
                    Text(permManager.hasInputMonitoring ? L10n.granted : L10n.notGranted)
                        .foregroundColor(permManager.hasInputMonitoring ? .green : .orange)
                }
                HStack {
                    Text(L10n.permAccessibility)
                    Spacer()
                    Text(permManager.hasAccessibility ? L10n.granted : L10n.notGranted)
                        .foregroundColor(permManager.hasAccessibility ? .green : .secondary)
                }
                Button(L10n.openPermissionGuideBtn) {
                    onOpenPermissionGuide()
                }
            }

            Section {
                Button(L10n.openDataFolder) {
                    NSWorkspace.shared.open(store.appSupportDir)
                }
                Button(L10n.restart) {
                    onRestartApp()
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    // MARK: - About Tab

    private var aboutTab: some View {
        let shortVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.5.0"
        let buildVersion = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return VStack(spacing: 14) {
            Spacer()
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 88, height: 88)
                .shadow(color: .black.opacity(0.2), radius: 10, y: 4)

            Text("App Basket")
                .font(.system(size: 22, weight: .bold))

            VStack(spacing: 5) {
                Text(L10n.t("版本 \(shortVersion) (Build \(buildVersion))", "Version \(shortVersion) (Build \(buildVersion))"))
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundColor(.primary)

                Text(L10n.t("开发者：Mark Ma", "Developer: Mark Ma"))
                    .font(.system(size: 13))
                    .foregroundColor(.secondary)
            }

            Text(L10n.aboutSubtitle)
                .font(.system(size: 12.5))
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 44)
                .padding(.top, 4)

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Helpers

    private var sensitivityLabel: String {
        if store.config.pinchSensitivity >= 0.85 { return L10n.sensHigh }
        if store.config.pinchSensitivity >= 0.55 { return L10n.sensMedium }
        return L10n.sensLow
    }

    private func updateLaunchAtLogin(_ enabled: Bool) {
        let current = (SMAppService.mainApp.status == .enabled)
        guard enabled != current else {
            overlayState.launchAtLogin = current
            return
        }
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            showTransientStatus(L10n.statusLoginItemNote)
        }
        overlayState.launchAtLogin = (SMAppService.mainApp.status == .enabled)
    }

    private func showTransientStatus(_ msg: String) {
        vm.statusMessage = msg
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            if vm.statusMessage == msg {
                vm.statusMessage = nil
            }
        }
    }
}
