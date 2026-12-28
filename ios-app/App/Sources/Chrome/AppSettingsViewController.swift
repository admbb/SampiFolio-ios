import UIKit
import SFModel
import SFUIKitDesign
import SFOCRFeature
import SFMediaWindowFeature
import SFPythonFeature
import SFAIFeature
import SFNotebookFeature

extension Notification.Name {
    static let sfStatusBarPreferenceDidChange = Notification.Name("sf.ui.statusBarPreferenceDidChange")
}

enum SFSettingsPageID: String, CaseIterable {
    case brush, slots, palette, dock, quick, gestures, icons, launch, paper, appearance
    case formula, ocr, ai, python, geogebra, browser, collaboration
    case webdav, backup, performance, guide, about
}

private struct SettingsModule {
    let id: String
    let title: String
    let symbol: String
    let pages: [(SFSettingsPageID, String, String)]

    init(_ id: String, _ title: String, _ symbol: String, _ pages: [(SFSettingsPageID, String, String)]) {
        self.id = id
        self.title = title
        self.symbol = symbol
        self.pages = pages
    }

    static let sections: [(String, [SettingsModule])] = [
        ("书写与工作区", [
            .init("brush", "画笔与色板", "pencil.tip.crop.circle", [
                (.brush, "控件形态", "画笔控件布局 悬浮玻璃栏 左下圆盘 恢复玻璃栏位置"),
                (.slots, "快捷动作四槽", "画笔快捷动作 公式库 GeoGebra 计算器 AI 草稿纸 Excalidraw"),
                (.palette, "全局六色板", "画笔色板 选色 HEX RGB")]),
            .init("tools", "工具坞与快捷圆盘", "square.grid.2x2", [
                (.dock, "工具坞显示", "工具坞自定义 排序 隐藏"),
                (.quick, "快捷圆盘与清单", "右侧快捷工具 圆盘大小 双圈 单圈 条形 标签 固定 分隔弧线"),
                (.gestures, "手势与插入面板", "Apple Pencil 恢复默认排序")]),
            .init("appearance", "外观与纸张", "doc.richtext", [
                (.icons, "应用图标", "桌面图标 icon AppIcon"),
                (.launch, "启动动画", "启动动画 落墨展卷 开屏 主题 音效 辅助线"),
                (.paper, "纸张设置与深色适配", "底纸 常用色 深色模式"),
                (.appearance, "材质与笔记字体", "字体预览 下载 默认字体")])
        ]),
        ("智能与识别", [
            .init("recognition", "识别引擎", "text.viewfinder", [
                (.formula, "公式识别", "OCR 管理模型 镜像源"),
                (.ocr, "文字识别", "OCR")]),
            .init("ai", "AI 与计算", "sparkles", [
                (.ai, "AI 配置", "模型 Endpoint 提示词 API Key"),
                (.python, "Python 云端引擎", "Modal Token"),
                (.geogebra, "GeoGebra 渲染", "卡片清晰度")]),
            .init("browser", "浏览与协作", "person.2", [
                (.browser, "内置浏览器", "起始页 隐私 历史 桌面版 UA 缩放 截图同时复制到剪贴板"),
                (.collaboration, "局域网课堂协作", "加入 房间")])
        ]),
        ("数据与系统", [
            .init("sync", "同步与备份", "icloud", [
                (.webdav, "WebDAV 同步", "服务器 用户名 连接测试"),
                (.backup, ".mathnote 备份恢复", "导入 导出 回收站")]),
            .init("system", "性能与帮助", "gearshape.fill", [
                (.performance, "性能与内存", "释放内存 推理会话"),
                (.guide, "新手指引与指南", "自动提示 动手练习"),
                (.about, "关于与开源许可", "版本 构建号 LICENSE")])
        ])
    ]
}

/// The capsule follows the row height even after a content size change.
private final class SettingsNavigationLine: UIStackView {
    override func layoutSubviews() {
        super.layoutSubviews()
        guard let button = superview as? UIButton else { return }
        button.layer.cornerRadius = button.bounds.height / 2
    }
}

private final class SettingsStepper: UIStepper {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.insetBy(dx: 0, dy: min(0, (bounds.height - 44) / 2)).contains(point)
    }
}

private final class SettingsSwitch: UISwitch {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.insetBy(dx: 0, dy: min(0, (bounds.height - 44) / 2)).contains(point)
    }
}

/// Unified pure-UIKit App Settings center consolidating workspace wheels, Pencil input,
/// paper settings, formula OCR model management, AI tutor, WebDAV sync, collaboration,
/// and real-device performance/memory diagnostics.
final class AppSettingsViewController: UIViewController {
    struct State {
        var brushWheelPinned: Bool
        var brushLayout: SFBrushControlLayout = SFBrushControlPreferences.layout()
        var barShowQuickActions: Bool = SFBrushControlPreferences.barShowsQuickActions()
        var barShowPinAndSettings: Bool = SFBrushControlPreferences.barShowsPinAndSettings()
        var quickWheelPinned: Bool
        var quickWheelLabels: Bool
        var quickToolsLayout: SFQuickToolsLayout = SFQuickToolsPreferences.layout()
        var hideStatusBar: Bool = AppSettingsViewController.isStatusBarHiddenPreferred()
        var hideDockInkColors: Bool = SFDockPreferences.hideInkColors()
        var autoCollapseTopLeftPill: Bool = SFTopLeftPillPreferences.autoCollapseEnabled()
        var pencilOnlyMode: Bool
        var showPerfHUD: Bool
        var showResizeHUD: Bool = SFDesignTokens.isResizeHUDEnabled
    }

    static let hideStatusBarKey = "sf.ui.hideStatusBar"
    static func isStatusBarHiddenPreferred(defaults: UserDefaults = .standard) -> Bool {
        if defaults.object(forKey: hideStatusBarKey) == nil { return true }
        return defaults.bool(forKey: hideStatusBarKey)
    }

    var state: State

    var onBrushWheelPinnedChanged: ((Bool) -> Void)?
    var onBrushLayoutChanged: ((SFBrushControlLayout) -> Void)?
    var onBarShowQuickChanged: ((Bool) -> Void)?
    var onBarShowPinSettingsChanged: ((Bool) -> Void)?
    var onResetBarPosition: (() -> Void)?
    var onQuickSlotsChanged: (() -> Void)?
    var onQuickWheelPinnedChanged: ((Bool) -> Void)?
    var onQuickWheelLabelsChanged: ((Bool) -> Void)?
    var onQuickToolsChanged: (() -> Void)?
    var onOpenPaletteEditor: (() -> Void)?
    var onHideStatusBarChanged: ((Bool) -> Void)?
    var onPencilOnlyChanged: ((Bool) -> Void)?
    var onPerfHUDChanged: ((Bool) -> Void)?

    var onReplayOnboarding: (() -> Void)?
    var onOpenGuide: (() -> Void)?
    var onPractice: (() -> Void)?
    var onResetGuide: (() -> Void)?
    var onOpenPaperSettings: (() -> Void)?
    var onOpenToolDockSettings: (() -> Void)?
    var onOpenFormulaModels: ((Bool) -> Void)?
    var onOpenAITutor: (() -> Void)?
    var onOpenWebDav: (() -> Void)?
    var onOpenTrash: (() -> Void)?
    var trashCount: Int = 0
    var onExportMathnote: (() -> Void)?
    var onImportMathnote: (() -> Void)?
    var onOpenCollab: (() -> Void)?
    var onReleaseModelMemory: (() -> Void)?
    var workspaceId: String = "default"

    private let memoryLabel = UILabel()
    private let splitContainer = UIView()
    private let sidebar = UIStackView()
    private let divider = UIView()
    private let sidebarScroll = UIScrollView()
    private let sidebarStack = UIStackView()
    private let searchField = UISearchTextField()
    private let detail = UIStackView()
    private let detailScroll = UIScrollView()
    private let heading = UILabel()
    private let subtitle = UILabel()
    private let back = SFDesignTokens.button()
    private let listClose = SFDesignTokens.button(type: .close)
    var makePaletteEditor: (() -> InkPaletteEditorViewController)?
    var makePaperEditor: (() -> UIViewController?)?
    var makeWebDavEditor: (() -> UIViewController?)?
    private var pages: [SFSettingsPageID: UIStackView] = [:]
    private var selected: SFSettingsPageID = .brush
    private var collapsedSections = Set<String>()
    private var expandedModules = Set<String>()
    private var compactDetail = false
    private var wide = false
    private var targets: [(String, UIView)] = []
    private var activeBottom: NSLayoutConstraint?
    private let iconGrid = SFAppIconGrid(frame: .zero)
    private let prefsButton = SFDesignTokens.button()
    private let prefsStack = UIStackView()
    private var brushScaleCard = UIView()
    private var quickScaleCard = UIView()
    private var resetBoth = UIView()
    private weak var inkSwitch: UISwitch?
    private var barCard = UIView()
    private let barOptionsStack = UIStackView()
    private let barPreviewView = BrushBarSettingsThumbnailView()
    private let quickToolsValueLabel = UILabel()
    private let fontSummary = UILabel()

    @objc private func updateFontSummary() {
        let store = SFFontCatalogStore.shared
        let name = store.ready.first { $0.id == store.defaultFontPostScriptName }?.displayName ?? "苹方"
        fontSummary.text = "\(name) · 已就绪 \(store.ready.count) 款"
    }

    private var pendingEditors: [SFSettingsPageID: () -> Void] = [:]

    private func install(_ child: UIViewController, in host: UIStackView, height: CGFloat?) {
        addChild(child)
        host.addArrangedSubview(child.view)
        if let height {
            let anchor = child.view.heightAnchor
            if let scroll = child.view.subviews.first(where: { $0 is UIScrollView }) as? UIScrollView {
                // Let short forms fit their content. Long forms retain their own scrolling.
                let fit = scroll.frameLayoutGuide.heightAnchor.constraint(equalTo: scroll.contentLayoutGuide.heightAnchor)
                fit.priority = UILayoutPriority(749)
                let preferred = anchor.constraint(equalToConstant: height)
                preferred.priority = .fittingSizeLevel
                NSLayoutConstraint.activate([anchor.constraint(lessThanOrEqualToConstant: height),
                                             anchor.constraint(greaterThanOrEqualToConstant: 160), fit, preferred])
            } else {
                anchor.constraint(equalToConstant: height).isActive = true
            }
        }
        child.didMove(toParent: self)
    }

    private func editorRow(_ title: String, height: CGFloat? = 380, make: @escaping () -> UIViewController?) -> SFExpandableSettingRow {
        SFExpandableSettingRow(title, install: { [weak self] host in
            guard let self, let child = make() else { return }
            self.install(child, in: host, height: height)
        })
    }

    // Resolve injected editors on first visit, keeping unsaved changes across page switches.
    private func directEditor(_ id: SFSettingsPageID, height: CGFloat, inset: Bool = false,
                              make: @escaping () -> UIViewController?) -> UIView {
        let host = vertical([], gap: 0)
        pendingEditors[id] = { [weak self] in
            guard let self else { return }
            if let child = make() {
                self.install(child, in: host, height: height)
            } else {
                let hint = self.label("请在笔记本工作区中设置底纸与常用色。", .footnote, color: .secondaryLabel)
                hint.accessibilityIdentifier = "settings.paperUnavailable"
                host.addArrangedSubview(hint)
            }
        }
        return inset ? padded(host, inset: 12) : host
    }

