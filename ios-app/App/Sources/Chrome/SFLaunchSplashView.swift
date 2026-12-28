import AVFoundation
import UIKit

enum SFLaunchAnimationTheme: String, CaseIterable {
    case followIcon, obsidian, gold, archival

    var title: String {
        switch self {
        case .followIcon: return "跟随应用图标"
        case .obsidian: return SFAppIconOption.primary.displayName
        case .gold: return SFAppIconOption.gold.displayName
        case .archival: return SFAppIconOption.archival.displayName
        }
    }
}

enum SFLaunchSymbolVariant: String, CaseIterable {
    case sampi900, archaic
    var title: String { self == .sampi900 ? "数学体 Ϡʹ" : "古碑体 Ͳ" }
}

enum SFLaunchAnimationPreferences {
    private static let enabled = "sf.launch.enabled"
    private static let themeKey = "sf.launch.theme"
    private static let variantKey = "sf.launch.symbolVariant"
    private static let guides = "sf.launch.showGuides"
    private static let sound = "sf.launch.soundEnabled"

    static func isEnabled(defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: enabled) as? Bool ?? true
    }

    static func theme(defaults: UserDefaults = .standard) -> SFLaunchAnimationTheme {
        SFLaunchAnimationTheme(rawValue: defaults.string(forKey: themeKey) ?? "") ?? .followIcon
    }

    static func symbolVariant(defaults: UserDefaults = .standard) -> SFLaunchSymbolVariant {
        SFLaunchSymbolVariant(rawValue: defaults.string(forKey: variantKey) ?? "") ?? .sampi900
    }

    static func showGuides(defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: guides) as? Bool ?? true
    }

    static func soundEnabled(defaults: UserDefaults = .standard) -> Bool { defaults.bool(forKey: sound) }

    static func setEnabled(_ value: Bool, defaults: UserDefaults = .standard) { defaults.set(value, forKey: enabled) }
    static func setTheme(_ value: SFLaunchAnimationTheme, defaults: UserDefaults = .standard) {
        defaults.set(value.rawValue, forKey: themeKey)
    }
    static func setSymbolVariant(_ value: SFLaunchSymbolVariant, defaults: UserDefaults = .standard) {
        defaults.set(value.rawValue, forKey: variantKey)
    }
    static func setShowGuides(_ value: Bool, defaults: UserDefaults = .standard) { defaults.set(value, forKey: guides) }
    static func setSoundEnabled(_ value: Bool, defaults: UserDefaults = .standard) { defaults.set(value, forKey: sound) }

    enum Palette { case obsidian, gold, archival }

    static func resolvePalette(alternateIconName: String?, userInterfaceStyle: UIUserInterfaceStyle,
                               defaults: UserDefaults = .standard) -> Palette {
        switch theme(defaults: defaults) {
        case .obsidian: return .obsidian
        case .gold: return .gold
        case .archival: return .archival
        case .followIcon:
            if alternateIconName == SFAppIconOption.gold.rawValue { return .gold }
            if alternateIconName == SFAppIconOption.archival.rawValue { return .archival }
            return userInterfaceStyle == .dark ? .obsidian : .archival
        }
    }
}

