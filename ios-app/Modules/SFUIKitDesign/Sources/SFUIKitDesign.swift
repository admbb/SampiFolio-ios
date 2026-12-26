import UIKit
import SFModel

/// Refined pure-UIKit design tokens with frosted glass surfaces, calm harmonious accents,
/// continuous Apple curves, and soft ambient elevation (zero SwiftUI).
public enum SFDesignTokens {
    @MainActor
    public static func makeGlassCircleHeaderButton(
        symbol: String, accessibilityLabel: String,
        accessibilityIdentifier: String? = nil, onTap: (() -> Void)? = nil
    ) -> UIButton {
        var configuration = UIButton.Configuration.plain()
        configuration.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .bold))
        configuration.baseForegroundColor = .label
        configuration.contentInsets = .zero
        configuration.background.backgroundColor = .clear
        let button = UIButton(configuration: configuration)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.accessibilityLabel = accessibilityLabel
        button.accessibilityIdentifier = accessibilityIdentifier
        applyNoPlatterHover(to: button)
        let glass = SFGlassMaterialView(interactive: false, shape: .capsule, style: .regular)
        glass.isUserInteractionEnabled = false
        glass.translatesAutoresizingMaskIntoConstraints = false
        button.insertSubview(glass, at: 0)
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 44),
            button.heightAnchor.constraint(equalToConstant: 44),
            glass.widthAnchor.constraint(equalToConstant: 34),
            glass.heightAnchor.constraint(equalToConstant: 34),
            glass.centerXAnchor.constraint(equalTo: button.centerXAnchor),
            glass.centerYAnchor.constraint(equalTo: button.centerYAnchor)
        ])
        button.configurationUpdateHandler = { button in
            button.transform = button.isHighlighted ? CGAffineTransform(scaleX: 0.92, y: 0.92) : .identity
        }
        if let onTap { button.addAction(UIAction { _ in onTap() }, for: .touchUpInside) }
        return button
    }

    @MainActor
    public static func updateGlassCircleHeaderButton(_ button: UIButton, symbol: String) {
        var configuration = button.configuration
        configuration?.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .bold))
        button.configuration = configuration
    }

    public enum GlassStyle: Equatable {
        case regular
        case clear
    }

    /// Adaptive subtle neutral tint for `.clear` glass on large floating discs,
    /// calibrated to match top-pill brightness/hue across light and dark modes (V16 §II.3).
    public static let clearGlassTint = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.14, green: 0.15, blue: 0.18, alpha: 0.42)
            : UIColor.systemBackground.withAlphaComponent(0.14)
    }

    public static let disableGlassRefractionKey = "sf.ui.disableGlassRefraction"
    public static let glassRefractionDidChangeNotification = Notification.Name("sf.ui.glassRefractionDidChange")

    /// Global user preference disabling native iOS 26+ edge refraction in favor of calm frosted material.
    public static var isGlassRefractionDisabled: Bool {
        get { UserDefaults.standard.bool(forKey: disableGlassRefractionKey) }
        set {
            guard UserDefaults.standard.bool(forKey: disableGlassRefractionKey) != newValue else { return }
            UserDefaults.standard.set(newValue, forKey: disableGlassRefractionKey)
            let post = {
                NotificationCenter.default.post(name: glassRefractionDidChangeNotification, object: nil)
            }
            if Thread.isMainThread { post() } else { DispatchQueue.main.async(execute: post) }
        }
    }

    /// Native glass on recent SDKs and systems, with a material fallback for older builds.
    public static func floatingControlEffect(
        interactive: Bool = false,
        style: GlassStyle = .regular,
        traitCollection: UITraitCollection? = nil
    ) -> UIVisualEffect {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *), usesNativeGlass {
            let glass: UIGlassEffect
            switch style {
            case .regular:
                glass = UIGlassEffect(style: .regular)
            case .clear:
                glass = UIGlassEffect(style: .clear)
                glass.tintColor = traitCollection.map { clearGlassTint.resolvedColor(with: $0) } ?? clearGlassTint
            }
            // Always disable UIGlassEffect's interactive lens on iPadOS 26/27 to prevent
            // residual hollow glass boxes during press/hover/hide transitions.
            glass.isInteractive = false
            return glass
        }
        #endif
        return UIBlurEffect(style: .systemThinMaterial)
    }

    public static var usesNativeGlass: Bool {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) { return !isGlassRefractionDisabled }
        #endif
        return false
    }

    public enum GlassShape: Equatable {
        case capsule
        case rounded(CGFloat)
        case leftCorners(CGFloat)
        case rightCorners(CGFloat)
        case topCorners(CGFloat)
        case topRightCorner(CGFloat)
        case corners(topLeft: CGFloat, topRight: CGFloat, bottomLeft: CGFloat, bottomRight: CGFloat)
    }

    private static func perCornerPath(rect: CGRect, tl: CGFloat, tr: CGFloat, bl: CGFloat, br: CGFloat) -> CGPath {
        let path = UIBezierPath()
        let maxR = min(rect.width, rect.height) * 0.5
        let ctl = max(0, min(tl, maxR))
        let ctr = max(0, min(tr, maxR))
        let cbl = max(0, min(bl, maxR))
        let cbr = max(0, min(br, maxR))
        path.move(to: CGPoint(x: rect.minX + ctl, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - ctr, y: rect.minY))
        if ctr > 0 { path.addArc(withCenter: CGPoint(x: rect.maxX - ctr, y: rect.minY + ctr), radius: ctr, startAngle: -.pi * 0.5, endAngle: 0, clockwise: true) }
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - cbr))
        if cbr > 0 { path.addArc(withCenter: CGPoint(x: rect.maxX - cbr, y: rect.maxY - cbr), radius: cbr, startAngle: 0, endAngle: .pi * 0.5, clockwise: true) }
        path.addLine(to: CGPoint(x: rect.minX + cbl, y: rect.maxY))
        if cbl > 0 { path.addArc(withCenter: CGPoint(x: rect.minX + cbl, y: rect.maxY - cbl), radius: cbl, startAngle: .pi * 0.5, endAngle: .pi, clockwise: true) }
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + ctl))
        if ctl > 0 { path.addArc(withCenter: CGPoint(x: rect.minX + ctl, y: rect.minY + ctl), radius: ctl, startAngle: .pi, endAngle: .pi * 1.5, clockwise: true) }
        path.close()
        return path.cgPath
    }

    /// UIKit 26 shapes native glass with cornerConfiguration; older materials use layer clipping.
    public static func configureGlassShape(_ view: UIVisualEffectView, shape: GlassShape) {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            if usesNativeGlass && !UIAccessibility.isReduceTransparencyEnabled {
                switch shape {
                case .capsule:
                    view.cornerConfiguration = .capsule()
                case .rounded(let radius):
                    view.cornerConfiguration = .corners(radius: .fixed(Double(radius)))
                case .leftCorners(let radius):
                    view.cornerConfiguration = .uniformEdges(leftRadius: .fixed(Double(radius)), rightRadius: .fixed(0))
                case .rightCorners(let radius):
                    view.cornerConfiguration = .uniformEdges(leftRadius: .fixed(0), rightRadius: .fixed(Double(radius)))
                case .topCorners(let radius):
                    view.cornerConfiguration = .uniformEdges(topRadius: .fixed(Double(radius)), bottomRadius: .fixed(0))
                case .topRightCorner(let radius):
                    view.cornerConfiguration = .corners(
                        topLeftRadius: .fixed(0),
                        topRightRadius: .fixed(Double(radius)),
                        bottomLeftRadius: .fixed(0),
                        bottomRightRadius: .fixed(0)
                    )
                case .corners(let tl, let tr, let bl, let br):
                    view.cornerConfiguration = .corners(
                        topLeftRadius: .fixed(Double(tl)),
                        topRightRadius: .fixed(Double(tr)),
                        bottomLeftRadius: .fixed(Double(bl)),
                        bottomRightRadius: .fixed(Double(br))
                    )
                }
                view.layer.mask = nil
                view.layer.shadowPath = nil
                view.clipsToBounds = false
                return
            }
            // Clear native cornerConfiguration before applying opaque layer clipping fallback.
            view.cornerConfiguration = .corners(radius: .fixed(0))
        }
        #endif
        view.clipsToBounds = true
        view.layer.cornerCurve = .continuous
        switch shape {
        case .capsule:
            view.layer.cornerRadius = min(view.bounds.width, view.bounds.height) * 0.5
            view.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        case .rounded(let radius):
            view.layer.cornerRadius = radius
            view.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        case .leftCorners(let radius):
            view.layer.cornerRadius = radius
            view.layer.maskedCorners = [.layerMinXMinYCorner, .layerMinXMaxYCorner]
        case .rightCorners(let radius):
            view.layer.cornerRadius = radius
            view.layer.maskedCorners = [.layerMaxXMinYCorner, .layerMaxXMaxYCorner]
        case .topCorners(let radius):
            view.layer.cornerRadius = radius
            view.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        case .topRightCorner(let radius):
            view.layer.mask = nil
            view.layer.cornerRadius = radius
            view.layer.maskedCorners = [.layerMaxXMinYCorner]
        case .corners(let tl, let tr, let bl, let br):
            if abs(tl - tr) < 0.01 && abs(tl - bl) < 0.01 && abs(tl - br) < 0.01 {
                view.layer.mask = nil
                view.layer.cornerRadius = tl
                view.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMaxYCorner]
            } else {
                let mask = (view.layer.mask as? CAShapeLayer) ?? CAShapeLayer()
                mask.path = perCornerPath(rect: view.bounds, tl: tl, tr: tr, bl: bl, br: br)
                view.layer.cornerRadius = 0
                view.layer.mask = mask
            }
        }
    }
    /// Local pure-icon hover accent: Light `#2563EB`, Dark / High Contrast reuses dynamic `brandAccent`.
    public static let iconHoverTint = UIColor { traits in
        if traits.userInterfaceStyle == .dark || traits.accessibilityContrast == .high {
            return brandAccent.resolvedColor(with: traits)
        }
        return UIColor(red: 0x25 / 255.0, green: 0x63 / 255.0, blue: 0xEB / 255.0, alpha: 1.0)
    }

    /// Preserve a caller's custom pointer provider and the existing button surface.
    public static func applyNoPlatterHover(to button: UIButton) {
        button.isPointerInteractionEnabled = true
        if #available(iOS 17.0, *) { button.hoverStyle = nil }
        if button.pointerStyleProvider == nil {
            button.pointerStyleProvider = { btn, _, _ in
                let params = UIPreviewParameters()
                params.backgroundColor = .clear
                let targetView: UIView = (btn.imageView.flatMap { $0.bounds.width > 0 ? $0 : nil }) ?? btn
                let preview = UITargetedPreview(view: targetView, parameters: params)
                return UIPointerStyle(
                    effect: .hover(preview, preferredTintMode: .none, prefersShadow: false, prefersScaledContent: false),
                    shape: nil
                )
            }
        }
    }

    @MainActor
    public static func floatingButton() -> UIButton {
        let button = UIButton(type: .system)
        applyNoPlatterHover(to: button)
        return button
    }

    /// Idempotently enables pointer magnetism, VoiceOver label, and hover tooltip on icon-only buttons.
    public static func applyIconInteraction(to button: UIButton, tooltip: String) {
        applyNoPlatterHover(to: button)
        button.accessibilityLabel = tooltip
        if #available(iOS 17.0, *) {
            for interaction in button.interactions where interaction is UIToolTipInteraction {
                button.removeInteraction(interaction)
            }
            button.addInteraction(UIToolTipInteraction(defaultToolTip: tooltip))
        }
    }

    /// Opt-in micro-lift feedback for borderless pure-icon toolbar buttons (V20 §39).
    /// Transparent background in all states; hover scales only `imageView` by 1.08× and tints to `iconHoverTint`.
    @MainActor
    public static func applyPureIconHoverInteraction(
        to button: UIButton,
        tooltip: String,
        activeColorProvider: (() -> UIColor)? = nil
    ) {
        applyIconInteraction(to: button, tooltip: tooltip)
        button.backgroundColor = .clear
        if var cfg = button.configuration {
            cfg.background.backgroundColor = .clear
            cfg.background.strokeColor = .clear
            button.configuration = cfg
        }
        if #available(iOS 13.4, *) {
            for gr in (button.gestureRecognizers ?? []) where gr is SFPureIconHoverGestureRecognizer {
                button.removeGestureRecognizer(gr)
            }
            let hover = SFPureIconHoverGestureRecognizer(button: button, activeColorProvider: activeColorProvider)
            button.addGestureRecognizer(hover)
        }
    }

    /// Idempotently adds hover-tint feedback that PRESERVES the button's existing background
    /// (and `configuration.background`). Compatible with both plain `UIButton` (tintColor) and
    /// `UIButton.Configuration` (baseForegroundColor). Use for buttons that keep a background or a
    /// selected capsule; pure borderless icon buttons should use `applyPureIconHoverInteraction`.
    @MainActor
    public static func applyHoverTintInteraction(
        to button: UIButton,
        tooltip: String? = nil,
        scaleImage: Bool = true,
        activeColorProvider: (() -> UIColor)? = nil
    ) {
        applyNoPlatterHover(to: button)
        if let tooltip {
            button.accessibilityLabel = tooltip
            if #available(iOS 17.0, *) {
                for interaction in button.interactions where interaction is UIToolTipInteraction {
                    button.removeInteraction(interaction)
                }
                button.addInteraction(UIToolTipInteraction(defaultToolTip: tooltip))
            }
        }
        // Deliberately do NOT clear backgroundColor / configuration.background here.
        if #available(iOS 13.4, *) {
            for gr in (button.gestureRecognizers ?? []) where gr is SFPureIconHoverGestureRecognizer {
                button.removeGestureRecognizer(gr)
            }
            let hover = SFPureIconHoverGestureRecognizer(
                button: button,
                activeColorProvider: activeColorProvider,
                scaleImage: scaleImage
            )
            button.addGestureRecognizer(hover)
        }
    }

    /// Returns the number of SampiFolio hover-tint recognizers installed on `button`,
    /// excluding UIKit's internal `UIHoverGestureRecognizer` instances added by `isPointerInteractionEnabled`.
    @MainActor
    public static func hoverTintRecognizerCount(on button: UIButton) -> Int {
        guard #available(iOS 13.4, *) else { return 0 }
        return (button.gestureRecognizers ?? []).filter { $0 is SFPureIconHoverGestureRecognizer }.count
    }

    /// Shared symbol weight and scale for action controls, using the user's text size.
    public static var actionSymbolConfiguration: UIImage.SymbolConfiguration {
        UIImage.SymbolConfiguration(textStyle: .body, scale: .medium)
    }

    /// Shared appearance for text actions; callers choose semantic colors and constraints.
    public static func styleActionButton(_ button: UIButton) {
        button.titleLabel?.font = .preferredFont(forTextStyle: .subheadline)
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        button.titleLabel?.numberOfLines = 0
        button.titleLabel?.textAlignment = .center
        button.layer.cornerRadius = cornerControl
        button.layer.cornerCurve = .continuous
    }

    /// A quiet content surface for forms, results, and previews.
    public static func styleContentSurface(_ view: UIView) {
        view.backgroundColor = surfaceElevated
        view.layer.cornerRadius = cornerCard
        view.layer.cornerCurve = .continuous
        view.layer.borderWidth = 0
    }

    public static func sectionLabel(_ text: String) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = .preferredFont(forTextStyle: .headline)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = .label
        label.numberOfLines = 0
        return label
    }
    public static let cornerPill: CGFloat = 24
    public static let cornerPanel: CGFloat = 24
    public static let cornerCard: CGFloat = 14
    public static let cornerControl: CGFloat = 13

    // Global Brand Blue palette (Brief v1 §02, sRGB).
    // Light #007AFF brandAccent; #0059C7/#80BEFF brandText; #005FCC primaryFill for >= 4.5:1 white text.
    public static let brandAccent = UIColor { traits in
        if traits.userInterfaceStyle == .dark {
            return traits.accessibilityContrast == .high
                ? UIColor(red: 0xAE / 255.0, green: 0xD6 / 255.0, blue: 1.0, alpha: 1.0) // #AED6FF
                : UIColor(red: 0x40 / 255.0, green: 0x9C / 255.0, blue: 1.0, alpha: 1.0) // #409CFF
        }
        return traits.accessibilityContrast == .high
            ? UIColor(red: 0x00 / 255.0, green: 0x47 / 255.0, blue: 0x9E / 255.0, alpha: 1.0) // #00479E
            : UIColor(red: 0x00 / 255.0, green: 0x7A / 255.0, blue: 1.0, alpha: 1.0) // #007AFF
    }
    public static let brandText = UIColor { traits in
        if traits.userInterfaceStyle == .dark {
            return traits.accessibilityContrast == .high
                ? UIColor(red: 0xAE / 255.0, green: 0xD6 / 255.0, blue: 1.0, alpha: 1.0) // #AED6FF
                : UIColor(red: 0x80 / 255.0, green: 0xBE / 255.0, blue: 1.0, alpha: 1.0) // #80BEFF
        }
        return traits.accessibilityContrast == .high
            ? UIColor(red: 0x00 / 255.0, green: 0x47 / 255.0, blue: 0x9E / 255.0, alpha: 1.0) // #00479E
            : UIColor(red: 0x00 / 255.0, green: 0x59 / 255.0, blue: 0xC7 / 255.0, alpha: 1.0) // #0059C7
    }
    public static let primaryFill = UIColor(red: 0x00 / 255.0, green: 0x5F / 255.0, blue: 0xCC / 255.0, alpha: 1.0) // #005FCC
    public static let primaryFillPressed = UIColor(red: 0x00 / 255.0, green: 0x49 / 255.0, blue: 0x9E / 255.0, alpha: 1.0)
    public static let selectionFill = UIColor { traits in
        if traits.userInterfaceStyle == .dark {
            return UIColor(red: 0x40 / 255.0, green: 0x9C / 255.0, blue: 1.0, alpha: 0.20)
        }
        return UIColor(red: 0x00 / 255.0, green: 0x7A / 255.0, blue: 1.0, alpha: 0.11)
    }
    public static let accent = brandAccent
    public static let switchTint = brandAccent
    // Unified neutral cool-charcoal dark scale (V16 §II.1):
    // formBackground: #121417 / #F2F3F1, workspace: #16181C / #EAE9E4,
    // surfaceElevated: #23262C / #FFFFFF, surfaceSecondary: white@8% / black@5%,
    // hairlineBorder: white@10% / black@8%.
    public static let workspace = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0x16 / 255.0, green: 0x18 / 255.0, blue: 0x1C / 255.0, alpha: 1.0)
            : UIColor(red: 0xEA / 255.0, green: 0xE9 / 255.0, blue: 0xE4 / 255.0, alpha: 1.0)
    }
    public static let formBackground = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0x12 / 255.0, green: 0x14 / 255.0, blue: 0x17 / 255.0, alpha: 1.0)
            : UIColor(red: 0xF2 / 255.0, green: 0xF3 / 255.0, blue: 0xF1 / 255.0, alpha: 1.0)
    }

    /// Keep existing titles, images and state-specific colors when applying directional padding.
    public static func padButton(_ button: UIButton, vertical: CGFloat, horizontal: CGFloat) {
        let font = button.titleLabel?.font
        var config = button.configuration ?? .plain()
        config.contentInsets = .init(top: vertical, leading: horizontal, bottom: vertical, trailing: horizontal)
        config.titleLineBreakMode = (button.titleLabel?.numberOfLines ?? 1) == 1 ? .byTruncatingTail : .byWordWrapping
        if let font {
            config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var result = incoming
                result.font = font
                return result
            }
        }
        button.configuration = config
    }

    public static func styleInput(_ field: UITextField) {
        field.borderStyle = .none
        field.backgroundColor = .tertiarySystemFill
        field.layer.cornerCurve = .continuous
        field.layer.cornerRadius = cornerControl
        field.tintColor = accent
        field.font = .preferredFont(forTextStyle: .subheadline)
        field.adjustsFontForContentSizeCategory = true
        field.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 12, height: 1))
        field.leftViewMode = .always
        field.rightView = UIView(frame: CGRect(x: 0, y: 0, width: 10, height: 1))
        field.rightViewMode = .unlessEditing
        let minimum = field.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
        minimum.priority = .defaultHigh
        minimum.isActive = true
    }

    public static func styleForm(_ view: UIView) {
        view.backgroundColor = formBackground
        view.tintColor = accent
        view.directionalLayoutMargins = .init(top: 16, leading: 20, bottom: 20, trailing: 20)
    }

    /// Wraps adjacent floating controls in a native `UIGlassContainerEffect` on iOS 26+,
    /// falling back to a plain transparent `UIView` on older systems or when Reduce Transparency is on.
    @MainActor
    public static func makeGlassContainer(spacing: CGFloat = 10) -> (container: UIView, contentView: UIView) {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *), !UIAccessibility.isReduceTransparencyEnabled {
            let effect = UIGlassContainerEffect()
            effect.spacing = spacing
            let view = UIVisualEffectView(effect: effect)
            view.translatesAutoresizingMaskIntoConstraints = false
            return (view, view.contentView)
        }
        #endif
        let plain = UIView()
        plain.translatesAutoresizingMaskIntoConstraints = false
        plain.backgroundColor = .clear
        return (plain, plain)
    }

    /// A single material behind floating controls. Keep embedded content and document pixels unfiltered.
    @MainActor
    @discardableResult
    public static func addGlass(to host: UIView, shape: GlassShape, interactive: Bool = false) -> UIVisualEffectView {
        let glass = SFGlassMaterialView(interactive: interactive, shape: shape, showsFallbackBorder: false)
        glass.isUserInteractionEnabled = false
        glass.frame = host.bounds
        glass.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.insertSubview(glass, at: 0)
        return glass
    }
    public static let accentIndigo = UIColor.systemIndigo
    public static let accentTeal = UIColor.systemTeal
    public static let accentAmber = UIColor.systemOrange
    public static let accentViolet = UIColor.systemPurple
    public static let accentRose = UIColor.systemPink

    public static let accentSoft = selectionFill

    /// Dynamic adaptive frosted surface (pure white in Light, neutral charcoal #23262C in Dark).
    public static let surfaceLight = UIColor.secondarySystemBackground

    public static let surfaceElevated = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0x23 / 255.0, green: 0x26 / 255.0, blue: 0x2C / 255.0, alpha: 1.0)
            : UIColor.white
    }

    public static let surfaceSecondary = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor.white.withAlphaComponent(0.08)
            : UIColor.black.withAlphaComponent(0.05)
    }

    public static let hairlineBorder = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor.white.withAlphaComponent(0.10)
            : UIColor.black.withAlphaComponent(0.08)
    }

    public static let subtleFill = surfaceSecondary

    public static let inkPalette: [UInt32] = [
        0xFF0F172A, // 曜石黑
        0xFF1D4ED8, // 教学蓝
        0xFFDC2626, // 批注红
        0xFF059669, // 松针绿
        0xFF7C3AED, // 鸢尾紫
        0xFFD97706  // 琥珀橙
    ]

    /// Applies soft, Apple-like ambient floating elevation shadow.
    public static func applyFloatingShadow(to view: UIView, opacity: Float = 0.10, radius: CGFloat = 18, offsetY: CGFloat = 6) {
        view.layer.shadowColor = UIColor(red: 0.06, green: 0.09, blue: 0.16, alpha: 1.0).cgColor
        view.layer.shadowOpacity = opacity
        view.layer.shadowRadius = radius
        view.layer.shadowOffset = CGSize(width: 0, height: offsetY)
        view.layer.masksToBounds = false
    }

    /// Builds a `UIColor` tagged in named `CGColorSpace.sRGB` from straight `0xAARRGGBB`.
    public static func uiColor(argb: UInt32, forceOpaque: Bool = false) -> UIColor {
        let effective = forceOpaque ? (0xFF000000 | (argb & 0x00FFFFFF)) : argb
        if let cg = SFColorSpace.cgColor(argb: effective) {
            return UIColor(cgColor: cg)
        }
        let t = SFColorUtil.rgbaTuple(argb: effective)
        return UIColor(red: CGFloat(t.0), green: CGFloat(t.1), blue: CGFloat(t.2), alpha: CGFloat(t.3))
    }

    /// Resolves `color` against `traitCollection` and converts strictly to named sRGB `0xAARRGGBB`.
    /// Returns `nil` for pattern colors, invalid/non-finite components, or conversion failures.
    public static func argb(from color: UIColor, traitCollection: UITraitCollection, forceOpaque: Bool = false) -> UInt32? {
        let resolved = color.resolvedColor(with: traitCollection)
        guard let packed = SFColorSpace.argb(from: resolved.cgColor) else { return nil }
        return forceOpaque ? (0xFF000000 | (packed & 0x00FFFFFF)) : packed
    }

    /// Returns a `UIGraphicsImageRendererFormat` pinned to `.standard` range.
    public static func makeSRGBRendererFormat(scale: CGFloat = 0, opaque: Bool = false) -> UIGraphicsImageRendererFormat {
        let fmt = UIGraphicsImageRendererFormat()
        fmt.preferredRange = .standard
        fmt.opaque = opaque
        if scale > 0 { fmt.scale = scale }
        return fmt
    }

    /// Renders UIKit/CoreGraphics drawing commands directly into an 8-bit named `CGColorSpace.sRGB` bitmap
    /// using top-left UIKit coordinates.
    public static func renderSRGBImage(
        size: CGSize,
        scale: CGFloat = 2.0,
        opaque: Bool = false,
        draw: (CGContext) -> Void
    ) -> UIImage? {
        guard size.width > 0, size.height > 0, scale.isFinite, scale > 0 else { return nil }
        let s = max(1.0, scale)
        let pxW = max(1, Int((size.width * s).rounded()))
        let pxH = max(1, Int((size.height * s).rounded()))
        guard let ctx = SFColorSpace.makeSRGBContext(
            width: pxW,
            height: pxH,
            alphaInfo: opaque ? .noneSkipLast : .premultipliedLast
        ) else {
            return nil
        }
        ctx.translateBy(x: 0, y: CGFloat(pxH))
        ctx.scaleBy(x: s, y: -s)
        UIGraphicsPushContext(ctx)
        defer { UIGraphicsPopContext() }
        draw(ctx)
        return ctx.makeImage().map { UIImage(cgImage: $0, scale: s, orientation: .up) }
    }

    /// Creates a crisp soft-tinted icon badge (28–36pt) matching modern iPadOS / Goodnotes styling.
    public static func makeIconBadge(symbol: String, tint: UIColor, size: CGFloat = 34) -> UIView {
        let box = UIView()
        box.backgroundColor = tint.withAlphaComponent(0.12)
        box.layer.cornerRadius = size * 0.28
        box.layer.cornerCurve = .continuous
        box.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            box.widthAnchor.constraint(equalToConstant: size),
            box.heightAnchor.constraint(equalToConstant: size)
        ])
        let icon = UIImageView(image: UIImage(systemName: symbol))
        icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: size * 0.44, weight: .semibold, scale: .medium)
        icon.tintColor = tint
        icon.contentMode = .scaleAspectFit
        icon.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(icon)
        NSLayoutConstraint.activate([
            icon.centerXAnchor.constraint(equalTo: box.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: box.centerYAnchor)
        ])
        return box
    }
}

