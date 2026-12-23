import UIKit
import SFModel
import SFNetwork
import SFUIKitDesign

/// AI Math Tutor streaming chat sheet supporting OpenAI / Gemini / Orca LAN compatible endpoints.
public final class AITutorViewController: UIViewController {
    private let sseClient = AITutorSSEClient()
    private let providerSeg = UISegmentedControl(items: ["OpenAI", "Gemini", "Orca 局域网"])
    private let endpointField = UITextField()
    private let apiKeyField = UITextField()
    private let promptField = UITextView()
    private let responseView = UITextView()
    private let responseModeSeg = UISegmentedControl(items: ["原文", "分块", "公式预览"])
    private let markdownView = MarkdownBlockStackView()
    private let katexPreviewView = MarkdownKaTeXPreviewView()
    private var katexAvailable = true
    private let responseStatusLabel = UILabel()
    private let snapshotSwitch = UISwitch()
    private let modelField = UITextField()
    private var streamTask: Task<Void, Never>?
    private var requestID = UUID()
    private var answerText = ""
    private var isStreaming = false
    private weak var stopButton: UIButton?
    private weak var copyButton: UIButton?
    private weak var insertButton: UIButton?
    private var selectedStage: SFTeachingStage = .example
    private let stageSeg = UISegmentedControl(items: SFTeachingStage.allCases.map(\.rawValue))
    private let quickPromptScroll = UIScrollView()
    private let quickPromptStack = UIStackView()
    private var lastSubmittedPrompt = ""
    private var lastProviderKey = ""

    public var isEmbedded: Bool = false
    public var attachedSnapshot: UIImage?
    public var onInsertAnswerCard: ((SFTextCard) -> Void)?
    public var onInsertFormula: ((String) -> Void)?

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "AI 数学助教"
        SFDesignTokens.styleForm(view)

        let savedEndpoint = UserDefaults.standard.string(forKey: "sf.ai.endpoint") ?? "https://api.openai.com/v1/chat/completions"
        if savedEndpoint.contains("generativelanguage.googleapis.com") {
            providerSeg.selectedSegmentIndex = 1
        } else if savedEndpoint.contains("localhost") || savedEndpoint.contains("127.0.0.1") {
            providerSeg.selectedSegmentIndex = 2
        } else {
            providerSeg.selectedSegmentIndex = 0
        }
        providerSeg.accessibilityLabel = "AI 服务商"
        providerSeg.addAction(UIAction { [weak self] _ in self?.applyProviderDefaults() }, for: .valueChanged)

        SFDesignTokens.styleInput(endpointField)
        endpointField.accessibilityLabel = "服务地址"
        endpointField.autocapitalizationType = .none
        endpointField.keyboardType = .URL
        endpointField.text = savedEndpoint

        apiKeyField.placeholder = "API Key（加密存入 Keychain）"
        apiKeyField.accessibilityLabel = "API 密钥"
        apiKeyField.isSecureTextEntry = true
        SFDesignTokens.styleInput(apiKeyField)
        SFDesignTokens.styleInput(modelField)
        modelField.placeholder = "模型名称（需支持图片输入）"
        modelField.accessibilityLabel = "模型名称"
        let savedModel = UserDefaults.standard.string(forKey: "sf.ai.model." + savedEndpoint)
            ?? UserDefaults.standard.string(forKey: "sf.ai.model")
            ?? defaultModel(for: providerSeg.selectedSegmentIndex)
        modelField.text = savedModel
        modelField.autocapitalizationType = .none
        endpointField.addAction(UIAction { [weak self] _ in
            self?.reloadKeyForCurrentEndpoint()
        }, for: .editingChanged)
        reloadKeyForCurrentEndpoint()

        promptField.font = .preferredFont(forTextStyle: .body)
        promptField.adjustsFontForContentSizeCategory = true
        promptField.accessibilityLabel = "提问内容"
        promptField.text = "请分步讲解这道题的思路与易错点。"
        SFDesignTokens.styleContentSurface(promptField)
        promptField.textContainerInset = UIEdgeInsets(top: 14, left: 12, bottom: 14, right: 12)
        promptField.heightAnchor.constraint(greaterThanOrEqualToConstant: 72).isActive = true