private func rgb(_ hex: Int, _ alpha: CGFloat = 1) -> UIColor {
    UIColor(red: CGFloat(hex >> 16) / 255, green: CGFloat(hex >> 8 & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: alpha)
}

private struct Colors {
    let backdrop: [UIColor]
    let aura: UIColor
    let gradient: [UIColor]
    var ink: UIColor { gradient[1] }
    let crest, accent, light, sheet, top, bottom, border, glint, shadow, word, dot: UIColor

    static func make(_ palette: SFLaunchAnimationPreferences.Palette) -> Colors {
        switch palette {
        case .gold:
            return Colors(backdrop: [rgb(0x1D1B18), rgb(0x111113), rgb(0x09090B)], aura: rgb(0xD4AF6A, 0.16),
                          gradient: [rgb(0xFFF8E4), rgb(0xF1DA9F), rgb(0xC9A461), rgb(0x9F7A38)],
                          crest: rgb(0xFFFCF2, 0.72), accent: rgb(0xC9A461), light: rgb(0xFFF2CC),
                          sheet: rgb(0x1C1915, 0.74), top: rgb(0x26221C, 0.90), bottom: rgb(0x141312, 0.94),
                          border: rgb(0xC9A461, 0.26), glint: rgb(0xFFF5D6), shadow: rgb(0, 0.56),
                          word: rgb(0xF4EFE4), dot: rgb(0xF1DA9F, 0.11))
        case .archival:
            return Colors(backdrop: [rgb(0xFFFDF9), rgb(0xFAF9F6), rgb(0xEFECE4)], aura: rgb(0xFFFDF8, 0.85),
                          gradient: [rgb(0x282B32), rgb(0x17191D), rgb(0x0B0C0E), rgb(0x0B0C0E)],
                          crest: rgb(0x769CFF, 0.38), accent: rgb(0x3B6EF5), light: rgb(0x6F9BFF),
                          sheet: rgb(0xF6F4EE, 0.86), top: rgb(0xFFFFFF, 0.96), bottom: rgb(0xF5F3ED, 0.95),
                          border: rgb(0x17191D, 0.10), glint: .white, shadow: rgb(0x17191D, 0.11),
                          word: rgb(0x17191D), dot: rgb(0x17191D, 0.115))
        case .obsidian:
            return Colors(backdrop: [rgb(0x191C26), rgb(0x111214), rgb(0x090B0F)], aura: rgb(0x4F7DF3, 0.17),
                          gradient: [.white, rgb(0xF5F3EE), rgb(0xEAE6DC), rgb(0xDDD8CC)],
                          crest: rgb(0x9BBBFF, 0.55), accent: rgb(0x4F7DF3), light: rgb(0x8CB0FF),
                          sheet: rgb(0x181B24, 0.72), top: rgb(0x202430, 0.88), bottom: rgb(0x13151C, 0.93),
                          border: rgb(0xF5F3EE, 0.15), glint: rgb(0xB9D0FF), shadow: rgb(0, 0.52),
                          word: rgb(0xF5F3EE), dot: rgb(0xF5F3EE, 0.105))
        }
    }
}

private func norm(_ t: CGFloat, _ start: CGFloat, _ end: CGFloat) -> CGFloat {
    min(1, max(0, (t - start) / (end - start)))
}

private func mix(_ a: CGFloat, _ b: CGFloat, _ p: CGFloat) -> CGFloat { a + (b - a) * p }

private enum Ease {
    case anchor, unfold, title, zoom, keraia

    func value(_ t: CGFloat, _ start: CGFloat, _ end: CGFloat) -> CGFloat {
        let x = norm(t, start, end)
        guard x > 0 && x < 1 else { return x }
        let controls: (CGFloat, CGFloat, CGFloat, CGFloat)
        switch self {
        case .anchor: controls = (0.25, 0.1, 0.25, 1)
        case .unfold: controls = (0.16, 1, 0.30, 1)
        case .title: controls = (0, 0, 0.58, 1)
        case .zoom: controls = (0.40, 0, 0.20, 1)
        case .keraia: controls = (0.22, 1.24, 0.36, 1)
        }
        func cubic(_ u: CGFloat, _ a: CGFloat, _ b: CGFloat) -> CGFloat {
            let v = 1 - u
            return 3 * u * v * (v * a + u * b) + u * u * u
        }
        var lo: CGFloat = 0, hi: CGFloat = 1
        for _ in 0..<18 {
            let mid = (lo + hi) / 2
            if cubic(mid, controls.0, controls.2) < x { lo = mid } else { hi = mid }
        }
        return cubic((lo + hi) / 2, controls.1, controls.3)
    }
}

private func launchPoint(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

private extension CGContext {
    func saved(_ draw: () -> Void) {
        saveGState()
        draw()
        restoreGState()
    }

    func linear(_ colors: [UIColor], _ stops: [CGFloat], _ from: CGPoint, _ to: CGPoint) {
        guard let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                 colors: colors.map(\.cgColor) as CFArray, locations: stops) else { return }
        drawLinearGradient(g, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }

    func glow(_ center: CGPoint, _ radius: CGFloat, _ color: UIColor, middle: UIColor? = nil, stop: CGFloat = 0.45) {
        let colors = [color, middle ?? color.withAlphaComponent(color.cgColor.alpha * 0.55), color.withAlphaComponent(0)]
        guard let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                 colors: colors.map(\.cgColor) as CFArray, locations: [0, stop, 1]) else { return }
        drawRadialGradient(g, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [])
    }
}

// Cache the full-window gradient independently of the animated ink.
private final class Backdrop: UIView {
    var colors: Colors?
    override func draw(_ rect: CGRect) {
        guard let p = colors, let g = UIGraphicsGetCurrentContext() else { return }
        g.linear(p.backdrop, [0, 0.55, 1], .zero, launchPoint(bounds.width * 0.85, bounds.height))
        g.glow(launchPoint(bounds.midX, bounds.height * 0.44), max(bounds.width, bounds.height) * 0.52,
               p.aura, middle: p.aura.withAlphaComponent(p.aura.cgColor.alpha * 0.25), stop: 0.55)
    }
}

final class SFLaunchSplashView: UIView {
    static let interactionUnlockMs: Double = 700
    static let reduceMotionInteractionUnlockMs: Double = 180

    @MainActor private final class DisplayLinkProxy: NSObject {
        weak var target: SFLaunchSplashView?
        @objc func tick(_ link: CADisplayLink) {
            guard let target else { link.invalidate(); return }
            target.render(at: (CACurrentMediaTime() - target.start) * 1000)
        }
    }

    private var displayLink: CADisplayLink?
    var displayLinkIsActive: Bool { displayLink != nil }
    private var start: CFTimeInterval = 0
    private var onComplete: (() -> Void)?
    private var audio: LaunchSound?
    private var reduced = false
    private let backdrop = Backdrop()
    private let stage = InkStage()
    private let anchor = UIImageView(image: UIImage(named: "LaunchDiamondAnchor"))

    @discardableResult
    static func present(in window: UIWindow, isPreview: Bool = false,
                        reduceMotion: Bool? = nil,
                        defaults: UserDefaults = .standard, onComplete: (() -> Void)? = nil) -> SFLaunchSplashView {
        for previous in window.subviews.compactMap({ $0 as? SFLaunchSplashView }) {
            previous.finish()
        }
        typealias Prefs = SFLaunchAnimationPreferences
        let reduceMotion = reduceMotion ?? UIAccessibility.isReduceMotionEnabled
        let view = SFLaunchSplashView(frame: window.bounds)
        view.accessibilityIdentifier = isPreview ? "launch.preview" : "launch.splash"
        view.reduced = reduceMotion
        view.onComplete = onComplete
        let palette = Prefs.resolvePalette(alternateIconName: UIApplication.shared.alternateIconName,
                                           userInterfaceStyle: window.traitCollection.userInterfaceStyle, defaults: defaults)
        let colors = Colors.make(palette)
        view.backdrop.colors = colors
        view.stage.colors = colors
        view.stage.reduced = reduceMotion
        view.stage.guides = Prefs.showGuides(defaults: defaults)
        view.stage.variant = Prefs.symbolVariant(defaults: defaults)
        view.backgroundColor = UIColor(named: "LaunchBackground")
        view.anchor.center = launchPoint(window.bounds.midX, window.bounds.midY)
        view.anchor.tintColor = UIColor(named: "LaunchAnchor")
        for child in [view.backdrop, view.stage] as [UIView] {
            child.frame = view.bounds
            child.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            child.contentMode = .redraw
            child.isOpaque = false
            view.addSubview(child)
        }
        view.addSubview(view.anchor)
        view.translatesAutoresizingMaskIntoConstraints = false
        window.addSubview(view)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: window.topAnchor),
            view.bottomAnchor.constraint(equalTo: window.bottomAnchor),
            view.leadingAnchor.constraint(equalTo: window.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: window.trailingAnchor)
        ])
        let proxy = DisplayLinkProxy()
        proxy.target = view
        let link = CADisplayLink(target: proxy, selector: #selector(DisplayLinkProxy.tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        view.displayLink = link
        view.start = CACurrentMediaTime()
        if !reduceMotion && Prefs.soundEnabled(defaults: defaults) {
            view.audio = LaunchSound(start: view.start)
        }
        view.render(at: 0)
        link.add(to: .main, forMode: .common)
        return view
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if reduced { anchor.center = launchPoint(bounds.midX, bounds.midY) } else { positionAnchor() }
    }

    private func positionAnchor() {
        let p = Ease.anchor.value(stage.time, 0, 140)
        anchor.center = launchPoint(bounds.midX, bounds.midY - 12 * p)
        let scale = mix(1, stage.unit, p) * (1 - 0.12 * p)
        anchor.transform = CGAffineTransform(scaleX: scale, y: scale)
    }

    func render(at timeMs: Double) {
        guard displayLinkIsActive else { return }
        isUserInteractionEnabled = timeMs < (reduced ? Self.reduceMotionInteractionUnlockMs : Self.interactionUnlockMs)
        guard timeMs < (reduced ? 250 : 850) else { finish(); return }
        let t = CGFloat(max(0, timeMs))
        stage.time = t
        let blend = reduced ? norm(t, 0, 35) : Ease.anchor.value(t, 0, 140)
        if blend == 1 && backgroundColor != .clear { backgroundColor = .clear }
        backdrop.alpha = blend * (reduced ? 1 : 1 - Ease.zoom.value(t, 640, 835))
        anchor.alpha = reduced ? 1 - blend : 1 - norm(t, 138, 195)
        if reduced {
            stage.alpha = blend
            alpha = 1 - Ease.zoom.value(t, 0, 250)
        } else {
            if t < 195 {
                if blend > 0 { anchor.tintColor = stage.colors.ink }
                positionAnchor()
            }
        }
        if !reduced || t == 0 { stage.invalidateInk() }
    }

    private func stop() {
        displayLink?.invalidate()
        displayLink = nil
        audio?.stop()
        audio = nil
    }

    private func finish() {
        stop()
        let completion = onComplete
        onComplete = nil
        removeFromSuperview()
        completion?()
    }

    override func didMoveToSuperview() {
        super.didMoveToSuperview()
        if superview == nil { stop(); onComplete = nil }
    }

    deinit { displayLink?.invalidate(); audio?.stop() }
}

