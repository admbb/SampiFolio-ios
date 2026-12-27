import UIKit
import SFModel
import SFUIKitDesign

/// Movable single-layer 52pt capsule floating glass brush bar (Brief v2 §05).
/// Shares brush state, custom palette, pin preference, 4-slot quick actions, and B1 window recall
/// with `BrushQuickWheelView`.
@MainActor
final class BrushFloatingBarView: UIView, UIContextMenuInteractionDelegate, UIGestureRecognizerDelegate {
    let workspaceId: String

    private let capsuleGlass = SFGlassMaterialView(interactive: false, shape: .capsule)
    private let scrollView = UIScrollView()
    private let rowStack = UIStackView()

    // Group A (216×52 H, 52×216 V colors / 52×72 V eraser)
    private let groupA = UIView()
    private var groupAWidthConstraint: NSLayoutConstraint!
    private var groupAHeightConstraint: NSLayoutConstraint!
    private var colorButtons: [UIButton] = []
    private var eraserModeButtons: [UIButton] = []
    private var clearPageButton: UIButton?

    // Group B (196×52 H, 52×164 V): 5 segments + monospaced readout
    private let groupB = UIView()
    private var groupBWidthConstraint: NSLayoutConstraint!
    private var groupBHeightConstraint: NSLayoutConstraint!
    private let segmentsView = BrushBarSegmentsView()
    private let readoutLabel = UILabel()
    private let segAccessibilityElement = UIAccessibilityElement()

    // Group C (176×52 H, 52×176 V): 4 shared quick actions
    private let groupC = UIStackView()
    private var groupCWidthConstraint: NSLayoutConstraint!
    private var groupCHeightConstraint: NSLayoutConstraint!
    private var quickActionButtons: [UIButton] = []

    // Group D (88×52 H, 52×88 V): Pin + Settings
    private let groupD = UIStackView()
    private var groupDWidthConstraint: NSLayoutConstraint!
    private var groupDHeightConstraint: NSLayoutConstraint!
    private let pinBtn = SFDesignTokens.floatingButton()
    private let settingsBtn = SFDesignTokens.floatingButton()

    // Collapsed 44pt bubble
    private let toggleBtn = SFDesignTokens.floatingButton()
    private var toggleGlass: UIVisualEffectView!
    private let toggleForeground = CollapsedBrushForegroundView()

    var toggleButtonForTesting: UIButton { toggleBtn }
    var toggleGlassForTesting: UIVisualEffectView { toggleGlass }
    var toggleDotViewForTesting: UIView { toggleForeground.dotView }
    var toggleEraserIconForTesting: UIImageView { toggleForeground.eraserImageView }

    private var brush = SFBrushState()
    private var paletteSlots: [SFInkPaletteSlot] = SFInkPaletteStore.loadSlots()
    private var quickSlots: [SFBrushQuickAction] = SFBrushControlPreferences.quickSlots()
    private var activeActionKinds = Set<SFFloatingWindowKind>()
    private var collapsedActionKinds = Set<SFFloatingWindowKind>()
    private var lastPrecisionEraserStep: Int = 2
    private var colorLongPressTriggered = false

    private(set) var isPinned = true
    private(set) var isExpanded = true
    private(set) var showQuickActions = true
    private(set) var showPinAndSettings = true
    private(set) var orientation: SFBrushBarOrientation = .horizontal
    var isVertical: Bool { orientation == .vertical }
    private var bottomRight = CGRect.zero
    private var rotating = false
    private var reachedThreshold = false
    private let outline = CAShapeLayer()
    private let guides = CAShapeLayer()
    private let angleLabel = UILabel()
    private var snapEnabled = true
    private var lastSafeRect: CGRect = .zero
    private var temporarilyCollapsed = false

    private var draggingBar = false
    private var dragGrabOffset = CGPoint.zero
    private var preDragCenter = CGPoint.zero
    private var draggingWidth = false
    private var activeDragStep: Int?
    private let selectionHaptic = UISelectionFeedbackGenerator()
    private let impactHaptic = UIImpactFeedbackGenerator(style: .light)

    var onBrushChanged: ((SFBrushState) -> Void)?
    var onClearCurrentPage: (() -> Void)?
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
        orientation = SFBrushControlPreferences.loadBarOrientation(workspaceId: workspaceId)
        snapEnabled = SFBrushControlPreferences.edgeSnapEnabled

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

        // Group A (mutable H/V dimensions)
        groupA.translatesAutoresizingMaskIntoConstraints = false
        groupAWidthConstraint = groupA.widthAnchor.constraint(equalToConstant: SFBrushBarGeometry.groupAWidth)
        groupAHeightConstraint = groupA.heightAnchor.constraint(equalToConstant: SFBrushBarGeometry.barHeight)
        groupAWidthConstraint.isActive = true
        groupAHeightConstraint.isActive = true