    private func field(_ title: String, value: String? = nil) -> UITextField {
        let input = UITextField()
        input.borderStyle = .roundedRect
        input.placeholder = title
        input.accessibilityLabel = title
        input.text = value
        input.autocapitalizationType = .none
        input.autocorrectionType = .no
        input.font = .preferredFont(forTextStyle: .body)
        input.adjustsFontForContentSizeCategory = true
        input.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        return input
    }

    private func aiForm() -> UIView {
        let current = SFAIModelCatalogStore.resolveCurrent()
        let endpoint = field("Endpoint", value: current?.profile.endpoint)
        endpoint.keyboardType = .URL
        let model = field("模型 ID", value: current?.model.modelID)
        let secret = field("API Key（留空保留原密钥）")
        secret.isSecureTextEntry = true
        endpoint.addAction(UIAction { [weak secret] _ in secret?.text = nil }, for: .editingChanged)
        let prompt = UITextView()
        prompt.accessibilityLabel = "附加系统提示词"
        prompt.text = SFAIPromptSettingsStore.extraSystemPrompt
        prompt.font = .preferredFont(forTextStyle: .body)
        prompt.adjustsFontForContentSizeCategory = true
        prompt.backgroundColor = .tertiarySystemFill
        prompt.textContainerInset = .init(top: 8, left: 8, bottom: 8, right: 8)
        prompt.textContainer.lineFragmentPadding = 0
        SFDesignTokens.setBorder(prompt, color: .separator, width: 1 / max(1, traitCollection.displayScale))
        prompt.layer.cornerRadius = 10
        prompt.heightAnchor.constraint(equalToConstant: 120).isActive = true
        let status = label("", .footnote)
        let save = action("保存并使用此模型") {
            let url = (endpoint.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let name = (model.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            var profiles = SFAIModelCatalogStore.loadProfiles()
            let index = profiles.firstIndex { $0.endpoint == url }
            var profile = index.map { profiles[$0] } ?? SFAIServiceProfile(alias: URL(string: url)?.host ?? "AI", endpoint: url)
            guard profile.hasValidEndpoint, !name.isEmpty else {
                status.text = "请填写有效的服务地址和模型 ID。"
                return
            }
            if let key = secret.text, !key.isEmpty {
                guard !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      SFAIModelCatalogStore.saveAPIKey(key, for: url) else {
                    status.text = "密钥无效或写入 Keychain 失败。"
                    return
                }
                secret.text = nil
            }
            let entry = profile.models.first { $0.modelID == name } ?? SFAIModelEntry(modelID: name)
            if !profile.models.contains(entry) { profile.models.append(entry) }
            if let index { profiles[index] = profile } else { profiles.append(profile) }
            SFAIModelCatalogStore.saveProfiles(profiles)
            SFAIModelCatalogStore.saveSelection(.init(profileID: profile.id, modelEntryID: entry.id))
            SFAIPromptSettingsStore.extraSystemPrompt = prompt.text
            status.text = "已保存 · \(entry.displayName)"
            UIAccessibility.post(notification: .announcement, argument: status.text)
        }
        func input(_ title: String, _ field: UIView) -> UIView {
            vertical([label(title, .footnote, color: .secondaryLabel), field], gap: 6)
        }
        return padded(vertical([
            input("服务地址（Endpoint）", endpoint), input("模型 ID", model),
            input("API Key（留空保留原密钥）", secret), input("附加系统提示词", prompt), save, status
        ], gap: 14), inset: 16)
    }

    private func browserForm() -> UIView {
        let store = SFBrowserSettingsStore.shared
        let zoom = SettingsStepper()
        let stops = SFBrowserSettingsStore.stops
        zoom.maximumValue = Double(stops.count - 1)
        zoom.value = Double(stops.firstIndex(of: store.defaultPageZoom) ?? 5)
        zoom.accessibilityLabel = "默认网页大小"
        let size = label("\(Int((store.defaultPageZoom * 100).rounded()))%", .body)
        zoom.accessibilityValue = size.text
        size.isAccessibilityElement = false
        size.setContentCompressionResistancePriority(.required, for: .horizontal)
        let zoomControls = SFAdaptiveActionStack(arrangedSubviews: [size, zoom])
        zoomControls.minimumHorizontalWidth = 0
        zoomControls.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        zoomControls.alignment = .center
        zoomControls.spacing = 8
        zoom.addAction(UIAction { [weak zoom] _ in
            guard let zoom else { return }
            store.setZoom(stops[Int(zoom.value)], for: nil)
            size.text = "\(Int((store.defaultPageZoom * 100).rounded()))%"
            zoom.accessibilityValue = size.text
        }, for: .valueChanged)
        let host = field("网站域名，如 example.com")
        host.keyboardType = .URL
        let mode = UISegmentedControl(items: ["桌面版", "移动版"])
        mode.accessibilityLabel = "网站版式"
        mode.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        mode.isEnabled = false
        host.addAction(UIAction { [weak host] _ in
            let value = host?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            mode.isEnabled = !value.isEmpty && value.count <= 253 && !value.contains { $0.isWhitespace || "/?#@\\:".contains($0) }
            mode.selectedSegmentIndex = store.effectiveContentMode(for: value) == .desktop ? 0 : 1
        }, for: .editingChanged)
        mode.addAction(UIAction { [weak mode, weak host] _ in
            guard let mode, let value = host?.text?.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
            store.setContentMode(mode.selectedSegmentIndex == 0 ? .desktop : .mobile, for: value)
        }, for: .valueChanged)
        let copy = toggle("截图同时复制到剪贴板", icon: "doc.on.doc", value: store.copySnapshotToClipboard,
                          hint: "关闭后截图不会自动写入剪贴板") { store.copySnapshotToClipboard = $0 }
        let clear = action("清空起始页浏览历史") { [weak self] in
            let dialog = SFGlassDialog(title: "清空浏览历史？", message: "此操作无法撤销。", preferredStyle: .alert)
            dialog.addAction(SFDialogAction(title: "取消", style: .cancel))
            dialog.addAction(SFDialogAction(title: "清空", style: .destructive) { _ in
                SFBrowserBookmarkStore.shared.clearHistory()
            })
            self?.present(dialog, animated: true)
        }
        return vertical([
            card([row("默认网页大小", icon: "slider.horizontal.3", accessory: zoomControls),
                  padded(vertical([label("按网站选择版式", .subheadline, weight: .semibold), host, mode], gap: 10), inset: 16)], separator: 16),
            section("隐私与剪贴板", icon: "doc.on.doc"),
            card([copy, padded(vertical([clear], gap: 0), inset: 12)], separator: 16)
        ], gap: 12)
    }

    private func licenseText() -> UIView {
        let text = label("正在加载许可…", .footnote)
        text.isAccessibilityElement = true
        DispatchQueue.global(qos: .utility).async {
            let notices = ["fluent_smileys/LICENSE", "phosphor/LICENSE", "OFL", "Unicode"].compactMap { name -> String? in
                guard let url = Bundle.main.url(forResource: name, withExtension: "txt", subdirectory: "stickers") else { return nil }
                return try? String(contentsOf: url, encoding: .utf8)
            }.joined(separator: "\n\n")
            DispatchQueue.main.async {
                text.text = "Microsoft Fluent UI Emoji · MIT\nPhosphor Icons · MIT\n\n霞鹜文楷 Lite、Patrick Hand、Caveat、JetBrains Mono · SIL Open Font License 1.1\nhttps://openfontlicense.org/open-font-license-official-text/\n\n" + notices
            }
        }
        return text
    }

    private let modalPythonValueLabel = UILabel()
    private let paletteDotsStack = UIStackView()
    private var paletteObserver: NSObjectProtocol?
    private var quickToolsObserver: NSObjectProtocol?
    private var modalPythonObserver: NSObjectProtocol?

    private let launchDefaults: UserDefaults

    init(state: State, launchDefaults: UserDefaults = .standard) {
        self.launchDefaults = launchDefaults
        self.state = state
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    private let panel = SFGlassPanelView()
    private let modelName = UILabel()
    private let modelStatus = UILabel()
    private let sessionStatus = UILabel()
    private var modelGeneration = 0
    private var isVisible = false
    private var inBackground = false
    private var memoryTimer: Timer?

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "应用设置"
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(pauseMemory), name: UIApplication.didEnterBackgroundNotification, object: nil)
        center.addObserver(self, selector: #selector(resumeMemory), name: UIApplication.willEnterForegroundNotification, object: nil)
        let isInNavSheet = (navigationController != nil)
        if isInNavSheet {
            SFDesignTokens.styleForm(view)
        } else {
            view.accessibilityViewIsModal = true
            let backdrop = UIControl()
            backdrop.backgroundColor = UIColor.black.withAlphaComponent(0.16)
            backdrop.frame = view.bounds
            backdrop.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            backdrop.addAction(UIAction { [weak self] _ in self?.dismiss(animated: true) }, for: .touchUpInside)
            view.addSubview(backdrop)
            panel.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(panel)
        }
        for id in SFSettingsPageID.allCases {
            let page = vertical([], gap: 12)
            page.accessibilityIdentifier = "settings.page.\(id.rawValue)"
            pages[id] = page
        }
        let brushPage = pages[.brush]!
        let writing = pages[.appearance]!
        let formula = pages[.formula]!
        let backup = pages[.backup]!
        let help = pages[.guide]!
        let performance = pages[.performance]!
        // 画笔控件（双布局 + 共享四槽）
        let layoutSeg = UISegmentedControl(items: SFBrushControlLayout.allCases.map(\.displayName))
        layoutSeg.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        layoutSeg.selectedSegmentIndex = state.brushLayout == .quarterWheel ? 0 : 1
        layoutSeg.selectedSegmentTintColor = .tertiarySystemGroupedBackground
        layoutSeg.setTitleTextAttributes([.foregroundColor: UIColor.label], for: .selected)
        layoutSeg.accessibilityLabel = "画笔控件布局"
        layoutSeg.addAction(UIAction { [weak self, weak layoutSeg] _ in
            guard let self, let layoutSeg else { return }
            let next: SFBrushControlLayout = layoutSeg.selectedSegmentIndex == 0 ? .quarterWheel : .floatingBar
            self.state.brushLayout = next
            let update = {
                self.barCard.isHidden = next != .floatingBar
                self.refreshWheelScaleVisibility()
                self.detail.layoutIfNeeded()
            }
            if self.view.window != nil && !UIAccessibility.isReduceMotionEnabled {
                UIView.animate(withDuration: 0.22, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction], animations: update)
            } else {
                UIView.performWithoutAnimation(update)
            }
            SFBrushControlPreferences.setLayout(next)
            self.onBrushLayoutChanged?(next)
        }, for: .valueChanged)

        let layoutWrap = UIStackView(arrangedSubviews: [layoutSeg])
        layoutWrap.isLayoutMarginsRelativeArrangement = true
        layoutWrap.directionalLayoutMargins = .init(top: 10, leading: 16, bottom: 10, trailing: 16)

        barOptionsStack.axis = .vertical
        barOptionsStack.spacing = 0

        barPreviewView.showQuick = state.barShowQuickActions
        barPreviewView.showPinSettings = state.barShowPinAndSettings
        barPreviewView.heightAnchor.constraint(equalToConstant: 44).isActive = true
        let previewHint = label("双指旋转切换横竖，长按边缘拖动位置", .caption1, color: .secondaryLabel)
        previewHint.textAlignment = .center
        barOptionsStack.addArrangedSubview(padded(vertical([barPreviewView, previewHint], gap: 6), inset: 10))
        barOptionsStack.addArrangedSubview(hairline(leading: 16))
        barOptionsStack.addArrangedSubview(toggle("显示快捷工具", icon: "sparkles", value: state.barShowQuickActions,
                                                 hint: "整组显示或隐藏 ∑、GeoGebra、计算器、AI") { [weak self] on in
            guard let self else { return }
            self.state.barShowQuickActions = on
            self.barPreviewView.showQuick = on
            SFBrushControlPreferences.setBarShowsQuickActions(on)
            self.onBarShowQuickChanged?(on)
        })
        barOptionsStack.addArrangedSubview(hairline(leading: 50))
        barOptionsStack.addArrangedSubview(toggle("显示固定与设置", icon: "pin", value: state.barShowPinAndSettings,
                                                 hint: "整组显示或隐藏 Pin 和设置按钮") { [weak self] on in
            guard let self else { return }
            self.state.barShowPinAndSettings = on
            self.barPreviewView.showPinSettings = on
            SFBrushControlPreferences.setBarShowsPinAndSettings(on)
            self.onBarShowPinSettingsChanged?(on)
        })
        barOptionsStack.addArrangedSubview(hairline(leading: 16))
        let resetBarBtn = action("恢复玻璃栏位置", icon: "arrow.counterclockwise") { [weak self] in
            self?.onResetBarPosition?()
        }
        barOptionsStack.addArrangedSubview(padded(vertical([resetBarBtn], gap: 0), inset: 10))

        let slots = BrushQuickSlotsInlineView()
        slots.onChanged = { [weak self] in self?.onQuickSlotsChanged?() }
        pages[.slots]?.addArrangedSubview(card([padded(slots, inset: 10)]))

        let brushCard = card([
            layoutWrap,
            toggle("固定展开", icon: "pencil.tip.crop.circle", value: state.brushWheelPinned,
                   hint: "选色或调档后是否保持展开") { [weak self] on in
                self?.state.brushWheelPinned = on
                self?.onBrushWheelPinnedChanged?(on)
            }
        ], separator: 16)
        brushPage.addArrangedSubview(brushCard)
        barCard = collapsible(card([barOptionsStack]))
        barCard.isHidden = state.brushLayout != .floatingBar
        brushPage.addArrangedSubview(barCard)
        let quickToolsRow = editorRow("右侧快捷工具与三套清单", height: nil) { [weak self] in
            guard let self else { return nil }
            let editor = QuickToolsSettingsViewController(workspaceId: self.workspaceId)
            editor.isInline = true
            editor.onChanged = { [weak self] in
                guard let self else { return }
                let pinned = SFQuickToolsPreferences.isPinned()
                let labels = SFQuickToolsPreferences.showLabels()
                if pinned != self.state.quickWheelPinned { self.onQuickWheelPinnedChanged?(pinned) }
                if labels != self.state.quickWheelLabels { self.onQuickWheelLabelsChanged?(labels) }
                self.state.quickWheelPinned = pinned
                self.state.quickWheelLabels = labels
                self.refreshQuickToolsSummary()
                self.onQuickToolsChanged?()
            }
            return editor
        }
        pages[.quick]?.addArrangedSubview(card([summary("当前布局", quickToolsValueLabel), quickToolsRow], separator: 16))

        paletteDotsStack.accessibilityIdentifier = "settings.paletteDots"
        paletteDotsStack.axis = .horizontal
        paletteDotsStack.spacing = 4
        paletteDotsStack.alignment = .center
        refreshPaletteDots()
        let paletteRow = directEditor(.palette, height: 410, inset: true) { [weak self] in
            let editor = self?.makePaletteEditor?() ?? InkPaletteEditorViewController()
            editor.isInline = true
            let syncWorkspace = editor.onSaved
            editor.onSaved = { [weak self] result, color, slotID in
                syncWorkspace?(result, color, slotID)
                self?.refreshPaletteDots()
            }
            return editor
        }
        pages[.palette]?.addArrangedSubview(card([summary("当前色板", paletteDotsStack), paletteRow], separator: 16))

        let resetInsertBtn = action("插入面板 · 恢复默认排序", icon: "arrow.counterclockwise") {
            SFInsertHubLayoutStore.reset()
            UIAccessibility.post(notification: .announcement, argument: "已恢复插入面板默认排序")
        }
        let customize = directEditor(.dock, height: 390, inset: true) {
            let editor = ToolDockSettingsViewController()
            editor.isInline = true
            return editor
        }
        pages[.dock]?.addArrangedSubview(card([
            toggle("隐藏工具坞色点", icon: "circle", subtitle: "在主页分隔条上显示当前笔色",
                   value: state.hideDockInkColors,
                   hint: "隐藏中央工具坞三枚快捷色点", tracksDockColors: true) { [weak self] on in
                self?.state.hideDockInkColors = on
                SFDockPreferences.setHideInkColors(on)
            },
            customize
        ], separator: 16))
        configureWheelScaleCards()
        NotificationCenter.default.addObserver(self, selector: #selector(syncInkSwitch), name: .sfDockInkColorsVisibilityDidChange, object: nil)
        pages[.gestures]?.addArrangedSubview(card([
            toggle("仅 Apple Pencil 书写", icon: "pencil", value: state.pencilOnlyMode,
                   hint: "手指仅用于平移和缩放") { [weak self] on in
                self?.state.pencilOnlyMode = on
                self?.onPencilOnlyChanged?(on)
            },
        ]))
        pages[.gestures]?.addArrangedSubview(card([padded(vertical([resetInsertBtn], gap: 0), inset: 12)]))
        pages[.paper]?.addArrangedSubview(card([
            toggle("纸张随系统深色模式", icon: "doc.richtext",
                   subtitle: "深色模式下浅色纸张自动适配为深炭灰底与柔和格线，不改变原笔记本主题",
                   value: SFPaperAppearance.followSystemDark(),
                   hint: "开启后浅色纸张随系统深色模式自动变暗") { on in
                SFPaperAppearance.setFollowSystemDark(on)
            },
            directEditor(.paper, height: 420, inset: true) { [weak self] in
                self?.makePaperEditor?()
            }
        ], separator: 16))
        iconGrid.onSelect = { [weak self] option in self?.selectIcon(option) }
        if let launch = pages[.launch] { configureLaunchPage(launch) }
        pages[.icons]?.addArrangedSubview(card([padded(vertical([iconGrid], gap: 0), inset: 12)]))
        targets.append(("应用图标", iconGrid))
        writing.addArrangedSubview(section("界面与视觉", icon: "slider.horizontal.3"))
        writing.addArrangedSubview(card([
            toggle("隐藏系统状态栏", icon: "rectangle.fill", value: state.hideStatusBar,
                   hint: "在笔记工作区隐藏顶部状态栏并收紧边距") { [weak self] on in
                self?.state.hideStatusBar = on
                UserDefaults.standard.set(on, forKey: Self.hideStatusBarKey)
                NotificationCenter.default.post(name: .sfStatusBarPreferenceDidChange, object: nil)
                self?.onHideStatusBarChanged?(on)
            },
            toggle("书写时自动收起左上角胶囊", icon: "books.vertical",
                   subtitle: "进入工作区、落笔、轻点空白处或展开后闲置 4 秒时收起。轻点圆形按钮可展开。",
                   value: state.autoCollapseTopLeftPill,
                   hint: "开启后书写时左上角收为 50×50 圆形按钮") { [weak self] on in
                self?.state.autoCollapseTopLeftPill = on
                SFTopLeftPillPreferences.setAutoCollapseEnabled(on)
            },
            toggle("关闭玻璃折射", icon: "rectangle.fill",
                   subtitle: "关闭液态玻璃边缘折射，改用简洁磨砂材质",
                   value: SFDesignTokens.isGlassRefractionDisabled,
                   hint: "关闭原生液态玻璃折射，改用简洁磨砂材质") { on in
                SFDesignTokens.isGlassRefractionDisabled = on
            },
            toggle("悬浮窗尺寸提示", icon: "ruler",
                   subtitle: "缩放悬浮窗或调整构图比例时显示实时宽高",
                   value: state.showResizeHUD,
                   hint: "开启后缩放悬浮窗时显示实时宽高胶囊") { [weak self] on in
                self?.state.showResizeHUD = on
                SFDesignTokens.isResizeHUDEnabled = on
            }
        ]))
        refreshQuickToolsSummary(layout: state.quickToolsLayout)
        paletteObserver = NotificationCenter.default.addObserver(forName: .sfInkPaletteDidChange, object: nil, queue: .main) { [weak self] _ in
            self?.refreshPaletteDots()
        }
        quickToolsObserver = NotificationCenter.default.addObserver(forName: .sfQuickToolsConfigDidChange, object: nil, queue: .main) { [weak self] _ in
            self?.refreshQuickToolsSummary()
        }
        performance.addArrangedSubview(section("内存与推理会话", icon: "cpu"))
        style(memoryLabel, .subheadline, weight: .semibold)
        style(sessionStatus, .caption1, color: .secondaryLabel)
        let release = action("释放内存", icon: "arrow.counterclockwise") { [weak self] in
            self?.onReleaseModelMemory?()
            self?.refreshMemory()
        }
        release.accessibilityHint = "卸载公式识别会话，下次识别时重新加载"
        let usage = SFAdaptiveActionStack(arrangedSubviews: [vertical([memoryLabel, sessionStatus], gap: 3), release])
        usage.minimumHorizontalWidth = 295
        usage.spacing = 8
        release.setContentCompressionResistancePriority(.required, for: .horizontal)
        performance.addArrangedSubview(card([padded(usage, inset: 14)]))
        performance.addArrangedSubview(section("开发者诊断", icon: "chart.xyaxis.line"))
        performance.addArrangedSubview(card([
            toggle("性能监控 HUD", icon: "chart.xyaxis.line", value: state.showPerfHUD,
                   hint: "在画布显示帧率、内存与瓦片数量") { [weak self] on in
                self?.state.showPerfHUD = on
                self?.onPerfHUDChanged?(on)
            },
        ]))
        formula.addArrangedSubview(section("公式 OCR 模型", icon: "text.viewfinder"))
        style(modelName, .headline)
        style(modelStatus, .subheadline, weight: .medium)
        let manage = editorRow("管理模型与镜像源") { [weak self] in
            let manager = FormulaModelManagerViewController()
            manager.onModelChanged = { [weak self] in self?.refreshModelStatus() }
            return manager
        }
        formula.addArrangedSubview(card([padded(vertical([modelName, modelStatus], gap: 9), inset: 16), manage], separator: 16))
        let ocrOptions = [("中英混合识别", LocalVisionOCREngine.mixedLanguagesKey),
                          ("智能标点", LocalVisionOCREngine.smartPunctuationKey)]
        pages[.ocr]?.addArrangedSubview(card(ocrOptions.map { title, key in
            toggle(title, icon: "text.viewfinder", value: UserDefaults.standard.object(forKey: key) as? Bool ?? true,
                   hint: "保存文字识别偏好") { UserDefaults.standard.set($0, forKey: key) }
        }))
        pages[.ocr]?.addArrangedSubview(label("文字识别默认使用本机离线 Apple Vision 引擎。语言和标点纠错偏好在下次本机识别时生效。在线识别需手动启动。", .footnote, color: .secondaryLabel))
        pages[.webdav]?.addArrangedSubview(card([directEditor(.webdav, height: 420) { [weak self] in
            self?.makeWebDavEditor?() ?? WebDavSettingsViewController()
        }]))
        pages[.collaboration]?.addArrangedSubview(card([
            navigation("局域网课堂协作", icon: "person.2", onOpenCollab),
            padded(vertical([label("在同一局域网创建或加入课堂，查看当前连接状态。", .footnote, color: .secondaryLabel)], gap: 0), inset: 12)
        ], separator: 16))
        pendingEditors[.browser] = { [weak self] in
            guard let self else { return }
            self.pages[.browser]?.addArrangedSubview(self.browserForm())
        }
        let trashRowTitle = trashCount > 0 ? "回收站（\(trashCount)）" : "回收站"
        backup.addArrangedSubview(card([
            navigation(trashRowTitle, icon: "trash", onOpenTrash),
            navigation("备份 .mathnote", icon: "square.and.arrow.up", onExportMathnote),
            navigation("恢复 .mathnote", icon: "square.and.arrow.down") { [weak self] in
                guard let self else { return }
                let alert = SFGlassDialog(
                    title: "恢复 .mathnote 备份",
                    message: "将打开文件选择器导入备份文件，仅在确认并校验通过后替换对应内容。取消或无效文件不会修改当前笔记。",
                    preferredStyle: .alert
                )
                alert.addAction(SFDialogAction(title: "取消", style: .cancel))
                alert.addAction(SFDialogAction(title: "选择备份文件", style: .default) { [weak self] _ in
                    self?.onImportMathnote?()
                })
                self.present(alert, animated: true)
            }
        ]))
        help.addArrangedSubview(section("上手与练习", icon: "questionmark.circle"))
        let guideStore = SFOnboardingStore.shared
        let links: [UIView] = [
            navigation("使用指南", icon: "questionmark.circle", onOpenGuide),
            navigation("重新查看新手指引", icon: "arrow.counterclockwise", onReplayOnboarding),
            navigation(guideStore.practiceStep == 0 ? "动手练习" : "继续动手练习", icon: "sparkles", onPractice)
        ]
        help.addArrangedSubview(card(links))
        prefsStack.axis = .vertical
        prefsStack.isHidden = true
        prefsStack.accessibilityIdentifier = "settings.preferences"
        prefsButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 52).isActive = true
        prefsButton.accessibilityIdentifier = "settings.managePreferences"
        prefsButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.prefsStack.isHidden.toggle()
            self.prefsStack.superview?.isHidden = self.prefsStack.isHidden
            self.updatePreferenceCount()
        }, for: .touchUpInside)
        updatePreferenceCount()
        help.addArrangedSubview(card([prefsButton]))
        var rows: [UIView] = []
        for preference in SFOnboardingStore.Preference.allCases {
            rows.append(toggle(preference.rawValue, icon: "slider.horizontal.3", value: guideStore[preference],
                               hint: "仅影响自动提示，仍可从使用指南主动查看") { [weak self] enabled in
                guideStore[preference] = enabled
                self?.updatePreferenceCount()
            })
        }
        rows.append(navigation("重置全部指引进度", icon: "arrow.counterclockwise", onResetGuide))
        prefsStack.addArrangedSubview(card(rows))
        help.addArrangedSubview(collapsible(prefsStack))
        let geoQualitySeg = UISegmentedControl(items: SFGeoGebraExportQuality.allCases.map(\.displayName))
        geoQualitySeg.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        geoQualitySeg.selectedSegmentIndex = SFGeoGebraExportQuality.loadPreferred().rawValue
        geoQualitySeg.selectedSegmentTintColor = .tertiarySystemGroupedBackground
        geoQualitySeg.setTitleTextAttributes([.foregroundColor: UIColor.label], for: .selected)
        geoQualitySeg.accessibilityLabel = "GeoGebra 卡片清晰度"
        geoQualitySeg.accessibilityHint = "仅对新插入或重新编辑保存的卡片生效；超清模式会增加单页体积"
        geoQualitySeg.addAction(UIAction { [weak geoQualitySeg] _ in
            guard let geoQualitySeg,
                  let quality = SFGeoGebraExportQuality(rawValue: geoQualitySeg.selectedSegmentIndex) else { return }
            quality.savePreferred()
        }, for: .valueChanged)
        let geoQualityTitle = label("GeoGebra 卡片清晰度", .body)
        let geoQualitySubtitle = label("仅对新插入或重新编辑保存的卡片生效；超清模式会增加单页体积。", .footnote, color: .secondaryLabel)
        let geoQualityHead = UIStackView(arrangedSubviews: [symbol("function"), vertical([geoQualityTitle, geoQualitySubtitle], gap: 2)])
        geoQualityHead.alignment = .center
        geoQualityHead.spacing = 12
        let geoQualityBlock = padded(vertical([geoQualityHead, geoQualitySeg], gap: 10), inset: 10)

