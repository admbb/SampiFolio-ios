import UIKit
import SFUIKitDesign

enum SFAppIconOption: String, CaseIterable {
    case primary
    case dark = "AppIconDark"
    case chalkboard = "AppIconChalkboard"
    case ivory = "AppIconIvory"
    case vermilion = "AppIconVermilion"

    var alternateIconName: String? { self == .primary ? nil : rawValue }

    var displayName: String {
        switch self {
        case .primary: return "经典深海"
        case .dark: return "墨韵暗夜"
        case .chalkboard: return "黑板翠林"
        case .ivory: return "象牙纸本"
        case .vermilion: return "朱砂印章"
        }
    }

    // The compiled bundle already contains small home-screen renditions.
    // An alternate slot stays empty until both its icon and preview ship.
    @MainActor func preview(in bundle: Bundle = .main) -> UIImage? {
        let info = bundle.infoDictionary ?? [:]
        for key in ["CFBundleIcons~ipad", "CFBundleIcons"] {
            guard let icons = info[key] as? [String: Any] else { continue }
            if let alternateIconName {
                let alternates = icons["CFBundleAlternateIcons"] as? [String: Any]
                guard alternates?[alternateIconName] != nil else { continue }
                return UIImage(named: rawValue + "Preview", in: bundle, compatibleWith: nil)
            }
            let primary = icons["CFBundlePrimaryIcon"] as? [String: Any]
            let files = primary?["CFBundleIconFiles"] as? [String] ?? []
            for name in files.reversed() {
                if let image = UIImage(named: name, in: bundle, compatibleWith: nil) { return image }
            }
        }
        return self == .primary ? UIImage(named: "AppIcon60x60", in: bundle, compatibleWith: nil) : nil
    }
}

final class SFAppIconGrid: UIStackView {
    var onSelect: ((SFAppIconOption) -> Void)?
    private let hint = UILabel()
    private let pairs = SFAdaptiveActionStack()
    private var slots: [(option: SFAppIconOption, button: UIButton, tile: UIImageView, badge: UIImageView)] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        accessibilityIdentifier = "settings.appIcons"
        axis = .vertical
        spacing = 10
        pairs.minimumHorizontalWidth = 420
        pairs.distribution = .fillEqually
        pairs.spacing = 12
        addArrangedSubview(pairs)
        hint.numberOfLines = 0
        hint.font = .preferredFont(forTextStyle: .footnote)
        hint.adjustsFontForContentSizeCategory = true
        hint.textColor = .secondaryLabel
        hint.textAlignment = .center
        addArrangedSubview(hint)
        for (index, option) in SFAppIconOption.allCases.enumerated() {
            if index.isMultiple(of: 2) {
                let pair = UIStackView()
                pair.distribution = .fillEqually
                pair.spacing = 12
                pairs.addArrangedSubview(pair)
            }
            let button = SFDesignTokens.button()
            button.accessibilityIdentifier = "settings.icon.\(option.rawValue)"
            let tile = UIImageView(image: option.preview())
            tile.layer.cornerCurve = .continuous
            tile.layer.cornerRadius = 13
            tile.clipsToBounds = true
            tile.backgroundColor = .tertiarySystemFill
            let badge = UIImageView(image: UIImage(systemName: "checkmark.circle.fill"))
            badge.backgroundColor = .systemBackground
            badge.tintColor = SFDesignTokens.brandAccent
            badge.layer.cornerRadius = 10
            badge.clipsToBounds = true
            let caption = UILabel()
            caption.text = option == .primary || tile.image != nil ? option.displayName : nil
            caption.font = .preferredFont(forTextStyle: .caption1)
            caption.adjustsFontForContentSizeCategory = true
            caption.numberOfLines = 0
            caption.textAlignment = .center
            let children: [UIView] = [tile, badge, caption]
            for child in children {
                child.translatesAutoresizingMaskIntoConstraints = false
                button.addSubview(child)
            }
            NSLayoutConstraint.activate([
                tile.widthAnchor.constraint(equalToConstant: 56), tile.heightAnchor.constraint(equalToConstant: 56),
                tile.centerXAnchor.constraint(equalTo: button.centerXAnchor),
                tile.topAnchor.constraint(equalTo: button.topAnchor, constant: 4),
                badge.widthAnchor.constraint(equalToConstant: 20), badge.heightAnchor.constraint(equalToConstant: 20),
                badge.trailingAnchor.constraint(equalTo: tile.trailingAnchor, constant: 4),
                badge.bottomAnchor.constraint(equalTo: tile.bottomAnchor, constant: 4),
                caption.topAnchor.constraint(equalTo: tile.bottomAnchor, constant: 7),
                caption.leadingAnchor.constraint(equalTo: button.leadingAnchor),
                caption.trailingAnchor.constraint(equalTo: button.trailingAnchor),
                caption.bottomAnchor.constraint(equalTo: button.bottomAnchor, constant: -4)
            ])
            button.accessibilityLabel = caption.text
            button.addAction(UIAction { [weak self] _ in self?.onSelect?(option) }, for: .touchUpInside)
            (pairs.arrangedSubviews.last as? UIStackView)?.addArrangedSubview(button)
            slots.append((option, button, tile, badge))
        }
        refresh()
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError() }

    func refresh() {
        let app = UIApplication.shared
        let hasAlternates = slots.contains { $0.option != .primary && $0.tile.image != nil }
        hint.text = !hasAlternates ? "当前仅提供默认图标" : "当前设备不支持更换应用图标"
        hint.isHidden = hasAlternates && app.supportsAlternateIcons
        for (option, button, tile, badge) in slots {
            let available = option == .primary || tile.image != nil
            let selected = available && app.alternateIconName == option.alternateIconName
            button.isEnabled = available && app.supportsAlternateIcons && !selected
            button.isAccessibilityElement = available
            button.accessibilityElementsHidden = !available
            button.isSelected = selected
            button.accessibilityValue = selected ? "当前图标" : nil
            badge.isHidden = !selected
            tile.layer.borderWidth = selected ? 2 : 0
            tile.layer.borderColor = SFDesignTokens.brandAccent.resolvedColor(with: traitCollection).cgColor
        }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        refresh()
    }
}
