import UIKit
import SFModel

/// Shared pure-UIKit renderer for all 11 `SFPaperStyle` templates, matching
/// `Compositor.metal` geometry so thumbnail previews, the notebook shelf, and
/// the handwriting scratchpad backdrop stay visually identical.
public final class SFPaperPatternView: UIView {
    public var style: SFPaperStyle = .blank {
        didSet {
            if style != oldValue { setNeedsDisplay() }
        }
    }

    public var theme: SFPaperTheme? {
        didSet {
            if theme != oldValue { setNeedsDisplay() }
        }
    }

    public var drawsBackgroundFill: Bool = true {
        didSet {
            if drawsBackgroundFill != oldValue { setNeedsDisplay() }
        }
    }

    public var cellStep: CGFloat = 12 {
        didSet {
            if abs(cellStep - oldValue) > 0.01 { setNeedsDisplay() }
        }
    }

    public var ruleOpacity: CGFloat = 1.0 {
        didSet {
            if abs(ruleOpacity - oldValue) > 0.001 { setNeedsDisplay() }
        }
    }

    public override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        contentMode = .redraw
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAppearancePreferenceChanged),
            name: .sfPaperFollowSystemDarkDidChange,
            object: nil
        )
    }

    @objc private func handleAppearancePreferenceChanged() {
        setNeedsDisplay()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    public override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.hasDifferentColorAppearance(comparedTo: traitCollection) == true {
            setNeedsDisplay()
        }
    }

    public override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext(),
              rect.width > 0, rect.height > 0 else { return }

        let isDark = traitCollection.userInterfaceStyle == .dark
        let (pageColor, ruleColor): (UIColor, UIColor) = {
            if let theme {
                let resolved = theme.resolvedColors(darkMode: isDark)
                let page = SFColorUtil.rgbaTuple(argb: resolved.page)
                let rule = SFColorUtil.rgbaTuple(argb: resolved.rule)
                return (
                    UIColor(red: CGFloat(page.0), green: CGFloat(page.1), blue: CGFloat(page.2), alpha: 1.0),
                    UIColor(red: CGFloat(rule.0), green: CGFloat(rule.1), blue: CGFloat(rule.2), alpha: CGFloat(rule.3) * ruleOpacity)
                )
            }
            if isDark {
                return (
                    UIColor(red: 0x1E / 255.0, green: 0x21 / 255.0, blue: 0x26 / 255.0, alpha: 1.0),
                    UIColor.white.withAlphaComponent(0.09 * ruleOpacity)
                )
            }
            return (
                SFDesignTokens.surfaceElevated.resolvedColor(with: traitCollection),
                SFDesignTokens.hairlineBorder.resolvedColor(with: traitCollection).withAlphaComponent(0.85 * ruleOpacity)
            )
        }()

        if drawsBackgroundFill {
            ctx.setFillColor(pageColor.cgColor)
            ctx.fill(rect)
        }

        let step = max(6, cellStep)
        let thin: CGFloat = max(0.55, step >= 20 ? 0.75 : 0.6)
        let thick: CGFloat = max(1.1, thin * 1.85)
        let w = bounds.width
        let h = bounds.height

        func strokeSegment(_ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat) {
            ctx.move(to: CGPoint(x: x1, y: y1))
            ctx.addLine(to: CGPoint(x: x2, y: y2))
        }

        switch style {
        case .blank:
            return

        case .lined:
            ctx.setStrokeColor(ruleColor.cgColor)
            ctx.setLineWidth(thin)
            var y = step
            while y < h {
                strokeSegment(0, y, w, y)
                y += step
            }
            ctx.strokePath()

        case .grid:
            ctx.setStrokeColor(ruleColor.cgColor)
            ctx.setLineWidth(thin)
            var x = step
            while x < w {
                strokeSegment(x, 0, x, h)
                x += step
            }
            var y = step
            while y < h {
                strokeSegment(0, y, w, y)
                y += step
            }
            ctx.strokePath()

        case .dot:
            ctx.setFillColor(ruleColor.cgColor)
            let radius: CGFloat = step >= 20 ? 1.45 : 0.95
            let start = step * 0.5
            var y = start
            while y < h {
                var x = start
                while x < w {
                    ctx.fillEllipse(in: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2))
                    x += step
                }
                y += step
            }

        case .cornell:
            ctx.setStrokeColor(ruleColor.withAlphaComponent(ruleColor.cgColor.alpha * 0.85).cgColor)
            ctx.setLineWidth(thin)
            var y = step
            while y < h {
                strokeSegment(0, y, w, y)
                y += step
            }
            ctx.strokePath()

            ctx.setStrokeColor(ruleColor.cgColor)
            ctx.setLineWidth(thick)
            strokeSegment(w * 0.28, 0, w * 0.28, h)
            strokeSegment(0, h * 0.80, w, h * 0.80)
            ctx.strokePath()

        case .engineering:
            let minor = max(4, step * 0.5)
            ctx.setStrokeColor(ruleColor.withAlphaComponent(ruleColor.cgColor.alpha * 0.55).cgColor)
            ctx.setLineWidth(thin * 0.75)
            var mx = minor
            while mx < w {
                strokeSegment(mx, 0, mx, h)
                mx += minor
            }
            var my = minor
            while my < h {
                strokeSegment(0, my, w, my)
                my += minor
            }
            ctx.strokePath()

            let major = minor * 5.0
            ctx.setStrokeColor(ruleColor.cgColor)
            ctx.setLineWidth(thick * 0.9)
            var jx = major
            while jx < w {
                strokeSegment(jx, 0, jx, h)
                jx += major
            }
            var jy = major
            while jy < h {
                strokeSegment(0, jy, w, jy)
                jy += major
            }
            ctx.strokePath()

        case .trigonometric:
            ctx.setStrokeColor(ruleColor.withAlphaComponent(ruleColor.cgColor.alpha * 0.8).cgColor)
            ctx.setLineWidth(thin)
            var x = step
            while x < w {
                strokeSegment(x, 0, x, h)
                x += step
            }
            var y = step
            while y < h {
                strokeSegment(0, y, w, y)
                y += step
            }
            ctx.strokePath()

            ctx.setStrokeColor(ruleColor.cgColor)
            ctx.setLineWidth(thick * 1.2)
            strokeSegment(w * 0.5, 0, w * 0.5, h)
            strokeSegment(0, h * 0.5, w, h * 0.5)
            ctx.strokePath()

        case .oblique:
            ctx.setStrokeColor(ruleColor.cgColor)
            ctx.setLineWidth(thin)
            var y = step
            while y < h {
                strokeSegment(0, y, w, y)
                y += step
            }
            var x = -h
            while x < w + h {
                strokeSegment(x, h, x + h, 0)
                x += step
            }
            ctx.strokePath()

        case .polar:
            let center = CGPoint(x: w * 0.5, y: h * 0.5)
            let maxR = hypot(w, h) * 0.65
            let ringStep = step * 1.25
            var r = ringStep
            var ringIndex = 1
            while r <= maxR {
                ctx.setStrokeColor(ruleColor.withAlphaComponent(ringIndex % 2 == 0 ? ruleColor.cgColor.alpha : ruleColor.cgColor.alpha * 0.72).cgColor)
                ctx.setLineWidth(ringIndex % 2 == 0 ? thick * 0.95 : thin)
                ctx.strokeEllipse(in: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
                r += ringStep
                ringIndex += 1
            }

            ctx.setStrokeColor(ruleColor.withAlphaComponent(ruleColor.cgColor.alpha * 0.75).cgColor)
            ctx.setLineWidth(thin)
            for k in 0..<6 {
                let ang = CGFloat(k) * (.pi / 6.0)
                let dx = cos(ang) * maxR
                let dy = sin(ang) * maxR
                strokeSegment(center.x - dx, center.y - dy, center.x + dx, center.y + dy)
            }
            ctx.strokePath()

        case .numberLines:
            let rowStep = step * 2.5
            let tickHalf = min(6, max(2.5, step * 0.25))
            var y = rowStep * 0.65
            while y < h {
                ctx.setStrokeColor(ruleColor.cgColor)
                ctx.setLineWidth(thick)
                strokeSegment(0, y, w, y)
                ctx.strokePath()

                ctx.setStrokeColor(ruleColor.withAlphaComponent(ruleColor.cgColor.alpha * 0.85).cgColor)
                ctx.setLineWidth(thin)
                var x = step
                while x < w {
                    strokeSegment(x, y - tickHalf, x, y + tickHalf)
                    x += step
                }
                ctx.strokePath()
                y += rowStep
            }

        case .threeColumns:
            ctx.setStrokeColor(ruleColor.withAlphaComponent(ruleColor.cgColor.alpha * 0.85).cgColor)
            ctx.setLineWidth(thin)
            var y = step
            while y < h {
                strokeSegment(0, y, w, y)
                y += step
            }
            ctx.strokePath()

            ctx.setStrokeColor(ruleColor.cgColor)
            ctx.setLineWidth(thick)
            strokeSegment(w * 0.10, 0, w * 0.10, h)
            strokeSegment(w * 0.55, 0, w * 0.55, h)
            ctx.strokePath()
        }
    }
}
