import UIKit
import SFModel
import SFUIKitDesign
import SFCalculatorFeature

/// Renders interactive pure-UIKit canvas overlays aligned pixel-locked with world coordinates:
/// Text cards, Image/GeoGebra snapshot cards, Graph cards, Study Tape Masks, and Lasso action bar.
final class CanvasOverlayLayerView: UIView {
    private var cards: [OverlayCard] = []
    private var cardViews: [UIView] = []
    var onEdit: ((Int) -> Void)?
    var onDuplicate: ((Int) -> Void)?
    var onScale: ((Int, CGFloat) -> Void)?
    var onDelete: ((Int) -> Void)?
    var onChange: ((Int, OverlayCard) -> Void)?
    var editingCards = false {
        didSet {
            updateInteractions()
            if !editingCards { selectedCardIndex = nil }
        }
    }
    var lassoScreenRect: CGRect? {
        didSet { updateLassoBar() }
    }

    var onDeleteSelection: (() -> Void)?
    var onMoveSelection: ((CGFloat, CGFloat) -> Void)?
    var onScaleSelection: ((CGFloat) -> Void)?
    var onDuplicateSelection: (() -> Void)?
    var onClearSelection: (() -> Void)?
    var onOcrTextSelection: (() -> Void)?
    var onOcrFormulaSelection: (() -> Void)?
    var onAskAISelection: (() -> Void)?
    var onMaskSelection: (() -> Void)?

    private let lassoBox = UIView()
    private let lassoBar = SFFloatingPillView(axis: .horizontal)
    private let lassoScroll = UIScrollView()
    private let lassoResizeHandle = UIView()
    private var lassoResizeStartFrame = CGRect.zero
    private let cardBar = SFFloatingPillView(axis: .horizontal)
    private var selectedCardIndex: Int? {
        didSet { updateCardBar() }
    }
    private var original = CGRect.zero
    private var lastScale: CGFloat = 1.0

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

