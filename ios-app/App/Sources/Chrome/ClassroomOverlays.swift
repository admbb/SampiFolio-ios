import UIKit
import SFModel
import SFUIKitDesign
import SFCalculatorFeature

/// Renders interactive pure-UIKit canvas overlays aligned pixel-locked with world coordinates:
/// Text cards, Image/GeoGebra snapshot cards, Graph cards, Study Tape Masks, and Lasso action bar.
final class GeoGebraBadgeButton: UIButton {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let dx = max(0, (36 - bounds.width) * 0.5)
        let dy = max(0, (32 - bounds.height) * 0.5)
        return bounds.insetBy(dx: -dx, dy: -dy).contains(point)
    }
}

final class GeoGebraCardView: UIView {
    let imageView = UIImageView()
    let badgeButton = GeoGebraBadgeButton(type: .system)
    var allowBodyHit = false

    init(image: UIImage?, title: String) {
        super.init(frame: .zero)
        backgroundColor = SFDesignTokens.surfaceElevated
        layer.borderWidth = 1
        layer.borderColor = SFDesignTokens.hairlineBorder.cgColor

        imageView.image = image
        imageView.contentMode = .scaleAspectFit
        imageView.accessibilityLabel = title.isEmpty ? "GeoGebra 卡片" : title
        imageView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(imageView)

        var cfg = UIButton.Configuration.filled()
        cfg.title = title.isEmpty ? "GeoGebra" : title
        cfg.image = UIImage(
            systemName: "arrow.up.forward.app",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
        )
        cfg.imagePlacement = .trailing
        cfg.imagePadding = 3
        cfg.baseBackgroundColor = UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 0.14, green: 0.16, blue: 0.20, alpha: 0.88)
                : UIColor(red: 0.97, green: 0.973, blue: 0.965, alpha: 0.90)
        }
        cfg.baseForegroundColor = UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? .white
                : UIColor(red: 0x1D / 255.0, green: 0x27 / 255.0, blue: 0x3B / 255.0, alpha: 1.0)
        }
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 3, leading: 8, bottom: 3, trailing: 7)
        cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 11, weight: .semibold)
            return out
        }
        badgeButton.configuration = cfg
        badgeButton.layer.cornerRadius = 12
        badgeButton.layer.cornerCurve = .continuous
        badgeButton.clipsToBounds = true
        badgeButton.layer.borderWidth = 0.5
        badgeButton.layer.borderColor = SFDesignTokens.hairlineBorder.cgColor
        badgeButton.accessibilityLabel = "打开 GeoGebra 编辑"
        badgeButton.translatesAutoresizingMaskIntoConstraints = false
        addSubview(badgeButton)

        NSLayoutConstraint.activate([
            imageView.topAnchor.constraint(equalTo: topAnchor),
            imageView.bottomAnchor.constraint(equalTo: bottomAnchor),
            imageView.leadingAnchor.constraint(equalTo: leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: trailingAnchor),
            badgeButton.heightAnchor.constraint(equalToConstant: 24),
            badgeButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            badgeButton.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.hasDifferentColorAppearance(comparedTo: traitCollection) == true {
            badgeButton.layer.borderColor = SFDesignTokens.hairlineBorder.resolvedColor(with: traitCollection).cgColor
            if layer.borderWidth <= 1.1 {
                layer.borderColor = SFDesignTokens.hairlineBorder.resolvedColor(with: traitCollection).cgColor
            }
        }
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden, alpha > 0.01, isUserInteractionEnabled else { return nil }
        let badgePt = convert(point, to: badgeButton)
        if badgeButton.point(inside: badgePt, with: event) {
            return badgeButton
        }
        guard allowBodyHit else { return nil }
        return super.hitTest(point, with: event)
    }
}

final class CanvasOverlayLayerView: UIView {
    private var cards: [OverlayCard] = []
    private var cardViews: [UIView] = []
    var onEdit: ((Int) -> Void)?
    var onEditGeoGebraCard: ((Int, SFGeoGebraCard) -> Void)?
    var onDuplicate: ((Int) -> Void)?
    var onScale: ((Int, CGFloat) -> Void)?
    var onDelete: ((Int) -> Void)?
    var onChange: ((Int, OverlayCard) -> Void)?
    var editingCards = false {
        didSet {
            updateInteractions()
            if !canEditCards { selectedCardIndex = nil }
        }
    }
    /// Enables 1-finger card selection/dragging independently of the pointer tool (V14 §20.1).
    var fingerObjectEditingEnabled = false {
        didSet {
            updateInteractions()
            if !canEditCards { selectedCardIndex = nil }
        }
    }
    private var canEditCards: Bool { editingCards || fingerObjectEditingEnabled }
    var lassoScreenRect: CGRect? {
        didSet { updateLassoBar() }
    }

    var onDeleteSelection: (() -> Void)?
    var onMoveSelection: ((CGFloat, CGFloat) -> Void)?
    var onScaleSelection: ((CGFloat) -> Void)?
    var onBeginTransformSelection: (() -> Void)?
    var onPreviewTransformSelection: ((_ dxWorld: CGFloat, _ dyWorld: CGFloat, _ scale: CGFloat, _ anchorWorld: CGPoint) -> Void)?
    var onCommitTransformSelection: ((_ cancel: Bool) -> Void)?
    var onDuplicateSelection: (() -> Void)?
    var onClearSelection: (() -> Void)?
    var onOcrTextSelection: (() -> Void)?
    var onOcrFormulaSelection: (() -> Void)?
    var onAskAISelection: (() -> Void)?
    var onMaskSelection: (() -> Void)?

    private enum LassoCorner: Int, CaseIterable {
        case topLeft = 0
        case topRight = 1
        case bottomLeft = 2
        case bottomRight = 3
    }

    private let lassoBox = UIView()
    private let lassoBar = SFFloatingPillView(axis: .horizontal)
    private let lassoRow = UIStackView()
    private var lassoCornerHandles: [LassoCorner: UIView] = [:]
    private var lassoResizeStartFrame = CGRect.zero
    private var lassoMoveStartFrame = CGRect.zero
    private var lassoTransformAnchorWorld = CGPoint.zero
    private var isDraggingLasso = false
    private let cardBar = SFFloatingPillView(axis: .horizontal)
    private let cEdit = UIButton(type: .system)
    private let cTapeToggle = UIButton(type: .system)
    private var selectedCardIndex: Int? {
        didSet { updateCardBar() }
    }
    private var original = CGRect.zero
    private var lastScale: CGFloat = 1.0
    private var lastWorldOrigin: CGPoint = .zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = true

