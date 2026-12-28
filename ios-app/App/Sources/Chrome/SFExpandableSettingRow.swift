import UIKit
import SFUIKitDesign

/// Keep the editor alive across collapses so unsaved fields and scroll position survive.
final class SFExpandableSettingRow: UIStackView {
    let header = SFDesignTokens.button(type: .custom)
    let contentView = UIStackView()
    private let arrow = UIImageView(image: UIImage(systemName: "chevron.right"))
    private let clip = UIView()
    private var build: ((UIStackView) -> Void)?
    private(set) var isExpanded = false

    convenience init(_ title: String, content: @escaping () -> UIView) {
        self.init(title, install: { $0.addArrangedSubview(content()) })
    }

    init(_ title: String, install: @escaping (UIStackView) -> Void) {
        build = install
        super.init(frame: .zero)
        axis = .vertical
        let text = UILabel()
        text.text = title
        text.font = .preferredFont(forTextStyle: .headline)
        text.adjustsFontForContentSizeCategory = true
        text.numberOfLines = 0
        arrow.tintColor = .secondaryLabel
        arrow.contentMode = .scaleAspectFit
        arrow.accessibilityIdentifier = "settings.valueChevron"
        let line = UIStackView(arrangedSubviews: [text, arrow])
        line.alignment = .center
        line.spacing = 8
        line.isUserInteractionEnabled = false
        line.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(line)
        header.accessibilityLabel = title
        header.accessibilityValue = "已收起"
        header.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.setExpanded(!self.isExpanded)
        }, for: .touchUpInside)
        addArrangedSubview(header)
        clip.clipsToBounds = true
        clip.isHidden = true
        addArrangedSubview(clip)
        contentView.axis = .vertical
        contentView.translatesAutoresizingMaskIntoConstraints = false
        clip.addSubview(contentView)
        let bottom = contentView.bottomAnchor.constraint(equalTo: clip.bottomAnchor, constant: -10)
        bottom.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            arrow.widthAnchor.constraint(equalToConstant: 12),
            line.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 16),
            line.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -16),
            line.topAnchor.constraint(equalTo: header.topAnchor, constant: 12),
            line.bottomAnchor.constraint(equalTo: header.bottomAnchor, constant: -12),
            header.heightAnchor.constraint(greaterThanOrEqualToConstant: 52),
            contentView.topAnchor.constraint(equalTo: clip.topAnchor),
            contentView.leadingAnchor.constraint(equalTo: clip.leadingAnchor, constant: 16),
            contentView.trailingAnchor.constraint(equalTo: clip.trailingAnchor, constant: -16), bottom
        ])
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError() }

    func setExpanded(_ expanded: Bool, animated: Bool = true) {
        guard isExpanded != expanded else { return }
        if expanded, let build {
            build(contentView)
            self.build = nil
        }
        if !expanded { endEditing(true) }
        isExpanded = expanded
        header.accessibilityTraits = expanded ? [.button, .selected] : .button
        header.accessibilityValue = expanded ? "已展开" : "已收起"
        let container: UIView = window ?? superview ?? self
        container.layoutIfNeeded()
        let update = {
            self.arrow.transform = expanded ? CGAffineTransform(rotationAngle: .pi / 2) : .identity
            self.clip.isHidden = !expanded
            container.layoutIfNeeded()
        }
        if animated && !UIAccessibility.isReduceMotionEnabled && window != nil {
            UIView.animate(withDuration: 0.22, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction], animations: update)
        } else {
            UIView.performWithoutAnimation(update)
        }
    }
}
