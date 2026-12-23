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

    static func hideInkColors(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: hideInkColorsKey)
    }

    static func setHideInkColors(_ hide: Bool, defaults: UserDefaults = .standard) {
        defaults.set(hide, forKey: hideInkColorsKey)
        NotificationCenter.default.post(name: .sfDockInkColorsVisibilityDidChange, object: nil)
    }
}

/// Draggable pure-UIKit two-page floating tool dock (V11 §16 + V13 §18):
/// - Zero grip handle; 0.28s long-press on capsule border/whitespace/plain buttons/independent `+` drags the group.
/// - Single fixed page-navigation arrow inside main capsule (outside scroll region), flipping ends with page index.
/// - Independent 50×50pt circular glass `+` button 8pt outside main capsule (right when horizontal, bottom when vertical).
/// - Optional `hideInkColors` hides the 3 color dots & turns the post-redo divider into a 3pt ink color indicator.
public final class MovableToolDockView: UIView, UIGestureRecognizerDelegate {
    public enum DockAction {
        case undo, redo, paperSettings, insert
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
    public var windowManagerMenuProvider: (() -> UIMenu)? {
        didSet { refreshWindowManagerButton(openCount: openWindowCount) }
    }

    // Two-glass container (main capsule + independent 50pt circular insert button)
    private let glassHost: UIView
    private let glassContent: UIView
    private let mainGlass = SFGlassMaterialView(interactive: true, shape: .capsule)
    private let insertGlass = SFGlassMaterialView(interactive: true, shape: .capsule)
    private let insertBtn = UIButton(type: .system)
    private let pageNavBtn = UIButton(type: .system)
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
    private var moreBtn: UIButton!
    private var geometryBtn: UIButton!
    private let windowsBtn = UIButton(type: .system)
    private let primaryDivider = UIView()
    private var primaryDivW: NSLayoutConstraint!
    private var primaryDivH: NSLayoutConstraint!
    private let secondaryDivider = UIView()
    private var secondaryDivW: NSLayoutConstraint!
    private var secondaryDivH: NSLayoutConstraint!

    private var page0Views: [UIView] = []
    private var page1Views: [UIView] = []

    // Layout & gesture state
    private var activePlacement: SFDockEdge = .top
    private var currentIsVertical = false
    private var lastFitArea: CGRect = .zero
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

        scroll.showsHorizontalScrollIndicator = false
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

        // Independent 50pt circular '+' insert button
        insertBtn.setImage(
            UIImage(systemName: "plus", withConfiguration: UIImage.SymbolConfiguration(pointSize: 20, weight: .semibold)),
            for: .normal
        )
        insertBtn.tintColor = SFDesignTokens.brandAccent
        insertBtn.backgroundColor = .clear
        SFDesignTokens.applyIconInteraction(to: insertBtn, tooltip: "插入到画布")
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
        applyInkColorsVisibility()
        refreshMoreMenu()
        updateActiveHighlight()
        superview?.setNeedsLayout()
    }

    public func setToolPage(_ page: ToolPage, animated: Bool = true) {
        guard currentPage != page else { return }
        if page == .secondary && page1Views.isEmpty { return }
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

        let hasArrow = !page1Views.isEmpty
        let arrowPad: CGFloat = hasArrow ? Self.arrowExtent : Self.endPadding
        let mainOverhead = Self.endPadding + arrowPad
        let extent = stack.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)

        let mainLength: CGFloat
        let groupFrame: CGRect
        if vertical {
            let availH = max(114, zone.height - topOffset - (placement == .right ? avoidBottomRight : avoidBottomLeft))
            let maxMain = max(56, availH - Self.groupGap - Self.insertSize)
            mainLength = min(extent.height + mainOverhead, maxMain)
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
            mainLength = min(extent.width + mainOverhead, maxMain)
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
        layoutInternalGlass(mainLength: mainLength, extent: extent, hasArrow: hasArrow, vertical: vertical)
        if axisChanged {
            updateActiveHighlight()
        }
    }

