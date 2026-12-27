import UIKit
import WebKit
import SFUIKitDesign

// MARK: - Crop Overlay (Normalized [0, 1] × [0, 1])

@MainActor
public final class SFSlidevCropOverlayView: UIView {
    private enum DragMode {
        case none
        case create(origin: CGPoint)
        case move(startRect: CGRect, startPoint: CGPoint)
        case resizeCorner(corner: Int, startRect: CGRect)
    }

    private let dimLayer = CAShapeLayer()
    private let borderLayer = CAShapeLayer()
    private let cornerLayer = CAShapeLayer()
    private let hintLabel = UILabel()
    private let actionBar = UIView()
    private let cancelBtn = SFDesignTokens.button()
    private let fullBtn = SFDesignTokens.button()
    private let insertBtn = SFDesignTokens.button()

    private var dragMode: DragMode = .none
    private(set) var selectionRect: CGRect = .zero {
        didSet { updateOverlayUI() }
    }

    public var onCancel: (() -> Void)?
    public var onConfirmNormalizedRect: ((CGRect) -> Void)?

    public override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        clipsToBounds = true

        dimLayer.fillRule = .evenOdd
        dimLayer.fillColor = UIColor.black.withAlphaComponent(0.38).cgColor
        layer.addSublayer(dimLayer)

        borderLayer.fillColor = UIColor.clear.cgColor
        borderLayer.lineWidth = 1.8
        layer.addSublayer(borderLayer)

        cornerLayer.fillColor = UIColor.clear.cgColor
        cornerLayer.lineWidth = 3.0
        cornerLayer.lineCap = .round
        cornerLayer.lineJoin = .round
        layer.addSublayer(cornerLayer)

        hintLabel.text = "拖动框选要抓取的区域"
        hintLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        hintLabel.textColor = .white
        hintLabel.backgroundColor = UIColor.black.withAlphaComponent(0.62)
        hintLabel.textAlignment = .center
        hintLabel.layer.cornerRadius = 14
        hintLabel.layer.cornerCurve = .continuous
        hintLabel.clipsToBounds = true
        hintLabel.isUserInteractionEnabled = false
        addSubview(hintLabel)

        actionBar.backgroundColor = SFDesignTokens.surfaceElevated.withAlphaComponent(0.95)
        actionBar.layer.cornerRadius = 18
        actionBar.layer.cornerCurve = .continuous
        actionBar.layer.borderWidth = 1
        SFDesignTokens.setBorder(actionBar, color: SFDesignTokens.hairlineBorder, width: actionBar.layer.borderWidth)
        addSubview(actionBar)

        configureBarBtn(cancelBtn, title: "取消", primary: false) { [weak self] in
            self?.onCancel?()
        }
        configureBarBtn(fullBtn, title: "全页", primary: false) { [weak self] in
            guard let self else { return }
            self.selectionRect = self.bounds.insetBy(dx: 4, dy: 4)
        }
        configureBarBtn(insertBtn, title: "插入画布", primary: true) { [weak self] in
            guard let self, self.bounds.width > 1, self.bounds.height > 1 else { return }
            let target = self.hasValidSelection ? self.selectionRect : self.bounds
            let normalized = CGRect(
                x: max(0, min(1, target.minX / self.bounds.width)),
                y: max(0, min(1, target.minY / self.bounds.height)),
                width: max(0.01, min(1, target.width / self.bounds.width)),
                height: max(0.01, min(1, target.height / self.bounds.height))
            )
            self.onConfirmNormalizedRect?(normalized)
        }

