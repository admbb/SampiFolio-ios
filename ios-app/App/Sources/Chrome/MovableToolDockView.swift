import UIKit
import SFModel
import SFUIKitDesign

public enum SFDockEdge: Int {
    case bottom, top, left, right
}

/// Draggable pure-UIKit floating tool dock hosting all 15 SampiFolio tools,
/// color palette, width/opacity/nib/pencil/eraser/geometry options, and feature launchers.
public final class MovableToolDockView: UIView {
    public let stack = UIStackView()
    public private(set) var edge: SFDockEdge = .bottom

    public var onSelectTool: ((SFToolType) -> Void)?
    public var onBrushChanged: ((SFBrushState) -> Void)?
    public var onAction: ((DockAction) -> Void)?

    public enum DockAction {
        case undo, redo, notebook, pages, formula, calculator, geogebra, ocr, ai, collab, quickWheel
    }

    private var brush = SFBrushState()
    private var toolButtons: [SFToolType: UIButton] = [:]
    private var geoButton: UIButton?
    private var colorButtons: [UInt32: UIButton] = [:]
    private let scroll = UIScrollView()

    public override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = true
        backgroundColor = SFDesignTokens.surfaceLight
        layer.cornerRadius = 22
        layer.cornerCurve = .continuous
        layer.borderWidth = 0.5
        layer.borderColor = UIColor.black.withAlphaComponent(0.1).cgColor
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.14
        layer.shadowRadius = 16
        layer.shadowOffset = CGSize(width: 0, height: 6)

        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        addSubview(scroll)
        stack.alignment = .center
        stack.spacing = 4
        scroll.addSubview(stack)
        grip.image = UIImage(systemName: "arrow.up.and.down.and.arrow.left.and.right")
        grip.contentMode = .center
        grip.isUserInteractionEnabled = true
        grip.accessibilityLabel = "拖动工具坞"
        grip.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(drag(_:))))
        addSubview(grip)
        buildItems()
        updateActiveHighlight()
    }

    private let grip = UIImageView()
    private var dragging = false

    func fit(in area: CGRect) {
        guard !dragging else { return }
        let zone = area.insetBy(dx: 8, dy: 8)
        let vertical = edge == .left || edge == .right
        stack.axis = vertical ? .vertical : .horizontal
        let extent = stack.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        if vertical {
            let h = min(zone.height, extent.height + 52)
            frame = CGRect(x: edge == .left ? zone.minX : zone.maxX - 56, y: zone.midY - h / 2, width: 56, height: h)
        } else {
            let w = min(zone.width, extent.width + 52)
            frame = CGRect(x: zone.midX - w / 2, y: edge == .top ? zone.minY : zone.maxY - 56, width: w, height: 56)
        }
        grip.frame = CGRect(x: 6, y: 6, width: 44, height: 44)
        scroll.frame = vertical
            ? CGRect(x: 6, y: 48, width: 44, height: max(0, bounds.height - 56))
            : CGRect(x: 48, y: 6, width: max(0, bounds.width - 56), height: 44)
        stack.frame = CGRect(origin: .zero, size: extent)
        scroll.contentSize = extent
    }

    @objc private func drag(_ gesture: UIPanGestureRecognizer) {
        guard let host = superview else { return }
        let zone = host.safeAreaLayoutGuide.layoutFrame
        let p = gesture.location(in: host)
        switch gesture.state {
        case .began, .changed:
            dragging = true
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
            scroll.contentOffset = .zero
            fit(in: zone)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    public func syncBrush(_ newBrush: SFBrushState) {
        brush = newBrush
        updateActiveHighlight()
    }

    private func buildItems() {
        // Core writing & utility tools directly visible
        let primaryTools: [SFToolType] = [
            .pen, .pencil, .highlighter, .laser, .eraser, .lasso, .text, .pointer, .hand
        ]
        for tool in primaryTools {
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
                hint.frame = CGRect(x: 31, y: 31, width: 10, height: 8)
                btn.addSubview(hint)
                btn.accessibilityHint = "长按选择选项"
            }
            toolButtons[tool] = btn
            stack.addArrangedSubview(btn)
        }

        // Geometry dropdown button covering all 6 shapes + dashed / doubleArrow
        let geoBtn = makeIconBtn(symbol: "square.on.circle", tint: .label, label: "几何图形") { [weak self] in
            self?.selectTool(.line)
        }
        geoBtn.showsMenuAsPrimaryAction = true
        geoBtn.menu = makeGeometryMenu()
        self.geoButton = geoBtn
        stack.addArrangedSubview(geoBtn)

        // Brush style menu (width / opacity / color)
        let styleBtn = makeIconBtn(symbol: "slider.horizontal.3", tint: .label, label: "笔锋") {}
        styleBtn.showsMenuAsPrimaryAction = true
        styleBtn.menu = makeWidthMenu()
        stack.addArrangedSubview(styleBtn)

        stack.addArrangedSubview(makeDivider())

        // Ink color palette swatches
        for argb in SFDesignTokens.inkPalette {
            let swatch = UIButton(type: .system)
            swatch.backgroundColor = UIColor(
                red: CGFloat((argb >> 16) & 0xFF) / 255.0,
                green: CGFloat((argb >> 8) & 0xFF) / 255.0,
                blue: CGFloat(argb & 0xFF) / 255.0,
                alpha: 1.0
            )
            swatch.layer.cornerRadius = 22
            swatch.layer.borderWidth = 1
            swatch.layer.borderColor = UIColor.black.withAlphaComponent(0.18).cgColor
            swatch.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                swatch.widthAnchor.constraint(equalToConstant: 44),
                swatch.heightAnchor.constraint(equalToConstant: 44)
            ])
            swatch.addAction(UIAction { [weak self] _ in
                guard let self = self else { return }
                self.brush.colorARGB = argb
                self.updateActiveHighlight()
                self.onBrushChanged?(self.brush)
            }, for: .touchUpInside)
            colorButtons[argb] = swatch
            stack.addArrangedSubview(swatch)
        }

        stack.addArrangedSubview(makeDivider())

        let actions: [(String, UIColor, DockAction)] = [
            ("arrow.uturn.backward", .label, .undo),
            ("arrow.uturn.forward", .label, .redo),
            ("book.closed", SFDesignTokens.accentBlue, .notebook),
            ("doc.on.doc", SFDesignTokens.accentBlue, .pages),
            ("sum", SFDesignTokens.accentBlue, .formula),
            ("function", SFDesignTokens.accentBlue, .calculator),
            ("globe", .systemPurple, .geogebra),
            ("text.viewfinder", .systemIndigo, .ocr),
            ("sparkles", .systemOrange, .ai),
            ("person.2", .systemTeal, .collab),
            ("circle.grid.2x2", .label, .quickWheel)
        ]
        for (sym, tint, act) in actions {
            stack.addArrangedSubview(makeIconBtn(symbol: sym, tint: tint, label: sym) { [weak self] in
                self?.onAction?(act)
            })
        }
    }

    private func selectTool(_ tool: SFToolType) {
        brush.tool = tool
        updateActiveHighlight()
        onSelectTool?(tool)
        onBrushChanged?(brush)
    }

    private func updateActiveHighlight() {
        toolButtons[.pen]?.menu = makeNibMenu()
        toolButtons[.pencil]?.menu = makePencilGradeMenu()
        toolButtons[.eraser]?.menu = makeEraserMenu()
        geoButton?.menu = makeGeometryMenu()
        for (tool, btn) in toolButtons {
            let active = (tool == brush.tool)
            btn.backgroundColor = active ? SFDesignTokens.accentBlue.withAlphaComponent(0.16) : .clear
            btn.tintColor = active ? SFDesignTokens.accentBlue : .label
            btn.layer.borderWidth = active ? 1.5 : 0
            btn.layer.borderColor = active ? SFDesignTokens.accentBlue.withAlphaComponent(0.6).cgColor : nil
        }

        if let geoBtn = geoButton {
            let geoActive = brush.tool.isGeometry
            let symbol = geoActive ? brush.tool.sfSymbolName : "square.on.circle"
            geoBtn.setImage(UIImage(systemName: symbol), for: .normal)
            geoBtn.backgroundColor = geoActive ? SFDesignTokens.accentBlue.withAlphaComponent(0.16) : .clear
            geoBtn.tintColor = geoActive ? SFDesignTokens.accentBlue : .label
            geoBtn.layer.borderWidth = geoActive ? 1.5 : 0
            geoBtn.layer.borderColor = geoActive ? SFDesignTokens.accentBlue.withAlphaComponent(0.6).cgColor : nil
        }

        for (argb, swatch) in colorButtons {
            let selected = (argb == brush.colorARGB)
            swatch.layer.borderWidth = selected ? 2.5 : 1.0
            swatch.layer.borderColor = selected
                ? SFDesignTokens.accentBlue.cgColor
                : UIColor.black.withAlphaComponent(0.18).cgColor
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

    private func makeWidthMenu() -> UIMenu {
        let widths: [(String, Float)] = [("极细 1.8", 1.8), ("细 2.6", 2.6), ("标准 3.2", 3.2), ("粗 5.0", 5.0), ("加粗 8.0", 8.0), ("荧光 14.0", 14.0)]
        return UIMenu(title: "笔宽", children: widths.map { label, w in
            UIAction(title: label) { [weak self] _ in
                guard let self = self else { return }
                self.brush.width = w
                self.onBrushChanged?(self.brush)
            }
        })
    }

    private func makeDivider() -> UIView {
        let v = UIView()
        v.backgroundColor = UIColor.separator.withAlphaComponent(0.6)
        v.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            v.widthAnchor.constraint(equalToConstant: 1),
            v.heightAnchor.constraint(equalToConstant: 20)
        ])
        return v
    }

    private func makeIconBtn(symbol: String, tint: UIColor, label: String, action: @escaping () -> Void) -> UIButton {
        let b = UIButton(type: .system)
        b.setImage(UIImage(systemName: symbol), for: .normal)
        b.tintColor = tint
        b.accessibilityLabel = label
        b.layer.cornerRadius = 10
        b.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            b.widthAnchor.constraint(equalToConstant: 44),
            b.heightAnchor.constraint(equalToConstant: 44)
        ])
        b.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return b
    }
}