        lassoBox.layer.borderColor = SFDesignTokens.accent.withAlphaComponent(0.8).cgColor
        lassoBox.layer.borderWidth = 1.4
        lassoBox.layer.cornerRadius = 8
        lassoBox.layer.cornerCurve = .continuous
        lassoBox.backgroundColor = SFDesignTokens.accent.withAlphaComponent(0.055)
        lassoBox.isHidden = true
        lassoBox.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(moveLasso(_:))))
        lassoBar.translatesAutoresizingMaskIntoConstraints = true
        addSubview(lassoBox)

        for corner in LassoCorner.allCases {
            let handle = UIView()
            handle.backgroundColor = .clear
            handle.isHidden = true
            handle.tag = corner.rawValue
            handle.accessibilityLabel = "拖动等比缩放选区"
            handle.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(resizeLasso(_:))))

            let dot = UIView()
            dot.backgroundColor = SFDesignTokens.surfaceElevated
            dot.layer.cornerRadius = 5
            dot.layer.borderWidth = 1.5
            dot.layer.borderColor = SFDesignTokens.accent.resolvedColor(with: traitCollection).cgColor
            dot.layer.shadowColor = UIColor.black.cgColor
            dot.layer.shadowOpacity = 0.2
            dot.layer.shadowRadius = 2.5
            dot.layer.shadowOffset = CGSize(width: 0, height: 1)
            dot.isUserInteractionEnabled = false
            dot.translatesAutoresizingMaskIntoConstraints = false
            handle.addSubview(dot)
            NSLayoutConstraint.activate([
                dot.centerXAnchor.constraint(equalTo: handle.centerXAnchor),
                dot.centerYAnchor.constraint(equalTo: handle.centerYAnchor),
                dot.widthAnchor.constraint(equalToConstant: 10),
                dot.heightAnchor.constraint(equalToConstant: 10)
            ])
            addSubview(handle)
            lassoCornerHandles[corner] = handle
        }

        // Minimal 3-group, 8-icon-only lassoBar (V16 §V): ZERO text titles, ZERO scroll, single pill.
        let iconCfg = UIImage.SymbolConfiguration(pointSize: 15, weight: .medium)
        func makeLassoIconButton(
            symbol: String,
            tint: UIColor,
            label: String,
            action: (() -> Void)? = nil
        ) -> UIButton {
            let b = UIButton(type: .system)
            SFDesignTokens.applyIconInteraction(to: b, tooltip: label)
            var cfg = UIButton.Configuration.plain()
            cfg.image = UIImage(systemName: symbol, withConfiguration: iconCfg)
            cfg.baseForegroundColor = tint
            cfg.cornerStyle = .capsule
            cfg.contentInsets = .zero
            b.configuration = cfg
            b.configurationUpdateHandler = { btn in
                guard var c = btn.configuration else { return }
                c.background.backgroundColor = btn.isHighlighted ? SFDesignTokens.surfaceSecondary : .clear
                btn.configuration = c
            }
            b.widthAnchor.constraint(equalToConstant: 36).isActive = true
            b.heightAnchor.constraint(equalToConstant: 36).isActive = true
            if let action {
                b.addAction(UIAction { _ in action() }, for: .touchUpInside)
            }
            return b
        }
        func makeLassoGroup(_ buttons: [UIView]) -> UIStackView {
            let group = UIStackView(arrangedSubviews: buttons)
            group.axis = .horizontal
            group.alignment = .center
            group.spacing = 2
            return group
        }
        func makeLassoDivider() -> UIView {
            let wrap = UIView()
            wrap.translatesAutoresizingMaskIntoConstraints = false
            let line = UIView()
            line.backgroundColor = UIColor.separator.withAlphaComponent(0.35)
            line.translatesAutoresizingMaskIntoConstraints = false
            wrap.addSubview(line)
            NSLayoutConstraint.activate([
                wrap.widthAnchor.constraint(equalToConstant: 13), // 6pt + 1pt + 6pt
                wrap.heightAnchor.constraint(equalToConstant: 16),
                line.centerXAnchor.constraint(equalTo: wrap.centerXAnchor),
                line.centerYAnchor.constraint(equalTo: wrap.centerYAnchor),
                line.widthAnchor.constraint(equalToConstant: 1),
                line.heightAnchor.constraint(equalToConstant: 16)
            ])
            return wrap
        }

        // Group 1: AI & OCR (sole brandAccent highlight on sparkles)
        let askAI = makeLassoIconButton(symbol: "sparkles", tint: SFDesignTokens.brandAccent, label: "AI 解答") { [weak self] in
            self?.onAskAISelection?()
        }
        let toFormula = makeLassoIconButton(symbol: "function", tint: .label, label: "转公式") { [weak self] in
            self?.onOcrFormulaSelection?()
        }
        let toText = makeLassoIconButton(symbol: "text.viewfinder", tint: .label, label: "转文字") { [weak self] in
            self?.onOcrTextSelection?()
        }

        // Group 2: Canvas editing
        let maskBtn = makeLassoIconButton(symbol: "eye.slash", tint: .label, label: "加胶带遮盖") { [weak self] in
            self?.onMaskSelection?()
        }
        let dupBtn = makeLassoIconButton(symbol: "doc.on.doc", tint: .label, label: "复制") { [weak self] in
            self?.onDuplicateSelection?()
        }
        let moreLassoBtn = makeLassoIconButton(symbol: "ellipsis", tint: .label, label: "更多选区调整")
        moreLassoBtn.showsMenuAsPrimaryAction = true
        moreLassoBtn.menu = UIMenu(children: [
            UIAction(title: "放大选区", image: UIImage(systemName: "plus.magnifyingglass")) { [weak self] _ in
                self?.onScaleSelection?(1.16)
            },
            UIAction(title: "缩小选区", image: UIImage(systemName: "minus.magnifyingglass")) { [weak self] _ in
                self?.onScaleSelection?(0.86)
            },
            UIAction(title: "向右微移") { [weak self] _ in
                self?.onMoveSelection?(40, 0)
            },
            UIAction(title: "向下微移") { [weak self] _ in
                self?.onMoveSelection?(0, 40)
            }
        ])

        // Group 3: Delete & dismiss
        let delBtn = makeLassoIconButton(symbol: "trash", tint: .systemRed, label: "删除") { [weak self] in
            self?.onDeleteSelection?()
        }
        let closeBtn = makeLassoIconButton(symbol: "xmark", tint: .secondaryLabel, label: "取消选择") { [weak self] in
            self?.onClearSelection?()
        }

        lassoRow.axis = .horizontal
        lassoRow.alignment = .center
        lassoRow.spacing = 0
        lassoRow.isLayoutMarginsRelativeArrangement = true
        lassoRow.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 2, bottom: 0, trailing: 2)
        [
            makeLassoGroup([askAI, toFormula, toText]),
            makeLassoDivider(),
            makeLassoGroup([maskBtn, dupBtn, moreLassoBtn]),
            makeLassoDivider(),
            makeLassoGroup([delBtn, closeBtn])
        ].forEach { lassoRow.addArrangedSubview($0) }
        lassoBar.contentStack.spacing = 0
        lassoBar.contentStack.addArrangedSubview(lassoRow)
        lassoBar.isHidden = true
        addSubview(lassoBar)

        // Floating pure-icon card action pill matching lassoBar (36×36 SF Symbols, zero text, 44 pt tall).
        func makeCardIconButton(
            symbol: String,
            tint: UIColor,
            label: String,
            action: (() -> Void)? = nil
        ) -> UIButton {
            let b = UIButton(type: .system)
            SFDesignTokens.applyIconInteraction(to: b, tooltip: label)
            var cfg = UIButton.Configuration.plain()
            cfg.image = UIImage(systemName: symbol, withConfiguration: iconCfg)
            cfg.baseForegroundColor = tint
            cfg.cornerStyle = .capsule
            cfg.contentInsets = .zero
            b.configuration = cfg
            b.configurationUpdateHandler = { btn in
                guard var c = btn.configuration else { return }
                c.background.backgroundColor = btn.isHighlighted ? SFDesignTokens.surfaceSecondary : .clear
                btn.configuration = c
            }
            b.widthAnchor.constraint(equalToConstant: 36).isActive = true
            b.heightAnchor.constraint(equalToConstant: 36).isActive = true
            if let action {
                b.addAction(UIAction { _ in action() }, for: .touchUpInside)
            }
            return b
        }

        cardBar.accessibilityIdentifier = "overlay.cardBar"
        cardBar.translatesAutoresizingMaskIntoConstraints = true
        cardBar.contentStack.spacing = 2

        var tapeCfg = UIButton.Configuration.plain()
        tapeCfg.image = UIImage(systemName: "eye", withConfiguration: iconCfg)
        tapeCfg.baseForegroundColor = .systemOrange
        tapeCfg.cornerStyle = .capsule
        tapeCfg.contentInsets = .zero
        cTapeToggle.configuration = tapeCfg
        cTapeToggle.configurationUpdateHandler = { btn in
            guard var c = btn.configuration else { return }
            c.background.backgroundColor = btn.isHighlighted ? SFDesignTokens.surfaceSecondary : .clear
            btn.configuration = c
        }
        cTapeToggle.widthAnchor.constraint(equalToConstant: 36).isActive = true
        cTapeToggle.heightAnchor.constraint(equalToConstant: 36).isActive = true
        SFDesignTokens.applyIconInteraction(to: cTapeToggle, tooltip: "揭晓遮盖")
        cTapeToggle.isHidden = true
        cTapeToggle.addAction(UIAction { [weak self] _ in
            guard let self, let i = self.selectedCardIndex, self.cards.indices.contains(i),
                  case .tape(var tape) = self.cards[i] else { return }
            tape.revealed.toggle()
            self.onChange?(i, .tape(tape))
        }, for: .touchUpInside)

        var editCfg = UIButton.Configuration.plain()
        editCfg.image = UIImage(systemName: "square.and.pencil", withConfiguration: iconCfg)
        editCfg.baseForegroundColor = .label
        editCfg.cornerStyle = .capsule
        editCfg.contentInsets = .zero
        cEdit.configuration = editCfg
        cEdit.configurationUpdateHandler = { btn in
            guard var c = btn.configuration else { return }
            c.background.backgroundColor = btn.isHighlighted ? SFDesignTokens.surfaceSecondary : .clear
            btn.configuration = c
        }
        cEdit.widthAnchor.constraint(equalToConstant: 36).isActive = true
        cEdit.heightAnchor.constraint(equalToConstant: 36).isActive = true
        SFDesignTokens.applyIconInteraction(to: cEdit, tooltip: "编辑")
        cEdit.addAction(UIAction { [weak self] _ in
            guard let i = self?.selectedCardIndex else { return }
            self?.selectedCardIndex = nil
            self?.onEdit?(i)
        }, for: .touchUpInside)

        let cDup = makeCardIconButton(symbol: "doc.on.doc", tint: .label, label: "复制卡片") { [weak self] in
            guard let i = self?.selectedCardIndex else { return }
            self?.onDuplicate?(i)
            self?.selectedCardIndex = nil
        }
        let cUp = makeCardIconButton(symbol: "plus.magnifyingglass", tint: .label, label: "放大卡片") { [weak self] in
            guard let i = self?.selectedCardIndex else { return }
            self?.onScale?(i, 1.16)
        }
        let cDown = makeCardIconButton(symbol: "minus.magnifyingglass", tint: .label, label: "缩小卡片") { [weak self] in
            guard let i = self?.selectedCardIndex else { return }
            self?.onScale?(i, 0.86)
        }
        let cDel = makeCardIconButton(symbol: "trash", tint: .systemRed, label: "删除卡片") { [weak self] in
            guard let i = self?.selectedCardIndex else { return }
            self?.selectedCardIndex = nil
            self?.onDelete?(i)
        }
        let cClose = makeCardIconButton(symbol: "xmark", tint: .secondaryLabel, label: "取消选中") { [weak self] in
            self?.selectedCardIndex = nil
        }

        [cTapeToggle, cEdit, cDup, cUp, cDown, cDel, cClose].forEach { cardBar.contentStack.addArrangedSubview($0) }
        cardBar.isHidden = true
        addSubview(cardBar)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    // Pass touches through empty canvas areas AND let Apple Pencil write straight through cards (V14 §20.1).
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        guard hit !== self else { return nil }
        if let touches = event?.allTouches, !touches.isEmpty, touches.allSatisfy({ $0.type == .pencil }) {
            let isActionChrome = hit.map { v in
                v is GeoGebraBadgeButton
                    || v.isDescendant(of: cardBar)
                    || v.isDescendant(of: lassoBar)
                    || lassoCornerHandles.values.contains(where: { v.isDescendant(of: $0) })
            } ?? false
            if !isActionChrome { return nil }
        }
        return hit
    }

    @discardableResult
    func deselectAll() -> Bool {
        guard selectedCardIndex != nil else { return false }
        selectedCardIndex = nil
        return true
    }

    private func screenToWorld(_ p: CGPoint) -> CGPoint {
        let s = max(0.001, lastScale)
        return CGPoint(x: (p.x - lastWorldOrigin.x) / s, y: (p.y - lastWorldOrigin.y) / s)
    }

    private func layoutCornerHandles(around rect: CGRect, hidden: Bool) {
        let pts: [LassoCorner: CGPoint] = [
            .topLeft: CGPoint(x: rect.minX, y: rect.minY),
            .topRight: CGPoint(x: rect.maxX, y: rect.minY),
            .bottomLeft: CGPoint(x: rect.minX, y: rect.maxY),
            .bottomRight: CGPoint(x: rect.maxX, y: rect.maxY)
        ]
        for (corner, handle) in lassoCornerHandles {
            handle.isHidden = hidden
            handle.bounds = CGRect(x: 0, y: 0, width: 40, height: 40)
            if let pt = pts[corner] {
                handle.center = pt
            }
        }
    }

    @objc private func moveLasso(_ gesture: UIPanGestureRecognizer) {
        guard let rect = lassoScreenRect else { return }
        let t = gesture.translation(in: self)
        let s = max(0.001, lastScale)
        switch gesture.state {
        case .began:
            isDraggingLasso = true
            lassoMoveStartFrame = rect
            lassoBar.isHidden = true
            onBeginTransformSelection?()
        case .changed:
            let moved = lassoMoveStartFrame.offsetBy(dx: t.x, dy: t.y)
            lassoBox.frame = moved
            layoutCornerHandles(around: moved, hidden: false)
            onPreviewTransformSelection?(t.x / s, t.y / s, 1.0, screenToWorld(CGPoint(x: lassoMoveStartFrame.midX, y: lassoMoveStartFrame.midY)))
        case .ended:
            isDraggingLasso = false
            if onCommitTransformSelection != nil {
                onCommitTransformSelection?(false)
            } else {
                onMoveSelection?(t.x / s, t.y / s)
            }
        default:
            isDraggingLasso = false
            if onCommitTransformSelection != nil {
                onCommitTransformSelection?(true)
            }
            updateLassoBar()
        }
    }

    @objc private func resizeLasso(_ gesture: UIPanGestureRecognizer) {
        guard let rect = lassoScreenRect,
              let cornerRaw = gesture.view?.tag,
              let corner = LassoCorner(rawValue: cornerRaw) else { return }
        switch gesture.state {
        case .began:
            isDraggingLasso = true
            lassoResizeStartFrame = rect
            lassoBar.isHidden = true
            let anchorScreen: CGPoint
            switch corner {
            case .topLeft: anchorScreen = CGPoint(x: rect.maxX, y: rect.maxY)
            case .topRight: anchorScreen = CGPoint(x: rect.minX, y: rect.maxY)
            case .bottomLeft: anchorScreen = CGPoint(x: rect.maxX, y: rect.minY)
            case .bottomRight: anchorScreen = CGPoint(x: rect.minX, y: rect.minY)
            }
            lassoTransformAnchorWorld = screenToWorld(anchorScreen)
            onBeginTransformSelection?()
        case .changed:
            let p = gesture.location(in: self)
            let start = lassoResizeStartFrame
            let anchor: CGPoint
            let rawW: CGFloat
            let rawH: CGFloat
            switch corner {
            case .topLeft:
                anchor = CGPoint(x: start.maxX, y: start.maxY)
                rawW = anchor.x - p.x
                rawH = anchor.y - p.y
            case .topRight:
                anchor = CGPoint(x: start.minX, y: start.maxY)
                rawW = p.x - anchor.x
                rawH = anchor.y - p.y
            case .bottomLeft:
                anchor = CGPoint(x: start.maxX, y: start.minY)
                rawW = anchor.x - p.x
                rawH = p.y - anchor.y
            case .bottomRight:
                anchor = CGPoint(x: start.minX, y: start.minY)
                rawW = p.x - anchor.x
                rawH = p.y - anchor.y
            }
            let minDim = min(start.width, start.height)
            let minFactor = max(0.25, minDim > 0 ? 24.0 / minDim : 0.25)
            let sx = max(24, rawW) / max(1, start.width)
            let sy = max(24, rawH) / max(1, start.height)
            let factor = max(minFactor, min(4.0, (sx + sy) * 0.5))
            let nw = start.width * factor
            let nh = start.height * factor
            let newFrame: CGRect
            switch corner {
            case .topLeft: newFrame = CGRect(x: anchor.x - nw, y: anchor.y - nh, width: nw, height: nh)
            case .topRight: newFrame = CGRect(x: anchor.x, y: anchor.y - nh, width: nw, height: nh)
            case .bottomLeft: newFrame = CGRect(x: anchor.x - nw, y: anchor.y, width: nw, height: nh)
            case .bottomRight: newFrame = CGRect(x: anchor.x, y: anchor.y, width: nw, height: nh)
            }
            lassoBox.frame = newFrame
            layoutCornerHandles(around: newFrame, hidden: false)
            onPreviewTransformSelection?(0, 0, factor, lassoTransformAnchorWorld)
        case .ended:
            isDraggingLasso = false
            if onCommitTransformSelection != nil {
                onCommitTransformSelection?(false)
            } else {
                let factor = max(0.25, min(4.0, lassoBox.frame.width / max(1, lassoResizeStartFrame.width)))
                if abs(factor - 1.0) > 0.02 {
                    onScaleSelection?(factor)
                } else {
                    updateLassoBar()
                }
            }
        default:
            isDraggingLasso = false
            if onCommitTransformSelection != nil {
                onCommitTransformSelection?(true)
            }
            updateLassoBar()
        }
    }

    private func updateInteractions() {
        for (i, v) in cardViews.enumerated() {
            if case .tape = cards[i] {
                v.isUserInteractionEnabled = true
            } else if case .geogebra = cards[i] {
                v.isUserInteractionEnabled = true
                (v as? GeoGebraCardView)?.allowBodyHit = canEditCards
            } else {
                v.isUserInteractionEnabled = canEditCards
            }
        }
    }

    func display(_ items: [OverlayCard]) {
        cards = items
        for v in cardViews { v.removeFromSuperview() }
        cardViews.removeAll(keepingCapacity: true)
        for (index, card) in cards.enumerated() {
            let v: UIView
            switch card {
            case .text(let t):
                let label = UILabel()
                label.text = t.text
                label.numberOfLines = 0
                label.font = .systemFont(ofSize: t.fontSize, weight: .regular)
                let bgAlpha = (t.bgColorARGB >> 24) & 0xFF
                if bgAlpha == 0 {
                    label.backgroundColor = .clear
                    label.layer.borderWidth = 0
                    if t.colorARGB == 0xFF0F172A {
                        label.textColor = .label
                    } else {
                        let fg = SFColorUtil.rgbaTuple(argb: t.colorARGB)
                        label.textColor = UIColor(red: CGFloat(fg.0), green: CGFloat(fg.1), blue: CGFloat(fg.2), alpha: CGFloat(fg.3))
                    }
                } else {
                    let bg = SFColorUtil.rgbaTuple(argb: t.bgColorARGB)
                    label.backgroundColor = UIColor(red: CGFloat(bg.0), green: CGFloat(bg.1), blue: CGFloat(bg.2), alpha: CGFloat(bg.3))
                    let fg = SFColorUtil.rgbaTuple(argb: t.colorARGB)
                    label.textColor = UIColor(red: CGFloat(fg.0), green: CGFloat(fg.1), blue: CGFloat(fg.2), alpha: CGFloat(fg.3))
                    label.layer.borderWidth = 0.5
                    label.layer.borderColor = UIColor(red: 15.0 / 255.0, green: 23.0 / 255.0, blue: 42.0 / 255.0, alpha: 0.08).cgColor
                }
                v = label
            case .image(let item, let data):
                let image = UIImageView(image: UIImage(data: data))
                image.accessibilityLabel = item.caption
                image.contentMode = .scaleAspectFit
                v = image
            case .geogebra(let item, let data):
                let geoCard = GeoGebraCardView(image: UIImage(data: data), title: item.title)
                geoCard.badgeButton.addAction(UIAction { [weak self] _ in
                    self?.onEditGeoGebraCard?(index, item)
                }, for: .touchUpInside)
                v = geoCard
            case .graph(let g):
                let graph = GraphViewportView(frame: .zero)
                graph.expressions = g.expressions
                v = graph
            case .tape(let t):
                let label = UILabel()
                label.textAlignment = .center
                label.font = .systemFont(ofSize: 13, weight: .semibold)
                // Dynamic study tape palette: soft warm yellow in light mode, calm dark amber in dark mode (V16 §II.4).
                let tapeBg = UIColor { traits in
                    traits.userInterfaceStyle == .dark
                        ? UIColor(red: 0x3D / 255.0, green: 0x30 / 255.0, blue: 0x18 / 255.0, alpha: 0.92)
                        : UIColor(red: 0.996, green: 0.875, blue: 0.560, alpha: 0.96)
                }
                let tapeFg = UIColor { traits in
                    traits.userInterfaceStyle == .dark
                        ? UIColor(red: 0xF5 / 255.0, green: 0xC7 / 255.0, blue: 0x6B / 255.0, alpha: 1.0)
                        : UIColor(red: 0.45, green: 0.28, blue: 0.04, alpha: 1.0)
                }
                label.textColor = t.revealed ? SFDesignTokens.accentAmber : tapeFg
                label.text = t.revealed ? "轻触重新遮盖" : t.label
                label.backgroundColor = t.revealed
                    ? SFDesignTokens.accentAmber.withAlphaComponent(0.14)
                    : tapeBg
                v = label
            case .formula:
                // The actual formula is drawn by Metal. This view is a transparent hit target.
                v = UIView()
            }
            v.tag = index
            v.layer.cornerRadius = 10
            v.layer.cornerCurve = .continuous
            v.clipsToBounds = true
            let singleTap = UITapGestureRecognizer(target: self, action: #selector(tapCard(_:)))
            if case .geogebra = card {
                let doubleTap = UITapGestureRecognizer(target: self, action: #selector(doubleTapGeoGebraCard(_:)))
                doubleTap.numberOfTapsRequired = 2
                singleTap.require(toFail: doubleTap)
                v.addGestureRecognizer(doubleTap)
            }
            v.addGestureRecognizer(singleTap)
            let pan = UIPanGestureRecognizer(target: self, action: #selector(transformCard(_:)))
            pan.maximumNumberOfTouches = 1
            v.addGestureRecognizer(pan)
            v.addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(transformCard(_:))))
            addSubview(v)
            cardViews.append(v)
        }
        updateInteractions()
        bringSubviewToFront(lassoBox)
        for handle in lassoCornerHandles.values {
            bringSubviewToFront(handle)
        }
        bringSubviewToFront(lassoBar)
        bringSubviewToFront(cardBar)
        if let idx = selectedCardIndex, !cards.indices.contains(idx) {
            selectedCardIndex = nil
        } else {
            updateCardBar()
        }
    }

    func position(worldToScreen: (CGPoint) -> CGPoint, scale: CGFloat) {
        lastScale = scale
        lastWorldOrigin = worldToScreen(.zero)
        for (index, v) in cardViews.enumerated() {
            let r = cards[index].rect
            v.bounds = CGRect(origin: .zero, size: r.size)
            v.center = worldToScreen(CGPoint(x: r.midX, y: r.midY))
            v.transform = CGAffineTransform(scaleX: scale, y: scale)
        }
        updateCardBar()
    }

    @objc private func tapCard(_ gesture: UITapGestureRecognizer) {
        guard let i = gesture.view?.tag, cards.indices.contains(i) else { return }
        if canEditCards {
            // In Pencil-only / pointer mode, tapping a tape selects it (reveal via explicit cardBar action).
            selectedCardIndex = (selectedCardIndex == i) ? nil : i
        } else if case .tape(var tape) = cards[i] {
            tape.revealed.toggle()
            onChange?(i, .tape(tape))
        }
    }

    @objc private func doubleTapGeoGebraCard(_ gesture: UITapGestureRecognizer) {
        guard let i = gesture.view?.tag, cards.indices.contains(i),
              case .geogebra(let item, _) = cards[i] else { return }
        onEditGeoGebraCard?(i, item)
    }

    private func updateCardBar() {
        for (i, v) in cardViews.enumerated() {
            if canEditCards && selectedCardIndex == i {
                v.layer.borderWidth = 2
                v.layer.borderColor = SFDesignTokens.accent.cgColor
            } else if v is GeoGebraCardView {
                v.layer.borderWidth = 1
                v.layer.borderColor = SFDesignTokens.hairlineBorder.resolvedColor(with: traitCollection).cgColor
            } else {
                v.layer.borderWidth = 0
            }
        }
        guard canEditCards, let idx = selectedCardIndex, cardViews.indices.contains(idx) else {
            cardBar.isHidden = true
            return
        }
        if case .geogebra = cards[idx] {
            cEdit.accessibilityLabel = "编辑图形"
        } else {
            cEdit.accessibilityLabel = "编辑"
        }
        if case .tape(let tape) = cards[idx] {
            cTapeToggle.isHidden = false
            let sym = tape.revealed ? "eye.slash" : "eye"
            if var cfg = cTapeToggle.configuration {
                cfg.image = UIImage(systemName: sym, withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .medium))
                cTapeToggle.configuration = cfg
            }
            cTapeToggle.accessibilityLabel = tape.revealed ? "重新遮盖" : "揭晓遮盖"
        } else {
            cTapeToggle.isHidden = true
        }
        let rect = cardViews[idx].frame
        cardBar.isHidden = false
        let fitted = cardBar.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        let width = max(44, min(bounds.width - 24, fitted.width + 8))
        let height: CGFloat = 44
        let maxX = max(12, bounds.width - width - 12)
        let x = max(12, min(maxX, rect.midX - width * 0.5))
        let safeTop = safeAreaInsets.top + 60
        let safeBottom = max(safeTop, bounds.height - safeAreaInsets.bottom - 76 - height)
        let preferredY = rect.minY - height - 10 >= safeTop ? rect.minY - height - 10 : rect.maxY + 10
        let y = max(safeTop, min(safeBottom, preferredY))
        cardBar.frame = CGRect(x: x, y: y, width: width, height: height)
        bringSubviewToFront(cardBar)
    }

    @objc private func transformCard(_ gesture: UIGestureRecognizer) {
        guard canEditCards, let v = gesture.view, cards.indices.contains(v.tag) else { return }
        var card = cards[v.tag]
        if gesture.state == .began {
            original = v.frame
            v.layer.borderWidth = 2
            v.layer.borderColor = tintColor.cgColor
        }
        var r = original
        if let pan = gesture as? UIPanGestureRecognizer {
            let delta = pan.translation(in: self)
            r = original.offsetBy(dx: delta.x, dy: delta.y)
        } else if let pinch = gesture as? UIPinchGestureRecognizer {
            let factor = max(0.1, min(8, pinch.scale))
            r = original.insetBy(dx: original.width * (1 - factor) / 2, dy: original.height * (1 - factor) / 2)
        }
        switch gesture.state {
        case .began, .changed:
            v.center = CGPoint(x: r.midX, y: r.midY)
            v.bounds.size = CGSize(width: r.width / lastScale, height: r.height / lastScale)
        case .ended:
            let old = card.rect
            card.rect = CGRect(x: old.minX + (r.minX - original.minX) / lastScale,
                               y: old.minY + (r.minY - original.minY) / lastScale,
                               width: r.width / lastScale, height: r.height / lastScale)
            onChange?(v.tag, card)
        default:
            v.layer.borderWidth = 0
            v.bounds.size = card.rect.size
            v.center = CGPoint(x: original.midX, y: original.midY)
        }
    }

    /// Temporarily hides selection chrome (`lassoBox`, corner handles, `lassoBar`, `cardBar`)
    /// while executing a snapshot closure so exported or OCR/AI images never capture UI borders.
    func withChromeHidden<T>(_ body: () -> T) -> T {
        let wasLassoBoxHidden = lassoBox.isHidden
        let wasHandleHidden = lassoCornerHandles.mapValues(\.isHidden)
        let wasLassoBarHidden = lassoBar.isHidden
        let wasCardBarHidden = cardBar.isHidden
        lassoBox.isHidden = true
        for handle in lassoCornerHandles.values { handle.isHidden = true }
        lassoBar.isHidden = true
        cardBar.isHidden = true
        defer {
            lassoBox.isHidden = wasLassoBoxHidden
            for (corner, hidden) in wasHandleHidden { lassoCornerHandles[corner]?.isHidden = hidden }
            lassoBar.isHidden = wasLassoBarHidden
            cardBar.isHidden = wasCardBarHidden
        }
        return body()
    }

    private func updateLassoBar() {
        guard let rect = lassoScreenRect else {
            lassoBox.isHidden = true
            layoutCornerHandles(around: .zero, hidden: true)
            lassoBar.isHidden = true
            return
        }
        lassoBox.isHidden = false
        lassoBox.frame = rect
        layoutCornerHandles(around: rect, hidden: false)
        lassoBar.isHidden = isDraggingLasso
        guard !isDraggingLasso else { return }
        let fitted = lassoBar.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        let width = min(max(260, bounds.width - 24), max(315, fitted.width))
        let height: CGFloat = 44
        let maxX = max(12, bounds.width - width - 12)
        let px = max(1, traitCollection.displayScale > 0 ? traitCollection.displayScale : 2)
        let x = ((max(12, min(maxX, rect.midX - width * 0.5))) * px).rounded() / px
        let safeTop = safeAreaInsets.top + 60
        let safeBottom = max(safeTop, bounds.height - safeAreaInsets.bottom - 76 - height)
        let preferredY = rect.minY - height - 10 >= safeTop ? rect.minY - height - 10 : rect.maxY + 10
        let y = ((max(safeTop, min(safeBottom, preferredY))) * px).rounded() / px
        lassoBar.frame = CGRect(x: x, y: y, width: width, height: height)
    }
}

