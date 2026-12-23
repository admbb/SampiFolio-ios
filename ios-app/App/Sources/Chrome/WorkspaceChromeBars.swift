import UIKit
import SFModel
import SFUIKitDesign

/// A true circle centered on the canvas edge. Only the visible arc receives touches.
@MainActor
private func installWheelGlass(in host: UIView, radius: CGFloat, quarter: Bool) {
    host.clipsToBounds = true
    let glass = SFDesignTokens.addGlass(to: host, shape: .rounded(radius))
    glass.autoresizingMask = []
    glass.frame = CGRect(x: quarter ? -radius : 0, y: quarter ? 200 - radius : 0,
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

/// True bottom-left quarter-disc dual-arc Brush Wheel matching Android `BrushWheel.kt` + `WheelLayout.quarterPoint`:
/// - Outer ring (r=148..196): color swatches (or eraser mode `整`/`局`), top-left Pin, bottom-right Settings
/// - Inner quarter disc (r=148): arc width slider (r=114, 286°..344°), live sine stroke preview & `2.4 px` readout
final class BrushQuickWheelView: UIView {
    private static let wheelSize: CGFloat = 200
    private static let outerRadius: CGFloat = 196
    private static let innerRadius: CGFloat = 148
    private static let sliderRadius: CGFloat = 114
    private static let sliderStartDeg: CGFloat = 286
    private static let sliderSweepDeg: CGFloat = 58
    private static let customPaletteKey = "sf.custom.inkPalette"

    private let toggleBtn = UIButton(type: .system)
    private let discContainer = UIView()
    private let arcView = BrushQuarterArcCanvasView()
    private let pinBtn = UIButton(type: .system)
    private let settingsBtn = UIButton(type: .system)
    private let readoutLabel = UILabel()
    private let hintLabel = UILabel()
    private let strokePreview = SineStrokePreviewView()
    private var slotButtons: [UIButton] = []

    private(set) var isExpanded = false
    private(set) var isPinned = false
    private var brush = SFBrushState()
    private var palette: [UInt32] = SFDesignTokens.inkPalette
    private var draggingArc = false

    var onBrushChanged: ((SFBrushState) -> Void)?
    var onExpansionChanged: ((Bool) -> Void)?
    var onOpenColorPicker: (() -> Void)?
    var onOpenPaperSettings: (() -> Void)?
    var onOpenAppSettings: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        if let savedColors = UserDefaults.standard.array(forKey: Self.customPaletteKey) as? [NSNumber],
           !savedColors.isEmpty {
            palette = savedColors.map { $0.uint32Value }
        }
        // Default the bottom-left quarter-disc Brush Wheel to expanded & pinned on first launch
        // so ink colors, arc thickness slider, and live stroke preview are immediately accessible.
        if UserDefaults.standard.object(forKey: "sf.brushWheel.pinned") == nil {
            isPinned = true
        } else {
            isPinned = UserDefaults.standard.bool(forKey: "sf.brushWheel.pinned")
        }
        isExpanded = isPinned

        // Collapsed 48pt circular trigger using native glass
        toggleBtn.translatesAutoresizingMaskIntoConstraints = false
        toggleBtn.backgroundColor = .clear
        toggleBtn.layer.cornerRadius = 24
        SFDesignTokens.addGlass(to: toggleBtn, shape: .capsule, interactive: true)
        toggleBtn.accessibilityLabel = "展开画笔圆盘"
        toggleBtn.addAction(UIAction { [weak self] _ in self?.setExpanded(true) }, for: .touchUpInside)

        // Expanded quarter-disc container anchored flush at bottom-left
        discContainer.translatesAutoresizingMaskIntoConstraints = false
        discContainer.backgroundColor = .clear
        installWheelGlass(in: discContainer, radius: Self.outerRadius, quarter: true)

        arcView.translatesAutoresizingMaskIntoConstraints = false
        arcView.isUserInteractionEnabled = false
        discContainer.addSubview(arcView)

        // Pin button at top-left endpoint
        pinBtn.frame = CGRect(x: 8, y: 12, width: 30, height: 30)
        pinBtn.layer.cornerRadius = 15
        pinBtn.accessibilityLabel = "固定画笔圆盘"
        pinBtn.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            self.isPinned.toggle()
            UserDefaults.standard.set(self.isPinned, forKey: "sf.brushWheel.pinned")
            self.refreshPinButton()
            if !self.isPinned { self.setExpanded(false) }
        }, for: .touchUpInside)
        discContainer.addSubview(pinBtn)

        // Settings button at bottom-right endpoint
        settingsBtn.frame = CGRect(x: 156, y: 162, width: 30, height: 30)
        settingsBtn.layer.cornerRadius = 15
        settingsBtn.backgroundColor = UIColor.tertiarySystemBackground
        settingsBtn.setImage(UIImage(systemName: "gearshape.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .medium)), for: .normal)
        settingsBtn.tintColor = .secondaryLabel
        settingsBtn.accessibilityLabel = "画笔与颜色设置"
        settingsBtn.showsMenuAsPrimaryAction = true
        settingsBtn.menu = makeSettingsMenu()
        discContainer.addSubview(settingsBtn)

        // Center preview & numeric readout inside inner disc
        strokePreview.frame = CGRect(x: 18, y: 128, width: 58, height: 22)
        strokePreview.isUserInteractionEnabled = false
        discContainer.addSubview(strokePreview)

        readoutLabel.frame = CGRect(x: 12, y: 152, width: 72, height: 18)
        readoutLabel.textAlignment = .center
        readoutLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .bold)
        readoutLabel.textColor = .label
        discContainer.addSubview(readoutLabel)

        hintLabel.frame = CGRect(x: 10, y: 170, width: 78, height: 14)
        hintLabel.textAlignment = .center
        hintLabel.text = "沿弧调节粗细"
        hintLabel.font = .systemFont(ofSize: 9, weight: .medium)
        hintLabel.textColor = .secondaryLabel
        discContainer.addSubview(hintLabel)

        let arcPan = UIPanGestureRecognizer(target: self, action: #selector(handleArcDrag(_:)))
        arcPan.maximumNumberOfTouches = 1
        discContainer.addGestureRecognizer(arcPan)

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

            toggleBtn.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            toggleBtn.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
            toggleBtn.widthAnchor.constraint(equalToConstant: 48),
            toggleBtn.heightAnchor.constraint(equalToConstant: 48)
        ])

        discContainer.isHidden = !isExpanded
        toggleBtn.isHidden = isExpanded
        refreshPinButton()
        rebuildSlots()
        refreshVisuals()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    // Pass empty transparent corner outside the quarter-disc (or collapsed circle) straight to Metal canvas!
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden, alpha > 0.01 else { return nil }
        if !isExpanded {
            let local = convert(point, to: toggleBtn)
            return toggleBtn.bounds.contains(local) ? toggleBtn : nil
        }
        let dist = hypot(point.x, bounds.height - point.y)
        guard dist <= Self.outerRadius + 4 else { return nil }
        // Nearest center wins where adjacent 44-point touch areas overlap.
        let targets = slotButtons + [pinBtn, settingsBtn]
        func distance(_ button: UIButton) -> CGFloat {
            hypot(point.x - button.center.x, point.y - button.center.y)
        }
        if let closest = targets.min(by: { distance($0) < distance($1) }), distance(closest) <= 22 {
            return closest
        }
        return super.hitTest(point, with: event)
    }

    func setExpanded(_ expanded: Bool) {
        guard isExpanded != expanded else { return }
        isExpanded = expanded
        discContainer.isHidden = !expanded
        toggleBtn.isHidden = expanded
        onExpansionChanged?(expanded)
    }

    func setPinned(_ pinned: Bool) {
        isPinned = pinned
        UserDefaults.standard.set(pinned, forKey: "sf.brushWheel.pinned")
        refreshPinButton()
        setExpanded(pinned)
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
        UserDefaults.standard.set(palette.map { NSNumber(value: $0) }, forKey: Self.customPaletteKey)
        brush.colorARGB = argb
        rebuildSlots()
        refreshVisuals()
        onBrushChanged?(brush)
    }

    func resetPalette() {
        palette = Array(SFDesignTokens.inkPalette.prefix(6))
        UserDefaults.standard.removeObject(forKey: Self.customPaletteKey)
        rebuildSlots()
        refreshVisuals()
    }

    func syncBrush(_ newBrush: SFBrushState) {
        let toolChanged = brush.tool != newBrush.tool
        brush = newBrush
        let visibleForTool = [.pen, .pencil, .highlighter, .eraser].contains(newBrush.tool)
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
        if toolChanged { rebuildSlots() }
        refreshVisuals()
    }

    private func widthRange() -> (Float, Float) {
        if brush.tool == .eraser { return (6, 48) }
        if brush.tool == .highlighter { return (8, 36) }
        return (1, 20)
    }

    private func refreshPinButton() {
        pinBtn.setImage(UIImage(systemName: isPinned ? "pin.fill" : "pin", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)), for: .normal)
        pinBtn.accessibilityValue = isPinned ? "已固定" : "未固定"
        pinBtn.backgroundColor = isPinned ? SFDesignTokens.accent.withAlphaComponent(0.18) : UIColor.tertiarySystemBackground
        pinBtn.tintColor = isPinned ? SFDesignTokens.accent : .secondaryLabel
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
                self?.isPinned = false
                UserDefaults.standard.set(false, forKey: "sf.brushWheel.pinned")
                self?.refreshPinButton()
                self?.setExpanded(false)
            }
        ])
    }

    private func rebuildSlots() {
        slotButtons.forEach { $0.removeFromSuperview() }
        slotButtons.removeAll()

        let isEraser = (brush.tool == .eraser)
        let activeColors = Array(palette.prefix(6))
        let count = isEraser ? 2 : activeColors.count
        for i in 0..<count {
            let deg = 90.0 * CGFloat(i + 1) / CGFloat(count + 1)
            let rad = deg * .pi / 180.0
            let cx = 18.0 + 150.0 * sin(rad)
            let cy = 182.0 - 150.0 * cos(rad)
            let btn = UIButton(type: .system)
            btn.bounds = CGRect(x: 0, y: 0, width: 28, height: 28)
            btn.center = CGPoint(x: cx, y: cy)
            btn.layer.cornerRadius = 14
            if isEraser {
                btn.setTitle(i == 0 ? "整" : "局", for: .normal)
                btn.titleLabel?.font = .systemFont(ofSize: 12, weight: .semibold)
                btn.backgroundColor = UIColor.tertiarySystemBackground
                btn.setTitleColor(.label, for: .normal)
                btn.accessibilityLabel = i == 0 ? "整笔擦除" : "局部擦除"
                btn.tag = i
                btn.addAction(UIAction { [weak self] _ in
                    guard let self = self else { return }
                    self.brush.eraserMode = UInt8(i)
                    self.refreshVisuals()
                    self.onBrushChanged?(self.brush)
                    if !self.isPinned { self.setExpanded(false) }
                }, for: .touchUpInside)
            } else {
                let argb = activeColors[i]
                btn.backgroundColor = Self.color(argb: argb)
                let names = ["墨黑", "蓝色", "红色", "绿色", "紫色", "橙色"]
                let name = SFDesignTokens.inkPalette.firstIndex(of: argb).map { names[$0] }
                btn.accessibilityLabel = name ?? String(format: "自定义颜色 #%06X", argb & 0xFFFFFF)
                btn.tag = Int(bitPattern: UInt(argb))
                btn.addAction(UIAction { [weak self] _ in
                    guard let self = self else { return }
                    self.brush.colorARGB = argb
                    self.refreshVisuals()
                    self.onBrushChanged?(self.brush)
                    if !self.isPinned { self.setExpanded(false) }
                }, for: .touchUpInside)
            }
            discContainer.addSubview(btn)
            slotButtons.append(btn)
        }
    }

    private func refreshVisuals() {
        let (minW, maxW) = widthRange()
        let clamped = max(minW, min(maxW, brush.width))
        let fraction = CGFloat((clamped - minW) / max(0.001, maxW - minW))
        let tint = brush.tool == .eraser ? SFDesignTokens.accent : Self.color(argb: brush.colorARGB)

        readoutLabel.text = String(format: "%.1f px", clamped)
        strokePreview.strokeColor = tint
        strokePreview.strokeWidth = max(1.5, min(9, CGFloat(clamped) * (brush.tool == .eraser ? 0.25 : 0.65)))
        arcView.fraction = fraction
        arcView.trackTint = tint
        arcView.setNeedsDisplay()

        // Collapsed button preview
        if brush.tool == .eraser {
            toggleBtn.setImage(UIImage(systemName: "eraser.fill"), for: .normal)
            toggleBtn.tintColor = .label
        } else {
            let dot = UIGraphicsImageRenderer(size: CGSize(width: 24, height: 24)).image { ctx in
                tint.setFill()
                ctx.cgContext.fillEllipse(in: CGRect(x: 1, y: 1, width: 22, height: 22))
                UIColor.black.withAlphaComponent(0.18).setStroke()
                ctx.cgContext.setLineWidth(1)
                ctx.cgContext.strokeEllipse(in: CGRect(x: 1, y: 1, width: 22, height: 22))
            }.withRenderingMode(.alwaysOriginal)
            toggleBtn.setImage(dot, for: .normal)
        }

        let isEraser = (brush.tool == .eraser)
        for btn in slotButtons {
            let selected = isEraser ? (btn.tag == Int(brush.eraserMode)) : (UInt32(truncatingIfNeeded: btn.tag) == brush.colorARGB)
            btn.accessibilityTraits = selected ? [.button, .selected] : .button
            let size: CGFloat = selected ? 30 : 24
            btn.bounds = CGRect(x: 0, y: 0, width: size, height: size)
            btn.layer.cornerRadius = size * 0.5
            if selected && !isEraser {
                btn.layer.borderWidth = 2.5
                btn.layer.borderColor = UIColor.white.cgColor
                SFDesignTokens.applyFloatingShadow(to: btn, opacity: 0.25, radius: 4, offsetY: 1)
            } else {
                btn.layer.borderWidth = selected ? 2.0 : 0.6
                btn.layer.borderColor = selected
                    ? SFDesignTokens.accent.cgColor
                    : UIColor.black.withAlphaComponent(0.14).cgColor
                btn.layer.shadowOpacity = 0
            }
        }
    }

    @objc private func handleArcDrag(_ gr: UIPanGestureRecognizer) {
        let p = gr.location(in: discContainer)
        let dx = max(0, p.x)
        let dy = min(0, p.y - bounds.height)
        let dist = hypot(dx, dy)
        if gr.state == .began {
            draggingArc = (dist >= 76 && dist <= 146)
        }
        guard draggingArc else { return }
        if gr.state == .ended || gr.state == .cancelled || gr.state == .failed {
            draggingArc = false
            return
        }
        let degrees = atan2(dy, dx) * 180.0 / .pi + 360.0
        let t = max(0, min(1, (degrees - Self.sliderStartDeg) / Self.sliderSweepDeg))
        let (minW, maxW) = widthRange()
        brush.width = minW + Float(t) * (maxW - minW)
        refreshVisuals()
        onBrushChanged?(brush)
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

private final class BrushQuarterArcCanvasView: UIView {
    var fraction: CGFloat = 0.2
    var trackTint: UIColor = SFDesignTokens.accent

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let origin = CGPoint(x: 0, y: rect.height)
        let start = -CGFloat.pi / 2 // 270°
        let end: CGFloat = 0        // 360°

        // Subtle contrast behind the palette, leaving the underlying material visible.
        let band = UIBezierPath()
        band.addArc(withCenter: origin, radius: 196, startAngle: start, endAngle: end, clockwise: true)
        band.addArc(withCenter: origin, radius: 148, startAngle: end, endAngle: start, clockwise: false)
        band.close()
        ctx.setFillColor(SFDesignTokens.surfaceElevated.withAlphaComponent(0.23).cgColor)
        ctx.addPath(band.cgPath)
        ctx.fillPath()
        ctx.setStrokeColor(UIColor.separator.withAlphaComponent(0.22).cgColor)
        ctx.setLineWidth(0.75)
        ctx.addPath(band.cgPath)
        ctx.strokePath()

        // Inner quarter-disc (r=148): slightly cooler subtle tint for clear depth separation
        let inner = UIBezierPath()
        inner.move(to: origin)
        inner.addArc(withCenter: origin, radius: 148, startAngle: start, endAngle: end, clockwise: true)
        inner.close()
        ctx.setFillColor(SFDesignTokens.accent.withAlphaComponent(0.045).cgColor)
        ctx.addPath(inner.cgPath)
        ctx.fillPath()
        ctx.setStrokeColor(UIColor.black.withAlphaComponent(0.05).cgColor)
        ctx.setLineWidth(0.6)
        ctx.addArc(center: origin, radius: 148, startAngle: start, endAngle: end, clockwise: true)
        ctx.strokePath()

        // Arc slider track (r=114, 286°..344°)
        let sStart = CGFloat(286.0) * .pi / 180.0
        let sSweep = CGFloat(58.0) * .pi / 180.0
        let sEnd = sStart + sSweep
        let sActive = sStart + sSweep * max(0, min(1, fraction))

        ctx.setLineCap(.round)
        ctx.setLineWidth(4)
        ctx.setStrokeColor(UIColor.separator.withAlphaComponent(0.55).cgColor)
        ctx.addArc(center: origin, radius: 114, startAngle: sStart, endAngle: sEnd, clockwise: true)
        ctx.strokePath()

        ctx.setStrokeColor(trackTint.cgColor)
        ctx.addArc(center: origin, radius: 114, startAngle: sStart, endAngle: sActive, clockwise: true)
        ctx.strokePath()

        // Thumb knob
        let tx = origin.x + 114 * cos(sActive)
        let ty = origin.y + 114 * sin(sActive)
        let thumbRect = CGRect(x: tx - 7, y: ty - 7, width: 14, height: 14)
        ctx.setFillColor(UIColor.systemBackground.cgColor)
        ctx.fillEllipse(in: thumbRect)
        ctx.setStrokeColor(trackTint.cgColor)
        ctx.setLineWidth(2)
        ctx.strokeEllipse(in: thumbRect)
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
