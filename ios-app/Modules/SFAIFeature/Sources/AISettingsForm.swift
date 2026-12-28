import UIKit
import SFUIKitDesign

extension Notification.Name {
    static let sfAIModelsChanged = Notification.Name("sf.ai.catalog.changed")
    static let sfAIPromptsChanged = Notification.Name("sf.ai.prompts.changed")
}

/// A local edit surface in the existing scroll view, including destructive confirmations.
@MainActor
final class AISettingsForm: UIStackView {
    let status = SFGlassComponents.label("", .footnote, color: .secondaryLabel)
    private weak var secret: UITextField?

    init() {
        super.init(frame: .zero)
        axis = .vertical
        spacing = 10
        isHidden = true
    }

    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func begin(_ title: String) {
        close()
        isHidden = false
        addArrangedSubview(SFGlassComponents.label(title, .headline))
        addArrangedSubview(status)
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isHidden, let scroll = self.superview?.superview as? UIScrollView else { return }
            scroll.layoutIfNeeded()
            scroll.scrollRectToVisible(self.convert(CGRect(x: 0, y: 0, width: 1, height: 150), to: scroll), animated: false)
        }
    }

    func field(_ title: String, _ value: String = "", secure: Bool = false) -> UITextField {
        let input = UITextField()
        SFDesignTokens.styleInput(input)
        input.autocapitalizationType = .none
        input.autocorrectionType = .no
        input.isSecureTextEntry = secure
        if secure { secret = input }
        input.text = value
        input.accessibilityLabel = title
        addArrangedSubview(SFGlassComponents.label(title, .footnote, color: .secondaryLabel))
        addArrangedSubview(input)
        return input
    }

    func action(_ title: String, _ run: @escaping () -> Void) {
        addArrangedSubview(SFGlassComponents.action(title, run: run))
    }

    func confirm(_ title: String, _ run: @escaping () -> Void) {
        let group = SFGlassComponents.vertical([], gap: 6)
        let start = SFGlassComponents.action(title) { [weak group] in group?.isHidden = false }
        let yes = SFGlassComponents.action("确认" + title, run: run)
        yes.tintColor = .systemRed
        group.addArrangedSubview(yes)
        group.addArrangedSubview(SFGlassComponents.action("取消操作") { [weak group] in group?.isHidden = true })
        group.isHidden = true
        addArrangedSubview(start)
        addArrangedSubview(group)
    }

    func message(_ text: String) {
        status.text = text
        UIAccessibility.post(notification: .announcement, argument: text)
    }

    func clearSecret() { secret?.text = nil }

    func close() {
        endEditing(true)
        clearSecret()
        arrangedSubviews.forEach { $0.removeFromSuperview() }
        status.text = nil
        isHidden = true
    }
}
