import Foundation
import CoreGraphics

/// Evaluates pan, pinch-zoom, and inertia spring physics inside the `CADisplayLink`
/// callback BEFORE `nextDrawable()`, guaranteeing zero UIScrollView/CA frame drift.
public final class ViewportPhysicsController {
    public var offset: CGPoint = CGPoint(x: 40, y: 40)
    public var scale: CGFloat = 1.0
    public let minScale: CGFloat = 0.35
    public let maxScale: CGFloat = 8.0

    private var velocity: CGPoint = .zero
    private var lastViewportSize: CGSize = .zero

    public init() {}

    public func fitPageWidth(viewportSize: CGSize, pageSize: CGSize = CGSize(width: 1190, height: 1684)) {
        guard viewportSize.width > 0, viewportSize.height > 0 else { return }
        lastViewportSize = viewportSize
        let marginX: CGFloat = 48.0
        let topMargin: CGFloat = 76.0
        let bottomMargin: CGFloat = 68.0
        let availW = max(120, viewportSize.width - marginX * 2)
        let availH = max(120, viewportSize.height - topMargin - bottomMargin)
        let fitW = availW / pageSize.width
        let fitH = availH / pageSize.height
        // Match Android screenshot: fit full A4 page cleanly centered in landscape, or width-fit in narrow portrait.
        let chosen = viewportSize.width >= viewportSize.height ? min(fitW, fitH) : fitW
        let fitScale = max(minScale, min(maxScale, chosen))
        scale = fitScale
        offset = CGPoint(
            x: (viewportSize.width - pageSize.width * fitScale) * 0.5,
            y: viewportSize.width >= viewportSize.height
                ? topMargin + (availH - pageSize.height * fitScale) * 0.5
                : topMargin
        )
        velocity = .zero
    }

    public func screenToWorld(_ p: CGPoint) -> CGPoint {
        CGPoint(x: (p.x - offset.x) / max(scale, 0.001), y: (p.y - offset.y) / max(scale, 0.001))
    }

    public func worldToScreen(_ p: CGPoint) -> CGPoint {
        CGPoint(x: p.x * scale + offset.x, y: p.y * scale + offset.y)
    }

    public func pan(delta: CGPoint) {
        offset.x += delta.x
        offset.y += delta.y
        velocity = .zero
    }

    public func zoom(factor: CGFloat, anchorScreen: CGPoint) {
        guard factor.isFinite, factor > 0 else { return }
        _ = setScale(scale * factor, anchorScreen: anchorScreen)
    }

    /// Sets an exact target zoom scale around `anchorScreen`, preserving the world point
    /// under `anchorScreen` and stopping inertia. Returns `true` if `scale` changed.
    @discardableResult
    public func setScale(_ targetScale: CGFloat, anchorScreen: CGPoint) -> Bool {
        guard targetScale.isFinite, targetScale > 0 else { return false }
        let oldScale = scale
        guard oldScale.isFinite, oldScale > 0 else { return false }
        let newScale = max(minScale, min(maxScale, targetScale))
        guard newScale != oldScale else {
            velocity = .zero
            return false
        }
        let ratio = newScale / oldScale
        offset.x = anchorScreen.x - (anchorScreen.x - offset.x) * ratio
        offset.y = anchorScreen.y - (anchorScreen.y - offset.y) * ratio
        scale = newScale
        velocity = .zero
        return true
    }

    public func beginInertia(velocityPerSec: CGPoint) {
        velocity = velocityPerSec
    }

    public func stopInertia() {
        velocity = .zero
    }

    /// Steps inertia decay for `dt` seconds. Returns `true` if camera is still moving.
    public func step(dt: CFTimeInterval) -> Bool {
        let speed = hypot(velocity.x, velocity.y)
        guard speed > 4.0 else {
            velocity = .zero
            return false
        }
        offset.x += velocity.x * CGFloat(dt)
        offset.y += velocity.y * CGFloat(dt)
        let decay = pow(0.06, dt) // silky ProMotion exponential friction
        velocity.x *= CGFloat(decay)
        velocity.y *= CGFloat(decay)
        return true
    }

    public func resetZoom(viewportSize: CGSize) {
        fitPageWidth(viewportSize: viewportSize)
    }
}
