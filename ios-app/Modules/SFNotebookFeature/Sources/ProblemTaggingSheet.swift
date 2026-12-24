import UIKit
import SFModel
import SFUIKitDesign

/// 错题打标建议的可编辑预览 sheet。
///
/// 展示 `ProblemTagSuggestion` 的每一项，允许用户逐项勾选「应用」；默认只勾选
/// `existing` 中仍为空白的字段，已有手工内容需用户主动勾选才会覆盖。年级仅作预览，
/// 不提供应用开关（`SFProblemMeta` 无对应字段）。
final class ProblemTaggingSheetViewController: UIViewController {

    /// 用户勾选「应用」后，回调返回要写入表单的字段（未勾选字段为 nil / 空）。
    struct AppliedFields {
        var title: String?
        var tags: [String]
        var difficulty: Int?
        var hint: String?
    }

    private let suggestion: ProblemTagSuggestion
    private let onApply: (AppliedFields) -> Void

    private let titleField = UITextField()
    private let tagsField = UITextField()
    private let diffSeg = UISegmentedControl(items: ["1", "2", "3", "4", "5"])
    private let hintField = UITextField()

    private let titleToggle = UISwitch()
    private let tagsToggle = UISwitch()
    private let diffToggle = UISwitch()
    private let hintToggle = UISwitch()

    init(suggestion: ProblemTagSuggestion, existing: SFProblemMeta, onApply: @escaping (AppliedFields) -> Void) {
        self.suggestion = suggestion
        self.onApply = onApply
        super.init(nibName: nil, bundle: nil)

        // 默认只勾选「空白」字段，已有内容需用户主动勾选覆盖。
        let existingTitle = existing.title.trimmingCharacters(in: .whitespacesAndNewlines)
        titleToggle.isOn = existingTitle.isEmpty
            || existingTitle == "未命名题目" || existingTitle == "未命名错题"
        tagsToggle.isOn = existing.tags.isEmpty
        diffToggle.isOn = false // 难度始终有默认值（3），需主动勾选
        hintToggle.isOn = existing.answerHint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "本地打标建议"
        SFDesignTokens.styleForm(view)

        navigationItem.leftBarButtonItem = UIBarButtonItem(title: "取消", style: .plain, target: self, action: #selector(cancelTapped))
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "应用所选", style: .done, target: self, action: #selector(applyTapped))
        navigationItem.rightBarButtonItem?.tintColor = SFDesignTokens.brandText

        titleField.text = suggestion.title
        titleField.placeholder = "标题"
        SFDesignTokens.styleInput(titleField)

        let combinedTags = ([suggestion.knowledgeTag].compactMap { $0 } + suggestion.topics)
            .reduce(into: [String]()) { result, item in
                let trimmed = item.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty && !result.contains(trimmed) { result.append(trimmed) }
            }
        tagsField.text = combinedTags.joined(separator: ", ")
        tagsField.placeholder = "知识点 / 考点（逗号分隔）"
        SFDesignTokens.styleInput(tagsField)

        if let difficulty = suggestion.difficulty {
            diffSeg.selectedSegmentIndex = max(0, min(4, difficulty - 1))
        }
        diffSeg.selectedSegmentTintColor = SFDesignTokens.selectionFill
        diffSeg.setTitleTextAttributes([.foregroundColor: SFDesignTokens.brandText], for: .selected)

        hintField.text = suggestion.mistakeHint
        hintField.placeholder = "易错提示"
        SFDesignTokens.styleInput(hintField)

        var rows: [UIView] = [
            SFDesignTokens.sectionLabel("生成内容仅作建议，请核对后应用"),
            fieldCard(title: "标题", control: titleField, toggle: titleToggle),
            fieldCard(title: "知识点 / 考点", control: tagsField, toggle: tagsToggle),
            fieldCard(title: "难度", control: diffSeg, toggle: diffToggle),
            fieldCard(title: "易错提示", control: hintField, toggle: hintToggle)
        ]

        if let grade = suggestion.grade, !grade.isEmpty {
            let gradeLabel = UILabel()
            gradeLabel.text = "建议年级：\(grade)（仅预览，不写入题目）"
            gradeLabel.font = .preferredFont(forTextStyle: .footnote)
            gradeLabel.textColor = .secondaryLabel
            gradeLabel.numberOfLines = 0
            rows.insert(gradeLabel, at: 1)
        }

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

    private func fieldCard(title: String, control: UIView, toggle: UISwitch) -> UIStackView {
        let titleLabel = UILabel()
        titleLabel.text = title
        titleLabel.font = .preferredFont(forTextStyle: .footnote).withWeight(.semibold)
        titleLabel.textColor = .secondaryLabel

        toggle.onTintColor = SFDesignTokens.brandAccent

        let header = UIStackView(arrangedSubviews: [titleLabel, UIView(), toggle])
        header.alignment = .center

        let card = UIStackView(arrangedSubviews: [header, control])
        card.axis = .vertical
        card.spacing = 10
        card.backgroundColor = SFDesignTokens.surfaceElevated
        card.layer.cornerRadius = SFDesignTokens.cornerControl
        card.layoutMargins = UIEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        card.isLayoutMarginsRelativeArrangement = true
        return card
    }

    @objc private func cancelTapped() { dismiss(animated: true) }

    @objc private func applyTapped() {
        var applied = AppliedFields(title: nil, tags: [], difficulty: nil, hint: nil)

        if titleToggle.isOn, let text = titleField.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            applied.title = text
        }
        if tagsToggle.isOn {
            let tags = (tagsField.text ?? "")
                .split(whereSeparator: { $0 == "," || $0 == "，" || $0 == "、" })
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            applied.tags = tags
        }
        if diffToggle.isOn {
            applied.difficulty = diffSeg.selectedSegmentIndex + 1
        }
        if hintToggle.isOn, let text = hintField.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            applied.hint = text
        }

        onApply(applied)
        dismiss(animated: true)
    }
}
