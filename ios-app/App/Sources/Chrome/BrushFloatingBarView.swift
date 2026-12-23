import UIKit
import SFModel
import SFUIKitDesign

/// Movable single-layer 52pt capsule floating glass brush bar (Brief v2 §05).
/// Shares brush state, custom palette, pin preference, 4-slot quick actions, and B1 window recall
/// with `BrushQuickWheelView`.
@MainActor
final class BrushFloatingBarView: UIView, UIContextMenuInteractionDelegate, UIGestureRecognizerDelegate {
    let workspaceId: String

    private let capsuleGlass = SFGlassMaterialView(interactive: true, shape: .capsule)
    private let scrollView = UIScrollView()
    private let rowStack = UIStackView()

    // Group A (216pt): 6 ink circles OR 2 horizontal eraser capsules
    private let groupA = UIView()
    private var colorButtons: [UIButton] = []
    private var eraserModeButtons: [UIButton] = []

    // Group B (196pt): 5 horizontal tapered segments + 56pt monospaced readout
    private let groupB = UIView()
    private let segmentsView = BrushBarSegmentsView()
    private let readoutLabel = UILabel()
    private let segAccessibilityElement = UIAccessibilityElement()

    // Group C (176pt): 4 shared quick actions
    private let groupC = UIStackView()
    private var quickActionButtons: [UIButton] = []

    // Group D (88pt): Pin + Settings
    private let groupD = UIStackView()
    private let pinBtn = UIButton(type: .system)
    private let settingsBtn = UIButton(type: .system)

    // Collapsed 44pt bubble
    private let toggleBtn = UIButton(type: .system)

    private var brush = SFBrushState()
    private var paletteSlots: [SFInkPaletteSlot] = SFInkPaletteStore.loadSlots()
    private var quickSlots: [SFBrushQuickAction] = SFBrushControlPreferences.quickSlots()
    private var activeActionKinds = Set<SFFloatingWindowKind>()
    private var lastPrecisionEraserStep: Int = 2
    private var colorLongPressTriggered = false

    private(set) var isPinned = true
    private(set) var isExpanded = true
    private(set) var showQuickActions = true
    private(set) var showPinAndSettings = true

    private var draggingBar = false
    private var dragGrabOffset = CGPoint.zero
    private var preDragCenter = CGPoint.zero
    private var draggingWidth = false
    private var activeDragStep: Int?
    private let selectionHaptic = UISelectionFeedbackGenerator()
    private let impactHaptic = UIImpactFeedbackGenerator(style: .light)

    var onBrushChanged: ((SFBrushState) -> Void)?
    var onExpansionChanged: ((Bool) -> Void)?
    var onQuickAction: ((SFBrushQuickAction) -> Void)?
    var onOpenColorPicker: (() -> Void)?
    var onEditPaletteSlot: ((Int?) -> Void)?
    var onOpenPaperSettings: (() -> Void)?
    var onOpenAppSettings: (() -> Void)?
    var onRequestLayout: (() -> Void)?

