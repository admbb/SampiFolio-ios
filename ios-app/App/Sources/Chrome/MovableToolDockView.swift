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
    private var colorButtons: [UInt32: UIButton] = [:]
    private var undoBtn: UIButton?
    private var redoBtn: UIButton?
    private var dividers: [UIView] = []
    private var geoButton: UIButton?
    private let scroll = UIScrollView()
    private let glassView = UIVisualEffectView(effect: SFDesignTokens.floatingControlEffect(interactive: true))
    private weak var optionsBubble: ToolOptionsBubbleView?
    private weak var optionsController: UIViewController?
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
        if !SFDesignTokens.usesNativeGlass {
            SFDesignTokens.applyFloatingShadow(to: self, opacity: 0.08, radius: 14, offsetY: 4)
        }

        SFDesignTokens.configureGlassShape(glassView, shape: .capsule)
        glassView.layer.borderWidth = SFDesignTokens.usesNativeGlass ? 0 : 1 / UIScreen.main.scale
        glassView.layer.borderColor = SFDesignTokens.hairlineBorder.resolvedColor(with: traitCollection).cgColor
        glassView.contentView.backgroundColor = .clear
        addSubview(glassView)

        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        glassView.contentView.addSubview(scroll)
        stack.alignment = .center
        stack.spacing = 2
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
    private var verticalDividers = false

    func fit(
        in area: CGRect,
        avoidTopLeft: CGFloat = 0,
        avoidTopRight: CGFloat = 0,
        avoidBottomLeft: CGFloat = 0,
        avoidBottomRight: CGFloat = 0,
        topOffset: CGFloat = 0,
        rightClearance: CGFloat = 0,
        rightPanelOpen: Bool = false
    ) {
        guard !dragging else { return }
        let zone = area.insetBy(dx: 10, dy: 10)
        // A temporary fallback must not overwrite the user's preferred edge.
        let fallback = (edge == .right && rightPanelOpen) ||
            ((edge == .right || edge == .left) &&
             zone.height - topOffset - (edge == .right ? avoidBottomRight : avoidBottomLeft) < 142) ||
            (edge == .bottom && zone.height < avoidBottomLeft + topOffset + 60)
        let placement: SFDockEdge = fallback ? .top : edge
        let vertical = placement == .left || placement == .right
        let newAxis: NSLayoutConstraint.Axis = vertical ? .vertical : .horizontal
        if stack.axis != newAxis {
            scroll.contentOffset = .zero
            stack.axis = newAxis
        }
        grip.image = UIImage(systemName: vertical ? "ellipsis" : "line.3.horizontal")
        updateDividerOrientation(vertical: vertical)

        let extent = stack.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        let desiredW = extent.width + 52
        if vertical {
            let availH = zone.height - topOffset - (placement == .right ? avoidBottomRight : avoidBottomLeft)
            let h = min(availH, extent.height + 52)
            let centerY = zone.minY + topOffset + availH * 0.5
            frame = CGRect(x: placement == .left ? zone.minX : zone.maxX - 56 - rightClearance, y: centerY - h * 0.5, width: 56, height: h)
        } else {
            // Prefer the canvas center, shifting only as far as the corner controls require.
            let top = placement == .top
            let start = zone.minX + (top ? avoidTopLeft : avoidBottomLeft)
            let end = zone.maxX - (top ? avoidTopRight : avoidBottomRight)
            let secondRow = end - start < 236
            let left = secondRow ? zone.minX : start
            let right = secondRow ? zone.maxX : end
            let width = max(0, min(desiredW, right - left))
            let x = max(left, min(zone.midX - width / 2, right - width))
            let bottomInset = max(avoidBottomLeft, 66)
            let y = top ? zone.minY + (secondRow ? topOffset : 0)
                        : zone.maxY - 50 - (secondRow ? bottomInset : 0)
            frame = CGRect(x: x, y: max(zone.minY, y), width: width, height: 50)
        }
        let dockH = bounds.height
        glassView.frame = bounds
        let r = min(bounds.width, bounds.height) * 0.5
        layer.cornerRadius = r
        if !SFDesignTokens.usesNativeGlass {
            SFDesignTokens.configureGlassShape(glassView, shape: .capsule)
        }
        grip.frame = vertical ? CGRect(x: 6, y: 6, width: 44, height: 34) : CGRect(x: 6, y: (dockH - 40) * 0.5, width: 32, height: 40)
        scroll.frame = vertical
            ? CGRect(x: 6, y: 42, width: 44, height: max(0, bounds.height - 48))
            : CGRect(x: 40, y: (dockH - 44) * 0.5, width: max(0, bounds.width - 46), height: 44)
        stack.frame = CGRect(origin: .zero, size: extent)
        scroll.contentSize = extent
        if !scroll.isDragging && !scroll.isDecelerating {
            scroll.contentOffset = CGPoint(
                x: min(max(0, scroll.contentOffset.x), max(0, extent.width - scroll.bounds.width)),
                y: min(max(0, scroll.contentOffset.y), max(0, extent.height - scroll.bounds.height))
            )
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
        let inkTools: [SFToolType] = [.pen, .pencil, .highlighter, .eraser, .lasso]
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
                btn.accessibilityHint = "长按选择选项"
            }
            toolButtons[tool] = btn
            stack.addArrangedSubview(btn)
        }
        stack.addArrangedSubview(makeDivider())

        for (name, argb) in [("黑色", UInt32(0xFF0F172A)), ("蓝色", UInt32(0xFF1D4ED8)), ("红色", UInt32(0xFFDC2626))] {
            let button = UIButton(type: .system)
            button.accessibilityLabel = "画笔颜色，\(name)"
            button.widthAnchor.constraint(equalToConstant: 44).isActive = true
            button.heightAnchor.constraint(equalToConstant: 44).isActive = true
            let rgb = SFColorUtil.rgbaTuple(argb: argb)
            let ring = UIView()
            ring.tag = 2028
            ring.layer.cornerRadius = 15
            ring.isUserInteractionEnabled = false
            ring.translatesAutoresizingMaskIntoConstraints = false
            button.addSubview(ring)
            let dot = UIView()
            dot.backgroundColor = UIColor(red: CGFloat(rgb.0), green: CGFloat(rgb.1), blue: CGFloat(rgb.2), alpha: 1)
            dot.layer.cornerRadius = 9
            dot.isUserInteractionEnabled = false
            dot.translatesAutoresizingMaskIntoConstraints = false
            button.addSubview(dot)
            NSLayoutConstraint.activate([
                ring.centerXAnchor.constraint(equalTo: button.centerXAnchor),
                ring.centerYAnchor.constraint(equalTo: button.centerYAnchor),
                ring.widthAnchor.constraint(equalToConstant: 30),
                ring.heightAnchor.constraint(equalToConstant: 30),
                dot.centerXAnchor.constraint(equalTo: button.centerXAnchor),
                dot.centerYAnchor.constraint(equalTo: button.centerYAnchor),
                dot.widthAnchor.constraint(equalToConstant: 18),
                dot.heightAnchor.constraint(equalToConstant: 18)
            ])
            button.addAction(UIAction { [weak self] _ in
                guard let self = self else { return }
                self.brush.colorARGB = argb
                self.updateActiveHighlight()
                self.onBrushChanged?(self.brush)
            }, for: .touchUpInside)
            colorButtons[argb] = button
            stack.addArrangedSubview(button)
        }

        let more = UIButton(type: .system)
        more.setImage(UIImage(systemName: "ellipsis"), for: .normal)
        more.tintColor = .label
        more.accessibilityLabel = "更多书写工具"
        more.widthAnchor.constraint(equalToConstant: 44).isActive = true
        more.heightAnchor.constraint(equalToConstant: 44).isActive = true
        more.showsMenuAsPrimaryAction = true
        more.menu = UIMenu(children: [SFToolType.laser, .line, .pointer, .hand, .text].map { tool in
            UIAction(title: tool.isGeometry ? "几何图形" : tool.displayName, image: UIImage(systemName: tool.sfSymbolName)) { [weak self] _ in
                self?.selectTool(tool)
            }
        } + [UIAction(title: "纸张与常用色", image: UIImage(systemName: "slider.horizontal.3")) { [weak self] _ in
            self?.onAction?(.paperSettings)
        }])
        geoButton = more
        stack.addArrangedSubview(more)

        let insertBtn = UIButton(type: .system)
        insertBtn.setImage(UIImage(systemName: "plus", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .bold)), for: .normal)
        insertBtn.backgroundColor = SFDesignTokens.accent.withAlphaComponent(0.14)
        insertBtn.tintColor = SFDesignTokens.accent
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
        optionsController?.dismiss(animated: true)
        optionsController = nil
        optionsBubble = nil
        optionsAnchorTool = nil
    }

    private func toggleOptionsBubble(for tool: SFToolType) {
        var responder: UIResponder? = self
        while responder != nil && !(responder is UIViewController) { responder = responder?.next }
        guard let presenter = responder as? UIViewController,
              let anchor = tool.isGeometry ? geoButton : toolButtons[tool] else { return }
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
        let controller = UIViewController()
        controller.modalPresentationStyle = .popover
        controller.view.backgroundColor = .clear
        bubble.translatesAutoresizingMaskIntoConstraints = false
        controller.view.addSubview(bubble)
        NSLayoutConstraint.activate([
            bubble.topAnchor.constraint(equalTo: controller.view.topAnchor),
            bubble.bottomAnchor.constraint(equalTo: controller.view.bottomAnchor),
            bubble.leadingAnchor.constraint(equalTo: controller.view.leadingAnchor),
            bubble.trailingAnchor.constraint(equalTo: controller.view.trailingAnchor)
        ])
        let width: CGFloat = 320
        let fitting = bubble.systemLayoutSizeFitting(CGSize(width: width, height: UIView.layoutFittingCompressedSize.height), withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
        controller.preferredContentSize = CGSize(width: width, height: max(180, fitting.height))
        controller.popoverPresentationController?.sourceView = anchor
        controller.popoverPresentationController?.sourceRect = anchor.bounds
        controller.popoverPresentationController?.permittedArrowDirections = [.up, .down, .left, .right]
        optionsBubble = bubble
        optionsController = controller
        optionsAnchorTool = tool
        presenter.present(controller, animated: true)
    }

    private func updateActiveHighlight() {
        toolButtons[.pen]?.menu = makeNibMenu()
        toolButtons[.pencil]?.menu = makePencilGradeMenu()
        toolButtons[.eraser]?.menu = makeEraserMenu()
        for (tool, btn) in toolButtons {
            let active = (tool == brush.tool)
            btn.viewWithTag(2027)?.backgroundColor = active ? SFDesignTokens.accentSoft : .clear
            btn.tintColor = active ? SFDesignTokens.accent : .label.withAlphaComponent(0.84)
            btn.accessibilityTraits = active ? [.button, .selected] : .button
            btn.layer.borderWidth = 0
        }
        for (color, button) in colorButtons {
            button.viewWithTag(2028)?.layer.borderWidth = color == brush.colorARGB ? 1.5 : 0
            button.viewWithTag(2028)?.layer.borderColor = SFDesignTokens.accent.resolvedColor(with: traitCollection).cgColor
            button.accessibilityTraits = color == brush.colorARGB ? [.button, .selected] : .button
        }

        if let geoBtn = geoButton {
            let geoActive = brush.tool.isGeometry
            geoBtn.backgroundColor = geoActive ? SFDesignTokens.accentSoft : .clear
            geoBtn.tintColor = geoActive ? SFDesignTokens.accent : .label.withAlphaComponent(0.84)
            geoBtn.accessibilityTraits = geoActive ? [.button, .selected] : .button
            geoBtn.layer.borderWidth = 0
        }
    }

    private func updateDividerOrientation(vertical: Bool) {
        guard vertical != verticalDividers else { return }
        verticalDividers = vertical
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
        let selection = UIView()
        selection.tag = 2027
        selection.layer.cornerRadius = 19
        selection.isUserInteractionEnabled = false
        selection.translatesAutoresizingMaskIntoConstraints = false
        b.insertSubview(selection, at: 0)
        NSLayoutConstraint.activate([
            selection.centerXAnchor.constraint(equalTo: b.centerXAnchor),
            selection.centerYAnchor.constraint(equalTo: b.centerYAnchor),
            selection.widthAnchor.constraint(equalToConstant: 38),
            selection.heightAnchor.constraint(equalToConstant: 38)
        ])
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

        backgroundColor = .clear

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
            b.backgroundColor = active ? SFDesignTokens.accent.withAlphaComponent(0.18) : .tertiarySystemGroupedBackground
            b.tintColor = active ? SFDesignTokens.accent : .label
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
        b.backgroundColor = active ? SFDesignTokens.accent.withAlphaComponent(0.18) : .tertiarySystemGroupedBackground
        b.setTitleColor(active ? SFDesignTokens.accent : .label, for: .normal)
    }
}
