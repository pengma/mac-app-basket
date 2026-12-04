import SwiftUI
import ServiceManagement

@MainActor
final class SettingsViewModel: ObservableObject {
    @Published var launchAtLogin: Bool = false
    @Published var statusMessage: String?
}

struct SettingsView: View {
    @ObservedObject var store: LayoutStore
    @ObservedObject var permManager = PermissionManager.shared
    @ObservedObject private var vm = SettingsViewModel()
    let onOpenPermissionGuide: () -> Void

    var body: some View {
        Form {
            Section(L10n.sectionGestureShortcut) {
                Toggle(L10n.enablePinchToggle, isOn: $store.config.enableTrackpadPinch)
                    .onChange(of: store.config.enableTrackpadPinch) { _, newValue in
                        TrackpadGestureManager.shared.isEnabled = newValue
                    }

                if store.config.enableTrackpadPinch {
                    HStack {
                        Text(L10n.pinchSensitivity)
                        Slider(value: $store.config.pinchSensitivity, in: 0.3...1.0, step: 0.05)
                            .onChange(of: store.config.pinchSensitivity) { _, newValue in
                                TrackpadGestureManager.shared.sensitivity = newValue
                            }
                        Text(sensitivityLabel)
                            .foregroundColor(.secondary)
                            .frame(width: 48, alignment: .trailing)
                    }
                    Text(L10n.pinchHint)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                Picker(L10n.globalShortcut, selection: $store.config.shortcutOption) {
                    ForEach(ShortcutOption.allCases) { option in
                        Text(option.title).tag(option)
                    }
                }
                .onChange(of: store.config.shortcutOption) { _, newOption in
                    GlobalHotkeyManager.shared.apply(option: newOption)
                }
            }

            Section(L10n.sectionPermissions) {
                HStack {
                    Text(L10n.permInputMonitoring)
                    Spacer()
                    Text(permManager.hasInputMonitoring ? L10n.granted : L10n.notGranted)
                        .foregroundColor(permManager.hasInputMonitoring ? .green : .orange)
                }
                Button(L10n.openPermissionGuideBtn) {
                    onOpenPermissionGuide()
                }
            }

            Section(L10n.sectionGridAppearance) {
                Picker(L10n.gridDensity, selection: $store.config.gridDensity) {
                    ForEach(GridDensity.allCases) { density in
                        Text(density.title).tag(density)
                    }
                }

                Toggle(L10n.showDockIcon, isOn: $store.config.showDockIcon)
                    .onChange(of: store.config.showDockIcon) { _, show in
                        NSApp.setActivationPolicy(show ? .regular : .accessory)
                    }
            }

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
                Toggle(L10n.launchAtLogin, isOn: $vm.launchAtLogin)
                    .onChange(of: vm.launchAtLogin) { _, enabled in
                        updateLaunchAtLogin(enabled)
                    }

                HStack(spacing: 12) {
                    Button(L10n.rescanApps) {
                        IconCache.shared.clear()
                        store.rescanApps(preserveLayout: true)
                        showTransientStatus(L10n.statusUpdatedApps)
                    }

                    Button(L10n.resetDefaultLayout, role: .destructive) {
                        IconCache.shared.clear()
                        store.resetToDefaultLayout()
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
        .frame(width: 490, height: 540)
        .onAppear {
            vm.launchAtLogin = SMAppService.mainApp.status == .enabled
            permManager.refresh()
        }
    }

    private var sensitivityLabel: String {
        if store.config.pinchSensitivity >= 0.85 { return L10n.sensHigh }
        if store.config.pinchSensitivity >= 0.55 { return L10n.sensMedium }
        return L10n.sensLow
    }

    private func updateLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            vm.launchAtLogin = SMAppService.mainApp.status == .enabled
            showTransientStatus(L10n.statusLoginItemNote)
        }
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
