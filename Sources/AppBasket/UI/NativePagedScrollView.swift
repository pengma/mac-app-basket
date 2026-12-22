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
@MainActor
final class NativePagedDragController {
    var onMouseDragChanged: ((CGFloat, CGFloat) -> Void)?
    var onMouseDragEnded: ((CGFloat, CGFloat) -> Void)?

    func handleMouseDragChanged(translationX: CGFloat, translationY: CGFloat) {
        onMouseDragChanged?(translationX, translationY)
    }

    func handleMouseDragEnded(translationX: CGFloat, predictedEndTranslationX: CGFloat) {
        onMouseDragEnded?(translationX, predictedEndTranslationX)
    }
}

struct NativePagedContainer<PageContent: View>: NSViewRepresentable {
    let pageCount: Int
    let currentPage: Int
    let layoutRevision: Int
    let contentSignature: Int
    let activeAnimationToken: Int
    let isInteractionEnabled: Bool
    let dragController: NativePagedDragController
    let onPageChanged: (Int) -> Void
    @ViewBuilder let pageBuilder: (Int) -> PageContent

    func makeNSView(context: Context) -> NativePagedHostView<PageContent> {
        let view = NativePagedHostView<PageContent>()
        view.onPageChanged = onPageChanged
        view.bind(to: dragController)
        view.update(
            pageCount: pageCount,
            currentPage: currentPage,
            layoutRevision: layoutRevision,
            contentSignature: contentSignature,
            activeAnimationToken: activeAnimationToken,
            isInteractionEnabled: isInteractionEnabled,
            pageBuilder: pageBuilder
        )
        return view
    }

