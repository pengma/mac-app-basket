import Foundation
import AppKit

// MARK: - MultitouchSupport C Structs & Types

private struct MTPoint {
    var x: Float
    var y: Float
}

private struct MTVector {
    var position: MTPoint
    var velocity: MTPoint
}

private struct MTTouch {
    var frame: Int32
    var timestamp: Double
    var identifier: Int32
    var state: Int32
    var fingerId: Int32
    var handId: Int32
    var normalizedVector: MTVector
    var totalSize: Float
    var pressure: Float
    var angle: Float
    var majorAxis: Float
    var minorAxis: Float
    var absoluteVector: MTVector
    var unknown1: Int32
    var unknown2: Int32
    var density: Float
}

private typealias MTContactCallback = @convention(c) (
    UnsafeMutableRawPointer?,
    UnsafeMutableRawPointer?,
    Int32,
    Double,
    Int32
) -> Int32

private typealias MTDeviceCreateListFn = @convention(c) () -> Unmanaged<CFArray>?
private typealias MTRegisterContactFrameCallbackFn = @convention(c) (UnsafeMutableRawPointer, MTContactCallback) -> Void
private typealias MTUnregisterContactFrameCallbackFn = @convention(c) (UnsafeMutableRawPointer, MTContactCallback) -> Void
private typealias MTDeviceStartFn = @convention(c) (UnsafeMutableRawPointer, Int32) -> Void
private typealias MTDeviceStopFn = @convention(c) (UnsafeMutableRawPointer) -> Void
private typealias MTDeviceIsRunningFn = @convention(c) (UnsafeMutableRawPointer) -> Int32

// Global C-callback trampoline (zero-allocation fast path for 0–2 finger frames)
private func multitouchFrameCallback(
    device: UnsafeMutableRawPointer?,
    data: UnsafeMutableRawPointer?,
    numFingers: Int32,
    timestamp: Double,
    frame: Int32
) -> Int32 {
    let mgr = TrackpadGestureManager.shared
    if numFingers < 3 || data == nil {
        mgr.handleLowFingerFrame(count: Int(numFingers))
        return 0
    }
    let count = Int(numFingers)
    let touchPtr = data!.bindMemory(to: MTTouch.self, capacity: count)
    mgr.processRawTouches(touchPtr, count: count)
    return 0
}

final class TrackpadGestureManager {
    static let shared = TrackpadGestureManager()

    private let lock = NSLock()
    private let lifecycleLock = NSRecursiveLock()
    private var _gestureMode: TrackpadGestureMode = .fourOrFiveFingerPinch
    private var _sensitivity: Double = 0.72
    private var _isShuttingDown: Bool = false