    private func layoutInternalGlass(mainLength: CGFloat, extent: CGSize, hasArrow: Bool, vertical: Bool) {
        let onStartSide = (currentPage == .secondary)
        let arrowPad = hasArrow ? Self.arrowExtent : Self.endPadding

        if vertical {
            mainGlass.frame = CGRect(x: 0, y: 0, width: 56, height: mainLength)
            insertGlass.frame = CGRect(
                x: (56 - Self.insertSize) * 0.5,
                y: mainLength + Self.groupGap,
                width: Self.insertSize,
                height: Self.insertSize
            )
            pageNavBtn.isHidden = !hasArrow
            if hasArrow {
                let arrowY = onStartSide ? 0 : mainLength - Self.arrowExtent
                pageNavBtn.frame = CGRect(x: 6, y: arrowY, width: 44, height: Self.arrowExtent)
            }
            let scrollStart = onStartSide ? arrowPad : Self.endPadding
            let scrollEnd = onStartSide ? Self.endPadding : arrowPad
            scroll.frame = CGRect(x: 6, y: scrollStart, width: 44, height: max(0, mainLength - scrollStart - scrollEnd))
        } else {
            mainGlass.frame = CGRect(x: 0, y: 0, width: mainLength, height: 50)
            insertGlass.frame = CGRect(
                x: mainLength + Self.groupGap,
                y: 0,
                width: Self.insertSize,
                height: Self.insertSize
            )
            pageNavBtn.isHidden = !hasArrow
            if hasArrow {
                let arrowX = onStartSide ? 0 : mainLength - Self.arrowExtent
                pageNavBtn.frame = CGRect(x: arrowX, y: 3, width: Self.arrowExtent, height: 44)
            }
            let scrollStart = onStartSide ? arrowPad : Self.endPadding
            let scrollEnd = onStartSide ? Self.endPadding : arrowPad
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

        // Page 0: Undo/Redo | Indicator | Pen/Pencil/Highlighter/Eraser/Lasso | Divider | 3 Colors | More | Windows
        var p0: [UIView] = [undoBtn, redoBtn, primaryDivider]
        for tool in [SFToolType.pen, .pencil, .highlighter, .eraser, .lasso] {
            let btn = makeIconBtn(symbol: tool.sfSymbolName, tint: .label, label: tool.displayName) { [weak self] in
                self?.selectTool(tool)
            }
            if tool == .pen { btn.menu = makeNibMenu() }
            else if tool == .pencil { btn.menu = makePencilGradeMenu() }
            else if tool == .eraser { btn.menu = makeEraserMenu() }
            if btn.menu != nil { btn.accessibilityHint = "长按选择选项" }
            toolButtons[tool] = btn
            p0.append(btn)
        }
        p0.append(secondaryDivider)

        for (name, argb) in [("黑色", UInt32(0xFF0F172A)), ("蓝色", UInt32(0xFF1D4ED8)), ("红色", UInt32(0xFFDC2626))] {
            let button = makeColorDotButton(name: name, argb: argb)
            colorButtons[argb] = button
            colorButtonList.append(button)
            p0.append(button)
        }

        // Page 1: Geometry | Laser | Pointer | Hand | Text | PaperSettings | (shared More & Windows)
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

        moreBtn = UIButton(type: .system)
        moreBtn.setImage(UIImage(systemName: "ellipsis"), for: .normal)
        moreBtn.setPreferredSymbolConfiguration(SFDesignTokens.actionSymbolConfiguration, forImageIn: .normal)
        moreBtn.tintColor = .label
        SFDesignTokens.applyIconInteraction(to: moreBtn, tooltip: "更多书写工具")
        moreBtn.widthAnchor.constraint(equalToConstant: 44).isActive = true
        moreBtn.heightAnchor.constraint(equalToConstant: 44).isActive = true
        moreBtn.showsMenuAsPrimaryAction = true
        refreshMoreMenu()

        windowsBtn.setImage(UIImage(systemName: "rectangle.stack", withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold)), for: .normal)
        windowsBtn.tintColor = SFDesignTokens.brandAccent
        SFDesignTokens.applyIconInteraction(to: windowsBtn, tooltip: "浮窗管理")
        windowsBtn.showsMenuAsPrimaryAction = true
        windowsBtn.widthAnchor.constraint(equalToConstant: 44).isActive = true
        windowsBtn.heightAnchor.constraint(equalToConstant: 44).isActive = true
        windowsBtn.isHidden = true

        page0Views = p0
        page1Views = [geometryBtn, laserBtn, pointerBtn, handBtn, textBtn, paperBtn]
    }

    private func makeToolBtn(_ tool: SFToolType) -> UIButton {
        let btn = makeIconBtn(symbol: tool.sfSymbolName, tint: .label, label: tool.displayName) { [weak self] in
            self?.selectTool(tool)
        }
        toolButtons[tool] = btn
        return btn
    }

