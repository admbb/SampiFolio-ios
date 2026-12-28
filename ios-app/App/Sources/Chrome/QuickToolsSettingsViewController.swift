import UIKit
import SFUIKitDesign

/// Full settings & independent tool-list editor for Right Quick Tools (V9 §2).
/// Supports wheel / bar / hidden 3-way switch, shared options, outer/arc toggles,
/// and independent configuration for dual-ring (9 slots), single-ring (6 slots), and bar (1–10 slots).
final class QuickToolsSettingsViewController: UIViewController {
    override var keyCommands: [UIKeyCommand]? {
        isInline ? nil : [UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(closeFromKeyboard))]
    }

    @objc private func closeFromKeyboard() {
        if !isInline && !SFDesignTokens.endTextEditing(in: view) && presentedViewController == nil { dismiss(animated: true) }
    }

    var isInline = false
    let workspaceId: String
    var onChanged: (() -> Void)?

    private let panel = SFGlassPanelView()
    private let layoutSeg = UISegmentedControl(items: SFQuickToolsLayout.allCases.map(\.displayName))
    private let outerControlsCard = UIStackView()
    private let sepArcSwitch = UISwitch()
    private let previewLabel = UILabel()
    private let rootStack = UIStackView()

    init(workspaceId: String) {
        self.workspaceId = workspaceId
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
        modalTransitionStyle = .crossDissolve
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "右侧快捷工具"
        view.accessibilityViewIsModal = true

        let backdrop = UIControl()
        backdrop.backgroundColor = UIColor.black.withAlphaComponent(0.16)
        backdrop.frame = view.bounds
        backdrop.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        backdrop.addAction(UIAction { [weak self] _ in self?.dismiss(animated: true) }, for: .touchUpInside)
        view.addSubview(backdrop)

        panel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(panel)

        let heading = SFGlassComponents.label("右侧快捷工具", .title2, weight: .bold)
        heading.accessibilityTraits = .header
        let close = SFDesignTokens.button(type: .close)
        close.accessibilityLabel = "关闭"
        close.addAction(UIAction { [weak self] _ in self?.dismiss(animated: true) }, for: .touchUpInside)
        let header = UIStackView(arrangedSubviews: [heading, UIView(), close])
        header.alignment = .center
        header.translatesAutoresizingMaskIntoConstraints = false
        panel.contentView.addSubview(header)

        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        panel.contentView.addSubview(scroll)

        rootStack.axis = .vertical
        rootStack.spacing = 14
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(rootStack)

        let currentLayout = SFQuickToolsPreferences.layout()
        layoutSeg.selectedSegmentIndex = SFQuickToolsLayout.allCases.firstIndex(of: currentLayout) ?? 0
        layoutSeg.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        layoutSeg.selectedSegmentTintColor = SFDesignTokens.actionFill
        layoutSeg.setTitleTextAttributes([.foregroundColor: SFDesignTokens.onActionFill], for: .selected)
        layoutSeg.addAction(UIAction { [weak self, weak layoutSeg] _ in
            guard let self, let layoutSeg else { return }
            let next = SFQuickToolsLayout.allCases[max(0, min(2, layoutSeg.selectedSegmentIndex))]
            SFQuickToolsPreferences.setLayout(next)
            self.refreshState()
            self.onChanged?()
        }, for: .valueChanged)

        previewLabel.font = .preferredFont(forTextStyle: .footnote)
        previewLabel.adjustsFontForContentSizeCategory = true
        previewLabel.textColor = .secondaryLabel
        previewLabel.numberOfLines = 0
        previewLabel.textAlignment = .center

        let layoutCard = SFGlassComponents.card([
            SFGlassComponents.padded(SFGlassComponents.vertical([layoutSeg, previewLabel], gap: 10), top: 12, bottom: 12)
        ])
        rootStack.addArrangedSubview(layoutCard)

        let sharedCard = SFGlassComponents.card([
            SFGlassComponents.toggle("固定展开", icon: "pin", value: SFQuickToolsPreferences.isPinned(),
                                     hint: "执行动作后不自动收起") { [weak self] on in
                SFQuickToolsPreferences.setPinned(on)
                self?.onChanged?()
            },
            SFGlassComponents.toggle("显示文字标签", icon: "tag", value: SFQuickToolsPreferences.showLabels(),
                                     hint: "圆盘与条形共用，关闭后仍保留无障碍名称") { [weak self] on in
                SFQuickToolsPreferences.setShowLabels(on)
                self?.onChanged?()
            }
        ])
        rootStack.addArrangedSubview(sharedCard)

        sepArcSwitch.isOn = SFQuickToolsPreferences.showSeparatorArc()
        sepArcSwitch.onTintColor = SFDesignTokens.switchTint
        sepArcSwitch.accessibilityLabel = "显示分隔弧线"
        sepArcSwitch.addAction(UIAction { [weak self, weak sepArcSwitch] _ in
            guard let sepArcSwitch else { return }
            SFQuickToolsPreferences.setShowSeparatorArc(sepArcSwitch.isOn)
            self?.onChanged?()
        }, for: .valueChanged)

        let outerRow = SFGlassComponents.toggle("圆盘 · 显示外圈工具", icon: "circle", value: SFQuickToolsPreferences.showOuterTools(),
                                                hint: "关闭后收紧至 128×256 pt 单圈模式并保留外圈配置") { [weak self] on in
            SFQuickToolsPreferences.setShowOuterTools(on)
            self?.refreshState()
            self?.onChanged?()
        }
        let sepRow = SFGlassComponents.row("圆盘 · 显示分隔弧线", icon: "line.diagonal", accessory: sepArcSwitch)
        outerControlsCard.axis = .vertical
        outerControlsCard.spacing = 0
        outerControlsCard.addArrangedSubview(SFGlassComponents.card([outerRow, sepRow]))
        rootStack.addArrangedSubview(outerControlsCard)

        let editCard = SFGlassComponents.card([
            SFGlassComponents.navigation("自定义双圈圆盘工具（9 槽）", icon: "circle", subtitle: "外圈 1–5、内圈 1–4 独立排序") { [weak self] in
                self?.presentEditor(mode: .dual)
            },
            SFGlassComponents.navigation("自定义单圈圆盘工具（6 槽）", icon: "sparkles", subtitle: "关闭外圈时独立排列") { [weak self] in
                self?.presentEditor(mode: .single)
            },
            SFGlassComponents.navigation("自定义条形工具（1–10 项）", icon: "square.grid.2x2", subtitle: "双列顺序与勾选独立配置") { [weak self] in
                self?.presentEditor(mode: .bar)
            }
        ])
        if isInline {
            let modes: [QuickToolListEditorViewController.Mode] = [.dual, .single, .bar]
            for mode in modes {
                rootStack.addArrangedSubview(SFExpandableSettingRow(mode.title) { [weak self] in
                    guard let self else { return UIView() }
                    let editor = self.makeEditor(mode: mode)
                    self.addChild(editor)
                    editor.view.heightAnchor.constraint(equalToConstant: 360).isActive = true
                    let container = UIStackView(arrangedSubviews: [editor.view])
                    editor.didMove(toParent: self)
                    return container
                })
            }
        } else {
            rootStack.addArrangedSubview(editCard)
        }

        let resetPosBtn = SFGlassComponents.action("恢复条形位置", icon: "arrow.counterclockwise") { [weak self] in
            guard let self else { return }
            SFQuickToolsPreferences.resetBarPosition(workspaceId: self.workspaceId)
            self.onChanged?()
        }
        rootStack.addArrangedSubview(resetPosBtn)

        if isInline {
            view.accessibilityViewIsModal = false
            backdrop.removeFromSuperview()
            panel.removeFromSuperview()
            // The settings detail owns vertical scrolling in inline mode.
            view.addSubview(rootStack)
            NSLayoutConstraint.activate([
                rootStack.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                rootStack.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                rootStack.topAnchor.constraint(equalTo: view.topAnchor),
                rootStack.bottomAnchor.constraint(equalTo: view.bottomAnchor)
            ])
            refreshState()
            return
        }
        let safe = view.safeAreaLayoutGuide
        let wc = panel.widthAnchor.constraint(equalToConstant: 560)
        wc.priority = .defaultHigh
        let hc = panel.heightAnchor.constraint(equalToConstant: 580)
        hc.priority = .defaultHigh
        NSLayoutConstraint.activate([
            wc, hc,
            panel.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
            panel.centerYAnchor.constraint(equalTo: safe.centerYAnchor),
            panel.widthAnchor.constraint(lessThanOrEqualTo: safe.widthAnchor, constant: -24),
            panel.heightAnchor.constraint(lessThanOrEqualTo: safe.heightAnchor, constant: -24),
            close.widthAnchor.constraint(equalToConstant: 44),
            close.heightAnchor.constraint(equalToConstant: 44),

            header.topAnchor.constraint(equalTo: panel.contentView.topAnchor, constant: 18),
            header.leadingAnchor.constraint(equalTo: panel.contentView.leadingAnchor, constant: 20),
            header.trailingAnchor.constraint(equalTo: panel.contentView.trailingAnchor, constant: -16),

            scroll.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 10),
            scroll.bottomAnchor.constraint(equalTo: panel.contentView.bottomAnchor, constant: -16),
            scroll.leadingAnchor.constraint(equalTo: panel.contentView.leadingAnchor, constant: 16),
            scroll.trailingAnchor.constraint(equalTo: panel.contentView.trailingAnchor, constant: -16),

            rootStack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 4),
            rootStack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -12),
            rootStack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            rootStack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            rootStack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor)
        ])

        refreshState()
    }

    private func refreshState() {
        let layout = SFQuickToolsPreferences.layout()
        let showOuter = SFQuickToolsPreferences.showOuterTools()
        sepArcSwitch.isEnabled = showOuter
        switch layout {
        case .wheel:
            previewLabel.text = showOuter
                ? "当前：双圈圆盘（196×392 pt · 外 5 / 内 4 + Pin 与设置）"
                : "当前：单圈小圆盘（128×256 pt · 6 工具 + 中圈三键画笔控制）"
        case .bar:
            let count = SFQuickToolsPreferences.barSlots().count
            previewLabel.text = "当前：双列玻璃条（116 pt 宽 · \(count) 项 · 右缘无箭头）"
        case .hidden:
            previewLabel.text = "当前：已隐藏（右侧画布完整可用；可在应用设置重新开启）"
        }
    }

    private func presentEditor(mode: QuickToolListEditorViewController.Mode) {
        present(SFGlassPanelController(root: makeEditor(mode: mode)), animated: true)
    }

    private func makeEditor(mode: QuickToolListEditorViewController.Mode) -> QuickToolListEditorViewController {
        let vc = QuickToolListEditorViewController(mode: mode)
        vc.onChanged = { [weak self] in
            self?.refreshState()
            self?.onChanged?()
        }
        return vc
    }
}

