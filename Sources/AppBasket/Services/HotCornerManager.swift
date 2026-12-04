import Foundation
import AppKit

@MainActor
final class HotCornerManager {
    static let shared = HotCornerManager()

    var corner: HotCornerOption = .off {
        didSet { updateMonitor() }
    }
    var onTrigger: (() -> Void)?

    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var isInsideCorner = false
    private var lastTriggerTime: TimeInterval = 0
    private var lastCheckTime: TimeInterval = 0

    private init() {}

    private func updateMonitor() {
        stop()
        guard corner != .off else { return }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.checkCursorPositionThrottled()
            }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self] event in
            MainActor.assumeIsolated {
                self?.checkCursorPositionThrottled()
            }
            return event
        }
    }

    func stop() {
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
            self.globalMonitor = nil
        }
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
        isInsideCorner = false
    }

    private func checkCursorPositionThrottled() {
        let now = ProcessInfo.processInfo.systemUptime
        // 45ms throttle (~22 Hz max) keeps mouse-move CPU overhead near 0%
        guard now - lastCheckTime >= 0.045 else { return }
        lastCheckTime = now
        checkCursorPosition(now: now)
    }

    private func checkCursorPosition(now: TimeInterval) {
        guard corner != .off else { return }
        let loc = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(loc, $0.frame, false) }) ?? NSScreen.main else {
            return
        }
        let frame = screen.frame
        let threshold: CGFloat = 6.0

        let hit: Bool
        switch corner {
        case .off:
            hit = false
        case .topLeft:
            hit = (loc.x <= frame.minX + threshold) && (loc.y >= frame.maxY - threshold)
        case .topRight:
            hit = (loc.x >= frame.maxX - threshold) && (loc.y >= frame.maxY - threshold)
        case .bottomLeft:
            hit = (loc.x <= frame.minX + threshold) && (loc.y <= frame.minY + threshold)
        case .bottomRight:
            hit = (loc.x >= frame.maxX - threshold) && (loc.y <= frame.minY + threshold)
        }

        if hit {
            if !isInsideCorner {
                if now - lastTriggerTime > 0.85 {
                    lastTriggerTime = now
                    isInsideCorner = true
                    onTrigger?()
                }
            }
        } else {
            isInsideCorner = false
        }
    }
}
