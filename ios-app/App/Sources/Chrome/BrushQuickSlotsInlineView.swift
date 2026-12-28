import UIKit
import SFUIKitDesign

final class BrushQuickSlotsInlineView: UIStackView {
    var onChanged: (() -> Void)?
    private let defaults: UserDefaults
    private(set) var selectedSlot = 0
    private var slots: [UIButton] = []
    private var candidates: [UIButton] = []

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        super.init(frame: .zero)
        axis = .vertical
        spacing = 12
        let anchor = UIImageView(image: UIImage(systemName: "pencil.tip.crop.circle"))
        anchor.contentMode = .center
        anchor.tintColor = .label
        anchor.accessibilityLabel = "画笔锚点"
        anchor.isAccessibilityElement = true
        let strip = makeRow()
        strip.addArrangedSubview(anchor)
        for index in 0..<4 {
            let button = tile("slot.\(index)") { [weak self] in
                self?.selectedSlot = index
                self?.refresh()
            }
            strip.addArrangedSubview(button)
            slots.append(button)
        }
        let hint = UILabel()
        hint.text = "先选槽位，再点选功能。已分配的功能会交换位置。"
        hint.font = .preferredFont(forTextStyle: .footnote)
        hint.adjustsFontForContentSizeCategory = true
        hint.numberOfLines = 0
        hint.textColor = .secondaryLabel
        addArrangedSubview(hint)
        setCustomSpacing(16, after: strip)
        setCustomSpacing(16, after: hint)
        var row = makeRow()
        for (index, action) in SFBrushQuickAction.allCases.enumerated() {
            if index > 0 && index.isMultiple(of: 3) { row = makeRow() }
            let button = tile("action.\(action.rawValue)") { [weak self] in
                guard let self else { return }
                SFBrushControlPreferences.setQuickSlot(self.selectedSlot, to: action, defaults: self.defaults)
                self.refresh()
                self.onChanged?()
                UIAccessibility.post(notification: .announcement, argument: "槽位 \(self.selectedSlot + 1)，\(action.displayName)")
            }
            candidates.append(button)
            row.addArrangedSubview(button)
        }
        let reset = SFDesignTokens.button()
        reset.setTitle("恢复默认快捷动作", for: .normal)
        reset.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        reset.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            SFBrushControlPreferences.resetQuickSlots(defaults: self.defaults)
            self.onChanged?()
        }, for: .touchUpInside)
        addArrangedSubview(reset)
        NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: .sfBrushControlConfigDidChange, object: nil)
        refresh()
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError() }

    private func makeRow() -> UIStackView {
        let row = UIStackView()
        row.distribution = .fillEqually
        row.spacing = 4
        addArrangedSubview(row)
        return row
    }

    private func tile(_ id: String, run: @escaping () -> Void) -> UIButton {
        let button = SFDesignTokens.button(type: .custom)
        button.accessibilityIdentifier = "settings.brush.\(id)"
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 64).isActive = true
        button.addAction(UIAction { _ in run() }, for: .touchUpInside)
        return button
    }

    @objc private func refresh() {
        let assigned = SFBrushControlPreferences.quickSlots(defaults: defaults)
        for (index, button) in (slots + candidates).enumerated() {
            let slot = index < slots.count
            let action = slot ? assigned[index] : SFBrushQuickAction.allCases[index - slots.count]
            let active = slot ? index == selectedSlot : assigned[selectedSlot] == action
            var config = UIButton.Configuration.plain()
            config.image = UIImage(systemName: action.sfSymbolName)
            config.imagePlacement = .top
            config.imagePadding = 4
            config.title = (slot ? "\(index + 1)\n" : "") + action.shortLabel
            config.titleAlignment = .center
            config.titleLineBreakMode = .byCharWrapping
            config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { input in
                var output = input
                output.font = .preferredFont(forTextStyle: .caption1)
                return output
            }
            config.contentInsets = .init(top: 6, leading: 1, bottom: 6, trailing: 1)
            config.baseForegroundColor = .label
            config.background.backgroundColor = active ? .secondarySystemFill : .quaternarySystemFill
            config.background.strokeColor = SFDesignTokens.brandAccent
            config.background.strokeWidth = active ? 2 : 0
            config.background.cornerRadius = 10
            button.configuration = config
            button.titleLabel?.numberOfLines = 0
            button.accessibilityTraits = active ? [.button, .selected] : .button
            button.accessibilityLabel = (slot ? "槽位 \(index + 1)，" : "分配") + action.displayName
        }
    }
}
