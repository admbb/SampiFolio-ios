import UIKit
import SFModel
import SFUIKitDesign

/// 「本页总结」的结果预览 sheet。
///
/// 展示可编辑的建议标题、3–5 条课堂要点与重点提示；提供复制与「插入文本卡」。
/// 页面无独立的标题数据模型，因此标题只提供复制、不提供「应用标题」按钮（不虚构持久化字段）。
final class PageSummarySheetViewController: UIViewController {

    private let suggestion: PageSummarySuggestion
    private let onInsertText: (String) -> Void

    private let titleField = UITextField()
    private let pointsView = UITextView()
    private let hintField = UITextField()

    init(suggestion: PageSummarySuggestion, onInsertText: @escaping (String) -> Void) {
        self.suggestion = suggestion
        self.onInsertText = onInsertText
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "本页总结"
        SFDesignTokens.styleForm(view)

        navigationItem.leftBarButtonItem = UIBarButtonItem(title: "取消", style: .plain, target: self, action: #selector(cancelTapped))
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "复制全部", style: .done, target: self, action: #selector(copyAllTapped))
        navigationItem.rightBarButtonItem?.tintColor = SFDesignTokens.brandText

        titleField.text = suggestion.title
        titleField.placeholder = "建议标题"
        SFDesignTokens.styleInput(titleField)

        styleTextView(pointsView, text: suggestion.keyPoints.joined(separator: "\n"), height: 120)

        hintField.text = suggestion.focusHint
        hintField.placeholder = "重点提示"
        SFDesignTokens.styleInput(hintField)

        var rows: [UIView] = [SFDesignTokens.sectionLabel("生成内容仅作建议，请核对后使用")]
        if suggestion.basedOnVisibleOnly {
            let scopeLabel = UILabel()
            scopeLabel.text = "注：以下内容基于当前可见区域生成，非完整页。"
            scopeLabel.font = .preferredFont(forTextStyle: .footnote)
            scopeLabel.textColor = .secondaryLabel
            scopeLabel.numberOfLines = 0
            rows.append(scopeLabel)
        }
        rows.append(titleCard())
        rows.append(pointsCard())
        rows.append(hintCard())
        if !suggestion.warnings.isEmpty {
            let warnLabel = UILabel()
            warnLabel.text = suggestion.warnings.joined(separator: "；")
            warnLabel.font = .preferredFont(forTextStyle: .footnote)
            warnLabel.textColor = .secondaryLabel
            warnLabel.numberOfLines = 0
            rows.append(warnLabel)
        }

        let stack = UIStackView(arrangedSubviews: rows)
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false

        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        scroll.addSubview(stack)

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -16),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -32)
        ])
    }

    private func styleTextView(_ tv: UITextView, text: String, height: CGFloat) {
        tv.text = text
        tv.font = .preferredFont(forTextStyle: .body)
        tv.backgroundColor = SFDesignTokens.surfaceElevated
        tv.layer.cornerRadius = SFDesignTokens.cornerControl
        tv.textContainerInset = UIEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        tv.heightAnchor.constraint(equalToConstant: height).isActive = true
    }

    private func titleCard() -> UIView {
        return fieldCard(title: "建议标题", control: titleField, actions: [
            copyAction(textProvider: { [weak self] in self?.titleField.text })
        ])
    }

    private func pointsCard() -> UIView {
        return fieldCard(title: "课堂要点", control: pointsView, actions: [
            copyAction(textProvider: { [weak self] in self?.pointsView.text }),
            insertAction(textProvider: { [weak self] in self?.pointsView.text })
        ])
    }

    private func hintCard() -> UIView {
        return fieldCard(title: "重点提示", control: hintField, actions: [
            copyAction(textProvider: { [weak self] in self?.hintField.text }),
            insertAction(textProvider: { [weak self] in self?.hintField.text })
        ])
    }

    private func fieldCard(title: String, control: UIView, actions: [UIButton]) -> UIView {
        let titleLabel = UILabel()
        titleLabel.text = title
        titleLabel.font = .preferredFont(forTextStyle: .footnote).withWeight(.semibold)
        titleLabel.textColor = .secondaryLabel

        let buttonsRow = UIStackView(arrangedSubviews: [titleLabel, UIView()] + actions)
        buttonsRow.alignment = .center
        buttonsRow.spacing = 8

        let card = UIStackView(arrangedSubviews: [buttonsRow, control])
        card.axis = .vertical
        card.spacing = 10
        card.backgroundColor = SFDesignTokens.surfaceElevated
        card.layer.cornerRadius = SFDesignTokens.cornerControl
        card.layoutMargins = UIEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        card.isLayoutMarginsRelativeArrangement = true
        return card
    }

    private func copyAction(textProvider: @escaping () -> String?) -> UIButton {
        var config = UIButton.Configuration.gray()
        config.title = "复制"
        let button = SFDesignTokens.button(configuration: config)
        button.addAction(UIAction { [weak self] _ in
            guard let text = textProvider()?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return }
            UIPasteboard.general.string = text
            self?.flash(button: button, title: "已复制")
        }, for: .touchUpInside)
        return button
    }

    private func insertAction(textProvider: @escaping () -> String?) -> UIButton {
        var config = UIButton.Configuration.tinted()
        config.title = "插入画布"
        let button = SFDesignTokens.button(configuration: config)
        button.addAction(UIAction { [weak self] _ in
            guard let self, let text = textProvider()?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return }
            self.onInsertText(text)
            self.dismiss(animated: true)
        }, for: .touchUpInside)
        return button
    }

    private func flash(button: UIButton, title: String) {
        button.configuration?.title = title
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            button.configuration?.title = "复制"
        }
    }

    @objc private func cancelTapped() { dismiss(animated: true) }

    @objc private func copyAllTapped() {
        var parts: [String] = []
        if let t = titleField.text?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty { parts.append("标题：\(t)") }
        let points = pointsView.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !points.isEmpty { parts.append("要点：\n\(points)") }
        if let h = hintField.text?.trimmingCharacters(in: .whitespacesAndNewlines), !h.isEmpty { parts.append("重点提示：\(h)") }
        guard !parts.isEmpty else { return }
        UIPasteboard.general.string = parts.joined(separator: "\n\n")
    }
}
