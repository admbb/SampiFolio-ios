import UIKit
import SFModel

/// Port of Android `EqualsAlignGuide.kt`.
/// Detects two stacked short horizontal dashes written within 800 ms as an equals sign (`=`)
/// and displays a dashed vertical cyan guide for 6 seconds with a hover crosshair.
public final class EqualsAlignGuideView: UIView {
    private struct Dash {
        let cx: CGFloat
        let cy: CGFloat
        let width: CGFloat
        let time: CFTimeInterval
    }

    public var isEnabled: Bool = true
    public var isDarkTheme: Bool = false { didSet { setNeedsDisplay() } }

    private var lastDash: Dash?
    private var anchorWorldX: CGFloat = .nan
    private var anchorWorldY: CGFloat = .nan
    private var anchorTime: CFTimeInterval = 0
    private var hoverWorldY: CGFloat = .nan
    private var currentTransform: ((CGPoint) -> CGPoint) = { $0 }

    private static let guideDuration: CFTimeInterval = 6.0

    public override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = false
        isOpaque = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    public private(set) var alignmentCount = 0
    public var activeAlignmentPoint: CGPoint? {
        guard isAlive(now: CACurrentMediaTime()) else { return nil }
        return currentTransform(CGPoint(x: anchorWorldX, y: anchorWorldY + 14))
    }
    public func reset() {
        lastDash = nil
        anchorWorldX = .nan
        anchorWorldY = .nan
        hoverWorldY = .nan
        setNeedsDisplay()
    }

    public func updateViewport(worldToScreen: @escaping (CGPoint) -> CGPoint, scale _: CGFloat) {
        currentTransform = worldToScreen
        viewportDidChange()
    }

    func viewportDidChange() {
        if anchorWorldX.isFinite {
            setNeedsDisplay()
        }
    }

    /// Call with the raw world-space start/end and Y span of a committed pen/pencil stroke.
    public func observeCommittedStroke(tool: SFToolType, start: CGPoint, end: CGPoint, minY: CGFloat, maxY: CGFloat) {
        guard isEnabled, tool == .pen || tool == .pencil else { return }
        let now = CACurrentMediaTime()
        let w = abs(start.x - end.x)
        let dy = abs(start.y - end.y)
        let cx = (start.x + end.x) * 0.5
        let cy = (start.y + end.y) * 0.5
        let ySpan = maxY - minY
        let isShortDash = (14.0...82.0).contains(w) && dy <= w * 0.28 && ySpan <= w / 2.1

        let prev = lastDash
        lastDash = nil
        if isShortDash {
            lastDash = Dash(cx: cx, cy: cy, width: w, time: now)
            if let prev = prev, (0.0...0.85).contains(now - prev.time),
               min(w, prev.width) >= max(w, prev.width) * 0.55 {
                let mean = (w + prev.width) * 0.5
                let gap = abs(cy - prev.cy)
                if abs(cx - prev.cx) <= mean * 0.35 && gap > mean * 0.14 && gap < mean * 0.90 {
                    let eqX = (cx + prev.cx) * 0.5
                    let eqY = (cy + prev.cy) * 0.5
                    let follow = isAlive(now: now) && abs(eqX - anchorWorldX) <= 28 && eqY > anchorWorldY
                    if follow { alignmentCount &+= 1 }
                    if !follow {
                        anchorWorldX = eqX
                    }
                    anchorWorldY = eqY
                    anchorTime = now
                    lastDash = nil
                    hoverWorldY = .nan
                    setNeedsDisplay()
                    return
                }
            }
        }

        if anchorWorldX.isFinite && (abs(cx - anchorWorldX) > 190 || cy < anchorWorldY - 40) {
            anchorWorldX = .nan
            hoverWorldY = .nan
            setNeedsDisplay()
        }
    }

    public func updateHover(worldPoint: CGPoint, visible: Bool) {
        let now = CACurrentMediaTime()
        if visible && isAlive(now: now) && abs(worldPoint.x - anchorWorldX) <= 26 && worldPoint.y > anchorWorldY {
            hoverWorldY = worldPoint.y
            setNeedsDisplay()
        } else if hoverWorldY.isFinite {
            hoverWorldY = .nan
            setNeedsDisplay()
        }
    }

    private func isAlive(now: CFTimeInterval) -> Bool {
        anchorWorldX.isFinite && (now - anchorTime) < Self.guideDuration
    }

    /// Reuse the canvas display link. A stationary guide only needs redraws
    /// in its final fade interval, and one clear when the deadline passes.
    func updateFade(at now: CFTimeInterval) -> Bool {
        guard anchorWorldX.isFinite else { return false }
        let remaining = Self.guideDuration - (now - anchorTime)
        if remaining <= 0 {
            anchorWorldX = .nan
            hoverWorldY = .nan
            setNeedsDisplay()
            return false
        }
        if remaining < 0.55 { setNeedsDisplay() }
        return true
    }

    public override func draw(_ rect: CGRect) {
        let now = CACurrentMediaTime()
        guard isAlive(now: now), let ctx = UIGraphicsGetCurrentContext() else { return }
        let remaining = Self.guideDuration - (now - anchorTime)
        let fade = CGFloat(min(1.0, max(0.0, remaining / 0.55)))
        let baseAlpha: CGFloat = hoverWorldY.isFinite ? 0.72 : 0.42
        let strokeColor = (isDarkTheme
            ? UIColor(red: 0.40, green: 0.91, blue: 0.98, alpha: baseAlpha * fade)
            : UIColor(red: 0.02, green: 0.71, blue: 0.83, alpha: baseAlpha * fade))

        let topScreen = currentTransform(CGPoint(x: anchorWorldX, y: anchorWorldY + 14))
        let botScreen = currentTransform(CGPoint(x: anchorWorldX, y: anchorWorldY + 210))

        ctx.saveGState()
        ctx.setStrokeColor(strokeColor.cgColor)
        ctx.setLineWidth(1.6)
        ctx.setLineDash(phase: 0, lengths: [6, 6])
        ctx.move(to: topScreen)
        ctx.addLine(to: botScreen)
        ctx.strokePath()

        if hoverWorldY.isFinite {
            let hp = currentTransform(CGPoint(x: anchorWorldX, y: hoverWorldY))
            ctx.setLineDash(phase: 0, lengths: [])
            ctx.move(to: CGPoint(x: hp.x - 10, y: hp.y))
            ctx.addLine(to: CGPoint(x: hp.x + 10, y: hp.y))
            ctx.move(to: CGPoint(x: hp.x, y: hp.y - 10))
            ctx.addLine(to: CGPoint(x: hp.x, y: hp.y + 10))
            ctx.strokePath()
        }
        ctx.restoreGState()
    }
}
