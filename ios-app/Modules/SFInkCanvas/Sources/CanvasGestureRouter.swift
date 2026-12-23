import UIKit

/// Strict Apple Pencil vs finger input separation + palm rejection + 2/3-finger gestures.
/// M9 fix: only 2-finger pan and pinch recognize simultaneously; 2/3-finger tap undo/redo
/// wait for pan to fail so quick pans do not misfire as undo/redo.
public final class CanvasGestureRouter: NSObject, UIGestureRecognizerDelegate {
    public weak var canvasView: UIView?
    public var onPan: ((CGPoint) -> Void)?
    public var onPinch: ((CGFloat, CGPoint) -> Void)?
    public var onInertia: ((CGPoint) -> Void)?
    public var onTwoFingerTapUndo: (() -> Void)?
    public var onThreeFingerTapRedo: (() -> Void)?

    private var panGesture: UIPanGestureRecognizer?
    private var pinchGesture: UIPinchGestureRecognizer?
    private var lastPanPoint: CGPoint = .zero
    private var lastPinchScale: CGFloat = 1.0

    public func attach(to view: UIView) {
        self.canvasView = view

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

        self.panGesture = pan
        self.pinchGesture = pinch

        view.addGestureRecognizer(pan)
        view.addGestureRecognizer(pinch)
        view.addGestureRecognizer(undoTap)
        view.addGestureRecognizer(redoTap)
    }

    public func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        let isPanPinchPair =
            (gestureRecognizer === panGesture && otherGestureRecognizer === pinchGesture) ||
            (gestureRecognizer === pinchGesture && otherGestureRecognizer === panGesture)
        return isPanPinchPair
    }

    @objc private func handlePan(_ gr: UIPanGestureRecognizer) {
        guard let view = gr.view else { return }
        switch gr.state {
        case .began:
            lastPanPoint = gr.location(in: view)
        case .changed:
            let curr = gr.location(in: view)
            onPan?(CGPoint(x: curr.x - lastPanPoint.x, y: curr.y - lastPanPoint.y))
            lastPanPoint = curr
        case .ended:
            onInertia?(gr.velocity(in: view))
        default:
            break
        }
    }

    @objc private func handlePinch(_ gr: UIPinchGestureRecognizer) {
        guard let view = gr.view else { return }
        switch gr.state {
        case .began:
            lastPinchScale = 1.0
        case .changed:
            let delta = gr.scale / max(lastPinchScale, 0.001)
            lastPinchScale = gr.scale
            onPinch?(delta, gr.location(in: view))
        default:
            break
        }
    }

    @objc private func handleUndoTap() { onTwoFingerTapUndo?() }
    @objc private func handleRedoTap() { onThreeFingerTapRedo?() }
}
