import UIKit
import SFModel
import SFUIKitDesign

extension Notification.Name {
    static let sfDockInkColorsVisibilityDidChange = Notification.Name("sf.dock.hideInkColors.didChange")
}

public enum SFDockEdge: Int {
    case bottom, top, left, right
}

/// Centralized preferences for the central floating tool dock (V11 §16.3 & V13 §18).
enum SFDockPreferences {
    static let edgeKey = "sf.dock.edge"
    static let hideInkColorsKey = "sf.dock.hideInkColors"
    static let lassoModeKey = "sf.tool.lassoMode"

    static func hideInkColors(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: hideInkColorsKey)
    }

    static func setHideInkColors(_ hide: Bool, defaults: UserDefaults = .standard) {
        defaults.set(hide, forKey: hideInkColorsKey)
        NotificationCenter.default.post(name: .sfDockInkColorsVisibilityDidChange, object: nil)
    }

    static func lassoMode(defaults: UserDefaults = .standard) -> UInt8 {
        defaults.integer(forKey: lassoModeKey) == 1 ? 1 : 0
    }

    static func setLassoMode(_ mode: UInt8, defaults: UserDefaults = .standard) {
        defaults.set(mode == 1 ? 1 : 0, forKey: lassoModeKey)
    }
}

/// Draggable pure-UIKit two-page floating tool dock (V11 §16 + V13 §18):
/// - Zero grip handle; 0.28s long-press on capsule border/whitespace/plain buttons/independent `+` drags the group.
/// - Single fixed page-navigation arrow inside main capsule (outside scroll region), flipping ends with page index.
/// - Independent 50×50pt circular glass `+` button 8pt outside main capsule (right when horizontal, bottom when vertical).
/// - Optional `hideInkColors` hides the 3 color dots & turns the post-redo divider into a 3pt ink color indicator.
public final class MovableToolDockView: UIView, UIGestureRecognizerDelegate {
    public enum DockAction {
        case undo, redo, paperSettings, insert, clearPage, dockSettings
    }

    public enum ToolPage: Int {
        case primary = 0
        case secondary = 1
    }

    // Public API kept compatible with WorkspaceViewController & WorkspaceAppearanceTests
    public let stack = UIStackView()
    public private(set) var edge: SFDockEdge = .top
    public private(set) var currentPage: ToolPage = .primary
    public private(set) var hideInkColors: Bool = SFDockPreferences.hideInkColors()
    public private(set) var openWindowCount: Int = 0

    public var onSelectTool: ((SFToolType) -> Void)?
    public var onBrushChanged: ((SFBrushState) -> Void)?
    public var onAction: ((DockAction) -> Void)?
    public var onLassoModeChanged: ((UInt8) -> Void)?
    public var windowManagerMenuProvider: (() -> UIMenu)? {
        didSet { refreshWindowManagerButton(openCount: openWindowCount) }
    }

    // Two-glass container (main capsule + independent 50pt circular insert button)
    private let glassHost: UIView
    private let glassContent: UIView
    private let mainGlass = SFGlassMaterialView(interactive: false, shape: .capsule)
    public var insertAnchorView: UIView { insertGlass }
    private func reveal(_ button: UIView?) {
        guard let button else { return }
        if page0Views.contains(button) { setToolPage(.primary, animated: false) }
        else if page1Views.contains(button) { setToolPage(.secondary, animated: false) }
        else { return }
        superview?.layoutIfNeeded()
        stack.layoutIfNeeded()
        scroll.scrollRectToVisible(button.convert(button.bounds, to: scroll), animated: false)
    }

    func revealUndo() { reveal(undoBtn) }
    func revealGuideTool(_ tool: SFToolType) { reveal(toolButtons[tool]) }
    public var undoAnchorView: UIView? { undoBtn.isDescendant(of: scroll) ? undoBtn : nil }
    public var toolsAnchorView: UIView { mainGlass }
    public func toolAnchorView(for tool: SFToolType) -> UIView? {
        guard let button = toolButtons[tool], button.isDescendant(of: scroll) else { return nil }
        return button
    }
    public var onOptionsBubblePresented: ((SFToolType, UIView) -> Void)?
    public var onDockMoved: (() -> Void)?

    private let insertGlass = SFGlassMaterialView(interactive: false, shape: .capsule)
    private let insertBtn = SFDesignTokens.floatingButton()
    private let pageNavBtn = SFDesignTokens.floatingButton()
    private let scroll = UIScrollView()

    // Reusable items shared across both pages (state persists across page flips)
    private var brush = SFBrushState()
    private var lastEffectiveInkARGB: UInt32 = 0xFF0F172A
    private var toolButtons: [SFToolType: UIButton] = [:]
    private var colorButtons: [UInt32: UIButton] = [:]
    private var colorButtonList: [UIButton] = []
    private var undoBtn: UIButton!
    private var redoBtn: UIButton!
    private var paperBtn: UIButton!
    private var geometryBtn: UIButton!
    private var lassoMode: UInt8 = SFDockPreferences.lassoMode()
    private let windowsBtn = SFDesignTokens.floatingButton()
    private let primaryDivider = UIView()
    private var primaryDivW: NSLayoutConstraint!
    private var primaryDivH: NSLayoutConstraint!
    private let secondaryDivider = UIView()
    private var secondaryDivW: NSLayoutConstraint!
    private var secondaryDivH: NSLayoutConstraint!

    private let dockSettingsBtn = SFDesignTokens.floatingButton()
    private var itemViews: [SFDockItemID: UIView] = [:]
    private var page0Views: [UIView] = []
    private var page1Views: [UIView] = []

    // Layout & gesture state
    private(set) var activePlacement: SFDockEdge = .top
    private var currentIsVertical = false
    private var lastFitArea: CGRect = .zero
    var guideDragging: Bool { isDragging }
    private var isDragging = false
    private var dragGrabOffset: CGPoint = .zero
    private var preDragCenter: CGPoint = .zero
    private var preDragScrollOffset: CGPoint = .zero
    private var suppressNextInsertTap = false
    private var swipeBeganAtStartEdge = false
    private var swipeBeganAtEndEdge = false
    private var swipeConsumed = false
    private var longPressRecognizer: UILongPressGestureRecognizer!
    private var pageSwipePan: UIPanGestureRecognizer!
    private let impactHaptic = UIImpactFeedbackGenerator(style: .light)
    private var inkColorsObserver: NSObjectProtocol?

    private weak var optionsBubble: ToolOptionsBubbleView?
    private weak var optionsController: UIViewController?
    private var optionsAnchorTool: SFToolType?

    private static let insertSize: CGFloat = 50
    private static let groupGap: CGFloat = 8
    private static let arrowExtent: CGFloat = 32
    private static let endPadding: CGFloat = 6