        // Group B (mutable H/V dimensions: 5×28pt segment slots + readout)
        groupB.translatesAutoresizingMaskIntoConstraints = false
        groupBWidthConstraint = groupB.widthAnchor.constraint(equalToConstant: SFBrushBarGeometry.groupBWidth)
        groupBHeightConstraint = groupB.heightAnchor.constraint(equalToConstant: SFBrushBarGeometry.barHeight)
        groupBWidthConstraint.isActive = true
        groupBHeightConstraint.isActive = true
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

        // Group C (mutable H/V: 4×44pt)
        groupC.axis = .horizontal
        groupC.alignment = .center
        groupC.distribution = .fillEqually
        groupC.translatesAutoresizingMaskIntoConstraints = false
        groupCWidthConstraint = groupC.widthAnchor.constraint(equalToConstant: SFBrushBarGeometry.groupCWidth)
        groupCHeightConstraint = groupC.heightAnchor.constraint(equalToConstant: SFBrushBarGeometry.barHeight)
        groupCWidthConstraint.isActive = true
        groupCHeightConstraint.isActive = true

        // Group D (mutable H/V: 2×44pt)
        groupD.axis = .horizontal
        groupD.alignment = .center
        groupD.distribution = .fillEqually
        groupD.translatesAutoresizingMaskIntoConstraints = false
        groupDWidthConstraint = groupD.widthAnchor.constraint(equalToConstant: SFBrushBarGeometry.groupDWidth)
        groupDHeightConstraint = groupD.heightAnchor.constraint(equalToConstant: SFBrushBarGeometry.barHeight)
        groupDWidthConstraint.isActive = true
        groupDHeightConstraint.isActive = true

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
        toggleBtn.configuration = nil
        toggleBtn.setImage(nil, for: .normal)
        toggleBtn.layer.cornerRadius = SFBrushWheelGeometry.collapsedBubbleSize * 0.5
        let glass = SFDesignTokens.addGlass(to: toggleBtn, shape: .capsule, interactive: false)
        self.toggleGlass = glass
        toggleForeground.translatesAutoresizingMaskIntoConstraints = false
        glass.contentView.addSubview(toggleForeground)
        NSLayoutConstraint.activate([
            toggleForeground.topAnchor.constraint(equalTo: glass.contentView.topAnchor),
            toggleForeground.bottomAnchor.constraint(equalTo: glass.contentView.bottomAnchor),
            toggleForeground.leadingAnchor.constraint(equalTo: glass.contentView.leadingAnchor),
            toggleForeground.trailingAnchor.constraint(equalTo: glass.contentView.trailingAnchor)
        ])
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
        let twist = UIRotationGestureRecognizer(target: self, action: #selector(handleRotation(_:)))
        twist.allowedTouchTypes = borderLongPress.allowedTouchTypes
        twist.delegate = self
        addGestureRecognizer(twist)
        scrollView.panGestureRecognizer.maximumNumberOfTouches = 1
        outline.lineDashPattern = [6, 4]
        outline.lineWidth = 2
        outline.fillColor = UIColor.clear.cgColor
        guides.lineWidth = 3
        guides.strokeColor = UIColor.systemBlue.cgColor
        guides.fillColor = UIColor.clear.cgColor
        angleLabel.textColor = .white
        angleLabel.backgroundColor = UIColor.black.withAlphaComponent(0.78)
        angleLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        angleLabel.textAlignment = .center
        angleLabel.layer.cornerRadius = 15
        angleLabel.clipsToBounds = true

        accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: "切换横竖方向") { [weak self] _ in
                self?.switchOrientation() ?? false
            },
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
        orientation = SFBrushControlPreferences.loadBarOrientation(workspaceId: workspaceId)
        snapEnabled = SFBrushControlPreferences.edgeSnapEnabled
        quickSlots = SFBrushControlPreferences.quickSlots()
        settingsBtn.menu = makeSettingsMenu()
        applyOrientationConstraints()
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

    func setActiveQuickActionKinds(_ kinds: Set<SFFloatingWindowKind>, collapsedKinds: Set<SFFloatingWindowKind> = []) {
        guard activeActionKinds != kinds || collapsedActionKinds != collapsedKinds else { return }
        activeActionKinds = kinds
        collapsedActionKinds = collapsedKinds
        refreshQuickActionHighlights()
    }

    /// Apply transient workspace exclusions without changing the saved position.
    func fit(in area: CGRect, avoidTop: CGFloat = 0, avoidRight: CGFloat = 0, avoidBottomRight: CGSize = .zero) {
        guard !draggingBar, !rotating, area.width > avoidRight, area.height > avoidTop else { return }
        lastSafeRect = CGRect(x: area.minX, y: area.minY + avoidTop,
                              width: area.width - avoidRight, height: area.height - avoidTop)
        bottomRight = CGRect(x: area.maxX - avoidBottomRight.width, y: area.maxY - avoidBottomRight.height,
                             width: avoidBottomRight.width, height: avoidBottomRight.height)
        layoutBar()
    }

