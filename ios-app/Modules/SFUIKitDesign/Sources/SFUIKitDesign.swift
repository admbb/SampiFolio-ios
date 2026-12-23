import UIKit

/// Refined pure-UIKit design tokens with frosted glass surfaces, calm harmonious accents,
/// continuous Apple curves, and soft ambient elevation (zero SwiftUI).
public enum SFDesignTokens {
    public static let cornerPill: CGFloat = 24
    public static let cornerPanel: CGFloat = 22
    public static let cornerCard: CGFloat = 14
    public static let cornerControl: CGFloat = 10

    // Primary & harmonious muted teaching accents
    public static let accentBlue = UIColor(red: 0.145, green: 0.388, blue: 0.922, alpha: 1.0)      // #2563EB
    public static let accentIndigo = UIColor(red: 0.310, green: 0.275, blue: 0.898, alpha: 1.0)    // #4F46E5
    public static let accentTeal = UIColor(red: 0.051, green: 0.580, blue: 0.533, alpha: 1.0)      // #0D9488
    public static let accentAmber = UIColor(red: 0.851, green: 0.467, blue: 0.024, alpha: 1.0)     // #D97706
    public static let accentViolet = UIColor(red: 0.486, green: 0.227, blue: 0.929, alpha: 1.0)    // #7C3AED
    public static let accentRose = UIColor(red: 0.882, green: 0.114, blue: 0.282, alpha: 1.0)      // #E11D48

    public static let accentSoft = accentBlue.withAlphaComponent(0.11)

    /// Dynamic adaptive frosted surface (pure warm white in Light, deep slate in Dark).
    public static let surfaceLight = UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(red: 0.125, green: 0.145, blue: 0.185, alpha: 0.90)
            : UIColor(red: 0.996, green: 0.996, blue: 0.998, alpha: 0.92)
    }

    public static let surfaceElevated = UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(red: 0.155, green: 0.175, blue: 0.220, alpha: 0.96)
            : UIColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.98)
    }

    public static let surfaceDark = UIColor(red: 0.11, green: 0.13, blue: 0.17, alpha: 0.90)

    public static let hairlineBorder = UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor.white.withAlphaComponent(0.14)
            : UIColor.black.withAlphaComponent(0.075)
    }

    public static let subtleFill = UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor.white.withAlphaComponent(0.08)
            : UIColor.black.withAlphaComponent(0.045)
    }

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
        let icon = UIImageView(image: UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: size * 0.44, weight: .semibold)))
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

/// Pure UIKit frosted glass floating pill container with continuous corner curve,
/// delicate hairline border, and soft ambient drop shadow.
public final class SFFloatingPillView: UIView {
    public let contentStack = UIStackView()
    private let blurView = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterial))
    private let borderLayer = CALayer()

    public init(axis: NSLayoutConstraint.Axis = .horizontal) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        backgroundColor = .clear
        layer.cornerRadius = SFDesignTokens.cornerPill
        layer.cornerCurve = .continuous
        SFDesignTokens.applyFloatingShadow(to: self, opacity: 0.11, radius: 18, offsetY: 6)

        blurView.translatesAutoresizingMaskIntoConstraints = false
        blurView.clipsToBounds = true
        blurView.layer.cornerRadius = SFDesignTokens.cornerPill
        blurView.layer.cornerCurve = .continuous
        blurView.layer.borderWidth = 0.6
        blurView.layer.borderColor = SFDesignTokens.hairlineBorder.resolvedColor(with: traitCollection).cgColor
        addSubview(blurView)

        let tintOverlay = UIView()
        tintOverlay.translatesAutoresizingMaskIntoConstraints = false
        tintOverlay.backgroundColor = SFDesignTokens.surfaceLight.withAlphaComponent(0.45)
        tintOverlay.isUserInteractionEnabled = false
        blurView.contentView.addSubview(tintOverlay)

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

            tintOverlay.topAnchor.constraint(equalTo: blurView.contentView.topAnchor),
            tintOverlay.bottomAnchor.constraint(equalTo: blurView.contentView.bottomAnchor),
            tintOverlay.leadingAnchor.constraint(equalTo: blurView.contentView.leadingAnchor),
            tintOverlay.trailingAnchor.constraint(equalTo: blurView.contentView.trailingAnchor),

            contentStack.topAnchor.constraint(equalTo: blurView.contentView.topAnchor, constant: 5),
            contentStack.bottomAnchor.constraint(equalTo: blurView.contentView.bottomAnchor, constant: -5),
            contentStack.leadingAnchor.constraint(equalTo: blurView.contentView.leadingAnchor, constant: 7),
            contentStack.trailingAnchor.constraint(equalTo: blurView.contentView.trailingAnchor, constant: -7)
        ])
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        let r = min(bounds.height * 0.5, SFDesignTokens.cornerPill)
        layer.cornerRadius = r
        blurView.layer.cornerRadius = r
    }

    public override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        blurView.layer.borderColor = SFDesignTokens.hairlineBorder.resolvedColor(with: traitCollection).cgColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }
}
