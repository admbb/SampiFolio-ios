import UIKit

/// Reusable pure-UIKit L2 three-state floating tool window shell (Brief v1 §04).
/// Hosts any `UIView` or child `UIViewController.view` without depending on App/AI/OCR modules.
@MainActor
public final class SFFloatingToolWindow: UIView {
    public let windowID: SFFloatingWindowID
    public let contentContainer = UIView()
    private let glass = SFGlassMaterialView(shape: .rounded(24), fallbackColor: .systemGroupedBackground)
    private let titleBar = UIView()
    private let grabber = UIView()
    private let titleLabel = UILabel()
    private let minBtn = UIButton(type: .system)
    private let moreBtn = UIButton(type: .system)
    private let closeBtn = UIButton(type: .system)
    private let resizeHandle = UIView()
    private let resizeBadge = UIView()

    public private(set) var record: SFFloatingWindowRecord
    public var minSize = CGSize(width: SFFloatingThresholds.minWindowWidth, height: SFFloatingThresholds.minWindowHeight)
    public var usableBoundsProvider: (() -> CGRect)?
    public var extraMenuItems: [UIMenuElement] = [] { didSet { refreshMenu() } }

    public var onActivate: ((SFFloatingWindowID) -> Void)?
    public var onRecordChanged: ((SFFloatingWindowID, SFFloatingWindowRecord, Bool) -> Void)?
    public var onRequestClose: ((SFFloatingWindowID) -> Void)?
    public var onTransition: ((SFFloatingWindowID, SFFloatingStateMachine.Outcome) -> Void)?

    private var dragStartFrame = CGRect.zero
    private var resizeStartFrame = CGRect.zero
    private var isInteracting = false

    public var titleText: String {
        get { titleLabel.text ?? "" }
        set {
            titleLabel.text = newValue
            accessibilityLabel = newValue
        }
    }

    public init(id: SFFloatingWindowID, title: String, record: SFFloatingWindowRecord) {
        self.windowID = id
        self.record = record
        super.init(frame: record.lastExpandedFrame)
        backgroundColor = .clear
        layer.cornerRadius = 24
        layer.cornerCurve = .continuous
        if !SFDesignTokens.usesNativeGlass {
            SFDesignTokens.applyFloatingShadow(to: self, opacity: 0.14, radius: 22, offsetY: 8)
        }
        accessibilityLabel = title

        glass.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glass)

        grabber.backgroundColor = UIColor.tertiaryLabel.withAlphaComponent(0.65)
        grabber.layer.cornerRadius = 2.5
        grabber.translatesAutoresizingMaskIntoConstraints = false
        grabber.isUserInteractionEnabled = false

        titleLabel.text = title
        titleLabel.font = .preferredFont(forTextStyle: .subheadline)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = .label
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.accessibilityTraits = .header
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.isUserInteractionEnabled = false

        configureHeaderBtn(minBtn, symbol: "chevron.down", label: "最小化到侧边") { [weak self] in
            self?.applyEvent(.minimizeToTab(side: nil))
        }
        moreBtn.setImage(UIImage(systemName: "ellipsis.circle"), for: .normal)
        moreBtn.tintColor = .secondaryLabel
        moreBtn.accessibilityLabel = "窗口操作"
        moreBtn.showsMenuAsPrimaryAction = true
        moreBtn.widthAnchor.constraint(equalToConstant: 44).isActive = true
        moreBtn.heightAnchor.constraint(equalToConstant: 44).isActive = true

        configureHeaderBtn(closeBtn, symbol: "xmark", label: "关闭窗口") { [weak self] in
            guard let self else { return }
            self.onRequestClose?(self.windowID)
        }

        let controls = UIStackView(arrangedSubviews: [minBtn, moreBtn, closeBtn])
        controls.alignment = .center
        controls.spacing = 0
        controls.translatesAutoresizingMaskIntoConstraints = false

        titleBar.backgroundColor = .clear
        titleBar.translatesAutoresizingMaskIntoConstraints = false
        titleBar.addSubview(grabber)
        titleBar.addSubview(titleLabel)
        titleBar.addSubview(controls)

