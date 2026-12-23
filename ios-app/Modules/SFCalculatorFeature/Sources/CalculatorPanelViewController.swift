import UIKit
import SFModel
import SFMath
import SFUIKitDesign

/// Lightweight pure UIKit 2D function graph plotter rendered via Core Graphics.
public final class GraphViewportView: UIView {
    public var expressions: [String] = ["x^3 - 3*x"] {
        didSet { setNeedsDisplay() }
    }
    public var xMin: Double = -5
    public var xMax: Double = 5
    public var yMin: Double = -5
    public var yMax: Double = 5

    public override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .secondarySystemGroupedBackground
        layer.cornerRadius = 12
        layer.masksToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    public override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext(), rect.width > 10, rect.height > 10 else { return }
        ctx.setFillColor((backgroundColor ?? .white).cgColor)
        ctx.fill(rect)

        let toX: (Double) -> CGFloat = { x in CGFloat((x - self.xMin) / (self.xMax - self.xMin)) * rect.width }
        let toY: (Double) -> CGFloat = { y in rect.height - CGFloat((y - self.yMin) / (self.yMax - self.yMin)) * rect.height }

        // Grid lines
        ctx.setStrokeColor(UIColor.separator.withAlphaComponent(0.35).cgColor)
        ctx.setLineWidth(0.75)
        for ix in Int(ceil(xMin))...Int(floor(xMax)) {
            let px = toX(Double(ix))
            ctx.move(to: CGPoint(x: px, y: 0))
            ctx.addLine(to: CGPoint(x: px, y: rect.height))
        }
        for iy in Int(ceil(yMin))...Int(floor(yMax)) {
            let py = toY(Double(iy))
            ctx.move(to: CGPoint(x: 0, y: py))
            ctx.addLine(to: CGPoint(x: rect.width, y: py))
        }
        ctx.strokePath()

        // Axes
        ctx.setStrokeColor(UIColor.label.withAlphaComponent(0.6).cgColor)
        ctx.setLineWidth(1.5)
        if xMin <= 0 && xMax >= 0 {
            let x0 = toX(0)
            ctx.move(to: CGPoint(x: x0, y: 0))
            ctx.addLine(to: CGPoint(x: x0, y: rect.height))
        }
        if yMin <= 0 && yMax >= 0 {
            let y0 = toY(0)
            ctx.move(to: CGPoint(x: 0, y: y0))
            ctx.addLine(to: CGPoint(x: rect.width, y: y0))
        }
        ctx.strokePath()

        // Plot sampled curve(s) via Rust evaluator (`op = 1`, substitute x)
        let colors: [UIColor] = [SFDesignTokens.accentBlue, .systemRed, .systemGreen, .systemOrange]
        let steps = min(140, max(40, Int(rect.width / 3)))
        for (ci, rawExpr) in expressions.prefix(4).enumerated() {
            let expr = rawExpr.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !expr.isEmpty else { continue }
            ctx.setStrokeColor(colors[ci % colors.count].cgColor)
            ctx.setLineWidth(2.2)
            var started = false
            for i in 0...steps {
                let x = xMin + (xMax - xMin) * Double(i) / Double(steps)

                guard case .success(let valStr) = RustMathBridge.calculate(expr, op: 1, a: x),
                      let y = Double(valStr.trimmingCharacters(in: .whitespacesAndNewlines)),
                      y.isFinite, abs(y) < 1e4 else {
                    started = false
                    continue
                }
                let pt = CGPoint(x: toX(x), y: toY(y))
                if !started {
                    ctx.move(to: pt)
                    started = true
                } else {
                    ctx.addLine(to: pt)
                }
            }
            ctx.strokePath()
        }
    }
}

/// Full scientific & symbolic calculus sheet backed by Rust `sf-math` (zero SwiftUI).
public final class CalculatorPanelViewController: UIViewController {
    private let inputField = UITextField()
    private let paramAField = UITextField()
    private let paramBField = UITextField()
    private let angleSeg = UISegmentedControl(items: ["弧度 RAD", "角度 DEG"])
    private let outputLabel = UILabel()
    private let graphView = GraphViewportView()

    public var onInsertFormula: ((SFFormulaItem) -> Void)?
    public var onInsertGraphCard: ((SFGraphCard) -> Void)?
    public var onSendToGeoGebra: ((String) -> Void)?

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "Rust 数学工作台"
        view.backgroundColor = .systemGroupedBackground

        inputField.placeholder = "例如: x^3 - 3*x 或 sin(x)"
        inputField.text = "x^3 - 3*x"
        inputField.borderStyle = .roundedRect
        inputField.autocapitalizationType = .none
        inputField.autocorrectionType = .no
        inputField.font = .monospacedSystemFont(ofSize: 16, weight: .medium)

        paramAField.placeholder = "a (如 0)"
        paramAField.text = "0"
        paramAField.borderStyle = .roundedRect
        paramAField.keyboardType = .numbersAndPunctuation

        paramBField.placeholder = "b (如 2)"
        paramBField.text = "2"
        paramBField.borderStyle = .roundedRect
        paramBField.keyboardType = .numbersAndPunctuation

        angleSeg.selectedSegmentIndex = 0
        let paramRow = UIStackView(arrangedSubviews: [paramAField, paramBField, angleSeg])
        paramRow.spacing = 8
        paramRow.distribution = .fillEqually

