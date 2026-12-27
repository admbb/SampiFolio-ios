import UIKit
import SFUIKitDesign

final class SFSpotlightTourOverlayView: SFGuideSurface {
    enum Shape {
        case pill, circle, roundedRect(CGFloat)
        func path(_ rect: CGRect) -> UIBezierPath {
            switch self {
            case .pill: return UIBezierPath(roundedRect: rect, cornerRadius: min(rect.width, rect.height) / 2)
            case .circle: return UIBezierPath(ovalIn: rect)
            case .roundedRect(let radius): return UIBezierPath(roundedRect: rect, cornerRadius: radius)
            }
        }
    }
    struct Step {
        let page: SFGuidePage
        let anchor: () -> UIView?
        var shape: Shape = .roundedRect(14)
        var allowsCutoutPassThrough = false
        var cutoutPathMaker: ((CGRect) -> UIBezierPath)?
    }
    private let dimMaskLayer = CAShapeLayer()
    private let rimHighlightLayer = CAShapeLayer()
    private(set) var cutout: UIBezierPath?
    private var steps: [Step] = []
    private var index = 0
    private var finishText = ""
    private var transitioning = false
    private weak var footer: UIStackView?
    private weak var dots: UIPageControl?
    var finish: (() -> Void)?
    var allowsInteraction: ((UIView) -> Bool)?
    override var canBecomeFirstResponder: Bool { true }
    override var keyCommands: [UIKeyCommand]? {
        [UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(stop)),
         UIKeyCommand(input: UIKeyCommand.inputLeftArrow, modifierFlags: [], action: #selector(back)),
         UIKeyCommand(input: UIKeyCommand.inputRightArrow, modifierFlags: [], action: #selector(nextStep)),
         UIKeyCommand(input: "\r", modifierFlags: [], action: #selector(nextStep))]
    }
    func start(_ pages: [Step], finishText: String = "知道了") {
        guard !pages.isEmpty else { return }
        self.finishText = finishText
        steps = pages
        accessibilityIdentifier = "onboarding.spotlight.overlay"
        accessibilityViewIsModal = !pages.contains(where: \.allowsCutoutPassThrough)
        dimMaskLayer.fillColor = UIColor.black.withAlphaComponent(0.5).cgColor
        dimMaskLayer.fillRule = .evenOdd
        rimHighlightLayer.lineWidth = 1.5
        rimHighlightLayer.fillColor = UIColor.clear.cgColor
        layer.insertSublayer(dimMaskLayer, at: 0)
        layer.insertSublayer(rimHighlightLayer, above: dimMaskLayer)
        let backgroundTap = UITapGestureRecognizer(target: self, action: #selector(tapBackground(_:)))
        backgroundTap.cancelsTouchesInView = false
        addGestureRecognizer(backgroundTap)
        render()
        if window?.isKeyWindow == true { becomeFirstResponder() }
    }
    @objc private func tapBackground(_ tap: UITapGestureRecognizer) {
        if !card.frame.contains(tap.location(in: self)) { nextStep() }
    }
    @objc private func stop() { finish?() }
    @objc private func back() {
        guard index > 0 else { return }
        index -= 1
        render()
    }
    @objc private func nextStep() {
        guard index + 1 < steps.count else { stop(); return }
        index += 1
        render()
    }
    override func accessibilityPerformEscape() -> Bool { stop(); return true }
    private func render() {
        resetScroll()
        let step = steps[index]
        anchor = step.anchor
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let badge = Self.label("\(index + 1) / \(steps.count)", size: 13, bold: true)
        badge.textColor = SFDesignTokens.brandAccent
        let skip = Self.action("跳过") { [weak self] in self?.stop() }
        skip.accessibilityIdentifier = "onboarding.spotlight.skip"
        let short = bounds.height < 260 && !traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        let title = Self.label(step.page.title, size: short ? 15 : 17, bold: true)
        stack.spacing = short ? 3 : 8
        let spacer = UIView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let header = UIStackView(arrangedSubviews: [badge, spacer, skip])
        if short {
            spacer.removeFromSuperview()
            title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            title.setContentHuggingPriority(.defaultLow, for: .horizontal)
            title.adjustsFontSizeToFitWidth = true
            title.minimumScaleFactor = 0.8
            title.numberOfLines = 1
            header.insertArrangedSubview(title, at: 1)
            header.spacing = 5
        }
        header.alignment = .center
        stack.addArrangedSubview(header)
        if !short { stack.addArrangedSubview(title) }
        stack.addArrangedSubview(Self.label(step.page.detail, size: 14))
        let prev = Self.action("上一步") { [weak self] in self?.back() }
        prev.accessibilityIdentifier = "onboarding.spotlight.prev"
        prev.isHidden = index == 0
        let dots = UIPageControl()
        dots.numberOfPages = steps.count
        dots.currentPage = index
        dots.isUserInteractionEnabled = false
        dots.currentPageIndicatorTintColor = SFDesignTokens.brandAccent
        dots.pageIndicatorTintColor = .tertiaryLabel
        dots.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let advance = Self.action(index == steps.count - 1 ? finishText : "下一步", filled: true) { [weak self] in self?.nextStep() }
        advance.accessibilityIdentifier = "onboarding.spotlight.next"
        let footer = UIStackView(arrangedSubviews: [prev, dots, advance])
        footer.axis = bounds.width < 290 || traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? .vertical : .horizontal
        dots.isHidden = footer.axis == .vertical
        self.footer = footer
        self.dots = dots
        stack.addArrangedSubview(footer)
        transitioning = !UIAccessibility.isReduceMotionEnabled
        setNeedsLayout()
        layoutIfNeeded()
        UIAccessibility.post(notification: .screenChanged, argument: title)
    }
    override func layoutSubviews() {
        let compact = bounds.width < 290 || traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        let axis: NSLayoutConstraint.Axis = compact ? .vertical : .horizontal
        if footer?.axis != axis { footer?.axis = axis }
        if dots?.isHidden != compact { dots?.isHidden = compact }
        super.layoutSubviews()
        guard steps.indices.contains(index) else { return }
        let step = steps[index]
        cutout = target.map { step.cutoutPathMaker?($0) ?? step.shape.path($0) }
        let path = UIBezierPath(rect: bounds)
        if let cutout { path.append(cutout) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for shape in [dimMaskLayer, rimHighlightLayer] {
            let newPath = shape === dimMaskLayer ? path.cgPath : cutout?.cgPath
            if transitioning, let old = shape.path, let newPath, cutout != nil, rimHighlightLayer.path != nil {
                let change = CABasicAnimation(keyPath: "path")
                change.fromValue = old
                change.toValue = newPath
                change.duration = 0.26
                shape.add(change, forKey: "path")
            }
            shape.path = newPath
        }
        transitioning = false
        rimHighlightLayer.strokeColor = (traitCollection.userInterfaceStyle == .dark ? SFDesignTokens.brandAccent : .white)
            .resolvedColor(with: traitCollection).cgColor
        CATransaction.commit()
    }
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard bounds.contains(point), !isHidden, alpha > 0.01 else { return nil }
        if card.frame.contains(point) { return super.hitTest(point, with: event) }
        if steps.indices.contains(index), steps[index].allowsCutoutPassThrough,
           cutout?.contains(point) == true {
            if let view = anchor(), allowsInteraction?(view) == true {
                DispatchQueue.main.async { [weak self] in self?.stop() }
            }
            return nil
        }
        return self
    }
}
