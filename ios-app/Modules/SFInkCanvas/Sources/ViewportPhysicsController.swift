import UIKit
import CoreGraphics

/// Evaluates pan, pinch-zoom, and inertia spring physics inside the `CADisplayLink`
/// callback BEFORE `nextDrawable()`, guaranteeing zero UIScrollView/CA frame drift.
public final class ViewportPhysicsController {
    public var offset: CGPoint = CGPoint(x: 40, y: 40)
    private var invScale: CGFloat = 1.0
    public var scale: CGFloat = 1.0 {
        didSet { invScale = 1.0 / max(scale, 0.001) }
    }
    public let minScale: CGFloat = 0.35
    public let maxScale: CGFloat = 8.0

    /// A4 paged viewport bounds clamping (V16 §VI.1). Infinite canvas disables clamping.
    public var isPagedA4: Bool = true
    public var viewportSize: CGSize = .zero
    public var pageSize: CGSize = CGSize(width: 1190, height: 1684)
    /// Logical occlusion insets (e.g. Split-Dock Slidev panel) applied without resizing `CanvasMetalView.frame`.
    public private(set) var visibleContentInsets: UIEdgeInsets = .zero

    public var visibleViewportRect: CGRect {
        let fullW = max(0, viewportSize.width)
        let fullH = max(0, viewportSize.height)
        let left = max(0, visibleContentInsets.left)
        let top = max(0, visibleContentInsets.top)
        let right = max(0, visibleContentInsets.right)
        let bottom = max(0, visibleContentInsets.bottom)
        let w = max(1, fullW - left - right)
        let h = max(1, fullH - top - bottom)
        return CGRect(x: left, y: top, width: w, height: h)
    }

    public var visibleCenterScreen: CGPoint {
        let vis = visibleViewportRect
        return CGPoint(x: vis.midX, y: vis.midY)
    }

    public static let marginX: CGFloat = 48.0
    public static let topMargin: CGFloat = 76.0
    public static let bottomMargin: CGFloat = 68.0
    public static let rubberBandFactor: CGFloat = 0.22
    public static let maxOverscroll: CGFloat = 36.0

    private var velocity: CGPoint = .zero

    public init() {}

    /// Atomically updates `visibleContentInsets` while locking the world point at the visible center
    /// so the Metal camera shifts in the same frame with zero jump or stroke offset.
    @discardableResult
    public func updateVisibleContentInsets(_ rawInsets: UIEdgeInsets) -> Bool {
        let clean = UIEdgeInsets(
            top: rawInsets.top.isFinite ? max(0, rawInsets.top) : 0,
            left: rawInsets.left.isFinite ? max(0, rawInsets.left) : 0,
            bottom: rawInsets.bottom.isFinite ? max(0, rawInsets.bottom) : 0,
            right: rawInsets.right.isFinite ? max(0, rawInsets.right) : 0
        )
        guard clean != visibleContentInsets else { return false }
        if viewportSize.width > 0 && viewportSize.height > 0 {
            let oldCenter = visibleCenterScreen
            let anchorWorld = screenToWorld(oldCenter)
            visibleContentInsets = clean
            let newCenter = visibleCenterScreen
            offset = CGPoint(
                x: newCenter.x - anchorWorld.x * scale,
                y: newCenter.y - anchorWorld.y * scale
            )
            velocity = .zero
        } else {
            visibleContentInsets = clean
        }
        return true
    }

    public func fitPageWidth(viewportSize: CGSize, pageSize: CGSize = CGSize(width: 1190, height: 1684)) {
        guard viewportSize.width.isFinite, viewportSize.height.isFinite,
              viewportSize.width > 0, viewportSize.height > 0,
              pageSize.width.isFinite, pageSize.height.isFinite,
              pageSize.width > 0, pageSize.height > 0 else { return }
        self.viewportSize = viewportSize
        self.pageSize = pageSize
        let vis = visibleViewportRect
        let availW = max(120, vis.width - Self.marginX * 2)
        let availH = max(120, vis.height - Self.topMargin - Self.bottomMargin)
        let fitW = availW / pageSize.width
        let fitH = availH / pageSize.height
        let chosen = vis.width >= vis.height ? min(fitW, fitH) : fitW
        let fitScale = max(minScale, min(maxScale, chosen))
        scale = fitScale
        offset = CGPoint(
            x: vis.minX + (vis.width - pageSize.width * fitScale) * 0.5,
            y: vis.width >= vis.height
                ? vis.minY + Self.topMargin + (availH - pageSize.height * fitScale) * 0.5
                : vis.minY + Self.topMargin
        )
        velocity = .zero
    }

    /// Legal pan offset interval in A4 paged mode, or `nil` in infinite canvas mode.
    public func offsetBounds(forScale targetScale: CGFloat? = nil) -> (minX: CGFloat, maxX: CGFloat, minY: CGFloat, maxY: CGFloat)? {
        guard isPagedA4, viewportSize.width > 0, viewportSize.height > 0, pageSize.width > 0, pageSize.height > 0 else {
            return nil
        }
        let s = targetScale ?? scale
        let vis = visibleViewportRect
        let contentW = pageSize.width * s
        let contentH = pageSize.height * s

        let minX: CGFloat
        let maxX: CGFloat
        if contentW + Self.marginX * 2 <= vis.width + 0.5 {
            let cx = vis.minX + (vis.width - contentW) * 0.5
            minX = cx
            maxX = cx
        } else {
            minX = vis.maxX - Self.marginX - contentW
            maxX = vis.minX + Self.marginX
        }

        let minY: CGFloat
        let maxY: CGFloat
        if contentH + Self.topMargin + Self.bottomMargin <= vis.height + 0.5 {
            let cy = vis.minY + Self.topMargin + (vis.height - Self.topMargin - Self.bottomMargin - contentH) * 0.5
            minY = cy
            maxY = cy
        } else {
            minY = vis.maxY - Self.bottomMargin - contentH
            maxY = vis.minY + Self.topMargin
        }
        return (minX, maxX, minY, maxY)
    }

