import SwiftUI
import ServiceManagement

@MainActor
final class SettingsViewModel: ObservableObject {
    @Published var launchAtLogin: Bool = false
    @Published var statusMessage: String?
}

struct SettingsView: View {
    @ObservedObject var store: LayoutStore
    @ObservedObject private var vm = SettingsViewModel()

    var body: some View {
        Form {
            Section("触控板手势与快捷键") {
                Toggle("启用四指/五指捏合呼出", isOn: $store.config.enableTrackpadPinch)
                    .onChange(of: store.config.enableTrackpadPinch) { _, newValue in
                        TrackpadGestureManager.shared.isEnabled = newValue
                    }

                if store.config.enableTrackpadPinch {
                    HStack {
                        Text("捏合灵敏度")
                        Slider(value: $store.config.pinchSensitivity, in: 0.3...1.0, step: 0.05)
                            .onChange(of: store.config.pinchSensitivity) { _, newValue in
                                TrackpadGestureManager.shared.sensitivity = newValue
                            }
                        Text(sensitivityLabel)
                            .foregroundColor(.secondary)
                            .frame(width: 44, alignment: .trailing)
                    }
                    Text("用拇指与其余三指（或四指）在触控板上向内捏合即可呼出或关闭 App Basket。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                Picker("全局快捷键", selection: $store.config.shortcutOption) {
                    ForEach(ShortcutOption.allCases) { option in
                        Text(option.title).tag(option)
                    }
                }
                .onChange(of: store.config.shortcutOption) { _, newOption in
                    GlobalHotkeyManager.shared.apply(option: newOption)
                }
            }

            Section("网格与外观") {
                Picker("网格密度", selection: $store.config.gridDensity) {
                    ForEach(GridDensity.allCases) { density in
                        Text(density.title).tag(density)
                    }
                }

                Toggle("在程序坞 (Dock) 中显示图标", isOn: $store.config.showDockIcon)
                    .onChange(of: store.config.showDockIcon) { _, show in
                        NSApp.setActivationPolicy(show ? .regular : .accessory)
                    }
            }

            Section("系统与应用管理") {
                Toggle("开机自动启动", isOn: $vm.launchAtLogin)
                    .onChange(of: vm.launchAtLogin) { _, enabled in
                        updateLaunchAtLogin(enabled)
                    }

                HStack(spacing: 12) {
                    Button("重新扫描应用") {
                        IconCache.shared.clear()
                        store.rescanApps(preserveLayout: true)
                        showTransientStatus("已更新应用列表")
                    }

                    Button("恢复默认布局", role: .destructive) {
                        IconCache.shared.clear()
                        store.resetToDefaultLayout()
                        showTransientStatus("已恢复默认排序与文件夹")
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
        .frame(width: 460, height: 420)
        .onAppear {
            vm.launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }

    private var sensitivityLabel: String {
        if store.config.pinchSensitivity >= 0.85 { return "高" }
        if store.config.pinchSensitivity >= 0.55 { return "适中" }
        return "低"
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
            showTransientStatus("需要打包为 .app 后才能开启开机自启")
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
