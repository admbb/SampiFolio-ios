import UIKit
import SFModel
import SFUIKitDesign

/// A true circle centered on the canvas edge. Only the visible arc receives touches.
@MainActor
private func installWheelGlass(in host: UIView, radius: CGFloat, quarter: Bool, quarterHeight: CGFloat = 200) {
    host.clipsToBounds = true
    let glass = SFDesignTokens.addGlass(to: host, shape: .rounded(radius))
    glass.autoresizingMask = []
    glass.frame = CGRect(x: quarter ? -radius : 0, y: quarter ? quarterHeight - radius : 0,
                         width: radius * 2, height: radius * 2)
    SFDesignTokens.configureGlassShape(glass, shape: .rounded(radius))
    glass.accessibilityIdentifier = quarter ? "brush.material" : "quick.material"
}

/// Top-left floating pill matching Android `GeminiTopBar` left cluster:
/// [Bookshelf | Notebook Title (tap to rename) | Canvas Mode chip (A4 / 无限)]
final class WorkspaceTopLeftPill: UIView {
    let pill = SFFloatingPillView(axis: .horizontal)
    private let bookshelfBtn = UIButton(type: .system)
    private let titleBtn = UIButton(type: .system)
    private let modeBtn = UIButton(type: .system)

    var onOpenBookshelf: (() -> Void)?
    var onRenameNotebook: (() -> Void)?
    var onSelectMode: ((SFCanvasMode) -> Void)?
    var onOpenNotebookSettings: (() -> Void)?

    private var currentMode: SFCanvasMode = .a4Paged

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        addSubview(pill)
        pill.contentStack.spacing = 4

        bookshelfBtn.setImage(UIImage(systemName: "books.vertical"), for: .normal)
        bookshelfBtn.tintColor = .label
        bookshelfBtn.accessibilityLabel = "书架"
        bookshelfBtn.widthAnchor.constraint(equalToConstant: 44).isActive = true
        bookshelfBtn.heightAnchor.constraint(equalToConstant: 44).isActive = true
        bookshelfBtn.addAction(UIAction { [weak self] _ in self?.onOpenBookshelf?() }, for: .touchUpInside)

        titleBtn.setTitle("数学讲义", for: .normal)
        titleBtn.setTitleColor(.label, for: .normal)
        titleBtn.titleLabel?.font = .preferredFont(forTextStyle: .subheadline)
        titleBtn.titleLabel?.adjustsFontForContentSizeCategory = true
        titleBtn.heightAnchor.constraint(equalToConstant: 44).isActive = true
        titleBtn.titleLabel?.lineBreakMode = .byTruncatingTail
        SFDesignTokens.padButton(titleBtn, vertical: 6, horizontal: 6)
        titleBtn.widthAnchor.constraint(lessThanOrEqualToConstant: 168).isActive = true
        titleBtn.accessibilityLabel = "重命名笔记"
        titleBtn.addAction(UIAction { [weak self] _ in self?.onRenameNotebook?() }, for: .touchUpInside)

        modeBtn.backgroundColor = SFDesignTokens.accent.withAlphaComponent(0.14)
        modeBtn.setTitleColor(SFDesignTokens.accent, for: .normal)
        modeBtn.titleLabel?.font = .preferredFont(forTextStyle: .caption1)
        modeBtn.titleLabel?.adjustsFontForContentSizeCategory = true
        modeBtn.layer.cornerRadius = 17
        modeBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 38).isActive = true
        modeBtn.layer.cornerCurve = .continuous
        SFDesignTokens.padButton(modeBtn, vertical: 5, horizontal: 10)
        modeBtn.showsMenuAsPrimaryAction = true
        modeBtn.accessibilityLabel = "切换画布模式"

        [bookshelfBtn, titleBtn, modeBtn].forEach { pill.contentStack.addArrangedSubview($0) }

        NSLayoutConstraint.activate([
            pill.topAnchor.constraint(equalTo: topAnchor),
            pill.bottomAnchor.constraint(equalTo: bottomAnchor),
            pill.leadingAnchor.constraint(equalTo: leadingAnchor),
            pill.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])
        update(title: "数学讲义", mode: .a4Paged)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    func updateCompact(isCompact: Bool) {
        titleBtn.isHidden = isCompact
        modeBtn.isHidden = isCompact
    }

    func update(title: String, mode: SFCanvasMode) {
        currentMode = mode
        titleBtn.setTitle(title, for: .normal)
        titleBtn.accessibilityValue = title
        modeBtn.setTitle(mode == .a4Paged ? "A4 ▾" : "无限 ▾", for: .normal)
        modeBtn.accessibilityValue = mode.displayName
        var actions: [UIMenuElement] = SFCanvasMode.allCases.map { item in
            UIAction(title: item.displayName, state: item == mode ? .on : .off) { [weak self] _ in
                self?.onSelectMode?(item)
            }
        }
        if mode == .a4Paged {
            let settings = UIMenu(options: .displayInline, children: [
                UIAction(title: "A4 笔记本与底纸设置", image: UIImage(systemName: "slider.horizontal.3")) { [weak self] _ in
                    self?.onOpenNotebookSettings?()
                }
            ])
            actions.append(settings)
        }
        modeBtn.menu = UIMenu(children: actions)
    }
}

/// Workspace commands grouped by notebook, classroom, and learning tools.
final class WorkspaceTopRightPill: UIView {
    let pill = SFFloatingPillView(axis: .horizontal)
    private let referenceBtn = UIButton(type: .system)
    private let bookmarkBtn = UIButton(type: .system)
    private let toolsBtn = UIButton(type: .system)
    private let moreBtn = UIButton(type: .system)
    private var isCompact = false
    private var bookmarked = false
    private var compareActive = false
    private var geoActive = false
    private var presentationMode = 0
    private var timerVisible = false
    private var spotlightVisible = false
    private var scratchpadVisible = false

    var onOpenReference: (() -> Void)?
    var onToggleCompare: (() -> Void)?
    var onOpenCollab: (() -> Void)?
    var onSelectPresentationMode: ((Int) -> Void)?
    var onToggleTimer: (() -> Void)?
    var onToggleSpotlight: (() -> Void)?
    var onToggleScratchpad: (() -> Void)?
    var onOpenAI: (() -> Void)?
    var onToggleGeoGebra: (() -> Void)?
    var onToggleBookmark: (() -> Void)?
    var onOpenMore: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        addSubview(pill)
        pill.contentStack.spacing = 2

        configure(referenceBtn, symbol: "folder", label: "资料预览")
        referenceBtn.addAction(UIAction { [weak self] _ in self?.onOpenReference?() }, for: .touchUpInside)
        configure(bookmarkBtn, symbol: "bookmark", label: "书签")
        bookmarkBtn.addAction(UIAction { [weak self] _ in self?.onToggleBookmark?() }, for: .touchUpInside)
        configure(toolsBtn, symbol: "square.grid.2x2", label: "工作区工具")
        toolsBtn.showsMenuAsPrimaryAction = true
        configure(moreBtn, symbol: "ellipsis", label: "更多操作")
        moreBtn.addAction(UIAction { [weak self] _ in self?.onOpenMore?() }, for: .touchUpInside)
        [referenceBtn, bookmarkBtn, toolsBtn, moreBtn].forEach { pill.contentStack.addArrangedSubview($0) }
        NSLayoutConstraint.activate([
            pill.topAnchor.constraint(equalTo: topAnchor),
            pill.bottomAnchor.constraint(equalTo: bottomAnchor),
            pill.leadingAnchor.constraint(equalTo: leadingAnchor),
            pill.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])
        refreshMenu()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    private func configure(_ button: UIButton, symbol: String, label: String) {
        button.setImage(UIImage(systemName: symbol), for: .normal)
        button.setPreferredSymbolConfiguration(SFDesignTokens.actionSymbolConfiguration, forImageIn: .normal)
        button.tintColor = .label
        button.accessibilityLabel = label
        // Hidden arranged buttons must be able to collapse in narrow windows.
        let width = button.widthAnchor.constraint(equalToConstant: 44)
        width.priority = UILayoutPriority(999)
        width.isActive = true
        button.heightAnchor.constraint(equalToConstant: 44).isActive = true
    }

