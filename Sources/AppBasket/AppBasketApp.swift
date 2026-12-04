import SwiftUI
import AppKit
import UniformTypeIdentifiers

@main
struct AppBasketApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        Settings {
            EmptyView()
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private var settingsWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let store = LayoutStore.shared

        // Apply Dock visibility policy
        NSApp.setActivationPolicy(store.config.showDockIcon ? .regular : .accessory)

        setupMenuBar()

        // Configure Trackpad 4/5-finger pinch gesture
        let gestureMgr = TrackpadGestureManager.shared
        gestureMgr.isEnabled = store.config.enableTrackpadPinch
        gestureMgr.sensitivity = store.config.pinchSensitivity
        gestureMgr.onPinchToggle = {
            OverlayWindowController.shared.toggle()
        }
        gestureMgr.start()

        // Configure Global Hotkey
        let hotkeyMgr = GlobalHotkeyManager.shared
        hotkeyMgr.onTrigger = {
            OverlayWindowController.shared.toggle()
        }
        hotkeyMgr.apply(option: store.config.shortcutOption)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        OverlayWindowController.shared.show()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        TrackpadGestureManager.shared.stop()
        GlobalHotkeyManager.shared.unregister()
    }

    // MARK: - Dock Right-Click Menu (All Apps & Folders)

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        let entries = LayoutStore.shared.pages
            .flatMap { $0 }
            .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }

        let folderIcon = menuIcon(from: NSWorkspace.shared.icon(for: .folder))

        for entry in entries {
            switch entry {
            case .app(let app):
                menu.addItem(makeAppMenuItem(for: app))
            case .folder(let folder):
                let folderItem = NSMenuItem(title: folder.name, action: nil, keyEquivalent: "")
                folderItem.image = folderIcon
                let submenu = NSMenu(title: folder.name)
                let sortedApps = folder.apps.sorted {
                    $0.name.localizedStandardCompare($1.name) == .orderedAscending
                }
                for app in sortedApps {
                    submenu.addItem(makeAppMenuItem(for: app))
                }
                folderItem.submenu = submenu
                menu.addItem(folderItem)
            }
        }

        return menu
    }

    private func makeAppMenuItem(for app: AppItem) -> NSMenuItem {
        let item = NSMenuItem(title: app.name, action: #selector(launchFromDockMenu(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = app.bundlePath
        let rawIcon = IconCache.shared.icon(for: app.bundlePath)
        item.image = menuIcon(from: rawIcon)
        return item
    }

    private func menuIcon(from source: NSImage, size: CGFloat = 18) -> NSImage {
        let resized = (source.copy() as? NSImage) ?? NSImage(size: NSSize(width: size, height: size))
        resized.size = NSSize(width: size, height: size)
        return resized
    }

    @objc private func launchFromDockMenu(_ sender: NSMenuItem) {
        guard let bundlePath = sender.representedObject as? String else { return }
        let url = URL(fileURLWithPath: bundlePath)
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: config) { _, _ in }
    }

    // MARK: - Menu Bar

    private func setupMenuBar() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "square.grid.3x3.fill", accessibilityDescription: "App Basket")
            button.image?.isTemplate = true
        }

        let menu = NSMenu()
        menu.addItem(withTitle: "打开 App Basket", action: #selector(openLaunchpad), keyEquivalent: "")
        menu.addItem(withTitle: "设置...", action: #selector(openSettings), keyEquivalent: ",")
        menu.addItem(.separator())
        menu.addItem(withTitle: "重新扫描应用", action: #selector(rescanApps), keyEquivalent: "r")
        menu.addItem(.separator())
        menu.addItem(withTitle: "退出 App Basket", action: #selector(quitApp), keyEquivalent: "q")

        for menuItem in menu.items {
            menuItem.target = self
        }
        item.menu = menu
        self.statusItem = item
    }

    @objc private func openLaunchpad() {
        OverlayWindowController.shared.show()
    }

    @objc private func openSettings() {
        if settingsWindow == nil {
            let hosting = NSHostingController(rootView: SettingsView(store: LayoutStore.shared))
            let window = NSWindow(contentViewController: hosting)
            window.title = "App Basket 设置"
            window.styleMask = [.titled, .closable]
            window.center()
            window.isReleasedWhenClosed = false
            settingsWindow = window
        }
        settingsWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func rescanApps() {
        IconCache.shared.clear()
        LayoutStore.shared.rescanApps(preserveLayout: true)
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}
