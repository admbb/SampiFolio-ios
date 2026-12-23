import UIKit
import SFModel
import SFUIKitDesign

public enum SFDockEdge: Int {
    case bottom, top, left, right
}

/// Draggable pure-UIKit floating tool dock aligned with Android `CanvasToolDock` layout:
/// [grip | undo redo | pen pencil highlighter eraser laser | geometry lasso pointer hand | text paperSettings (+)]
public final class MovableToolDockView: UIView {
    public let stack = UIStackView()
    public private(set) var edge: SFDockEdge = .top

    public var onSelectTool: ((SFToolType) -> Void)?
    public var onBrushChanged: ((SFBrushState) -> Void)?
    public var onAction: ((DockAction) -> Void)?

    public enum DockAction {
        case undo, redo, paperSettings, insert
    }

    private var brush = SFBrushState()
    private var toolButtons: [SFToolType: UIButton] = [:]
    private var undoBtn: UIButton?
    private var redoBtn: UIButton?
    private var dividers: [UIView] = []
    private var geoButton: UIButton?
    private let scroll = UIScrollView()
    private let glassView = UIVisualEffectView(effect: SFDesignTokens.floatingControlEffect())
    private weak var optionsBubble: ToolOptionsBubbleView?
    private var optionsAnchorTool: SFToolType?

    public override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = true
        if let raw = UserDefaults.standard.object(forKey: "sf.dock.edge") as? Int,
           let saved = SFDockEdge(rawValue: raw) {
            edge = saved
        } else {
            edge = .top
        }
        backgroundColor = .clear
        layer.cornerRadius = SFDesignTokens.cornerPill
        layer.cornerCurve = .continuous
        SFDesignTokens.applyFloatingShadow(to: self, opacity: 0.08, radius: 14, offsetY: 4)