        let drag = UIPanGestureRecognizer(target: self, action: #selector(handleDrag(_:)))
        // Finger/pointer only so Apple Pencil interacts cleanly with content.
        drag.allowedTouchTypes = [
            NSNumber(value: UITouch.TouchType.direct.rawValue),
            NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)
        ]
        drag.delegate = self
        titleBar.addGestureRecognizer(drag)

        let sep = SFGlassComponents.separator(leading: 0, trailing: 0, displayScale: traitCollection.displayScale)
        sep.translatesAutoresizingMaskIntoConstraints = false

        contentContainer.translatesAutoresizingMaskIntoConstraints = false
        contentContainer.backgroundColor = .clear
        contentContainer.clipsToBounds = true
        contentContainer.layer.cornerRadius = 22
        contentContainer.layer.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]

        glass.contentView.addSubview(titleBar)
        glass.contentView.addSubview(sep)
        glass.contentView.addSubview(contentContainer)

        // 44x44pt bottom-right resize hit area with subtle diagonal corner badge.
        resizeHandle.translatesAutoresizingMaskIntoConstraints = false
        resizeHandle.backgroundColor = .clear
        resizeHandle.accessibilityLabel = "拖动调整窗口大小"
        resizeHandle.isAccessibilityElement = true
        let resizePan = UIPanGestureRecognizer(target: self, action: #selector(handleResize(_:)))
        resizePan.allowedTouchTypes = [
            NSNumber(value: UITouch.TouchType.direct.rawValue),
            NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)
        ]
        resizeHandle.addGestureRecognizer(resizePan)

        resizeBadge.isUserInteractionEnabled = false
        resizeBadge.translatesAutoresizingMaskIntoConstraints = false
        resizeBadge.backgroundColor = .clear
        resizeBadge.layer.borderColor = UIColor.tertiaryLabel.resolvedColor(with: traitCollection).cgColor
        resizeBadge.layer.borderWidth = 2
        resizeBadge.layer.cornerRadius = 4
        resizeBadge.layer.maskedCorners = [.layerMaxXMaxYCorner]
        let maskLayer = CAShapeLayer()
        let path = UIBezierPath()
        path.move(to: CGPoint(x: 16, y: 2))
        path.addLine(to: CGPoint(x: 16, y: 16))
        path.addLine(to: CGPoint(x: 2, y: 16))
        maskLayer.path = path.cgPath
        maskLayer.strokeColor = UIColor.black.cgColor
        maskLayer.fillColor = UIColor.clear.cgColor
        maskLayer.lineWidth = 3
        maskLayer.lineCap = .round
        resizeBadge.layer.mask = maskLayer
        resizeBadge.layer.borderWidth = 0
        resizeBadge.backgroundColor = UIColor.tertiaryLabel.withAlphaComponent(0.75)

        resizeHandle.addSubview(resizeBadge)
        glass.contentView.addSubview(resizeHandle)

        NSLayoutConstraint.activate([
            glass.topAnchor.constraint(equalTo: topAnchor),
            glass.bottomAnchor.constraint(equalTo: bottomAnchor),
            glass.leadingAnchor.constraint(equalTo: leadingAnchor),
            glass.trailingAnchor.constraint(equalTo: trailingAnchor),

            titleBar.topAnchor.constraint(equalTo: glass.contentView.topAnchor),
            titleBar.leadingAnchor.constraint(equalTo: glass.contentView.leadingAnchor),
            titleBar.trailingAnchor.constraint(equalTo: glass.contentView.trailingAnchor),
            titleBar.heightAnchor.constraint(equalToConstant: 48),

            grabber.topAnchor.constraint(equalTo: titleBar.topAnchor, constant: 6),
            grabber.centerXAnchor.constraint(equalTo: titleBar.centerXAnchor),
            grabber.widthAnchor.constraint(equalToConstant: 36),
            grabber.heightAnchor.constraint(equalToConstant: 5),

            titleLabel.leadingAnchor.constraint(equalTo: titleBar.leadingAnchor, constant: 16),
            titleLabel.centerYAnchor.constraint(equalTo: titleBar.centerYAnchor, constant: 3),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: controls.leadingAnchor, constant: -6),

            controls.trailingAnchor.constraint(equalTo: titleBar.trailingAnchor, constant: -4),
            controls.centerYAnchor.constraint(equalTo: titleBar.centerYAnchor, constant: 2),

            sep.topAnchor.constraint(equalTo: titleBar.bottomAnchor),
            sep.leadingAnchor.constraint(equalTo: glass.contentView.leadingAnchor),
            sep.trailingAnchor.constraint(equalTo: glass.contentView.trailingAnchor),

            contentContainer.topAnchor.constraint(equalTo: sep.bottomAnchor),
            contentContainer.leadingAnchor.constraint(equalTo: glass.contentView.leadingAnchor),
            contentContainer.trailingAnchor.constraint(equalTo: glass.contentView.trailingAnchor),
            contentContainer.bottomAnchor.constraint(equalTo: glass.contentView.bottomAnchor),

            resizeHandle.trailingAnchor.constraint(equalTo: glass.contentView.trailingAnchor),
            resizeHandle.bottomAnchor.constraint(equalTo: glass.contentView.bottomAnchor),
            resizeHandle.widthAnchor.constraint(equalToConstant: 44),
            resizeHandle.heightAnchor.constraint(equalToConstant: 44),

            resizeBadge.trailingAnchor.constraint(equalTo: resizeHandle.trailingAnchor, constant: -6),
            resizeBadge.bottomAnchor.constraint(equalTo: resizeHandle.bottomAnchor, constant: -6),
            resizeBadge.widthAnchor.constraint(equalToConstant: 18),
            resizeBadge.heightAnchor.constraint(equalToConstant: 18)
        ])

        refreshMenu()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    public override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden, alpha > 0.01 else { return nil }
        let hit = super.hitTest(point, with: event)
        if hit != nil {
            onActivate?(windowID)
        }
        return hit
    }

    public func updateRecord(_ updated: SFFloatingWindowRecord, animated: Bool = false) {
        record = updated
        let targetFrame = updated.lastExpandedFrame
        if animated && !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(withDuration: 0.22, delay: 0, options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction]) {
                self.frame = targetFrame
            }
        } else {
            frame = targetFrame
        }
        refreshMenu()
    }

    public func fitInside(_ safe: CGRect) {
        guard !isInteracting else { return }
        if record.isMaximized {
            frame = SFFloatingStateMachine.clampExpanded(safe.insetBy(dx: 8, dy: 8), within: safe, minSize: minSize)
        } else {
            frame = SFFloatingStateMachine.clampExpanded(frame, within: safe, minSize: minSize)
        }
    }

    private func usableBounds() -> CGRect {
        usableBoundsProvider?() ?? superview?.safeAreaLayoutGuide.layoutFrame ?? superview?.bounds ?? frame
    }

    private func refreshMenu() {
        var actions: [UIMenuElement] = [
            UIAction(
                title: record.isMaximized ? "还原窗口" : "最大化窗口",
                image: UIImage(systemName: record.isMaximized ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
            ) { [weak self] _ in
                guard let self else { return }
                self.applyEvent(.toggleMaximize(available: self.usableBounds()))
            },
            UIAction(title: "收为自由球", image: UIImage(systemName: "square.on.circle")) { [weak self] _ in
                guard let self else { return }
                let safe = self.usableBounds()
                let norm = SFFloatingStateMachine.normalizePoint(CGPoint(x: self.frame.midX, y: self.frame.midY), within: safe)
                self.applyEvent(.minimizeToBubble(center: norm))
            },
            UIAction(title: "贴到左侧", image: UIImage(systemName: "chevron.left")) { [weak self] _ in
                self?.applyEvent(.minimizeToTab(side: .left))
            },
            UIAction(title: "贴到右侧", image: UIImage(systemName: "chevron.right")) { [weak self] _ in
                self?.applyEvent(.minimizeToTab(side: .right))
            }
        ]
        if !extraMenuItems.isEmpty {
            actions.append(UIMenu(options: .displayInline, children: extraMenuItems))
        }
        moreBtn.menu = UIMenu(children: actions)
    }

    private func applyEvent(_ event: SFFloatingStateMachine.Event) {
        let outcome = SFFloatingStateMachine.apply(event, to: record)
        record = outcome.record
        if outcome.snappedToEdge {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
        if outcome.changedMode {
            onTransition?(windowID, outcome)
        } else {
            updateRecord(outcome.record, animated: true)
            onRecordChanged?(windowID, outcome.record, true)
        }
    }

    @objc private func handleDrag(_ gr: UIPanGestureRecognizer) {
        guard let host = superview else { return }
        let safe = usableBounds()
        switch gr.state {
        case .began:
            isInteracting = true
            dragStartFrame = frame
            onActivate?(windowID)
        case .changed:
            let t = gr.translation(in: host)
            let raw = dragStartFrame.offsetBy(dx: t.x, dy: t.y)
            // Allow slight overhang during drag so edge snap distance (<28pt) feels natural.
            frame = CGRect(
                x: max(safe.minX - 24, min(safe.maxX - raw.width + 24, raw.origin.x)),
                y: max(safe.minY, min(safe.maxY - 48, raw.origin.y)),
                width: raw.width,
                height: raw.height
            )
        case .ended:
            isInteracting = false
            let outcome = SFFloatingStateMachine.apply(.commitExpandedFrame(frame, within: safe), to: record)
            record = outcome.record
            if outcome.snappedToEdge {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
            if outcome.changedMode {
                onTransition?(windowID, outcome)
            } else {
                updateRecord(outcome.record, animated: true)
                onRecordChanged?(windowID, outcome.record, true)
            }
        default:
            isInteracting = false
            updateRecord(record, animated: true)
        }
    }

    @objc private func handleResize(_ gr: UIPanGestureRecognizer) {
        guard let host = superview else { return }
        let safe = usableBounds()
        switch gr.state {
        case .began:
            isInteracting = true
            resizeStartFrame = frame
            onActivate?(windowID)
        case .changed:
            let t = gr.translation(in: host)
            let w = min(safe.maxX - resizeStartFrame.minX, max(minSize.width, resizeStartFrame.width + t.x))
            let h = min(safe.maxY - resizeStartFrame.minY, max(minSize.height, resizeStartFrame.height + t.y))
            frame = CGRect(origin: resizeStartFrame.origin, size: CGSize(width: w, height: h))
        case .ended:
            isInteracting = false
            var next = record
            next.isMaximized = false
            next.preMaximizeFrame = nil
            next.lastExpandedFrame = SFFloatingStateMachine.clampExpanded(frame, within: safe, minSize: minSize)
            record = next
            frame = next.lastExpandedFrame
            refreshMenu()
            onRecordChanged?(windowID, next, true)
        default:
            isInteracting = false
            updateRecord(record, animated: true)
        }
    }

    private func configureHeaderBtn(_ b: UIButton, symbol: String, label: String, action: @escaping () -> Void) {
        b.setImage(UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)), for: .normal)
        b.tintColor = .secondaryLabel
        b.accessibilityLabel = label
        b.widthAnchor.constraint(equalToConstant: 44).isActive = true
        b.heightAnchor.constraint(equalToConstant: 44).isActive = true
        b.addAction(UIAction { _ in action() }, for: .touchUpInside)
    }
}