        fontSummary.font = .preferredFont(forTextStyle: .subheadline)
        fontSummary.textColor = .secondaryLabel
        updateFontSummary()
        NotificationCenter.default.addObserver(self, selector: #selector(updateFontSummary), name: .sfFontCatalogDidChange, object: nil)
        let fontRow = directEditor(.appearance, height: 420, inset: true) {
            let editor = FontManagerViewController()
            editor.isInline = true
            return editor
        }
        let modalPythonRow = directEditor(.python, height: 390) {
            let editor = SFModalPythonSettingsViewController()
            editor.isInline = true
            return editor
        }
        refreshModalPythonSummary()
        modalPythonObserver = NotificationCenter.default.addObserver(forName: .sfModalPythonConfigDidChange, object: nil, queue: .main) { [weak self] _ in
            self?.refreshModalPythonSummary()
        }

        pages[.ai]?.addArrangedSubview(section("服务与模型", icon: "sparkles"))
        pendingEditors[.ai] = { [weak self] in
            guard let self else { return }
            self.pages[.ai]?.addArrangedSubview(self.card([self.aiForm()]))
        }
        pages[.python]?.addArrangedSubview(card([summary("配置状态", modalPythonValueLabel), modalPythonRow], separator: 16))
        pages[.geogebra]?.addArrangedSubview(card([geoQualityBlock]))
        writing.addArrangedSubview(section("笔记字体", icon: "pencil"))
        writing.addArrangedSubview(card([summary("当前字体", fontSummary), fontRow], separator: 16))
        let icon = UIImageView(image: SFAppIconOption.primary.preview())
        icon.layer.cornerCurve = .continuous
        icon.layer.cornerRadius = 11
        icon.clipsToBounds = true
        icon.widthAnchor.constraint(equalToConstant: 48).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 48).isActive = true
        let intro = UIStackView(arrangedSubviews: [icon, vertical([
            label("SampiFolio", .title3, weight: .bold),
            label("为数学教学设计的手写白板与笔记本", .footnote, color: .secondaryLabel)
        ], gap: 4)])
        intro.spacing = 12
        intro.alignment = .center
        pages[.about]?.addArrangedSubview(padded(intro, inset: 12))
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        pages[.about]?.addArrangedSubview(card([
            summary("版本", label(version, .body)), summary("构建", label(build, .body))
        ], separator: 16))
        pages[.about]?.addArrangedSubview(card([SFExpandableSettingRow("开源许可正文") { [weak self] in
            self?.licenseText() ?? UIView()
        }]))
        buildSplit()
    }

    // A hidden stack row has zero height. Let its content retain required control sizes.
    private func collapsible(_ content: UIView) -> UIView {
        let wrapper = UIView()
        wrapper.clipsToBounds = true
        wrapper.isHidden = content.isHidden
        content.translatesAutoresizingMaskIntoConstraints = false
        wrapper.addSubview(content)
        let bottom = content.bottomAnchor.constraint(equalTo: wrapper.bottomAnchor)
        bottom.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: wrapper.trailingAnchor),
            content.topAnchor.constraint(equalTo: wrapper.topAnchor), bottom
        ])
        return wrapper
    }

    private func buildSplit() {
        let safe = view.safeAreaLayoutGuide
        if navigationController == nil {
            let width = panel.widthAnchor.constraint(equalToConstant: 860)
            let height = panel.heightAnchor.constraint(equalToConstant: 620)
            width.priority = UILayoutPriority(999)
            height.priority = UILayoutPriority(999)
            NSLayoutConstraint.activate([
                width, height, panel.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
                panel.centerYAnchor.constraint(equalTo: safe.centerYAnchor),
                panel.widthAnchor.constraint(lessThanOrEqualTo: safe.widthAnchor, constant: -24),
                panel.heightAnchor.constraint(lessThanOrEqualTo: safe.heightAnchor, constant: -24)
            ])
            panel.contentView.addSubview(splitContainer)
        } else {
            view.addSubview(splitContainer)
        }
        splitContainer.accessibilityIdentifier = "settings.splitContainer"
        sidebar.accessibilityIdentifier = "settings.sidebar"
        detail.accessibilityIdentifier = "settings.detail"
        sidebar.axis = .vertical
        sidebar.spacing = 6
        sidebar.backgroundColor = UIColor.secondarySystemFill.withAlphaComponent(0.08)
        sidebar.isLayoutMarginsRelativeArrangement = true
        sidebar.directionalLayoutMargins = .init(top: 8, leading: 16, bottom: 8, trailing: 16)
        divider.backgroundColor = .separator
        splitContainer.addSubview(sidebar)
        splitContainer.addSubview(divider)
        splitContainer.addSubview(detail)
        if navigationController == nil {
            listClose.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            listClose.widthAnchor.constraint(equalToConstant: 44).isActive = true
            listClose.addTarget(self, action: #selector(closeSettingsModal), for: .touchUpInside)
            let titleRow = UIStackView(arrangedSubviews: [label("应用设置", .title2, weight: .bold), listClose])
            titleRow.alignment = .center
            sidebar.addArrangedSubview(titleRow)
        }
        searchField.placeholder = "搜索设置项…"
        searchField.accessibilityIdentifier = "settings.searchField"
        searchField.addTarget(self, action: #selector(searchChanged), for: .editingChanged)
        searchField.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        sidebar.addArrangedSubview(searchField)
        sidebar.addArrangedSubview(sidebarScroll)
        sidebarScroll.keyboardDismissMode = .onDrag
        sidebarStack.axis = .vertical
        sidebarStack.spacing = 0
        sidebarStack.translatesAutoresizingMaskIntoConstraints = false
        sidebarScroll.addSubview(sidebarStack)
        detailScroll.contentLayoutGuide.widthAnchor.constraint(equalTo: detailScroll.frameLayoutGuide.widthAnchor).isActive = true
        let guide = sidebarScroll.contentLayoutGuide
        NSLayoutConstraint.activate([
            sidebarStack.topAnchor.constraint(equalTo: guide.topAnchor),
            sidebarStack.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            sidebarStack.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
            sidebarStack.bottomAnchor.constraint(equalTo: guide.bottomAnchor),
            sidebarStack.widthAnchor.constraint(equalTo: sidebarScroll.frameLayoutGuide.widthAnchor)
        ])
        for page in pages.values { attachPage(page) }
        detail.axis = .vertical
        detail.spacing = 6
        detailScroll.keyboardDismissMode = .interactive
        detailScroll.alwaysBounceVertical = true
        detailScroll.contentInsetAdjustmentBehavior = .never
        detailScroll.contentInset = .init(top: 8, left: 0, bottom: 24, right: 0)
        style(heading, .title2, weight: .bold)
        style(subtitle, .footnote, color: .secondaryLabel)
        heading.accessibilityTraits = .header
        back.setImage(UIImage(systemName: "chevron.left"), for: .normal)
        back.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        back.setTitle("设置", for: .normal)
        back.accessibilityIdentifier = "settings.back"
        back.addAction(UIAction { [weak self] _ in
            self?.view.endEditing(true)
            self?.compactDetail = false
            self?.view.setNeedsLayout()
        }, for: .touchUpInside)
        back.setContentCompressionResistancePriority(.required, for: .horizontal)
        let header = UIStackView(arrangedSubviews: [back, vertical([heading, subtitle], gap: 3)])
        header.alignment = .center
        header.spacing = 8
        if navigationController == nil {
            let close = SFDesignTokens.button(type: .close)
            close.accessibilityIdentifier = "settings.detailClose"
            close.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            close.widthAnchor.constraint(equalToConstant: 44).isActive = true
            close.accessibilityLabel = "关闭设置"
            close.addTarget(self, action: #selector(closeSettingsModal), for: .touchUpInside)
            header.addArrangedSubview(close)
        }
        detail.addArrangedSubview(padded(header, inset: 14))
        let separator = UIView()
        separator.backgroundColor = .separator
        separator.heightAnchor.constraint(equalToConstant: 1 / max(1, traitCollection.displayScale)).isActive = true
        detail.addArrangedSubview(separator)
        detail.addArrangedSubview(detailScroll)
        for (_, modules) in SettingsModule.sections {
            for module in modules where module.pages.contains(where: { $0.0 == selected }) {
                expandedModules.insert(module.id)
            }
        }
        displayPage()
    }

    private func embed(_ row: UIStackView, in button: UIButton) {
        row.isUserInteractionEnabled = false
        row.translatesAutoresizingMaskIntoConstraints = false
        button.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: button.leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: button.trailingAnchor, constant: -16),
            row.topAnchor.constraint(equalTo: button.topAnchor, constant: 8),
            row.bottomAnchor.constraint(equalTo: button.bottomAnchor, constant: -8),
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
        ])
    }

    private func attachPage(_ page: UIView) {
        page.translatesAutoresizingMaskIntoConstraints = false
        detailScroll.addSubview(page)
        let frame = detailScroll.frameLayoutGuide
        let preferred = page.widthAnchor.constraint(equalTo: frame.widthAnchor, constant: -32)
        preferred.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            page.centerXAnchor.constraint(equalTo: frame.centerXAnchor),
            page.topAnchor.constraint(equalTo: detailScroll.contentLayoutGuide.topAnchor),
            page.widthAnchor.constraint(lessThanOrEqualToConstant: 600), preferred
        ])
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        splitContainer.frame = navigationController == nil ? panel.contentView.bounds : view.safeAreaLayoutGuide.layoutFrame
        let box = splitContainer.bounds
        let keyboardTop = view.keyboardLayoutGuide.layoutFrame.minY
        let overlap = keyboardTop > 0 ? max(0, splitContainer.convert(box, to: view).maxY - keyboardTop) : 0
        detailScroll.contentInset.bottom = 24 + overlap
        sidebarScroll.contentInset.bottom = overlap
        sidebarScroll.verticalScrollIndicatorInsets.bottom = overlap
        detailScroll.verticalScrollIndicatorInsets.bottom = detailScroll.contentInset.bottom
        wide = box.width >= 680 && traitCollection.preferredContentSizeCategory <= .extraLarge
        sidebar.isHidden = !wide && compactDetail
        detail.isHidden = !wide && !compactDetail
        updateMemoryTimer()
        divider.isHidden = !wide
        listClose.isHidden = wide
        back.isHidden = wide
        let pixel = 1 / max(1, traitCollection.displayScale)
        sidebar.frame = CGRect(x: 0, y: 0, width: wide ? 292 : box.width, height: box.height)
        divider.frame = CGRect(x: 292, y: 0, width: pixel, height: box.height)
        detail.frame = wide ? CGRect(x: 292 + pixel, y: 0, width: box.width - 292 - pixel, height: box.height) : box
    }

    @objc private func changeCategory(_ command: UIKeyCommand) {
        guard !searchField.isFirstResponder else { return }
        let ids = SFSettingsPageID.allCases
        let delta = command.input == UIKeyCommand.inputUpArrow ? -1 : 1
        guard let index = ids.firstIndex(of: selected), ids.indices.contains(index + delta) else { return }
        selectPage(ids[index + delta])
    }

    func selectPage(_ pageID: SFSettingsPageID) {
        loadViewIfNeeded()
        view.endEditing(true)
        searchField.text = ""
        for (section, modules) in SettingsModule.sections {
            for module in modules where module.pages.contains(where: { $0.0 == pageID }) {
                collapsedSections.remove(section)
                expandedModules.insert(module.id)
            }
        }
        if selected != pageID && pageID == .formula { refreshModelStatus() }
        selected = pageID
        compactDetail = !wide
        displayPage()
        view.setNeedsLayout()
        view.layoutIfNeeded()
        sidebarStack.layoutIfNeeded()
        if let row = sidebarStack.arrangedSubviews.first(where: { $0.accessibilityIdentifier == "settings.link.\(pageID.rawValue)" }) {
            sidebarScroll.scrollRectToVisible(row.convert(row.bounds, to: sidebarScroll), animated: false)
        }
        UIAccessibility.post(notification: .screenChanged, argument: heading)
    }

    private func displayPage() {
        pendingEditors.removeValue(forKey: selected)?()
        for (id, page) in pages { page.isHidden = id != selected }
        activeBottom?.isActive = false
        activeBottom = pages[selected]?.bottomAnchor.constraint(equalTo: detailScroll.contentLayoutGuide.bottomAnchor)
        activeBottom?.isActive = true
        detailScroll.setContentOffset(CGPoint(x: 0, y: -detailScroll.adjustedContentInset.top), animated: false)
        rebuildSidebar()
    }

    private var lastQuery = ""
    private var filteredPages: Set<SFSettingsPageID>?

    private func matchingPages(_ query: String) -> Set<SFSettingsPageID>? {
        guard !query.isEmpty else { return nil }
        var result = Set<SFSettingsPageID>()
        for (name, modules) in SettingsModule.sections {
            for module in modules {
                for (id, title, keywords) in module.pages {
                    guard let page = pages[id] else { continue }
                    let labels = targets.filter { $0.1.isDescendant(of: page) }.map { $0.0 }
                    if ([name, module.title, title, keywords] + labels).contains(where: { $0.localizedCaseInsensitiveContains(query) }) {
                        result.insert(id)
                    }
                }
            }
        }
        return result
    }

    @objc private func searchChanged() {
        let query = (searchField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard query.localizedCaseInsensitiveCompare(lastQuery) != .orderedSame else { return }
        rebuildSidebar(onlyIfResultsChanged: true)
        sidebarScroll.setContentOffset(.zero, animated: false)
    }

    private func rebuildSidebar(onlyIfResultsChanged: Bool = false) {
        let query = (searchField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        lastQuery = query
        let results = matchingPages(query)
        if onlyIfResultsChanged && results == filteredPages { return }
        filteredPages = results
        sidebarStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let colors: [UIColor] = [.systemBlue, .systemOrange, .systemPurple, .systemTeal, .systemIndigo, .systemGreen, .systemCyan, .systemBrown]
        var colorIndex = 0
        for (index, section) in SettingsModule.sections.enumerated() {
            let (name, modules) = section
            let open = !query.isEmpty || !collapsedSections.contains(name)
            var addedHeader = false
            for module in modules {
                defer { colorIndex += 1 }
                let matches = module.pages.filter { results?.contains($0.0) ?? true }
                guard !matches.isEmpty else { continue }
                if !addedHeader {
                    addedHeader = true
                    let header = navigationLine(name, id: "category.\(index)", expanded: open) { [weak self] in
                        guard let self else { return }
                        self.searchField.text = ""
                        if open { self.collapsedSections.insert(name) } else { self.collapsedSections.remove(name) }
                        self.rebuildSidebar()
                    }
                    header.accessibilityTraits.insert(.header)
                }
                guard open else { continue }
                let expanded = !query.isEmpty || expandedModules.contains(module.id)
                let current = module.pages.contains { $0.0 == selected }
                let badge = SFDesignTokens.makeIconBadge(symbol: module.symbol, tint: colors[colorIndex], size: 26)
                navigationLine(module.title, id: "module.\(module.id)", badge: badge,
                               expanded: expanded, active: current && !expanded) { [weak self] in
                    guard let self else { return }
                    self.searchField.text = ""
                    self.collapsedSections.remove(name)
                    if expanded { self.expandedModules.remove(module.id) } else { self.expandedModules.insert(module.id) }
                    self.rebuildSidebar()
                }
                guard expanded else { continue }
                for (id, title, _) in matches {
                    navigationLine(title, id: "link.\(id.rawValue)", active: selected == id) { [weak self] in
                        self?.selectPage(id)
                    }
                }
            }
        }
        if sidebarStack.arrangedSubviews.isEmpty {
            sidebarStack.addArrangedSubview(label("没有匹配的设置", .body, color: .secondaryLabel))
        }
        for (_, modules) in SettingsModule.sections {
            for module in modules {
                if let item = module.pages.first(where: { $0.0 == selected }) {
                    heading.text = item.1
                    subtitle.text = module.title
                    return
                }
            }
        }
    }

    @discardableResult
    private func navigationLine(_ title: String, id: String, badge: UIView? = nil, expanded: Bool? = nil,
                                active: Bool = false, run: @escaping () -> Void) -> UIButton {
        let button = SFDesignTokens.button(type: .custom)
        button.accessibilityLabel = title
        button.accessibilityIdentifier = "settings.\(id)"
        let line = SettingsNavigationLine()
        line.alignment = .center
        line.spacing = 8
        let isHeader = expanded != nil && badge == nil
        if let badge { line.addArrangedSubview(badge) }
        if expanded == nil {
            line.isLayoutMarginsRelativeArrangement = true
            line.directionalLayoutMargins.leading = 34
            let dot = UIView()
            dot.layer.cornerRadius = 3
            dot.backgroundColor = active ? SFDesignTokens.brandAccent : .clear
            if active { dot.accessibilityIdentifier = "settings.activeDot" }
            dot.widthAnchor.constraint(equalToConstant: 6).isActive = true
            dot.heightAnchor.constraint(equalToConstant: 6).isActive = true
            line.addArrangedSubview(dot)
        }
        let text = label(title, isHeader ? .caption1 : .subheadline, weight: active ? .semibold : .regular,
                         color: isHeader ? .secondaryLabel : .label)
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        line.addArrangedSubview(text)
        if let expanded {
            let arrow = symbol("chevron.right")
            arrow.tintColor = .secondaryLabel
            arrow.transform = expanded ? CGAffineTransform(rotationAngle: .pi / 2) : .identity
            line.addArrangedSubview(arrow)
            button.accessibilityValue = expanded ? "已展开" : "已收起"
        }
        if active {
            button.isSelected = true
            button.accessibilityTraits.insert(.selected)
            let factor: CGFloat = expanded == nil ? 1 : 0.55
            button.backgroundColor = UIColor { traits in
                traits.userInterfaceStyle == .dark
                    ? UIColor(white: 1, alpha: 0.15 * factor)
                    : UIColor(red: 118/255, green: 118/255, blue: 128/255, alpha: 0.16 * factor)
            }
        }
        embed(line, in: button)
        button.addAction(UIAction { _ in run() }, for: .touchUpInside)
        sidebarStack.addArrangedSubview(button)
        return button
    }

    @objc private func syncInkSwitch() {
        state.hideDockInkColors = SFDockPreferences.hideInkColors()
        inkSwitch?.isOn = state.hideDockInkColors
    }

    private func refreshWheelScaleVisibility() {
        let brush = state.brushLayout == .quarterWheel
        let quick = state.quickToolsLayout == .wheel
        brushScaleCard.isHidden = !brush
        quickScaleCard.isHidden = !quick
        resetBoth.isHidden = !(brush && quick)
    }

    private func updatePreferenceCount() {
        let all = SFOnboardingStore.Preference.allCases
        let count = all.filter { SFOnboardingStore.shared[$0] }.count
        let title = "管理场景自动提示 · 已开启 \(count) / \(all.count)"
        var config = UIButton.Configuration.plain()
        config.title = title
        config.image = UIImage(systemName: prefsStack.isHidden ? "chevron.right" : "chevron.down")
        config.imagePlacement = .trailing
        config.imagePadding = 8
        config.contentInsets = .init(top: 14, leading: 16, bottom: 14, trailing: 16)
        prefsButton.configuration = config
        prefsButton.accessibilityLabel = title
    }

    override func accessibilityPerformEscape() -> Bool {
        dismiss(animated: true)
        return true
    }

    override var keyCommands: [UIKeyCommand]? {
        [SFGlassComponents.escapeKeyCommand(action: #selector(handleEscapeKey)),
         UIKeyCommand(input: UIKeyCommand.inputUpArrow, modifierFlags: [], action: #selector(changeCategory(_:))),
         UIKeyCommand(input: UIKeyCommand.inputDownArrow, modifierFlags: [], action: #selector(changeCategory(_:)))]
    }

    @objc private func handleEscapeKey() {
        dismiss(animated: true)
    }

    private func configureLaunchPage(_ page: UIStackView) {
        typealias Prefs = SFLaunchAnimationPreferences
        let defaults = launchDefaults
        func makeSwitch(_ id: String, _ title: String, _ value: Bool) -> UISwitch {
            let control = SettingsSwitch()
            control.accessibilityIdentifier = "settings.launch." + id
            control.accessibilityLabel = title
            control.onTintColor = SFDesignTokens.switchTint
            control.isOn = value
            return control
        }
        let enabled = makeSwitch("enabled", "启用启动动画", Prefs.isEnabled(defaults: defaults))
        let guides = makeSwitch("guides", "显示数学制图辅助线", Prefs.showGuides(defaults: defaults))
        let sound = makeSwitch("sound", "播放轻音效", Prefs.soundEnabled(defaults: defaults))
        let themes = LaunchThemePicker(frame: .zero)
        themes.accessibilityIdentifier = "settings.launch.theme"
        themes.select(Prefs.theme(defaults: defaults))
        themes.onSelect = { Prefs.setTheme($0, defaults: defaults) }

        guides.addAction(UIAction { [weak guides] _ in
            if let guides { Prefs.setShowGuides(guides.isOn, defaults: defaults) }
        }, for: .valueChanged)
        sound.addAction(UIAction { [weak sound] _ in
            if let sound { Prefs.setSoundEnabled(sound.isOn, defaults: defaults) }
        }, for: .valueChanged)

        let preview = SFDesignTokens.button()
        preview.accessibilityIdentifier = "settings.launch.preview"
        preview.setTitle("立即预览启动动画", for: .normal)
        preview.setTitleColor(SFDesignTokens.brandAccent, for: .normal)
        preview.titleLabel?.numberOfLines = 0
        preview.heightAnchor.constraint(greaterThanOrEqualToConstant: 52).isActive = true
        preview.addAction(UIAction { [weak self] _ in
            guard let window = self?.viewIfLoaded?.window else { return }
            SFLaunchSplashView.present(in: window, isPreview: true, defaults: defaults)
        }, for: .touchUpInside)

        let controls: [UIControl] = [themes, guides, sound, preview]
        func refresh(_ active: Bool) {
            for control in controls {
                control.isEnabled = active
                // Configured buttons already dim their titles when disabled.
                control.alpha = (active || control === themes) ? 1 : 0.5
            }
        }
        refresh(enabled.isOn)
        enabled.addAction(UIAction { [weak enabled] _ in
            guard let enabled else { return }
            Prefs.setEnabled(enabled.isOn, defaults: defaults)
            refresh(enabled.isOn)
        }, for: .valueChanged)

        page.addArrangedSubview(card([row("启用启动动画", icon: "sparkles", accessory: enabled)]))
        page.addArrangedSubview(card([
            vertical([padded(vertical([label("主题配色", .body), themes], gap: 6), inset: 12),
                      hairline(leading: 16), row("显示数学制图辅助线", icon: "ruler", accessory: guides)], gap: 0),
            row("播放轻音效", icon: "play.fill", accessory: sound)
        ]))
        page.addArrangedSubview(card([preview]))
        page.addArrangedSubview(label("若系统已开启『减弱动态效果』，启动时将自动切换为 250ms 柔和淡入淡出。",
                                      .footnote, color: .secondaryLabel))
    }

    private func selectIcon(_ option: SFAppIconOption) {
        let app = UIApplication.shared
        guard app.supportsAlternateIcons, app.alternateIconName != option.alternateIconName,
              iconGrid.isUserInteractionEnabled else { return }
        iconGrid.isUserInteractionEnabled = false
        app.setAlternateIconName(option.alternateIconName) { [weak self] error in
            DispatchQueue.main.async {
                guard let self else { return }
                self.iconGrid.isUserInteractionEnabled = true
                self.iconGrid.refresh()
                if let error {
                    let dialog = SFGlassDialog(title: "无法更换应用图标", message: error.localizedDescription, preferredStyle: .alert)
                    dialog.addAction(SFDialogAction(title: "好", style: .default))
                    self.present(dialog, animated: true)
                } else {
                    UIAccessibility.post(notification: .announcement, argument: "已选择" + option.displayName + "图标")
                }
            }
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        iconGrid.refresh()
        refreshModalPythonSummary()
        if modelGeneration == 0 { refreshModelStatus() }
    }

    private func refreshModelStatus() {
        modelGeneration &+= 1
        let generation = modelGeneration
        modelName.text = FormulaRecognitionService.shared.selectedModel.displayName
        modelStatus.text = "正在检查模型…"
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let service = FormulaRecognitionService.shared
            let installed = service.resolvedInstalledModel()
            let current = installed ?? service.selectedModel
            let store = service.store(for: current)
            var status = store.isDownloading ? "正在下载" : "未安装 · 使用 Apple Vision"
            if installed != nil {
                status = "已安装 · 本地推理"
                if let info = store.readMetadata() {
                    let bytes = info.onnxSizeBytes + (info.decoderSizeBytes ?? 0) + info.tokenizerSizeBytes
                    status += " · " + ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
                }
            }
            let summary = status
            DispatchQueue.main.async { [weak self] in
                guard let self, self.modelGeneration == generation else { return }
                self.modelName.text = current.displayName
                self.modelStatus.text = summary
                self.modelStatus.textColor = installed == nil ? .secondaryLabel : .label
            }
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        isVisible = true
        updateMemoryTimer()
    }

    @objc private func pauseMemory() {
        inBackground = true
        updateMemoryTimer()
    }

    @objc private func resumeMemory() {
        inBackground = false
        updateMemoryTimer()
    }

    private func updateMemoryTimer() {
        guard isVisible, !inBackground, selected == .performance, !detail.isHidden else {
            memoryTimer?.invalidate()
            memoryTimer = nil
            return
        }
        guard memoryTimer == nil else { return }
        memoryTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            self?.refreshMemory()
        }
        refreshMemory()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        isVisible = false
        updateMemoryTimer()
        // Keep editors alive when a picker temporarily covers the settings panel.
        if isBeingDismissed || isMovingFromParent || navigationController?.isBeingDismissed == true {
            for child in children {
                child.willMove(toParent: nil)
                child.viewIfLoaded?.removeFromSuperview()
                child.removeFromParent()
            }
        }
    }

    deinit {
        memoryTimer?.invalidate()
        NotificationCenter.default.removeObserver(self)
        if let paletteObserver { NotificationCenter.default.removeObserver(paletteObserver) }
        if let quickToolsObserver { NotificationCenter.default.removeObserver(quickToolsObserver) }
        if let modalPythonObserver { NotificationCenter.default.removeObserver(modalPythonObserver) }
    }

    private func configureWheelScaleCards() {
        let brushRow = makeWheelScaleRow(
            title: "左下画笔圆盘大小",
            baselineLabel: "基准 224 pt",
            getPercent: { SFBrushControlPreferences.wheelScalePercent() },
            setPercent: { SFBrushControlPreferences.setWheelScalePercent($0) },
            resetPercent: { SFBrushControlPreferences.resetWheelScale() }
        )
        let quickRow = makeWheelScaleRow(
            title: "右侧快捷圆盘大小",
            baselineLabel: "双圈 196 / 单圈 128 pt",
            getPercent: { SFQuickToolsPreferences.wheelScalePercent() },
            setPercent: { SFQuickToolsPreferences.setWheelScalePercent($0) },
            resetPercent: { SFQuickToolsPreferences.resetWheelScale() }
        )

        let resetAllBtn = SFDesignTokens.button()
        resetAllBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        resetAllBtn.configuration = SFDesignTokens.actionConfiguration("恢复两个圆盘默认大小", role: .secondary)
        resetAllBtn.accessibilityHint = "将左右两个圆盘同时恢复为 100%"
        resetAllBtn.addAction(UIAction { [weak self] _ in
            SFBrushControlPreferences.resetWheelScale()
            SFQuickToolsPreferences.resetWheelScale()
            self?.onQuickToolsChanged?()
            brushRow.refresh()
            quickRow.refresh()
        }, for: .touchUpInside)
        let resetWrap = padded(vertical([resetAllBtn], gap: 0), inset: 10)

        resetBoth = collapsible(resetWrap)
        brushScaleCard = collapsible(card([brushRow.view]))
        quickScaleCard = collapsible(card([vertical([quickRow.view, resetBoth], gap: 0)]))
        brushScaleCard.accessibilityIdentifier = "settings.wheelScaleCard"
        quickScaleCard.accessibilityIdentifier = "settings.wheelScaleCard"
        pages[.brush]?.addArrangedSubview(brushScaleCard)
        pages[.quick]?.addArrangedSubview(quickScaleCard)
        targets += [("左下画笔圆盘大小", brushScaleCard), ("右侧快捷圆盘大小", quickScaleCard),
                    ("恢复两个圆盘默认大小", resetBoth)]
        refreshWheelScaleVisibility()
    }

    private func makeWheelScaleRow(
        title: String,
        baselineLabel: String,
        getPercent: @escaping () -> Int,
        setPercent: @escaping (Int) -> Void,
        resetPercent: @escaping () -> Void
    ) -> (view: UIView, refresh: () -> Void) {
        let titleLabel = label(title, .body)
        let subLabel = label(baselineLabel, .caption1, color: .secondaryLabel)
        let valueLabel = label("\(getPercent())%", .subheadline, weight: .semibold, color: SFDesignTokens.brandText)
        valueLabel.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: .monospacedDigitSystemFont(ofSize: 15, weight: .semibold))
        valueLabel.textAlignment = .right
        valueLabel.setContentHuggingPriority(.required, for: .horizontal)

        let titleRow = UIStackView(arrangedSubviews: [vertical([titleLabel, subLabel], gap: 1), valueLabel])
        titleRow.alignment = .center
        titleRow.spacing = 8

        let minusBtn = SFDesignTokens.button()
        minusBtn.setImage(UIImage(systemName: "minus", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)), for: .normal)
        minusBtn.accessibilityLabel = "缩小\(title)"
        minusBtn.widthAnchor.constraint(equalToConstant: 44).isActive = true
        minusBtn.heightAnchor.constraint(equalToConstant: 44).isActive = true

        let slider = UISlider()
        slider.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        slider.minimumValue = Float(SFBrushControlPreferences.minScalePercent)
        slider.maximumValue = Float(SFBrushControlPreferences.maxScalePercent)
        slider.value = Float(getPercent())
        slider.tintColor = SFDesignTokens.brandAccent
        slider.accessibilityLabel = "\(title)百分比"
        slider.setContentHuggingPriority(.defaultLow, for: .horizontal)
        slider.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let plusBtn = SFDesignTokens.button()
        plusBtn.setImage(UIImage(systemName: "plus", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)), for: .normal)
        plusBtn.accessibilityLabel = "放大\(title)"
        plusBtn.widthAnchor.constraint(equalToConstant: 44).isActive = true
        plusBtn.heightAnchor.constraint(equalToConstant: 44).isActive = true

        let resetBtn = SFDesignTokens.button()
        resetBtn.setImage(UIImage(systemName: "arrow.counterclockwise", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)), for: .normal)
        resetBtn.tintColor = .secondaryLabel
        resetBtn.accessibilityLabel = "重置\(title)为 100%"
        resetBtn.widthAnchor.constraint(equalToConstant: 44).isActive = true
        resetBtn.heightAnchor.constraint(equalToConstant: 44).isActive = true

        let applyUI: (Int) -> Void = { [weak slider, weak minusBtn, weak plusBtn, weak resetBtn, weak valueLabel] pct in
            guard let slider, let minusBtn, let plusBtn, let resetBtn, let valueLabel else { return }
            let snapped = SFBrushControlPreferences.sanitizeScalePercent(pct)
            slider.value = Float(snapped)
            valueLabel.text = "\(snapped)%"
            slider.accessibilityValue = "\(snapped)%"
            minusBtn.isEnabled = snapped > SFBrushControlPreferences.minScalePercent
            plusBtn.isEnabled = snapped < SFBrushControlPreferences.maxScalePercent
            resetBtn.isEnabled = snapped != SFBrushControlPreferences.defaultScalePercent
        }
        applyUI(getPercent())

        slider.addAction(UIAction { [weak slider] _ in
            guard let slider else { return }
            let snapped = SFBrushControlPreferences.sanitizeScalePercent(Int(slider.value.rounded()))
            applyUI(snapped)
            setPercent(snapped)
        }, for: .valueChanged)
        minusBtn.addAction(UIAction { _ in
            let next = SFBrushControlPreferences.sanitizeScalePercent(getPercent() - SFBrushControlPreferences.scaleStepPercent)
            applyUI(next)
            setPercent(next)
        }, for: .touchUpInside)
        plusBtn.addAction(UIAction { _ in
            let next = SFBrushControlPreferences.sanitizeScalePercent(getPercent() + SFBrushControlPreferences.scaleStepPercent)
            applyUI(next)
            setPercent(next)
        }, for: .touchUpInside)
        resetBtn.addAction(UIAction { _ in
            resetPercent()
            applyUI(getPercent())
        }, for: .touchUpInside)

        let controlRow = UIStackView(arrangedSubviews: [minusBtn, slider, plusBtn, resetBtn])
        controlRow.alignment = .center
        controlRow.spacing = 6

        let stack = vertical([titleRow, controlRow], gap: 8)
        let wrap = padded(stack, inset: 10)
        return (wrap, { applyUI(getPercent()) })
    }

    private func refreshQuickToolsSummary(layout: SFQuickToolsLayout = SFQuickToolsPreferences.layout()) {
        state.quickToolsLayout = layout
        refreshWheelScaleVisibility()
        quickToolsValueLabel.font = .preferredFont(forTextStyle: .subheadline)
        quickToolsValueLabel.adjustsFontForContentSizeCategory = true
        quickToolsValueLabel.textColor = .secondaryLabel
        quickToolsValueLabel.text = layout.displayName
    }

    private func refreshModalPythonSummary() {
        let configured = SFModalPythonConfig.shared.isConfigured
        modalPythonValueLabel.font = .preferredFont(forTextStyle: .subheadline)
        modalPythonValueLabel.adjustsFontForContentSizeCategory = true
        modalPythonValueLabel.text = configured ? "已配置" : "未配置"
        modalPythonValueLabel.textColor = configured ? .label : .secondaryLabel
    }

    private func refreshPaletteDots() {
        paletteDotsStack.arrangedSubviews.forEach {
            paletteDotsStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        let colors = SFInkPaletteStore.loadColors()
        for argb in colors {
            let dot = UIView()
            dot.backgroundColor = SFInkPaletteStore.color(from: argb)
            dot.layer.cornerRadius = 10
            dot.layer.borderWidth = 0.5
            SFDesignTokens.setBorder(dot, color: UIColor.label.withAlphaComponent(0.18), width: dot.layer.borderWidth)
            dot.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                dot.widthAnchor.constraint(equalToConstant: 20),
                dot.heightAnchor.constraint(equalToConstant: 20)
            ])
            paletteDotsStack.addArrangedSubview(dot)
        }
        paletteDotsStack.isAccessibilityElement = true
        paletteDotsStack.accessibilityLabel = "当前色板"
        paletteDotsStack.accessibilityValue = colors.map { String(format: "#%06X", $0 & 0xFFFFFF) }.joined(separator: "，")
    }

    private func refreshMemory() {
        memoryLabel.text = String(format: "内存占用 %.0f MB", MemoryBudgetCoordinator.currentFootprintMB())
        sessionStatus.text = FormulaRecognitionService.shared.isModelResident ? "推理会话已加载" : "推理会话未加载"
    }

    @objc func closeSettingsModal() {
        dismiss(animated: true)
    }

    private func style(_ label: UILabel, _ font: UIFont.TextStyle, weight: UIFont.Weight = .regular,
                       color: UIColor = .label) {
        let size = UIFont.preferredFont(forTextStyle: font, compatibleWith: UITraitCollection(preferredContentSizeCategory: .large)).pointSize
        label.font = UIFontMetrics(forTextStyle: font).scaledFont(for: .systemFont(ofSize: size, weight: weight))
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 0
        label.textColor = color
    }

    private func label(_ text: String, _ font: UIFont.TextStyle, weight: UIFont.Weight = .regular,
                       color: UIColor = .label) -> UILabel {
        let result = UILabel()
        result.text = text
        style(result, font, weight: weight, color: color)
        return result
    }

    private func vertical(_ items: [UIView], gap: CGFloat) -> UIStackView {
        let stack = UIStackView(arrangedSubviews: items)
        stack.axis = .vertical
        stack.spacing = gap
        return stack
    }

    private func padded(_ stack: UIStackView, inset: CGFloat) -> UIStackView {
        stack.isLayoutMarginsRelativeArrangement = true
        stack.directionalLayoutMargins = .init(top: inset, leading: 16, bottom: inset, trailing: 16)
        return stack
    }

    private func symbol(_ name: String) -> UIImageView {
        let image = UIImageView(image: UIImage(systemName: name, withConfiguration: SFDesignTokens.actionSymbolConfiguration))
        image.contentMode = .scaleAspectFit
        image.tintColor = .label
        image.widthAnchor.constraint(equalToConstant: 22).isActive = true
        return image
    }

    private func section(_ text: String, icon: String) -> UIView {
        let heading = label(text, .subheadline, weight: .semibold)
        heading.accessibilityTraits = .header
        let row = UIStackView(arrangedSubviews: [symbol(icon), heading])
        row.alignment = .center
        row.spacing = 12
        return padded(row, inset: 0)
    }

    private func summary(_ title: String, _ value: UIView) -> UIView {
        let key = label(title, .body)
        key.setContentHuggingPriority(.defaultLow, for: .horizontal)
        if let text = value as? UILabel {
            text.numberOfLines = 0
            text.textAlignment = .right
            text.adjustsFontForContentSizeCategory = true
            text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        let line = SFAdaptiveActionStack(arrangedSubviews: [key, value])
        line.minimumHorizontalWidth = 260
        line.alignment = .center
        line.spacing = 12
        line.heightAnchor.constraint(greaterThanOrEqualToConstant: 52).isActive = true
        return padded(line, inset: 10)
    }

    private func card(_ rows: [UIView], separator: CGFloat = 50) -> UIView {
        SFGlassComponents.card(rows, separatorLeading: separator, displayScale: traitCollection.displayScale)
    }

    private func row(_ text: String, icon: String, accessory: UIView) -> UIStackView {
        let title = label(text, .body)
        title.isAccessibilityElement = false
        title.setContentHuggingPriority(UILayoutPriority(249), for: .horizontal)
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        accessory.setContentCompressionResistancePriority(.required, for: .horizontal)
        accessory.setContentHuggingPriority(.required, for: .horizontal)
        let stack = UIStackView(arrangedSubviews: [symbol(icon), title, accessory])
        stack.spacing = 12
        stack.alignment = .center
        stack.heightAnchor.constraint(greaterThanOrEqualToConstant: 52).isActive = true
        return padded(stack, inset: 10)
    }

    private func toggle(_ text: String, icon: String, subtitle: String? = nil, value: Bool, hint: String, tracksDockColors: Bool = false,
                        changed: @escaping (Bool) -> Void) -> UIView {
        let control = SettingsSwitch()
        control.isOn = value
        control.onTintColor = SFDesignTokens.switchTint
        control.accessibilityLabel = text
        control.accessibilityHint = hint
        control.addAction(UIAction { [weak control] _ in
            if let control { changed(control.isOn) }
        }, for: .valueChanged)
        if tracksDockColors { inkSwitch = control }
        let target: UIView
        if let subtitle, !subtitle.isEmpty {
            target = SFGlassComponents.row(text, icon: icon, subtitle: subtitle, accessory: control)
        } else {
            target = row(text, icon: icon, accessory: control)
        }
        targets.append((text, target))
        return target
    }

    private func navigation(_ text: String, icon: String, _ open: (() -> Void)?) -> UIButton {
        inlineNavigation(text, icon: icon) { [weak self] in self?.dismiss(animated: true, completion: open) }
    }

    private func inlineNavigation(_ text: String, icon: String, subtitle: String? = nil, _ open: @escaping () -> Void) -> UIButton {
        let button = SFDesignTokens.button(type: .custom)
        button.configuration = .plain()
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 52).isActive = true
        button.accessibilityLabel = text
        button.accessibilityHint = subtitle
        let arrow = UIImageView(image: UIImage(systemName: "chevron.right", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)))
        arrow.tintColor = .tertiaryLabel
        let content: UIView = subtitle.map { SFGlassComponents.row(text, icon: icon, subtitle: $0, accessory: arrow) }
            ?? row(text, icon: icon, accessory: arrow)
        targets.append((text, button))
        content.isUserInteractionEnabled = false
        content.translatesAutoresizingMaskIntoConstraints = false
        button.addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: button.topAnchor),
            content.bottomAnchor.constraint(equalTo: button.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: button.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: button.trailingAnchor)
        ])
        button.configurationUpdateHandler = { button in content.alpha = button.isHighlighted ? 0.5 : 1 }
        button.addAction(UIAction { _ in open() }, for: .touchUpInside)
        return button
    }

    private func hairline(leading: CGFloat) -> UIView {
        let inset = UIView()
        let line = UIView()
        line.translatesAutoresizingMaskIntoConstraints = false
        line.backgroundColor = .separator
        inset.addSubview(line)
        NSLayoutConstraint.activate([
            line.leadingAnchor.constraint(equalTo: inset.leadingAnchor, constant: leading),
            line.trailingAnchor.constraint(equalTo: inset.trailingAnchor, constant: -16),
            line.topAnchor.constraint(equalTo: inset.topAnchor),
            line.bottomAnchor.constraint(equalTo: inset.bottomAnchor),
            line.heightAnchor.constraint(equalToConstant: 1 / max(1, traitCollection.displayScale))
        ])
        return inset
    }

    private func action(_ text: String, icon: String? = nil, run: @escaping () -> Void) -> UIButton {
        var config = UIButton.Configuration.gray()
        config.cornerStyle = .capsule
        config.baseForegroundColor = .label
        config.title = text
        config.buttonSize = .small
        config.titleLineBreakMode = .byWordWrapping
        config.image = icon.flatMap { UIImage(systemName: $0) }
        config.imagePadding = 5
        let button = SFDesignTokens.button(configuration: config, primaryAction: UIAction { _ in run() })
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        return button
    }
}