/// Independent slot/list editor for dual-ring (9), single-ring (6), or bar (1–10) tools.
final class QuickToolListEditorViewController: UIViewController {
    enum Mode {
        case dual, single, bar

        var title: String {
            switch self {
            case .dual: return "双圈圆盘工具"
            case .single: return "单圈圆盘工具"
            case .bar: return "条形工具清单"
            }
        }
    }

    private let mode: Mode
    var onChanged: (() -> Void)?
    private let listStack = UIStackView()
    private let hintLabel = UILabel()

    init(mode: Mode) {
        self.mode = mode
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = mode.title
        SFDesignTokens.styleForm(view)

        hintLabel.font = .preferredFont(forTextStyle: .footnote)
        hintLabel.adjustsFontForContentSizeCategory = true
        hintLabel.textColor = .secondaryLabel
        hintLabel.numberOfLines = 0

        listStack.axis = .vertical
        listStack.spacing = 8

        let resetBtn = SFGlassComponents.action("恢复本布局默认工具", icon: "arrow.counterclockwise") { [weak self] in
            guard let self else { return }
            switch self.mode {
            case .dual: SFQuickToolsPreferences.resetDualSlots()
            case .single: SFQuickToolsPreferences.resetSingleSlots()
            case .bar: SFQuickToolsPreferences.resetBarSlots()
            }
            self.reload()
            self.onChanged?()
        }

        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)

