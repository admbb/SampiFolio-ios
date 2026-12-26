import UIKit
import SFModel
import SFUIKitDesign

/// Returns the active Retina pixel scale for `view` (falling back to 2x before window attachment).
@inline(__always)
private func sfPixelScale(for view: UIView) -> CGFloat {
    let s = view.traitCollection.displayScale
    if s > 0 { return s }
    return view.window?.screen.scale ?? 2.0
}

@inline(__always)
private func sfSnap(_ value: CGFloat, scale: CGFloat) -> CGFloat {
    (value * scale).rounded() / scale
}

/// Computes a Retina pixel-aligned frame centered on `center` with exact vector `size`.
@inline(__always)
private func sfSnappedFrame(center: CGPoint, size: CGSize, scale: CGFloat) -> CGRect {
    let x = sfSnap(center.x - size.width * 0.5, scale: scale)
    let y = sfSnap(center.y - size.height * 0.5, scale: scale)
    return CGRect(x: x, y: y, width: size.width, height: size.height)
}

/// Single-layer native clear glass backing shaped as a true circle (`.capsule` on a `2r × 2r` frame)
/// so UIKit never clamps corner radii to `min(w, h) / 2`:
/// - Left quarter-disc: `wheelGlass.frame = (-r, 0, 2r, 2r)`, circle center at bottom-left `(0, r)`.
/// - Right half-disc:   `wheelGlass.frame = (0, 0, 2r, 2r)`, circle center at right-edge midpoint `(r, r)`.
@MainActor
@discardableResult
private func installWheelGlass(in host: UIView, radius: CGFloat, quarter: Bool) -> SFGlassMaterialView {
    host.clipsToBounds = false
    let glass = SFGlassMaterialView(
        interactive: true,
        shape: .capsule,
        style: .clear,
        showsFallbackBorder: false
    )
    glass.isUserInteractionEnabled = true
    glass.autoresizingMask = []
    glass.frame = quarter
        ? CGRect(x: -radius, y: 0, width: radius * 2, height: radius * 2)
        : CGRect(x: 0, y: 0, width: radius * 2, height: radius * 2)
    glass.accessibilityIdentifier = quarter ? "brush.material" : "quick.material"
    host.insertSubview(glass, at: 0)
    return glass
}

extension Notification.Name {
    static let sfTopLeftAutoCollapseDidChange = Notification.Name("sf.ui.autoCollapseTopLeftPill.didChange")
}

/// Shared preference for auto-collapsing the top-left workspace pill while writing (V13 §18.5).
enum SFTopLeftPillPreferences {
    static let autoCollapseKey = "sf.ui.autoCollapseTopLeftPill"

    static func autoCollapseEnabled(defaults: UserDefaults = .standard) -> Bool {
        if defaults.object(forKey: autoCollapseKey) == nil { return true }
        return defaults.bool(forKey: autoCollapseKey)
    }

    static func setAutoCollapseEnabled(_ enabled: Bool, defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: autoCollapseKey)
        NotificationCenter.default.post(name: .sfTopLeftAutoCollapseDidChange, object: nil)
    }
}

/// Button subclass that reports UIMenu open/close (including cancel) so idle auto-collapse pauses properly.
private final class MenuLifecycleButton: UIButton {
    var onMenuWillShow: (() -> Void)?
    var onMenuDidEnd: (() -> Void)?

    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction, willDisplayMenuFor configuration: UIContextMenuConfiguration, animator: UIContextMenuInteractionAnimating?) {
        super.contextMenuInteraction(interaction, willDisplayMenuFor: configuration, animator: animator)
        onMenuWillShow?()
    }

    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction, willEndFor configuration: UIContextMenuConfiguration, animator: UIContextMenuInteractionAnimating?) {
        super.contextMenuInteraction(interaction, willEndFor: configuration, animator: animator)
        onMenuDidEnd?()
    }
}

/// Top-left floating glass capsule (V11 §16.2 + V13 §18.4–§18.5):
/// - Expanded (50pt tall): [books.vertical | Notebook Title │ A4 ⌄] (quiet transparent mode button, 1×16 separator).
/// - Collapsed (50×50pt circle, r=25): single centered `books.vertical`; tapping expands & starts 4s idle timer.
/// - Separates `isCompact` (narrow window layout) from `isCollapsedToCircle` (writing auto-collapse).
final class WorkspaceTopLeftPill: UIView, UIContextMenuInteractionDelegate {
    var projectionMenuProvider: (() -> UIMenu)?
    private var isProjectionActive = false

    func updateProjectionActive(_ active: Bool) {
        isProjectionActive = active
        pill.layer.borderWidth = active ? 2 : 0
        pill.layer.borderColor = active ? UIColor.systemOrange.resolvedColor(with: traitCollection).cgColor : nil
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        updateProjectionActive(isProjectionActive)
    }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        guard let provider = projectionMenuProvider else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in provider() }
    }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, willDisplayMenuFor configuration: UIContextMenuConfiguration,
                                animator: UIContextMenuInteractionAnimating?) {
        beginHoldOpen()
    }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, willEndFor configuration: UIContextMenuConfiguration,
                                animator: UIContextMenuInteractionAnimating?) {
        endHoldOpen()
    }

    let pill = SFFloatingPillView(axis: .horizontal)
    private let bookshelfBtn = UIButton(type: .system)
    private var isCollabActive = false
    var bookshelfTintColorForTesting: UIColor { bookshelfBtn.tintColor }
    func updateCollabActive(_ active: Bool) {
        isCollabActive = active
        bookshelfBtn.tintColor = active ? .systemGreen : .label
        bookshelfBtn.accessibilityValue = active ? "局域网协作运行中" : nil
    }
    private let titleBtn = UIButton(type: .system)
    private let modeDivider = UIView()
    private let modeBtn = MenuLifecycleButton(type: .system)
    private var pillWidthConstraint: NSLayoutConstraint!
    private var bookshelfWidthConstraint: NSLayoutConstraint!
    private var titleMaxWidthConstraint: NSLayoutConstraint!

    var onOpenBookshelf: (() -> Void)?
    var onRenameNotebook: (() -> Void)?
    var onSelectMode: ((SFCanvasMode) -> Void)?
    var onOpenNotebookSettings: (() -> Void)?
    var onCollapseStateChanged: (() -> Void)?

    private var currentTitle: String = "数学讲义"
    private var currentMode: SFCanvasMode = .a4Paged
    private(set) var isCompact = false
    private(set) var isAutoCollapseEnabled = SFTopLeftPillPreferences.autoCollapseEnabled()
    private(set) var isCollapsedToCircle = false
    private var isTransitioning = false
    private var holdOpenCount = 0
    private var idleCollapseWork: DispatchWorkItem?
    private var transitionID = UUID()
    private var autoCollapseObserver: NSObjectProtocol?
    private let idleTimeout: TimeInterval = 4.0

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        addSubview(pill)
        pill.addInteraction(UIContextMenuInteraction(delegate: self))
        pill.contentStack.spacing = 4

        bookshelfBtn.setImage(
            UIImage(systemName: "books.vertical", withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold)),
            for: .normal
        )
        bookshelfBtn.tintColor = .label
        bookshelfWidthConstraint = bookshelfBtn.widthAnchor.constraint(equalToConstant: 42)
        bookshelfWidthConstraint.isActive = true
        bookshelfBtn.heightAnchor.constraint(equalToConstant: 44).isActive = true
        bookshelfBtn.addAction(UIAction { [weak self] _ in
            self?.handleBookshelfTap()
        }, for: .touchUpInside)

        titleBtn.setTitle(currentTitle, for: .normal)
        titleBtn.setTitleColor(.label, for: .normal)
        titleBtn.titleLabel?.font = .preferredFont(forTextStyle: .subheadline)
        titleBtn.titleLabel?.adjustsFontForContentSizeCategory = true
        titleBtn.heightAnchor.constraint(equalToConstant: 44).isActive = true
        titleBtn.titleLabel?.lineBreakMode = .byTruncatingTail
        SFDesignTokens.padButton(titleBtn, vertical: 6, horizontal: 4)
        titleMaxWidthConstraint = titleBtn.widthAnchor.constraint(lessThanOrEqualToConstant: 168)
        titleMaxWidthConstraint.isActive = true
        titleBtn.accessibilityLabel = "重命名笔记"
        titleBtn.addAction(UIAction { [weak self] _ in
            guard let self, !self.isCollapsedToCircle else { return }
            self.restartIdleTimerIfExpanded()
            self.onRenameNotebook?()
        }, for: .touchUpInside)

        modeDivider.translatesAutoresizingMaskIntoConstraints = false
        modeDivider.backgroundColor = UIColor.separator.withAlphaComponent(0.65)
        modeDivider.isUserInteractionEnabled = false
        modeDivider.isAccessibilityElement = false
        let divW = modeDivider.widthAnchor.constraint(equalToConstant: 1)
        divW.priority = UILayoutPriority(999)
        divW.isActive = true
        let divH = modeDivider.heightAnchor.constraint(equalToConstant: 16)
        divH.priority = UILayoutPriority(999)
        divH.isActive = true

        // V11 §16.2: transparent plain mode button, NO blue background, NO Unicode triangle.
        modeBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        modeBtn.showsMenuAsPrimaryAction = true
        modeBtn.accessibilityLabel = "切换画布模式"
        modeBtn.onMenuWillShow = { [weak self] in self?.beginHoldOpen() }
        modeBtn.onMenuDidEnd = { [weak self] in self?.endHoldOpen() }

        [bookshelfBtn, titleBtn, modeDivider, modeBtn].forEach { pill.contentStack.addArrangedSubview($0) }

        pillWidthConstraint = widthAnchor.constraint(equalToConstant: 50)
        pillWidthConstraint.priority = UILayoutPriority(999)
        pillWidthConstraint.isActive = false

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 50),
            pill.topAnchor.constraint(equalTo: topAnchor),
            pill.bottomAnchor.constraint(equalTo: bottomAnchor),
            pill.leadingAnchor.constraint(equalTo: leadingAnchor),
            pill.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])

        update(title: currentTitle, mode: currentMode)
        applyInitialCollapsedState()

        autoCollapseObserver = NotificationCenter.default.addObserver(
            forName: .sfTopLeftAutoCollapseDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.setAutoCollapseEnabled(SFTopLeftPillPreferences.autoCollapseEnabled(), animated: true)
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    deinit {
        idleCollapseWork?.cancel()
        if let autoCollapseObserver { NotificationCenter.default.removeObserver(autoCollapseObserver) }
    }

    /// Initial load applies target state directly without any expand flicker (V13 §18.5).
    private func applyInitialCollapsedState() {
        isAutoCollapseEnabled = SFTopLeftPillPreferences.autoCollapseEnabled()
        isCollapsedToCircle = isAutoCollapseEnabled
        applyVisualState()
    }

    /// Explicit narrow-window adaptation kept independent of writing auto-collapse state.
    func updateCompact(isCompact: Bool) {
        guard self.isCompact != isCompact else { return }
        self.isCompact = isCompact
        titleMaxWidthConstraint.constant = isCompact ? 112 : 168
        rebuildModeMenu()
        applyVisualState()
    }

    func update(title: String, mode: SFCanvasMode) {
        currentTitle = title
        currentMode = mode
        titleBtn.setTitle(title, for: .normal)
        titleBtn.accessibilityValue = title

        var cfg = UIButton.Configuration.plain()
        cfg.title = mode == .a4Paged ? "A4" : "无限"
        cfg.image = UIImage(
            systemName: "chevron.down",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 9, weight: .semibold)
        )
        cfg.imagePlacement = .trailing
        cfg.imagePadding = 4
        cfg.baseForegroundColor = .secondaryLabel
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 8, bottom: 6, trailing: 8)
        cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 13, weight: .semibold)
            return out
        }
        modeBtn.configuration = cfg
        modeBtn.accessibilityValue = mode.displayName
        rebuildModeMenu()
    }

    private func rebuildModeMenu() {
        var actions: [UIMenuElement] = SFCanvasMode.allCases.map { item in
            UIAction(title: item.displayName, state: item == currentMode ? .on : .off) { [weak self] _ in
                self?.onSelectMode?(item)
            }
        }
        if isCompact {
            actions.append(UIAction(title: "重命名笔记", image: UIImage(systemName: "square.and.pencil")) { [weak self] _ in
                self?.onRenameNotebook?()
            })
        }
        if currentMode == .a4Paged {
            let settings = UIMenu(options: .displayInline, children: [
                UIAction(title: "A4 笔记本与底纸设置", image: UIImage(systemName: "slider.horizontal.3")) { [weak self] _ in
                    self?.onOpenNotebookSettings?()
                }
            ])
            actions.append(settings)
        }
        modeBtn.menu = UIMenu(children: actions)
    }

    // MARK: - V13 §18.5 Auto-Collapse State Machine

    func setAutoCollapseEnabled(_ enabled: Bool, animated: Bool) {
        isAutoCollapseEnabled = enabled
        cancelIdleTimer()
        if enabled {
            setCollapsed(true, animated: animated)
        } else {
            setCollapsed(false, animated: animated)
        }
    }

    func handleCanvasWritingStarted() {
        guard isAutoCollapseEnabled, !isCollapsedToCircle, holdOpenCount == 0 else { return }
        if UIAccessibility.isVoiceOverRunning && isAccessibilityFocusedWithin() { return }
        cancelIdleTimer()
        setCollapsed(true, animated: true)
    }

    func handleBlankCanvasTapped() {
        guard isAutoCollapseEnabled, !isCollapsedToCircle, holdOpenCount == 0 else { return }
        if UIAccessibility.isVoiceOverRunning && isAccessibilityFocusedWithin() { return }
        cancelIdleTimer()
        setCollapsed(true, animated: true)
    }

    func beginHoldOpen() {
        holdOpenCount += 1
        cancelIdleTimer()
    }

    func endHoldOpen() {
        holdOpenCount = max(0, holdOpenCount - 1)
        if holdOpenCount == 0 {
            restartIdleTimerIfExpanded()
        }
    }

    func cancelTimersForLifecycle() {
        cancelIdleTimer()
    }

    private func handleBookshelfTap() {
        // Guard against rapid double-taps navigating out while expanding/collapsing.
        if isTransitioning { return }
        if isCollapsedToCircle {
            setCollapsed(false, animated: true)
            restartIdleTimerIfExpanded()
            return
        }
        cancelIdleTimer()
        onOpenBookshelf?()
    }

    private func setCollapsed(_ collapsed: Bool, animated: Bool) {
        guard isCollapsedToCircle != collapsed else {
            applyVisualState()
            return
        }
        isCollapsedToCircle = collapsed
        let token = UUID()
        transitionID = token
        let shouldAnimate = animated && !UIAccessibility.isReduceMotionEnabled && superview != nil
        if shouldAnimate {
            isTransitioning = true
            UIView.animate(
                withDuration: 0.28,
                delay: 0,
                usingSpringWithDamping: 0.85,
                initialSpringVelocity: 0,
                options: [.beginFromCurrentState, .allowUserInteraction],
                animations: {
                    self.applyVisualState()
                    self.superview?.layoutIfNeeded()
                },
                completion: { [weak self] _ in
                    guard let self, self.transitionID == token else { return }
                    self.isTransitioning = false
                    self.onCollapseStateChanged?()
                }
            )
        } else {
            isTransitioning = false
            applyVisualState()
            superview?.setNeedsLayout()
            onCollapseStateChanged?()
        }
    }

    private func applyVisualState() {
        let collapsed = isCollapsedToCircle
        let hideTitle = collapsed || isCompact
        let hideMode = collapsed

        pillWidthConstraint.isActive = collapsed
        pill.contentStack.spacing = collapsed ? 0 : 4
        bookshelfWidthConstraint.constant = collapsed ? 42 : 40
        bookshelfBtn.accessibilityLabel = collapsed ? "展开笔记控制" : "返回书架"
        SFDesignTokens.applyPureIconHoverInteraction(
            to: bookshelfBtn,
            tooltip: collapsed ? "展开笔记控制" : "返回书架",
            activeColorProvider: { [weak self] in self?.isCollabActive == true ? .systemGreen : .label }
        )

        titleBtn.isHidden = hideTitle
        titleBtn.accessibilityElementsHidden = hideTitle
        titleBtn.alpha = hideTitle ? 0 : 1

        modeDivider.isHidden = hideTitle
        modeDivider.accessibilityElementsHidden = true
        modeDivider.alpha = hideTitle ? 0 : 1

        modeBtn.isHidden = hideMode
        modeBtn.accessibilityElementsHidden = hideMode
        modeBtn.alpha = hideMode ? 0 : 1
    }

    private func restartIdleTimerIfExpanded() {
        cancelIdleTimer()
        guard isAutoCollapseEnabled, !isCollapsedToCircle, holdOpenCount == 0 else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self,
                  self.isAutoCollapseEnabled,
                  !self.isCollapsedToCircle,
                  self.holdOpenCount == 0 else { return }
            if UIAccessibility.isVoiceOverRunning && self.isAccessibilityFocusedWithin() {
                self.restartIdleTimerIfExpanded()
                return
            }
            self.setCollapsed(true, animated: true)
        }
        idleCollapseWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + idleTimeout, execute: work)
    }

    private func cancelIdleTimer() {
        idleCollapseWork?.cancel()
        idleCollapseWork = nil
    }

    private func isAccessibilityFocusedWithin() -> Bool {
        if let focused = UIAccessibility.focusedElement(using: .notificationVoiceOver) as? UIView {
            return focused.isDescendant(of: self)
        }
        return false
    }
}

