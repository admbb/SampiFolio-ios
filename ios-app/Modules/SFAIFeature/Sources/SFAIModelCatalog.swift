import UIKit
import SFNetwork
import SFUIKitDesign

/// Per-model vision capability metadata (V9 §14.7).
/// Unknown defaults to blocking image attachment until the user confirms support.
public enum SFAIVisionCapability: String, CaseIterable, Codable, Sendable {
    case supported
    case textOnly
    case unknown

    public var displayName: String {
        switch self {
        case .supported: return "可识图"
        case .textOnly: return "纯文本"
        case .unknown: return "未确认"
        }
    }
}

public struct SFAIModelEntry: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public var modelID: String
    public var displayName: String
    public var vision: SFAIVisionCapability

    public init(
        id: String = UUID().uuidString,
        modelID: String,
        displayName: String? = nil,
        vision: SFAIVisionCapability = .unknown
    ) {
        self.id = id
        self.modelID = modelID
        self.displayName = displayName.flatMap { $0.isEmpty ? nil : $0 } ?? modelID
        self.vision = vision
    }
}

public struct SFAIServiceProfile: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public var alias: String
    public var endpoint: String
    public var models: [SFAIModelEntry]

    public init(
        id: String = UUID().uuidString,
        alias: String,
        endpoint: String,
        models: [SFAIModelEntry] = []
    ) {
        self.id = id
        self.alias = alias
        self.endpoint = endpoint
        self.models = models
    }

    public var hasValidEndpoint: Bool {
        Self.validatedURL(endpoint) != nil
    }

    static func validatedURL(_ endpoint: String) -> URL? {
        let text = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.contains("\\"),
              text.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil,
              let url = URL(string: text),
              let scheme = url.scheme?.lowercased(),
              let host = url.host?.lowercased(), !host.isEmpty,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              scheme == "https" || (scheme == "http" && CollabSecurityPolicy.isTrustedLocalHost(host)) else {
            return nil
        }
        if let port = url.port, !(1...65535).contains(port) { return nil }
        return url
    }
}

public struct SFAISelection: Codable, Equatable, Sendable {
    public var profileID: String
    public var modelEntryID: String

    public init(profileID: String, modelEntryID: String) {
        self.profileID = profileID
        self.modelEntryID = modelEntryID
    }
}

/// Persistent catalog of AI service profiles and per-model vision capabilities (V9 §14.6–§14.7).
/// Migrates legacy `sf.ai.endpoint` / `sf.ai.model` keys without copying Keychain secrets across endpoints.
public enum SFAIModelCatalogStore {
    public static let profilesKey = "sf.ai.profiles.v1"
    public static let selectionKey = "sf.ai.selection.v1"

    public static func loadProfiles(defaults: UserDefaults = .standard) -> [SFAIServiceProfile] {
        if defaults.object(forKey: profilesKey) != nil {
            guard let data = defaults.data(forKey: profilesKey) else { return [] }
            return (try? JSONDecoder().decode([SFAIServiceProfile].self, from: data)) ?? []
        }
        let profiles = migrateLegacyProfiles(defaults: defaults)
        // Persist generated IDs so a later lookup resolves the same custom model.
        saveProfiles(profiles, defaults: defaults)
        return profiles
    }

    public static func saveProfiles(_ profiles: [SFAIServiceProfile], defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(profiles) {
            defaults.set(data, forKey: profilesKey)
        }
    }

    public static func loadSelection(defaults: UserDefaults = .standard) -> SFAISelection? {
        if let data = defaults.data(forKey: selectionKey),
           let decoded = try? JSONDecoder().decode(SFAISelection.self, from: data) {
            return decoded
        }
        return nil
    }

    public static func saveSelection(_ selection: SFAISelection?, defaults: UserDefaults = .standard) {
        if let selection, let data = try? JSONEncoder().encode(selection) {
            defaults.set(data, forKey: selectionKey)
        } else {
            defaults.removeObject(forKey: selectionKey)
        }
    }