/// Keeps related actions readable in narrow panels and accessibility text sizes.
public final class SFAdaptiveActionStack: UIStackView {
    public var minimumHorizontalWidth: CGFloat = 460

    public override func layoutSubviews() {
        let nextAxis: NSLayoutConstraint.Axis = bounds.width < minimumHorizontalWidth || traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? .vertical : .horizontal
        if axis != nextAxis { axis = nextAxis }
        super.layoutSubviews()
    }
}

/// Pure UIKit frosted glass floating pill container with continuous corner curve,
/// delicate hairline border, and soft ambient drop shadow.
public final class SFFloatingPillView: UIView {
    public let contentStack = UIStackView()
    private let blurView = SFGlassMaterialView(interactive: false, shape: .capsule)

    public init(axis: NSLayoutConstraint.Axis = .horizontal) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        backgroundColor = .clear
        layer.cornerRadius = SFDesignTokens.cornerPill
        layer.cornerCurve = .continuous
        if !SFDesignTokens.usesNativeGlass {
            SFDesignTokens.applyFloatingShadow(to: self, opacity: 0.06, radius: 14, offsetY: 4)
        }

        blurView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(blurView)

        contentStack.axis = axis
        contentStack.alignment = .center
        contentStack.spacing = 4
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        blurView.contentView.addSubview(contentStack)

