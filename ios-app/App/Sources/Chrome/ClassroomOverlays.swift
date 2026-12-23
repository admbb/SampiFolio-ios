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
    var onChange: ((Int, OverlayCard) -> Void)?
    var editingCards = false { didSet { updateInteractions() } }
    var lassoScreenRect: CGRect? {
        didSet { updateLassoBar() }
    }

    var onDeleteSelection: (() -> Void)?
    var onMoveSelection: ((CGFloat, CGFloat) -> Void)?
    var onClearSelection: (() -> Void)?

    private let lassoBox = UIView()
    private let lassoBar = SFFloatingPillView(axis: .horizontal)
    private var original = CGRect.zero
    private var lastScale: CGFloat = 1.0

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = true

        lassoBox.layer.borderColor = SFDesignTokens.accentBlue.cgColor
        lassoBox.layer.borderWidth = 1.8
        lassoBox.backgroundColor = SFDesignTokens.accentBlue.withAlphaComponent(0.08)
        lassoBox.isHidden = true
        lassoBox.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(moveLasso(_:))))
        lassoBar.translatesAutoresizingMaskIntoConstraints = true
        addSubview(lassoBox)

        let moveRight = UIButton(type: .system)
        moveRight.setTitle("右移", for: .normal)
        moveRight.titleLabel?.font = .systemFont(ofSize: 12, weight: .semibold)
        moveRight.addAction(UIAction { [weak self] _ in self?.onMoveSelection?(40, 0) }, for: .touchUpInside)

        let moveDown = UIButton(type: .system)
        moveDown.setTitle("下移", for: .normal)
        moveDown.titleLabel?.font = .systemFont(ofSize: 12, weight: .semibold)
        moveDown.addAction(UIAction { [weak self] _ in self?.onMoveSelection?(0, 40) }, for: .touchUpInside)

        let delBtn = UIButton(type: .system)
        delBtn.setTitle("删除", for: .normal)
        delBtn.tintColor = .systemRed
        delBtn.titleLabel?.font = .systemFont(ofSize: 12, weight: .semibold)
        delBtn.addAction(UIAction { [weak self] _ in self?.onDeleteSelection?() }, for: .touchUpInside)

        let closeBtn = UIButton(type: .system)
        closeBtn.setImage(UIImage(systemName: "xmark"), for: .normal)
        closeBtn.addAction(UIAction { [weak self] _ in self?.onClearSelection?() }, for: .touchUpInside)

        [moveRight, moveDown, delBtn, closeBtn].forEach { lassoBar.contentStack.addArrangedSubview($0) }
        lassoBar.isHidden = true
        addSubview(lassoBar)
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
        } else if gesture.state == .ended {
            onMoveSelection?(t.x / lastScale, t.y / lastScale)
        } else { lassoBox.frame = rect }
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
                label.font = .systemFont(ofSize: t.fontSize)
                label.backgroundColor = .secondarySystemBackground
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
                label.text = t.revealed ? "点击遮盖" : t.label
                label.backgroundColor = UIColor.systemOrange.withAlphaComponent(t.revealed ? 0.12 : 0.96)
                v = label
            case .formula:
                // The actual formula is drawn by Metal. This view is a transparent hit target.
                v = UIView()
            }
            v.tag = index
            v.layer.cornerRadius = 8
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
        bringSubviewToFront(lassoBar)
    }

    func position(worldToScreen: (CGPoint) -> CGPoint, scale: CGFloat) {
        lastScale = scale
        for (index, v) in cardViews.enumerated() {
            let r = cards[index].rect
            v.bounds = CGRect(origin: .zero, size: r.size)
            v.center = worldToScreen(CGPoint(x: r.midX, y: r.midY))
            v.transform = CGAffineTransform(scaleX: scale, y: scale)
        }
    }

    @objc private func tapCard(_ gesture: UITapGestureRecognizer) {
        guard let i = gesture.view?.tag, cards.indices.contains(i) else { return }
        if editingCards { onEdit?(i) }
        else if case .tape(var tape) = cards[i] {
            tape.revealed.toggle()
            onChange?(i, .tape(tape))
        }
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

    private func updateLassoBar() {
        guard let rect = lassoScreenRect else {
            lassoBox.isHidden = true
            lassoBar.isHidden = true
            return
        }
        lassoBox.isHidden = false
        lassoBox.frame = rect
        lassoBar.isHidden = false
        lassoBar.frame = CGRect(x: max(12, rect.midX - 96), y: max(60, rect.minY - 46), width: 192, height: 38)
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
        backgroundColor = UIColor.secondarySystemBackground.withAlphaComponent(0.96)
        layer.cornerRadius = 18
        layer.cornerCurve = .continuous
        layer.borderWidth = 0.75
        layer.borderColor = UIColor.separator.cgColor
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.18
        layer.shadowRadius = 16

        let title = UILabel()
        title.text = "随堂草稿纸"
        title.font = .systemFont(ofSize: 14, weight: .semibold)

        let clear = UIButton(type: .system)
        clear.setTitle("清空", for: .normal)
        clear.addAction(UIAction { [weak self] _ in self?.textView.text = "" }, for: .touchUpInside)

        let close = UIButton(type: .system)
        close.setImage(UIImage(systemName: "xmark.circle.fill"), for: .normal)
        close.addAction(UIAction { [weak self] _ in self?.endEditing(true); self?.onClose?(); self?.isHidden = true }, for: .touchUpInside)

        let header = UIStackView(arrangedSubviews: [title, clear, close])
        header.spacing = 8
        header.translatesAutoresizingMaskIntoConstraints = false

        textView.font = .systemFont(ofSize: 15)
        textView.backgroundColor = .clear
        textView.delegate = self
        textViewDidEndEditing(textView)
        textView.translatesAutoresizingMaskIntoConstraints = false

        addSubview(header)
        addSubview(textView)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            header.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            header.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            textView.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 6),
            textView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            textView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            textView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }
}

