import UIKit
import SFUIKitDesign

enum SFGuideLayout {
    enum Arrow { case up, down, left, right, none }
    static func place(_ size: CGSize, in area: CGRect, near rect: CGRect?) -> (CGRect, Arrow) {
        let w = min(size.width, area.width), h = min(size.height, area.height)
        let cx = (rect?.midX ?? area.midX) - w / 2
        let cy = (rect?.midY ?? area.midY) - h / 2
        let x = max(area.minX, min(cx, area.maxX - w))
        let y = max(area.minY, min(cy, area.maxY - h))
        if let r = rect {
            if area.maxY - r.maxY >= h + 12 { return (CGRect(x: x, y: r.maxY + 12, width: w, height: h), .up) }
            if r.minY - area.minY >= h + 12 { return (CGRect(x: x, y: r.minY - h - 12, width: w, height: h), .down) }
            if area.maxX - r.maxX >= w + 12 { return (CGRect(x: r.maxX + 12, y: y, width: w, height: h), .left) }
            if r.minX - area.minX >= w + 12 { return (CGRect(x: r.minX - w - 12, y: y, width: w, height: h), .right) }
        }
        return (CGRect(x: area.midX - w / 2, y: area.midY - h / 2, width: w, height: h), .none)
    }

    @MainActor static func visible(_ anchor: UIView?, in host: UIView) -> CGRect? {
        guard let anchor, let window = anchor.window, host.window === window else { return nil }
        let rect = anchor.convert(anchor.bounds, to: host)
        guard [rect.minX, rect.minY, rect.width, rect.height].allSatisfy(\.isFinite),
              rect.width >= 4, rect.height >= 4, host.bounds.contains(rect) else { return nil }
        var parent: UIView? = anchor
        while let view = parent {
            guard !view.isHidden, view.alpha > 0.01 else { return nil }
            if view !== anchor && view.clipsToBounds {
                let clip = view.convert(view.bounds, to: host).insetBy(dx: -1, dy: -1)
                if !clip.contains(rect) { return nil }
            }
            if view === window { break }
            parent = view.superview
        }
        return rect
    }
}

@MainActor
class SFGuideSurface: UIView {
    let card = SFGlassMaterialView(shape: .rounded(20))
    let arrow = CAShapeLayer()
    // Keep a legible surface even when the system drops backdrop sampling
    // during window transitions, snapshots or Reduce Transparency changes.
    private let backing = UIView()
    let stack = UIStackView()
    private let scroll = UIScrollView()
    private var contentWidth: NSLayoutConstraint!
    var anchor: () -> UIView? = { nil }
    var anchorRect: ((UIView) -> CGRect?)?
    var widthLimit: CGFloat = 320
    var target: CGRect?

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
        layer.addSublayer(arrow)
        addSubview(card)
        backing.isUserInteractionEnabled = false
        backing.layer.cornerCurve = .continuous
        backing.layer.cornerRadius = 20
        backing.layer.borderWidth = 0.75
        backing.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        // Glass adapts its content style to the dimmed canvas. Keep the reading
        // surface and controls together in the host appearance above the effect.
        addSubview(backing)
        addSubview(scroll)
        scroll.addSubview(stack)
        stack.axis = .vertical
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentWidth = stack.widthAnchor.constraint(equalToConstant: 260)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            contentWidth
        ])
        if #available(iOS 17.0, *) {
            registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitPreferredContentSizeCategory.self]) {
                (view: SFGuideSurface, _: UITraitCollection) in view.setNeedsLayout()
            }
        }
    }
    required init?(coder: NSCoder) { nil }
    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        setNeedsLayout()
    }
    static func label(_ text: String, size: CGFloat, bold: Bool = false) -> UILabel {
        let v = UILabel()
        v.text = text
        v.font = UIFontMetrics.default.scaledFont(for: .systemFont(ofSize: size, weight: bold ? .bold : .regular))
        v.adjustsFontForContentSizeCategory = true
        v.numberOfLines = 0
        return v
    }
    static func action(_ title: String, filled: Bool = false, _ block: @escaping () -> Void) -> UIButton {
        var config = filled ? UIButton.Configuration.filled() : .plain()
        config.title = title
        if filled { config.baseForegroundColor = .white }
        config.cornerStyle = .capsule
        config.baseBackgroundColor = SFDesignTokens.brandAccent
        config.buttonSize = .small
        let b = SFDesignTokens.button(configuration: config)
        b.addAction(UIAction { _ in block() }, for: .touchUpInside)
        b.heightAnchor.constraint(greaterThanOrEqualToConstant: 36).isActive = true
        return b
    }
    func resetScroll() { scroll.setContentOffset(.zero, animated: false) }
    override func layoutSubviews() {
        super.layoutSubviews()
        target = nil
        layer.cornerRadius = superview?.layer.cornerRadius ?? 0
        let area = bounds.inset(by: safeAreaInsets).insetBy(dx: 16, dy: 12)
        let tooSmall = area.width <= 40 || area.height <= 32
        card.isHidden = tooSmall
        backing.isHidden = tooSmall
        scroll.isHidden = tooSmall
        guard !tooSmall else { arrow.path = nil; return }
        let w = min(widthLimit, area.width)
        contentWidth.constant = w - 28
        let h = stack.systemLayoutSizeFitting(CGSize(width: w - 28, height: 0),
            withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
        let r = (anchorRect?(self) ?? SFGuideLayout.visible(anchor(), in: self))?.insetBy(dx: -6, dy: -6)
        let desiredHeight = ceil(h) + 24
        var (frame, direction) = SFGuideLayout.place(CGSize(width: w, height: desiredHeight), in: area, near: r)
        if direction == .none, let r {
            // A short floating window can still fit the title and a scrollable body.
            let verticalRoom = max(area.maxY - r.maxY, r.minY - area.minY) - 12
            if verticalRoom >= 104 {
                (frame, direction) = SFGuideLayout.place(CGSize(width: w, height: floor(verticalRoom)), in: area, near: r)
            }
        }
        card.frame = frame
        backing.frame = frame
        backing.backgroundColor = UIColor.secondarySystemGroupedBackground.withAlphaComponent(
            UIAccessibility.isReduceTransparencyEnabled ? 1 : 0.91)
        backing.layer.borderColor = UIColor.separator.resolvedColor(with: traitCollection).cgColor
        scroll.frame = frame.insetBy(dx: 14, dy: 12)
        target = direction == .none ? nil : r
        arrow.path = nil
        guard let target else { return }
        let x = max(frame.minX + 24, min(frame.maxX - 24, target.midX))
        let y = max(frame.minY + 24, min(frame.maxY - 24, target.midY))
        let p = UIBezierPath()
        func triangle(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint) {
            p.move(to: a)
            p.addLine(to: b)
            p.addLine(to: c)
            p.close()
        }
        switch direction {
        case .up, .down:
            let base = direction == .up ? frame.minY : frame.maxY
            triangle(CGPoint(x: x - 8, y: base), CGPoint(x: x, y: base + (direction == .up ? -10 : 10)), CGPoint(x: x + 8, y: base))
        case .left, .right:
            let base = direction == .left ? frame.minX : frame.maxX
            triangle(CGPoint(x: base, y: y - 8), CGPoint(x: base + (direction == .left ? -10 : 10), y: y), CGPoint(x: base, y: y + 8))
        case .none: break
        }
        arrow.fillColor = UIColor.secondarySystemGroupedBackground.resolvedColor(with: traitCollection).cgColor
        arrow.path = p.cgPath
    }
}

