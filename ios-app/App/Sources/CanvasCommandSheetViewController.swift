import UIKit
import SFModel
import SFUIKitDesign

/// 「本地快捷指令」输入与预览 sheet。
///
/// 输入一句话 → 调用 `interpretCommand` 生成建议 → 展示可编辑预览 → 确认后经
/// `onExecute` 回调执行（绘图 / 插入公式 / 插入文字）。空输入与 `unknown` 不执行。
final class CanvasCommandSheetViewController: UIViewController {

    private let assistant: LocalAssistantService
    private let onExecute: (CanvasCommandSuggestion) -> Void

    private let inputField = UITextField()
    private let parseButton: UIButton = {
        var config = UIButton.Configuration.filled()
        config.title = "解析"
        config.baseBackgroundColor = SFDesignTokens.brandAccent
        return SFDesignTokens.button(configuration: config)
    }()
    private let statusLabel: UILabel = {
        let label = UILabel()
        label.font = .preferredFont(forTextStyle: .footnote)
        label.textColor = .secondaryLabel
        label.numberOfLines = 0
        return label
    }()
    private let kindLabel: UILabel = {
        let label = UILabel()
        label.font = .preferredFont(forTextStyle: .footnote).withWeight(.semibold)
        label.textColor = SFDesignTokens.brandText
        return label
    }()
    private let titleLabel: UILabel = {
        let label = UILabel()
        label.font = .preferredFont(forTextStyle: .body).withWeight(.semibold)
        label.numberOfLines = 0
        return label
    }()
    private let contentView = UITextView()
    private let explanationLabel: UILabel = {
        let label = UILabel()
        label.font = .preferredFont(forTextStyle: .footnote)
        label.textColor = .secondaryLabel
        label.numberOfLines = 0
        return label
    }()
    private let executeButton: UIButton = {
        var config = UIButton.Configuration.filled()
        config.title = "执行"
        return SFDesignTokens.button(configuration: config)
    }()
    private let previewStack = UIStackView()

    private var currentSuggestion: CanvasCommandSuggestion?
    private var parseTask: Task<Void, Never>?

    init(assistant: LocalAssistantService, onExecute: @escaping (CanvasCommandSuggestion) -> Void) {
        self.assistant = assistant
        self.onExecute = onExecute
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "本地快捷指令"
        SFDesignTokens.styleForm(view)

        navigationItem.leftBarButtonItem = UIBarButtonItem(title: "取消", style: .plain, target: self, action: #selector(cancelTapped))

        inputField.placeholder = "一句话指令，如：画一个二次函数图像"
        SFDesignTokens.styleInput(inputField)
        inputField.returnKeyType = .done
        inputField.addAction(UIAction { [weak self] _ in self?.parseTapped() }, for: .editingDidEndOnExit)

        parseButton.addTarget(self, action: #selector(parseTapped), for: .touchUpInside)

        styleTextView(contentView, text: "", height: 120)
        contentView.isHidden = true

        stylePreviewLabels()

        previewStack.axis = .vertical
        previewStack.spacing = 8
        previewStack.isHidden = true
        previewStack.addArrangedSubview(kindLabel)
        previewStack.addArrangedSubview(titleLabel)
        previewStack.addArrangedSubview(contentView)
        previewStack.addArrangedSubview(explanationLabel)

        executeButton.addTarget(self, action: #selector(executeTapped), for: .touchUpInside)
        executeButton.isHidden = true

        let inputRow = UIStackView(arrangedSubviews: [inputField, parseButton])
        inputRow.axis = .horizontal
        inputRow.spacing = 8
        inputRow.alignment = .center

        let stack = UIStackView(arrangedSubviews: [
            SFDesignTokens.sectionLabel("输入一句话，本地解析为绘图、公式或文字"),
            inputRow,
            statusLabel,
            previewStack,
            executeButton
        ])
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false

        let scroll = UIScrollView()
        scroll.keyboardDismissMode = .interactive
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

    private func stylePreviewLabels() {
        // 仅为统一字体与颜色，已在声明处配置；此处保留占位避免误删。
    }

    @objc private func cancelTapped() {
        parseTask?.cancel()
        dismiss(animated: true)
    }

    @objc private func parseTapped() {
        let text = inputField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !text.isEmpty else {
            statusLabel.text = "请输入一句话指令。"
            return
        }
        parseTask?.cancel()
        parseButton.isEnabled = false
        statusLabel.text = "正在解析…"
        previewStack.isHidden = true
        executeButton.isHidden = true

        let task = Task { [weak self] in
            guard let self else { return }
            do {
                let suggestion = try await self.assistant.interpretCommand(text)
                await MainActor.run {
                    self.parseButton.isEnabled = true
                    self.showPreview(suggestion)
                }
            } catch is CancellationError {
                await MainActor.run {
                    self.parseButton.isEnabled = true
                    self.statusLabel.text = ""
                }
            } catch {
                let message = (error as? LocalAssistantError)?.errorDescription ?? error.localizedDescription
                await MainActor.run {
                    self.parseButton.isEnabled = true
                    self.statusLabel.text = "解析失败：\(message)"
                }
            }
        }
        parseTask = task
    }

    private func showPreview(_ suggestion: CanvasCommandSuggestion) {
        currentSuggestion = suggestion
        statusLabel.text = ""

        kindLabel.text = kindDisplayName(suggestion.kind)
        titleLabel.text = suggestion.title
        explanationLabel.text = suggestion.explanation

        switch suggestion.kind {
        case .unknown:
            contentView.isHidden = true
            executeButton.isHidden = true
            titleLabel.text = suggestion.explanation.isEmpty ? "无法识别该指令，请补充描述或换一种说法。" : suggestion.explanation
        case .plotGeoGebra:
            contentView.isHidden = false
            contentView.text = suggestion.ggbCommands.joined(separator: "\n")
            executeButton.isHidden = false
            executeButton.configuration?.title = "执行绘图"
        case .insertFormula:
            contentView.isHidden = false
            contentView.text = suggestion.formulaLatex
            executeButton.isHidden = false
            executeButton.configuration?.title = "插入公式"
        case .insertNote:
            contentView.isHidden = false
            contentView.text = suggestion.noteText
            executeButton.isHidden = false
            executeButton.configuration?.title = "插入文字"
        }
        previewStack.isHidden = false
    }

    private func kindDisplayName(_ kind: CanvasCommandKind) -> String {
        switch kind {
        case .plotGeoGebra: return "绘图（GeoGebra）"
        case .insertFormula: return "公式"
        case .insertNote: return "文字"
        case .unknown: return "无法识别"
        }
    }

    @objc private func executeTapped() {
        guard var suggestion = currentSuggestion else { return }
        let content = contentView.text ?? ""
        switch suggestion.kind {
        case .plotGeoGebra:
            let commands = content
                .components(separatedBy: "\n")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            suggestion.ggbCommands = commands
        case .insertFormula:
            suggestion.formulaLatex = content.trimmingCharacters(in: .whitespacesAndNewlines)
        case .insertNote:
            suggestion.noteText = content.trimmingCharacters(in: .whitespacesAndNewlines)
        case .unknown:
            return
        }
        suggestion = SFLocalAssistantValidator.validate(suggestion)
        onExecute(suggestion)
        dismiss(animated: true)
    }
}
