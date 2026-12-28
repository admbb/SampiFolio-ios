import UIKit
import SFUIKitDesign

/// Pure-UIKit global 6-slot ink palette editor (V9 §13).
/// Supports in-place slot replacement, drag & button reordering, HEX/RGB editing,
/// UIColorPickerViewController draft sync, Reset Defaults, Save, and Cancel.
final class InkPaletteEditorViewController: UIViewController, UIColorPickerViewControllerDelegate, UITextFieldDelegate {
    var isInline = false
    private var baseVersion: Int
    private var inlinePicker: UIColorPickerViewController?
    private var draftSlots: [SFInkPaletteSlot]
    private var selectedIndex: Int
    private let currentBrushColorARGB: UInt32
    private var activeSlotID: String?
    private let isErasing: Bool
    private var didResetDraft = false

    private let panel = SFGlassPanelView()
    private let slotsRow = UIStackView()
    private var slotButtons: [UIButton] = []
    private let slotTitleLabel = UILabel()
    private let currentHintLabel = UILabel()
    private let swatchButton = SFDesignTokens.button()
    private let hexField = UITextField()
    private let rField = UITextField()
    private let gField = UITextField()
    private let bField = UITextField()
    private let errorLabel = UILabel()
    private let moveLeftBtn = SFDesignTokens.button()
    private let moveRightBtn = SFDesignTokens.button()
    private let saveBtn = SFDesignTokens.button()
    private var isProgrammaticFieldUpdate = false
    private var dragSourceIndex: Int?
    private var dragTargetIndex: Int?
    private var hasValidationError = false

    /// Called after saving atomically. Passes the commit result and the resolved active brush slot.
    var onSaved: ((SFInkPaletteCommitResult, UInt32, String?) -> Void)?

