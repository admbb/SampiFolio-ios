import UIKit

/// Reusable `UIVisualEffectView` that responds dynamically to Reduce Transparency,
/// keeping a single material layer without double-stacking blurs.
@MainActor
public final class SFGlassMaterialView: UIVisualEffectView {
    private let interactive: Bool
    private let fallbackColor: UIColor
    public private(set) var shape: SFDesignTokens.GlassShape?
    public let glassStyle: SFDesignTokens.GlassStyle
    private let showsFallbackBorder: Bool

    public init(
        interactive: Bool = false,
        shape: SFDesignTokens.GlassShape? = nil,
        style: SFDesignTokens.GlassStyle = .regular,
        fallbackColor: UIColor = .secondarySystemBackground,
        showsFallbackBorder: Bool = true
    ) {
        self.interactive = interactive
        self.shape = shape
        self.glassStyle = style
        self.fallbackColor = fallbackColor
        self.showsFallbackBorder = showsFallbackBorder
        super.init(effect: nil)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(refreshMaterial),
            name: UIAccessibility.reduceTransparencyStatusDidChangeNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(refreshMaterial),
            name: SFDesignTokens.glassRefractionDidChangeNotification,
            object: nil
        )
        if #available(iOS 17.0, *) {
            registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) { (view: SFGlassMaterialView, _) in
                view.refreshMaterial()
            }
        }
        refreshMaterial()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    /// Updates the stored glass shape on the main thread only when the shape or radius changes (V10 §15.2).
    public func updateShape(_ newShape: SFDesignTokens.GlassShape) {
        guard shape != newShape else { return }
        shape = newShape
        SFDesignTokens.configureGlassShape(self, shape: newShape)
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        if let shape, !SFDesignTokens.usesNativeGlass || UIAccessibility.isReduceTransparencyEnabled {
            SFDesignTokens.configureGlassShape(self, shape: shape)
        }
    }

    public override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle
            || previousTraitCollection?.accessibilityContrast != traitCollection.accessibilityContrast {
            refreshMaterial()
        }
    }

    @objc public func refreshMaterial() {
        let opaque = UIAccessibility.isReduceTransparencyEnabled
        effect = opaque ? nil : SFDesignTokens.floatingControlEffect(
            interactive: interactive,
            style: glassStyle,
            traitCollection: traitCollection
        )
        contentView.backgroundColor = opaque ? fallbackColor.resolvedColor(with: traitCollection) : .clear
        if let shape {
            SFDesignTokens.configureGlassShape(self, shape: shape)
            if opaque {
                clipsToBounds = true
                layer.cornerCurve = .continuous
                layer.shadowPath = nil
                switch shape {
                case .capsule:
                    layer.mask = nil
                    layer.cornerRadius = min(bounds.width, bounds.height) * 0.5
                    layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMaxYCorner]
                case .rounded(let radius):
                    layer.mask = nil
                    layer.cornerRadius = radius
                    layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMaxYCorner]
                case .leftCorners(let radius):
                    layer.mask = nil
                    layer.cornerRadius = radius
                    layer.maskedCorners = [.layerMinXMinYCorner, .layerMinXMaxYCorner]
                case .rightCorners(let radius):
                    layer.mask = nil
                    layer.cornerRadius = radius
                    layer.maskedCorners = [.layerMaxXMinYCorner, .layerMaxXMaxYCorner]
                case .topCorners(let radius):
                    layer.mask = nil
                    layer.cornerRadius = radius
                    layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
                case .topRightCorner(let radius):
                    layer.mask = nil
                    layer.cornerRadius = radius
                    layer.maskedCorners = [.layerMaxXMinYCorner]
                case .corners:
                    // Handled by `SFDesignTokens.configureGlassShape` with reused CAShapeLayer mask.
                    break
                }
            }
        }
        let needsBorder = showsFallbackBorder && (opaque || !SFDesignTokens.usesNativeGlass)
        layer.borderWidth = needsBorder ? (1 / max(1, traitCollection.displayScale)) : 0
        layer.borderColor = needsBorder ? SFDesignTokens.hairlineBorder.resolvedColor(with: traitCollection).cgColor : nil
    }
}