/// Compact live thumbnail preview of the 4-group capsule floating glass bar inside App Settings.
private final class BrushBarSettingsThumbnailView: UIView {
    var showQuick: Bool = true { didSet { setNeedsDisplay() } }
    var showPinSettings: Bool = true { didSet { setNeedsDisplay() } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let barH: CGFloat = 30
        let totalGroups = 2 + (showQuick ? 1 : 0) + (showPinSettings ? 1 : 0)
        let barW = min(rect.width - 12, CGFloat(totalGroups) * 58 + 20)
        let barRect = CGRect(x: (rect.width - barW) * 0.5, y: (rect.height - barH) * 0.5, width: barW, height: barH)
        let pill = UIBezierPath(roundedRect: barRect, cornerRadius: barH * 0.5)
        ctx.setFillColor(UIColor.tertiarySystemBackground.resolvedColor(with: traitCollection).withAlphaComponent(0.9).cgColor)
        ctx.addPath(pill.cgPath)
        ctx.fillPath()
        ctx.setStrokeColor(UIColor.separator.resolvedColor(with: traitCollection).cgColor)
        ctx.setLineWidth(0.75)
        ctx.addPath(pill.cgPath)
        ctx.strokePath()

        var x = barRect.minX + 12
        let midY = barRect.midY
        // Group A dots
        let dots: [UIColor] = [.label, SFDesignTokens.brandAccent, .systemRed, .systemGreen]
        for c in dots {
            ctx.setFillColor(c.cgColor)
            ctx.fillEllipse(in: CGRect(x: x, y: midY - 4, width: 8, height: 8))
            x += 11
        }
        func drawSep() {
            x += 4
            ctx.setFillColor(UIColor.separator.resolvedColor(with: traitCollection).cgColor)
            ctx.fill(CGRect(x: x, y: midY - 8, width: 0.75, height: 16))
            x += 8
        }
        drawSep()
        // Group B tapered lines
        for i in 0..<4 {
            let lw = CGFloat(1.2 + Double(i) * 0.9)
            ctx.setStrokeColor((i <= 1 ? SFDesignTokens.brandAccent : UIColor.tertiaryLabel).cgColor)
            ctx.setLineWidth(lw)
            ctx.setLineCap(.round)
            ctx.move(to: CGPoint(x: x, y: midY))
            ctx.addLine(to: CGPoint(x: x + 8, y: midY))
            ctx.strokePath()
            x += 12
        }
        if showQuick {
            drawSep()
            for _ in 0..<4 {
                ctx.setStrokeColor(UIColor.secondaryLabel.cgColor)
                ctx.setLineWidth(1)
                ctx.strokeEllipse(in: CGRect(x: x, y: midY - 5, width: 10, height: 10))
                x += 13
            }
        }
        if showPinSettings {
            drawSep()
            for _ in 0..<2 {
                ctx.setFillColor(UIColor.secondaryLabel.withAlphaComponent(0.55).cgColor)
                ctx.fillEllipse(in: CGRect(x: x, y: midY - 4, width: 8, height: 8))
                x += 12
            }
        }
    }
}

