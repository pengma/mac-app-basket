import SwiftUI
import AppKit
import ServiceManagement
import UniformTypeIdentifiers

@main
struct AppBasketMain {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    private var statusItem: NSStatusItem?
    private var launchAtLoginMenuItem: NSMenuItem?
    private var settingsWindow: NSWindow?
    private var permissionWindow: NSWindow?
    private var bundleWatchSource: DispatchSourceFileSystemObject?
    private var bundleWatchFD: Int32 = -1
    private var isTearingDown = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        let store = LayoutStore.shared

        // Apply Dock visibility policy
        NSApp.setActivationPolicy(store.config.showDockIcon ? .regular : .accessory)

        // Refresh LaunchServices registration for our own bundle in background so macOS Apps/Spotlight indexes upgrades promptly
        let bundlePath = Bundle.main.bundlePath
        if bundlePath.hasSuffix(".app") {
            DispatchQueue.global(qos: .utility).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister")
                proc.arguments = ["-f", bundlePath]
                proc.standardOutput = Pipe()
                proc.standardError = Pipe()
                try? proc.run()
            }
        }

        // Default: enable Launch at Login once on first run
        if !store.config.hasInitializedLaunchAtLogin {
            store.config.hasInitializedLaunchAtLogin = true
            if SMAppService.mainApp.status != .enabled {
                try? SMAppService.mainApp.register()
            }
        }

        setupMenuBar()
        startWatchingOwnAppBundle()

        // Wire Overlay callbacks
        let overlay = OverlayWindowController.shared
        overlay.onOpenSettings = { [weak self] in self?.openSettings() }
        overlay.onOpenPermissionGuide = { [weak self] in self?.openPermissionGuide() }
        overlay.onRestartApp = { [weak self] in self?.restartApp() }
        overlay.onQuitApp = { [weak self] in self?.quitApp() }
        overlay.onVisibilityChanged = { [weak self] visible in
            self?.syncFloatingWindowLevels(overlayVisible: visible)
        }

        // Pre-warm first page app icons in background so first fullscreen open is instantaneous
        let firstPagePaths: [String] = store.displayedPages().first?.flatMap { entry -> [String] in
            switch entry {
            case .app(let app): return [app.bundlePath]
            case .folder(let folder): return folder.apps.prefix(9).map { $0.bundlePath }
            }
        } ?? []
        DispatchQueue.main.async {
            for path in firstPagePaths {
                _ = IconCache.shared.icon(for: path)
            }
        }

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

        // Configure Dock Right-Click Rich Icon Menu (shows crisp Retina icons in Dock right-click menu)
        let dockMenuMgr = DockRightClickManager.shared
        dockMenuMgr.isEnabled = (store.config.dockMenuMode == .allApps)
        dockMenuMgr.onRightClickDockIcon = { [weak self] point in
            self?.showRichDockMenu(at: point)
        }
        dockMenuMgr.start()

        // Check whether macOS launched us silently as a Login Item at boot
        let launchedAsLoginItem = isLaunchedAsLoginItem()

        // Open Permission Guide only on first manual launch if neither Accessibility nor Input Monitoring is granted
        PermissionManager.shared.refresh()
        if !launchedAsLoginItem {
            let hasCorePermission = PermissionManager.shared.hasAccessibility || PermissionManager.shared.hasInputMonitoring
            if !hasCorePermission && !store.config.hasShownPermissionGuide {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                    self?.openPermissionGuide()
                }
            } else {
                // Immediately open in last saved Fullscreen or Window mode
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.10) {
                    OverlayWindowController.shared.show()
                }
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
        return false
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        if AXIsProcessTrusted() {
            DockRightClickManager.shared.start()
            TrackpadGestureManager.shared.ensureEventTapStarted()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        performCleanTeardown()
    }

    /// Cleanly restores all macOS system hooks (trackpad, hotkeys, hot corners, status bar) without crashes.
    /// Watches our own .app bundle path so if the user moves App Basket.app to Trash while running,
    /// we automatically remove its pinned Dock icon, unregister Login Item, and quit cleanly.
    private func startWatchingOwnAppBundle() {
        let bundlePath = Bundle.main.bundlePath
        guard bundlePath.hasSuffix(".app") else { return }
        let fd = open(bundlePath, O_EVTONLY)
        guard fd >= 0 else { return }
        bundleWatchFD = fd

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.delete, .rename, .revoke],
            queue: .main
        )
        source.setEventHandler { [weak self] in
            guard let self, !self.isTearingDown else { return }
            // Delay slightly to distinguish a DMG overwrite/replace from a genuine move-to-Trash uninstall
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                guard let self, !self.isTearingDown else { return }
                if !FileManager.default.fileExists(atPath: bundlePath) {
                    try? SMAppService.mainApp.unregister()
                    AppActionService.removeSelfFromDockIfPinned(
                        bundlePath: bundlePath,
                        bundleIdentifier: Bundle.main.bundleIdentifier
                    )
                    self.performCleanTeardown()
                    NSApp.terminate(nil)
                }
            }
        }
        source.setCancelHandler { [weak self] in
            if let fd = self?.bundleWatchFD, fd >= 0 {
                close(fd)
                self?.bundleWatchFD = -1
            }
        }
        bundleWatchSource = source
        source.resume()
    }

    private func performCleanTeardown() {
        guard !isTearingDown else { return }
        isTearingDown = true

        bundleWatchSource?.cancel()
        bundleWatchSource = nil

        OverlayWindowController.shared.hideImmediately()
        PermissionManager.shared.stopPolling()
        TrackpadGestureManager.shared.shutdown()
        GlobalHotkeyManager.shared.unregister()
        HotCornerManager.shared.stop()
        DockRightClickManager.shared.onRightClickDockIcon = nil
        DockRightClickManager.shared.stop()

        settingsWindow?.orderOut(nil)
        permissionWindow?.orderOut(nil)

        if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
    }

    // MARK: - Dock Right-Click Menu (All Apps & Folders with crisp rasterized icons)

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let store = LayoutStore.shared
        guard store.config.dockMenuMode == .allApps else { return nil }
        return buildAppsDockMenu(includeAppControls: false)
    }

    private func showRichDockMenu(at screenPoint: NSPoint) {
        guard LayoutStore.shared.config.dockMenuMode == .allApps else { return }
        let menu = buildAppsDockMenu(includeAppControls: true)
        menu.popUp(positioning: nil, at: screenPoint, in: nil)
    }

    private func buildAppsDockMenu(includeAppControls: Bool) -> NSMenu {
        let store = LayoutStore.shared
        let menu = NSMenu()
        let entries = store.pages
            .flatMap { $0 }
            .sorted { PinyinSort.isAscending(store.displayName(for: $0), store.displayName(for: $1)) }

        let folderIcon = rasterizedMenuIcon(from: NSWorkspace.shared.icon(for: .folder))

        for entry in entries {
            switch entry {
            case .app(let app):
                menu.addItem(makeAppMenuItem(for: app))
            case .folder(let folder):
                let folderItem = NSMenuItem(title: folder.name, action: nil, keyEquivalent: "")
                folderItem.image = folderIcon
                let submenu = NSMenu(title: folder.name)
                let sortedApps = folder.apps.sorted {
                    PinyinSort.isAscending(store.displayName(for: $0), store.displayName(for: $1))
                }
                for app in sortedApps {
                    submenu.addItem(makeAppMenuItem(for: app))
                }
                folderItem.submenu = submenu
                menu.addItem(folderItem)
            }
        }

        if includeAppControls {
            menu.addItem(.separator())
            let openItem = NSMenuItem(title: L10n.openAppBasket, action: #selector(openLaunchpad), keyEquivalent: "")
            openItem.target = self
            menu.addItem(openItem)

            let settingsItem = NSMenuItem(title: L10n.settingsMenu, action: #selector(openSettings), keyEquivalent: "")
            settingsItem.target = self
            menu.addItem(settingsItem)
        }

        return menu
    }

    private func makeAppMenuItem(for app: AppItem) -> NSMenuItem {
        let title = LayoutStore.shared.displayName(for: app)
        let item = NSMenuItem(title: title, action: #selector(launchFromDockMenu(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = app
        let rawIcon = IconCache.shared.icon(for: app.bundlePath)
        item.image = rasterizedMenuIcon(from: rawIcon)
        return item
    }

    /// Rasterizes NSISIconImageRep into a concrete bitmap NSImage so icons reliably cross XPC to the macOS Dock process.
    private func rasterizedMenuIcon(from source: NSImage, size: CGFloat = 18) -> NSImage {
        let px = Int(size * 2) // 2x Retina
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: px,
            pixelsHigh: px,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            let fallback = (source.copy() as? NSImage) ?? NSImage(size: NSSize(width: size, height: size))
            fallback.size = NSSize(width: size, height: size)
            return fallback
        }
        rep.size = NSSize(width: size, height: size)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current?.imageInterpolation = .high
        source.draw(in: NSRect(x: 0, y: 0, width: size, height: size), from: .zero, operation: .copy, fraction: 1.0)
        NSGraphicsContext.restoreGraphicsState()

        let out = NSImage(size: NSSize(width: size, height: size))
        out.addRepresentation(rep)
        return out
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

    @objc func openSettings() {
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
            window.backgroundColor = .windowBackgroundColor
            window.isMovableByWindowBackground = true
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            window.center()
            window.isReleasedWhenClosed = false
            window.delegate = self
            settingsWindow = window
        }
        let aboveOverlay = OverlayWindowController.shared.isOverlayVisible
        settingsWindow?.level = aboveOverlay ? NSWindow.Level(rawValue: OverlayWindowController.overlayWindowLevel.rawValue + 1) : .normal
        settingsWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc func openPermissionGuide() {
        if permissionWindow == nil {
            let hosting = NSHostingController(
                rootView: PermissionGuideView(
                    permManager: PermissionManager.shared,
                    onClose: { [weak self] in
                        self?.permissionWindow?.close()
                        OverlayWindowController.shared.show()
                    }
                )
            )
            let window = NSWindow(contentViewController: hosting)
            window.title = L10n.permissionsTitle
            window.styleMask = [.titled, .closable]
            window.backgroundColor = .windowBackgroundColor
            window.isMovableByWindowBackground = true
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            window.center()
            window.isReleasedWhenClosed = false
            window.delegate = self
            permissionWindow = window
        }
        let aboveOverlay = OverlayWindowController.shared.isOverlayVisible
        permissionWindow?.level = aboveOverlay ? NSWindow.Level(rawValue: OverlayWindowController.overlayWindowLevel.rawValue + 1) : .normal
        permissionWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func syncFloatingWindowLevels(overlayVisible: Bool) {
        let targetLevel: NSWindow.Level = overlayVisible
            ? NSWindow.Level(rawValue: OverlayWindowController.overlayWindowLevel.rawValue + 1)
            : .normal
        if settingsWindow?.isVisible == true {
            settingsWindow?.level = targetLevel
        }
        if permissionWindow?.isVisible == true {
            permissionWindow?.level = targetLevel
        }
        if overlayVisible && AXIsProcessTrusted() {
            DockRightClickManager.shared.start()
        }
    }

    func windowWillClose(_ notification: Notification) {
        if let closed = notification.object as? NSWindow {
            if closed == permissionWindow {
                PermissionManager.shared.stopPolling()
            }
            if closed == settingsWindow || closed == permissionWindow {
                OverlayWindowController.shared.refocusIfVisible()
            }
        }
    }

    @objc private func rescanApps() {
        IconCache.shared.clear()
        LayoutStore.shared.rescanApps(preserveLayout: true)
    }

    @objc func restartApp() {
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