extension SFFloatingToolWindow: UIGestureRecognizerDelegate {
    public func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if let hit = touch.view, hit is UIControl { return false }
        return true
    }
}

/// 44×44pt L3 free floating bubble with single monochrome SF Symbol, zero text,
/// 3-second idle icon soften (glass shell stays alpha = 1.0), and UIContextMenuInteraction.
@MainActor
public final class SFFloatingBubbleView: UIView, UIContextMenuInteractionDelegate {
    public let windowID: SFFloatingWindowID
    private let glass = SFGlassMaterialView(interactive: true, shape: .capsule)
    private let iconView = UIImageView()
    private var idleTimer: Timer?
    private var dragging = false
    private var startCenter = CGPoint.zero

    public var usableBoundsProvider: (() -> CGRect)?
    public var onTapExpand: ((SFFloatingWindowID) -> Void)?
    public var onRelease: ((SFFloatingWindowID, CGPoint) -> Void)?
    public var onMenuAction: ((SFFloatingWindowID, SFFloatingMenuAction) -> Void)?

    public init(id: SFFloatingWindowID, title: String, symbol: String) {
        self.windowID = id
        super.init(frame: CGRect(x: 0, y: 0, width: SFFloatingThresholds.bubbleSize, height: SFFloatingThresholds.bubbleSize))
        backgroundColor = .clear
        accessibilityLabel = "\(title)，已收为悬浮球"
        accessibilityHint = "轻点展开，拖动靠边贴边，长按查看更多操作"
        accessibilityTraits = .button

        glass.frame = bounds
        glass.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        glass.isUserInteractionEnabled = false
        addSubview(glass)

        iconView.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .semibold))
        iconView.tintColor = SFDesignTokens.brandAccent
        iconView.contentMode = .scaleAspectFit
        iconView.frame = bounds.insetBy(dx: 10, dy: 10)
        iconView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        iconView.isUserInteractionEnabled = false
        addSubview(iconView)

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
        addGestureRecognizer(tap)
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        addGestureRecognizer(pan)
        tap.require(toFail: pan)
        addInteraction(UIContextMenuInteraction(delegate: self))
        if #available(iOS 13.4, *) {
            addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(handleHover(_:))))
        }
        scheduleIdleFade()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    deinit { idleTimer?.invalidate() }

    public func wakeIcon() {
        idleTimer?.invalidate()
        let anim = !UIAccessibility.isReduceMotionEnabled
        if anim {
            UIView.animate(withDuration: 0.16) { self.iconView.alpha = 1.0 }
        } else {
            iconView.alpha = 1.0
        }
        scheduleIdleFade()
    }

    private func scheduleIdleFade() {
        idleTimer?.invalidate()
        guard !dragging, !UIAccessibility.isVoiceOverRunning, !UIAccessibility.isReduceTransparencyEnabled else {
            iconView.alpha = 1.0
            return
        }
        idleTimer = Timer.scheduledTimer(withTimeInterval: SFFloatingThresholds.idleFadeDelay, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, !self.dragging, !UIAccessibility.isVoiceOverRunning else { return }
                let dur: TimeInterval = UIAccessibility.isReduceMotionEnabled ? 0 : 0.25
                UIView.animate(withDuration: dur) { self.iconView.alpha = SFFloatingThresholds.idleIconAlpha }
            }
        }
    }

    @objc private func handleHover(_ gr: UIHoverGestureRecognizer) {
        if gr.state == .began || gr.state == .changed { wakeIcon() }
    }

    @objc private func handleTap() {
        wakeIcon()
        onTapExpand?(windowID)
    }

    @objc private func handlePan(_ gr: UIPanGestureRecognizer) {
        guard let host = superview else { return }
        let safe = usableBoundsProvider?() ?? host.safeAreaLayoutGuide.layoutFrame
        switch gr.state {
        case .began:
            dragging = true
            startCenter = center
            wakeIcon()
            idleTimer?.invalidate()
        case .changed:
            let t = gr.translation(in: host)
            let half = SFFloatingThresholds.bubbleSize * 0.5
            center = CGPoint(
                x: max(safe.minX, min(safe.maxX, startCenter.x + t.x)),
                y: max(safe.minY + half, min(safe.maxY - half, startCenter.y + t.y))
            )
        case .ended:
            dragging = false
            onRelease?(windowID, center)
            scheduleIdleFade()
        default:
            dragging = false
            scheduleIdleFade()
        }
    }

    public func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        wakeIcon()
        idleTimer?.invalidate()
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            guard let self else { return nil }
            return SFFloatingMenuAction.makeMenu(for: self.windowID) { [weak self] action in
                guard let self else { return }
                self.onMenuAction?(self.windowID, action)
            }
        }
    }

    public func contextMenuInteraction(_ interaction: UIContextMenuInteraction, willEndFor configuration: UIContextMenuConfiguration, animator: UIContextMenuInteractionAnimating?) {
        scheduleIdleFade()
    }
}