    func updateCompact(isCompact: Bool) {
        guard self.isCompact != isCompact else { return }
        self.isCompact = isCompact
        referenceBtn.isHidden = isCompact
        bookmarkBtn.isHidden = isCompact
        refreshMenu()
    }

    private func refreshMenu() {
        let documents = UIMenu(title: "当前笔记", options: .displayInline, children: [
            UIAction(title: "资料预览", image: UIImage(systemName: "folder")) { [weak self] _ in self?.onOpenReference?() },
            UIAction(title: bookmarked ? "移除书签" : "添加书签", image: UIImage(systemName: bookmarked ? "bookmark.fill" : "bookmark")) { [weak self] _ in self?.onToggleBookmark?() },
            UIAction(title: "左右分屏对照", image: UIImage(systemName: "rectangle.split.2x1"), state: compareActive ? .on : .off) { [weak self] _ in self?.onToggleCompare?() }
        ])
        let presentation = UIMenu(title: "外接投影", image: UIImage(systemName: "airplayvideo"), children: [
            UIAction(title: "实时同步", state: presentationMode == 0 ? .on : .off) { [weak self] _ in self?.onSelectPresentationMode?(0) },
            UIAction(title: "冻结画面", state: presentationMode == 1 ? .on : .off) { [weak self] _ in self?.onSelectPresentationMode?(1) },
            UIAction(title: "黑屏", state: presentationMode == 2 ? .on : .off) { [weak self] _ in self?.onSelectPresentationMode?(2) }
        ])
        let classroom = UIMenu(title: "课堂", options: .displayInline, children: [
            UIAction(title: "局域网协作", image: UIImage(systemName: "person.2")) { [weak self] _ in self?.onOpenCollab?() },
            presentation,
            UIAction(title: "计时器", image: UIImage(systemName: "timer"), state: timerVisible ? .on : .off) { [weak self] _ in self?.onToggleTimer?() },
            UIAction(title: "聚光灯", image: UIImage(systemName: "flashlight.on.fill"), state: spotlightVisible ? .on : .off) { [weak self] _ in self?.onToggleSpotlight?() },
            UIAction(title: "草稿纸", image: UIImage(systemName: "note.text"), state: scratchpadVisible ? .on : .off) { [weak self] _ in self?.onToggleScratchpad?() }
        ])
        let learning = UIMenu(title: "学习工具", options: .displayInline, children: [
            UIAction(title: "GeoGebra", image: UIImage(systemName: "point.3.connected.trianglepath.dotted"), state: geoActive ? .on : .off) { [weak self] _ in self?.onToggleGeoGebra?() },
            UIAction(title: "AI 助教", image: UIImage(systemName: "sparkles")) { [weak self] _ in self?.onOpenAI?() }
        ])
        toolsBtn.menu = UIMenu(children: [documents, classroom, learning])
    }

    func updateBookmark(_ bookmarked: Bool) {
        self.bookmarked = bookmarked
        bookmarkBtn.setImage(UIImage(systemName: bookmarked ? "bookmark.fill" : "bookmark"), for: .normal)
        bookmarkBtn.tintColor = bookmarked ? .systemOrange : .label
        bookmarkBtn.accessibilityValue = bookmarked ? "已添加" : "未添加"
        refreshMenu()
    }
    func updateCompareActive(_ active: Bool) { compareActive = active; refreshMenu() }
    func updateGeoGebraActive(_ active: Bool) { geoActive = active; refreshMenu() }
    func updatePresentationMode(_ mode: Int) { presentationMode = mode; refreshMenu() }
    func updateClassroomStates(timerVisible: Bool, spotlightVisible: Bool, scratchpadVisible: Bool) {
        self.timerVisible = timerVisible
        self.spotlightVisible = spotlightVisible
        self.scratchpadVisible = scratchpadVisible
        refreshMenu()
    }
}

/// Bottom-right floating pill matching Android `PagePill`:
/// [ ‹ | 1/N | › | 75% (tap to reset zoom) ]
final class WorkspacePagePill: UIView {
    let pill = SFFloatingPillView(axis: .horizontal)
    private let prevBtn = UIButton(type: .system)
    private let pageBtn = UIButton(type: .system)
    private let nextBtn = UIButton(type: .system)
    private let zoomBtn = UIButton(type: .system)

    var onPrevPage: (() -> Void)?
    var onNextPage: (() -> Void)?
    var onOpenPageManager: (() -> Void)?
    var onResetZoom: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        addSubview(pill)
        pill.contentStack.spacing = 2

        prevBtn.setImage(UIImage(systemName: "chevron.left"), for: .normal)
        prevBtn.tintColor = .label
        prevBtn.accessibilityLabel = "上一页"
        configureSmallBtn(prevBtn)
        prevBtn.addAction(UIAction { [weak self] _ in self?.onPrevPage?() }, for: .touchUpInside)

        pageBtn.heightAnchor.constraint(equalToConstant: 44).isActive = true
        pageBtn.setTitle("1 / 1", for: .normal)
        pageBtn.setTitleColor(.label, for: .normal)
        pageBtn.titleLabel?.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        SFDesignTokens.padButton(pageBtn, vertical: 6, horizontal: 6)
        pageBtn.accessibilityLabel = "页面管理"
        pageBtn.addAction(UIAction { [weak self] _ in self?.onOpenPageManager?() }, for: .touchUpInside)

        nextBtn.setImage(UIImage(systemName: "chevron.right"), for: .normal)
        nextBtn.tintColor = .label
        nextBtn.accessibilityLabel = "下一页"
        configureSmallBtn(nextBtn)
        nextBtn.addAction(UIAction { [weak self] _ in self?.onNextPage?() }, for: .touchUpInside)

        let divider = UIView()
        divider.backgroundColor = UIColor.separator.withAlphaComponent(0.6)
        divider.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            divider.widthAnchor.constraint(equalToConstant: 1),
            divider.heightAnchor.constraint(equalToConstant: 16)
        ])

        zoomBtn.setTitle("100%", for: .normal)
        zoomBtn.setTitleColor(SFDesignTokens.accent, for: .normal)
        zoomBtn.backgroundColor = SFDesignTokens.accentSoft
        zoomBtn.layer.cornerRadius = 17
        zoomBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 38).isActive = true
        zoomBtn.layer.cornerCurve = .continuous
        zoomBtn.titleLabel?.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        SFDesignTokens.padButton(zoomBtn, vertical: 5, horizontal: 10)
        zoomBtn.accessibilityLabel = "重置缩放"
        zoomBtn.addAction(UIAction { [weak self] _ in self?.onResetZoom?() }, for: .touchUpInside)

        [prevBtn, pageBtn, nextBtn, divider, zoomBtn].forEach { pill.contentStack.addArrangedSubview($0) }

        NSLayoutConstraint.activate([
            pill.topAnchor.constraint(equalTo: topAnchor),
            pill.bottomAnchor.constraint(equalTo: bottomAnchor),
            pill.leadingAnchor.constraint(equalTo: leadingAnchor),
            pill.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    private func configureSmallBtn(_ btn: UIButton) {
        btn.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            btn.widthAnchor.constraint(equalToConstant: 44),
            btn.heightAnchor.constraint(equalToConstant: 44)
        ])
    }

    func updatePage(index: Int, count: Int) {
        let safeCount = max(1, count)
        let safeIndex = max(0, min(safeCount - 1, index))
        pageBtn.setTitle("\(safeIndex + 1) / \(safeCount)", for: .normal)
        pageBtn.accessibilityValue = "第 \(safeIndex + 1) 页，共 \(safeCount) 页"
        prevBtn.isEnabled = safeIndex > 0
        nextBtn.isEnabled = safeIndex + 1 < safeCount
    }

    func updateZoomPercent(_ pct: Int) {
        zoomBtn.setTitle("\(pct)%", for: .normal)
        zoomBtn.accessibilityValue = "\(pct)%"
    }
}

