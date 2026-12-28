import UIKit
import SFNetwork
import SFModel
import SFUIKitDesign

/// Multi-provider online multimodal OCR fallback aligned with Android `OnlineOcrClient.kt`
/// (DeepSeek / Gemini / Doubao / Custom OpenAI-compatible HTTPS endpoint).
public enum SFOnlineOCRProvider: String, CaseIterable, Codable {
    case deepseek = "deepseek"
    case gemini = "gemini"
    case doubao = "doubao"
    case custom = "custom"

    public var displayName: String {
        switch self {
        case .deepseek: return "DeepSeek"
        case .gemini: return "Gemini"
        case .doubao: return "豆包 (Ark)"
        case .custom: return "自定义 HTTPS"
        }
    }

    public var defaultBaseURL: String {
        switch self {
        case .deepseek: return "https://api.deepseek.com"
        case .gemini: return "https://generativelanguage.googleapis.com"
        case .doubao: return "https://ark.cn-beijing.volces.com/api/v3"
        case .custom: return "https://api.openai.com/v1"
        }
    }

    public var defaultModel: String {
        switch self {
        case .deepseek: return "deepseek-chat"
        case .gemini: return "gemini-2.5-flash"
        case .doubao: return "doubao-1-5-vision-pro-32k"
        case .custom: return "gpt-4o-mini"
        }
    }
}

/// Never replay the image or credentials at a redirect target, including for 307/308.
private final class NoRedirectSessionDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

public enum OnlineOcrClient {
    private static let noRedirectSession = URLSession(
        configuration: .ephemeral, delegate: NoRedirectSessionDelegate(), delegateQueue: nil
    )
    private static let providerKey = "sf.ocr.online.provider"
    private static let baseURLKey = "sf.ocr.online.baseURL"
    private static let modelKey = "sf.ocr.online.model"
    private static let defaultSystemPrompt = "Transcribe only mathematical formulas into clean standard LaTeX without markdown fences or explanations."