private final class InkStage: UIView {
    var colors = Colors.make(.obsidian)
    var time: CGFloat = 0
    var reduced = false
    var guides = true
    var variant: SFLaunchSymbolVariant = .sampi900
    var unit: CGFloat { min(1.25, max(0.62, min(bounds.width, bounds.height) / (reduced ? 620 : 570))) }

    func invalidateInk() {
        let radius = (time < 620 ? 240 : 560) * unit
        setNeedsDisplay(CGRect(x: bounds.midX - radius, y: bounds.midY - radius,
                               width: 2 * radius, height: 2 * radius))
    }

    override func draw(_ rect: CGRect) {
        guard let g = UIGraphicsGetCurrentContext() else { return }
        let t = time
        let charge = Ease.anchor.value(t, 0, 140)
        g.translateBy(x: bounds.midX, y: bounds.midY - (reduced ? 14 : 12 * charge))
        g.scaleBy(x: unit, y: unit)
        if reduced {
            mark(g, 500, 0)
            wordmark(88, 1, 0.14)
            return
        }
        if t < 195 {
            let ripple = Ease.unfold.value(t, 15, 185)
            let radius = mix(10, 59.52, ripple)
            g.setStrokeColor(colors.accent.withAlphaComponent(sin(.pi * ripple) * 0.24).cgColor)
            g.setLineWidth(1 / unit)
            g.strokeEllipse(in: CGRect(x: -radius, y: -radius, width: 2 * radius, height: 2 * radius))
            let halo = mix(0.18, 0.40, charge) * (1 - norm(t, 138, 195)) * norm(t, 0, 15)
            g.glow(.zero, mix(28, 15, charge), colors.accent.withAlphaComponent(halo))
        }
        if guides && t > 35 && t < 590 { drawGuides(g) }
        let zoom = Ease.zoom.value(t, 620, 850)
        let sheen = norm(t, 240, 540)
        if t > 150 { pages(g, zoom, sheen) }
        if t > 140 && t < 775 {
            g.saved {
                g.setAlpha(1 - Ease.zoom.value(t, 620, 775))
                g.translateBy(x: 0, y: -12 * zoom)
                g.scaleBy(x: 1 + 0.16 * zoom, y: 1 + 0.16 * zoom)
                mark(g, t, sheen)
            }
        }
        if t > 470 && t < 755 {
            let entry = Ease.title.value(t, 470, 620)
            wordmark(88 + 8 * (1 - entry) - 10 * zoom,
                     entry * (1 - Ease.zoom.value(t, 620, 755)), mix(0.06, 0.16, entry))
        }
    }