        let stack = UIStackView(arrangedSubviews: [cancelBtn, fullBtn, insertBtn])
        stack.axis = .horizontal
        stack.spacing = 6
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        actionBar.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: actionBar.leadingAnchor, constant: 6),
            stack.trailingAnchor.constraint(equalTo: actionBar.trailingAnchor, constant: -6),
            stack.topAnchor.constraint(equalTo: actionBar.topAnchor, constant: 4),
            stack.bottomAnchor.constraint(equalTo: actionBar.bottomAnchor, constant: -4)
        ])

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.allowedTouchTypes = [
            NSNumber(value: UITouch.TouchType.direct.rawValue),
            NSNumber(value: UITouch.TouchType.indirectPointer.rawValue),
            NSNumber(value: UITouch.TouchType.pencil.rawValue)
        ]
        pan.maximumNumberOfTouches = 1
        addGestureRecognizer(pan)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    public var hasValidSelection: Bool {
        selectionRect.width >= 16 && selectionRect.height >= 16
    }

    public func resetSelection() {
        selectionRect = .zero
    }

    private func configureBarBtn(_ btn: UIButton, title: String, primary: Bool, action: @escaping () -> Void) {
        var cfg = UIButton.Configuration.filled()
        cfg.title = title
        cfg.cornerStyle = .capsule
        cfg.baseBackgroundColor = primary ? SFDesignTokens.actionFill : SFDesignTokens.surfaceSecondary
        cfg.baseForegroundColor = primary ? SFDesignTokens.onActionFill : .label
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 5, leading: 11, bottom: 5, trailing: 11)
        cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 12, weight: .semibold)
            return out
        }
        btn.configuration = cfg
        SFDesignTokens.applyNoPlatterHover(to: btn)
        btn.addAction(UIAction { _ in action() }, for: .touchUpInside)
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        let hintW = min(max(160, bounds.width - 24), 210)
        hintLabel.frame = CGRect(x: bounds.midX - hintW * 0.5, y: 12, width: hintW, height: 28)

        let barSize = actionBar.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        let bw = min(max(120, bounds.width - 16), max(200, barSize.width))
        let bh: CGFloat = 36
        actionBar.frame = CGRect(x: bounds.midX - bw * 0.5, y: max(48, bounds.height - bh - 12), width: bw, height: bh)
        updateOverlayUI()
    }

    public override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.hasDifferentColorAppearance(comparedTo: traitCollection) != false {
            updateOverlayUI()
        }
    }

    private func updateOverlayUI() {
        let accent = SFDesignTokens.brandAccent.resolvedColor(with: traitCollection)
        borderLayer.strokeColor = accent.cgColor
        cornerLayer.strokeColor = accent.cgColor

        let dimPath = UIBezierPath(rect: bounds)
        if hasValidSelection {
            dimPath.append(UIBezierPath(roundedRect: selectionRect, cornerRadius: 4))
            borderLayer.path = UIBezierPath(roundedRect: selectionRect, cornerRadius: 4).cgPath
            cornerLayer.path = makeCornerPath(for: selectionRect).cgPath
            hintLabel.isHidden = true
        } else {
            borderLayer.path = nil
            cornerLayer.path = nil
            hintLabel.isHidden = false
        }
        dimLayer.frame = bounds
        dimLayer.path = dimPath.cgPath
        borderLayer.frame = bounds
        cornerLayer.frame = bounds
    }

    private func makeCornerPath(for r: CGRect) -> UIBezierPath {
        let arm = min(16, min(r.width, r.height) * 0.25)
        let p = UIBezierPath()
        p.move(to: CGPoint(x: r.minX, y: r.minY + arm))
        p.addLine(to: CGPoint(x: r.minX, y: r.minY))
        p.addLine(to: CGPoint(x: r.minX + arm, y: r.minY))
        p.move(to: CGPoint(x: r.maxX - arm, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY + arm))
        p.move(to: CGPoint(x: r.maxX, y: r.maxY - arm))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - arm, y: r.maxY))
        p.move(to: CGPoint(x: r.minX + arm, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX, y: r.maxY - arm))
        return p
    }

    private func hitCorner(at pt: CGPoint) -> Int? {
        guard hasValidSelection else { return nil }
        let radius: CGFloat = 24
        let corners = [
            CGPoint(x: selectionRect.minX, y: selectionRect.minY),
            CGPoint(x: selectionRect.maxX, y: selectionRect.minY),
            CGPoint(x: selectionRect.maxX, y: selectionRect.maxY),
            CGPoint(x: selectionRect.minX, y: selectionRect.maxY)
        ]
        for (i, c) in corners.enumerated() where hypot(pt.x - c.x, pt.y - c.y) <= radius {
            return i
        }
        return nil
    }

    @objc private func handlePan(_ gr: UIPanGestureRecognizer) {
        let pt = gr.location(in: self)
        let clamped = CGPoint(x: max(0, min(bounds.width, pt.x)), y: max(0, min(bounds.height, pt.y)))
        switch gr.state {
        case .began:
            if let corner = hitCorner(at: clamped) {
                dragMode = .resizeCorner(corner: corner, startRect: selectionRect)
            } else if hasValidSelection && selectionRect.contains(clamped) {
                dragMode = .move(startRect: selectionRect, startPoint: clamped)
            } else {
                dragMode = .create(origin: clamped)
                selectionRect = CGRect(origin: clamped, size: .zero)
            }
        case .changed:
            switch dragMode {
            case .none:
                break
            case .create(let origin):
                selectionRect = CGRect(
                    x: min(origin.x, clamped.x),
                    y: min(origin.y, clamped.y),
                    width: abs(clamped.x - origin.x),
                    height: abs(clamped.y - origin.y)
                ).intersection(bounds)
            case .move(let startRect, let startPoint):
                let dx = clamped.x - startPoint.x
                let dy = clamped.y - startPoint.y
                let x = max(0, min(bounds.width - startRect.width, startRect.origin.x + dx))
                let y = max(0, min(bounds.height - startRect.height, startRect.origin.y + dy))
                selectionRect = CGRect(origin: CGPoint(x: x, y: y), size: startRect.size)
            case .resizeCorner(let corner, let startRect):
                var minX = startRect.minX
                var minY = startRect.minY
                var maxX = startRect.maxX
                var maxY = startRect.maxY
                switch corner {
                case 0: minX = min(clamped.x, maxX - 24); minY = min(clamped.y, maxY - 24)
                case 1: maxX = max(clamped.x, minX + 24); minY = min(clamped.y, maxY - 24)
                case 2: maxX = max(clamped.x, minX + 24); maxY = max(clamped.y, minY + 24)
                case 3: minX = min(clamped.x, maxX - 24); maxY = max(clamped.y, minY + 24)
                default: break
                }
                selectionRect = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY).intersection(bounds)
            }
        default:
            dragMode = .none
        }
    }
}

// MARK: - Floating Bottom Drawing Pill

@MainActor
public final class SFSlidevDrawingPillView: UIView {
    /// Slidev 51.8 brushColors indices: 0=#FF595E, 1=#FFCA3A, 2=#8AC926, 3=#1982C4, 4=#6A4C93, 5=#FFFFFF, 6=#000000
    public static let colorChoices: [(index: Int, hex: Int, name: String)] = [
        (0, 0xFF595E, "批注红"),
        (3, 0x1982C4, "教学蓝"),
        (1, 0xFFCA3A, "琥珀橙"),
        (2, 0x8AC926, "翡翠绿"),
        (6, 0x000000, "曜石黑")
    ]

    private let glass = SFGlassMaterialView(
        shape: .capsule,
        fallbackColor: SFDesignTokens.surfaceElevated,
        showsFallbackBorder: false
    )
    private let toolPickerBtn = SFDesignTokens.compactButton()
    private let sep1 = UIView()
    private final class PaletteSlot: UIView {
        var onResize: ((CGFloat) -> Void)?
        override func layoutSubviews() {
            super.layoutSubviews()
            onResize?(bounds.width)
        }
    }

    private let colorHost = PaletteSlot()
    private let colorRow = UIStackView()
    private let compactColor = SFDesignTokens.compactButton()
    private var colorButtons: [(index: Int, button: UIButton)] = []
    private let sep2 = UIView()
    private let undoBtn = SFDesignTokens.compactButton()
    private let redoBtn = SFDesignTokens.compactButton()
    private let clearDrawBtn = SFDesignTokens.compactButton()
    private var currentDrawing = SFSlidevDrauuState()

    public var onDrauuCommand: ((SFSlidevDrauuCommand) -> Void)?

    public var colorButtonsForTesting: [(index: Int, button: UIButton)] { colorButtons }
    public var undoButtonForTesting: UIButton { undoBtn }
    public var redoButtonForTesting: UIButton { redoBtn }
    public var clearButtonForTesting: UIButton { clearDrawBtn }

    public override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.12
        layer.shadowRadius = 12
        layer.shadowOffset = CGSize(width: 0, height: 4)

        glass.translatesAutoresizingMaskIntoConstraints = false
        glass.layer.borderWidth = 0.5
        glass.clipsToBounds = true
        addSubview(glass)

        let stack = UIStackView()
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        glass.contentView.addSubview(stack)

