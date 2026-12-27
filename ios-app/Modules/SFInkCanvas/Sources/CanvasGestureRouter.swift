import UIKit
import QuartzCore

/// Pure, testable decision rules for A4 page-edge horizontal swipes (V14 §20.3).
public enum A4SwipeDecision {
    public static let edgeTolerance: CGFloat = 12
    public static let axisRatio: CGFloat = 1.5
    public static let fastVelocityThreshold: CGFloat = 850
    public static let fastMinDistance: CGFloat = 36
    public static let dragMaxDuration: CFTimeInterval = 0.45
    public static let dragWidthFraction: CGFloat = 0.22
    public static let dragMinDistance: CGFloat = 72
    public static let dragMaxDistance: CGFloat = 160

    /// Returns `-1` for previous page (swipe right), `+1` for next page (swipe left), or `0` for no flip.
    public static func evaluate(
        translation: CGPoint,
        velocity: CGPoint,
        duration: CFTimeInterval,
        viewportWidth: CGFloat,
        leftPageEdgeVisibleAtStart: Bool,
        rightPageEdgeVisibleAtStart: Bool,
        canGoPrev: Bool,
        canGoNext: Bool
    ) -> Int {
        guard viewportWidth.isFinite, viewportWidth > 0, duration >= 0, duration.isFinite else { return 0 }
        let dx = translation.x
        let dy = translation.y
        guard dx.isFinite, dy.isFinite, velocity.x.isFinite, velocity.y.isFinite, dx != 0 else { return 0 }
        guard abs(dx) >= abs(dy) * axisRatio else { return 0 }
        // Reject reversal in final velocity.
        if dx > 0 && velocity.x < -120 { return 0 }
        if dx < 0 && velocity.x > 120 { return 0 }

        let sameDirSpeed = dx > 0 ? velocity.x : -velocity.x
        let absDx = abs(dx)
        let fastSwipe = sameDirSpeed >= fastVelocityThreshold && absDx >= fastMinDistance
        let dragThreshold = max(dragMinDistance, min(dragMaxDistance, viewportWidth * dragWidthFraction))
        let quickDrag = duration <= dragMaxDuration && absDx >= dragThreshold
        guard fastSwipe || quickDrag else { return 0 }

        if dx < 0 {
            return (rightPageEdgeVisibleAtStart && canGoNext) ? 1 : 0
        } else {
            return (leftPageEdgeVisibleAtStart && canGoPrev) ? -1 : 0
        }
    }
}

/// Strict Apple Pencil vs finger input separation + palm rejection + 1/2/3-finger gestures (V14 §20).
/// - In Pencil-only mode, a single finger pans the canvas, glides with inertia, or triggers A4 page-edge swipe.
/// - Joining a 2nd/3rd finger immediately cancels any active 1-finger drag and never resumes 1-finger pan on lift.
@MainActor
public final class CanvasGestureRouter: NSObject, UIGestureRecognizerDelegate {
    public weak var canvasView: UIView?
    public var singleFingerPanEnabled = true {
        didSet { if oldValue != singleFingerPanEnabled { refreshSinglePan() } }
    }
    var pencilContactActive = false {
        didSet { if oldValue != pencilContactActive { refreshSinglePan() } }
    }
    var isSuspended = false {
        didSet {
            guard oldValue != isSuspended else { return }
            refreshSinglePan()
            panGesture?.isEnabled = !isSuspended
            pinchGesture?.isEnabled = !isSuspended
            undoGesture?.isEnabled = !isSuspended
            redoGesture?.isEnabled = !isSuspended
        }
    }

    private func refreshSinglePan() {
        // Disable even a still-possible recognizer when Pencil arrives after a palm.
        let enabled = singleFingerPanEnabled && !pencilContactActive && !isSuspended
        if !enabled { cancelSingleFingerPan() }
        if singlePanGesture?.isEnabled != enabled { singlePanGesture?.isEnabled = enabled }
    }

    public var onPan: ((CGPoint) -> Void)?
    public var onPinch: ((CGFloat, CGPoint) -> Void)?
    public var onInertia: ((CGPoint) -> Void)?
    public var onSinglePanBegan: ((CGPoint) -> Void)?
    public var onSinglePanChanged: ((CGPoint) -> Void)?
    public var onSinglePanCancelled: (() -> Void)?
    /// Returns `true` if the gesture was consumed as an A4 page flip (suppressing inertia).
    public var onSinglePanEnded: ((CGPoint, CGPoint, CFTimeInterval) -> Bool)?
    public var onTwoFingerTapUndo: (() -> Void)?
    public var onThreeFingerTapRedo: (() -> Void)?