    private func wordmark(_ y: CGFloat, _ opacity: CGFloat, _ tracking: CGFloat) {
        let text = NSMutableAttributedString(string: "")
        let size = (17.5 * unit).rounded() / unit
        for (part, weight) in [("Sampi", UIFont.Weight.medium), ("Folio", .light)] {
            text.append(NSAttributedString(string: part, attributes: [
                .font: UIFont.systemFont(ofSize: size, weight: weight),
                .kern: size * tracking, .foregroundColor: colors.word.withAlphaComponent(opacity)
            ]))
        }
        text.removeAttribute(.kern, range: NSRange(location: text.length - 1, length: 1))
        let extent = text.size()
        text.draw(at: launchPoint(-extent.width / 2, y - extent.height / 2))
    }

    private func drawGuides(_ g: CGContext) {
        let reveal = Ease.unfold.value(time, 35, 240)
        let opacity = 0.23 * reveal * (1 - Ease.title.value(time, 470, 590))
        let math = variant == .sampi900
        let radius = 59.52 * mix(0.88, 1, reveal)
        g.saved {
            g.setLineWidth(0.75 / unit)
            g.setStrokeColor(colors.ink.withAlphaComponent(opacity).cgColor)
            g.strokeEllipse(in: CGRect(x: -radius, y: -radius, width: 2 * radius, height: 2 * radius))
            g.setLineDash(phase: 0, lengths: [3 / unit, 4 / unit])
            let axes: [(CGFloat, CGFloat, CGFloat, CGFloat)] = math
                ? [(-0.1,-0.46,-0.48,0.7), (0.24,-0.4,-0.14,0.74), (-0.72,-0.56,0.72,-0.56)]
                : [(-0.74,-0.34,0.74,-0.34), (0,-0.74,0,0.74)]
            for (x, y, u, v) in axes {
                g.strokeLineSegments(between: [launchPoint(x * 96, y * 96), launchPoint(u * 96, v * 96)])
            }
            g.setLineDash(phase: 0, lengths: [])
            let anchors: [(CGFloat, CGFloat)] = math
                ? [(-0.52,-0.14), (0.08,-0.56), (-0.18,-0.22), (0.16,-0.16)]
                : [(-0.42,-0.34), (0.42,-0.34), (0,-0.58), (0,0.58)]
            for (u, v) in anchors {
                let x = u * 96, y = v * 96
                g.strokeLineSegments(between: [launchPoint(x - 3.2, y), launchPoint(x + 3.2, y),
                                               launchPoint(x, y - 3.2), launchPoint(x, y + 3.2)])
            }
            let label = NSAttributedString(string: math ? "Ϡʹ = 900" : "Ͳ · IONIAN", attributes: [
                .font: UIFont.monospacedSystemFont(ofSize: (10.5 * unit).rounded() / unit, weight: .medium),
                .foregroundColor: colors.accent.withAlphaComponent(opacity * 2.15)
            ])
            label.draw(at: launchPoint(76.8 - label.size().width, 67.2 - label.size().height))
        }
    }
}