/// Shared UIKit building blocks matching the `AppSettingsViewController` Liquid Glass benchmark.
@MainActor
public enum SFGlassComponents {
    public static func style(
        _ label: UILabel,
        _ font: UIFont.TextStyle,
        weight: UIFont.Weight = .regular,
        color: UIColor = .label
    ) {
        let base = UIFont.preferredFont(
            forTextStyle: font,
            compatibleWith: UITraitCollection(preferredContentSizeCategory: .large)
        ).pointSize
        label.font = UIFontMetrics(forTextStyle: font).scaledFont(for: .systemFont(ofSize: base, weight: weight))
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 0
        label.textColor = color
    }

    public static func label(
        _ text: String,
        _ font: UIFont.TextStyle,
        weight: UIFont.Weight = .regular,
        color: UIColor = .label
    ) -> UILabel {
        let result = UILabel()
        result.text = text
        style(result, font, weight: weight, color: color)
        return result
    }

    public static func vertical(_ items: [UIView], gap: CGFloat) -> UIStackView {
        let stack = UIStackView(arrangedSubviews: items)
        stack.axis = .vertical
        stack.spacing = gap
        return stack
    }

    public static func padded(_ view: UIView, top: CGFloat, leading: CGFloat = 16, bottom: CGFloat, trailing: CGFloat = 16) -> UIStackView {
        let stack = UIStackView(arrangedSubviews: [view])
        stack.isLayoutMarginsRelativeArrangement = true
        stack.directionalLayoutMargins = .init(top: top, leading: leading, bottom: bottom, trailing: trailing)
        return stack
    }

    public static func symbol(_ name: String, tint: UIColor = .label, width: CGFloat = 22) -> UIImageView {
        let image = UIImageView(image: UIImage(systemName: name, withConfiguration: SFDesignTokens.actionSymbolConfiguration))
        image.contentMode = .scaleAspectFit
        image.tintColor = tint
        image.widthAnchor.constraint(equalToConstant: width).isActive = true
        return image
    }

    public static func section(_ text: String, icon: String? = nil, tint: UIColor = .label) -> UIView {
        let heading = label(text, .subheadline, weight: .semibold)
        heading.accessibilityTraits = .header
        let views: [UIView] = icon.map { [symbol($0, tint: tint), heading] } ?? [heading]
        let row = UIStackView(arrangedSubviews: views)
        row.alignment = .center
        row.spacing = 9
        return row
    }

    public static func separator(leading: CGFloat = 50, trailing: CGFloat = -16, displayScale: CGFloat = 2) -> UIView {
        let inset = UIView()
        let line = UIView()
        line.translatesAutoresizingMaskIntoConstraints = false
        line.backgroundColor = .separator
        inset.addSubview(line)
        NSLayoutConstraint.activate([
            line.leadingAnchor.constraint(equalTo: inset.leadingAnchor, constant: leading),
            line.trailingAnchor.constraint(equalTo: inset.trailingAnchor, constant: trailing),
            line.topAnchor.constraint(equalTo: inset.topAnchor),
            line.bottomAnchor.constraint(equalTo: inset.bottomAnchor),
            line.heightAnchor.constraint(equalToConstant: 1 / max(1, displayScale))
        ])
        return inset
    }

