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

enum SFLaunchAnimationPreferences {
    private static let enabled = "sf.launch.enabled"
    private static let themeKey = "sf.launch.theme"
    private static let guides = "sf.launch.showGuides"
    private static let sound = "sf.launch.soundEnabled"

    static func isEnabled(defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: enabled) as? Bool ?? true
    }

    static func theme(defaults: UserDefaults = .standard) -> SFLaunchAnimationTheme {
        SFLaunchAnimationTheme(rawValue: defaults.string(forKey: themeKey) ?? "") ?? .followIcon
    }

    static func showGuides(defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: guides) as? Bool ?? true
    }

    static func soundEnabled(defaults: UserDefaults = .standard) -> Bool { defaults.bool(forKey: sound) }

    static func setEnabled(_ value: Bool, defaults: UserDefaults = .standard) { defaults.set(value, forKey: enabled) }
    static func setTheme(_ value: SFLaunchAnimationTheme, defaults: UserDefaults = .standard) {
        defaults.set(value.rawValue, forKey: themeKey)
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
    private let stage = InkStage()
    private let launchBackground = UIColor(named: "LaunchBackground")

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
        view.stage.backdrop.colors = colors
        view.backgroundColor = view.launchBackground
        view.stage.frame = view.bounds
        view.stage.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.stage.isOpaque = false
        view.addSubview(view.stage)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        view.stage.prepare(colors, reduced: reduceMotion, guides: Prefs.showGuides(defaults: defaults))
        CATransaction.commit()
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

    func render(at timeMs: Double) {
        guard displayLinkIsActive else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        isUserInteractionEnabled = timeMs < (reduced ? Self.reduceMotionInteractionUnlockMs : Self.interactionUnlockMs)
        guard timeMs < (reduced ? 250 : 850) else { finish(); return }
        let t = CGFloat(max(0, timeMs))
        let blend = reduced ? norm(t, 0, 35) : Ease.anchor.value(t, 0, 140)
        let background: UIColor? = blend == 1 ? .clear : launchBackground
        if backgroundColor != background { backgroundColor = background }
        stage.backdrop.alpha = blend * (reduced ? 1 : 1 - Ease.zoom.value(t, 640, 835))
        stage.anchor.alpha = reduced ? 1 - blend : 1 - norm(t, 138, 195)
        if reduced {
            stage.artwork.alpha = blend
            alpha = 1 - Ease.zoom.value(t, 0, 250)
        }
        if !reduced || t == 0 { stage.render(t) }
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
    let backdrop = Backdrop()
    let anchor = UIImageView(image: UIImage(named: "LaunchDiamondAnchor"))
    let artwork = UIView()
    private let rippleLayer = CAShapeLayer()
    private let haloLayer = CALayer()
    private let guidesLayer = CAShapeLayer()
    private let guidesLabel = UILabel()
    private let frontPage = CAGradientLayer()
    private let sheenLayer = CAGradientLayer()
    private let dotsLayer = CALayer()
    private var pages: [CALayer] = []
    private let mark = CALayer()
    private var masks: [CAShapeLayer] = []
    private let keraia = CALayer()
    private let wordmark = UILabel()
    private var reduced = false
    private var time: CGFloat = 0
    private var lastSize = CGSize.zero
    private var unit: CGFloat = 1
    private let anchorTint = UIColor(named: "LaunchAnchor")
    private var ink = UIColor.white

    // The palette is fixed for one presentation. All geometry lives in design points.
    func prepare(_ colors: Colors, reduced: Bool, guides: Bool) {
        self.reduced = reduced
        ink = colors.ink
        artwork.bounds = CGRect(x: -120, y: -120, width: 240, height: 240)
        mark.bounds = artwork.bounds
        rippleLayer.bounds = artwork.bounds
        guidesLayer.bounds = artwork.bounds
        keraia.bounds = CGRect(x: -16, y: -16, width: 32, height: 32)
        backdrop.frame = bounds
        backdrop.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        backdrop.contentMode = .redraw
        addSubview(backdrop)
        addSubview(artwork)
        addSubview(anchor)
        anchor.tintColor = anchorTint
        if !reduced {
            rippleLayer.path = CGPath(ellipseIn: CGRect(x: -60, y: -60, width: 120, height: 120), transform: nil)
            rippleLayer.fillColor = nil
            rippleLayer.strokeColor = colors.accent.cgColor
            rippleLayer.contentsScale = 3
            artwork.layer.addSublayer(rippleLayer)
            installGlow(haloLayer, radius: 28, color: colors.accent)
            artwork.layer.addSublayer(haloLayer)
            if guides { installGuides(colors) }
            installPages(colors)
        }
        artwork.layer.addSublayer(mark)
        for (index, stroke) in InkStroke.math.enumerated() {
            installStroke(stroke, colors, arch: index == 0)
        }
        installKeraia(colors)
        let text = NSMutableAttributedString(string: "")
        for (part, weight) in [("Sampi", UIFont.Weight.medium), ("Folio", .light)] {
            text.append(NSAttributedString(string: part, attributes: [
                .font: UIFont.systemFont(ofSize: 17.5, weight: weight),
                .kern: 2.8, .foregroundColor: colors.word
            ]))
        }
        text.removeAttribute(.kern, range: NSRange(location: text.length - 1, length: 1))
        wordmark.attributedText = text
        wordmark.sizeToFit()
        wordmark.center = launchPoint(0, 88)
        wordmark.contentScaleFactor = 3
        artwork.addSubview(wordmark)
        resizeIfNeeded()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard lastSize != bounds.size else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        resizeIfNeeded()
        render(time)
        CATransaction.commit()
    }

    private func resizeIfNeeded() {
        lastSize = bounds.size
        unit = min(1.25, max(0.62, min(bounds.width, bounds.height) / (reduced ? 620 : 570)))
        artwork.transform = CGAffineTransform(scaleX: unit, y: unit)
    }

    func render(_ elapsed: CGFloat) {
        let wasAtStart = time == 0
        time = elapsed
        let t: CGFloat = reduced ? 620 : elapsed
        let charge = Ease.anchor.value(t, 0, 140)
        artwork.center = launchPoint(bounds.midX, bounds.midY - (reduced ? 14 : 12 * charge))
        anchor.center = reduced ? launchPoint(bounds.midX, bounds.midY) : artwork.center
        if !reduced {
            let scale = mix(1, unit, charge) * (1 - 0.12 * charge)
            anchor.transform = CGAffineTransform(scaleX: scale, y: scale)
            if (elapsed == 0) != wasAtStart {
                anchor.tintColor = elapsed == 0 ? anchorTint : ink
            }
        }
        let zoom = Ease.zoom.value(t, 620, 850)
        if !reduced {
            let ripple = Ease.unfold.value(t, 15, 185)
            let radius = mix(10, 59.52, ripple) / 60
            rippleLayer.transform = CATransform3DMakeScale(radius, radius, 1)
            rippleLayer.opacity = Float(max(0, sin(.pi * ripple) * 0.24))
            let halo = mix(1, 15 / 28, charge)
            haloLayer.transform = CATransform3DMakeScale(halo, halo, 1)
            haloLayer.opacity = Float(mix(0.18, 0.4, charge) * (1 - norm(t, 138, 195)) * norm(t, 0, 15))
            if guidesLayer.superlayer != nil {
                let reveal = Ease.unfold.value(t, 35, 240)
                let scale = mix(0.88, 1, reveal)
                guidesLayer.transform = CATransform3DMakeScale(scale, scale, 1)
                guidesLayer.opacity = Float(0.23 * reveal * (1 - Ease.title.value(t, 470, 590)))
                guidesLabel.layer.opacity = guidesLayer.opacity * 2.15
            }
            animatePages(t, zoom)
        }
        mark.opacity = Float(1 - Ease.zoom.value(t, 620, 775))
        let expansion = 1 + 0.16 * zoom
        mark.transform = CATransform3DScale(CATransform3DMakeTranslation(0, -12 * zoom, 0), expansion, expansion, 1)
        for index in masks.indices {
            let stroke = InkStroke.math[index]
            masks[index].strokeEnd = Ease.unfold.value(t, stroke.start, stroke.end)
        }
        let tip = mix(0.35, 1, Ease.keraia.value(t, 410, 495))
        keraia.transform = CATransform3DMakeScale(tip, tip, 1)
        keraia.opacity = Float(min(1, norm(t, 410, 495) * 1.8))
        let entry = Ease.title.value(t, 470, 620)
        wordmark.alpha = entry * (1 - Ease.zoom.value(t, 620, 755))
        wordmark.transform = CGAffineTransform(translationX: 0, y: 8 * (1 - entry) - 10 * zoom)
            .scaledBy(x: mix(0.88, 1, entry), y: 1)
    }

    private func installGlow(_ layer: CALayer, radius: CGFloat, color: UIColor) {
        let size = CGSize(width: 2 * radius, height: 2 * radius)
        layer.bounds = CGRect(origin: .zero, size: size)
        layer.contents = UIGraphicsImageRenderer(size: size).image { context in
            context.cgContext.glow(launchPoint(radius, radius), radius, color)
        }.cgImage
    }

    private func installGuides(_ colors: Colors) {
        let path = CGMutablePath()
        path.addEllipse(in: CGRect(x: -59.52, y: -59.52, width: 119.04, height: 119.04))
        let axes: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [
            (-0.1,-0.46,-0.48,0.7), (0.24,-0.4,-0.14,0.74), (-0.72,-0.56,0.72,-0.56)
        ]
        for (x, y, u, v) in axes {
            let axis = CGMutablePath()
            axis.move(to: launchPoint(x * 96, y * 96))
            axis.addLine(to: launchPoint(u * 96, v * 96))
            path.addPath(axis.copy(dashingWithPhase: 0, lengths: [3, 4]))
        }
        let anchors: [(CGFloat, CGFloat)] = [(-0.52,-0.14), (0.08,-0.56), (-0.18,-0.22), (0.16,-0.16)]
        for (u, v) in anchors {
            let x = u * 96, y = v * 96
            path.move(to: launchPoint(x - 3.2, y))
            path.addLine(to: launchPoint(x + 3.2, y))
            path.move(to: launchPoint(x, y - 3.2))
            path.addLine(to: launchPoint(x, y + 3.2))
        }
        guidesLayer.path = path
        guidesLayer.contentsScale = 3
        guidesLayer.lineWidth = 0.75
        guidesLayer.fillColor = nil
        guidesLayer.strokeColor = colors.ink.cgColor
        artwork.layer.addSublayer(guidesLayer)
        guidesLabel.text = "Ϡʹ = 900"
        guidesLabel.font = .monospacedSystemFont(ofSize: 10.5, weight: .medium)
        guidesLabel.textColor = colors.accent
        guidesLabel.sizeToFit()
        guidesLabel.frame.origin = launchPoint(76.8 - guidesLabel.bounds.width, 67.2 - guidesLabel.bounds.height)
        guidesLabel.contentScaleFactor = 3
        artwork.addSubview(guidesLabel)
    }

    private func installPages(_ colors: Colors) {
        let rect = CGRect(x: 0, y: 0, width: 204, height: 144)
        let outline = CGPath(roundedRect: rect, cornerWidth: 16, cornerHeight: 16, transform: nil)
        pages = [CALayer(), CALayer(), frontPage]
        for page in pages {
            let front = page === frontPage
            page.bounds = rect
            page.cornerRadius = 16
            page.borderWidth = front ? 1.15 : 0.95
            page.borderColor = colors.border.cgColor
            page.shadowPath = outline
            page.shadowColor = colors.shadow.cgColor
            page.shadowOpacity = 1
            page.shadowOffset = CGSize(width: 0, height: front ? 12 : 8)
            page.shadowRadius = front ? 14 : 9
            if !front { page.backgroundColor = colors.sheet.cgColor }
            artwork.layer.addSublayer(page)
        }
        frontPage.name = "launch.front"
        frontPage.colors = [colors.top.cgColor, colors.bottom.cgColor]
        frontPage.startPoint = .zero
        frontPage.endPoint = launchPoint(1, 1)

        // Clip only the overlays so the page's shadow remains outside the rounded edge.
        let clip = CALayer()
        clip.frame = rect
        clip.cornerRadius = 16
        clip.masksToBounds = true
        frontPage.addSublayer(clip)
        sheenLayer.bounds = rect
        sheenLayer.position = launchPoint(0, rect.midY)
        sheenLayer.startPoint = launchPoint(0.16, 0.25)
        sheenLayer.endPoint = launchPoint(0.84, 0.75)
        let stops: [CGFloat] = [0, 0.045, 0.13, 0.045, 0]
        sheenLayer.colors = stops.map { colors.glint.withAlphaComponent($0).cgColor }
        sheenLayer.locations = [0, 0.35, 0.5, 0.65, 1]
        clip.addSublayer(sheenLayer)

        let tile = UIGraphicsImageRenderer(size: CGSize(width: 24, height: 24)).image { context in
            context.cgContext.setFillColor(colors.dot.cgColor)
            context.cgContext.fillEllipse(in: CGRect(x: 10.85, y: 10.85, width: 2.3, height: 2.3))
        }
        dotsLayer.frame = rect
        dotsLayer.name = "launch.dots"
        dotsLayer.contents = UIGraphicsImageRenderer(size: rect.size).image { _ in
            tile.drawAsPattern(in: rect)
        }.cgImage
        clip.addSublayer(dotsLayer)
    }

    private func animatePages(_ t: CGFloat, _ zoom: CGFloat) {
        for index in pages.indices {
            let layer = pages[index]
            let page = FolioPage.layers[index]
            let front = layer === frontPage
            let reveal = Ease.unfold.value(t, 150 + CGFloat(index) * 28, 455)
            let exit = front ? Ease.zoom.value(t, 680, 845) : Ease.zoom.value(t, 620, 770)
            layer.opacity = Float(page.opacity * min(1, reveal * 1.45) * (1 - exit))
            layer.transform = page.transform(reveal, zoom, front)
        }
        let sheen = norm(t, 240, 540)
        sheenLayer.position.x = mix(-120, 324, sheen)
        sheenLayer.opacity = Float(max(0, sin(.pi * sheen)))
        dotsLayer.opacity = Float(norm(zoom, 0.05, 0.65) * 0.55)
    }

    private func installStroke(_ stroke: InkStroke, _ colors: Colors, arch: Bool) {
        let layer = CALayer()
        let rect = CGRect(x: 0, y: 0, width: 144, height: 144)
        layer.bounds = rect
        let format = UIGraphicsImageRendererFormat()
        format.scale = 4
        layer.contents = UIGraphicsImageRenderer(size: rect.size, format: format).image { context in
            let g = context.cgContext
            g.translateBy(x: rect.midX, y: rect.midY)
            stroke.drawRibbon(g, colors, arch: arch)
        }.cgImage
        let mask = CAShapeLayer()
        mask.frame = rect
        mask.contentsScale = format.scale
        let path = CGMutablePath()
        path.addLines(between: stroke.samples.map { launchPoint($0.center.x + rect.midX, $0.center.y + rect.midY) })
        mask.path = path
        mask.lineCap = .round
        mask.lineJoin = .round
        mask.fillColor = nil
        mask.strokeColor = UIColor.black.cgColor
        mask.lineWidth = 2 * (stroke.samples.map(\.radius).max() ?? 0) + 1
        layer.mask = mask
        mark.addSublayer(layer)
        masks.append(mask)
    }

    private func installKeraia(_ colors: Colors) {
        keraia.name = "launch.keraia"
        keraia.position = launchPoint(68, -52)
        mark.addSublayer(keraia)
        let glow = CALayer()
        installGlow(glow, radius: 16, color: colors.accent.withAlphaComponent(0.42))
        keraia.addSublayer(glow)
        let diamond = CAGradientLayer()
        diamond.bounds = CGRect(x: 0, y: 0, width: 20, height: 20)
        diamond.colors = [colors.light.cgColor, colors.accent.cgColor]
        let path = CGMutablePath()
        path.addLines(between: [launchPoint(14.2,0.8), launchPoint(18,6), launchPoint(10.4,18.6), launchPoint(7.4,16)])
        path.closeSubpath()
        let mask = CAShapeLayer()
        mask.frame = diamond.bounds
        mask.contentsScale = 3
        mask.path = path
        diamond.mask = mask
        keraia.addSublayer(diamond)
    }
}

private struct FolioPage {
    let z, x, y, ry, rx, rz, opacity: CGFloat
    static let layers = [
        FolioPage(z: -135, x: -42, y: -16, ry: -0.34, rx: 0.14, rz: -0.075, opacity: 0.44),
        FolioPage(z: -72, x: -18, y: -7, ry: -0.22, rx: 0.09, rz: -0.036, opacity: 0.68),
        FolioPage(z: -18, x: 6, y: 2, ry: -0.10, rx: 0.038, rz: -0.012, opacity: 0.95)
    ]

    func transform(_ reveal: CGFloat, _ zoom: CGFloat, _ front: Bool) -> CATransform3D {
        let rotation = front ? 1 - zoom : 1
        let ax = mix(0.24, rx, reveal) * rotation
        let ay = mix(-0.55, ry, reveal) * rotation
        let az = mix(-0.12, rz, reveal) * rotation
        let tx = x * reveal * rotation - (front ? 0 : 46 * zoom)
        let ty = mix(12, y, reveal) * rotation
        let depth = mix(-210, z, reveal)
        let tz = front ? mix(depth, 165, zoom) : depth - 125 * zoom
        let scale = mix(0.72, 1, reveal) + (front ? 2.15 * zoom : 0)
        var matrix = CATransform3DIdentity
        matrix.m34 = -1.0 / 920.0
        matrix = CATransform3DTranslate(matrix, tx, ty, tz)
        matrix = CATransform3DRotate(matrix, ax, 1, 0, 0)
        matrix = CATransform3DRotate(matrix, ay, 0, 1, 0)
        matrix = CATransform3DRotate(matrix, az, 0, 0, 1)
        return CATransform3DScale(matrix, scale, scale, 1)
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

    func drawRibbon(_ g: CGContext, _ colors: Colors, arch: Bool) {
        let first = samples[0], last = samples[samples.count - 1]
        let path = CGMutablePath()
        path.addLines(between: samples.map { $0.edge(1) })
        let angle = atan2(last.normal.y, last.normal.x)
        path.addArc(center: last.center, radius: last.radius,
                    startAngle: angle, endAngle: angle - .pi, clockwise: true)
        for sample in samples.reversed() { path.addLine(to: sample.edge(-1)) }
        let start = atan2(-first.normal.y, -first.normal.x)
        path.addArc(center: first.center, radius: first.radius,
                    startAngle: start, endAngle: start - .pi, clockwise: true)
        path.closeSubpath()
        g.addPath(path)
        g.clip()
        g.linear(colors.gradient, [0, 0.32, 0.72, 1], launchPoint(-70,-68), launchPoint(68,70))
        guard arch else { return }
        let lower = Int(CGFloat(samples.count) * 0.14)
        let upper = Int(CGFloat(samples.count) * 0.62)
        g.addLines(between: samples[lower...upper].map { $0.edge(0.52) })
        g.setLineWidth(2)
        g.setLineCap(.round)
        g.replacePathWithStrokedPath()
        g.clip()
        let clear = UIColor.white.withAlphaComponent(0)
        g.linear([clear, colors.crest, clear], [0, 0.45, 1], launchPoint(-46,-60), launchPoint(48,-36))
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
        guard CACurrentMediaTime() - start < 0.85 else { return }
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
        guard engine.isRunning else { engine.stop(); return }
        self.engine = engine
        player.play()
    }
}