/// ~28pt protruding L3 edge tab with >=44×44pt hit area, direction-locked pan, flick expand, and context menu.
@MainActor
public final class SFFloatingEdgeTabView: UIView, UIContextMenuInteractionDelegate {
    public let windowID: SFFloatingWindowID
    public let side: SFDockSide
    private let glass: SFGlassMaterialView
    private let iconView = UIImageView()
    private var lockedAxis: SFTabPanAxis = .undecided
    private var startCenter = CGPoint.zero
    private var idleTimer: Timer?
    private var interacting = false

    public var usableBoundsProvider: (() -> CGRect)?
    public var onTapExpand: ((SFFloatingWindowID) -> Void)?
    public var onPanEnded: ((SFFloatingWindowID, SFTabPanAxis, CGFloat, CGFloat, CGFloat) -> Void)?
    public var onMenuAction: ((SFFloatingWindowID, SFFloatingMenuAction) -> Void)?

    public init(id: SFFloatingWindowID, title: String, symbol: String, side: SFDockSide) {
        self.windowID = id
        self.side = side
        self.glass = SFGlassMaterialView(interactive: true, shape: side == .left ? .rightCorners(18) : .rounded(18))
        super.init(frame: CGRect(x: 0, y: 0, width: SFFloatingThresholds.minTouchTarget, height: SFFloatingThresholds.minTouchTarget))
        backgroundColor = .clear
        accessibilityLabel = "\(title)，贴边收起"
        accessibilityHint = "轻点或向内轻扫展开，向内慢拖变成悬浮球，长按查看更多操作"
        accessibilityTraits = .button

        let visualW = SFFloatingThresholds.tabProtrusion
        glass.frame = CGRect(
            x: side == .left ? 0 : bounds.width - visualW,
            y: 2,
            width: visualW,
            height: bounds.height - 4
        )
        glass.isUserInteractionEnabled = false
        if side == .right {
            glass.layer.maskedCorners = [.layerMinXMinYCorner, .layerMinXMaxYCorner]
        }
        addSubview(glass)

        iconView.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold))
        iconView.tintColor = SFDesignTokens.brandAccent
        iconView.contentMode = .scaleAspectFit
        iconView.frame = glass.bounds.insetBy(dx: 5, dy: 8)
        iconView.isUserInteractionEnabled = false
        glass.contentView.addSubview(iconView)

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
        addGestureRecognizer(tap)
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        addGestureRecognizer(pan)
        tap.require(toFail: pan)
        addInteraction(UIContextMenuInteraction(delegate: self))
        scheduleIdleFade()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    deinit { idleTimer?.invalidate() }

    private func scheduleIdleFade() {
        idleTimer?.invalidate()
        guard !interacting, !UIAccessibility.isVoiceOverRunning, !UIAccessibility.isReduceTransparencyEnabled else {
            iconView.alpha = 1.0
            return
        }
        idleTimer = Timer.scheduledTimer(withTimeInterval: SFFloatingThresholds.idleFadeDelay, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, !self.interacting, !UIAccessibility.isVoiceOverRunning else { return }
                let dur: TimeInterval = UIAccessibility.isReduceMotionEnabled ? 0 : 0.25
                UIView.animate(withDuration: dur) { self.iconView.alpha = SFFloatingThresholds.idleIconAlpha }
            }
        }
    }

    @objc private func handleTap() {
        iconView.alpha = 1.0
        scheduleIdleFade()
        onTapExpand?(windowID)
    }

    @objc private func handlePan(_ gr: UIPanGestureRecognizer) {
        guard let host = superview else { return }
        let safe = usableBoundsProvider?() ?? host.safeAreaLayoutGuide.layoutFrame
        let t = gr.translation(in: host)
        let v = gr.velocity(in: host)
        let inwardDelta = side == .left ? t.x : -t.x
        let inwardVelocity = side == .left ? v.x : -v.x

        switch gr.state {
        case .began:
            interacting = true
            lockedAxis = .undecided
            startCenter = center
            iconView.alpha = 1.0
            idleTimer?.invalidate()
        case .changed:
            lockedAxis = SFFloatingStateMachine.resolveTabPanAxis(
                current: lockedAxis,
                inwardDelta: inwardDelta,
                verticalDelta: t.y
            )
            if lockedAxis == .verticalReorder {
                center = CGPoint(x: startCenter.x, y: max(safe.minY + 24, min(safe.maxY - 24, startCenter.y + t.y)))
            } else if lockedAxis == .horizontalPullOut {
                let shift = side == .left ? max(0, inwardDelta) : -max(0, inwardDelta)
                center = CGPoint(x: startCenter.x + shift, y: startCenter.y)
            }
        case .ended:
            interacting = false
            let axis = lockedAxis
            let finalY = center.y
            lockedAxis = .undecided
            onPanEnded?(windowID, axis, inwardDelta, inwardVelocity, finalY)
            scheduleIdleFade()
        default:
            interacting = false
            lockedAxis = .undecided
            center = startCenter
            scheduleIdleFade()
        }
    }

    public func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        interacting = true
        idleTimer?.invalidate()
        iconView.alpha = 1.0
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            guard let self else { return nil }
            return SFFloatingMenuAction.makeMenu(for: self.windowID) { [weak self] action in
                guard let self else { return }
                self.onMenuAction?(self.windowID, action)
            }
        }
    }

    public func contextMenuInteraction(_ interaction: UIContextMenuInteraction, willEndFor configuration: UIContextMenuConfiguration, animator: UIContextMenuInteractionAnimating?) {
        interacting = false
        scheduleIdleFade()
    }
}