    public override init(frame: CGRect) {
        let pair = SFDesignTokens.makeGlassContainer(spacing: Self.groupGap)
        self.glassHost = pair.container
        self.glassContent = pair.contentView
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = true
        backgroundColor = .clear

        if let raw = UserDefaults.standard.object(forKey: SFDockPreferences.edgeKey) as? Int,
           let saved = SFDockEdge(rawValue: raw) {
            edge = saved
        } else {
            edge = .top
        }
        activePlacement = edge
        lastEffectiveInkARGB = brush.colorARGB

        glassHost.translatesAutoresizingMaskIntoConstraints = true
        glassHost.backgroundColor = .clear
        addSubview(glassHost)

        mainGlass.translatesAutoresizingMaskIntoConstraints = true
        mainGlass.accessibilityIdentifier = "dock.mainMaterial"
        glassContent.addSubview(mainGlass)

        insertGlass.translatesAutoresizingMaskIntoConstraints = true
        insertGlass.accessibilityIdentifier = "dock.insertMaterial"
        glassContent.addSubview(insertGlass)

        scroll.showsHorizontalScrollIndicator = true
        scroll.showsVerticalScrollIndicator = false
        scroll.contentInsetAdjustmentBehavior = .never
        mainGlass.contentView.addSubview(scroll)

        stack.alignment = .center
        stack.spacing = 2
        scroll.addSubview(stack)

        // Single fixed page navigation arrow (transparent, no pill/dot/divider, outside scrollView)
        pageNavBtn.tintColor = .secondaryLabel
        pageNavBtn.backgroundColor = .clear
        pageNavBtn.accessibilityIdentifier = "dock.pageArrow"
        pageNavBtn.addAction(UIAction { [weak self] _ in
            self?.toggleToolPage()
        }, for: .touchUpInside)
        mainGlass.contentView.addSubview(pageNavBtn)

        dockSettingsBtn.setImage(UIImage(systemName: "gearshape.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .medium)), for: .normal)
        dockSettingsBtn.tintColor = .secondaryLabel
        dockSettingsBtn.accessibilityIdentifier = "dock.settingsButton"
        dockSettingsBtn.accessibilityLabel = "工具坞设置"
        SFDesignTokens.applyIconInteraction(to: dockSettingsBtn, tooltip: "工具坞设置")
        dockSettingsBtn.addAction(UIAction { [weak self] _ in self?.onAction?(.dockSettings) }, for: .touchUpInside)
        mainGlass.contentView.addSubview(dockSettingsBtn)
        NotificationCenter.default.addObserver(self, selector: #selector(reloadLayoutConfig), name: .sfDockLayoutDidChange, object: nil)

        // Independent 50pt circular '+' insert button
        insertBtn.setImage(
            UIImage(systemName: "plus", withConfiguration: UIImage.SymbolConfiguration(pointSize: 20, weight: .semibold)),
            for: .normal
        )
        insertBtn.tintColor = SFDesignTokens.brandAccent
        insertBtn.backgroundColor = .clear
        SFDesignTokens.applyIconInteraction(to: insertBtn, tooltip: "插入画布")
        insertBtn.accessibilityIdentifier = "dock.insertButton"
        insertBtn.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            if self.suppressNextInsertTap {
                self.suppressNextInsertTap = false
                return
            }
            self.onAction?(.insert)
        }, for: .touchUpInside)
        insertGlass.contentView.addSubview(insertBtn)

        buildItems()
        rebuildStackForCurrentPage(animated: false)
        updatePageArrowVisuals()
        updateActiveHighlight()

        // Single 0.28s long-press drag gesture on host (finger/pointer only; excludes Pencil & native menus)
        let lp = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPressDrag(_:)))
        lp.minimumPressDuration = 0.28
        lp.allowableMovement = 8
        lp.cancelsTouchesInView = true
        lp.allowedTouchTypes = [
            NSNumber(value: UITouch.TouchType.direct.rawValue),
            NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)
        ]
        lp.delegate = self
        addGestureRecognizer(lp)
        longPressRecognizer = lp

        // Single directional swipe-to-page gesture on main capsule (respects scroll boundary)
        let swipePan = UIPanGestureRecognizer(target: self, action: #selector(handlePageSwipePan(_:)))
        swipePan.maximumNumberOfTouches = 1
        swipePan.allowedTouchTypes = [
            NSNumber(value: UITouch.TouchType.direct.rawValue),
            NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)
        ]
        swipePan.delegate = self
        swipePan.require(toFail: lp)
        mainGlass.addGestureRecognizer(swipePan)
        pageSwipePan = swipePan

        accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: "下一页工具") { [weak self] _ in
                guard let self, self.currentPage == .primary else { return false }
                self.setToolPage(.secondary, animated: true)
                return true
            },
            UIAccessibilityCustomAction(name: "上一页工具") { [weak self] _ in
                guard let self, self.currentPage == .secondary else { return false }
                self.setToolPage(.primary, animated: true)
                return true
            },
            UIAccessibilityCustomAction(name: "移到顶部") { [weak self] _ in self?.moveToEdge(.top) ?? false },
            UIAccessibilityCustomAction(name: "移到底部") { [weak self] _ in self?.moveToEdge(.bottom) ?? false },
            UIAccessibilityCustomAction(name: "移到左侧") { [weak self] _ in self?.moveToEdge(.left) ?? false },
            UIAccessibilityCustomAction(name: "移到右侧") { [weak self] _ in self?.moveToEdge(.right) ?? false }
        ]

        inkColorsObserver = NotificationCenter.default.addObserver(
            forName: .sfDockInkColorsVisibilityDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.reloadInkColorsPreference()
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    deinit {
        if let inkColorsObserver { NotificationCenter.default.removeObserver(inkColorsObserver) }
    }

    // Pass touches in the 8pt transparent gap straight through to the canvas.
    public override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden, alpha > 0.01 else { return nil }
        let mainPt = convert(point, to: mainGlass)
        if mainGlass.bounds.contains(mainPt) {
            return mainGlass.hitTest(mainPt, with: event)
        }
        let insPt = convert(point, to: insertGlass)
        if insertGlass.bounds.contains(insPt) {
            let r = Self.insertSize * 0.5
            if hypot(insPt.x - r, insPt.y - r) <= r + 2 {
                return insertBtn
            }
        }
        return nil
    }

    public override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        mainGlass.refreshMaterial()
        insertGlass.refreshMaterial()
        updateActiveHighlight()
    }

    public func reloadInkColorsPreference() {
        let next = SFDockPreferences.hideInkColors()
        guard hideInkColors != next else { return }
        hideInkColors = next
        reloadLayoutConfig()
    }

    public func setToolPage(_ page: ToolPage, animated: Bool = true) {
        guard currentPage != page else { return }
        currentPage = page
        scroll.contentOffset = .zero
        rebuildStackForCurrentPage(animated: animated)
        updatePageArrowVisuals()
        updateActiveHighlight()
        superview?.setNeedsLayout()
        if let firstFocus = stack.arrangedSubviews.first(where: { !$0.isHidden }) {
            UIAccessibility.post(notification: .layoutChanged, argument: firstFocus)
        }
    }

    public func toggleToolPage() {
        setToolPage(currentPage == .primary ? .secondary : .primary, animated: true)
    }

    public func syncBrush(_ newBrush: SFBrushState) {
        brush = newBrush
        if [.pen, .pencil, .highlighter].contains(newBrush.tool) {
            lastEffectiveInkARGB = newBrush.colorARGB
        }
        updateActiveHighlight()
    }

    public func setUndoRedoEnabled(canUndo: Bool, canRedo: Bool) {
        undoBtn?.isEnabled = canUndo
        undoBtn?.alpha = canUndo ? 1.0 : 0.35
        redoBtn?.isEnabled = canRedo
        redoBtn?.alpha = canRedo ? 1.0 : 0.35
    }

    public func refreshWindowManagerButton(openCount: Int = 0) {
        self.openWindowCount = openCount
        windowsBtn.isHidden = openCount <= 0
        if let provider = windowManagerMenuProvider {
            windowsBtn.menu = provider()
        }
        windowsBtn.accessibilityValue = "\(openCount) 个浮窗"
        superview?.setNeedsLayout()
    }

    public func dismissOptionsBubble(completion: (() -> Void)? = nil) {
        let controller = optionsController
        optionsController = nil
        optionsBubble = nil
        optionsAnchorTool = nil
        if let controller, controller.presentingViewController != nil {
            controller.dismiss(animated: true, completion: completion)
        } else {
            completion?()
        }
    }

    /// Computes exact grouped bounds (`mainGlass + 8pt + 50pt insertGlass`) inside `area`
    /// without mutating the user's preferred `edge`.
    func fit(
        in area: CGRect,
        avoidTopLeft: CGFloat = 0,
        avoidTopRight: CGFloat = 0,
        avoidBottomLeft: CGFloat = 0,
        avoidBottomRight: CGFloat = 0,
        topOffset: CGFloat = 0,
        rightClearance: CGFloat = 0,
        rightPanelOpen: Bool = false
    ) {
        lastFitArea = area
        guard !isDragging else { return }
        let zone = area.insetBy(dx: 10, dy: 10)
        // Temporary fallback never overwrites the user's preferred edge.
        let fallback = (edge == .right && rightPanelOpen) ||
            ((edge == .right || edge == .left) &&
             zone.height - topOffset - (edge == .right ? avoidBottomRight : avoidBottomLeft) < 142) ||
            (edge == .bottom && zone.height < avoidBottomLeft + topOffset + 60)
        let placement: SFDockEdge = fallback ? .top : edge
        activePlacement = placement
        let vertical = (placement == .left || placement == .right)
        let axisChanged = (vertical != currentIsVertical)
        currentIsVertical = vertical

        let newAxis: NSLayoutConstraint.Axis = vertical ? .vertical : .horizontal
        if stack.axis != newAxis {
            scroll.contentOffset = .zero
            stack.axis = newAxis
        }
        updateDividerOrientation(vertical: vertical)
        updatePageArrowVisuals()

        let unified = Self.arrowExtent + max(Self.endPadding + naturalContentExtent(.primary),
                                             48 + naturalContentExtent(.secondary))
        let length = naturalContentExtent(currentPage)
        let extent = vertical ? CGSize(width: 44, height: length) : CGSize(width: length, height: 44)

        let mainLength: CGFloat
        let groupFrame: CGRect
        if vertical {
            let availH = max(114, zone.height - topOffset - (placement == .right ? avoidBottomRight : avoidBottomLeft))
            let maxMain = max(56, availH - Self.groupGap - Self.insertSize)
            mainLength = min(unified, maxMain)
            let groupH = mainLength + Self.groupGap + Self.insertSize
            let centerY = zone.minY + topOffset + availH * 0.5
            groupFrame = CGRect(
                x: placement == .left ? zone.minX : zone.maxX - 56 - rightClearance,
                y: centerY - groupH * 0.5,
                width: 56,
                height: groupH
            )
        } else {
            let top = (placement == .top)
            let start = zone.minX + (top ? avoidTopLeft : avoidBottomLeft)
            let end = zone.maxX - (top ? avoidTopRight : avoidBottomRight)
            let secondRow = (end - start) < 236
            let left = secondRow ? zone.minX : start
            let right = secondRow ? zone.maxX : end
            let availW = max(0, right - left)
            let maxMain = max(56, availW - Self.groupGap - Self.insertSize)
            mainLength = min(unified, maxMain)
            let groupW = min(availW, mainLength + Self.groupGap + Self.insertSize)
            let x = max(left, min(zone.midX - groupW * 0.5, right - groupW))
            let bottomInset = max(avoidBottomLeft, 66)
            let y = top
                ? zone.minY + (secondRow ? topOffset : 0)
                : zone.maxY - 50 - (secondRow ? bottomInset : 0)
            groupFrame = CGRect(x: x, y: max(zone.minY, y), width: groupW, height: 50)
        }

        frame = groupFrame
        glassHost.frame = bounds
        layoutInternalGlass(mainLength: mainLength, extent: extent, vertical: vertical)
        if axisChanged {
            updateActiveHighlight()
        }
    }

    private func layoutInternalGlass(mainLength: CGFloat, extent: CGSize, vertical: Bool) {
        let onStartSide = (currentPage == .secondary)
        let arrowPad = Self.arrowExtent
        dockSettingsBtn.isHidden = !onStartSide
        dockSettingsBtn.frame = vertical
            ? CGRect(x: 6, y: mainLength - 48, width: 44, height: 44)
            : CGRect(x: mainLength - 48, y: 3, width: 44, height: 44)

        if vertical {
            mainGlass.frame = CGRect(x: 0, y: 0, width: 56, height: mainLength)
            insertGlass.frame = CGRect(
                x: (56 - Self.insertSize) * 0.5,
                y: mainLength + Self.groupGap,
                width: Self.insertSize,
                height: Self.insertSize
            )
            let arrowY = onStartSide ? 0 : mainLength - Self.arrowExtent
            pageNavBtn.frame = CGRect(x: 6, y: arrowY, width: 44, height: Self.arrowExtent)
            let scrollStart = onStartSide ? arrowPad : Self.endPadding
            let scrollEnd = onStartSide ? 48 : arrowPad
            scroll.frame = CGRect(x: 6, y: scrollStart, width: 44, height: max(0, mainLength - scrollStart - scrollEnd))
        } else {
            mainGlass.frame = CGRect(x: 0, y: 0, width: mainLength, height: 50)
            insertGlass.frame = CGRect(
                x: mainLength + Self.groupGap,
                y: 0,
                width: Self.insertSize,
                height: Self.insertSize
            )
            let arrowX = onStartSide ? 0 : mainLength - Self.arrowExtent
            pageNavBtn.frame = CGRect(x: arrowX, y: 3, width: Self.arrowExtent, height: 44)
            let scrollStart = onStartSide ? arrowPad : Self.endPadding
            let scrollEnd = onStartSide ? 48 : arrowPad
            scroll.frame = CGRect(x: scrollStart, y: 3, width: max(0, mainLength - scrollStart - scrollEnd), height: 44)
        }

        insertBtn.frame = insertGlass.bounds
        if !SFDesignTokens.usesNativeGlass || UIAccessibility.isReduceTransparencyEnabled {
            SFDesignTokens.configureGlassShape(mainGlass, shape: .capsule)
            SFDesignTokens.configureGlassShape(insertGlass, shape: .capsule)
        }

        stack.frame = CGRect(origin: .zero, size: extent)
        scroll.contentSize = extent
        if !scroll.isDragging && !scroll.isDecelerating {
            scroll.contentOffset = CGPoint(
                x: min(max(0, scroll.contentOffset.x), max(0, extent.width - scroll.bounds.width)),
                y: min(max(0, scroll.contentOffset.y), max(0, extent.height - scroll.bounds.height))
            )
        }
    }

    // MARK: - Items & Two-Page Management

    private func buildItems() {
        undoBtn = makeIconBtn(symbol: "arrow.uturn.backward", tint: .label, label: "撤销") { [weak self] in
            self?.onAction?(.undo)
        }
        redoBtn = makeIconBtn(symbol: "arrow.uturn.forward", tint: .label, label: "重做") { [weak self] in
            self?.onAction?(.redo)
        }

        primaryDivider.translatesAutoresizingMaskIntoConstraints = false
        primaryDivW = primaryDivider.widthAnchor.constraint(equalToConstant: 1)
        primaryDivH = primaryDivider.heightAnchor.constraint(equalToConstant: 20)
        NSLayoutConstraint.activate([primaryDivW, primaryDivH])

        secondaryDivider.translatesAutoresizingMaskIntoConstraints = false
        secondaryDivW = secondaryDivider.widthAnchor.constraint(equalToConstant: 1)
        secondaryDivH = secondaryDivider.heightAnchor.constraint(equalToConstant: 20)
        secondaryDivider.backgroundColor = UIColor.separator.withAlphaComponent(0.6)
        NSLayoutConstraint.activate([secondaryDivW, secondaryDivH])

        for tool in [SFToolType.pen, .pencil, .highlighter, .eraser, .lasso] {
            let btn = makeIconBtn(symbol: tool.sfSymbolName, tint: .label, label: tool.displayName) { [weak self] in
                self?.selectTool(tool)
            }
            if tool == .pen { btn.menu = makeNibMenu() }
            else if tool == .pencil { btn.menu = makePencilGradeMenu() }
            else if tool == .eraser { btn.menu = makeEraserMenu() }
            else if tool == .lasso { btn.menu = makeLassoModeMenu() }
            if btn.menu != nil { btn.accessibilityHint = "长按选择选项" }
            toolButtons[tool] = btn
        }

        for (name, argb) in [("黑色", UInt32(0xFF0F172A)), ("蓝色", UInt32(0xFF1D4ED8)), ("红色", UInt32(0xFFDC2626))] {
            let button = makeColorDotButton(name: name, argb: argb)
            colorButtons[argb] = button
            colorButtonList.append(button)
        }

        geometryBtn = makeIconBtn(symbol: "triangle", tint: .label, label: "几何图形") { [weak self] in
            self?.selectTool(.line)
        }
        geometryBtn.menu = makeGeometryMenu()
        geometryBtn.accessibilityHint = "长按选择图形与线型"

        let laserBtn = makeToolBtn(.laser)
        let pointerBtn = makeToolBtn(.pointer)
        let handBtn = makeToolBtn(.hand)
        let textBtn = makeToolBtn(.text)
        paperBtn = makeIconBtn(symbol: "slider.horizontal.3", tint: .label, label: "纸张与常用色") { [weak self] in
            self?.onAction?(.paperSettings)
        }

        windowsBtn.setImage(UIImage(systemName: "rectangle.stack", withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold)), for: .normal)
        windowsBtn.tintColor = SFDesignTokens.brandAccent
        SFDesignTokens.applyIconInteraction(to: windowsBtn, tooltip: "浮窗管理")
        windowsBtn.showsMenuAsPrimaryAction = true
        windowsBtn.widthAnchor.constraint(equalToConstant: 44).isActive = true
        windowsBtn.heightAnchor.constraint(equalToConstant: 44).isActive = true
        windowsBtn.isHidden = true

        let views: [SFDockItemID: UIView?] = [.undo: undoBtn, .redo: redoBtn, .pen: toolButtons[.pen], .pencil: toolButtons[.pencil],
                     .highlighter: toolButtons[.highlighter], .eraser: toolButtons[.eraser], .lasso: toolButtons[.lasso],
                     .geometry: geometryBtn, .laser: laserBtn, .pointer: pointerBtn, .hand: handBtn,
                     .text: textBtn, .paperSettings: paperBtn]
        itemViews = views.compactMapValues { $0 }
        configurePages()
    }

    private func configurePages() {
        let config = SFDockPreferences.layoutConfig()
        page0Views = config.primaryItems.compactMap { itemViews[$0] }
        if !page0Views.isEmpty {
            let history = config.primaryItems.prefix { $0 == .undo || $0 == .redo }.count
            if hideInkColors || (history > 0 && history < page0Views.count) {
                page0Views.insert(primaryDivider, at: history > 0 ? history : page0Views.count)
            }
            if !hideInkColors { page0Views.append(secondaryDivider) }
        }
        if !hideInkColors { page0Views.append(contentsOf: colorButtonList) }
        page1Views = config.secondaryItems.compactMap { itemViews[$0] }
    }

    @objc func reloadLayoutConfig() {
        configurePages()
        scroll.contentOffset = .zero
        rebuildStackForCurrentPage(animated: false)
        updateActiveHighlight()
        superview?.setNeedsLayout()
    }

    private func naturalContentExtent(_ page: ToolPage) -> CGFloat {
        let views = page == .primary ? page0Views : page1Views
        var length: CGFloat = windowsBtn.isHidden ? 0 : 44
        for view in views where !view.isHidden {
            if length > 0 { length += stack.spacing }
            if view === primaryDivider { length += hideInkColors ? 3 : 1 }
            else { length += view === secondaryDivider ? 1 : 44 }
        }
        return length
    }

    private func makeToolBtn(_ tool: SFToolType) -> UIButton {
        let btn = makeIconBtn(symbol: tool.sfSymbolName, tint: .label, label: tool.displayName) { [weak self] in
            self?.selectTool(tool)
        }
        toolButtons[tool] = btn
        return btn
    }

    private func makeColorDotButton(name: String, argb: UInt32) -> UIButton {
        let button = SFDesignTokens.floatingButton()
        button.accessibilityLabel = "画笔颜色，\(name)"
        let w = button.widthAnchor.constraint(equalToConstant: 44)
        w.priority = UILayoutPriority(999)
        w.isActive = true
        let h = button.heightAnchor.constraint(equalToConstant: 44)
        h.priority = UILayoutPriority(999)
        h.isActive = true
        let rgb = SFColorUtil.rgbaTuple(argb: argb)
        let ring = UIView()
        ring.tag = 2028
        ring.layer.cornerRadius = 15
        ring.isUserInteractionEnabled = false
        ring.translatesAutoresizingMaskIntoConstraints = false
        button.addSubview(ring)
        let dot = UIView()
        dot.backgroundColor = UIColor(red: CGFloat(rgb.0), green: CGFloat(rgb.1), blue: CGFloat(rgb.2), alpha: 1)
        dot.layer.cornerRadius = 9
        dot.isUserInteractionEnabled = false
        dot.translatesAutoresizingMaskIntoConstraints = false
        button.addSubview(dot)
        NSLayoutConstraint.activate([
            ring.centerXAnchor.constraint(equalTo: button.centerXAnchor),
            ring.centerYAnchor.constraint(equalTo: button.centerYAnchor),
            ring.widthAnchor.constraint(equalToConstant: 30),
            ring.heightAnchor.constraint(equalToConstant: 30),
            dot.centerXAnchor.constraint(equalTo: button.centerXAnchor),
            dot.centerYAnchor.constraint(equalTo: button.centerYAnchor),
            dot.widthAnchor.constraint(equalToConstant: 18),
            dot.heightAnchor.constraint(equalToConstant: 18)
        ])
        button.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.brush.colorARGB = argb
            self.lastEffectiveInkARGB = argb
            self.updateActiveHighlight()
            self.onBrushChanged?(self.brush)
        }, for: .touchUpInside)
        return button
    }

    private func rebuildStackForCurrentPage(animated: Bool) {
        let applySwap = {
            self.stack.arrangedSubviews.forEach {
                self.stack.removeArrangedSubview($0)
                $0.removeFromSuperview()
            }
            self.dockSettingsBtn.isHidden = self.currentPage == .primary
            let base = self.currentPage == .primary ? self.page0Views : self.page1Views
            for v in base {
                self.stack.addArrangedSubview(v)
            }
            self.stack.addArrangedSubview(self.windowsBtn)
            self.applyInkColorsVisibility()
        }

        if animated && !UIAccessibility.isReduceMotionEnabled {
            let offset: CGFloat = (currentPage == .secondary ? 10 : -10)
            let startTransform = currentIsVertical
                ? CGAffineTransform(translationX: 0, y: offset)
                : CGAffineTransform(translationX: offset, y: 0)
            applySwap()
            stack.alpha = 0
            stack.transform = startTransform
            UIView.animate(withDuration: 0.22, delay: 0, usingSpringWithDamping: 0.88, initialSpringVelocity: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
                self.stack.alpha = 1
                self.stack.transform = .identity
            }
        } else {
            applySwap()
            stack.alpha = 1
            stack.transform = .identity
        }
    }

    private func applyInkColorsVisibility() {
        let showDots = !hideInkColors
        secondaryDivider.isHidden = !showDots
        secondaryDivider.accessibilityElementsHidden = !showDots
        for b in colorButtonList {
            b.isHidden = !showDots
            b.accessibilityElementsHidden = !showDots
        }
    }

    private func updatePageArrowVisuals() {
        let symbolName: String
        let a11y: String
        if currentIsVertical {
            symbolName = currentPage == .primary ? "chevron.down" : "chevron.up"
        } else {
            symbolName = currentPage == .primary ? "chevron.right" : "chevron.left"
        }
        a11y = currentPage == .primary ? "下一页工具，第 1 页，共 2 页" : "上一页工具，第 2 页，共 2 页"
        pageNavBtn.setImage(
            UIImage(systemName: symbolName, withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)),
            for: .normal
        )
        SFDesignTokens.applyIconInteraction(to: pageNavBtn, tooltip: a11y)
    }

    private func updateDividerOrientation(vertical: Bool) {
        let thick: CGFloat = hideInkColors ? 3 : 1
        primaryDivW.constant = vertical ? 20 : thick
        primaryDivH.constant = vertical ? thick : 20
        primaryDivider.layer.cornerRadius = hideInkColors ? 1.5 : 0

        secondaryDivW.constant = vertical ? 20 : 1
        secondaryDivH.constant = vertical ? 1 : 20
    }

    private func updateActiveHighlight() {
        toolButtons[.pen]?.menu = makeNibMenu()
        toolButtons[.pencil]?.menu = makePencilGradeMenu()
        toolButtons[.eraser]?.menu = makeEraserMenu()
        toolButtons[.lasso]?.menu = makeLassoModeMenu()
        toolButtons[.lasso]?.setImage(UIImage(systemName: lassoMode == 1 ? "rectangle.dashed" : "lasso"), for: .normal)
        geometryBtn?.menu = makeGeometryMenu()

        for (tool, btn) in toolButtons {
            let active = (tool == brush.tool)
            btn.viewWithTag(2027)?.backgroundColor = active ? SFDesignTokens.accentSoft : .clear
            btn.tintColor = active ? SFDesignTokens.accent : .label.withAlphaComponent(0.84)
            btn.accessibilityTraits = active ? [.button, .selected] : .button
        }

        let geoActive = brush.tool.isGeometry
        geometryBtn?.viewWithTag(2027)?.backgroundColor = geoActive ? SFDesignTokens.accentSoft : .clear
        geometryBtn?.tintColor = geoActive ? SFDesignTokens.accent : .label.withAlphaComponent(0.84)
        geometryBtn?.accessibilityTraits = geoActive ? [.button, .selected] : .button

        for (color, button) in colorButtons {
            button.viewWithTag(2028)?.layer.borderWidth = color == brush.colorARGB ? 1.5 : 0
            button.viewWithTag(2028)?.layer.borderColor = SFDesignTokens.accent.resolvedColor(with: traitCollection).cgColor
            button.accessibilityTraits = color == brush.colorARGB ? [.button, .selected] : .button
        }

        // V11 §16.3: update primaryDivider as color indicator when hideInkColors is ON
        updateDividerOrientation(vertical: currentIsVertical)
        if hideInkColors {
            if brush.tool == .eraser {
                primaryDivider.backgroundColor = UIColor.tertiaryLabel.resolvedColor(with: traitCollection)
                primaryDivider.layer.borderWidth = 0
            } else {
                let rgb = SFColorUtil.rgbaTuple(argb: lastEffectiveInkARGB)
                let ink = UIColor(red: CGFloat(rgb.0), green: CGFloat(rgb.1), blue: CGFloat(rgb.2), alpha: 1)
                primaryDivider.backgroundColor = ink
                primaryDivider.layer.borderWidth = 0.5
                primaryDivider.layer.borderColor = UIColor.label.resolvedColor(with: traitCollection).withAlphaComponent(0.18).cgColor
            }
        } else {
            primaryDivider.backgroundColor = UIColor.separator.resolvedColor(with: traitCollection).withAlphaComponent(0.6)
            primaryDivider.layer.borderWidth = 0
        }
    }

    // MARK: - Gestures: Long-press Drag (0.28s) & Swipe-to-Page (36pt)

    private func isProtectedMenuView(_ view: UIView?) -> Bool {
        var cur = view
        while let v = cur, v !== self {
            if v === windowsBtn || v === geometryBtn { return true }
            if v === toolButtons[.pen] || v === toolButtons[.pencil] || v === toolButtons[.eraser] || v === toolButtons[.lasso] { return true }
            cur = v.superview
        }
        return false
    }

    public func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if touch.type == .pencil { return false }
        if gestureRecognizer === longPressRecognizer {
            // Allow dragging from main capsule border/blank/dividers/plain controls AND independent '+' button.
            if isProtectedMenuView(touch.view) { return false }
            let pt = touch.location(in: self)
            return hitTest(pt, with: nil) != nil
        }
        if gestureRecognizer === pageSwipePan {
            // Only inside main capsule (never independent '+' button!)
            let pt = touch.location(in: mainGlass)
            guard mainGlass.bounds.contains(pt) else { return false }
            if currentIsVertical {
                let maxY = max(0, scroll.contentSize.height - scroll.bounds.height)
                swipeBeganAtStartEdge = scroll.contentOffset.y <= 1
                swipeBeganAtEndEdge = scroll.contentOffset.y >= maxY - 1
            } else {
                let maxX = max(0, scroll.contentSize.width - scroll.bounds.width)
                swipeBeganAtStartEdge = scroll.contentOffset.x <= 1
                swipeBeganAtEndEdge = scroll.contentOffset.x >= maxX - 1
            }
            swipeConsumed = false
            return true
        }
        return true
    }

    public func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === pageSwipePan && otherGestureRecognizer === scroll.panGestureRecognizer {
            return true
        }
        return false
    }

    @objc private func handlePageSwipePan(_ gr: UIPanGestureRecognizer) {
        guard !isDragging, !swipeConsumed else { return }
        switch gr.state {
        case .changed:
            let t = gr.translation(in: mainGlass)
            let mainDelta = currentIsVertical ? t.y : t.x
            let crossDelta = currentIsVertical ? t.x : t.y
            guard abs(mainDelta) >= 36, abs(mainDelta) > abs(crossDelta) * 1.5 else { return }
            if currentPage == .primary && mainDelta < 0 && swipeBeganAtEndEdge {
                swipeConsumed = true
                gr.isEnabled = false
                gr.isEnabled = true
                setToolPage(.secondary, animated: true)
            } else if currentPage == .secondary && mainDelta > 0 && swipeBeganAtStartEdge {
                swipeConsumed = true
                gr.isEnabled = false
                gr.isEnabled = true
                setToolPage(.primary, animated: true)
            }
        default:
            swipeConsumed = false
        }
    }

    @objc private func handleLongPressDrag(_ gr: UILongPressGestureRecognizer) {
        guard let host = superview else { return }
        let finger = gr.location(in: host)
        let zone = lastFitArea.width > 0 ? lastFitArea : host.safeAreaLayoutGuide.layoutFrame
        switch gr.state {
        case .began:
            isDragging = true
            suppressNextInsertTap = true
            preDragCenter = center
            preDragScrollOffset = scroll.contentOffset
            dragGrabOffset = CGPoint(x: center.x - finger.x, y: center.y - finger.y)
            scroll.isScrollEnabled = false
            dismissOptionsBubble()
            impactHaptic.impactOccurred()
            if !UIAccessibility.isReduceMotionEnabled {
                UIView.animate(withDuration: 0.14) {
                    self.glassHost.transform = CGAffineTransform(scaleX: 1.03, y: 1.03)
                }
            }
        case .changed:
            guard isDragging else { return }
            center = CGPoint(x: finger.x + dragGrabOffset.x, y: finger.y + dragGrabOffset.y)
        case .ended:
            guard isDragging else { return }
            isDragging = false
            scroll.isScrollEnabled = true
            let projected = CGPoint(
                x: max(zone.minX, min(zone.maxX, finger.x)),
                y: max(zone.minY, min(zone.maxY, finger.y))
            )
            let target = nearestEdge(for: projected, in: zone, preferring: activePlacement)
            edge = target
            onDockMoved?()
            UserDefaults.standard.set(target.rawValue, forKey: SFDockPreferences.edgeKey)
            let finish = {
                self.glassHost.transform = .identity
                host.setNeedsLayout()
                host.layoutIfNeeded()
                self.suppressNextInsertTap = false
            }
            if UIAccessibility.isReduceMotionEnabled {
                finish()
            } else {
                UIView.animate(withDuration: 0.28, delay: 0, usingSpringWithDamping: 0.85, initialSpringVelocity: 0, options: [.allowUserInteraction], animations: finish)
            }
        default:
            isDragging = false
            scroll.isScrollEnabled = true
            scroll.contentOffset = preDragScrollOffset
            suppressNextInsertTap = false
            UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.2) {
                self.glassHost.transform = .identity
                self.center = self.preDragCenter
            }
        }
    }

    private func nearestEdge(for point: CGPoint, in zone: CGRect, preferring preferred: SFDockEdge) -> SFDockEdge {
        let distances: [(SFDockEdge, CGFloat)] = [
            (.top, abs(point.y - zone.minY)),
            (.bottom, abs(zone.maxY - point.y)),
            (.left, abs(point.x - zone.minX)),
            (.right, abs(zone.maxX - point.x))
        ]
        guard let minDist = distances.map(\.1).min() else { return .top }
        let ties = distances.filter { abs($0.1 - minDist) <= 0.5 }.map(\.0)
        if ties.contains(preferred) { return preferred }
        return ties.first ?? .top
    }

    private func moveToEdge(_ target: SFDockEdge) -> Bool {
        edge = target
        UserDefaults.standard.set(target.rawValue, forKey: SFDockPreferences.edgeKey)
        superview?.setNeedsLayout()
        return true
    }

    // MARK: - Tool Selection & Menus

    private func selectTool(_ tool: SFToolType) {
        let reTapped = (tool == brush.tool) || (tool.isGeometry && brush.tool.isGeometry)
        if tool == .lasso && reTapped {
            setLassoMode(lassoMode == 0 ? 1 : 0)
            return
        }
        let hasOptions = [.pen, .pencil, .highlighter, .eraser].contains(tool) || tool.isGeometry
        if reTapped && hasOptions {
            toggleOptionsBubble(for: tool)
            return
        }
        dismissOptionsBubble()
        brush.tool = tool
        updateActiveHighlight()
        onSelectTool?(tool)
        onBrushChanged?(brush)
    }

    private func setLassoMode(_ mode: UInt8) {
        lassoMode = mode == 1 ? 1 : 0
        SFDockPreferences.setLassoMode(lassoMode)
        brush.tool = .lasso
        updateActiveHighlight()
        onLassoModeChanged?(lassoMode)
        onSelectTool?(.lasso)
        onBrushChanged?(brush)
    }

    private func makeLassoModeMenu() -> UIMenu {
        UIMenu(title: "选区模式", children: [
            UIAction(title: "自由套索", image: UIImage(systemName: "lasso"), state: lassoMode == 0 ? .on : .off) { [weak self] _ in
                self?.setLassoMode(0)
            },
            UIAction(title: "矩形框选", image: UIImage(systemName: "rectangle.dashed"), state: lassoMode == 1 ? .on : .off) { [weak self] _ in
                self?.setLassoMode(1)
            }
        ])
    }

    private func toggleOptionsBubble(for tool: SFToolType) {
        var responder: UIResponder? = self
        while responder != nil && !(responder is UIViewController) { responder = responder?.next }
        guard let presenter = responder as? UIViewController,
              let anchor = tool.isGeometry ? geometryBtn : toolButtons[tool] else { return }
        if optionsAnchorTool == tool, optionsBubble != nil {
            dismissOptionsBubble()
            return
        }
        dismissOptionsBubble()

        let bubble = ToolOptionsBubbleView(tool: tool, brush: brush)
        bubble.onBrushChanged = { [weak self] updated in
            guard let self else { return }
            self.brush = updated
            if [.pen, .pencil, .highlighter].contains(updated.tool) {
                self.lastEffectiveInkARGB = updated.colorARGB
            }
            self.updateActiveHighlight()
            self.onSelectTool?(updated.tool)
            self.onBrushChanged?(updated)
        }
        bubble.onClearCurrentPage = { [weak self] in
            guard let self else { return }
            self.dismissOptionsBubble()
            self.onAction?(.clearPage)
        }
        let title = tool.isGeometry ? "几何图形选项" : "\(tool.displayName)设置"
        let bubbleWidth: CGFloat = tool.isGeometry ? 364 : 308
        let controller = SFGlassPanelController(title: title, content: bubble, width: bubbleWidth, source: anchor)
        optionsBubble = bubble
        optionsController = controller
        optionsAnchorTool = tool
        presenter.present(controller, animated: true) { [weak self, weak bubble] in
            if let bubble { self?.onOptionsBubblePresented?(tool, bubble) }
        }
    }

    private func makeNibMenu() -> UIMenu {
        UIMenu(title: "钢笔笔尖", children: SFPenNibStyle.allCases.map { nib in
            UIAction(title: nib.displayName, state: brush.nibStyle == nib ? .on : .off) { [weak self] _ in
                guard let self else { return }
                self.brush.tool = .pen
                self.brush.nibStyle = nib
                self.selectTool(self.brush.tool)
            }
        })
    }

    private func makePencilGradeMenu() -> UIMenu {
        UIMenu(title: "铅笔硬度", children: SFPencilGrade.allCases.map { g in
            UIAction(title: g.displayName, state: brush.pencilGrade == g.rawValue ? .on : .off) { [weak self] _ in
                guard let self else { return }
                self.brush.tool = .pencil
                self.brush.pencilGrade = g.rawValue
                self.selectTool(self.brush.tool)
            }
        })
    }

    private func makeEraserMenu() -> UIMenu {
        let modeActions = SFEraserMode.allCases.map { m in
            UIAction(title: m.displayName, state: brush.eraserMode == m.rawValue ? .on : .off) { [weak self] _ in
                guard let self else { return }
                self.brush.tool = .eraser
                self.brush.eraserMode = m.rawValue
                self.selectTool(self.brush.tool)
            }
        }
        let clearMenu = UIMenu(title: "", options: .displayInline, children: [
            UIAction(title: "清空本页", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                self?.onAction?(.clearPage)
            }
        ])
        return UIMenu(title: "橡皮模式", children: modeActions + [clearMenu])
    }

    private func makeGeometryMenu() -> UIMenu {
        let shapes: [SFToolType] = [.line, .arrow, .rect, .oval, .triangle, .axes]
        var items = shapes.map { s in
            UIAction(title: s.displayName, image: UIImage(systemName: s.sfSymbolName), state: brush.tool == s ? .on : .off) { [weak self] _ in
                self?.selectTool(s)
            }
        }
        items.append(UIAction(title: "切换虚线", state: brush.dashed ? .on : .off) { [weak self] _ in
            guard let self else { return }
            self.brush.dashed.toggle()
            self.updateActiveHighlight()
            self.onBrushChanged?(self.brush)
        })
        items.append(UIAction(title: "切换双箭头", state: brush.doubleArrow ? .on : .off) { [weak self] _ in
            guard let self else { return }
            self.brush.doubleArrow.toggle()
            self.updateActiveHighlight()
            self.onBrushChanged?(self.brush)
        })
        items.append(UIAction(title: "填充图形", state: brush.filled ? .on : .off) { [weak self] _ in
            guard let self else { return }
            self.brush.filled.toggle()
            self.updateActiveHighlight()
            self.onBrushChanged?(self.brush)
        })
        return UIMenu(title: "几何图形", children: items)
    }

    private func makeIconBtn(symbol: String, tint: UIColor, label: String, action: @escaping () -> Void) -> UIButton {
        let b = SFDesignTokens.floatingButton()
        b.setImage(UIImage(systemName: symbol), for: .normal)
        b.setPreferredSymbolConfiguration(SFDesignTokens.actionSymbolConfiguration, forImageIn: .normal)
        b.tintColor = tint.withAlphaComponent(0.86)
        SFDesignTokens.applyIconInteraction(to: b, tooltip: label)
        b.layer.cornerRadius = 17
        b.layer.cornerCurve = .continuous
        let selection = UIView()
        selection.tag = 2027
        selection.layer.cornerRadius = 19
        selection.isUserInteractionEnabled = false
        selection.translatesAutoresizingMaskIntoConstraints = false
        b.insertSubview(selection, at: 0)
        NSLayoutConstraint.activate([
            selection.centerXAnchor.constraint(equalTo: b.centerXAnchor),
            selection.centerYAnchor.constraint(equalTo: b.centerYAnchor),
            selection.widthAnchor.constraint(equalToConstant: 38),
            selection.heightAnchor.constraint(equalToConstant: 38)
        ])
        b.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            b.widthAnchor.constraint(equalToConstant: 44),
            b.heightAnchor.constraint(equalToConstant: 44)
        ])
        b.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return b
    }
}