/// Shared 4-slot quick action configurator (`画笔快捷动作`) used by both wheel and floating bar.
final class BrushQuickSlotsSettingsViewController: UIViewController {
    var onChanged: (() -> Void)?
    private let listStack = UIStackView()
    private let previewStack = UIStackView()

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "画笔快捷动作"
        SFDesignTokens.styleForm(view)

        let heading = SFDesignTokens.sectionLabel("画笔快捷动作")
        let desc = UILabel()
        desc.text = "圆盘内圈（从右下向左上 12°→78°）与悬浮玻璃栏共用以下四个动作。选择已被占用的动作将自动互换槽位。"
        desc.font = .preferredFont(forTextStyle: .footnote)
        desc.adjustsFontForContentSizeCategory = true
        desc.textColor = .secondaryLabel
        desc.numberOfLines = 0

        previewStack.axis = .horizontal
        previewStack.alignment = .center
        previewStack.distribution = .equalCentering
        previewStack.isLayoutMarginsRelativeArrangement = true
        previewStack.directionalLayoutMargins = .init(top: 12, leading: 20, bottom: 12, trailing: 20)
        SFDesignTokens.styleContentSurface(previewStack)

        listStack.axis = .vertical
        listStack.spacing = 8

        let resetBtn = SFDesignTokens.button()
        var rcfg = UIButton.Configuration.gray()
        rcfg.title = "恢复默认排列"
        rcfg.image = UIImage(systemName: "arrow.counterclockwise")
        rcfg.imagePadding = 6
        rcfg.cornerStyle = .capsule
        rcfg.baseForegroundColor = .label
        resetBtn.configuration = rcfg
        resetBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        resetBtn.addAction(UIAction { [weak self] _ in
            SFBrushControlPreferences.resetQuickSlots()
            self?.reloadSlots()
            self?.onChanged?()
        }, for: .touchUpInside)

