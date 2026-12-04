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

// Global C-callback trampoline
private func multitouchFrameCallback(
    device: UnsafeMutableRawPointer?,
    data: UnsafeMutableRawPointer?,
    numFingers: Int32,
    timestamp: Double,
    frame: Int32
) -> Int32 {
    guard let data = data, numFingers > 0 else {
        TrackpadGestureManager.shared.processTouches([], timestamp: timestamp)
        return 0
    }
    let count = Int(numFingers)
    let touchPtr = data.bindMemory(to: MTTouch.self, capacity: count)
    var points: [(Float, Float)] = []
    points.reserveCapacity(count)
    for i in 0..<count {
        let t = touchPtr[i]
        // State 3 = touching/stationary, 4 = moving, 2 = starting
        if t.state >= 2 && t.state <= 5 {
            points.append((t.normalizedVector.position.x, t.normalizedVector.position.y))
        }
    }
    TrackpadGestureManager.shared.processTouches(points, timestamp: timestamp)
    return 0
}

final class TrackpadGestureManager {
    static let shared = TrackpadGestureManager()

    private let lock = NSLock()
    private var _gestureMode: TrackpadGestureMode = .fourOrFiveFingerPinch
    private var _sensitivity: Double = 0.72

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
            lock.unlock()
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

    var onPinchToggle: (() -> Void)?

    private var frameworkHandle: UnsafeMutableRawPointer?
    private var devices: [UnsafeMutableRawPointer] = []
    private var isRunning = false

    private var fnDeviceCreateList: MTDeviceCreateListFn?
    private var fnRegisterCallback: MTRegisterContactFrameCallbackFn?
    private var fnUnregisterCallback: MTUnregisterContactFrameCallbackFn?
    private var fnDeviceStart: MTDeviceStartFn?
    private var fnDeviceStop: MTDeviceStopFn?

    // Gesture state (protected by lock)
    private var maxSpread: Float = 0
    private var minSpread: Float = 999
    private var gestureTriggeredInCurrentTouch = false
    private var lastTriggerTime: TimeInterval = 0
    private var wakeObserver: NSObjectProtocol?

    private init() {
        loadFramework()
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.restart()
        }
    }

    deinit {
        stop()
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
    }

    func start() {
        guard !isRunning else { return }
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
        devices = startedDevices
        isRunning = !devices.isEmpty
    }

    func stop() {
        guard isRunning else { return }
        for dev in devices {
            fnUnregisterCallback?(dev, multitouchFrameCallback)
            fnDeviceStop?(dev)
        }
        devices.removeAll()
        isRunning = false
    }

    func restart() {
        stop()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.start()
        }
    }

    fileprivate func processTouches(_ points: [(Float, Float)], timestamp: Double) {
        lock.lock()
        defer { lock.unlock() }

        let mode = _gestureMode
        guard mode != .off else { return }

        if points.count < 2 {
            maxSpread = 0
            minSpread = 999
            gestureTriggeredInCurrentTouch = false
            return
        }

        let matchesFingerCount: Bool
        switch mode {
        case .off:
            matchesFingerCount = false
        case .threeFingerPinch:
            matchesFingerCount = (points.count == 3)
        case .fourOrFiveFingerPinch:
            matchesFingerCount = (points.count >= 4)
        case .fiveFingerPinch:
            matchesFingerCount = (points.count >= 5)
        }

        if !matchesFingerCount {
            if !gestureTriggeredInCurrentTouch {
                maxSpread = 0
                minSpread = 999
            }
            return
        }

        if gestureTriggeredInCurrentTouch {
            return
        }

        let now = ProcessInfo.processInfo.systemUptime
        if now - lastTriggerTime < 0.65 {
            return
        }

        // Compute centroid and average distance
        var cx: Float = 0
        var cy: Float = 0
        for p in points {
            cx += p.0
            cy += p.1
        }
        let n = Float(points.count)
        cx /= n
        cy /= n

        var totalDist: Float = 0
        for p in points {
            let dx = p.0 - cx
            let dy = p.1 - cy
            totalDist += sqrtf(dx * dx + dy * dy)
        }
        let avgSpread = totalDist / n

        if avgSpread > maxSpread {
            maxSpread = avgSpread
        }
        if avgSpread < minSpread {
            minSpread = avgSpread
        }

        // Higher sensitivity -> smaller pinch delta needed (ratio closer to 0.82)
        // Lower sensitivity -> larger pinch delta needed (ratio closer to 0.62)
        let clampedSens = Float(min(max(_sensitivity, 0.2), 1.0))
        let shrinkThresholdRatio: Float = 0.62 + clampedSens * 0.20
        let minStartSpread: Float = (mode == .threeFingerPinch) ? 0.095 : 0.11

        if maxSpread > minStartSpread && avgSpread < maxSpread * shrinkThresholdRatio {
            gestureTriggeredInCurrentTouch = true
            lastTriggerTime = now
            DispatchQueue.main.async { [weak self] in
                self?.onPinchToggle?()
            }
        }
    }
}