/// Classroom countdown/stopwatch timer pill.
final class ClassroomTimerPillView: UIView {
    private let glass = SFGlassMaterialView(shape: .capsule)
    private let label = UILabel()
    private var timer: Timer?
    private var elapsed = 0
    private var anchor: TimeInterval?
    private var duration = 0
    private var accumulated: TimeInterval = 0
    private let toggle = UIButton(type: .system)
    var onFinish: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        layer.cornerRadius = 24
        layer.cornerCurve = .continuous
        glass.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glass)

        label.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        label.text = "00:00"

        toggle.setImage(UIImage(systemName: "play.fill"), for: .normal)
        toggle.accessibilityLabel = "开始计时"
        toggle.addAction(UIAction { [weak self] _ in self?.toggleTimer() }, for: .touchUpInside)

        let close = UIButton(type: .system)
        close.setImage(UIImage(systemName: "xmark"), for: .normal)
        close.accessibilityLabel = "关闭计时器"
        close.addAction(UIAction { [weak self] _ in
            self?.pause()
            self?.isHidden = true
        }, for: .touchUpInside)

        let mode = UIButton(type: .system)
        mode.setImage(UIImage(systemName: "timer"), for: .normal)
        mode.accessibilityLabel = "选择计时模式"
        mode.showsMenuAsPrimaryAction = true
        mode.menu = UIMenu(children: [0, 1, 3, 5, 10, 15, 30].map { minutes in
            UIAction(title: minutes == 0 ? "重新正计时" : "倒计时 \(minutes) 分钟") { [weak self] _ in
                self?.pause()
                self?.duration = minutes * 60
                self?.accumulated = 0
                self?.refresh()
            }
        })
        [mode, toggle, close].forEach { button in
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        }
        let stack = UIStackView(arrangedSubviews: [mode, label, toggle, close])
        stack.spacing = 8
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        glass.contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            glass.topAnchor.constraint(equalTo: topAnchor),
            glass.bottomAnchor.constraint(equalTo: bottomAnchor),
            glass.leadingAnchor.constraint(equalTo: leadingAnchor),
            glass.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func layoutSubviews() {
        super.layoutSubviews()
        if !SFDesignTokens.usesNativeGlass {
            SFDesignTokens.configureGlassShape(glass, shape: .capsule)
        }
    }

    func pause() {
        if let anchor { accumulated += ProcessInfo.processInfo.systemUptime - anchor }
        anchor = nil
        timer?.invalidate()
        toggle.setImage(UIImage(systemName: "play.fill"), for: .normal)
        toggle.accessibilityLabel = "开始计时"
    }

    private func refresh() {
        elapsed = Int(accumulated + (anchor.map { ProcessInfo.processInfo.systemUptime - $0 } ?? 0))
        let value = duration == 0 ? elapsed : max(0, duration - elapsed)
        label.text = String(format: "%02d:%02d", value / 60, value % 60)
        if duration > 0 && value == 0 && anchor != nil {
            pause()
            accumulated = 0
            onFinish?()
        }
    }

    private func toggleTimer() {
        if anchor != nil { pause(); return }
        anchor = ProcessInfo.processInfo.systemUptime
        toggle.setImage(UIImage(systemName: "pause.fill"), for: .normal)
        toggle.accessibilityLabel = "暂停计时"
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            self?.refresh()
        }
    }

    deinit {
        timer?.invalidate()
    }
}