    /// Translucent grouped card matching `AppSettingsViewController` (`cornerRadius = 20`, 0.83 alpha).
    public static func card(_ rows: [UIView], separatorLeading: CGFloat = 50, displayScale: CGFloat = 2) -> UIView {
        let stack = vertical([], gap: 0)
        stack.layer.cornerRadius = SFDesignTokens.cornerCard
        SFDesignTokens.setBorder(stack)
        stack.layer.cornerCurve = .continuous
        stack.clipsToBounds = true
        stack.backgroundColor = UIColor { traits in
            let color = UIColor.secondarySystemGroupedBackground.resolvedColor(with: traits)
            return color.withAlphaComponent(traits.accessibilityContrast == .high || UIAccessibility.isReduceTransparencyEnabled ? 1 : 0.83)
        }
        for (index, row) in rows.enumerated() {
            if index > 0 {
                stack.addArrangedSubview(separator(leading: separatorLeading, displayScale: displayScale))
            }
            stack.addArrangedSubview(row)
        }
        return stack
    }

    public static func row(
        _ text: String,
        icon: String,
        iconTint: UIColor = .label,
        subtitle: String? = nil,
        accessory: UIView
    ) -> UIStackView {
        let title = label(text, .body)
        title.isAccessibilityElement = false
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let textView: UIView
        if let subtitle, !subtitle.isEmpty {
            let sub = label(subtitle, .footnote, color: .secondaryLabel)
            sub.isAccessibilityElement = false
            textView = vertical([title, sub], gap: 2)
        } else {
            textView = title
        }
        accessory.setContentCompressionResistancePriority(.required, for: .horizontal)
        accessory.setContentHuggingPriority(.required, for: .horizontal)
        let stack = UIStackView(arrangedSubviews: [symbol(icon, tint: iconTint), textView, accessory])
        stack.spacing = 12
        stack.alignment = .center
        stack.heightAnchor.constraint(greaterThanOrEqualToConstant: 52).isActive = true
        return padded(stack, top: 10, leading: 16, bottom: 10, trailing: 16)
    }

    public static func toggle(
        _ text: String,
        icon: String,
        iconTint: UIColor = .label,
        subtitle: String? = nil,
        value: Bool,
        hint: String,
        changed: @escaping (Bool) -> Void
    ) -> UIView {
        let control = UISwitch()
        control.isOn = value
        control.onTintColor = SFDesignTokens.switchTint
        control.accessibilityLabel = text
        control.accessibilityHint = hint
        control.addAction(UIAction { [weak control] _ in
            if let control { changed(control.isOn) }
        }, for: .valueChanged)
        return row(text, icon: icon, iconTint: iconTint, subtitle: subtitle, accessory: control)
    }

    public static func navigation(
        _ text: String,
        icon: String,
        iconTint: UIColor = .label,
        subtitle: String? = nil,
        onTap: @escaping () -> Void
    ) -> UIButton {
        let button = SFDesignTokens.button()
        button.accessibilityLabel = text
        if let subtitle, !subtitle.isEmpty {
            button.accessibilityHint = subtitle
        }
        let arrow = UIImageView(image: UIImage(
            systemName: "chevron.right",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        ))
        arrow.tintColor = .tertiaryLabel
        let content = row(text, icon: icon, iconTint: iconTint, subtitle: subtitle, accessory: arrow)
        content.isUserInteractionEnabled = false
        content.translatesAutoresizingMaskIntoConstraints = false
        button.addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: button.topAnchor),
            content.bottomAnchor.constraint(equalTo: button.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: button.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: button.trailingAnchor)
        ])
        button.configurationUpdateHandler = { button in content.alpha = button.isHighlighted ? 0.5 : 1 }
        button.addAction(UIAction { _ in onTap() }, for: .touchUpInside)
        return button
    }

    public static func action(_ text: String, icon: String? = nil, run: @escaping () -> Void) -> UIButton {
        var config = UIButton.Configuration.gray()
        config.cornerStyle = .capsule
        config.baseForegroundColor = .label
        config.title = text
        config.buttonSize = .small
        config.titleLineBreakMode = .byWordWrapping
        config.image = icon.flatMap { UIImage(systemName: $0) }
        config.imagePadding = 5
        let button = SFDesignTokens.button(configuration: config, primaryAction: UIAction { _ in run() })
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        return button
    }

    public static func escapeKeyCommand(action: Selector) -> UIKeyCommand {
        UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: action)
    }
}
