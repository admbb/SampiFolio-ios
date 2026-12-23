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

    var onBrushWheelPinnedChanged: ((Bool) -> Void)?
    var onQuickWheelPinnedChanged: ((Bool) -> Void)?
    var onQuickWheelLabelsChanged: ((Bool) -> Void)?
    var onPencilOnlyChanged: ((Bool) -> Void)?
    var onPerfHUDChanged: ((Bool) -> Void)?

    var onOpenPaperSettings: (() -> Void)?
    var onRenameNotebook: (() -> Void)?
    var onOpenFormulaModels: ((Bool) -> Void)?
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

    private let panel = UIVisualEffectView(effect: SFDesignTokens.floatingControlEffect())
    private let modelName = UILabel()
    private let modelStatus = UILabel()
    private let sessionStatus = UILabel()
    private var memoryTimer: Timer?

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "应用设置"
        view.accessibilityViewIsModal = true
        let backdrop = UIControl()
        backdrop.backgroundColor = UIColor.black.withAlphaComponent(0.16)
        backdrop.frame = view.bounds
        backdrop.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        backdrop.addAction(UIAction { [weak self] _ in self?.dismiss(animated: true) }, for: .touchUpInside)
        view.addSubview(backdrop)
        panel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(panel)
        NotificationCenter.default.addObserver(self, selector: #selector(updateMaterial),
                                               name: UIAccessibility.reduceTransparencyStatusDidChangeNotification, object: nil)
        updateMaterial()

        let heading = label("应用设置", .title1, weight: .bold)
        heading.accessibilityTraits = .header
        heading.numberOfLines = 1
        heading.adjustsFontSizeToFitWidth = true
        heading.minimumScaleFactor = 0.5
        let subtitle = label("App Settings · 系统配置", .subheadline, color: .secondaryLabel)
        subtitle.numberOfLines = 1
        let titles = vertical([heading, subtitle], gap: 3)
        let close = UIButton(type: .close)
        close.accessibilityLabel = "关闭设置"
        close.addAction(UIAction { [weak self] _ in self?.dismiss(animated: true) }, for: .touchUpInside)
        let header = UIStackView(arrangedSubviews: [titles, close])
        header.alignment = .top
        header.spacing = 12
        header.translatesAutoresizingMaskIntoConstraints = false
        panel.contentView.addSubview(header)

        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.contentInsetAdjustmentBehavior = .never
        panel.contentView.addSubview(scroll)
        columns.accessibilityIdentifier = "settings.columns"
        columns.axis = .vertical
        columns.spacing = 20
        columns.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(columns)
        let left = vertical([], gap: 10)
        let right = vertical([], gap: 10)
        columns.addArrangedSubview(left)
        columns.addArrangedSubview(right)

        left.addArrangedSubview(section("界面与输入", icon: "slider.horizontal.3"))
        let inputs = card([
            toggle("固定画笔圆盘", icon: "pencil.tip.crop.circle", value: state.brushWheelPinned,
                   hint: "在左下角保持展开，调节颜色和笔粗") { [weak self] on in
                self?.state.brushWheelPinned = on
                self?.onBrushWheelPinnedChanged?(on)
            },
            toggle("固定快捷转盘", icon: "square.grid.2x2", value: state.quickWheelPinned,
                   hint: "在右侧保持展开") { [weak self] on in
                self?.state.quickWheelPinned = on
                self?.onQuickWheelPinnedChanged?(on)
            },
            toggle("显示转盘文字", icon: "textformat", value: state.quickWheelLabels,
                   hint: "为快捷转盘图标显示文字标签") { [weak self] on in
                self?.state.quickWheelLabels = on
                self?.onQuickWheelLabelsChanged?(on)
            },
            toggle("仅 Apple Pencil 书写", icon: "pencil", value: state.pencilOnlyMode,
                   hint: "手指仅用于平移和缩放") { [weak self] on in
                self?.state.pencilOnlyMode = on
                self?.onPencilOnlyChanged?(on)
            },
            toggle("性能监控 HUD", icon: "chart.xyaxis.line", value: state.showPerfHUD,
                   hint: "在画布显示帧率、内存与瓦片数量") { [weak self] on in
                self?.state.showPerfHUD = on
                self?.onPerfHUDChanged?(on)
            }
        ])
        left.addArrangedSubview(inputs)
        left.setCustomSpacing(20, after: inputs)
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
        left.addArrangedSubview(card([padded(usage, inset: 14)]))
        left.addArrangedSubview(card([navigation("重命名当前笔记", icon: "square.and.pencil", onRenameNotebook)]))

        right.addArrangedSubview(section("公式 OCR 模型", icon: "text.viewfinder"))
        style(modelName, .headline)
        style(modelStatus, .subheadline, weight: .medium)
        let sources = action("镜像源") { [weak self] in self?.openModel(mirrors: true) }
        let manage = action("管理模型", icon: "gearshape.fill") { [weak self] in self?.openModel(mirrors: false) }
        let tools = SFAdaptiveActionStack(arrangedSubviews: [sources, manage])
        tools.minimumHorizontalWidth = 255
        tools.spacing = 10
        tools.distribution = .fillEqually
        let model = card([padded(vertical([modelName, modelStatus, tools], gap: 9), inset: 16)])
        right.addArrangedSubview(model)
        right.setCustomSpacing(22, after: model)
        right.addArrangedSubview(section("同步与教学服务", icon: "icloud"))
        right.addArrangedSubview(card([
            navigation("纸张与底纸设置", icon: "doc.richtext", onOpenPaperSettings),
            navigation("AI 教学助教配置", icon: "sparkles", onOpenAITutor),
            navigation("WebDAV 云同步", icon: "icloud", onOpenWebDav),
            navigation("局域网课堂协作", icon: "person.2", onOpenCollab)
        ]))
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        let footer = label("SampiFolio  \(version) (\(build))", .caption1, color: .secondaryLabel)
        footer.textAlignment = .center
        left.addArrangedSubview(footer)

        let safe = view.safeAreaLayoutGuide
        let width = panel.widthAnchor.constraint(equalToConstant: 808)
        let height = panel.heightAnchor.constraint(equalToConstant: 598)
        width.priority = .defaultHigh
        height.priority = .defaultHigh
        let body = panel.contentView
        NSLayoutConstraint.activate([
            width, height,
            panel.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
            panel.centerYAnchor.constraint(equalTo: safe.centerYAnchor),
            panel.widthAnchor.constraint(lessThanOrEqualTo: safe.widthAnchor, constant: -24),
            panel.heightAnchor.constraint(lessThanOrEqualTo: safe.heightAnchor, constant: -24),
            close.widthAnchor.constraint(equalToConstant: 44),
            close.heightAnchor.constraint(equalToConstant: 44),
            header.topAnchor.constraint(equalTo: body.topAnchor, constant: 22),
            header.leadingAnchor.constraint(equalTo: body.leadingAnchor, constant: 24),
            header.trailingAnchor.constraint(equalTo: body.trailingAnchor, constant: -20),
            scroll.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 12),
            scroll.bottomAnchor.constraint(equalTo: body.bottomAnchor, constant: -16),
            scroll.leadingAnchor.constraint(equalTo: body.leadingAnchor, constant: 16),
            scroll.trailingAnchor.constraint(equalTo: body.trailingAnchor, constant: -16),
            columns.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 10),
            columns.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -10),
            columns.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 8),
            columns.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -8),
            columns.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -16)
        ])
    }

    @objc private func updateMaterial() {
        let opaque = UIAccessibility.isReduceTransparencyEnabled
        panel.effect = opaque ? nil : SFDesignTokens.floatingControlEffect()
        panel.backgroundColor = opaque ? .systemGroupedBackground : .clear
        panel.layer.cornerCurve = .continuous
        SFDesignTokens.configureGlassShape(panel, shape: .rounded(34))
        if opaque { panel.layer.cornerRadius = 34 }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let wide = panel.bounds.width >= 710 && traitCollection.preferredContentSizeCategory <= .extraLarge
        let axis: NSLayoutConstraint.Axis = wide ? .horizontal : .vertical
        if columns.axis != axis {
            columns.axis = axis
            columns.distribution = wide ? .fillEqually : .fill
            columns.alignment = wide ? .top : .fill
        }
    }

    override func accessibilityPerformEscape() -> Bool {
        dismiss(animated: true)
        return true
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refreshMemory()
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
                self?.modelName.text = current.displayName
                self?.modelStatus.text = summary
                self?.modelStatus.textColor = installed == nil ? .secondaryLabel : .systemGreen
            }
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        memoryTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            self?.refreshMemory()
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        memoryTimer?.invalidate()
        memoryTimer = nil
    }

    private func refreshMemory() {
        memoryLabel.text = String(format: "内存占用 %.0f MB", MemoryBudgetCoordinator.currentFootprintMB())
        sessionStatus.text = FormulaRecognitionService.shared.isModelResident ? "推理会话已加载" : "推理会话未加载"
    }

    private func openModel(mirrors: Bool) {
        let open = onOpenFormulaModels
        dismiss(animated: true) { open?(mirrors) }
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
        row.spacing = 9
        return padded(row, inset: 0)
    }

    private func card(_ rows: [UIView]) -> UIView {
        let stack = vertical([], gap: 0)
        stack.layer.cornerRadius = 20
        stack.layer.cornerCurve = .continuous
        stack.backgroundColor = UIColor { traits in
            let color = UIColor.secondarySystemGroupedBackground.resolvedColor(with: traits)
            return color.withAlphaComponent(traits.accessibilityContrast == .high ? 1 : 0.83)
        }
        for (index, row) in rows.enumerated() {
            if index > 0 {
                let inset = UIView()
                let line = UIView()
                line.translatesAutoresizingMaskIntoConstraints = false
                line.backgroundColor = .separator
                inset.addSubview(line)
                NSLayoutConstraint.activate([
                    line.leadingAnchor.constraint(equalTo: inset.leadingAnchor, constant: 50),
                    line.trailingAnchor.constraint(equalTo: inset.trailingAnchor, constant: -16),
                    line.topAnchor.constraint(equalTo: inset.topAnchor),
                    line.bottomAnchor.constraint(equalTo: inset.bottomAnchor),
                    line.heightAnchor.constraint(equalToConstant: 1 / max(1, traitCollection.displayScale))
                ])
                stack.addArrangedSubview(inset)
            }
            stack.addArrangedSubview(row)
        }
        return stack
    }

    private func row(_ text: String, icon: String, accessory: UIView) -> UIStackView {
        let title = label(text, .body)
        title.isAccessibilityElement = false
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        accessory.setContentCompressionResistancePriority(.required, for: .horizontal)
        accessory.setContentHuggingPriority(.required, for: .horizontal)
        let stack = UIStackView(arrangedSubviews: [symbol(icon), title, accessory])
        stack.spacing = 12
        stack.alignment = .center
        stack.heightAnchor.constraint(greaterThanOrEqualToConstant: 52).isActive = true
        return padded(stack, inset: 10)
    }

    private func toggle(_ text: String, icon: String, value: Bool, hint: String,
                        changed: @escaping (Bool) -> Void) -> UIView {
        let control = UISwitch()
        control.isOn = value
        control.onTintColor = UIColor { $0.userInterfaceStyle == .dark ? .systemTeal : UIColor(red: 0.08, green: 0.62, blue: 0.65, alpha: 1) }
        control.accessibilityLabel = text
        control.accessibilityHint = hint
        control.addAction(UIAction { [weak control] _ in
            if let control { changed(control.isOn) }
        }, for: .valueChanged)
        return row(text, icon: icon, accessory: control)
    }

    private func navigation(_ text: String, icon: String, _ open: (() -> Void)?) -> UIButton {
        let button = UIButton(type: .system)
        button.accessibilityLabel = text
        let arrow = UIImageView(image: UIImage(systemName: "chevron.right", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)))
        arrow.tintColor = .tertiaryLabel
        let content = row(text, icon: icon, accessory: arrow)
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
        button.addAction(UIAction { [weak self] _ in self?.dismiss(animated: true, completion: open) }, for: .touchUpInside)
        return button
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
        let button = UIButton(configuration: config, primaryAction: UIAction { _ in run() })
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        return button
    }
}