// Page coordinates are in design points. Only depth from rotation is scaled into screen points.
private struct FolioPage {
    let z, x, y, ry, rx, rz, opacity: CGFloat
    static let layers = [
        FolioPage(z: -135, x: -42, y: -16, ry: -0.34, rx: 0.14, rz: -0.075, opacity: 0.44),
        FolioPage(z: -72, x: -18, y: -7, ry: -0.22, rx: 0.09, rz: -0.036, opacity: 0.68),
        FolioPage(z: -18, x: 6, y: 2, ry: -0.10, rx: 0.038, rz: -0.012, opacity: 0.95)
    ]

    func outline(_ reveal: CGFloat, _ zoom: CGFloat, _ front: Bool, _ scale: CGFloat, _ unit: CGFloat) -> CGPath {
        let rotation = front ? 1 - zoom : 1
        let ax = mix(0.24, rx, reveal) * rotation
        let ay = mix(-0.55, ry, reveal) * rotation
        let az = mix(-0.12, rz, reveal) * rotation
        let tx = x * reveal * rotation - (front ? 0 : 46 * zoom)
        let ty = mix(12, y, reveal) * rotation
        let depth = mix(-210, z, reveal)
        let tz = front ? mix(depth, 165, zoom) : depth - 125 * zoom
        func project3D(_ u: CGFloat, _ v: CGFloat) -> CGPoint {
            let x1 = u * cos(az) - v * sin(az)
            let y1 = u * sin(az) + v * cos(az)
            let z2 = -x1 * sin(ay)
            let z3 = y1 * sin(ax) + z2 * cos(ax)
            let perspective = 920 / max(80, 920 - (z3 * unit + tz))
            return launchPoint((x1 * cos(ay) + tx) * perspective,
                         (y1 * cos(ax) - z2 * sin(ax) + ty) * perspective)
        }
        let path = CGMutablePath()
        for corner in 0..<4 {
            let cx: CGFloat = corner == 0 || corner == 3 ? 86 : -86
            let cy: CGFloat = corner < 2 ? 56 : -56
            for i in 0...7 {
                let angle = (CGFloat(corner) + CGFloat(i) / 7) * .pi / 2
                let p = project3D((cx + 16 * cos(angle)) * scale, (cy + 16 * sin(angle)) * scale)
                if path.isEmpty { path.move(to: p) } else { path.addLine(to: p) }
            }
        }
        path.closeSubpath()
        return path
    }
}

