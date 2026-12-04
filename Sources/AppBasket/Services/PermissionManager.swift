import Foundation
import AppKit
import ApplicationServices
import IOKit.hid

@MainActor
final class PermissionManager: ObservableObject {
    static let shared = PermissionManager()

    @Published var hasInputMonitoring: Bool = false
    @Published var hasAccessibility: Bool = false
    @Published var hasFullDiskAccess: Bool = false

    private var pollTimer: Timer?

    private init() {
        refresh()
    }

    func refresh() {
        let prevInput = hasInputMonitoring
        let prevAX = hasAccessibility
        hasInputMonitoring = CGPreflightListenEventAccess()
            || (IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted)
        hasAccessibility = AXIsProcessTrusted()
        hasFullDiskAccess = Self.checkFullDiskAccess()

        if !prevInput && hasInputMonitoring {
            TrackpadGestureManager.shared.restart()
        }
        if !prevAX && hasAccessibility {
            DockRightClickManager.shared.start()
            TrackpadGestureManager.shared.ensureEventTapStarted()
        }
    }

    private static func checkFullDiskAccess() -> Bool {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let probePaths = [
            "\(home)/Library/Application Support/com.apple.TCC/TCC.db",
            "/Library/Application Support/com.apple.TCC/TCC.db",
            "\(home)/Library/Safari/Bookmarks.plist",
            "\(home)/Library/Mail"
        ]
        for path in probePaths {
            if FileManager.default.isReadableFile(atPath: path) {
                return true
            }
        }
        return false
    }

    func startPolling() {
        stopPolling()
        refresh()
        let timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refresh()
            }
        }
        timer.tolerance = 0.5
        pollTimer = timer
    }

    func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    func requestInputMonitoring() {
        _ = CGRequestListenEventAccess()
        _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)

        // Probe a listen-only keyboard CGEventTap to prompt macOS TCC to register App Basket in Input Monitoring
        let mask: CGEventMask = (1 << CGEventType.keyDown.rawValue)
        if let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: { _, _, event, _ in Unmanaged.passUnretained(event) },
            userInfo: nil
        ) {
            CFMachPortInvalidate(tap)
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) { [weak self] in
            self?.openInputMonitoringSettings()
            self?.refresh()
        }
    }

    func requestAccessibility() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [key: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) { [weak self] in
            self?.openAccessibilitySettings()
            self?.refresh()
        }
    }

    func openInputMonitoringSettings() {
        openSystemSettings("x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")
    }

    func openAccessibilitySettings() {
        openSystemSettings("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    }

    func openAppManagementSettings() {
        openSystemSettings("x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")
    }

    func openFullDiskAccessSettings() {
        // Trigger a real TCC-protected directory probe so macOS may register the app in TCC logs
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        _ = try? FileManager.default.contentsOfDirectory(atPath: "\(home)/Library/Mail")
        _ = try? Data(contentsOf: URL(fileURLWithPath: "\(home)/Library/Safari/Bookmarks.plist"))
        openSystemSettings("x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")
    }

    func revealAppBundleInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    func openTrackpadSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.trackpad"),
           NSWorkspace.shared.open(url) {
            return
        }
        let paneURL = URL(fileURLWithPath: "/System/Library/PreferencePanes/Trackpad.prefPane")
        if FileManager.default.fileExists(atPath: paneURL.path) {
            NSWorkspace.shared.open(paneURL)
            return
        }
        openSystemSettings("x-apple.systempreferences:com.apple.Trackpad-Settings.extension")
    }

    private func openSystemSettings(_ urlString: String) {
        if let url = URL(string: urlString) {
            NSWorkspace.shared.open(url)
        }
    }
}
