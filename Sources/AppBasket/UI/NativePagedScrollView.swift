import AppKit
import QuartzCore
import SwiftUI

/// High-performance, CoreAnimation-driven horizontal pager for macOS.
///
/// Why this beats SwiftUI `ScrollView(.horizontal)` + `.viewAligned` on macOS:
/// 1. **Zero SwiftUI re-renders during swipe**: translates `trackView.layer` directly via
///    `CATransform3DMakeTranslation` + `CASpringAnimation` on the Render Server (locked 120fps).
/// 2. **Temporary GPU rasterization (`shouldRasterize`)**: flattens visible pages into single
///    Retina GPU textures during the gesture & spring settle, eliminating 140+ per-frame alpha shadow passes.
/// 3. **Launchpad-grade sensitivity**: flips pages cleanly on a light swipe (≥12% width) or quick flick
///    (≥16pt & ≥160pt/s), instead of requiring >50% page projection like `NSScrollView`.
/// 4. **Never locks up**: directly tracks standard `scrollWheel(with:)` phases without `trackSwipeEvent`.
struct NativePagedContainer<PageContent: View>: NSViewRepresentable {
    let pageCount: Int
    let currentPage: Int
    let isInteractionEnabled: Bool
    let onPageChanged: (Int) -> Void
    @ViewBuilder let pageBuilder: (Int) -> PageContent

    func makeNSView(context: Context) -> NativePagedHostView<PageContent> {
        let view = NativePagedHostView<PageContent>()
        view.onPageChanged = onPageChanged
        view.update(
            pageCount: pageCount,
            currentPage: currentPage,
            isInteractionEnabled: isInteractionEnabled,
            pageBuilder: pageBuilder
        )
        return view
    }

    func updateNSView(_ nsView: NativePagedHostView<PageContent>, context: Context) {
        nsView.onPageChanged = onPageChanged
        nsView.update(
            pageCount: pageCount,
            currentPage: currentPage,
            isInteractionEnabled: isInteractionEnabled,
            pageBuilder: pageBuilder
        )
    }
}

final class NativePagedHostView<PageContent: View>: NSView {
    var onPageChanged: ((Int) -> Void)?

    private let trackView = NSView()
    private var hostingViews: [NSHostingView<PageContent>] = []
    private var currentPage: Int = 0
    private var isInteractionEnabled: Bool = true
    private var lastLayoutSize: NSSize = .zero

    // Gesture tracking state
    private var isTrackingHorizontal: Bool = false
    private var isAnimatingSpring: Bool = false
    private var dragOffset: CGFloat = 0
    private var smoothedVelocityX: CGFloat = 0
    private var lastEventTime: TimeInterval = 0
    private var lastDiscreteWheelTime: TimeInterval = 0
    private var springGeneration: Int = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true