        outputLabel.numberOfLines = 0
        outputLabel.font = .monospacedSystemFont(ofSize: 17, weight: .medium)
        outputLabel.text = "选择计算操作（化简 / 求导 / 积分 / 零点 / 切线 / 极值 / 转 GeoGebra）"

        // All symbolic ops mapped to Rust sf-math
        let opRows: [[(String, Int32)]] = [
            [("化简", 0), ("数值", 1), ("展开", 2), ("求导", 3)],
            [("二阶导", 4), ("定积分", 6), ("零点", 5), ("切线(a)", 9)],
            [("极值", 11), ("原函数", 8), ("LaTeX", 7), ("绘函数", -1)]
        ]
        let opsStack = UIStackView()
        opsStack.axis = .vertical
        opsStack.spacing = 8
        for row in opRows {
            let h = UIStackView()
            h.spacing = 8
            h.distribution = .fillEqually
            for (label, op) in row {
                let btn = UIButton(type: .system)
                btn.setTitle(label, for: .normal)
                btn.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
                btn.backgroundColor = op == -1 ? .systemIndigo : SFDesignTokens.accentBlue
                btn.setTitleColor(.white, for: .normal)
                btn.layer.cornerRadius = 10
                btn.heightAnchor.constraint(equalToConstant: 40).isActive = true
                btn.addAction(UIAction { [weak self] _ in
                    if op == -1 {
                        guard let self, let expr = self.expression() else { return }
                        self.graphView.expressions = [expr]
                    } else {
                        self?.runCalc(op: op)
                    }
                }, for: .touchUpInside)
                h.addArrangedSubview(btn)
            }
            opsStack.addArrangedSubview(h)
        }

        graphView.heightAnchor.constraint(equalToConstant: 190).isActive = true

        let insertFormulaBtn = makeActionButton("插入公式", color: .systemBlue) { [weak self] in
            guard let self = self else { return }
            let expr = self.inputField.text ?? ""
            guard !expr.isEmpty else { return }
            self.onInsertFormula?(SFFormulaItem(worldRect: CGRect(x: 120, y: 220, width: 380, height: 68), latex: expr, fontSize: 32))
            self.dismiss(animated: true)
        }
        let insertGraphBtn = makeActionButton("插入图像卡", color: .systemTeal) { [weak self] in
            guard let self = self else { return }
            guard let expr = self.expression(), !expr.isEmpty else { return }
            self.onInsertGraphCard?(SFGraphCard(worldRect: CGRect(x: 140, y: 260, width: 380, height: 240), title: "f(x) = \(expr)", expressions: [expr]))
            self.dismiss(animated: true)
        }
        let ggbBtn = makeActionButton("发送到 GeoGebra", color: .systemPurple) { [weak self] in
            guard let self = self else { return }
            let expr = self.inputField.text ?? ""
            let cmd: String
            switch RustMathBridge.latexToGeoGebra(expr) {
            case .success(let c) where !c.isEmpty: cmd = c
            default: cmd = "f(x)=\(expr)"
            }
            self.onSendToGeoGebra?(cmd)
            self.dismiss(animated: true)
        }
        let exportRow = UIStackView(arrangedSubviews: [insertFormulaBtn, insertGraphBtn, ggbBtn])
        exportRow.spacing = 8
        exportRow.distribution = .fillEqually

        let scroll = UIScrollView()
        let stack = UIStackView(arrangedSubviews: [inputField, paramRow, opsStack, outputLabel, graphView, exportRow])
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.keyboardDismissMode = .interactive
        scroll.addSubview(stack)
        view.addSubview(scroll)

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: scroll.bottomAnchor, constant: -16),
            stack.leadingAnchor.constraint(equalTo: scroll.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: scroll.trailingAnchor, constant: -16),
            stack.widthAnchor.constraint(equalTo: scroll.widthAnchor, constant: -32)
        ])
    }

    private func makeActionButton(_ title: String, color: UIColor, handler: @escaping () -> Void) -> UIButton {
        let b = UIButton(type: .system)
        b.setTitle(title, for: .normal)
        b.titleLabel?.font = .systemFont(ofSize: 13, weight: .semibold)
        b.backgroundColor = color
        b.setTitleColor(.white, for: .normal)
        b.layer.cornerRadius = 10
        b.heightAnchor.constraint(equalToConstant: 42).isActive = true
        b.addAction(UIAction { _ in handler() }, for: .touchUpInside)
        return b
    }

    private func expression() -> String? {
        var expr = inputField.text ?? ""
        if angleSeg.selectedSegmentIndex == 1 {
            if case .success(let converted) = RustMathBridge.calculate(expr, op: 10) {
                expr = converted
            } else {
                outputLabel.text = "错误：无法转换角度表达式"
                return nil
            }
        }
        return expr
    }

    private func runCalc(op: Int32) {
        guard let expr = expression() else { return }
        let a = Double(paramAField.text ?? "") ?? 0
        let b = Double(paramBField.text ?? "") ?? 0
        switch RustMathBridge.calculate(expr, op: op, a: a, b: b) {
        case .success(let val):
            outputLabel.textColor = .label
            outputLabel.text = "= \(val)"
        case .failure(let err):
            outputLabel.textColor = .systemRed
            outputLabel.text = "错误: \(err)"
        }
    }
}