        glassView.clipsToBounds = true
        glassView.layer.cornerRadius = SFDesignTokens.cornerPill
        glassView.layer.cornerCurve = .continuous
        glassView.layer.borderWidth = SFDesignTokens.usesNativeGlass ? 0 : 1 / UIScreen.main.scale
        glassView.layer.borderColor = SFDesignTokens.hairlineBorder.resolvedColor(with: traitCollection).cgColor
        glassView.contentView.backgroundColor = SFDesignTokens.usesNativeGlass ? .clear : SFDesignTokens.surfaceLight.withAlphaComponent(0.12)
        addSubview(glassView)

        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        glassView.contentView.addSubview(scroll)
        stack.alignment = .center
        stack.spacing = 4
        scroll.addSubview(stack)
        grip.image = UIImage(systemName: "line.3.horizontal", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold))
        grip.tintColor = .tertiaryLabel
        grip.contentMode = .center
        grip.isUserInteractionEnabled = true
        grip.accessibilityLabel = "拖动工具坞"
        grip.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(drag(_:))))
        glassView.contentView.addSubview(grip)
        buildItems()
        updateActiveHighlight()
    }

    private let grip = UIImageView()
    private var dragging = false

    func fit(
        in area: CGRect,
        avoidTopLeft: CGFloat = 0,
        avoidTopRight: CGFloat = 0,
        avoidBottomLeft: CGFloat = 0,
        avoidBottomRight: CGFloat = 0,
        topOffset: CGFloat = 0
    ) {
        guard !dragging else { return }
        let zone = area.insetBy(dx: 10, dy: 10)
        let vertical = edge == .left || edge == .right
        stack.axis = vertical ? .vertical : .horizontal
        grip.image = UIImage(systemName: vertical ? "ellipsis" : "line.3.horizontal")
        updateDividerOrientation(vertical: vertical)

        let extent = stack.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        let desiredW = extent.width + 52
        if vertical {
            let availH = max(120, zone.height - topOffset - (edge == .right ? avoidBottomRight : avoidBottomLeft))
            let h = min(availH, extent.height + 52)
            let centerY = zone.minY + topOffset + availH * 0.5
            frame = CGRect(x: edge == .left ? zone.minX : zone.maxX - 56, y: centerY - h * 0.5, width: 56, height: h)
        } else if edge == .top {
            let betweenStart = zone.minX + avoidTopLeft
            let betweenEnd = zone.maxX - avoidTopRight
            let betweenWidth = betweenEnd - betweenStart
            if betweenWidth >= desiredW {
                // Wide landscape: sit on the exact same horizontal row between left & right pills (matches Android screenshot).
                frame = CGRect(x: betweenStart + (betweenWidth - desiredW) * 0.5, y: zone.minY, width: desiredW, height: 50)
            } else {
                // Compact / portrait: drop cleanly below top pills.
                let w = min(zone.width, desiredW)
                frame = CGRect(x: zone.midX - w * 0.5, y: zone.minY + topOffset, width: w, height: 52)
            }
        } else {
            let minX = zone.minX + avoidBottomLeft
            let maxX = zone.maxX - avoidBottomRight
            let availW = max(160, maxX - minX)
            let w = min(availW, desiredW)
            let centerX = minX + availW * 0.5
            frame = CGRect(x: centerX - w * 0.5, y: zone.maxY - 52, width: w, height: 52)
        }
        let dockH = bounds.height
        glassView.frame = bounds
        let r = min(bounds.width, bounds.height) * 0.5
        layer.cornerRadius = r
        glassView.layer.cornerRadius = r
        grip.frame = vertical ? CGRect(x: 6, y: 6, width: 44, height: 34) : CGRect(x: 6, y: (dockH - 40) * 0.5, width: 32, height: 40)
        scroll.frame = vertical
            ? CGRect(x: 6, y: 42, width: 44, height: max(0, bounds.height - 48))
            : CGRect(x: 40, y: (dockH - 44) * 0.5, width: max(0, bounds.width - 46), height: 44)
        stack.frame = CGRect(origin: .zero, size: extent)
        scroll.contentSize = extent
        if let bubble = optionsBubble, let tool = optionsAnchorTool, let host = superview {
            positionOptionsBubble(bubble, for: tool, in: host)
        }
    }

    @objc private func drag(_ gesture: UIPanGestureRecognizer) {
        guard let host = superview else { return }
        let zone = host.safeAreaLayoutGuide.layoutFrame
        let p = gesture.location(in: host)
        switch gesture.state {
        case .began, .changed:
            dragging = true
            dismissOptionsBubble()
            let delta = gesture.translation(in: host)
            center = CGPoint(x: center.x + delta.x, y: center.y + delta.y)
            gesture.setTranslation(.zero, in: host)
        default:
            dragging = false
            let distances: [(SFDockEdge, CGFloat)] = [
                (.top, p.y - zone.minY), (.bottom, zone.maxY - p.y),
                (.left, p.x - zone.minX), (.right, zone.maxX - p.x)
            ]
            edge = distances.min { $0.1 < $1.1 }?.0 ?? .bottom
            UserDefaults.standard.set(edge.rawValue, forKey: "sf.dock.edge")
            scroll.contentOffset = .zero
            host.setNeedsLayout()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    public override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        glassView.layer.borderColor = SFDesignTokens.hairlineBorder.resolvedColor(with: traitCollection).cgColor
    }

    public func syncBrush(_ newBrush: SFBrushState) {
        brush = newBrush
        updateActiveHighlight()
    }

    public func setUndoRedoEnabled(canUndo: Bool, canRedo: Bool) {
        undoBtn?.isEnabled = canUndo
        undoBtn?.alpha = canUndo ? 1.0 : 0.35
        redoBtn?.isEnabled = canRedo
        redoBtn?.alpha = canRedo ? 1.0 : 0.35
    }

    private func buildItems() {
        // 1. Undo / Redo
        let uBtn = makeIconBtn(symbol: "arrow.uturn.backward", tint: .label, label: "撤销") { [weak self] in
            self?.onAction?(.undo)
        }
        let rBtn = makeIconBtn(symbol: "arrow.uturn.forward", tint: .label, label: "重做") { [weak self] in
            self?.onAction?(.redo)
        }
        self.undoBtn = uBtn
        self.redoBtn = rBtn
        stack.addArrangedSubview(uBtn)
        stack.addArrangedSubview(rBtn)
        stack.addArrangedSubview(makeDivider())

        // 2. Writing & ink tools
        let inkTools: [SFToolType] = [.pen, .pencil, .highlighter, .eraser, .laser]
        for tool in inkTools {
            let btn = makeIconBtn(symbol: tool.sfSymbolName, tint: .label, label: tool.displayName) { [weak self] in
                self?.selectTool(tool)
            }
            if tool == .pen {
                btn.menu = makeNibMenu()
            } else if tool == .pencil {
                btn.menu = makePencilGradeMenu()
            } else if tool == .eraser {
                btn.menu = makeEraserMenu()
            }
            if btn.menu != nil {
                let hint = UIImageView(image: UIImage(systemName: "chevron.down"))
                hint.tintColor = .secondaryLabel
                hint.frame = CGRect(x: 29, y: 29, width: 9, height: 7)
                btn.addSubview(hint)
                btn.accessibilityHint = "长按选择选项"
            }
            toolButtons[tool] = btn
            stack.addArrangedSubview(btn)
        }
        stack.addArrangedSubview(makeDivider())

        // Geometry button: tap to switch / re-tap for options; long-press menu still available
        let geoBtn = makeIconBtn(symbol: "square.on.circle", tint: .label, label: "几何图形") { [weak self] in
            guard let self = self else { return }
            let target: SFToolType = self.brush.tool.isGeometry ? self.brush.tool : .line
            self.selectTool(target)
        }
        geoBtn.menu = makeGeometryMenu()
        let geoHint = UIImageView(image: UIImage(systemName: "chevron.down"))
        geoHint.tintColor = .secondaryLabel
        geoHint.frame = CGRect(x: 29, y: 29, width: 9, height: 7)
        geoBtn.addSubview(geoHint)
        self.geoButton = geoBtn
        stack.addArrangedSubview(geoBtn)

        for tool in [SFToolType.lasso, .pointer, .hand] {
            let btn = makeIconBtn(symbol: tool.sfSymbolName, tint: .label, label: tool.displayName) { [weak self] in
                self?.selectTool(tool)
            }
            toolButtons[tool] = btn
            stack.addArrangedSubview(btn)
        }
        stack.addArrangedSubview(makeDivider())

        // 4. Text / Paper & Colors / Insert (+)
        let textBtn = makeIconBtn(symbol: SFToolType.text.sfSymbolName, tint: .label, label: "文本") { [weak self] in
            self?.selectTool(.text)
        }
        toolButtons[.text] = textBtn
        stack.addArrangedSubview(textBtn)

        stack.addArrangedSubview(makeIconBtn(symbol: "slider.horizontal.3", tint: .label, label: "纸张与常用色") { [weak self] in
            self?.onAction?(.paperSettings)
        })

        let insertBtn = UIButton(type: .system)
        insertBtn.setImage(UIImage(systemName: "plus", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .bold)), for: .normal)
        insertBtn.backgroundColor = SFDesignTokens.accentBlue.withAlphaComponent(0.14)
        insertBtn.tintColor = SFDesignTokens.accentBlue
        insertBtn.accessibilityLabel = "插入到画布"
        insertBtn.layer.cornerRadius = 22
        insertBtn.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            insertBtn.widthAnchor.constraint(equalToConstant: 44),
            insertBtn.heightAnchor.constraint(equalToConstant: 44)
        ])
        insertBtn.addAction(UIAction { [weak self] _ in
            self?.onAction?(.insert)
        }, for: .touchUpInside)
        stack.addArrangedSubview(insertBtn)
    }

    private func selectTool(_ tool: SFToolType) {
        let reTapped = (tool == brush.tool) || (tool.isGeometry && brush.tool.isGeometry)
        let hasOptions = [.pen, .pencil, .highlighter, .eraser].contains(tool) || tool.isGeometry
        if reTapped && hasOptions {
            toggleOptionsBubble(for: tool)
            return
        }
        dismissOptionsBubble()
        brush.tool = tool
        updateActiveHighlight()
        onSelectTool?(tool)
        onBrushChanged?(brush)
    }

    public func dismissOptionsBubble() {
        optionsBubble?.removeFromSuperview()
        optionsBubble = nil
        optionsAnchorTool = nil
    }

    private func toggleOptionsBubble(for tool: SFToolType) {
        guard let host = superview else { return }
        if optionsAnchorTool == tool, optionsBubble != nil {
            dismissOptionsBubble()
            return
        }
        dismissOptionsBubble()

        let bubble = ToolOptionsBubbleView(tool: tool, brush: brush)
        bubble.onBrushChanged = { [weak self] updated in
            guard let self = self else { return }
            self.brush = updated
            self.updateActiveHighlight()
            self.onSelectTool?(updated.tool)
            self.onBrushChanged?(updated)
        }
        bubble.onClose = { [weak self] in
            self?.dismissOptionsBubble()
        }
        host.addSubview(bubble)
        optionsBubble = bubble
        optionsAnchorTool = tool
        positionOptionsBubble(bubble, for: tool, in: host)
    }

    private func positionOptionsBubble(_ bubble: ToolOptionsBubbleView, for tool: SFToolType, in host: UIView) {
        let anchorView = tool.isGeometry ? geoButton : toolButtons[tool]
        let anchorFrame = anchorView.map { $0.convert($0.bounds, to: host) } ?? frame
        let fitted = bubble.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        let w = min(host.bounds.width - 24, max(236, fitted.width))
        let h = max(120, fitted.height)
        let safe = host.safeAreaLayoutGuide.layoutFrame
        var x: CGFloat
        var y: CGFloat
        switch edge {
        case .bottom:
            x = anchorFrame.midX - w * 0.5
            y = frame.minY - h - 10
        case .top:
            x = anchorFrame.midX - w * 0.5
            y = frame.maxY + 10
        case .left:
            x = frame.maxX + 10
            y = anchorFrame.midY - h * 0.5
        case .right:
            x = frame.minX - w - 10
            y = anchorFrame.midY - h * 0.5
        }
        x = max(safe.minX + 12, min(safe.maxX - w - 12, x))
        y = max(safe.minY + 12, min(safe.maxY - h - 12, y))
        bubble.frame = CGRect(x: x, y: y, width: w, height: h)
    }

    private func updateActiveHighlight() {
        toolButtons[.pen]?.menu = makeNibMenu()
        toolButtons[.pencil]?.menu = makePencilGradeMenu()
        toolButtons[.eraser]?.menu = makeEraserMenu()
        geoButton?.menu = makeGeometryMenu()
        for (tool, btn) in toolButtons {
            let active = (tool == brush.tool)
            btn.backgroundColor = active ? SFDesignTokens.accentSoft : .clear
            btn.tintColor = active ? SFDesignTokens.accentBlue : .label.withAlphaComponent(0.84)
            btn.layer.borderWidth = 0
        }

        if let geoBtn = geoButton {
            let geoActive = brush.tool.isGeometry
            let symbol = geoActive ? brush.tool.sfSymbolName : "square.on.circle"
            geoBtn.setImage(UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .medium)), for: .normal)
            geoBtn.backgroundColor = geoActive ? SFDesignTokens.accentSoft : .clear
            geoBtn.tintColor = geoActive ? SFDesignTokens.accentBlue : .label.withAlphaComponent(0.84)
            geoBtn.layer.borderWidth = 0
        }
    }

    private func updateDividerOrientation(vertical: Bool) {
        for v in dividers {
            v.constraints.forEach { $0.isActive = false }
            if vertical {
                v.widthAnchor.constraint(equalToConstant: 20).isActive = true
                v.heightAnchor.constraint(equalToConstant: 1).isActive = true
            } else {
                v.widthAnchor.constraint(equalToConstant: 1).isActive = true
                v.heightAnchor.constraint(equalToConstant: 20).isActive = true
            }
        }
    }

    private func makeNibMenu() -> UIMenu {
        UIMenu(title: "钢笔笔尖", children: SFPenNibStyle.allCases.map { nib in
            UIAction(title: nib.displayName, state: brush.nibStyle == nib ? .on : .off) { [weak self] _ in
                guard let self = self else { return }
                self.brush.tool = .pen
                self.brush.nibStyle = nib
                self.selectTool(self.brush.tool)
            }
        })
    }

    private func makePencilGradeMenu() -> UIMenu {
        UIMenu(title: "铅笔硬度", children: SFPencilGrade.allCases.map { g in
            UIAction(title: g.displayName, state: brush.pencilGrade == g.rawValue ? .on : .off) { [weak self] _ in
                guard let self = self else { return }
                self.brush.tool = .pencil
                self.brush.pencilGrade = g.rawValue
                self.selectTool(self.brush.tool)
            }
        })
    }

    private func makeEraserMenu() -> UIMenu {
        UIMenu(title: "橡皮模式", children: SFEraserMode.allCases.map { m in
            UIAction(title: m.displayName, state: brush.eraserMode == m.rawValue ? .on : .off) { [weak self] _ in
                guard let self = self else { return }
                self.brush.tool = .eraser
                self.brush.eraserMode = m.rawValue
                self.selectTool(self.brush.tool)
            }
        })
    }

    private func makeGeometryMenu() -> UIMenu {
        let shapes: [SFToolType] = [.line, .arrow, .rect, .oval, .triangle, .axes]
        var items = shapes.map { s in
            UIAction(title: s.displayName, image: UIImage(systemName: s.sfSymbolName), state: brush.tool == s ? .on : .off) { [weak self] _ in
                self?.selectTool(s)
            }
        }
        items.append(UIAction(title: "切换虚线", state: brush.dashed ? .on : .off) { [weak self] _ in
            guard let self = self else { return }
            self.brush.dashed.toggle()
            self.updateActiveHighlight()
            self.onBrushChanged?(self.brush)
        })
        items.append(UIAction(title: "切换双箭头", state: brush.doubleArrow ? .on : .off) { [weak self] _ in
            guard let self = self else { return }
            self.brush.doubleArrow.toggle()
            self.updateActiveHighlight()
            self.onBrushChanged?(self.brush)
        })
        items.append(UIAction(title: "填充图形", state: brush.filled ? .on : .off) { [weak self] _ in
            guard let self else { return }
            self.brush.filled.toggle()
            self.updateActiveHighlight()
            self.onBrushChanged?(self.brush)
        })
        return UIMenu(title: "几何图形", children: items)
    }

    private func makeDivider() -> UIView {
        let v = UIView()
        v.backgroundColor = UIColor.separator.withAlphaComponent(0.6)
        v.translatesAutoresizingMaskIntoConstraints = false
        v.widthAnchor.constraint(equalToConstant: 1).isActive = true
        v.heightAnchor.constraint(equalToConstant: 20).isActive = true
        dividers.append(v)
        return v
    }

    private func makeIconBtn(symbol: String, tint: UIColor, label: String, action: @escaping () -> Void) -> UIButton {
        let b = UIButton(type: .system)
        b.setImage(UIImage(systemName: symbol), for: .normal)
        b.setPreferredSymbolConfiguration(SFDesignTokens.actionSymbolConfiguration, forImageIn: .normal)
        b.tintColor = tint.withAlphaComponent(0.86)
        b.accessibilityLabel = label
        b.layer.cornerRadius = 17
        b.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            b.widthAnchor.constraint(equalToConstant: 44),
            b.heightAnchor.constraint(equalToConstant: 44)
        ])
        b.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return b
    }
}