/// 224pt 4-layer bottom-left quarter-disc Brush Wheel (Brief v2 §01–§03):
/// - Layer 1 (r₁=192): Pin, 6 equal 30pt ink circles (or `整笔`/`局部` capsules in eraser mode), Settings
/// - Layer 2 (r₂=160): 5 tapered round-cap thickness arc segments (8°..82°, widths 2.0..8.0pt)
/// - Layer 3 (r₃=127): 4 horizontal upright quick actions (12°/34°/56°/78°, 32pt, long-press swap)
/// - Layer 4 (r<111): optical preview & monospaced readout centered at (48, H-48)
final class BrushQuickWheelView: UIView, UIContextMenuInteractionDelegate {
    private static let wheelSize: CGFloat = SFBrushWheelGeometry.discRadius
    private static let outerRadius: CGFloat = SFBrushWheelGeometry.discRadius

    private let toggleBtn = UIButton(type: .system)
    private let discContainer = UIView()
    private let arcView = BrushQuarterArcCanvasView()
    private let pinBtn = UIButton(type: .system)
    private let settingsBtn = UIButton(type: .system)
    private let readoutLabel = UILabel()
    private let strokePreview = SineStrokePreviewView()
    private let eraserRingView = UIView()
    private let arcAccessibilityElement = BrushArcAccessibilityElement()
    private var colorButtons: [UIButton] = []
    private var eraserModeButtons: [UIButton] = []
    private var quickActionButtons: [UIButton] = []
    private var quickSlots: [SFBrushQuickAction] = SFBrushControlPreferences.quickSlots()
    private var activeActionKinds = Set<SFFloatingWindowKind>()
    private var lastPrecisionEraserStep: Int = 2
    private var canvasScale: CGFloat = 1.0

    private(set) var isExpanded = false
    private(set) var isPinned = false
    private var brush = SFBrushState()
    private var palette: [UInt32] = SFDesignTokens.inkPalette
    private var draggingArc = false
    private var activeDragStep: Int?
    private let haptic = UISelectionFeedbackGenerator()
    private var longPressActionIndex: Int?

    var onBrushChanged: ((SFBrushState) -> Void)?
    var onExpansionChanged: ((Bool) -> Void)?
    var onQuickAction: ((SFBrushQuickAction) -> Void)?
    var onOpenColorPicker: (() -> Void)?
    var onOpenPaperSettings: (() -> Void)?
    var onOpenAppSettings: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        if let savedColors = UserDefaults.standard.array(forKey: SFBrushControlPreferences.customPaletteKey) as? [NSNumber],
           !savedColors.isEmpty {
            palette = savedColors.map { $0.uint32Value }
        }
        if UserDefaults.standard.object(forKey: SFBrushControlPreferences.pinnedKey) == nil {
            isPinned = true
        } else {
            isPinned = UserDefaults.standard.bool(forKey: SFBrushControlPreferences.pinnedKey)
        }
        isExpanded = isPinned

        // Collapsed 44pt circular single-layer glass bubble at (16, H - 16 - 44)
        toggleBtn.translatesAutoresizingMaskIntoConstraints = false
        toggleBtn.backgroundColor = .clear
        toggleBtn.layer.cornerRadius = SFBrushWheelGeometry.collapsedBubbleSize * 0.5
        SFDesignTokens.addGlass(to: toggleBtn, shape: .capsule, interactive: true)
        toggleBtn.accessibilityLabel = "展开画笔圆盘"
        toggleBtn.addAction(UIAction { [weak self] _ in self?.setExpanded(true) }, for: .touchUpInside)

        // Expanded single-layer quarter-disc glass (R = 224pt, zero extra fills/dividers)
        discContainer.translatesAutoresizingMaskIntoConstraints = false
        discContainer.backgroundColor = .clear
        installWheelGlass(in: discContainer, radius: Self.wheelSize, quarter: true, quarterHeight: Self.wheelSize)

        arcView.translatesAutoresizingMaskIntoConstraints = false
        arcView.isUserInteractionEnabled = false
        discContainer.addSubview(arcView)