        toolPickerBtn.translatesAutoresizingMaskIntoConstraints = false
        toolPickerBtn.layer.cornerRadius = 16
        toolPickerBtn.layer.cornerCurve = .continuous
        toolPickerBtn.showsMenuAsPrimaryAction = true
        toolPickerBtn.setImage(
            UIImage(systemName: "pencil", withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .medium)),
            for: .normal
        )
        toolPickerBtn.widthAnchor.constraint(equalToConstant: 32).isActive = true
        toolPickerBtn.heightAnchor.constraint(equalToConstant: 32).isActive = true
        SFDesignTokens.applyIconInteraction(to: toolPickerBtn, tooltip: "绘图工具")
        stack.addArrangedSubview(toolPickerBtn)

        styleSep(sep1)
        stack.addArrangedSubview(sep1)

        // A compressible slot keeps the tools and undo/redo accessible even at 304pt.
        let paletteWidth = CGFloat(Self.colorChoices.count * 28 - 6)
        let preferredWidth = colorHost.widthAnchor.constraint(equalToConstant: paletteWidth)
        preferredWidth.priority = .defaultHigh
        colorRow.axis = .horizontal
        colorRow.alignment = .center
        colorRow.spacing = 6
        colorRow.translatesAutoresizingMaskIntoConstraints = false
        colorHost.addSubview(colorRow)
        compactColor.translatesAutoresizingMaskIntoConstraints = false
        compactColor.layer.cornerRadius = 12
        compactColor.layer.cornerCurve = .continuous
        compactColor.showsMenuAsPrimaryAction = true
        compactColor.accessibilityIdentifier = "slidev.colorMenu"
        compactColor.isHidden = true
        SFDesignTokens.applyIconInteraction(to: compactColor, tooltip: "选择批注颜色")
        colorHost.addSubview(compactColor)
        NSLayoutConstraint.activate([
            preferredWidth,
            colorHost.widthAnchor.constraint(greaterThanOrEqualToConstant: 32),
            colorHost.heightAnchor.constraint(equalToConstant: 44),
            colorRow.heightAnchor.constraint(equalTo: colorHost.heightAnchor),
            colorRow.centerXAnchor.constraint(equalTo: colorHost.centerXAnchor),
            colorRow.centerYAnchor.constraint(equalTo: colorHost.centerYAnchor),
            compactColor.widthAnchor.constraint(equalToConstant: 24),
            compactColor.heightAnchor.constraint(equalToConstant: 24),
            compactColor.centerXAnchor.constraint(equalTo: colorHost.centerXAnchor),
            compactColor.centerYAnchor.constraint(equalTo: colorHost.centerYAnchor)
        ])
        colorHost.onResize = { [weak self] width in
            let compact = width + 0.5 < paletteWidth
            guard let self, self.colorRow.isHidden != compact else { return }
            self.colorRow.isHidden = compact
            self.compactColor.isHidden = !compact
        }
        stack.addArrangedSubview(colorHost)
        for choice in Self.colorChoices {
            let dot = SFDesignTokens.compactButton(type: .custom)
            dot.translatesAutoresizingMaskIntoConstraints = false
            dot.backgroundColor = Self.color(fromHex: choice.hex)
            dot.layer.cornerRadius = 11
            dot.layer.cornerCurve = .continuous
            dot.clipsToBounds = false
            dot.widthAnchor.constraint(equalToConstant: 22).isActive = true
            dot.heightAnchor.constraint(equalToConstant: 22).isActive = true
            dot.accessibilityLabel = choice.name
            SFDesignTokens.applyNoPlatterHover(to: dot)
            dot.addAction(UIAction { [weak self] _ in
                self?.onDrauuCommand?(.setColor(choice.index))
            }, for: .touchUpInside)
            dot.addInteraction(UIContextMenuInteraction(delegate: self))
            colorButtons.append((choice.index, dot))
            colorRow.addArrangedSubview(dot)
        }

        styleSep(sep2)
        stack.addArrangedSubview(sep2)

        configureActionButton(undoBtn, symbol: "arrow.uturn.backward", label: "撤销") { [weak self] in
            self?.onDrauuCommand?(.undo)
        }
        configureActionButton(redoBtn, symbol: "arrow.uturn.forward", label: "重做") { [weak self] in
            self?.onDrauuCommand?(.redo)
        }
        configureActionButton(clearDrawBtn, symbol: "trash", label: "清空本页批注") { [weak self] in
            self?.onDrauuCommand?(.clear)
        }
        [undoBtn, redoBtn, clearDrawBtn].forEach(stack.addArrangedSubview)

        let heightConstraint = heightAnchor.constraint(equalToConstant: 44)
        heightConstraint.priority = .required
        NSLayoutConstraint.activate([
            heightConstraint,
            glass.topAnchor.constraint(equalTo: topAnchor),
            glass.bottomAnchor.constraint(equalTo: bottomAnchor),
            glass.leadingAnchor.constraint(equalTo: leadingAnchor),
            glass.trailingAnchor.constraint(equalTo: trailingAnchor),

            stack.leadingAnchor.constraint(equalTo: glass.contentView.leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: glass.contentView.trailingAnchor, constant: -8),
            stack.centerYAnchor.constraint(equalTo: glass.contentView.centerYAnchor)
        ])

        if #available(iOS 17.0, *) {
            registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) {
                (view: SFSlidevDrawingPillView, _) in
                view.applyThemeColors()
            }
        }
        applyThemeColors()
        update(drawing: SFSlidevDrauuState())
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    public override func layoutSubviews() {
        super.layoutSubviews()
        glass.layer.cornerRadius = bounds.height * 0.5
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: bounds.height * 0.5).cgPath
    }

    public override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard #unavailable(iOS 17.0) else { return }
        if previousTraitCollection?.hasDifferentColorAppearance(comparedTo: traitCollection) == true {
            applyThemeColors()
        }
    }

    public func applyThemeColors() {
        let isDark = traitCollection.userInterfaceStyle == .dark
        let hairline = SFDesignTokens.hairlineBorder.resolvedColor(with: traitCollection)
        let sepColor = UIColor.separator.resolvedColor(with: traitCollection).withAlphaComponent(0.55)
        glass.layer.borderColor = hairline.cgColor
        toolPickerBtn.backgroundColor = isDark
            ? SFDesignTokens.surfaceElevated.resolvedColor(with: traitCollection)
            : .white
        toolPickerBtn.tintColor = .label
        sep1.backgroundColor = sepColor
        sep2.backgroundColor = sepColor
        undoBtn.tintColor = .label
        redoBtn.tintColor = .label
        clearDrawBtn.tintColor = .systemRed
        updateColorRings()
    }

    public func update(drawing: SFSlidevDrauuState) {
        currentDrawing = drawing
        undoBtn.isEnabled = drawing.canUndo
        redoBtn.isEnabled = drawing.canRedo
        clearDrawBtn.isEnabled = drawing.canClear

        let tools: [(SFSlidevDrawingMode, String, String)] = [
            (.stylus, "自由画笔", "pencil"),
            (.line, "直线", "line.diagonal"),
            (.arrow, "箭头", "arrow.up.right"),
            (.rectangle, "矩形", "rectangle"),
            (.ellipse, "椭圆", "oval"),
            (.eraseLine, "橡皮擦", "eraser")
        ]
        let widthItems = [(2, "细"), (4, "中"), (8, "粗")].map { width, name in
            UIAction(title: name) { [weak self] _ in self?.onDrauuCommand?(.setWidth(width)) }
        }
        var menuChildren: [UIMenuElement] = tools.map { mode, name, symbol in
            let image = UIImage(systemName: symbol)
            if mode == drawing.mode {
                toolPickerBtn.setImage(
                    UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .medium)),
                    for: .normal
                )
            }
            return UIAction(title: name, image: image, state: drawing.mode == mode ? .on : .off) { [weak self] _ in
                self?.onDrauuCommand?(.setMode(mode))
            }
        }
        menuChildren.append(UIMenu(title: "线宽", children: widthItems))
        toolPickerBtn.menu = UIMenu(children: menuChildren)
        let active = Self.colorChoices.first { $0.index == drawing.colorIndex }
        compactColor.backgroundColor = active.map { Self.color(fromHex: $0.hex) } ?? .label
        compactColor.accessibilityValue = active?.name
        compactColor.menu = UIMenu(children: Self.colorChoices.map { choice in
            UIAction(title: choice.name, state: drawing.colorIndex == choice.index ? .on : .off) { [weak self] _ in
                self?.onDrauuCommand?(.setColor(choice.index))
            }
        })
        updateColorRings()
    }

    private func updateColorRings() {
        let isDark = traitCollection.userInterfaceStyle == .dark
        let ringColor = SFDesignTokens.brandAccent.resolvedColor(with: traitCollection)
        compactColor.layer.borderColor = ringColor.cgColor
        compactColor.layer.borderWidth = 1.5
        let subtleBorder = (isDark ? UIColor.white : UIColor.black).withAlphaComponent(0.16).cgColor
        for item in colorButtons {
            let selected = (item.index == currentDrawing.colorIndex)
            item.button.accessibilityTraits = selected ? [.button, .selected] : .button
            if selected {
                item.button.layer.borderWidth = 2
                item.button.layer.borderColor = ringColor.cgColor
                item.button.transform = CGAffineTransform(scaleX: 1.08, y: 1.08)
            } else {
                item.button.layer.borderWidth = 0.5
                item.button.layer.borderColor = subtleBorder
                item.button.transform = .identity
            }
        }
    }

    private func styleSep(_ view: UIView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        view.widthAnchor.constraint(equalToConstant: 1).isActive = true
        view.heightAnchor.constraint(equalToConstant: 18).isActive = true
    }

    private func configureActionButton(_ button: UIButton, symbol: String, label: String, action: @escaping () -> Void) {
        button.translatesAutoresizingMaskIntoConstraints = false
        button.setImage(
            UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)),
            for: .normal
        )
        button.widthAnchor.constraint(equalToConstant: 30).isActive = true
        button.heightAnchor.constraint(equalToConstant: 30).isActive = true
        SFDesignTokens.applyIconInteraction(to: button, tooltip: label)
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
    }

    private static func color(fromHex hex: Int) -> UIColor {
        UIColor(
            red: CGFloat((hex >> 16) & 0xFF) / 255.0,
            green: CGFloat((hex >> 8) & 0xFF) / 255.0,
            blue: CGFloat(hex & 0xFF) / 255.0,
            alpha: 1.0
        )
    }
}