        let root = UIStackView(arrangedSubviews: [heading, desc, previewStack, listStack, resetBtn])
        root.axis = .vertical
        root.spacing = 14
        root.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(root)
        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 16),
            root.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            root.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            root.bottomAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16)
        ])
        reloadSlots()
    }

    private func reloadSlots() {
        let slots = SFBrushControlPreferences.quickSlots()
        previewStack.arrangedSubviews.forEach { previewStack.removeArrangedSubview($0); $0.removeFromSuperview() }
        listStack.arrangedSubviews.forEach { listStack.removeArrangedSubview($0); $0.removeFromSuperview() }

        for action in slots {
            let circle = UIView()
            circle.layer.cornerRadius = 18
            circle.layer.borderWidth = 1.2
            SFDesignTokens.setBorder(circle, color: SFDesignTokens.brandAccent, width: circle.layer.borderWidth)
            circle.translatesAutoresizingMaskIntoConstraints = false
            circle.widthAnchor.constraint(equalToConstant: 36).isActive = true
            circle.heightAnchor.constraint(equalToConstant: 36).isActive = true
            let icon = UIImageView(image: UIImage(systemName: action.sfSymbolName, withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold)))
            icon.tintColor = SFDesignTokens.brandAccent
            icon.translatesAutoresizingMaskIntoConstraints = false
            circle.addSubview(icon)
            NSLayoutConstraint.activate([
                icon.centerXAnchor.constraint(equalTo: circle.centerXAnchor),
                icon.centerYAnchor.constraint(equalTo: circle.centerYAnchor)
            ])
            previewStack.addArrangedSubview(circle)
        }

        let angleLabels = ["槽位 1 · 12°", "槽位 2 · 34°", "槽位 3 · 56°", "槽位 4 · 78°"]
        for i in 0..<4 {
            let current = slots[i]
            let rowBox = UIStackView()
            rowBox.alignment = .center
            rowBox.spacing = 12
            rowBox.isLayoutMarginsRelativeArrangement = true
            rowBox.directionalLayoutMargins = .init(top: 8, leading: 14, bottom: 8, trailing: 10)
            SFDesignTokens.styleContentSurface(rowBox)
            rowBox.heightAnchor.constraint(greaterThanOrEqualToConstant: 50).isActive = true

            let badge = SFDesignTokens.makeIconBadge(symbol: current.sfSymbolName, tint: SFDesignTokens.brandAccent, size: 32)
            let slotTitle = UILabel()
            slotTitle.text = angleLabels[i]
            slotTitle.font = .preferredFont(forTextStyle: .subheadline)
            slotTitle.adjustsFontForContentSizeCategory = true
            slotTitle.textColor = .secondaryLabel

            let picker = SFDesignTokens.button()
            var pcfg = UIButton.Configuration.tinted()
            pcfg.title = current.displayName
            pcfg.image = UIImage(systemName: "chevron.down")
            pcfg.imagePlacement = .trailing
            pcfg.imagePadding = 6
            pcfg.cornerStyle = .capsule
            pcfg.baseForegroundColor = SFDesignTokens.brandText
            pcfg.baseBackgroundColor = SFDesignTokens.selectionFill
            picker.configuration = pcfg
            picker.showsMenuAsPrimaryAction = true
            picker.menu = UIMenu(title: angleLabels[i], children: SFBrushQuickAction.allCases.map { candidate in
                UIAction(
                    title: candidate.displayName,
                    image: UIImage(systemName: candidate.sfSymbolName),
                    state: candidate == current ? .on : .off
                ) { [weak self] _ in
                    SFBrushControlPreferences.setQuickSlot(i, to: candidate)
                    self?.reloadSlots()
                    self?.onChanged?()
                }
            })

            rowBox.addArrangedSubview(badge)
            rowBox.addArrangedSubview(slotTitle)
            rowBox.addArrangedSubview(UIView())
            rowBox.addArrangedSubview(picker)
            listStack.addArrangedSubview(rowBox)
        }
    }
}