    public static var currentProvider: SFOnlineOCRProvider {
        get { SFOnlineOCRProvider(rawValue: UserDefaults.standard.string(forKey: providerKey) ?? "") ?? .gemini }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: providerKey) }
    }

    public static func baseURL(for provider: SFOnlineOCRProvider) -> String {
        let scopedKey = "\(baseURLKey).\(provider.rawValue)"
        if let scoped = UserDefaults.standard.string(forKey: scopedKey), !scoped.isEmpty {
            return scoped
        }
        // Migration fallback from legacy single-provider key
        if provider == currentProvider, let legacy = UserDefaults.standard.string(forKey: baseURLKey), !legacy.isEmpty {
            return legacy
        }
        return provider.defaultBaseURL
    }

    public static func setBaseURL(_ value: String, for provider: SFOnlineOCRProvider) {
        let normalized = normalizeBaseURL(value)
        UserDefaults.standard.set(normalized, forKey: "\(baseURLKey).\(provider.rawValue)")
        if provider == currentProvider {
            UserDefaults.standard.set(normalized, forKey: baseURLKey)
        }
    }

    public static func model(for provider: SFOnlineOCRProvider) -> String {
        let scopedKey = "\(modelKey).\(provider.rawValue)"
        if let scoped = UserDefaults.standard.string(forKey: scopedKey), !scoped.isEmpty {
            return scoped
        }
        if provider == currentProvider, let legacy = UserDefaults.standard.string(forKey: modelKey), !legacy.isEmpty {
            return legacy
        }
        return provider.defaultModel
    }

    public static func setModel(_ value: String, for provider: SFOnlineOCRProvider) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        UserDefaults.standard.set(trimmed, forKey: "\(modelKey).\(provider.rawValue)")
        if provider == currentProvider {
            UserDefaults.standard.set(trimmed, forKey: modelKey)
        }
    }

    public static var baseURL: String {
        get { baseURL(for: currentProvider) }
        set { setBaseURL(newValue, for: currentProvider) }
    }

    public static var model: String {
        get { model(for: currentProvider) }
        set { setModel(newValue, for: currentProvider) }
    }

    static func normalizeBaseURL(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") {
            s.removeLast()
        }
        return s
    }

    public static func keychainKey(for provider: SFOnlineOCRProvider) -> String {
        "online-ocr-key." + provider.rawValue
    }

    public static func recognize(image: UIImage) async throws -> String {
        try await recognize(image: image, mode: .formula, provider: currentProvider)
    }

    static func validatedBaseURL(_ raw: String) -> URL? {
        guard let url = URL(string: normalizeBaseURL(raw)), url.scheme?.lowercased() == "https",
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil else { return nil }
        return url
    }

    static func prompts(mode: SFOCRMode, custom: String) -> (system: String, user: String) {
        if mode == .text {
            return ("Transcribe the image as plain text in its original language. Preserve line breaks.",
                    "Output only the transcribed text.")
        }
        return (custom.isEmpty ? defaultSystemPrompt : custom, "Output only the LaTeX formula.")
    }

    static func recognize(image: UIImage, mode: SFOCRMode, provider: SFOnlineOCRProvider) async throws -> String {
        try Task.checkCancellation()
        guard let apiKey = KeychainStore.read(key: keychainKey(for: provider)), !apiKey.isEmpty else {
            throw NSError(domain: "OnlineOCR", code: 1, userInfo: [NSLocalizedDescriptionKey: "请先在「在线 OCR 设置」中填写 \(provider.displayName) 的 API Key"])
        }
        let rawBase = normalizeBaseURL(baseURL(for: provider))
        guard let base = validatedBaseURL(rawBase) else {
            throw NSError(domain: "OnlineOCR", code: 2, userInfo: [NSLocalizedDescriptionKey: "在线 OCR 地址必须为有效 HTTPS URL"])
        }
        let endpointPath = provider == .gemini ? "v1beta/openai/chat/completions" : "chat/completions"
        let lowerPath = base.path.lowercased()
        let endpoint: URL
        if lowerPath.hasSuffix("/chat/completions") {
            endpoint = base
        } else if provider == .gemini && lowerPath.hasSuffix("/v1beta/openai") {
            endpoint = base.appendingPathComponent("chat/completions")
        } else {
            endpoint = base.appendingPathComponent(endpointPath)
        }
        try Task.checkCancellation()
        let pixels = max(image.size.width, image.size.height) * image.scale
        guard image.size.width > 0, image.size.height > 0, pixels.isFinite, pixels > 0, pixels <= 32768,
              image.size.width * image.size.height * image.scale * image.scale <= 64_000_000 else {
            throw NSError(domain: "OnlineOCR", code: 6, userInfo: [NSLocalizedDescriptionKey: "原图过大，请先裁切"])
        }
        let ratio = min(1, 2048 / pixels) * image.scale
        let size = CGSize(width: max(1, (image.size.width * ratio).rounded()), height: max(1, (image.size.height * ratio).rounded()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let jpeg = UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.85) { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        guard !jpeg.isEmpty, jpeg.count <= 6 * 1024 * 1024 else {
            throw NSError(domain: "OnlineOCR", code: 3, userInfo: [NSLocalizedDescriptionKey: "图片编码失败"])
        }
        let customPrompt = UserDefaults.standard.string(forKey: "sf.ai.customOcrPrompt")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let prompt = prompts(mode: mode, custom: customPrompt)
        let body: [String: Any] = [
            "model": model(for: provider),
            "temperature": 0,
            "messages": [
                ["role": "system", "content": prompt.system],
                ["role": "user", "content": [
                    ["type": "text", "text": prompt.user],
                    ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64,\(jpeg.base64EncodedString())"]]
                ]]
            ]
        ]
        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.timeoutInterval = 30
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        try Task.checkCancellation()
        let (bytes, resp) = try await noRedirectSession.bytes(for: req)
        defer { bytes.task.cancel() }
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
            let message: String
            switch code {
            case 300...399: message = "服务端返回重定向，已拒绝转发请求"
            case 401, 403: message = "请检查 API Key 和模型访问权限"
            case 429: message = "调用过于频繁或额度不足"
            case 500...599: message = "服务暂时不可用，请稍后重试"
            default: message = "服务返回 HTTP \(code)"
            }
            throw NSError(domain: "OnlineOCR", code: 4, userInfo: [NSLocalizedDescriptionKey: message])
        }
        let limit = 512 * 1024
        let tooLarge = NSError(domain: "OnlineOCR", code: 7, userInfo: [NSLocalizedDescriptionKey: "返回内容过大"])
        guard resp.expectedContentLength <= Int64(limit) else { throw tooLarge }
        var data = Data()
        let deadline = ProcessInfo.processInfo.systemUptime + 60
        for try await byte in bytes {
            guard data.count < limit else { throw tooLarge }
            try Task.checkCancellation()
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw URLError(.timedOut) }
            data.append(byte)
        }
        try Task.checkCancellation()
        return try parseResponse(data, mode: mode)
    }

    static func parseResponse(_ data: Data, mode: SFOCRMode) throws -> String {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let choice = choices.first, choice["finish_reason"] as? String != "length",
              let message = choice["message"] as? [String: Any] else {
            throw NSError(domain: "OnlineOCR", code: 5, userInfo: [NSLocalizedDescriptionKey: "在线 OCR 返回结果缺失或不完整"])
        }
        let parts = message["content"] as? [[String: Any]]
        let raw = (message["content"] as? String) ?? parts?.compactMap { $0["text"] as? String }.joined() ?? ""
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if mode == .formula {
            let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            if lines.count >= 3, let first = lines.first,
               ["```", "```latex", "```tex", "```math"].contains(first.lowercased()),
               lines.last == "```", !lines.dropFirst().dropLast().contains("```") {
                text = lines.dropFirst().dropLast().joined(separator: "\n")
            }
            text = SFLatexSanitizer.sanitize(text)
        }
        guard !text.isEmpty else {
            throw NSError(domain: "OnlineOCR", code: 5, userInfo: [NSLocalizedDescriptionKey: "未能解析在线 OCR 返回结果"])
        }
        return text
    }
}