        // Layer 1 endpoint 0: Pin button
        configureOuterRingButton(pinBtn)
        pinBtn.accessibilityLabel = "固定画笔圆盘"
        pinBtn.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.setPinned(!self.isPinned)
        }, for: .touchUpInside)
        discContainer.addSubview(pinBtn)

        // Layer 1 endpoint 7: Settings button
        configureOuterRingButton(settingsBtn)
        settingsBtn.setImage(UIImage(systemName: "gearshape.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: SFBrushWheelGeometry.outerIconSize, weight: .medium)), for: .normal)
        settingsBtn.tintColor = .secondaryLabel
        settingsBtn.accessibilityLabel = "画笔与颜色设置"
        settingsBtn.showsMenuAsPrimaryAction = true
        settingsBtn.menu = makeSettingsMenu()
        discContainer.addSubview(settingsBtn)

        // Layer 4: optical preview + monospaced readout centered at (48, H - 48) inside r < 111
        strokePreview.isUserInteractionEnabled = false
        discContainer.addSubview(strokePreview)

        eraserRingView.isUserInteractionEnabled = false
        eraserRingView.backgroundColor = .clear
        eraserRingView.layer.borderWidth = 1.6
        eraserRingView.isHidden = true
        discContainer.addSubview(eraserRingView)

        readoutLabel.textAlignment = .center
        readoutLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .bold)
        readoutLabel.textColor = .label
        readoutLabel.isUserInteractionEnabled = false
        discContainer.addSubview(readoutLabel)

        // Unified thickness arc gesture (finger/pointer only; Pencil falls through outside band)
        let arcPan = UIPanGestureRecognizer(target: self, action: #selector(handleArcGesture(_:)))
        arcPan.maximumNumberOfTouches = 1
        arcPan.allowedTouchTypes = [
            NSNumber(value: UITouch.TouchType.direct.rawValue),
            NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)
        ]
        discContainer.addGestureRecognizer(arcPan)

        let arcTap = UITapGestureRecognizer(target: self, action: #selector(handleArcTap(_:)))
        arcTap.allowedTouchTypes = [
            NSNumber(value: UITouch.TouchType.direct.rawValue),
            NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)
        ]
        discContainer.addGestureRecognizer(arcTap)

        arcAccessibilityElement.accessibilityContainer = discContainer
        arcAccessibilityElement.onAdjust = { [weak self] increment in
            self?.stepThickness(by: increment ? 1 : -1)
        }

        addSubview(discContainer)
        addSubview(toggleBtn)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: Self.wheelSize),
            heightAnchor.constraint(equalToConstant: Self.wheelSize),

            discContainer.topAnchor.constraint(equalTo: topAnchor),
            discContainer.bottomAnchor.constraint(equalTo: bottomAnchor),
            discContainer.leadingAnchor.constraint(equalTo: leadingAnchor),
            discContainer.trailingAnchor.constraint(equalTo: trailingAnchor),

            arcView.topAnchor.constraint(equalTo: discContainer.topAnchor),
            arcView.bottomAnchor.constraint(equalTo: discContainer.bottomAnchor),
            arcView.leadingAnchor.constraint(equalTo: discContainer.leadingAnchor),
            arcView.trailingAnchor.constraint(equalTo: discContainer.trailingAnchor),

            toggleBtn.leadingAnchor.constraint(equalTo: leadingAnchor, constant: SFBrushWheelGeometry.collapsedEdgeInset),
            toggleBtn.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -SFBrushWheelGeometry.collapsedEdgeInset),
            toggleBtn.widthAnchor.constraint(equalToConstant: SFBrushWheelGeometry.collapsedBubbleSize),
            toggleBtn.heightAnchor.constraint(equalToConstant: SFBrushWheelGeometry.collapsedBubbleSize)
        ])

        discContainer.isHidden = !isExpanded
        toggleBtn.isHidden = isExpanded
        layoutFixedPositions()
        refreshPinButton()
        rebuildColorAndEraserSlots()
        rebuildQuickActionSlots()
        refreshVisuals()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func layoutSubviews() {
        super.layoutSubviews()
        layoutFixedPositions()
        if let glass = discContainer.subviews.first(where: { $0.accessibilityIdentifier == "brush.material" }) {
            let r = Self.wheelSize
            glass.frame = CGRect(x: -r, y: bounds.height - r, width: r * 2, height: r * 2)
        }
    }

    private func layoutFixedPositions() {
        let h = bounds.height > 0 ? bounds.height : Self.wheelSize
        let pinPt = SFBrushWheelGeometry.polarPoint(radius: SFBrushWheelGeometry.outerRadius, angleDeg: SFBrushWheelGeometry.outerAnglesDeg[0], height: h)
        pinBtn.bounds = CGRect(x: 0, y: 0, width: SFBrushWheelGeometry.outerDiameter, height: SFBrushWheelGeometry.outerDiameter)
        pinBtn.center = pinPt

        let setPt = SFBrushWheelGeometry.polarPoint(radius: SFBrushWheelGeometry.outerRadius, angleDeg: SFBrushWheelGeometry.outerAnglesDeg[7], height: h)
        settingsBtn.bounds = CGRect(x: 0, y: 0, width: SFBrushWheelGeometry.outerDiameter, height: SFBrushWheelGeometry.outerDiameter)
        settingsBtn.center = setPt

        let optCenter = CGPoint(x: SFBrushWheelGeometry.previewOpticalCenterOffset.x, y: h - SFBrushWheelGeometry.previewOpticalCenterOffset.y)
        strokePreview.bounds = CGRect(x: 0, y: 0, width: 58, height: 22)
        strokePreview.center = CGPoint(x: optCenter.x, y: optCenter.y - 10)
        readoutLabel.bounds = CGRect(x: 0, y: 0, width: 70, height: 16)
        readoutLabel.center = CGPoint(x: optCenter.x, y: optCenter.y + 12)

        let mid = SFBrushWheelGeometry.polarPoint(radius: SFBrushWheelGeometry.arcRadius, angleDeg: 45, height: h)
        arcAccessibilityElement.accessibilityFrameInContainerSpace = CGRect(x: mid.x - 32, y: mid.y - 32, width: 64, height: 64)

        for (i, b) in colorButtons.enumerated() where i < 6 {
            b.center = SFBrushWheelGeometry.polarPoint(radius: SFBrushWheelGeometry.outerRadius, angleDeg: SFBrushWheelGeometry.outerAnglesDeg[i + 1], height: h)
        }
        for (i, b) in eraserModeButtons.enumerated() where i < 2 {
            b.center = SFBrushWheelGeometry.polarPoint(radius: SFBrushWheelGeometry.outerRadius, angleDeg: SFBrushWheelGeometry.eraserModeAnglesDeg[i], height: h)
        }
        for (i, b) in quickActionButtons.enumerated() where i < 4 {
            b.center = SFBrushWheelGeometry.polarPoint(radius: SFBrushWheelGeometry.innerRadius, angleDeg: SFBrushWheelGeometry.innerActionAnglesDeg[i], height: h)
        }
    }

    // Strict synchronized hit-testing: transparent corners & collapsed blank area pass straight to Metal canvas.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard !isHidden, alpha > 0.01 else { return false }
        if !isExpanded {
            return toggleBtn.frame.contains(point)
        }
        return SFBrushWheelGeometry.isInsideQuarterDisc(point, height: bounds.height)
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden, alpha > 0.01 else { return nil }
        if !isExpanded {
            let local = convert(point, to: toggleBtn)
            return toggleBtn.bounds.contains(local) ? toggleBtn : nil
        }
        guard let target = SFBrushWheelGeometry.hitTarget(
            at: point,
            height: bounds.height,
            isEraser: brush.tool == .eraser,
            eraserMode: brush.eraserMode
        ) else {
            return SFBrushWheelGeometry.isInsideQuarterDisc(point, height: bounds.height) ? discContainer : nil
        }
        switch target {
        case .thicknessArc: return discContainer
        case .pin: return pinBtn
        case .settings: return settingsBtn
        case .color(let i): return colorButtons.indices.contains(i) ? colorButtons[i] : nil
        case .eraserMode(let i): return eraserModeButtons.indices.contains(i) ? eraserModeButtons[i] : nil
        case .quickAction(let i): return quickActionButtons.indices.contains(i) ? quickActionButtons[i] : nil
        }
    }

    func setExpanded(_ expanded: Bool) {
        guard isExpanded != expanded else { return }
        isExpanded = expanded
        let reduce = UIAccessibility.isReduceMotionEnabled
        if reduce {
            discContainer.isHidden = !expanded
            toggleBtn.isHidden = expanded
        } else {
            discContainer.isHidden = !expanded
            toggleBtn.isHidden = expanded
        }
        onExpansionChanged?(expanded)
    }

    func setPinned(_ pinned: Bool) {
        isPinned = pinned
        UserDefaults.standard.set(pinned, forKey: SFBrushControlPreferences.pinnedKey)
        refreshPinButton()
        if !isHidden {
            setExpanded(pinned)
        }
    }

    func setCanvasScale(_ scale: CGFloat) {
        guard scale.isFinite, scale > 0.05 else { return }
        if abs(canvasScale - scale) > 0.01 {
            canvasScale = scale
            if brush.tool == .eraser {
                refreshVisuals()
            }
        }
    }

    func setActiveQuickActionKinds(_ kinds: Set<SFFloatingWindowKind>) {
        guard activeActionKinds != kinds else { return }
        activeActionKinds = kinds
        refreshQuickActionHighlights()
    }

    func reloadQuickSlots() {
        quickSlots = SFBrushControlPreferences.quickSlots()
        rebuildQuickActionSlots()
        refreshQuickActionHighlights()
    }

    func addCustomColor(_ color: UIColor) {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard color.getRed(&r, green: &g, blue: &b, alpha: &a) else { return }
        let argb: UInt32 = 0xFF000000
            | (UInt32((r * 255).rounded()) << 16)
            | (UInt32((g * 255).rounded()) << 8)
            | UInt32((b * 255).rounded())
        if let idx = palette.firstIndex(of: argb) {
            palette.remove(at: idx)
        }
        palette.insert(argb, at: 0)
        if palette.count > 6 { palette = Array(palette.prefix(6)) }
        UserDefaults.standard.set(palette.map { NSNumber(value: $0) }, forKey: SFBrushControlPreferences.customPaletteKey)
        brush.colorARGB = argb
        rebuildColorAndEraserSlots()
        refreshVisuals()
        onBrushChanged?(brush)
    }

    func resetPalette() {
        palette = Array(SFDesignTokens.inkPalette.prefix(6))
        UserDefaults.standard.removeObject(forKey: SFBrushControlPreferences.customPaletteKey)
        rebuildColorAndEraserSlots()
        refreshVisuals()
    }

    /// Updates UI to reflect `newBrush` WITHOUT quantizing continuous `brush.width`.
    func syncBrush(_ newBrush: SFBrushState, allowedByLayout: Bool = true) {
        let toolChanged = brush.tool != newBrush.tool
        brush = newBrush
        if newBrush.tool == .eraser && newBrush.eraserMode == SFEraserMode.precision.rawValue {
            lastPrecisionEraserStep = SFBrushWidthScale.nearestStepIndex(for: newBrush.width, tool: .eraser)
        }
        let visibleForTool = allowedByLayout && [.pen, .pencil, .highlighter, .eraser].contains(newBrush.tool)
        isHidden = !visibleForTool
        if !visibleForTool && isExpanded {
            discContainer.isHidden = true
            toggleBtn.isHidden = false
            isExpanded = false
        } else if visibleForTool && isPinned && !isExpanded {
            discContainer.isHidden = false
            toggleBtn.isHidden = true
            isExpanded = true
        }
        if toolChanged { rebuildColorAndEraserSlots() }
        refreshVisuals()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        refreshPinButton()
        refreshQuickActionHighlights()
        refreshVisuals()
    }

    private func configureOuterRingButton(_ b: UIButton) {
        b.bounds = CGRect(x: 0, y: 0, width: SFBrushWheelGeometry.outerDiameter, height: SFBrushWheelGeometry.outerDiameter)
        b.layer.cornerRadius = SFBrushWheelGeometry.outerDiameter * 0.5
        b.backgroundColor = .clear
        b.layer.borderWidth = 1.2
        b.layer.borderColor = UIColor.separator.resolvedColor(with: traitCollection).cgColor
    }

    private func refreshPinButton() {
        let cfg = UIImage.SymbolConfiguration(pointSize: SFBrushWheelGeometry.outerIconSize, weight: .semibold)
        pinBtn.setImage(UIImage(systemName: isPinned ? "pin.fill" : "pin", withConfiguration: cfg), for: .normal)
        pinBtn.accessibilityValue = isPinned ? "已固定" : "未固定"
        pinBtn.backgroundColor = .clear
        pinBtn.tintColor = isPinned ? SFDesignTokens.brandAccent : .secondaryLabel
        pinBtn.layer.borderColor = (isPinned ? SFDesignTokens.brandAccent : UIColor.separator).resolvedColor(with: traitCollection).cgColor
    }

    private func makeSettingsMenu() -> UIMenu {
        UIMenu(title: "画笔与色板", children: [
            UIAction(title: "自定义画笔颜色…", image: UIImage(systemName: "eyedropper")) { [weak self] _ in
                self?.onOpenColorPicker?()
            },
            UIAction(title: "重置默认 6 色", image: UIImage(systemName: "arrow.counterclockwise")) { [weak self] _ in
                self?.resetPalette()
            },
            UIAction(title: "纸张与底纸设置", image: UIImage(systemName: "doc.richtext")) { [weak self] _ in
                self?.onOpenPaperSettings?()
            },
            UIAction(title: "应用设置…", image: UIImage(systemName: "gearshape.fill")) { [weak self] _ in
                self?.onOpenAppSettings?()
            },
            UIAction(title: "收起画笔圆盘", image: UIImage(systemName: "chevron.down")) { [weak self] _ in
                self?.setPinned(false)
            }
        ])
    }

    private func rebuildColorAndEraserSlots() {
        colorButtons.forEach { $0.removeFromSuperview() }
        colorButtons.removeAll()
        eraserModeButtons.forEach { $0.removeFromSuperview() }
        eraserModeButtons.removeAll()

        let h = bounds.height > 0 ? bounds.height : Self.wheelSize
        let isEraser = (brush.tool == .eraser)
        let activeColors = Array(palette.prefix(6))
        let names = ["墨黑", "蓝色", "红色", "绿色", "紫色", "橙色"]

        if isEraser {
            let modes: [(String, UInt8, String)] = [("整笔", SFEraserMode.stroke.rawValue, "整笔擦除"), ("局部", SFEraserMode.precision.rawValue, "局部擦除")]
            for (i, item) in modes.enumerated() {
                let b = UIButton(type: .system)
                b.setTitle(item.0, for: .normal)
                b.titleLabel?.font = .systemFont(ofSize: 11, weight: .semibold)
                b.bounds = CGRect(x: 0, y: 0, width: 44, height: 26)
                b.center = SFBrushWheelGeometry.polarPoint(radius: SFBrushWheelGeometry.outerRadius, angleDeg: SFBrushWheelGeometry.eraserModeAnglesDeg[i], height: h)
                b.layer.cornerRadius = 13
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
                discContainer.addSubview(b)
                eraserModeButtons.append(b)
            }
        } else {
            for i in 0..<activeColors.count {
                let argb = activeColors[i]
                let b = UIButton(type: .system)
                configureOuterRingButton(b)
                b.center = SFBrushWheelGeometry.polarPoint(radius: SFBrushWheelGeometry.outerRadius, angleDeg: SFBrushWheelGeometry.outerAnglesDeg[i + 1], height: h)
                let core = UIView()
                core.isUserInteractionEnabled = false
                core.backgroundColor = Self.color(argb: argb)
                core.layer.cornerRadius = SFBrushWheelGeometry.inkCoreDiameter * 0.5
                core.frame = CGRect(
                    x: (SFBrushWheelGeometry.outerDiameter - SFBrushWheelGeometry.inkCoreDiameter) * 0.5,
                    y: (SFBrushWheelGeometry.outerDiameter - SFBrushWheelGeometry.inkCoreDiameter) * 0.5,
                    width: SFBrushWheelGeometry.inkCoreDiameter,
                    height: SFBrushWheelGeometry.inkCoreDiameter
                )
                core.layer.borderWidth = 0.5
                core.layer.borderColor = UIColor.label.withAlphaComponent(0.14).cgColor
                b.addSubview(core)

                let name = SFDesignTokens.inkPalette.firstIndex(of: argb).map { names[$0] }
                b.accessibilityLabel = name ?? String(format: "自定义颜色 #%06X", argb & 0xFFFFFF)
                b.tag = Int(bitPattern: UInt(argb))
                b.addAction(UIAction { [weak self] _ in
                    guard let self else { return }
                    self.brush.colorARGB = argb
                    self.refreshVisuals()
                    self.onBrushChanged?(self.brush)
                    if !self.isPinned { self.setExpanded(false) }
                }, for: .touchUpInside)
                discContainer.addSubview(b)
                colorButtons.append(b)
            }
        }
        rebuildAccessibilityElements()
    }

    private func rebuildQuickActionSlots() {
        quickActionButtons.forEach { $0.removeFromSuperview() }
        quickActionButtons.removeAll()
        let h = bounds.height > 0 ? bounds.height : Self.wheelSize
        let iconCfg = UIImage.SymbolConfiguration(pointSize: SFBrushWheelGeometry.innerIconSize, weight: .semibold)
        for i in 0..<4 {
            let action = quickSlots[i]
            let b = UIButton(type: .system)
            b.bounds = CGRect(x: 0, y: 0, width: SFBrushWheelGeometry.innerDiameter, height: SFBrushWheelGeometry.innerDiameter)
            b.center = SFBrushWheelGeometry.polarPoint(radius: SFBrushWheelGeometry.innerRadius, angleDeg: SFBrushWheelGeometry.innerActionAnglesDeg[i], height: h)
            b.layer.cornerRadius = SFBrushWheelGeometry.innerDiameter * 0.5
            b.backgroundColor = .clear
            b.layer.borderWidth = 1.2
            b.setImage(UIImage(systemName: action.sfSymbolName, withConfiguration: iconCfg), for: .normal)
            b.accessibilityLabel = action.displayName
            b.accessibilityHint = "轻点打开或召回，长按替换快捷动作"
            b.tag = 500 + i
            b.addAction(UIAction { [weak self] _ in
                guard let self, self.quickSlots.indices.contains(i) else { return }
                self.onQuickAction?(self.quickSlots[i])
            }, for: .touchUpInside)
            b.addInteraction(UIContextMenuInteraction(delegate: self))
            discContainer.addSubview(b)
            quickActionButtons.append(b)
        }
        rebuildAccessibilityElements()
    }

    private func refreshQuickActionHighlights() {
        for (i, b) in quickActionButtons.enumerated() where quickSlots.indices.contains(i) {
            let action = quickSlots[i]
            let active = activeActionKinds.contains(action.windowKind)
            let tint = active ? SFDesignTokens.brandAccent : UIColor.label.withAlphaComponent(0.78)
            let border = active ? SFDesignTokens.brandAccent : UIColor.separator
            b.tintColor = tint
            b.layer.borderColor = border.resolvedColor(with: traitCollection).cgColor
            b.accessibilityValue = active ? "已打开" : "未打开"
        }
    }

    private func rebuildAccessibilityElements() {
        let isEraser = brush.tool == .eraser
        let isStrokeEraser = isEraser && brush.eraserMode == SFEraserMode.stroke.rawValue
        var elements: [Any] = [pinBtn]
        if isEraser {
            elements.append(contentsOf: eraserModeButtons)
        } else {
            elements.append(contentsOf: colorButtons)
        }
        elements.append(settingsBtn)
        if !isStrokeEraser {
            elements.append(arcAccessibilityElement)
        }
        elements.append(contentsOf: quickActionButtons)
        discContainer.accessibilityElements = elements
    }

    private func refreshVisuals() {
        let isEraser = brush.tool == .eraser
        let isStrokeEraser = isEraser && brush.eraserMode == SFEraserMode.stroke.rawValue
        let (minW, maxW) = SFBrushWidthScale.range(for: brush.tool)
        let clamped = max(minW, min(maxW, brush.width))
        let displayStep = isStrokeEraser ? lastPrecisionEraserStep : SFBrushWidthScale.nearestStepIndex(for: clamped, tool: brush.tool)
        let tint = isEraser ? SFDesignTokens.brandAccent : Self.color(argb: brush.colorARGB)

        arcView.activeStep = displayStep
        arcView.activeTint = tint
        arcView.isDisabled = isStrokeEraser
        arcView.setNeedsDisplay()

        arcAccessibilityElement.accessibilityLabel = isEraser ? "局部橡皮粗细" : "画笔粗细"
        arcAccessibilityElement.accessibilityValue = String(format: "第 %d 档，%.1f px", displayStep + 1, clamped)

        let optCenter = CGPoint(
            x: SFBrushWheelGeometry.previewOpticalCenterOffset.x,
            y: (bounds.height > 0 ? bounds.height : Self.wheelSize) - SFBrushWheelGeometry.previewOpticalCenterOffset.y
        )

        if isStrokeEraser {
            strokePreview.isHidden = true
            eraserRingView.isHidden = true
            readoutLabel.text = "整笔"
            readoutLabel.center = optCenter
        } else if isEraser {
            strokePreview.isHidden = true
            eraserRingView.isHidden = false
            // Real-size eraser ring preview matched to canvas screen scale, capped neatly inside r < 111.
            let rawDiameter = CGFloat(clamped) * max(0.25, canvasScale)
            let diameter = max(8, min(42, rawDiameter))
            eraserRingView.bounds = CGRect(x: 0, y: 0, width: diameter, height: diameter)
            eraserRingView.center = CGPoint(x: optCenter.x, y: optCenter.y - 10)
            eraserRingView.layer.cornerRadius = diameter * 0.5
            eraserRingView.layer.borderColor = SFDesignTokens.brandAccent.resolvedColor(with: traitCollection).cgColor
            readoutLabel.text = String(format: "%.1f px", clamped)
            readoutLabel.center = CGPoint(x: optCenter.x, y: optCenter.y + 18)
        } else {
            eraserRingView.isHidden = true
            strokePreview.isHidden = false
            strokePreview.strokeColor = tint
            strokePreview.strokeWidth = max(1.4, min(9.0, CGFloat(clamped) * 0.55))
            strokePreview.center = CGPoint(x: optCenter.x, y: optCenter.y - 10)
            readoutLabel.text = String(format: "%.1f px", clamped)
            readoutLabel.center = CGPoint(x: optCenter.x, y: optCenter.y + 12)
        }

        // Collapsed 44pt bubble preview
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

        // Layer 1 state highlight — NEVER changes outer diameter, center, or border width!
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
        rebuildAccessibilityElements()
    }

    private func stepThickness(by delta: Int) {
        guard !(brush.tool == .eraser && brush.eraserMode == SFEraserMode.stroke.rawValue) else { return }
        let cur = SFBrushWidthScale.nearestStepIndex(for: brush.width, tool: brush.tool)
        let next = max(0, min(4, cur + delta))
        guard next != cur else { return }
        commitArcStep(next)
    }

    private func commitArcStep(_ step: Int) {
        if brush.tool == .eraser {
            lastPrecisionEraserStep = step
        }
        brush.width = SFBrushWidthScale.value(at: step, tool: brush.tool)
        haptic.selectionChanged()
        refreshVisuals()
        onBrushChanged?(brush)
    }

    @objc private func handleArcTap(_ gr: UITapGestureRecognizer) {
        guard !(brush.tool == .eraser && brush.eraserMode == SFEraserMode.stroke.rawValue) else { return }
        let p = gr.location(in: discContainer)
        guard SFBrushWheelGeometry.isInsideArcBand(p, height: bounds.height) else { return }
        let (_, deg) = SFBrushWheelGeometry.polarCoords(point: p, height: bounds.height)
        let step = SFBrushWheelGeometry.arcStepIndex(forAngleDeg: deg, currentStep: nil, hysteresisDeg: 0)
        commitArcStep(step)
        if !isPinned { setExpanded(false) }
    }

    @objc private func handleArcGesture(_ gr: UIPanGestureRecognizer) {
        let p = gr.location(in: discContainer)
        let isStrokeEraser = brush.tool == .eraser && brush.eraserMode == SFEraserMode.stroke.rawValue
        switch gr.state {
        case .began:
            guard !isStrokeEraser, SFBrushWheelGeometry.isInsideArcBand(p, height: bounds.height) else {
                draggingArc = false
                activeDragStep = nil
                return
            }
            draggingArc = true
            haptic.prepare()
            let (_, deg) = SFBrushWheelGeometry.polarCoords(point: p, height: bounds.height)
            let cur = SFBrushWidthScale.nearestStepIndex(for: brush.width, tool: brush.tool)
            let next = SFBrushWheelGeometry.arcStepIndex(forAngleDeg: deg, currentStep: cur, hysteresisDeg: 0)
            activeDragStep = next
            if next != cur {
                commitArcStep(next)
            }
        case .changed:
            guard draggingArc else { return }
            let (_, deg) = SFBrushWheelGeometry.polarCoords(point: p, height: bounds.height)
            let next = SFBrushWheelGeometry.arcStepIndex(forAngleDeg: deg, currentStep: activeDragStep)
            if next != activeDragStep {
                activeDragStep = next
                commitArcStep(next)
            }
        case .ended:
            let wasDragging = draggingArc
            draggingArc = false
            activeDragStep = nil
            if wasDragging && !isPinned {
                setExpanded(false)
            }
        default:
            draggingArc = false
            activeDragStep = nil
        }
    }

    // MARK: - UIContextMenuInteractionDelegate (Long-press slot swap)

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        guard let btn = interaction.view as? UIButton else { return nil }
        let idx = btn.tag - 500
        guard quickSlots.indices.contains(idx) else { return nil }
        longPressActionIndex = idx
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
                    self.rebuildQuickActionSlots()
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

