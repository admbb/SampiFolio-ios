import UIKit
import SFNetwork
import SFModel
import SFUIKitDesign

/// Multi-provider online multimodal OCR fallback aligned with Android `OnlineOcrClient.kt`
/// (DeepSeek / Gemini / Doubao / Custom OpenAI-compatible HTTPS endpoint).
public enum SFOnlineOCRProvider: String, CaseIterable, Codable, Sendable {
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
    static let configurationQueue = DispatchQueue(label: "sf.ocr.configuration", qos: .userInitiated)
    // Process-local generation, accessed only on configurationQueue. Also tracks key-only changes.
    fileprivate static var generation: UInt64 = 0
    private static let providerKey = "sf.ocr.online.provider"
    private static let baseURLKey = "sf.ocr.online.baseURL"
    private static let modelKey = "sf.ocr.online.model"
    private static let defaultSystemPrompt = "Transcribe only mathematical formulas into clean standard LaTeX without markdown fences or explanations."

    public static var currentProvider: SFOnlineOCRProvider {
        get { Preferences().current }
        set {
            configurationQueue.sync {
                let storage = Preferences()
                let config = storage.load(newValue)
                try? storage.save(config, url: config.url, model: config.model, key: "")
            }
        }
    }

    public static func baseURL(for provider: SFOnlineOCRProvider) -> String {
        Preferences().load(provider).url
    }

    public static func setBaseURL(_ value: String, for provider: SFOnlineOCRProvider) {
        configurationQueue.sync {
            let storage = Preferences()
            let current = storage.load(provider)
            try? storage.save(current, url: value, model: current.model, key: "", activate: false)
        }
    }

    public static func model(for provider: SFOnlineOCRProvider) -> String {
        Preferences().load(provider).model
    }

