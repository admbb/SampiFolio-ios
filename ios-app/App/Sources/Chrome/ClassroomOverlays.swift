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

    init(title: String) {
        super.init(frame: .zero)
        SFDesignTokens.applyNoPlatterHover(to: badgeButton)
        // The card is composited under ink by Metal Pass 2b; this view is only a transparent
        // interaction hot region (hairline border + badge button). It never retains the decoded
        // UIImage and lets Apple Pencil write straight through the body.
        backgroundColor = .clear
        layer.borderWidth = 1
        layer.borderColor = SFDesignTokens.hairlineBorder.cgColor

        imageView.isHidden = true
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
        if !badgeButton.isHidden && badgeButton.point(inside: badgePt, with: event) {
            return badgeButton
        }
        guard allowBodyHit else { return nil }
        return super.hitTest(point, with: event)
    }
}

// Keep ownership for the entire Pencil sequence, including late estimates.
// UIKit delivers one physical Pencil per screen. Reuse the original set on moves.
@MainActor
private final class PencilRoute {
    private weak var active: UITouch?
    private weak var ended: UITouch?
    private weak var receiver: UIView?
    private weak var estimateReceiver: UIView?

    func begin(_ touches: Set<UITouch>, target: UIView?, accepts: (UITouch) -> Bool) -> Set<UITouch> {
        guard let target, let touch = touches.first(where: { $0.type == .pencil && accepts($0) }) else { return [] }
        active = touch
        receiver = target
        return touches.count == 1 ? touches : [touch]
    }

    func owned(_ touches: Set<UITouch>, estimates: Bool = false) -> Set<UITouch> {
        if let active, touches.contains(active) { return touches.count == 1 ? touches : [active] }
        if estimates, let ended, touches.contains(ended) { return touches.count == 1 ? touches : [ended] }
        return []
    }

    func destination(for touches: Set<UITouch>) -> UIView? {
        if let active, touches.contains(active) { return receiver }
        return estimateReceiver
    }

    func finish(cancelled: Bool) {
        if !cancelled {
            ended = active
            estimateReceiver = receiver
        }
        active = nil
        receiver = nil
    }

    func cancel() {
        if let active { receiver?.touchesCancelled([active], with: nil) }
        finish(cancelled: true)
        ended = nil
        estimateReceiver = nil
    }
}

private final class CardRotateHandleView: UIButton {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.insetBy(dx: -8, dy: -8).contains(point)
    }

    func style(active: Bool) {
        backgroundColor = active ? SFDesignTokens.brandAccent : SFDesignTokens.surfaceElevated
        tintColor = active ? .white : SFDesignTokens.brandAccent
        SFDesignTokens.setBorder(self, color: SFDesignTokens.hairlineBorder, width: 0.5)
    }
}

final class CanvasOverlayLayerView: UIView {
    private let rotateHandle = CardRotateHandleView(frame: CGRect(x: 0, y: 0, width: 28, height: 28))
    private let rotationHUD = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
    private let angleLabel = UILabel()
    private let impact = UIImpactFeedbackGenerator(style: .light)
    private var rotation: (index: Int, center: CGPoint, polar: CGFloat, card: OverlayCard)?
    private var snapped: Double?
    private struct BodyTransform {
        let index: Int
        let pinch: Bool
        let center: CGPoint
        let transform: CGAffineTransform
    }
    private var bodyTransform: BodyTransform?
    private var movingCard: Int? { bodyTransform?.index }

    private func installRotation() {
        rotateHandle.isHidden = true
        rotateHandle.accessibilityLabel = "旋转卡片，双击复位"
        rotateHandle.layer.cornerRadius = 14
        rotateHandle.layer.shadowOpacity = 0.15
        rotateHandle.layer.shadowOffset = CGSize(width: 0, height: 2)
        rotateHandle.layer.shadowRadius = 3
        let config = UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        let symbol = UIImage(systemName: "arrow.trianglehead.2.clockwise.rotate.90", withConfiguration: config)
            ?? UIImage(systemName: "arrow.clockwise", withConfiguration: config)
        rotateHandle.setImage(symbol, for: .normal)
        rotateHandle.style(active: false)
        SFDesignTokens.applyNoPlatterHover(to: rotateHandle)
        let pan = UIPanGestureRecognizer(target: self, action: #selector(rotateCard(_:)))
        pan.maximumNumberOfTouches = 1
        rotateHandle.addGestureRecognizer(pan)
        let reset = UITapGestureRecognizer(target: self, action: #selector(resetAngle))
        reset.numberOfTapsRequired = 2
        rotateHandle.addGestureRecognizer(reset)
        addSubview(rotateHandle)
        rotationHUD.isUserInteractionEnabled = false
        rotationHUD.alpha = 0
        rotationHUD.bounds.size = CGSize(width: 58, height: 26)
        rotationHUD.layer.cornerRadius = 13
        rotationHUD.clipsToBounds = true
        angleLabel.frame = rotationHUD.bounds
        angleLabel.textAlignment = .center
        angleLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        rotationHUD.contentView.addSubview(angleLabel)
        addSubview(rotationHUD)
    }

    private func layoutRotation(_ view: UIView) {
        let t = view.transform
        let zoom = hypot(t.a, t.b)
        guard zoom > 0 else { return }
        let distance = view.bounds.height * zoom / 2 + 26
        func point(_ d: CGFloat) -> CGPoint {
            CGPoint(x: view.center.x - d * t.b / zoom, y: view.center.y + d * t.a / zoom)
        }
        let safe = bounds.inset(by: safeAreaInsets).insetBy(dx: 22, dy: 22)
        func usable(_ p: CGPoint) -> Bool {
            safe.contains(p) && (cardBar.isHidden || !cardBar.frame.insetBy(dx: -23, dy: -23).contains(p))
        }
        let sign: CGFloat = usable(point(distance)) ? 1 : -1
        var position = point(sign * distance)
        if !usable(position) {
            position.x = max(safe.minX, min(safe.maxX, position.x))
            position.y = max(safe.minY, min(safe.maxY, position.y))
            if !cardBar.isHidden && cardBar.frame.insetBy(dx: -23, dy: -23).contains(position) {
                position.y = cardBar.frame.minY - 24 >= safe.minY ? cardBar.frame.minY - 24 : cardBar.frame.maxY + 24
            }
        }
        rotateHandle.center = position
        rotateHandle.isHidden = false
        bringSubviewToFront(rotateHandle)
        let hud = point(sign * (distance + 36))
        rotationHUD.center = CGPoint(x: max(30, min(bounds.width - 30, hud.x)), y: max(16, min(bounds.height - 16, hud.y)))
        bringSubviewToFront(rotationHUD)
    }

    static func snappedAngle(_ degrees: Double) -> (angle: Double, snapped: Bool) {
        let a = normalizedCardAngle(degrees)
        let target = (a / 45).rounded() * 45
        return abs(a - target) <= 3.5 ? (target, true) : (a, false)
    }

    @objc private func resetAngle() {
        guard let i = selectedCardIndex, canEditCards, rotation == nil, movingCard == nil, cardResize == nil, cards[i].rotationDegrees != 0 else { return }
        var card = cards[i]
        card.rotationDegrees = 0
        onChange?(i, card)
    }

    @objc private func rotateCard(_ gesture: UIPanGestureRecognizer) {
        let p = gesture.location(in: self)
        guard p.x.isFinite, p.y.isFinite else { finishRotation(restore: true); return }
        if gesture.state == .began {
            guard let i = selectedCardIndex, canEditCards, cardResize == nil, movingCard == nil else { return }
            let center = cardViews[i].center
            let delta = gesture.translation(in: self)
            rotation = (i, center, atan2(p.y - delta.y - center.y, p.x - delta.x - center.x), cards[i])
            cardBar.isHidden = true
            rotateHandle.style(active: true)
            impact.prepare()
        }
        guard let start = rotation else { return }
        if gesture.state == .cancelled || gesture.state == .failed {
            finishRotation(restore: true)
            return
        }
        let polar = atan2(p.y - start.center.y, p.x - start.center.x)
        let result = Self.snappedAngle(start.card.rotationDegrees + Double(polar - start.polar) * 180 / .pi)
        var card = start.card
        card.rotationDegrees = result.angle
        let target: Double? = result.snapped ? (abs(result.angle) == 180 ? 180 : result.angle) : nil
        if target != nil && snapped != target { impact.impactOccurred() }
        snapped = target
        let view = cardViews[start.index]
        let scale = hypot(view.transform.a, view.transform.b)
        view.transform = CGAffineTransform(rotationAngle: card.radians).scaledBy(x: scale, y: scale)
        layoutCardHandles(view)
        layoutRotation(view)
        angleLabel.text = "\(Int(result.angle.rounded()))°"
        angleLabel.textColor = result.snapped ? SFDesignTokens.brandAccent : .label
        rotationHUD.alpha = 1
        if gesture.state == .ended {
            finishRotation(restore: false)
            onChange?(start.index, card)
        } else {
            onLiveChange?(start.index, card)
        }
    }

    private func finishRotation(restore: Bool) {
        guard let start = rotation else { return }
        rotation = nil
        snapped = nil
        rotateHandle.style(active: false)
        UIView.animate(withDuration: 0.16) { self.rotationHUD.alpha = 0 }
        if restore {
            let view = cardViews[start.index]
            let scale = hypot(view.transform.a, view.transform.b)
            view.transform = CGAffineTransform(rotationAngle: start.card.radians).scaledBy(x: scale, y: scale)
            onLiveChange?(start.index, start.card)
        }
        updateCardBar()
    }

    private func layoutCardHandles(_ view: UIView) {
        for (corner, handle) in cardCornerHandles {
            handle.isHidden = false
            handle.center = view.convert(corner.point(in: view.bounds), to: self)
            handle.transform = CGAffineTransform(rotationAngle: atan2(view.transform.b, view.transform.a))
        }
    }

    private func unrotatedFrame(_ view: UIView) -> CGRect {
        let scale = hypot(view.transform.a, view.transform.b)
        let size = CGSize(width: view.bounds.width * scale, height: view.bounds.height * scale)
        return CGRect(x: view.center.x - size.width / 2, y: view.center.y - size.height / 2,
                      width: size.width, height: size.height)
    }

    private var cards: [OverlayCard] = []
    private var cardViews: [UIView] = []
    var onEdit: ((Int) -> Void)?
    var onCropImage: ((Int) -> Void)?
    var onEditGeoGebraCard: ((Int, SFGeoGebraCard) -> Void)?
    var onCopy: ((Int) -> Void)?
    var onDuplicate: ((Int) -> Void)?
    var onScale: ((Int, CGFloat) -> Void)?
    var onDelete: ((Int) -> Void)?
    var onChange: ((Int, OverlayCard) -> Void)?
    /// Fired continuously during a drag/pinch so Metal-rendered cards (`.geogebra` / `.image`
    /// Pass 2b and formulas) track the gesture frame-locked. Unlike `onChange`, this must NOT
    /// write to WAL — the model is committed once by `onChange` on gesture end.
    var onLiveChange: ((Int, OverlayCard) -> Void)?
    /// 书写模式下命中卡片正文区域的 `.pencil` 触摸转发目标（指向同级 CanvasMetalView）。
    weak var pencilForwardTarget: UIView?
    var cardViewsForTesting: [UIView] { cardViews }
    var graphCardZoomScalesForTesting: [CGFloat] {
        cardViews.compactMap { ($0 as? GraphViewportView)?.contentZoomScale }
    }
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
        didSet {
            if lassoScreenRect != oldValue { cancelLassoTransform() }
            updateLassoBar()
        }
    }

    var onDeleteSelection: (() -> Void)?
    var onMoveSelection: ((CGFloat, CGFloat) -> Void)?
    var onScaleSelection: ((CGFloat) -> Void)?
    var onBeginTransformSelection: (() -> Bool)?
    var onPreviewTransformSelection: ((_ dxWorld: CGFloat, _ dyWorld: CGFloat, _ scale: CGFloat, _ anchorWorld: CGPoint) -> Bool)?
    var onCommitTransformSelection: ((_ cancel: Bool) -> Void)?
    var onCopySelection: (() -> Void)?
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

        var left: Bool { self == .topLeft || self == .bottomLeft }
        var top: Bool { self == .topLeft || self == .topRight }

        func point(in rect: CGRect) -> CGPoint {
            CGPoint(x: left ? rect.minX : rect.maxX, y: top ? rect.minY : rect.maxY)
        }

        func scaled(_ rect: CGRect, by factor: CGFloat) -> CGRect {
            let width = rect.width * factor
            let height = rect.height * factor
            return CGRect(x: left ? rect.maxX - width : rect.minX,
                          y: top ? rect.maxY - height : rect.minY, width: width, height: height)
        }
    }

