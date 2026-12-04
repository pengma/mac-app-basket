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
        guard eventTap == nil else { return }
        let mask = CGEventMask(1 << CGEventType.rightMouseDown.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, userInfo -> Unmanaged<CGEvent>? in
                guard let userInfo else { return Unmanaged.passUnretained(event) }
                let mgr = Unmanaged<DockRightClickManager>.fromOpaque(userInfo).takeUnretainedValue()
                return mgr.handleEvent(type: type, event: event)
            },
            userInfo: refcon
        ) else {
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

        guard type == .rightMouseDown, isEnabled, AXIsProcessTrusted() else {
            return Unmanaged.passUnretained(event)
        }

        // Fast-path: ignore clicks outside any screen's Dock edge strip (bottom/left/right 130pt)
        let cgLoc = event.location
        guard isNearAnyDockEdge(cgPoint: cgLoc) else {
            return Unmanaged.passUnretained(event)
        }

        // Hit-test AX element at cursor position
        var elementRef: AXUIElement?
        let status = AXUIElementCopyElementAtPosition(systemWideElement, Float(cgLoc.x), Float(cgLoc.y), &elementRef)
        guard status == .success, let element = elementRef else {
            return Unmanaged.passUnretained(event)
        }

        var roleObj: AnyObject?
        AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &roleObj)
        var subroleObj: AnyObject?
        AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subroleObj)
        let role = roleObj as? String ?? ""
        let subrole = subroleObj as? String ?? ""
        guard role == "AXDockItem" || subrole == "AXApplicationDockItem" else {
            return Unmanaged.passUnretained(event)
        }

        var titleObj: AnyObject?
        AXUIElementCopyAttributeValue(element, kAXTitleAttribute as CFString, &titleObj)
        guard let title = titleObj as? String, appMatchNames.contains(title) else {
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

    private func isNearAnyDockEdge(cgPoint: CGPoint) -> Bool {
        guard let primaryHeight = NSScreen.screens.first?.frame.height else { return false }
        let appKitY = primaryHeight - cgPoint.y
        let edgeMargin: CGFloat = 130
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