/// Pure UIKit configuration sheet for multi-provider online OCR fallback.
public final class OnlineOcrSettingsViewController: UIViewController {
    private let providerSeg = UISegmentedControl(items: SFOnlineOCRProvider.allCases.map(\.displayName))
    private let urlField = UITextField()
    private let modelField = UITextField()
    private let keyField = UITextField()
    private let statusLabel = UILabel()

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "在线 OCR 回退设置"
        SFDesignTokens.styleForm(view)

        let toolbar = UIToolbar()
        toolbar.sizeToFit()
        toolbar.items = [
            UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil),
            UIBarButtonItem(title: "收起键盘", style: .done, target: self, action: #selector(dismissKeyboard))
        ]

        let cur = OnlineOcrClient.currentProvider
        providerSeg.selectedSegmentIndex = SFOnlineOCRProvider.allCases.firstIndex(of: cur) ?? 1
        providerSeg.accessibilityLabel = "在线 OCR 服务商"
        providerSeg.addAction(UIAction { [weak self] _ in self?.applyDefaultsForSelection() }, for: .valueChanged)

        SFDesignTokens.styleInput(urlField)
        urlField.autocapitalizationType = .none
        urlField.keyboardType = .URL
        urlField.accessibilityLabel = "API Base URL"
        urlField.inputAccessoryView = toolbar
        urlField.text = OnlineOcrClient.baseURL(for: cur)

        SFDesignTokens.styleInput(modelField)
        modelField.autocapitalizationType = .none
        modelField.accessibilityLabel = "视觉模型名称"
        modelField.inputAccessoryView = toolbar
        modelField.text = OnlineOcrClient.model(for: cur)

        SFDesignTokens.styleInput(keyField)
        keyField.placeholder = "API Key（加密存入 Keychain）"
        keyField.accessibilityLabel = "API Key"
        keyField.isSecureTextEntry = true
        keyField.inputAccessoryView = toolbar
        keyField.text = KeychainStore.read(key: OnlineOcrClient.keychainKey(for: cur))

        statusLabel.font = .preferredFont(forTextStyle: .footnote)
        statusLabel.adjustsFontForContentSizeCategory = true
        statusLabel.textColor = .secondaryLabel
        statusLabel.numberOfLines = 0
        statusLabel.text = "支持 DeepSeek / Gemini / 豆包 / 自定义 HTTPS OpenAI 兼容端点。仅在点击「在线识别」时上传当前裁切图。"

        let saveBtn = SFDesignTokens.button(configuration: SFDesignTokens.actionConfiguration("保存设置", role: .primary))
        saveBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        saveBtn.addAction(UIAction { [weak self] _ in self?.save() }, for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [
            SFDesignTokens.sectionLabel("服务商"), providerSeg,
            SFDesignTokens.sectionLabel("API Base URL（HTTPS）"), urlField,
            SFDesignTokens.sectionLabel("视觉模型名称"), modelField,
            SFDesignTokens.sectionLabel("API Key"), keyField,
            saveBtn, statusLabel
        ])
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false

        let scroll = UIScrollView()
        scroll.keyboardDismissMode = .interactive
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
        view.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 18),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -18),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -36)
        ])
    }

    @objc private func dismissKeyboard() { view.endEditing(true) }

    private func selectedProvider() -> SFOnlineOCRProvider {
        SFOnlineOCRProvider.allCases[max(0, min(SFOnlineOCRProvider.allCases.count - 1, providerSeg.selectedSegmentIndex))]
    }

    private func applyDefaultsForSelection() {
        let p = selectedProvider()
        urlField.text = OnlineOcrClient.baseURL(for: p)
        modelField.text = OnlineOcrClient.model(for: p)
        keyField.text = KeychainStore.read(key: OnlineOcrClient.keychainKey(for: p))
    }

    private func save() {
        let p = selectedProvider()
        let normalizedURL = OnlineOcrClient.normalizeBaseURL(urlField.text ?? "")
        guard OnlineOcrClient.validatedBaseURL(normalizedURL) != nil else {
            statusLabel.textColor = .systemRed
            statusLabel.text = "请输入有效的 HTTPS Base URL（不含用户名/密码/查询参数）。"
            return
        }
        statusLabel.textColor = .secondaryLabel
        OnlineOcrClient.currentProvider = p
        OnlineOcrClient.setBaseURL(normalizedURL, for: p)
        OnlineOcrClient.setModel(modelField.text ?? "", for: p)
        let key = keyField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !key.isEmpty {
            KeychainStore.save(key: OnlineOcrClient.keychainKey(for: p), value: key)
        } else {
            KeychainStore.delete(key: OnlineOcrClient.keychainKey(for: p))
        }
        dismiss(animated: true)
    }
}