extension SFSlidevDrawingPillView: UIContextMenuInteractionDelegate {
    public func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
        UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            UIMenu(title: "线宽", children: [(2, "细"), (4, "中"), (8, "粗")].map { width, name in
                UIAction(title: name) { [weak self] _ in
                    self?.onDrauuCommand?(.setWidth(width))
                }
            })
        }
    }
}

// MARK: - Slidev Stage View (Soft 16:9 Stage + Floating Drawing Pill + Address Overlay + Crop)

@MainActor
public final class SFSlidevStageView: UIView, UITextFieldDelegate {
    public static let webInset: CGFloat = 8
    public static let webAspectRatio: CGFloat = 16.0 / 9.0
    public let stageBackingView = UIView()
    private let webContainer = UIView()
    public let cropOverlay = SFSlidevCropOverlayView()
    public let drawingPillView = SFSlidevDrawingPillView()
    private let progressBar = UIProgressView(progressViewStyle: .bar)
    private let addressOverlay = UIView()
    private let urlField = UITextField()
    private let hintLabel = UILabel()
    private let historyStack = UIStackView()
    private weak var mountedWebView: WKWebView?
    private weak var historyStore: SFSlidevURLHistoryStore?
    private weak var bookmarkStore: SFSlidevBookmarkStore?
    private var currentURLForOverlay: URL?
    private var drauuEnabled = false
    private let bookmarksStack = UIStackView()
    private let backButton = SFDesignTokens.button()
    private let bookmarkOverlayButton = SFDesignTokens.button()
    private let pasteButton = SFDesignTokens.button()
    private let openButton = SFDesignTokens.button()

    public var onToggleBookmark: ((URL) -> Void)?
    public var onRenameBookmark: ((SFSlidevBookmarkStore.Item) -> Void)?
    public var onSubmitURL: ((URL) -> Void)?
    public var onCropConfirmed: ((CGRect) -> Void)?
    public var onCropCancelled: (() -> Void)?
    public var onDrauuCommand: ((SFSlidevDrauuCommand) -> Void)? {
        didSet { drawingPillView.onDrauuCommand = onDrauuCommand }
    }

    public override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        clipsToBounds = true