/// Pure UIKit popover bubble shown when re-tapping an active dock tool (aligned with Android `ToolSettingsSheet`).
final class ToolOptionsBubbleView: UIView {
    var onBrushChanged: ((SFBrushState) -> Void)?
    var onClose: (() -> Void)?

    private var brush: SFBrushState
    private let tool: SFToolType
    private let widthLabel = UILabel()
    private let alphaLabel = UILabel()
    private var chipButtons: [UIButton] = []

    init(tool: SFToolType, brush: SFBrushState) {
        self.tool = tool
        self.brush = brush
        super.init(frame: .zero)

        backgroundColor = SFDesignTokens.surfaceElevated
        layer.cornerRadius = SFDesignTokens.cornerPanel
        layer.cornerCurve = .continuous
        layer.borderWidth = 0.6
        layer.borderColor = SFDesignTokens.hairlineBorder.cgColor
        SFDesignTokens.applyFloatingShadow(to: self, opacity: 0.14, radius: 22, offsetY: 8)

        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        let title = UILabel()
        title.text = tool.isGeometry ? "几何图形选项" : "\(tool.displayName)设置"
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        let close = UIButton(type: .system)
        close.setImage(UIImage(systemName: "xmark.circle.fill"), for: .normal)
        close.tintColor = .secondaryLabel
        close.addAction(UIAction { [weak self] _ in self?.onClose?() }, for: .touchUpInside)
        let header = UIStackView(arrangedSubviews: [title, UIView(), close])
        header.alignment = .center
        stack.addArrangedSubview(header)

        // Tool-specific mode selector
        if tool == .pen {
            let seg = UISegmentedControl(items: SFPenNibStyle.allCases.map(\.displayName))
            seg.selectedSegmentIndex = Int(brush.nibStyle.rawValue)
            seg.addAction(UIAction { [weak self] _ in
                guard let self = self, let nib = SFPenNibStyle(rawValue: UInt8(seg.selectedSegmentIndex)) else { return }
                self.brush.nibStyle = nib
                self.onBrushChanged?(self.brush)
            }, for: .valueChanged)
            stack.addArrangedSubview(seg)
        } else if tool == .pencil {
            let seg = UISegmentedControl(items: SFPencilGrade.allCases.map(\.displayName))
            seg.selectedSegmentIndex = Int(brush.pencilGrade)
            seg.addAction(UIAction { [weak self] _ in
                guard let self = self else { return }
                self.brush.pencilGrade = UInt8(seg.selectedSegmentIndex)
                self.onBrushChanged?(self.brush)
            }, for: .valueChanged)
            stack.addArrangedSubview(seg)
        } else if tool == .eraser {
            let seg = UISegmentedControl(items: SFEraserMode.allCases.map(\.displayName))
            seg.selectedSegmentIndex = Int(brush.eraserMode)
            seg.addAction(UIAction { [weak self] _ in
                guard let self = self else { return }
                self.brush.eraserMode = UInt8(seg.selectedSegmentIndex)
                self.onBrushChanged?(self.brush)
            }, for: .valueChanged)
            stack.addArrangedSubview(seg)
        } else if tool.isGeometry {
            let shapes: [SFToolType] = [.line, .arrow, .rect, .oval, .triangle, .axes]
            let row = UIStackView()
            row.spacing = 4
            row.distribution = .fillEqually
            for shape in shapes {
                let b = UIButton(type: .system)
                b.setImage(UIImage(systemName: shape.sfSymbolName), for: .normal)
                b.accessibilityLabel = shape.displayName
                b.layer.cornerRadius = 8
                b.heightAnchor.constraint(equalToConstant: 34).isActive = true
                b.tag = Int(shape.rawValue)
                b.addAction(UIAction { [weak self] _ in
                    guard let self = self else { return }
                    self.brush.tool = shape
                    self.refreshShapeButtons()
                    self.onBrushChanged?(self.brush)
                }, for: .touchUpInside)
                chipButtons.append(b)
                row.addArrangedSubview(b)
            }
            refreshShapeButtons()
            stack.addArrangedSubview(row)

            let toggles = UIStackView(arrangedSubviews: [
                makeToggleChip("虚线", active: brush.dashed) { [weak self] btn in
                    guard let self = self else { return }
                    self.brush.dashed.toggle()
                    self.styleToggleChip(btn, active: self.brush.dashed)
                    self.onBrushChanged?(self.brush)
                },
                makeToggleChip("双箭头", active: brush.doubleArrow) { [weak self] btn in
                    guard let self = self else { return }
                    self.brush.doubleArrow.toggle()
                    self.styleToggleChip(btn, active: self.brush.doubleArrow)
                    self.onBrushChanged?(self.brush)
                },
                makeToggleChip("填充", active: brush.filled) { [weak self] btn in
                    guard let self = self else { return }
                    self.brush.filled.toggle()
                    self.styleToggleChip(btn, active: self.brush.filled)
                    self.onBrushChanged?(self.brush)
                }
            ])
            toggles.spacing = 6
            toggles.distribution = .fillEqually
            stack.addArrangedSubview(toggles)
        }

        // Width slider
        widthLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        widthLabel.textColor = .secondaryLabel
        let widthSlider = UISlider()
        if tool == .eraser {
            widthSlider.minimumValue = 6; widthSlider.maximumValue = 48
        } else if tool == .highlighter {
            widthSlider.minimumValue = 8; widthSlider.maximumValue = 36
        } else {
            widthSlider.minimumValue = 1; widthSlider.maximumValue = 20
        }
        widthSlider.value = max(widthSlider.minimumValue, min(widthSlider.maximumValue, brush.width))
        widthLabel.text = String(format: "粗细：%.1f", widthSlider.value)
        widthSlider.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            self.brush.width = widthSlider.value
            self.widthLabel.text = String(format: "粗细：%.1f", widthSlider.value)
            self.onBrushChanged?(self.brush)
        }, for: .valueChanged)
        stack.addArrangedSubview(widthLabel)
        stack.addArrangedSubview(widthSlider)

        // Opacity slider for ink tools
        if tool != .eraser {
            alphaLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
            alphaLabel.textColor = .secondaryLabel
            let alphaSlider = UISlider()
            alphaSlider.minimumValue = 0.15
            alphaSlider.maximumValue = 1.0
            alphaSlider.value = max(0.15, min(1.0, brush.alpha))
            alphaLabel.text = "不透明度：\(Int((alphaSlider.value * 100).rounded()))%"
            alphaSlider.addAction(UIAction { [weak self] _ in
                guard let self = self else { return }
                self.brush.alpha = alphaSlider.value
                self.alphaLabel.text = "不透明度：\(Int((alphaSlider.value * 100).rounded()))%"
                self.onBrushChanged?(self.brush)
            }, for: .valueChanged)
            stack.addArrangedSubview(alphaLabel)
            stack.addArrangedSubview(alphaSlider)
        }

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    private func refreshShapeButtons() {
        for b in chipButtons {
            let active = UInt8(b.tag) == brush.tool.rawValue
            b.backgroundColor = active ? SFDesignTokens.accentBlue.withAlphaComponent(0.18) : .tertiarySystemGroupedBackground
            b.tintColor = active ? SFDesignTokens.accentBlue : .label
        }
    }

    private func makeToggleChip(_ title: String, active: Bool, onTap: @escaping (UIButton) -> Void) -> UIButton {
        let b = UIButton(type: .system)
        b.setTitle(title, for: .normal)
        b.titleLabel?.font = .systemFont(ofSize: 12, weight: .medium)
        b.layer.cornerRadius = 8
        b.heightAnchor.constraint(equalToConstant: 32).isActive = true
        styleToggleChip(b, active: active)
        b.addAction(UIAction { _ in onTap(b) }, for: .touchUpInside)
        return b
    }

    private func styleToggleChip(_ b: UIButton, active: Bool) {
        b.backgroundColor = active ? SFDesignTokens.accentBlue.withAlphaComponent(0.18) : .tertiarySystemGroupedBackground
        b.setTitleColor(active ? SFDesignTokens.accentBlue : .label, for: .normal)
    }
}
