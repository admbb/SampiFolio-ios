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
                profiles[idx].models.append(model)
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
    public var onChanged: (() -> Void)?

    private var profiles: [SFAIServiceProfile] = SFAIModelCatalogStore.loadProfiles()
    private var selection: SFAISelection? = SFAIModelCatalogStore.loadSelection()
    private let listStack = UIStackView()

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "AI 服务与模型"
        SFDesignTokens.styleForm(view)

        let addBtn = SFGlassComponents.action("新增服务档案", icon: "plus") { [weak self] in
            self?.promptEditProfile(nil)
        }

        // Quick-add preset capsule strip (DeepSeek / 豆包 / OpenAI / Gemini)
        let presetScroll = UIScrollView()
        presetScroll.showsHorizontalScrollIndicator = true
        presetScroll.heightAnchor.constraint(equalToConstant: 34).isActive = true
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
            chip.heightAnchor.constraint(equalToConstant: 30).isActive = true
            chip.setContentCompressionResistancePriority(.required, for: .horizontal)
            chip.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                let added = SFAIModelCatalogStore.upsertPreset(factory(), into: &self.profiles)
                SFAIModelCatalogStore.saveProfiles(self.profiles)
                if let first = added.models.first {
                    self.selection = SFAISelection(profileID: added.id, modelEntryID: first.id)
                    SFAIModelCatalogStore.saveSelection(self.selection)
                }
                self.reload()
                self.onChanged?()
                if SFAIModelCatalogStore.apiKey(for: added.endpoint).isEmpty {
                    self.promptEditProfile(added)
                }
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
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)

        listStack.axis = .vertical
        listStack.spacing = 12
        listStack.translatesAutoresizingMaskIntoConstraints = false

        let hint = SFGlassComponents.label("密钥按端点隔离存储在 Keychain 中；未知识图能力的模型默认不发送图片。", .caption1, color: .secondaryLabel)
        let root = UIStackView(arrangedSubviews: [
            SFDesignTokens.sectionLabel("快速添加服务预设"),
            presetScroll,
            hint,
            listStack,
            addBtn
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

    private func reload() {
        listStack.arrangedSubviews.forEach {
            listStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        for profile in profiles {
            var rows: [UIView] = []
            let keyStatus = SFAIModelCatalogStore.apiKey(for: profile.endpoint).isEmpty ? "未填密钥" : "已存密钥"
            let subtitle = "\(profile.endpoint) · \(keyStatus)"
            let editBtn = SFGlassComponents.action("编辑") { [weak self] in
                self?.promptEditProfile(profile)
            }
            let headerRow = SFGlassComponents.row(profile.alias, icon: "sparkles", subtitle: subtitle, accessory: editBtn)
            rows.append(headerRow)

            for model in profile.models {
                let isSelected = selection?.profileID == profile.id && selection?.modelEntryID == model.id
                let badge = SFDesignTokens.button()
                var bcfg = UIButton.Configuration.tinted()
                bcfg.title = model.vision.displayName
                bcfg.cornerStyle = .capsule
                bcfg.baseForegroundColor = model.vision == .supported ? SFDesignTokens.brandText : .secondaryLabel
                bcfg.baseBackgroundColor = model.vision == .supported ? SFDesignTokens.selectionFill : SFDesignTokens.subtleFill
                badge.configuration = bcfg
                badge.showsMenuAsPrimaryAction = true
                var menuChildren: [UIMenuElement] = SFAIVisionCapability.allCases.map { cap in
                    UIAction(title: cap.displayName, state: model.vision == cap ? .on : .off) { [weak self] _ in
                        self?.updateModelVision(profileID: profile.id, modelID: model.id, vision: cap)
                    }
                }
                menuChildren.append(UIMenu(options: .displayInline, children: [
                    UIAction(title: "删除此模型", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                        guard let self, let pIdx = self.profiles.firstIndex(where: { $0.id == profile.id }) else { return }
                        self.profiles[pIdx].models.removeAll { $0.id == model.id }
                        SFAIModelCatalogStore.saveProfiles(self.profiles)
                        self.reload()
                        self.onChanged?()
                    }
                ]))
                badge.menu = UIMenu(title: "识图能力与操作", children: menuChildren)
                let selectBtn = SFDesignTokens.button()
                selectBtn.setImage(UIImage(systemName: isSelected ? "checkmark.circle.fill" : "circle"), for: .normal)
                selectBtn.tintColor = isSelected ? SFDesignTokens.brandAccent : .tertiaryLabel
                selectBtn.widthAnchor.constraint(equalToConstant: 36).isActive = true
                selectBtn.heightAnchor.constraint(equalToConstant: 36).isActive = true
                selectBtn.accessibilityLabel = "选择模型 \(model.displayName)"
                selectBtn.addAction(UIAction { [weak self] _ in
                    self?.selection = SFAISelection(profileID: profile.id, modelEntryID: model.id)
                    SFAIModelCatalogStore.saveSelection(self?.selection)
                    self?.reload()
                    self?.onChanged?()
                }, for: .touchUpInside)

                let tail = UIStackView(arrangedSubviews: [badge, selectBtn])
                tail.alignment = .center
                tail.spacing = 6
                rows.append(SFGlassComponents.row(model.displayName, icon: "cpu", subtitle: model.modelID, accessory: tail))
            }

            let addModelBtn = SFGlassComponents.action("添加模型", icon: "plus") { [weak self] in
                self?.promptAddModel(to: profile)
            }
            rows.append(SFGlassComponents.padded(addModelBtn, top: 8, bottom: 10))
            listStack.addArrangedSubview(SFGlassComponents.card(rows, separatorLeading: 16))
        }
    }

    private func updateModelVision(profileID: String, modelID: String, vision: SFAIVisionCapability) {
        guard let pIdx = profiles.firstIndex(where: { $0.id == profileID }),
              let mIdx = profiles[pIdx].models.firstIndex(where: { $0.id == modelID }) else { return }
        profiles[pIdx].models[mIdx].vision = vision
        SFAIModelCatalogStore.saveProfiles(profiles)
        reload()
        onChanged?()
    }

    private func showSettingsError(_ message: String) {
        let alert = SFGlassDialog(title: "设置未保存", message: message, preferredStyle: .alert)
        alert.addAction(SFDialogAction(title: "确定", style: .default))
        present(alert, animated: true)
    }

    private func promptEditProfile(_ existing: SFAIServiceProfile?) {
        let alert = SFGlassDialog(title: existing == nil ? "新增服务档案" : "编辑服务档案", message: "支持 HTTPS 或可信局域网 HTTP。更换端点时需单独配置密钥。", preferredStyle: .alert)
        alert.addTextField {
            $0.placeholder = "服务别名（如：OpenAI / 校内模型）"
            $0.text = existing?.alias
        }
        alert.addTextField {
            $0.placeholder = "HTTPS Chat Completions 地址"
            $0.text = existing?.endpoint
            $0.autocapitalizationType = .none
        }
        alert.addTextField {
            $0.placeholder = "新 API Key（留空沿用该地址已有密钥）"
            $0.isSecureTextEntry = true
            $0.autocapitalizationType = .none
            $0.autocorrectionType = .no
        }
        alert.addAction(SFDialogAction(title: "取消", style: .cancel))
        if let existing, !SFAIModelCatalogStore.apiKey(for: existing.endpoint).isEmpty {
            alert.addAction(SFDialogAction(title: "清除原地址密钥", style: .destructive) { [weak self] _ in
                guard SFAIModelCatalogStore.saveAPIKey("", for: existing.endpoint) else {
                    self?.showSettingsError("无法清除密钥，请解锁设备后重试")
                    return
                }
                self?.reload()
                self?.onChanged?()
            })
        }
        if let existing, !existing.id.hasPrefix("preset-") {
            alert.addAction(SFDialogAction(title: "删除", style: .destructive) { [weak self] _ in
                guard let self else { return }
                self.profiles.removeAll { $0.id == existing.id }
                SFAIModelCatalogStore.saveProfiles(self.profiles)
                self.reload()
                self.onChanged?()
            })
        }
        alert.addAction(SFDialogAction(title: "保存", style: .default, allowsCommandReturn: true) { [weak self, weak alert] _ in
            guard let self, let alert else { return }
            let alias = alert.textFields?[0].text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let endpoint = alert.textFields?[1].text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let key = alert.textFields?[2].text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let candidate = SFAIServiceProfile(alias: alias, endpoint: endpoint)
            guard !alias.isEmpty, candidate.hasValidEndpoint else {
                self.showSettingsError("请填写别名和有效的服务地址，不要在地址中包含密钥或查询参数")
                return
            }
            if !key.isEmpty, !SFAIModelCatalogStore.saveAPIKey(key, for: endpoint) {
                self.showSettingsError("请检查密钥格式并确认设备已解锁")
                return
            }
            if let existing, let idx = self.profiles.firstIndex(where: { $0.id == existing.id }) {
                self.profiles[idx].alias = alias
                self.profiles[idx].endpoint = endpoint
            } else {
                self.profiles.append(SFAIServiceProfile(alias: alias, endpoint: endpoint))
            }
            SFAIModelCatalogStore.saveProfiles(self.profiles)
            self.reload()
            self.onChanged?()
        })
        present(alert, animated: true)
    }

    private func promptAddModel(to profile: SFAIServiceProfile) {
        let alert = SFGlassDialog(
            title: "添加模型 · \(profile.alias)",
            message: "支持直接填官方模型 ID 或火山方舟推理接入点（ep-...）",
            preferredStyle: .alert
        )
        alert.addTextField { $0.placeholder = "模型标识（如 gpt-4o-mini）"; $0.autocapitalizationType = .none }
        alert.addTextField { $0.placeholder = "显示名称（可选）" }
        alert.addAction(SFDialogAction(title: "取消", style: .cancel))
        alert.addAction(SFDialogAction(title: "添加", style: .default) { [weak self, weak alert] _ in
            guard let self, let alert,
                  let idx = self.profiles.firstIndex(where: { $0.id == profile.id }) else { return }
            let modelID = alert.textFields?[0].text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let display = alert.textFields?[1].text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !modelID.isEmpty else { return }
            let entry = SFAIModelEntry(modelID: modelID, displayName: display.isEmpty ? modelID : display, vision: .unknown)
            self.profiles[idx].models.append(entry)
            self.selection = SFAISelection(profileID: profile.id, modelEntryID: entry.id)
            SFAIModelCatalogStore.saveProfiles(self.profiles)
            SFAIModelCatalogStore.saveSelection(self.selection)
            self.reload()
            self.onChanged?()
        })
        present(alert, animated: true)
    }
}