/// Refined pure-UIKit brush options bubble with recessed micro-grid S-curve preview,
/// custom track sliders, 4-step dot presets, and checkerboard opacity gradient slider.
final class ToolOptionsBubbleView: UIView {
    var onBrushChanged: ((SFBrushState) -> Void)?
    var onClearCurrentPage: (() -> Void)?

    private var brush: SFBrushState
    private let tool: SFToolType
    private let previewView = BrushStrokePreviewView()
    private let widthBadge = UILabel()
    private let widthSlider = BrushTrackSlider()
    private let alphaBadge = UILabel()
    private let alphaSlider = OpacityGradientSlider()
    private var presetButtons: [(value: Float, button: UIButton)] = []
    private var chipButtons: [UIButton] = []

    init(tool: SFToolType, brush: SFBrushState) {
        self.tool = tool
        self.brush = brush
        super.init(frame: .zero)
        backgroundColor = .clear

        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        // Subtle tool identity badge row
        let iconView = UIImageView(image: UIImage(
            systemName: tool.sfSymbolName,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
        ))
        iconView.tintColor = SFDesignTokens.brandAccent
        iconView.contentMode = .scaleAspectFit
        let toolSubtitle = UILabel()
        toolSubtitle.text = tool.isGeometry ? "几何图形与线型" : "\(tool.displayName)参数"
        toolSubtitle.font = .systemFont(ofSize: 13, weight: .medium)
        toolSubtitle.textColor = .secondaryLabel
        let idRow = UIStackView(arrangedSubviews: [iconView, toolSubtitle, UIView()])
        idRow.axis = .horizontal
        idRow.alignment = .center
        idRow.spacing = 6
        stack.addArrangedSubview(idRow)

        // Recessed micro-grid S-curve live preview slot (handwriting/eraser only)
        if [.pen, .pencil, .highlighter, .eraser].contains(tool) {
            previewView.heightAnchor.constraint(equalToConstant: 52).isActive = true
            previewView.update(brush: brush)
            stack.addArrangedSubview(previewView)
        }

        if tool == .pen {
            let seg = UISegmentedControl(items: SFPenNibStyle.allCases.map(\.displayName))
            seg.selectedSegmentIndex = Int(brush.nibStyle.rawValue)
            seg.addAction(UIAction { [weak self, weak seg] _ in
                guard let seg else { return }
                guard let self, let nib = SFPenNibStyle(rawValue: UInt8(seg.selectedSegmentIndex)) else { return }
                self.brush.nibStyle = nib
                self.previewView.update(brush: self.brush)
                self.onBrushChanged?(self.brush)
            }, for: .valueChanged)
            stack.addArrangedSubview(seg)
        } else if tool == .pencil {
            let seg = UISegmentedControl(items: SFPencilGrade.allCases.map(\.displayName))
            seg.selectedSegmentIndex = Int(brush.pencilGrade)
            seg.addAction(UIAction { [weak self, weak seg] _ in
                guard let seg else { return }
                guard let self else { return }
                self.brush.pencilGrade = UInt8(seg.selectedSegmentIndex)
                self.previewView.update(brush: self.brush)
                self.onBrushChanged?(self.brush)
            }, for: .valueChanged)
            stack.addArrangedSubview(seg)
        } else if tool == .eraser {
            let seg = UISegmentedControl(items: SFEraserMode.allCases.map(\.displayName))
            seg.selectedSegmentIndex = Int(brush.eraserMode)
            seg.addAction(UIAction { [weak self, weak seg] _ in
                guard let seg else { return }
                guard let self else { return }
                self.brush.eraserMode = UInt8(seg.selectedSegmentIndex)
                self.previewView.update(brush: self.brush)
                self.onBrushChanged?(self.brush)
            }, for: .valueChanged)
            stack.addArrangedSubview(seg)
        } else if tool.isGeometry {
            let shapes: [SFToolType] = [.line, .arrow, .rect, .oval, .triangle, .axes]
            let row = UIStackView()
            row.spacing = 4
            row.distribution = .fillEqually
            for shape in shapes {
                let b = SFDesignTokens.floatingButton()
                b.setImage(UIImage(systemName: shape.sfSymbolName), for: .normal)
                b.accessibilityLabel = shape.displayName
                b.layer.cornerRadius = 10
                b.layer.cornerCurve = .continuous
                b.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
                b.tag = Int(shape.rawValue)
                b.addAction(UIAction { [weak self] _ in
                    guard let self else { return }
                    self.brush.tool = shape
                    self.refreshShapeButtons()
                    self.onBrushChanged?(self.brush)
                }, for: .touchUpInside)
                chipButtons.append(b)
                row.addArrangedSubview(b)
            }
            refreshShapeButtons()
            stack.addArrangedSubview(row)

            let toggles = UIStackView(arrangedSubviews: [
                makeToggleChip("虚线", active: brush.dashed) { [weak self] btn in
                    guard let self else { return }
                    self.brush.dashed.toggle()
                    self.styleToggleChip(btn, active: self.brush.dashed)
                    self.onBrushChanged?(self.brush)
                },
                makeToggleChip("双箭头", active: brush.doubleArrow) { [weak self] btn in
                    guard let self else { return }
                    self.brush.doubleArrow.toggle()
                    self.styleToggleChip(btn, active: self.brush.doubleArrow)
                    self.onBrushChanged?(self.brush)
                },
                makeToggleChip("填充", active: brush.filled) { [weak self] btn in
                    guard let self else { return }
                    self.brush.filled.toggle()
                    self.styleToggleChip(btn, active: self.brush.filled)
                    self.onBrushChanged?(self.brush)
                }
            ])
            toggles.spacing = 6
            toggles.distribution = .fillEqually
            stack.addArrangedSubview(toggles)
        }

        // Width section: header + monospaced badge + custom track slider + 4 dot presets
        let inkColor = Self.uiColor(argb: brush.colorARGB)
        let widthTitle = UILabel()
        widthTitle.text = "粗细"
        widthTitle.font = .systemFont(ofSize: 13, weight: .semibold)
        widthTitle.textColor = .label
        configureBadge(widthBadge)
        let widthHeader = UIStackView(arrangedSubviews: [widthTitle, UIView(), widthBadge])
        widthHeader.alignment = .center

        let (minW, maxW): (Float, Float) = {
            if tool == .eraser { return (6, 48) }
            if tool == .highlighter { return (8, 36) }
            return (1, 20)
        }()
        widthSlider.minimumValue = minW
        widthSlider.maximumValue = maxW
        widthSlider.value = max(minW, min(maxW, brush.width))
        widthSlider.activeTrackColor = tool == .eraser ? SFDesignTokens.brandAccent : inkColor
        widthSlider.accessibilityLabel = "粗细"
        widthSlider.heightAnchor.constraint(equalToConstant: 44).isActive = true
        widthBadge.text = String(format: "%.1f pt", widthSlider.value)
        widthSlider.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.brush.width = self.widthSlider.value
            self.widthBadge.text = String(format: "%.1f pt", self.brush.width)
            self.refreshPresetSelection()
            self.previewView.update(brush: self.brush)
            self.onBrushChanged?(self.brush)
        }, for: .valueChanged)

        let widthGroup = UIStackView(arrangedSubviews: [widthHeader, widthSlider])
        widthGroup.axis = .vertical
        widthGroup.spacing = 2
        stack.addArrangedSubview(widthGroup)

        let presets: [Float] = {
            switch tool {
            case .highlighter: return [10, 16, 24, 32]
            case .pencil: return [1.5, 2.5, 4.5, 7.5]
            case .eraser: return [8, 16, 28, 42]
            default: return [1.5, 2.5, 4.0, 6.5]
            }
        }()
        let dotSizes: [CGFloat] = [5, 8, 11, 14]
        let presetRow = UIStackView()
        presetRow.axis = .horizontal
        presetRow.spacing = 8
        presetRow.distribution = .fillEqually
        for (idx, val) in presets.enumerated() {
            let b = SFDesignTokens.floatingButton()
            b.layer.cornerRadius = 10
            b.layer.cornerCurve = .continuous
            b.heightAnchor.constraint(equalToConstant: 32).isActive = true
            b.accessibilityLabel = String(format: "预设粗细 %.1f 点", val)
            let dot = UIView()
            dot.isUserInteractionEnabled = false
            let d = dotSizes[idx]
            dot.backgroundColor = tool == .eraser ? .label : inkColor
            dot.layer.cornerRadius = d * 0.5
            dot.translatesAutoresizingMaskIntoConstraints = false
            b.addSubview(dot)
            NSLayoutConstraint.activate([
                dot.centerXAnchor.constraint(equalTo: b.centerXAnchor),
                dot.centerYAnchor.constraint(equalTo: b.centerYAnchor),
                dot.widthAnchor.constraint(equalToConstant: d),
                dot.heightAnchor.constraint(equalToConstant: d)
            ])
            b.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                self.brush.width = val
                self.widthSlider.value = val
                self.widthBadge.text = String(format: "%.1f pt", val)
                self.refreshPresetSelection()
                self.previewView.update(brush: self.brush)
                self.onBrushChanged?(self.brush)
            }, for: .touchUpInside)
            presetButtons.append((val, b))
            presetRow.addArrangedSubview(b)
        }
        refreshPresetSelection()
        stack.addArrangedSubview(presetRow)

        // Opacity section (non-eraser only)
        if tool != .eraser {
            let alphaTitle = UILabel()
            alphaTitle.text = "不透明度"
            alphaTitle.font = .systemFont(ofSize: 13, weight: .semibold)
            alphaTitle.textColor = .label
            configureBadge(alphaBadge)
            let alphaHeader = UIStackView(arrangedSubviews: [alphaTitle, UIView(), alphaBadge])
            alphaHeader.alignment = .center

            alphaSlider.minimumValue = 0.15
            alphaSlider.maximumValue = 1.0
            alphaSlider.value = max(0.15, min(1.0, brush.alpha))
            alphaSlider.tintColorForGradient = inkColor
            alphaSlider.accessibilityLabel = "不透明度"
            alphaSlider.heightAnchor.constraint(equalToConstant: 44).isActive = true
            alphaBadge.text = "\(Int((alphaSlider.value * 100).rounded()))%"
            alphaSlider.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                self.brush.alpha = self.alphaSlider.value
                self.alphaBadge.text = "\(Int((self.brush.alpha * 100).rounded()))%"
                self.previewView.update(brush: self.brush)
                self.onBrushChanged?(self.brush)
            }, for: .valueChanged)

            let alphaGroup = UIStackView(arrangedSubviews: [alphaHeader, alphaSlider])
            alphaGroup.axis = .vertical
            alphaGroup.spacing = 2
            stack.addArrangedSubview(alphaGroup)
        } else {
            let divider = UIView()
            divider.backgroundColor = SFDesignTokens.hairlineBorder
            divider.heightAnchor.constraint(equalToConstant: 1).isActive = true
            stack.addArrangedSubview(divider)

            let clearBtn = SFDesignTokens.floatingButton()
            var cfg = UIButton.Configuration.filled()
            cfg.title = "清空本页"
            cfg.image = UIImage(systemName: "trash", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold))
            cfg.imagePadding = 6
            cfg.baseForegroundColor = .systemRed
            cfg.baseBackgroundColor = UIColor.systemRed.withAlphaComponent(0.12)
            cfg.background.cornerRadius = 12
            cfg.cornerStyle = .fixed
            cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attr in
                var copy = attr
                copy.font = .systemFont(ofSize: 14, weight: .semibold)
                return copy
            }
            clearBtn.configuration = cfg
            clearBtn.layer.cornerRadius = 12
            clearBtn.layer.cornerCurve = .continuous
            clearBtn.clipsToBounds = true
            clearBtn.heightAnchor.constraint(equalToConstant: 38).isActive = true
            clearBtn.accessibilityIdentifier = "eraser.clearPage"
            clearBtn.accessibilityLabel = "清空本页笔迹"
            clearBtn.addAction(UIAction { [weak self] _ in
                self?.onClearCurrentPage?()
            }, for: .touchUpInside)
            stack.addArrangedSubview(clearBtn)
        }

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -16),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    private func configureBadge(_ label: UILabel) {
        label.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        label.textColor = .secondaryLabel
        label.backgroundColor = SFDesignTokens.surfaceSecondary
        label.textAlignment = .center
        label.layer.cornerRadius = 7
        label.layer.cornerCurve = .continuous
        label.clipsToBounds = true
        label.widthAnchor.constraint(greaterThanOrEqualToConstant: 56).isActive = true
        label.heightAnchor.constraint(equalToConstant: 24).isActive = true
    }

    private func refreshPresetSelection() {
        for (val, b) in presetButtons {
            let selected = abs(val - brush.width) < 0.35
            b.backgroundColor = selected
                ? SFDesignTokens.brandAccent.withAlphaComponent(0.14)
                : SFDesignTokens.surfaceSecondary
            b.layer.borderWidth = selected ? 1 : 0
            SFDesignTokens.setBorder(b, color: SFDesignTokens.brandAccent.withAlphaComponent(0.45), width: b.layer.borderWidth)
        }
    }

    private func refreshShapeButtons() {
        for b in chipButtons {
            let active = UInt8(b.tag) == brush.tool.rawValue
            b.backgroundColor = active ? SFDesignTokens.accent.withAlphaComponent(0.18) : SFDesignTokens.surfaceSecondary
            b.tintColor = active ? SFDesignTokens.accent : .label
        }
    }

    private func makeToggleChip(_ title: String, active: Bool, onTap: @escaping (UIButton) -> Void) -> UIButton {
        let b = SFDesignTokens.floatingButton()
        b.setTitle(title, for: .normal)
        b.titleLabel?.font = .systemFont(ofSize: 12, weight: .medium)
        b.layer.cornerRadius = 10
        b.layer.cornerCurve = .continuous
        b.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        styleToggleChip(b, active: active)
        b.addAction(UIAction { [weak b] _ in
            if let b { onTap(b) }
        }, for: .touchUpInside)
        return b
    }

    private func styleToggleChip(_ b: UIButton, active: Bool) {
        b.backgroundColor = active ? SFDesignTokens.accent.withAlphaComponent(0.18) : SFDesignTokens.surfaceSecondary
        b.setTitleColor(active ? SFDesignTokens.accent : .label, for: .normal)
    }

    fileprivate static func uiColor(argb: UInt32) -> UIColor {
        let t = SFColorUtil.rgbaTuple(argb: argb)
        return UIColor(red: CGFloat(t.0), green: CGFloat(t.1), blue: CGFloat(t.2), alpha: 1.0)
    }
}

