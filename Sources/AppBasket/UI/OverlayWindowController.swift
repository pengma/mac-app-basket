import AppKit
import SwiftUI
import ServiceManagement

@MainActor
final class PagerScrollState: ObservableObject {
    @Published var offset: CGFloat = 0
}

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
    @Published var isJiggleMode: Bool = false
    @Published var selectedAppPathsForFolder: [String] = []
    @Published var creatingFolderApps: [AppItem]? = nil
    @Published var renamingFolder: FolderItem? = nil
    @Published var renamingApp: AppItem? = nil
    @Published var uninstallingApp: AppItem? = nil
    @Published var uninstallPermissionErrorApp: AppItem? = nil
    @Published var launchAtLogin: Bool = (SMAppService.mainApp.status == .enabled)

    func resetTransientState() {
        searchText = ""
        openFolderID = nil
        autoFocusFolderTitle = false
        isJiggleMode = false
        selectedAppPathsForFolder = []
        creatingFolderApps = nil
        renamingFolder = nil
        renamingApp = nil
        uninstallingApp = nil
        uninstallPermissionErrorApp = nil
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
    var onHorizontalScrollEvent: ((NSEvent) -> Void)?
    var onOpenSettingsShortcut: (() -> Void)?
    var onQuitShortcut: (() -> Void)?
    var onResignKey: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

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

    override func scrollWheel(with event: NSEvent) {
        let controller = OverlayWindowController.shared
        if controller.canNavigatePages {
            let isHorizontal = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
            // Only hijack horizontal page swipes; always let vertical scrolling pass through to ScrollViews/modals
            if controller.isCurrentlyTrackingSwipe || isHorizontal {
                onHorizontalScrollEvent?(event)
                return
            }
            if event.phase == .mayBegin || event.phase == .began {
                onHorizontalScrollEvent?(event)
            }
        }
        super.scrollWheel(with: event)
    }
}

@MainActor
final class OverlayWindowController {
    static let shared = OverlayWindowController()