        NSLayoutConstraint.activate([
            blurView.topAnchor.constraint(equalTo: topAnchor),
            blurView.bottomAnchor.constraint(equalTo: bottomAnchor),
            blurView.leadingAnchor.constraint(equalTo: leadingAnchor),
            blurView.trailingAnchor.constraint(equalTo: trailingAnchor),

            contentStack.topAnchor.constraint(equalTo: blurView.contentView.topAnchor, constant: 3),
            contentStack.bottomAnchor.constraint(equalTo: blurView.contentView.bottomAnchor, constant: -3),
            contentStack.leadingAnchor.constraint(equalTo: blurView.contentView.leadingAnchor, constant: 4),
            contentStack.trailingAnchor.constraint(equalTo: blurView.contentView.trailingAnchor, constant: -4)
        ])
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        let r = min(bounds.height * 0.5, SFDesignTokens.cornerPill)
        layer.cornerRadius = r
        if !SFDesignTokens.usesNativeGlass {
            SFDesignTokens.configureGlassShape(blurView, shape: .capsule)
        }
    }

    public override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        blurView.refreshMaterial()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }
}

@available(iOS 13.4, *)
@MainActor
private final class SFPureIconHoverGestureRecognizer: UIHoverGestureRecognizer {
    private weak var hostButton: UIButton?
    private let activeColorProvider: (() -> UIColor)?
    private let scaleImage: Bool
    private let defaultBaseColor: UIColor
    private var isHovered = false