/// Recessed warm-white / dark micro-grid S-curve live stroke preview slot.
final class BrushStrokePreviewView: UIView {
    private let gridLayer = CAShapeLayer()
    private let strokeLayer = CAShapeLayer()
    private let eraserRingLayer = CAShapeLayer()
    private var currentBrush = SFBrushState()

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        layer.cornerRadius = 12
        layer.cornerCurve = .continuous
        layer.borderWidth = 1

        gridLayer.fillColor = UIColor.clear.cgColor
        gridLayer.lineWidth = 0.5
        layer.addSublayer(gridLayer)

        strokeLayer.fillColor = UIColor.clear.cgColor
        strokeLayer.lineCap = .round
        strokeLayer.lineJoin = .round
        layer.addSublayer(strokeLayer)

        eraserRingLayer.fillColor = UIColor.clear.cgColor
        eraserRingLayer.lineWidth = 1.5
        eraserRingLayer.lineDashPattern = [3, 3]
        eraserRingLayer.isHidden = true
        layer.addSublayer(eraserRingLayer)

        updateColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    func update(brush: SFBrushState) {
        currentBrush = brush
        updateColors()
        setNeedsLayout()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        updateColors()
    }

    private func updateColors() {
        eraserRingLayer.strokeColor = UIColor.secondaryLabel.resolvedColor(with: traitCollection).cgColor
        let isDark = traitCollection.userInterfaceStyle == .dark
        backgroundColor = isDark
            ? UIColor(red: 0.11, green: 0.12, blue: 0.14, alpha: 1.0)
            : UIColor(red: 0.98, green: 0.984, blue: 0.976, alpha: 1.0)
        layer.borderColor = SFDesignTokens.hairlineBorder.resolvedColor(with: traitCollection).cgColor
        gridLayer.strokeColor = (isDark ? UIColor.white : UIColor(red: 0.847, green: 0.867, blue: 0.886, alpha: 1.0))
            .withAlphaComponent(isDark ? 0.08 : 0.45).cgColor
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let gridPath = UIBezierPath()
        let step: CGFloat = 10
        var x: CGFloat = step
        while x < bounds.width {
            gridPath.move(to: CGPoint(x: x, y: 0))
            gridPath.addLine(to: CGPoint(x: x, y: bounds.height))
            x += step
        }
        var y: CGFloat = step
        while y < bounds.height {
            gridPath.move(to: CGPoint(x: 0, y: y))
            gridPath.addLine(to: CGPoint(x: bounds.width, y: y))
            y += step
        }
        gridLayer.path = gridPath.cgPath

        if currentBrush.tool == .eraser {
            strokeLayer.isHidden = true
            eraserRingLayer.isHidden = false
            let d = min(38, max(10, CGFloat(currentBrush.width) * 0.78))
            let rect = CGRect(x: bounds.midX - d * 0.5, y: bounds.midY - d * 0.5, width: d, height: d)
            eraserRingLayer.path = UIBezierPath(ovalIn: rect).cgPath
        } else {
            eraserRingLayer.isHidden = true
            strokeLayer.isHidden = false
            let padX: CGFloat = 18
            let midY = bounds.midY
            let start = CGPoint(x: padX, y: midY + 4)
            let end = CGPoint(x: max(padX + 20, bounds.width - padX), y: midY - 4)
            let c1 = CGPoint(x: start.x + (end.x - start.x) * 0.34, y: midY - 14)
            let c2 = CGPoint(x: start.x + (end.x - start.x) * 0.66, y: midY + 14)
            let curve = UIBezierPath()
            curve.move(to: start)
            curve.addCurve(to: end, controlPoint1: c1, controlPoint2: c2)
            strokeLayer.path = curve.cgPath
            strokeLayer.strokeColor = ToolOptionsBubbleView.uiColor(argb: currentBrush.colorARGB)
                .withAlphaComponent(CGFloat(currentBrush.alpha)).cgColor
            strokeLayer.lineWidth = min(24, max(1, CGFloat(currentBrush.width)))
        }
    }
}

