import UIKit
import SFModel
import SFUIKitDesign

/// Shared right-edge collapsed glass tab (V9 §6) used by both QuickActionWheelView and QuickToolsBarView.
/// Visual size 28×52 pt, hit target 44×52 pt, monochrome `chevron.left`, single glass layer.
@MainActor
final class SFQuickToolsCollapsedTabView: UIControl {
    private let glass = SFGlassMaterialView(interactive: false, shape: .leftCorners(14))
    private let iconView = UIImageView()
    var onExpand: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: CGRect(x: 0, y: 0, width: SFQuickWheelGeometry.collapsedTabHitWidth, height: SFQuickWheelGeometry.collapsedTabHeight))
        translatesAutoresizingMaskIntoConstraints = false
        backgroundColor = .clear
        accessibilityLabel = "展开快捷工具"
        accessibilityHint = "轻点或向左轻扫展开"
        accessibilityTraits = .button

        glass.isUserInteractionEnabled = false
        glass.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glass)

        iconView.image = UIImage(systemName: "chevron.left", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .bold))
        iconView.tintColor = SFDesignTokens.brandAccent
        iconView.contentMode = .scaleAspectFit
        iconView.isUserInteractionEnabled = false
        iconView.translatesAutoresizingMaskIntoConstraints = false
        glass.contentView.addSubview(iconView)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: SFQuickWheelGeometry.collapsedTabHitWidth),
            heightAnchor.constraint(equalToConstant: SFQuickWheelGeometry.collapsedTabHeight),

            glass.trailingAnchor.constraint(equalTo: trailingAnchor),
            glass.topAnchor.constraint(equalTo: topAnchor),
            glass.bottomAnchor.constraint(equalTo: bottomAnchor),
            glass.widthAnchor.constraint(equalToConstant: SFQuickWheelGeometry.collapsedTabVisibleWidth),

            iconView.centerXAnchor.constraint(equalTo: glass.contentView.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: glass.contentView.centerYAnchor)
        ])

        addAction(UIAction { [weak self] _ in self?.onExpand?() }, for: .touchUpInside)

        let swipe = UISwipeGestureRecognizer(target: self, action: #selector(handleSwipeLeft(_:)))
        swipe.direction = .left
        swipe.allowedTouchTypes = [
            NSNumber(value: UITouch.TouchType.direct.rawValue),
            NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)
        ]
        addGestureRecognizer(swipe)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    @objc private func handleSwipeLeft(_ gr: UISwipeGestureRecognizer) {
        if gr.state == .ended { onExpand?() }
    }
}

/// Compact 116pt two-column single-layer glass quick tools bar (V9 §5–§6).
/// Contains NO right-edge collapse arrow; collapses via rightward swipe or VoiceOver custom action.
@MainActor
final class QuickToolsBarView: UIView, UIGestureRecognizerDelegate {
    let workspaceId: String

    private let glass = SFGlassMaterialView(interactive: false, shape: .rounded(SFQuickWheelGeometry.barCornerRadius))
    private let gripArea = UIView()
    private let gripPill = UIView()
    private let pinBtn = SFDesignTokens.floatingButton()
    private let settingsBtn = SFDesignTokens.floatingButton()
    private let separator = UIView()
    private let gridScroll = UIScrollView()
    private let gridContainer = UIView()
    private var toolButtons: [UIButton] = []

    private var tools: [SFQuickToolID] = SFQuickToolsPreferences.barSlots()
    private var showLabels = SFQuickToolsPreferences.showLabels()
    private var isPinned = SFQuickToolsPreferences.isPinned()
    private var expandedKinds = Set<SFFloatingWindowKind>()
    private var collapsedKinds = Set<SFFloatingWindowKind>()
    private var activeOCRMode: String? // "formula" | "text" | nil

    private var draggingGrip = false
    private var dragStartCenterY: CGFloat = 0
    private var currentLegalYRange: (minY: CGFloat, maxY: CGFloat) = (100, 100)

    var onAction: ((SFQuickToolID) -> Void)?
    var onCollapseRequested: (() -> Void)?
    var onOpenSettings: (() -> Void)?
    var onOpenPalette: (() -> Void)?
    var onRequestLayout: (() -> Void)?