        stageBackingView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stageBackingView)

        webContainer.translatesAutoresizingMaskIntoConstraints = false
        webContainer.backgroundColor = .clear
        webContainer.layer.cornerRadius = 16
        webContainer.layer.cornerCurve = .continuous
        webContainer.layer.borderWidth = 0.5
        webContainer.clipsToBounds = true
        stageBackingView.addSubview(webContainer)

        progressBar.translatesAutoresizingMaskIntoConstraints = false
        progressBar.trackTintColor = .clear
        progressBar.progressTintColor = SFDesignTokens.brandAccent
        progressBar.isHidden = true
        stageBackingView.addSubview(progressBar)

        drawingPillView.translatesAutoresizingMaskIntoConstraints = false
        drawingPillView.isHidden = true
        drawingPillView.alpha = 0
        drawingPillView.onDrauuCommand = { [weak self] cmd in self?.onDrauuCommand?(cmd) }
        stageBackingView.addSubview(drawingPillView)

        buildAddressOverlay()
        addressOverlay.isHidden = true
        addSubview(addressOverlay)

        cropOverlay.translatesAutoresizingMaskIntoConstraints = false
        cropOverlay.layer.cornerRadius = webContainer.layer.cornerRadius
        cropOverlay.layer.cornerCurve = .continuous
        cropOverlay.clipsToBounds = true
        cropOverlay.isHidden = true
        cropOverlay.onCancel = { [weak self] in
            self?.setCropMode(false)
            self?.onCropCancelled?()
        }
        cropOverlay.onConfirmNormalizedRect = { [weak self] rect in
            self?.setCropMode(false)
            self?.onCropConfirmed?(rect)
        }
        addSubview(cropOverlay)

        NSLayoutConstraint.activate([
            stageBackingView.topAnchor.constraint(equalTo: topAnchor),
            stageBackingView.bottomAnchor.constraint(equalTo: bottomAnchor),
            stageBackingView.leadingAnchor.constraint(equalTo: leadingAnchor),
            stageBackingView.trailingAnchor.constraint(equalTo: trailingAnchor),

            webContainer.topAnchor.constraint(equalTo: stageBackingView.topAnchor, constant: Self.webInset),
            webContainer.bottomAnchor.constraint(equalTo: stageBackingView.bottomAnchor, constant: -Self.webInset),
            webContainer.leadingAnchor.constraint(equalTo: stageBackingView.leadingAnchor, constant: Self.webInset),
            webContainer.trailingAnchor.constraint(equalTo: stageBackingView.trailingAnchor, constant: -Self.webInset),

            progressBar.topAnchor.constraint(equalTo: webContainer.topAnchor),
            progressBar.leadingAnchor.constraint(equalTo: webContainer.leadingAnchor),
            progressBar.trailingAnchor.constraint(equalTo: webContainer.trailingAnchor),
            progressBar.heightAnchor.constraint(equalToConstant: 2),

            drawingPillView.centerXAnchor.constraint(equalTo: stageBackingView.centerXAnchor),
            drawingPillView.bottomAnchor.constraint(equalTo: safeAreaLayoutGuide.bottomAnchor, constant: -14),
            drawingPillView.widthAnchor.constraint(lessThanOrEqualTo: stageBackingView.widthAnchor, constant: -24),

            addressOverlay.topAnchor.constraint(equalTo: topAnchor),
            addressOverlay.bottomAnchor.constraint(equalTo: bottomAnchor),
            addressOverlay.leadingAnchor.constraint(equalTo: leadingAnchor),
            addressOverlay.trailingAnchor.constraint(equalTo: trailingAnchor),

            cropOverlay.topAnchor.constraint(equalTo: webContainer.topAnchor),
            cropOverlay.bottomAnchor.constraint(equalTo: webContainer.bottomAnchor),
            cropOverlay.leadingAnchor.constraint(equalTo: webContainer.leadingAnchor),
            cropOverlay.trailingAnchor.constraint(equalTo: webContainer.trailingAnchor)
        ])

        if #available(iOS 17.0, *) {
            registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) {
                (view: SFSlidevStageView, _) in
                view.applyThemeColors()
            }
        }
        applyThemeColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    public override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard #unavailable(iOS 17.0) else { return }
        if previousTraitCollection?.hasDifferentColorAppearance(comparedTo: traitCollection) == true {
            applyThemeColors()
        }
    }

    public func applyThemeColors() {
        let hairline = SFDesignTokens.hairlineBorder.resolvedColor(with: traitCollection)
        stageBackingView.backgroundColor = .clear
        webContainer.layer.borderColor = hairline.cgColor
        addressOverlay.backgroundColor = SFDesignTokens.surfaceElevated.resolvedColor(with: traitCollection)
        progressBar.progressTintColor = SFDesignTokens.brandAccent.resolvedColor(with: traitCollection)
        styleOverlayButtons()
        drawingPillView.applyThemeColors()
    }

    public func reparentWebView(_ webView: WKWebView?) {
        if mountedWebView !== webView, mountedWebView?.superview === webContainer {
            mountedWebView?.removeFromSuperview()
        }
        mountedWebView = webView
        guard let webView else { return }
        if webView.superview !== webContainer {
            webView.removeFromSuperview()
            webView.translatesAutoresizingMaskIntoConstraints = false
            webContainer.addSubview(webView)
            NSLayoutConstraint.activate([
                webView.topAnchor.constraint(equalTo: webContainer.topAnchor),
                webView.bottomAnchor.constraint(equalTo: webContainer.bottomAnchor),
                webView.leadingAnchor.constraint(equalTo: webContainer.leadingAnchor),
                webView.trailingAnchor.constraint(equalTo: webContainer.trailingAnchor)
            ])
        }
    }

    public func updateProgress(_ progress: Double, isLoading: Bool) {
        progressBar.isHidden = !isLoading || progress >= 1.0
        progressBar.setProgress(Float(max(0, min(1, progress))), animated: true)
    }

    public func updateDrawingState(_ drawing: SFSlidevDrauuState) {
        drauuEnabled = drawing.isEnabled
        drawingPillView.update(drawing: drawing)
        syncDrawingPillVisibility()
    }

    public func setCropMode(_ enabled: Bool) {
        if enabled {
            cropOverlay.resetSelection()
            addressOverlay.isHidden = true
            urlField.resignFirstResponder()
        }
        cropOverlay.isHidden = !enabled
        syncDrawingPillVisibility()
    }

    public var isAddressPickerVisible: Bool { !addressOverlay.isHidden }

    public func showAddressPicker(
        historyStore: SFSlidevURLHistoryStore,
        bookmarkStore: SFSlidevBookmarkStore,
        currentURL: URL?,
        focusInput: Bool
    ) {
        cropOverlay.isHidden = true
        self.historyStore = historyStore
        self.bookmarkStore = bookmarkStore
        self.currentURLForOverlay = currentURL
        backButton.isHidden = currentURL == nil
        bookmarkOverlayButton.isHidden = currentURL == nil
        urlField.text = currentURL?.absoluteString
        hintLabel.text = nil
        refreshLists()
        styleOverlayButtons()
        addressOverlay.isHidden = false
        bringSubviewToFront(addressOverlay)
        syncDrawingPillVisibility()
        if focusInput {
            urlField.becomeFirstResponder()
        }
    }

    public func hideAddressPicker() {
        urlField.resignFirstResponder()
        addressOverlay.isHidden = true
        syncDrawingPillVisibility()
    }

    public func resignAnyInput() {
        urlField.resignFirstResponder()
        endEditing(true)
    }

    private func syncDrawingPillVisibility() {
        let shouldShow = drauuEnabled && !isAddressPickerVisible && cropOverlay.isHidden
        let targetAlpha: CGFloat = shouldShow ? 1 : 0
        let targetTransform: CGAffineTransform = shouldShow ? .identity : CGAffineTransform(translationX: 0, y: 10)
        if shouldShow {
            drawingPillView.isHidden = false
            stageBackingView.bringSubviewToFront(drawingPillView)
        }
        let apply = {
            self.drawingPillView.alpha = targetAlpha
            self.drawingPillView.transform = targetTransform
        }
        let finish: (Bool) -> Void = { _ in
            if !shouldShow && self.drawingPillView.alpha == 0 {
                self.drawingPillView.isHidden = true
            }
        }
        if UIAccessibility.isReduceMotionEnabled || window == nil {
            apply()
            finish(true)
        } else {
            UIView.animate(
                withDuration: 0.2,
                delay: 0,
                options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction],
                animations: apply,
                completion: finish
            )
        }
    }

    private func buildAddressOverlay() {
        addressOverlay.translatesAutoresizingMaskIntoConstraints = false

        backButton.addAction(UIAction { [weak self] _ in self?.hideAddressPicker() }, for: .touchUpInside)
        SFDesignTokens.applyNoPlatterHover(to: backButton)

        bookmarkOverlayButton.addAction(UIAction { [weak self] _ in
            guard let self, let url = self.currentURLForOverlay else { return }
            self.onToggleBookmark?(url)
            self.styleOverlayButtons()
        }, for: .touchUpInside)
        SFDesignTokens.applyNoPlatterHover(to: bookmarkOverlayButton)

        let spacer = UIView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        spacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let top = UIStackView(arrangedSubviews: [backButton, spacer, bookmarkOverlayButton])
        top.alignment = .center
        top.spacing = 8

        urlField.heightAnchor.constraint(equalToConstant: 42).isActive = true
        SFDesignTokens.styleInput(urlField)
        urlField.placeholder = "http://192.168.x.x:3030 或 https://..."
        urlField.keyboardType = .URL
        urlField.autocapitalizationType = .none
        urlField.autocorrectionType = .no
        urlField.returnKeyType = .go
        urlField.clearButtonMode = .whileEditing
        urlField.delegate = self

        pasteButton.heightAnchor.constraint(equalToConstant: 40).isActive = true
        SFDesignTokens.applyNoPlatterHover(to: pasteButton)
        pasteButton.addAction(UIAction { [weak self] _ in
            if let text = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                self?.urlField.text = text
                self?.submitCurrentField()
            }
        }, for: .touchUpInside)

        openButton.heightAnchor.constraint(equalToConstant: 40).isActive = true
        SFDesignTokens.applyNoPlatterHover(to: openButton)
        openButton.addAction(UIAction { [weak self] _ in
            self?.submitCurrentField()
        }, for: .touchUpInside)

        let btnRow = UIStackView(arrangedSubviews: [pasteButton, openButton])
        btnRow.axis = .horizontal
        btnRow.spacing = 8
        btnRow.distribution = .fillEqually

        hintLabel.font = .systemFont(ofSize: 12, weight: .regular)
        hintLabel.textColor = .secondaryLabel
        hintLabel.numberOfLines = 0

        historyStack.axis = .vertical
        historyStack.spacing = 6

        bookmarksStack.axis = .vertical
        bookmarksStack.spacing = 6

        let stack = UIStackView(arrangedSubviews: [top, urlField, btnRow, hintLabel, bookmarksStack, historyStack])
        stack.axis = .vertical
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false

        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.keyboardDismissMode = .interactive
        scroll.addSubview(stack)
        addressOverlay.addSubview(scroll)

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: addressOverlay.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: addressOverlay.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: addressOverlay.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: addressOverlay.trailingAnchor),

            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -16),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -16),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -32)
        ])

        styleOverlayButtons()
    }

    private func styleOverlayButtons() {
        let isDark = traitCollection.userInterfaceStyle == .dark
        let secondaryBg = SFDesignTokens.surfaceSecondary.resolvedColor(with: traitCollection)
        let primaryBg = SFDesignTokens.actionFill

        var backCfg = UIButton.Configuration.filled()
        backCfg.title = "‹ 返回课件"
        backCfg.cornerStyle = .capsule
        backCfg.buttonSize = .small
        backCfg.baseBackgroundColor = secondaryBg
        backCfg.baseForegroundColor = .label
        backCfg.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12)
        backCfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 12.5, weight: .semibold)
            return out
        }
        backButton.configuration = backCfg

        let starred = currentURLForOverlay.flatMap { bookmarkStore?.contains($0) } ?? false
        var bookmarkCfg = UIButton.Configuration.filled()
        bookmarkCfg.title = starred ? "取消收藏" : "收藏当前课件"
        bookmarkCfg.image = UIImage(
            systemName: starred ? "star.fill" : "star",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 11.5, weight: .semibold)
        )
        bookmarkCfg.imagePadding = 5
        bookmarkCfg.cornerStyle = .capsule
        bookmarkCfg.buttonSize = .small
        bookmarkCfg.baseBackgroundColor = starred
            ? UIColor.systemOrange.withAlphaComponent(isDark ? 0.24 : 0.14)
            : secondaryBg
        bookmarkCfg.baseForegroundColor = starred ? .systemOrange : .label
        bookmarkCfg.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12)
        bookmarkCfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 12.5, weight: .semibold)
            return out
        }
        bookmarkOverlayButton.configuration = bookmarkCfg

        var pasteCfg = UIButton.Configuration.filled()
        pasteCfg.title = "粘贴并打开"
        pasteCfg.cornerStyle = .capsule
        pasteCfg.baseBackgroundColor = secondaryBg
        pasteCfg.baseForegroundColor = .label
        pasteCfg.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12)
        pasteCfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 13, weight: .semibold)
            return out
        }
        pasteButton.configuration = pasteCfg

        var openCfg = UIButton.Configuration.filled()
        openCfg.title = "打开课件"
        openCfg.cornerStyle = .capsule
        openCfg.baseBackgroundColor = primaryBg
        openCfg.baseForegroundColor = SFDesignTokens.onActionFill
        openCfg.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12)
        openCfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 13, weight: .semibold)
            return out
        }
        openButton.configuration = openCfg
    }

    public func refreshLists() {
        guard let historyStore, let bookmarkStore else { return }
        func reset(_ stack: UIStackView, title: String, empty: Bool) {
            stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
            stack.isHidden = empty
            guard !empty else { return }
            let label = UILabel()
            label.text = title
            label.font = .preferredFont(forTextStyle: .headline)
            stack.addArrangedSubview(label)
        }
        reset(bookmarksStack, title: "收藏课件", empty: bookmarkStore.items.isEmpty)
        for item in bookmarkStore.items {
            bookmarksStack.addArrangedSubview(makeRow(item.url, item: item, starred: true))
        }
        let urls = historyStore.loadURLs().prefix(SFSlidevURLHistoryStore.maxItems)
        reset(historyStack, title: "最近打开", empty: urls.isEmpty)
        for url in urls {
            historyStack.addArrangedSubview(makeRow(url, item: nil, starred: bookmarkStore.contains(url)))
        }
        styleOverlayButtons()
    }

    private func makeRow(_ url: URL, item: SFSlidevBookmarkStore.Item?, starred: Bool) -> UIView {
        let open = SFDesignTokens.button()
        var cfg = UIButton.Configuration.plain()
        cfg.title = item?.title ?? url.absoluteString
        cfg.titleLineBreakMode = .byTruncatingMiddle
        cfg.contentInsets = .zero
        cfg.baseForegroundColor = .label
        if item != nil {
            cfg.image = UIImage(systemName: "star.fill")?.withTintColor(.systemOrange, renderingMode: .alwaysOriginal)
            cfg.imagePadding = 6
            cfg.subtitle = url.absoluteString
            cfg.subtitleLineBreakMode = .byTruncatingMiddle
        }
        open.configuration = cfg
        open.contentHorizontalAlignment = .leading
        open.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        SFDesignTokens.applyNoPlatterHover(to: open)
        open.addAction(UIAction { [weak self] _ in
            self?.hideAddressPicker()
            self?.onSubmitURL?(url)
        }, for: .touchUpInside)

        let action = SFDesignTokens.button()
        action.widthAnchor.constraint(equalToConstant: 36).isActive = true
        action.heightAnchor.constraint(equalToConstant: 36).isActive = true
        if let item {
            action.accessibilityLabel = "管理收藏"
            action.setImage(UIImage(systemName: "ellipsis"), for: .normal)
            action.showsMenuAsPrimaryAction = true
            action.menu = UIMenu(children: [
                UIAction(title: "重命名", image: UIImage(systemName: "pencil")) { [weak self] _ in
                    self?.onRenameBookmark?(item)
                },
                UIAction(title: "删除收藏", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                    self?.onToggleBookmark?(url)
                }
            ])
        } else {
            action.accessibilityLabel = starred ? "取消收藏" : "收藏课件"
            action.tintColor = starred ? .systemOrange : .secondaryLabel
            action.setImage(UIImage(systemName: starred ? "star.fill" : "star"), for: .normal)
            action.addAction(UIAction { [weak self] _ in self?.onToggleBookmark?(url) }, for: .touchUpInside)
        }
        SFDesignTokens.applyNoPlatterHover(to: action)
        let row = UIStackView(arrangedSubviews: [open, action])
        row.alignment = .center
        return row
    }

    private func submitCurrentField() {
        guard urlField.markedTextRange == nil else { return }
        let raw = urlField.text ?? ""
        guard let url = SFSlidevURLResolver.resolve(raw) else {
            hintLabel.text = "地址无效：请输入 HTTPS 链接，或局域网 HTTP 地址（localhost / *.local / 10.* / 172.16-31.* / 192.168.*）。"
            hintLabel.textColor = .systemRed
            return
        }
        hideAddressPicker()
        onSubmitURL?(url)
    }

    public func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        submitCurrentField()
        return true
    }
}

