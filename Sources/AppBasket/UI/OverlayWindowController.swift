import AppKit
import SwiftUI
import ServiceManagement

@MainActor
final class OverlayState: ObservableObject {
    private static let lastPageDefaultsKey = "AppBasket.lastPage"

    @Published var currentPage: Int = {
        if UserDefaults.standard.object(forKey: OverlayState.lastPageDefaultsKey) != nil {
            return UserDefaults.standard.integer(forKey: OverlayState.lastPageDefaultsKey)
        }
        return LayoutStore.shared.config.lastPage
    }() {
        didSet {
            if oldValue != currentPage {
                UserDefaults.standard.set(currentPage, forKey: Self.lastPageDefaultsKey)
            }
        }
    }
    @Published var searchText: String = ""
    @Published var openFolderID: UUID? = nil
    @Published var autoFocusFolderTitle: Bool = false
    @Published var isAppearing: Bool = false
    @Published var isExiting: Bool = false
    @Published var isJiggleMode: Bool = false
    @Published var selectedAppPathsForFolder: [String] = []
    @Published var creatingFolderApps: [AppItem]? = nil
    @Published var renamingFolder: FolderItem? = nil
    @Published var renamingApp: AppItem? = nil
    @Published var uninstallingApp: AppItem? = nil
    @Published var uninstallPermissionErrorApp: AppItem? = nil
    @Published var launchAtLogin: Bool = (SMAppService.mainApp.status == .enabled)

    func resetTransientState() {
        if !searchText.isEmpty { searchText = "" }
        if openFolderID != nil { openFolderID = nil }
        if autoFocusFolderTitle { autoFocusFolderTitle = false }
        if isJiggleMode { isJiggleMode = false }
        if !selectedAppPathsForFolder.isEmpty { selectedAppPathsForFolder = [] }
        if creatingFolderApps != nil { creatingFolderApps = nil }
        if renamingFolder != nil { renamingFolder = nil }
        if renamingApp != nil { renamingApp = nil }
        if uninstallingApp != nil { uninstallingApp = nil }
        if uninstallPermissionErrorApp != nil { uninstallPermissionErrorApp = nil }
    }

    func toggleSelectionForFolder(bundlePath: String) {
        if let idx = selectedAppPathsForFolder.firstIndex(of: bundlePath) {
            selectedAppPathsForFolder.remove(at: idx)
        } else {
            selectedAppPathsForFolder.append(bundlePath)
        }
    }
}

private final class LaunchpadPanel: NSPanel {
    var onEscape: (() -> Void)?
    var onPageDelta: ((Int) -> Void)?
    var onOpenSettingsShortcut: (() -> Void)?
    var onQuitShortcut: (() -> Void)?
    var onResignKey: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func fieldEditor(_ createFlag: Bool, for object: Any?) -> NSText? {
        let editor = super.fieldEditor(createFlag, for: object)
        if let textView = editor as? NSTextView {
            textView.drawsBackground = false
            textView.backgroundColor = .clear
            textView.isAutomaticTextCompletionEnabled = false
            textView.isAutomaticSpellingCorrectionEnabled = false
            textView.isContinuousSpellCheckingEnabled = false
            textView.isGrammarCheckingEnabled = false
            textView.isAutomaticQuoteSubstitutionEnabled = false
            textView.isAutomaticDashSubstitutionEnabled = false
            textView.isAutomaticTextReplacementEnabled = false
            if #available(macOS 15.1, *) {
                textView.writingToolsBehavior = .none
            }
        }
        return editor
    }

    override func resignKey() {
        super.resignKey()
        onResignKey?()
    }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }

    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command) && event.charactersIgnoringModifiers == "," {
            onOpenSettingsShortcut?()
            return
        }
        if event.modifierFlags.contains(.command) && event.charactersIgnoringModifiers?.lowercased() == "q" {
            onQuitShortcut?()
            return
        }
        if event.keyCode == 53 { // Escape
            onEscape?()
            return
        }
        let state = OverlayWindowController.shared.state
        let allowPageNav = state.searchText.isEmpty
            && state.renamingApp == nil
            && state.renamingFolder == nil
            && state.creatingFolderApps == nil
            && state.openFolderID == nil
            && state.uninstallingApp == nil
            && state.uninstallPermissionErrorApp == nil
        if allowPageNav && event.keyCode == 123 { // Left arrow
            onPageDelta?(-1)
            return
        }
        if allowPageNav && event.keyCode == 124 { // Right arrow
            onPageDelta?(1)
            return
        }
        super.keyDown(with: event)
    }
}

