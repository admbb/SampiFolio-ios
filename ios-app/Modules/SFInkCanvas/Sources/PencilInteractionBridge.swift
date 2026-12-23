import UIKit

/// Bridges Apple Pencil 2 double-tap (`UIPencilInteraction`), optional Pencil Pro
/// squeeze (`#available(iOS 17.5, *)`), and M2/M4 hover (`UIHoverGestureRecognizer`).
public final class PencilInteractionBridge: NSObject, UIPencilInteractionDelegate {
    public var onDoubleTap: ((UIPencilPreferredAction) -> Void)?
    public var onSqueeze: (() -> Void)?
    public var onHover: ((CGPoint, CGFloat, Bool) -> Void)?

    public func attach(to view: UIView) {
        let interaction = UIPencilInteraction()
        interaction.delegate = self
        view.addInteraction(interaction)

        let hover = UIHoverGestureRecognizer(target: self, action: #selector(handleHover(_:)))
        view.addGestureRecognizer(hover)
    }

    public func pencilInteractionDidTap(_ interaction: UIPencilInteraction) {
        onDoubleTap?(UIPencilInteraction.preferredTapAction)
    }

    @available(iOS 17.5, *)
    public func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveTap tap: UIPencilInteraction.Tap) {
        onDoubleTap?(UIPencilInteraction.preferredTapAction)
    }

    @available(iOS 17.5, *)
    public func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveSqueeze squeeze: UIPencilInteraction.Squeeze) {
        if squeeze.phase == .ended { onSqueeze?() }
    }

    @objc private func handleHover(_ gesture: UIHoverGestureRecognizer) {
        guard let view = gesture.view else { return }
        let pt = gesture.location(in: view)
        var altitude: CGFloat = .pi * 0.5
        if #available(iOS 16.4, *) {
            altitude = gesture.altitudeAngle
        }
        switch gesture.state {
        case .began, .changed:
            onHover?(pt, altitude, true)
        default:
            onHover?(pt, altitude, false)
        }
    }
}