private final class BrushArcAccessibilityElement: UIAccessibilityElement {
    var onAdjust: ((Bool) -> Void)?

    override var accessibilityTraits: UIAccessibilityTraits {
        get { .adjustable }
        set {}
    }

    override func accessibilityIncrement() {
        onAdjust?(true)
    }

    override func accessibilityDecrement() {
        onAdjust?(false)
    }
}

/// Pure Layer-2 5-segment tapered arc renderer at r₂ = 160pt with a 0.5pt outer glass hairline only.
private final class BrushQuarterArcCanvasView: UIView {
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
        let origin = CGPoint(x: 0, y: rect.height)
        let r = SFBrushWheelGeometry.discRadius

        // Subtle 0.5pt hairline along the curved outer edge ONLY (no straight edges, no fills, no dividers).
        // NOTE: In CGContext under UIKit y-down coords, clockwise: false sweeps increasing angles (-90° -> 0°).
        ctx.setStrokeColor(UIColor.separator.resolvedColor(with: traitCollection).withAlphaComponent(0.28).cgColor)
        ctx.setLineWidth(0.5)
        ctx.addArc(center: origin, radius: r - 0.25, startAngle: -CGFloat.pi * 0.5, endAngle: 0, clockwise: false)
        ctx.strokePath()

        // 5 tapered round-cap arc segments along r₂ = 160pt
        let arcR = SFBrushWheelGeometry.arcRadius
        let inactiveColor = UIColor.secondaryLabel.resolvedColor(with: traitCollection).withAlphaComponent(0.24)
        ctx.saveGState()
        ctx.setAlpha(isDisabled ? 0.28 : 1.0)
        ctx.setLineCap(.round)
        for seg in SFBrushWheelGeometry.arcSegments {
            let start = -seg.endDeg * .pi / 180.0
            let end = -seg.startDeg * .pi / 180.0
            let filled = !isDisabled && seg.index <= activeStep
            ctx.setStrokeColor((filled ? activeTint : inactiveColor).cgColor)
            ctx.setLineWidth(seg.strokeWidth)
            ctx.addArc(center: origin, radius: arcR, startAngle: start, endAngle: end, clockwise: false)
            ctx.strokePath()
        }
        ctx.restoreGState()
    }
}