    private final class CornerArcHandleView: UIView {
        private let arcLayer = CAShapeLayer()

        init(corner: LassoCorner) {
            super.init(frame: CGRect(x: 0, y: 0, width: 40, height: 40))
            tag = corner.rawValue
            backgroundColor = .clear
            isHidden = true
            // Mirror a single concentric arc about the vertex (20,20).
            let path = UIBezierPath()
            path.move(to: CGPoint(x: 18.5, y: 32.5))
            path.addLine(to: CGPoint(x: 18.5, y: 30))
            path.addArc(withCenter: CGPoint(x: 30, y: 30), radius: 11.5,
                        startAngle: .pi, endAngle: .pi * 1.5, clockwise: true)
            path.addLine(to: CGPoint(x: 32.5, y: 18.5))
            path.apply(CGAffineTransform(a: corner.left ? 1 : -1, b: 0, c: 0, d: corner.top ? 1 : -1,
                                         tx: corner.left ? 0 : 40, ty: corner.top ? 0 : 40))
            arcLayer.frame = bounds
            arcLayer.path = path.cgPath
            arcLayer.fillColor = UIColor.clear.cgColor
            arcLayer.lineCap = .round
            arcLayer.lineJoin = .round
            arcLayer.lineWidth = 2.8
            arcLayer.shadowOpacity = 0.16
            arcLayer.shadowRadius = 2
            arcLayer.shadowOffset = CGSize(width: 0, height: 1)
            layer.addSublayer(arcLayer)
            refreshColor()
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

        private func refreshColor() {
            arcLayer.strokeColor = SFDesignTokens.accent.resolvedColor(with: traitCollection).cgColor
        }

        override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
            super.traitCollectionDidChange(previousTraitCollection)
            refreshColor()
        }

