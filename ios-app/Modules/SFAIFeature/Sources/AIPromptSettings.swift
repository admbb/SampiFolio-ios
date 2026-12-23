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

/// Process-lifetime conversation holder so switching between docked panel and sheet
/// preserves active conversation history (last 3 turns per provider) and streaming results.
public final class AssistantConversation {
    public static let shared = AssistantConversation()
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
            if u.isUser && !a.isUser && a.complete && a.provider == provider {
                completePairs.append((u.text, a.text))
                i += 2
            } else {
                i += 1
            }
        }
        for (u, a) in completePairs.suffix(maxTurns) {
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

/// UserDefaults-backed AI prompt & note style settings mirroring Android `PromptSettings.kt`.
public enum SFAIPromptSettingsStore {
    private static let extraKey = "sf.ai.extraSystemPrompt"
    private static let ocrPromptKey = "sf.ai.customOcrPrompt"
    private static let noteBgKey = "sf.ai.noteBackground"
    private static let stagePrefix = "sf.ai.stagePrompt."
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
        get { UserDefaults.standard.string(forKey: noteBgKey) ?? "white" }
        set { UserDefaults.standard.set(newValue, forKey: noteBgKey) }
    }

    public static func noteBackgroundARGB() -> UInt32 {
        switch aiNoteBackground {
        case "none": return 0x00000000
        case "ivory": return 0xFFFAF8F2
        case "blue": return 0xFFEFF6FF
        default: return 0xFFFFFFFF
        }
    }

    public static func defaultStagePrompt(for stage: SFTeachingStage) -> String {
        switch stage {
        case .intro: return "你是 SampiFolio 数学助教，请用直观生活情景导入概念，语言简洁有启发性。"
        case .concept: return "你是 SampiFolio 数学助教，请精准阐述定义、几何意义、适用条件与常见误区。"
        case .example: return "你是 SampiFolio 数学助教，请按板书体例分步讲解例题思路、关键变形与易错点。"
        case .practice: return "你是 SampiFolio 数学助教，请给出分层巩固练习并附关键提示，鼓励学生先思考。"
        case .summary: return "你是 SampiFolio 数学助教，请提炼核心方法、解题模板与知识脉络。"
        case .mistake: return "你是 SampiFolio 数学助教，请剖析高频错因、反例辨析与防错检查清单。"
        }
    }

    public static func customStagePrompt(for stage: SFTeachingStage) -> String {
        UserDefaults.standard.string(forKey: stagePrefix + stage.rawValue) ?? ""
    }

    public static func setCustomStagePrompt(_ value: String, for stage: SFTeachingStage) {
        UserDefaults.standard.set(value, forKey: stagePrefix + stage.rawValue)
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
        }
    }

    public static func presetPrompts(for stage: SFTeachingStage) -> [(title: String, prompt: String)] {
        switch stage {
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

/// Pure UIKit settings editor for AI teaching prompts, quick templates, OCR prompt, and note card background.
public final class AIPromptSettingsViewController: UIViewController {
    public var onChanged: (() -> Void)?

    private let bgSeg = UISegmentedControl(items: ["无背景", "纯白", "米白", "浅蓝"])
    private let bgKeys = ["none", "white", "ivory", "blue"]
    private let stageSeg = UISegmentedControl(items: SFTeachingStage.allCases.map(\.rawValue))
    private let extraField = UITextView()
    private let stageField = UITextView()
    private let ocrField = UITextView()
    private let quickStack = UIStackView()
    private var activeStage: SFTeachingStage = .example
    private var bufferedStagePrompts: [SFTeachingStage: String] = [:]

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "AI 提示词与快捷模板"
        SFDesignTokens.styleForm(view)

        let toolbar = UIToolbar()
        toolbar.sizeToFit()
        toolbar.items = [
            UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil),
            UIBarButtonItem(title: "收起键盘", style: .done, target: self, action: #selector(dismissKeyboard))
        ]

        bgSeg.selectedSegmentIndex = bgKeys.firstIndex(of: SFAIPromptSettingsStore.aiNoteBackground) ?? 1
        bgSeg.accessibilityLabel = "插入笔记卡片背景"
        bgSeg.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            SFAIPromptSettingsStore.aiNoteBackground = self.bgKeys[max(0, min(3, self.bgSeg.selectedSegmentIndex))]
            self.onChanged?()
        }, for: .valueChanged)

        styleEditor(extraField, text: SFAIPromptSettingsStore.extraSystemPrompt, label: "全局附加教学要求", toolbar: toolbar)
        extraField.heightAnchor.constraint(greaterThanOrEqualToConstant: 74).isActive = true

        stageSeg.selectedSegmentIndex = 2
        stageSeg.accessibilityLabel = "教学阶段"
        activeStage = currentStage()
        stageSeg.addAction(UIAction { [weak self] _ in self?.switchStagePrompt() }, for: .valueChanged)
        styleEditor(stageField, text: "", label: "学段系统提示词", toolbar: toolbar)
        stageField.heightAnchor.constraint(greaterThanOrEqualToConstant: 74).isActive = true
        loadStagePrompt(for: activeStage)

        styleEditor(ocrField, text: SFAIPromptSettingsStore.customOcrPrompt, label: "在线 OCR 自定义系统提示词", toolbar: toolbar)
        ocrField.heightAnchor.constraint(greaterThanOrEqualToConstant: 64).isActive = true

        let saveBtn = UIButton(type: .system)
        saveBtn.setTitle("保存提示词设置", for: .normal)
        SFDesignTokens.styleActionButton(saveBtn)
        saveBtn.backgroundColor = SFDesignTokens.primaryFill
        saveBtn.setTitleColor(.white, for: .normal)
        saveBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        saveBtn.addAction(UIAction { [weak self] _ in self?.savePrompts() }, for: .touchUpInside)

        let addTplBtn = UIButton(type: .system)
        addTplBtn.setTitle("新增自定义快捷提问", for: .normal)
        addTplBtn.setImage(UIImage(systemName: "plus"), for: .normal)
        SFDesignTokens.styleActionButton(addTplBtn)
        addTplBtn.backgroundColor = SFDesignTokens.subtleFill
        addTplBtn.setTitleColor(.label, for: .normal)
        addTplBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        addTplBtn.addAction(UIAction { [weak self] _ in self?.promptAddTemplate() }, for: .touchUpInside)

        let resetBtn = UIButton(type: .system)
        resetBtn.setTitle("恢复全部默认提示词", for: .normal)
        SFDesignTokens.styleActionButton(resetBtn)
        resetBtn.setTitleColor(.systemRed, for: .normal)
        resetBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        resetBtn.addAction(UIAction { [weak self] _ in
            self?.confirmResetAll()
        }, for: .touchUpInside)

        quickStack.axis = .vertical
        quickStack.spacing = 6
        reloadTemplates()

        let stack = UIStackView(arrangedSubviews: [
            SFDesignTokens.sectionLabel("插入笔记卡片背景"), bgSeg,
            SFDesignTokens.sectionLabel("全局附加教学要求"), extraField,
            SFDesignTokens.sectionLabel("学段系统提示词（留空使用内置）"), stageSeg, stageField,
            SFDesignTokens.sectionLabel("在线 OCR 自定义系统提示词"), ocrField,
            saveBtn,
            SFDesignTokens.sectionLabel("自定义快捷模板"), addTplBtn, quickStack,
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
            scroll.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -16),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -32)
        ])
    }

    @objc private func dismissKeyboard() { view.endEditing(true) }

    private func styleEditor(_ tv: UITextView, text: String, label: String, toolbar: UIToolbar) {
        tv.text = text
        tv.font = .preferredFont(forTextStyle: .body)
        tv.adjustsFontForContentSizeCategory = true
        tv.accessibilityLabel = label
        tv.inputAccessoryView = toolbar
        SFDesignTokens.styleContentSurface(tv)
        tv.textContainerInset = UIEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
    }

    private func currentStage() -> SFTeachingStage {
        SFTeachingStage.allCases[max(0, min(SFTeachingStage.allCases.count - 1, stageSeg.selectedSegmentIndex))]
    }

    private func switchStagePrompt() {
        bufferedStagePrompts[activeStage] = stageField.text ?? ""
        activeStage = currentStage()
        loadStagePrompt(for: activeStage)
    }

    private func loadStagePrompt(for stage: SFTeachingStage) {
        if let buffered = bufferedStagePrompts[stage] {
            stageField.text = buffered
            return
        }
        let saved = SFAIPromptSettingsStore.customStagePrompt(for: stage)
        stageField.text = saved.isEmpty ? SFAIPromptSettingsStore.defaultStagePrompt(for: stage) : saved
    }

    private func savePrompts() {
        SFAIPromptSettingsStore.extraSystemPrompt = extraField.text ?? ""
        SFAIPromptSettingsStore.customOcrPrompt = ocrField.text ?? ""
        bufferedStagePrompts[activeStage] = stageField.text ?? ""
        for (stage, rawText) in bufferedStagePrompts {
            let txt = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
            SFAIPromptSettingsStore.setCustomStagePrompt(
                txt == SFAIPromptSettingsStore.defaultStagePrompt(for: stage) ? "" : txt,
                for: stage
            )
        }
        onChanged?()
        dismiss(animated: true)
    }

    private func confirmResetAll() {
        let dialog = SFGlassDialog(
            title: "恢复全部默认提示词？",
            message: "将清空所有自定义学段提示词、全局教学要求、OCR 提示词及快捷模板。",
            preferredStyle: .alert
        )
        dialog.addAction(SFDialogAction(title: "取消", style: .cancel))
        dialog.addAction(SFDialogAction(title: "恢复默认", style: .destructive) { [weak self] _ in
            guard let self = self else { return }
            SFAIPromptSettingsStore.resetAll()
            self.bufferedStagePrompts.removeAll()
            self.extraField.text = ""
            self.ocrField.text = ""
            self.bgSeg.selectedSegmentIndex = 1
            self.loadStagePrompt(for: self.activeStage)
            self.reloadTemplates()
            self.onChanged?()
        })
        present(dialog, animated: true)
    }

    private func reloadTemplates() {
        quickStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let items = SFAIPromptSettingsStore.loadQuickPrompts()
        if items.isEmpty {
            let l = UILabel()
            l.text = "暂无自定义模板。"
            l.font = .preferredFont(forTextStyle: .footnote)
            l.textColor = .secondaryLabel
            quickStack.addArrangedSubview(l)
            return
        }
        for (idx, item) in items.enumerated() {
            let row = UIStackView()
            row.spacing = 8
            row.alignment = .center
            let lbl = UILabel()
            lbl.text = "\(item.title)：\(item.prompt)"
            lbl.font = .preferredFont(forTextStyle: .footnote)
            lbl.adjustsFontForContentSizeCategory = true
            lbl.numberOfLines = 2
            let del = UIButton(type: .system)
            del.setImage(UIImage(systemName: "trash"), for: .normal)
            del.tintColor = .systemRed
            del.accessibilityLabel = "删除模板 \(item.title)"
            del.widthAnchor.constraint(equalToConstant: 44).isActive = true
            del.heightAnchor.constraint(equalToConstant: 44).isActive = true
            del.addAction(UIAction { [weak self] _ in
                var list = SFAIPromptSettingsStore.loadQuickPrompts()
                guard list.indices.contains(idx) else { return }
                list.remove(at: idx)
                SFAIPromptSettingsStore.saveQuickPrompts(list)
                self?.reloadTemplates()
                self?.onChanged?()
            }, for: .touchUpInside)
            row.addArrangedSubview(lbl)
            row.addArrangedSubview(del)
            quickStack.addArrangedSubview(row)
        }
    }

    private func promptAddTemplate() {
        let alert = SFGlassDialog(title: "新增快捷提问", message: nil, preferredStyle: .alert)
        alert.addTextField { $0.placeholder = "标题（如：压轴拆解）" }
        alert.addTextField { $0.placeholder = "提问内容" }
        alert.addAction(SFDialogAction(title: "取消", style: .cancel))
        alert.addAction(SFDialogAction(title: "添加", style: .default) { [weak self, weak alert] _ in
            guard let alert else { return }
            let title = alert.textFields?[0].text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let prompt = alert.textFields?[1].text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !title.isEmpty, !prompt.isEmpty else { return }
            var list = SFAIPromptSettingsStore.loadQuickPrompts()
            list.insert(SFCustomQuickPrompt(title: title, prompt: prompt), at: 0)
            SFAIPromptSettingsStore.saveQuickPrompts(list)
            self?.reloadTemplates()
            self?.onChanged?()
        })
        present(alert, animated: true)
    }
}