        let stack = UIStackView(arrangedSubviews: [SFDesignTokens.sectionLabel(mode.title), hintLabel, listStack, resetBtn])
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 14),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -20),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -16),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -32)
        ])

        reload()
    }

    private func reload() {
        listStack.arrangedSubviews.forEach {
            listStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        switch mode {
        case .dual:
            hintLabel.text = "外圈 1–5、内圈 1–4 逐槽独立选择。选中已占用的工具将自动互换槽位；留空保留原位置。"
            let slots = SFQuickToolsPreferences.dualSlots()
            let labels = ["外圈 1", "外圈 2", "外圈 3", "外圈 4", "外圈 5", "内圈 1", "内圈 2", "内圈 3", "内圈 4"]
            for i in 0..<9 {
                addSlotRow(label: labels[i], current: slots[i], index: i, count: 9) { [weak self] picked in
                    self?.applyOptionalSlot(index: i, picked: picked, isDual: true)
                }
            }
        case .single:
            hintLabel.text = "单圈工具 1–6 按从上到下均分排列，留空项自动跳过。至少保留一个可见工具。"
            let slots = SFQuickToolsPreferences.singleSlots()
            for i in 0..<6 {
                addSlotRow(label: "单圈 \(i + 1)", current: slots[i], index: i, count: 6) { [weak self] picked in
                    self?.applyOptionalSlot(index: i, picked: picked, isDual: false)
                }
            }
        case .bar:
            hintLabel.text = "按行优先从左至右排列，奇数项末行居左。使用开关启用或停用，按钮调整顺序。"
            let enabled = SFQuickToolsPreferences.barSlots()
            let disabled = SFQuickToolID.allCases.filter { !enabled.contains($0) }
            let ordered = enabled + disabled
            for (idx, tool) in ordered.enumerated() {
                let isOn = enabled.contains(tool)
                let enabledIdx = enabled.firstIndex(of: tool)
                addBarRow(tool: tool, isOn: isOn, enabledIndex: enabledIdx, enabledCount: enabled.count)
                _ = idx
            }
        }
    }

    private func addSlotRow(
        label: String,
        current: SFQuickToolID?,
        index: Int,
        count: Int,
        onSelect: @escaping (SFQuickToolID?) -> Void
    ) {
        let row = UIStackView()
        row.alignment = .center
        row.spacing = 10
        row.isLayoutMarginsRelativeArrangement = true
        row.directionalLayoutMargins = .init(top: 8, leading: 12, bottom: 8, trailing: 10)
        SFDesignTokens.styleContentSurface(row)
        row.heightAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true

        let lbl = UILabel()
        lbl.text = label
        lbl.font = .preferredFont(forTextStyle: .subheadline)
        lbl.adjustsFontForContentSizeCategory = true
        lbl.textColor = .secondaryLabel
        lbl.widthAnchor.constraint(equalToConstant: 64).isActive = true

        let picker = SFDesignTokens.button()
        var cfg = UIButton.Configuration.tinted()
        cfg.title = current?.displayName ?? "留空"
        cfg.image = current.flatMap { UIImage(systemName: $0.sfSymbolName) }
        cfg.imagePadding = 6
        cfg.cornerStyle = .capsule
        cfg.baseForegroundColor = current == nil ? .secondaryLabel : SFDesignTokens.brandText
        cfg.baseBackgroundColor = current == nil ? SFDesignTokens.subtleFill : SFDesignTokens.selectionFill
        picker.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        picker.configuration = cfg
        picker.showsMenuAsPrimaryAction = true

        var actions: [UIMenuElement] = SFQuickToolID.allCases.map { tool in
            UIAction(
                title: tool.displayName,
                image: UIImage(systemName: tool.sfSymbolName),
                state: current == tool ? .on : .off
            ) { _ in onSelect(tool) }
        }
        actions.append(UIAction(
            title: "留空",
            image: UIImage(systemName: "minus"),
            attributes: .destructive,
            state: current == nil ? .on : .off
        ) { _ in onSelect(nil) })
        picker.menu = UIMenu(title: label, children: actions)

        row.addArrangedSubview(lbl)
        row.addArrangedSubview(UIView())
        row.addArrangedSubview(picker)
        listStack.addArrangedSubview(row)
    }

    private func addBarRow(tool: SFQuickToolID, isOn: Bool, enabledIndex: Int?, enabledCount: Int) {
        let row = UIStackView()
        row.alignment = .center
        row.spacing = 8
        row.isLayoutMarginsRelativeArrangement = true
        row.directionalLayoutMargins = .init(top: 8, leading: 12, bottom: 8, trailing: 10)
        SFDesignTokens.styleContentSurface(row)
        row.heightAnchor.constraint(greaterThanOrEqualToConstant: 50).isActive = true

        let icon = SFDesignTokens.makeIconBadge(symbol: tool.sfSymbolName, tint: isOn ? SFDesignTokens.brandAccent : .secondaryLabel, size: 30)
        let title = UILabel()
        title.text = tool.displayName
        title.font = .preferredFont(forTextStyle: .body)
        title.textColor = isOn ? .label : .secondaryLabel

        let upBtn = SFDesignTokens.button()
        upBtn.setImage(UIImage(systemName: "chevron.left"), for: .normal)
        upBtn.accessibilityLabel = "前移 \(tool.displayName)"
        upBtn.isEnabled = (enabledIndex ?? 0) > 0 && isOn
        upBtn.widthAnchor.constraint(equalToConstant: 40).isActive = true
        upBtn.heightAnchor.constraint(equalToConstant: 40).isActive = true
        upBtn.addAction(UIAction { [weak self] _ in
            guard let idx = enabledIndex, idx > 0 else { return }
            var list = SFQuickToolsPreferences.barSlots()
            list.swapAt(idx, idx - 1)
            SFQuickToolsPreferences.setBarSlots(list)
            self?.reload()
            self?.onChanged?()
        }, for: .touchUpInside)

        let downBtn = SFDesignTokens.button()
        downBtn.setImage(UIImage(systemName: "chevron.right"), for: .normal)
        downBtn.accessibilityLabel = "后移 \(tool.displayName)"
        downBtn.isEnabled = isOn && (enabledIndex ?? enabledCount) < enabledCount - 1
        downBtn.widthAnchor.constraint(equalToConstant: 40).isActive = true
        downBtn.heightAnchor.constraint(equalToConstant: 40).isActive = true
        downBtn.addAction(UIAction { [weak self] _ in
            guard let idx = enabledIndex, idx + 1 < enabledCount else { return }
            var list = SFQuickToolsPreferences.barSlots()
            list.swapAt(idx, idx + 1)
            SFQuickToolsPreferences.setBarSlots(list)
            self?.reload()
            self?.onChanged?()
        }, for: .touchUpInside)

        let toggle = UISwitch()
        toggle.isOn = isOn
        toggle.onTintColor = SFDesignTokens.switchTint
        toggle.accessibilityLabel = "启用 \(tool.displayName)"
        toggle.addAction(UIAction { [weak self, weak toggle] _ in
            guard let self, let toggle else { return }
            var list = SFQuickToolsPreferences.barSlots()
            if toggle.isOn {
                if !list.contains(tool) { list.append(tool) }
                SFQuickToolsPreferences.setBarSlots(list)
            } else {
                if list.count <= 1 {
                    toggle.isOn = true
                    self.showMinimumAlert()
                    return
                }
                list.removeAll { $0 == tool }
                SFQuickToolsPreferences.setBarSlots(list)
            }
            self.reload()
            self.onChanged?()
        }, for: .valueChanged)

        row.addArrangedSubview(icon)
        row.addArrangedSubview(title)
        row.addArrangedSubview(UIView())
        row.addArrangedSubview(upBtn)
        row.addArrangedSubview(downBtn)
        row.addArrangedSubview(toggle)
        listStack.addArrangedSubview(row)
    }

    private func applyOptionalSlot(index: Int, picked: SFQuickToolID?, isDual: Bool) {
        var slots = isDual ? SFQuickToolsPreferences.dualSlots() : SFQuickToolsPreferences.singleSlots()
        guard slots.indices.contains(index) else { return }
        if picked == nil {
            let nonEmptyCount = slots.compactMap { $0 }.count
            if nonEmptyCount <= 1 && slots[index] != nil {
                showMinimumAlert()
                return
            }
            slots[index] = nil
        } else if let tool = picked {
            if let existing = slots.firstIndex(of: tool) {
                slots.swapAt(index, existing)
            } else {
                slots[index] = tool
            }
        }
        if isDual {
            SFQuickToolsPreferences.setDualSlots(slots)
        } else {
            SFQuickToolsPreferences.setSingleSlots(slots)
        }
        reload()
        onChanged?()
    }

    private func showMinimumAlert() {
        let dialog = SFGlassDialog(
            title: "至少保留一个可见工具",
            message: "请先选择其他工具，或在「右侧快捷工具」设置中切换为「隐藏」。",
            preferredStyle: .alert
        )
        dialog.addAction(SFDialogAction(title: "知道了", style: .default, allowsCommandReturn: true))
        present(dialog, animated: true)
    }
}