        lassoResizeHandle.backgroundColor = .clear
        lassoResizeHandle.isHidden = true
        lassoResizeHandle.accessibilityLabel = "拖动缩放选区"
        lassoResizeHandle.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(resizeLasso(_:))))
        let handleDot = UIView()
        handleDot.backgroundColor = SFDesignTokens.surfaceElevated
        handleDot.layer.cornerRadius = 11
        handleDot.layer.borderWidth = 2.5
        handleDot.layer.borderColor = SFDesignTokens.accent.resolvedColor(with: traitCollection).cgColor
        handleDot.isUserInteractionEnabled = false
        handleDot.translatesAutoresizingMaskIntoConstraints = false
        lassoResizeHandle.addSubview(handleDot)
        NSLayoutConstraint.activate([
            handleDot.centerXAnchor.constraint(equalTo: lassoResizeHandle.centerXAnchor),
            handleDot.centerYAnchor.constraint(equalTo: lassoResizeHandle.centerYAnchor),
            handleDot.widthAnchor.constraint(equalToConstant: 22),
            handleDot.heightAnchor.constraint(equalToConstant: 22)
        ])
        addSubview(lassoResizeHandle)

        let toText = UIButton(type: .system)
        toText.setTitle("转文字", for: .normal)
        toText.titleLabel?.font = .systemFont(ofSize: 12, weight: .semibold)
        toText.addAction(UIAction { [weak self] _ in self?.onOcrTextSelection?() }, for: .touchUpInside)

        let toFormula = UIButton(type: .system)
        toFormula.setTitle("转公式", for: .normal)
        toFormula.titleLabel?.font = .systemFont(ofSize: 12, weight: .semibold)
        toFormula.addAction(UIAction { [weak self] _ in self?.onOcrFormulaSelection?() }, for: .touchUpInside)

        let askAI = UIButton(type: .system)
        askAI.setTitle("AI 解答", for: .normal)
        askAI.tintColor = .systemOrange
        askAI.titleLabel?.font = .systemFont(ofSize: 12, weight: .semibold)
        askAI.addAction(UIAction { [weak self] _ in self?.onAskAISelection?() }, for: .touchUpInside)

        let maskBtn = UIButton(type: .system)
        maskBtn.setTitle("加胶带", for: .normal)
        maskBtn.tintColor = .systemBrown
        maskBtn.titleLabel?.font = .systemFont(ofSize: 12, weight: .medium)
        maskBtn.addAction(UIAction { [weak self] _ in self?.onMaskSelection?() }, for: .touchUpInside)

        let dupBtn = UIButton(type: .system)
        dupBtn.setTitle("复制", for: .normal)
        dupBtn.titleLabel?.font = .systemFont(ofSize: 12, weight: .medium)
        dupBtn.addAction(UIAction { [weak self] _ in self?.onDuplicateSelection?() }, for: .touchUpInside)

        let scaleUpBtn = UIButton(type: .system)
        scaleUpBtn.setImage(UIImage(systemName: "plus.magnifyingglass"), for: .normal)
        scaleUpBtn.accessibilityLabel = "放大选区"
        scaleUpBtn.addAction(UIAction { [weak self] _ in self?.onScaleSelection?(1.16) }, for: .touchUpInside)

        let scaleDownBtn = UIButton(type: .system)
        scaleDownBtn.setImage(UIImage(systemName: "minus.magnifyingglass"), for: .normal)
        scaleDownBtn.accessibilityLabel = "缩小选区"
        scaleDownBtn.addAction(UIAction { [weak self] _ in self?.onScaleSelection?(0.86) }, for: .touchUpInside)

        let moveRight = UIButton(type: .system)
        moveRight.setTitle("右移", for: .normal)
        moveRight.titleLabel?.font = .systemFont(ofSize: 12, weight: .medium)
        moveRight.addAction(UIAction { [weak self] _ in self?.onMoveSelection?(40, 0) }, for: .touchUpInside)

        let moveDown = UIButton(type: .system)
        moveDown.setTitle("下移", for: .normal)
        moveDown.titleLabel?.font = .systemFont(ofSize: 12, weight: .medium)
        moveDown.addAction(UIAction { [weak self] _ in self?.onMoveSelection?(0, 40) }, for: .touchUpInside)

        let delBtn = UIButton(type: .system)
        delBtn.setImage(UIImage(systemName: "trash"), for: .normal)
        delBtn.tintColor = .systemRed
        delBtn.accessibilityLabel = "删除"
        delBtn.addAction(UIAction { [weak self] _ in self?.onDeleteSelection?() }, for: .touchUpInside)

        let closeBtn = UIButton(type: .system)
        closeBtn.setImage(UIImage(systemName: "xmark"), for: .normal)
        closeBtn.accessibilityLabel = "取消选择"
        closeBtn.addAction(UIAction { [weak self] _ in self?.onClearSelection?() }, for: .touchUpInside)

        let actionRow = UIStackView(arrangedSubviews: [toText, toFormula, askAI, maskBtn, dupBtn, scaleUpBtn, scaleDownBtn, moveRight, moveDown, delBtn, closeBtn])
        actionRow.alignment = .center
        actionRow.spacing = 8
        actionRow.translatesAutoresizingMaskIntoConstraints = false
        lassoScroll.showsHorizontalScrollIndicator = false
        lassoScroll.translatesAutoresizingMaskIntoConstraints = false
        lassoScroll.addSubview(actionRow)
        lassoBar.contentStack.addArrangedSubview(lassoScroll)
        NSLayoutConstraint.activate([
            actionRow.topAnchor.constraint(equalTo: lassoScroll.contentLayoutGuide.topAnchor),
            actionRow.bottomAnchor.constraint(equalTo: lassoScroll.contentLayoutGuide.bottomAnchor),
            actionRow.leadingAnchor.constraint(equalTo: lassoScroll.contentLayoutGuide.leadingAnchor, constant: 4),
            actionRow.trailingAnchor.constraint(equalTo: lassoScroll.contentLayoutGuide.trailingAnchor, constant: -4),
            actionRow.heightAnchor.constraint(equalTo: lassoScroll.frameLayoutGuide.heightAnchor),
            lassoScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 36)
        ])
        lassoBar.isHidden = true
        addSubview(lassoBar)

        // Floating card action pill shown when tapping a card in POINTER mode (aligned with Android).
        cardBar.translatesAutoresizingMaskIntoConstraints = true
        cardBar.contentStack.spacing = 8
        let cEdit = UIButton(type: .system)
        cEdit.setTitle("编辑", for: .normal)
        cEdit.titleLabel?.font = .systemFont(ofSize: 12, weight: .semibold)
        cEdit.addAction(UIAction { [weak self] _ in
            guard let i = self?.selectedCardIndex else { return }
            self?.selectedCardIndex = nil
            self?.onEdit?(i)
        }, for: .touchUpInside)

        let cDup = UIButton(type: .system)
        cDup.setTitle("复制", for: .normal)
        cDup.titleLabel?.font = .systemFont(ofSize: 12, weight: .medium)
        cDup.addAction(UIAction { [weak self] _ in
            guard let i = self?.selectedCardIndex else { return }
            self?.onDuplicate?(i)
            self?.selectedCardIndex = nil
        }, for: .touchUpInside)

        let cUp = UIButton(type: .system)
        cUp.setImage(UIImage(systemName: "plus.magnifyingglass"), for: .normal)
        cUp.accessibilityLabel = "放大卡片"
        cUp.addAction(UIAction { [weak self] _ in
            guard let i = self?.selectedCardIndex else { return }
            self?.onScale?(i, 1.16)
        }, for: .touchUpInside)

        let cDown = UIButton(type: .system)
        cDown.setImage(UIImage(systemName: "minus.magnifyingglass"), for: .normal)
        cDown.accessibilityLabel = "缩小卡片"
        cDown.addAction(UIAction { [weak self] _ in
            guard let i = self?.selectedCardIndex else { return }
            self?.onScale?(i, 0.86)
        }, for: .touchUpInside)

        let cDel = UIButton(type: .system)
        cDel.setImage(UIImage(systemName: "trash"), for: .normal)
        cDel.tintColor = .systemRed
        cDel.accessibilityLabel = "删除卡片"
        cDel.addAction(UIAction { [weak self] _ in
            guard let i = self?.selectedCardIndex else { return }
            self?.selectedCardIndex = nil
            self?.onDelete?(i)
        }, for: .touchUpInside)

        let cClose = UIButton(type: .system)
        cClose.setImage(UIImage(systemName: "xmark"), for: .normal)
        cClose.accessibilityLabel = "关闭"
        cClose.addAction(UIAction { [weak self] _ in self?.selectedCardIndex = nil }, for: .touchUpInside)

        [cEdit, cDup, cUp, cDown, cDel, cClose].forEach { cardBar.contentStack.addArrangedSubview($0) }
        cardBar.isHidden = true
        addSubview(cardBar)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    // Pass touches through empty canvas areas straight to `CanvasMetalView`!
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
    }

    @objc private func moveLasso(_ gesture: UIPanGestureRecognizer) {
        guard let rect = lassoScreenRect else { return }
        let t = gesture.translation(in: self)
        if gesture.state == .changed {
            lassoBox.frame = rect.offsetBy(dx: t.x, dy: t.y)
            lassoResizeHandle.center = CGPoint(x: lassoBox.frame.maxX, y: lassoBox.frame.maxY)
        } else if gesture.state == .ended {
            onMoveSelection?(t.x / lastScale, t.y / lastScale)
        } else {
            lassoBox.frame = rect
            lassoResizeHandle.center = CGPoint(x: rect.maxX, y: rect.maxY)
        }
    }

    @objc private func resizeLasso(_ gesture: UIPanGestureRecognizer) {
        guard let rect = lassoScreenRect else { return }
        switch gesture.state {
        case .began:
            lassoResizeStartFrame = rect
        case .changed:
            let p = gesture.location(in: self)
            let w = max(24, p.x - lassoResizeStartFrame.minX)
            let h = max(24, p.y - lassoResizeStartFrame.minY)
            let scaleX = w / max(1, lassoResizeStartFrame.width)
            let scaleY = h / max(1, lassoResizeStartFrame.height)
            let factor = max(0.25, min(4.0, (scaleX + scaleY) * 0.5))
            let nw = lassoResizeStartFrame.width * factor
            let nh = lassoResizeStartFrame.height * factor
            lassoBox.frame = CGRect(
                x: lassoResizeStartFrame.midX - nw * 0.5,
                y: lassoResizeStartFrame.midY - nh * 0.5,
                width: nw,
                height: nh
            )
            lassoResizeHandle.center = CGPoint(x: lassoBox.frame.maxX, y: lassoBox.frame.maxY)
        case .ended:
            let factor = max(0.25, min(4.0, lassoBox.frame.width / max(1, lassoResizeStartFrame.width)))
            if abs(factor - 1.0) > 0.02 {
                onScaleSelection?(factor)
            } else {
                updateLassoBar()
            }
        default:
            updateLassoBar()
        }
    }

    private func updateInteractions() {
        for (i, v) in cardViews.enumerated() {
            if case .tape = cards[i] { v.isUserInteractionEnabled = true }
            else { v.isUserInteractionEnabled = editingCards }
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
                label.textColor = .label
                label.backgroundColor = SFDesignTokens.surfaceElevated
                v = label
            case .image(let item, let data):
                let image = UIImageView(image: UIImage(data: data))
                image.accessibilityLabel = item.caption
                image.contentMode = .scaleAspectFit
                v = image
            case .graph(let g):
                let graph = GraphViewportView(frame: .zero)
                graph.expressions = g.expressions
                v = graph
            case .tape(let t):
                let label = UILabel()
                label.textAlignment = .center
                label.font = .systemFont(ofSize: 13, weight: .semibold)
                label.textColor = t.revealed ? SFDesignTokens.accentAmber : UIColor(red: 0.45, green: 0.28, blue: 0.04, alpha: 1)
                label.text = t.revealed ? "轻触重新遮盖" : t.label
                label.backgroundColor = t.revealed
                    ? SFDesignTokens.accentAmber.withAlphaComponent(0.12)
                    : UIColor(red: 0.996, green: 0.875, blue: 0.560, alpha: 0.96)
                v = label
            case .formula:
                // The actual formula is drawn by Metal. This view is a transparent hit target.
                v = UIView()
            }
            v.tag = index
            v.layer.cornerRadius = 10
            v.layer.cornerCurve = .continuous
            v.clipsToBounds = true
            v.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapCard(_:))))
            let pan = UIPanGestureRecognizer(target: self, action: #selector(transformCard(_:)))
            pan.maximumNumberOfTouches = 1
            v.addGestureRecognizer(pan)
            v.addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(transformCard(_:))))
            addSubview(v)
            cardViews.append(v)
        }
        updateInteractions()
        bringSubviewToFront(lassoBox)
        bringSubviewToFront(lassoResizeHandle)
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
        if editingCards {
            selectedCardIndex = (selectedCardIndex == i) ? nil : i
        } else if case .tape(var tape) = cards[i] {
            tape.revealed.toggle()
            onChange?(i, .tape(tape))
        }
    }

    private func updateCardBar() {
        for (i, v) in cardViews.enumerated() {
            if editingCards && selectedCardIndex == i {
                v.layer.borderWidth = 2
                v.layer.borderColor = SFDesignTokens.accent.cgColor
            } else {
                v.layer.borderWidth = 0
            }
        }
        guard editingCards, let idx = selectedCardIndex, cardViews.indices.contains(idx) else {
            cardBar.isHidden = true
            return
        }
        let rect = cardViews[idx].frame
        cardBar.isHidden = false
        let fitted = cardBar.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        let width = max(210, min(bounds.width - 24, fitted.width + 8))
        let height = max(38, fitted.height)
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
        guard editingCards, let v = gesture.view, cards.indices.contains(v.tag) else { return }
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

    /// Temporarily hides selection chrome (`lassoBox`, `lassoResizeHandle`, `lassoBar`, `cardBar`)
    /// while executing a snapshot closure so exported or OCR/AI images never capture UI borders.
    func withChromeHidden<T>(_ body: () -> T) -> T {
        let wasLassoBoxHidden = lassoBox.isHidden
        let wasResizeHidden = lassoResizeHandle.isHidden
        let wasLassoBarHidden = lassoBar.isHidden
        let wasCardBarHidden = cardBar.isHidden
        lassoBox.isHidden = true
        lassoResizeHandle.isHidden = true
        lassoBar.isHidden = true
        cardBar.isHidden = true
        defer {
            lassoBox.isHidden = wasLassoBoxHidden
            lassoResizeHandle.isHidden = wasResizeHidden
            lassoBar.isHidden = wasLassoBarHidden
            cardBar.isHidden = wasCardBarHidden
        }
        return body()
    }

    private func updateLassoBar() {
        guard let rect = lassoScreenRect else {
            lassoBox.isHidden = true
            lassoResizeHandle.isHidden = true
            lassoBar.isHidden = true
            return
        }
        lassoBox.isHidden = false
        lassoBox.frame = rect
        lassoResizeHandle.isHidden = false
        lassoResizeHandle.bounds = CGRect(x: 0, y: 0, width: 44, height: 44)
        lassoResizeHandle.center = CGPoint(x: rect.maxX, y: rect.maxY)
        lassoBar.isHidden = false
        let actionRowWidth = (lassoScroll.subviews.first?.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize).width ?? 420) + 16
        let width = max(240, min(bounds.width - 24, actionRowWidth))
        let height: CGFloat = 46
        let maxX = max(12, bounds.width - width - 12)
        let x = max(12, min(maxX, rect.midX - width * 0.5))
        let safeTop = safeAreaInsets.top + 60
        let safeBottom = max(safeTop, bounds.height - safeAreaInsets.bottom - 76 - height)
        let preferredY = rect.minY - height - 10 >= safeTop ? rect.minY - height - 10 : rect.maxY + 10
        let y = max(safeTop, min(safeBottom, preferredY))
        lassoBar.frame = CGRect(x: x, y: y, width: width, height: height)
    }
}

