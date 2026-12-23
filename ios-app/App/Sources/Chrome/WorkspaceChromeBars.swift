import UIKit
import SFModel
import SFUIKitDesign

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
        bookshelfBtn.widthAnchor.constraint(equalToConstant: 36).isActive = true
        bookshelfBtn.heightAnchor.constraint(equalToConstant: 36).isActive = true
        bookshelfBtn.addAction(UIAction { [weak self] _ in self?.onOpenBookshelf?() }, for: .touchUpInside)

        titleBtn.setTitle("数学讲义", for: .normal)
        titleBtn.setTitleColor(.label, for: .normal)
        titleBtn.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
        titleBtn.titleLabel?.lineBreakMode = .byTruncatingTail
        titleBtn.contentEdgeInsets = UIEdgeInsets(top: 6, left: 6, bottom: 6, right: 6)
        titleBtn.widthAnchor.constraint(lessThanOrEqualToConstant: 180).isActive = true
        titleBtn.accessibilityLabel = "重命名笔记"
        titleBtn.addAction(UIAction { [weak self] _ in self?.onRenameNotebook?() }, for: .touchUpInside)

        modeBtn.backgroundColor = SFDesignTokens.accentBlue.withAlphaComponent(0.14)
        modeBtn.setTitleColor(SFDesignTokens.accentBlue, for: .normal)
        modeBtn.titleLabel?.font = .systemFont(ofSize: 12, weight: .bold)
        modeBtn.layer.cornerRadius = 13
        modeBtn.layer.cornerCurve = .continuous
        modeBtn.contentEdgeInsets = UIEdgeInsets(top: 5, left: 10, bottom: 5, right: 10)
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

    func update(title: String, mode: SFCanvasMode) {
        currentMode = mode
        titleBtn.setTitle(title, for: .normal)
        modeBtn.setTitle(mode == .a4Paged ? "A4 ▾" : "无限 ▾", for: .normal)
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

/// Top-right floating pill matching Android `GeminiTopBar` right cluster:
/// [Expand classroom/collab tools | AI | GeoGebra | Bookmark | Page Nav | More]
final class WorkspaceTopRightPill: UIView {
    let pill = SFFloatingPillView(axis: .horizontal)
    private let expandBtn = UIButton(type: .system)
    private let extrasStack = UIStackView()
    private let collabBtn = UIButton(type: .system)
    private let timerBtn = UIButton(type: .system)
    private let spotlightBtn = UIButton(type: .system)
    private let scratchBtn = UIButton(type: .system)
    private let aiBtn = UIButton(type: .system)
    private let geoBtn = UIButton(type: .system)
    private let bookmarkBtn = UIButton(type: .system)
    private let pageNavBtn = UIButton(type: .system)
    private let moreBtn = UIButton(type: .system)
    private var extrasExpanded = false

    var onOpenCollab: (() -> Void)?
    var onToggleTimer: (() -> Void)?
    var onToggleSpotlight: (() -> Void)?
    var onToggleScratchpad: (() -> Void)?
    var onOpenAI: (() -> Void)?
    var onToggleGeoGebra: (() -> Void)?
    var onToggleBookmark: (() -> Void)?
    var onOpenPageNav: (() -> Void)?
    var onOpenMore: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        addSubview(pill)
        pill.contentStack.spacing = 2

        expandBtn.setImage(UIImage(systemName: "chevron.left.2"), for: .normal)
        expandBtn.tintColor = .label
        expandBtn.accessibilityLabel = "展开协作与课堂工具"
        configureIconBtn(expandBtn)
        expandBtn.addAction(UIAction { [weak self] _ in self?.toggleExtras() }, for: .touchUpInside)

        extrasStack.axis = .horizontal
        extrasStack.alignment = .center
        extrasStack.spacing = 2
        extrasStack.isHidden = true

        collabBtn.setImage(UIImage(systemName: "person.2"), for: .normal)
        collabBtn.tintColor = .systemTeal
        collabBtn.accessibilityLabel = "局域网协作"
        configureIconBtn(collabBtn)
        collabBtn.addAction(UIAction { [weak self] _ in self?.onOpenCollab?() }, for: .touchUpInside)

        timerBtn.setImage(UIImage(systemName: "timer"), for: .normal)
        timerBtn.tintColor = .label
        timerBtn.accessibilityLabel = "课堂计时器"
        configureIconBtn(timerBtn)
        timerBtn.addAction(UIAction { [weak self] _ in self?.onToggleTimer?() }, for: .touchUpInside)

        spotlightBtn.setImage(UIImage(systemName: "flashlight.on.fill"), for: .normal)
        spotlightBtn.tintColor = .label
        spotlightBtn.accessibilityLabel = "聚光灯演示"
        configureIconBtn(spotlightBtn)
        spotlightBtn.addAction(UIAction { [weak self] _ in self?.onToggleSpotlight?() }, for: .touchUpInside)

        scratchBtn.setImage(UIImage(systemName: "note.text"), for: .normal)
        scratchBtn.tintColor = .label
        scratchBtn.accessibilityLabel = "随堂草稿纸"
        configureIconBtn(scratchBtn)
        scratchBtn.addAction(UIAction { [weak self] _ in self?.onToggleScratchpad?() }, for: .touchUpInside)

        let divider = UIView()
        divider.backgroundColor = UIColor.separator.withAlphaComponent(0.5)
        divider.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            divider.widthAnchor.constraint(equalToConstant: 1),
            divider.heightAnchor.constraint(equalToConstant: 18)
        ])
        [collabBtn, timerBtn, spotlightBtn, scratchBtn, divider].forEach { extrasStack.addArrangedSubview($0) }

        aiBtn.setImage(UIImage(systemName: "sparkles"), for: .normal)
        aiBtn.tintColor = .systemOrange
        aiBtn.accessibilityLabel = "AI 助教"
        configureIconBtn(aiBtn)
        aiBtn.addAction(UIAction { [weak self] _ in self?.onOpenAI?() }, for: .touchUpInside)

        geoBtn.setImage(UIImage(systemName: "globe"), for: .normal)
        geoBtn.tintColor = .systemPurple
        geoBtn.accessibilityLabel = "GeoGebra"
        configureIconBtn(geoBtn)
        geoBtn.addAction(UIAction { [weak self] _ in self?.onToggleGeoGebra?() }, for: .touchUpInside)

        bookmarkBtn.setImage(UIImage(systemName: "bookmark"), for: .normal)
        bookmarkBtn.tintColor = .label
        bookmarkBtn.accessibilityLabel = "书签"
        configureIconBtn(bookmarkBtn)
        bookmarkBtn.addAction(UIAction { [weak self] _ in self?.onToggleBookmark?() }, for: .touchUpInside)

        pageNavBtn.setImage(UIImage(systemName: "rectangle.grid.1x2"), for: .normal)
        pageNavBtn.tintColor = .label
        pageNavBtn.accessibilityLabel = "页面导览"
        configureIconBtn(pageNavBtn)
        pageNavBtn.addAction(UIAction { [weak self] _ in self?.onOpenPageNav?() }, for: .touchUpInside)

        moreBtn.setImage(UIImage(systemName: "ellipsis"), for: .normal)
        moreBtn.tintColor = .label
        moreBtn.accessibilityLabel = "更多"
        configureIconBtn(moreBtn)
        moreBtn.addAction(UIAction { [weak self] _ in self?.onOpenMore?() }, for: .touchUpInside)

        [expandBtn, extrasStack, aiBtn, geoBtn, bookmarkBtn, pageNavBtn, moreBtn].forEach {
            pill.contentStack.addArrangedSubview($0)
        }

        NSLayoutConstraint.activate([
            pill.topAnchor.constraint(equalTo: topAnchor),
            pill.bottomAnchor.constraint(equalTo: bottomAnchor),
            pill.leadingAnchor.constraint(equalTo: leadingAnchor),
            pill.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    private func configureIconBtn(_ btn: UIButton) {
        btn.layer.cornerRadius = 17
        btn.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            btn.widthAnchor.constraint(equalToConstant: 36),
            btn.heightAnchor.constraint(equalToConstant: 36)
        ])
    }

    private func toggleExtras() {
        extrasExpanded.toggle()
        expandBtn.setImage(UIImage(systemName: extrasExpanded ? "chevron.right.2" : "chevron.left.2"), for: .normal)
        UIView.animate(withDuration: 0.22) {
            self.extrasStack.isHidden = !self.extrasExpanded
            self.extrasStack.alpha = self.extrasExpanded ? 1 : 0
            self.superview?.layoutIfNeeded()
        }
    }

    func updateCompact(isCompact: Bool) {
        pageNavBtn.isHidden = isCompact
        if isCompact && extrasExpanded {
            toggleExtras()
        }
    }

    func updateBookmark(_ bookmarked: Bool) {
        bookmarkBtn.setImage(UIImage(systemName: bookmarked ? "bookmark.fill" : "bookmark"), for: .normal)
        bookmarkBtn.tintColor = bookmarked ? .systemOrange : .label
    }

    func updateGeoGebraActive(_ active: Bool) {
        geoBtn.backgroundColor = active ? UIColor.systemPurple.withAlphaComponent(0.16) : .clear
    }

    func updateClassroomStates(timerVisible: Bool, spotlightVisible: Bool, scratchpadVisible: Bool) {
        timerBtn.backgroundColor = timerVisible ? SFDesignTokens.accentBlue.withAlphaComponent(0.15) : .clear
        spotlightBtn.backgroundColor = spotlightVisible ? SFDesignTokens.accentBlue.withAlphaComponent(0.15) : .clear
        scratchBtn.backgroundColor = scratchpadVisible ? SFDesignTokens.accentBlue.withAlphaComponent(0.15) : .clear
    }
}