private extension InkStage {
    func pages(_ g: CGContext, _ zoom: CGFloat, _ sheen: CGFloat) {
        for (index, page) in FolioPage.layers.enumerated() {
            let front = index == 2
            let reveal = Ease.unfold.value(time, 150 + CGFloat(index) * 28, 455)
            let exit = front ? Ease.zoom.value(time, 680, 845) : Ease.zoom.value(time, 620, 770)
            let opacity = page.opacity * min(1, reveal * 1.45) * (1 - exit)
            guard opacity > 0.002 else { continue }
            let scale = mix(0.72, 1, reveal) + (front ? 2.15 * zoom : 0)
            let path = page.outline(reveal, zoom, front, scale, unit)
            g.saved {
                g.setAlpha(opacity)
                g.saved {
                    g.setShadow(offset: CGSize(width: 0, height: (front ? 12 : 8) * unit),
                                blur: (front ? 28 : 18) * unit, color: colors.shadow.cgColor)
                    if front {
                        g.beginTransparencyLayer(in: path.boundingBox, auxiliaryInfo: nil)
                        g.addPath(path)
                        g.clip()
                        g.linear([colors.top, colors.bottom], [0, 1],
                                 launchPoint(-102 * scale, -72 * scale), launchPoint(102 * scale, 72 * scale))
                        g.endTransparencyLayer()
                    } else {
                        g.addPath(path)
                        g.setFillColor(colors.sheet.cgColor)
                        g.fillPath()
                    }
                }
                if front && zoom > 0.05 {
                    g.saved {
                        g.addPath(path)
                        g.clip()
                        g.setAlpha(opacity * norm(zoom, 0.05, 0.65) * 0.55)
                        g.setFillColor(colors.dot.cgColor)
                        let box = path.boundingBox
                        let x0 = bounds.midX, y0 = bounds.midY - 12
                        let firstX = floor((x0 + box.minX * unit) / 24) * 24 + 12
                        let firstY = floor((y0 + box.minY * unit) / 24) * 24 + 12
                        for x in stride(from: firstX, through: x0 + box.maxX * unit, by: 24) {
                            for y in stride(from: firstY, through: y0 + box.maxY * unit, by: 24) {
                                g.fillEllipse(in: CGRect(x: (x - x0 - 1.15) / unit, y: (y - y0 - 1.15) / unit,
                                                         width: 2.3 / unit, height: 2.3 / unit))
                            }
                        }
                    }
                }
                g.addPath(path)
                g.setLineWidth((front ? 1.15 : 0.95) / unit)
                g.setStrokeColor(colors.border.cgColor)
                g.strokePath()
                if sheen > 0 && sheen < 1 {
                    let intensity = sin(sheen * .pi)
                    let pos = (sheen - 0.5) * 204 * 2.3 * 1.1
                    g.saved {
                        g.addPath(path)
                        g.clip()
                        let stops: [CGFloat] = [0, 0.045, 0.13, 0.045, 0]
                        g.linear(stops.map { colors.glint.withAlphaComponent($0 * intensity) },
                                 [0, 0.35, 0.5, 0.65, 1], launchPoint(pos - 78, -88), launchPoint(pos + 78, 88))
                    }
                    if front {
                        g.addPath(path)
                        g.setLineWidth(1.5 / unit)
                        g.setStrokeColor(colors.accent.withAlphaComponent(0.42 * intensity).cgColor)
                        g.strokePath()
                    }
                }
            }
        }
    }
}

private struct InkStroke {
    struct Sample {
        let center, normal: CGPoint
        let radius: CGFloat
        func edge(_ factor: CGFloat) -> CGPoint {
            launchPoint(center.x + normal.x * radius * factor, center.y + normal.y * radius * factor)
        }
    }
    let start, end: CGFloat
    let samples: [Sample]

    // One initial point followed by groups of two controls and one endpoint.
    init(_ start: CGFloat, _ end: CGFloat, _ points: [(CGFloat, CGFloat)], width: (CGFloat) -> CGFloat) {
        self.start = start
        self.end = end
        var raw = [launchPoint(points[0].0 * 96, points[0].1 * 96)]
        var distances: [CGFloat] = [0]
        for i in stride(from: 0, to: points.count - 1, by: 3) {
            for j in 1...52 {
                let t = CGFloat(j) / 52, v = 1 - t
                func sample(_ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ d: CGFloat) -> CGFloat {
                    let left = a * v * v * v + 3 * b * v * v * t
                    let right = 3 * c * v * t * t + d * t * t * t
                    return (left + right) * 96
                }
                let x = sample(points[i].0, points[i+1].0, points[i+2].0, points[i+3].0)
                let y = sample(points[i].1, points[i+1].1, points[i+2].1, points[i+3].1)
                let prev = raw[raw.count - 1]
                distances.append(distances[raw.count - 1] + hypot(x - prev.x, y - prev.y))
                raw.append(launchPoint(x, y))
            }
        }
        let total = distances[raw.count - 1]
        samples = raw.indices.map { i in
            let a = raw[max(0, i - 1)], b = raw[min(raw.count - 1, i + 1)]
            let dx = b.x - a.x, dy = b.y - a.y
            let length = hypot(dx, dy)
            return Sample(center: raw[i], normal: launchPoint(-dy / length, dx / length),
                          radius: width(distances[i] / total) * 48)
        }
    }