/// Slide-over quick scratchpad drawer aligned with Android `ScratchpadOverlay`.
final class ScratchpadDrawerView: UIView, UITextViewDelegate {
    private let placeholder = "临时演算草稿…"
    func textViewDidBeginEditing(_ textView: UITextView) {
        if textView.textColor == .placeholderText { textView.text = ""; textView.textColor = .label }
    }
    func textViewDidEndEditing(_ textView: UITextView) {
        if textView.text.isEmpty { textView.text = placeholder; textView.textColor = .placeholderText }
    }
    private let textView = UITextView()
    var onClose: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        let glass = SFGlassPanelView()
        addSubview(glass)
        NSLayoutConstraint.activate([
            glass.topAnchor.constraint(equalTo: topAnchor),
            glass.bottomAnchor.constraint(equalTo: bottomAnchor),
            glass.leadingAnchor.constraint(equalTo: leadingAnchor),
            glass.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])

        let title = UILabel()
        title.text = "随堂草稿纸"
        title.font = .preferredFont(forTextStyle: .headline)
        title.adjustsFontForContentSizeCategory = true
        title.accessibilityTraits = .header

        let clear = UIButton(type: .system)
        clear.setTitle("清空", for: .normal)
        clear.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        clear.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        clear.addAction(UIAction { [weak self] _ in self?.textView.text = "" }, for: .touchUpInside)