public enum SFFloatingMenuAction {
    case expand
    case dockLeft
    case dockRight
    case dockAll
    case close

    static func makeMenu(for id: SFFloatingWindowID, handler: @escaping (SFFloatingMenuAction) -> Void) -> UIMenu {
        UIMenu(children: [
            UIAction(title: "展开窗口", image: UIImage(systemName: "arrow.up.left.and.arrow.down.right")) { _ in handler(.expand) },
            UIAction(title: "贴到左侧", image: UIImage(systemName: "chevron.left")) { _ in handler(.dockLeft) },
            UIAction(title: "贴到右侧", image: UIImage(systemName: "chevron.right")) { _ in handler(.dockRight) },
            UIAction(title: "全部贴边", image: UIImage(systemName: "rectangle.stack")) { _ in handler(.dockAll) },
            UIAction(title: "关闭窗口", image: UIImage(systemName: "xmark"), attributes: .destructive) { _ in handler(.close) }
        ])
    }
}

/// Overflow pill shown when a side edge runs out of vertical room for all tabs.
@MainActor
public final class SFFloatingTabGroupView: UIButton {
    public init(count: Int, menu: UIMenu) {
        super.init(frame: CGRect(x: 0, y: 0, width: SFFloatingThresholds.minTouchTarget, height: SFFloatingThresholds.minTouchTarget))
        let glass = SFGlassMaterialView(interactive: true, shape: .capsule)
        glass.frame = bounds.insetBy(dx: 4, dy: 4)
        glass.isUserInteractionEnabled = false
        addSubview(glass)
        setTitle("+\(count)", for: .normal)
        setTitleColor(SFDesignTokens.brandAccent, for: .normal)
        titleLabel?.font = .monospacedDigitSystemFont(ofSize: 13, weight: .bold)
        accessibilityLabel = "还有 \(count) 个折叠窗口"
        showsMenuAsPrimaryAction = true
        self.menu = menu
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }
}