    /// Fullscreen sits at MainMenu level (24) — covers Dock & Menu Bar while staying strictly below
    /// macOS Status/Screenshot floating thumbnails (25+). Window mode uses .floating (3).
    static let overlayWindowLevel = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)))

    let state = OverlayState()
    let pagerScrollState = PagerScrollState()
    var onOpenSettings: (() -> Void)?
    var onOpenAbout: (() -> Void)?
    var onOpenPermissionGuide: (() -> Void)?
    var onRestartApp: (() -> Void)?
    var onQuitApp: (() -> Void)?
    var onVisibilityChanged: ((Bool) -> Void)?

    var isOverlayVisible: Bool { isVisible }

    private var panel: LaunchpadPanel?
    private var scrollAccumulator: CGFloat = 0
    private var smoothedVelocityX: CGFloat = 0
    private var lastSwipeEventTime: TimeInterval = 0
    private var isTrackingHorizontalSwipe = false
    private var lastDiscreteSwipeTime: TimeInterval = 0
    private var isVisible = false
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
                self.startScreenshotMonitorTimer()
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
        screenshotMonitorTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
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
                    // App is inactive without screencaptureui running; stop polling after a short grace window
                    self.screenshotMonitorIdleTicks += 1
                    if self.screenshotMonitorIdleTicks >= 40 {
                        self.stopScreenshotMonitorTimer()
                    } else {
                        self.adjustLevelForScreenshotUI()
                    }
                }
            }
        }
    }

    private func stopScreenshotMonitorTimer() {
        screenshotMonitorTimer?.invalidate()
        screenshotMonitorTimer = nil
        screenshotMonitorIdleTicks = 0
    }

    /// Ensures macOS Screenshot HUD, post-capture floating thumbnail, AND the QuickLook/Markup editor
    /// opened when clicking the thumbnail always stay in front of App Basket.
    private func adjustLevelForScreenshotUI() {
        guard let panel else { return }
        let baseLevel: NSWindow.Level = (LayoutStore.shared.config.displayMode == .fullscreen)
            ? Self.overlayWindowLevel
            : .floating

        // If App Basket is no longer the active app (e.g., user clicked the screenshot thumbnail
        // and QuickLook/Markup editor took focus), stay strictly behind normal windows.
        if !NSApp.isActive {
            yieldBehindExternalWindows()
            return
        }

        let scApps = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.screencaptureui")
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

        if panel == nil {
            createPanel(for: targetScreen)
        } else if panel?.frame != targetScreen.frame {
            panel?.setFrame(targetScreen.frame, display: false)
        }

        guard let panel else { return }

        // Keep hosting view warm across show/hide for silky-smooth instant animation
        if panel.contentView == nil {
            attachContentView(to: panel, size: targetScreen.frame.size)
        }

        syncPanelAppearance()

        state.resetTransientState()
        state.launchAtLogin = (SMAppService.mainApp.status == .enabled)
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

        // Commit the expanded outer-edge initial frame before showing the panel
        var noAnim = Transaction()
        noAnim.disablesAnimations = true
        withTransaction(noAnim) {
            state.isAppearing = false
        }
        panel.contentView?.layoutSubtreeIfNeeded()

        panel.alphaValue = 0
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        isVisible = true
        onVisibilityChanged?(true)

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.22
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1.0
        }

        // Trigger the inward convergence spring on the next frame so SwiftUI never coalesces false -> true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.016) { [weak self] in
            guard let self, self.isVisible, self.showGeneration == gen else { return }
            withAnimation(.spring(response: 0.44, dampingFraction: 0.84)) {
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

    /// Switches between Fullscreen and Window modes with a silky radial inward-convergence animation
    /// in both directions (Window -> Fullscreen and Fullscreen -> Window).
    func switchDisplayMode(to mode: DisplayMode) {
        guard LayoutStore.shared.config.displayMode != mode else { return }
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
            state.isAppearing = false
        }
        panel.contentView?.layoutSubtreeIfNeeded()

        // Trigger smooth radial inward-convergence spring on the next frame
        let response: Double = (mode == .fullscreen) ? 0.44 : 0.38
        let damping: Double = (mode == .fullscreen) ? 0.84 : 0.86
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.016) { [weak self] in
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
        isVisible = false
        onVisibilityChanged?(false)
        withAnimation(.easeIn(duration: 0.20)) {
            state.isAppearing = false
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.22
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self, !self.isVisible else { return }
                self.panel?.orderOut(nil)
                self.pagerScrollState.offset = 0
                self.state.resetTransientState()
            }
        })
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
        isVisible = false
        state.isAppearing = false
        panel?.orderOut(nil)
        panel?.contentView = nil
        pagerScrollState.offset = 0
        state.resetTransientState()
    }

    private func createPanel(for screen: NSScreen) {
        let p = LaunchpadPanel(
            contentRect: screen.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.level = Self.overlayWindowLevel
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.acceptsMouseMovedEvents = true

        p.onOpenSettingsShortcut = { [weak self] in
            self?.onOpenSettings?()
        }

        p.onQuitShortcut = { [weak self] in
            self?.onQuitApp?()
        }

        p.onResignKey = { [weak self] in
            DispatchQueue.main.async {
                guard let self, self.isVisible else { return }
                if !NSApp.isActive || (NSApp.keyWindow == nil && !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.screencaptureui").isEmpty) {
                    self.yieldBehindExternalWindows()
                    self.startScreenshotMonitorTimer()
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

        p.onHorizontalScrollEvent = { [weak self] event in
            self?.handleHorizontalScrollEvent(event)
        }

        attachContentView(to: p, size: screen.frame.size)
        self.panel = p
    }

    private func attachContentView(to panel: LaunchpadPanel, size: NSSize) {
        let rootView = LaunchpadView(
            store: LayoutStore.shared,
            state: state,
            pagerScroll: pagerScrollState,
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

    var isCurrentlyTrackingSwipe: Bool { isTrackingHorizontalSwipe }

    var canNavigatePages: Bool {
        LayoutStore.shared.config.browseStyle == .paged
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
            withAnimation(.spring(response: 0.34, dampingFraction: 0.94)) {
                state.currentPage = next
                pagerScrollState.offset = 0
            }
        }
    }

    /// Smooth Apple-style asymptotic rubber-band curve for boundary overscroll.
    private func rubberBand(_ offset: CGFloat, limit: CGFloat) -> CGFloat {
        let absVal = abs(offset)
        let sign: CGFloat = offset >= 0 ? 1.0 : -1.0
        let c: CGFloat = 0.55
        return sign * (absVal * c * limit) / (limit + c * absVal)
    }

    /// Native Launchpad-style 1:1 finger-tracking pager with EMA velocity projection and fluid rubber-banding.
    private func handleHorizontalScrollEvent(_ event: NSEvent) {
        guard canNavigatePages else { return }
        let total = LayoutStore.shared.displayedPages().count
        guard total > 1 else {
            state.currentPage = 0
            return
        }
        if state.currentPage >= total {
            state.currentPage = total - 1
        } else if state.currentPage < 0 {
            state.currentPage = 0
        }

        // Completely ignore momentum / inertia tail after fingers lift so it never double-skips pages
        if !event.momentumPhase.isEmpty {
            return
        }

        let pageWidth: CGFloat = {
            let screenW = panel?.frame.width ?? 1440
            if LayoutStore.shared.config.displayMode == .window {
                return min(980, max(680, screenW - 72))
            }
            return screenW
        }()

        if event.phase == .mayBegin || event.phase == .began {
            scrollAccumulator = 0
            smoothedVelocityX = 0
            lastSwipeEventTime = ProcessInfo.processInfo.systemUptime
            isTrackingHorizontalSwipe = false
            var noAnim = Transaction()
            noAnim.disablesAnimations = true
            withTransaction(noAnim) {
                pagerScrollState.offset = 0
            }
            return
        }

        // Trackpad active gesture (.changed): 1:1 silky finger tracking
        if event.phase == .changed {
            let dx = event.scrollingDeltaX
            let dy = event.scrollingDeltaY
            if !isTrackingHorizontalSwipe {
                if abs(dx) >= abs(dy) && abs(dx) > 0.15 {
                    isTrackingHorizontalSwipe = true
                } else {
                    return
                }
            }
            let now = ProcessInfo.processInfo.systemUptime
            let dt = max(0.004, now - lastSwipeEventTime)
            lastSwipeEventTime = now
            let instantVel = dx / CGFloat(dt) // pts/sec
            smoothedVelocityX = smoothedVelocityX * 0.58 + instantVel * 0.42
            scrollAccumulator += dx * 1.18

            var offset = scrollAccumulator
            if (state.currentPage == 0 && offset > 0) || (state.currentPage >= total - 1 && offset < 0) {
                offset = rubberBand(offset, limit: pageWidth * 0.24)
            } else {
                let maxDrag = pageWidth * 0.94
                offset = min(maxDrag, max(-maxDrag, offset))
            }

            var noAnim = Transaction()
            noAnim.disablesAnimations = true
            withTransaction(noAnim) {
                pagerScrollState.offset = offset
            }
            return
        }

        if event.phase == .ended || event.phase == .cancelled {
            let now = ProcessInfo.processInfo.systemUptime
            let stalePause = (now - lastSwipeEventTime) > 0.12
            let effectiveVel: CGFloat = stalePause ? 0 : smoothedVelocityX
            let projectedOffset = scrollAccumulator + effectiveVel * 0.14
            let distanceThreshold: CGFloat = max(56, pageWidth * 0.08)
            let isQuickLeftFlick = (scrollAccumulator <= -14 && effectiveVel <= -240)
            let isQuickRightFlick = (scrollAccumulator >= 14 && effectiveVel >= 240)

            var targetPage = state.currentPage
            if event.phase == .ended && isTrackingHorizontalSwipe {
                if (projectedOffset <= -distanceThreshold || isQuickLeftFlick) && state.currentPage < total - 1 {
                    targetPage = state.currentPage + 1
                } else if (projectedOffset >= distanceThreshold || isQuickRightFlick) && state.currentPage > 0 {
                    targetPage = state.currentPage - 1
                }
            }
            let speedFactor = min(1.0, abs(effectiveVel) / 1600.0)
            let glideResponse = 0.34 - Double(speedFactor) * 0.09 // Faster flick -> snappier glide, slow drag -> silky settle

            scrollAccumulator = 0
            smoothedVelocityX = 0
            isTrackingHorizontalSwipe = false

            withAnimation(.spring(response: glideResponse, dampingFraction: 0.94)) {
                state.currentPage = targetPage
                pagerScrollState.offset = 0
            }
            return
        }

        // Discrete scroll-wheel mouse (phase is empty)
        if event.phase.isEmpty && abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) && abs(event.scrollingDeltaX) > 2 {
            let now = ProcessInfo.processInfo.systemUptime
            guard now - lastDiscreteSwipeTime >= 0.45 else { return }
            lastDiscreteSwipeTime = now
            stepPage(delta: event.scrollingDeltaX < 0 ? 1 : -1)
        }
    }

    func launch(app: AppItem) {
        LayoutStore.shared.recordLaunch(of: app)
        let url = URL(fileURLWithPath: app.bundlePath)
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        hide()
        NSWorkspace.shared.openApplication(at: url, configuration: config) { _, _ in }
    }
}