    public func clampOffsetToBounds() {
        guard let b = offsetBounds() else { return }
        offset.x = max(b.minX, min(b.maxX, offset.x))
        offset.y = max(b.minY, min(b.maxY, offset.y))
    }

    public func screenToWorld(_ p: CGPoint) -> CGPoint {
        CGPoint(x: (p.x - offset.x) * invScale, y: (p.y - offset.y) * invScale)
    }

    public func worldToScreen(_ p: CGPoint) -> CGPoint {
        CGPoint(x: p.x * scale + offset.x, y: p.y * scale + offset.y)
    }

    public func pan(delta: CGPoint) {
        guard delta.x.isFinite, delta.y.isFinite else { return }
        if let b = offsetBounds() {
            offset.x = applyRubberBand(current: offset.x, delta: delta.x, minVal: b.minX, maxVal: b.maxX)
            offset.y = applyRubberBand(current: offset.y, delta: delta.y, minVal: b.minY, maxVal: b.maxY)
        } else {
            offset.x += delta.x
            offset.y += delta.y
        }
        velocity = .zero
    }

    private func applyRubberBand(current: CGFloat, delta: CGFloat, minVal: CGFloat, maxVal: CGFloat) -> CGFloat {
        let raw = current + delta
        if delta < 0 && raw < minVal {
            let applied = current < minVal
                ? delta * Self.rubberBandFactor
                : (minVal - current) + (raw - minVal) * Self.rubberBandFactor
            return max(minVal - Self.maxOverscroll, current + applied)
        }
        if delta > 0 && raw > maxVal {
            let applied = current > maxVal
                ? delta * Self.rubberBandFactor
                : (maxVal - current) + (raw - maxVal) * Self.rubberBandFactor
            return min(maxVal + Self.maxOverscroll, current + applied)
        }
        return raw
    }

    public func zoom(factor: CGFloat, anchorScreen: CGPoint) {
        guard factor.isFinite, factor > 0 else { return }
        _ = setScale(scale * factor, anchorScreen: anchorScreen)
    }

    /// Sets an exact target zoom scale around `anchorScreen`, preserving the world point
    /// under `anchorScreen` (clamped in A4 paged mode) and stopping inertia.
    @discardableResult
    public func setScale(_ targetScale: CGFloat, anchorScreen: CGPoint) -> Bool {
        guard targetScale.isFinite, targetScale > 0,
              anchorScreen.x.isFinite, anchorScreen.y.isFinite else { return false }
        let oldScale = scale
        guard oldScale.isFinite, oldScale > 0 else { return false }
        let newScale = max(minScale, min(maxScale, targetScale))
        guard newScale != oldScale else {
            clampOffsetToBounds()
            velocity = .zero
            return false
        }
        let ratio = newScale / oldScale
        offset.x = anchorScreen.x - (anchorScreen.x - offset.x) * ratio
        offset.y = anchorScreen.y - (anchorScreen.y - offset.y) * ratio
        scale = newScale
        clampOffsetToBounds()
        velocity = .zero
        return true
    }

    public func beginInertia(velocityPerSec: CGPoint) {
        velocity = velocityPerSec.x.isFinite && velocityPerSec.y.isFinite ? velocityPerSec : .zero
    }

    public func stopInertia() {
        velocity = .zero
    }

    /// Steps inertia decay and soft A4 spring-back for `dt` seconds. Returns `true` for every changed frame, including the final snap.
    public func step(dt: CFTimeInterval) -> Bool {
        guard dt.isFinite, dt > 0 else { return false }
        var moving = false
        let speed = hypot(velocity.x, velocity.y)
        if speed > 4.0 {
            offset.x += velocity.x * CGFloat(dt)
            offset.y += velocity.y * CGFloat(dt)
            let decay = pow(0.06, dt)
            velocity.x *= CGFloat(decay)
            velocity.y *= CGFloat(decay)
            moving = true
        } else {
            velocity = .zero
        }

        if let b = offsetBounds() {
            let targetX = max(b.minX, min(b.maxX, offset.x))
            let targetY = max(b.minY, min(b.maxY, offset.y))
            let alpha = CGFloat(1.0 - pow(0.0005, dt))
            let velDamp = CGFloat(pow(0.001, dt))

            if abs(offset.x - targetX) > 0.25 {
                if offset.x < b.minX && velocity.x < 0 || offset.x > b.maxX && velocity.x > 0 {
                    velocity.x *= velDamp
                }
                offset.x += (targetX - offset.x) * alpha
                moving = true
            } else if offset.x != targetX {
                offset.x = targetX
                moving = true
                velocity.x = 0
            }

            if abs(offset.y - targetY) > 0.25 {
                if offset.y < b.minY && velocity.y < 0 || offset.y > b.maxY && velocity.y > 0 {
                    velocity.y *= velDamp
                }
                offset.y += (targetY - offset.y) * alpha
                moving = true
            } else if offset.y != targetY {
                offset.y = targetY
                moving = true
                velocity.y = 0
            }
        }
        return moving
    }

    public func resetZoom(viewportSize: CGSize) {
        fitPageWidth(viewportSize: viewportSize, pageSize: pageSize)
    }
}