    private func makeColorDotButton(name: String, argb: UInt32) -> UIButton {
        let button = UIButton(type: .system)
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
            let base = self.currentPage == .primary ? self.page0Views : self.page1Views
            for v in base {
                self.stack.addArrangedSubview(v)
            }
            self.stack.addArrangedSubview(self.moreBtn)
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

        moreBtn?.viewWithTag(2027)?.backgroundColor = .clear
        moreBtn?.tintColor = (currentPage == .primary && geoActive) ? SFDesignTokens.accent : .label
    }

    // MARK: - Gestures: Long-press Drag (0.28s) & Swipe-to-Page (36pt)

    private func isProtectedMenuView(_ view: UIView?) -> Bool {
        var cur = view
        while let v = cur, v !== self {
            if v === moreBtn || v === windowsBtn || v === geometryBtn { return true }
            if v === toolButtons[.pen] || v === toolButtons[.pencil] || v === toolButtons[.eraser] { return true }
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
            return !page1Views.isEmpty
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
        guard !isDragging, !swipeConsumed, !page1Views.isEmpty else { return }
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

    private func toggleOptionsBubble(for tool: SFToolType) {
        var responder: UIResponder? = self
        while responder != nil && !(responder is UIViewController) { responder = responder?.next }
        guard let presenter = responder as? UIViewController,
              let anchor = tool.isGeometry ? (currentPage == .secondary ? geometryBtn : moreBtn) : toolButtons[tool] else { return }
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
        let title = tool.isGeometry ? "几何图形选项" : "\(tool.displayName)设置"
        let controller = SFGlassPanelController(title: title, content: bubble, width: 384, source: anchor)
        optionsBubble = bubble
        optionsController = controller
        optionsAnchorTool = tool
        presenter.present(controller, animated: true)
    }

    private func refreshMoreMenu() {
        moreBtn?.menu = UIMenu(children: [
            makeGeometryMenu()
        ] + [SFToolType.laser, .pointer, .hand, .text].map { tool in
            UIAction(title: tool.displayName, image: UIImage(systemName: tool.sfSymbolName)) { [weak self] _ in
                self?.selectTool(tool)
            }
        } + [
            UIAction(
                title: "隐藏工具坞色点",
                image: UIImage(systemName: "circle"),
                state: hideInkColors ? .on : .off
            ) { [weak self] _ in
                guard let self else { return }
                SFDockPreferences.setHideInkColors(!self.hideInkColors)
            },
            UIAction(title: "纸张与常用色", image: UIImage(systemName: "slider.horizontal.3")) { [weak self] _ in
                self?.onAction?(.paperSettings)
            }
        ])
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
        UIMenu(title: "橡皮模式", children: SFEraserMode.allCases.map { m in
            UIAction(title: m.displayName, state: brush.eraserMode == m.rawValue ? .on : .off) { [weak self] _ in
                guard let self else { return }
                self.brush.tool = .eraser
                self.brush.eraserMode = m.rawValue
                self.selectTool(self.brush.tool)
            }
        })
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
        let b = UIButton(type: .system)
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

/// Controls inside the shared glass palette.
final class ToolOptionsBubbleView: UIView {
    var onBrushChanged: ((SFBrushState) -> Void)?

    private var brush: SFBrushState
    private let tool: SFToolType
    private let widthLabel = UILabel()
    private let alphaLabel = UILabel()
    private var chipButtons: [UIButton] = []

    init(tool: SFToolType, brush: SFBrushState) {
        self.tool = tool
        self.brush = brush
        super.init(frame: .zero)

        backgroundColor = .clear

        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        if tool == .pen {
            let seg = UISegmentedControl(items: SFPenNibStyle.allCases.map(\.displayName))
            seg.selectedSegmentIndex = Int(brush.nibStyle.rawValue)
            seg.addAction(UIAction { [weak self] _ in
                guard let self, let nib = SFPenNibStyle(rawValue: UInt8(seg.selectedSegmentIndex)) else { return }
                self.brush.nibStyle = nib
                self.onBrushChanged?(self.brush)
            }, for: .valueChanged)
            stack.addArrangedSubview(seg)
        } else if tool == .pencil {
            let seg = UISegmentedControl(items: SFPencilGrade.allCases.map(\.displayName))
            seg.selectedSegmentIndex = Int(brush.pencilGrade)
            seg.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                self.brush.pencilGrade = UInt8(seg.selectedSegmentIndex)
                self.onBrushChanged?(self.brush)
            }, for: .valueChanged)
            stack.addArrangedSubview(seg)
        } else if tool == .eraser {
            let seg = UISegmentedControl(items: SFEraserMode.allCases.map(\.displayName))
            seg.selectedSegmentIndex = Int(brush.eraserMode)
            seg.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                self.brush.eraserMode = UInt8(seg.selectedSegmentIndex)
                self.onBrushChanged?(self.brush)
            }, for: .valueChanged)
            stack.addArrangedSubview(seg)
        } else if tool.isGeometry {
            let shapes: [SFToolType] = [.line, .arrow, .rect, .oval, .triangle, .axes]
            let row = UIStackView()
            row.spacing = 4
            row.distribution = .fillEqually
            for shape in shapes {
                let b = UIButton(type: .system)
                b.setImage(UIImage(systemName: shape.sfSymbolName), for: .normal)
                b.accessibilityLabel = shape.displayName
                b.layer.cornerRadius = 8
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

        widthLabel.font = .preferredFont(forTextStyle: .footnote)
        widthLabel.adjustsFontForContentSizeCategory = true
        widthLabel.textColor = .secondaryLabel
        let widthSlider = UISlider()
        widthSlider.accessibilityLabel = "粗细"
        if tool == .eraser {
            widthSlider.minimumValue = 6; widthSlider.maximumValue = 48
        } else if tool == .highlighter {
            widthSlider.minimumValue = 8; widthSlider.maximumValue = 36
        } else {
            widthSlider.minimumValue = 1; widthSlider.maximumValue = 20
        }
        widthSlider.value = max(widthSlider.minimumValue, min(widthSlider.maximumValue, brush.width))
        widthLabel.text = String(format: "粗细：%.1f", widthSlider.value)
        widthSlider.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.brush.width = widthSlider.value
            self.widthLabel.text = String(format: "粗细：%.1f", widthSlider.value)
            self.onBrushChanged?(self.brush)
        }, for: .valueChanged)
        stack.addArrangedSubview(widthLabel)
        stack.addArrangedSubview(widthSlider)

        if tool != .eraser {
            alphaLabel.font = .preferredFont(forTextStyle: .footnote)
            alphaLabel.adjustsFontForContentSizeCategory = true
            alphaLabel.textColor = .secondaryLabel
            let alphaSlider = UISlider()
            alphaSlider.accessibilityLabel = "不透明度"
            alphaSlider.minimumValue = 0.15
            alphaSlider.maximumValue = 1.0
            alphaSlider.value = max(0.15, min(1.0, brush.alpha))
            alphaLabel.text = "不透明度：\(Int((alphaSlider.value * 100).rounded()))%"
            alphaSlider.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                self.brush.alpha = alphaSlider.value
                self.alphaLabel.text = "不透明度：\(Int((alphaSlider.value * 100).rounded()))%"
                self.onBrushChanged?(self.brush)
            }, for: .valueChanged)
            stack.addArrangedSubview(alphaLabel)
            stack.addArrangedSubview(alphaSlider)
        }

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    private func refreshShapeButtons() {
        for b in chipButtons {
            let active = UInt8(b.tag) == brush.tool.rawValue
            b.backgroundColor = active ? SFDesignTokens.accent.withAlphaComponent(0.18) : .tertiarySystemGroupedBackground
            b.tintColor = active ? SFDesignTokens.accent : .label
        }
    }

    private func makeToggleChip(_ title: String, active: Bool, onTap: @escaping (UIButton) -> Void) -> UIButton {
        let b = UIButton(type: .system)
        b.setTitle(title, for: .normal)
        b.titleLabel?.font = .systemFont(ofSize: 12, weight: .medium)
        b.layer.cornerRadius = 8
        b.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        styleToggleChip(b, active: active)
        b.addAction(UIAction { _ in onTap(b) }, for: .touchUpInside)
        return b
    }

    private func styleToggleChip(_ b: UIButton, active: Bool) {
        b.backgroundColor = active ? SFDesignTokens.accent.withAlphaComponent(0.18) : .tertiarySystemGroupedBackground
        b.setTitleColor(active ? SFDesignTokens.accent : .label, for: .normal)
    }
}
