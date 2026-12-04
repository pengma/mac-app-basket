import Foundation
import AppKit
import ApplicationServices
import IOKit.hid

@MainActor
final class PermissionManager: ObservableObject {
    static let shared = PermissionManager()

    @Published var hasInputMonitoring: Bool = false
    @Published var hasAccessibility: Bool = false

    private var pollTimer: Timer?

    private init() {
        refresh()
    }

    func refresh() {
        let prevInput = hasInputMonitoring
        hasInputMonitoring = (IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted)
        hasAccessibility = AXIsProcessTrusted()

        if !prevInput && hasInputMonitoring {
            TrackpadGestureManager.shared.restart()
        }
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
        _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
        openInputMonitoringSettings()
        refresh()
    }

    func requestAccessibility() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [key: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        openAccessibilitySettings()
        refresh()
    }

    func openInputMonitoringSettings() {
        openSystemSettings("x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")
    }

    func openAccessibilitySettings() {
        openSystemSettings("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    }

    func openAppManagementSettings() {
        openSystemSettings("x-apple.systempreferences:com.apple.preference.security?Privacy_AppManagement")
    }

    func openFullDiskAccessSettings() {
        openSystemSettings("x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")
    }

    func openTrackpadSettings() {
        openSystemSettings("x-apple.systempreferences:com.apple.Trackpad-Settings.extension")
    }

    private func openSystemSettings(_ urlString: String) {
        if let url = URL(string: urlString) {
            NSWorkspace.shared.open(url)
        }
    }
}