/// Classroom countdown/stopwatch timer pill.
final class ClassroomTimerPillView: UIView {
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
        backgroundColor = SFDesignTokens.surfaceLight
        layer.cornerRadius = 18
        layer.borderWidth = 0.5
        layer.borderColor = UIColor.separator.cgColor

        label.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        label.text = "00:00"

        toggle.setImage(UIImage(systemName: "play.fill"), for: .normal)
        toggle.addAction(UIAction { [weak self] _ in self?.toggleTimer() }, for: .touchUpInside)

        let close = UIButton(type: .system)
        close.setImage(UIImage(systemName: "xmark"), for: .normal)
        close.addAction(UIAction { [weak self] _ in
            self?.pause()
            self?.isHidden = true
        }, for: .touchUpInside)

        let mode = UIButton(type: .system)
        mode.setImage(UIImage(systemName: "timer"), for: .normal)
        mode.showsMenuAsPrimaryAction = true
        mode.menu = UIMenu(children: [0, 1, 3, 5, 10, 15, 30].map { minutes in
            UIAction(title: minutes == 0 ? "重新正计时" : "倒计时 \(minutes) 分钟") { [weak self] _ in
                self?.pause()
                self?.duration = minutes * 60
                self?.accumulated = 0
                self?.refresh()
            }
        })
        let stack = UIStackView(arrangedSubviews: [mode, label, toggle, close])
        stack.spacing = 8
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    func pause() {
        if let anchor { accumulated += ProcessInfo.processInfo.systemUptime - anchor }
        anchor = nil
        timer?.invalidate()
        toggle.setImage(UIImage(systemName: "play.fill"), for: .normal)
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
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            self?.refresh()
        }
    }

    deinit {
        timer?.invalidate()
    }
}

/// Interactive classroom presentation spotlight mask.
final class SpotlightOverlayView: UIView {
    private var centerPt = CGPoint(x: 400, y: 300)
    private let holeRadius: CGFloat = 140

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:))))
        let close = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap))
        close.numberOfTapsRequired = 2
        addGestureRecognizer(close)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        ctx.setFillColor(UIColor.black.withAlphaComponent(0.68).cgColor)
        ctx.fill(rect)
        ctx.setBlendMode(.clear)
        let r = CGRect(x: centerPt.x - holeRadius, y: centerPt.y - holeRadius, width: holeRadius * 2, height: holeRadius * 2)
        ctx.fillEllipse(in: r)
        ctx.setBlendMode(.normal)
        ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.75).cgColor)
        ctx.setLineWidth(2)
        ctx.strokeEllipse(in: r)
    }

    @objc private func handlePan(_ gr: UIPanGestureRecognizer) {
        centerPt = gr.location(in: self)
        setNeedsDisplay()
    }

    @objc private func handleDoubleTap() {
        isHidden = true
    }
}