private final class SineStrokePreviewView: UIView {
    var strokeColor: UIColor = SFDesignTokens.accent { didSet { setNeedsDisplay() } }
    var strokeWidth: CGFloat = 2.4 { didSet { setNeedsDisplay() } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        ctx.setStrokeColor(strokeColor.cgColor)
        ctx.setLineWidth(strokeWidth)
        ctx.setLineCap(.round)
        let mid = rect.midY
        let amp = max(3, rect.height * 0.3)
        ctx.beginPath()
        for i in 0...32 {
            let t = CGFloat(i) / 32.0
            let x = 4 + (rect.width - 8) * t
            let y = mid - sin(t * .pi * 2) * amp
            if i == 0 { ctx.move(to: CGPoint(x: x, y: y)) }
            else { ctx.addLine(to: CGPoint(x: x, y: y)) }
        }
        ctx.strokePath()
    }
}

/// True right-edge half-disc dual-arc Quick Action Wheel matching Android `QuickActionWheel.kt` + `WheelLayout.quickPoint`:
/// - Outer ring (0.78r): 图片 / 公式 / 绘图 / 几何 / 视频
/// - Inner ring (0.43r): 转式 / 转字 / AI / 计算
/// - Rim slots (±78°): 📌 固定 / ⚙ 显示或隐藏文字标签 + right-edge ear button
final class QuickActionWheelView: UIView {
    enum Action {
        case image, formula, graph, geogebra, video, ocrFormula, ocrText, ai, calculator
    }

