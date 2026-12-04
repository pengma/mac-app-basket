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
    private var permissionWindow: NSWindow?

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

        // Automatically guide user on first launch if Input Monitoring isn't granted
        PermissionManager.shared.refresh()
        if !PermissionManager.shared.hasInputMonitoring && !store.config.hasShownPermissionGuide {
            store.config.hasShownPermissionGuide = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.openPermissionGuide()
            }
        }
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
        let store = LayoutStore.shared
        let entries = store.pages
            .flatMap { $0 }
            .sorted { store.displayName(for: $0).localizedStandardCompare(store.displayName(for: $1)) == .orderedAscending }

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
                    store.displayName(for: $0).localizedStandardCompare(store.displayName(for: $1)) == .orderedAscending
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
        let title = LayoutStore.shared.displayName(for: app)
        let item = NSMenuItem(title: title, action: #selector(launchFromDockMenu(_:)), keyEquivalent: "")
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
        menu.addItem(withTitle: L10n.openAppBasket, action: #selector(openLaunchpad), keyEquivalent: "")
        menu.addItem(withTitle: L10n.settings, action: #selector(openSettings), keyEquivalent: ",")
        menu.addItem(withTitle: L10n.permissionsGuide, action: #selector(openPermissionGuide), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: L10n.rescanApps, action: #selector(rescanApps), keyEquivalent: "r")
        menu.addItem(.separator())
        menu.addItem(withTitle: L10n.quitAppBasket, action: #selector(quitApp), keyEquivalent: "q")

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
            let hosting = NSHostingController(
                rootView: SettingsView(
                    store: LayoutStore.shared,
                    onOpenPermissionGuide: { [weak self] in
                        self?.openPermissionGuide()
                    }
                )
            )
            let window = NSWindow(contentViewController: hosting)
            window.title = L10n.settingsTitle
            window.styleMask = [.titled, .closable]
            window.center()
            window.isReleasedWhenClosed = false
            settingsWindow = window
        }
        settingsWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func openPermissionGuide() {
        if permissionWindow == nil {
            let hosting = NSHostingController(
                rootView: PermissionGuideView(
                    permManager: PermissionManager.shared,
                    onClose: { [weak self] in
                        self?.permissionWindow?.close()
                    }
                )
            )
            let window = NSWindow(contentViewController: hosting)
            window.title = L10n.permissionsTitle
            window.styleMask = [.titled, .closable]
            window.center()
            window.isReleasedWhenClosed = false
            permissionWindow = window
        }
        permissionWindow?.makeKeyAndOrderFront(nil)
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