    private static func stem(_ u: CGFloat) -> CGFloat {
        if u < 0.16 { return mix(0.036, 0.076, u / 0.16) }
        return mix(0.076, 0.038, norm(u, 0.84, 1))
    }

    static let math = [
        InkStroke(140, 360, [(-0.52,-0.14), (-0.44,-0.48), (-0.16,-0.60), (0.08,-0.56),
                             (0.40,-0.50), (0.62,-0.30), (0.58,-0.06),
                             (0.55,0.14), (0.49,0.30), (0.44,0.46)]) { u in
            if u < 0.46 { return mix(0.044, 0.116, sin(u / 0.46 * .pi / 2)) }
            return mix(0.116, 0.040, pow((u - 0.46) / 0.54, 1.15))
        },
        InkStroke(255, 405, [(-0.18,-0.22), (-0.26,0.02), (-0.34,0.27), (-0.42,0.52)], width: stem),
        InkStroke(305, 455, [(0.16,-0.16), (0.08,0.08), (0,0.32), (-0.08,0.56)], width: stem)
    ]
    static let archaic = [
        InkStroke(140, 280, [(-0.52,-0.34), (-0.18,-0.34), (0.18,-0.34), (0.52,-0.34)]) { _ in 0.064 },
        InkStroke(210, 350, [(-0.42,-0.34), (-0.42,-0.08), (-0.42,0.18), (-0.42,0.44)]) { _ in 0.062 },
        InkStroke(250, 390, [(0.42,-0.34), (0.42,-0.08), (0.42,0.18), (0.42,0.44)]) { _ in 0.062 },
        InkStroke(295, 455, [(0,-0.58), (0,-0.20), (0,0.20), (0,0.58)]) { u in
            u < 0.08 || u > 0.92 ? 0.044 : 0.072
        }
    ]
}

private extension InkStage {
    func mark(_ g: CGContext, _ t: CGFloat, _ sheen: CGFloat) {
        let math = variant == .sampi900
        let strokes = math ? InkStroke.math : InkStroke.archaic
        for (index, stroke) in strokes.enumerated() {
            let progress = Ease.unfold.value(t, stroke.start, stroke.end)
            if progress > 0.002 {
                ribbon(g, stroke.samples, progress, sheen, math && index == 0)
            }
        }
        guard math && t > 410 else { return }
        let scale = mix(0.35, 1, Ease.keraia.value(t, 410, 495))
        let opacity = min(1, norm(t, 410, 495) * 1.8)
        g.saved {
            g.translateBy(x: 68, y: -52)
            g.scaleBy(x: scale, y: scale)
            g.glow(.zero, 16, colors.accent.withAlphaComponent(0.42 * opacity * opacity))
            let path = CGMutablePath()
            path.addLines(between: [launchPoint(4.2,-9.2), launchPoint(8,-4), launchPoint(0.4,8.6), launchPoint(-2.6,6)])
            path.closeSubpath()
            g.saved {
                g.addPath(path)
                g.clip()
                g.linear([colors.light.withAlphaComponent(opacity), colors.accent.withAlphaComponent(opacity)],
                         [0, 1], launchPoint(0,-10), launchPoint(0,10))
            }
            g.addPath(path)
            g.setStrokeColor(colors.glint.withAlphaComponent(0.45 * opacity).cgColor)
            g.setLineWidth(0.85)
            g.setLineJoin(.round)
            g.strokePath()
        }
    }

