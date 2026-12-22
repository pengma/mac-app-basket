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
        mgr.handleLowFingerFrame(device: device, count: Int(numFingers))
        return 0
    }
    let count = Int(numFingers)
    let touchPtr = data!.bindMemory(to: MTTouch.self, capacity: count)
    mgr.processRawTouches(device: device, touchPtr, count: count)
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
            resetTouchStateLocked()
            didSuppressBeginGesture = false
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
    private var eventTapThread: Thread?
    private var eventTapRunLoop: CFRunLoop?
    private let tapLock = NSLock()

    private var fnDeviceCreateList: MTDeviceCreateListFn?
    private var fnRegisterCallback: MTRegisterContactFrameCallbackFn?
    private var fnUnregisterCallback: MTUnregisterContactFrameCallbackFn?
    private var fnDeviceStart: MTDeviceStartFn?
    private var fnDeviceStop: MTDeviceStopFn?
    private var fnDeviceIsRunning: MTDeviceIsRunningFn?

    // Gesture state (protected by lock)
    private var activeDevice: UnsafeMutableRawPointer?
    private var lastActiveCount: Int = 0
    private var maxSpread: Float = 0
    private var minSpread: Float = 999
    private var prevSpread: Float = 0
    private var prevSpreadTime: TimeInterval = 0
    private var consecutiveShrinkFrames: Int = 0
    private var consecutiveExpandFrames: Int = 0
    private var gestureTriggeredInCurrentTouch = false
    private var needsReset = false
    private var isTrackingMatchingPinch = false
    private var didSuppressBeginGesture = false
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
    var isEventTapActive: Bool {
        tapLock.lock()
        defer { tapLock.unlock() }
        if let tap = eventTap, CFMachPortIsValid(tap) {
            return true
        }
        return false
    }

    func ensureEventTapStarted() {
        lock.lock()
        let needsTap = isRunning && !_isShuttingDown && (_gestureMode == .fourOrFiveFingerPinch || _gestureMode == .fiveFingerPinch)
        lock.unlock()
        if needsTap {
            installEventTapIfNeeded()
        }
    }

    /// Runs the HID gesture-suppression CGEventTap on a dedicated `.userInteractive` thread with its
    /// own CFRunLoop so WindowServer HID event delivery NEVER stalls behind main-thread UI/SwiftUI work.
    private func installEventTapIfNeeded() {
        tapLock.lock()
        if let existing = eventTap {
            if CFMachPortIsValid(existing) {
                CGEvent.tapEnable(tap: existing, enable: true)
                tapLock.unlock()
                return
            }
        }
        if eventTapThread != nil {
            tapLock.unlock()
            return
        }

        lock.lock()
        let needsSystemSuppression = (_gestureMode == .fourOrFiveFingerPinch || _gestureMode == .fiveFingerPinch)
        let shouldInstall = !_isShuttingDown && needsSystemSuppression && isRunning
        lock.unlock()
        guard shouldInstall else {
            tapLock.unlock()
            return
        }

        let thread = Thread { [weak self] in
            guard let self else { return }
            self.runEventTapThread()
        }
        thread.name = "com.appbasket.gesture-event-tap"
        thread.qualityOfService = .userInteractive
        eventTapThread = thread
        tapLock.unlock()
        thread.start()
    }

    private func runEventTapThread() {
        // Intercept macOS HID/WindowServer gesture events:
        // 18 = rotate, 19 = beginGesture, 20 = endGesture, 29 = gesture (Dock/Launchpad/Mission Control),
        // 30 = magnify, 31 = swipe (Mission Control/Spaces), 32 = smartMagnify.
        let mask: CGEventMask = (1 << 18) | (1 << 19) | (1 << 20) | (1 << 29) | (1 << 30) | (1 << 31) | (1 << 32)
        let callback: CGEventTapCallBack = { _, type, event, _ in
            let mgr = TrackpadGestureManager.shared
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                mgr.tapLock.lock()
                let tap = mgr.eventTap
                mgr.tapLock.unlock()
                if let tap {
                    CGEvent.tapEnable(tap: tap, enable: true)
                }
                return Unmanaged.passUnretained(event)
            }
            if mgr.shouldSuppressSystemEvent(typeRaw: type.rawValue) {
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
            tapLock.lock()
            eventTapThread = nil
            tapLock.unlock()
            return
        }

        let runLoop = CFRunLoopGetCurrent()
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)

        tapLock.lock()
        lock.lock()
        let cancelled = _isShuttingDown || !isRunning || (_gestureMode != .fourOrFiveFingerPinch && _gestureMode != .fiveFingerPinch)
        lock.unlock()
        if cancelled {
            tapLock.unlock()
            CFMachPortInvalidate(tap)
            tapLock.lock()
            eventTapThread = nil
            tapLock.unlock()
            return
        }
        eventTap = tap
        eventTapSource = source
        eventTapRunLoop = runLoop
        tapLock.unlock()

        if let source {
            CFRunLoopAddSource(runLoop, source, .commonModes)
        }
        CGEvent.tapEnable(tap: tap, enable: true)
        CFRunLoopRun()

        // Clean teardown after CFRunLoopStop
        CGEvent.tapEnable(tap: tap, enable: false)
        if let source {
            CFRunLoopRemoveSource(runLoop, source, .commonModes)
        }
        CFMachPortInvalidate(tap)

        tapLock.lock()
        if let currentTap = eventTap, CFEqual(currentTap, tap) {
            eventTap = nil
            eventTapSource = nil
            eventTapRunLoop = nil
        }
        eventTapThread = nil
        tapLock.unlock()
    }

    private func removeEventTap() {
        tapLock.lock()
        let rl = eventTapRunLoop
        let tap = eventTap
        tapLock.unlock()
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let rl {
            CFRunLoopStop(rl)
        }
    }

    fileprivate func shouldSuppressSystemEvent(typeRaw: UInt32) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !_isShuttingDown, _gestureMode != .off else {
            didSuppressBeginGesture = false
            return false
        }
        let suppressNow = isTrackingMatchingPinch || (ProcessInfo.processInfo.systemUptime < suppressSystemGestureUntil)
        if typeRaw == 19 { // beginGesture
            didSuppressBeginGesture = suppressNow
            return suppressNow
        }
        if typeRaw == 20 { // endGesture
            // Only drop endGesture when we also suppressed its matching beginGesture; letting an
            // unmatched beginGesture close cleanly prevents WindowServer's GestureEventCollector
            // from wedging until its internal timeout.
            let shouldDrop = didSuppressBeginGesture
            didSuppressBeginGesture = false
            return shouldDrop
        }
        return suppressNow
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
        resetTouchStateLocked()
        suppressSystemGestureUntil = 0
        didSuppressBeginGesture = false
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
        resetTouchStateLocked()
        suppressSystemGestureUntil = 0
        didSuppressBeginGesture = false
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

    private func resetTouchStateLocked() {
        activeDevice = nil
        lastActiveCount = 0
        maxSpread = 0
        minSpread = 999
        prevSpread = 0
        prevSpreadTime = 0
        consecutiveShrinkFrames = 0
        consecutiveExpandFrames = 0
        gestureTriggeredInCurrentTouch = false
        needsReset = false
        isTrackingMatchingPinch = false
        lastMatchingFrameTime = 0
    }

    /// Ultra-low-power fast path for 0–2 finger frames (normal cursor/scroll use).
    fileprivate func handleLowFingerFrame(device: UnsafeMutableRawPointer?, count: Int) {
        lock.lock()
        if needsReset || isTrackingMatchingPinch || gestureTriggeredInCurrentTouch {
            // Ignore idle frames from a different multitouch device (e.g. Magic Mouse) while tracking on Trackpad
            if let active = activeDevice, let device, active != device {
                lock.unlock()
                return
            }
            let now = ProcessInfo.processInfo.systemUptime
            let shouldReset = (count < 2) || (now - lastMatchingFrameTime > 0.07)
            if shouldReset {
                if gestureTriggeredInCurrentTouch {
                    suppressSystemGestureUntil = now + 0.28
                }
                resetTouchStateLocked()
            }
        }
        lock.unlock()
    }

    /// Zero-allocation stack computation directly over C touch buffer.
    fileprivate func processRawTouches(device: UnsafeMutableRawPointer?, _ touchPtr: UnsafePointer<MTTouch>, count: Int) {
        lock.lock()
        if _isShuttingDown || _gestureMode == .off {
            lock.unlock()
            return
        }
        let mode = _gestureMode
        let sens = _sensitivity
        let now = ProcessInfo.processInfo.systemUptime

        // First pass: count true physical contact touches (states 3 = MakeTouch, 4 = Touching).
        // Excluding state 1/2 (hover) and state 5/6 (break/linger) eliminates pre-contact coordinate noise
        // and 50–120ms post-lift ghost locks during rapid consecutive pinches.
        var activeCount = 0
        var cx: Float = 0
        var cy: Float = 0
        for i in 0..<count {
            let t = touchPtr[i]
            if t.state == 3 || t.state == 4 {
                activeCount += 1
                cx += t.normalizedVector.position.x
                cy += t.normalizedVector.position.y
            }
        }

        if activeCount < 2 {
            if needsReset || isTrackingMatchingPinch || gestureTriggeredInCurrentTouch {
                if activeDevice == nil || device == nil || activeDevice == device {
                    if gestureTriggeredInCurrentTouch {
                        suppressSystemGestureUntil = now + 0.28
                    }
                    resetTouchStateLocked()
                }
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
            if activeDevice == nil || device == nil || activeDevice == device {
                // Keep spread alive across brief 1-frame finger dips (< 70ms), then reset cleanly
                // so rapid consecutive 4-finger pinches never feel delayed or dropped.
                if now - lastMatchingFrameTime > 0.07 {
                    if gestureTriggeredInCurrentTouch {
                        suppressSystemGestureUntil = now + 0.28
                    }
                    resetTouchStateLocked()
                }
            }
            lock.unlock()
            return
        }

        activeDevice = device
        needsReset = true
        lastMatchingFrameTime = now
        let overlayVisible = _isOverlayVisible

        let n = Float(activeCount)
        cx /= n
        cy /= n

        // Compensate for MacBook trackpad ~1.5:1 aspect ratio so horizontal & vertical pinch
        // movement contribute equally in physical millimeters.
        var totalDist: Float = 0
        for i in 0..<count {
            let t = touchPtr[i]
            if t.state == 3 || t.state == 4 {
                let dx = (t.normalizedVector.position.x - cx) * 1.5
                let dy = (t.normalizedVector.position.y - cy)
                totalDist += sqrtf(dx * dx + dy * dy)
            }
        }
        let avgSpread = totalDist / n

        // When finger count transitions mid-gesture (e.g. 4 <-> 5 fingers as pinky touches/lifts),
        // re-anchor maxSpread/minSpread to the new finger set so centroid shift never poisons thresholds.
        if lastActiveCount != 0 && lastActiveCount != activeCount {
            maxSpread = avgSpread
            minSpread = avgSpread
            prevSpread = avgSpread
            prevSpreadTime = now
            consecutiveShrinkFrames = 0
            consecutiveExpandFrames = 0
        } else {
            if avgSpread > maxSpread {
                maxSpread = avgSpread
            }
            if avgSpread < minSpread {
                minSpread = avgSpread
            }
            let dt = now - prevSpreadTime
            if prevSpreadTime > 0 && dt > 0.002 && dt < 0.08 {
                let velocity = (avgSpread - prevSpread) / Float(dt)
                if velocity < -0.16 {
                    consecutiveShrinkFrames += 1
                    consecutiveExpandFrames = 0
                } else if velocity > 0.16 {
                    consecutiveExpandFrames += 1
                    consecutiveShrinkFrames = 0
                }
            }
            prevSpread = avgSpread
            prevSpreadTime = now
        }
        lastActiveCount = activeCount

        // Suppress macOS's native 4/5-finger Apps Launcher / Show Desktop / Mission Control gestures
        // when App Basket handles them. Once triggered in the current touch, keep suppressing until fingers lift
        // even after overlayVisible flips to false so trailing spread/lift never triggers Mission Control.
        if activeCount >= 4 {
            if overlayVisible || gestureTriggeredInCurrentTouch {
                isTrackingMatchingPinch = true
            } else {
                let clearlyExpanding = (minSpread < 0.52 && avgSpread > minSpread * 1.18 && (avgSpread - minSpread) > 0.028)
                isTrackingMatchingPinch = !clearlyExpanding
            }
        }

        if gestureTriggeredInCurrentTouch {
            suppressSystemGestureUntil = max(suppressSystemGestureUntil, now + 0.35)
            lock.unlock()
            return
        }

        if now - lastTriggerTime < 0.12 {
            lock.unlock()
            return
        }

        let clampedSens = Float(min(max(sens, 0.2), 1.0))
        // Aspect-corrected spread scale (~1.25x normalized spread)
        let shrinkThresholdRatio: Float = 0.74 + clampedSens * 0.15
        let fastShrinkRatio: Float = 0.80 + clampedSens * 0.12
        let minStartSpread: Float = (mode == .threeFingerPinch) ? 0.080 : 0.085
        let minShrinkDelta: Float = 0.013
        let isSteadyPinchIn = (
            maxSpread > minStartSpread
            && avgSpread < maxSpread * shrinkThresholdRatio
            && (maxSpread - avgSpread) > minShrinkDelta
        )
        let isFastPinchIn = (
            consecutiveShrinkFrames >= 2
            && maxSpread > minStartSpread
            && avgSpread < maxSpread * fastShrinkRatio
            && (maxSpread - avgSpread) > 0.011
        )
        let isPinchIn = isSteadyPinchIn || isFastPinchIn

        let expandThresholdRatio: Float = 1.30 - clampedSens * 0.17
        let fastExpandRatio: Float = 1.22 - clampedSens * 0.12
        let minExpandDelta: Float = (mode == .threeFingerPinch) ? 0.018 : 0.020
        let isSteadyPinchOut = (
            minSpread < 0.52
            && avgSpread > minSpread * expandThresholdRatio
            && (avgSpread - minSpread) > minExpandDelta
        )
        let isFastPinchOut = (
            consecutiveExpandFrames >= 2
            && minSpread < 0.52
            && avgSpread > minSpread * fastExpandRatio
            && (avgSpread - minSpread) > 0.016
        )
        let isPinchOut = isSteadyPinchOut || isFastPinchOut

        var callback: (() -> Void)?
        if isPinchOut && overlayVisible {
            gestureTriggeredInCurrentTouch = true
            isTrackingMatchingPinch = true
            lastTriggerTime = now
            suppressSystemGestureUntil = now + 0.45
            callback = _onPinchOut
        } else if isPinchIn && !overlayVisible {
            // Only trigger pinch-in when overlay is hidden; otherwise gathering 4 fingers before
            // spreading them out to exit Fullscreen would falsely consume the touch and block pinch-out!
            gestureTriggeredInCurrentTouch = true
            isTrackingMatchingPinch = true
            lastTriggerTime = now
            suppressSystemGestureUntil = now + 0.45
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