    init(workspaceId: String) {
        self.workspaceId = workspaceId
        super.init(frame: CGRect(x: 0, y: 0, width: 748, height: SFBrushBarGeometry.barHeight))
        backgroundColor = .clear

        paletteSlots = SFInkPaletteStore.loadSlots()
        if UserDefaults.standard.object(forKey: SFBrushControlPreferences.pinnedKey) == nil {
            isPinned = true
        } else {
            isPinned = UserDefaults.standard.bool(forKey: SFBrushControlPreferences.pinnedKey)
        }
        isExpanded = isPinned
        showQuickActions = SFBrushControlPreferences.barShowsQuickActions()
        showPinAndSettings = SFBrushControlPreferences.barShowsPinAndSettings()

        capsuleGlass.frame = bounds
        capsuleGlass.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        capsuleGlass.accessibilityIdentifier = "brushBar.material"
        addSubview(capsuleGlass)

        scrollView.showsHorizontalScrollIndicator = true
        scrollView.showsVerticalScrollIndicator = false
        scrollView.alwaysBounceHorizontal = false
        scrollView.contentInsetAdjustmentBehavior = .never
        capsuleGlass.contentView.addSubview(scrollView)

        rowStack.axis = .horizontal
        rowStack.alignment = .center
        rowStack.spacing = 0
        scrollView.addSubview(rowStack)

        // Group A (fixed 216pt so other groups never jump in eraser mode)
        groupA.translatesAutoresizingMaskIntoConstraints = false
        groupA.widthAnchor.constraint(equalToConstant: SFBrushBarGeometry.groupAWidth).isActive = true
        groupA.heightAnchor.constraint(equalToConstant: SFBrushBarGeometry.barHeight).isActive = true

        // Group B (fixed 196pt: 5×28pt segment slots + 56pt readout)
        groupB.translatesAutoresizingMaskIntoConstraints = false
        groupB.widthAnchor.constraint(equalToConstant: SFBrushBarGeometry.groupBWidth).isActive = true
        groupB.heightAnchor.constraint(equalToConstant: SFBrushBarGeometry.barHeight).isActive = true
        segmentsView.frame = CGRect(x: 0, y: 0, width: SFBrushBarGeometry.segmentSlotWidth * 5, height: SFBrushBarGeometry.barHeight)
        segmentsView.isUserInteractionEnabled = true
        groupB.addSubview(segmentsView)

        let segTap = UITapGestureRecognizer(target: self, action: #selector(handleSegmentTap(_:)))
        segTap.allowedTouchTypes = [
            NSNumber(value: UITouch.TouchType.direct.rawValue),
            NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)
        ]
        segmentsView.addGestureRecognizer(segTap)

        let segPan = UIPanGestureRecognizer(target: self, action: #selector(handleSegmentPan(_:)))
        segPan.maximumNumberOfTouches = 1
        segPan.allowedTouchTypes = [
            NSNumber(value: UITouch.TouchType.direct.rawValue),
            NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)
        ]
        segPan.delegate = self
        segmentsView.addGestureRecognizer(segPan)

        readoutLabel.frame = CGRect(x: SFBrushBarGeometry.segmentSlotWidth * 5, y: 0, width: SFBrushBarGeometry.readoutWidth, height: SFBrushBarGeometry.barHeight)
        readoutLabel.textAlignment = .center
        readoutLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .bold)
        readoutLabel.textColor = .label
        groupB.addSubview(readoutLabel)

        // Group C (176pt: 4×44pt)
        groupC.axis = .horizontal
        groupC.alignment = .center
        groupC.distribution = .fillEqually
        groupC.translatesAutoresizingMaskIntoConstraints = false
        groupC.widthAnchor.constraint(equalToConstant: SFBrushBarGeometry.groupCWidth).isActive = true
        groupC.heightAnchor.constraint(equalToConstant: SFBrushBarGeometry.barHeight).isActive = true

        // Group D (88pt: 2×44pt)
        groupD.axis = .horizontal
        groupD.alignment = .center
        groupD.distribution = .fillEqually
        groupD.translatesAutoresizingMaskIntoConstraints = false
        groupD.widthAnchor.constraint(equalToConstant: SFBrushBarGeometry.groupDWidth).isActive = true
        groupD.heightAnchor.constraint(equalToConstant: SFBrushBarGeometry.barHeight).isActive = true

