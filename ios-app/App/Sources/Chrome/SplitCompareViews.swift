import UIKit
import SFUIKitDesign

/// Draggable center divider separating left primary notebook and right comparison notebook (V16 §IV).
/// Visual: centered `1 pt` hairline + centered `6 × 40 pt` capsule (expands to `8 pt` accent while dragging).
/// Hit target: `24 pt` wide, fully transparent background.
final class CompareDividerView: UIView {
    var onDragDelta: ((CGFloat) -> Void)?
    private let hairline = UIView()
    private let grip = UIView()
    private var gripWidthConstraint: NSLayoutConstraint!

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = true

        hairline.backgroundColor = SFDesignTokens.hairlineBorder
        hairline.isUserInteractionEnabled = false
        hairline.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hairline)

        grip.backgroundColor = UIColor.secondaryLabel.withAlphaComponent(0.35)
        grip.layer.cornerRadius = 3
        grip.layer.cornerCurve = .continuous
        grip.isUserInteractionEnabled = false
        grip.translatesAutoresizingMaskIntoConstraints = false
        addSubview(grip)

        gripWidthConstraint = grip.widthAnchor.constraint(equalToConstant: 6)
        NSLayoutConstraint.activate([
            hairline.centerXAnchor.constraint(equalTo: centerXAnchor),
            hairline.topAnchor.constraint(equalTo: topAnchor),
            hairline.bottomAnchor.constraint(equalTo: bottomAnchor),
            hairline.widthAnchor.constraint(equalToConstant: 1),

            grip.centerXAnchor.constraint(equalTo: centerXAnchor),
            grip.centerYAnchor.constraint(equalTo: centerYAnchor),
            gripWidthConstraint,
            grip.heightAnchor.constraint(equalToConstant: 40)
        ])

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        addGestureRecognizer(pan)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    private func setActive(_ active: Bool) {
        gripWidthConstraint.constant = active ? 8 : 6
        let apply = {
            self.grip.layer.cornerRadius = active ? 4 : 3
            self.grip.backgroundColor = active
                ? SFDesignTokens.brandAccent
                : UIColor.secondaryLabel.withAlphaComponent(0.35)
            self.layoutIfNeeded()
        }
        if UIAccessibility.isReduceMotionEnabled {
            apply()
        } else {
            UIView.animate(withDuration: 0.16, delay: 0, options: [.beginFromCurrentState, .curveEaseOut], animations: apply)
        }
    }

    @objc private func handlePan(_ gr: UIPanGestureRecognizer) {
        guard let host = superview else { return }
        switch gr.state {
        case .began:
            setActive(true)
        case .changed:
            let dx = gr.translation(in: host).x
            gr.setTranslation(.zero, in: host)
            onDragDelta?(dx)
        case .ended, .cancelled, .failed:
            setActive(false)
        default:
            break
        }
    }
}

/// Frosted compact header bar for the right-side Split Compare pane.
final class CompareHeaderBar: UIView {
    private let pill = SFFloatingPillView(axis: .horizontal)
    private let titleLabel = UILabel()
    var guideTargets: [UIView] { [pageLabel, pill.contentStack.arrangedSubviews.last ?? pill] }
    private let pageLabel = UILabel()

    var onPrevPage: (() -> Void)?
    var onNextPage: (() -> Void)?
    var onCopyCardsToMain: (() -> Void)?
    private let copyBtn = SFDesignTokens.button()
    var canCopyCards: Bool {
        get { copyBtn.isEnabled }
        set { copyBtn.isEnabled = newValue }
    }
    var onClose: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        addSubview(pill)
        pill.contentStack.spacing = 4

        titleLabel.font = .preferredFont(forTextStyle: .footnote)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = .label
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 120).isActive = true

        let prevBtn = makeIconBtn("chevron.left", label: "对照上一页") { [weak self] in self?.onPrevPage?() }
        pageLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        pageLabel.textColor = .secondaryLabel
        let nextBtn = makeIconBtn("chevron.right", label: "对照下一页") { [weak self] in self?.onNextPage?() }

        copyBtn.isEnabled = false
        copyBtn.setTitle("复制卡片", for: .normal)
        copyBtn.titleLabel?.font = .preferredFont(forTextStyle: .caption1)
        copyBtn.titleLabel?.adjustsFontForContentSizeCategory = true
        copyBtn.setTitleColor(SFDesignTokens.accent, for: .normal)
        copyBtn.backgroundColor = SFDesignTokens.accentSoft
        copyBtn.layer.cornerRadius = 15
        copyBtn.layer.cornerCurve = .continuous
        copyBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 36).isActive = true
        SFDesignTokens.padButton(copyBtn, vertical: 6, horizontal: 10)
        copyBtn.addAction(UIAction { [weak self] _ in self?.onCopyCardsToMain?() }, for: .touchUpInside)

        let closeBtn = makeIconBtn("xmark.circle.fill", label: "退出对照", tint: .secondaryLabel) { [weak self] in self?.onClose?() }

        [titleLabel, prevBtn, pageLabel, nextBtn, copyBtn, closeBtn].forEach {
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

    func update(title: String, pageIndex: Int, pageCount: Int) {
        titleLabel.text = title
        pageLabel.text = "\(pageIndex + 1)/\(max(1, pageCount))"
    }

    private func makeIconBtn(_ symbol: String, label: String, tint: UIColor = .label, action: @escaping () -> Void) -> UIButton {
        let b = SFDesignTokens.button()
        b.setImage(UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .medium)), for: .normal)
        b.tintColor = tint
        b.accessibilityLabel = label
        b.widthAnchor.constraint(equalToConstant: 38).isActive = true
        b.heightAnchor.constraint(equalToConstant: 44).isActive = true
        b.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return b
    }
}
