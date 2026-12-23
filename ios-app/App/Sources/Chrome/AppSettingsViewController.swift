import UIKit
import SFUIKitDesign
import SFOCRFeature

/// Unified pure-UIKit App Settings center consolidating workspace wheels, Pencil input,
/// paper settings, formula OCR model management, AI tutor, WebDAV sync, collaboration,
/// and real-device performance/memory diagnostics.
final class AppSettingsViewController: UIViewController {
    struct State {
        var brushWheelPinned: Bool
        var quickWheelPinned: Bool
        var quickWheelLabels: Bool
        var pencilOnlyMode: Bool
        var showPerfHUD: Bool
    }

    var state: State
    var isEmbedded = false

    var onBrushWheelPinnedChanged: ((Bool) -> Void)?
    var onQuickWheelPinnedChanged: ((Bool) -> Void)?
    var onQuickWheelLabelsChanged: ((Bool) -> Void)?
    var onPencilOnlyChanged: ((Bool) -> Void)?
    var onPerfHUDChanged: ((Bool) -> Void)?

    var onOpenPaperSettings: (() -> Void)?
    var onRenameNotebook: (() -> Void)?
    var onOpenFormulaModels: (() -> Void)?
    var onOpenAITutor: (() -> Void)?
    var onOpenWebDav: (() -> Void)?
    var onOpenCollab: (() -> Void)?
    var onReleaseModelMemory: (() -> Void)?

    private let memoryLabel = UILabel()
    private let columns = UIStackView()

