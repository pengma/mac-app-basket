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
    private var mainMenuLaunchAtLoginItem: NSMenuItem?
    private var settingsWindow: NSWindow?
    private var permissionWindow: NSWindow?
    private var bundleWatchSource: DispatchSourceFileSystemObject?
    private var bundleWatchFD: Int32 = -1
    private var activityToken: NSObjectProtocol?
    private var isTearingDown = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Enforce single instance so no duplicate background copy keeps intercepting gestures after quit
        if let bundleID = Bundle.main.bundleIdentifier {
            let myPID = ProcessInfo.processInfo.processIdentifier
            for other in NSRunningApplication.runningApplications(withBundleIdentifier: bundleID) where other.processIdentifier != myPID {
                other.terminate()
            }
        }

        let store = LayoutStore.shared

        // Apply Dock visibility policy
        NSApp.setActivationPolicy(store.config.showDockIcon ? .regular : .accessory)

        // Refresh LaunchServices registration only when the app bundle version or path changed (avoids spawning a process on every launch)
        let bundlePath = Bundle.main.bundlePath
        let bundleSig = "\(bundlePath)|\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")|\(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "")"
        if bundlePath.hasSuffix(".app"), UserDefaults.standard.string(forKey: "AppBasket.lastLSRegisterSig") != bundleSig {
            UserDefaults.standard.set(bundleSig, forKey: "AppBasket.lastLSRegisterSig")
            DispatchQueue.global(qos: .utility).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister")
                proc.arguments = ["-f", bundlePath]
                proc.standardOutput = FileHandle.nullDevice
                proc.standardError = FileHandle.nullDevice
                try? proc.run()
                proc.waitUntilExit()
            }
        }

        // Default: enable Launch at Login once on first run
        if !store.config.hasInitializedLaunchAtLogin {
            store.config.hasInitializedLaunchAtLogin = true
            if SMAppService.mainApp.status != .enabled {
                try? SMAppService.mainApp.register()
            }
        }

        setupApplicationMainMenu()
        setupMenuBar()
        startWatchingOwnAppBundle()

        // Prevent macOS App Nap from throttling main-queue wakeup latency when the overlay is hidden
        // (uses 0% idle CPU and still allows normal system idle sleep).
        activityToken = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep],
            reason: "Instant trackpad pinch gesture response while overlay is hidden"
        )

        // Track launches from Dock/Spotlight/Finder so "Last Used" and "Usage Frequency" stay accurate
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: .main
        ) { note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  let bundleURL = app.bundleURL,
                  app.bundleIdentifier != Bundle.main.bundleIdentifier else { return }
            let path = bundleURL.path
            Task { @MainActor in
                LayoutStore.shared.recordExternalLaunch(bundlePath: path)
            }
        }

        // Wire Overlay callbacks
        let overlay = OverlayWindowController.shared
        overlay.onOpenSettings = { [weak self] in self?.openSettings() }
        overlay.onOpenAbout = { [weak self] in self?.openAbout() }
        overlay.onOpenPermissionGuide = { [weak self] in self?.openPermissionGuide() }
        overlay.onRestartApp = { [weak self] in self?.restartApp() }
        overlay.onQuitApp = { [weak self] in self?.quitApp() }
        overlay.onVisibilityChanged = { [weak self] visible in
            TrackpadGestureManager.shared.setOverlayVisible(visible)
            self?.syncFloatingWindowLevels(overlayVisible: visible)
        }

        // Pre-warm Dock menu icons (16pt only) when Dock right-click menu is enabled
        if store.config.dockMenuMode == .allApps && store.config.showDockIcon {
            let allPaths: [String] = store.pages.flatMap { page in
                page.flatMap { entry -> [String] in
                    switch entry {
                    case .app(let app): return [app.bundlePath]
                    case .folder(let folder): return folder.apps.map { $0.bundlePath }
                    }
                }
            }
            prewarmMenuIcons(paths: allPaths, startIndex: 0, initialDelay: 0.55)
        }

        // Configure Trackpad pinch gesture (pinch-in opens in current mode, pinch-out exits Fullscreen or Window)
        let gestureMgr = TrackpadGestureManager.shared
        gestureMgr.sensitivity = store.config.pinchSensitivity
        gestureMgr.onPinchIn = {
            let overlay = OverlayWindowController.shared
            if !overlay.isOverlayVisible {
                overlay.show()
            }
        }
        gestureMgr.onPinchOut = {
            let overlay = OverlayWindowController.shared
            if overlay.isOverlayVisible {
                overlay.hide()
            }
        }
        gestureMgr.gestureMode = store.config.trackpadGestureMode

        // Configure Global Hotkey
        let hotkeyMgr = GlobalHotkeyManager.shared
        hotkeyMgr.onTrigger = {
            OverlayWindowController.shared.toggle()
        }
        hotkeyMgr.apply(option: store.config.shortcutOption)

        // Configure Dock Right-Click Rich Icon Menu (only installs global right-click tap when enabled & Dock icon visible)
        let dockMenuMgr = DockRightClickManager.shared
        let shouldRunDockTap = (store.config.dockMenuMode == .allApps && store.config.showDockIcon)
        dockMenuMgr.isEnabled = shouldRunDockTap
        dockMenuMgr.onRightClickDockIcon = { [weak self] point in
            self?.showRichDockMenu(at: point)
        }
        if shouldRunDockTap {
            dockMenuMgr.start()
        }

        // Check whether macOS launched us silently as a Login Item at boot
        let launchedAsLoginItem = isLaunchedAsLoginItem()

        PermissionManager.shared.refresh()
        if !launchedAsLoginItem {
            // Wait briefly (up to 180ms) for the blurred wallpaper to finish baking before showing
            // the very first fullscreen frame so there is zero fallback-to-wallpaper flash.
            var didShow = false
            let showOnce: @MainActor () -> Void = {
                guard !didShow else { return }
                didShow = true
                OverlayWindowController.shared.show()
            }
            if store.config.displayMode == .fullscreen {
                WallpaperCache.shared.prewarm(onReady: showOnce)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                    showOnce()
                }
            } else {
                DispatchQueue.main.async {
                    showOnce()
                }
            }
        } else {
            if store.config.displayMode == .fullscreen {
                WallpaperCache.shared.prewarm()
            }
            // Pre-build the hidden panel after login so the first user click/pinch responds immediately
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                OverlayWindowController.shared.prewarmIfNeeded()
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
        ensureAccessibilityEventTapsIfNeeded()
    }

    private func ensureAccessibilityEventTapsIfNeeded() {
        let cfg = LayoutStore.shared.config
        let needDockTap = (cfg.dockMenuMode == .allApps && cfg.showDockIcon && !DockRightClickManager.shared.isEventTapActive)
        let needGestureTap = ((cfg.trackpadGestureMode == .fourOrFiveFingerPinch || cfg.trackpadGestureMode == .fiveFingerPinch)
            && !TrackpadGestureManager.shared.isEventTapActive)
        guard needDockTap || needGestureTap else { return }
        guard AXIsProcessTrusted() else { return }
        if needDockTap {
            DockRightClickManager.shared.start()
        }
        if needGestureTap {
            TrackpadGestureManager.shared.ensureEventTapStarted()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        performCleanTeardown()
    }

    /// Cleanly restores all macOS system hooks (trackpad, hotkeys, status bar) without crashes.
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

        LayoutStore.shared.saveAll()

        bundleWatchSource?.cancel()
        bundleWatchSource = nil

        if let token = activityToken {
            ProcessInfo.processInfo.endActivity(token)
            activityToken = nil
        }

        OverlayWindowController.shared.hideImmediately()
        PermissionManager.shared.stopPolling()
        TrackpadGestureManager.shared.shutdown()
        GlobalHotkeyManager.shared.unregister()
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

    private lazy var folderMenuIcon: NSImage = IconCache.rasterize(
        source: NSWorkspace.shared.icon(for: .folder),
        size: 16
    )

    private func buildAppsDockMenu(includeAppControls: Bool) -> NSMenu {
        let store = LayoutStore.shared
        let menu = NSMenu()
        // Follow the exact top-to-bottom, left-to-right order shown in Fullscreen & Window modes
        let entries = store.displayedFlatEntries()

        for entry in entries {
            switch entry {
            case .app(let app):
                menu.addItem(makeAppMenuItem(for: app))
            case .folder(let folder):
                let folderItem = NSMenuItem(title: folder.name, action: nil, keyEquivalent: "")
                folderItem.image = folderMenuIcon
                let submenu = NSMenu(title: folder.name)
                for app in folder.apps {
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
        item.image = IconCache.shared.menuIcon(for: app.bundlePath)
        return item
    }

    @objc private func launchFromDockMenu(_ sender: NSMenuItem) {
        guard let app = sender.representedObject as? AppItem else { return }
        LayoutStore.shared.recordLaunch(of: app)
        let url = URL(fileURLWithPath: app.bundlePath)
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: config) { _, _ in }
    }

    // MARK: - Top-Left Application Main Menu ( App Basket)

    private func setupApplicationMainMenu() {
        let mainMenu = NSMenu()

        // App Basket menu
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: "App Basket")
        appMenu.delegate = self

        let aboutItem = NSMenuItem(title: L10n.t("关于 App Basket", "About App Basket"), action: #selector(openAbout), keyEquivalent: "")
        aboutItem.target = self
        appMenu.addItem(aboutItem)

        appMenu.addItem(.separator())

        let settingsItem = NSMenuItem(title: L10n.settingsMenu, action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        appMenu.addItem(settingsItem)

        let permItem = NSMenuItem(title: L10n.permissionsGuide, action: #selector(openPermissionGuide), keyEquivalent: "")
        permItem.target = self
        appMenu.addItem(permItem)

        appMenu.addItem(.separator())

        let loginItem = NSMenuItem(title: L10n.launchAtLogin, action: #selector(toggleLaunchAtLogin(_:)), keyEquivalent: "")
        loginItem.target = self
        loginItem.state = (SMAppService.mainApp.status == .enabled) ? .on : .off
        appMenu.addItem(loginItem)
        mainMenuLaunchAtLoginItem = loginItem

        let rescanItem = NSMenuItem(title: L10n.rescanApps, action: #selector(rescanApps), keyEquivalent: "r")
        rescanItem.target = self
        appMenu.addItem(rescanItem)

        let resetDefaultItem = NSMenuItem(title: L10n.t("恢复默认排序", "Reset to Default Order"), action: #selector(resetDefaultLayout), keyEquivalent: "")
        resetDefaultItem.target = self
        appMenu.addItem(resetDefaultItem)

        let restartItem = NSMenuItem(title: L10n.restart, action: #selector(restartApp), keyEquivalent: "")
        restartItem.target = self
        appMenu.addItem(restartItem)

        appMenu.addItem(.separator())

        let hideItem = NSMenuItem(title: L10n.t("隐藏 App Basket", "Hide App Basket"), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(hideItem)

        let quitItem = NSMenuItem(title: L10n.quitAppBasket, action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        appMenu.addItem(quitItem)

        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        // Standard Edit menu for search & rename text fields (⌘C / ⌘V / ⌘X / ⌘A / ⌘Z)
        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: L10n.t("编辑", "Edit"))
        editMenu.addItem(withTitle: L10n.t("撤销", "Undo"), action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: L10n.t("重做", "Redo"), action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: L10n.t("剪切", "Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: L10n.t("拷贝", "Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: L10n.t("粘贴", "Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: L10n.t("全选", "Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        NSApp.mainMenu = mainMenu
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
        menu.addItem(withTitle: L10n.t("关于 App Basket", "About App Basket"), action: #selector(openAbout), keyEquivalent: "")
        menu.addItem(withTitle: L10n.settingsMenu, action: #selector(openSettings), keyEquivalent: ",")
        menu.addItem(withTitle: L10n.permissionsGuide, action: #selector(openPermissionGuide), keyEquivalent: "")
        menu.addItem(.separator())

        let loginItem = NSMenuItem(title: L10n.launchAtLogin, action: #selector(toggleLaunchAtLogin(_:)), keyEquivalent: "")
        loginItem.state = (SMAppService.mainApp.status == .enabled) ? .on : .off
        menu.addItem(loginItem)
        launchAtLoginMenuItem = loginItem

        menu.addItem(.separator())
        menu.addItem(withTitle: L10n.rescanApps, action: #selector(rescanApps), keyEquivalent: "r")
        menu.addItem(withTitle: L10n.t("恢复默认排序", "Reset to Default Order"), action: #selector(resetDefaultLayout), keyEquivalent: "")
        menu.addItem(withTitle: L10n.restart, action: #selector(restartApp), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: L10n.quitAppBasket, action: #selector(quitApp), keyEquivalent: "q")

        for menuItem in menu.items {
            menuItem.target = self
        }
        item.menu = menu
    }

    func menuWillOpen(_ menu: NSMenu) {
        let state: NSControl.StateValue = (SMAppService.mainApp.status == .enabled) ? .on : .off
        launchAtLoginMenuItem?.state = state
        mainMenuLaunchAtLoginItem?.state = state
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
        let enabled = (SMAppService.mainApp.status == .enabled)
        let state: NSControl.StateValue = enabled ? .on : .off
        launchAtLoginMenuItem?.state = state
        mainMenuLaunchAtLoginItem?.state = state
        OverlayWindowController.shared.state.launchAtLogin = enabled
    }

    @objc private func openLaunchpad() {
        OverlayWindowController.shared.show()
    }

    @objc func openAbout() {
        SettingsNavigationState.shared.selectedTab = .about
        presentSettingsWindow()
    }

    @objc func openSettings() {
        if SettingsNavigationState.shared.selectedTab == .about {
            SettingsNavigationState.shared.selectedTab = .general
        }
        presentSettingsWindow()
    }

    private func presentSettingsWindow() {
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
        if overlayVisible {
            ensureAccessibilityEventTapsIfNeeded()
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

    private func prewarmMenuIcons(paths: [String], startIndex: Int, initialDelay: TimeInterval) {
        guard startIndex < paths.count, !isTearingDown else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + initialDelay) { [weak self] in
            guard let self, !self.isTearingDown else { return }
            let batchEnd = min(startIndex + 16, paths.count)
            for i in startIndex..<batchEnd {
                _ = IconCache.shared.menuIcon(for: paths[i])
            }
            if batchEnd < paths.count {
                self.prewarmMenuIcons(paths: paths, startIndex: batchEnd, initialDelay: 0.04)
            }
        }
    }

    @objc private func rescanApps() {
        IconCache.shared.clear()
        LayoutStore.shared.rescanApps(preserveLayout: true)
        let maxPage = max(0, LayoutStore.shared.displayedPages().count - 1)
        if OverlayWindowController.shared.state.currentPage > maxPage {
            OverlayWindowController.shared.state.currentPage = maxPage
        }
    }

    @objc private func resetDefaultLayout() {
        IconCache.shared.clear()
        withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) {
            LayoutStore.shared.resetToDefaultLayout()
            let state = OverlayWindowController.shared.state
            state.openFolderID = nil
            state.autoFocusFolderTitle = false
            state.isJiggleMode = false
            state.selectedAppPathsForFolder = []
            state.currentPage = 0
        }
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