/// Custom 5pt rounded track slider with 20×20 shadowed white thumb.
final class BrushTrackSlider: UIControl, UIPointerInteractionDelegate {
    var minimumValue: Float = 1
    var maximumValue: Float = 20
    var value: Float = 3 { didSet { accessibilityValue = String(format: "%.1f", value); setNeedsLayout() } }
    var activeTrackColor: UIColor = SFDesignTokens.brandAccent { didSet { setNeedsLayout() } }

    private let bgTrack = UIView()
    private let activeTrack = UIView()
    private let thumb = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = true
        accessibilityLabel = "笔刷粗细"
        accessibilityTraits = .adjustable
        accessibilityValue = String(format: "%.1f", value)
        addInteraction(UIPointerInteraction(delegate: self))
        bgTrack.isUserInteractionEnabled = false
        bgTrack.backgroundColor = SFDesignTokens.surfaceSecondary
        bgTrack.layer.cornerRadius = 2.5
        addSubview(bgTrack)

        activeTrack.isUserInteractionEnabled = false
        activeTrack.layer.cornerRadius = 2.5
        addSubview(activeTrack)

        thumb.isUserInteractionEnabled = false
        thumb.backgroundColor = .white
        thumb.layer.cornerRadius = 10
        thumb.layer.shadowColor = UIColor.black.cgColor
        thumb.layer.shadowOpacity = 0.18
        thumb.layer.shadowRadius = 3
        thumb.layer.shadowOffset = CGSize(width: 0, height: 1.5)
        addSubview(thumb)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let pad: CGFloat = 10
        let trackW = max(1, bounds.width - pad * 2)
        let frac = CGFloat((value - minimumValue) / max(0.0001, maximumValue - minimumValue))
        let clamped = max(0, min(1, frac))
        bgTrack.frame = CGRect(x: pad, y: bounds.midY - 2.5, width: trackW, height: 5)
        activeTrack.backgroundColor = activeTrackColor
        activeTrack.frame = CGRect(x: pad, y: bounds.midY - 2.5, width: trackW * clamped, height: 5)
        thumb.frame = CGRect(x: pad + trackW * clamped - 10, y: bounds.midY - 10, width: 20, height: 20)
    }

    override func accessibilityIncrement() { adjust(by: 0.5) }
    override func accessibilityDecrement() { adjust(by: -0.5) }

    private func adjust(by step: Float) {
        let next = min(maximumValue, max(minimumValue, value + step))
        guard isEnabled, next != value else { return }
        value = next
        sendActions(for: .valueChanged)
    }

    func pointerInteraction(_ interaction: UIPointerInteraction, styleFor region: UIPointerRegion) -> UIPointerStyle? {
        UIPointerStyle(shape: .roundedRect(thumb.frame, radius: thumb.bounds.height / 2), constrainedAxes: [])
    }

    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        updateValue(for: touch.location(in: self))
        return true
    }

    override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        updateValue(for: touch.location(in: self))
        return true
    }

    private func updateValue(for pt: CGPoint) {
        let pad: CGFloat = 10
        let trackW = max(1, bounds.width - pad * 2)
        let frac = Float(max(0, min(1, (pt.x - pad) / trackW)))
        value = minimumValue + frac * (maximumValue - minimumValue)
        sendActions(for: .valueChanged)
    }
}