/// Interactive classroom presentation spotlight mask (Brief v1 §05 / B3).
/// Normal state shows ONLY a single dark-glass exit capsule at top:
/// tap exits, long-press / accessibility action opens advanced menu, Esc exits.
/// Finger drag moves spotlight, pinch resizes, double-tap toggles circle/rectangle.
final class SpotlightOverlayView: UIView, UIContextMenuInteractionDelegate {
    enum MaskShape: Int {
        case circle = 0
        case rectangle = 1
    }

    private var centerPt = CGPoint(x: 400, y: 300)
    private var holeRadius: CGFloat = 140
    private var maskAlpha: CGFloat = 0.72
    private var softEdge: Bool = true
    private var isPinned: Bool = false
    private var followPencil: Bool = false
    private var allowWritingThrough: Bool = true
    var syncToExternalDisplay: Bool = false
    private var shape: MaskShape = .circle
    private let exitPill = UIButton(type: .system)
    private let exitGlass = SFGlassMaterialView(interactive: true, shape: .capsule, fallbackColor: UIColor(white: 0.12, alpha: 0.92))
    var onClose: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        overrideUserInterfaceStyle = .dark

        exitGlass.isUserInteractionEnabled = false
        exitGlass.translatesAutoresizingMaskIntoConstraints = false