    private func layoutBar() {
        let safe = lastSafeRect
        let vertical = isVertical
        let natural = naturalSize(vertical: vertical)
        let maxLen = (vertical ? safe.height : safe.width) - SFBrushBarGeometry.edgeMargin * 2
        let spaceTooTight = isExpanded && maxLen < 120
        if spaceTooTight {
            temporarilyCollapsed = true
        } else if temporarilyCollapsed && maxLen >= 120 {
            temporarilyCollapsed = false
        }

        let showAsBubble = !isExpanded || temporarilyCollapsed
        capsuleGlass.isHidden = showAsBubble
        toggleBtn.isHidden = !showAsBubble

        if showAsBubble {
            let size = CGSize(width: SFBrushWheelGeometry.collapsedBubbleSize, height: SFBrushWheelGeometry.collapsedBubbleSize)
            let target = placement(size: size)
            bounds.size = target.size
            center = target.snap.center
            toggleBtn.frame = bounds
            return
        }

        let target = placement(size: natural)
        let barSize = target.size
        bounds.size = barSize
        center = target.snap.center
        capsuleGlass.frame = bounds
        SFDesignTokens.configureGlassShape(capsuleGlass, shape: .capsule)

        applyOrientationConstraints()
        scrollView.showsHorizontalScrollIndicator = !vertical
        scrollView.showsVerticalScrollIndicator = vertical

        if vertical {
            let needsScroll = barSize.height < natural.height - 0.5
            let padY: CGFloat = needsScroll ? 8 : SFBrushBarGeometry.sidePadding
            scrollView.frame = CGRect(x: 0, y: padY, width: bounds.width, height: max(0, barSize.height - padY * 2))
            let contentH = natural.height - SFBrushBarGeometry.sidePadding * 2
            rowStack.frame = CGRect(x: 0, y: 0, width: bounds.width, height: contentH)
            scrollView.contentSize = CGSize(width: bounds.width, height: contentH)
        } else {
            let needsScroll = barSize.width < natural.width - 0.5
            let padX: CGFloat = needsScroll ? 8 : SFBrushBarGeometry.sidePadding
            scrollView.frame = CGRect(x: padX, y: 0, width: max(0, barSize.width - padX * 2), height: bounds.height)
            let contentW = natural.width - SFBrushBarGeometry.sidePadding * 2
            rowStack.frame = CGRect(x: 0, y: 0, width: contentW, height: bounds.height)
            scrollView.contentSize = CGSize(width: contentW, height: bounds.height)
        }
    }

    private struct Placement {
        let size: CGSize
        let safe: CGRect
        let snap: SFBrushBarSnapResult
    }

    private func placement(size: CGSize, proposed: CGPoint? = nil, magnet: Bool = false) -> Placement {
        var safe = lastSafeRect
        let margin = SFBrushBarGeometry.edgeMargin * 2
        var fitted = CGSize(width: min(size.width, max(0, safe.width - margin)),
                            height: min(size.height, max(0, safe.height - margin)))
        let raw = proposed ?? restoredCenter(size: fitted, safe: safe)
        let enabled = magnet && snapEnabled
        let first = SFBrushBarGeometry.magneticSnapCenter(raw, barSize: fitted, within: safe, edgeSnapEnabled: enabled)
        if !bottomRight.isEmpty && first.center.x + fitted.width / 2 > bottomRight.minX {
            safe.size.height = max(0, bottomRight.minY - safe.minY)
            fitted.height = min(fitted.height, max(0, safe.height - margin))
        }
        if safe == lastSafeRect { return Placement(size: fitted, safe: safe, snap: first) }
        let point = proposed ?? restoredCenter(size: fitted, safe: safe)
        let snap = SFBrushBarGeometry.magneticSnapCenter(point, barSize: fitted, within: safe, edgeSnapEnabled: enabled)
        return Placement(size: fitted, safe: safe, snap: snap)
    }