/// Bottom-right floating pill matching Android `PagePill`:
/// [ ‹ | 1/N | › | 100% (tap to reset zoom) ]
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

        pageBtn.setTitle("1/1", for: .normal)
        pageBtn.setTitleColor(.label, for: .normal)
        pageBtn.titleLabel?.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        pageBtn.contentEdgeInsets = UIEdgeInsets(top: 6, left: 6, bottom: 6, right: 6)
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
        zoomBtn.setTitleColor(SFDesignTokens.accentBlue, for: .normal)
        zoomBtn.titleLabel?.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        zoomBtn.contentEdgeInsets = UIEdgeInsets(top: 6, left: 8, bottom: 6, right: 8)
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
            btn.widthAnchor.constraint(equalToConstant: 32),
            btn.heightAnchor.constraint(equalToConstant: 34)
        ])
    }

    func updatePage(index: Int, count: Int) {
        let safeCount = max(1, count)
        let safeIndex = max(0, min(safeCount - 1, index))
        pageBtn.setTitle("\(safeIndex + 1)/\(safeCount)", for: .normal)
        prevBtn.isEnabled = safeIndex > 0
        nextBtn.isEnabled = safeIndex + 1 < safeCount
    }

    func updateZoomPercent(_ pct: Int) {
        zoomBtn.setTitle("\(pct)%", for: .normal)
    }
}