    init(
        initialSlotIndex: Int? = nil,
        currentBrushColorARGB: UInt32 = 0xFF0F172A,
        activeSlotID: String? = nil,
        isErasing: Bool = false
    ) {
        self.baseVersion = SFInkPaletteStore.version()
        let loaded = SFInkPaletteStore.loadSlots()
        let normalizedColor = 0xFF000000 | (currentBrushColorARGB & 0x00FFFFFF)
        self.draftSlots = loaded
        self.currentBrushColorARGB = normalizedColor
        self.isErasing = isErasing
        let resolvedActiveID: String?
        if let activeSlotID, loaded.contains(where: { $0.id == activeSlotID }) {
            resolvedActiveID = activeSlotID
        } else {
            resolvedActiveID = loaded.first(where: { $0.colorARGB == normalizedColor })?.id
        }
        self.activeSlotID = resolvedActiveID
        if let initialSlotIndex, loaded.indices.contains(initialSlotIndex) {
            self.selectedIndex = initialSlotIndex
        } else if let aid = resolvedActiveID, let idx = loaded.firstIndex(where: { $0.id == aid }) {
            self.selectedIndex = idx
        } else {
            self.selectedIndex = 0
        }
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
        modalTransitionStyle = .crossDissolve
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "画笔色板"
        view.accessibilityViewIsModal = true

        let backdrop = UIControl()
        backdrop.backgroundColor = UIColor.black.withAlphaComponent(0.18)
        backdrop.frame = view.bounds
        backdrop.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        backdrop.addAction(UIAction { [weak self] _ in self?.dismiss(animated: true) }, for: .touchUpInside)
        view.addSubview(backdrop)

        panel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(panel)

        let heading = SFGlassComponents.label("画笔色板", .title2, weight: .bold)
        heading.accessibilityTraits = .header
        let subtitle = SFGlassComponents.label("原地替换单个色位，拖动或用按钮调整顺序", .footnote, color: .secondaryLabel)
        let titleStack = SFGlassComponents.vertical([heading, subtitle], gap: 2)

        let cancelBtn = SFDesignTokens.button()
        cancelBtn.setTitle("取消", for: .normal)
        cancelBtn.titleLabel?.font = .preferredFont(forTextStyle: .body)
        cancelBtn.setTitleColor(.secondaryLabel, for: .normal)
        cancelBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        cancelBtn.widthAnchor.constraint(greaterThanOrEqualToConstant: 52).isActive = true
        cancelBtn.addAction(UIAction { [weak self] _ in self?.dismiss(animated: true) }, for: .touchUpInside)

        var saveCfg = UIButton.Configuration.filled()
        saveCfg.title = "保存"
        saveCfg.baseBackgroundColor = SFDesignTokens.actionFill
        saveCfg.baseForegroundColor = SFDesignTokens.onActionFill
        saveCfg.cornerStyle = .capsule
        saveCfg.contentInsets = .init(top: 8, leading: 16, bottom: 8, trailing: 16)
        saveBtn.configuration = saveCfg
        saveBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        saveBtn.accessibilityLabel = "保存画笔色板"
        saveBtn.addAction(UIAction { [weak self] _ in self?.saveAndDismiss() }, for: .touchUpInside)

        let header = UIStackView(arrangedSubviews: [titleStack, cancelBtn, saveBtn])
        header.alignment = .center
        header.spacing = 8
        header.translatesAutoresizingMaskIntoConstraints = false
        panel.contentView.addSubview(header)

        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.keyboardDismissMode = .interactive
        panel.contentView.addSubview(scroll)

        let bodyStack = UIStackView()
        bodyStack.axis = .vertical
        bodyStack.spacing = 14
        bodyStack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(bodyStack)

        // 6-slot interactive row
        slotsRow.axis = .horizontal
        slotsRow.distribution = .fillEqually
        slotsRow.alignment = .center
        slotsRow.spacing = 6
        slotsRow.heightAnchor.constraint(greaterThanOrEqualToConstant: 60).isActive = true
        rebuildSlotButtons()

        let slotsCard = SFGlassComponents.card([SFGlassComponents.padded(slotsRow, top: 10, leading: 12, bottom: 10, trailing: 12)])
        bodyStack.addArrangedSubview(slotsCard)

        // Hint when current brush color is outside the 6 slots
        currentHintLabel.font = .preferredFont(forTextStyle: .caption1)
        currentHintLabel.adjustsFontForContentSizeCategory = true
        currentHintLabel.numberOfLines = 0
        currentHintLabel.textColor = .secondaryLabel
        if activeSlotID == nil {
            let hex = SFInkPaletteStore.formatHex(currentBrushColorARGB)
            currentHintLabel.text = "当前笔色 \(hex) 不在六槽内，请先点选要替换的色位。"
            let swatch = UIView()
            swatch.backgroundColor = SFInkPaletteStore.color(from: currentBrushColorARGB)
            swatch.layer.cornerRadius = 8
            swatch.layer.borderWidth = 0.5
            SFDesignTokens.setBorder(swatch, color: UIColor.label.withAlphaComponent(0.2), width: swatch.layer.borderWidth)
            swatch.translatesAutoresizingMaskIntoConstraints = false
            swatch.widthAnchor.constraint(equalToConstant: 16).isActive = true
            swatch.heightAnchor.constraint(equalToConstant: 16).isActive = true
            let hintRow = UIStackView(arrangedSubviews: [swatch, currentHintLabel])
            hintRow.alignment = .center
            hintRow.spacing = 8
            bodyStack.addArrangedSubview(hintRow)
        }

        // Selected slot header + move left/right
        slotTitleLabel.font = .preferredFont(forTextStyle: .headline)
        slotTitleLabel.adjustsFontForContentSizeCategory = true
        configureMoveButton(moveLeftBtn, symbol: "chevron.left", title: "前移") { [weak self] in
            self?.shiftSelected(by: -1)
        }
        configureMoveButton(moveRightBtn, symbol: "chevron.right", title: "后移") { [weak self] in
            self?.shiftSelected(by: 1)
        }
        let metaRow = UIStackView(arrangedSubviews: [slotTitleLabel, UIView(), moveLeftBtn, moveRightBtn])
        metaRow.alignment = .center
        metaRow.spacing = 8

        // Large swatch button -> opens UIColorPickerViewController
        swatchButton.layer.cornerRadius = 16
        swatchButton.layer.cornerCurve = .continuous
        swatchButton.layer.borderWidth = 1
        SFDesignTokens.setBorder(swatchButton, color: UIColor.separator, width: swatchButton.layer.borderWidth)
        swatchButton.heightAnchor.constraint(equalToConstant: 56).isActive = true
        swatchButton.accessibilityLabel = "打开系统取色器"
        swatchButton.accessibilityHint = "使用系统取色器修改当前色位草稿"
        swatchButton.addAction(UIAction { [weak self] _ in self?.openSystemColorPicker() }, for: .touchUpInside)

        let swatchCaption = SFGlassComponents.label("点按色块使用系统取色器", .caption1, color: .secondaryLabel)
        swatchCaption.textAlignment = .center

        // HEX input
        let hexLabel = SFGlassComponents.label("HEX", .subheadline, weight: .semibold, color: .secondaryLabel)
        hexLabel.widthAnchor.constraint(equalToConstant: 44).isActive = true
        SFDesignTokens.styleInput(hexField)
        hexField.placeholder = "#RRGGBB"
        hexField.autocapitalizationType = .allCharacters
        hexField.autocorrectionType = .no
        hexField.keyboardType = .asciiCapable
        hexField.accessibilityLabel = "十六进制颜色值"
        hexField.delegate = self
        hexField.addTarget(self, action: #selector(hexDidChange), for: .editingChanged)
        let hexRow = UIStackView(arrangedSubviews: [hexLabel, hexField])
        hexRow.alignment = .center
        hexRow.spacing = 10

        // RGB numeric inputs
        let rgbRow = UIStackView(arrangedSubviews: [
            makeRGBFieldRow(title: "R", field: rField, accessibility: "红色通道 0 到 255"),
            makeRGBFieldRow(title: "G", field: gField, accessibility: "绿色通道 0 到 255"),
            makeRGBFieldRow(title: "B", field: bField, accessibility: "蓝色通道 0 到 255")
        ])
        rgbRow.axis = .horizontal
        rgbRow.distribution = .fillEqually
        rgbRow.spacing = 10

        errorLabel.font = .preferredFont(forTextStyle: .caption1)
        errorLabel.adjustsFontForContentSizeCategory = true
        errorLabel.textColor = .systemRed
        errorLabel.numberOfLines = 0
        errorLabel.isHidden = true

        let editorInner = SFGlassComponents.vertical([
            metaRow,
            swatchButton,
            swatchCaption,
            hexRow,
            rgbRow,
            errorLabel
        ], gap: 12)
        bodyStack.addArrangedSubview(SFGlassComponents.card([SFGlassComponents.padded(editorInner, top: 14, leading: 16, bottom: 14, trailing: 16)]))

        // Reset defaults button (affects draft only until saved)
        let resetBtn = SFGlassComponents.action("恢复默认六色", icon: "arrow.counterclockwise") { [weak self] in
            self?.resetDraftToDefaults()
        }
        resetBtn.accessibilityHint = "仅重置当前草稿，点按保存后生效"
        bodyStack.addArrangedSubview(resetBtn)

        let toolbar = UIToolbar()
        toolbar.sizeToFit()
        toolbar.items = [
            UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil),
            UIBarButtonItem(title: "完成", style: .done, target: self, action: #selector(dismissKeyboard))
        ]
        [hexField, rField, gField, bField].forEach { $0.inputAccessoryView = toolbar }

        if isInline {
            view.accessibilityViewIsModal = false
            backdrop.removeFromSuperview()
            panel.removeFromSuperview()
            cancelBtn.removeFromSuperview()
            let picker = UIColorPickerViewController()
            picker.delegate = self
            picker.supportsAlpha = false
            addChild(picker)
            bodyStack.addArrangedSubview(picker.view)
            let pickerHeight = picker.view.heightAnchor.constraint(equalToConstant: 440)
            pickerHeight.priority = .defaultHigh
            pickerHeight.isActive = true
            picker.view.isHidden = true
            picker.didMove(toParent: self)
            inlinePicker = picker
            view.addSubview(header)
            view.addSubview(scroll)
            NSLayoutConstraint.activate([
                header.topAnchor.constraint(equalTo: view.topAnchor),
                header.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                header.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                scroll.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 8),
                scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                bodyStack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
                bodyStack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
                bodyStack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
                bodyStack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
                bodyStack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor)
            ])
            refreshUI()
            return
        }
        let safe = view.safeAreaLayoutGuide
        let widthC = panel.widthAnchor.constraint(equalToConstant: 500)
        widthC.priority = .defaultHigh
        let heightC = panel.heightAnchor.constraint(equalToConstant: 490)
        heightC.priority = .defaultHigh
        NSLayoutConstraint.activate([
            widthC, heightC,
            panel.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
            panel.centerYAnchor.constraint(equalTo: safe.centerYAnchor),
            panel.widthAnchor.constraint(lessThanOrEqualTo: safe.widthAnchor, constant: -24),
            panel.heightAnchor.constraint(lessThanOrEqualTo: safe.heightAnchor, constant: -24),
            panel.bottomAnchor.constraint(lessThanOrEqualTo: view.keyboardLayoutGuide.topAnchor, constant: -12),

            header.topAnchor.constraint(equalTo: panel.contentView.topAnchor, constant: 18),
            header.leadingAnchor.constraint(equalTo: panel.contentView.leadingAnchor, constant: 20),
            header.trailingAnchor.constraint(equalTo: panel.contentView.trailingAnchor, constant: -16),

            scroll.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 12),
            scroll.bottomAnchor.constraint(equalTo: panel.contentView.bottomAnchor, constant: -16),
            scroll.leadingAnchor.constraint(equalTo: panel.contentView.leadingAnchor, constant: 16),
            scroll.trailingAnchor.constraint(equalTo: panel.contentView.trailingAnchor, constant: -16),

            bodyStack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 4),
            bodyStack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -12),
            bodyStack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            bodyStack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            bodyStack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor)
        ])

        refreshUI()
    }

    override func accessibilityPerformEscape() -> Bool {
        if isInline { return false }
        dismiss(animated: true)
        return true
    }

    override var keyCommands: [UIKeyCommand]? {
        isInline ? nil : [SFGlassComponents.escapeKeyCommand(action: #selector(handleEscape))]
    }

    @objc private func handleEscape() { dismiss(animated: true) }
    @objc private func dismissKeyboard() { view.endEditing(true) }

    private func configureMoveButton(_ b: UIButton, symbol: String, title: String, action: @escaping () -> Void) {
        var cfg = UIButton.Configuration.gray()
        cfg.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold))
        cfg.title = title
        cfg.imagePadding = 4
        cfg.cornerStyle = .capsule
        cfg.baseForegroundColor = .label
        cfg.contentInsets = .init(top: 6, leading: 10, bottom: 6, trailing: 10)
        b.configuration = cfg
        b.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        b.addAction(UIAction { _ in action() }, for: .touchUpInside)
    }

    private func makeRGBFieldRow(title: String, field: UITextField, accessibility: String) -> UIView {
        let lbl = SFGlassComponents.label(title, .caption1, weight: .semibold, color: .secondaryLabel)
        SFDesignTokens.styleInput(field)
        field.keyboardType = .numberPad
        field.textAlignment = .center
        field.accessibilityLabel = accessibility
        field.delegate = self
        field.addTarget(self, action: #selector(rgbDidChange), for: .editingChanged)
        let stack = UIStackView(arrangedSubviews: [lbl, field])
        stack.axis = .vertical
        stack.spacing = 4
        return stack
    }

    private func rebuildSlotButtons() {
        slotsRow.arrangedSubviews.forEach {
            slotsRow.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        slotButtons.removeAll()
        for i in 0..<draftSlots.count {
            let b = SFDesignTokens.button()
            b.tag = i
            b.accessibilityTraits = .button
            b.heightAnchor.constraint(equalToConstant: 56).isActive = true

            let ring = UIView()
            ring.tag = 100
            ring.isUserInteractionEnabled = false
            ring.layer.cornerRadius = 21
            ring.translatesAutoresizingMaskIntoConstraints = false
            b.addSubview(ring)

            let dot = UIView()
            dot.tag = 101
            dot.isUserInteractionEnabled = false
            dot.layer.cornerRadius = 15
            dot.layer.borderWidth = 0.75
            dot.translatesAutoresizingMaskIntoConstraints = false
            b.addSubview(dot)

            let marker = UIView()
            marker.tag = 102
            marker.isUserInteractionEnabled = false
            marker.layer.cornerRadius = 2.5
            marker.backgroundColor = SFDesignTokens.brandAccent
            marker.translatesAutoresizingMaskIntoConstraints = false
            b.addSubview(marker)

            NSLayoutConstraint.activate([
                ring.centerXAnchor.constraint(equalTo: b.centerXAnchor),
                ring.centerYAnchor.constraint(equalTo: b.centerYAnchor, constant: -3),
                ring.widthAnchor.constraint(equalToConstant: 42),
                ring.heightAnchor.constraint(equalToConstant: 42),

                dot.centerXAnchor.constraint(equalTo: ring.centerXAnchor),
                dot.centerYAnchor.constraint(equalTo: ring.centerYAnchor),
                dot.widthAnchor.constraint(equalToConstant: 30),
                dot.heightAnchor.constraint(equalToConstant: 30),

                marker.centerXAnchor.constraint(equalTo: b.centerXAnchor),
                marker.topAnchor.constraint(equalTo: ring.bottomAnchor, constant: 4),
                marker.widthAnchor.constraint(equalToConstant: 10),
                marker.heightAnchor.constraint(equalToConstant: 5)
            ])

            b.addAction(UIAction { [weak self] _ in
                guard let self, self.draftSlots.indices.contains(i) else { return }
                self.selectedIndex = i
                self.clearError()
                self.refreshUI()
            }, for: .touchUpInside)

            let drag = UILongPressGestureRecognizer(target: self, action: #selector(handleSlotLongPress(_:)))
            drag.minimumPressDuration = 0.25
            b.addGestureRecognizer(drag)

            b.accessibilityCustomActions = [
                UIAccessibilityCustomAction(name: "编辑此色") { [weak self] _ in
                    self?.selectedIndex = i
                    self?.clearError()
                    self?.refreshUI()
                    return true
                },
                UIAccessibilityCustomAction(name: "向前移动") { [weak self] _ in
                    guard let self, i > 0 else { return false }
                    self.selectedIndex = i
                    self.shiftSelected(by: -1)
                    return true
                },
                UIAccessibilityCustomAction(name: "向后移动") { [weak self] _ in
                    guard let self, i < self.draftSlots.count - 1 else { return false }
                    self.selectedIndex = i
                    self.shiftSelected(by: 1)
                    return true
                }
            ]

            slotsRow.addArrangedSubview(b)
            slotButtons.append(b)
        }
    }

    private func refreshUI() {
        guard draftSlots.indices.contains(selectedIndex) else { return }
        for (i, b) in slotButtons.enumerated() where draftSlots.indices.contains(i) {
            let slot = draftSlots[i]
            let color = SFInkPaletteStore.color(from: slot.colorARGB)
            let isSelected = (i == selectedIndex)
            let isActiveBrush = (activeSlotID != nil && slot.id == activeSlotID)
            let isDropTarget = (dragTargetIndex == i && dragSourceIndex != nil && dragSourceIndex != i)

            if let ring = b.viewWithTag(100) {
                ring.layer.borderWidth = isDropTarget ? 2.5 : (isSelected ? 2.0 : 1.0)
                SFDesignTokens.setBorder(ring, color: isDropTarget || isSelected ? SFDesignTokens.brandAccent : .separator, width: ring.layer.borderWidth)
                ring.backgroundColor = isDropTarget ? SFDesignTokens.selectionFill : .clear
            }
            if let dot = b.viewWithTag(101) {
                dot.backgroundColor = color
                SFDesignTokens.setBorder(dot, color: UIColor.label.withAlphaComponent(0.18), width: dot.layer.borderWidth)
            }
            if let marker = b.viewWithTag(102) {
                marker.isHidden = !isActiveBrush
            }
            let hex = SFInkPaletteStore.formatHex(slot.colorARGB)
            b.accessibilityLabel = "色位 \(i + 1)，\(hex)"
            b.accessibilityValue = [isSelected ? "已选中编辑" : nil, isActiveBrush ? "当前笔色" : nil].compactMap { $0 }.joined(separator: "，")
        }

        let currentSlot = draftSlots[selectedIndex]
        let isActiveBrush = (activeSlotID != nil && currentSlot.id == activeSlotID)
        slotTitleLabel.text = isActiveBrush
            ? "色位 \(selectedIndex + 1) / 6 · 当前笔色"
            : "色位 \(selectedIndex + 1) / 6"

        moveLeftBtn.isEnabled = selectedIndex > 0
        moveRightBtn.isEnabled = selectedIndex < draftSlots.count - 1

        let color = SFInkPaletteStore.color(from: currentSlot.colorARGB)
        swatchButton.backgroundColor = color
        inlinePicker?.selectedColor = color
        SFDesignTokens.setBorder(swatchButton, color: UIColor.separator, width: swatchButton.layer.borderWidth)

        if !hasValidationError {
            syncFieldsFromCurrentSlot()
        }
        saveBtn.isEnabled = !hasValidationError
    }

    private func syncFieldsFromCurrentSlot() {
        guard draftSlots.indices.contains(selectedIndex) else { return }
        let argb = draftSlots[selectedIndex].colorARGB
        let (r, g, b) = SFInkPaletteStore.components(of: argb)
        isProgrammaticFieldUpdate = true
        hexField.text = SFInkPaletteStore.formatHex(argb)
        rField.text = "\(r)"
        gField.text = "\(g)"
        bField.text = "\(b)"
        isProgrammaticFieldUpdate = false
        clearError()
    }

    private func showError(_ message: String) {
        hasValidationError = true
        errorLabel.text = message
        errorLabel.isHidden = false
        saveBtn.isEnabled = false
    }

    private func clearError() {
        hasValidationError = false
        errorLabel.text = nil
        errorLabel.isHidden = true
        saveBtn.isEnabled = true
    }

    private func shiftSelected(by delta: Int) {
        let target = selectedIndex + delta
        guard draftSlots.indices.contains(target) else { return }
        draftSlots = SFInkPaletteStore.reorder(draftSlots, from: selectedIndex, to: target)
        selectedIndex = target
        refreshUI()
    }

    @objc private func handleSlotLongPress(_ gr: UILongPressGestureRecognizer) {
        guard let sourceView = gr.view as? UIButton else { return }
        let loc = gr.location(in: slotsRow)
        switch gr.state {
        case .began:
            dragSourceIndex = sourceView.tag
            selectedIndex = sourceView.tag
            dragTargetIndex = sourceView.tag
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            refreshUI()
        case .changed:
            if let hit = slotButtons.firstIndex(where: { $0.frame.contains(loc) }) {
                if dragTargetIndex != hit {
                    dragTargetIndex = hit
                    UISelectionFeedbackGenerator().selectionChanged()
                    refreshUI()
                }
            }
        case .ended:
            if let from = dragSourceIndex, let to = dragTargetIndex, from != to {
                draftSlots = SFInkPaletteStore.reorder(draftSlots, from: from, to: to)
                selectedIndex = to
            }
            dragSourceIndex = nil
            dragTargetIndex = nil
            refreshUI()
        default:
            dragSourceIndex = nil
            dragTargetIndex = nil
            refreshUI()
        }
    }

    @objc private func hexDidChange() {
        guard !isProgrammaticFieldUpdate else { return }
        guard let parsed = SFInkPaletteStore.parseHex(hexField.text ?? "") else {
            showError("HEX 格式无效，请输入 6 位十六进制颜色（如 #008899）。")
            return
        }
        draftSlots[selectedIndex].colorARGB = parsed
        let (r, g, b) = SFInkPaletteStore.components(of: parsed)
        isProgrammaticFieldUpdate = true
        rField.text = "\(r)"
        gField.text = "\(g)"
        bField.text = "\(b)"
        isProgrammaticFieldUpdate = false
        clearError()
        refreshUI()
    }

    @objc private func rgbDidChange() {
        guard !isProgrammaticFieldUpdate else { return }
        guard let r = SFInkPaletteStore.parseRGBComponent(rField.text ?? ""),
              let g = SFInkPaletteStore.parseRGBComponent(gField.text ?? ""),
              let b = SFInkPaletteStore.parseRGBComponent(bField.text ?? ""),
              let argb = SFInkPaletteStore.makeARGB(r: r, g: g, b: b) else {
            showError("RGB 各通道须为 0–255 之间的整数。")
            return
        }
        draftSlots[selectedIndex].colorARGB = argb
        isProgrammaticFieldUpdate = true
        hexField.text = SFInkPaletteStore.formatHex(argb)
        isProgrammaticFieldUpdate = false
        clearError()
        refreshUI()
    }

    func textFieldDidEndEditing(_ textField: UITextField) {
        if textField === hexField, let parsed = SFInkPaletteStore.parseHex(textField.text ?? "") {
            isProgrammaticFieldUpdate = true
            hexField.text = SFInkPaletteStore.formatHex(parsed)
            isProgrammaticFieldUpdate = false
        }
    }

    private func openSystemColorPicker() {
        if let picker = inlinePicker {
            picker.view.isHidden.toggle()
            if !picker.view.isHidden, let stack = picker.view.superview, let scroll = stack.superview as? UIScrollView {
                scroll.layoutIfNeeded()
                scroll.scrollRectToVisible(picker.view.convert(picker.view.bounds, to: scroll), animated: !UIAccessibility.isReduceMotionEnabled)
            }
            return
        }
        let picker = UIColorPickerViewController()
        picker.delegate = self
        picker.supportsAlpha = false
        picker.selectedColor = SFInkPaletteStore.color(from: draftSlots[selectedIndex].colorARGB)
        present(picker, animated: true)
    }

    func colorPickerViewControllerDidSelectColor(_ viewController: UIColorPickerViewController) {
        guard let argb = SFInkPaletteStore.argb(from: viewController.selectedColor, traitCollection: viewController.traitCollection) else {
            return
        }
        draftSlots[selectedIndex].colorARGB = argb
        clearError()
        syncFieldsFromCurrentSlot()
        refreshUI()
    }

    private func resetDraftToDefaults() {
        didResetDraft = true
        let defs = SFInkPaletteStore.defaultColors
        for i in 0..<draftSlots.count where defs.indices.contains(i) {
            draftSlots[i] = SFInkPaletteSlot(id: draftSlots[i].id, colorARGB: defs[i])
        }
        clearError()
        syncFieldsFromCurrentSlot()
        refreshUI()
    }

    private func saveAndDismiss() {
        guard !hasValidationError else { return }
        do {
            let result = try SFInkPaletteStore.commit(
                slots: draftSlots,
                expectedVersion: baseVersion,
                didResetDefaults: didResetDraft
            )
            let resolved = SFInkPaletteStore.resolveActiveColorAfterCommit(
                previousColor: currentBrushColorARGB,
                previousSlotID: activeSlotID,
                oldSlots: result.oldSlots,
                newSlots: result.newSlots,
                didResetDefaults: didResetDraft
            )
            onSaved?(result, resolved.color, resolved.slotID)
            if isInline {
                baseVersion = result.version
                didResetDraft = false
                activeSlotID = resolved.slotID
                view.endEditing(true)
                refreshUI()
                UIAccessibility.post(notification: .announcement, argument: "已保存画笔色板")
            } else {
                dismiss(animated: true)
            }
        } catch {
            showError(error.localizedDescription)
        }
    }
}
