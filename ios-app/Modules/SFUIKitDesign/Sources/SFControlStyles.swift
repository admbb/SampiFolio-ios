import UIKit

public extension SFDesignTokens {
    static let ink = UIColor(red: 29 / 255.0, green: 39 / 255.0, blue: 59 / 255.0, alpha: 1)
    static let actionFill = UIColor { traits in
        traits.userInterfaceStyle == .dark ? brandAccent.resolvedColor(with: traits) : ink
    }
    // White on the light blue dark-mode accent is only 2.83:1.
    static let onActionFill = UIColor { $0.userInterfaceStyle == .dark ? ink : .white }
    static let actionFillPressed = UIColor { traits in
        if traits.userInterfaceStyle == .dark {
            return traits.accessibilityContrast == .high
                ? UIColor(red: 0.60, green: 0.78, blue: 1, alpha: 1)
                : UIColor(red: 0.22, green: 0.57, blue: 0.95, alpha: 1)
        }
        return UIColor(red: 0.06, green: 0.09, blue: 0.14, alpha: 1)
    }
    static let recessed = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? surfaceSecondary.resolvedColor(with: traits)
            : UIColor(red: 239 / 255.0, green: 241 / 255.0, blue: 243 / 255.0, alpha: 1)
    }
    static let warmCard = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? surfaceElevated.resolvedColor(with: traits)
            : UIColor(red: 0.969, green: 0.973, blue: 0.965, alpha: 1)
    }
    static let headerButtonFill = UIColor.label.withAlphaComponent(0.06)

    @MainActor static func button(type: UIButton.ButtonType = .system) -> UIButton {
        let button = UIButton(type: type)
        applyNoPlatterHover(to: button)
        return button
    }

    @MainActor static func button(configuration: UIButton.Configuration, primaryAction: UIAction? = nil) -> UIButton {
        let button = UIButton(configuration: configuration, primaryAction: primaryAction)
        applyNoPlatterHover(to: button)
        return button
    }

    @MainActor static func compactButton(type: UIButton.ButtonType = .system) -> UIButton {
        let button = SFCompactButton(type: type)
        applyNoPlatterHover(to: button)
        return button
    }

    @MainActor static func styleHeaderAction(_ button: UIButton, symbol: String, label: String) {
        let config = UIImage.SymbolConfiguration(pointSize: 14, weight: .medium)
        button.setImage(UIImage(systemName: symbol, withConfiguration: config), for: .normal)
        button.tintColor = .label
        button.backgroundColor = headerButtonFill
        button.layer.cornerRadius = 16
        button.layer.cornerCurve = .continuous
        applyIconInteraction(to: button, tooltip: label)
    }

    @MainActor static func styleToolTitle(_ title: UILabel) {
        title.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: .systemFont(ofSize: 15, weight: .semibold))
        title.adjustsFontForContentSizeCategory = true
        title.adjustsFontSizeToFitWidth = true
        title.minimumScaleFactor = 0.75
        title.textColor = .label
        title.accessibilityTraits = .header
        title.lineBreakMode = .byTruncatingTail
    }

    enum ActionRole { case primary, secondary, destructive }

    @MainActor static func actionConfiguration(_ title: String, role: ActionRole) -> UIButton.Configuration {
        var config = UIButton.Configuration.filled()
        config.title = title
        config.cornerStyle = .capsule
        config.titleLineBreakMode = .byWordWrapping
        config.contentInsets = .init(top: 7, leading: 14, bottom: 7, trailing: 14)
        switch role {
        case .primary:
            config.baseBackgroundColor = actionFill
            config.baseForegroundColor = onActionFill
        case .secondary:
            config.baseBackgroundColor = surfaceSecondary
            config.baseForegroundColor = .label
        case .destructive:
            config.baseBackgroundColor = UIColor.systemRed.withAlphaComponent(0.12)
            config.baseForegroundColor = .systemRed
        }
        return config
    }

    @MainActor static func endTextEditing(in view: UIView) -> Bool {
        if view.isFirstResponder && (view is UIKeyInput || NSStringFromClass(type(of: view)).contains("WKContentView")) {
            view.resignFirstResponder()
            return true
        }
        return view.subviews.contains { endTextEditing(in: $0) }
    }

    @MainActor static func styleEmptyState(_ label: UILabel, text: String) {
        label.text = text
        label.font = .preferredFont(forTextStyle: .callout)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = .secondaryLabel
        label.textAlignment = .center
        label.numberOfLines = 0
    }

    /// Reuse one binding per view, including when the selection changes or a cell is reused.
    @MainActor static func setBorder(_ view: UIView, color: UIColor = hairlineBorder, width: CGFloat = 0.5) {
        let binding: SFBorderBinding
        if let existing = view.subviews.first(where: { $0 is SFBorderBinding }) as? SFBorderBinding {
            binding = existing
        } else {
            binding = SFBorderBinding()
            view.addSubview(binding)
        }
        binding.color = color
        view.layer.borderWidth = width
        binding.refresh()
    }
}

/// Keep the binding in the target's trait environment, without retaining the target.
private final class SFBorderBinding: UIView {
    var color: UIColor = .clear

    override init(frame: CGRect) {
        super.init(frame: frame)
        // Keep unhidden so iOS 17+ propagates trait changes and invokes registerForTraitChanges.
        alpha = 0
        backgroundColor = .clear
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        if #available(iOS 17.0, *) {
            registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) {
                (binding: SFBorderBinding, _) in binding.refresh()
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        refresh()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if #unavailable(iOS 17.0) { refresh() }
    }

    func refresh() {
        guard let host = superview else { return }
        host.layer.borderColor = color.resolvedColor(with: host.traitCollection).cgColor
    }
}

/// Extend into free space only. A neighbouring control owns its bounds and its half of the gap.
private final class SFCompactButton: UIButton {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        if super.point(inside: point, with: event) { return true }
        let region = bounds.insetBy(dx: min(0, (bounds.width - 44) / 2), dy: min(0, (bounds.height - 44) / 2))
        guard region.contains(point), let parent = superview else { return false }
        let p = convert(point, to: parent)
        func distance(_ rect: CGRect) -> CGFloat {
            let dx = max(0, max(rect.minX - p.x, p.x - rect.maxX))
            let dy = max(0, max(rect.minY - p.y, p.y - rect.maxY))
            return dx * dx + dy * dy
        }
        let own = distance(frame)
        return !parent.subviews.contains { other in
            guard other !== self, !other.isHidden, other.alpha > 0.01, other.isUserInteractionEnabled else { return false }
            if other.frame.contains(p) { return true }
            guard other is UIControl || other.gestureRecognizers?.isEmpty == false else { return false }
            let gap = distance(other.frame)
            return gap < own || (gap == own && (other.frame.minX < frame.minX ||
                (other.frame.minX == frame.minX && other.frame.minY < frame.minY)))
        }
    }
}