    init(state: State) {
        self.state = state
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "应用设置"
        view.backgroundColor = .systemGroupedBackground

        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        let left = UIStackView()
        let right = UIStackView()
        [left, right].forEach { $0.axis = .vertical; $0.spacing = 12 }
        columns.axis = .vertical
        columns.alignment = .fill
        columns.spacing = 20
        columns.distribution = .fillEqually
        columns.translatesAutoresizingMaskIntoConstraints = false
        columns.addArrangedSubview(left)
        columns.addArrangedSubview(right)
        scroll.addSubview(columns)
        view.addSubview(scroll)

        // 1. Workspace & Wheels
        left.addArrangedSubview(makeSectionHeader("界面与转盘"))
        left.addArrangedSubview(makeCardGroup([
            makeToggleRow(
                title: "左下角画笔圆盘常驻展开",
                subtitle: "固定四分之一圆盘，随时调节颜色与笔粗",
                isOn: state.brushWheelPinned
            ) { [weak self] on in
                self?.state.brushWheelPinned = on
                self?.onBrushWheelPinnedChanged?(on)
            },
            makeToggleRow(
                title: "右侧快捷转盘常驻展开",
                subtitle: "固定右缘半圆转盘（关闭时收起为小耳朵）",
                isOn: state.quickWheelPinned
            ) { [weak self] on in
                self?.state.quickWheelPinned = on
                self?.onQuickWheelPinnedChanged?(on)
            },
            makeToggleRow(
                title: "快捷转盘显示文字标签",
                subtitle: "关闭后仅显示精简图标",
                isOn: state.quickWheelLabels
            ) { [weak self] on in
                self?.state.quickWheelLabels = on
                self?.onQuickWheelLabelsChanged?(on)
            }
        ]))

        // 2. Writing & Input
        left.addArrangedSubview(makeSectionHeader("书写与输入"))
        left.addArrangedSubview(makeCardGroup([
            makeToggleRow(
                title: "仅 Apple Pencil 书写",
                subtitle: "开启后手指仅用于平移与双指缩放（重启保留）",
                isOn: state.pencilOnlyMode
            ) { [weak self] on in
                self?.state.pencilOnlyMode = on
                self?.onPencilOnlyChanged?(on)
            }
        ]))

        // 3. Notebook & Paper
        right.addArrangedSubview(makeSectionHeader("纸张与当前笔记"))
        right.addArrangedSubview(makeCardGroup([
            makeNavRow(icon: "doc.richtext", tint: SFDesignTokens.accentBlue, title: "纸张与底纸设置", subtitle: "底纸样式、主题色、密度与画布模式") { [weak self] in
                self?.navigateAndRun { self?.onOpenPaperSettings?() }
            },
            makeNavRow(icon: "square.and.pencil", tint: .label, title: "重命名当前笔记", subtitle: "修改标题与学科标签") { [weak self] in
                self?.navigateAndRun { self?.onRenameNotebook?() }
            }
        ]))

        // 4. Formula OCR & AI
        right.addArrangedSubview(makeSectionHeader("公式识别与 AI"))
        let activeModel = FormulaRecognitionService.shared.resolvedInstalledModel()?.displayName
            ?? "未安装（当前降级 Apple Vision）"
        right.addArrangedSubview(makeCardGroup([
            makeNavRow(icon: "cpu", tint: SFDesignTokens.accentIndigo, title: "公式识别模型管理", subtitle: "当前：\(activeModel)") { [weak self] in
                self?.navigateAndRun { self?.onOpenFormulaModels?() }
            },
            makeNavRow(icon: "sparkles", tint: SFDesignTokens.accentBlue, title: "AI 数学助教与服务配置", subtitle: "API 服务商、端点、模型与密钥设置") { [weak self] in
                self?.navigateAndRun { self?.onOpenAITutor?() }
            }
        ]))

        // 5. Sync & Collaboration
        right.addArrangedSubview(makeSectionHeader("同步与协作"))
        right.addArrangedSubview(makeCardGroup([
            makeNavRow(icon: "icloud", tint: .systemCyan, title: "WebDAV 云同步设置", subtitle: "配置远端地址、账号与备份策略") { [weak self] in
                self?.navigateAndRun { self?.onOpenWebDav?() }
            },
            makeNavRow(icon: "person.2", tint: .systemTeal, title: "局域网协作房间", subtitle: "本机 TCP 8787 开房 / 加入房间") { [weak self] in
                self?.navigateAndRun { self?.onOpenCollab?() }
            }
        ]))

        // 6. Developer & Memory Diagnostics
        left.addArrangedSubview(makeSectionHeader("性能、内存与开发者调试"))
        let hudRow = makeToggleRow(
            title: "性能与内存 HUD",
            subtitle: "悬浮显示 FPS、Metal 瓦片数、物理内存、ONNX 与 WAL",
            isOn: state.showPerfHUD
        ) { [weak self] on in
            self?.state.showPerfHUD = on
            self?.onPerfHUDChanged?(on)
        }
        let releaseRow = makeNavRow(
            icon: "arrow.counterclockwise",
            tint: SFDesignTokens.accentAmber,
            title: "释放公式推理会话内存",
            subtitle: "立即卸载驻留的 ONNX 会话（下次识别自动重连）"
        ) { [weak self] in
            self?.onReleaseModelMemory?()
            self?.refreshMemoryStatus()
        }
        memoryLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        memoryLabel.textColor = .secondaryLabel
        memoryLabel.numberOfLines = 0
        let memContainer = UIView()
        memoryLabel.translatesAutoresizingMaskIntoConstraints = false
        memContainer.addSubview(memoryLabel)
        NSLayoutConstraint.activate([
            memoryLabel.topAnchor.constraint(equalTo: memContainer.topAnchor, constant: 10),
            memoryLabel.bottomAnchor.constraint(equalTo: memContainer.bottomAnchor, constant: -10),
            memoryLabel.leadingAnchor.constraint(equalTo: memContainer.leadingAnchor, constant: 14),
            memoryLabel.trailingAnchor.constraint(equalTo: memContainer.trailingAnchor, constant: -14)
        ])
        left.addArrangedSubview(makeCardGroup([hudRow, releaseRow, memContainer]))

        // Footer version info
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        let footer = UILabel()
        footer.text = "SampiFolio iPadOS v\(version) (\(build))\n纯 UIKit + Metal 3 + Rust 引擎 · 模型按需下载不打入安装包"
        footer.font = .preferredFont(forTextStyle: .footnote)
        footer.adjustsFontForContentSizeCategory = true
        footer.textColor = .tertiaryLabel
        footer.textAlignment = .center
        footer.numberOfLines = 0
        right.addArrangedSubview(footer)

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            columns.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 16),
            columns.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -28),
            columns.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 16),
            columns.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -16),
            columns.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -32)
        ])

        refreshMemoryStatus()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let wide = view.bounds.width >= 700 && !traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        let axis: NSLayoutConstraint.Axis = wide ? .horizontal : .vertical
        if columns.axis != axis { columns.axis = axis }
        columns.distribution = wide ? .fillEqually : .fill
        columns.alignment = wide ? .top : .fill
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refreshMemoryStatus()
    }

    private func refreshMemoryStatus() {
        let mb = MemoryBudgetCoordinator.currentFootprintMB()
        let onnx = FormulaRecognitionService.shared.isModelResident ? "驻留中" : "空闲（已卸载）"
        memoryLabel.text = String(format: "当前物理内存：%.0f MB  ·  ONNX 会话：%@", mb, onnx)
    }

    private func navigateAndRun(_ block: @escaping () -> Void) {
        if isEmbedded {
            block()
        } else {
            dismiss(animated: true) { block() }
        }
    }

    private func makeSectionHeader(_ text: String) -> UILabel {
        let l = UILabel()
        l.text = text
        l.font = .preferredFont(forTextStyle: .subheadline)
        l.adjustsFontForContentSizeCategory = true
        l.textColor = .secondaryLabel
        return l
    }

    private func makeCardGroup(_ rows: [UIView]) -> UIStackView {
        let card = UIStackView()
        card.axis = .vertical
        card.backgroundColor = SFDesignTokens.surfaceElevated
        card.layer.cornerRadius = SFDesignTokens.cornerCard
        card.layer.cornerCurve = .continuous
        card.layer.borderWidth = 0.6
        card.layer.borderColor = SFDesignTokens.hairlineBorder.cgColor
        card.clipsToBounds = true
        for (idx, row) in rows.enumerated() {
            if idx > 0 {
                let sep = UIView()
                sep.backgroundColor = UIColor.separator.withAlphaComponent(0.35)
                sep.heightAnchor.constraint(equalToConstant: 0.5).isActive = true
                card.addArrangedSubview(sep)
            }
            card.addArrangedSubview(row)
        }
        return card
    }

    private func makeToggleRow(title: String, subtitle: String, isOn: Bool, onChange: @escaping (Bool) -> Void) -> UIView {
        let container = UIView()
        let textStack = UIStackView()
        textStack.axis = .vertical
        textStack.spacing = 2
        let t = UILabel()
        t.text = title
        t.font = .preferredFont(forTextStyle: .body)
        t.adjustsFontForContentSizeCategory = true
        t.numberOfLines = 0
        let s = UILabel()
        s.text = subtitle
        s.font = .preferredFont(forTextStyle: .footnote)
        s.adjustsFontForContentSizeCategory = true
        s.textColor = .secondaryLabel
        s.numberOfLines = 0
        textStack.addArrangedSubview(t)
        textStack.addArrangedSubview(s)

        let sw = UISwitch()
        sw.isOn = isOn
        sw.accessibilityLabel = title
        sw.addAction(UIAction { _ in onChange(sw.isOn) }, for: .valueChanged)
        sw.setContentHuggingPriority(.required, for: .horizontal)

        let row = UIStackView(arrangedSubviews: [textStack, sw])
        row.alignment = .center
        row.spacing = 12
        row.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: container.topAnchor, constant: 12),
            row.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -12),
            row.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 14),
            row.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -14)
        ])
        return container
    }

    private func makeNavRow(icon: String, tint: UIColor, title: String, subtitle: String, action: @escaping () -> Void) -> UIButton {
        let btn = UIButton(type: .system)
        btn.heightAnchor.constraint(greaterThanOrEqualToConstant: 56).isActive = true
        btn.accessibilityLabel = title
        btn.accessibilityHint = subtitle

        let badge = SFDesignTokens.makeIconBadge(symbol: icon, tint: tint, size: 32)
        badge.isUserInteractionEnabled = false

        let textStack = UIStackView()
        textStack.axis = .vertical
        textStack.spacing = 2
        textStack.isUserInteractionEnabled = false
        let t = UILabel()
        t.text = title
        t.font = .preferredFont(forTextStyle: .body)
        t.adjustsFontForContentSizeCategory = true
        t.textColor = .label
        t.numberOfLines = 0
        let s = UILabel()
        s.text = subtitle
        s.font = .preferredFont(forTextStyle: .footnote)
        s.adjustsFontForContentSizeCategory = true
        s.textColor = .secondaryLabel
        s.numberOfLines = 0
        textStack.addArrangedSubview(t)
        textStack.addArrangedSubview(s)

        let chevron = UIImageView(image: UIImage(systemName: "chevron.right", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)))
        chevron.tintColor = .tertiaryLabel
        chevron.isUserInteractionEnabled = false

        let row = UIStackView(arrangedSubviews: [badge, textStack, UIView(), chevron])
        row.alignment = .center
        row.spacing = 12
        row.isUserInteractionEnabled = false
        row.translatesAutoresizingMaskIntoConstraints = false
        btn.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: btn.topAnchor, constant: 10),
            row.bottomAnchor.constraint(equalTo: btn.bottomAnchor, constant: -10),
            row.leadingAnchor.constraint(equalTo: btn.leadingAnchor, constant: 14),
            row.trailingAnchor.constraint(equalTo: btn.trailingAnchor, constant: -14)
        ])
        btn.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return btn
    }
}
