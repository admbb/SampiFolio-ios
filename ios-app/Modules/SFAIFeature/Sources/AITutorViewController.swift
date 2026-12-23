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

    public var isEmbedded: Bool = false
    public var attachedSnapshot: UIImage?
    public var onInsertAnswerCard: ((SFTextCard) -> Void)?

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "AI 数学助教"
        view.backgroundColor = .systemGroupedBackground

        providerSeg.selectedSegmentIndex = 0
        providerSeg.addAction(UIAction { [weak self] _ in self?.applyProviderDefaults() }, for: .valueChanged)

        endpointField.borderStyle = .roundedRect
        endpointField.accessibilityLabel = "服务地址"
        endpointField.autocapitalizationType = .none
        endpointField.keyboardType = .URL
        endpointField.text = UserDefaults.standard.string(forKey: "sf.ai.endpoint") ?? "https://api.openai.com/v1/chat/completions"

        apiKeyField.placeholder = "API Key（加密存入 Keychain）"
        apiKeyField.accessibilityLabel = "API 密钥"
        apiKeyField.isSecureTextEntry = true
        apiKeyField.borderStyle = .roundedRect
        modelField.borderStyle = .roundedRect
        modelField.placeholder = "模型名称（需支持图片输入）"
        modelField.accessibilityLabel = "模型名称"
        modelField.text = "gpt-4o-mini"
        modelField.autocapitalizationType = .none
        endpointField.addAction(UIAction { [weak self] _ in
            self?.apiKeyField.text = nil
        }, for: .editingChanged)
        if let address = endpointField.text, !address.isEmpty,
           let saved = KeychainStore.read(key: "ai-api-key." + address) ??
               (UserDefaults.standard.string(forKey: "sf.ai.endpoint") == address &&
                !UserDefaults.standard.bool(forKey: "sf.ai.endpoint.scoped") ? KeychainStore.read(key: "ai-api-key") : nil) {
            apiKeyField.text = saved
        }

        promptField.font = .preferredFont(forTextStyle: .body)
        promptField.adjustsFontForContentSizeCategory = true
        promptField.accessibilityLabel = "提问内容"
        promptField.text = "请分步讲解这道题的思路与易错点。"
        promptField.layer.cornerRadius = SFDesignTokens.cornerCard
        promptField.layer.cornerCurve = .continuous
        promptField.layer.borderWidth = 0.6
        promptField.layer.borderColor = SFDesignTokens.hairlineBorder.cgColor
        promptField.backgroundColor = SFDesignTokens.surfaceElevated
        promptField.textContainerInset = UIEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        promptField.heightAnchor.constraint(greaterThanOrEqualToConstant: 72).isActive = true

        responseView.isEditable = false
        responseView.font = .preferredFont(forTextStyle: .body)
        responseView.adjustsFontForContentSizeCategory = true
        responseView.accessibilityLabel = "助教回答"
        responseView.layer.cornerRadius = SFDesignTokens.cornerCard
        responseView.layer.cornerCurve = .continuous
        responseView.layer.borderWidth = 0.6
        responseView.layer.borderColor = SFDesignTokens.hairlineBorder.cgColor
        responseView.backgroundColor = SFDesignTokens.surfaceElevated
        responseView.textContainerInset = UIEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        responseStatusLabel.text = "输入问题后开始解答。"
        responseStatusLabel.font = .preferredFont(forTextStyle: .footnote)
        responseStatusLabel.adjustsFontForContentSizeCategory = true
        responseStatusLabel.textColor = .secondaryLabel
        responseStatusLabel.numberOfLines = 0
        let snapshotLabel = UILabel()
        snapshotLabel.text = attachedSnapshot == nil ? "未提供画布截图" : "发送画布截图（需多模态模型）"
        snapshotLabel.font = .preferredFont(forTextStyle: .footnote)
        snapshotLabel.adjustsFontForContentSizeCategory = true
        snapshotSwitch.accessibilityLabel = "发送画布截图"
        snapshotLabel.numberOfLines = 0
        snapshotSwitch.isEnabled = attachedSnapshot != nil
        snapshotSwitch.isOn = false
        let snapshotRow = UIStackView(arrangedSubviews: [snapshotLabel, snapshotSwitch])
        snapshotRow.spacing = 8

        let stageSeg = UISegmentedControl(items: SFTeachingStage.allCases.map(\.rawValue))
        stageSeg.selectedSegmentIndex = SFTeachingStage.allCases.firstIndex(of: selectedStage) ?? 2
        stageSeg.addAction(UIAction { [weak self] _ in
            guard SFTeachingStage.allCases.indices.contains(stageSeg.selectedSegmentIndex) else { return }
            self?.selectedStage = SFTeachingStage.allCases[stageSeg.selectedSegmentIndex]
        }, for: .valueChanged)

        let sendBtn = makeBtn("开始解答", color: SFDesignTokens.accentBlue) { [weak self] in
            self?.sendPrompt()
        }
        let stopBtn = makeBtn("停止", color: SFDesignTokens.accentRose.withAlphaComponent(0.14)) { [weak self] in
            guard let self = self else { return }
            self.streamTask?.cancel()
            self.requestID = UUID()
            self.isStreaming = false
            self.responseStatusLabel.text = self.answerText.isEmpty ? "已停止解答。" : "已停止解答，可使用已生成的内容。"
            self.updateAnswerActions()
        }
        stopBtn.setTitleColor(SFDesignTokens.accentRose, for: .normal)
        let copyBtn = makeBtn("复制", color: SFDesignTokens.subtleFill) { [weak self] in
            guard let self = self else { return }
            let txt = self.answerText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !txt.isEmpty else { return }
            UIPasteboard.general.string = txt
            self.responseStatusLabel.text = self.isStreaming ? "正在生成回答；已复制当前内容。" : "已复制回答。"
        }
        copyBtn.setTitleColor(.label, for: .normal)
        let insertBtn = makeBtn("插入卡片", color: SFDesignTokens.accentTeal.withAlphaComponent(0.15)) { [weak self] in
            guard let self = self else { return }
            let txt = self.answerText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !txt.isEmpty else { return }
            self.onInsertAnswerCard?(SFTextCard(worldRect: CGRect(x: 120, y: 260, width: 420, height: 180), text: txt))
            if !self.isEmbedded { self.dismiss(animated: true) }
        }
        insertBtn.setTitleColor(SFDesignTokens.accentTeal, for: .normal)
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
        settingsButton.tintColor = .systemBlue
        settingsButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        settingsButton.accessibilityValue = "已收起"
        settingsButton.addAction(UIAction { [weak settings, weak settingsButton] _ in
            guard let settings = settings else { return }
            settings.isHidden.toggle()
            settingsButton?.accessibilityValue = settings.isHidden ? "已收起" : "已展开"
        }, for: .touchUpInside)
        let stack = UIStackView(arrangedSubviews: [stageSeg, promptField, snapshotRow, btnRow, responseStatusLabel, responseView, settingsButton, settings])
        stack.axis = .vertical
        stack.spacing = 10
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
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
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

    private func applyProviderDefaults() {
        apiKeyField.text = nil
        switch providerSeg.selectedSegmentIndex {
        case 1: endpointField.text = "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions"; modelField.text = "gemini-2.5-flash"
        case 2: endpointField.text = "https://localhost:8000/v1/chat/completions"; modelField.text = ""
        default: endpointField.text = "https://api.openai.com/v1/chat/completions"; modelField.text = "gpt-4o-mini"
        }
    }

    private func sendPrompt() {
        streamTask?.cancel()
        isStreaming = false
        let id = UUID()
        requestID = id
        updateAnswerActions()
        let rawURL = endpointField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let url = URL(string: rawURL), url.scheme?.lowercased() == "https", url.host != nil, url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else {
            responseStatusLabel.text = "API 地址无效，请在服务设置中检查地址。"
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
        guard !model.isEmpty else { responseStatusLabel.text = "请在服务设置中输入模型名称。"; return }
        var userContent: Any = promptField.text ?? ""
        if snapshotSwitch.isOn {
            guard let image = attachedSnapshot, let jpeg = image.jpegData(compressionQuality: 0.8) else {
                responseStatusLabel.text = "无法处理画布截图，请重试或关闭截图后再发送。"
                return
            }
            userContent = [["type": "text", "text": promptField.text ?? ""],
                           ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64,\(jpeg.base64EncodedString())"]]] as [[String: Any]]
        }
        let payload: [String: Any] = [
            "model": model,
            "stream": true,
            "messages": [
                ["role": "system", "content": "你是 SampiFolio 数学助教，当前教学阶段：\(selectedStage.rawValue)。"],
                ["role": "user", "content": userContent]
            ]
        ]
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else {
            responseStatusLabel.text = "无法准备请求，请重试。"
            return
        }
        answerText = ""
        responseView.text = ""
        isStreaming = true
        responseStatusLabel.text = "正在生成回答…"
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
                            self.updateAnswerActions()
                        }
                    }
                }
                DispatchQueue.main.async { [weak self] in
                    guard let self = self, self.requestID == id else { return }
                    self.isStreaming = false
                    self.responseStatusLabel.text = self.answerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "未收到回答，请检查服务设置后重试。" : "回答已完成。"
                    self.updateAnswerActions()
                }
            } catch {
                let message = error.localizedDescription
                DispatchQueue.main.async { [weak self] in
                    guard let self = self, self.requestID == id else { return }
                    self.isStreaming = false
                    self.responseStatusLabel.text = "解答未完成：\(message)。请检查服务设置后重试。"
                    self.updateAnswerActions()
                }
            }
        }
    }

    private func updateAnswerActions() {
        let hasAnswer = !answerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        stopButton?.isEnabled = isStreaming
        copyButton?.isEnabled = hasAnswer
        insertButton?.isEnabled = hasAnswer && onInsertAnswerCard != nil
    }

    private func makeBtn(_ title: String, color: UIColor, action: @escaping () -> Void) -> UIButton {
        let b = UIButton(type: .system)
        b.setTitle(title, for: .normal)
        SFDesignTokens.styleActionButton(b)
        b.backgroundColor = color
        b.setTitleColor(.white, for: .normal)
        b.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        b.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return b
    }

    deinit {
        streamTask?.cancel()
    }
}