        responseView.isEditable = false
        responseView.font = .preferredFont(forTextStyle: .body)
        responseView.adjustsFontForContentSizeCategory = true
        responseView.accessibilityLabel = "助教回答"
        SFDesignTokens.styleContentSurface(responseView)
        responseView.textContainerInset = UIEdgeInsets(top: 14, left: 12, bottom: 14, right: 12)
        responseModeSeg.selectedSegmentIndex = 0
        responseModeSeg.addAction(UIAction { [weak self] _ in
            self?.applyResponseDisplayMode()
        }, for: .valueChanged)
        markdownView.isHidden = true
        markdownView.onCopyLatex = { [weak self] _ in
            self?.setStatus("已复制公式 LaTeX。", isSuccess: true)
        }
        markdownView.onInsertFormula = { [weak self] latex in
            guard let self = self else { return }
            guard let handler = self.onInsertFormula else {
                self.setStatus("当前视图暂不支持插入公式。")
                return
            }
            handler(latex)
            let msg = "已插入公式到画布（面板保持打开，可继续插入）。"
            self.setStatus(msg, isSuccess: true)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            UIAccessibility.post(notification: .announcement, argument: msg)
        }
        katexPreviewView.isHidden = true
        katexPreviewView.onFallbackNeeded = { [weak self] in
            guard let self = self else { return }
            self.katexAvailable = false
            if self.responseModeSeg.selectedSegmentIndex == 2 {
                self.responseModeSeg.selectedSegmentIndex = 1
                self.applyResponseDisplayMode()
            }
        }
        setStatus("输入问题后开始解答。")
        responseStatusLabel.font = .preferredFont(forTextStyle: .footnote)
        responseStatusLabel.adjustsFontForContentSizeCategory = true
        responseStatusLabel.textColor = .secondaryLabel
        responseStatusLabel.numberOfLines = 0
        let snapshotLabel = UILabel()
        snapshotLabel.text = attachedSnapshot == nil ? "未提供画布截图" : "发送画布截图（需多模态模型）"
        snapshotLabel.font = .preferredFont(forTextStyle: .footnote)
        snapshotLabel.adjustsFontForContentSizeCategory = true
        snapshotSwitch.onTintColor = SFDesignTokens.switchTint
        snapshotSwitch.accessibilityLabel = "发送画布截图"
        snapshotLabel.numberOfLines = 0
        snapshotSwitch.isEnabled = attachedSnapshot != nil
        snapshotSwitch.isOn = false
        let snapshotRow = UIStackView(arrangedSubviews: [snapshotLabel, snapshotSwitch])
        snapshotRow.spacing = 8

        stageSeg.selectedSegmentIndex = SFTeachingStage.allCases.firstIndex(of: selectedStage) ?? 2
        stageSeg.accessibilityLabel = "教学阶段"
        stageSeg.addAction(UIAction { [weak self] _ in
            guard let self = self, SFTeachingStage.allCases.indices.contains(self.stageSeg.selectedSegmentIndex) else { return }
            self.selectedStage = SFTeachingStage.allCases[self.stageSeg.selectedSegmentIndex]
            self.rebuildQuickPrompts()
        }, for: .valueChanged)

        quickPromptScroll.showsHorizontalScrollIndicator = false
        quickPromptScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        quickPromptStack.spacing = 6
        quickPromptStack.translatesAutoresizingMaskIntoConstraints = false
        quickPromptScroll.addSubview(quickPromptStack)
        NSLayoutConstraint.activate([
            quickPromptStack.topAnchor.constraint(equalTo: quickPromptScroll.contentLayoutGuide.topAnchor),
            quickPromptStack.bottomAnchor.constraint(equalTo: quickPromptScroll.contentLayoutGuide.bottomAnchor),
            quickPromptStack.leadingAnchor.constraint(equalTo: quickPromptScroll.contentLayoutGuide.leadingAnchor),
            quickPromptStack.trailingAnchor.constraint(equalTo: quickPromptScroll.contentLayoutGuide.trailingAnchor),
            quickPromptStack.heightAnchor.constraint(equalTo: quickPromptScroll.frameLayoutGuide.heightAnchor)
        ])
        rebuildQuickPrompts()

