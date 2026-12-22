import Foundation
import AppKit
import ApplicationServices

/// Intercepts right-clicks on App Basket's Dock icon so we can display an in-process NSMenu
/// with full Retina app & folder icons (macOS's native applicationDockMenu IPC strips NSMenuItem images).
/// Ultra-low energy: only listens to rightMouseDown and exits immediately if outside the Dock edge strip.
final class DockRightClickManager {
    static let shared = DockRightClickManager()

    var onRightClickDockIcon: ((NSPoint) -> Void)?
    var isEnabled: Bool = true

    var isEventTapActive: Bool {
        if let tap = eventTap, CFMachPortIsValid(tap) {
            return true
        }
        return false
    }

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private let systemWideElement = AXUIElementCreateSystemWide()
    private let appMatchNames: Set<String>

    private init() {
        var names: Set<String> = ["App Basket", "AppBasket"]
        if let display = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String {
            names.insert(display)
        }
        if let bundleName = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String {
            names.insert(bundleName)
        }
        self.appMatchNames = names
    }

    func start() {
        guard isEnabled else { return }
        if let existing = eventTap {
            if CFMachPortIsValid(existing) {
                CGEvent.tapEnable(tap: existing, enable: true)
                return
            } else {
                stop()
            }
        }
        let mask = CGEventMask(1 << CGEventType.rightMouseDown.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let callback: CGEventTapCallBack = { _, type, event, userInfo -> Unmanaged<CGEvent>? in
            guard let userInfo else { return Unmanaged.passUnretained(event) }
            let mgr = Unmanaged<DockRightClickManager>.fromOpaque(userInfo).takeUnretainedValue()
            return mgr.handleEvent(type: type, event: event)
        }

        // Prefer HID-level tap so right-click reaches us before Dock's native IPC menu,
        // falling back to session tap if HID tap is unavailable.
        let tap = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: refcon
        ) ?? CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: refcon
        )
        guard let tap else {
            return
        }

        eventTap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        runLoopSource = source
        if let source {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    func stop() {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
        }
        if let tap = eventTap {
            CFMachPortInvalidate(tap)
            eventTap = nil
        }
    }

    private func handleEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        guard type == .rightMouseDown, isEnabled else {
            return Unmanaged.passUnretained(event)
        }

        // Fast-path: ignore clicks outside any screen's Dock edge strip (bottom/left/right 150pt)
        // BEFORE checking AXIsProcessTrusted() so 99% of system-wide right-clicks skip TCC IPC.
        let cgLoc = event.location
        guard isNearAnyDockEdge(cgPoint: cgLoc), AXIsProcessTrusted() else {
            return Unmanaged.passUnretained(event)
        }

        // Hit-test AX element at cursor position: try system-wide first, then direct com.apple.dock fallback
        // so transparent overlay windows or macOS 26/27 Dock glass layers never shadow the AXDockItem.
        var matchedDockItem = findDockItem(at: cgLoc, root: systemWideElement)
        if matchedDockItem == nil,
           let dockPID = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first?.processIdentifier {
            let dockAppElement = AXUIElementCreateApplication(dockPID)
            matchedDockItem = findDockItem(at: cgLoc, root: dockAppElement)
        }

        guard let dockItem = matchedDockItem, isOurAppDockItem(dockItem) else {
            return Unmanaged.passUnretained(event)
        }

        // Convert CG screen coordinates (top-left origin of primary display) to AppKit screen coordinates (bottom-left origin)
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 1080
        let appKitPoint = NSPoint(x: cgLoc.x, y: primaryHeight - cgLoc.y)

        DispatchQueue.main.async { [weak self] in
            self?.onRightClickDockIcon?(appKitPoint)
        }

        // Consume event so macOS Dock's icon-less IPC menu does not appear
        return nil
    }

    private func findDockItem(at cgLoc: CGPoint, root: AXUIElement) -> AXUIElement? {
        var elementRef: AXUIElement?
        let status = AXUIElementCopyElementAtPosition(root, Float(cgLoc.x), Float(cgLoc.y), &elementRef)
        guard status == .success, let startElement = elementRef else {
            return nil
        }

        var current: AXUIElement? = startElement
        for _ in 0..<8 {
            guard let el = current else { break }
            var roleObj: AnyObject?
            AXUIElementCopyAttributeValue(el, kAXRoleAttribute as CFString, &roleObj)
            var subroleObj: AnyObject?
            AXUIElementCopyAttributeValue(el, kAXSubroleAttribute as CFString, &subroleObj)
            let role = roleObj as? String ?? ""
            let subrole = subroleObj as? String ?? ""
            if role == "AXDockItem" || subrole == "AXApplicationDockItem" {
                return el
            }
            var parentObj: AnyObject?
            if AXUIElementCopyAttributeValue(el, kAXParentAttribute as CFString, &parentObj) == .success,
               let parentObj,
               CFGetTypeID(parentObj) == AXUIElementGetTypeID() {
                current = unsafeBitCast(parentObj, to: AXUIElement.self)
            } else {
                break
            }
        }
        return nil
    }

    private func isOurAppDockItem(_ dockItem: AXUIElement) -> Bool {
        var titleObj: AnyObject?
        AXUIElementCopyAttributeValue(dockItem, kAXTitleAttribute as CFString, &titleObj)
        if let title = titleObj as? String, appMatchNames.contains(title) {
            return true
        }
        var descObj: AnyObject?
        AXUIElementCopyAttributeValue(dockItem, kAXDescriptionAttribute as CFString, &descObj)
        if let desc = descObj as? String, appMatchNames.contains(desc) {
            return true
        }
        var urlObj: AnyObject?
        AXUIElementCopyAttributeValue(dockItem, kAXURLAttribute as CFString, &urlObj)
        if let url = (urlObj as? URL) ?? ((urlObj as? NSURL) as URL?) {
            let targetPath = url.standardizedFileURL.path
            let selfPath = Bundle.main.bundleURL.standardizedFileURL.path
            if targetPath == selfPath || targetPath.hasSuffix("/App Basket.app") || targetPath.hasSuffix("/AppBasket.app") {
                return true
            }
        }
        return false
    }

    private func isNearAnyDockEdge(cgPoint: CGPoint) -> Bool {
        guard let primaryHeight = NSScreen.screens.first?.frame.height else { return false }
        let appKitY = primaryHeight - cgPoint.y
        let edgeMargin: CGFloat = 150
        for screen in NSScreen.screens {
            let f = screen.frame
            if cgPoint.x >= f.minX && cgPoint.x <= f.maxX && appKitY >= f.minY && appKitY <= f.maxY {
                if appKitY <= f.minY + edgeMargin || cgPoint.x <= f.minX + edgeMargin || cgPoint.x >= f.maxX - edgeMargin {
                    return true
                }
            }
        }
        return false
    }
}