    private var singlePanGesture: UIPanGestureRecognizer?
    private var panGesture: UIPanGestureRecognizer?
    private var pinchGesture: UIPinchGestureRecognizer?
    private var undoGesture: UITapGestureRecognizer?
    private var redoGesture: UITapGestureRecognizer?
    private var lastSinglePoint: CGPoint = .zero
    private var singleStartTime: CFTimeInterval = 0
    private var singlePanAborted = false
    private var singlePanActive = false
    private var lastPanPoint: CGPoint = .zero
    private var lastPanTouchCount: Int = 0
    private var hasValidPanAnchor: Bool = false
    private var lastPinchScale: CGFloat = 1.0
    private var pinchStartScale: CGFloat = 1.0
    private var lastPinchTouchCount: Int = 0
    private var lastPinchChangeTime: CFTimeInterval = 0

    public func attach(to view: UIView) {
        if canvasView === view { return }
        cancelSingleFingerPan()
        if let previous = canvasView {
            for recognizer in [singlePanGesture, panGesture, pinchGesture, undoGesture, redoGesture] as [UIGestureRecognizer?] {
                if let recognizer { previous.removeGestureRecognizer(recognizer) }
            }
        }
        self.canvasView = view

        let singlePan = UIPanGestureRecognizer(target: self, action: #selector(handleSinglePan(_:)))
        singlePan.minimumNumberOfTouches = 1
        singlePan.maximumNumberOfTouches = 1
        singlePan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        singlePan.cancelsTouchesInView = false
        singlePan.delaysTouchesBegan = false
        singlePan.delegate = self
        singlePan.isEnabled = singleFingerPanEnabled && !pencilContactActive && !isSuspended

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.minimumNumberOfTouches = 2
        pan.maximumNumberOfTouches = 2
        pan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        pan.cancelsTouchesInView = false
        pan.delaysTouchesBegan = false
        pan.delegate = self

        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        pinch.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        pinch.cancelsTouchesInView = false
        pinch.delaysTouchesBegan = false
        pinch.delegate = self

        let undoTap = UITapGestureRecognizer(target: self, action: #selector(handleUndoTap))
        undoTap.numberOfTouchesRequired = 2
        undoTap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        undoTap.require(toFail: pan)
        undoTap.delegate = self

        let redoTap = UITapGestureRecognizer(target: self, action: #selector(handleRedoTap))
        redoTap.numberOfTouchesRequired = 3
        redoTap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        redoTap.require(toFail: pan)
        redoTap.delegate = self
        undoTap.require(toFail: pinch)
        undoTap.require(toFail: redoTap)
        redoTap.require(toFail: pinch)
        pan.isEnabled = !isSuspended
        pinch.isEnabled = !isSuspended
        undoTap.isEnabled = !isSuspended
        redoTap.isEnabled = !isSuspended
        self.undoGesture = undoTap
        self.redoGesture = redoTap

        self.singlePanGesture = singlePan
        self.panGesture = pan
        self.pinchGesture = pinch

        view.addGestureRecognizer(singlePan)
        view.addGestureRecognizer(pan)
        view.addGestureRecognizer(pinch)
        view.addGestureRecognizer(undoTap)
        view.addGestureRecognizer(redoTap)
    }

    public func cancelSingleFingerPan() {
        let wasActive = singlePanActive
        singlePanAborted = true
        singlePanActive = false
        if wasActive { onSinglePanCancelled?() }
    }

    public func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if gestureRecognizer === singlePanGesture {
            return singleFingerPanEnabled && !pencilContactActive && touch.type == .direct
        }
        return true
    }

    public func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        let isPanPinchPair =
            (gestureRecognizer === panGesture && otherGestureRecognizer === pinchGesture) ||
            (gestureRecognizer === pinchGesture && otherGestureRecognizer === panGesture)
        if isPanPinchPair { return true }
        // Allow 2-finger pan/pinch to observe and supersede an in-flight 1-finger pan cleanly.
        let isSingleAndMulti =
            (gestureRecognizer === singlePanGesture && (otherGestureRecognizer === panGesture || otherGestureRecognizer === pinchGesture)) ||
            ((gestureRecognizer === panGesture || gestureRecognizer === pinchGesture) && otherGestureRecognizer === singlePanGesture)
        return isSingleAndMulti
    }

    @objc private func handleSinglePan(_ gr: UIPanGestureRecognizer) {
        guard let view = gr.view else { return }
        switch gr.state {
        case .began:
            guard singleFingerPanEnabled, !pencilContactActive, gr.numberOfTouches == 1 else {
                singlePanAborted = true
                singlePanActive = false
                return
            }
            singlePanAborted = false
            singlePanActive = true
            let pt = gr.location(in: view)
            lastSinglePoint = pt
            singleStartTime = CACurrentMediaTime()
            onSinglePanBegan?(pt)
        case .changed:
            guard singleFingerPanEnabled, !singlePanAborted, singlePanActive, gr.numberOfTouches == 1 else {
                if gr.numberOfTouches > 1 {
                    cancelSingleFingerPan()
                }
                return
            }
            let curr = gr.location(in: view)
            onPan?(CGPoint(x: curr.x - lastSinglePoint.x, y: curr.y - lastSinglePoint.y))
            onSinglePanChanged?(gr.translation(in: view))
            lastSinglePoint = curr
        case .ended:
            let wasValid = singleFingerPanEnabled && !singlePanAborted && singlePanActive
            let duration = max(0, CACurrentMediaTime() - singleStartTime)
            singlePanActive = false
            singlePanAborted = false
            guard wasValid else { return }
            let translation = gr.translation(in: view)
            let velocity = gr.velocity(in: view)
            let consumed = onSinglePanEnded?(translation, velocity, duration) ?? false
            if !consumed {
                onInertia?(velocity)
            }
        case .cancelled, .failed:
            cancelSingleFingerPan()
        default:
            break
        }
    }

    @objc private func handlePan(_ gr: UIPanGestureRecognizer) {
        guard let view = gr.view else { return }
        switch gr.state {
        case .began:
            cancelSingleFingerPan()
            lastPanPoint = gr.location(in: view)
            lastPanTouchCount = gr.numberOfTouches
            hasValidPanAnchor = (gr.numberOfTouches == 2)
        case .changed:
            let curr = gr.location(in: view)
            guard gr.numberOfTouches == 2, hasValidPanAnchor, lastPanTouchCount == 2 else {
                lastPanPoint = curr
                lastPanTouchCount = gr.numberOfTouches
                hasValidPanAnchor = (gr.numberOfTouches == 2)
                return
            }
            onPan?(CGPoint(x: curr.x - lastPanPoint.x, y: curr.y - lastPanPoint.y))
            lastPanPoint = curr
        case .ended:
            let shouldApplyInertia =
                hasValidPanAnchor &&
                (CACurrentMediaTime() - lastPinchChangeTime) >= 0.25
            hasValidPanAnchor = false
            lastPanTouchCount = 0
            if shouldApplyInertia {
                onInertia?(gr.velocity(in: view))
            }
        case .cancelled, .failed:
            hasValidPanAnchor = false
            lastPanTouchCount = 0
        default:
            break
        }
    }

    @objc private func handlePinch(_ gr: UIPinchGestureRecognizer) {
        guard let view = gr.view else { return }
        switch gr.state {
        case .began:
            cancelSingleFingerPan()
            pinchStartScale = gr.scale
            lastPinchScale = gr.scale
            lastPinchTouchCount = gr.numberOfTouches
        case .changed:
            guard gr.numberOfTouches == 2, lastPinchTouchCount == 2 else {
                pinchStartScale = gr.scale
                lastPinchScale = gr.scale
                lastPinchTouchCount = gr.numberOfTouches
                return
            }
            guard gr.scale.isFinite, gr.scale > 0.001, lastPinchScale > 0.001 else {
                lastPinchScale = gr.scale
                return
            }
            let delta = gr.scale / lastPinchScale
            lastPinchScale = gr.scale
            guard delta.isFinite, delta > 0 else { return }
            if abs(delta - 1.0) > 0.002 || abs(gr.scale - pinchStartScale) > 0.03 {
                lastPinchChangeTime = CACurrentMediaTime()
            }
            // Use the pan anchor when pan+pinch are active so both callback orders stay mathematically exact.
            let panActive = panGesture.map {
                ($0.state == .began || $0.state == .changed) && hasValidPanAnchor
            } ?? false
            let anchor = panActive ? lastPanPoint : gr.location(in: view)
            onPinch?(delta, anchor)
        case .ended, .cancelled, .failed:
            lastPinchTouchCount = 0
            lastPinchScale = 1.0
            pinchStartScale = 1.0
        default:
            break
        }
    }

    @objc private func handleUndoTap() { onTwoFingerTapUndo?() }
    @objc private func handleRedoTap() { onThreeFingerTapRedo?() }
}
