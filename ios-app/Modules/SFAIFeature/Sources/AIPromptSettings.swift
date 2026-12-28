import UIKit
import SFModel
import SFUIKitDesign

public struct SFCustomQuickPrompt: Identifiable, Codable, Equatable {
    public let id: String
    public var title: String
    public var prompt: String

    public init(id: String = UUID().uuidString, title: String, prompt: String) {
        self.id = id
        self.title = title
        self.prompt = prompt
    }
}

public struct SFAIChatMessage: Identifiable, Equatable {
    public let id: String
    public let isUser: Bool
    public var text: String
    public let provider: String
    public var complete: Bool

    public init(id: String = UUID().uuidString, isUser: Bool, text: String, provider: String, complete: Bool) {
        self.id = id
        self.isUser = isUser
        self.text = text
        self.provider = provider
        self.complete = complete
    }
}

/// Process-lifetime conversation holder isolated per workspace while keeping `shared` as the
/// `"default"` workspace session for backwards compatibility.
@MainActor
public final class AssistantConversation {
    public static let shared = AssistantConversation()
    private static var sessions: [String: AssistantConversation] = ["default": shared]

    public static func normalizedWorkspaceKey(_ workspaceID: String) -> String {
        let trimmed = workspaceID.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "default" : trimmed
    }

    public static func session(for workspaceID: String) -> AssistantConversation {
        let key = normalizedWorkspaceKey(workspaceID)
        if key == "default" {
            sessions["default"] = shared
            return shared
        }
        if let existing = sessions[key] {
            return existing
        }
        let created = AssistantConversation()
        sessions[key] = created
        return created
    }

    public static func removeSession(for workspaceID: String) {
        let key = normalizedWorkspaceKey(workspaceID)
        if key == "default" {
            shared.clear()
        } else {
            sessions.removeValue(forKey: key)?.clear()
        }
    }

    public static func resetAllSessions() {
        let existing = Array(sessions.values)
        sessions = ["default": shared]
        for session in existing where session !== shared {
            session.clear()
        }
        shared.clear()
    }

    public var messages: [SFAIChatMessage] = []
    public var latestAnswer: String = ""
    public var onUpdated: (() -> Void)?

    public func historyPayload(for provider: String, maxTurns: Int = 3) -> [[String: String]] {
        var pairs: [[String: String]] = []
        var i = 0
        var completePairs: [(String, String)] = []
        while i + 1 < messages.count {
            let u = messages[i]
            let a = messages[i + 1]
            if u.isUser && u.complete && u.provider == provider && !a.isUser && a.complete && a.provider == provider {
                completePairs.append((u.text, a.text))
                i += 2
            } else {
                i += 1
            }
        }
        for (u, a) in completePairs.suffix(max(0, maxTurns)) {
            pairs.append(["role": "user", "content": u])
            pairs.append(["role": "assistant", "content": a])
        }
        return pairs
    }

    public func clear() {
        messages.removeAll()
        latestAnswer = ""
        onUpdated?()
    }
}

/// UserDefaults-backed AI prompt, custom stage name, and note style settings.
public enum SFAIPromptSettingsStore {
    private static let extraKey = "sf.ai.extraSystemPrompt"
    private static let ocrPromptKey = "sf.ai.customOcrPrompt"
    private static let noteBgKey = "sf.ai.noteBackground"
    private static let stagePrefix = "sf.ai.stagePrompt."
    private static let stageNamePrefix = "sf.ai.stageName."
    private static let quickPromptsKey = "sf.ai.quickPrompts"