/// Bottom-left collapsible brush quick wheel matching Android `BrushWheel`:
/// Collapsed: 48pt circular color/eraser trigger; Expanded: compact ink color swatches + width slider.
final class BrushQuickWheelView: UIView {
    private let toggleBtn = UIButton(type: .system)
    private let panel = UIView()
    private let widthSlider = UISlider()
    private let widthLabel = UILabel()
    private let previewDot = UIView()
    private var previewSizeConstraint: NSLayoutConstraint?
    private var colorButtons: [UInt32: UIButton] = [:]

    private(set) var isExpanded = false
    private var brush = SFBrushState()

    var onBrushChanged: ((SFBrushState) -> Void)?
    var onExpansionChanged: ((Bool) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false

        // Collapsed circular button
        toggleBtn.translatesAutoresizingMaskIntoConstraints = false
        toggleBtn.backgroundColor = SFDesignTokens.surfaceLight
        toggleBtn.layer.cornerRadius = 24
        toggleBtn.layer.borderWidth = 0.8
        toggleBtn.layer.borderColor = UIColor.black.withAlphaComponent(0.12).cgColor
        toggleBtn.layer.shadowColor = UIColor.black.cgColor
        toggleBtn.layer.shadowOpacity = 0.14
        toggleBtn.layer.shadowRadius = 10
        toggleBtn.layer.shadowOffset = CGSize(width: 0, height: 4)
        toggleBtn.accessibilityLabel = "展开画笔快捷盘"
        toggleBtn.addAction(UIAction { [weak self] _ in self?.setExpanded(true) }, for: .touchUpInside)

        // Expanded panel
        panel.translatesAutoresizingMaskIntoConstraints = false
        panel.backgroundColor = SFDesignTokens.surfaceLight
        panel.layer.cornerRadius = 22
        panel.layer.cornerCurve = .continuous
        panel.layer.borderWidth = 0.6
        panel.layer.borderColor = UIColor.black.withAlphaComponent(0.1).cgColor
        panel.layer.shadowColor = UIColor.black.cgColor
        panel.layer.shadowOpacity = 0.16
        panel.layer.shadowRadius = 16
        panel.layer.shadowOffset = CGSize(width: 0, height: 6)
        panel.isHidden = true

        let header = UIStackView()
        header.alignment = .center
        header.spacing = 8

        let previewHost = UIView()
        previewHost.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            previewHost.widthAnchor.constraint(equalToConstant: 26),
            previewHost.heightAnchor.constraint(equalToConstant: 26)
        ])
        previewDot.translatesAutoresizingMaskIntoConstraints = false
        previewDot.layer.cornerRadius = 6
        previewDot.layer.borderWidth = 0.5
        previewDot.layer.borderColor = UIColor.black.withAlphaComponent(0.18).cgColor
        previewHost.addSubview(previewDot)
        let dotSize = previewDot.widthAnchor.constraint(equalToConstant: 10)
        previewSizeConstraint = dotSize
        NSLayoutConstraint.activate([
            previewDot.centerXAnchor.constraint(equalTo: previewHost.centerXAnchor),
            previewDot.centerYAnchor.constraint(equalTo: previewHost.centerYAnchor),
            dotSize,
            previewDot.heightAnchor.constraint(equalTo: previewDot.widthAnchor)
        ])

        widthLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        widthLabel.textColor = .secondaryLabel
        widthLabel.text = "3.2"

        let closeBtn = UIButton(type: .system)
        closeBtn.setImage(UIImage(systemName: "chevron.down.circle.fill"), for: .normal)
        closeBtn.tintColor = .secondaryLabel
        closeBtn.accessibilityLabel = "收起画笔快捷盘"
        closeBtn.addAction(UIAction { [weak self] _ in self?.setExpanded(false) }, for: .touchUpInside)

        [previewHost, widthLabel, UIView(), closeBtn].forEach { header.addArrangedSubview($0) }

        widthSlider.minimumValue = 1.0
        widthSlider.maximumValue = 20.0
        widthSlider.value = 3.2
        widthSlider.minimumTrackTintColor = SFDesignTokens.accentBlue
        widthSlider.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            self.brush.width = self.widthSlider.value
            self.refreshPreview()
            self.onBrushChanged?(self.brush)
        }, for: .valueChanged)

        let swatchRow = UIStackView()
        swatchRow.spacing = 6
        swatchRow.alignment = .center
        swatchRow.distribution = .equalSpacing
        for argb in SFDesignTokens.inkPalette {
            let b = UIButton(type: .system)
            b.backgroundColor = Self.color(argb: argb)
            b.layer.cornerRadius = 13
            b.layer.borderWidth = 1
            b.layer.borderColor = UIColor.black.withAlphaComponent(0.18).cgColor
            b.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                b.widthAnchor.constraint(equalToConstant: 26),
                b.heightAnchor.constraint(equalToConstant: 26)
            ])
            b.addAction(UIAction { [weak self] _ in
                guard let self = self else { return }
                self.brush.colorARGB = argb
                self.refreshPreview()
                self.onBrushChanged?(self.brush)
            }, for: .touchUpInside)
            colorButtons[argb] = b
            swatchRow.addArrangedSubview(b)
        }

        let stack = UIStackView(arrangedSubviews: [header, widthSlider, swatchRow])
        stack.axis = .vertical
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        panel.addSubview(stack)

        addSubview(panel)
        addSubview(toggleBtn)

        NSLayoutConstraint.activate([
            toggleBtn.leadingAnchor.constraint(equalTo: leadingAnchor),
            toggleBtn.bottomAnchor.constraint(equalTo: bottomAnchor),
            toggleBtn.widthAnchor.constraint(equalToConstant: 48),
            toggleBtn.heightAnchor.constraint(equalToConstant: 48),

            panel.leadingAnchor.constraint(equalTo: leadingAnchor),
            panel.bottomAnchor.constraint(equalTo: bottomAnchor),
            panel.topAnchor.constraint(equalTo: topAnchor),
            panel.trailingAnchor.constraint(equalTo: trailingAnchor),
            panel.widthAnchor.constraint(equalToConstant: 232),

            stack.topAnchor.constraint(equalTo: panel.topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: panel.bottomAnchor, constant: -12),
            stack.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -14)
        ])
        syncBrush(brush)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    // Pass empty area outside toggleBtn/panel straight through to the canvas.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
    }

    func setExpanded(_ expanded: Bool) {
        guard isExpanded != expanded else { return }
        isExpanded = expanded
        panel.isHidden = !expanded
        toggleBtn.isHidden = expanded
        onExpansionChanged?(expanded)
    }

    func syncBrush(_ newBrush: SFBrushState) {
        brush = newBrush
        let visibleForTool = [.pen, .pencil, .highlighter, .eraser].contains(newBrush.tool)
        isHidden = !visibleForTool
        if !visibleForTool && isExpanded {
            setExpanded(false)
        }
        if newBrush.tool == .eraser {
            widthSlider.minimumValue = 6
            widthSlider.maximumValue = 48
        } else if newBrush.tool == .highlighter {
            widthSlider.minimumValue = 8
            widthSlider.maximumValue = 36
        } else {
            widthSlider.minimumValue = 1
            widthSlider.maximumValue = 20
        }
        widthSlider.value = max(widthSlider.minimumValue, min(widthSlider.maximumValue, newBrush.width))
        refreshPreview()
    }

    private func refreshPreview() {
        let color = Self.color(argb: brush.colorARGB)
        widthLabel.text = String(format: "%.1f", brush.width)
        let dotDiameter = max(6, min(22, CGFloat(brush.width) * (brush.tool == .eraser ? 0.5 : 1.0) + 4))
        previewSizeConstraint?.constant = dotDiameter
        previewDot.layer.cornerRadius = dotDiameter * 0.5
        previewDot.backgroundColor = brush.tool == .eraser ? .systemPink.withAlphaComponent(0.3) : color

        if brush.tool == .eraser {
            toggleBtn.setImage(UIImage(systemName: "eraser.fill"), for: .normal)
            toggleBtn.tintColor = .label
        } else {
            let dot = UIGraphicsImageRenderer(size: CGSize(width: 22, height: 22)).image { ctx in
                color.setFill()
                ctx.cgContext.fillEllipse(in: CGRect(x: 1, y: 1, width: 20, height: 20))
                UIColor.black.withAlphaComponent(0.18).setStroke()
                ctx.cgContext.setLineWidth(1)
                ctx.cgContext.strokeEllipse(in: CGRect(x: 1, y: 1, width: 20, height: 20))
            }.withRenderingMode(.alwaysOriginal)
            toggleBtn.setImage(dot, for: .normal)
        }

        for (argb, btn) in colorButtons {
            let selected = argb == brush.colorARGB
            btn.layer.borderWidth = selected ? 2.5 : 1.0
            btn.layer.borderColor = selected
                ? SFDesignTokens.accentBlue.cgColor
                : UIColor.black.withAlphaComponent(0.18).cgColor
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

/// Right-edge collapsible quick action strip matching Android `QuickActionWheel`:
/// 图片 / 公式 / 绘图 / 几何 / 视频 / 转式 / 转字 / AI / 计算 + 固定 toggle.
final class QuickActionWheelView: UIView {
    enum Action {
        case image, formula, graph, geogebra, video, ocrFormula, ocrText, ai, calculator
    }

    var onAction: ((Action) -> Void)?

    private let handleBtn = UIButton(type: .system)
    private let panel = UIView()
    private let pinBtn = UIButton(type: .system)
    private(set) var isExpanded = false
    private(set) var isPinned = false {
        didSet {
            let symbol = isPinned ? "pin.fill" : "pin"
            pinBtn.setImage(UIImage(systemName: symbol), for: .normal)
            pinBtn.tintColor = isPinned ? SFDesignTokens.accentBlue : .secondaryLabel
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false

        isPinned = UserDefaults.standard.bool(forKey: "sf.quickWheel.pinned")
        isExpanded = isPinned

        handleBtn.translatesAutoresizingMaskIntoConstraints = false
        handleBtn.backgroundColor = SFDesignTokens.surfaceLight
        handleBtn.setImage(UIImage(systemName: "chevron.left"), for: .normal)
        handleBtn.tintColor = .label
        handleBtn.layer.cornerRadius = 16
        handleBtn.layer.maskedCorners = [.layerMinXMinYCorner, .layerMinXMaxYCorner]
        handleBtn.layer.borderWidth = 0.6
        handleBtn.layer.borderColor = UIColor.black.withAlphaComponent(0.1).cgColor
        handleBtn.layer.shadowColor = UIColor.black.cgColor
        handleBtn.layer.shadowOpacity = 0.12
        handleBtn.layer.shadowRadius = 8
        handleBtn.layer.shadowOffset = CGSize(width: -2, height: 2)
        handleBtn.accessibilityLabel = "展开快捷转盘"
        handleBtn.addAction(UIAction { [weak self] _ in self?.setExpanded(true) }, for: .touchUpInside)

        panel.translatesAutoresizingMaskIntoConstraints = false
        panel.backgroundColor = SFDesignTokens.surfaceLight
        panel.layer.cornerRadius = 22
        panel.layer.maskedCorners = [.layerMinXMinYCorner, .layerMinXMaxYCorner]
        panel.layer.cornerCurve = .continuous
        panel.layer.borderWidth = 0.6
        panel.layer.borderColor = UIColor.black.withAlphaComponent(0.1).cgColor
        panel.layer.shadowColor = UIColor.black.cgColor
        panel.layer.shadowOpacity = 0.14
        panel.layer.shadowRadius = 14
        panel.layer.shadowOffset = CGSize(width: -4, height: 4)

        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 2
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false

        let items: [(String, String, UIColor, Action)] = [
            ("photo", "图片", .label, .image),
            ("sum", "公式", SFDesignTokens.accentBlue, .formula),
            ("chart.xyaxis.line", "绘图", SFDesignTokens.accentBlue, .graph),
            ("globe", "几何", .systemPurple, .geogebra),
            ("play.circle", "视频", .label, .video),
            ("function", "转式", .systemIndigo, .ocrFormula),
            ("text.viewfinder", "转字", .systemIndigo, .ocrText),
            ("sparkles", "AI", .systemOrange, .ai),
            ("plus.slash.minus", "计算", .systemTeal, .calculator)
        ]

        for (symbol, title, tint, action) in items {
            let b = UIButton(type: .system)
            var config = UIButton.Configuration.plain()
            config.image = UIImage(systemName: symbol)
            config.title = title
            config.imagePlacement = .top
            config.imagePadding = 2
            config.baseForegroundColor = tint
            config.contentInsets = NSDirectionalEdgeInsets(top: 5, leading: 6, bottom: 5, trailing: 6)
            config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var out = incoming
                out.font = .systemFont(ofSize: 10, weight: .medium)
                return out
            }
            b.configuration = config
            b.accessibilityLabel = title
            b.widthAnchor.constraint(equalToConstant: 48).isActive = true
            b.addAction(UIAction { [weak self] _ in
                guard let self = self else { return }
                self.onAction?(action)
                if !self.isPinned { self.setExpanded(false) }
            }, for: .touchUpInside)
            stack.addArrangedSubview(b)
        }

        let divider = UIView()
        divider.backgroundColor = UIColor.separator.withAlphaComponent(0.5)
        divider.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            divider.widthAnchor.constraint(equalToConstant: 26),
            divider.heightAnchor.constraint(equalToConstant: 1)
        ])
        stack.addArrangedSubview(divider)

        pinBtn.setImage(UIImage(systemName: isPinned ? "pin.fill" : "pin"), for: .normal)
        pinBtn.tintColor = isPinned ? SFDesignTokens.accentBlue : .secondaryLabel
        pinBtn.accessibilityLabel = "固定快捷转盘"
        pinBtn.widthAnchor.constraint(equalToConstant: 36).isActive = true
        pinBtn.heightAnchor.constraint(equalToConstant: 32).isActive = true
        pinBtn.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            self.isPinned.toggle()
            UserDefaults.standard.set(self.isPinned, forKey: "sf.quickWheel.pinned")
            if !self.isPinned { self.setExpanded(false) }
        }, for: .touchUpInside)

        let collapseBtn = UIButton(type: .system)
        collapseBtn.setImage(UIImage(systemName: "chevron.right"), for: .normal)
        collapseBtn.tintColor = .secondaryLabel
        collapseBtn.accessibilityLabel = "收起快捷转盘"
        collapseBtn.widthAnchor.constraint(equalToConstant: 36).isActive = true
        collapseBtn.heightAnchor.constraint(equalToConstant: 28).isActive = true
        collapseBtn.addAction(UIAction { [weak self] _ in self?.setExpanded(false) }, for: .touchUpInside)

        let footer = UIStackView(arrangedSubviews: [pinBtn, collapseBtn])
        footer.axis = .vertical
        footer.alignment = .center
        stack.addArrangedSubview(footer)

        let scroll = UIScrollView()
        scroll.showsVerticalScrollIndicator = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
        panel.addSubview(scroll)

        addSubview(panel)
        addSubview(handleBtn)

        NSLayoutConstraint.activate([
            handleBtn.trailingAnchor.constraint(equalTo: trailingAnchor),
            handleBtn.centerYAnchor.constraint(equalTo: centerYAnchor),
            handleBtn.widthAnchor.constraint(equalToConstant: 28),
            handleBtn.heightAnchor.constraint(equalToConstant: 64),

            panel.topAnchor.constraint(equalTo: topAnchor),
            panel.bottomAnchor.constraint(equalTo: bottomAnchor),
            panel.trailingAnchor.constraint(equalTo: trailingAnchor),
            panel.leadingAnchor.constraint(equalTo: leadingAnchor),
            panel.widthAnchor.constraint(equalToConstant: 56),

            scroll.topAnchor.constraint(equalTo: panel.topAnchor, constant: 8),
            scroll.bottomAnchor.constraint(equalTo: panel.bottomAnchor, constant: -8),
            scroll.leadingAnchor.constraint(equalTo: panel.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: panel.trailingAnchor),

            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor)
        ])
        panel.isHidden = !isExpanded
        handleBtn.isHidden = isExpanded
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
    }

    func setExpanded(_ expanded: Bool) {
        isExpanded = expanded
        panel.isHidden = !expanded
        handleBtn.isHidden = expanded
    }
}