    init(workspaceId: String) {
        self.workspaceId = workspaceId
        super.init(frame: CGRect(x: 0, y: 0, width: SFQuickWheelGeometry.barWidth, height: 350))
        translatesAutoresizingMaskIntoConstraints = true
        backgroundColor = .clear

        glass.translatesAutoresizingMaskIntoConstraints = false
        glass.accessibilityIdentifier = "quickBar.material"
        addSubview(glass)

        gripArea.backgroundColor = .clear
        gripArea.isAccessibilityElement = true
        gripArea.accessibilityLabel = "拖动调整快捷栏高度"
        gripArea.accessibilityHint = "上下拖动快捷栏"
        gripArea.accessibilityTraits = .adjustable
        gripPill.backgroundColor = UIColor.tertiaryLabel.withAlphaComponent(0.70)
        gripPill.layer.cornerRadius = 1.75
        gripPill.isUserInteractionEnabled = false
        gripArea.addSubview(gripPill)
        glass.contentView.addSubview(gripArea)

        let gripPan = UIPanGestureRecognizer(target: self, action: #selector(handleGripDrag(_:)))
        gripPan.allowedTouchTypes = [
            NSNumber(value: UITouch.TouchType.direct.rawValue),
            NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)
        ]
        gripPan.delegate = self
        gripArea.addGestureRecognizer(gripPan)

        pinBtn.accessibilityLabel = "固定快捷栏"
        pinBtn.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.isPinned.toggle()
            SFQuickToolsPreferences.setPinned(self.isPinned)
            self.refreshPin()
        }, for: .touchUpInside)
        glass.contentView.addSubview(pinBtn)

        settingsBtn.setImage(UIImage(systemName: "gearshape.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .medium)), for: .normal)
        settingsBtn.tintColor = .secondaryLabel
        settingsBtn.accessibilityLabel = "快捷工具设置"
        settingsBtn.showsMenuAsPrimaryAction = true
        settingsBtn.menu = makeSettingsMenu()
        glass.contentView.addSubview(settingsBtn)

        separator.backgroundColor = UIColor.separator.resolvedColor(with: traitCollection).withAlphaComponent(0.55)
        glass.contentView.addSubview(separator)

        gridScroll.showsVerticalScrollIndicator = false
        gridScroll.showsHorizontalScrollIndicator = false
        gridScroll.contentInsetAdjustmentBehavior = .never
        glass.contentView.addSubview(gridScroll)
        gridScroll.addSubview(gridContainer)

        let collapseSwipe = UISwipeGestureRecognizer(target: self, action: #selector(handleCollapseSwipe(_:)))
        collapseSwipe.direction = .right
        collapseSwipe.allowedTouchTypes = [
            NSNumber(value: UITouch.TouchType.direct.rawValue),
            NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)
        ]
        collapseSwipe.delegate = self
        addGestureRecognizer(collapseSwipe)

        NSLayoutConstraint.activate([
            glass.topAnchor.constraint(equalTo: topAnchor),
            glass.bottomAnchor.constraint(equalTo: bottomAnchor),
            glass.leadingAnchor.constraint(equalTo: leadingAnchor),
            glass.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])

        accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: "收起快捷栏") { [weak self] _ in
                self?.onCollapseRequested?()
                return true
            },
            UIAccessibilityCustomAction(name: "恢复条形位置") { [weak self] _ in
                guard let self else { return false }
                SFQuickToolsPreferences.resetBarPosition(workspaceId: self.workspaceId)
                return true
            }
        ]

        refreshPin()
        rebuildToolButtons()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    func reloadPreferences() {
        tools = SFQuickToolsPreferences.barSlots()
        showLabels = SFQuickToolsPreferences.showLabels()
        isPinned = SFQuickToolsPreferences.isPinned()
        settingsBtn.menu = makeSettingsMenu()
        refreshPin()
        rebuildToolButtons()
        onRequestLayout?()
    }

    func updateWindowStates(expanded: Set<SFFloatingWindowKind>, collapsed: Set<SFFloatingWindowKind>, activeOCRMode: String?) {
        self.expandedKinds = expanded
        self.collapsedKinds = collapsed
        self.activeOCRMode = activeOCRMode
        refreshHighlights()
    }

    /// Computes frame inside `safe` keeping right margin 16pt and preserving saved vertical ratio.
    /// Returns false if vertical room is critically insufficient and caller should temporarily collapse.
    @discardableResult
    func fit(in safe: CGRect, avoidTop: CGFloat = 0, avoidBottom: CGFloat = 0) -> Bool {
        guard !draggingGrip, safe.width > 0, safe.height > 0 else { return true }
        let minTop = safe.minY + max(8, avoidTop)
        let maxBottom = safe.maxY - max(8, avoidBottom)
        let availH = maxBottom - minTop
        let idealH = SFQuickWheelGeometry.barHeight(toolCount: tools.count, showLabels: showLabels)
        let headerH = SFQuickWheelGeometry.barGripZoneHeight + SFQuickWheelGeometry.barControlRowHeight + SFQuickWheelGeometry.barSeparatorZoneHeight
        if availH < headerH + 44 {
            return false
        }
        let barW = SFQuickWheelGeometry.barWidth
        let barH = min(idealH, availH)
        let halfH = barH * 0.5
        let minCenterY = minTop + halfH
        let maxCenterY = max(minCenterY, maxBottom - halfH)
        currentLegalYRange = (minCenterY, maxCenterY)

        let ratio = SFQuickToolsPreferences.loadBarYRatio(workspaceId: workspaceId) ?? 0.5
        let centerY = maxCenterY > minCenterY ? minCenterY + ratio * (maxCenterY - minCenterY) : (minCenterY + maxCenterY) * 0.5
        let x = safe.maxX - SFQuickWheelGeometry.barRightMargin - barW
        frame = CGRect(x: x, y: centerY - halfH, width: barW, height: barH)
        layoutInternal(idealHeight: idealH)
        return true
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let idealH = SFQuickWheelGeometry.barHeight(toolCount: tools.count, showLabels: showLabels)
        layoutInternal(idealHeight: idealH)
    }

    private func layoutInternal(idealHeight: CGFloat) {
        let w = bounds.width > 0 ? bounds.width : SFQuickWheelGeometry.barWidth
        let h = bounds.height > 0 ? bounds.height : idealHeight
        let midX = w * 0.5

        gripArea.frame = CGRect(x: 0, y: 0, width: w, height: SFQuickWheelGeometry.barGripZoneHeight)
        gripPill.frame = CGRect(x: midX - 12, y: (SFQuickWheelGeometry.barGripZoneHeight - 3.5) * 0.5, width: 24, height: 3.5)

        let ctrlY = SFQuickWheelGeometry.barGripZoneHeight
        pinBtn.frame = CGRect(x: SFQuickWheelGeometry.barColumnCentersX[0] - 22, y: ctrlY, width: 44, height: SFQuickWheelGeometry.barControlRowHeight)
        settingsBtn.frame = CGRect(x: SFQuickWheelGeometry.barColumnCentersX[1] - 22, y: ctrlY, width: 44, height: SFQuickWheelGeometry.barControlRowHeight)

        let sepZoneY = ctrlY + SFQuickWheelGeometry.barControlRowHeight
        let lineH = max(0.5, 1.0 / max(1, traitCollection.displayScale))
        separator.frame = CGRect(x: 10, y: sepZoneY + (SFQuickWheelGeometry.barSeparatorZoneHeight - lineH) * 0.5, width: w - 20, height: lineH)

        let gridY = sepZoneY + SFQuickWheelGeometry.barSeparatorZoneHeight
        let visibleGridH = max(0, h - gridY - SFQuickWheelGeometry.barBottomPadding)
        let rows = max(1, (tools.count + 1) / 2)
        let rowH = showLabels ? SFQuickWheelGeometry.barRowHeightWithLabels : SFQuickWheelGeometry.barRowHeightCompact
        let contentH = CGFloat(rows) * rowH

        gridScroll.frame = CGRect(x: 0, y: gridY, width: w, height: visibleGridH)
        gridContainer.frame = CGRect(x: 0, y: 0, width: w, height: contentH)
        gridScroll.contentSize = CGSize(width: w, height: contentH)
        gridScroll.isScrollEnabled = contentH > visibleGridH + 1

        for (i, b) in toolButtons.enumerated() {
            let row = i / 2
            let col = i % 2
            let cx = SFQuickWheelGeometry.barColumnCentersX[col]
            let by = CGFloat(row) * rowH
            b.frame = CGRect(x: cx - SFQuickWheelGeometry.barButtonWidth * 0.5, y: by, width: SFQuickWheelGeometry.barButtonWidth, height: rowH)
        }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        separator.backgroundColor = UIColor.separator.resolvedColor(with: traitCollection).withAlphaComponent(0.55)
        glass.layer.borderColor = UIColor.separator.resolvedColor(with: traitCollection).withAlphaComponent(0.28).cgColor
        glass.layer.borderWidth = 0.5
        refreshHighlights()
    }

    private func refreshPin() {
        let cfg = UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
        pinBtn.setImage(UIImage(systemName: isPinned ? "pin.fill" : "pin", withConfiguration: cfg), for: .normal)
        pinBtn.tintColor = isPinned ? SFDesignTokens.brandAccent : .secondaryLabel
        pinBtn.accessibilityValue = isPinned ? "已固定" : "未固定"
    }

    private func makeSettingsMenu() -> UIMenu {
        UIMenu(title: "快捷栏", children: [
            UIAction(title: showLabels ? "隐藏文字标签" : "显示文字标签", image: UIImage(systemName: "tag")) { [weak self] _ in
                guard let self else { return }
                SFQuickToolsPreferences.setShowLabels(!self.showLabels)
            },
            UIAction(title: "切换为圆盘", image: UIImage(systemName: "circle")) { _ in
                SFQuickToolsPreferences.setLayout(.wheel)
            },
            UIAction(title: "画笔色板…", image: UIImage(systemName: "eyedropper")) { [weak self] _ in
                self?.onOpenPalette?()
            },
            UIAction(title: "快捷工具设置…", image: UIImage(systemName: "gearshape.fill")) { [weak self] _ in
                self?.onOpenSettings?()
            },
            UIAction(title: "收起快捷栏", image: UIImage(systemName: "chevron.right")) { [weak self] _ in
                self?.onCollapseRequested?()
            }
        ])
    }

    private func rebuildToolButtons() {
        toolButtons.forEach { $0.removeFromSuperview() }
        toolButtons.removeAll()
        let symCfg = UIImage.SymbolConfiguration(pointSize: 16, weight: .medium)
        for tool in tools {
            let b = SFDesignTokens.floatingButton()
            var cfg = UIButton.Configuration.plain()
            cfg.image = UIImage(systemName: tool.sfSymbolName, withConfiguration: symCfg)
            if showLabels {
                cfg.title = tool.displayName
                cfg.imagePlacement = .top
                cfg.imagePadding = 3
                cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                    var out = incoming
                    out.font = .systemFont(ofSize: 11, weight: .medium)
                    return out
                }
            }
            cfg.contentInsets = .init(top: 3, leading: 2, bottom: 3, trailing: 2)
            cfg.background.cornerRadius = 18
            b.configuration = cfg
            b.accessibilityLabel = tool.displayName
            b.layer.cornerRadius = 18
            b.layer.cornerCurve = .continuous
            b.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                self.onAction?(tool)
                if !self.isPinned {
                    self.onCollapseRequested?()
                }
            }, for: .touchUpInside)
            gridContainer.addSubview(b)
            toolButtons.append(b)
        }
        refreshHighlights()
    }

    private func refreshHighlights() {
        for (i, b) in toolButtons.enumerated() where tools.indices.contains(i) {
            let tool = tools[i]
            let isExpanded: Bool
            let isCollapsed: Bool
            if tool == .ocrFormula {
                isExpanded = expandedKinds.contains(.ocrResult) && activeOCRMode == "formula"
                isCollapsed = collapsedKinds.contains(.ocrResult) && activeOCRMode == "formula"
            } else if tool == .ocrText {
                isExpanded = expandedKinds.contains(.ocrResult) && activeOCRMode == "text"
                isCollapsed = collapsedKinds.contains(.ocrResult) && activeOCRMode == "text"
            } else if let kind = tool.windowKind {
                isExpanded = expandedKinds.contains(kind)
                isCollapsed = collapsedKinds.contains(kind)
            } else {
                isExpanded = false
                isCollapsed = false
            }

            if var cfg = b.configuration {
                if isExpanded {
                    cfg.baseForegroundColor = SFDesignTokens.brandAccent
                    cfg.background.backgroundColor = SFDesignTokens.brandAccent.withAlphaComponent(0.14)
                } else if isCollapsed {
                    cfg.baseForegroundColor = SFDesignTokens.brandAccent
                    cfg.background.backgroundColor = .clear
                } else {
                    cfg.baseForegroundColor = tool == .ai ? SFDesignTokens.accent : .label.withAlphaComponent(0.84)
                    cfg.background.backgroundColor = .clear
                }
                b.configuration = cfg
            }
            b.accessibilityValue = isExpanded ? "已展开" : (isCollapsed ? "已收起" : "未打开")
        }
    }

    @objc private func handleGripDrag(_ gr: UIPanGestureRecognizer) {
        guard let host = superview else { return }
        switch gr.state {
        case .began:
            draggingGrip = true
            dragStartCenterY = center.y
        case .changed:
            let dy = gr.translation(in: host).y
            let clampedY = max(currentLegalYRange.minY, min(currentLegalYRange.maxY, dragStartCenterY + dy))
            center = CGPoint(x: center.x, y: clampedY)
        case .ended:
            draggingGrip = false
            let span = currentLegalYRange.maxY - currentLegalYRange.minY
            let ratio: CGFloat = span > 0.001 ? max(0, min(1, (center.y - currentLegalYRange.minY) / span)) : 0.5
            SFQuickToolsPreferences.saveBarYRatio(ratio, workspaceId: workspaceId)
        default:
            draggingGrip = false
            onRequestLayout?()
        }
    }

    @objc private func handleCollapseSwipe(_ gr: UISwipeGestureRecognizer) {
        if gr.state == .ended {
            onCollapseRequested?()
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if touch.type == .pencil { return false }
        if gestureRecognizer is UISwipeGestureRecognizer {
            // Do not hijack grip vertical drag
            if let v = touch.view, v === gripArea { return false }
        }
        return true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        false
    }
}