    public static func resolveCurrent(defaults: UserDefaults = .standard) -> (profile: SFAIServiceProfile, model: SFAIModelEntry)? {
        let profiles = loadProfiles(defaults: defaults)
        if let sel = loadSelection(defaults: defaults) {
            guard let p = profiles.first(where: { $0.id == sel.profileID }),
                  let m = p.models.first(where: { $0.id == sel.modelEntryID }),
                  !m.modelID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return (p, m)
        }
        // A corrupt selection must not silently redirect a question to a different service.
        guard defaults.object(forKey: selectionKey) == nil else { return nil }
        if let legacy = defaults.string(forKey: "sf.ai.endpoint")?.trimmingCharacters(in: .whitespacesAndNewlines),
           !legacy.isEmpty {
            guard let profile = profiles.first(where: { $0.endpoint == legacy }) else { return nil }
            let modelID = (defaults.string(forKey: "sf.ai.model." + legacy) ?? defaults.string(forKey: "sf.ai.model") ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard let model = profile.models.first(where: { modelID.isEmpty || $0.modelID == modelID }) else { return nil }
            return (profile, model)
        }
        for profile in profiles {
            if let model = profile.models.first(where: { !$0.modelID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                return (profile, model)
            }
        }
        return nil
    }

    static func normalizedKey(_ key: String) -> String? {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.utf8.allSatisfy({ (33...126).contains($0) }) else { return nil }
        return trimmed
    }

    static func credentialStatus(for endpoint: String) -> String {
        let address = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard SFAIServiceProfile.validatedURL(address) != nil else { return "无效地址" }
        do {
            if let value = try KeychainStore.readChecked(key: "ai-api-key." + address) {
                return value.isEmpty ? "未填密钥" : "已存密钥"
            }
            if UserDefaults.standard.string(forKey: "sf.ai.endpoint")?.trimmingCharacters(in: .whitespacesAndNewlines) == address,
               !UserDefaults.standard.bool(forKey: "sf.ai.endpoint.scoped"),
               let legacy = try KeychainStore.readChecked(key: "ai-api-key"), !legacy.isEmpty { return "已存密钥" }
            return "未填密钥"
        } catch { return "暂时无法读取密钥" }
    }

    public static func apiKey(for endpoint: String, defaults: UserDefaults = .standard) -> String {
        let trimmed = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard SFAIServiceProfile.validatedURL(trimmed) != nil else { return "" }
        if let scoped = KeychainStore.read(key: "ai-api-key." + trimmed) {
            return scoped
        }
        if defaults.string(forKey: "sf.ai.endpoint")?.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed && !defaults.bool(forKey: "sf.ai.endpoint.scoped") {
            return KeychainStore.read(key: "ai-api-key") ?? ""
        }
        return ""
    }

    /// Avoid uploading a screenshot to the first cloud preset on an unconfigured installation.
    /// Self-hosted services may intentionally accept requests without credentials.
    static func requestKey(_ key: String, endpoint: String) throws -> String {
        guard let clean = normalizedKey(key) else {
            throw AITutorError.serverErrorEvent("密钥格式无效，请检查服务设置")
        }
        if clean.isEmpty {
            let presets = [openAIPreset(), geminiPreset(), deepSeekPreset(), doubaoPreset()]
            let address = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
            if presets.contains(where: { $0.endpoint == address }) {
                throw AITutorError.serverErrorEvent("请先在 AI 服务与模型设置中填写此服务的密钥")
            }
        }
        return clean
    }

    @discardableResult
    public static func saveAPIKey(_ key: String, for endpoint: String, defaults: UserDefaults = .standard) -> Bool {
        let trimmed = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard SFAIServiceProfile.validatedURL(trimmed) != nil, let clean = normalizedKey(key) else { return false }
        let account = "ai-api-key." + trimmed
        let legacy = defaults.string(forKey: "sf.ai.endpoint")?.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed
        if clean.isEmpty {
            if legacy, !KeychainStore.delete(key: "ai-api-key") { return false }
            guard KeychainStore.delete(key: account) else { return false }
        } else {
            guard KeychainStore.save(key: account, value: clean) else { return false }
        }
        if legacy { defaults.set(true, forKey: "sf.ai.endpoint.scoped") }
        return true
    }

    public static func deepSeekPreset() -> SFAIServiceProfile {
        SFAIServiceProfile(
            id: "preset-deepseek",
            alias: "DeepSeek",
            endpoint: "https://api.deepseek.com/v1/chat/completions",
            models: [
                SFAIModelEntry(id: "deepseek-r1", modelID: "deepseek-reasoner", displayName: "DeepSeek-R1", vision: .textOnly),
                SFAIModelEntry(id: "deepseek-v3", modelID: "deepseek-chat", displayName: "DeepSeek-V3", vision: .textOnly)
            ]
        )
    }

    public static func doubaoPreset() -> SFAIServiceProfile {
        SFAIServiceProfile(
            id: "preset-doubao",
            alias: "豆包（火山方舟）",
            endpoint: "https://ark.cn-beijing.volces.com/api/v3/chat/completions",
            models: [
                SFAIModelEntry(id: "doubao-15-vision-pro", modelID: "doubao-1-5-vision-pro-32k-250115", displayName: "豆包 1.5 Vision Pro", vision: .supported),
                SFAIModelEntry(id: "doubao-seed-16", modelID: "doubao-seed-1-6-250615", displayName: "豆包 Seed 1.6", vision: .supported),
                SFAIModelEntry(id: "doubao-15-pro", modelID: "doubao-1-5-pro-32k-250115", displayName: "豆包 1.5 Pro", vision: .textOnly)
            ]
        )
    }

    public static func openAIPreset() -> SFAIServiceProfile {
        SFAIServiceProfile(
            id: "preset-openai",
            alias: "OpenAI",
            endpoint: "https://api.openai.com/v1/chat/completions",
            models: [
                SFAIModelEntry(id: "openai-gpt4o-mini", modelID: "gpt-4o-mini", displayName: "gpt-4o-mini", vision: .supported)
            ]
        )
    }

    public static func geminiPreset() -> SFAIServiceProfile {
        SFAIServiceProfile(
            id: "preset-gemini",
            alias: "Gemini",
            endpoint: "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions",
            models: [
                SFAIModelEntry(id: "gemini-25-flash", modelID: "gemini-2.5-flash", displayName: "gemini-2.5-flash", vision: .supported)
            ]
        )
    }

    @discardableResult
    public static func upsertPreset(_ preset: SFAIServiceProfile, into profiles: inout [SFAIServiceProfile]) -> SFAIServiceProfile {
        if let idx = profiles.firstIndex(where: { $0.id == preset.id || $0.endpoint == preset.endpoint }) {
            for model in preset.models where !profiles[idx].models.contains(where: { $0.modelID == model.modelID }) {
                // A preset entry may have been renamed without changing its stable selection ID.
                if !profiles[idx].models.contains(where: { $0.id == model.id }) {
                    profiles[idx].models.append(model)
                }
            }
            return profiles[idx]
        }
        profiles.insert(preset, at: 0)
        return preset
    }

    private static func migrateLegacyProfiles(defaults: UserDefaults) -> [SFAIServiceProfile] {
        var profiles: [SFAIServiceProfile] = [
            openAIPreset(),
            geminiPreset(),
            deepSeekPreset(),
            doubaoPreset(),
            SFAIServiceProfile(
                id: "preset-orca",
                alias: "Orca 局域网",
                endpoint: "http://localhost:8000/v1/chat/completions",
                models: []
            )
        ]

        if let savedEndpoint = defaults.string(forKey: "sf.ai.endpoint")?.trimmingCharacters(in: .whitespacesAndNewlines),
           SFAIServiceProfile.validatedURL(savedEndpoint) != nil {
            let savedModel = defaults.string(forKey: "sf.ai.model." + savedEndpoint)
                ?? defaults.string(forKey: "sf.ai.model")
                ?? ""
            let cleanModel = savedModel.trimmingCharacters(in: .whitespacesAndNewlines)
            if let idx = profiles.firstIndex(where: { $0.endpoint == savedEndpoint }) {
                if !cleanModel.isEmpty && !profiles[idx].models.contains(where: { $0.modelID == cleanModel }) {
                    profiles[idx].models.insert(
                        SFAIModelEntry(modelID: cleanModel, displayName: cleanModel, vision: .unknown),
                        at: 0
                    )
                }
            } else if !cleanModel.isEmpty {
                profiles.append(SFAIServiceProfile(
                    alias: "自定义服务",
                    endpoint: savedEndpoint,
                    models: [SFAIModelEntry(modelID: cleanModel, displayName: cleanModel, vision: .unknown)]
                ))
            }
        }
        return profiles
    }

    /// Builds chat completion JSON payload enforcing per-model vision capability strictly (V9 §14.7).
    public static func buildChatRequestBody(
        modelID: String,
        systemPrompt: String,
        history: [[String: String]],
        userText: String,
        attachImage: Bool,
        vision: SFAIVisionCapability,
        jpegBase64: String?
    ) throws -> Data {
        let cleanModel = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanModel.isEmpty else { throw AITutorError.serverErrorEvent("请先填写模型标识") }
        let userContent: Any
        if attachImage, vision == .supported, let jpegBase64, !jpegBase64.isEmpty {
            userContent = [
                ["type": "text", "text": userText],
                ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64,\(jpegBase64)"]]
            ] as [[String: Any]]
        } else {
            userContent = userText
        }
        var messages: [[String: Any]] = [["role": "system", "content": systemPrompt]]
        for item in history {
            messages.append(item)
        }
        messages.append(["role": "user", "content": userContent])
        let payload: [String: Any] = [
            "model": cleanModel,
            "stream": true,
            "messages": messages
        ]
        return try JSONSerialization.data(withJSONObject: payload)
    }
}

/// Pure-UIKit AI service profile & per-model vision capability manager (V9 §14.6).
public final class AIServiceSettingsViewController: UIViewController {
    public var isInline = false
    public var onChanged: (() -> Void)?
    public var summary: String {
        guard let current = SFAIModelCatalogStore.resolveCurrent(), current.profile.hasValidEndpoint else {
            return "请重新选择有效的服务与模型"
        }
        return "\(current.profile.alias) · \(current.model.displayName) · \(current.model.vision.displayName)"
    }

    private var profiles = SFAIModelCatalogStore.loadProfiles()
    private var selection: SFAISelection?
    private let listStack = UIStackView()
    private let form = AISettingsForm()
    private let notice = SFGlassComponents.label("", .footnote, color: .secondaryLabel)
    private let presetScroll = UIScrollView()
    private lazy var addBtn: UIButton = SFGlassComponents.action("新增服务档案", icon: "plus") { [weak self] in
        self?.editProfile(nil)
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "AI 服务与模型"
        SFDesignTokens.styleForm(view)

        if isInline { view.backgroundColor = .clear }
        NotificationCenter.default.addObserver(self, selector: #selector(externalChange(_:)),
                                               name: .sfAIModelsChanged, object: nil)
        notice.accessibilityIdentifier = "settings.ai.notice"
        form.accessibilityIdentifier = "settings.ai.form"
        addBtn.accessibilityIdentifier = "settings.ai.addProfile"
        presetScroll.showsHorizontalScrollIndicator = true
        let presetHeight = presetScroll.heightAnchor.constraint(equalToConstant: 48)
        presetHeight.priority = .defaultHigh
        presetHeight.isActive = true
        let presetRow = UIStackView()
        presetRow.axis = .horizontal
        presetRow.spacing = 8
        presetRow.alignment = .center
        presetRow.translatesAutoresizingMaskIntoConstraints = false
        let presets: [(String, () -> SFAIServiceProfile)] = [
            ("DeepSeek", SFAIModelCatalogStore.deepSeekPreset),
            ("豆包（火山方舟）", SFAIModelCatalogStore.doubaoPreset),
            ("OpenAI", SFAIModelCatalogStore.openAIPreset),
            ("Gemini", SFAIModelCatalogStore.geminiPreset)
        ]
        for (label, factory) in presets {
            let chip = SFDesignTokens.button()
            var ccfg = UIButton.Configuration.filled()
            ccfg.title = label
            ccfg.image = UIImage(systemName: "plus", withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .bold))
            ccfg.imagePadding = 4
            ccfg.cornerStyle = .capsule
            ccfg.baseBackgroundColor = UIColor { traits in
                traits.userInterfaceStyle == .dark
                    ? SFDesignTokens.brandAccent.withAlphaComponent(0.22)
                    : UIColor(red: 0xE8 / 255.0, green: 0xEF / 255.0, blue: 0xFA / 255.0, alpha: 1.0)
            }
            ccfg.baseForegroundColor = SFDesignTokens.brandAccent
            ccfg.contentInsets = NSDirectionalEdgeInsets(top: 5, leading: 11, bottom: 5, trailing: 11)
            ccfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var out = incoming
                out.font = .systemFont(ofSize: 12, weight: .semibold)
                return out
            }
            chip.configuration = ccfg
            chip.heightAnchor.constraint(equalToConstant: 44).isActive = true
            chip.setContentCompressionResistancePriority(.required, for: .horizontal)
            chip.accessibilityIdentifier = "settings.ai." + factory().id
            chip.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                let added = SFAIModelCatalogStore.upsertPreset(factory(), into: &self.profiles)
                if let first = added.models.first {
                    self.selection = SFAISelection(profileID: added.id, modelEntryID: first.id)
                }
                self.persist()
                if SFAIModelCatalogStore.apiKey(for: added.endpoint).isEmpty { self.editProfile(added) }
            }, for: .touchUpInside)
            presetRow.addArrangedSubview(chip)
        }
        presetScroll.addSubview(presetRow)
        NSLayoutConstraint.activate([
            presetRow.topAnchor.constraint(equalTo: presetScroll.contentLayoutGuide.topAnchor),
            presetRow.bottomAnchor.constraint(equalTo: presetScroll.contentLayoutGuide.bottomAnchor),
            presetRow.leadingAnchor.constraint(equalTo: presetScroll.contentLayoutGuide.leadingAnchor),
            presetRow.trailingAnchor.constraint(equalTo: presetScroll.contentLayoutGuide.trailingAnchor),
            presetRow.heightAnchor.constraint(equalTo: presetScroll.frameLayoutGuide.heightAnchor)
        ])

        let scroll = UIScrollView()
        scroll.keyboardDismissMode = .interactive
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)

        listStack.axis = .vertical
        listStack.spacing = 12
        listStack.translatesAutoresizingMaskIntoConstraints = false

        let hint = SFGlassComponents.label("密钥按端点隔离存储在 Keychain 中；未知识图能力的模型默认不发送图片。", .caption1, color: .secondaryLabel)
        let root = UIStackView(arrangedSubviews: [
            form, SFDesignTokens.sectionLabel("快速添加服务预设"), presetScroll,
            hint, notice, listStack, addBtn
        ])
        root.axis = .vertical
        root.spacing = 12
        root.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(root)

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            root.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 14),
            root.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
            root.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 16),
            root.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -16),
            root.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -32)
        ])

        reload()
    }

    public override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        form.clearSecret()
    }

    @objc private func externalChange(_ note: Notification) {
        guard note.object as? AIServiceSettingsViewController !== self else { return }
        if !form.isHidden {
            form.clearSecret()
            form.message("其他窗口已更改配置，请取消后重新编辑。")
        } else { reload() }
        onChanged?()
    }

    private func persist() {
        SFAIModelCatalogStore.saveProfiles(profiles)
        // A removed selection deliberately stays unresolved. Never route to the first cloud preset.
        if let selection { SFAIModelCatalogStore.saveSelection(selection) }
        finish()
    }

    private func finish() {
        reload()
        notice.text = selection == nil ? "已保存，请重新选择模型。" : "已保存"
        UIAccessibility.post(notification: .announcement, argument: notice.text)
        NotificationCenter.default.post(name: .sfAIModelsChanged, object: self)
        onChanged?()
    }

    private func begin(_ title: String) {
        notice.text = nil
        listStack.isUserInteractionEnabled = false
        addBtn.isEnabled = false
        presetScroll.isUserInteractionEnabled = false
        listStack.alpha = 0.45
        presetScroll.alpha = 0.45
        form.begin(title)
    }

    private func unchanged() -> Bool {
        guard profiles == SFAIModelCatalogStore.loadProfiles(),
              selection == Self.currentSelection() else {
            form.message("其他窗口已更改配置，请取消后重新编辑。")
            return false
        }
        return true
    }

    private static func currentSelection() -> SFAISelection? {
        SFAIModelCatalogStore.resolveCurrent().map { SFAISelection(profileID: $0.profile.id, modelEntryID: $0.model.id) }
    }

    private func reload() {
        form.close()
        listStack.isUserInteractionEnabled = true
        addBtn.isEnabled = true
        presetScroll.isUserInteractionEnabled = true
        listStack.alpha = 1
        presetScroll.alpha = 1
        profiles = SFAIModelCatalogStore.loadProfiles()
        selection = Self.currentSelection()
        notice.text = selection == nil ? "请先添加或选择模型。" : nil
        listStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for profile in profiles {
            let edit = SFGlassComponents.action("编辑服务") { [weak self] in self?.editProfile(profile) }
            edit.accessibilityLabel = "编辑服务 \(profile.alias)"
            let keyStatus = SFGlassComponents.label("正在检查密钥…", .footnote, color: .secondaryLabel)
            DispatchQueue.global(qos: .userInitiated).async {
                let status = SFAIModelCatalogStore.credentialStatus(for: profile.endpoint)
                DispatchQueue.main.async { [weak keyStatus] in keyStatus?.text = status }
            }
            var rows: [UIView] = [
                SFGlassComponents.padded(SFGlassComponents.vertical([
                    SFGlassComponents.label(profile.alias, .headline),
                    SFGlassComponents.label(profile.endpoint, .footnote, color: .secondaryLabel),
                    keyStatus, edit
                ], gap: 6), top: 12, bottom: 10)
            ]
            for model in profile.models {
                let selected = selection == SFAISelection(profileID: profile.id, modelEntryID: model.id)
                let choose = SFGlassComponents.action(model.displayName, icon: selected ? "checkmark.circle.fill" : "circle") { [weak self] in
                    guard let self, self.unchanged() else { return }
                    let next = SFAISelection(profileID: profile.id, modelEntryID: model.id)
                    SFAIModelCatalogStore.saveSelection(next)
                    self.finish()
                }
                choose.accessibilityLabel = "选择模型 \(model.displayName)"
                choose.accessibilityValue = selected ? "已选中" : "未选中"
                let badge = SFDesignTokens.button(configuration: .tinted())
                badge.configuration?.title = model.vision.displayName
                badge.accessibilityLabel = "\(model.displayName) 识图能力"
                badge.accessibilityValue = model.vision.displayName
                badge.showsMenuAsPrimaryAction = true
                badge.menu = UIMenu(children: SFAIVisionCapability.allCases.map { capability in
                    UIAction(title: capability.displayName, state: capability == model.vision ? .on : .off) { [weak self] _ in
                        guard let self, self.unchanged(),
                              let i = self.profiles.firstIndex(where: { $0.id == profile.id }),
                              let j = self.profiles[i].models.firstIndex(where: { $0.id == model.id }) else { return }
                        self.profiles[i].models[j].vision = capability
                        self.persist()
                    }
                })
                badge.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
                let editModel = SFGlassComponents.action("编辑模型") { [weak self] in self?.editModel(model, in: profile) }
                let actions = UIStackView(arrangedSubviews: [badge, editModel])
                actions.distribution = .fillEqually
                actions.spacing = 6
                let line = SFGlassComponents.vertical([
                    choose, SFGlassComponents.label(model.modelID, .footnote, color: .secondaryLabel), actions
                ], gap: 5)
                rows.append(SFGlassComponents.padded(line, top: 10, bottom: 10))
            }
            let add = SFGlassComponents.action("添加模型", icon: "plus") { [weak self] in self?.editModel(nil, in: profile) }
            rows.append(SFGlassComponents.padded(add, top: 8, bottom: 10))
            listStack.addArrangedSubview(SFGlassComponents.card(rows, separatorLeading: 16))
        }
    }

    private func editProfile(_ existing: SFAIServiceProfile?) {
        begin(existing == nil ? "新增服务档案" : "编辑服务档案")
        let alias = form.field("服务别名", existing?.alias ?? "")
        let url = form.field("完整 Chat Completions 地址", existing?.endpoint ?? "")
        url.keyboardType = .URL
        let secret = form.field("新 API Key（留空保留目标地址密钥）", secure: true)
        url.addAction(UIAction { [weak secret] _ in secret?.text = nil }, for: .editingChanged)
        form.message("支持 HTTPS 或可信本地 HTTP。改址后需重新确认模型识图能力。")
        form.action("保存服务") { [weak self] in
            guard let self, self.unchanged() else { return }
            let name = (alias.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let endpoint = (url.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let key = secret.text ?? ""
            guard !name.isEmpty, SFAIServiceProfile.validatedURL(endpoint) != nil else {
                self.form.message("请检查别名和地址，不允许账户、查询参数或片段。")
                return
            }
            if !key.isEmpty {
                guard !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      SFAIModelCatalogStore.saveAPIKey(key, for: endpoint) else {
                    self.form.message("请检查密钥格式并确认设备已解锁。")
                    return
                }
            }
            if let existing, let i = self.profiles.firstIndex(where: { $0.id == existing.id }) {
                self.profiles[i].alias = name
                self.profiles[i].endpoint = endpoint
                if endpoint != existing.endpoint {
                    for j in self.profiles[i].models.indices { self.profiles[i].models[j].vision = .unknown }
                }
            } else {
                self.profiles.append(SFAIServiceProfile(alias: name, endpoint: endpoint))
            }
            self.persist()
        }
        if let existing {
            form.confirm("清除原地址密钥（同地址档案共用）") { [weak self] in
                guard let self, self.unchanged() else { return }
                guard SFAIModelCatalogStore.saveAPIKey("", for: existing.endpoint) else {
                    self.form.message("无法清除密钥，请解锁设备后重试。")
                    return
                }
                self.finish()
            }
            if !existing.id.hasPrefix("preset-") {
                form.confirm("删除服务档案") { [weak self] in
                    guard let self, self.unchanged() else { return }
                    self.profiles.removeAll { $0.id == existing.id }
                    self.persist()
                }
            }
        }
        form.action("取消") { [weak self] in self?.reload() }
    }

    private func editModel(_ model: SFAIModelEntry?, in profile: SFAIServiceProfile) {
        begin("\(model == nil ? "添加" : "编辑")模型 · \(profile.alias)")
        let id = form.field("模型 ID", model?.modelID ?? "")
        let display = form.field("显示名称（选填）", model?.displayName ?? "")
        form.message("新建或更改模型 ID 后，识图能力默认为未确认。")
        form.action("保存模型") { [weak self] in
            guard let self, self.unchanged(),
                  let i = self.profiles.firstIndex(where: { $0.id == profile.id }) else { return }
            let value = (id.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let name = (display.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty, !profile.models.contains(where: { $0.id != model?.id && $0.modelID == value }) else {
                self.form.message("模型 ID 不能为空或与同服务下的其他模型重复。")
                return
            }
            if let model, let j = profile.models.firstIndex(where: { $0.id == model.id }) {
                self.profiles[i].models[j] = SFAIModelEntry(id: model.id, modelID: value, displayName: name,
                                                            vision: model.modelID == value ? model.vision : .unknown)
            } else {
                let entry = SFAIModelEntry(modelID: value, displayName: name)
                self.profiles[i].models.append(entry)
                self.selection = SFAISelection(profileID: profile.id, modelEntryID: entry.id)
            }
            self.persist()
        }
        if let model {
            form.confirm("删除此模型") { [weak self] in
                guard let self, self.unchanged(),
                      let i = self.profiles.firstIndex(where: { $0.id == profile.id }) else { return }
                self.profiles[i].models.removeAll { $0.id == model.id }
                self.persist()
            }
        }
        form.action("取消") { [weak self] in self?.reload() }
    }
}