        trackView.wantsLayer = true
        trackView.layer?.masksToBounds = false
        addSubview(trackView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(
        pageCount: Int,
        currentPage targetPage: Int,
        isInteractionEnabled: Bool,
        pageBuilder: (Int) -> PageContent
    ) {
        self.isInteractionEnabled = isInteractionEnabled
        let safeCount = max(0, pageCount)
        let clampedTarget = safeCount > 0 ? min(max(0, targetPage), safeCount - 1) : 0
        let countChanged = (hostingViews.count != safeCount)

        // Avoid invalidating rasterized NSHostingViews mid-swipe / mid-spring when only our own
        // page indicator callback triggered a SwiftUI body pass.
        if !countChanged && (isTrackingHorizontal || isAnimatingSpring) && clampedTarget == self.currentPage {
            return
        }

        // Reuse existing NSHostingViews in place so SwiftUI preserves view identity and state
        while hostingViews.count > safeCount {
            let removed = hostingViews.removeLast()
            removed.removeFromSuperview()
        }
        for idx in 0..<safeCount {
            let content = pageBuilder(idx)
            if idx < hostingViews.count {
                hostingViews[idx].rootView = content
            } else {
                let host = NSHostingView(rootView: content)
                host.wantsLayer = true
                trackView.addSubview(host)
                hostingViews.append(host)
            }
        }

        if countChanged {
            needsLayout = true
            layoutSubtreeIfNeeded()
        }

        // Handle programmatic page changes (page dots, arrow keys, drag-to-edge flips)
        if clampedTarget != self.currentPage && !isTrackingHorizontal {
            let pageW = bounds.width
            if pageW > 1 && lastLayoutSize.width > 1 {
                animateToPage(clampedTarget, releaseVelocityX: 0, notifyCallback: false)
            } else {
                self.currentPage = clampedTarget
                positionTrackForCurrentPage()
            }
        } else if countChanged && !isTrackingHorizontal {
            self.currentPage = clampedTarget
            positionTrackForCurrentPage()
        }
    }

    override func layout() {
        super.layout()
        let size = bounds.size
        guard size.width > 0, size.height > 0 else { return }

        let totalW = size.width * CGFloat(max(1, hostingViews.count))
        if lastLayoutSize != size || trackView.frame.size.width != totalW || trackView.frame.size.height != size.height {
            lastLayoutSize = size
            trackView.layer?.removeAnimation(forKey: "pageSpring")
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            trackView.layer?.transform = CATransform3DIdentity
            trackView.frame = NSRect(
                x: -CGFloat(currentPage) * size.width,
                y: 0,
                width: totalW,
                height: size.height
            )
            for (idx, host) in hostingViews.enumerated() {
                host.frame = NSRect(
                    x: CGFloat(idx) * size.width,
                    y: 0,
                    width: size.width,
                    height: size.height
                )
            }
            CATransaction.commit()
            setPagesRasterized(false)
        }
    }

    private func positionTrackForCurrentPage() {
        let w = bounds.width
        guard w > 0 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        trackView.layer?.removeAnimation(forKey: "pageSpring")
        trackView.layer?.transform = CATransform3DIdentity
        trackView.frame.origin.x = -CGFloat(currentPage) * w
        CATransaction.commit()
    }

    /// Temporarily rasterizes the current and adjacent pages into flat Retina GPU textures
    /// during active swipe + spring settle so 120Hz animation renders 2 flat quads instead of
    /// 140+ live alpha-channel drop shadows every frame.
    private func setPagesRasterized(_ rasterized: Bool) {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        for (idx, host) in hostingViews.enumerated() {
            guard let layer = host.layer else { continue }
            let shouldRaster = rasterized && abs(idx - currentPage) <= 1
            if layer.shouldRasterize != shouldRaster {
                layer.shouldRasterize = shouldRaster
                if shouldRaster {
                    layer.rasterizationScale = scale
                }
            }
        }
    }

    private func rubberBand(_ offset: CGFloat, limit: CGFloat) -> CGFloat {
        let absVal = abs(offset)
        let sign: CGFloat = offset >= 0 ? 1.0 : -1.0
        let c: CGFloat = 0.55
        return sign * (absVal * c * limit) / (limit + c * absVal)
    }

    override func scrollWheel(with event: NSEvent) {
        guard isInteractionEnabled, hostingViews.count > 1 else {
            super.scrollWheel(with: event)
            return
        }

        // Completely ignore post-lift momentum tail so a flick flips cleanly by 1 page and never double-skips
        if !event.momentumPhase.isEmpty {
            return
        }

        let pageW = bounds.width
        guard pageW > 1 else { return }

        // 1. Touchpad / Magic Mouse gesture begin
        if event.phase == .mayBegin || event.phase == .began {
            // If a spring animation is in flight, cleanly interrupt it and pick up from its visual position
            if isAnimatingSpring, let presentation = trackView.layer?.presentation() {
                let visualTx = presentation.transform.m41
                trackView.layer?.removeAnimation(forKey: "pageSpring")
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                trackView.layer?.transform = CATransform3DMakeTranslation(visualTx, 0, 0)
                CATransaction.commit()
                dragOffset = visualTx
                isAnimatingSpring = false
            } else {
                dragOffset = 0
            }
            // Pre-warm GPU page textures on finger contact so even the very first swipe frame has 0ms hitch
            setPagesRasterized(true)
            smoothedVelocityX = 0
            lastEventTime = ProcessInfo.processInfo.systemUptime
            isTrackingHorizontal = false
            return
        }

        // 2. Active finger drag (.changed): pure GPU transform at 120Hz, ZERO SwiftUI updates
        if event.phase == .changed {
            let dx = event.scrollingDeltaX
            let dy = event.scrollingDeltaY

            if !isTrackingHorizontal {
                // Generous horizontal angle lock so slightly diagonal casual swipes still register immediately
                if abs(dx) >= abs(dy) * 0.65 && abs(dx) > 0.2 {
                    isTrackingHorizontal = true
                    setPagesRasterized(true)
                } else {
                    super.scrollWheel(with: event)
                    return
                }
            }

            let now = ProcessInfo.processInfo.systemUptime
            let dt = max(0.004, min(0.05, now - lastEventTime))
            lastEventTime = now

            let scaledDx = dx * 1.15
            let instantVel = scaledDx / CGFloat(dt)
            smoothedVelocityX = smoothedVelocityX * 0.55 + instantVel * 0.45
            dragOffset += scaledDx

            let maxPage = hostingViews.count - 1
            var visualTx = dragOffset
            if (currentPage == 0 && visualTx > 0) || (currentPage >= maxPage && visualTx < 0) {
                visualTx = rubberBand(visualTx, limit: pageW * 0.22)
            } else {
                let clampLimit = pageW * 0.96
                visualTx = min(clampLimit, max(-clampLimit, visualTx))
            }

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            trackView.layer?.transform = CATransform3DMakeTranslation(visualTx, 0, 0)
            CATransaction.commit()
            return
        }

        // 3. Finger lift (.ended / .cancelled): sensitive Launchpad-style flip decision + native CASpringAnimation
        if event.phase == .ended || event.phase == .cancelled {
            guard isTrackingHorizontal else {
                if !isAnimatingSpring {
                    setPagesRasterized(false)
                }
                super.scrollWheel(with: event)
                return
            }
            isTrackingHorizontal = false

            let now = ProcessInfo.processInfo.systemUptime
            let pausedBeforeLift = (now - lastEventTime) > 0.11
            let releaseVel: CGFloat = pausedBeforeLift ? 0 : smoothedVelocityX
            let projectedOffset = dragOffset + releaseVel * 0.16

            // Hair-trigger sensitivity:
            // - Dragging >= 12% of page width flips immediately
            // - Or a quick casual flick (>= 16pt & >= 160pt/s) flips immediately
            let distanceThreshold = min(140, pageW * 0.12)
            let isQuickNextFlick = (dragOffset <= -16 && releaseVel <= -160)
            let isQuickPrevFlick = (dragOffset >= 16 && releaseVel >= 160)

            let maxPage = hostingViews.count - 1
            var targetPage = currentPage
            if event.phase == .ended {
                if (projectedOffset <= -distanceThreshold || isQuickNextFlick) && currentPage < maxPage {
                    targetPage = currentPage + 1
                } else if (projectedOffset >= distanceThreshold || isQuickPrevFlick) && currentPage > 0 {
                    targetPage = currentPage - 1
                }
            }

            animateToPage(targetPage, releaseVelocityX: releaseVel, notifyCallback: true)
            return
        }

        // 4. Discrete scroll-wheel mouse (non-trackpad, phase is empty)
        if event.phase.isEmpty && abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) && abs(event.scrollingDeltaX) > 1.5 {
            let now = ProcessInfo.processInfo.systemUptime
            guard now - lastDiscreteWheelTime >= 0.30 else { return }
            lastDiscreteWheelTime = now
            let delta = event.scrollingDeltaX < 0 ? 1 : -1
            let target = min(max(0, currentPage + delta), hostingViews.count - 1)
            if target != currentPage {
                animateToPage(target, releaseVelocityX: 0, notifyCallback: true)
            }
            return
        }

        super.scrollWheel(with: event)
    }

