import SwiftUI
import AppKit
import ServiceManagement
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
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    private var statusItem: NSStatusItem?
    private var launchAtLoginMenuItem: NSMenuItem?
    private var settingsWindow: NSWindow?
    private var permissionWindow: NSWindow?
    private var isTearingDown = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        let store = LayoutStore.shared

        // Apply Dock visibility policy
        NSApp.setActivationPolicy(store.config.showDockIcon ? .regular : .accessory)

        // Default: enable Launch at Login once on first run
        if !store.config.hasInitializedLaunchAtLogin {
            store.config.hasInitializedLaunchAtLogin = true
            if SMAppService.mainApp.status != .enabled {
                try? SMAppService.mainApp.register()
            }
        }

        setupMenuBar()

        // Wire Overlay callbacks
        let overlay = OverlayWindowController.shared
        overlay.onOpenSettings = { [weak self] in self?.openSettings() }
        overlay.onOpenPermissionGuide = { [weak self] in self?.openPermissionGuide() }
        overlay.onRestartApp = { [weak self] in self?.restartApp() }
        overlay.onQuitApp = { [weak self] in self?.quitApp() }

        // Configure Trackpad pinch gesture (automatically stays stopped if mode == .off)
        let gestureMgr = TrackpadGestureManager.shared
        gestureMgr.sensitivity = store.config.pinchSensitivity
        gestureMgr.onPinchToggle = {
            OverlayWindowController.shared.toggle()
        }
        gestureMgr.gestureMode = store.config.trackpadGestureMode

        // Configure Global Hotkey
        let hotkeyMgr = GlobalHotkeyManager.shared
        hotkeyMgr.onTrigger = {
            OverlayWindowController.shared.toggle()
        }
        hotkeyMgr.apply(option: store.config.shortcutOption)

        // Configure Hot Corner
        let cornerMgr = HotCornerManager.shared
        cornerMgr.onTrigger = {
            OverlayWindowController.shared.toggle()
        }
        cornerMgr.corner = store.config.hotCorner

        // Check whether macOS launched us silently as a Login Item at boot
        let launchedAsLoginItem = isLaunchedAsLoginItem()

        // Automatically guide user on first launch if Input Monitoring isn't granted
        PermissionManager.shared.refresh()
        if !PermissionManager.shared.hasInputMonitoring && !store.config.hasShownPermissionGuide {
            store.config.hasShownPermissionGuide = true
            if !launchedAsLoginItem {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                    self?.openPermissionGuide()
                }
            }
        } else if !launchedAsLoginItem {
            // When user clicks App Basket.app to launch it again, immediately show in last saved Fullscreen/Window mode
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                OverlayWindowController.shared.show()
            }
        }
    }

    private func isLaunchedAsLoginItem() -> Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent else {
            return false
        }
        if event.eventID == kAEOpenApplication,
           let propData = event.paramDescriptor(forKeyword: keyAEPropData) {
            return propData.enumCodeValue == keyAELaunchedAsLogInItem
        }
        return false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        OverlayWindowController.shared.show()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        performCleanTeardown()
    }

    /// Cleanly restores all macOS system hooks (trackpad, hotkeys, hot corners, status bar) without crashes.
    private func performCleanTeardown() {
        guard !isTearingDown else { return }
        isTearingDown = true

        OverlayWindowController.shared.hideImmediately()
        PermissionManager.shared.stopPolling()
        TrackpadGestureManager.shared.shutdown()
        GlobalHotkeyManager.shared.unregister()
        HotCornerManager.shared.stop()

        settingsWindow?.orderOut(nil)
        permissionWindow?.orderOut(nil)

        if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
    }

    // MARK: - Dock Right-Click Menu (All Apps & Folders)

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let store = LayoutStore.shared
        guard store.config.dockMenuMode == .allApps else { return nil }

        let menu = NSMenu()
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
        item.representedObject = app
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
        guard let app = sender.representedObject as? AppItem else { return }
        LayoutStore.shared.recordLaunch(of: app)
        let url = URL(fileURLWithPath: app.bundlePath)
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: config) { _, _ in }
    }

    // MARK: - Menu Bar

    private func setupMenuBar() {
        updateMenuBarIcon()
    }

    func updateMenuBarIcon() {
        let style = LayoutStore.shared.config.menuBarIconStyle
        if style == .hidden {
            if let item = statusItem {
                NSStatusBar.system.removeStatusItem(item)
                statusItem = nil
                launchAtLoginMenuItem = nil
            }
            return
        }

        if statusItem == nil {
            statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        }

        guard let item = statusItem else { return }
        if let button = item.button {
            button.image = NSImage(systemSymbolName: style.symbolName, accessibilityDescription: "App Basket")
            button.image?.isTemplate = true
        }

        let menu = NSMenu()
        menu.delegate = self
        menu.addItem(withTitle: L10n.openAppBasket, action: #selector(openLaunchpad), keyEquivalent: "")
        menu.addItem(withTitle: L10n.settingsMenu, action: #selector(openSettings), keyEquivalent: ",")
        menu.addItem(withTitle: L10n.permissionsGuide, action: #selector(openPermissionGuide), keyEquivalent: "")
        menu.addItem(.separator())

        let loginItem = NSMenuItem(title: L10n.launchAtLogin, action: #selector(toggleLaunchAtLogin(_:)), keyEquivalent: "")
        loginItem.state = (SMAppService.mainApp.status == .enabled) ? .on : .off
        menu.addItem(loginItem)
        launchAtLoginMenuItem = loginItem

        menu.addItem(.separator())
        menu.addItem(withTitle: L10n.rescanApps, action: #selector(rescanApps), keyEquivalent: "r")
        menu.addItem(withTitle: L10n.restart, action: #selector(restartApp), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: L10n.quitAppBasket, action: #selector(quitApp), keyEquivalent: "q")

        for menuItem in menu.items {
            menuItem.target = self
        }
        item.menu = menu
    }

    func menuWillOpen(_ menu: NSMenu) {
        launchAtLoginMenuItem?.state = (SMAppService.mainApp.status == .enabled) ? .on : .off
    }

    @objc private func toggleLaunchAtLogin(_ sender: NSMenuItem) {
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
        sender.state = (SMAppService.mainApp.status == .enabled) ? .on : .off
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
                    },
                    onUpdateMenuBarIcon: { [weak self] in
                        self?.updateMenuBarIcon()
                    },
                    onRestartApp: { [weak self] in
                        self?.restartApp()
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
            window.delegate = self
            permissionWindow = window
        }
        permissionWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        if let closed = notification.object as? NSWindow, closed == permissionWindow {
            PermissionManager.shared.stopPolling()
        }
    }

    @objc private func rescanApps() {
        IconCache.shared.clear()
        LayoutStore.shared.rescanApps(preserveLayout: true)
    }

    @objc private func restartApp() {
        performCleanTeardown()

        let pid = ProcessInfo.processInfo.processIdentifier
        let bundleURL = Bundle.main.bundleURL
        let targetPath = bundleURL.pathExtension == "app"
            ? bundleURL.path
            : (Bundle.main.executableURL?.path ?? bundleURL.path)

        let launcher = Process()
        launcher.executableURL = URL(fileURLWithPath: "/bin/sh")
        launcher.arguments = [
            "-c",
            "while kill -0 \(pid) 2>/dev/null; do sleep 0.05; done; /usr/bin/open \"$1\"",
            "_",
            targetPath
        ]
        try? launcher.run()

        NSApp.terminate(nil)
    }

    @objc private func quitApp() {
        performCleanTeardown()
        NSApp.terminate(nil)
    }
}