    private static let wheelRadius: CGFloat = 196
    var onAction: ((Action) -> Void)?

    private let earBtn = UIButton(type: .system)
    private let discContainer = UIView()
    private let discBg = QuickHalfDiscCanvasView()
    private let pinBtn = UIButton(type: .system)
    private let settingsBtn = UIButton(type: .system)
    private var slotButtons: [UIButton] = []

    private(set) var isExpanded = false
    private(set) var showLabels = true
    private(set) var isPinned = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false

        if UserDefaults.standard.object(forKey: "sf.quickWheel.pinned") == nil {
            isPinned = false
        } else {
            isPinned = UserDefaults.standard.bool(forKey: "sf.quickWheel.pinned")
        }
        if UserDefaults.standard.object(forKey: "sf.quickWheel.labels") != nil {
            showLabels = UserDefaults.standard.bool(forKey: "sf.quickWheel.labels")
        }
        isExpanded = isPinned

        discContainer.translatesAutoresizingMaskIntoConstraints = false
        discContainer.backgroundColor = .clear
        installWheelGlass(in: discContainer, radius: Self.wheelRadius, quarter: false)

        discBg.translatesAutoresizingMaskIntoConstraints = false
        discBg.isUserInteractionEnabled = false
        discContainer.addSubview(discBg)