    private func restoredCenter(size: CGSize, safe: CGRect) -> CGPoint {
        if UserDefaults.standard.string(forKey: SFBrushControlPreferences.barOrientationPrefix + workspaceId) == nil {
            let side = SFBrushControlPreferences.loadBarDockSide(workspaceId: workspaceId)
            if side.isVertical {
                let ratio = SFBrushControlPreferences.loadBarVerticalRatio(workspaceId: workspaceId) ?? 0.5
                return SFBrushBarGeometry.denormalizeCenter(CGPoint(x: side == .left ? 0 : 1, y: ratio),
                                                           barSize: size, within: safe)
            }
        }
        if let saved = SFBrushControlPreferences.loadBarNormalizedCenter(workspaceId: workspaceId) {
            return SFBrushBarGeometry.denormalizeCenter(saved, barSize: size, within: safe)
        }
        return SFBrushBarGeometry.defaultCenter(barSize: size, within: safe)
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
        if toolChanged {
            applyOrientationConstraints()
            rebuildGroupA()
            rebuildRowStack()
            onRequestLayout?()
        }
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

    private func applyOrientationConstraints() {
        let vertical = isVertical
        let isEraser = brush.tool == .eraser
        rowStack.axis = vertical ? .vertical : .horizontal
        groupC.axis = vertical ? .vertical : .horizontal
        groupD.axis = vertical ? .vertical : .horizontal

        if vertical {
            groupAWidthConstraint.constant = SFBrushBarGeometry.barHeight
            groupAHeightConstraint.constant = isEraser ? SFBrushBarGeometry.verticalEraserGroupHeight : SFBrushBarGeometry.groupAWidth

            groupBWidthConstraint.constant = SFBrushBarGeometry.barHeight
            groupBHeightConstraint.constant = SFBrushBarGeometry.verticalGroupBHeight
            segmentsView.frame = CGRect(x: 0, y: 0, width: SFBrushBarGeometry.barHeight, height: SFBrushBarGeometry.segmentSlotWidth * 5)
            readoutLabel.frame = CGRect(x: 0, y: SFBrushBarGeometry.segmentSlotWidth * 5, width: SFBrushBarGeometry.barHeight, height: SFBrushBarGeometry.verticalReadoutHeight)
            readoutLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .bold)

            groupCWidthConstraint.constant = SFBrushBarGeometry.barHeight
            groupCHeightConstraint.constant = SFBrushBarGeometry.groupCWidth

            groupDWidthConstraint.constant = SFBrushBarGeometry.barHeight
            groupDHeightConstraint.constant = SFBrushBarGeometry.groupDWidth
        } else {
            groupAWidthConstraint.constant = SFBrushBarGeometry.groupAWidth
            groupAHeightConstraint.constant = SFBrushBarGeometry.barHeight

            groupBWidthConstraint.constant = SFBrushBarGeometry.groupBWidth
            groupBHeightConstraint.constant = SFBrushBarGeometry.barHeight
            segmentsView.frame = CGRect(x: 0, y: 0, width: SFBrushBarGeometry.segmentSlotWidth * 5, height: SFBrushBarGeometry.barHeight)
            readoutLabel.frame = CGRect(x: SFBrushBarGeometry.segmentSlotWidth * 5, y: 0, width: SFBrushBarGeometry.readoutWidth, height: SFBrushBarGeometry.barHeight)
            readoutLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .bold)

            groupCWidthConstraint.constant = SFBrushBarGeometry.groupCWidth
            groupCHeightConstraint.constant = SFBrushBarGeometry.barHeight

            groupDWidthConstraint.constant = SFBrushBarGeometry.groupDWidth
            groupDHeightConstraint.constant = SFBrushBarGeometry.barHeight
        }
        segmentsView.isVertical = vertical
        segmentsView.setNeedsDisplay()
    }

    private func rebuildRowStack() {
        applyOrientationConstraints()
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
        let vertical = isVertical
        let holder = UIView()
        holder.translatesAutoresizingMaskIntoConstraints = false
        holder.widthAnchor.constraint(equalToConstant: vertical ? SFBrushBarGeometry.barHeight : SFBrushBarGeometry.groupGap).isActive = true
        holder.heightAnchor.constraint(equalToConstant: vertical ? SFBrushBarGeometry.groupGap : SFBrushBarGeometry.barHeight).isActive = true
        let line = UIView()
        line.backgroundColor = UIColor.separator.resolvedColor(with: traitCollection).withAlphaComponent(0.6)
        line.translatesAutoresizingMaskIntoConstraints = false
        holder.addSubview(line)
        NSLayoutConstraint.activate([
            line.centerXAnchor.constraint(equalTo: holder.centerXAnchor),
            line.centerYAnchor.constraint(equalTo: holder.centerYAnchor),
            line.widthAnchor.constraint(equalToConstant: vertical ? SFBrushBarGeometry.separatorLength : SFBrushBarGeometry.separatorThickness),
            line.heightAnchor.constraint(equalToConstant: vertical ? SFBrushBarGeometry.separatorThickness : SFBrushBarGeometry.separatorLength)
        ])
        return holder
    }

    private func rebuildGroupA() {
        groupA.subviews.forEach { $0.removeFromSuperview() }
        colorButtons.removeAll()
        eraserModeButtons.removeAll()
        clearPageButton = nil
        let vertical = isVertical

        if brush.tool == .eraser {
            let modes: [(String, UInt8, String)] = [("整笔", SFEraserMode.stroke.rawValue, "整笔擦除"), ("局部", SFEraserMode.precision.rawValue, "局部擦除")]
            for (i, item) in modes.enumerated() {
                let b = SFDesignTokens.floatingButton()
                b.setTitle(item.0, for: .normal)
                b.titleLabel?.font = .systemFont(ofSize: vertical ? 12 : 13, weight: .semibold)
                if vertical {
                    b.frame = CGRect(x: 6, y: 5 + CGFloat(i) * 34, width: 40, height: 28)
                    b.layer.cornerRadius = 14
                } else {
                    b.frame = CGRect(x: 8 + CGFloat(i) * 78, y: 9, width: 72, height: 34)
                    b.layer.cornerRadius = 17
                }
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

            let clearBtn = SFDesignTokens.floatingButton()
            clearBtn.setImage(
                UIImage(systemName: "trash", withConfiguration: UIImage.SymbolConfiguration(pointSize: vertical ? 12 : 14, weight: .semibold)),
                for: .normal
            )
            clearBtn.tintColor = .systemRed
            if vertical {
                clearBtn.frame = CGRect(x: 6, y: 73, width: 40, height: 28)
                clearBtn.layer.cornerRadius = 14
            } else {
                clearBtn.frame = CGRect(x: 164, y: 9, width: 44, height: 34)
                clearBtn.layer.cornerRadius = 17
            }
            clearBtn.layer.cornerCurve = .continuous
            clearBtn.layer.borderWidth = 1.2
            clearBtn.layer.borderColor = UIColor.systemRed.withAlphaComponent(0.65).resolvedColor(with: traitCollection).cgColor
            clearBtn.backgroundColor = UIColor.systemRed.withAlphaComponent(0.10)
            clearBtn.accessibilityLabel = "清空本页"
            clearBtn.accessibilityIdentifier = "brushBar.eraser.clearPage"
            clearBtn.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                if !self.isPinned { self.setExpanded(false) }
                self.onClearCurrentPage?()
            }, for: .touchUpInside)
            groupA.addSubview(clearBtn)
            clearPageButton = clearBtn
        } else {
            let names = ["墨黑", "蓝色", "红色", "绿色", "紫色", "橙色"]
            let slotLen: CGFloat = 36
            let outerD = SFBrushWheelGeometry.outerDiameter
            let coreD = SFBrushWheelGeometry.inkCoreDiameter
            for i in 0..<min(6, paletteSlots.count) {
                let argb = paletteSlots[i].colorARGB
                let b = SFDesignTokens.floatingButton()
                b.bounds = CGRect(x: 0, y: 0, width: outerD, height: outerD)
                if vertical {
                    b.center = CGPoint(x: SFBrushBarGeometry.barHeight * 0.5, y: slotLen * (CGFloat(i) + 0.5))
                } else {
                    b.center = CGPoint(x: slotLen * (CGFloat(i) + 0.5), y: SFBrushBarGeometry.barHeight * 0.5)
                }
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
                SFDesignTokens.setBorder(core, color: UIColor.label.withAlphaComponent(0.14), width: core.layer.borderWidth)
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
            let b = SFDesignTokens.floatingButton()
            b.accessibilityLabel = action.displayName
            b.accessibilityHint = "轻点打开、收起或召回，长按替换快捷动作"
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
            let isExpanded = activeActionKinds.contains(action.windowKind)
            let isCollapsed = !isExpanded && collapsedActionKinds.contains(action.windowKind)
            let tint = isExpanded ? SFDesignTokens.brandAccent : UIColor.label.withAlphaComponent(0.78)
            let border: UIColor
            if isExpanded {
                border = SFDesignTokens.brandAccent
            } else if isCollapsed {
                border = SFDesignTokens.brandAccent.withAlphaComponent(0.42)
            } else {
                border = UIColor.separator
            }
            b.tintColor = tint
            b.viewWithTag(900)?.layer.borderColor = border.resolvedColor(with: traitCollection).cgColor
            b.accessibilityValue = isExpanded ? "已展开" : (isCollapsed ? "已收起" : "未打开")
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
            UIAction(title: isVertical ? "切换为横排" : "切换为竖排") { [weak self] _ in
                _ = self?.switchOrientation()
            },
            UIAction(title: "边缘自动吸附", state: snapEnabled ? .on : .off) { [weak self] _ in
                guard let self else { return }
                self.snapEnabled.toggle()
                SFBrushControlPreferences.edgeSnapEnabled = self.snapEnabled
                self.settingsBtn.menu = self.makeSettingsMenu()
                NotificationCenter.default.post(name: .sfBrushControlConfigDidChange, object: nil)
            },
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
        readoutLabel.text = isStrokeEraser ? "整笔" : (isVertical ? String(format: "%.1fpx", clamped) : String(format: "%.1f px", clamped))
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
        clearPageButton?.layer.borderColor = UIColor.systemRed.withAlphaComponent(0.65).resolvedColor(with: traitCollection).cgColor
        clearPageButton?.tintColor = .systemRed

        // Collapsed bubble foreground (raw RGB solid dot or eraser.fill icon inside toggleGlass.contentView)
        toggleBtn.configuration = nil
        toggleBtn.setImage(nil, for: .normal)
        toggleForeground.update(colorARGB: brush.colorARGB, isEraser: isEraser)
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

    private func stepIndex(forPoint pt: CGPoint) -> Int {
        SFBrushBarGeometry.stepIndex(forPoint: pt, size: segmentsView.bounds.size, vertical: isVertical) ?? 0
    }

    @objc private func handleSegmentTap(_ gr: UITapGestureRecognizer) {
        guard !(brush.tool == .eraser && brush.eraserMode == SFEraserMode.stroke.rawValue) else { return }
        let idx = stepIndex(forPoint: gr.location(in: segmentsView))
        commitStep(idx)
        if !isPinned { setExpanded(false) }
    }

    @objc private func handleSegmentPan(_ gr: UIPanGestureRecognizer) {
        let isStrokeEraser = brush.tool == .eraser && brush.eraserMode == SFEraserMode.stroke.rawValue
        let pt = gr.location(in: segmentsView)
        switch gr.state {
        case .began:
            guard !isStrokeEraser else { return }
            draggingWidth = true
            selectionHaptic.prepare()
            let cur = SFBrushWidthScale.nearestStepIndex(for: brush.width, tool: brush.tool)
            let idx = stepIndex(forPoint: pt)
            activeDragStep = idx
            if idx != cur { commitStep(idx) }
        case .changed:
            guard draggingWidth else { return }
            let idx = stepIndex(forPoint: pt)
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
            guard isExpanded, !temporarilyCollapsed, !rotating else { return false }
            let pt = touch.location(in: self)
            // Keep border drag strictly on outer capsule border; color buttons handle their own edit long-press.
            return SFBrushBarGeometry.isPointOnCapsuleBorder(pt, size: bounds.size)
        }
        return true
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer is UIRotationGestureRecognizer {
            return isExpanded && !temporarilyCollapsed && !draggingWidth
        }
        return !rotating && super.gestureRecognizerShouldBegin(gestureRecognizer)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        gestureRecognizer.view === self && other.view === self &&
            (gestureRecognizer is UIRotationGestureRecognizer || other is UIRotationGestureRecognizer)
    }

    private func naturalSize(vertical: Bool) -> CGSize {
        SFBrushBarGeometry.naturalSize(vertical: vertical, isEraser: brush.tool == .eraser,
                                       showQuick: showQuickActions, showPinSettings: showPinAndSettings)
    }

    private func spring(_ change: @escaping () -> Void) {
        if UIAccessibility.isReduceMotionEnabled { change(); return }
        UIView.animate(withDuration: 0.28, delay: 0, usingSpringWithDamping: 0.85, initialSpringVelocity: 0,
                       options: [.beginFromCurrentState, .allowUserInteraction], animations: change)
    }

    private func commit(_ target: Placement, turn: Bool = false) {
        if turn {
            orientation = isVertical ? .horizontal : .vertical
            scrollView.contentOffset = .zero
            rebuildGroupA()
            rebuildGroupC()
            rebuildRowStack()
            refreshVisuals()
            settingsBtn.menu = makeSettingsMenu()
        }
        let normalized = SFBrushBarGeometry.normalizeCenter(target.snap.center, barSize: target.size, within: target.safe)
        SFBrushControlPreferences.saveBarOrientation(orientation, workspaceId: workspaceId)
        SFBrushControlPreferences.saveBarNormalizedCenter(normalized, workspaceId: workspaceId)
        spring {
            self.transform = .identity
            self.layoutBar()
            self.layoutIfNeeded()
        }
        onRequestLayout?()
    }

    private func switchOrientation() -> Bool {
        guard !lastSafeRect.isEmpty else { return false }
        commit(placement(size: naturalSize(vertical: !isVertical), proposed: center, magnet: true), turn: true)
        return true
    }

    private func clearPreview() {
        outline.removeFromSuperlayer()
        guides.removeFromSuperlayer()
        angleLabel.removeFromSuperview()
    }

    private func preview(_ target: Placement, angle: CGFloat? = nil) {
        guard let host = superview else { return }
        let point = target.snap.center
        let rect = CGRect(x: point.x - target.size.width / 2, y: point.y - target.size.height / 2,
                          width: target.size.width, height: target.size.height)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        outline.strokeColor = (angle == nil ? UIColor.systemBlue : UIColor.systemGreen).cgColor
        outline.path = UIBezierPath(roundedRect: rect, cornerRadius: 26).cgPath
        if outline.superlayer == nil { host.layer.addSublayer(outline) }
        if let angle {
            angleLabel.text = String(format: "%+.0f° · 松手切为%@", Double(angle), isVertical ? "横排" : "竖排")
            angleLabel.bounds.size = CGSize(width: 166, height: 30)
            angleLabel.center = CGPoint(x: max(target.safe.minX + 83, min(target.safe.maxX - 83, point.x)),
                                         y: rect.minY > target.safe.minY + 38 ? rect.minY - 20 : target.safe.minY + 20)
            if angleLabel.superview == nil { host.addSubview(angleLabel) }
            return
        }
        let path = UIBezierPath()
        let area = target.safe.insetBy(dx: 12, dy: 12)
        for edge in target.snap.snappedEdges {
            switch edge {
            case .left, .right:
                let x = edge == .left ? area.minX : area.maxX
                path.move(to: CGPoint(x: x, y: area.minY))
                path.addLine(to: CGPoint(x: x, y: area.maxY))
            case .top, .bottom:
                let y = edge == .top ? area.minY : area.maxY
                path.move(to: CGPoint(x: area.minX, y: y))
                path.addLine(to: CGPoint(x: area.maxX, y: y))
            }
        }
        guides.path = path.cgPath
        if guides.superlayer == nil { host.layer.addSublayer(guides) }
    }

    @objc private func handleRotation(_ gr: UIRotationGestureRecognizer) {
        let degrees = gr.rotation * 180 / .pi
        let threshold = abs(degrees) >= SFBrushBarGeometry.twistSnapThresholdDegrees
        switch gr.state {
        case .began:
            if draggingBar { draggingBar = false; center = preDragCenter }
            clearPreview()
            rotating = true
            reachedThreshold = false
            selectionHaptic.prepare()
            fallthrough
        case .changed:
            let limit = SFBrushBarGeometry.twistMaxPreviewDegrees
            let angle = min(limit, max(-limit, degrees))
            transform = CGAffineTransform(rotationAngle: angle * .pi / 180)
            if threshold {
                if !reachedThreshold { selectionHaptic.selectionChanged() }
                preview(placement(size: naturalSize(vertical: !isVertical), proposed: center, magnet: true), angle: angle)
            } else { clearPreview() }
            reachedThreshold = threshold
        default:
            rotating = false
            clearPreview()
            if gr.state == .ended && threshold && switchOrientation() { return }
            spring { self.transform = .identity }
            onRequestLayout?()
        }
    }

    @objc private func handleBorderLongPress(_ gr: UILongPressGestureRecognizer) {
        guard let host = superview else { return }
        let finger = gr.location(in: host)
        switch gr.state {
        case .began:
            guard !rotating else { return }
            draggingBar = true
            preDragCenter = center
            dragGrabOffset = CGPoint(x: center.x - finger.x, y: center.y - finger.y)
            impactHaptic.impactOccurred()
        case .changed:
            guard draggingBar else { return }
            let proposed = CGPoint(x: finger.x + dragGrabOffset.x, y: finger.y + dragGrabOffset.y)
            let size = naturalSize(vertical: isVertical)
            let moving = placement(size: size, proposed: proposed)
            if bounds.size != moving.size {
                bounds.size = moving.size
                capsuleGlass.frame = bounds
                if isVertical { scrollView.frame.size.height = max(0, bounds.height - 2 * scrollView.frame.minY) }
            }
            center = moving.snap.center
            let target = placement(size: size, proposed: proposed, magnet: true)
            if target.snap.snappedEdges.isEmpty { clearPreview() } else { preview(target) }
        default:
            guard draggingBar else { return }
            draggingBar = false
            clearPreview()
            if gr.state == .ended {
                let proposed = CGPoint(x: finger.x + dragGrabOffset.x, y: finger.y + dragGrabOffset.y)
                let target = placement(size: naturalSize(vertical: isVertical), proposed: proposed, magnet: true)
                if !target.snap.snappedEdges.isEmpty { impactHaptic.impactOccurred() }
                commit(target)
            } else {
                layoutBar()
                onRequestLayout?()
            }
        }
    }

    private func nudge(dx: CGFloat, dy: CGFloat) -> Bool {
        guard !lastSafeRect.isEmpty else { return false }
        let point = CGPoint(x: center.x + dx, y: center.y + dy)
        commit(placement(size: bounds.size, proposed: point))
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

/// Shared pure-UIKit foreground content for the 44pt collapsed brush toggle button
/// in both `BrushFloatingBarView` and `BrushQuickWheelView` (V18 §29.2).
/// Installed inside `toggleGlass.contentView` so raw ink RGB is never masked,
/// template-tinted, or obscured by button image state or glass interaction effects.
internal final class CollapsedBrushForegroundView: UIView {
    let dotView = UIView()
    let eraserImageView = UIImageView()

    private var currentColorARGB: UInt32 = 0xFF0F172A
    private var currentIsEraser = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        accessibilityElementsHidden = true

        dotView.isUserInteractionEnabled = false
        dotView.isAccessibilityElement = false
        dotView.layer.cornerRadius = 10
        dotView.layer.cornerCurve = .circular
        dotView.layer.borderWidth = 1.5
        dotView.clipsToBounds = true
        addSubview(dotView)

        eraserImageView.isUserInteractionEnabled = false
        eraserImageView.isAccessibilityElement = false
        eraserImageView.contentMode = .scaleAspectFit
        eraserImageView.image = UIImage(
            systemName: "eraser.fill",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .semibold)
        )
        eraserImageView.isHidden = true
        addSubview(eraserImageView)

        if #available(iOS 17.0, *) {
            registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) { (view: CollapsedBrushForegroundView, _) in
                view.refreshDynamicAppearance()
            }
        }

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAccessibilityChanged),
            name: UIAccessibility.reduceTransparencyStatusDidChangeNotification,
            object: nil
        )
        update(colorARGB: currentColorARGB, isEraser: currentIsEraser)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        dotView.frame = CGRect(x: bounds.midX - 10, y: bounds.midY - 10, width: 20, height: 20)
        eraserImageView.frame = CGRect(x: bounds.midX - 11, y: bounds.midY - 11, width: 22, height: 22)
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle
            || previousTraitCollection?.accessibilityContrast != traitCollection.accessibilityContrast {
            refreshDynamicAppearance()
        }
    }

    @objc private func handleAccessibilityChanged() {
        refreshDynamicAppearance()
    }

    func update(colorARGB: UInt32, isEraser: Bool) {
        currentColorARGB = colorARGB
        currentIsEraser = isEraser
        dotView.isHidden = isEraser
        eraserImageView.isHidden = !isEraser
        dotView.backgroundColor = Self.solidColor(argb: colorARGB)
        refreshDynamicAppearance()
    }

    func refreshDynamicAppearance() {
        let isDark = traitCollection.userInterfaceStyle == .dark
        let highContrast = traitCollection.accessibilityContrast == .high
        let reduceTransparency = UIAccessibility.isReduceTransparencyEnabled

        let r = CGFloat((currentColorARGB >> 16) & 0xFF) / 255.0
        let g = CGFloat((currentColorARGB >> 8) & 0xFF) / 255.0
        let b = CGFloat(currentColorARGB & 0xFF) / 255.0
        let luminance = 0.2126 * r + 0.7152 * g + 0.0722 * b

        let borderColor: UIColor
        if isDark {
            if luminance < 0.28 {
                let alpha: CGFloat = highContrast ? 0.62 : (reduceTransparency ? 0.46 : 0.40)
                borderColor = UIColor.white.withAlphaComponent(alpha)
            } else if luminance > 0.72 {
                let alpha: CGFloat = highContrast ? 0.48 : 0.34
                borderColor = UIColor.black.withAlphaComponent(alpha)
            } else {
                let alpha: CGFloat = highContrast ? 0.46 : 0.32
                borderColor = UIColor.white.withAlphaComponent(alpha)
            }
        } else {
            let ink = UIColor(red: 0x1D / 255.0, green: 0x27 / 255.0, blue: 0x3B / 255.0, alpha: 1.0)
            if luminance > 0.72 {
                let alpha: CGFloat = highContrast ? 0.55 : (reduceTransparency ? 0.42 : 0.36)
                borderColor = ink.withAlphaComponent(alpha)
            } else if luminance < 0.20 {
                let alpha: CGFloat = highContrast ? 0.45 : 0.28
                borderColor = ink.withAlphaComponent(alpha)
            } else {
                let alpha: CGFloat = highContrast ? 0.42 : 0.27
                borderColor = ink.withAlphaComponent(alpha)
            }
        }
        dotView.layer.borderColor = borderColor.resolvedColor(with: traitCollection).cgColor
        eraserImageView.tintColor = UIColor.label.resolvedColor(with: traitCollection)
    }

    static func solidColor(argb: UInt32) -> UIColor {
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
    var isVertical: Bool = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let inactive = UIColor.secondaryLabel.resolvedColor(with: traitCollection).withAlphaComponent(0.24)
        ctx.saveGState()
        ctx.setAlpha(isDisabled ? 0.28 : 1.0)
        ctx.setLineCap(.round)
        for i in 0..<5 {
            let w = SFBrushWidthScale.graphicWidths[i]
            let lineLen = max(2, SFBrushBarGeometry.segmentTotalLength - w)
            let filled = !isDisabled && i <= activeStep
            ctx.setStrokeColor((filled ? activeTint : inactive).cgColor)
            ctx.setLineWidth(w)
            if isVertical {
                let slotMid = SFBrushBarGeometry.segmentSlotWidth * (CGFloat(i) + 0.5)
                let cx = rect.midX
                ctx.move(to: CGPoint(x: cx - lineLen * 0.5, y: slotMid))
                ctx.addLine(to: CGPoint(x: cx + lineLen * 0.5, y: slotMid))
            } else {
                let slotMid = SFBrushBarGeometry.segmentSlotWidth * (CGFloat(i) + 0.5)
                let cy = rect.midY
                ctx.move(to: CGPoint(x: slotMid - lineLen * 0.5, y: cy))
                ctx.addLine(to: CGPoint(x: slotMid + lineLen * 0.5, y: cy))
            }
            ctx.strokePath()
        }
        ctx.restoreGState()
    }
}