// MARK: - Slidev Top Bar (Fixed 3-Segment Layout, Zero Horizontal Scroll)

@MainActor
public final class SFSlidevHeaderBar: UIView {
    public var guideTargets: [UIView] { [urlPillBtn, cropBtn] }
    private let urlPillBtn = SFDesignTokens.button()
    private let cropBtn = SFDesignTokens.compactButton()
    private let annotateBtn = SFDesignTokens.compactButton()
    private let aspectLockBtn = SFDesignTokens.compactButton()
    private let headerDivider = UIView()
    private let minimizeBtn = SFDesignTokens.compactButton()
    private let closeBtn = SFDesignTokens.compactButton()
    private let hairline = UIView()
    private var lastState = SFSlidevSessionState()

    public var onTapURLPill: (() -> Void)?
    public var onToggleAspectLock: (() -> Void)?
    public var onMinimizeToTab: (() -> Void)?
    public var onCaptureFull: (() -> Void)?
    public var onStartCrop: (() -> Void)?
    public var onToggleAnnotation: (() -> Void)?
    public var onClose: (() -> Void)?

    public var urlPillButtonForTesting: UIButton { urlPillBtn }
    public var cropButtonForTesting: UIButton { cropBtn }
    public var annotateButtonForTesting: UIButton { annotateBtn }
    public var aspectLockButtonForTesting: UIButton { aspectLockBtn }