        // Restore latest persisted conversation answer so switching dock/sheet never loses context.
        if !AssistantConversation.shared.latestAnswer.isEmpty {
            answerText = AssistantConversation.shared.latestAnswer
            responseView.text = answerText
            let turns = AssistantConversation.shared.messages.count / 2
            setStatus("已保留最近对话上下文（共 \(turns) 轮）。")
        }

        let sendBtn = makeBtn("开始解答", color: SFDesignTokens.primaryFill) { [weak self] in
            self?.sendPrompt()
        }
        let stopBtn = makeBtn("停止", color: SFDesignTokens.subtleFill, titleColor: .label) { [weak self] in
            guard let self = self else { return }
            self.streamTask?.cancel()
            self.requestID = UUID()
            self.isStreaming = false
            self.setStatus(self.answerText.isEmpty ? "已停止解答。" : "已停止解答，可使用已生成的内容。")
            self.updateAnswerActions()
        }
        let copyBtn = makeBtn("复制", color: SFDesignTokens.subtleFill, titleColor: .label) { [weak self] in
            guard let self = self else { return }
            let txt = self.answerText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !txt.isEmpty else { return }
            UIPasteboard.general.string = txt
            self.setStatus(self.isStreaming ? "正在生成回答；已复制当前内容。" : "已复制回答。", isSuccess: true)
        }
        let insertBtn = makeBtn("插入卡片", color: SFDesignTokens.subtleFill, titleColor: .label) { [weak self] in
            guard let self = self else { return }
            let txt = self.answerText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !txt.isEmpty, let handler = self.onInsertAnswerCard else { return }
            let bg = SFAIPromptSettingsStore.noteBackgroundARGB()
            handler(SFTextCard(worldRect: CGRect(x: 120, y: 260, width: 420, height: 180), text: txt, bgColorARGB: bg))
            let msg = "已插入回答卡片到画布（面板保持打开，可继续插入）。"
            self.setStatus(msg, isSuccess: true)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            UIAccessibility.post(notification: .announcement, argument: msg)
        }
        let promptSettingsBtn = UIButton(type: .system)
        promptSettingsBtn.setTitle("提示词与模板", for: .normal)
        promptSettingsBtn.setImage(UIImage(systemName: "square.and.pencil"), for: .normal)
        SFDesignTokens.styleActionButton(promptSettingsBtn)
        promptSettingsBtn.tintColor = SFDesignTokens.brandText
        promptSettingsBtn.setTitleColor(SFDesignTokens.brandText, for: .normal)
        promptSettingsBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        promptSettingsBtn.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            let vc = AIPromptSettingsViewController()
            vc.onChanged = { [weak self] in self?.rebuildQuickPrompts() }
            self.present(SFGlassPanelController(root: vc), animated: true)
        }, for: .touchUpInside)

        let clearConvBtn = UIButton(type: .system)
        clearConvBtn.setTitle("新对话", for: .normal)
        clearConvBtn.setImage(UIImage(systemName: "arrow.counterclockwise"), for: .normal)
        SFDesignTokens.styleActionButton(clearConvBtn)
        clearConvBtn.tintColor = .systemRed
        clearConvBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        clearConvBtn.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            AssistantConversation.shared.clear()
            self.answerText = ""
            self.responseView.text = ""
            self.responseModeSeg.selectedSegmentIndex = 0
            self.applyResponseDisplayMode()
            self.setStatus("已开启新对话，上下文已清空。")
            self.updateAnswerActions()
        }, for: .touchUpInside)
        let metaRow = UIStackView(arrangedSubviews: [promptSettingsBtn, UIView(), clearConvBtn])
        metaRow.alignment = .center
        stopButton = stopBtn
        copyButton = copyBtn
        insertButton = insertBtn
        updateAnswerActions()
        let btnRow = SFAdaptiveActionStack(arrangedSubviews: [sendBtn, stopBtn, copyBtn, insertBtn])
        btnRow.spacing = 6
        btnRow.distribution = .fillEqually

        let settings = UIStackView(arrangedSubviews: [providerSeg, endpointField, modelField, apiKeyField])
        settings.axis = .vertical
        settings.spacing = 10
        settings.isHidden = true
        let settingsButton = UIButton(type: .system)
        settingsButton.setTitle("服务设置", for: .normal)
        settingsButton.setImage(UIImage(systemName: "slider.horizontal.3"), for: .normal)
        SFDesignTokens.styleActionButton(settingsButton)
        settingsButton.tintColor = SFDesignTokens.brandText
        settingsButton.setTitleColor(SFDesignTokens.brandText, for: .normal)
        settingsButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        settingsButton.accessibilityValue = "已收起"
        settingsButton.addAction(UIAction { [weak settings, weak settingsButton] _ in
            guard let settings = settings else { return }
            settings.isHidden.toggle()
            settingsButton?.accessibilityValue = settings.isHidden ? "已收起" : "已展开"
        }, for: .touchUpInside)
        let stack = UIStackView(arrangedSubviews: [SFDesignTokens.sectionLabel("提问"), stageSeg, quickPromptScroll, promptField, snapshotRow, btnRow, metaRow, SFDesignTokens.sectionLabel("回答"), responseModeSeg, responseStatusLabel, responseView, markdownView, katexPreviewView, settingsButton, settings])
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        let scroll = UIScrollView()
        scroll.keyboardDismissMode = .interactive
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        scroll.addSubview(stack)
        let fit = stack.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor, constant: -28)
        fit.priority = .defaultLow
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 14),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -14),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -32),
            responseView.heightAnchor.constraint(greaterThanOrEqualToConstant: 130), fit
        ])
        let toolbar = UIToolbar()
        toolbar.items = [UIBarButtonItem(title: "收起键盘", style: .done, target: self, action: #selector(endEditing))]
        toolbar.sizeToFit()
        promptField.inputAccessoryView = toolbar
    }

    @objc private func endEditing() { view.endEditing(true) }

    private func defaultModel(for providerIndex: Int) -> String {
        switch providerIndex {
        case 1: return "gemini-2.5-flash"
        case 2: return ""
        default: return "gpt-4o-mini"
        }
    }

    private func reloadKeyForCurrentEndpoint() {
        let address = endpointField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !address.isEmpty else {
            apiKeyField.text = nil
            return
        }
        apiKeyField.text = KeychainStore.read(key: "ai-api-key." + address) ??
            (UserDefaults.standard.string(forKey: "sf.ai.endpoint") == address &&
             !UserDefaults.standard.bool(forKey: "sf.ai.endpoint.scoped") ? KeychainStore.read(key: "ai-api-key") : nil)
    }

    private func applyProviderDefaults() {
        let nextEndpoint: String
        switch providerSeg.selectedSegmentIndex {
        case 1: nextEndpoint = "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions"
        case 2: nextEndpoint = "https://localhost:8000/v1/chat/completions"
        default: nextEndpoint = "https://api.openai.com/v1/chat/completions"
        }
        endpointField.text = nextEndpoint
        let savedModel = UserDefaults.standard.string(forKey: "sf.ai.model." + nextEndpoint)
        modelField.text = (savedModel?.isEmpty == false) ? savedModel : defaultModel(for: providerSeg.selectedSegmentIndex)
        reloadKeyForCurrentEndpoint()
    }

    private func sendPrompt() {
        streamTask?.cancel()
        isStreaming = false
        let id = UUID()
        requestID = id
        updateAnswerActions()
        let rawURL = endpointField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let url = URL(string: rawURL), url.scheme?.lowercased() == "https", url.host != nil, url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else {
            setStatus("API 地址无效，请在服务设置中检查地址。")
            return
        }
        let key = apiKeyField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        UserDefaults.standard.set(true, forKey: "sf.ai.endpoint.scoped")
        UserDefaults.standard.set(rawURL, forKey: "sf.ai.endpoint")
        if !key.isEmpty {
            KeychainStore.save(key: "ai-api-key." + rawURL, value: key)
        } else {
            KeychainStore.delete(key: "ai-api-key." + rawURL)
        }

        let model = modelField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !model.isEmpty else { setStatus("请在服务设置中输入模型名称。"); return }
        UserDefaults.standard.set(model, forKey: "sf.ai.model")
        UserDefaults.standard.set(model, forKey: "sf.ai.model." + rawURL)
        let userText = promptField.text ?? ""
        var userContent: Any = userText
        if snapshotSwitch.isOn {
            guard let image = attachedSnapshot, let jpeg = image.jpegData(compressionQuality: 0.8) else {
                setStatus("无法处理画布截图，请重试或关闭截图后再发送。")
                return
            }
            userContent = [["type": "text", "text": userText],
                           ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64,\(jpeg.base64EncodedString())"]]] as [[String: Any]]
        }
        let providerKey = "\(rawURL)|\(model)"
        lastSubmittedPrompt = userText
        lastProviderKey = providerKey
        var messages: [[String: Any]] = [
            ["role": "system", "content": SFAIPromptSettingsStore.effectiveSystemPrompt(for: selectedStage)]
        ]
        for pair in AssistantConversation.shared.historyPayload(for: providerKey, maxTurns: 3) {
            messages.append(pair)
        }
        messages.append(["role": "user", "content": userContent])
        let payload: [String: Any] = [
            "model": model,
            "stream": true,
            "messages": messages
        ]
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else {
            setStatus("无法准备请求，请重试。")
            return
        }
        answerText = ""
        responseView.text = ""
        responseModeSeg.selectedSegmentIndex = 0
        applyResponseDisplayMode()
        isStreaming = true
        setStatus("正在生成回答…")
        updateAnswerActions()

        streamTask = Task { @MainActor [weak self] in
            guard let self = self else { return }
            do {
                try await self.sseClient.streamPrompt(endpoint: url, apiKey: key, bodyJSON: body) { [weak self] chunk in
                    DispatchQueue.main.async {
                        guard let self = self, self.requestID == id else { return }
                        if let data = chunk.data(using: .utf8),
                           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                           let choices = json["choices"] as? [[String: Any]],
                           let delta = choices.first?["delta"] as? [String: Any],
                           let content = delta["content"] as? String {
                            self.answerText.append(content)
                            self.responseView.text = self.answerText
                            let len = self.responseView.text.utf16.count
                            if len > 0 {
                                self.responseView.scrollRangeToVisible(NSRange(location: len - 1, length: 1))
                            }
                            self.updateAnswerActions()
                        }
                    }
                }
                DispatchQueue.main.async { [weak self] in
                    guard let self = self, self.requestID == id else { return }
                    self.isStreaming = false
                    let hasText = !self.answerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    if hasText {
                        AssistantConversation.shared.latestAnswer = self.answerText
                        AssistantConversation.shared.messages.append(SFAIChatMessage(isUser: true, text: self.lastSubmittedPrompt, provider: self.lastProviderKey, complete: true))
                        AssistantConversation.shared.messages.append(SFAIChatMessage(isUser: false, text: self.answerText, provider: self.lastProviderKey, complete: true))
                        if AssistantConversation.shared.messages.count > 60 {
                            AssistantConversation.shared.messages = Array(AssistantConversation.shared.messages.suffix(60))
                        }
                        AssistantConversation.shared.onUpdated?()
                    }
                    let turns = AssistantConversation.shared.messages.count / 2
                    self.setStatus(hasText ? "回答已完成（当前保留 \(turns) 轮上下文）。" : "未收到回答，请检查服务设置后重试。")
                    if hasText && self.responseModeSeg.selectedSegmentIndex == 0 {
                        self.responseModeSeg.selectedSegmentIndex = self.katexAvailable ? 2 : 1
                        self.applyResponseDisplayMode()
                    }
                    self.updateAnswerActions()
                }
            } catch {
                let message = error.localizedDescription
                DispatchQueue.main.async { [weak self] in
                    guard let self = self, self.requestID == id else { return }
                    self.isStreaming = false
                    self.setStatus("解答未完成：\(message)。请检查服务设置后重试。")
                    self.updateAnswerActions()
                }
            }
        }
    }

    private func rebuildQuickPrompts() {
        quickPromptStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let customs = SFAIPromptSettingsStore.loadQuickPrompts().map { ($0.title, $0.prompt) }
        let presets = SFAIPromptSettingsStore.presetPrompts(for: selectedStage)
        for (title, prompt) in customs + presets {
            let b = UIButton(type: .system)
            b.setTitle(title, for: .normal)
            b.titleLabel?.font = .preferredFont(forTextStyle: .footnote)
            b.titleLabel?.adjustsFontForContentSizeCategory = true
            b.backgroundColor = SFDesignTokens.selectionFill
            b.setTitleColor(SFDesignTokens.brandText, for: .normal)
            b.layer.cornerRadius = SFDesignTokens.cornerControl
            b.layer.cornerCurve = .continuous
            b.clipsToBounds = true
            b.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            SFDesignTokens.padButton(b, vertical: 6, horizontal: 12)
            if var cfg = b.configuration {
                cfg.baseForegroundColor = SFDesignTokens.brandText
                cfg.background.backgroundColor = SFDesignTokens.selectionFill
                cfg.background.cornerRadius = SFDesignTokens.cornerControl
                b.configuration = cfg
            }
            b.addAction(UIAction { [weak self] _ in
                self?.promptField.text = prompt
            }, for: .touchUpInside)
            quickPromptStack.addArrangedSubview(b)
        }
    }

    private func applyResponseDisplayMode() {
        let idx = responseModeSeg.selectedSegmentIndex
        responseView.isHidden = idx != 0
        markdownView.isHidden = idx != 1
        katexPreviewView.isHidden = idx != 2
        if idx == 1 {
            markdownView.render(markdown: answerText)
        } else if idx == 2 {
            if katexAvailable {
                katexPreviewView.render(markdown: answerText)
            } else {
                responseModeSeg.selectedSegmentIndex = 1
                responseView.isHidden = true
                markdownView.isHidden = false
                katexPreviewView.isHidden = true
                markdownView.render(markdown: answerText)
                setStatus("未加载离线 KaTeX，已切换到原生分块排版。")
            }
        }
    }

    public override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        katexPreviewView.releaseWebContent()
    }

    private func updateAnswerActions() {
        let hasAnswer = !answerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        stopButton?.isEnabled = isStreaming
        copyButton?.isEnabled = hasAnswer
        insertButton?.isEnabled = hasAnswer && onInsertAnswerCard != nil
    }

    private static let successStatusColor = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? .systemGreen
            : UIColor(red: 0x17 / 255.0, green: 0x73 / 255.0, blue: 0x38 / 255.0, alpha: 1.0)
    }

    private func setStatus(_ text: String, isSuccess: Bool = false) {
        responseStatusLabel.text = text
        responseStatusLabel.textColor = isSuccess ? Self.successStatusColor : .secondaryLabel
    }

    private func makeBtn(_ title: String, color: UIColor, titleColor: UIColor = .white, action: @escaping () -> Void) -> UIButton {
        let b = UIButton(type: .system)
        b.setTitle(title, for: .normal)
        SFDesignTokens.styleActionButton(b)
        b.backgroundColor = color
        b.setTitleColor(titleColor, for: .normal)
        b.setTitleColor(titleColor == .white ? UIColor.white.withAlphaComponent(0.75) : .tertiaryLabel, for: .disabled)
        b.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        b.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return b
    }

    deinit {
        streamTask?.cancel()
        katexPreviewView.releaseWebContent()
    }
}