    func ribbon(_ g: CGContext, _ samples: [InkStroke.Sample], _ progress: CGFloat, _ sheen: CGFloat, _ arch: Bool) {
        let end = max(1, Int(progress * CGFloat(samples.count - 1)))
        let first = samples[0], last = samples[end]
        func taper(_ i: Int) -> CGFloat {
            progress < 0.99 ? mix(1, 0.28, CGFloat(max(0, i - end + 5)) / 5) : 1
        }
        let path = CGMutablePath()
        path.move(to: first.edge(taper(0)))
        for i in 1...end { path.addLine(to: samples[i].edge(taper(i))) }
        let angle = atan2(last.normal.y, last.normal.x)
        path.addArc(center: last.center, radius: last.radius * taper(end),
                    startAngle: angle, endAngle: angle - .pi, clockwise: true)
        for i in (0...end).reversed() { path.addLine(to: samples[i].edge(-taper(i))) }
        let start = atan2(-first.normal.y, -first.normal.x)
        path.addArc(center: first.center, radius: first.radius,
                    startAngle: start, endAngle: start - .pi, clockwise: true)
        path.closeSubpath()
        g.saved {
            g.addPath(path)
            g.clip()
            g.linear(colors.gradient, [0, 0.32, 0.72, 1], launchPoint(-70,-68), launchPoint(68,70))
            if arch && progress > 0.25 {
                g.saved {
                    let lower = Int(CGFloat(samples.count) * 0.14)
                    let upper = min(end, Int(CGFloat(samples.count) * 0.62))
                    g.addLines(between: samples[lower...upper].map { $0.edge(0.52) })
                    g.setLineWidth(2)
                    g.setLineCap(.round)
                    g.replacePathWithStrokedPath()
                    g.clip()
                    let clear = UIColor.white.withAlphaComponent(0)
                    g.linear([clear, colors.crest, clear], [0, 0.45, 1], launchPoint(-46,-60), launchPoint(48,-36))
                }
            }
            if sheen > 0 && sheen < 1 {
                let x = mix(-98, 98, sheen)
                let clear = colors.accent.withAlphaComponent(0)
                g.linear([clear, colors.accent.withAlphaComponent(0.45 * sin(.pi * sheen)), clear],
                         [0, 0.5, 1], launchPoint(x - 28,-72), launchPoint(x + 28,72))
            }
        }
        if progress > 0.02 && progress < 0.98 {
            let glow = 0.60 * sin(progress * .pi)
            g.glow(last.center, 11.5, colors.accent.withAlphaComponent(glow),
                   middle: colors.ink.withAlphaComponent(glow * 0.42))
        }
    }
}

// Mix all cues on one serial queue. Trim engine startup latency instead of replaying late cues.
private final class LaunchSound: @unchecked Sendable {
    private let queue = DispatchQueue(label: "sf.launch.audio", qos: .userInitiated)
    private var engine: AVAudioEngine?

    init(start: CFTimeInterval) {
        #if !targetEnvironment(simulator)
        queue.async { [weak self] in self?.play(start) }
        #endif
    }

    func stop() {
        queue.async { [self] in
            engine?.stop()
            engine = nil
        }
    }

    private func play(_ start: CFTimeInterval) {
        let engine = AVAudioEngine()
        let output = engine.outputNode.outputFormat(forBus: 0)
        let rate = output.sampleRate
        guard output.channelCount > 0, rate >= 8000, rate <= 192000,
              let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(rate * 0.85)),
              let data = buffer.floatChannelData?[0] else { return }
        let player = AVAudioPlayerNode()
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        do { try engine.start() } catch { return }
        self.engine = engine
        buffer.frameLength = buffer.frameCapacity
        data.update(repeating: 0, count: Int(buffer.frameLength))
        func pulse(_ ms: Int, _ hz: Double, _ duration: Double, _ peak: Double, triangle: Bool = false) {
            let offset = Int(rate * Double(ms) / 1000)
            var phase = 0.0
            for i in 0..<Int(rate * duration) {
                let t = Double(i) / rate
                let envelope = min(t / 0.015, (duration - t) / (duration - 0.015))
                let gain = 0.0001 * pow(peak / 0.0001, envelope)
                let sample = triangle ? 2 * asin(sin(phase)) / .pi : sin(phase)
                data[offset + i] += Float(sample * gain)
                phase += 2 * .pi * hz * pow(1.06, t / duration) / rate
            }
        }
        pulse(10, 240, 0.11, 0.035)
        pulse(415, 880, 0.22, 0.04, triangle: true)
        pulse(443, 1318.5, 0.20, 0.025)
        pulse(635, 330, 0.18, 0.028)
        // Paper rustle through a swept bandpass, Q = 1.6.
        var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0
        for i in 0..<Int(rate * 0.24) {
            let u = Double(i) / (rate * 0.24)
            let x = Double.random(in: -1...1) * sin(.pi * u)
            let w = 2 * Double.pi * 620 * pow(1650.0 / 620, u) / rate
            let a = sin(w) / 3.2
            let y = (a * (x - x2) + 2 * cos(w) * y1 - (1 - a) * y2) / (1 + a)
            data[Int(rate * 0.145) + i] += Float(y * 0.045 * pow(1.0 / 45, u))
            (x2, x1, y2, y1) = (x1, x, y1, y)
        }
        let skip = Int((CACurrentMediaTime() - start) * rate)
        let count = Int(buffer.frameLength) - skip
        guard count > 0, engine.isRunning else { engine.stop(); return }
        memmove(data, data + skip, count * MemoryLayout<Float>.stride)
        buffer.frameLength = AVAudioFrameCount(count)
        player.scheduleBuffer(buffer)
        player.play()
    }
}