// Keep all four titles readable in narrow split-screen windows.
private final class LaunchThemePicker: UIControl {
    var onSelect: ((SFLaunchAnimationTheme) -> Void)?
    private var options: [UIButton] = []

    override var isEnabled: Bool {
        didSet { options.forEach { $0.isEnabled = isEnabled } }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        let stack = UIStackView()
        stack.axis = .vertical
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor), stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])
        for theme in SFLaunchAnimationTheme.allCases {
            let button = SFDesignTokens.button(configuration: .plain())
            button.accessibilityIdentifier = "settings.launch.theme." + theme.rawValue
            button.titleLabel?.adjustsFontForContentSizeCategory = true
            button.titleLabel?.numberOfLines = 0
            button.contentHorizontalAlignment = .leading
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            button.addAction(UIAction { [weak self] _ in
                guard let self, self.isEnabled else { return }
                self.select(theme)
                self.onSelect?(theme)
            }, for: .touchUpInside)
            options.append(button)
            stack.addArrangedSubview(button)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func select(_ theme: SFLaunchAnimationTheme) {
        for (option, button) in zip(SFLaunchAnimationTheme.allCases, options) {
            updateConfiguration(of: button, theme: option, selected: option == theme)
        }
    }

    private func updateConfiguration(of button: UIButton, theme: SFLaunchAnimationTheme, selected: Bool) {
        var config = UIButton.Configuration.plain()
        config.title = theme.title
        config.baseForegroundColor = .label
        config.cornerStyle = .fixed
        config.background.cornerRadius = 10
        config.background.backgroundColor = selected ? UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(white: 1, alpha: 0.14)
                : UIColor(red: 118/255, green: 118/255, blue: 128/255, alpha: 0.14)
        } : .clear
        config.image = UIImage(systemName: selected ? "checkmark.circle.fill" : "circle")
        config.imageColorTransformer = UIConfigurationColorTransformer { _ in
            selected ? SFDesignTokens.brandAccent : .tertiaryLabel
        }
        config.imagePadding = 10
        config.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 10, bottom: 10, trailing: 10)
        config.titleLineBreakMode = .byWordWrapping
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var result = attributes
            let font = UIFont.systemFont(ofSize: 17, weight: selected ? .semibold : .regular)
            result.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: font)
            return result
        }
        button.configuration = config
        button.accessibilityTraits = selected ? [.button, .selected] : [.button]
    }
}