/// Custom 5pt track slider with 3×3 checkerboard background + ink alpha gradient.
final class OpacityGradientSlider: UIControl, UIPointerInteractionDelegate {
    var minimumValue: Float = 0.15
    var maximumValue: Float = 1.0
    var value: Float = 1.0 { didSet { accessibilityValue = String(format: "%.0f%%", value * 100); setNeedsLayout() } }
    var tintColorForGradient: UIColor = SFDesignTokens.brandAccent {
        didSet { updateGradient() }
    }

    private let trackContainer = UIView()
    private let gradientLayer = CAGradientLayer()
    private let thumb = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = true
        accessibilityLabel = "不透明度"
        accessibilityTraits = .adjustable
        accessibilityValue = String(format: "%.0f%%", value * 100)
        addInteraction(UIPointerInteraction(delegate: self))
        trackContainer.isUserInteractionEnabled = false
        trackContainer.clipsToBounds = true
        trackContainer.layer.cornerRadius = 2.5
        trackContainer.backgroundColor = UIColor(patternImage: Self.makeCheckerImage())
        addSubview(trackContainer)

        gradientLayer.startPoint = CGPoint(x: 0, y: 0.5)
        gradientLayer.endPoint = CGPoint(x: 1, y: 0.5)
        trackContainer.layer.addSublayer(gradientLayer)