    public static var extraSystemPrompt: String {
        get { UserDefaults.standard.string(forKey: extraKey) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: extraKey) }
    }

    public static var customOcrPrompt: String {
        get { UserDefaults.standard.string(forKey: ocrPromptKey) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: ocrPromptKey) }
    }

    public static var aiNoteBackground: String {
        get { UserDefaults.standard.string(forKey: noteBgKey) ?? "none" }
        set { UserDefaults.standard.set(newValue, forKey: noteBgKey) }
    }

    public static func noteBackgroundARGB() -> UInt32 {
        switch aiNoteBackground {
        case "white": return 0xF2FFFFFF
        case "ivory": return 0xEBFEF3C7
        case "blue": return 0xEBE8EFFA
        default: return 0x00000000
        }
    }

    public static func defaultStagePrompt(for stage: SFTeachingStage) -> String {
        switch stage {
        case .free: return "你是 SampiFolio 数学助教，请直接、清晰、准确地回答用户的数学问题，优先使用标准 LaTeX 公式排版。"
        case .intro: return "你是 SampiFolio 数学助教，请用直观生活情景导入概念，语言简洁有启发性。"
        case .concept: return "你是 SampiFolio 数学助教，请精准阐述定义、几何意义、适用条件与常见误区。"
        case .example: return "你是 SampiFolio 数学助教，请按板书体例分步讲解例题思路、关键变形与易错点。"
        case .practice: return "你是 SampiFolio 数学助教，请给出分层巩固练习并附关键提示，鼓励学生先思考。"
        case .summary: return "你是 SampiFolio 数学助教，请提炼核心方法、解题模板与知识脉络。"
        case .mistake: return "你是 SampiFolio 数学助教，请剖析高频错因、反例辨析与防错检查清单。"
        }
    }

    public static func customStageName(for stage: SFTeachingStage) -> String {
        UserDefaults.standard.string(forKey: stageNamePrefix + stage.rawValue) ?? ""
    }

    public static func displayName(for stage: SFTeachingStage) -> String {
        let custom = customStageName(for: stage).trimmingCharacters(in: .whitespacesAndNewlines)
        return custom.isEmpty ? stage.rawValue : custom
    }

    public static func setCustomStageName(_ value: String, for stage: SFTeachingStage) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == stage.rawValue {
            UserDefaults.standard.removeObject(forKey: stageNamePrefix + stage.rawValue)
        } else {
            UserDefaults.standard.set(trimmed, forKey: stageNamePrefix + stage.rawValue)
        }
    }

    public static func customStagePrompt(for stage: SFTeachingStage) -> String {
        UserDefaults.standard.string(forKey: stagePrefix + stage.rawValue) ?? ""
    }

    public static func setCustomStagePrompt(_ value: String, for stage: SFTeachingStage) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == defaultStagePrompt(for: stage) {
            UserDefaults.standard.removeObject(forKey: stagePrefix + stage.rawValue)
        } else {
            UserDefaults.standard.set(trimmed, forKey: stagePrefix + stage.rawValue)
        }
    }

    public static func effectiveSystemPrompt(for stage: SFTeachingStage) -> String {
        let base = customStagePrompt(for: stage).trimmingCharacters(in: .whitespacesAndNewlines)
        let extra = extraSystemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let first = base.isEmpty ? defaultStagePrompt(for: stage) : base
        return extra.isEmpty ? first : "\(first)\n\n附加教学要求：\(extra)"
    }

    public static func loadQuickPrompts() -> [SFCustomQuickPrompt] {
        guard let data = UserDefaults.standard.data(forKey: quickPromptsKey),
              let items = try? JSONDecoder().decode([SFCustomQuickPrompt].self, from: data) else {
            return []
        }
        return items
    }

    public static func saveQuickPrompts(_ items: [SFCustomQuickPrompt]) {
        guard let data = try? JSONEncoder().encode(items) else { return }
        UserDefaults.standard.set(data, forKey: quickPromptsKey)
    }

    public static func resetAll() {
        UserDefaults.standard.removeObject(forKey: extraKey)
        UserDefaults.standard.removeObject(forKey: ocrPromptKey)
        UserDefaults.standard.removeObject(forKey: noteBgKey)
        UserDefaults.standard.removeObject(forKey: quickPromptsKey)
        for stage in SFTeachingStage.allCases {
            UserDefaults.standard.removeObject(forKey: stagePrefix + stage.rawValue)
            UserDefaults.standard.removeObject(forKey: stageNamePrefix + stage.rawValue)
        }
    }

    public static func presetPrompts(for stage: SFTeachingStage) -> [(title: String, prompt: String)] {
        switch stage {
        case .free:
            return [
                ("直接解答", "请直接清晰解答，重点公式用 LaTeX 排版。"),
                ("通俗解释", "请用通俗易懂的语言和直观例子讲解。"),
            ]
        case .intro:
            return [
                ("情境导入", "请用生活实例引入本节知识点，提出 2 个启发式问题。"),
                ("前知衔接", "梳理学习本节前需要复习的 3 个旧概念与易混淆点。"),
            ]
        case .concept:
            return [
                ("定义辨析", "严格给出本概念的定义、充要条件与 1 个经典反例。"),
                ("几何直观", "结合图形解释该定理或公式的几何意义与推导步骤。"),
            ]
        case .example:
            return [
                ("分步讲解", "请分步讲解这道题的思路、关键变形与易错点。"),
                ("一题多解", "请提供至少两种不同思路解法，并对比各自适用场景。"),
            ]
        case .practice:
            return [
                ("分层变式", "基于此题出 3 道由易到难的同类巩固题，答案另列。"),
                ("课堂快测", "设计 2 道 3 分钟可完成的随堂检测题并附评分要点。"),
            ]
        case .summary:
            return [
                ("题型模板", "总结本题型的通法步骤、关键信号与口诀。"),
                ("知识框架", "用 Markdown 列表整理本节核心公式与结论关系。"),
            ]
        case .mistake:
            return [
                ("错因定位", "分析这道题最容易出错的 3 个步骤并给出防错检查。"),
                ("反例纠正", "用简洁反例说明常见错误结论为何不成立。"),
            ]
        }
    }
}