        func setActive(_ active: Bool) {
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.14)
            arcLayer.lineWidth = active ? 3.6 : 2.8
            CATransaction.commit()
            UIView.animate(withDuration: 0.14, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                let angle = atan2(self.transform.b, self.transform.a)
                let zoom: CGFloat = active ? 1.12 : 1
                self.transform = CGAffineTransform(rotationAngle: angle).scaledBy(x: zoom, y: zoom)
            }
        }
    }

    private struct CardResize {
        let index: Int
        let corner: LassoCorner
        let frame: CGRect
        let card: OverlayCard
        let scale: CGFloat
    }
    private var cardResize: CardResize?
    private var cardCornerHandles: [LassoCorner: CornerArcHandleView] = [:]

    private let lassoBox = UIView()
    var guideTransforming: Bool { lassoTransform != nil || cardResize != nil || bodyTransform != nil }
    var selectionAnchor: UIView { lassoBar }
    private let lassoBar = SFFloatingPillView(axis: .horizontal)
    private let lassoRow = UIStackView()
    private var lassoCornerHandles: [LassoCorner: CornerArcHandleView] = [:]
    private struct LassoTransform {
        let corner: LassoCorner?
        let start: CGRect
        let anchor: CGPoint
        let scale: CGFloat
    }
    private var lassoTransform: LassoTransform?
    private let cardBar = SFFloatingPillView(axis: .horizontal)
    private var cCopy: UIButton!
    private var cCrop: UIButton!
    private let cEdit = SFDesignTokens.button()
    private let cTapeToggle = SFDesignTokens.button()
    var onCardSelected: ((UIView) -> Void)?
    func cardAnchor(at index: Int) -> UIView? { cardViews.indices.contains(index) ? cardViews[index] : nil }
    private(set) var selectedCardIndex: Int? {
        didSet {
            if selectedCardIndex != oldValue {
                if let i = selectedCardIndex, let card = cardAnchor(at: i) { onCardSelected?(card) }
                cancelCardTransforms()
                updateInteractions()
            }
            updateCardBar()
        }
    }
    private var lastScale: CGFloat = 1.0
    private var lastWorldOrigin: CGPoint = .zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = true
        isMultipleTouchEnabled = true

        lassoBox.layer.borderColor = SFDesignTokens.accent.withAlphaComponent(0.55).cgColor
        lassoBox.layer.borderWidth = 1
        lassoBox.layer.cornerRadius = 10
        lassoBox.backgroundColor = SFDesignTokens.accent.withAlphaComponent(0.055)
        lassoBox.isHidden = true
        lassoBox.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(moveLasso(_:))))
        lassoBar.translatesAutoresizingMaskIntoConstraints = true
        addSubview(lassoBox)
        installRotation()

        for corner in LassoCorner.allCases {
            let handle = CornerArcHandleView(corner: corner)
            handle.accessibilityLabel = "拖动等比缩放选区"
            handle.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(resizeLasso(_:))))
            addSubview(handle)
            lassoCornerHandles[corner] = handle

            let cardHandle = CornerArcHandleView(corner: corner)
            cardHandle.accessibilityLabel = "拖动等比缩放卡片"
            cardHandle.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(resizeSelectedCard(_:))))
            insertSubview(cardHandle, belowSubview: lassoBox)
            cardCornerHandles[corner] = cardHandle
        }

        // Minimal 3-group, 8-icon-only lassoBar (V16 §V): ZERO text titles, ZERO scroll, single pill.
        let iconCfg = UIImage.SymbolConfiguration(pointSize: 15, weight: .medium)
        func makeLassoIconButton(
            symbol: String,
            tint: UIColor,
            label: String,
            action: (() -> Void)? = nil
        ) -> UIButton {
            let b = SFDesignTokens.button()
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
            let width = b.widthAnchor.constraint(equalToConstant: 36)
            width.priority = UILayoutPriority(999)
            width.isActive = true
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
        let copyBtn = makeLassoIconButton(symbol: "doc.on.doc", tint: .label, label: "拷贝选区") { [weak self] in
            self?.onCopySelection?()
        }
        let dupBtn = makeLassoIconButton(symbol: "plus.square.on.square", tint: .label, label: "创建副本") { [weak self] in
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
            makeLassoGroup([maskBtn, copyBtn, dupBtn, moreLassoBtn]),
            makeLassoDivider(),
            makeLassoGroup([delBtn, closeBtn])
        ].forEach { lassoRow.addArrangedSubview($0) }
        lassoBar.accessibilityIdentifier = "overlay.lassoBar"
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
            let b = SFDesignTokens.button()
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

        cCrop = makeCardIconButton(symbol: "crop", tint: .label, label: "裁剪图片") { [weak self] in
            guard let self, let i = self.selectedCardIndex, self.cards.indices.contains(i),
                  case .image = self.cards[i] else { return }
            self.onCropImage?(i)
        }
        cCopy = makeCardIconButton(symbol: "doc.on.doc", tint: .label, label: "拷贝") { [weak self] in
            guard let self, let i = self.selectedCardIndex else { return }
            self.onCopy?(i)
        }
        let cDup = makeCardIconButton(symbol: "plus.square.on.square", tint: .label, label: "创建副本") { [weak self] in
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

    private let pencilRoute = PencilRoute()

    func acceptsCanvasMenuTouch(_ view: UIView) -> Bool {
        guard !(view is UIControl), !(view is GeoGebraBadgeButton) else { return false }
        return view === lassoBox || cardViews.contains { view === $0 || view.isDescendant(of: $0) }
    }

    func menuTarget(at point: CGPoint) -> CanvasMenuTarget {
        for index in cardViews.indices.reversed() {
            let body = cardViews[index]
            guard !body.isHidden, body.alpha > 0.01, body.bounds.contains(body.convert(point, from: self)) else { continue }
            switch cards[index] {
            case .text, .formula, .geogebra: return .card(index, editable: true)
            case .image, .graph: return .card(index, editable: false)
            case .tape: continue
            }
        }
        return lassoScreenRect?.contains(point) == true ? .selection : .blank
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        if newWindow == nil {
            pencilRoute.cancel()
            cancelLassoTransform()
            cancelCardTransforms()
        }
        super.willMove(toWindow: newWindow)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        let pencil = pencilRoute.begin(touches, target: pencilForwardTarget) { touch in
            guard !editingCards, let view = touch.view, !(view is GeoGebraBadgeButton) else { return false }
            return cardViews.contains { view.isDescendant(of: $0) }
        }
        if !pencil.isEmpty { pencilRoute.destination(for: pencil)?.touchesBegan(pencil, with: event) }
        if pencil.count == touches.count { return }
        let rest = pencil.isEmpty ? touches : touches.subtracting(pencil)
        if !rest.isEmpty { super.touchesBegan(rest, with: event) }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        let pencil = pencilRoute.owned(touches)
        if !pencil.isEmpty { pencilRoute.destination(for: pencil)?.touchesMoved(pencil, with: event) }
        if pencil.count == touches.count { return }
        let rest = pencil.isEmpty ? touches : touches.subtracting(pencil)
        if !rest.isEmpty { super.touchesMoved(rest, with: event) }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        let pencil = pencilRoute.owned(touches)
        if !pencil.isEmpty { pencilRoute.destination(for: pencil)?.touchesEnded(pencil, with: event) }
        if !pencil.isEmpty { pencilRoute.finish(cancelled: false) }
        if pencil.count == touches.count { return }
        let rest = pencil.isEmpty ? touches : touches.subtracting(pencil)
        if !rest.isEmpty { super.touchesEnded(rest, with: event) }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        let pencil = pencilRoute.owned(touches)
        if !pencil.isEmpty { pencilRoute.destination(for: pencil)?.touchesCancelled(pencil, with: event) }
        if !pencil.isEmpty { pencilRoute.finish(cancelled: true) }
        if pencil.count == touches.count { return }
        let rest = pencil.isEmpty ? touches : touches.subtracting(pencil)
        if !rest.isEmpty { super.touchesCancelled(rest, with: event) }
    }

    override func touchesEstimatedPropertiesUpdated(_ touches: Set<UITouch>) {
        let pencil = pencilRoute.owned(touches, estimates: true)
        if !pencil.isEmpty { pencilRoute.destination(for: pencil)?.touchesEstimatedPropertiesUpdated(pencil) }
        if pencil.count == touches.count { return }
        let rest = pencil.isEmpty ? touches : touches.subtracting(pencil)
        if !rest.isEmpty { super.touchesEstimatedPropertiesUpdated(rest) }
    }

    // Pass touches through empty canvas areas AND let Apple Pencil write straight through cards (V14 §20.1).
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        guard hit !== self else { return nil }
        if let target = hit,
           let index = cardViews.firstIndex(where: { target === $0 || target.isDescendant(of: $0) }) {
            // A disabled upper card still occludes a selected body or badge below it.
            for upper in cardViews.indices where upper > index {
                let body = cardViews[upper]
                if !body.isHidden, body.alpha > 0.01, body.bounds.contains(body.convert(point, from: self)) { return nil }
            }
            if !(target is GeoGebraBadgeButton), index != selectedCardIndex || !canEditCards { return nil }
        }
        if !editingCards, let touches = event?.allTouches, !touches.isEmpty, touches.allSatisfy({ $0.type == .pencil }) {
            let isActionChrome = hit.map { v in
                v is GeoGebraBadgeButton
                    || v.isDescendant(of: cardBar)
                    || v.isDescendant(of: lassoBar)
                    || cardCornerHandles.values.contains(where: { v.isDescendant(of: $0) })
                    || lassoCornerHandles.values.contains(where: { v.isDescendant(of: $0) })
            } ?? false
            if !isActionChrome { return nil }
        }
        return hit
    }

    /// The canvas owns unselected touches until its tap recognizer succeeds.
    @discardableResult
    func handleCanvasTapIfNeeded(at point: CGPoint) -> Bool {
        for i in cardViews.indices.reversed() {
            let body = cardViews[i]
            guard !body.isHidden, body.alpha > 0.01, body.bounds.contains(body.convert(point, from: self)) else { continue }
            if canEditCards {
                selectedCardIndex = i
                return true
            }
            if case .tape(var tape) = cards[i] {
                tape.revealed.toggle()
                onChange?(i, .tape(tape))
                return true
            }
        }
        return deselectAll()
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

    private func layoutHandles(_ handles: [LassoCorner: CornerArcHandleView], around rect: CGRect, hidden: Bool) {
        for (corner, handle) in handles {
            handle.isHidden = hidden
            if !hidden { handle.center = corner.point(in: rect) }
        }
    }

    @objc private func resizeSelectedCard(_ gesture: UIPanGestureRecognizer) {
        guard let tag = gesture.view?.tag else { return }
        resizeCard(cornerTag: tag, phase: gesture.state, translation: gesture.translation(in: self))
    }

    func resizeCard(cornerTag: Int, phase: UIGestureRecognizer.State, translation: CGPoint) {
        guard let corner = LassoCorner(rawValue: cornerTag) else { return }
        if phase == .began {
            guard rotation == nil, movingCard == nil, cardResize == nil, canEditCards, let i = selectedCardIndex, cards.indices.contains(i),
                  cardViews.indices.contains(i), cards[i].rect.width > 0, cards[i].rect.height > 0 else { return }
            let frame = unrotatedFrame(cardViews[i])
            guard frame.width > 0, frame.height > 0 else { return }
            rotateHandle.isHidden = true
            cardResize = CardResize(index: i, corner: corner, frame: frame, card: cards[i], scale: max(0.001, lastScale))
            cardCornerHandles[corner]?.setActive(true)
            cardBar.isHidden = true
            return
        }
        guard let start = cardResize, start.corner == corner else { return }
        guard phase == .changed || phase == .ended, translation.x.isFinite, translation.y.isFinite else {
            cancelCardResize()
            return
        }
        let translation = translation.applying(CGAffineTransform(rotationAngle: -start.card.radians))
        let frame = start.frame
        let minimum = min(min(frame.width, frame.height), max(24, 20 * start.scale))
        let minFactor = max(0.2, minimum / min(frame.width, frame.height))
        let sx = max(minimum, frame.width + (corner.left ? -translation.x : translation.x)) / frame.width
        let sy = max(minimum, frame.height + (corner.top ? -translation.y : translation.y)) / frame.height
        let maxFactor = min(6, 8192 / max(start.card.rect.width, start.card.rect.height))
        let factor = min(maxFactor, max(minFactor, (sx + sy) / 2))
        func anchored(_ rect: CGRect) -> CGRect {
            let scaled = corner.scaled(rect, by: factor)
            let shift = CGPoint(x: scaled.midX - rect.midX, y: scaled.midY - rect.midY)
            let rotated = shift.applying(CGAffineTransform(rotationAngle: start.card.radians))
            return scaled.offsetBy(dx: rotated.x - shift.x, dy: rotated.y - shift.y)
        }
        let preview = anchored(frame)
        var updated = start.card
        updated.rect = anchored(start.card.rect)
        let view = cardViews[start.index]
        view.center = CGPoint(x: preview.midX, y: preview.midY)
        let zoom = preview.width / max(0.001, view.bounds.width)
        view.transform = CGAffineTransform(rotationAngle: start.card.radians).scaledBy(x: zoom, y: zoom)
        styleResizableCard(view)
        layoutCardHandles(view)
        if phase == .ended {
            cardResize = nil
            cardCornerHandles[corner]?.setActive(false)
            if let graph = view as? GraphViewportView {
                layoutGraph(graph, size: preview.size, scale: start.scale, angle: updated.radians)
            }
            onChange?(start.index, updated)
            updateCardBar()
        } else {
            onLiveChange?(start.index, updated)
        }
    }

    private func cancelCardResize(restoreLiveCard: Bool = true) {
        guard let start = cardResize else { return }
        cardResize = nil
        cardCornerHandles[start.corner]?.setActive(false)
        let view = cardViews[start.index]
        if !(view is GraphViewportView) { view.bounds.size = start.card.rect.size }
        view.center = CGPoint(x: start.frame.midX, y: start.frame.midY)
        let zoom = start.frame.width / max(0.001, view.bounds.width)
        view.transform = CGAffineTransform(rotationAngle: start.card.radians).scaledBy(x: zoom, y: zoom)
        if restoreLiveCard { onLiveChange?(start.index, start.card) }
        updateCardBar()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        rotateHandle.style(active: rotation != nil)
        lassoBox.layer.borderColor = SFDesignTokens.accent.withAlphaComponent(0.55).resolvedColor(with: traitCollection).cgColor
        if let i = selectedCardIndex, cardViews.indices.contains(i) {
            styleResizableCard(cardViews[i])
        }
    }

    private func styleResizableCard(_ view: UIView) {
        let zoom = max(0.001, hypot(view.transform.a, view.transform.b))
        view.layer.cornerCurve = .circular
        view.layer.cornerRadius = 10 / zoom
        view.layer.borderWidth = 1 / zoom
        view.layer.borderColor = SFDesignTokens.accent.withAlphaComponent(0.45).resolvedColor(with: traitCollection).cgColor
    }

    @objc private func moveLasso(_ gesture: UIPanGestureRecognizer) {
        transformLasso(cornerTag: nil, phase: gesture.state, translation: gesture.translation(in: self))
    }

    @objc private func resizeLasso(_ gesture: UIPanGestureRecognizer) {
        guard let tag = gesture.view?.tag else { return }
        transformLasso(cornerTag: tag, phase: gesture.state, translation: gesture.translation(in: self))
    }

    // The engine owns one preview. Only the recognizer that began it may finish it.
    func transformLasso(cornerTag: Int?, phase: UIGestureRecognizer.State, translation: CGPoint) {
        let corner = cornerTag.flatMap { LassoCorner(rawValue: $0) }
        guard cornerTag == nil || corner != nil else { return }
        if phase == .began {
            guard lassoTransform == nil, let rect = lassoScreenRect, !rect.isEmpty,
                  rect.width.isFinite, rect.height.isFinite, rect.midX.isFinite, rect.midY.isFinite,
                  onBeginTransformSelection?() == true else { return }
            let anchor = CGPoint(x: corner.map { $0.left ? rect.maxX : rect.minX } ?? rect.midX,
                                 y: corner.map { $0.top ? rect.maxY : rect.minY } ?? rect.midY)
            lassoTransform = LassoTransform(corner: corner, start: rect, anchor: screenToWorld(anchor), scale: lastScale)
            if let corner { lassoCornerHandles[corner]?.setActive(true) }
            lassoBar.isHidden = true
            return
        }
        guard let active = lassoTransform, active.corner == corner else { return }
        guard phase == .changed || phase == .ended,
              translation.x.isFinite, translation.y.isFinite else { cancelLassoTransform(); return }
        let start = active.start
        let dx = corner == nil ? translation.x / active.scale : 0
        let dy = corner == nil ? translation.y / active.scale : 0
        var factor: CGFloat = 1
        let frame: CGRect
        if let corner {
            // Project onto the original diagonal so grabbing off-center never jumps.
            let x = corner.left ? -translation.x : translation.x
            let y = corner.top ? -translation.y : translation.y
            let delta = (x * start.width + y * start.height) / (start.width * start.width + start.height * start.height)
            let minimum = min(1, max(0.25, 24 / min(start.width, start.height)))
            factor = min(4, max(minimum, 1 + delta))
            frame = corner.scaled(start, by: factor)
        } else {
            frame = start.offsetBy(dx: translation.x, dy: translation.y)
        }
        guard onPreviewTransformSelection?(dx, dy, factor, active.anchor) == true else {
            cancelLassoTransform()
            return
        }
        lassoBox.frame = frame
        layoutHandles(lassoCornerHandles, around: frame, hidden: false)
        if phase == .ended { finishLassoTransform(cancel: false) }
    }

    func cancelLassoTransform() {
        finishLassoTransform(cancel: true)
    }

    private func finishLassoTransform(cancel: Bool) {
        guard let active = lassoTransform else { return }
        lassoTransform = nil
        if let corner = active.corner { lassoCornerHandles[corner]?.setActive(false) }
        onCommitTransformSelection?(cancel)
        updateLassoBar()
    }

    private func updateInteractions() {
        let allowedTypes: [NSNumber] = editingCards
            ? [
                NSNumber(value: UITouch.TouchType.direct.rawValue),
                NSNumber(value: UITouch.TouchType.indirectPointer.rawValue),
                NSNumber(value: UITouch.TouchType.pencil.rawValue)
            ]
            : [
                NSNumber(value: UITouch.TouchType.direct.rawValue),
                NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)
            ]
        for recognizer in rotateHandle.gestureRecognizers ?? [] { recognizer.allowedTouchTypes = allowedTypes }
        for (i, v) in cardViews.enumerated() {
            let selected = canEditCards && selectedCardIndex == i
            if case .geogebra = cards[i] {
                v.isUserInteractionEnabled = true
                if let geo = v as? GeoGebraCardView {
                    geo.allowBodyHit = selected
                    geo.badgeButton.isHidden = selected
                }
            } else {
                v.isUserInteractionEnabled = selected
            }
            for gr in v.gestureRecognizers ?? [] {
                if gr is UIPanGestureRecognizer || gr is UIPinchGestureRecognizer {
                    gr.isEnabled = selected
                }
                gr.allowedTouchTypes = allowedTypes
            }
        }
    }

    func refreshTextFonts() {
        for (card, view) in zip(cards, cardViews) {
            guard case .text(let text) = card, let label = view as? UILabel else { continue }
            label.font = SFFontCatalogStore.resolveFont(postScriptName: text.fontName, size: text.fontSize)
        }
    }

    func display(_ items: [OverlayCard]) {
        // The compositor already contains the replacement page. Do not replay the old formula.
        finishRotation(restore: false)
        bodyTransform = nil
        cancelCardResize(restoreLiveCard: false)
        if let i = selectedCardIndex, !items.indices.contains(i) || cards[i].cardID != items[i].cardID {
            selectedCardIndex = nil
        }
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
                label.font = SFFontCatalogStore.resolveFont(postScriptName: t.fontName, size: t.fontSize)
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
            case .image(let item, _):
                // Composited under ink by Metal Pass 2b; this view is only a transparent hot region.
                let image = UIView()
                image.backgroundColor = .clear
                image.accessibilityLabel = item.caption
                v = image
            case .geogebra(let item, _):
                let geoCard = GeoGebraCardView(title: item.title)
                geoCard.badgeButton.addAction(UIAction { [weak self, weak geoCard] _ in
                    guard let self, let geoCard, self.cardViews.indices.contains(index),
                          self.cardViews[index] === geoCard, case .geogebra(let current, _) = self.cards[index] else { return }
                    self.onEditGeoGebraCard?(index, current)
                }, for: .touchUpInside)
                v = geoCard
            case .graph(let g):
                let graph = GraphViewportView(frame: .zero)
                graph.apply(card: g)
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
            v.isMultipleTouchEnabled = true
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
            if card.supportsDoubleTapEdit {
                let edit = UITapGestureRecognizer(target: self, action: #selector(doubleTapFormula(_:)))
                edit.numberOfTapsRequired = 2
                singleTap.require(toFail: edit)
                v.addGestureRecognizer(edit)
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
        for handle in cardCornerHandles.values { bringSubviewToFront(handle) }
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

    // During a corner drag scale the existing layer. Redraw at the new resolution on release.
    private func layoutGraph(_ graph: GraphViewportView, size: CGSize, scale: CGFloat, angle: CGFloat) {
        let factor = max(1, max(size.width, size.height) / 2400)
        let target = CGSize(width: size.width / factor, height: size.height / factor)
        if graph.bounds.size != target {
            graph.bounds = CGRect(origin: .zero, size: target)
            graph.setNeedsDisplay()
        }
        graph.transform = CGAffineTransform(rotationAngle: angle).scaledBy(x: factor, y: factor)
        graph.contentZoomScale = max(0.1, scale / factor)
    }

    func position(worldToScreen: (CGPoint) -> CGPoint, scale: CGFloat) {
        let origin = worldToScreen(.zero)
        guard scale.isFinite, scale > 0, origin.x.isFinite, origin.y.isFinite else { return }
        if lastScale != scale || lastWorldOrigin != origin {
            cancelLassoTransform()
            cancelCardTransforms()
        }
        lastScale = scale
        lastWorldOrigin = origin
        for (index, v) in cardViews.enumerated() {
            if cardResize?.index == index || rotation?.index == index || movingCard == index { continue }
            let r = cards[index].rect
            v.center = worldToScreen(CGPoint(x: r.midX, y: r.midY))
            if let graph = v as? GraphViewportView {
                let size = CGSize(width: r.width * scale, height: r.height * scale)
                layoutGraph(graph, size: size, scale: scale, angle: cards[index].radians)
            } else {
                v.bounds = CGRect(origin: .zero, size: r.size)
                v.transform = CGAffineTransform(rotationAngle: cards[index].radians).scaledBy(x: scale, y: scale)
            }
        }
        updateCardBar()
    }

    private func currentCardIndex(_ gesture: UIGestureRecognizer) -> Int? {
        guard let view = gesture.view, cardViews.indices.contains(view.tag), cardViews[view.tag] === view else { return nil }
        return view.tag
    }

    @objc private func tapCard(_ gesture: UITapGestureRecognizer) {
        guard let i = currentCardIndex(gesture) else { return }
        if canEditCards {
            // In Pencil-only / pointer mode, tapping a tape selects it (reveal via explicit cardBar action).
            toggleCardSelection(at: i)
        } else if case .tape(var tape) = cards[i] {
            tape.revealed.toggle()
            onChange?(i, .tape(tape))
        }
    }

    @objc private func doubleTapFormula(_ gesture: UITapGestureRecognizer) {
        guard let i = currentCardIndex(gesture), cards[i].supportsDoubleTapEdit else { return }
        onEdit?(i)
    }

    @objc private func doubleTapGeoGebraCard(_ gesture: UITapGestureRecognizer) {
        guard let i = currentCardIndex(gesture),
              case .geogebra(let item, _) = cards[i] else { return }
        onEditGeoGebraCard?(i, item)
    }

    func toggleCardSelection(at index: Int) {
        guard canEditCards, cards.indices.contains(index) else { return }
        selectedCardIndex = selectedCardIndex == index ? nil : index
    }

    private func updateCardBar() {
        if cardResize != nil || rotation != nil || movingCard != nil { return }
        rotateHandle.isHidden = true
        let selected = canEditCards ? selectedCardIndex : nil
        if let i = selected, cards.indices.contains(i) {
            layoutCardHandles(cardViews[i])
        } else {
            layoutHandles(cardCornerHandles, around: .zero, hidden: true)
        }
        for (i, v) in cardViews.enumerated() {
            if case .formula(let item) = cards[i], item.bgColorARGB >> 24 == 0 {
                v.backgroundColor = selected == i ? SFDesignTokens.accent.withAlphaComponent(0.045) : .clear
            }
            if selected == i {
                styleResizableCard(v)
            } else if v is GeoGebraCardView {
                v.layer.borderWidth = 1
                SFDesignTokens.setBorder(v, color: SFDesignTokens.hairlineBorder, width: v.layer.borderWidth)
            } else {
                v.layer.cornerRadius = 10
                v.layer.cornerCurve = .continuous
                v.layer.borderWidth = 0
            }
        }
        if let i = selected, cards.indices.contains(i), cards[i].canCopy {
            if cCopy.superview == nil { cardBar.contentStack.insertArrangedSubview(cCopy, at: 2) }
        } else if cCopy.superview != nil {
            cardBar.contentStack.removeArrangedSubview(cCopy)
            cCopy.removeFromSuperview()
        }
        if let i = selected, cards.indices.contains(i), case .image = cards[i] {
            if cCrop.superview == nil { cardBar.contentStack.insertArrangedSubview(cCrop, at: 2) }
        } else if cCrop.superview != nil {
            cardBar.contentStack.removeArrangedSubview(cCrop)
            cCrop.removeFromSuperview()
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
        layoutRotation(cardViews[idx])
    }

    @objc private func transformCard(_ gesture: UIGestureRecognizer) {
        guard let i = currentCardIndex(gesture) else { return }
        transformBody(at: i, phase: gesture.state,
                      translation: (gesture as? UIPanGestureRecognizer)?.translation(in: self) ?? .zero,
                      pinch: (gesture as? UIPinchGestureRecognizer)?.scale)
    }

    func transformBody(at index: Int, phase: UIGestureRecognizer.State, translation: CGPoint, pinch: CGFloat?) {
        guard rotation == nil, cardResize == nil, canEditCards, selectedCardIndex == index,
              cardViews.indices.contains(index) else { return }
        let view = cardViews[index]
        if phase == .began {
            guard bodyTransform == nil else { return }
            bodyTransform = BodyTransform(index: index, pinch: pinch != nil, center: view.center, transform: view.transform)
            rotateHandle.isHidden = true
            cardBar.isHidden = true
        }
        guard let start = bodyTransform, start.index == index, start.pinch == (pinch != nil) else { return }
        guard phase == .began || phase == .changed || phase == .ended,
              translation.x.isFinite, translation.y.isFinite else { cancelBodyTransform(); return }

        var card = cards[index]
        let rect = card.rect
        if let pinch {
            guard pinch.isFinite, pinch > 0 else { cancelBodyTransform(); return }
            let scaled = card.scaledRect(by: min(8, max(0.1, pinch)))
            let factor = scaled.width / rect.width
            card.rect = scaled
            view.transform = start.transform.scaledBy(x: factor, y: factor)
        } else {
            let moved = rect.offsetBy(dx: translation.x / lastScale, dy: translation.y / lastScale)
            guard abs(moved.minX) <= 1e8, abs(moved.minY) <= 1e8 else { cancelBodyTransform(); return }
            card.rect = moved
            view.center = CGPoint(x: start.center.x + translation.x, y: start.center.y + translation.y)
        }
        styleResizableCard(view)
        layoutCardHandles(view)
        if phase == .ended {
            bodyTransform = nil
            if let graph = view as? GraphViewportView {
                let size = CGSize(width: card.rect.width * lastScale, height: card.rect.height * lastScale)
                layoutGraph(graph, size: size, scale: lastScale, angle: card.radians)
            }
            onChange?(index, card)
            updateCardBar()
        } else {
            onLiveChange?(index, card)
        }
    }

    private func cancelBodyTransform() {
        guard let start = bodyTransform else { return }
        bodyTransform = nil
        let view = cardViews[start.index]
        view.transform = start.transform
        view.center = start.center
        onLiveChange?(start.index, cards[start.index])
        updateCardBar()
    }

    private func cancelCardTransforms() {
        finishRotation(restore: true)
        cancelCardResize()
        cancelBodyTransform()
    }

    /// Temporarily hides selection chrome (`lassoBox`, corner handles, `lassoBar`, `cardBar`)
    /// while executing a snapshot closure so exported or OCR/AI images never capture UI borders.
    func withChromeHidden<T>(_ body: () -> T) -> T {
        let hidden = rotateHandle.isHidden
        let hudHidden = rotationHUD.isHidden
        rotateHandle.isHidden = true
        rotationHUD.isHidden = true
        defer { rotateHandle.isHidden = hidden; rotationHUD.isHidden = hudHidden }
        // GeoGebra artwork is already in the Metal snapshot. Its UIKit badge
        // and hairline are editing affordances, including on unselected cards.
        let geoViews = cardViews.compactMap { $0 as? GeoGebraCardView }.filter { !$0.isHidden }
        for geo in geoViews { geo.isHidden = true }
        defer { for geo in geoViews { geo.isHidden = false } }
        let savedHandles = cardCornerHandles.mapValues(\.isHidden)
        for handle in cardCornerHandles.values { handle.isHidden = true }
        let selected = selectedCardIndex.flatMap { cardViews.indices.contains($0) ? cardViews[$0] : nil }
        let border = selected?.layer.borderWidth
        let background = selected?.backgroundColor
        selected?.layer.borderWidth = 0
        if let i = selectedCardIndex, cards.indices.contains(i), case .formula = cards[i] {
            selected?.backgroundColor = .clear
        }
        let wasLassoBoxHidden = lassoBox.isHidden
        let wasHandleHidden = lassoCornerHandles.mapValues(\.isHidden)
        let wasLassoBarHidden = lassoBar.isHidden
        let wasCardBarHidden = cardBar.isHidden
        lassoBox.isHidden = true
        for handle in lassoCornerHandles.values { handle.isHidden = true }
        lassoBar.isHidden = true
        cardBar.isHidden = true
        defer {
            for (corner, hidden) in savedHandles { cardCornerHandles[corner]?.isHidden = hidden }
            if let border { selected?.layer.borderWidth = border }
            selected?.backgroundColor = background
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
            layoutHandles(lassoCornerHandles, around: .zero, hidden: true)
            lassoBar.isHidden = true
            return
        }
        lassoBox.isHidden = false
        lassoBar.isHidden = lassoTransform != nil
        guard lassoTransform == nil else { return }
        lassoBox.frame = rect
        layoutHandles(lassoCornerHandles, around: rect, hidden: false)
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
    private let toggle = SFDesignTokens.button()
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

        let close = SFDesignTokens.button()
        close.setImage(UIImage(systemName: "xmark"), for: .normal)
        close.accessibilityLabel = "关闭计时器"
        close.addAction(UIAction { [weak self] _ in
            self?.pause()
            self?.isHidden = true
        }, for: .touchUpInside)

        let mode = SFDesignTokens.button()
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

    var countdownRemaining: Int? {
        guard duration > 0 else { return nil }
        let seconds = anchor.map { Int(accumulated + ProcessInfo.processInfo.systemUptime - $0) } ?? elapsed
        return max(0, duration - seconds)
    }

    func startCountdown(minutes: Int) {
        guard [1, 3, 5, 10].contains(minutes) else { return }
        pause()
        duration = minutes * 60
        accumulated = 0
        refresh()
        toggleTimer()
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

/// Pure, unit-testable geometry solver for the V22 classroom spotlight mask (§45–§47).
struct SFSpotlightGeometry {
    static let shapeDefaultsKey = "sf.spotlight.shape"
    static let radiusDefaultsKey = "sf.spotlight.radius"
    static let rectWidthDefaultsKey = "sf.spotlight.rectWidth"
    static let rectHeightDefaultsKey = "sf.spotlight.rectHeight"

    static let defaultRadius: CGFloat = 140
    static let defaultRectSize = CGSize(width: 420, height: 200)
    static let minRadius: CGFloat = 60
    static let maxRadius: CGFloat = 420
    static let minRectWidth: CGFloat = 100
    static let minRectHeight: CGFloat = 64
    static let rectCornerRadius: CGFloat = 12
    static let handleHitRadius: CGFloat = 28

    enum DragMode: Equatable {
        case none
        case move
        case circleResize
        case leftEdge
        case rightEdge
        case topEdge
        case bottomEdge
        case topLeft
        case topRight
        case bottomLeft
        case bottomRight

        var isCorner: Bool {
            switch self {
            case .topLeft, .topRight, .bottomLeft, .bottomRight: return true
            default: return false
            }
        }
    }

    static func availableRect(bounds: CGRect, safeAreaInsets: UIEdgeInsets, controlBarMaxY: CGFloat) -> CGRect {
        let minX = bounds.minX + safeAreaInsets.left + 16
        let maxX = bounds.maxX - safeAreaInsets.right - 16
        let minY = max(bounds.minY + safeAreaInsets.top + 16, controlBarMaxY + 14)
        let maxY = bounds.maxY - safeAreaInsets.bottom - 16
        let w = max(24, maxX - minX)
        let h = max(24, maxY - minY)
        return CGRect(x: min(minX, maxX), y: min(minY, maxY), width: w, height: h)
    }

    static func clampedRadius(_ r: CGFloat, in avail: CGRect) -> CGFloat {
        let cap = min(maxRadius, min(avail.width, avail.height) * 0.5)
        let floorVal = min(minRadius, cap)
        guard r.isFinite else { return min(defaultRadius, cap) }
        return max(floorVal, min(cap, r))
    }

    static func clampedRectSize(_ size: CGSize, bounds: CGRect, avail: CGRect) -> CGSize {
        let maxW = min(avail.width, max(200, bounds.width - 32))
        let maxH = min(avail.height, max(160, bounds.height - 96))
        let minW = min(minRectWidth, maxW)
        let minH = min(minRectHeight, maxH)
        let w = size.width.isFinite ? max(minW, min(maxW, size.width)) : min(defaultRectSize.width, maxW)
        let h = size.height.isFinite ? max(minH, min(maxH, size.height)) : min(defaultRectSize.height, maxH)
        return CGSize(width: w, height: h)
    }

    static func clampedCenter(_ c: CGPoint, halfWidth: CGFloat, halfHeight: CGFloat, in avail: CGRect) -> CGPoint {
        let minX = avail.minX + halfWidth
        let maxX = avail.maxX - halfWidth
        let minY = avail.minY + halfHeight
        let maxY = avail.maxY - halfHeight
        let x = minX <= maxX ? max(minX, min(maxX, c.x)) : avail.midX
        let y = minY <= maxY ? max(minY, min(maxY, c.y)) : avail.midY
        return CGPoint(x: x, y: y)
    }

    static func apertureRect(center: CGPoint, radius: CGFloat, rectSize: CGSize, isCircle: Bool) -> CGRect {
        if isCircle {
            return CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        }
        return CGRect(x: center.x - rectSize.width * 0.5, y: center.y - rectSize.height * 0.5, width: rectSize.width, height: rectSize.height)
    }

    static func handleCenters(for rect: CGRect, isCircle: Bool) -> [(DragMode, CGPoint)] {
        if isCircle {
            return [
                (.circleResize, CGPoint(x: rect.midX, y: rect.minY)),
                (.circleResize, CGPoint(x: rect.midX, y: rect.maxY)),
                (.circleResize, CGPoint(x: rect.minX, y: rect.midY)),
                (.circleResize, CGPoint(x: rect.maxX, y: rect.midY))
            ]
        }
        return [
            (.topLeft, CGPoint(x: rect.minX, y: rect.minY)),
            (.topRight, CGPoint(x: rect.maxX, y: rect.minY)),
            (.bottomLeft, CGPoint(x: rect.minX, y: rect.maxY)),
            (.bottomRight, CGPoint(x: rect.maxX, y: rect.maxY)),
            (.leftEdge, CGPoint(x: rect.minX, y: rect.midY)),
            (.rightEdge, CGPoint(x: rect.maxX, y: rect.midY)),
            (.topEdge, CGPoint(x: rect.midX, y: rect.minY)),
            (.bottomEdge, CGPoint(x: rect.midX, y: rect.maxY))
        ]
    }

    /// Nearest handle within 28 pt; corners win exact ties so small 64pt-tall strips keep edge & corner access.
    static func hitTestHandle(at point: CGPoint, rect: CGRect, isCircle: Bool) -> DragMode {
        var bestMode: DragMode = .move
        var bestDist = handleHitRadius + 0.0001
        for (mode, center) in handleCenters(for: rect, isCircle: isCircle) {
            let d = hypot(point.x - center.x, point.y - center.y)
            guard d <= handleHitRadius else { continue }
            if d < bestDist - 0.01 || (abs(d - bestDist) <= 0.01 && mode.isCorner && !bestMode.isCorner) {
                bestDist = d
                bestMode = mode
            }
        }
        return bestMode
    }

    static func solveRectDrag(
        mode: DragMode,
        startRect: CGRect,
        translation: CGPoint,
        bounds: CGRect,
        avail: CGRect
    ) -> CGRect {
        let maxW = min(avail.width, max(200, bounds.width - 32))
        let maxH = min(avail.height, max(160, bounds.height - 96))
        let minW = min(minRectWidth, maxW)
        let minH = min(minRectHeight, maxH)

        var L = startRect.minX
        var R = startRect.maxX
        var T = startRect.minY
        var B = startRect.maxY

        switch mode {
        case .leftEdge, .topLeft, .bottomLeft:
            let lo = max(avail.minX, R - maxW)
            let hi = R - minW
            L = max(lo, min(hi, startRect.minX + translation.x))
        case .rightEdge, .topRight, .bottomRight:
            let lo = L + minW
            let hi = min(avail.maxX, L + maxW)
            R = max(lo, min(hi, startRect.maxX + translation.x))
        default:
            break
        }

        switch mode {
        case .topEdge, .topLeft, .topRight:
            let lo = max(avail.minY, B - maxH)
            let hi = B - minH
            T = max(lo, min(hi, startRect.minY + translation.y))
        case .bottomEdge, .bottomLeft, .bottomRight:
            let lo = T + minH
            let hi = min(avail.maxY, T + maxH)
            B = max(lo, min(hi, startRect.maxY + translation.y))
        default:
            break
        }

        if mode == .move {
            let c = clampedCenter(
                CGPoint(x: startRect.midX + translation.x, y: startRect.midY + translation.y),
                halfWidth: startRect.width * 0.5,
                halfHeight: startRect.height * 0.5,
                in: avail
            )
            return CGRect(x: c.x - startRect.width * 0.5, y: c.y - startRect.height * 0.5, width: startRect.width, height: startRect.height)
        }
        return CGRect(x: L, y: T, width: R - L, height: B - T)
    }

    static func solveUniformRectPinch(
        startSize: CGSize,
        center: CGPoint,
        scale: CGFloat,
        bounds: CGRect,
        avail: CGRect
    ) -> CGSize {
        let maxW = min(avail.width, max(200, bounds.width - 32), max(1, min(center.x - avail.minX, avail.maxX - center.x) * 2))
        let maxH = min(avail.height, max(160, bounds.height - 96), max(1, min(center.y - avail.minY, avail.maxY - center.y) * 2))
        let minW = min(minRectWidth, maxW)
        let minH = min(minRectHeight, maxH)
        guard startSize.width > 1, startSize.height > 1 else { return startSize }
        let sMin = max(minW / startSize.width, minH / startSize.height)
        let sMax = min(maxW / startSize.width, maxH / startSize.height)
        let clampedScale = sMin <= sMax ? max(sMin, min(sMax, scale)) : 1.0
        return CGSize(width: startSize.width * clampedScale, height: startSize.height * clampedScale)
    }
}

/// Interactive classroom presentation spotlight mask (V22 §44–§47, 100% pure UIKit).
final class SpotlightOverlayView: UIView, UIGestureRecognizerDelegate {
    enum MaskShape: Int {
        case circle = 0
        case rectangle = 1
    }

    private let defaults: UserDefaults
    private var centerPt = CGPoint.zero
    private var hasInitializedCenter = false
    private var holeRadius: CGFloat = SFSpotlightGeometry.defaultRadius
    private var rectSize: CGSize = SFSpotlightGeometry.defaultRectSize
    private var maskAlpha: CGFloat = 0.72
    private var softEdge: Bool = true
    private(set) var isPinnedState: Bool = false
    private(set) var isFollowingPencil: Bool = false
    private var allowWritingThrough: Bool = true
    weak var pencilForwardTarget: UIView?
    var syncToExternalDisplay: Bool = false
    private var shape: MaskShape = .circle

    // Relative gesture snapshot
    private var dragMode: SFSpotlightGeometry.DragMode = .none
    private var dragStartPoint: CGPoint = .zero
    private var dragStartCenter: CGPoint = .zero
    private var dragStartRect: CGRect = .zero
    private var dragStartRadius: CGFloat = SFSpotlightGeometry.defaultRadius
    private var pinchStartRadius: CGFloat = SFSpotlightGeometry.defaultRadius
    private var pinchStartSize: CGSize = SFSpotlightGeometry.defaultRectSize
    private var isPinching = false

    private let controlBar = UIView()
    private let controlGlass = SFGlassMaterialView(interactive: false, shape: .capsule, fallbackColor: UIColor(white: 0.14, alpha: 0.94))
    private let circleBtn = SFDesignTokens.button()
    private let rectBtn = SFDesignTokens.button()
    private let divider = UIView()
    private let moreBtn = SFDesignTokens.button()
    private let exitBtn = SFDesignTokens.button()
    private var panGR: UIPanGestureRecognizer!
    private var pinchGR: UIPinchGestureRecognizer!
    private var doubleTapGR: UITapGestureRecognizer!
    private var didFireClose = false
    private var isCompactBar = false

    // GPU 渲染图层（替代全屏 CPU draw；均插入 controlBar.layer 下方）
    private let maskLayer = CAShapeLayer()
    private let softEdgeLayers: [CAShapeLayer] = (0..<3).map { _ in CAShapeLayer() }
    private let borderLayer = CAShapeLayer()
    private let handleLayer = CAShapeLayer()

    var onClose: (() -> Void)?

    // Testing accessors
    var shapeForTesting: MaskShape { shape }
    var apertureRectForTesting: CGRect {
        SFSpotlightGeometry.apertureRect(center: centerPt, radius: holeRadius, rectSize: rectSize, isCircle: shape == .circle)
    }
    var circleButtonForTesting: UIButton { circleBtn }
    var rectButtonForTesting: UIButton { rectBtn }
    var moreButtonForTesting: UIButton { moreBtn }
    var exitButtonForTesting: UIButton { exitBtn }
    var spotlightMaskLayerForTesting: CAShapeLayer { maskLayer }

    init(frame: CGRect = .zero, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        super.init(frame: frame)
        backgroundColor = .clear
        overrideUserInterfaceStyle = .dark
        isMultipleTouchEnabled = true
        loadPreferences()

        buildControlBar()
        installLayers()
        installGestures()
        refreshControlBar()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    private func loadPreferences() {
        let rawShape = defaults.object(forKey: SFSpotlightGeometry.shapeDefaultsKey) as? Int ?? 0
        shape = MaskShape(rawValue: rawShape) ?? .circle
        if let r = defaults.object(forKey: SFSpotlightGeometry.radiusDefaultsKey) as? Double, r.isFinite {
            holeRadius = max(SFSpotlightGeometry.minRadius, min(SFSpotlightGeometry.maxRadius, CGFloat(r)))
        }
        let rw = (defaults.object(forKey: SFSpotlightGeometry.rectWidthDefaultsKey) as? Double).flatMap { $0.isFinite ? CGFloat($0) : nil } ?? SFSpotlightGeometry.defaultRectSize.width
        let rh = (defaults.object(forKey: SFSpotlightGeometry.rectHeightDefaultsKey) as? Double).flatMap { $0.isFinite ? CGFloat($0) : nil } ?? SFSpotlightGeometry.defaultRectSize.height
        rectSize = CGSize(width: max(SFSpotlightGeometry.minRectWidth, rw), height: max(SFSpotlightGeometry.minRectHeight, rh))
    }

    private func buildControlBar() {
        controlBar.translatesAutoresizingMaskIntoConstraints = false
        controlGlass.isUserInteractionEnabled = false
        controlGlass.translatesAutoresizingMaskIntoConstraints = false
        controlBar.addSubview(controlGlass)

        circleBtn.addAction(UIAction { [weak self] _ in self?.setShape(.circle) }, for: .touchUpInside)
        rectBtn.addAction(UIAction { [weak self] _ in self?.setShape(.rectangle) }, for: .touchUpInside)

        divider.backgroundColor = UIColor.white.withAlphaComponent(0.22)
        divider.translatesAutoresizingMaskIntoConstraints = false
        divider.widthAnchor.constraint(equalToConstant: 0.5).isActive = true
        divider.heightAnchor.constraint(equalToConstant: 18).isActive = true

        configureBarIcon(moreBtn, symbol: "ellipsis", label: "更多聚光灯选项", tint: .white)
        moreBtn.showsMenuAsPrimaryAction = true

        configureBarIcon(exitBtn, symbol: "xmark", label: "退出聚光灯", tint: UIColor(red: 1.0, green: 0.45, blue: 0.45, alpha: 1.0))
        exitBtn.addAction(UIAction { [weak self] _ in self?.closeSpotlight() }, for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [circleBtn, rectBtn, divider, moreBtn, exitBtn])
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        // 将按钮栈直接挂到 controlBar（叠在 controlGlass 之上），controlGlass 仅作背景材质。
        // 修复根因：controlGlass.isUserInteractionEnabled = false 会让其 contentView 下的按钮
        // 全部 hitTest 失败，进而被 controlBar.hitTest 兜底吞掉所有点击。
        controlBar.addSubview(stack)
        addSubview(controlBar)

        NSLayoutConstraint.activate([
            controlBar.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor, constant: 14),
            controlBar.centerXAnchor.constraint(equalTo: centerXAnchor),
            controlBar.heightAnchor.constraint(equalToConstant: 42),

            controlGlass.topAnchor.constraint(equalTo: controlBar.topAnchor),
            controlGlass.bottomAnchor.constraint(equalTo: controlBar.bottomAnchor),
            controlGlass.leadingAnchor.constraint(equalTo: controlBar.leadingAnchor),
            controlGlass.trailingAnchor.constraint(equalTo: controlBar.trailingAnchor),

            stack.topAnchor.constraint(equalTo: controlBar.topAnchor, constant: 3),
            stack.bottomAnchor.constraint(equalTo: controlBar.bottomAnchor, constant: -3),
            stack.leadingAnchor.constraint(equalTo: controlBar.leadingAnchor, constant: 6),
            stack.trailingAnchor.constraint(equalTo: controlBar.trailingAnchor, constant: -6)
        ])

        accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: "切换圆形与矩形") { [weak self] _ in
                guard let self, !self.isPinnedState else { return false }
                self.setShape(self.shape == .circle ? .rectangle : .circle)
                return true
            },
            UIAccessibilityCustomAction(name: "增大聚光范围") { [weak self] _ in self?.accessibilityAdjustSize(delta: 24) ?? false },
            UIAccessibilityCustomAction(name: "缩小聚光范围") { [weak self] _ in self?.accessibilityAdjustSize(delta: -24) ?? false }
        ]
    }

    private func configureBarIcon(_ b: UIButton, symbol: String, label: String, tint: UIColor) {
        b.setImage(UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold)), for: .normal)
        b.tintColor = tint
        b.accessibilityLabel = label
        b.widthAnchor.constraint(equalToConstant: 36).isActive = true
        b.heightAnchor.constraint(equalToConstant: 36).isActive = true
    }

    /// Inserts all GPU layers below `controlBar.layer` so the top bar stays interactive and on top.
    private func installLayers() {
        let ordered: [CAShapeLayer] = [maskLayer] + softEdgeLayers + [borderLayer, handleLayer]
        for (i, l) in ordered.enumerated() {
            l.frame = bounds
            l.contentsScale = UIScreen.main.scale
            layer.insertSublayer(l, at: UInt32(i))
        }
    }

    private func installGestures() {
        let allowed: [NSNumber] = [
            NSNumber(value: UITouch.TouchType.direct.rawValue),
            NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)
        ]

        panGR = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        panGR.maximumNumberOfTouches = 1
        panGR.allowedTouchTypes = allowed
        panGR.delegate = self
        addGestureRecognizer(panGR)

        pinchGR = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        pinchGR.allowedTouchTypes = allowed
        pinchGR.delegate = self
        addGestureRecognizer(pinchGR)

        doubleTapGR = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTapGR.numberOfTapsRequired = 2
        doubleTapGR.allowedTouchTypes = allowed
        doubleTapGR.delegate = self
        addGestureRecognizer(doubleTapGR)
    }

    private var currentAvailableRect: CGRect {
        let barMaxY = controlBar.frame.maxY > 0 ? controlBar.frame.maxY : (safeAreaInsets.top + 56)
        return SFSpotlightGeometry.availableRect(bounds: bounds, safeAreaInsets: safeAreaInsets, controlBarMaxY: barMaxY)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let nextCompact = bounds.width < 430
        if nextCompact != isCompactBar {
            isCompactBar = nextCompact
            refreshControlBar()
        }
        guard bounds.width > 40, bounds.height > 40 else { return }
        let avail = currentAvailableRect
        if !hasInitializedCenter {
            hasInitializedCenter = true
            centerPt = CGPoint(x: avail.midX, y: avail.midY)
        }
        // Temporarily clamp display dimensions without overwriting stored user preferences.
        let rDisplay = SFSpotlightGeometry.clampedRadius(holeRadius, in: avail)
        let sDisplay = SFSpotlightGeometry.clampedRectSize(rectSize, bounds: bounds, avail: avail)
        let halfW = shape == .circle ? rDisplay : sDisplay.width * 0.5
        let halfH = shape == .circle ? rDisplay : sDisplay.height * 0.5
        centerPt = SFSpotlightGeometry.clampedCenter(centerPt, halfWidth: halfW, halfHeight: halfH, in: avail)
        if dragMode != .none { cancelActiveGestures() }
        syncLayerFrames()
        updateSpotlightLayers()
    }

    func presentSpotlight() {
        didFireClose = false
        isHidden = false
        superview?.bringSubviewToFront(self)
        refreshControlBar()
        updateSpotlightLayers()
    }

    func closeSpotlight() {
        cancelActiveGestures()
        pencilRoute.cancel()
        isHidden = true
        guard !didFireClose else { return }
        didFireClose = true
        onClose?()
    }

    func setShape(_ next: MaskShape) {
        guard !isPinnedState else { return }
        guard shape != next else { return }
        shape = next
        defaults.set(next.rawValue, forKey: SFSpotlightGeometry.shapeDefaultsKey)
        let avail = currentAvailableRect
        let rDisplay = SFSpotlightGeometry.clampedRadius(holeRadius, in: avail)
        let sDisplay = SFSpotlightGeometry.clampedRectSize(rectSize, bounds: bounds, avail: avail)
        centerPt = SFSpotlightGeometry.clampedCenter(
            centerPt,
            halfWidth: shape == .circle ? rDisplay : sDisplay.width * 0.5,
            halfHeight: shape == .circle ? rDisplay : sDisplay.height * 0.5,
            in: avail
        )
        refreshControlBar()
        updateSpotlightLayers()
    }

    func setPinned(_ pinned: Bool) {
        isPinnedState = pinned
        if pinned {
            isFollowingPencil = false
            cancelActiveGestures()
        }
        refreshControlBar()
        updateSpotlightLayers()
    }

    func setFollowPencil(_ follow: Bool) {
        isFollowingPencil = follow
        if follow {
            isPinnedState = false
        }
        refreshControlBar()
        updateSpotlightLayers()
    }

    private func refreshControlBar() {
        func styleShape(_ btn: UIButton, symbol: String, title: String, selected: Bool) {
            var cfg = UIButton.Configuration.filled()
            cfg.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold))
            cfg.title = isCompactBar ? nil : title
            cfg.imagePadding = isCompactBar ? 0 : 5
            cfg.cornerStyle = .capsule
            if selected {
                cfg.baseBackgroundColor = UIColor(red: 0x40 / 255.0, green: 0x9C / 255.0, blue: 1.0, alpha: 0.28)
                cfg.baseForegroundColor = UIColor(red: 0x93 / 255.0, green: 0xC5 / 255.0, blue: 1.0, alpha: 1.0)
            } else {
                cfg.baseBackgroundColor = .clear
                cfg.baseForegroundColor = .white
            }
            cfg.contentInsets = .init(top: 6, leading: isCompactBar ? 9 : 11, bottom: 6, trailing: isCompactBar ? 9 : 11)
            cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { inc in
                var out = inc; out.font = .systemFont(ofSize: 13, weight: .semibold); return out
            }
            btn.configuration = cfg
            btn.accessibilityLabel = title
            btn.accessibilityTraits = selected ? [.button, .selected] : .button
            btn.accessibilityHint = isPinnedState ? "取消固定后调整" : nil
            btn.isEnabled = true
        }
        styleShape(circleBtn, symbol: "circle", title: "圆形", selected: shape == .circle)
        styleShape(rectBtn, symbol: "rectangle", title: "矩形", selected: shape == .rectangle)

        var sections: [UIMenuElement] = [
            UIMenu(title: "遮罩强度", options: .displayInline, children: [
                UIAction(title: "柔和 55%", state: abs(maskAlpha - 0.55) < 0.05 ? .on : .off) { [weak self] _ in self?.maskAlpha = 0.55; self?.updateSpotlightLayers() },
                UIAction(title: "标准 72%", state: abs(maskAlpha - 0.72) < 0.05 ? .on : .off) { [weak self] _ in self?.maskAlpha = 0.72; self?.updateSpotlightLayers() },
                UIAction(title: "深邃 88%", state: abs(maskAlpha - 0.88) < 0.05 ? .on : .off) { [weak self] _ in self?.maskAlpha = 0.88; self?.updateSpotlightLayers() }
            ])
        ]
        if shape == .circle {
            sections.append(UIMenu(title: "圆形范围", options: .displayInline, children: [
                UIAction(title: "小 (100 pt)") { [weak self] _ in self?.applyRadiusPreset(100) },
                UIAction(title: "中 (150 pt)") { [weak self] _ in self?.applyRadiusPreset(150) },
                UIAction(title: "大 (240 pt)") { [weak self] _ in self?.applyRadiusPreset(240) }
            ]))
        }
        sections.append(UIMenu(title: "控制模式", options: .displayInline, children: [
            UIAction(title: "柔边过渡", state: softEdge ? .on : .off) { [weak self] _ in self?.softEdge.toggle(); self?.updateSpotlightLayers() },
            UIAction(title: "固定位置", state: isPinnedState ? .on : .off) { [weak self] _ in guard let self else { return }; self.setPinned(!self.isPinnedState) },
            UIAction(title: "跟随笔尖", state: isFollowingPencil ? .on : .off) { [weak self] _ in guard let self else { return }; self.setFollowPencil(!self.isFollowingPencil) },
            UIAction(title: "允许 Pencil 穿透书写", state: allowWritingThrough ? .on : .off) { [weak self] _ in self?.allowWritingThrough.toggle() },
            UIAction(title: "同步外接投影（仅正式内容）", state: syncToExternalDisplay ? .on : .off) { [weak self] _ in self?.syncToExternalDisplay.toggle() }
        ]))
        moreBtn.menu = UIMenu(title: "聚光灯设置", children: sections)
    }

    private func applyRadiusPreset(_ r: CGFloat) {
        guard !isPinnedState else { return }
        holeRadius = SFSpotlightGeometry.clampedRadius(r, in: currentAvailableRect)
        defaults.set(Double(holeRadius), forKey: SFSpotlightGeometry.radiusDefaultsKey)
        updateSpotlightLayers()
    }

    private func accessibilityAdjustSize(delta: CGFloat) -> Bool {
        guard !isPinnedState else { return false }
        let avail = currentAvailableRect
        if shape == .circle {
            holeRadius = SFSpotlightGeometry.clampedRadius(holeRadius + delta, in: avail)
            defaults.set(Double(holeRadius), forKey: SFSpotlightGeometry.radiusDefaultsKey)
        } else {
            rectSize = SFSpotlightGeometry.clampedRectSize(CGSize(width: rectSize.width + delta, height: rectSize.height + delta * 0.5), bounds: bounds, avail: avail)
            defaults.set(Double(rectSize.width), forKey: SFSpotlightGeometry.rectWidthDefaultsKey)
            defaults.set(Double(rectSize.height), forKey: SFSpotlightGeometry.rectHeightDefaultsKey)
        }
        updateSpotlightLayers()
        return true
    }

    func updatePencilLocation(_ pt: CGPoint) {
        guard !isHidden, isFollowingPencil, !isPinnedState, dragMode == .none, !isPinching else { return }
        let avail = currentAvailableRect
        let rDisplay = SFSpotlightGeometry.clampedRadius(holeRadius, in: avail)
        let sDisplay = SFSpotlightGeometry.clampedRectSize(rectSize, bounds: bounds, avail: avail)
        centerPt = SFSpotlightGeometry.clampedCenter(
            pt,
            halfWidth: shape == .circle ? rDisplay : sDisplay.width * 0.5,
            halfHeight: shape == .circle ? rDisplay : sDisplay.height * 0.5,
            in: avail
        )
        updateSpotlightLayers()
    }

    private func cancelActiveGestures() {
        dragMode = .none
        isPinching = false
    }

    private let pencilRoute = PencilRoute()

    override func willMove(toWindow newWindow: UIWindow?) {
        if newWindow == nil { pencilRoute.cancel() }
        super.willMove(toWindow: newWindow)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        let pencil = pencilRoute.begin(touches, target: pencilForwardTarget) { touch in
            allowWritingThrough && !(touch.view?.isDescendant(of: controlBar) ?? false)
        }
        if !pencil.isEmpty { pencilRoute.destination(for: pencil)?.touchesBegan(pencil, with: event) }
        if pencil.count == touches.count { return }
        let rest = pencil.isEmpty ? touches : touches.subtracting(pencil)
        if !rest.isEmpty { super.touchesBegan(rest, with: event) }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        let pencil = pencilRoute.owned(touches)
        if !pencil.isEmpty { pencilRoute.destination(for: pencil)?.touchesMoved(pencil, with: event) }
        if pencil.count == touches.count { return }
        let rest = pencil.isEmpty ? touches : touches.subtracting(pencil)
        if !rest.isEmpty { super.touchesMoved(rest, with: event) }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        let pencil = pencilRoute.owned(touches)
        if !pencil.isEmpty { pencilRoute.destination(for: pencil)?.touchesEnded(pencil, with: event) }
        if !pencil.isEmpty { pencilRoute.finish(cancelled: false) }
        if pencil.count == touches.count { return }
        let rest = pencil.isEmpty ? touches : touches.subtracting(pencil)
        if !rest.isEmpty { super.touchesEnded(rest, with: event) }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        let pencil = pencilRoute.owned(touches)
        if !pencil.isEmpty { pencilRoute.destination(for: pencil)?.touchesCancelled(pencil, with: event) }
        if !pencil.isEmpty { pencilRoute.finish(cancelled: true) }
        if pencil.count == touches.count { return }
        let rest = pencil.isEmpty ? touches : touches.subtracting(pencil)
        if !rest.isEmpty { super.touchesCancelled(rest, with: event) }
    }

    override func touchesEstimatedPropertiesUpdated(_ touches: Set<UITouch>) {
        let pencil = pencilRoute.owned(touches, estimates: true)
        if !pencil.isEmpty { pencilRoute.destination(for: pencil)?.touchesEstimatedPropertiesUpdated(pencil) }
        if pencil.count == touches.count { return }
        let rest = pencil.isEmpty ? touches : touches.subtracting(pencil)
        if !rest.isEmpty { super.touchesEstimatedPropertiesUpdated(rest) }
    }

    // Per-touch routing: controlBar hits real buttons; Pencil passes straight through when allowed (V22 §46.1).
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden, alpha > 0.01, bounds.contains(point) else { return nil }
        let barLocal = convert(point, to: controlBar)
        if controlBar.bounds.contains(barLocal) {
            return controlBar.hitTest(barLocal, with: event) ?? controlBar
        }
        if allowWritingThrough, let touches = event?.allTouches, !touches.isEmpty,
           touches.allSatisfy({ $0.type == .pencil }) {
            return nil
        }
        return self
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if touch.type == .pencil { return false }
        let barLocal = touch.location(in: controlBar)
        if controlBar.bounds.contains(barLocal) { return false }
        return true
    }

    override func accessibilityPerformEscape() -> Bool {
        closeSpotlight()
        return true
    }

    // MARK: - GPU Layer Rendering (CAShapeLayer, replaces full-screen CPU draw)

    /// Keeps every spotlight layer's frame/scale glued to the current bounds.
    private func syncLayerFrames() {
        let all: [CAShapeLayer] = [maskLayer] + softEdgeLayers + [borderLayer, handleLayer]
        for l in all {
            l.frame = bounds
            l.contentsScale = UIScreen.main.scale
        }
    }

    /// Rebuilds all spotlight layer paths. Wrapped in a transaction so the
    /// discrete path swaps never animate (no flicker during drag/pinch).
    private func updateSpotlightLayers() {
        let all: [CAShapeLayer] = [maskLayer] + softEdgeLayers + [borderLayer, handleLayer]
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        guard bounds.width > 10, bounds.height > 10 else {
            for l in all { l.path = nil }
            CATransaction.commit()
            return
        }

        let avail = currentAvailableRect
        let rDisplay = SFSpotlightGeometry.clampedRadius(holeRadius, in: avail)
        let sDisplay = SFSpotlightGeometry.clampedRectSize(rectSize, bounds: bounds, avail: avail)
        let aperture = SFSpotlightGeometry.apertureRect(center: centerPt, radius: rDisplay, rectSize: sDisplay, isCircle: shape == .circle)

        // 1) Mask: full-screen black with a punched aperture (even-odd).
        //    When soft edge is on, the hole opens up to the outermost ring so the
        //    rings can paint their own gradient without double-blending.
        let maskPath = UIBezierPath(rect: bounds)
        maskPath.append(apertureBezier(for: aperture, expand: softEdge ? 18 : 0))
        maskPath.usesEvenOddFillRule = true
        maskLayer.path = maskPath.cgPath
        maskLayer.fillRule = .evenOdd
        maskLayer.fillColor = UIColor.black.withAlphaComponent(maskAlpha).cgColor
        maskLayer.strokeColor = nil

        // 2) Soft-edge rings, each a donut (outer hole punched out of inner) via even-odd.
        let rings: [(outer: CGFloat, inner: CGFloat, scale: CGFloat)] = [
            (outer: 18, inner: 10, scale: 0.28),
            (outer: 10, inner: 4, scale: 0.55),
            (outer: 4, inner: 0, scale: 0.80)
        ]
        for (i, ring) in rings.enumerated() {
            let layer = softEdgeLayers[i]
            if softEdge {
                let ringPath = apertureBezier(for: aperture, expand: ring.outer)
                ringPath.append(apertureBezier(for: aperture, expand: ring.inner))
                ringPath.usesEvenOddFillRule = true
                layer.path = ringPath.cgPath
                layer.fillRule = .evenOdd
                layer.fillColor = UIColor.black.withAlphaComponent(maskAlpha * (1.0 - ring.scale)).cgColor
                layer.strokeColor = nil
            } else {
                layer.path = nil
            }
        }

        // 3) Border stroke on the main aperture.
        borderLayer.path = apertureBezier(for: aperture, expand: 0).cgPath
        borderLayer.fillColor = nil
        borderLayer.strokeColor = UIColor.white.withAlphaComponent(0.78).cgColor
        borderLayer.lineWidth = 1.5

        // 4) Handles (temporary UI only; never saved or exported).
        if isPinnedState {
            handleLayer.path = nil
        } else {
            handleLayer.path = handlesBezier(for: aperture).cgPath
            handleLayer.fillColor = UIColor.white.withAlphaComponent(0.92).cgColor
            handleLayer.strokeColor = UIColor.black.withAlphaComponent(0.22).cgColor
            handleLayer.lineWidth = 0.75
            // 去除逐帧高斯模糊阴影：GPU 层不再走 CPU 的 ctx.setShadow(blur:3)，避免每帧模糊开销。
        }

        CATransaction.commit()
    }

    /// Aperture outline (oval or rounded rect) expanded outward by `expand`.
    private func apertureBezier(for aperture: CGRect, expand: CGFloat) -> UIBezierPath {
        let r = aperture.insetBy(dx: -expand, dy: -expand)
        if shape == .circle {
            return UIBezierPath(ovalIn: r)
        }
        return UIBezierPath(roundedRect: r, cornerRadius: SFSpotlightGeometry.rectCornerRadius + expand)
    }

    /// All resize handles as a single fillable/strokable path.
    private func handlesBezier(for aperture: CGRect) -> UIBezierPath {
        let path = UIBezierPath()
        if shape == .circle {
            for (_, pt) in SFSpotlightGeometry.handleCenters(for: aperture, isCircle: true) {
                let d: CGFloat = 8
                path.append(UIBezierPath(ovalIn: CGRect(x: pt.x - d * 0.5, y: pt.y - d * 0.5, width: d, height: d)))
            }
        } else {
            for (mode, pt) in SFSpotlightGeometry.handleCenters(for: aperture, isCircle: false) {
                if mode.isCorner {
                    let d: CGFloat = 10
                    path.append(UIBezierPath(ovalIn: CGRect(x: pt.x - d * 0.5, y: pt.y - d * 0.5, width: d, height: d)))
                } else {
                    let isVert = (mode == .leftEdge || mode == .rightEdge)
                    let pill = CGRect(
                        x: pt.x - (isVert ? 2 : 13),
                        y: pt.y - (isVert ? 13 : 2),
                        width: isVert ? 4 : 26,
                        height: isVert ? 26 : 4
                    )
                    path.append(UIBezierPath(roundedRect: pill, cornerRadius: 2))
                }
            }
        }
        return path
    }

    // MARK: - Relative Gesture State Machine (§46.2)

    @objc private func handlePan(_ gr: UIPanGestureRecognizer) {
        guard !isPinnedState, !isPinching else { return }
        let avail = currentAvailableRect
        switch gr.state {
        case .began:
            isFollowingPencil = false
            let t = gr.translation(in: self)
            let loc = gr.location(in: self)
            dragStartPoint = CGPoint(x: loc.x - t.x, y: loc.y - t.y)
            dragStartCenter = centerPt
            dragStartRadius = SFSpotlightGeometry.clampedRadius(holeRadius, in: avail)
            let sDisplay = SFSpotlightGeometry.clampedRectSize(rectSize, bounds: bounds, avail: avail)
            dragStartRect = SFSpotlightGeometry.apertureRect(center: centerPt, radius: dragStartRadius, rectSize: sDisplay, isCircle: shape == .circle)
            dragMode = SFSpotlightGeometry.hitTestHandle(at: dragStartPoint, rect: dragStartRect, isCircle: shape == .circle)
        case .changed:
            let t = gr.translation(in: self)
            let cur = gr.location(in: self)
            if shape == .circle {
                if dragMode == .circleResize {
                    let d0 = hypot(dragStartPoint.x - dragStartCenter.x, dragStartPoint.y - dragStartCenter.y)
                    let d1 = hypot(cur.x - dragStartCenter.x, cur.y - dragStartCenter.y)
                    holeRadius = SFSpotlightGeometry.clampedRadius(dragStartRadius + (d1 - d0), in: avail)
                } else {
                    centerPt = SFSpotlightGeometry.clampedCenter(
                        CGPoint(x: dragStartCenter.x + t.x, y: dragStartCenter.y + t.y),
                        halfWidth: dragStartRadius,
                        halfHeight: dragStartRadius,
                        in: avail
                    )
                }
            } else {
                let next = SFSpotlightGeometry.solveRectDrag(mode: dragMode, startRect: dragStartRect, translation: t, bounds: bounds, avail: avail)
                centerPt = CGPoint(x: next.midX, y: next.midY)
                rectSize = next.size
            }
            updateSpotlightLayers()
        case .ended:
            if shape == .circle {
                defaults.set(Double(holeRadius), forKey: SFSpotlightGeometry.radiusDefaultsKey)
            } else {
                defaults.set(Double(rectSize.width), forKey: SFSpotlightGeometry.rectWidthDefaultsKey)
                defaults.set(Double(rectSize.height), forKey: SFSpotlightGeometry.rectHeightDefaultsKey)
            }
            dragMode = .none
        case .cancelled, .failed:
            centerPt = dragStartCenter
            holeRadius = dragStartRadius
            rectSize = dragStartRect.size
            dragMode = .none
            updateSpotlightLayers()
        default:
            break
        }
    }

    @objc private func handlePinch(_ gr: UIPinchGestureRecognizer) {
        guard !isPinnedState else { return }
        let avail = currentAvailableRect
        switch gr.state {
        case .began:
            isPinching = true
            isFollowingPencil = false
            dragMode = .none
            pinchStartRadius = SFSpotlightGeometry.clampedRadius(holeRadius, in: avail)
            pinchStartSize = SFSpotlightGeometry.clampedRectSize(rectSize, bounds: bounds, avail: avail)
        case .changed:
            if shape == .circle {
                holeRadius = SFSpotlightGeometry.clampedRadius(pinchStartRadius * gr.scale, in: avail)
            } else {
                rectSize = SFSpotlightGeometry.solveUniformRectPinch(startSize: pinchStartSize, center: centerPt, scale: gr.scale, bounds: bounds, avail: avail)
            }
            updateSpotlightLayers()
        case .ended:
            isPinching = false
            if shape == .circle {
                defaults.set(Double(holeRadius), forKey: SFSpotlightGeometry.radiusDefaultsKey)
            } else {
                defaults.set(Double(rectSize.width), forKey: SFSpotlightGeometry.rectWidthDefaultsKey)
                defaults.set(Double(rectSize.height), forKey: SFSpotlightGeometry.rectHeightDefaultsKey)
            }
        case .cancelled, .failed:
            isPinching = false
            holeRadius = pinchStartRadius
            rectSize = pinchStartSize
            updateSpotlightLayers()
        default:
            break
        }
    }

    @objc private func handleDoubleTap(_ gr: UITapGestureRecognizer) {
        guard !isPinnedState else { return }
        setShape(shape == .circle ? .rectangle : .circle)
    }
}