final class SFContextualTooltipView: SFGuideSurface {
    var dismiss: ((SFOnboardingStore.Reading) -> Void)?
    private var expiry: Timer?
    let started = CACurrentMediaTime()
    func configure(_ text: String) {
        widthLimit = 308
        stack.axis = .horizontal
        stack.alignment = .center
        let icon = UIImageView(image: UIImage(systemName: "sparkles"))
        icon.tintColor = SFDesignTokens.brandAccent
        let button = Self.action("知道了") { [weak self] in self?.dismiss?(.confirmed) }
        button.accessibilityIdentifier = "onboarding.tip.dismiss"
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        stack.addArrangedSubview(icon)
        stack.addArrangedSubview(Self.label(text, size: 14))
        stack.addArrangedSubview(button)
        let disable = UIAccessibilityCustomAction(name: "不再显示此提示") { [weak self] _ in
            self?.dismiss?(.disabled)
            return true
        }
        button.accessibilityCustomActions = [disable]
        button.menu = UIMenu(children: [UIAction(title: "不再显示此提示") { [weak self] _ in self?.dismiss?(.disabled) }])
        if !UIAccessibility.isVoiceOverRunning {
            expiry = Timer.scheduledTimer(timeInterval: 8, target: self, selector: #selector(timeout), userInfo: nil, repeats: false)
        }
        UIAccessibility.post(notification: .announcement, argument: text)
    }
    @objc private func timeout() { dismiss?(.read) }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            expiry?.invalidate()
            dismiss?(.interrupted)
        }
    }
    override func willMove(toSuperview newSuperview: UIView?) {
        if newSuperview == nil { expiry?.invalidate() }
        super.willMove(toSuperview: newSuperview)
    }
    override func layoutSubviews() {
        let axis: NSLayoutConstraint.Axis = bounds.width < 270 || traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? .vertical : .horizontal
        if stack.axis != axis { stack.axis = axis }
        super.layoutSubviews()
    }
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard card.frame.contains(point), event?.allTouches?.contains(where: { $0.type == .pencil }) != true else { return nil }
        return super.hitTest(point, with: event)
    }
}