/// Workspace commands grouped by notebook, classroom, and learning tools.
final class WorkspaceTopRightPill: UIView {
    let pill = SFFloatingPillView(axis: .horizontal)
    private let referenceBtn = UIButton(type: .system)
    private let bookmarkBtn = UIButton(type: .system)
    private let toolsBtn = UIButton(type: .system)
    private let moreBtn = UIButton(type: .system)
    private(set) var isCompact = false
    private var bookmarked = false
    private var geoActive = false
    private var scratchpadVisible = false

    var onOpenReference: (() -> Void)?
    var onToggleBookmark: (() -> Void)?
    var onOpenTools: (() -> Void)?
    var onOpenMore: (() -> Void)?

    // Exposed read-only for unit tests (V16 §I)
    var toolsMenuForTesting: UIMenu? { toolsBtn.menu }
    var toolsButtonForTesting: UIButton { toolsBtn }

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        addSubview(pill)
        pill.contentStack.spacing = 2

        configure(referenceBtn, symbol: "folder", label: "资料预览")
        referenceBtn.addAction(UIAction { [weak self] _ in self?.onOpenReference?() }, for: .touchUpInside)
        configure(bookmarkBtn, symbol: "bookmark", label: "书签", activeColorProvider: { [weak self] in
            (self?.bookmarked == true) ? .systemOrange : .label
        })
        bookmarkBtn.addAction(UIAction { [weak self] _ in self?.onToggleBookmark?() }, for: .touchUpInside)
        configure(toolsBtn, symbol: "square.grid.2x2", label: "数学工具箱")
        toolsBtn.addAction(UIAction { [weak self] _ in self?.onOpenTools?() }, for: .touchUpInside)
        configure(moreBtn, symbol: "ellipsis", label: "更多操作")
        moreBtn.addAction(UIAction { [weak self] _ in self?.onOpenMore?() }, for: .touchUpInside)
        [referenceBtn, bookmarkBtn, toolsBtn, moreBtn].forEach { pill.contentStack.addArrangedSubview($0) }
        NSLayoutConstraint.activate([
            pill.topAnchor.constraint(equalTo: topAnchor),
            pill.bottomAnchor.constraint(equalTo: bottomAnchor),
            pill.leadingAnchor.constraint(equalTo: leadingAnchor),
            pill.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    private func configure(_ button: UIButton, symbol: String, label: String, activeColorProvider: (() -> UIColor)? = nil) {
        button.setImage(UIImage(systemName: symbol), for: .normal)
        button.setPreferredSymbolConfiguration(SFDesignTokens.actionSymbolConfiguration, forImageIn: .normal)
        button.tintColor = activeColorProvider?() ?? .label
        SFDesignTokens.applyPureIconHoverInteraction(to: button, tooltip: label, activeColorProvider: activeColorProvider)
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
    }

    func updateBookmark(_ bookmarked: Bool) {
        self.bookmarked = bookmarked
        bookmarkBtn.setImage(UIImage(systemName: bookmarked ? "bookmark.fill" : "bookmark"), for: .normal)
        bookmarkBtn.tintColor = bookmarked ? .systemOrange : .label
        bookmarkBtn.accessibilityValue = bookmarked ? "已添加" : "未添加"
    }
    func updateGeoGebraActive(_ active: Bool) { geoActive = active }
    func updateClassroomStates(scratchpadVisible: Bool) {
        self.scratchpadVisible = scratchpadVisible
    }
}

private final class PagePillHitButton: UIButton {
    var customHitRect: CGRect?
    var onWillDisplayMenu: (() -> Void)?

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        if let rect = customHitRect {
            return rect.contains(point)
        }
        return super.point(inside: point, with: event)
    }

    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        onWillDisplayMenu?()
        return super.contextMenuInteraction(interaction, configurationForMenuAtLocation: location)
    }
}

/// Bottom-right minimal glass capsule (V12 §17):
/// - At physical scale `1.0` (±0.00001): `1/1` (target 46–52 pt wide × 32 pt tall)
/// - At any other valid scale: `1/1 · 50%` (target 82–88 pt wide × 32 pt tall)
/// - Single `SFGlassMaterialView(interactive: true, shape: .capsule)` layer; no persistent arrows/divider/fill.
/// - Anchored at bottom-right; collapsing only pulls the left edge inward.
final class WorkspacePagePill: UIView {
    struct PageMenuState: Equatable {
        var pageIndex: Int
        var pageCount: Int
        var hasDocument: Bool
        var canNavigate: Bool
        var canAddPage: Bool
    }

    struct ZoomFormat: Equatable {
        let isActualSize: Bool
        let displayText: String
        let spokenPercent: String
    }

    static let actualSizeTolerance: CGFloat = 0.00001
    static let standardHeight: CGFloat = 50
    static let collapsedMinWidth: CGFloat = 50
    static let expandedMinWidth: CGFloat = 104
    static let horizontalPadding: CGFloat = 16
    static let itemSpacing: CGFloat = 7
    static let hitExpandX: CGFloat = 6
    static let hitExpandY: CGFloat = 6

    private let glass = SFGlassMaterialView(interactive: true, shape: .capsule)
    private let contentStack = UIStackView()
    private let pageLabel = UILabel()
    private let dotLabel = UILabel()
    private let zoomLabel = UILabel()
    private let pageBtn = PagePillHitButton(type: .custom)
    private let zoomBtn = PagePillHitButton(type: .custom)
    private var minWidthConstraint: NSLayoutConstraint!
    private var heightConstraint: NSLayoutConstraint!

    private(set) var currentPageIndex: Int = 0
    private(set) var currentPageCount: Int = 1
    private(set) var hasDocument: Bool = true
    private(set) var canNavigate: Bool = true
    private(set) var canAddPage: Bool = true
    private(set) var currentScale: CGFloat = 1.0
    private(set) var isAtActualSize: Bool = true
    private(set) var zoomDisplayText: String = "100%"
    private var zoomSpokenPercent: String = "100%"
    private var hasInitializedZoom = false
    private var transitionID = UUID()

    var pageDisplayText: String { "\(currentPageIndex + 1)/\(currentPageCount)" }
    var isZoomControlVisible: Bool { !isAtActualSize && zoomLabel.superview != nil && !zoomBtn.isHidden }
    var pageMenuForTesting: UIMenu? { pageBtn.menu }
    var pageButtonForTesting: UIButton { pageBtn }
    var zoomButtonForTesting: UIButton { zoomBtn }

    var menuStateProvider: (() -> PageMenuState)?
    var onPrevPage: (() -> Void)?
    var onNextPage: (() -> Void)?
    var onJumpToPage: (() -> Void)?
    var onAddPage: (() -> Void)?
    var onOpenPageManager: (() -> Void)?
    var onResetZoom: (() -> Void)?

    static func formatZoom(scale: CGFloat) -> ZoomFormat? {
        guard scale.isFinite, scale > 0 else { return nil }
        if abs(scale - 1.0) <= actualSizeTolerance {
            return ZoomFormat(isActualSize: true, displayText: "100%", spokenPercent: "100%")
        }
        let pct = scale * 100.0
        let rounded = pct.rounded()
        guard rounded.isFinite, rounded >= 0, rounded < Double(Int.max) else { return nil }
        if abs(rounded - 100.0) < 0.5 {
            let oneDecimal = String(format: "%.1f%%", pct)
            if oneDecimal == "100.0%" {
                let text = scale < 1.0 ? "<100%" : ">100%"
                return ZoomFormat(isActualSize: false, displayText: text, spokenPercent: text)
            }
            return ZoomFormat(isActualSize: false, displayText: oneDecimal, spokenPercent: oneDecimal)
        }
        let intPct = Int(rounded)
        return ZoomFormat(isActualSize: false, displayText: "\(intPct)%", spokenPercent: "\(intPct)%")
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        clipsToBounds = false
        isOpaque = false
        backgroundColor = .clear

        glass.translatesAutoresizingMaskIntoConstraints = false
        glass.isUserInteractionEnabled = false
        glass.accessibilityIdentifier = "pagePill.material"
        addSubview(glass)

        let baseFont = UIFont.monospacedDigitSystemFont(ofSize: 14, weight: .semibold)
        let scaledFont = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: baseFont)

        contentStack.axis = .horizontal
        contentStack.alignment = .center
        contentStack.distribution = .fill
        contentStack.spacing = Self.itemSpacing
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(contentStack)