/// Pure UIKit settings editor for AI custom stage names & system prompts, quick templates, OCR prompt, and note background.
public final class AIPromptSettingsViewController: UIViewController {
    public var isInline = false
    public var onChanged: (() -> Void)?
    private let form = AISettingsForm()
    private let status = SFGlassComponents.label("", .footnote, color: .secondaryLabel)
    private var baseline: [String] = []
    private var conflicted = false
    private lazy var discard: UIButton = SFGlassComponents.action("放弃草稿并重新载入") { [weak self] in
        self?.loadValues()
    }

    private let bgSeg = UISegmentedControl(items: ["无背景", "纯白", "暖黄", "淡蓝"])
    private let bgKeys = ["none", "white", "ivory", "blue"]
    private let extraField = UITextView()
    private let ocrField = UITextView()
    private let stagesStack = UIStackView()
    private let quickStack = UIStackView()
    private var stageNameFields: [SFTeachingStage: UITextField] = [:]
    private var stagePromptFields: [SFTeachingStage: UITextView] = [:]

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "提示词与阶段设置"
        SFDesignTokens.styleForm(view)
        if isInline { view.backgroundColor = .clear }
        status.accessibilityIdentifier = "settings.aiPrompts.status"
        discard.isHidden = true
        NotificationCenter.default.addObserver(self, selector: #selector(externalEdit(_:)), name: .sfAIPromptsChanged, object: nil)

        let toolbar = UIToolbar()
        toolbar.sizeToFit()
        toolbar.items = [
            UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil),
            UIBarButtonItem(title: "收起键盘", style: .done, target: self, action: #selector(dismissKeyboard))
        ]

        bgSeg.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        bgSeg.selectedSegmentIndex = bgKeys.firstIndex(of: SFAIPromptSettingsStore.aiNoteBackground) ?? 0
        bgSeg.accessibilityLabel = "插入笔记卡片背景"
        bgSeg.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            SFAIPromptSettingsStore.aiNoteBackground = self.bgKeys[max(0, min(3, self.bgSeg.selectedSegmentIndex))]
            self.publish()
        }, for: .valueChanged)

        styleEditor(extraField, text: SFAIPromptSettingsStore.extraSystemPrompt, label: "全局附加教学要求", toolbar: toolbar)
        extraField.heightAnchor.constraint(greaterThanOrEqualToConstant: 64).isActive = true

        styleEditor(ocrField, text: SFAIPromptSettingsStore.customOcrPrompt, label: "在线公式 OCR 提示词（不影响纯文本识别）", toolbar: toolbar)
        ocrField.heightAnchor.constraint(greaterThanOrEqualToConstant: 58).isActive = true

        stagesStack.axis = .vertical
        stagesStack.spacing = 10
        rebuildStageCards(toolbar: toolbar)

        baseline = values()
        let saveBtn = SFDesignTokens.button(configuration: SFDesignTokens.actionConfiguration("保存阶段与提示词", role: .primary))
        saveBtn.accessibilityIdentifier = "settings.aiPrompts.save"
        extraField.accessibilityIdentifier = "settings.aiPrompts.extra"
        ocrField.accessibilityIdentifier = "settings.aiPrompts.ocr"
        saveBtn.heightAnchor.constraint(equalToConstant: 44).isActive = true
        saveBtn.addAction(UIAction { [weak self] _ in self?.savePrompts() }, for: .touchUpInside)

        let addTplBtn = SFDesignTokens.button()
        addTplBtn.setTitle("新增自定义快捷追问", for: .normal)
        addTplBtn.setImage(UIImage(systemName: "plus"), for: .normal)
        SFDesignTokens.styleActionButton(addTplBtn)
        addTplBtn.backgroundColor = SFDesignTokens.subtleFill
        addTplBtn.setTitleColor(.label, for: .normal)
        addTplBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        addTplBtn.addAction(UIAction { [weak self] _ in self?.editTemplate(nil) }, for: .touchUpInside)

        let resetBtn = SFDesignTokens.button()
        resetBtn.setTitle("恢复全部默认设置", for: .normal)
        SFDesignTokens.styleActionButton(resetBtn)
        resetBtn.setTitleColor(.systemRed, for: .normal)
        resetBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        resetBtn.addAction(UIAction { [weak self] _ in self?.confirmResetAll() }, for: .touchUpInside)

        quickStack.axis = .vertical
        quickStack.spacing = 6
        reloadTemplates()

        let stack = UIStackView(arrangedSubviews: [
            SFGlassComponents.label("阶段与提示词需保存，关闭后未保存的编辑将丢失。卡片背景、快捷追问及恢复默认即时生效。", .footnote, color: .secondaryLabel),
            SFDesignTokens.sectionLabel("插入笔记卡片背景"), bgSeg,
            SFDesignTokens.sectionLabel("阶段名称与系统提示词（支持双自定义）"), stagesStack,
            SFDesignTokens.sectionLabel("全局附加教学要求"), extraField,
            SFDesignTokens.sectionLabel("在线公式 OCR 提示词（不影响纯文本识别）"), ocrField,
            saveBtn, status, discard,
            SFDesignTokens.sectionLabel("自定义快捷追问"), addTplBtn, form, quickStack,
            resetBtn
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
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -16),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -32)
        ])
    }

    private func rebuildStageCards(toolbar: UIToolbar) {
        stagesStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        stageNameFields.removeAll()
        stagePromptFields.removeAll()

        for stage in SFTeachingStage.allCases {
            let card = UIView()
            card.backgroundColor = SFDesignTokens.surfaceElevated
            card.layer.cornerRadius = 12
            card.layer.cornerCurve = .continuous
            card.layer.borderWidth = 0.5
            SFDesignTokens.setBorder(card, color: SFDesignTokens.hairlineBorder, width: card.layer.borderWidth)

            let nameField = UITextField()
            nameField.text = SFAIPromptSettingsStore.displayName(for: stage)
            nameField.placeholder = stage.rawValue
            nameField.accessibilityLabel = "\(stage.rawValue)自定义名称"
            nameField.font = .systemFont(ofSize: 14, weight: .semibold)
            nameField.textColor = .label
            nameField.backgroundColor = SFDesignTokens.surfaceSecondary
            nameField.layer.cornerRadius = 8
            nameField.layer.cornerCurve = .continuous
            nameField.inputAccessoryView = toolbar
            nameField.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 10, height: 32))
            nameField.leftViewMode = .always
            nameField.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true

            let resetOneBtn = SFDesignTokens.button()
            var rcfg = UIButton.Configuration.plain()
            rcfg.title = "恢复默认"
            rcfg.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 8, bottom: 4, trailing: 4)
            rcfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var out = incoming
                out.font = .systemFont(ofSize: 12, weight: .medium)
                return out
            }
            resetOneBtn.configuration = rcfg
            resetOneBtn.setContentHuggingPriority(.required, for: .horizontal)
            resetOneBtn.setContentCompressionResistancePriority(.required, for: .horizontal)

            let header = UIStackView(arrangedSubviews: [nameField, resetOneBtn])
            header.axis = .horizontal
            header.alignment = .center
            header.spacing = 8

            let promptView = UITextView()
            let savedPrompt = SFAIPromptSettingsStore.customStagePrompt(for: stage)
            let displayPrompt = savedPrompt.isEmpty ? SFAIPromptSettingsStore.defaultStagePrompt(for: stage) : savedPrompt
            styleEditor(promptView, text: displayPrompt, label: "\(stage.rawValue)系统提示词", toolbar: toolbar)
            promptView.font = .systemFont(ofSize: 13.5, weight: .regular)
            promptView.heightAnchor.constraint(equalToConstant: 64).isActive = true

            resetOneBtn.addAction(UIAction { [weak self] _ in
                guard let self, !self.conflicted else { return }
                SFAIPromptSettingsStore.setCustomStageName("", for: stage)
                SFAIPromptSettingsStore.setCustomStagePrompt("", for: stage)
                nameField.text = stage.rawValue
                promptView.text = SFAIPromptSettingsStore.defaultStagePrompt(for: stage)
                if let index = SFTeachingStage.allCases.firstIndex(of: stage) {
                    self.baseline[2 + 2 * index] = stage.rawValue
                    self.baseline[3 + 2 * index] = SFAIPromptSettingsStore.defaultStagePrompt(for: stage)
                }
                self.publish()
            }, for: .touchUpInside)

            let inner = UIStackView(arrangedSubviews: [header, promptView])
            inner.axis = .vertical
            inner.spacing = 8
            inner.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(inner)
            NSLayoutConstraint.activate([
                inner.topAnchor.constraint(equalTo: card.topAnchor, constant: 10),
                inner.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -10),
                inner.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 10),
                inner.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10)
            ])

            stageNameFields[stage] = nameField
            stagePromptFields[stage] = promptView
            stagesStack.addArrangedSubview(card)
        }
    }

    @objc private func dismissKeyboard() { view.endEditing(true) }

    private func styleEditor(_ tv: UITextView, text: String, label: String, toolbar: UIToolbar) {
        tv.text = text
        tv.font = .preferredFont(forTextStyle: .body)
        tv.adjustsFontForContentSizeCategory = true
        tv.accessibilityLabel = label
        tv.inputAccessoryView = toolbar
        tv.backgroundColor = SFDesignTokens.surfaceSecondary
        tv.layer.cornerRadius = 8
        tv.layer.cornerCurve = .continuous
        tv.textContainerInset = UIEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
    }

    private func values() -> [String] {
        var result = [extraField.text ?? "", ocrField.text ?? ""]
        for stage in SFTeachingStage.allCases {
            result.append(stageNameFields[stage]?.text ?? "")
            result.append(stagePromptFields[stage]?.text ?? "")
        }
        return result
    }

    private func loadValues() {
        form.close()
        extraField.text = SFAIPromptSettingsStore.extraSystemPrompt
        ocrField.text = SFAIPromptSettingsStore.customOcrPrompt
        bgSeg.selectedSegmentIndex = bgKeys.firstIndex(of: SFAIPromptSettingsStore.aiNoteBackground) ?? 0
        for stage in SFTeachingStage.allCases {
            stageNameFields[stage]?.text = SFAIPromptSettingsStore.displayName(for: stage)
            let saved = SFAIPromptSettingsStore.customStagePrompt(for: stage)
            stagePromptFields[stage]?.text = saved.isEmpty ? SFAIPromptSettingsStore.defaultStagePrompt(for: stage) : saved
        }
        baseline = values()
        conflicted = false
        discard.isHidden = true
        status.text = nil
        reloadTemplates()
    }

    private func publish() {
        onChanged?()
        NotificationCenter.default.post(name: .sfAIPromptsChanged, object: self)
    }

    @objc private func externalEdit(_ note: Notification) {
        guard note.object as? AIPromptSettingsViewController !== self else { return }
        if values() == baseline && form.isHidden { loadValues(); return }
        conflicted = true
        discard.isHidden = false
        status.text = "其他窗口已修改设置，草稿仍保留，请重新载入后再编辑。"
        form.message(status.text ?? "")
        reloadTemplates()
    }

    private func savePrompts() {
        guard !conflicted else { return }
        view.endEditing(true)
        SFAIPromptSettingsStore.extraSystemPrompt = extraField.text ?? ""
        SFAIPromptSettingsStore.customOcrPrompt = ocrField.text ?? ""
        for stage in SFTeachingStage.allCases {
            if let nf = stageNameFields[stage] {
                SFAIPromptSettingsStore.setCustomStageName(nf.text ?? "", for: stage)
            }
            if let pv = stagePromptFields[stage] {
                SFAIPromptSettingsStore.setCustomStagePrompt(pv.text ?? "", for: stage)
            }
        }
        baseline = values()
        publish()
        status.text = "已保存阶段与提示词"
        UIAccessibility.post(notification: .announcement, argument: status.text)
        if !isInline { dismiss(animated: true) }
    }

    private func confirmResetAll() {
        guard !conflicted else { return }
        form.begin("恢复全部默认设置？")
        form.message("将清空自定义阶段名称、提示词、全局教学要求、公式 OCR 提示词、卡片背景与快捷追问。")
        form.action("确认恢复默认") { [weak self] in
            guard let self, !self.conflicted else { return }
            SFAIPromptSettingsStore.resetAll()
            self.loadValues()
            self.publish()
        }
        form.action("取消") { [weak self] in self?.form.close() }
    }

    private func reloadTemplates() {
        quickStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let items = SFAIPromptSettingsStore.loadQuickPrompts()
        if items.isEmpty {
            let l = UILabel()
            l.text = "暂无自定义追问。"
            l.font = .preferredFont(forTextStyle: .footnote)
            l.textColor = .secondaryLabel
            quickStack.addArrangedSubview(l)
            return
        }
        for item in items {
            let row = UIStackView()
            row.spacing = 8
            row.alignment = .center
            let lbl = UILabel()
            lbl.text = "\(item.title)：\(item.prompt)"
            lbl.font = .preferredFont(forTextStyle: .footnote)
            lbl.adjustsFontForContentSizeCategory = true
            lbl.numberOfLines = 2
            let del = SFDesignTokens.button()
            del.setImage(UIImage(systemName: "trash"), for: .normal)
            del.tintColor = .systemRed
            del.accessibilityLabel = "删除模板 \(item.title)"
            del.widthAnchor.constraint(equalToConstant: 44).isActive = true
            del.heightAnchor.constraint(equalToConstant: 44).isActive = true
            del.addAction(UIAction { [weak self] _ in
                guard let self, !self.conflicted else { return }
                self.form.begin("删除快捷追问「\(item.title)」？")
                self.form.action("确认删除") { [weak self] in
                    guard let self, !self.conflicted else { return }
                    let list = SFAIPromptSettingsStore.loadQuickPrompts().filter { $0.id != item.id }
                    SFAIPromptSettingsStore.saveQuickPrompts(list)
                    self.form.close()
                    self.reloadTemplates()
                    self.publish()
                }
                self.form.action("取消") { [weak self] in self?.form.close() }
            }, for: .touchUpInside)
            lbl.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            row.addArrangedSubview(lbl)
            row.addArrangedSubview(SFGlassComponents.action("编辑") { [weak self] in self?.editTemplate(item) })
            row.addArrangedSubview(del)
            quickStack.addArrangedSubview(row)
        }
    }

    private func editTemplate(_ item: SFCustomQuickPrompt?) {
        guard !conflicted else { return }
        form.begin(item == nil ? "新增快捷追问" : "编辑快捷追问")
        let title = form.field("短标题", item?.title ?? "")
        let prompt = form.field("完整提问内容", item?.prompt ?? "")
        form.action("保存快捷追问") { [weak self] in
            guard let self, !self.conflicted else { return }
            let name = (title.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let body = (prompt.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, !body.isEmpty else { self.form.message("请填写标题和提问内容。"); return }
            var list = SFAIPromptSettingsStore.loadQuickPrompts()
            if let item {
                guard let i = list.firstIndex(where: { $0.id == item.id }) else { return }
                list[i].title = name
                list[i].prompt = body
            } else {
                list.append(SFCustomQuickPrompt(title: name, prompt: body))
            }
            SFAIPromptSettingsStore.saveQuickPrompts(list)
            self.form.close()
            self.reloadTemplates()
            self.publish()
        }
        form.action("取消") { [weak self] in self?.form.close() }
    }
}