        // Pin & Settings rim controls (slots 9 and 10)
        pinBtn.bounds = CGRect(x: 0, y: 0, width: 30, height: 30)
        pinBtn.layer.cornerRadius = 15
        pinBtn.accessibilityLabel = "固定快捷转盘"
        pinBtn.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            self.isPinned.toggle()
            UserDefaults.standard.set(self.isPinned, forKey: "sf.quickWheel.pinned")
            self.refreshPin()
            if !self.isPinned { self.setExpanded(false) }
        }, for: .touchUpInside)
        discContainer.addSubview(pinBtn)

        settingsBtn.bounds = CGRect(x: 0, y: 0, width: 30, height: 30)
        settingsBtn.layer.cornerRadius = 15
        settingsBtn.backgroundColor = UIColor.tertiarySystemBackground
        settingsBtn.setImage(UIImage(systemName: "gearshape.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .medium)), for: .normal)
        settingsBtn.tintColor = .secondaryLabel
        settingsBtn.accessibilityLabel = "快捷转盘设置"
        settingsBtn.showsMenuAsPrimaryAction = true
        settingsBtn.menu = makeSettingsMenu()
        discContainer.addSubview(settingsBtn)

        // Right-edge half-disc toggle ear with native glass
        earBtn.translatesAutoresizingMaskIntoConstraints = false
        earBtn.backgroundColor = .clear
        earBtn.tintColor = SFDesignTokens.accent
        let earGlass = SFDesignTokens.addGlass(to: earBtn, shape: .rounded(24), interactive: true)
        earGlass.layer.maskedCorners = [.layerMinXMinYCorner, .layerMinXMaxYCorner]
        earBtn.layer.cornerRadius = 24
        earBtn.layer.maskedCorners = [.layerMinXMinYCorner, .layerMinXMaxYCorner]
        earBtn.accessibilityLabel = "展开或收起快捷转盘"
        earBtn.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            if self.isExpanded {
                self.isPinned = false
                UserDefaults.standard.set(false, forKey: "sf.quickWheel.pinned")
                self.refreshPin()
                self.setExpanded(false)
            } else {
                self.setExpanded(true)
            }
        }, for: .touchUpInside)

        addSubview(discContainer)
        addSubview(earBtn)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: Self.wheelRadius),
            heightAnchor.constraint(equalToConstant: Self.wheelRadius * 2),

            discContainer.topAnchor.constraint(equalTo: topAnchor),
            discContainer.bottomAnchor.constraint(equalTo: bottomAnchor),
            discContainer.leadingAnchor.constraint(equalTo: leadingAnchor),
            discContainer.trailingAnchor.constraint(equalTo: trailingAnchor),

            discBg.topAnchor.constraint(equalTo: discContainer.topAnchor),
            discBg.bottomAnchor.constraint(equalTo: discContainer.bottomAnchor),
            discBg.leadingAnchor.constraint(equalTo: discContainer.leadingAnchor),
            discBg.trailingAnchor.constraint(equalTo: discContainer.trailingAnchor),

            earBtn.trailingAnchor.constraint(equalTo: trailingAnchor),
            earBtn.centerYAnchor.constraint(equalTo: centerYAnchor),
            earBtn.widthAnchor.constraint(equalToConstant: 44),
            earBtn.heightAnchor.constraint(equalToConstant: 56)
        ])

        refreshPin()
        rebuildSlots()
        setExpanded(isExpanded)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    // Pass empty transparent corners outside the half-disc straight to Metal canvas!
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden, alpha > 0.01 else { return nil }
        if !isExpanded {
            let local = convert(point, to: earBtn)
            return earBtn.bounds.contains(local) ? earBtn : nil
        }
        let dist = hypot(bounds.width - point.x, point.y - bounds.midY)
        guard dist <= Self.wheelRadius + 4 else { return nil }
        // Expand small rim controls (`pinBtn`/`settingsBtn`) to 44pt touch target.
        let targets = [pinBtn, settingsBtn]
        func distance(_ button: UIButton) -> CGFloat {
            hypot(point.x - button.center.x, point.y - button.center.y)
        }
        if let closest = targets.min(by: { distance($0) < distance($1) }), distance(closest) <= 22 {
            return closest
        }
        return super.hitTest(point, with: event)
    }

    func setExpanded(_ expanded: Bool) {
        isExpanded = expanded
        discContainer.isHidden = !expanded
        earBtn.accessibilityLabel = expanded ? "收起快捷转盘" : "展开快捷转盘"
        superview?.setNeedsLayout()
        earBtn.setImage(UIImage(systemName: expanded ? "chevron.right" : "chevron.left", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .bold)), for: .normal)
    }

    func setPinned(_ pinned: Bool) {
        isPinned = pinned
        UserDefaults.standard.set(pinned, forKey: "sf.quickWheel.pinned")
        refreshPin()
        setExpanded(pinned)
    }

    func setShowLabels(_ show: Bool) {
        showLabels = show
        UserDefaults.standard.set(show, forKey: "sf.quickWheel.labels")
        settingsBtn.menu = makeSettingsMenu()
        rebuildSlots()
    }

    private func refreshPin() {
        pinBtn.setImage(UIImage(systemName: isPinned ? "pin.fill" : "pin", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)), for: .normal)
        pinBtn.accessibilityValue = isPinned ? "已固定" : "未固定"
        pinBtn.backgroundColor = isPinned ? SFDesignTokens.accent.withAlphaComponent(0.18) : UIColor.tertiarySystemBackground
        pinBtn.tintColor = isPinned ? SFDesignTokens.accent : .secondaryLabel
    }

    private func makeSettingsMenu() -> UIMenu {
        UIMenu(title: "快捷转盘", children: [
            UIAction(title: showLabels ? "隐藏文字标签" : "显示文字标签", image: UIImage(systemName: "tag")) { [weak self] _ in
                guard let self = self else { return }
                self.showLabels.toggle()
                UserDefaults.standard.set(self.showLabels, forKey: "sf.quickWheel.labels")
                self.settingsBtn.menu = self.makeSettingsMenu()
                self.rebuildSlots()
            }
        ])
    }

    private func quickPoint(index: Int, radius: CGFloat) -> CGPoint {
        let degrees: CGFloat
        let track: CGFloat
        switch index {
        case 0...4:
            degrees = CGFloat((index - 2) * 27)
            track = radius * 0.78
        case 5...8:
            degrees = CGFloat(index * 48 - 312)
            track = radius * 0.425
        case 9:
            degrees = -78
            track = radius * 0.82
        default:
            degrees = 78
            track = radius * 0.82
        }
        let rad = degrees * .pi / 180.0
        return CGPoint(x: radius - track * cos(rad), y: radius + track * sin(rad))
    }

    private func rebuildSlots() {
        slotButtons.forEach { $0.removeFromSuperview() }
        slotButtons.removeAll()
        let r = Self.wheelRadius

        let items: [(String, String, UIColor, Action)] = [
            // Outer arc (0..4)
            ("photo", "图片", .label.withAlphaComponent(0.82), .image),
            ("sum", "公式", .label.withAlphaComponent(0.82), .formula),
            ("chart.xyaxis.line", "绘图", .label.withAlphaComponent(0.82), .graph),
            ("point.3.connected.trianglepath.dotted", "几何", .label.withAlphaComponent(0.82), .geogebra),
            ("play.circle", "视频", .label.withAlphaComponent(0.82), .video),
            // Inner arc (5..8): subtle accent only on AI
            ("function", "转式", .label.withAlphaComponent(0.82), .ocrFormula),
            ("text.viewfinder", "转字", .label.withAlphaComponent(0.82), .ocrText),
            ("sparkles", "AI", SFDesignTokens.accent, .ai),
            ("plus.slash.minus", "计算", .label.withAlphaComponent(0.82), .calculator)
        ]

        for (i, item) in items.enumerated() {
            let (symbol, title, tint, action) = item
            let b = UIButton(type: .system)
            var config = UIButton.Configuration.plain()
            config.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .medium))
            if showLabels {
                config.title = title
                config.imagePlacement = .top
                config.imagePadding = 4
                config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                    var out = incoming
                    out.font = .systemFont(ofSize: 11, weight: .medium)
                    return out
                }
            }
            config.baseForegroundColor = tint
            config.contentInsets = NSDirectionalEdgeInsets(top: 2, leading: 2, bottom: 2, trailing: 2)
            b.configuration = config
            b.accessibilityLabel = title
            b.bounds = CGRect(x: 0, y: 0, width: 48, height: 48)
            b.center = quickPoint(index: i, radius: r)
            b.addAction(UIAction { [weak self] _ in
                guard let self = self else { return }
                self.onAction?(action)
                if !self.isPinned { self.setExpanded(false) }
            }, for: .touchUpInside)
            discContainer.addSubview(b)
            slotButtons.append(b)
        }

        pinBtn.center = quickPoint(index: 9, radius: r)
        settingsBtn.center = quickPoint(index: 10, radius: r)
    }
}

private final class QuickHalfDiscCanvasView: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let r = rect.width
        let mid = CGPoint(x: rect.width, y: rect.midY)

        // Outer half-disc: soft frosted ring
        let outer = UIBezierPath()
        outer.move(to: mid)
        outer.addArc(withCenter: mid, radius: r, startAngle: .pi / 2, endAngle: .pi * 1.5, clockwise: true)
        outer.close()
        ctx.setFillColor(SFDesignTokens.accent.withAlphaComponent(0.045).cgColor)
        ctx.addPath(outer.cgPath)
        ctx.fillPath()
        ctx.setStrokeColor(UIColor.separator.withAlphaComponent(0.22).cgColor)
        ctx.setLineWidth(0.75)
        ctx.addPath(outer.cgPath)
        ctx.strokePath()

        // Separate the action tracks with a translucent tonal step.
        let innerR = r * 0.60
        let inner = UIBezierPath()
        inner.move(to: mid)
        inner.addArc(withCenter: mid, radius: innerR, startAngle: .pi / 2, endAngle: .pi * 1.5, clockwise: true)
        inner.close()
        ctx.saveGState()
        ctx.setFillColor(SFDesignTokens.surfaceElevated.withAlphaComponent(0.36).cgColor)
        ctx.addPath(inner.cgPath)
        ctx.fillPath()
        ctx.restoreGState()
        ctx.setStrokeColor(UIColor.separator.withAlphaComponent(0.25).cgColor)
        ctx.setLineWidth(0.6)
        ctx.addPath(inner.cgPath)
        ctx.strokePath()
    }
}