    public override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear

        // 1. Left URL / Bookmark Pill
        urlPillBtn.accessibilityLabel = "Slidev 课件地址"
        urlPillBtn.translatesAutoresizingMaskIntoConstraints = false
        urlPillBtn.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        urlPillBtn.setContentHuggingPriority(.defaultLow, for: .horizontal)
        SFDesignTokens.applyNoPlatterHover(to: urlPillBtn)
        urlPillBtn.addAction(UIAction { [weak self] _ in self?.onTapURLPill?() }, for: .touchUpInside)

        // 2. Center-Right Core Actions (3 × 32pt circle buttons)
        configureCircleBtn(cropBtn, symbol: "crop", label: "框选裁剪入画布") { [weak self] in
            self?.onStartCrop?()
        }
        cropBtn.menu = UIMenu(children: [
            UIAction(
                title: "全页抓图入画布",
                image: UIImage(systemName: "photo.on.rectangle")
            ) { [weak self] _ in
                self?.onCaptureFull?()
            }
        ])
        cropBtn.showsMenuAsPrimaryAction = false

        configureCircleBtn(annotateBtn, symbol: "pencil.tip.crop.circle", label: "Pencil 批注开关") { [weak self] in
            self?.onToggleAnnotation?()
        }
        configureCircleBtn(aspectLockBtn, symbol: "aspectratio", label: "锁定 16:9 比例") { [weak self] in
            self?.onToggleAspectLock?()
        }

        let actionsStack = UIStackView(arrangedSubviews: [cropBtn, annotateBtn, aspectLockBtn])
        actionsStack.axis = .horizontal
        actionsStack.alignment = .center
        actionsStack.spacing = 6
        actionsStack.translatesAutoresizingMaskIntoConstraints = false
        actionsStack.setContentCompressionResistancePriority(.required, for: .horizontal)
        actionsStack.setContentHuggingPriority(.required, for: .horizontal)

        // 3. Right Window Controls (1×16 divider + 2 × 32pt circle buttons)
        headerDivider.translatesAutoresizingMaskIntoConstraints = false
        headerDivider.isUserInteractionEnabled = false
        headerDivider.widthAnchor.constraint(equalToConstant: 1).isActive = true
        headerDivider.heightAnchor.constraint(equalToConstant: 16).isActive = true