    public static func setModel(_ value: String, for provider: SFOnlineOCRProvider) {
        configurationQueue.sync {
            let storage = Preferences()
            let current = storage.load(provider)
            try? storage.save(current, url: current.url, model: value, key: "", activate: false)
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

    struct Configuration: Equatable {
        let provider: SFOnlineOCRProvider
        let url: String
        let model: String
    }

    // All production reads for an upload and all edits share configurationQueue.
    struct Preferences {
        var defaults: UserDefaults = .standard
        var credentials: SFSettingsCredentials = .live

        var current: SFOnlineOCRProvider {
            SFOnlineOCRProvider(rawValue: defaults.string(forKey: providerKey) ?? "") ?? .gemini
        }

        func load(_ provider: SFOnlineOCRProvider) -> Configuration {
            func value(_ key: String, fallback: String) -> String {
                if let scoped = defaults.string(forKey: key + "." + provider.rawValue), !scoped.isEmpty { return scoped }
                if current == provider, let old = defaults.string(forKey: key), !old.isEmpty { return old }
                return fallback
            }
            return Configuration(provider: provider, url: value(baseURLKey, fallback: provider.defaultBaseURL),
                                 model: value(modelKey, fallback: provider.defaultModel))
        }

        func hasKey(_ provider: SFOnlineOCRProvider) throws -> Bool {
            try !(credentials.read(keychainKey(for: provider)) ?? "").isEmpty
        }

        func clear(_ original: Configuration) throws {
            guard load(original.provider) == original else { throw SFSettingsCredentials.Failure.stale }
            try credentials.replace(keychainKey(for: original.provider), with: nil)
            if defaults === UserDefaults.standard { OnlineOcrClient.generation &+= 1 }
        }

        func save(_ original: Configuration, url: String, model: String, key: String, activate: Bool = true) throws {
            let p = original.provider
            let address = normalizeBaseURL(url)
            let name = model.trimmingCharacters(in: .whitespacesAndNewlines)
            guard load(p) == original else { throw SFSettingsCredentials.Failure.stale }
            guard validatedBaseURL(address) != nil, !name.isEmpty else {
                throw NSError(domain: "OnlineOCR", code: 2, userInfo: [
                    NSLocalizedDescriptionKey: "请输入有效 HTTPS 地址和模型 ID，不含账户、查询或片段。"])
            }
            // One key per provider: split a change of destination into explicit steps.
            // Even an interrupted edit cannot associate the old key with a new host.
            if address != normalizeBaseURL(original.url) {
                if try hasKey(p) {
                    throw NSError(domain: "OnlineOCR", code: 8, userInfo: [
                        NSLocalizedDescriptionKey: "请先清除该服务商原地址的密钥，再保存新地址。"])
                }
                if !key.isEmpty {
                    throw NSError(domain: "OnlineOCR", code: 9, userInfo: [
                        NSLocalizedDescriptionKey: "请先留空密钥保存新地址，再为新地址填写密钥。"])
                }
            }
            if !key.isEmpty { try credentials.replace(keychainKey(for: p), with: key) }

            func store(_ config: Configuration) {
                defaults.set(config.url, forKey: baseURLKey + "." + config.provider.rawValue)
                defaults.set(config.model, forKey: modelKey + "." + config.provider.rawValue)
            }
            if activate, current != p { store(load(current)) } // Pin legacy values to the old provider.
            store(Configuration(provider: p, url: address, model: name))
            if activate || current == p {
                defaults.set(address, forKey: baseURLKey)
                defaults.set(name, forKey: modelKey)
                defaults.set(p.rawValue, forKey: providerKey)
            }
            if defaults === UserDefaults.standard { OnlineOcrClient.generation &+= 1 }
        }
    }

    public static func recognize(image: UIImage) async throws -> String {
        try await recognize(image: image, mode: .formula, provider: currentProvider)
    }

    static func validatedBaseURL(_ raw: String) -> URL? {
        let text = normalizeBaseURL(raw)
        guard !text.contains("\\"),
              text.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil,
              let url = URL(string: text), url.scheme?.lowercased() == "https",
              (1...65535).contains(url.port ?? 443),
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
        let (config, secret) = try await withCheckedThrowingContinuation {
            (continuation: CheckedContinuation<(Configuration, String?), Error>) in
            configurationQueue.async {
                continuation.resume(with: Result {
                    (Preferences().load(provider), try KeychainStore.readChecked(key: keychainKey(for: provider)))
                })
            }
        }
        guard let apiKey = secret, !apiKey.isEmpty else {
            throw NSError(domain: "OnlineOCR", code: 1, userInfo: [NSLocalizedDescriptionKey: "请先在「在线 OCR 设置」中填写 \(provider.displayName) 的 API Key"])
        }
        let rawBase = normalizeBaseURL(config.url)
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
            "model": config.model,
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
    public var isInline = false
    public var onChanged: (() -> Void)?
    var preferences = OnlineOcrClient.Preferences()
    private static let changed = Notification.Name("sf.ocr.configurationChanged")
    private var original: OnlineOcrClient.Configuration?
    private var dirty = false
    private var busy = false
    private var generation = 0
    private var loadedGeneration: UInt64?
    private let keyStatus = SFGlassComponents.label("", .footnote, color: .secondaryLabel)
    private let saveBtn = SFDesignTokens.button(configuration: SFDesignTokens.actionConfiguration("保存设置", role: .primary))
    private lazy var clearBtn: UIButton = SFGlassComponents.action("清除原地址密钥") { [weak self] in
        self?.confirm.isHidden = false
    }
    private lazy var confirm: UIStackView = SFGlassComponents.vertical([
        SFGlassComponents.label("确认清除该服务商已保存的密钥？", .body),
        SFGlassComponents.action("确认清除") { [weak self] in self?.commit(clear: true) },
        SFGlassComponents.action("取消") { [weak self] in self?.confirm.isHidden = true }
    ], gap: 6)
    private lazy var reloadBtn: UIButton = SFGlassComponents.action("放弃草稿并重新载入") { [weak self] in
        self?.loadCurrent()
    }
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

        if isInline { view.backgroundColor = .clear }
        providerSeg.accessibilityLabel = "在线 OCR 服务商"
        providerSeg.accessibilityIdentifier = "settings.ocr.provider"
        providerSeg.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        providerSeg.addAction(UIAction { [weak self] _ in self?.applyDefaultsForSelection() }, for: .valueChanged)

        SFDesignTokens.styleInput(urlField)
        urlField.autocapitalizationType = .none
        urlField.keyboardType = .URL
        urlField.accessibilityLabel = "API Base URL"
        urlField.inputAccessoryView = toolbar
        urlField.accessibilityIdentifier = "settings.ocr.url"

        SFDesignTokens.styleInput(modelField)
        modelField.autocapitalizationType = .none
        modelField.accessibilityLabel = "视觉模型名称"
        modelField.inputAccessoryView = toolbar
        modelField.accessibilityIdentifier = "settings.ocr.model"

        SFDesignTokens.styleInput(keyField)
        keyField.placeholder = "留空保留当前地址密钥"
        keyField.accessibilityLabel = "API Key"
        keyField.isSecureTextEntry = true
        keyField.inputAccessoryView = toolbar
        keyField.accessibilityIdentifier = "settings.ocr.key"
        keyStatus.accessibilityIdentifier = "settings.ocr.keyStatus"
        for field in [urlField, modelField, keyField] {
            field.autocorrectionType = .no
            field.autocapitalizationType = .none
            field.addAction(UIAction { [weak self, weak field] _ in
                guard let self else { return }
                self.dirty = true
                self.confirm.isHidden = true
                self.reloadBtn.isHidden = false
                if field === self.urlField {
                    self.keyField.text = nil
                    self.keyStatus.text = "更换地址前请先清除原密钥。新地址保存后再录入新密钥。"
                }
                self.statusLabel.text = "尚未保存"
            }, for: .editingChanged)
        }

        statusLabel.font = .preferredFont(forTextStyle: .footnote)
        statusLabel.adjustsFontForContentSizeCategory = true
        statusLabel.textColor = .secondaryLabel
        statusLabel.numberOfLines = 0
        statusLabel.accessibilityIdentifier = "settings.ocr.status"
        saveBtn.accessibilityIdentifier = "settings.ocr.save"
        clearBtn.accessibilityIdentifier = "settings.ocr.clear"
        confirm.isHidden = true
        reloadBtn.isHidden = true
        saveBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        saveBtn.addAction(UIAction { [weak self] _ in self?.commit(clear: false) }, for: .touchUpInside)

        let providerScroll = UIScrollView()
        let stack = UIStackView(arrangedSubviews: [
            SFDesignTokens.sectionLabel("服务商"), providerScroll,
            SFDesignTokens.sectionLabel("API Base URL（HTTPS）"), urlField,
            SFDesignTokens.sectionLabel("视觉模型名称"), modelField,
            SFDesignTokens.sectionLabel("API Key"), keyField,
            keyStatus, clearBtn, confirm, saveBtn, statusLabel, reloadBtn,
            SFGlassComponents.label("文字和公式共用此服务，仅手动点击在线识别才上传裁切图。请选择支持图片的模型。自定义提示词只用于公式。", .footnote, color: .secondaryLabel)
        ])
        stack.axis = .vertical
        providerScroll.showsHorizontalScrollIndicator = true
        providerSeg.translatesAutoresizingMaskIntoConstraints = false
        providerScroll.addSubview(providerSeg)
        NSLayoutConstraint.activate([
            providerScroll.heightAnchor.constraint(equalToConstant: 48),
            providerSeg.topAnchor.constraint(equalTo: providerScroll.contentLayoutGuide.topAnchor),
            providerSeg.bottomAnchor.constraint(equalTo: providerScroll.contentLayoutGuide.bottomAnchor),
            providerSeg.leadingAnchor.constraint(equalTo: providerScroll.contentLayoutGuide.leadingAnchor),
            providerSeg.trailingAnchor.constraint(equalTo: providerScroll.contentLayoutGuide.trailingAnchor),
            providerSeg.widthAnchor.constraint(greaterThanOrEqualTo: providerScroll.frameLayoutGuide.widthAnchor),
            providerSeg.heightAnchor.constraint(equalTo: providerScroll.frameLayoutGuide.heightAnchor)
        ])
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
        NotificationCenter.default.addObserver(self, selector: #selector(externalEdit(_:)), name: Self.changed, object: nil)
        loadCurrent()
    }

    public override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        keyField.text = nil
        confirm.isHidden = true
    }

    @objc private func externalEdit(_ notification: Notification) {
        if notification.object as? OnlineOcrSettingsViewController === self { return }
        if !dirty && !busy { loadCurrent(); return }
        original = nil
        generation += 1
        keyField.text = nil
        saveBtn.isEnabled = false
        clearBtn.isHidden = true
        confirm.isHidden = true
        reloadBtn.isHidden = false
        statusLabel.text = "配置已在其他窗口更改，请重新载入。"
    }

    private func loadCurrent() {
        providerSeg.selectedSegmentIndex = SFOnlineOCRProvider.allCases.firstIndex(of: preferences.current) ?? 1
        applyDefaultsForSelection()
    }

    @objc private func dismissKeyboard() { view.endEditing(true) }

    private func selectedProvider() -> SFOnlineOCRProvider {
        SFOnlineOCRProvider.allCases[max(0, min(SFOnlineOCRProvider.allCases.count - 1, providerSeg.selectedSegmentIndex))]
    }

    private func applyDefaultsForSelection() {
        let p = selectedProvider()
        let config = preferences.load(p)
        original = config
        urlField.text = config.url
        modelField.text = config.model
        keyField.text = nil
        dirty = p != preferences.current
        reloadBtn.isHidden = !dirty
        confirm.isHidden = true
        statusLabel.textColor = .secondaryLabel
        statusLabel.text = dirty ? "保存后切换服务商。" : "当前服务商 · \(p.displayName)"
        refreshStatus()
    }

    private func refreshStatus() {
        generation += 1
        let ticket = generation
        let p = selectedProvider()
        let storage = preferences
        keyStatus.text = "正在读取密钥状态…"
        clearBtn.isHidden = true
        saveBtn.isEnabled = false
        loadedGeneration = nil
        OnlineOcrClient.configurationQueue.async { [weak self] in
            let version = OnlineOcrClient.generation
            let result = Result { try storage.hasKey(p) }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == ticket else { return }
                switch result {
                case .success(let exists):
                    self.keyStatus.text = exists ? "原地址已存密钥 · 留空保留" : "未配置密钥，暂不能在线识别"
                    self.clearBtn.isHidden = !exists
                    self.loadedGeneration = version
                    self.saveBtn.isEnabled = true
                case .failure(let error):
                    self.keyStatus.text = error.localizedDescription
                    self.reloadBtn.isHidden = false
                }
            }
        }
    }

    private func commit(clear: Bool) {
        guard let original, let loadedGeneration, !busy else { return }
        let storage = preferences
        let url = urlField.text ?? ""
        let model = modelField.text ?? ""
        let key = keyField.text ?? ""
        busy = true
        view.endEditing(true)
        view.isUserInteractionEnabled = false
        confirm.isHidden = true
        OnlineOcrClient.configurationQueue.async { [weak self] in
            let result = Result {
                guard loadedGeneration == OnlineOcrClient.generation else { throw SFSettingsCredentials.Failure.stale }
                if clear { try storage.clear(original) }
                else { try storage.save(original, url: url, model: model, key: key) }
            }
            DispatchQueue.main.async { [weak self] in
                if case .success = result {
                    NotificationCenter.default.post(name: Self.changed, object: self)
                }
                guard let self else { return }
                self.busy = false
                self.view.isUserInteractionEnabled = true
                self.statusLabel.textColor = .secondaryLabel
                switch result {
                case .success:
                    self.keyField.text = nil
                    if clear {
                        self.refreshStatus()
                        self.statusLabel.text = "已清除原地址密钥，其他修改仍需保存。"
                    } else {
                        self.loadCurrent()
                        self.statusLabel.text = "已保存 · \(original.provider.displayName)"
                        if !self.isInline, self.view.window != nil { self.dismiss(animated: true) }
                    }
                    self.onChanged?()
                case .failure(let error):
                    self.statusLabel.textColor = .systemRed
                    self.statusLabel.text = error.localizedDescription
                    self.reloadBtn.isHidden = false
                }
                UIAccessibility.post(notification: .announcement, argument: self.statusLabel.text)
            }
        }
    }
}