    var gestureMode: TrackpadGestureMode {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _gestureMode
        }
        set {
            lock.lock()
            _gestureMode = newValue
            maxSpread = 0
            minSpread = 999
            gestureTriggeredInCurrentTouch = false
            needsReset = false
            lock.unlock()

            // Zero-power: completely stop hardware multitouch stream when gesture is Off
            if newValue == .off {
                stop()
            } else {
                start()
                if newValue == .threeFingerPinch {
                    removeEventTap()
                } else {
                    installEventTapIfNeeded()
                }
            }
        }
    }

    var sensitivity: Double {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _sensitivity
        }
        set {
            lock.lock()
            _sensitivity = newValue
            lock.unlock()
        }
    }

    private var _onPinchIn: (() -> Void)?
    private var _onPinchOut: (() -> Void)?

    var onPinchIn: (() -> Void)? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _onPinchIn
        }
        set {
            lock.lock()
            _onPinchIn = newValue
            lock.unlock()
        }
    }

    var onPinchOut: (() -> Void)? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _onPinchOut
        }
        set {
            lock.lock()
            _onPinchOut = newValue
            lock.unlock()
        }
    }

    private var _isOverlayVisible: Bool = false

    func setOverlayVisible(_ visible: Bool) {
        lock.lock()
        _isOverlayVisible = visible
        lock.unlock()
    }

    private var frameworkHandle: UnsafeMutableRawPointer?
    private var deviceListRef: CFArray?
    private var devices: [UnsafeMutableRawPointer] = []
    private var isRunning = false
    private var eventTap: CFMachPort?
    private var eventTapSource: CFRunLoopSource?

    private var fnDeviceCreateList: MTDeviceCreateListFn?
    private var fnRegisterCallback: MTRegisterContactFrameCallbackFn?
    private var fnUnregisterCallback: MTUnregisterContactFrameCallbackFn?
    private var fnDeviceStart: MTDeviceStartFn?
    private var fnDeviceStop: MTDeviceStopFn?
    private var fnDeviceIsRunning: MTDeviceIsRunningFn?

    // Gesture state (protected by lock)
    private var maxSpread: Float = 0
    private var minSpread: Float = 999
    private var gestureTriggeredInCurrentTouch = false
    private var needsReset = false
    private var isTrackingMatchingPinch = false
    private var lastMatchingFrameTime: TimeInterval = 0
    private var suppressSystemGestureUntil: TimeInterval = 0
    private var lastTriggerTime: TimeInterval = 0
    private var sleepObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?
    private var pendingRestartWorkItem: DispatchWorkItem?

    private init() {
        loadFramework()
        // Stop multitouch devices cleanly BEFORE sleep so MultitouchSupport's internal
        // mt_ThreadedMTEntry thread never races with MTDeviceStop during power transitions.
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.stop()
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self, self.gestureMode != .off else { return }
            self.scheduleRestart(delay: 1.0)
        }
    }

    deinit {
        shutdown()
        if let sleepObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(sleepObserver)
        }
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
        }
    }

    private func loadFramework() {
        let path = "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport"
        guard let handle = dlopen(path, RTLD_NOW) else {
            return
        }
        frameworkHandle = handle

        if let sym = dlsym(handle, "MTDeviceCreateList") {
            fnDeviceCreateList = unsafeBitCast(sym, to: MTDeviceCreateListFn.self)
        }
        if let sym = dlsym(handle, "MTRegisterContactFrameCallback") {
            fnRegisterCallback = unsafeBitCast(sym, to: MTRegisterContactFrameCallbackFn.self)
        }
        if let sym = dlsym(handle, "MTUnregisterContactFrameCallback") {
            fnUnregisterCallback = unsafeBitCast(sym, to: MTUnregisterContactFrameCallbackFn.self)
        }
        if let sym = dlsym(handle, "MTDeviceStart") {
            fnDeviceStart = unsafeBitCast(sym, to: MTDeviceStartFn.self)
        }
        if let sym = dlsym(handle, "MTDeviceStop") {
            fnDeviceStop = unsafeBitCast(sym, to: MTDeviceStopFn.self)
        }
        if let sym = dlsym(handle, "MTDeviceIsRunning") {
            fnDeviceIsRunning = unsafeBitCast(sym, to: MTDeviceIsRunningFn.self)
        }
    }

    func start() {
        lifecycleLock.lock()
        defer { lifecycleLock.unlock() }

        lock.lock()
        let shouldStart = !isRunning && !_isShuttingDown && _gestureMode != .off
        lock.unlock()
        guard shouldStart else { return }

        guard let createList = fnDeviceCreateList,
              let register = fnRegisterCallback,
              let deviceStart = fnDeviceStart,
              let cfArray = createList()?.takeRetainedValue() else {
            return
        }

        let count = CFArrayGetCount(cfArray)
        var startedDevices: [UnsafeMutableRawPointer] = []
        for i in 0..<count {
            if let rawDev = CFArrayGetValueAtIndex(cfArray, i) {
                let dev = UnsafeMutableRawPointer(mutating: rawDev)
                register(dev, multitouchFrameCallback)
                deviceStart(dev, 0)
                startedDevices.append(dev)
            }
        }
        lock.lock()
        deviceListRef = cfArray
        devices = startedDevices
        isRunning = !devices.isEmpty
        lock.unlock()

        installEventTapIfNeeded()
    }

    /// Re-attempts installing the runtime gesture suppression tap (e.g., after user grants Accessibility permission).
    func ensureEventTapStarted() {
        lock.lock()
        let active = isRunning && !_isShuttingDown && _gestureMode != .off
        lock.unlock()
        if active {
            installEventTapIfNeeded()
        }
    }

    private func installEventTapIfNeeded() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if let existing = self.eventTap {
                if CFMachPortIsValid(existing) {
                    CGEvent.tapEnable(tap: existing, enable: true)
                    return
                } else {
                    self.removeEventTap()
                }
            }
            self.lock.lock()
            let needsSystemSuppression = (self._gestureMode == .fourOrFiveFingerPinch || self._gestureMode == .fiveFingerPinch)
            let shouldInstall = !self._isShuttingDown && needsSystemSuppression && self.isRunning
            self.lock.unlock()
            guard shouldInstall else { return }

            // Intercept macOS HID/WindowServer gesture events:
            // 18 = rotate, 19 = beginGesture, 20 = endGesture, 29 = gesture (Dock/Launchpad/Mission Control),
            // 30 = magnify, 31 = swipe (Mission Control/Spaces), 32 = smartMagnify.
            // Strictly dropped ONLY while tracking/finishing a matching 4/5-finger pinch/spread for App Basket.
            let mask: CGEventMask = (1 << 18) | (1 << 19) | (1 << 20) | (1 << 29) | (1 << 30) | (1 << 31) | (1 << 32)
            let callback: CGEventTapCallBack = { _, type, event, _ in
                let mgr = TrackpadGestureManager.shared
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    if let tap = mgr.eventTap {
                        CGEvent.tapEnable(tap: tap, enable: true)
                    }
                    return Unmanaged.passUnretained(event)
                }
                if mgr.shouldSuppressSystemPinchGesture() {
                    return nil
                }
                return Unmanaged.passUnretained(event)
            }

            // Prefer .cghidEventTap so events are intercepted BEFORE WindowServer/Dock
            // routes 4-finger pinch/spread to macOS Apps Launcher, Mission Control, or Show Desktop.
            let tap = CGEvent.tapCreate(
                tap: .cghidEventTap,
                place: .headInsertEventTap,
                options: .defaultTap,
                eventsOfInterest: mask,
                callback: callback,
                userInfo: nil
            ) ?? CGEvent.tapCreate(
                tap: .cgSessionEventTap,
                place: .headInsertEventTap,
                options: .defaultTap,
                eventsOfInterest: mask,
                callback: callback,
                userInfo: nil
            )
            guard let tap else {
                return
            }
            let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            self.eventTap = tap
            self.eventTapSource = source
        }
    }

    private func removeEventTap() {
        let teardown = { [weak self] in
            guard let self else { return }
            if let tap = self.eventTap {
                CGEvent.tapEnable(tap: tap, enable: false)
                CFMachPortInvalidate(tap)
            }
            if let source = self.eventTapSource {
                CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            }
            self.eventTap = nil
            self.eventTapSource = nil
        }
        if Thread.isMainThread {
            teardown()
        } else {
            DispatchQueue.main.async(execute: teardown)
        }
    }

    fileprivate func shouldSuppressSystemPinchGesture() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !_isShuttingDown, _gestureMode != .off else { return false }
        return isTrackingMatchingPinch || (ProcessInfo.processInfo.systemUptime < suppressSystemGestureUntil)
    }

    func stop(isShutdown: Bool = false) {
        lifecycleLock.lock()
        defer { lifecycleLock.unlock() }

        pendingRestartWorkItem?.cancel()
        pendingRestartWorkItem = nil

        lock.lock()
        let activeDevices = devices
        let retainedList = deviceListRef
        devices.removeAll()
        deviceListRef = nil
        isRunning = false
        maxSpread = 0
        minSpread = 999
        gestureTriggeredInCurrentTouch = false
        needsReset = false
        isTrackingMatchingPinch = false
        suppressSystemGestureUntil = 0
        lock.unlock()

        // Keep retainedList alive across unregister/stop (Swift -O can optimize away `_ = retainedList`
        // before the loop, causing mt_ThreadedMTEntry to release the last MTDevice ref concurrently
        // with MTDeviceStop and double-free its internal CFMachPort).
        withExtendedLifetime(retainedList) {
            for dev in activeDevices {
                fnUnregisterCallback?(dev, multitouchFrameCallback)
                let stillRunning = fnDeviceIsRunning.map { $0(dev) != 0 } ?? true
                if stillRunning {
                    fnDeviceStop?(dev)
                }
            }
        }

        // Defer final CFArray release briefly so any exiting mt_ThreadedMTEntry worker thread
        // drops its internal retain before the device's retain count reaches zero.
        if !isShutdown, let retainedList {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                withExtendedLifetime(retainedList) {}
            }
        }

        removeEventTap()
    }

    /// Safe teardown used on app quit/restart so no callbacks or event taps survive termination.
    func shutdown() {
        lock.lock()
        _isShuttingDown = true
        _onPinchIn = nil
        _onPinchOut = nil
        _isOverlayVisible = false
        isTrackingMatchingPinch = false
        suppressSystemGestureUntil = 0
        lock.unlock()
        stop(isShutdown: true)
    }

    func restart() {
        scheduleRestart(delay: 0.5)
    }

    private func scheduleRestart(delay: TimeInterval) {
        lifecycleLock.lock()
        stop()
        let work = DispatchWorkItem { [weak self] in
            self?.start()
        }
        pendingRestartWorkItem = work
        lifecycleLock.unlock()
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Ultra-low-power fast path for 0–2 finger frames (normal cursor/scroll use).
    fileprivate func handleLowFingerFrame(count: Int) {
        lock.lock()
        if needsReset || isTrackingMatchingPinch || gestureTriggeredInCurrentTouch {
            let now = ProcessInfo.processInfo.systemUptime
            let shouldReset = (count < 2) || (now - lastMatchingFrameTime > 0.16)
            if shouldReset {
                if gestureTriggeredInCurrentTouch {
                    suppressSystemGestureUntil = max(suppressSystemGestureUntil, now + 0.40)
                }
                maxSpread = 0
                minSpread = 999
                gestureTriggeredInCurrentTouch = false
                needsReset = false
                isTrackingMatchingPinch = false
                lastMatchingFrameTime = 0
            }
        }
        lock.unlock()
    }

    /// Zero-allocation stack computation directly over C touch buffer.
    fileprivate func processRawTouches(_ touchPtr: UnsafePointer<MTTouch>, count: Int) {
        lock.lock()
        if _isShuttingDown || _gestureMode == .off {
            lock.unlock()
            return
        }
        let mode = _gestureMode
        let sens = _sensitivity
        let now = ProcessInfo.processInfo.systemUptime

        // First pass: count active touches (states 1...6 include entering/lifting fingers during fast pinches)
        // and compute centroid without heap allocations.
        var activeCount = 0
        var cx: Float = 0
        var cy: Float = 0
        for i in 0..<count {
            let t = touchPtr[i]
            if t.state >= 1 && t.state <= 6 {
                activeCount += 1
                cx += t.normalizedVector.position.x
                cy += t.normalizedVector.position.y
            }
        }

        if activeCount < 2 {
            if needsReset || isTrackingMatchingPinch {
                if gestureTriggeredInCurrentTouch {
                    suppressSystemGestureUntil = max(suppressSystemGestureUntil, now + 0.45)
                }
                maxSpread = 0
                minSpread = 999
                gestureTriggeredInCurrentTouch = false
                needsReset = false
                isTrackingMatchingPinch = false
                lastMatchingFrameTime = 0
            }
            lock.unlock()
            return
        }

        let matchesFingerCount: Bool
        switch mode {
        case .off:
            matchesFingerCount = false
        case .threeFingerPinch:
            matchesFingerCount = (activeCount == 3)
        case .fourOrFiveFingerPinch:
            matchesFingerCount = (activeCount >= 4)
        case .fiveFingerPinch:
            matchesFingerCount = (activeCount >= 5)
        }

        if !matchesFingerCount {
            // Keep maxSpread/minSpread alive across brief 1-frame finger dips (< 160ms),
            // then reset cleanly (including gestureTriggeredInCurrentTouch) so lingering 2-3 fingers
            // never block the next 4-finger gesture.
            if now - lastMatchingFrameTime > 0.16 {
                isTrackingMatchingPinch = false
                gestureTriggeredInCurrentTouch = false
                maxSpread = 0
                minSpread = 999
            }
            lock.unlock()
            return
        }

        needsReset = true
        lastMatchingFrameTime = now
        let overlayVisible = _isOverlayVisible

        let n = Float(activeCount)
        cx /= n
        cy /= n

        var totalDist: Float = 0
        for i in 0..<count {
            let t = touchPtr[i]
            if t.state >= 1 && t.state <= 6 {
                let dx = t.normalizedVector.position.x - cx
                let dy = t.normalizedVector.position.y - cy
                totalDist += sqrtf(dx * dx + dy * dy)
            }
        }
        let avgSpread = totalDist / n

        if avgSpread > maxSpread {
            maxSpread = avgSpread
        }
        if avgSpread < minSpread {
            minSpread = avgSpread
        }

        // Suppress macOS's native 4/5-finger Apps Launcher / Show Desktop / Mission Control gestures
        // when App Basket handles them. Once triggered in the current touch, keep suppressing until fingers lift
        // even after overlayVisible flips to false so trailing spread/lift never triggers Mission Control.
        if activeCount >= 4 {
            if overlayVisible || gestureTriggeredInCurrentTouch {
                isTrackingMatchingPinch = true
            } else {
                let clearlyExpanding = (minSpread < 0.42 && avgSpread > minSpread * 1.18 && (avgSpread - minSpread) > 0.022)
                isTrackingMatchingPinch = !clearlyExpanding
            }
        }

        if gestureTriggeredInCurrentTouch {
            suppressSystemGestureUntil = max(suppressSystemGestureUntil, now + 0.55)
            lock.unlock()
            return
        }

        if now - lastTriggerTime < 0.24 {
            lock.unlock()
            return
        }

        let clampedSens = Float(min(max(sens, 0.2), 1.0))
        let shrinkThresholdRatio: Float = 0.72 + clampedSens * 0.16
        let minStartSpread: Float = (mode == .threeFingerPinch) ? 0.070 : 0.075
        let minShrinkDelta: Float = 0.012
        let isPinchIn = (
            maxSpread > minStartSpread
            && avgSpread < maxSpread * shrinkThresholdRatio
            && (maxSpread - avgSpread) > minShrinkDelta
        )

        let expandThresholdRatio: Float = 1.34 - clampedSens * 0.20
        let minExpandDelta: Float = (mode == .threeFingerPinch) ? 0.016 : 0.018
        let isPinchOut = (
            minSpread < 0.42
            && avgSpread > minSpread * expandThresholdRatio
            && (avgSpread - minSpread) > minExpandDelta
        )

        var callback: (() -> Void)?
        if isPinchOut && overlayVisible {
            gestureTriggeredInCurrentTouch = true
            isTrackingMatchingPinch = true
            lastTriggerTime = now
            suppressSystemGestureUntil = now + 1.10
            callback = _onPinchOut
        } else if isPinchIn && !overlayVisible {
            // Only trigger pinch-in when overlay is hidden; otherwise gathering 4 fingers before
            // spreading them out to exit Fullscreen would falsely consume the touch and block pinch-out!
            gestureTriggeredInCurrentTouch = true
            isTrackingMatchingPinch = true
            lastTriggerTime = now
            suppressSystemGestureUntil = now + 1.10
            callback = _onPinchIn
        }
        lock.unlock()

        if let callback {
            DispatchQueue.main.async(qos: .userInteractive) {
                callback()
            }
        }
    }
}