        pageLabel.text = "1/1"
        pageLabel.textColor = .label
        pageLabel.font = scaledFont
        pageLabel.adjustsFontForContentSizeCategory = true
        pageLabel.lineBreakMode = .byClipping
        pageLabel.isAccessibilityElement = false
        pageLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        pageLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        pageBtn.backgroundColor = .clear
        pageBtn.showsMenuAsPrimaryAction = true
        pageBtn.accessibilityIdentifier = "pagePill.pageButton"
        pageBtn.accessibilityTraits = [.button]
        pageBtn.onWillDisplayMenu = { [weak self] in
            self?.refreshMenuFromProvider()
        }
        if #available(iOS 15.0, *) {
            pageBtn.pointerStyleProvider = { button, proposedEffect, _ in
                let hoverRect = button.bounds.insetBy(dx: 4, dy: 6)
                return UIPointerStyle(effect: proposedEffect, shape: .roundedRect(hoverRect, radius: max(4, hoverRect.height * 0.5)))
            }
        }

        dotLabel.text = "·"
        dotLabel.textColor = .tertiaryLabel
        dotLabel.font = scaledFont
        dotLabel.adjustsFontForContentSizeCategory = true
        dotLabel.isAccessibilityElement = false
        dotLabel.setContentHuggingPriority(.required, for: .horizontal)
        dotLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        zoomLabel.text = "100%"
        zoomLabel.textColor = SFDesignTokens.brandText
        zoomLabel.font = scaledFont
        zoomLabel.adjustsFontForContentSizeCategory = true
        zoomLabel.lineBreakMode = .byClipping
        zoomLabel.isAccessibilityElement = false
        zoomLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        zoomLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        zoomBtn.backgroundColor = .clear
        zoomBtn.accessibilityIdentifier = "pagePill.zoomButton"
        zoomBtn.accessibilityTraits = [.button]
        zoomBtn.addAction(UIAction { [weak self] _ in
            self?.handleZoomTap()
        }, for: .touchUpInside)
        if #available(iOS 15.0, *) {
            zoomBtn.pointerStyleProvider = { button, proposedEffect, _ in
                let hoverRect = button.bounds.insetBy(dx: 4, dy: 6)
                return UIPointerStyle(effect: proposedEffect, shape: .roundedRect(hoverRect, radius: max(4, hoverRect.height * 0.5)))
            }
        }

        contentStack.isUserInteractionEnabled = false
        contentStack.addArrangedSubview(pageLabel)
        addSubview(pageBtn)
        addSubview(zoomBtn)

        let minW = widthAnchor.constraint(greaterThanOrEqualToConstant: Self.collapsedMinWidth)
        minW.priority = .required
        minWidthConstraint = minW

        heightConstraint = heightAnchor.constraint(equalToConstant: Self.standardHeight)
        heightConstraint.priority = UILayoutPriority(999)

        NSLayoutConstraint.activate([
            glass.topAnchor.constraint(equalTo: topAnchor),
            glass.bottomAnchor.constraint(equalTo: bottomAnchor),
            glass.leadingAnchor.constraint(equalTo: leadingAnchor),
            glass.trailingAnchor.constraint(equalTo: trailingAnchor),

            heightConstraint,
            heightAnchor.constraint(greaterThanOrEqualToConstant: Self.standardHeight),
            minWidthConstraint,

            contentStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.horizontalPadding),
            contentStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.horizontalPadding),
            contentStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            contentStack.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 1),
            contentStack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -1)
        ])

        applyZoomVisibility(actualSize: true)
        updatePageAccessibility()
        rebuildPageMenu()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func layoutSubviews() {
        super.layoutSubviews()
        SFDesignTokens.configureGlassShape(glass, shape: .capsule)
        let regions = hitRegions()
        pageBtn.frame = regions.page
        if let zoomRect = regions.zoom {
            zoomBtn.frame = zoomRect
        }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            invalidateIntrinsicContentSize()
            setNeedsLayout()
        }
        if previousTraitCollection?.accessibilityContrast != traitCollection.accessibilityContrast
            || previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle {
            glass.refreshMaterial()
        }
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        if isPencilOnlyEvent(event), !bounds.contains(point) {
            return false
        }
        return bounds.insetBy(dx: -Self.hitExpandX, dy: -Self.hitExpandY).contains(point)
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden, alpha >= 0.01, isUserInteractionEnabled else { return nil }
        if isPencilOnlyEvent(event), !bounds.contains(point) {
            return nil
        }
        let regions = hitRegions()
        guard regions.expanded.contains(point) else { return nil }
        if let zoomRect = regions.zoom, point.x > regions.page.maxX, zoomRect.contains(point) {
            zoomBtn.customHitRect = convert(zoomRect, to: zoomBtn)
            pageBtn.customHitRect = nil
            return zoomBtn.isEnabled ? zoomBtn : (bounds.contains(point) ? self : nil)
        }
        pageBtn.customHitRect = convert(regions.page, to: pageBtn)
        zoomBtn.customHitRect = nil
        return pageBtn.isEnabled ? pageBtn : (bounds.contains(point) ? self : nil)
    }

    private func isPencilOnlyEvent(_ event: UIEvent?) -> Bool {
        guard let touches = event?.allTouches, !touches.isEmpty else { return false }
        return touches.allSatisfy { $0.type == .pencil }
    }

    /// Computes expanded hit rects in `self` coordinate space, shared by `hitTest` and tests.
    func hitRegions() -> (expanded: CGRect, page: CGRect, zoom: CGRect?) {
        let expanded = bounds.insetBy(dx: -Self.hitExpandX, dy: -Self.hitExpandY)
        guard !isAtActualSize, !dotLabel.isHidden, !zoomLabel.isHidden, zoomLabel.superview != nil else {
            return (expanded, expanded, nil)
        }
        let dotFrame = dotLabel.convert(dotLabel.bounds, to: self)
        let pageFrame = pageLabel.convert(pageLabel.bounds, to: self)
        let zoomFrame = zoomLabel.convert(zoomLabel.bounds, to: self)
        var splitX = dotFrame.midX
        let minSplit = min(pageFrame.maxX, zoomFrame.minX)
        let maxSplit = max(pageFrame.maxX, zoomFrame.minX)
        if splitX - expanded.minX < 44 {
            splitX = min(maxSplit, expanded.minX + 44)
        } else if expanded.maxX - splitX < 44 {
            splitX = max(minSplit, expanded.maxX - 44)
        }
        splitX = max(minSplit, min(maxSplit, splitX))
        let pageRect = CGRect(x: expanded.minX, y: expanded.minY, width: max(0, splitX - expanded.minX), height: expanded.height)
        let zoomRect = CGRect(x: splitX, y: expanded.minY, width: max(0, expanded.maxX - splitX), height: expanded.height)
        return (expanded, pageRect, zoomRect)
    }

    func updatePage(index: Int, count: Int, hasDocument: Bool = true, canNavigate: Bool = true, canAddPage: Bool = true) {
        let safeCount = max(1, count)
        let safeIndex = max(0, min(safeCount - 1, index))
        currentPageIndex = safeIndex
        currentPageCount = safeCount
        self.hasDocument = hasDocument
        self.canNavigate = canNavigate
        self.canAddPage = canAddPage
        pageLabel.text = "\(safeIndex + 1)/\(safeCount)"
        pageLabel.textColor = hasDocument ? .label : .tertiaryLabel
        pageBtn.isEnabled = hasDocument
        updatePageAccessibility()
        rebuildPageMenu()
        invalidateIntrinsicContentSize()
        setNeedsLayout()
        superview?.setNeedsLayout()
    }

    /// Updates zoom readout from the raw physical canvas scale (V12 §17.3).
    /// Non-finite or non-positive scales are safely ignored.
    func updateZoomScale(_ scale: CGFloat, animated: Bool? = nil) {
        guard let formatted = Self.formatZoom(scale: scale) else { return }
        let stateChanged = !hasInitializedZoom || formatted.isActualSize != isAtActualSize
        let textChanged = !hasInitializedZoom || formatted.displayText != zoomDisplayText
        currentScale = scale
        guard stateChanged || textChanged else { return }

        let wasInitialized = hasInitializedZoom
        hasInitializedZoom = true
        let shouldAnimate = wasInitialized
            && (animated ?? (window != nil && superview != nil))
            && !UIAccessibility.isReduceMotionEnabled
            && (stateChanged || textChanged)

        let apply = {
            self.isAtActualSize = formatted.isActualSize
            self.zoomDisplayText = formatted.displayText
            self.zoomSpokenPercent = formatted.spokenPercent
            self.zoomLabel.text = formatted.displayText
            self.applyZoomVisibility(actualSize: formatted.isActualSize)
            self.updateZoomAccessibility()
            self.invalidateIntrinsicContentSize()
        }

        if shouldAnimate, let parent = superview {
            let token = UUID()
            transitionID = token
            parent.layoutIfNeeded()
            apply()
            UIView.animate(
                withDuration: 0.22,
                delay: 0,
                options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseInOut],
                animations: {
                    parent.layoutIfNeeded()
                    self.layoutIfNeeded()
                },
                completion: { _ in
                    guard self.transitionID == token else { return }
                    if self.isAtActualSize {
                        self.dotLabel.isHidden = true
                        self.zoomBtn.isHidden = true
                        self.zoomBtn.isAccessibilityElement = false
                    }
                }
            )
        } else {
            transitionID = UUID()
            apply()
            setNeedsLayout()
            superview?.setNeedsLayout()
        }
    }

    private func applyZoomVisibility(actualSize: Bool) {
        if actualSize {
            if dotLabel.superview != nil {
                contentStack.removeArrangedSubview(dotLabel)
                dotLabel.removeFromSuperview()
            }
            if zoomLabel.superview != nil {
                contentStack.removeArrangedSubview(zoomLabel)
                zoomLabel.removeFromSuperview()
            }
            dotLabel.isHidden = true
            zoomLabel.isHidden = true
            zoomBtn.isHidden = true
            zoomBtn.isAccessibilityElement = false
            zoomBtn.isEnabled = false
            zoomBtn.customHitRect = nil
            minWidthConstraint.constant = Self.collapsedMinWidth
        } else {
            if dotLabel.superview == nil {
                contentStack.addArrangedSubview(dotLabel)
            }
            if zoomLabel.superview == nil {
                contentStack.addArrangedSubview(zoomLabel)
            }
            dotLabel.isHidden = false
            zoomLabel.isHidden = false
            zoomBtn.isHidden = false
            zoomBtn.isAccessibilityElement = true
            zoomBtn.isEnabled = true
            minWidthConstraint.constant = Self.expandedMinWidth
        }
    }

    private func updatePageAccessibility() {
        pageBtn.accessibilityLabel = "第 \(currentPageIndex + 1) 页，共 \(currentPageCount) 页，页面操作"
        pageBtn.accessibilityValue = nil
    }

    private func updateZoomAccessibility() {
        if isAtActualSize {
            zoomBtn.isAccessibilityElement = false
            zoomBtn.accessibilityLabel = nil
            zoomBtn.accessibilityValue = nil
        } else {
            zoomBtn.isAccessibilityElement = true
            zoomBtn.accessibilityLabel = "当前缩放 \(zoomSpokenPercent)，轻点恢复到 100%"
            zoomBtn.accessibilityValue = nil
        }
    }

    private func handleZoomTap() {
        guard !isAtActualSize else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        onResetZoom?()
        if UIAccessibility.isVoiceOverRunning && isAtActualSize {
            UIAccessibility.post(notification: .layoutChanged, argument: pageBtn)
            UIAccessibility.post(notification: .announcement, argument: "已恢复到 100%")
        }
    }

    private func refreshMenuFromProvider() {
        if let state = menuStateProvider?() {
            let safeCount = max(1, state.pageCount)
            let safeIndex = max(0, min(safeCount - 1, state.pageIndex))
            currentPageIndex = safeIndex
            currentPageCount = safeCount
            hasDocument = state.hasDocument
            canNavigate = state.canNavigate
            canAddPage = state.canAddPage
            pageLabel.text = "\(safeIndex + 1)/\(safeCount)"
            pageLabel.textColor = state.hasDocument ? .label : .tertiaryLabel
            pageBtn.isEnabled = state.hasDocument
            updatePageAccessibility()
        }
        rebuildPageMenu()
    }

    private func rebuildPageMenu() {
        let prevDisabled = !hasDocument || !canNavigate || currentPageIndex <= 0
        let nextDisabled = !hasDocument || !canNavigate || currentPageIndex + 1 >= currentPageCount
        let jumpDisabled = !hasDocument || !canNavigate
        let addDisabled = !hasDocument || !canAddPage
        let manageDisabled = !hasDocument

        let actions: [UIAction] = [
            UIAction(
                title: "上一页",
                image: UIImage(systemName: "chevron.left"),
                attributes: prevDisabled ? [.disabled] : []
            ) { [weak self] _ in
                self?.onPrevPage?()
            },
            UIAction(
                title: "下一页",
                image: UIImage(systemName: "chevron.right"),
                attributes: nextDisabled ? [.disabled] : []
            ) { [weak self] _ in
                self?.onNextPage?()
            },
            UIAction(
                title: "跳转指定页…",
                image: UIImage(systemName: "arrow.up.right"),
                attributes: jumpDisabled ? [.disabled] : []
            ) { [weak self] _ in
                self?.onJumpToPage?()
            },
            UIAction(
                title: "新建页",
                image: UIImage(systemName: "plus"),
                attributes: addDisabled ? [.disabled] : []
            ) { [weak self] _ in
                self?.onAddPage?()
            },
            UIAction(
                title: "页面管理…",
                image: UIImage(systemName: "rectangle.stack"),
                attributes: manageDisabled ? [.disabled] : []
            ) { [weak self] _ in
                self?.onOpenPageManager?()
            }
        ]
        pageBtn.menu = UIMenu(title: "", children: actions)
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
    private var toggleGlass: UIVisualEffectView!
    private let toggleForeground = CollapsedBrushForegroundView()
    private let discContainer = UIView()

    var toggleButtonForTesting: UIButton { toggleBtn }
    var toggleGlassForTesting: UIVisualEffectView { toggleGlass }
    var toggleDotViewForTesting: UIView { toggleForeground.dotView }
    var toggleEraserIconForTesting: UIImageView { toggleForeground.eraserImageView }
    private let discContent = UIView()
    private var wheelGlass: SFGlassMaterialView!
    private var widthConstraint: NSLayoutConstraint!
    private var heightConstraint: NSLayoutConstraint!
    private var maxAvailableScale: CGFloat = 1.30
    private var lastRenderedScale: CGFloat = 0
    private var lastRenderedDisplayScale: CGFloat = 0
    private(set) var isCollapsingAnimation = false
    private(set) var preferredScalePercent: Int = SFBrushControlPreferences.wheelScalePercent()
    var effectiveScale: CGFloat {
        min(CGFloat(preferredScalePercent) / 100.0, max(0.5, maxAvailableScale))
    }
    var effectiveRadius: CGFloat {
        Self.wheelSize * effectiveScale
    }
    var glassShapeForTesting: SFDesignTokens.GlassShape? { wheelGlass.shape }
    private let arcView = BrushQuarterArcCanvasView()
    private let pinBtn = UIButton(type: .system)
    private let settingsBtn = UIButton(type: .system)
    private let readoutLabel = UILabel()
    private let strokePreview = SineStrokePreviewView()
    private let eraserRingView = UIView()
    private let arcAccessibilityElement = BrushArcAccessibilityElement()
    private var colorButtons: [UIButton] = []
    private var eraserModeButtons: [UIButton] = []
    private var clearPageButton: UIButton?
    private var quickActionButtons: [UIButton] = []
    private var quickSlots: [SFBrushQuickAction] = SFBrushControlPreferences.quickSlots()
    private var activeActionKinds = Set<SFFloatingWindowKind>()
    private var collapsedActionKinds = Set<SFFloatingWindowKind>()
    private var lastPrecisionEraserStep: Int = 2
    private var canvasScale: CGFloat = 1.0

    private(set) var isExpanded = false
    private(set) var isPinned = false
    private var brush = SFBrushState()
    private var paletteSlots: [SFInkPaletteSlot] = SFInkPaletteStore.loadSlots()
    private var draggingArc = false
    private var activeDragStep: Int?
    private let haptic = UISelectionFeedbackGenerator()
    private var longPressActionIndex: Int?
    private var colorLongPressTriggered = false

    var onBrushChanged: ((SFBrushState) -> Void)?
    var onClearCurrentPage: (() -> Void)?
    var onExpansionChanged: ((Bool) -> Void)?
    var onQuickAction: ((SFBrushQuickAction) -> Void)?
    var onOpenColorPicker: (() -> Void)?
    var onEditPaletteSlot: ((Int?) -> Void)?
    var onOpenPaperSettings: (() -> Void)?
    var onOpenAppSettings: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        paletteSlots = SFInkPaletteStore.loadSlots()
        if UserDefaults.standard.object(forKey: SFBrushControlPreferences.pinnedKey) == nil {
            isPinned = true
        } else {
            isPinned = UserDefaults.standard.bool(forKey: SFBrushControlPreferences.pinnedKey)
        }
        isExpanded = isPinned

        // Collapsed 44pt circular single-layer glass bubble at (16, H - 16 - 44)
        toggleBtn.translatesAutoresizingMaskIntoConstraints = false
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
        toggleBtn.accessibilityLabel = "展开画笔圆盘"
        toggleBtn.addAction(UIAction { [weak self] _ in self?.setExpanded(true) }, for: .touchUpInside)

        // Expanded single-layer true-circle clear glass (2R × 2R centered at bottom-left, zero extra fills/dividers)
        discContainer.translatesAutoresizingMaskIntoConstraints = false
        discContainer.backgroundColor = .clear
        discContainer.clipsToBounds = false
        let initialR = effectiveRadius
        wheelGlass = installWheelGlass(in: discContainer, radius: initialR, quarter: true)

        discContent.backgroundColor = .clear
        discContent.transform = .identity
        discContent.frame = CGRect(x: initialR, y: 0, width: initialR, height: initialR)
        wheelGlass.contentView.addSubview(discContent)

        arcView.translatesAutoresizingMaskIntoConstraints = false
        arcView.isUserInteractionEnabled = false
        discContent.addSubview(arcView)

        // Layer 1 endpoint 0: Pin button
        configureOuterRingButton(pinBtn)
        pinBtn.accessibilityLabel = "固定画笔圆盘"
        pinBtn.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.setPinned(!self.isPinned)
        }, for: .touchUpInside)
        discContent.addSubview(pinBtn)

        // Layer 1 endpoint 7: Settings button
        configureOuterRingButton(settingsBtn)
        settingsBtn.setImage(UIImage(systemName: "gearshape.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: SFBrushWheelGeometry.outerIconSize, weight: .medium)), for: .normal)
        settingsBtn.tintColor = .secondaryLabel
        settingsBtn.accessibilityLabel = "画笔与颜色设置"
        settingsBtn.showsMenuAsPrimaryAction = true
        settingsBtn.menu = makeSettingsMenu()
        discContent.addSubview(settingsBtn)

        // Layer 4: optical preview + monospaced readout centered at (48, H - 48) inside r < 111
        strokePreview.isUserInteractionEnabled = false
        discContent.addSubview(strokePreview)

        eraserRingView.isUserInteractionEnabled = false
        eraserRingView.backgroundColor = .clear
        eraserRingView.layer.borderWidth = 1.6
        eraserRingView.isHidden = true
        discContent.addSubview(eraserRingView)

        readoutLabel.textAlignment = .center
        readoutLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .bold)
        readoutLabel.textColor = .label
        readoutLabel.isUserInteractionEnabled = false
        discContent.addSubview(readoutLabel)

        // Unified thickness arc gesture (finger/pointer only; Pencil falls through outside band)
        let arcPan = UIPanGestureRecognizer(target: self, action: #selector(handleArcGesture(_:)))
        arcPan.maximumNumberOfTouches = 1
        arcPan.allowedTouchTypes = [
            NSNumber(value: UITouch.TouchType.direct.rawValue),
            NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)
        ]
        discContent.addGestureRecognizer(arcPan)

        let arcTap = UITapGestureRecognizer(target: self, action: #selector(handleArcTap(_:)))
        arcTap.allowedTouchTypes = [
            NSNumber(value: UITouch.TouchType.direct.rawValue),
            NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)
        ]
        discContent.addGestureRecognizer(arcTap)

        arcAccessibilityElement.accessibilityContainer = discContent
        arcAccessibilityElement.onAdjust = { [weak self] increment in
            self?.stepThickness(by: increment ? 1 : -1)
        }

        addSubview(discContainer)
        addSubview(toggleBtn)

        widthConstraint = widthAnchor.constraint(equalToConstant: effectiveRadius)
        heightConstraint = heightAnchor.constraint(equalToConstant: effectiveRadius)

        NSLayoutConstraint.activate([
            widthConstraint,
            heightConstraint,

            discContainer.topAnchor.constraint(equalTo: topAnchor),
            discContainer.bottomAnchor.constraint(equalTo: bottomAnchor),
            discContainer.leadingAnchor.constraint(equalTo: leadingAnchor),
            discContainer.trailingAnchor.constraint(equalTo: trailingAnchor),

            arcView.topAnchor.constraint(equalTo: discContent.topAnchor),
            arcView.bottomAnchor.constraint(equalTo: discContent.bottomAnchor),
            arcView.leadingAnchor.constraint(equalTo: discContent.leadingAnchor),
            arcView.trailingAnchor.constraint(equalTo: discContent.trailingAnchor),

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
        let scale = effectiveScale
        let r = Self.wheelSize * scale
        let px = sfPixelScale(for: self)
        if abs(widthConstraint.constant - r) > 0.01 { widthConstraint.constant = r }
        if abs(heightConstraint.constant - r) > 0.01 { heightConstraint.constant = r }
        wheelGlass.frame = CGRect(x: -r, y: 0, width: r * 2, height: r * 2)
        wheelGlass.updateShape(.capsule)
        discContent.transform = .identity
        discContent.frame = CGRect(x: r, y: 0, width: r, height: r)
        let metricsChanged = abs(scale - lastRenderedScale) > 0.001 || abs(px - lastRenderedDisplayScale) > 0.001
        if metricsChanged {
            lastRenderedScale = scale
            lastRenderedDisplayScale = px
            arcView.contentScaleFactor = px
            strokePreview.contentScaleFactor = px
            refreshPinButton()
            refreshSettingsButtonIcon()
            rebuildColorAndEraserSlots()
            rebuildQuickActionSlots()
            refreshQuickActionHighlights()
            refreshVisuals()
        }
        layoutFixedPositions()
    }

    /// Updates preferred scale (80–130%) and optional available-space cap (V10 §15.4).
    func updateScale(preferredPercent: Int? = nil, maxAvailableSize: CGSize? = nil) {
        let nextPref = preferredPercent.map(SFBrushControlPreferences.sanitizeScalePercent)
            ?? SFBrushControlPreferences.wheelScalePercent()
        let nextCap: CGFloat
        if let maxAvailableSize, maxAvailableSize.width > 0, maxAvailableSize.height > 0 {
            let cap = min(maxAvailableSize.width / Self.wheelSize, maxAvailableSize.height / Self.wheelSize)
            nextCap = cap.isFinite ? max(0.5, cap) : 1.30
        } else {
            nextCap = maxAvailableScale
        }
        let prevR = effectiveRadius
        guard nextPref != preferredScalePercent || abs(nextCap - maxAvailableScale) > 0.001 else { return }
        preferredScalePercent = nextPref
        maxAvailableScale = nextCap
        let scale = effectiveScale
        let r = Self.wheelSize * scale
        guard abs(r - prevR) > 0.01 || abs(widthConstraint.constant - r) > 0.01 || abs(heightConstraint.constant - r) > 0.01 else {
            return
        }
        widthConstraint.constant = r
        heightConstraint.constant = r
        wheelGlass.frame = CGRect(x: -r, y: 0, width: r * 2, height: r * 2)
        wheelGlass.updateShape(.capsule)
        discContent.transform = .identity
        discContent.frame = CGRect(x: r, y: 0, width: r, height: r)
        let px = sfPixelScale(for: self)
        lastRenderedScale = scale
        lastRenderedDisplayScale = px
        arcView.contentScaleFactor = px
        strokePreview.contentScaleFactor = px
        refreshPinButton()
        refreshSettingsButtonIcon()
        rebuildColorAndEraserSlots()
        rebuildQuickActionSlots()
        refreshQuickActionHighlights()
        refreshVisuals()
        layoutFixedPositions()
        setNeedsLayout()
        superview?.setNeedsLayout()
    }

    private func unscaledPoint(from point: CGPoint) -> CGPoint {
        let discPt = convert(point, to: discContent)
        let inv = 1.0 / max(0.001, effectiveScale)
        return CGPoint(x: discPt.x * inv, y: discPt.y * inv)
    }

    private func layoutFixedPositions() {
        let scale = effectiveScale
        let r = Self.wheelSize * scale
        let px = sfPixelScale(for: self)
        let outerD = SFBrushWheelGeometry.outerDiameter * scale
        let outerR = SFBrushWheelGeometry.outerRadius * scale
        let outerSize = CGSize(width: outerD, height: outerD)

        let pinPt = SFBrushWheelGeometry.polarPoint(radius: outerR, angleDeg: SFBrushWheelGeometry.outerAnglesDeg[0], height: r)
        pinBtn.frame = sfSnappedFrame(center: pinPt, size: outerSize, scale: px)
        pinBtn.layer.cornerRadius = outerD * 0.5

        let setPt = SFBrushWheelGeometry.polarPoint(radius: outerR, angleDeg: SFBrushWheelGeometry.outerAnglesDeg[7], height: r)
        settingsBtn.frame = sfSnappedFrame(center: setPt, size: outerSize, scale: px)
        settingsBtn.layer.cornerRadius = outerD * 0.5

        let optCenter = CGPoint(
            x: SFBrushWheelGeometry.previewOpticalCenterOffset.x * scale,
            y: r - SFBrushWheelGeometry.previewOpticalCenterOffset.y * scale
        )
        let previewSize = CGSize(width: 58 * scale, height: 22 * scale)
        strokePreview.frame = sfSnappedFrame(center: CGPoint(x: optCenter.x, y: optCenter.y - 10 * scale), size: previewSize, scale: px)
        let isEraser = brush.tool == .eraser
        let isStrokeEraser = isEraser && brush.eraserMode == SFEraserMode.stroke.rawValue
        let readoutY = isStrokeEraser ? optCenter.y : optCenter.y + (isEraser ? 18 : 12) * scale
        readoutLabel.frame = sfSnappedFrame(center: CGPoint(x: optCenter.x, y: readoutY), size: CGSize(width: 70 * scale, height: 16 * scale), scale: px)

        let mid = SFBrushWheelGeometry.polarPoint(radius: SFBrushWheelGeometry.arcRadius * scale, angleDeg: 45, height: r)
        let accHalf = 32 * scale
        arcAccessibilityElement.accessibilityFrameInContainerSpace = CGRect(x: mid.x - accHalf, y: mid.y - accHalf, width: accHalf * 2, height: accHalf * 2)

        for (i, b) in colorButtons.enumerated() where i < 6 {
            let pt = SFBrushWheelGeometry.polarPoint(radius: outerR, angleDeg: SFBrushWheelGeometry.outerAnglesDeg[i + 1], height: r)
            b.frame = sfSnappedFrame(center: pt, size: outerSize, scale: px)
            b.layer.cornerRadius = outerD * 0.5
        }
        let eraserSize = CGSize(width: 44 * scale, height: 26 * scale)
        for (i, b) in eraserModeButtons.enumerated() where i < 2 {
            let pt = SFBrushWheelGeometry.polarPoint(radius: outerR, angleDeg: SFBrushWheelGeometry.eraserModeAnglesDeg[i], height: r)
            b.frame = sfSnappedFrame(center: pt, size: eraserSize, scale: px)
            b.layer.cornerRadius = 13 * scale
        }
        if let cb = clearPageButton {
            let d = SFBrushWheelGeometry.outerDiameter * scale
            let pt = SFBrushWheelGeometry.polarPoint(radius: outerR, angleDeg: SFBrushWheelGeometry.eraserClearAngleDeg, height: r)
            cb.frame = sfSnappedFrame(center: pt, size: CGSize(width: d, height: d), scale: px)
            cb.layer.cornerRadius = d * 0.5
        }
        let innerD = SFBrushWheelGeometry.innerDiameter * scale
        let innerR = SFBrushWheelGeometry.innerRadius * scale
        let innerSize = CGSize(width: innerD, height: innerD)
        for (i, b) in quickActionButtons.enumerated() where i < 4 {
            let pt = SFBrushWheelGeometry.polarPoint(radius: innerR, angleDeg: SFBrushWheelGeometry.innerActionAnglesDeg[i], height: r)
            b.frame = sfSnappedFrame(center: pt, size: innerSize, scale: px)
            b.layer.cornerRadius = innerD * 0.5
        }
    }

    // Strict synchronized hit-testing: transparent corners & collapsed blank area pass straight to Metal canvas.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard !isHidden, alpha > 0.01 else { return false }
        if !isExpanded {
            return toggleBtn.frame.contains(point)
        }
        let basePt = unscaledPoint(from: point)
        return SFBrushWheelGeometry.isInsideQuarterDisc(basePt, height: Self.wheelSize)
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden, alpha > 0.01 else { return nil }
        if !isExpanded {
            let local = convert(point, to: toggleBtn)
            return toggleBtn.bounds.contains(local) ? toggleBtn : nil
        }
        let basePt = unscaledPoint(from: point)
        guard let target = SFBrushWheelGeometry.hitTarget(
            at: basePt,
            height: Self.wheelSize,
            isEraser: brush.tool == .eraser,
            eraserMode: brush.eraserMode
        ) else {
            return SFBrushWheelGeometry.isInsideQuarterDisc(basePt, height: Self.wheelSize) ? discContent : nil
        }
        switch target {
        case .thicknessArc: return discContent
        case .pin: return pinBtn
        case .settings: return settingsBtn
        case .color(let i): return colorButtons.indices.contains(i) ? colorButtons[i] : nil
        case .eraserMode(let i): return eraserModeButtons.indices.contains(i) ? eraserModeButtons[i] : nil
        case .clearCurrentPage: return clearPageButton
        case .quickAction(let i): return quickActionButtons.indices.contains(i) ? quickActionButtons[i] : nil
        }
    }

    func setExpanded(_ expanded: Bool, animated: Bool = true) {
        guard isExpanded != expanded else { return }
        isExpanded = expanded
        let useAnim = animated && !UIAccessibility.isReduceMotionEnabled && window != nil
        let r = effectiveRadius
        let collapsedTransform = CGAffineTransform(translationX: -r * 0.10, y: r * 0.10).scaledBy(x: 0.88, y: 0.88)
        if !useAnim {
            discContainer.layer.removeAllAnimations()
            discContainer.transform = .identity
            discContainer.alpha = expanded ? 1 : 0
            discContainer.isHidden = !expanded
            toggleBtn.alpha = expanded ? 0 : 1
            toggleBtn.isHidden = expanded
        } else if expanded {
            discContainer.isHidden = false
            discContainer.alpha = 0
            discContainer.transform = collapsedTransform
            UIView.animate(withDuration: 0.28, delay: 0, usingSpringWithDamping: 0.84, initialSpringVelocity: 0.4, options: [.beginFromCurrentState, .allowUserInteraction]) {
                self.discContainer.transform = .identity
                self.discContainer.alpha = 1
                self.toggleBtn.alpha = 0
            } completion: { _ in
                if self.isExpanded { self.toggleBtn.isHidden = true }
            }
        } else {
            toggleBtn.isHidden = false
            toggleBtn.alpha = 0
            UIView.animate(withDuration: 0.24, delay: 0, usingSpringWithDamping: 0.86, initialSpringVelocity: 0.2, options: [.beginFromCurrentState, .allowUserInteraction]) {
                self.discContainer.transform = collapsedTransform
                self.discContainer.alpha = 0
                self.toggleBtn.alpha = 1
            } completion: { _ in
                if !self.isExpanded {
                    self.discContainer.isHidden = true
                    self.discContainer.transform = .identity
                    self.discContainer.alpha = 1
                }
            }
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

    func setActiveQuickActionKinds(_ kinds: Set<SFFloatingWindowKind>, collapsedKinds: Set<SFFloatingWindowKind> = []) {
        guard activeActionKinds != kinds || collapsedActionKinds != collapsedKinds else { return }
        activeActionKinds = kinds
        collapsedActionKinds = collapsedKinds
        refreshQuickActionHighlights()
    }

    func reloadQuickSlots() {
        quickSlots = SFBrushControlPreferences.quickSlots()
        rebuildQuickActionSlots()
        refreshQuickActionHighlights()
    }

    func reloadPalette() {
        paletteSlots = SFInkPaletteStore.loadSlots()
        rebuildColorAndEraserSlots()
        refreshVisuals()
    }

    func addCustomColor(_ color: UIColor) {
        // Legacy entry redirected to palette reload without shifting/truncating slots (V9 §13.3).
        _ = color
        reloadPalette()
        onEditPaletteSlot?(nil)
    }

    func resetPalette() {
        try? SFInkPaletteStore.commit(slots: SFInkPaletteStore.defaultSlots(), didResetDefaults: true)
        reloadPalette()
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
        let d = SFBrushWheelGeometry.outerDiameter * effectiveScale
        b.bounds = CGRect(x: 0, y: 0, width: d, height: d)
        b.layer.cornerRadius = d * 0.5
        b.backgroundColor = .clear
        b.layer.borderWidth = 1.2
        b.layer.borderColor = UIColor.separator.resolvedColor(with: traitCollection).cgColor
    }

    private func refreshSettingsButtonIcon() {
        let cfg = UIImage.SymbolConfiguration(pointSize: SFBrushWheelGeometry.outerIconSize * effectiveScale, weight: .medium)
        settingsBtn.setImage(UIImage(systemName: "gearshape.fill", withConfiguration: cfg), for: .normal)
    }

    private func refreshPinButton() {
        let cfg = UIImage.SymbolConfiguration(pointSize: SFBrushWheelGeometry.outerIconSize * effectiveScale, weight: .semibold)
        pinBtn.setImage(UIImage(systemName: isPinned ? "pin.fill" : "pin", withConfiguration: cfg), for: .normal)
        pinBtn.accessibilityValue = isPinned ? "已固定" : "未固定"
        pinBtn.backgroundColor = .clear
        pinBtn.tintColor = isPinned ? SFDesignTokens.brandAccent : .secondaryLabel
        pinBtn.layer.borderColor = (isPinned ? SFDesignTokens.brandAccent : UIColor.separator).resolvedColor(with: traitCollection).cgColor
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
            UIAction(title: "收起画笔圆盘", image: UIImage(systemName: "chevron.down")) { [weak self] _ in
                self?.setPinned(false)
            }
        ])
    }

    @objc private func handleColorDotLongPress(_ gr: UILongPressGestureRecognizer) {
        guard gr.state == .began, let btn = gr.view as? UIButton else { return }
        let idx = btn.accessibilityIdentifier.flatMap { Int($0.replacingOccurrences(of: "brush.color.", with: "")) }
        colorLongPressTriggered = true
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if let cb = onEditPaletteSlot {
            cb(idx)
        } else {
            onOpenColorPicker?()
        }
    }

    private func rebuildColorAndEraserSlots() {
        colorButtons.forEach { $0.removeFromSuperview() }
        colorButtons.removeAll()
        eraserModeButtons.forEach { $0.removeFromSuperview() }
        eraserModeButtons.removeAll()
        clearPageButton?.removeFromSuperview()
        clearPageButton = nil

        let scale = effectiveScale
        let r = Self.wheelSize * scale
        let px = sfPixelScale(for: self)
        let outerR = SFBrushWheelGeometry.outerRadius * scale
        let outerD = SFBrushWheelGeometry.outerDiameter * scale
        let coreD = SFBrushWheelGeometry.inkCoreDiameter * scale
        let isEraser = (brush.tool == .eraser)
        let activeSlots = Array(paletteSlots.prefix(6))
        let names = ["墨黑", "蓝色", "红色", "绿色", "紫色", "橙色"]

        if isEraser {
            let modes: [(String, UInt8, String)] = [("整笔", SFEraserMode.stroke.rawValue, "整笔擦除"), ("局部", SFEraserMode.precision.rawValue, "局部擦除")]
            let eraserSize = CGSize(width: 44 * scale, height: 26 * scale)
            for (i, item) in modes.enumerated() {
                let b = UIButton(type: .system)
                b.setTitle(item.0, for: .normal)
                b.titleLabel?.font = .systemFont(ofSize: 11 * scale, weight: .semibold)
                let pt = SFBrushWheelGeometry.polarPoint(radius: outerR, angleDeg: SFBrushWheelGeometry.eraserModeAnglesDeg[i], height: r)
                b.frame = sfSnappedFrame(center: pt, size: eraserSize, scale: px)
                b.layer.cornerRadius = 13 * scale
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
                discContent.addSubview(b)
                eraserModeButtons.append(b)
            }

            let clearBtn = UIButton(type: .system)
            let d = SFBrushWheelGeometry.outerDiameter * scale
            let pt = SFBrushWheelGeometry.polarPoint(radius: outerR, angleDeg: SFBrushWheelGeometry.eraserClearAngleDeg, height: r)
            clearBtn.frame = sfSnappedFrame(center: pt, size: CGSize(width: d, height: d), scale: px)
            clearBtn.layer.cornerRadius = d * 0.5
            clearBtn.layer.cornerCurve = .continuous
            clearBtn.layer.borderWidth = 1.2
            clearBtn.layer.borderColor = UIColor.systemRed.withAlphaComponent(0.65).resolvedColor(with: traitCollection).cgColor
            clearBtn.backgroundColor = UIColor.systemRed.withAlphaComponent(0.12)
            clearBtn.tintColor = .systemRed
            clearBtn.setImage(
                UIImage(systemName: "trash", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13 * scale, weight: .semibold)),
                for: .normal
            )
            clearBtn.accessibilityLabel = "清空本页"
            clearBtn.accessibilityIdentifier = "brushWheel.eraser.clearPage"
            clearBtn.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                if !self.isPinned { self.setExpanded(false) }
                self.onClearCurrentPage?()
            }, for: .touchUpInside)
            discContent.addSubview(clearBtn)
            clearPageButton = clearBtn
        } else {
            let outerSize = CGSize(width: outerD, height: outerD)
            let coreSize = CGSize(width: coreD, height: coreD)
            for i in 0..<activeSlots.count {
                let argb = activeSlots[i].colorARGB
                let b = UIButton(type: .system)
                configureOuterRingButton(b)
                let pt = SFBrushWheelGeometry.polarPoint(radius: outerR, angleDeg: SFBrushWheelGeometry.outerAnglesDeg[i + 1], height: r)
                b.frame = sfSnappedFrame(center: pt, size: outerSize, scale: px)
                b.accessibilityIdentifier = "brush.color.\(i)"
                let core = UIView()
                core.isUserInteractionEnabled = false
                core.backgroundColor = Self.color(argb: argb)
                core.layer.cornerRadius = coreD * 0.5
                core.frame = sfSnappedFrame(center: CGPoint(x: outerD * 0.5, y: outerD * 0.5), size: coreSize, scale: px)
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
                let editLP = UILongPressGestureRecognizer(target: self, action: #selector(handleColorDotLongPress(_:)))
                editLP.minimumPressDuration = 0.4
                editLP.cancelsTouchesInView = true
                editLP.allowedTouchTypes = [
                    NSNumber(value: UITouch.TouchType.direct.rawValue),
                    NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)
                ]
                b.addGestureRecognizer(editLP)
                discContent.addSubview(b)
                colorButtons.append(b)
            }
        }
        rebuildAccessibilityElements()
    }

    private func rebuildQuickActionSlots() {
        quickActionButtons.forEach { $0.removeFromSuperview() }
        quickActionButtons.removeAll()
        let scale = effectiveScale
        let r = Self.wheelSize * scale
        let px = sfPixelScale(for: self)
        let innerR = SFBrushWheelGeometry.innerRadius * scale
        let innerD = SFBrushWheelGeometry.innerDiameter * scale
        let innerSize = CGSize(width: innerD, height: innerD)
        let iconCfg = UIImage.SymbolConfiguration(pointSize: SFBrushWheelGeometry.innerIconSize * scale, weight: .semibold)
        for i in 0..<4 {
            let action = quickSlots[i]
            let b = UIButton(type: .system)
            let pt = SFBrushWheelGeometry.polarPoint(radius: innerR, angleDeg: SFBrushWheelGeometry.innerActionAnglesDeg[i], height: r)
            b.frame = sfSnappedFrame(center: pt, size: innerSize, scale: px)
            b.layer.cornerRadius = innerD * 0.5
            b.backgroundColor = .clear
            b.layer.borderWidth = 1.2
            b.setImage(UIImage(systemName: action.sfSymbolName, withConfiguration: iconCfg), for: .normal)
            b.accessibilityLabel = action.displayName
            b.accessibilityHint = "轻点打开、收起或召回，长按替换快捷动作"
            b.tag = 500 + i
            b.addAction(UIAction { [weak self] _ in
                guard let self, self.quickSlots.indices.contains(i) else { return }
                self.onQuickAction?(self.quickSlots[i])
            }, for: .touchUpInside)
            b.addInteraction(UIContextMenuInteraction(delegate: self))
            discContent.addSubview(b)
            quickActionButtons.append(b)
        }
        rebuildAccessibilityElements()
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
            b.layer.borderColor = border.resolvedColor(with: traitCollection).cgColor
            b.accessibilityValue = isExpanded ? "已展开" : (isCollapsed ? "已收起" : "未打开")
        }
    }

    private func rebuildAccessibilityElements() {
        let isEraser = brush.tool == .eraser
        let isStrokeEraser = isEraser && brush.eraserMode == SFEraserMode.stroke.rawValue
        var elements: [Any] = [pinBtn]
        if isEraser {
            elements.append(contentsOf: eraserModeButtons)
            if let clearPageButton {
                elements.append(clearPageButton)
            }
        } else {
            elements.append(contentsOf: colorButtons)
        }
        elements.append(settingsBtn)
        if !isStrokeEraser {
            elements.append(arcAccessibilityElement)
        }
        elements.append(contentsOf: quickActionButtons)
        discContent.accessibilityElements = elements
    }

    private func refreshVisuals() {
        let isEraser = brush.tool == .eraser
        let isStrokeEraser = isEraser && brush.eraserMode == SFEraserMode.stroke.rawValue
        let (minW, maxW) = SFBrushWidthScale.range(for: brush.tool)
        let clamped = max(minW, min(maxW, brush.width))
        let displayStep = isStrokeEraser ? lastPrecisionEraserStep : SFBrushWidthScale.nearestStepIndex(for: clamped, tool: brush.tool)
        let tint = isEraser ? SFDesignTokens.brandAccent : Self.color(argb: brush.colorARGB)

        let scale = effectiveScale
        let r = Self.wheelSize * scale
        let px = sfPixelScale(for: self)
        arcView.scale = scale
        arcView.contentScaleFactor = px
        arcView.activeStep = displayStep
        arcView.activeTint = tint
        arcView.isDisabled = isStrokeEraser
        arcView.setNeedsDisplay()

        arcAccessibilityElement.accessibilityLabel = isEraser ? "局部橡皮粗细" : "画笔粗细"
        arcAccessibilityElement.accessibilityValue = String(format: "第 %d 档，%.1f px", displayStep + 1, clamped)

        let optCenter = CGPoint(
            x: SFBrushWheelGeometry.previewOpticalCenterOffset.x * scale,
            y: r - SFBrushWheelGeometry.previewOpticalCenterOffset.y * scale
        )
        readoutLabel.font = .monospacedDigitSystemFont(ofSize: 12 * scale, weight: .bold)
        let readoutSize = CGSize(width: 70 * scale, height: 16 * scale)

        if isStrokeEraser {
            strokePreview.isHidden = true
            eraserRingView.isHidden = true
            readoutLabel.text = "整笔"
            readoutLabel.frame = sfSnappedFrame(center: optCenter, size: readoutSize, scale: px)
        } else if isEraser {
            strokePreview.isHidden = true
            eraserRingView.isHidden = false
            // Real-size eraser ring preview matched to canvas screen scale, capped neatly inside r < 111.
            let rawDiameter = CGFloat(clamped) * max(0.25, canvasScale)
            let diameter = max(8, min(42, rawDiameter)) * scale
            eraserRingView.frame = sfSnappedFrame(
                center: CGPoint(x: optCenter.x, y: optCenter.y - 10 * scale),
                size: CGSize(width: diameter, height: diameter),
                scale: px
            )
            eraserRingView.layer.cornerRadius = diameter * 0.5
            eraserRingView.layer.borderColor = SFDesignTokens.brandAccent.resolvedColor(with: traitCollection).cgColor
            readoutLabel.text = String(format: "%.1f px", clamped)
            readoutLabel.frame = sfSnappedFrame(center: CGPoint(x: optCenter.x, y: optCenter.y + 18 * scale), size: readoutSize, scale: px)
        } else {
            eraserRingView.isHidden = true
            strokePreview.isHidden = false
            strokePreview.contentScaleFactor = px
            strokePreview.strokeColor = tint
            strokePreview.strokeWidth = max(1.4, min(9.0, CGFloat(clamped) * 0.55)) * scale
            strokePreview.frame = sfSnappedFrame(
                center: CGPoint(x: optCenter.x, y: optCenter.y - 10 * scale),
                size: CGSize(width: 58 * scale, height: 22 * scale),
                scale: px
            )
            readoutLabel.text = String(format: "%.1f px", clamped)
            readoutLabel.frame = sfSnappedFrame(center: CGPoint(x: optCenter.x, y: optCenter.y + 12 * scale), size: readoutSize, scale: px)
        }

        // Collapsed 44pt bubble preview (raw RGB solid dot or eraser.fill icon inside toggleGlass.contentView)
        toggleBtn.configuration = nil
        toggleBtn.setImage(nil, for: .normal)
        toggleForeground.update(colorARGB: brush.colorARGB, isEraser: isEraser)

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
        clearPageButton?.layer.borderColor = UIColor.systemRed.withAlphaComponent(0.65).resolvedColor(with: traitCollection).cgColor
        clearPageButton?.tintColor = .systemRed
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
        let raw = gr.location(in: discContent)
        let inv = 1.0 / max(0.001, effectiveScale)
        let p = CGPoint(x: raw.x * inv, y: raw.y * inv)
        guard SFBrushWheelGeometry.isInsideArcBand(p, height: Self.wheelSize) else { return }
        let (_, deg) = SFBrushWheelGeometry.polarCoords(point: p, height: Self.wheelSize)
        let step = SFBrushWheelGeometry.arcStepIndex(forAngleDeg: deg, currentStep: nil, hysteresisDeg: 0)
        commitArcStep(step)
        if !isPinned { setExpanded(false) }
    }

    @objc private func handleArcGesture(_ gr: UIPanGestureRecognizer) {
        let raw = gr.location(in: discContent)
        let inv = 1.0 / max(0.001, effectiveScale)
        let p = CGPoint(x: raw.x * inv, y: raw.y * inv)
        let isStrokeEraser = brush.tool == .eraser && brush.eraserMode == SFEraserMode.stroke.rawValue
        switch gr.state {
        case .began:
            guard !isStrokeEraser, SFBrushWheelGeometry.isInsideArcBand(p, height: Self.wheelSize) else {
                draggingArc = false
                activeDragStep = nil
                return
            }
            draggingArc = true
            haptic.prepare()
            let (_, deg) = SFBrushWheelGeometry.polarCoords(point: p, height: Self.wheelSize)
            let cur = SFBrushWidthScale.nearestStepIndex(for: brush.width, tool: brush.tool)
            let next = SFBrushWheelGeometry.arcStepIndex(forAngleDeg: deg, currentStep: cur, hysteresisDeg: 0)
            activeDragStep = next
            if next != cur {
                commitArcStep(next)
            }
        case .changed:
            guard draggingArc else { return }
            let (_, deg) = SFBrushWheelGeometry.polarCoords(point: p, height: Self.wheelSize)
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

/// Pure Layer-2 5-segment tapered arc renderer at r₂ = 160pt * scale (outer rim highlight comes from native UIGlassEffect).
private final class BrushQuarterArcCanvasView: UIView {
    var scale: CGFloat = 1.0
    var activeStep: Int = 1
    var activeTint: UIColor = SFDesignTokens.brandAccent
    var isDisabled: Bool = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentScaleFactor = sfPixelScale(for: self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        contentScaleFactor = sfPixelScale(for: self)
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        contentScaleFactor = sfPixelScale(for: self)
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let origin = CGPoint(x: 0, y: rect.height)

        // 5 tapered round-cap arc segments along r₂ = 160pt * scale (outer glass rim provided solely by UIGlassEffect).
        // NOTE: In CGContext under UIKit y-down coords, clockwise: false sweeps increasing angles (-90° -> 0°).
        let arcR = SFBrushWheelGeometry.arcRadius * scale
        let inactiveColor = UIColor.secondaryLabel.resolvedColor(with: traitCollection).withAlphaComponent(0.24)
        ctx.saveGState()
        ctx.setAlpha(isDisabled ? 0.28 : 1.0)
        ctx.setLineCap(.round)
        for seg in SFBrushWheelGeometry.arcSegments {
            let start = -seg.endDeg * .pi / 180.0
            let end = -seg.startDeg * .pi / 180.0
            let filled = !isDisabled && seg.index <= activeStep
            ctx.setStrokeColor((filled ? activeTint : inactiveColor).cgColor)
            ctx.setLineWidth(seg.strokeWidth * scale)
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
        contentScaleFactor = sfPixelScale(for: self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        contentScaleFactor = sfPixelScale(for: self)
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        contentScaleFactor = sfPixelScale(for: self)
        setNeedsDisplay()
    }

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

/// True right-edge half-disc Quick Action Wheel supporting:
/// - Dual-ring mode (196×392 pt): outer 5 + inner 4 configurable slots, Pin/Settings rim controls, optional single open separator arc.
/// - Single-ring mode (128×256 pt): 1–6 configurable outer arc tools + fixed 3-button mid-ring brush controls
///   with 0.25s hold-to-slide temporary outer arc override (V9 §4 & §12) + double-tap palette edit (V9 §13).
@MainActor
final class QuickActionWheelView: UIView, UIGestureRecognizerDelegate {
    enum Action {
        case image, formula, graph, geogebra, video, ocrFormula, ocrText, ai, calculator, scratchpad

        var toolID: SFQuickToolID {
            switch self {
            case .image: return .image
            case .formula: return .formula
            case .graph: return .graph
            case .geogebra: return .geogebra
            case .video: return .video
            case .ocrFormula: return .ocrFormula
            case .ocrText: return .ocrText
            case .ai: return .ai
            case .calculator: return .calculator
            case .scratchpad: return .scratchpad
            }
        }

        static func from(_ id: SFQuickToolID) -> Action {
            switch id {
            case .image: return .image
            case .formula: return .formula
            case .graph: return .graph
            case .geogebra: return .geogebra
            case .video: return .video
            case .ocrFormula: return .ocrFormula
            case .ocrText: return .ocrText
            case .ai: return .ai
            case .calculator: return .calculator
            case .scratchpad: return .scratchpad
            }
        }
    }

    enum BrushIntent: Equatable {
        case toggleWritingAndEraser
        case selectTool(SFToolType, nibStyle: SFPenNibStyle?)
        case cycleColor
        case selectColor(UInt32)
        case toggleEraserMode
        case selectEraserMode(UInt8)
        case cycleWidthStep
        case selectWidth(Float)
        case openPaletteEditor
        case clearCurrentPage
    }

    private enum TempArcKind {
        case tools
        case colors
        case eraserModes
        case widths
    }

    private struct TempCandidate {
        let center: CGPoint
        let view: UIView
        let intent: BrushIntent
        let accessibilityLabel: String
    }

    var onAction: ((Action) -> Void)?
    var onToolAction: ((SFQuickToolID) -> Void)?
    var onBrushIntent: ((BrushIntent) -> Void)?
    var onOpenSettings: (() -> Void)?
    var onOpenPalette: (() -> Void)?
    var onCollapseRequested: (() -> Void)?

    private var widthConstraint: NSLayoutConstraint!
    private var heightConstraint: NSLayoutConstraint!
    private var wheelGlass: SFGlassMaterialView!
    private let discContainer = UIView()
    private let discContent = UIView()
    private var maxAvailableScale: CGFloat = 1.30
    private(set) var preferredScalePercent: Int = SFQuickToolsPreferences.wheelScalePercent()
    var effectiveScale: CGFloat {
        min(CGFloat(preferredScalePercent) / 100.0, max(0.5, maxAvailableScale))
    }
    var effectiveRadius: CGFloat {
        activeRadius * effectiveScale
    }
    var glassShapeForTesting: SFDesignTokens.GlassShape? { wheelGlass.shape }
    private let discBg = QuickHalfDiscCanvasView()
    private let pinBtn = UIButton(type: .system)
    private let settingsBtn = UIButton(type: .system)
    private let earBtn = UIButton(type: .system)
    private let earCapsule = UIView()
    private let earChevron = UIImageView()
    private var earTrailingConstraint: NSLayoutConstraint!
    private var earWidthConstraint: NSLayoutConstraint!
    private var earHeightConstraint: NSLayoutConstraint!
    private var earCenterYConstraint: NSLayoutConstraint!
    private var earCapsuleTrailingConstraint: NSLayoutConstraint!
    private var earCapsuleWidthConstraint: NSLayoutConstraint!
    private var earCapsuleHeightConstraint: NSLayoutConstraint!
    private var lastRenderedScale: CGFloat = 0
    private var lastRenderedDisplayScale: CGFloat = 0
    private(set) var isCollapsingAnimation = false

    private var slotButtons: [UIButton] = []
    private var outerSlotCenters: [CGPoint] = []
    private var outerSlotTools: [SFQuickToolID] = []

    // Single-ring mid-ring 3 fixed brush buttons (V9 §12)
    private var midButtons: [UIButton] = []
    private var midCenters: [CGPoint] = []
    private var tempOverlay = UIView()
    private var tempCandidates: [TempCandidate] = []
    private var activeTempSourceIndex: Int?
    private var activeTempKind: TempArcKind?
    private var hoveredTempIndex: Int?
    private var lastHoverCenter: CGPoint?
    private var pendingMidTapWork: DispatchWorkItem?
    private var midTapWaitingDouble = false
    private let selectionHaptic = UISelectionFeedbackGenerator()
    private let impactHaptic = UIImpactFeedbackGenerator(style: .light)

    private(set) var isExpanded = false
    private(set) var showLabels = SFQuickToolsPreferences.showLabels()
    private(set) var isPinned = SFQuickToolsPreferences.isPinned()
    private(set) var showOuterTools = SFQuickToolsPreferences.showOuterTools()
    private(set) var showSeparatorArc = SFQuickToolsPreferences.showSeparatorArc()
    private var currentBrush = SFBrushState()
    private var lastWritingTool: SFToolType = .pen
    private var lastWritingNib: SFPenNibStyle = .fountain
    private var expandedKinds = Set<SFFloatingWindowKind>()
    private var collapsedKinds = Set<SFFloatingWindowKind>()
    private var activeOCRMode: String?

    private var activeRadius: CGFloat {
        showOuterTools ? SFQuickWheelGeometry.dualRadius : SFQuickWheelGeometry.singleRadius
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        isExpanded = isPinned

        discContainer.translatesAutoresizingMaskIntoConstraints = false
        discContainer.backgroundColor = .clear
        discContainer.clipsToBounds = false
        let initialR = effectiveRadius
        wheelGlass = installWheelGlass(in: discContainer, radius: initialR, quarter: false)

        discContent.backgroundColor = .clear
        discContent.transform = .identity
        discContent.frame = CGRect(x: 0, y: 0, width: initialR, height: initialR * 2)
        wheelGlass.contentView.addSubview(discContent)

        discBg.translatesAutoresizingMaskIntoConstraints = false
        discBg.isUserInteractionEnabled = false
        discContent.addSubview(discBg)

        tempOverlay.translatesAutoresizingMaskIntoConstraints = false
        tempOverlay.backgroundColor = .clear
        tempOverlay.isHidden = true
        tempOverlay.alpha = 0
        discContent.addSubview(tempOverlay)

        // Pin & Settings rim controls (30pt subtle label 0.06 circles, no white sticker, no second glass)
        pinBtn.bounds = CGRect(x: 0, y: 0, width: 30, height: 30)
        pinBtn.layer.cornerRadius = 15
        pinBtn.accessibilityLabel = "固定快捷转盘"
        pinBtn.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.isPinned.toggle()
            SFQuickToolsPreferences.setPinned(self.isPinned)
            self.refreshPin()
            if !self.isPinned && self.isExpanded {
                self.setExpanded(false, animated: true) { [weak self] in
                    self?.onCollapseRequested?()
                }
            }
        }, for: .touchUpInside)
        discContent.addSubview(pinBtn)

        settingsBtn.bounds = CGRect(x: 0, y: 0, width: 30, height: 30)
        settingsBtn.layer.cornerRadius = 15
        settingsBtn.setImage(UIImage(systemName: "gearshape.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .medium)), for: .normal)
        settingsBtn.tintColor = .secondaryLabel
        settingsBtn.accessibilityLabel = "快捷转盘设置"
        settingsBtn.showsMenuAsPrimaryAction = true
        settingsBtn.menu = makeSettingsMenu()
        discContent.addSubview(settingsBtn)

        // Expanded earBtn: visual 20×40pt capsule, label 0.06, NO own glass (V9 §4)
        earBtn.translatesAutoresizingMaskIntoConstraints = false
        earBtn.backgroundColor = .clear
        earBtn.accessibilityLabel = "收起快捷转盘"
        earCapsule.translatesAutoresizingMaskIntoConstraints = false
        earCapsule.isUserInteractionEnabled = false
        earCapsule.layer.cornerRadius = 10
        earCapsule.layer.cornerCurve = .continuous
        earChevron.translatesAutoresizingMaskIntoConstraints = false
        earChevron.image = UIImage(systemName: "chevron.right", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .bold))
        earChevron.tintColor = .secondaryLabel
        earChevron.contentMode = .scaleAspectFit
        earCapsule.addSubview(earChevron)
        earBtn.addSubview(earCapsule)
        earBtn.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            // Manual collapse MUST NOT clear `isPinned` (V9 §1.3 & §4)!
            self.cancelMidRingSlide()
            self.setExpanded(false, animated: true) { [weak self] in
                self?.onCollapseRequested?()
            }
        }, for: .touchUpInside)

        let swipeRight = UISwipeGestureRecognizer(target: self, action: #selector(handleSwipeRightCollapse(_:)))
        swipeRight.direction = .right
        swipeRight.allowedTouchTypes = [
            NSNumber(value: UITouch.TouchType.direct.rawValue),
            NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)
        ]
        swipeRight.delegate = self
        addGestureRecognizer(swipeRight)

        // Build 3 fixed single-ring mid-ring brush buttons (hidden in dual mode)
        for i in 0..<3 {
            let b = UIButton(type: .system)
            b.bounds = CGRect(x: 0, y: 0, width: SFQuickWheelGeometry.midRingDiameter, height: SFQuickWheelGeometry.midRingDiameter)
            b.layer.cornerRadius = SFQuickWheelGeometry.midRingDiameter * 0.5
            b.layer.borderWidth = 1.0
            b.backgroundColor = .clear
            b.tag = 900 + i
            b.addAction(UIAction { [weak self] _ in
                self?.handleMidButtonTap(index: i)
            }, for: .touchUpInside)
            discContent.addSubview(b)
            midButtons.append(b)
        }

        // Stable host long-press gesture for 0.25s hold-slide (finger only, cancels if >10pt moved early)
        let midHold = UILongPressGestureRecognizer(target: self, action: #selector(handleMidRingLongPress(_:)))
        midHold.minimumPressDuration = 0.25
        midHold.allowableMovement = 10
        midHold.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        midHold.cancelsTouchesInView = true
        midHold.delegate = self
        discContent.addGestureRecognizer(midHold)

        addSubview(discContainer)
        discContent.addSubview(earBtn)

        widthConstraint = widthAnchor.constraint(equalToConstant: effectiveRadius)
        heightConstraint = heightAnchor.constraint(equalToConstant: effectiveRadius * 2)
        earTrailingConstraint = earBtn.trailingAnchor.constraint(equalTo: discContent.trailingAnchor)
        earWidthConstraint = earBtn.widthAnchor.constraint(equalToConstant: 44)
        earHeightConstraint = earBtn.heightAnchor.constraint(equalToConstant: 48)
        earCenterYConstraint = earBtn.centerYAnchor.constraint(equalTo: discContent.centerYAnchor)
        earCapsuleTrailingConstraint = earCapsule.trailingAnchor.constraint(equalTo: earBtn.trailingAnchor, constant: -4)
        earCapsuleWidthConstraint = earCapsule.widthAnchor.constraint(equalToConstant: 20)
        earCapsuleHeightConstraint = earCapsule.heightAnchor.constraint(equalToConstant: 40)

        NSLayoutConstraint.activate([
            widthConstraint,
            heightConstraint,

            discContainer.topAnchor.constraint(equalTo: topAnchor),
            discContainer.bottomAnchor.constraint(equalTo: bottomAnchor),
            discContainer.leadingAnchor.constraint(equalTo: leadingAnchor),
            discContainer.trailingAnchor.constraint(equalTo: trailingAnchor),

            discBg.topAnchor.constraint(equalTo: discContent.topAnchor),
            discBg.bottomAnchor.constraint(equalTo: discContent.bottomAnchor),
            discBg.leadingAnchor.constraint(equalTo: discContent.leadingAnchor),
            discBg.trailingAnchor.constraint(equalTo: discContent.trailingAnchor),

            tempOverlay.topAnchor.constraint(equalTo: discContent.topAnchor),
            tempOverlay.bottomAnchor.constraint(equalTo: discContent.bottomAnchor),
            tempOverlay.leadingAnchor.constraint(equalTo: discContent.leadingAnchor),
            tempOverlay.trailingAnchor.constraint(equalTo: discContent.trailingAnchor),

            earTrailingConstraint,
            earCenterYConstraint,
            earWidthConstraint,
            earHeightConstraint,

            earCapsuleTrailingConstraint,
            earCapsule.centerYAnchor.constraint(equalTo: earBtn.centerYAnchor),
            earCapsuleWidthConstraint,
            earCapsuleHeightConstraint,

            earChevron.centerXAnchor.constraint(equalTo: earCapsule.centerXAnchor),
            earChevron.centerYAnchor.constraint(equalTo: earCapsule.centerYAnchor)
        ])

        refreshControlSurfaces()
        refreshPin()
        rebuildSlots()
        updateBrushVisuals()
        setExpanded(isExpanded)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let baseR = activeRadius
        let scale = effectiveScale
        let effR = baseR * scale
        let px = sfPixelScale(for: self)
        if abs(widthConstraint.constant - effR) > 0.01 { widthConstraint.constant = effR }
        if abs(heightConstraint.constant - effR * 2) > 0.01 { heightConstraint.constant = effR * 2 }
        wheelGlass.frame = CGRect(x: 0, y: 0, width: effR * 2, height: effR * 2)
        wheelGlass.updateShape(.capsule)
        discContent.transform = .identity
        discContent.frame = CGRect(x: 0, y: 0, width: effR, height: effR * 2)
        if abs(scale - lastRenderedScale) > 0.001 || abs(px - lastRenderedDisplayScale) > 0.001 {
            lastRenderedScale = scale
            lastRenderedDisplayScale = px
            discBg.contentScaleFactor = px
            updateEarMetrics()
            refreshPin()
            refreshControlSurfaces()
            rebuildSlots()
            updateBrushVisuals()
        }
    }

    /// Updates preferred scale (80–130%) and optional available-space cap (V10 §15.4).
    func updateScale(preferredPercent: Int? = nil, maxAvailableSize: CGSize? = nil) {
        let nextPref = preferredPercent.map(SFQuickToolsPreferences.sanitizeScalePercent)
            ?? SFQuickToolsPreferences.wheelScalePercent()
        let nextCap: CGFloat
        if let maxAvailableSize, maxAvailableSize.width > 0, maxAvailableSize.height > 0 {
            let baseR = activeRadius
            let cap = min(maxAvailableSize.width / baseR, maxAvailableSize.height / (baseR * 2))
            nextCap = cap.isFinite ? max(0.5, cap) : 1.30
        } else {
            nextCap = maxAvailableScale
        }
        guard nextPref != preferredScalePercent || abs(nextCap - maxAvailableScale) > 0.001 else { return }
        let prevR = effectiveRadius
        cancelMidRingSlide()
        preferredScalePercent = nextPref
        maxAvailableScale = nextCap
        let scale = effectiveScale
        let effR = activeRadius * scale
        guard abs(effR - prevR) > 0.01 || abs(widthConstraint.constant - effR) > 0.01 || abs(heightConstraint.constant - effR * 2) > 0.01 else {
            return
        }
        widthConstraint.constant = effR
        heightConstraint.constant = effR * 2
        wheelGlass.frame = CGRect(x: 0, y: 0, width: effR * 2, height: effR * 2)
        wheelGlass.updateShape(.capsule)
        discContent.transform = .identity
        discContent.frame = CGRect(x: 0, y: 0, width: effR, height: effR * 2)
        let px = sfPixelScale(for: self)
        lastRenderedScale = scale
        lastRenderedDisplayScale = px
        discBg.contentScaleFactor = px
        updateEarMetrics()
        refreshPin()
        refreshControlSurfaces()
        rebuildSlots()
        updateBrushVisuals()
        setNeedsLayout()
        superview?.setNeedsLayout()
    }

    private func unscaledPoint(fromDiscPoint pt: CGPoint) -> CGPoint {
        let inv = 1.0 / max(0.001, effectiveScale)
        return CGPoint(x: pt.x * inv, y: pt.y * inv)
    }

    private func updateEarMetrics() {
        let scale = effectiveScale
        earWidthConstraint.constant = 44 * scale
        earHeightConstraint.constant = 48 * scale
        earCapsuleWidthConstraint.constant = 20 * scale
        earCapsuleHeightConstraint.constant = 40 * scale
        earCapsuleTrailingConstraint.constant = (showOuterTools ? -4 : -9) * scale
        earCapsule.layer.cornerRadius = 10 * scale
        earChevron.image = UIImage(systemName: "chevron.right", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13 * scale, weight: .bold))
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        discBg.contentScaleFactor = sfPixelScale(for: self)
        refreshControlSurfaces()
        refreshPin()
        updateBrushVisuals()
        discBg.setNeedsDisplay()
    }

    // Strict half-disc & deterministic hit-testing (V9 §4 & §12.1 + V10 §15.4).
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden, alpha > 0.01 else { return nil }
        if !isExpanded {
            return nil // Collapsed state uses shared SFQuickToolsCollapsedTabView in workspace!
        }
        let discPoint = convert(point, to: discContent)
        let basePoint = unscaledPoint(fromDiscPoint: discPoint)
        let r = activeRadius
        guard SFQuickWheelGeometry.isInsideHalfDisc(basePoint, radius: r) else { return nil }

        if !showOuterTools {
            let midEnabled = midButtonEnabledStates()
            guard let target = SFQuickWheelGeometry.singleRingHitTarget(
                at: basePoint,
                outerCenters: outerSlotCenters,
                showingTempCandidates: activeTempKind != nil,
                tempCenters: tempCandidates.map(\.center),
                midEnabled: midEnabled
            ) else {
                return nil
            }
            switch target {
            case .outerTool(let i):
                return slotButtons.indices.contains(i) ? slotButtons[i] : nil
            case .tempCandidate:
                return discContent
            case .midBrush(let i):
                return midButtons.indices.contains(i) ? midButtons[i] : nil
            case .pin:
                return pinBtn
            case .ear:
                return earBtn
            case .settings:
                return settingsBtn
            }
        }

        // Dual-ring mode
        let earLocal = convert(point, to: earBtn)
        if earBtn.bounds.contains(earLocal) { return earBtn }
        let rimHit = 22 * effectiveScale
        func dist(_ view: UIView) -> CGFloat { hypot(discPoint.x - view.center.x, discPoint.y - view.center.y) }
        if let closestRim = [pinBtn, settingsBtn].min(by: { dist($0) < dist($1) }), dist(closestRim) <= rimHit {
            return closestRim
        }
        return super.hitTest(point, with: event)
    }

    func reloadPreferences(animated: Bool = true) {
        let prevOuter = showOuterTools
        let prevScale = preferredScalePercent
        isPinned = SFQuickToolsPreferences.isPinned()
        showLabels = SFQuickToolsPreferences.showLabels()
        showOuterTools = SFQuickToolsPreferences.showOuterTools()
        showSeparatorArc = SFQuickToolsPreferences.showSeparatorArc()
        preferredScalePercent = SFQuickToolsPreferences.wheelScalePercent()
        settingsBtn.menu = makeSettingsMenu()

        if prevOuter != showOuterTools || prevScale != preferredScalePercent {
            cancelMidRingSlide()
            let nextBaseR = activeRadius
            let nextEffR = nextBaseR * effectiveScale
            let applyResize = {
                self.widthConstraint.constant = nextEffR
                self.heightConstraint.constant = nextEffR * 2
                self.wheelGlass.frame = CGRect(x: 0, y: 0, width: nextEffR * 2, height: nextEffR * 2)
                self.wheelGlass.updateShape(.capsule)
                self.discContent.transform = .identity
                self.discContent.frame = CGRect(x: 0, y: 0, width: nextEffR, height: nextEffR * 2)
                self.lastRenderedScale = self.effectiveScale
                self.lastRenderedDisplayScale = sfPixelScale(for: self)
                self.updateEarMetrics()
                self.superview?.layoutIfNeeded()
                self.rebuildSlots()
                self.updateBrushVisuals()
            }
            if animated && !UIAccessibility.isReduceMotionEnabled {
                UIView.animate(withDuration: 0.22, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState], animations: applyResize)
            } else {
                applyResize()
            }
        } else {
            rebuildSlots()
            updateBrushVisuals()
        }
        refreshPin()
        discBg.showsSeparatorArc = showOuterTools && showSeparatorArc
        discBg.setNeedsDisplay()
        superview?.setNeedsLayout()
    }

    func setExpanded(_ expanded: Bool, animated: Bool = true, completion: (() -> Void)? = nil) {
        if !expanded { cancelMidRingSlide() }
        isExpanded = expanded
        earBtn.accessibilityLabel = expanded ? "收起快捷转盘" : "展开快捷转盘"
        let useAnim = animated && !UIAccessibility.isReduceMotionEnabled && window != nil
        let slideTransform = CGAffineTransform(translationX: effectiveRadius * 0.9, y: 0).scaledBy(x: 0.9, y: 0.9)

        if !useAnim {
            isCollapsingAnimation = false
            discContainer.layer.removeAllAnimations()
            discContainer.transform = .identity
            discContainer.alpha = expanded ? 1 : 0
            discContainer.isHidden = !expanded
            earBtn.isHidden = !expanded
            superview?.setNeedsLayout()
            completion?()
            return
        }

        if expanded {
            isCollapsingAnimation = false
            isHidden = false
            discContainer.isHidden = false
            earBtn.isHidden = false
            discContainer.alpha = 0
            discContainer.transform = slideTransform
            superview?.setNeedsLayout()
            UIView.animate(
                withDuration: 0.28,
                delay: 0,
                usingSpringWithDamping: 0.84,
                initialSpringVelocity: 0.4,
                options: [.beginFromCurrentState, .allowUserInteraction]
            ) {
                self.discContainer.transform = .identity
                self.discContainer.alpha = 1
            } completion: { _ in
                completion?()
            }
        } else {
            isCollapsingAnimation = true
            UIView.animate(
                withDuration: 0.28,
                delay: 0,
                usingSpringWithDamping: 0.84,
                initialSpringVelocity: 0.4,
                options: [.beginFromCurrentState, .allowUserInteraction]
            ) {
                self.discContainer.transform = slideTransform
                self.discContainer.alpha = 0
            } completion: { _ in
                self.isCollapsingAnimation = false
                if !self.isExpanded {
                    self.discContainer.isHidden = true
                    self.earBtn.isHidden = true
                    self.discContainer.transform = .identity
                    self.discContainer.alpha = 1
                }
                self.superview?.setNeedsLayout()
                completion?()
            }
        }
    }

    func collapseIfUnpinned(animated: Bool = true) {
        guard !isPinned, isExpanded, !isCollapsingAnimation else { return }
        cancelMidRingSlide()
        setExpanded(false, animated: animated) { [weak self] in
            self?.onCollapseRequested?()
        }
    }

    @objc private func handleSwipeRightCollapse(_ gr: UISwipeGestureRecognizer) {
        guard gr.state == .ended, isExpanded, activeTempKind == nil else { return }
        cancelMidRingSlide()
        setExpanded(false, animated: true) { [weak self] in
            self?.onCollapseRequested?()
        }
    }

    func setPinned(_ pinned: Bool) {
        isPinned = pinned
        SFQuickToolsPreferences.setPinned(pinned)
        refreshPin()
        setExpanded(pinned)
    }

    func setShowLabels(_ show: Bool) {
        showLabels = show
        SFQuickToolsPreferences.setShowLabels(show)
        settingsBtn.menu = makeSettingsMenu()
        rebuildSlots()
    }

    func updateWindowStates(expanded: Set<SFFloatingWindowKind>, collapsed: Set<SFFloatingWindowKind>, activeOCRMode: String?) {
        self.expandedKinds = expanded
        self.collapsedKinds = collapsed
        self.activeOCRMode = activeOCRMode
        refreshSlotHighlights()
    }

    /// Updates mid-ring appearance ONLY — never fires callbacks or commits brush changes (V9 §12.4).
    func syncBrush(_ newBrush: SFBrushState) {
        let prevTool = currentBrush.tool
        currentBrush = newBrush
        if [.pen, .pencil, .highlighter].contains(newBrush.tool) {
            lastWritingTool = newBrush.tool
            if newBrush.tool == .pen {
                lastWritingNib = newBrush.nibStyle
            }
        }
        if activeTempKind != nil && prevTool != newBrush.tool {
            cancelMidRingSlide()
        }
        updateBrushVisuals()
    }

    func cancelMidRingSlide() {
        pendingMidTapWork?.cancel()
        pendingMidTapWork = nil
        midTapWaitingDouble = false
        guard activeTempKind != nil else { return }
        activeTempKind = nil
        activeTempSourceIndex = nil
        hoveredTempIndex = nil
        lastHoverCenter = nil
        tempCandidates.removeAll()
        tempOverlay.subviews.forEach { $0.removeFromSuperview() }

        let restore = {
            self.tempOverlay.alpha = 0
            self.tempOverlay.isHidden = true
            self.slotButtons.forEach {
                $0.alpha = 1
                $0.isUserInteractionEnabled = true
                $0.accessibilityElementsHidden = false
            }
            self.pinBtn.isUserInteractionEnabled = true
            self.earBtn.isUserInteractionEnabled = true
            self.settingsBtn.isUserInteractionEnabled = true
            self.updateBrushVisuals()
        }
        if UIAccessibility.isReduceMotionEnabled {
            restore()
        } else {
            UIView.animate(withDuration: 0.12, delay: 0, options: [.beginFromCurrentState], animations: restore)
        }
    }

    private func refreshControlSurfaces() {
        let scale = effectiveScale
        let fill = UIColor.label.resolvedColor(with: traitCollection).withAlphaComponent(0.06)
        earCapsule.backgroundColor = fill
        earChevron.tintColor = .secondaryLabel
        settingsBtn.setImage(UIImage(systemName: "gearshape.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13 * scale, weight: .medium)), for: .normal)
        settingsBtn.backgroundColor = fill
        settingsBtn.tintColor = .secondaryLabel
    }

    private func refreshPin() {
        let scale = effectiveScale
        pinBtn.setImage(UIImage(systemName: isPinned ? "pin.fill" : "pin", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12 * scale, weight: .semibold)), for: .normal)
        pinBtn.accessibilityValue = isPinned ? "已固定" : "未固定"
        if isPinned {
            pinBtn.backgroundColor = SFDesignTokens.brandAccent.withAlphaComponent(0.14)
            pinBtn.tintColor = SFDesignTokens.brandAccent
        } else {
            pinBtn.backgroundColor = UIColor.label.resolvedColor(with: traitCollection).withAlphaComponent(0.06)
            pinBtn.tintColor = .secondaryLabel
        }
    }

    private func makeSettingsMenu() -> UIMenu {
        UIMenu(title: "快捷转盘", children: [
            UIAction(title: showLabels ? "隐藏文字标签" : "显示文字标签", image: UIImage(systemName: "tag")) { [weak self] _ in
                guard let self else { return }
                SFQuickToolsPreferences.setShowLabels(!self.showLabels)
            },
            UIAction(title: showOuterTools ? "切换为单圈模式" : "显示外圈工具", image: UIImage(systemName: "circle")) { [weak self] _ in
                guard let self else { return }
                SFQuickToolsPreferences.setShowOuterTools(!self.showOuterTools)
            },
            UIAction(title: "切换为双列条形", image: UIImage(systemName: "square.grid.2x2")) { _ in
                SFQuickToolsPreferences.setLayout(.bar)
            },
            UIAction(title: "画笔色板…", image: UIImage(systemName: "eyedropper")) { [weak self] _ in
                self?.onOpenPalette?()
            },
            UIAction(title: "快捷工具设置…", image: UIImage(systemName: "gearshape.fill")) { [weak self] _ in
                self?.onOpenSettings?()
            }
        ])
    }

    private func rebuildSlots() {
        slotButtons.forEach { $0.removeFromSuperview() }
        slotButtons.removeAll()
        outerSlotCenters.removeAll()
        outerSlotTools.removeAll()

        let r = activeRadius
        let scale = effectiveScale
        let effR = r * scale
        let px = sfPixelScale(for: self)
        if abs(widthConstraint.constant - effR) > 0.01 { widthConstraint.constant = effR }
        if abs(heightConstraint.constant - effR * 2) > 0.01 { heightConstraint.constant = effR * 2 }
        discBg.contentScaleFactor = px
        discBg.showsSeparatorArc = showOuterTools && showSeparatorArc
        discBg.setNeedsDisplay()
        updateEarMetrics()

        let ctrlD = 30 * scale
        let ctrlSize = CGSize(width: ctrlD, height: ctrlD)
        pinBtn.layer.cornerRadius = ctrlD * 0.5
        settingsBtn.layer.cornerRadius = ctrlD * 0.5

        if showOuterTools {
            midButtons.forEach { $0.isHidden = true }
            let slots = SFQuickToolsPreferences.dualSlots()
            for (i, optTool) in slots.enumerated() {
                guard let tool = optTool else { continue }
                let unscaledPt = SFQuickWheelGeometry.dualPoint(index: i, radius: r)
                let scaledPt = SFQuickWheelGeometry.dualPoint(index: i, radius: effR)
                let btn = makeToolButton(tool: tool, center: scaledPt, scale: scale, pixelScale: px)
                discContent.addSubview(btn)
                slotButtons.append(btn)
                outerSlotCenters.append(unscaledPt)
                outerSlotTools.append(tool)
            }
            pinBtn.frame = sfSnappedFrame(center: SFQuickWheelGeometry.dualPoint(index: 9, radius: effR), size: ctrlSize, scale: px)
            settingsBtn.frame = sfSnappedFrame(center: SFQuickWheelGeometry.dualPoint(index: 10, radius: effR), size: ctrlSize, scale: px)
            earCenterYConstraint.constant = 0
        } else {
            let activeTools = SFQuickToolsPreferences.singleSlots().compactMap { $0 }
            let angles = SFQuickWheelGeometry.singleOuterAngles(count: activeTools.count)
            for (i, tool) in activeTools.enumerated() {
                let unscaledPt = SFQuickWheelGeometry.singlePoint(radius: r, track: SFQuickWheelGeometry.singleOuterTrack, angleDeg: angles[i])
                let scaledPt = SFQuickWheelGeometry.singlePoint(radius: effR, track: SFQuickWheelGeometry.singleOuterTrack * scale, angleDeg: angles[i])
                let btn = makeToolButton(tool: tool, center: scaledPt, scale: scale, pixelScale: px)
                discContent.addSubview(btn)
                slotButtons.append(btn)
                outerSlotCenters.append(unscaledPt)
                outerSlotTools.append(tool)
            }
            let pinCenter = CGPoint(x: SFQuickWheelGeometry.singleControlVisualCenterX * scale, y: SFQuickWheelGeometry.singlePinCenterY * scale)
            let setCenter = CGPoint(x: SFQuickWheelGeometry.singleControlVisualCenterX * scale, y: SFQuickWheelGeometry.singleSettingsCenterY * scale)
            pinBtn.frame = sfSnappedFrame(center: pinCenter, size: ctrlSize, scale: px)
            settingsBtn.frame = sfSnappedFrame(center: setCenter, size: ctrlSize, scale: px)
            earCenterYConstraint.constant = 0

            let midD = SFQuickWheelGeometry.midRingDiameter * scale
            let midSize = CGSize(width: midD, height: midD)
            midCenters = SFQuickWheelGeometry.midRingAnglesDeg.map {
                SFQuickWheelGeometry.singlePoint(radius: r, track: SFQuickWheelGeometry.midRingTrack, angleDeg: $0)
            }
            for (i, b) in midButtons.enumerated() {
                b.isHidden = false
                let scaledPt = CGPoint(x: midCenters[i].x * scale, y: midCenters[i].y * scale)
                b.frame = sfSnappedFrame(center: scaledPt, size: midSize, scale: px)
                b.layer.cornerRadius = midD * 0.5
            }
        }
        refreshSlotHighlights()
    }

    private func makeToolButton(tool: SFQuickToolID, center: CGPoint, scale: CGFloat, pixelScale px: CGFloat) -> UIButton {
        let b = UIButton(type: .system)
        var config = UIButton.Configuration.plain()
        config.image = UIImage(systemName: tool.sfSymbolName, withConfiguration: UIImage.SymbolConfiguration(pointSize: 17 * scale, weight: .medium))
        if showLabels {
            config.title = tool.displayName
            config.imagePlacement = .top
            config.imagePadding = 4 * scale
            config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var out = incoming
                out.font = .systemFont(ofSize: 11 * scale, weight: .medium)
                return out
            }
        }
        config.baseForegroundColor = tool.defaultTint
        let inset = 2 * scale
        config.contentInsets = NSDirectionalEdgeInsets(top: inset, leading: inset, bottom: inset, trailing: inset)
        b.configuration = config
        b.accessibilityLabel = tool.displayName
        let btnSize = 48 * scale
        b.frame = sfSnappedFrame(center: center, size: CGSize(width: btnSize, height: btnSize), scale: px)
        b.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.onToolAction?(tool)
            self.onAction?(Action.from(tool))
            if !self.isPinned {
                self.setExpanded(false, animated: true) { [weak self] in
                    self?.onCollapseRequested?()
                }
            }
        }, for: .touchUpInside)
        return b
    }

    private func refreshSlotHighlights() {
        for (i, b) in slotButtons.enumerated() where outerSlotTools.indices.contains(i) {
            let tool = outerSlotTools[i]
            let isExpandedWin: Bool
            let isCollapsedWin: Bool
            if tool == .ocrFormula {
                isExpandedWin = expandedKinds.contains(.ocrResult) && activeOCRMode == "formula"
                isCollapsedWin = collapsedKinds.contains(.ocrResult) && activeOCRMode == "formula"
            } else if tool == .ocrText {
                isExpandedWin = expandedKinds.contains(.ocrResult) && activeOCRMode == "text"
                isCollapsedWin = collapsedKinds.contains(.ocrResult) && activeOCRMode == "text"
            } else if let kind = tool.windowKind {
                isExpandedWin = expandedKinds.contains(kind)
                isCollapsedWin = collapsedKinds.contains(kind)
            } else {
                isExpandedWin = false
                isCollapsedWin = false
            }
            if var cfg = b.configuration {
                cfg.baseForegroundColor = (isExpandedWin || isCollapsedWin) ? SFDesignTokens.brandAccent : tool.defaultTint
                b.configuration = cfg
            }
            b.accessibilityValue = isExpandedWin ? "已展开" : (isCollapsedWin ? "已收起" : "未打开")
        }
    }

    // MARK: - Mid-Ring 3 Fixed Brush Controls (V9 §12)

    private func midButtonEnabledStates() -> [Bool] {
        let isWriting = [.pen, .pencil, .highlighter].contains(currentBrush.tool)
        let isEraser = currentBrush.tool == .eraser
        let isPrecision = isEraser && currentBrush.eraserMode == SFEraserMode.precision.rawValue
        let topEnabled = true
        let midEnabled = isWriting || isEraser
        let bottomEnabled = isWriting || isPrecision
        return [topEnabled, midEnabled, bottomEnabled]
    }

    private func updateBrushVisuals() {
        guard !showOuterTools, midButtons.count == 3 else { return }
        let enabled = midButtonEnabledStates()
        let isWriting = [.pen, .pencil, .highlighter].contains(currentBrush.tool)
        let isEraser = currentBrush.tool == .eraser
        let isStrokeEraser = isEraser && currentBrush.eraserMode == SFEraserMode.stroke.rawValue
        let sepColor = UIColor.separator.resolvedColor(with: traitCollection)

        let scale = effectiveScale
        let px = sfPixelScale(for: self)
        let midD = SFQuickWheelGeometry.midRingDiameter * scale

        // Button 0: Pen nib / eraser icon
        let topBtn = midButtons[0]
        topBtn.subviews.filter { $0.tag == 777 }.forEach { $0.removeFromSuperview() }
        let topActive = activeTempSourceIndex == 0
        topBtn.setImage(UIImage(systemName: symbolForCurrentTool(), withConfiguration: UIImage.SymbolConfiguration(pointSize: 15 * scale, weight: .semibold)), for: .normal)
        topBtn.setTitle(nil, for: .normal)
        topBtn.tintColor = (topActive || isEraser) ? SFDesignTokens.brandAccent : .label
        topBtn.layer.borderColor = (topActive ? SFDesignTokens.brandAccent : sepColor).cgColor
        topBtn.alpha = 1.0
        topBtn.accessibilityLabel = "笔尖与橡皮"
        topBtn.accessibilityValue = nameForCurrentTool()
        let toolSpecs: [(String, SFToolType, SFPenNibStyle?)] = [
            ("钢笔", .pen, .fountain),
            ("圆珠笔", .pen, .ballpoint),
            ("平头书法", .pen, .calligraphy),
            ("铅笔", .pencil, nil),
            ("荧光笔", .highlighter, nil),
            ("橡皮", .eraser, nil)
        ]
        topBtn.accessibilityCustomActions = toolSpecs.map { item in
            UIAccessibilityCustomAction(name: item.0) { [weak self] _ in
                self?.onBrushIntent?(.selectTool(item.1, nibStyle: item.2))
                return true
            }
        }

        // Button 1: Color core (writing) OR 局部/整笔 (eraser)
        let midBtn = midButtons[1]
        midBtn.subviews.filter { $0.tag == 777 }.forEach { $0.removeFromSuperview() }
        midBtn.setImage(nil, for: .normal)
        midBtn.isEnabled = enabled[1]
        midBtn.alpha = enabled[1] ? 1.0 : 0.28
        if isEraser {
            midBtn.setTitle(isStrokeEraser ? "整" : "局", for: .normal)
            midBtn.titleLabel?.font = .systemFont(ofSize: 12 * scale, weight: .bold)
            midBtn.setTitleColor(SFDesignTokens.brandAccent, for: .normal)
            midBtn.layer.borderColor = SFDesignTokens.brandAccent.resolvedColor(with: traitCollection).cgColor
            midBtn.accessibilityLabel = "橡皮擦除方式"
            midBtn.accessibilityValue = isStrokeEraser ? "整笔擦除" : "局部擦除"
            midBtn.accessibilityCustomActions = [
                UIAccessibilityCustomAction(name: "局部擦除") { [weak self] _ in
                    self?.onBrushIntent?(.selectEraserMode(SFEraserMode.precision.rawValue))
                    return true
                },
                UIAccessibilityCustomAction(name: "整笔擦除") { [weak self] _ in
                    self?.onBrushIntent?(.selectEraserMode(SFEraserMode.stroke.rawValue))
                    return true
                },
                UIAccessibilityCustomAction(name: "清空本页") { [weak self] _ in
                    self?.onBrushIntent?(.clearCurrentPage)
                    return true
                }
            ]
        } else {
            midBtn.setTitle(nil, for: .normal)
            let inkColor = SFInkPaletteStore.color(from: currentBrush.colorARGB)
            let dotD = 18 * scale
            let dot = UIView(frame: sfSnappedFrame(center: CGPoint(x: midD * 0.5, y: midD * 0.5), size: CGSize(width: dotD, height: dotD), scale: px))
            dot.tag = 777
            dot.isUserInteractionEnabled = false
            dot.backgroundColor = inkColor
            dot.layer.cornerRadius = dotD * 0.5
            dot.layer.borderWidth = 0.5
            dot.layer.borderColor = UIColor.label.withAlphaComponent(0.18).cgColor
            midBtn.addSubview(dot)
            midBtn.layer.borderColor = (isWriting ? inkColor : sepColor).cgColor
            midBtn.accessibilityLabel = "画笔颜色"
            midBtn.accessibilityValue = isWriting ? SFInkPaletteStore.formatHex(currentBrush.colorARGB) : "当前工具不支持选色"
            let colors = SFInkPaletteStore.loadColors()
            var actions = colors.enumerated().map { idx, argb in
                UIAccessibilityCustomAction(name: "颜色 \(idx + 1) \(SFInkPaletteStore.formatHex(argb))") { [weak self] _ in
                    self?.onBrushIntent?(.selectColor(argb))
                    return true
                }
            }
            if isWriting {
                actions.append(UIAccessibilityCustomAction(name: "编辑画笔色板") { [weak self] _ in
                    self?.onBrushIntent?(.openPaletteEditor)
                    return true
                })
            }
            midBtn.accessibilityCustomActions = actions
        }

        // Button 2: Width / size dot (5 / 8 / 11 / 15 / 19 pt), disabled at 0.28 in stroke eraser
        let botBtn = midButtons[2]
        botBtn.subviews.filter { $0.tag == 777 }.forEach { $0.removeFromSuperview() }
        botBtn.setImage(nil, for: .normal)
        botBtn.setTitle(nil, for: .normal)
        botBtn.isEnabled = enabled[2]
        botBtn.alpha = enabled[2] ? 1.0 : 0.28
        let dotSizes: [CGFloat] = [5, 8, 11, 15, 19]
        let steps = SFBrushWidthScale.steps(for: isEraser ? .eraser : currentBrush.tool)
        let nearest = SFBrushWidthScale.nearestStepIndex(for: currentBrush.width, tool: isEraser ? .eraser : currentBrush.tool)
        let d = dotSizes[max(0, min(4, nearest))] * scale
        let dot = UIView(frame: sfSnappedFrame(center: CGPoint(x: midD * 0.5, y: midD * 0.5), size: CGSize(width: d, height: d), scale: px))
        dot.tag = 777
        dot.isUserInteractionEnabled = false
        dot.layer.cornerRadius = d * 0.5
        dot.backgroundColor = isEraser
            ? SFDesignTokens.brandAccent
            : (isWriting ? SFInkPaletteStore.color(from: currentBrush.colorARGB) : .secondaryLabel)
        dot.layer.borderWidth = 0.5
        dot.layer.borderColor = UIColor.label.withAlphaComponent(0.18).cgColor
        botBtn.addSubview(dot)
        botBtn.layer.borderColor = (activeTempSourceIndex == 2 ? SFDesignTokens.brandAccent : sepColor).cgColor
        botBtn.accessibilityLabel = isEraser ? "局部橡皮大小" : "画笔粗细"
        botBtn.accessibilityValue = isStrokeEraser ? "整笔模式不可调大小" : String(format: "%.1f px", currentBrush.width)
        botBtn.accessibilityCustomActions = enabled[2]
            ? steps.enumerated().map { idx, val in
                UIAccessibilityCustomAction(name: "第 \(idx + 1) 档（\(Int(val)) px）") { [weak self] _ in
                    self?.onBrushIntent?(.selectWidth(val))
                    return true
                }
            }
            : nil
    }

    private func handleMidButtonTap(index: Int) {
        let enabled = midButtonEnabledStates()
        guard enabled.indices.contains(index), enabled[index] else { return }
        switch index {
        case 0:
            onBrushIntent?(.toggleWritingAndEraser)
            collapseIfUnpinned(animated: true)
        case 1:
            if currentBrush.tool == .eraser {
                onBrushIntent?(.toggleEraserMode)
                collapseIfUnpinned(animated: true)
            } else {
                // Writing mode: wait briefly for double-tap failure before cycling color (V9 §12.2 & §13.1).
                if midTapWaitingDouble {
                    pendingMidTapWork?.cancel()
                    pendingMidTapWork = nil
                    midTapWaitingDouble = false
                    onBrushIntent?(.openPaletteEditor)
                } else {
                    midTapWaitingDouble = true
                    let work = DispatchWorkItem { [weak self] in
                        guard let self, self.midTapWaitingDouble else { return }
                        self.midTapWaitingDouble = false
                        self.pendingMidTapWork = nil
                        self.onBrushIntent?(.cycleColor)
                        self.collapseIfUnpinned(animated: true)
                    }
                    pendingMidTapWork = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.26, execute: work)
                }
            }
        case 2:
            onBrushIntent?(.cycleWidthStep)
            collapseIfUnpinned(animated: true)
        default:
            break
        }
    }

    @objc private func handleMidRingLongPress(_ gr: UILongPressGestureRecognizer) {
        guard !showOuterTools, isExpanded else { return }
        let pt = unscaledPoint(fromDiscPoint: gr.location(in: discContent))
        switch gr.state {
        case .began:
            let enabled = midButtonEnabledStates()
            guard let srcIdx = midCenters.indices.first(where: { enabled[$0] && hypot(pt.x - midCenters[$0].x, pt.y - midCenters[$0].y) <= SFQuickWheelGeometry.midRingHitRadius }) else {
                return
            }
            pendingMidTapWork?.cancel()
            pendingMidTapWork = nil
            midTapWaitingDouble = false
            impactHaptic.impactOccurred()
            selectionHaptic.prepare()
            presentTempCandidates(for: srcIdx)
            updateHoveredCandidate(at: pt)
        case .changed:
            guard activeTempKind != nil else { return }
            updateHoveredCandidate(at: pt)
        case .ended:
            guard activeTempKind != nil else { return }
            let target = candidateIndex(at: pt, hysteresis: 0)
            let chosenIntent = target.flatMap { tempCandidates.indices.contains($0) ? tempCandidates[$0].intent : nil }
            cancelMidRingSlide()
            if let chosenIntent {
                onBrushIntent?(chosenIntent)
                collapseIfUnpinned(animated: true)
            }
        default:
            cancelMidRingSlide()
        }
    }

    private func presentTempCandidates(for sourceIndex: Int) {
        activeTempSourceIndex = sourceIndex
        hoveredTempIndex = nil
        lastHoverCenter = nil
        tempCandidates.removeAll()
        tempOverlay.subviews.forEach { $0.removeFromSuperview() }

        let kind: TempArcKind
        switch sourceIndex {
        case 0: kind = .tools
        case 1: kind = currentBrush.tool == .eraser ? .eraserModes : .colors
        default: kind = .widths
        }
        activeTempKind = kind

        let scale = effectiveScale
        let px = sfPixelScale(for: self)
        let candD = 30 * scale
        let r = SFQuickWheelGeometry.singleRadius
        let track = SFQuickWheelGeometry.singleOuterTrack
        let sep = UIColor.separator.resolvedColor(with: traitCollection)

        switch kind {
        case .tools:
            let defs: [(String, String, BrushIntent)] = [
                ("钢笔", "pencil.tip", .selectTool(.pen, nibStyle: .fountain)),
                ("圆珠笔", "pencil.and.outline", .selectTool(.pen, nibStyle: .ballpoint)),
                ("平头书法", "scribble", .selectTool(.pen, nibStyle: .calligraphy)),
                ("铅笔", "pencil", .selectTool(.pencil, nibStyle: nil)),
                ("荧光笔", "highlighter", .selectTool(.highlighter, nibStyle: nil)),
                ("橡皮", "eraser", .selectTool(.eraser, nibStyle: nil))
            ]
            let angles = SFQuickWheelGeometry.singleTempAngles(count: defs.count)
            for (i, d) in defs.enumerated() {
                let c = SFQuickWheelGeometry.singlePoint(radius: r, track: track, angleDeg: angles[i])
                let v = makeCandidateCircle(center: CGPoint(x: c.x * scale, y: c.y * scale), diameter: candD, border: sep, pixelScale: px)
                let icon = UIImageView(image: UIImage(systemName: d.1, withConfiguration: UIImage.SymbolConfiguration(pointSize: 14 * scale, weight: .semibold)))
                icon.tintColor = .label
                let iconSide = 18 * scale
                icon.frame = sfSnappedFrame(center: CGPoint(x: candD * 0.5, y: candD * 0.5), size: CGSize(width: iconSide, height: iconSide), scale: px)
                icon.contentMode = .scaleAspectFit
                v.addSubview(icon)
                tempOverlay.addSubview(v)
                tempCandidates.append(TempCandidate(center: c, view: v, intent: d.2, accessibilityLabel: d.0))
            }
        case .colors:
            let colors = SFInkPaletteStore.loadColors()
            let angles = SFQuickWheelGeometry.singleTempAngles(count: colors.count)
            let dotD = 20 * scale
            for (i, argb) in colors.enumerated() {
                let c = SFQuickWheelGeometry.singlePoint(radius: r, track: track, angleDeg: angles[i])
                let ink = SFInkPaletteStore.color(from: argb)
                let isCurrent = argb == currentBrush.colorARGB
                let v = makeCandidateCircle(center: CGPoint(x: c.x * scale, y: c.y * scale), diameter: candD, border: isCurrent ? ink : sep, pixelScale: px)
                let dot = UIView(frame: sfSnappedFrame(center: CGPoint(x: candD * 0.5, y: candD * 0.5), size: CGSize(width: dotD, height: dotD), scale: px))
                dot.layer.cornerRadius = dotD * 0.5
                dot.backgroundColor = ink
                dot.layer.borderWidth = 0.5
                dot.layer.borderColor = UIColor.label.withAlphaComponent(0.18).cgColor
                v.addSubview(dot)
                tempOverlay.addSubview(v)
                tempCandidates.append(TempCandidate(center: c, view: v, intent: .selectColor(argb), accessibilityLabel: SFInkPaletteStore.formatHex(argb)))
            }
        case .eraserModes:
            let defs: [(String, BrushIntent, Bool)] = [
                ("局部", .selectEraserMode(SFEraserMode.precision.rawValue), currentBrush.eraserMode == SFEraserMode.precision.rawValue),
                ("整笔", .selectEraserMode(SFEraserMode.stroke.rawValue), currentBrush.eraserMode == SFEraserMode.stroke.rawValue),
                ("清空本页", .clearCurrentPage, false)
            ]
            let angles = SFQuickWheelGeometry.singleTempAngles(count: defs.count)
            for (i, d) in defs.enumerated() {
                let c = SFQuickWheelGeometry.singlePoint(radius: r, track: track, angleDeg: angles[i])
                let isClear = (d.1 == .clearCurrentPage)
                let borderColor: UIColor = isClear ? .systemRed.withAlphaComponent(0.65) : (d.2 ? SFDesignTokens.brandAccent : sep)
                let v = makeCandidateCircle(center: CGPoint(x: c.x * scale, y: c.y * scale), diameter: candD, border: borderColor, pixelScale: px)
                if isClear {
                    let iv = UIImageView(image: UIImage(systemName: "trash", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13 * scale, weight: .semibold)))
                    iv.tintColor = .systemRed
                    iv.contentMode = .scaleAspectFit
                    let sz = 18 * scale
                    iv.frame = sfSnappedFrame(center: CGPoint(x: candD * 0.5, y: candD * 0.5), size: CGSize(width: sz, height: sz), scale: px)
                    v.addSubview(iv)
                } else {
                    let lbl = UILabel(frame: v.bounds)
                    lbl.text = String(d.0.prefix(1))
                    lbl.font = .systemFont(ofSize: 12 * scale, weight: .bold)
                    lbl.textAlignment = .center
                    lbl.textColor = d.2 ? SFDesignTokens.brandAccent : .label
                    v.addSubview(lbl)
                }
                tempOverlay.addSubview(v)
                tempCandidates.append(TempCandidate(center: c, view: v, intent: d.1, accessibilityLabel: d.0))
            }
        case .widths:
            let isEraser = currentBrush.tool == .eraser
            let steps = SFBrushWidthScale.steps(for: isEraser ? .eraser : currentBrush.tool)
            let angles = SFQuickWheelGeometry.singleTempAngles(count: steps.count)
            let dotSizes: [CGFloat] = [5, 8, 11, 15, 19]
            for (i, val) in steps.enumerated() {
                let c = SFQuickWheelGeometry.singlePoint(radius: r, track: track, angleDeg: angles[i])
                let v = makeCandidateCircle(center: CGPoint(x: c.x * scale, y: c.y * scale), diameter: candD, border: sep, pixelScale: px)
                let d = dotSizes[max(0, min(4, i))] * scale
                let dot = UIView(frame: sfSnappedFrame(center: CGPoint(x: candD * 0.5, y: candD * 0.5), size: CGSize(width: d, height: d), scale: px))
                dot.layer.cornerRadius = d * 0.5
                dot.backgroundColor = isEraser ? SFDesignTokens.brandAccent : SFInkPaletteStore.color(from: currentBrush.colorARGB)
                v.addSubview(dot)
                tempOverlay.addSubview(v)
                tempCandidates.append(TempCandidate(center: c, view: v, intent: .selectWidth(val), accessibilityLabel: "粗细 \(Int(val)) px"))
            }
        }

        // Disable real outer tools and rim controls immediately before animating in.
        slotButtons.forEach {
            $0.isUserInteractionEnabled = false
            $0.accessibilityElementsHidden = true
        }
        pinBtn.isUserInteractionEnabled = false
        earBtn.isUserInteractionEnabled = false
        settingsBtn.isUserInteractionEnabled = false
        tempOverlay.isHidden = false
        updateBrushVisuals()

        let show = {
            self.slotButtons.forEach { $0.alpha = 0 }
            self.tempOverlay.alpha = 1
        }
        if UIAccessibility.isReduceMotionEnabled {
            show()
        } else {
            UIView.animate(withDuration: 0.12, delay: 0, options: [.beginFromCurrentState], animations: show)
        }
    }

    private func makeCandidateCircle(center: CGPoint, diameter: CGFloat, border: UIColor, pixelScale px: CGFloat) -> UIView {
        let v = UIView(frame: sfSnappedFrame(center: center, size: CGSize(width: diameter, height: diameter), scale: px))
        v.layer.cornerRadius = diameter * 0.5
        v.layer.borderWidth = 1.2
        v.layer.borderColor = border.cgColor
        v.backgroundColor = UIColor.secondarySystemBackground.resolvedColor(with: traitCollection).withAlphaComponent(0.75)
        v.isUserInteractionEnabled = false
        return v
    }

    private func candidateIndex(at point: CGPoint, hysteresis: CGFloat) -> Int? {
        if let cur = hoveredTempIndex, let curCenter = lastHoverCenter,
           hypot(point.x - curCenter.x, point.y - curCenter.y) <= SFQuickWheelGeometry.singleToolHitRadius + hysteresis {
            return cur
        }
        var best: (Int, CGFloat)?
        for (i, c) in tempCandidates.enumerated() {
            let d = hypot(point.x - c.center.x, point.y - c.center.y)
            if d <= SFQuickWheelGeometry.singleToolHitRadius, (best == nil || d < best!.1) {
                best = (i, d)
            }
        }
        return best?.0
    }

    private func updateHoveredCandidate(at point: CGPoint) {
        let next = candidateIndex(at: point, hysteresis: 3)
        guard next != hoveredTempIndex else { return }
        hoveredTempIndex = next
        lastHoverCenter = next.map { tempCandidates[$0].center }
        if next != nil {
            selectionHaptic.selectionChanged()
        }
        for (i, c) in tempCandidates.enumerated() {
            let active = (i == next)
            c.view.layer.borderWidth = active ? 2.2 : 1.2
            if c.intent == .clearCurrentPage {
                c.view.layer.borderColor = (active ? UIColor.systemRed : UIColor.systemRed.withAlphaComponent(0.55)).resolvedColor(with: traitCollection).cgColor
            } else {
                c.view.layer.borderColor = (active ? SFDesignTokens.brandAccent : UIColor.separator).resolvedColor(with: traitCollection).cgColor
            }
        }
    }

    private func symbolForCurrentTool() -> String {
        switch currentBrush.tool {
        case .eraser: return "eraser"
        case .pencil: return "pencil"
        case .highlighter: return "highlighter"
        case .pen:
            switch currentBrush.nibStyle {
            case .ballpoint: return "pencil.and.outline"
            case .calligraphy: return "scribble"
            default: return "pencil.tip"
            }
        default:
            return lastWritingTool.sfSymbolName
        }
    }

    private func nameForCurrentTool() -> String {
        switch currentBrush.tool {
        case .pen: return currentBrush.nibStyle.displayName
        default: return currentBrush.tool.displayName
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if gestureRecognizer is UISwipeGestureRecognizer {
            return isExpanded && activeTempKind == nil && touch.type != .pencil
        }
        guard !showOuterTools, isExpanded, touch.type == .direct else { return false }
        let pt = unscaledPoint(fromDiscPoint: touch.location(in: discContent))
        let enabled = midButtonEnabledStates()
        return midCenters.indices.contains(where: { enabled[$0] && hypot(pt.x - midCenters[$0].x, pt.y - midCenters[$0].y) <= SFQuickWheelGeometry.midRingHitRadius })
    }
}

/// Renders ONLY a single optional open semicircular separator arc at 0.60R (V9 §1.2 & §4).
/// No tinted outer fill, no grey box border, no inner solid disk, and never calls `close()`.
private final class QuickHalfDiscCanvasView: UIView {
    var showsSeparatorArc: Bool = true

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentScaleFactor = sfPixelScale(for: self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        contentScaleFactor = sfPixelScale(for: self)
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        contentScaleFactor = sfPixelScale(for: self)
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        guard showsSeparatorArc, let ctx = UIGraphicsGetCurrentContext() else { return }
        let r = rect.width
        let mid = CGPoint(x: rect.width, y: rect.midY)
        let innerR = r * 0.60
        ctx.setStrokeColor(UIColor.separator.resolvedColor(with: traitCollection).withAlphaComponent(0.32).cgColor)
        ctx.setLineWidth(0.5)
        ctx.addArc(center: mid, radius: innerR, startAngle: .pi * 0.5, endAngle: .pi * 1.5, clockwise: false)
        ctx.strokePath()
    }
}