        let close = UIButton(type: .close)
        close.accessibilityLabel = "关闭草稿纸"
        close.widthAnchor.constraint(equalToConstant: 44).isActive = true
        close.heightAnchor.constraint(equalToConstant: 44).isActive = true
        close.addAction(UIAction { [weak self] _ in self?.endEditing(true); self?.onClose?(); self?.isHidden = true }, for: .touchUpInside)

        let header = UIStackView(arrangedSubviews: [title, clear, close])
        header.spacing = 8
        header.translatesAutoresizingMaskIntoConstraints = false

        textView.font = .preferredFont(forTextStyle: .body)
        textView.adjustsFontForContentSizeCategory = true
        textView.backgroundColor = .clear
        textView.delegate = self
        textViewDidEndEditing(textView)
        textView.translatesAutoresizingMaskIntoConstraints = false

        glass.contentView.addSubview(header)
        glass.contentView.addSubview(textView)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            header.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            header.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            textView.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 6),
            textView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            textView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            textView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -18)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }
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

/// Interactive classroom presentation spotlight mask with circle/rectangle mode & pinch resize.
final class SpotlightOverlayView: UIView {
    enum MaskShape: Int {
        case circle = 0
        case rectangle = 1
    }

    private var centerPt = CGPoint(x: 400, y: 300)
    private var holeRadius: CGFloat = 140
    private var shape: MaskShape = .circle
    private let shapeSeg = UISegmentedControl(items: ["圆形聚光灯", "矩形幕布"])

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        shapeSeg.selectedSegmentIndex = 0
        shapeSeg.backgroundColor = UIColor.systemBackground.withAlphaComponent(0.9)
        shapeSeg.translatesAutoresizingMaskIntoConstraints = false
        shapeSeg.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            self.shape = MaskShape(rawValue: self.shapeSeg.selectedSegmentIndex) ?? .circle
            self.setNeedsDisplay()
        }, for: .valueChanged)
        addSubview(shapeSeg)
        NSLayoutConstraint.activate([
            shapeSeg.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor, constant: 18),
            shapeSeg.centerXAnchor.constraint(equalTo: centerXAnchor)
        ])

        addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:))))
        addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:))))
        let close = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap))
        close.numberOfTapsRequired = 2
        addGestureRecognizer(close)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        ctx.setFillColor(UIColor.black.withAlphaComponent(0.70).cgColor)
        ctx.fill(rect)
        ctx.setBlendMode(.clear)
        if shape == .circle {
            let r = CGRect(x: centerPt.x - holeRadius, y: centerPt.y - holeRadius, width: holeRadius * 2, height: holeRadius * 2)
            ctx.fillEllipse(in: r)
            ctx.setBlendMode(.normal)
            ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.8).cgColor)
            ctx.setLineWidth(2)
            ctx.strokeEllipse(in: r)
        } else {
            let r = CGRect(x: centerPt.x - holeRadius * 1.45, y: centerPt.y - holeRadius * 0.72, width: holeRadius * 2.9, height: holeRadius * 1.44)
            let path = UIBezierPath(roundedRect: r, cornerRadius: 12)
            ctx.addPath(path.cgPath)
            ctx.fillPath()
            ctx.setBlendMode(.normal)
            ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.8).cgColor)
            ctx.setLineWidth(2)
            ctx.addPath(path.cgPath)
            ctx.strokePath()
        }
    }

    @objc private func handlePan(_ gr: UIPanGestureRecognizer) {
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
        isHidden = true
    }
}