@MainActor
final class OverlayWindowController {
    static let shared = OverlayWindowController()

    /// Fullscreen sits right above Status Bar level (26) — cleanly covers both the macOS Menu Bar (24)
    /// and right-side Status Bar icons (25) for an edge-to-edge LaunchOS-style look, while staying below
    /// NSMenu (101) and dynamically yielding to macOS Screenshot / QuickLook windows via adjustLevelForScreenshotUI().
    static let overlayWindowLevel = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)) + 1)

    let state = OverlayState()
    var onOpenSettings: (() -> Void)?
    var onOpenAbout: (() -> Void)?
    var onOpenPermissionGuide: (() -> Void)?
    var onRestartApp: (() -> Void)?
    var onQuitApp: (() -> Void)?
    var onVisibilityChanged: ((Bool) -> Void)?

    var isOverlayVisible: Bool { isVisible }

    private var panel: LaunchpadPanel?
    private var isVisible = false
    private var isHideAnimating = false
    private var showGeneration: Int = 0
    private var screenshotMonitorTimer: Timer?
    private var screenshotMonitorIdleTicks: Int = 0

    private init() {
        setupScreenshotVisibilityObservers()
    }

    private func setupScreenshotVisibilityObservers() {
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  Self.isScreenshotRelatedBundleID(app.bundleIdentifier) else { return }
            Task { @MainActor in
                self?.adjustLevelForScreenshotUI()
                self?.startScreenshotMonitorTimer()
            }
        }
        ws.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            let bid = app.bundleIdentifier ?? ""
            Task { @MainActor in
                guard let self, self.isVisible else { return }
                if Self.isScreenshotRelatedBundleID(bid) {
                    self.yieldBehindExternalWindows()
                    self.startScreenshotMonitorTimer()
                } else if bid != Bundle.main.bundleIdentifier {
                    if LayoutStore.shared.config.displayMode == .window {
                        // In Window mode, clicking any app on the Dock (or switching to another app)
                        // automatically dismisses the floating window so the user can use that app right away.
                        self.hide()
                    } else {
                        // In Fullscreen mode, if another app or system preview/markup window activates,
                        // yield below normal windows so it is immediately visible.
                        self.yieldBehindExternalWindows()
                    }
                }
            }
        }
        ws.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  Self.isScreenshotRelatedBundleID(app.bundleIdentifier) else { return }
            Task { @MainActor in
                self?.stopScreenshotMonitorTimer()
                self?.syncPanelAppearance()
            }
        }

        // Catch LSUIElement / XPC windows (such as QuickLookUIService Markup opened when clicking
        // the floating screenshot thumbnail) that steal focus without firing standard app activation.
        let nc = NotificationCenter.default
        nc.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isVisible else { return }
                self.yieldBehindExternalWindows()
                if !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.screencaptureui").isEmpty {
                    self.startScreenshotMonitorTimer()
                }
            }
        }
        nc.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isVisible else { return }
                self.syncPanelAppearance()
            }
        }
    }

    private nonisolated static func isScreenshotRelatedBundleID(_ bid: String?) -> Bool {
        guard let bid = bid?.lowercased() else { return false }
        return bid == "com.apple.screencaptureui"
            || bid.contains("screencapture")
            || bid.contains("quicklook")
    }

    private nonisolated static func isScreenshotRelatedWindowOwner(_ ownerName: String) -> Bool {
        let lower = ownerName.lowercased()
        return lower.contains("screencapture")
            || lower.contains("screenshot")
            || lower.contains("截屏")
            || lower.contains("quicklook")
            || lower.contains("markup")
    }

    /// Immediately lowers the overlay panel strictly below normal macOS windows (layer -1)
    /// so clicked screenshot Markup/QuickLook windows always stay cleanly in front.
    private func yieldBehindExternalWindows() {
        guard let panel, isVisible else { return }
        let behindNormalLevel = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.normalWindow)) - 1)
        if panel.level != behindNormalLevel {
            panel.level = behindNormalLevel
        }
        panel.orderBack(nil)
    }

    private func startScreenshotMonitorTimer() {
        screenshotMonitorTimer?.invalidate()
        screenshotMonitorIdleTicks = 0
        let timer = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if !self.isVisible {
                    self.stopScreenshotMonitorTimer()
                    return
                }
                let hasScreenshotProcess = !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.screencaptureui").isEmpty
                if hasScreenshotProcess {
                    self.screenshotMonitorIdleTicks = 0
                    self.adjustLevelForScreenshotUI()
                } else if NSApp.isActive {
                    self.stopScreenshotMonitorTimer()
                    self.syncPanelAppearance()
                } else {
                    // App is inactive without screencaptureui running; stop polling quickly to save energy
                    self.screenshotMonitorIdleTicks += 1
                    if self.screenshotMonitorIdleTicks >= 12 {
                        self.stopScreenshotMonitorTimer()
                    } else {
                        self.adjustLevelForScreenshotUI()
                    }
                }
            }
        }
        timer.tolerance = 0.15
        screenshotMonitorTimer = timer
    }

    private func stopScreenshotMonitorTimer() {
        screenshotMonitorTimer?.invalidate()
        screenshotMonitorTimer = nil
        screenshotMonitorIdleTicks = 0
    }

    /// Ensures macOS Screenshot HUD, post-capture floating thumbnail, AND the QuickLook/Markup editor
    /// opened when clicking the thumbnail always stay in front of App Basket.
    private func adjustLevelForScreenshotUI(forceWindowScan: Bool = false) {
        guard let panel else { return }
        let baseLevel: NSWindow.Level = (LayoutStore.shared.config.displayMode == .fullscreen)
            ? Self.overlayWindowLevel
            : .floating

        // If App Basket is no longer the active app (e.g., user clicked the screenshot thumbnail
        // and QuickLook/Markup editor took focus), stay strictly behind normal windows.
        if isVisible && !NSApp.isActive {
            yieldBehindExternalWindows()
            return
        }

        let scApps = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.screencaptureui")
        // Fast path: when macOS Screenshot UI is not running and we're not in an active screenshot
        // monitor session, skip synchronous CGWindowListCopyWindowInfo WindowServer IPC completely.
        guard forceWindowScan || !scApps.isEmpty || screenshotMonitorTimer != nil else {
            if panel.level != baseLevel {
                panel.level = baseLevel
            }
            return
        }

        let scPIDs = Set(scApps.map { $0.processIdentifier })
        var minScreenshotLayer: Int? = nil
        if let infoList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] {
            for info in infoList {
                let pid = info[kCGWindowOwnerPID as String] as? pid_t ?? 0
                let ownerName = info[kCGWindowOwnerName as String] as? String ?? ""
                guard scPIDs.contains(pid) || Self.isScreenshotRelatedWindowOwner(ownerName) else { continue }
                guard let layer = info[kCGWindowLayer as String] as? Int, layer >= 0 else { continue }
                if let bounds = info[kCGWindowBounds as String] as? [String: Any],
                   let w = bounds["Width"] as? CGFloat, let h = bounds["Height"] as? CGFloat,
                   w > 20, h > 20 {
                    minScreenshotLayer = min(minScreenshotLayer ?? layer, layer)
                }
            }
        }

        let normalLevel = Int(CGWindowLevelForKey(.normalWindow))
        if let scLayer = minScreenshotLayer, scLayer <= baseLevel.rawValue {
            let target = NSWindow.Level(rawValue: scLayer - 1)
            if panel.level != target {
                panel.level = target
            }
            if scLayer <= normalLevel {
                panel.orderBack(nil)
            }
        } else if panel.level != baseLevel {
            panel.level = baseLevel
        }
    }

    /// Pre-creates the overlay panel and hosts LaunchpadView off-screen so the first open is instant.
    func prewarmIfNeeded() {
        guard panel == nil else { return }
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        createPanel(for: screen)
        panel?.alphaValue = 0
        panel?.contentView?.layoutSubtreeIfNeeded()
    }

    func toggle() {
        if isVisible {
            hide()
        } else {
            show()
        }
    }

    func show() {
        guard !isVisible else { return }

        let mouseLocation = NSEvent.mouseLocation
        guard let targetScreen = NSScreen.screens.first(where: { NSMouseInRect(mouseLocation, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first else {
            return
        }

        let createdOrResized: Bool
        if panel == nil {
            createPanel(for: targetScreen)
            createdOrResized = true
        } else if panel?.frame != targetScreen.frame {
            panel?.setFrame(targetScreen.frame, display: false)
            createdOrResized = true
        } else {
            createdOrResized = false
        }

        guard let panel else { return }

        // Keep hosting view warm across show/hide for silky-smooth instant animation
        if panel.contentView == nil {
            attachContentView(to: panel, size: targetScreen.frame.size)
        }

        let isFullscreen = (LayoutStore.shared.config.displayMode == .fullscreen)
        let targetAppearance = isFullscreen ? NSAppearance(named: .darkAqua) : nil
        if panel.appearance?.name != targetAppearance?.name {
            panel.appearance = targetAppearance
        }
        let baseLevel: NSWindow.Level = isFullscreen ? Self.overlayWindowLevel : .floating
        if panel.level != baseLevel {
            panel.level = baseLevel
        }
        if isFullscreen {
            WallpaperCache.shared.refreshIfNeeded(for: targetScreen)
        }

        state.resetTransientState()
        // Asynchronously detect newly installed / uninstalled apps without blocking the open animation
        LayoutStore.shared.refreshInstalledAppsInBackground()
        switch LayoutStore.shared.config.sortOption {
        case .lastUsedDesc, .lastUsedAsc, .mostUsedDesc, .mostUsedAsc:
            LayoutStore.shared.refreshUsageMetadata()
        default:
            break
        }
        let maxPage = max(0, LayoutStore.shared.displayedPages().count - 1)
        if state.currentPage > maxPage {
            state.currentPage = maxPage
        } else if state.currentPage < 0 {
            state.currentPage = 0
        }

        showGeneration &+= 1
        let gen = showGeneration

        let isInterruptingHide = isHideAnimating && panel.isVisible
        isHideAnimating = false
        let fadeDuration: TimeInterval = isFullscreen ? 0.14 : 0.12
        let springResponse: Double = isFullscreen ? 0.24 : 0.21
        let springDamping: Double = isFullscreen ? 0.88 : 0.86

        if isInterruptingHide {
            // Seamlessly reverse an in-flight exit animation without snapping alpha back to 0 or stalling layout
            if state.isExiting {
                var noAnim = Transaction()
                noAnim.disablesAnimations = true
                withTransaction(noAnim) {
                    state.isExiting = false
                }
            }
            panel.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            isVisible = true
            onVisibilityChanged?(true)

            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = fadeDuration
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1.0
            }
            withAnimation(.spring(response: springResponse, dampingFraction: springDamping)) {
                state.isAppearing = true
            }
            return
        }

        // Commit the initial off-frame state before showing the panel (no-op if already settled)
        if state.isExiting || state.isAppearing {
            var noAnim = Transaction()
            noAnim.disablesAnimations = true
            withTransaction(noAnim) {
                if state.isExiting { state.isExiting = false }
                if state.isAppearing { state.isAppearing = false }
            }
        }
        if createdOrResized {
            panel.contentView?.layoutSubtreeIfNeeded()
        }

        // Cancel any in-flight hide() alpha animation immediately so rapid close -> reopen never fights CA
        if panel.alphaValue != 0 {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0
                panel.animator().alphaValue = 0
            }
            panel.alphaValue = 0
        }
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        isVisible = true
        onVisibilityChanged?(true)

        // Synchronize the WindowServer backdrop fade-in and SwiftUI open transition onto the same frame
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isVisible, self.showGeneration == gen, let panel = self.panel else { return }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = fadeDuration
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1.0
            }
            withAnimation(.spring(response: springResponse, dampingFraction: springDamping)) {
                self.state.isAppearing = true
            }
        }
    }

    func syncPanelAppearance() {
        let isFullscreen = (LayoutStore.shared.config.displayMode == .fullscreen)
        panel?.appearance = isFullscreen ? NSAppearance(named: .darkAqua) : nil
        panel?.level = isFullscreen ? Self.overlayWindowLevel : .floating
        adjustLevelForScreenshotUI()
    }

    /// Switches between Fullscreen and Window modes with a crisp radial inward-convergence animation
    /// in both directions (Window -> Fullscreen and Fullscreen -> Window).
    func switchDisplayMode(to mode: DisplayMode) {
        guard LayoutStore.shared.config.displayMode != mode else { return }
        if mode == .fullscreen {
            WallpaperCache.shared.refresh(for: panel?.screen ?? NSScreen.main ?? NSScreen.screens.first)
        }
        guard isVisible, let panel else {
            LayoutStore.shared.config.displayMode = mode
            syncPanelAppearance()
            return
        }

        showGeneration &+= 1
        let gen = showGeneration

        // Mount target mode in its outer-edge expanded state without animation
        var noAnim = Transaction()
        noAnim.disablesAnimations = true
        withTransaction(noAnim) {
            LayoutStore.shared.config.displayMode = mode
            syncPanelAppearance()
            state.isExiting = false
            state.isAppearing = false
        }
        panel.contentView?.layoutSubtreeIfNeeded()

        // Trigger crisp radial inward-convergence spring on the next runloop frame
        let response: Double = (mode == .fullscreen) ? 0.28 : 0.26
        let damping: Double = 0.88
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isVisible, self.showGeneration == gen else { return }
            withAnimation(.spring(response: response, dampingFraction: damping)) {
                self.state.isAppearing = true
            }
        }
    }

    func hide() {
        guard isVisible, let panel else { return }
        if LayoutStore.shared.config.lastPage != state.currentPage {
            LayoutStore.shared.config.lastPage = state.currentPage
        }
        stopScreenshotMonitorTimer()
        showGeneration &+= 1
        let gen = showGeneration
        let isFullscreen = (LayoutStore.shared.config.displayMode == .fullscreen)
        isVisible = false
        isHideAnimating = true
        onVisibilityChanged?(false)

        if isFullscreen {
            // Launchpad-style outward scatter & gentle dissolve:
            // Set isExiting before flipping isAppearing so active-page icons use the wider radial burst curve,
            // and keep exit crisp (~220ms) so consecutive pinch-in / pinch-out cycles stay instant.
            state.isExiting = true
            withAnimation(.timingCurve(0.22, 0.0, 0.36, 1.0, duration: 0.21)) {
                state.isAppearing = false
            }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.22
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.45, 0.0, 0.85, 1.0)
                panel.animator().alphaValue = 0
            }, completionHandler: { [weak self] in
                Task { @MainActor in
                    guard let self, !self.isVisible, self.showGeneration == gen else { return }
                    self.isHideAnimating = false
                    self.panel?.orderOut(nil)
                    if self.state.isExiting {
                        var noAnim = Transaction()
                        noAnim.disablesAnimations = true
                        withTransaction(noAnim) {
                            self.state.isExiting = false
                        }
                    }
                    self.state.resetTransientState()
                }
            })
        } else {
            state.isExiting = false
            withAnimation(.timingCurve(0.25, 0.0, 0.45, 1.0, duration: 0.14)) {
                state.isAppearing = false
            }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.15
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 0
            }, completionHandler: { [weak self] in
                Task { @MainActor in
                    guard let self, !self.isVisible, self.showGeneration == gen else { return }
                    self.isHideAnimating = false
                    self.panel?.orderOut(nil)
                    self.state.isExiting = false
                    self.state.resetTransientState()
                }
            })
        }
    }

    /// Restores key focus to the overlay panel after a floating modal window (e.g. Settings) closes.
    func refocusIfVisible() {
        guard isVisible, let panel else { return }
        panel.makeKeyAndOrderFront(nil)
    }

    /// Synchronous, animation-free teardown for crash-safe app quit & restart.
    func hideImmediately() {
        if LayoutStore.shared.config.lastPage != state.currentPage {
            LayoutStore.shared.config.lastPage = state.currentPage
        }
        stopScreenshotMonitorTimer()
        showGeneration &+= 1
        isVisible = false
        isHideAnimating = false
        state.isExiting = false
        state.isAppearing = false
        panel?.orderOut(nil)
        panel?.contentView = nil
        state.resetTransientState()
    }

    private func createPanel(for screen: NSScreen) {
        let p = LaunchpadPanel(
            contentRect: screen.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        let isFullscreen = (LayoutStore.shared.config.displayMode == .fullscreen)
        p.appearance = isFullscreen ? NSAppearance(named: .darkAqua) : nil
        p.level = isFullscreen ? Self.overlayWindowLevel : .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.acceptsMouseMovedEvents = true
        // Pre-warm the shared transparent field editor off-screen so first-open search focus never flashes white
        _ = p.fieldEditor(true, for: nil)

        p.onOpenSettingsShortcut = { [weak self] in
            self?.onOpenSettings?()
        }

        p.onQuitShortcut = { [weak self] in
            self?.onQuitApp?()
        }

        p.onResignKey = { [weak self] in
            DispatchQueue.main.async {
                guard let self, self.isVisible else { return }
                let hasScreenshot = !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.screencaptureui").isEmpty
                if !NSApp.isActive || (NSApp.keyWindow == nil && hasScreenshot) {
                    self.yieldBehindExternalWindows()
                    if hasScreenshot {
                        self.startScreenshotMonitorTimer()
                    }
                }
            }
        }

        p.onEscape = { [weak self] in
            guard let self else { return }
            if self.state.uninstallPermissionErrorApp != nil {
                self.state.uninstallPermissionErrorApp = nil
            } else if self.state.uninstallingApp != nil {
                self.state.uninstallingApp = nil
            } else if self.state.creatingFolderApps != nil {
                self.state.creatingFolderApps = nil
            } else if self.state.renamingFolder != nil {
                self.state.renamingFolder = nil
            } else if self.state.renamingApp != nil {
                self.state.renamingApp = nil
            } else if self.state.openFolderID != nil {
                if self.state.isJiggleMode {
                    withAnimation(.easeOut(duration: 0.18)) {
                        self.state.isJiggleMode = false
                        self.state.selectedAppPathsForFolder = []
                    }
                } else {
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.88)) {
                        self.state.openFolderID = nil
                        self.state.autoFocusFolderTitle = false
                    }
                }
            } else if self.state.isJiggleMode {
                withAnimation(.easeOut(duration: 0.18)) {
                    self.state.isJiggleMode = false
                    self.state.selectedAppPathsForFolder = []
                }
            } else if !self.state.searchText.isEmpty {
                self.state.searchText = ""
            } else {
                self.hide()
            }
        }

        p.onPageDelta = { [weak self] delta in
            self?.stepPage(delta: delta)
        }

        attachContentView(to: p, size: screen.frame.size)
        self.panel = p
    }

    private func attachContentView(to panel: LaunchpadPanel, size: NSSize) {
        let rootView = LaunchpadView(
            store: LayoutStore.shared,
            state: state,
            onDismiss: { [weak self] in self?.hide() },
            onLaunchApp: { [weak self] app in
                self?.launch(app: app)
            },
            onOpenSettings: { [weak self] in
                self?.onOpenSettings?()
            },
            onOpenAbout: { [weak self] in
                self?.onOpenAbout?()
            },
            onOpenPermissionGuide: { [weak self] in
                self?.onOpenPermissionGuide?()
            },
            onRestartApp: { [weak self] in
                self?.onRestartApp?()
            },
            onQuitApp: { [weak self] in
                self?.onQuitApp?()
            }
        )

        let hosting = NSHostingView(rootView: rootView)
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.autoresizingMask = [.width, .height]
        panel.contentView = hosting
    }

    var canNavigatePages: Bool {
        (LayoutStore.shared.config.displayMode == .fullscreen || LayoutStore.shared.config.browseStyle == .paged)
            && state.openFolderID == nil
            && state.searchText.isEmpty
            && state.creatingFolderApps == nil
            && state.renamingFolder == nil
            && state.renamingApp == nil
            && state.uninstallingApp == nil
            && state.uninstallPermissionErrorApp == nil
    }

    func stepPage(delta: Int) {
        guard canNavigatePages else { return }
        let total = LayoutStore.shared.displayedPages().count
        guard total > 1 else {
            state.currentPage = 0
            return
        }
        let clampedCurrent = min(max(0, state.currentPage), total - 1)
        let next = min(max(0, clampedCurrent + delta), total - 1)
        if next != state.currentPage {
            withAnimation(.spring(response: 0.34, dampingFraction: 0.90)) {
                state.currentPage = next
            }
        }
    }

    func launch(app: AppItem) {
        if app.bundleIdentifier == Bundle.main.bundleIdentifier || app.bundleIdentifier == "com.appbasket.app" {
            onOpenSettings?()
            return
        }
        LayoutStore.shared.recordLaunch(of: app)
        let url = URL(fileURLWithPath: app.bundlePath)
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        hide()
        NSWorkspace.shared.openApplication(at: url, configuration: config) { _, _ in }
    }
}