    init(button: UIButton, activeColorProvider: (() -> UIColor)?, scaleImage: Bool = true) {
        self.hostButton = button
        self.activeColorProvider = activeColorProvider
        self.scaleImage = scaleImage
        self.defaultBaseColor = Self.currentForeground(button) ?? .label
        super.init(target: nil, action: nil)
        addTarget(self, action: #selector(handleHover))
    }

    @objc private func handleHover() {
        guard let btn = hostButton else { return }
        switch state {
        case .began:
            guard btn.isEnabled, btn.window != nil else { return }
            isHovered = true
            let dur: TimeInterval = UIAccessibility.isReduceMotionEnabled ? 0 : 0.15
            let targetTint = SFDesignTokens.iconHoverTint.resolvedColor(with: btn.traitCollection)
            UIView.animate(withDuration: dur, delay: 0, options: [.beginFromCurrentState, .curveEaseOut, .allowUserInteraction]) {
                Self.applyForeground(targetTint, to: btn)
                if self.scaleImage && !UIAccessibility.isReduceMotionEnabled {
                    btn.imageView?.transform = CGAffineTransform(scaleX: 1.08, y: 1.08)
                }
            }
        case .changed:
            if !btn.isEnabled || btn.window == nil {
                restore(btn)
            }
        default:
            restore(btn)
        }
    }

    private func restore(_ btn: UIButton) {
        guard isHovered || btn.imageView?.transform != .identity else { return }
        isHovered = false
        let baseTint = (activeColorProvider?() ?? defaultBaseColor).resolvedColor(with: btn.traitCollection)
        let dur: TimeInterval = UIAccessibility.isReduceMotionEnabled ? 0 : 0.15
        UIView.animate(withDuration: dur, delay: 0, options: [.beginFromCurrentState, .curveEaseOut, .allowUserInteraction]) {
            Self.applyForeground(baseTint, to: btn)
            btn.imageView?.transform = .identity
        }
    }

    /// Reads the button's current foreground color (configuration baseForegroundColor or tintColor).
    private static func currentForeground(_ btn: UIButton) -> UIColor? {
        if let cfg = btn.configuration {
            return cfg.baseForegroundColor
        }
        return btn.tintColor
    }

    /// Applies a foreground color, honoring `UIButton.Configuration.baseForegroundColor`.
    private static func applyForeground(_ color: UIColor, to btn: UIButton) {
        if var cfg = btn.configuration {
            cfg.baseForegroundColor = color
            btn.configuration = cfg
        } else {
            btn.tintColor = color
        }
    }
}