    private func animateToPage(_ targetPage: Int, releaseVelocityX: CGFloat, notifyCallback: Bool) {
        let pageW = bounds.width
        guard pageW > 1, let trackLayer = trackView.layer else {
            currentPage = targetPage
            dragOffset = 0
            if notifyCallback { onPageChanged?(targetPage) }
            return
        }

        let currentVisualTx: CGFloat = {
            if isAnimatingSpring, let pres = trackLayer.presentation() {
                return pres.transform.m41
            }
            return trackLayer.transform.m41
        }()
        let currentVisualOriginX = trackView.frame.origin.x + currentVisualTx
        let targetOriginX = -CGFloat(targetPage) * pageW
        let startDelta = currentVisualOriginX - targetOriginX

        let didChangePage = (targetPage != currentPage)
        currentPage = targetPage
        dragOffset = 0
        smoothedVelocityX = 0

        if didChangePage && notifyCallback {
            onPageChanged?(targetPage)
        }

        guard abs(startDelta) > 0.5 else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            trackLayer.removeAnimation(forKey: "pageSpring")
            trackLayer.transform = CATransform3DIdentity
            trackView.frame.origin.x = targetOriginX
            CATransaction.commit()
            isAnimatingSpring = false
            setPagesRasterized(false)
            return
        }

        setPagesRasterized(true)
        springGeneration &+= 1
        let gen = springGeneration
        isAnimatingSpring = true

        // Commit final frame origin immediately (so AppKit hit-testing is already accurate on targetPage)
        // and animate transform.translation.x from startDelta -> 0 on the CoreAnimation Render Server!
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        trackLayer.removeAnimation(forKey: "pageSpring")
        trackView.frame.origin.x = targetOriginX
        trackLayer.transform = CATransform3DIdentity
        CATransaction.commit()

        let spring = CASpringAnimation(keyPath: "transform.translation.x")
        spring.fromValue = startDelta
        spring.toValue = 0.0
        spring.mass = 1.0
        spring.stiffness = 380.0
        spring.damping = 38.0
        // Normalize initial velocity to CoreAnimation's unit distance convention:
        // (toValue - fromValue) == -startDelta, so positive initialVelocity moves toward target in both directions.
        let signedDistance = abs(startDelta) >= 80.0 ? -startDelta : (startDelta >= 0 ? -80.0 : 80.0)
        let normVel = releaseVelocityX / signedDistance
        spring.initialVelocity = min(12.0, max(-4.0, normVel))
        spring.duration = min(0.36, spring.settlingDuration)
        spring.isRemovedOnCompletion = true

        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            guard let self, self.springGeneration == gen else { return }
            self.isAnimatingSpring = false
            if !self.isTrackingHorizontal {
                self.setPagesRasterized(false)
            }
        }
        trackLayer.add(spring, forKey: "pageSpring")
        CATransaction.commit()
    }
}