        pinBtn.accessibilityLabel = "固定画笔栏"
        pinBtn.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.setPinned(!self.isPinned)
        }, for: .touchUpInside)

        settingsBtn.setImage(UIImage(systemName: "gearshape.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .medium)), for: .normal)
        settingsBtn.tintColor = .secondaryLabel
        settingsBtn.accessibilityLabel = "画笔与颜色设置"
        settingsBtn.showsMenuAsPrimaryAction = true
        settingsBtn.menu = makeSettingsMenu()
        groupD.addArrangedSubview(pinBtn)
        groupD.addArrangedSubview(settingsBtn)

        // Collapsed 44pt bubble
        toggleBtn.frame = CGRect(x: 0, y: 0, width: SFBrushWheelGeometry.collapsedBubbleSize, height: SFBrushWheelGeometry.collapsedBubbleSize)
        toggleBtn.backgroundColor = .clear
        toggleBtn.layer.cornerRadius = SFBrushWheelGeometry.collapsedBubbleSize * 0.5
        SFDesignTokens.addGlass(to: toggleBtn, shape: .capsule, interactive: true)
        toggleBtn.accessibilityLabel = "展开悬浮玻璃栏"
        toggleBtn.addAction(UIAction { [weak self] _ in self?.setExpanded(true) }, for: .touchUpInside)
        toggleBtn.isHidden = true
        addSubview(toggleBtn)

        // Long-press outer capsule border to move anywhere (finger/pointer only; Pencil passes through).
        let borderLongPress = UILongPressGestureRecognizer(target: self, action: #selector(handleBorderLongPress(_:)))
        borderLongPress.minimumPressDuration = SFBrushBarGeometry.longPressDuration
        borderLongPress.allowableMovement = SFBrushBarGeometry.longPressMovementTolerance
        borderLongPress.allowedTouchTypes = [
            NSNumber(value: UITouch.TouchType.direct.rawValue),
            NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)
        ]
        borderLongPress.delegate = self
        addGestureRecognizer(borderLongPress)

        accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: "向上移动") { [weak self] _ in self?.nudge(dx: 0, dy: -48) ?? false },
            UIAccessibilityCustomAction(name: "向下移动") { [weak self] _ in self?.nudge(dx: 0, dy: 48) ?? false },
            UIAccessibilityCustomAction(name: "向左移动") { [weak self] _ in self?.nudge(dx: -48, dy: 0) ?? false },
            UIAccessibilityCustomAction(name: "向右移动") { [weak self] _ in self?.nudge(dx: 48, dy: 0) ?? false },
            UIAccessibilityCustomAction(name: "恢复位置") { [weak self] _ in
                guard let self else { return false }
                SFBrushControlPreferences.resetBarPosition(workspaceId: self.workspaceId)
                return true
            }
        ]

        rebuildGroupA()
        rebuildGroupC()
        rebuildRowStack()
        refreshPinButton()
        refreshVisuals()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    var activeSeparatorCount: Int {
        SFBrushBarGeometry.separatorCount(showQuick: showQuickActions, showPinSettings: showPinAndSettings)
    }

    func reloadPalette() {
        paletteSlots = SFInkPaletteStore.loadSlots()
        rebuildGroupA()
        refreshVisuals()
    }

    func reloadPreferences() {
        paletteSlots = SFInkPaletteStore.loadSlots()
        isPinned = UserDefaults.standard.object(forKey: SFBrushControlPreferences.pinnedKey) == nil
            ? true
            : UserDefaults.standard.bool(forKey: SFBrushControlPreferences.pinnedKey)
        showQuickActions = SFBrushControlPreferences.barShowsQuickActions()
        showPinAndSettings = SFBrushControlPreferences.barShowsPinAndSettings()
        quickSlots = SFBrushControlPreferences.quickSlots()
        rebuildGroupA()
        rebuildGroupC()
        rebuildRowStack()
        refreshPinButton()
        refreshQuickActionHighlights()
        refreshVisuals()
        onRequestLayout?()
    }

    func setExpanded(_ expanded: Bool) {
        guard isExpanded != expanded else { return }
        isExpanded = expanded
        capsuleGlass.isHidden = !expanded
        toggleBtn.isHidden = expanded
        onExpansionChanged?(expanded)
        onRequestLayout?()
    }

    func setPinned(_ pinned: Bool) {
        isPinned = pinned
        UserDefaults.standard.set(pinned, forKey: SFBrushControlPreferences.pinnedKey)
        refreshPinButton()
        if !isHidden {
            setExpanded(pinned)
        }
    }

    func setActiveQuickActionKinds(_ kinds: Set<SFFloatingWindowKind>) {
        guard activeActionKinds != kinds else { return }
        activeActionKinds = kinds
        refreshQuickActionHighlights()
    }

    /// Updates bar frame inside `safe` without overwriting a user-saved normalized center.
    func fit(in safe: CGRect) {
        guard !draggingBar, safe.width > 0, safe.height > 0 else { return }
        if !isExpanded {
            let size = CGSize(width: SFBrushWheelGeometry.collapsedBubbleSize, height: SFBrushWheelGeometry.collapsedBubbleSize)
            let saved = SFBrushControlPreferences.loadBarNormalizedCenter(workspaceId: workspaceId)
            let targetCenter = saved.map { SFBrushBarGeometry.denormalizeCenter($0, barSize: size, within: safe) }
                ?? SFBrushBarGeometry.defaultCenter(barSize: size, within: safe)
            frame = CGRect(x: targetCenter.x - size.width * 0.5, y: targetCenter.y - size.height * 0.5, width: size.width, height: size.height)
            toggleBtn.frame = bounds
            return
        }

        let naturalW = SFBrushBarGeometry.naturalWidth(showQuick: showQuickActions, showPinSettings: showPinAndSettings)
        let maxW = max(120, safe.width - 16)
        let barW = min(naturalW, maxW)
        let size = CGSize(width: barW, height: SFBrushBarGeometry.barHeight)
        let saved = SFBrushControlPreferences.loadBarNormalizedCenter(workspaceId: workspaceId)
        let targetCenter = saved.map { SFBrushBarGeometry.denormalizeCenter($0, barSize: size, within: safe) }
            ?? SFBrushBarGeometry.defaultCenter(barSize: size, within: safe)
        frame = CGRect(x: targetCenter.x - barW * 0.5, y: targetCenter.y - size.height * 0.5, width: barW, height: size.height)
        capsuleGlass.frame = bounds
        if !SFDesignTokens.usesNativeGlass {
            SFDesignTokens.configureGlassShape(capsuleGlass, shape: .capsule)
        }
        let sidePad: CGFloat = barW < naturalW ? 8 : SFBrushBarGeometry.sidePadding
        scrollView.frame = CGRect(x: sidePad, y: 0, width: max(0, barW - sidePad * 2), height: bounds.height)
        let contentW = naturalW - SFBrushBarGeometry.sidePadding * 2
        rowStack.frame = CGRect(x: 0, y: 0, width: contentW, height: bounds.height)
        scrollView.contentSize = CGSize(width: contentW, height: bounds.height)
    }

    /// Syncs brush state WITHOUT ever quantizing continuous `brush.width`.
    func syncBrush(_ newBrush: SFBrushState, allowedByLayout: Bool = true) {
        let toolChanged = brush.tool != newBrush.tool
        brush = newBrush
        if newBrush.tool == .eraser && newBrush.eraserMode == SFEraserMode.precision.rawValue {
            lastPrecisionEraserStep = SFBrushWidthScale.nearestStepIndex(for: newBrush.width, tool: .eraser)
        }
        let visibleForTool = allowedByLayout && [.pen, .pencil, .highlighter, .eraser].contains(newBrush.tool)
        isHidden = !visibleForTool
        if !visibleForTool && isExpanded {
            capsuleGlass.isHidden = true
            toggleBtn.isHidden = false
            isExpanded = false
        } else if visibleForTool && isPinned && !isExpanded {
            capsuleGlass.isHidden = false
            toggleBtn.isHidden = true
            isExpanded = true
        }
        if toolChanged { rebuildGroupA() }
        refreshVisuals()
    }

    func addCustomColor(_ color: UIColor) {
        _ = color
        reloadPalette()
        onEditPaletteSlot?(nil)
    }

    func resetPalette() {
        try? SFInkPaletteStore.commit(slots: SFInkPaletteStore.defaultSlots(), didResetDefaults: true)
        reloadPalette()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        refreshPinButton()
        refreshQuickActionHighlights()
        refreshVisuals()
    }

    // MARK: - Subview Building

    private func rebuildRowStack() {
        rowStack.arrangedSubviews.forEach {
            rowStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        rowStack.addArrangedSubview(groupA)
        rowStack.addArrangedSubview(makeSeparatorSlot())
        rowStack.addArrangedSubview(groupB)
        if showQuickActions {
            rowStack.addArrangedSubview(makeSeparatorSlot())
            rowStack.addArrangedSubview(groupC)
        }
        groupC.isHidden = !showQuickActions
        groupC.accessibilityElementsHidden = !showQuickActions
        if showPinAndSettings {
            rowStack.addArrangedSubview(makeSeparatorSlot())
            rowStack.addArrangedSubview(groupD)
        }
        groupD.isHidden = !showPinAndSettings
        groupD.accessibilityElementsHidden = !showPinAndSettings
    }

    private func makeSeparatorSlot() -> UIView {
        let holder = UIView()
        holder.translatesAutoresizingMaskIntoConstraints = false
        holder.widthAnchor.constraint(equalToConstant: SFBrushBarGeometry.groupGap).isActive = true
        holder.heightAnchor.constraint(equalToConstant: SFBrushBarGeometry.barHeight).isActive = true
        let line = UIView()
        line.backgroundColor = UIColor.separator.resolvedColor(with: traitCollection)
        line.translatesAutoresizingMaskIntoConstraints = false
        holder.addSubview(line)
        NSLayoutConstraint.activate([
            line.centerXAnchor.constraint(equalTo: holder.centerXAnchor),
            line.centerYAnchor.constraint(equalTo: holder.centerYAnchor),
            line.widthAnchor.constraint(equalToConstant: max(0.75, 1.0 / max(1, traitCollection.displayScale))),
            line.heightAnchor.constraint(equalToConstant: SFBrushBarGeometry.separatorHeight)
        ])
        return holder
    }

    private func rebuildGroupA() {
        groupA.subviews.forEach { $0.removeFromSuperview() }
        colorButtons.removeAll()
        eraserModeButtons.removeAll()

        if brush.tool == .eraser {
            let modes: [(String, UInt8, String)] = [("整笔", SFEraserMode.stroke.rawValue, "整笔擦除"), ("局部", SFEraserMode.precision.rawValue, "局部擦除")]
            for (i, item) in modes.enumerated() {
                let b = UIButton(type: .system)
                b.setTitle(item.0, for: .normal)
                b.titleLabel?.font = .systemFont(ofSize: 13, weight: .semibold)
                b.frame = CGRect(x: 16 + CGFloat(i) * 96, y: 9, width: 88, height: 34)
                b.layer.cornerRadius = 17
                b.layer.cornerCurve = .continuous
                b.layer.borderWidth = 1.2
                b.backgroundColor = .clear
                b.accessibilityLabel = item.2
                b.tag = Int(item.1)
                b.addAction(UIAction { [weak self] _ in
                    guard let self else { return }
                    self.brush.eraserMode = item.1
                    self.refreshVisuals()
                    self.onBrushChanged?(self.brush)
                    if !self.isPinned { self.setExpanded(false) }
                }, for: .touchUpInside)
                groupA.addSubview(b)
                eraserModeButtons.append(b)
            }
        } else {
            let names = ["墨黑", "蓝色", "红色", "绿色", "紫色", "橙色"]
            let slotW: CGFloat = 36
            let outerD = SFBrushWheelGeometry.outerDiameter
            let coreD = SFBrushWheelGeometry.inkCoreDiameter
            for i in 0..<min(6, paletteSlots.count) {
                let argb = paletteSlots[i].colorARGB
                let b = UIButton(type: .system)
                b.bounds = CGRect(x: 0, y: 0, width: outerD, height: outerD)
                b.center = CGPoint(x: slotW * (CGFloat(i) + 0.5), y: SFBrushBarGeometry.barHeight * 0.5)
                b.layer.cornerRadius = outerD * 0.5
                b.layer.borderWidth = 1.2
                b.backgroundColor = .clear
                b.accessibilityIdentifier = "bar.color.\(i)"

                let core = UIView()
                core.isUserInteractionEnabled = false
                core.backgroundColor = Self.color(argb: argb)
                core.layer.cornerRadius = coreD * 0.5
                core.frame = CGRect(x: (outerD - coreD) * 0.5, y: (outerD - coreD) * 0.5, width: coreD, height: coreD)
                core.layer.borderWidth = 0.5
                core.layer.borderColor = UIColor.label.withAlphaComponent(0.14).cgColor
                b.addSubview(core)

                let name = SFDesignTokens.inkPalette.firstIndex(of: argb).map { names[$0] }
                b.accessibilityLabel = name ?? String(format: "自定义颜色 #%06X", argb & 0xFFFFFF)
                b.accessibilityHint = "轻点选色，长按编辑此色位"
                b.accessibilityCustomActions = [
                    UIAccessibilityCustomAction(name: "编辑此色") { [weak self] _ in
                        self?.onEditPaletteSlot?(i)
                        return true
                    }
                ]
                b.tag = Int(bitPattern: UInt(argb))
                b.addAction(UIAction { [weak self] _ in
                    guard let self else { return }
                    if self.colorLongPressTriggered {
                        self.colorLongPressTriggered = false
                        return
                    }
                    self.brush.colorARGB = argb
                    self.refreshVisuals()
                    self.onBrushChanged?(self.brush)
                    if !self.isPinned { self.setExpanded(false) }
                }, for: .touchUpInside)
                let editLP = UILongPressGestureRecognizer(target: self, action: #selector(handleBarColorLongPress(_:)))
                editLP.minimumPressDuration = 0.4
                editLP.cancelsTouchesInView = true
                editLP.allowedTouchTypes = [
                    NSNumber(value: UITouch.TouchType.direct.rawValue),
                    NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)
                ]
                editLP.delegate = self
                b.addGestureRecognizer(editLP)
                groupA.addSubview(b)
                colorButtons.append(b)
            }
        }
    }

    private func rebuildGroupC() {
        groupC.arrangedSubviews.forEach {
            groupC.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        quickActionButtons.removeAll()
        let iconCfg = UIImage.SymbolConfiguration(pointSize: SFBrushWheelGeometry.innerIconSize, weight: .semibold)
        for i in 0..<4 {
            let action = quickSlots[i]
            let b = UIButton(type: .system)
            b.accessibilityLabel = action.displayName
            b.accessibilityHint = "轻点打开或召回，长按替换快捷动作"
            b.tag = 700 + i

            let ring = UIView()
            ring.tag = 900
            ring.isUserInteractionEnabled = false
            ring.layer.cornerRadius = 16
            ring.layer.borderWidth = 1.2
            ring.translatesAutoresizingMaskIntoConstraints = false
            b.addSubview(ring)
            NSLayoutConstraint.activate([
                ring.centerXAnchor.constraint(equalTo: b.centerXAnchor),
                ring.centerYAnchor.constraint(equalTo: b.centerYAnchor),
                ring.widthAnchor.constraint(equalToConstant: 32),
                ring.heightAnchor.constraint(equalToConstant: 32)
            ])
            b.setImage(UIImage(systemName: action.sfSymbolName, withConfiguration: iconCfg), for: .normal)
            b.addAction(UIAction { [weak self] _ in
                guard let self, self.quickSlots.indices.contains(i) else { return }
                self.onQuickAction?(self.quickSlots[i])
            }, for: .touchUpInside)
            b.addInteraction(UIContextMenuInteraction(delegate: self))
            groupC.addArrangedSubview(b)
            quickActionButtons.append(b)
        }
    }

    private func refreshQuickActionHighlights() {
        for (i, b) in quickActionButtons.enumerated() where quickSlots.indices.contains(i) {
            let action = quickSlots[i]
            let active = activeActionKinds.contains(action.windowKind)
            let tint = active ? SFDesignTokens.brandAccent : UIColor.label.withAlphaComponent(0.78)
            let border = active ? SFDesignTokens.brandAccent : UIColor.separator
            b.tintColor = tint
            b.viewWithTag(900)?.layer.borderColor = border.resolvedColor(with: traitCollection).cgColor
            b.accessibilityValue = active ? "已打开" : "未打开"
        }
    }

    private func refreshPinButton() {
        let cfg = UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold)
        pinBtn.setImage(UIImage(systemName: isPinned ? "pin.fill" : "pin", withConfiguration: cfg), for: .normal)
        pinBtn.tintColor = isPinned ? SFDesignTokens.brandAccent : .secondaryLabel
        pinBtn.accessibilityValue = isPinned ? "已固定" : "未固定"
    }

    private func makeSettingsMenu() -> UIMenu {
        UIMenu(title: "画笔与色板", children: [
            UIAction(title: "编辑六色", image: UIImage(systemName: "eyedropper")) { [weak self] _ in
                if let cb = self?.onEditPaletteSlot { cb(nil) }
                else { self?.onOpenColorPicker?() }
            },
            UIAction(title: "纸张与底纸设置", image: UIImage(systemName: "doc.richtext")) { [weak self] _ in
                self?.onOpenPaperSettings?()
            },
            UIAction(title: "应用设置…", image: UIImage(systemName: "gearshape.fill")) { [weak self] _ in
                self?.onOpenAppSettings?()
            },
            UIAction(title: "收起悬浮玻璃栏", image: UIImage(systemName: "chevron.down")) { [weak self] _ in
                self?.setPinned(false)
            }
        ])
    }

    @objc private func handleBarColorLongPress(_ gr: UILongPressGestureRecognizer) {
        guard gr.state == .began, !scrollView.isDragging, let btn = gr.view as? UIButton else { return }
        let idx = btn.accessibilityIdentifier.flatMap { Int($0.replacingOccurrences(of: "bar.color.", with: "")) }
        colorLongPressTriggered = true
        impactHaptic.impactOccurred()
        if let cb = onEditPaletteSlot {
            cb(idx)
        } else {
            onOpenColorPicker?()
        }
    }

    private func refreshVisuals() {
        let isEraser = brush.tool == .eraser
        let isStrokeEraser = isEraser && brush.eraserMode == SFEraserMode.stroke.rawValue
        let (minW, maxW) = SFBrushWidthScale.range(for: brush.tool)
        let clamped = max(minW, min(maxW, brush.width))
        let displayStep = isStrokeEraser ? lastPrecisionEraserStep : SFBrushWidthScale.nearestStepIndex(for: clamped, tool: brush.tool)
        let tint = isEraser ? SFDesignTokens.brandAccent : Self.color(argb: brush.colorARGB)

        segmentsView.activeStep = displayStep
        segmentsView.activeTint = tint
        segmentsView.isDisabled = isStrokeEraser
        segmentsView.setNeedsDisplay()
        readoutLabel.text = isStrokeEraser ? "整笔" : String(format: "%.1f px", clamped)
        readoutLabel.alpha = isStrokeEraser ? 0.5 : 1.0

        for b in colorButtons {
            let selected = UInt32(truncatingIfNeeded: b.tag) == brush.colorARGB
            b.accessibilityTraits = selected ? [.button, .selected] : .button
            b.layer.borderColor = selected
                ? Self.color(argb: brush.colorARGB).cgColor
                : UIColor.separator.resolvedColor(with: traitCollection).cgColor
        }
        for b in eraserModeButtons {
            let selected = b.tag == Int(brush.eraserMode)
            b.accessibilityTraits = selected ? [.button, .selected] : .button
            b.layer.borderColor = (selected ? SFDesignTokens.brandAccent : UIColor.separator).resolvedColor(with: traitCollection).cgColor
            b.setTitleColor(selected ? SFDesignTokens.brandAccent : .label, for: .normal)
        }

        // Collapsed bubble icon
        if isEraser {
            toggleBtn.setImage(UIImage(systemName: "eraser.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .semibold)), for: .normal)
            toggleBtn.tintColor = SFDesignTokens.brandAccent
        } else {
            let dot = UIGraphicsImageRenderer(size: CGSize(width: 22, height: 22)).image { ctx in
                tint.setFill()
                ctx.cgContext.fillEllipse(in: CGRect(x: 1, y: 1, width: 20, height: 20))
                UIColor.label.withAlphaComponent(0.16).setStroke()
                ctx.cgContext.setLineWidth(1)
                ctx.cgContext.strokeEllipse(in: CGRect(x: 1, y: 1, width: 20, height: 20))
            }.withRenderingMode(.alwaysOriginal)
            toggleBtn.setImage(dot, for: .normal)
        }
    }

    // MARK: - Thickness Segments Interaction

    private func commitStep(_ step: Int) {
        if brush.tool == .eraser {
            lastPrecisionEraserStep = step
        }
        brush.width = SFBrushWidthScale.value(at: step, tool: brush.tool)
        selectionHaptic.selectionChanged()
        refreshVisuals()
        onBrushChanged?(brush)
    }

    private func stepIndex(forX x: CGFloat) -> Int {
        max(0, min(4, Int(floor(x / SFBrushBarGeometry.segmentSlotWidth))))
    }

    @objc private func handleSegmentTap(_ gr: UITapGestureRecognizer) {
        guard !(brush.tool == .eraser && brush.eraserMode == SFEraserMode.stroke.rawValue) else { return }
        let idx = stepIndex(forX: gr.location(in: segmentsView).x)
        commitStep(idx)
        if !isPinned { setExpanded(false) }
    }

    @objc private func handleSegmentPan(_ gr: UIPanGestureRecognizer) {
        let isStrokeEraser = brush.tool == .eraser && brush.eraserMode == SFEraserMode.stroke.rawValue
        let x = gr.location(in: segmentsView).x
        switch gr.state {
        case .began:
            guard !isStrokeEraser else { return }
            draggingWidth = true
            selectionHaptic.prepare()
            let cur = SFBrushWidthScale.nearestStepIndex(for: brush.width, tool: brush.tool)
            let idx = stepIndex(forX: x)
            activeDragStep = idx
            if idx != cur { commitStep(idx) }
        case .changed:
            guard draggingWidth else { return }
            let idx = stepIndex(forX: x)
            if idx != activeDragStep {
                activeDragStep = idx
                commitStep(idx)
            }
        case .ended:
            let was = draggingWidth
            draggingWidth = false
            activeDragStep = nil
            if was && !isPinned { setExpanded(false) }
        default:
            draggingWidth = false
            activeDragStep = nil
        }
    }

    // MARK: - Long-Press Border Drag

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if let lp = gestureRecognizer as? UILongPressGestureRecognizer, lp.view === self {
            guard isExpanded else { return false }
            let pt = touch.location(in: self)
            // Keep border drag strictly on outer capsule border; color buttons handle their own edit long-press.
            return SFBrushBarGeometry.isPointOnCapsuleBorder(pt, size: bounds.size)
        }
        return true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        false
    }

    @objc private func handleBorderLongPress(_ gr: UILongPressGestureRecognizer) {
        guard let host = superview else { return }
        let safe = host.safeAreaLayoutGuide.layoutFrame
        let finger = gr.location(in: host)
        switch gr.state {
        case .began:
            draggingBar = true
            preDragCenter = center
            dragGrabOffset = CGPoint(x: center.x - finger.x, y: center.y - finger.y)
            impactHaptic.impactOccurred()
        case .changed:
            guard draggingBar else { return }
            let proposed = CGPoint(x: finger.x + dragGrabOffset.x, y: finger.y + dragGrabOffset.y)
            center = SFBrushBarGeometry.clampCenter(proposed, barSize: bounds.size, within: safe)
        case .ended:
            guard draggingBar else { return }
            draggingBar = false
            let clamped = SFBrushBarGeometry.clampCenter(center, barSize: bounds.size, within: safe)
            center = clamped
            let norm = SFBrushBarGeometry.normalizeCenter(clamped, barSize: bounds.size, within: safe)
            SFBrushControlPreferences.saveBarNormalizedCenter(norm, workspaceId: workspaceId)
        default:
            if draggingBar {
                draggingBar = false
                center = preDragCenter
            }
        }
    }

    private func nudge(dx: CGFloat, dy: CGFloat) -> Bool {
        guard let host = superview else { return false }
        let safe = host.safeAreaLayoutGuide.layoutFrame
        let next = SFBrushBarGeometry.clampCenter(CGPoint(x: center.x + dx, y: center.y + dy), barSize: bounds.size, within: safe)
        center = next
        let norm = SFBrushBarGeometry.normalizeCenter(next, barSize: bounds.size, within: safe)
        SFBrushControlPreferences.saveBarNormalizedCenter(norm, workspaceId: workspaceId)
        return true
    }

    // MARK: - UIContextMenuInteractionDelegate (Long-press slot swap)

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        guard let btn = interaction.view as? UIButton else { return nil }
        let idx = btn.tag - 700
        guard quickSlots.indices.contains(idx) else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            guard let self else { return nil }
            let current = self.quickSlots[idx]
            return UIMenu(title: "替换快捷动作", children: SFBrushQuickAction.allCases.map { candidate in
                UIAction(
                    title: candidate.displayName,
                    image: UIImage(systemName: candidate.sfSymbolName),
                    state: candidate == current ? .on : .off
                ) { [weak self] _ in
                    guard let self else { return }
                    self.quickSlots = SFBrushControlPreferences.setQuickSlot(idx, to: candidate)
                    self.rebuildGroupC()
                    self.refreshQuickActionHighlights()
                }
            })
        }
    }

    private static func color(argb: UInt32) -> UIColor {
        UIColor(
            red: CGFloat((argb >> 16) & 0xFF) / 255.0,
            green: CGFloat((argb >> 8) & 0xFF) / 255.0,
            blue: CGFloat(argb & 0xFF) / 255.0,
            alpha: 1.0
        )
    }
}