        exitPill.translatesAutoresizingMaskIntoConstraints = false
        exitPill.backgroundColor = .clear
        var config = UIButton.Configuration.plain()
        config.title = "退出聚光灯"
        config.image = UIImage(systemName: "flashlight.on.fill")
        config.imagePadding = 6
        config.baseForegroundColor = .white
        config.contentInsets = .init(top: 10, leading: 16, bottom: 10, trailing: 16)
        exitPill.configuration = config
        exitPill.accessibilityLabel = "退出聚光灯"
        exitPill.accessibilityHint = "轻点退出，长按打开聚光灯高级选项"
        exitPill.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        exitPill.insertSubview(exitGlass, at: 0)
        exitPill.addAction(UIAction { [weak self] _ in
            self?.closeSpotlight()
        }, for: .touchUpInside)
        exitPill.addInteraction(UIContextMenuInteraction(delegate: self))
        exitPill.accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: "切换圆形与矩形") { [weak self] _ in
                self?.toggleShape(); return true
            }
        ]
        addSubview(exitPill)

        NSLayoutConstraint.activate([
            exitGlass.topAnchor.constraint(equalTo: exitPill.topAnchor),
            exitGlass.bottomAnchor.constraint(equalTo: exitPill.bottomAnchor),
            exitGlass.leadingAnchor.constraint(equalTo: exitPill.leadingAnchor),
            exitGlass.trailingAnchor.constraint(equalTo: exitPill.trailingAnchor),
            exitPill.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor, constant: 14),
            exitPill.centerXAnchor.constraint(equalTo: centerXAnchor)
        ])

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.allowedTouchTypes = [
            NSNumber(value: UITouch.TouchType.direct.rawValue),
            NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)
        ]
        addGestureRecognizer(pan)

        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        pinch.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        addGestureRecognizer(pinch)

        let dbl = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap))
        dbl.numberOfTapsRequired = 2
        dbl.allowedTouchTypes = [
            NSNumber(value: UITouch.TouchType.direct.rawValue),
            NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)
        ]
        addGestureRecognizer(dbl)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    // Allow Apple Pencil touches to pass straight through to the Metal canvas when enabled.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden, alpha > 0.01 else { return nil }
        let exitLocal = convert(point, to: exitPill)
        if exitPill.bounds.contains(exitLocal) {
            return exitPill
        }
        if let touches = event?.allTouches, !touches.isEmpty, allowWritingThrough,
           touches.allSatisfy({ $0.type == .pencil }) {
            return nil
        }
        return self
    }

    func updatePencilLocation(_ pt: CGPoint) {
        guard !isHidden, followPencil, !isPinned else { return }
        centerPt = pt
        setNeedsDisplay()
    }

    func closeSpotlight() {
        isHidden = true
        onClose?()
    }

    private func toggleShape() {
        shape = shape == .circle ? .rectangle : .circle
        setNeedsDisplay()
    }

    override func accessibilityPerformEscape() -> Bool {
        closeSpotlight()
        return true
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        ctx.setFillColor(UIColor.black.withAlphaComponent(maskAlpha).cgColor)
        ctx.fill(rect)

        if softEdge {
            // Subtle multi-ring feather transition around aperture without expensive CoreImage filters.
            for (expand, alphaScale) in [(CGFloat(18), CGFloat(0.28)), (CGFloat(10), CGFloat(0.55)), (CGFloat(4), CGFloat(0.80))] {
                ctx.setBlendMode(.clear)
                fillAperture(in: ctx, expand: expand)
                ctx.setBlendMode(.normal)
                ctx.setFillColor(UIColor.black.withAlphaComponent(maskAlpha * (1.0 - alphaScale)).cgColor)
                fillAperture(in: ctx, expand: expand)
            }
        }

        ctx.setBlendMode(.clear)
        fillAperture(in: ctx, expand: 0)
        ctx.setBlendMode(.normal)
        ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.75).cgColor)
        ctx.setLineWidth(1.5)
        strokeAperture(in: ctx)
    }

    private func fillAperture(in ctx: CGContext, expand: CGFloat) {
        if shape == .circle {
            let r = holeRadius + expand
            ctx.fillEllipse(in: CGRect(x: centerPt.x - r, y: centerPt.y - r, width: r * 2, height: r * 2))
        } else {
            let rx = holeRadius * 1.45 + expand
            let ry = holeRadius * 0.72 + expand
            let path = UIBezierPath(roundedRect: CGRect(x: centerPt.x - rx, y: centerPt.y - ry, width: rx * 2, height: ry * 2), cornerRadius: 14)
            ctx.addPath(path.cgPath)
            ctx.fillPath()
        }
    }

    private func strokeAperture(in ctx: CGContext) {
        if shape == .circle {
            let r = holeRadius
            ctx.strokeEllipse(in: CGRect(x: centerPt.x - r, y: centerPt.y - r, width: r * 2, height: r * 2))
        } else {
            let rx = holeRadius * 1.45
            let ry = holeRadius * 0.72
            let path = UIBezierPath(roundedRect: CGRect(x: centerPt.x - rx, y: centerPt.y - ry, width: rx * 2, height: ry * 2), cornerRadius: 14)
            ctx.addPath(path.cgPath)
            ctx.strokePath()
        }
    }

    @objc private func handlePan(_ gr: UIPanGestureRecognizer) {
        guard !isPinned else { return }
        followPencil = false
        centerPt = gr.location(in: self)
        setNeedsDisplay()
    }

    @objc private func handlePinch(_ gr: UIPinchGestureRecognizer) {
        if gr.state == .changed {
            holeRadius = max(60, min(420, holeRadius * gr.scale))
            gr.scale = 1.0
            setNeedsDisplay()
        }
    }

    @objc private func handleDoubleTap() {
        toggleShape()
    }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            guard let self else { return nil }
            let shapeMenu = UIMenu(title: "形状", options: .displayInline, children: [
                UIAction(title: "圆形聚光灯", state: self.shape == .circle ? .on : .off) { [weak self] _ in self?.shape = .circle; self?.setNeedsDisplay() },
                UIAction(title: "矩形幕布", state: self.shape == .rectangle ? .on : .off) { [weak self] _ in self?.shape = .rectangle; self?.setNeedsDisplay() }
            ])
            let alphaMenu = UIMenu(title: "遮罩强度", options: .displayInline, children: [
                UIAction(title: "柔和 55%", state: abs(self.maskAlpha - 0.55) < 0.05 ? .on : .off) { [weak self] _ in self?.maskAlpha = 0.55; self?.setNeedsDisplay() },
                UIAction(title: "标准 72%", state: abs(self.maskAlpha - 0.72) < 0.05 ? .on : .off) { [weak self] _ in self?.maskAlpha = 0.72; self?.setNeedsDisplay() },
                UIAction(title: "深邃 88%", state: abs(self.maskAlpha - 0.88) < 0.05 ? .on : .off) { [weak self] _ in self?.maskAlpha = 0.88; self?.setNeedsDisplay() }
            ])
            let sizeMenu = UIMenu(title: "聚光范围", options: .displayInline, children: [
                UIAction(title: "小 (100pt)") { [weak self] _ in self?.holeRadius = 100; self?.setNeedsDisplay() },
                UIAction(title: "中 (150pt)") { [weak self] _ in self?.holeRadius = 150; self?.setNeedsDisplay() },
                UIAction(title: "大 (240pt)") { [weak self] _ in self?.holeRadius = 240; self?.setNeedsDisplay() }
            ])
            let behaviorMenu = UIMenu(title: "控制模式", options: .displayInline, children: [
                UIAction(title: "柔边过渡", state: self.softEdge ? .on : .off) { [weak self] _ in self?.softEdge.toggle(); self?.setNeedsDisplay() },
                UIAction(title: "固定位置", state: self.isPinned ? .on : .off) { [weak self] _ in
                    guard let self else { return }
                    self.isPinned.toggle()
                    if self.isPinned { self.followPencil = false }
                },
                UIAction(title: "跟随笔尖", state: self.followPencil ? .on : .off) { [weak self] _ in
                    guard let self else { return }
                    self.followPencil.toggle()
                    if self.followPencil { self.isPinned = false }
                },
                UIAction(title: "允许继续板书", state: self.allowWritingThrough ? .on : .off) { [weak self] _ in
                    self?.allowWritingThrough.toggle()
                },
                UIAction(title: "同步外接投影（仅正式内容）", state: self.syncToExternalDisplay ? .on : .off) { [weak self] _ in
                    self?.syncToExternalDisplay.toggle()
                }
            ])
            return UIMenu(title: "聚光灯设置", children: [shapeMenu, alphaMenu, sizeMenu, behaviorMenu])
        }
    }
}
