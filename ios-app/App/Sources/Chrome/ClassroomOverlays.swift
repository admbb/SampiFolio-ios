import UIKit
import SFModel
import SFUIKitDesign
import SFCalculatorFeature

/// Renders interactive pure-UIKit canvas overlays aligned pixel-locked with world coordinates:
/// Text cards, Image/GeoGebra snapshot cards, Graph cards, Study Tape Masks, and Lasso action bar.
final class CanvasOverlayLayerView: UIView {
    var textCards: [SFTextCard] = []
    var imageCards: [(SFImageCard, UIImage)] = []
    var graphCards: [SFGraphCard] = []
    var tapeMasks: [SFTapeMask] = []
    var lassoScreenRect: CGRect? {
        didSet { updateLassoBar() }
    }

    var onDeleteSelection: (() -> Void)?
    var onMoveSelection: ((CGFloat, CGFloat) -> Void)?
    var onClearSelection: (() -> Void)?

    private let lassoBox = UIView()
    private let lassoBar = SFFloatingPillView(axis: .horizontal)
    private var lastWorldToScreen: ((CGPoint) -> CGPoint)?
    private var lastScale: CGFloat = 1.0

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = true

        lassoBox.layer.borderColor = SFDesignTokens.accentBlue.cgColor
        lassoBox.layer.borderWidth = 1.8
        lassoBox.backgroundColor = SFDesignTokens.accentBlue.withAlphaComponent(0.08)
        lassoBox.isHidden = true
        lassoBox.isUserInteractionEnabled = false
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

    func rebuild(worldToScreen: @escaping (CGPoint) -> CGPoint, scale: CGFloat) {
        lastWorldToScreen = worldToScreen
        lastScale = scale
        subviews.filter { $0 !== lassoBox && $0 !== lassoBar }.forEach { $0.removeFromSuperview() }

        for card in textCards {
            let p = worldToScreen(card.worldRect.origin)
            let v = UILabel(frame: CGRect(x: p.x, y: p.y, width: card.worldRect.width * scale, height: card.worldRect.height * scale))
            v.text = card.text
            v.numberOfLines = 0
            v.font = .systemFont(ofSize: max(11, card.fontSize * scale), weight: .regular)
            v.textColor = .label
            v.backgroundColor = UIColor.white.withAlphaComponent(0.92)
            v.layer.cornerRadius = 10
            v.layer.borderWidth = 0.75
            v.layer.borderColor = UIColor.separator.cgColor
            v.layer.masksToBounds = true
            v.isUserInteractionEnabled = false
            addSubview(v)
        }

        for (card, img) in imageCards {
            let p = worldToScreen(card.worldRect.origin)
            let iv = UIImageView(frame: CGRect(x: p.x, y: p.y, width: card.worldRect.width * scale, height: card.worldRect.height * scale))
            iv.image = img
            iv.contentMode = .scaleAspectFit
            iv.backgroundColor = .white
            iv.layer.cornerRadius = 10
            iv.layer.borderWidth = 0.75
            iv.layer.borderColor = UIColor.separator.cgColor
            iv.layer.masksToBounds = true
            iv.isUserInteractionEnabled = false
            addSubview(iv)
        }

        for card in graphCards {
            let p = worldToScreen(card.worldRect.origin)
            let gv = GraphViewportView(frame: CGRect(x: p.x, y: p.y, width: card.worldRect.width * scale, height: card.worldRect.height * scale))
            gv.expressions = card.expressions
            gv.layer.borderWidth = 0.75
            gv.layer.borderColor = UIColor.separator.cgColor
            gv.isUserInteractionEnabled = false
            addSubview(gv)
        }

        for (idx, mask) in tapeMasks.enumerated() {
            let p = worldToScreen(mask.worldRect.origin)
            let btn = UIButton(type: .system)
            btn.frame = CGRect(x: p.x, y: p.y, width: mask.worldRect.width * scale, height: mask.worldRect.height * scale)
            btn.backgroundColor = mask.revealed ? UIColor.systemYellow.withAlphaComponent(0.14) : UIColor.systemOrange.withAlphaComponent(0.92)
            btn.setTitle(mask.revealed ? "点击遮盖" : mask.label, for: .normal)
            btn.setTitleColor(mask.revealed ? .systemOrange : .white, for: .normal)
            btn.titleLabel?.font = .systemFont(ofSize: 13, weight: .semibold)
            btn.layer.cornerRadius = 8
            btn.addAction(UIAction { [weak self] _ in
                guard let self = self, idx < self.tapeMasks.count else { return }
                self.tapeMasks[idx].revealed.toggle()
                if let fn = self.lastWorldToScreen {
                    self.rebuild(worldToScreen: fn, scale: self.lastScale)
                }
            }, for: .touchUpInside)
            addSubview(btn)
        }

        bringSubviewToFront(lassoBox)
        bringSubviewToFront(lassoBar)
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
final class ScratchpadDrawerView: UIView {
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
        close.addAction(UIAction { [weak self] _ in self?.onClose?(); self?.isHidden = true }, for: .touchUpInside)

        let header = UIStackView(arrangedSubviews: [title, clear, close])
        header.spacing = 8
        header.translatesAutoresizingMaskIntoConstraints = false

        textView.font = .systemFont(ofSize: 15)
        textView.backgroundColor = .clear
        textView.text = "临时演算草稿…"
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
    private var running = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = SFDesignTokens.surfaceLight
        layer.cornerRadius = 18
        layer.borderWidth = 0.5
        layer.borderColor = UIColor.separator.cgColor

        label.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        label.text = "00:00"
        let toggle = UIButton(type: .system)
        toggle.setImage(UIImage(systemName: "play.fill"), for: .normal)
        toggle.addAction(UIAction { [weak self] _ in self?.toggleTimer(button: toggle) }, for: .touchUpInside)

        let close = UIButton(type: .system)
        close.setImage(UIImage(systemName: "xmark"), for: .normal)
        close.addAction(UIAction { [weak self] _ in
            self?.timer?.invalidate()
            self?.isHidden = true
        }, for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [label, toggle, close])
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

    private func toggleTimer(button: UIButton) {
        running.toggle()
        button.setImage(UIImage(systemName: running ? "pause.fill" : "play.fill"), for: .normal)
        if running {
            timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
                guard let self = self else { return }
                self.elapsed += 1
                self.label.text = String(format: "%02d:%02d", self.elapsed / 60, self.elapsed % 60)
            }
        } else {
            timer?.invalidate()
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
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap)))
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
