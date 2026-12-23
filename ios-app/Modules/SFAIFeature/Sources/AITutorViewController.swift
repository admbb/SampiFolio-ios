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
    private var streamTask: Task<Void, Never>?
    private var selectedStage: SFTeachingStage = .example

    public var attachedSnapshot: UIImage?
    public var onInsertAnswerCard: ((SFTextCard) -> Void)?

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "AI 数学助教（SSE 流式）"
        view.backgroundColor = .systemGroupedBackground

        providerSeg.selectedSegmentIndex = 0
        providerSeg.addAction(UIAction { [weak self] _ in self?.applyProviderDefaults() }, for: .valueChanged)

        endpointField.borderStyle = .roundedRect
        endpointField.autocapitalizationType = .none
        endpointField.keyboardType = .URL
        endpointField.text = UserDefaults.standard.string(forKey: "sf.ai.endpoint") ?? "https://api.openai.com/v1/chat/completions"

        apiKeyField.placeholder = "API Key（加密存入 Keychain）"
        apiKeyField.isSecureTextEntry = true
        apiKeyField.borderStyle = .roundedRect
        if let saved = KeychainStore.load(account: "ai-api-key") {
            apiKeyField.text = saved
        }

        promptField.font = .systemFont(ofSize: 15)
        promptField.text = "请分步讲解这道题的思路与易错点。"
        promptField.layer.cornerRadius = 10
        promptField.backgroundColor = .secondarySystemGroupedBackground
        promptField.heightAnchor.constraint(equalToConstant: 72).isActive = true

        responseView.isEditable = false
        responseView.font = .systemFont(ofSize: 15)
        responseView.layer.cornerRadius = 10
        responseView.backgroundColor = .secondarySystemGroupedBackground
        responseView.text = attachedSnapshot == nil ? "等待提问…" : "已附带当前画布截图上下文，点击「开始解答」流式输出。"

        let sendBtn = makeBtn("开始解答（SSE）", color: SFDesignTokens.accentBlue) { [weak self] in
            self?.sendPrompt()
        }
        let insertBtn = makeBtn("插入解答卡片到画布", color: .systemGreen) { [weak self] in
            guard let self = self else { return }
            let txt = self.responseView.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !txt.isEmpty else { return }
            self.onInsertAnswerCard?(SFTextCard(worldRect: CGRect(x: 120, y: 260, width: 420, height: 180), text: txt))
            self.dismiss(animated: true)
        }
        let btnRow = UIStackView(arrangedSubviews: [sendBtn, insertBtn])
        btnRow.spacing = 8
        btnRow.distribution = .fillEqually

        let stack = UIStackView(arrangedSubviews: [providerSeg, endpointField, apiKeyField, promptField, btnRow, responseView])
        stack.axis = .vertical
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 14),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -14)
        ])
    }

    private func applyProviderDefaults() {
        switch providerSeg.selectedSegmentIndex {
        case 1: endpointField.text = "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions"
        case 2: endpointField.text = "http://192.168.100.159:8000/v1/chat/completions"
        default: endpointField.text = "https://api.openai.com/v1/chat/completions"
        }
    }

    private func sendPrompt() {
        streamTask?.cancel()
        let rawURL = endpointField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let url = URL(string: rawURL) else {
            responseView.text = "无效的 API 地址"
            return
        }
        let key = apiKeyField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        UserDefaults.standard.set(rawURL, forKey: "sf.ai.endpoint")
        if !key.isEmpty {
            KeychainStore.save(account: "ai-api-key", secret: key)
        }

        let payload: [String: Any] = [
            "model": providerSeg.selectedSegmentIndex == 1 ? "gemini-2.5-flash" : "gpt-4o-mini",
            "stream": true,
            "messages": [
                ["role": "system", "content": "你是 SampiFolio 数学助教，当前教学阶段：\(selectedStage.rawValue)。"],
                ["role": "user", "content": promptField.text ?? ""]
            ]
        ]
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else { return }
        responseView.text = ""

        streamTask = Task { @MainActor [weak self] in
            guard let self = self else { return }
            do {
                try await self.sseClient.streamPrompt(endpoint: url, apiKey: key, bodyJSON: body) { [weak self] chunk in
                    DispatchQueue.main.async {
                        guard let self = self else { return }
                        if let data = chunk.data(using: .utf8),
                           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                           let choices = json["choices"] as? [[String: Any]],
                           let delta = choices.first?["delta"] as? [String: Any],
                           let content = delta["content"] as? String {
                            self.responseView.text.append(content)
                        }
                    }
                }
            } catch {
                self.responseView.text.append("\n[错误] \(error.localizedDescription)")
            }
        }
    }

    private func makeBtn(_ title: String, color: UIColor, action: @escaping () -> Void) -> UIButton {
        let b = UIButton(type: .system)
        b.setTitle(title, for: .normal)
        b.titleLabel?.font = .systemFont(ofSize: 13, weight: .semibold)
        b.backgroundColor = color
        b.setTitleColor(.white, for: .normal)
        b.layer.cornerRadius = 10
        b.heightAnchor.constraint(equalToConstant: 42).isActive = true
        b.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return b
    }

    deinit {
        streamTask?.cancel()
    }
}