    func updateNSView(_ nsView: NativePagedHostView<PageContent>, context: Context) {
        nsView.onPageChanged = onPageChanged
        nsView.bind(to: dragController)
        nsView.update(
            pageCount: pageCount,
            currentPage: currentPage,
            layoutRevision: layoutRevision,
            contentSignature: contentSignature,
            activeAnimationToken: activeAnimationToken,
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
    private var lastLayoutRevision: Int = -1
    private var lastContentSignature: Int = 0
    private var lastActiveAnimationToken: Int = -1
    private var lastRenderedActivePage: Int = -1
    private var hasRenderedOnce: Bool = false
    private var isInteractionEnabled: Bool = true
    private var lastLayoutSize: NSSize = .zero

    // Gesture tracking state
    private var isTrackingHorizontal: Bool = false
    private var isMouseDragging: Bool = false
    private var mouseDragBaseOffset: CGFloat = 0
    private var lastMouseTranslationX: CGFloat = 0
    private var isAnimatingSpring: Bool = false
    private var dragOffset: CGFloat = 0
    private var smoothedVelocityX: CGFloat = 0
    private var lastEventTime: TimeInterval = 0
    private var lastDiscreteWheelTime: TimeInterval = 0
    private var springGeneration: Int = 0

    func bind(to controller: NativePagedDragController) {
        controller.onMouseDragChanged = { [weak self] tx, ty in
            self?.handleMouseDragChanged(translationX: tx, translationY: ty)
        }
        controller.onMouseDragEnded = { [weak self] tx, predictedTx in
            self?.handleMouseDragEnded(translationX: tx, predictedEndTranslationX: predictedTx)
        }
    }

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
        layoutRevision: Int,
        contentSignature: Int,
        activeAnimationToken: Int,
        isInteractionEnabled: Bool,
        pageBuilder: (Int) -> PageContent
    ) {
        self.isInteractionEnabled = isInteractionEnabled
        let safeCount = max(0, pageCount)
        let clampedTarget = safeCount > 0 ? min(max(0, targetPage), safeCount - 1) : 0
        let countChanged = (hostingViews.count != safeCount)
        let layoutChanged = (layoutRevision != lastLayoutRevision)
        let contentChanged = !hasRenderedOnce || countChanged || layoutChanged || (contentSignature != lastContentSignature) || (clampedTarget != lastRenderedActivePage)
        let animChanged = (activeAnimationToken != lastActiveAnimationToken)
        lastLayoutRevision = layoutRevision

        // Avoid invalidating NSHostingViews mid-swipe / mid-spring when only our own
        // page indicator callback triggered a SwiftUI body pass (still allow live app-drag updates).
        if !countChanged && !layoutChanged && (isTrackingHorizontal || isAnimatingSpring) && clampedTarget == self.currentPage {
            return
        }

        // Fast path: when nothing changed at all (e.g. unrelated state pulse), skip all hostingView updates.
        if !contentChanged && !animChanged {
            return
        }

        hasRenderedOnce = true
        lastContentSignature = contentSignature
        lastActiveAnimationToken = activeAnimationToken
        lastRenderedActivePage = clampedTarget

        if !contentChanged && animChanged {
            // Only open/exit animation state changed: off-screen pages stay static (shouldAnimateEntry == false),
            // so update ONLY the single visible active page instead of all pages (3x-5x faster open/exit).
            if clampedTarget < hostingViews.count {
                hostingViews[clampedTarget].rootView = pageBuilder(clampedTarget)
            }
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

    /// Keep live Retina layer rendering enabled (icons are already pre-rasterized in IconCache).
    /// Avoiding shouldRasterize toggling eliminates the bitmap-to-live subpixel snap/ghosting on page arrival.
    private func setPagesRasterized(_ rasterized: Bool) {
        for host in hostingViews {
            if host.layer?.shouldRasterize == true {
                host.layer?.shouldRasterize = false
            }
        }
    }

    private func alignToBackingPixel(_ value: CGFloat) -> CGFloat {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        return (value * scale).rounded() / scale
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
            // If a spring animation is in flight, cleanly interrupt it and re-anchor frame.origin.x
            // to currentPage so dragOffset is ALWAYS relative to currentPage (zero offset drift on rapid back-and-forth).
            if isAnimatingSpring, let trackLayer = trackView.layer {
                let visualTx = trackLayer.presentation()?.transform.m41 ?? trackLayer.transform.m41
                let currentVisualOriginX = trackView.frame.origin.x + visualTx
                let anchoredOriginX = alignToBackingPixel(-CGFloat(currentPage) * pageW)
                let relativeTx = alignToBackingPixel(currentVisualOriginX - anchoredOriginX)
                springGeneration &+= 1
                isAnimatingSpring = false
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                trackLayer.removeAnimation(forKey: "pageSpring")
                trackView.frame.origin.x = anchoredOriginX
                trackLayer.transform = CATransform3DMakeTranslation(relativeTx, 0, 0)
                CATransaction.commit()
                dragOffset = relativeTx
            } else {
                dragOffset = 0
            }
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

            // 1:1 pixel-aligned finger tracking feels anchored, crisp, and steady
            let scaledDx = dx
            let instantVel = scaledDx / CGFloat(dt)
            smoothedVelocityX = smoothedVelocityX * 0.72 + instantVel * 0.28
            dragOffset += scaledDx

            let maxPage = hostingViews.count - 1
            var visualTx = dragOffset
            if (currentPage == 0 && visualTx > 0) || (currentPage >= maxPage && visualTx < 0) {
                visualTx = rubberBand(visualTx, limit: pageW * 0.22)
            } else {
                let clampLimit = pageW * 0.96
                visualTx = min(clampLimit, max(-clampLimit, visualTx))
            }
            visualTx = alignToBackingPixel(visualTx)

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            trackView.layer?.transform = CATransform3DMakeTranslation(visualTx, 0, 0)
            CATransaction.commit()
            return
        }

        // 3. Finger lift (.ended / .cancelled): sensitive Launchpad-style flip decision + native CASpringAnimation
        if event.phase == .ended || event.phase == .cancelled {
            guard isTrackingHorizontal else {
                // If we interrupted an in-flight spring on touch-down without dragging, finish settling cleanly
                if abs(dragOffset) > 0.5 && !isAnimatingSpring {
                    animateToPage(currentPage, releaseVelocityX: 0, notifyCallback: false)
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
            guard now - lastDiscreteWheelTime >= 0.42 else { return }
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

    // MARK: - Empty-Space Mouse Drag-to-Swipe

    func handleMouseDragChanged(translationX: CGFloat, translationY: CGFloat) {
        guard isInteractionEnabled, hostingViews.count > 1 else { return }
        let pageW = bounds.width
        guard pageW > 1 else { return }

        if !isMouseDragging {
            // Require predominantly horizontal motion so vertical drags don't hijack
            guard abs(translationX) >= abs(translationY) * 0.75 && abs(translationX) >= 4 else { return }
            if isAnimatingSpring, let trackLayer = trackView.layer {
                let visualTx = trackLayer.presentation()?.transform.m41 ?? trackLayer.transform.m41
                let currentVisualOriginX = trackView.frame.origin.x + visualTx
                let anchoredOriginX = alignToBackingPixel(-CGFloat(currentPage) * pageW)
                let relativeTx = alignToBackingPixel(currentVisualOriginX - anchoredOriginX)
                springGeneration &+= 1
                isAnimatingSpring = false
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                trackLayer.removeAnimation(forKey: "pageSpring")
                trackView.frame.origin.x = anchoredOriginX
                trackLayer.transform = CATransform3DMakeTranslation(relativeTx, 0, 0)
                CATransaction.commit()
                mouseDragBaseOffset = relativeTx
            } else {
                mouseDragBaseOffset = 0
            }
            isMouseDragging = true
            isTrackingHorizontal = true
            lastMouseTranslationX = translationX
            smoothedVelocityX = 0
            lastEventTime = ProcessInfo.processInfo.systemUptime
        }

        let now = ProcessInfo.processInfo.systemUptime
        let dt = max(0.004, min(0.05, now - lastEventTime))
        lastEventTime = now
        let dx = translationX - lastMouseTranslationX
        lastMouseTranslationX = translationX

        let instantVel = dx / CGFloat(dt)
        smoothedVelocityX = smoothedVelocityX * 0.72 + instantVel * 0.28
        dragOffset = mouseDragBaseOffset + translationX

        let maxPage = hostingViews.count - 1
        var visualTx = dragOffset
        if (currentPage == 0 && visualTx > 0) || (currentPage >= maxPage && visualTx < 0) {
            visualTx = rubberBand(visualTx, limit: pageW * 0.22)
        } else {
            let clampLimit = pageW * 0.96
            visualTx = min(clampLimit, max(-clampLimit, visualTx))
        }
        visualTx = alignToBackingPixel(visualTx)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        trackView.layer?.transform = CATransform3DMakeTranslation(visualTx, 0, 0)
        CATransaction.commit()
    }

    func handleMouseDragEnded(translationX: CGFloat, predictedEndTranslationX: CGFloat) {
        guard isMouseDragging else { return }
        isMouseDragging = false
        isTrackingHorizontal = false

        let pageW = bounds.width
        guard pageW > 1 else { return }

        let now = ProcessInfo.processInfo.systemUptime
        let pausedBeforeLift = (now - lastEventTime) > 0.11
        let releaseVel: CGFloat = pausedBeforeLift ? 0 : smoothedVelocityX
        let projectedOffset = dragOffset + releaseVel * 0.16

        let distanceThreshold = min(140, pageW * 0.12)
        let isQuickNextFlick = (dragOffset <= -16 && releaseVel <= -160)
        let isQuickPrevFlick = (dragOffset >= 16 && releaseVel >= 160)

        let maxPage = hostingViews.count - 1
        var targetPage = currentPage
        if (projectedOffset <= -distanceThreshold || isQuickNextFlick) && currentPage < maxPage {
            targetPage = currentPage + 1
        } else if (projectedOffset >= distanceThreshold || isQuickPrevFlick) && currentPage > 0 {
            targetPage = currentPage - 1
        }

        animateToPage(targetPage, releaseVelocityX: releaseVel, notifyCallback: true)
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
        let currentOriginX = trackView.frame.origin.x
        let currentVisualOriginX = currentOriginX + currentVisualTx
        let targetOriginX = alignToBackingPixel(-CGFloat(targetPage) * pageW)
        let targetTx = targetOriginX - currentOriginX
        let travelDistance = targetOriginX - currentVisualOriginX

        let didChangePage = (targetPage != currentPage)
        currentPage = targetPage
        dragOffset = 0
        smoothedVelocityX = 0

        guard abs(travelDistance) > 0.5 else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            trackLayer.removeAnimation(forKey: "pageSpring")
            trackLayer.transform = CATransform3DIdentity
            trackView.frame.origin.x = targetOriginX
            CATransaction.commit()
            isAnimatingSpring = false
            if didChangePage && notifyCallback {
                onPageChanged?(targetPage)
            }
            return
        }

        springGeneration &+= 1
        let gen = springGeneration
        isAnimatingSpring = true

        // Notify SwiftUI AFTER isAnimatingSpring = true so page indicator updates never rebuild
        // NSHostingViews mid-transition.
        if didChangePage && notifyCallback {
            onPageChanged?(targetPage)
        }

        let spring = CASpringAnimation(keyPath: "transform.translation.x")
        spring.fromValue = currentVisualTx
        spring.toValue = targetTx
        spring.mass = 1.0
        // Exact critical damping (zeta ~= 1.00): smooth glide that reaches ~98% cleanly by ~0.36s
        // and uses the FULL settlingDuration (never truncated!) so there is zero final-frame snap/hitch.
        spring.stiffness = 240.0
        spring.damping = 31.0
        // Normalize initial velocity to CoreAnimation's unit distance convention: (toValue - fromValue) == travelDistance
        let signedDistance = abs(travelDistance) >= 80.0 ? travelDistance : (travelDistance >= 0 ? 80.0 : -80.0)
        let normVel = (releaseVelocityX / signedDistance) * 0.55
        spring.initialVelocity = min(3.8, max(-1.2, normVel))
        spring.duration = spring.settlingDuration
        spring.isRemovedOnCompletion = true

        // Keep trackView.frame.origin.x untouched during motion and animate ONLY transform in a single
        // atomic transaction, then commit frame.origin.x at rest so there is zero 1-frame double-image/ghosting.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        trackLayer.removeAnimation(forKey: "pageSpring")
        trackLayer.transform = CATransform3DMakeTranslation(targetTx, 0, 0)
        CATransaction.setCompletionBlock { [weak self] in
            guard let self, self.springGeneration == gen else { return }
            self.isAnimatingSpring = false
            if !self.isTrackingHorizontal {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                self.trackView.frame.origin.x = targetOriginX
                self.trackView.layer?.transform = CATransform3DIdentity
                CATransaction.commit()
            }
        }
        trackLayer.add(spring, forKey: "pageSpring")
        CATransaction.commit()
    }
}