private final class BrushBarSegmentsView: UIView {
    var activeStep: Int = 1
    var activeTint: UIColor = SFDesignTokens.brandAccent
    var isDisabled: Bool = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let inactive = UIColor.secondaryLabel.resolvedColor(with: traitCollection).withAlphaComponent(0.24)
        let cy = rect.midY
        ctx.saveGState()
        ctx.setAlpha(isDisabled ? 0.28 : 1.0)
        ctx.setLineCap(.round)
        for i in 0..<5 {
            let w = SFBrushWidthScale.graphicWidths[i]
            let halfCap = w * 0.5
            let slotMid = SFBrushBarGeometry.segmentSlotWidth * (CGFloat(i) + 0.5)
            // Keep total rendered length (including round caps) at 22pt -> visible gap 6pt!
            let lineLen = max(2, SFBrushBarGeometry.segmentTotalLength - w)
            let x1 = slotMid - lineLen * 0.5
            let x2 = slotMid + lineLen * 0.5
            let filled = !isDisabled && i <= activeStep
            ctx.setStrokeColor((filled ? activeTint : inactive).cgColor)
            ctx.setLineWidth(w)
            ctx.move(to: CGPoint(x: x1, y: cy))
            ctx.addLine(to: CGPoint(x: x2, y: cy))
            ctx.strokePath()
            _ = halfCap
        }
        ctx.restoreGState()
    }
}