        thumb.isUserInteractionEnabled = false
        thumb.backgroundColor = .white
        thumb.layer.cornerRadius = 10
        thumb.layer.shadowColor = UIColor.black.cgColor
        thumb.layer.shadowOpacity = 0.18
        thumb.layer.shadowRadius = 3
        thumb.layer.shadowOffset = CGSize(width: 0, height: 1.5)
        addSubview(thumb)
        updateGradient()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.hasDifferentColorAppearance(comparedTo: traitCollection) != false {
            updateGradient()
        }
    }

    private func updateGradient() {
        gradientLayer.colors = [
            tintColorForGradient.withAlphaComponent(0.10).cgColor,
            tintColorForGradient.withAlphaComponent(1.0).cgColor
        ]
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let pad: CGFloat = 10
        let trackW = max(1, bounds.width - pad * 2)
        let frac = CGFloat((value - minimumValue) / max(0.0001, maximumValue - minimumValue))
        let clamped = max(0, min(1, frac))
        trackContainer.frame = CGRect(x: pad, y: bounds.midY - 2.5, width: trackW, height: 5)
        gradientLayer.frame = trackContainer.bounds
        thumb.frame = CGRect(x: pad + trackW * clamped - 10, y: bounds.midY - 10, width: 20, height: 20)
    }

    override func accessibilityIncrement() { adjust(by: 0.05) }
    override func accessibilityDecrement() { adjust(by: -0.05) }

    private func adjust(by step: Float) {
        let next = min(maximumValue, max(minimumValue, value + step))
        guard isEnabled, next != value else { return }
        value = next
        sendActions(for: .valueChanged)
    }

    func pointerInteraction(_ interaction: UIPointerInteraction, styleFor region: UIPointerRegion) -> UIPointerStyle? {
        UIPointerStyle(shape: .roundedRect(thumb.frame, radius: thumb.bounds.height / 2), constrainedAxes: [])
    }

    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        updateValue(for: touch.location(in: self))
        return true
    }

    override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        updateValue(for: touch.location(in: self))
        return true
    }

    private func updateValue(for pt: CGPoint) {
        let pad: CGFloat = 10
        let trackW = max(1, bounds.width - pad * 2)
        let frac = Float(max(0, min(1, (pt.x - pad) / trackW)))
        value = minimumValue + frac * (maximumValue - minimumValue)
        sendActions(for: .valueChanged)
    }

    private static func makeCheckerImage() -> UIImage {
        let size = CGSize(width: 6, height: 6)
        return SFDesignTokens.renderSRGBImage(size: size, scale: 1.0, opaque: true) { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            UIColor(white: 0.80, alpha: 1.0).setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 3, height: 3))
            ctx.fill(CGRect(x: 3, y: 3, width: 3, height: 3))
        } ?? UIImage()
    }
}