        configureCircleBtn(minimizeBtn, symbol: "minus", label: "收纳至侧边") { [weak self] in
            self?.onMinimizeToTab?()
        }
        configureCircleBtn(closeBtn, symbol: "xmark", label: "关闭 Slidev") { [weak self] in
            self?.onClose?()
        }

        let controlsStack = UIStackView(arrangedSubviews: [headerDivider, minimizeBtn, closeBtn])
        controlsStack.axis = .horizontal
        controlsStack.alignment = .center
        controlsStack.spacing = 6
        controlsStack.setCustomSpacing(8, after: headerDivider)
        controlsStack.translatesAutoresizingMaskIntoConstraints = false
        controlsStack.setContentCompressionResistancePriority(.required, for: .horizontal)
        controlsStack.setContentHuggingPriority(.required, for: .horizontal)

        hairline.isUserInteractionEnabled = false
        hairline.translatesAutoresizingMaskIntoConstraints = false

        addSubview(urlPillBtn)
        addSubview(actionsStack)
        addSubview(controlsStack)
        addSubview(hairline)

        let headerH = heightAnchor.constraint(equalToConstant: 50)
        headerH.priority = .defaultHigh

        let pillMin = urlPillBtn.widthAnchor.constraint(greaterThanOrEqualToConstant: 96)
        pillMin.priority = .defaultHigh

        NSLayoutConstraint.activate([
            headerH,

            urlPillBtn.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            urlPillBtn.centerYAnchor.constraint(equalTo: centerYAnchor),
            urlPillBtn.heightAnchor.constraint(equalToConstant: 32),
            pillMin,
            urlPillBtn.trailingAnchor.constraint(lessThanOrEqualTo: actionsStack.leadingAnchor, constant: -8),

            actionsStack.trailingAnchor.constraint(equalTo: controlsStack.leadingAnchor, constant: -8),
            actionsStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            actionsStack.heightAnchor.constraint(equalToConstant: 44),
            controlsStack.heightAnchor.constraint(equalToConstant: 44),

            controlsStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            controlsStack.centerYAnchor.constraint(equalTo: centerYAnchor),

            hairline.leadingAnchor.constraint(equalTo: leadingAnchor),
            hairline.trailingAnchor.constraint(equalTo: trailingAnchor),
            hairline.bottomAnchor.constraint(equalTo: bottomAnchor),
            hairline.heightAnchor.constraint(equalToConstant: 0.5)
        ])

        if #available(iOS 17.0, *) {
            registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) {
                (view: SFSlidevHeaderBar, _) in
                view.applyThemeColors()
            }
        }
        applyThemeColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    public override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard #unavailable(iOS 17.0) else { return }
        if previousTraitCollection?.hasDifferentColorAppearance(comparedTo: traitCollection) == true {
            applyThemeColors()
        }
    }

    public func update(state: SFSlidevSessionState) {
        lastState = state
        applyThemeColors()
    }

    public func applyThemeColors() {
        let state = lastState
        let isDark = traitCollection.userInterfaceStyle == .dark
        let brand = SFDesignTokens.brandAccent.resolvedColor(with: traitCollection)
        let neutralFill = UIColor.label.resolvedColor(with: traitCollection).withAlphaComponent(0.06)
        let brandSoftFill = brand.withAlphaComponent(isDark ? 0.22 : 0.14)
        let hairlineColor = SFDesignTokens.hairlineBorder.resolvedColor(with: traitCollection)

        var pillCfg = UIButton.Configuration.filled()
        pillCfg.title = Self.pillTitle(for: state)
        pillCfg.image = UIImage(
            systemName: "globe",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        )?.withTintColor(brand, renderingMode: .alwaysOriginal)
        pillCfg.imagePadding = 6
        pillCfg.cornerStyle = .capsule
        pillCfg.baseBackgroundColor = neutralFill
        pillCfg.baseForegroundColor = .label
        pillCfg.contentInsets = NSDirectionalEdgeInsets(top: 5, leading: 10, bottom: 5, trailing: 12)
        pillCfg.titleLineBreakMode = .byTruncatingMiddle
        pillCfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .monospacedDigitSystemFont(ofSize: 12.5, weight: .semibold)
            return out
        }
        urlPillBtn.configuration = pillCfg

        let hasURL = state.currentURL != nil
        cropBtn.isEnabled = hasURL
        cropBtn.backgroundColor = neutralFill
        cropBtn.tintColor = hasURL ? .label : .tertiaryLabel

        annotateBtn.backgroundColor = state.drauu.isEnabled ? brandSoftFill : neutralFill
        annotateBtn.tintColor = state.drauu.isEnabled ? brand : .label
        annotateBtn.accessibilityValue = state.drauu.isEnabled ? "已开启" : "已关闭"

        aspectLockBtn.backgroundColor = state.aspectRatioLocked ? brandSoftFill : neutralFill
        aspectLockBtn.tintColor = state.aspectRatioLocked ? brand : .secondaryLabel
        aspectLockBtn.accessibilityValue = state.aspectRatioLocked ? "已锁定" : "自由比例"

        headerDivider.backgroundColor = UIColor.separator.resolvedColor(with: traitCollection).withAlphaComponent(0.55)
        minimizeBtn.backgroundColor = neutralFill
        minimizeBtn.tintColor = .label
        closeBtn.backgroundColor = neutralFill
        closeBtn.tintColor = .label
        hairline.backgroundColor = hairlineColor
    }

    private static func pillTitle(for state: SFSlidevSessionState) -> String {
        guard let url = state.currentURL else { return "输入 Slidev 课件…" }
        let badge = state.badgeText ?? "P\(state.currentSlideIndex)"
        if let custom = state.currentBookmarkTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
           !custom.isEmpty {
            return "\(custom) · \(badge)"
        }
        let host = url.host ?? url.absoluteString
        return "\(host) · \(badge)"
    }

    private func configureCircleBtn(
        _ button: UIButton,
        symbol: String,
        label: String,
        action: @escaping () -> Void
    ) {
        button.translatesAutoresizingMaskIntoConstraints = false
        SFDesignTokens.styleHeaderAction(button, symbol: symbol, label: label)
        if button === minimizeBtn || button === closeBtn {
            button.setPreferredSymbolConfiguration(.init(pointSize: 13, weight: .semibold), forImageIn: .normal)
        }
        button.clipsToBounds = true
        button.widthAnchor.constraint(equalToConstant: 32).isActive = true
        button.heightAnchor.constraint(equalToConstant: 32).isActive = true
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
    }
}
