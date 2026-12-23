import UIKit
import SFModel
import SFMath
import SFUIKitDesign

/// Equation Solver panel: linear (`ax+b=0`), quadratic (`ax²+bx+c=0` with real & complex roots
/// and step-by-step discriminant derivation), and 2×2 linear system (`Cramer's rule`).
final class CalcEquationSolverPanelView: UIView {
    var onInsertFormula: ((SFFormulaItem) -> Void)?

    private let modeSeg = UISegmentedControl(items: ["一元二次", "一元一次", "二元方程组", "三元方程组"])
    private let fieldsStack = UIStackView()
    private let resultView = UITextView()
    private var fields: [UITextField] = []
    private var lastLatex: String?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        setupUI()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    private func setupUI() {
        modeSeg.selectedSegmentIndex = 0
        modeSeg.addAction(UIAction { [weak self] _ in self?.rebuildFields() }, for: .valueChanged)

        fieldsStack.axis = .vertical
        fieldsStack.spacing = 6

        let solveBtn = UIButton(type: .system)
        solveBtn.setTitle("求解并展示步骤", for: .normal)
        solveBtn.titleLabel?.font = .systemFont(ofSize: 13, weight: .semibold)
        solveBtn.backgroundColor = SFDesignTokens.accentBlue
        solveBtn.setTitleColor(.white, for: .normal)
        solveBtn.layer.cornerRadius = 10
        solveBtn.heightAnchor.constraint(equalToConstant: 40).isActive = true
        solveBtn.addAction(UIAction { [weak self] _ in self?.solve() }, for: .touchUpInside)

        let insertBtn = UIButton(type: .system)
        insertBtn.setTitle("插公式", for: .normal)
        insertBtn.titleLabel?.font = .systemFont(ofSize: 13, weight: .semibold)
        insertBtn.backgroundColor = SFDesignTokens.accentIndigo.withAlphaComponent(0.15)
        insertBtn.setTitleColor(SFDesignTokens.accentIndigo, for: .normal)
        insertBtn.layer.cornerRadius = 10
        insertBtn.widthAnchor.constraint(equalToConstant: 80).isActive = true
        insertBtn.heightAnchor.constraint(equalToConstant: 40).isActive = true
        insertBtn.addAction(UIAction { [weak self] _ in
            guard let latex = self?.lastLatex, !latex.isEmpty else { return }
            self?.onInsertFormula?(SFFormulaItem(worldRect: CGRect(x: 120, y: 220, width: 380, height: 76), latex: latex, fontSize: 30))
        }, for: .touchUpInside)

        let btnRow = UIStackView(arrangedSubviews: [solveBtn, insertBtn])
        btnRow.spacing = 8

        resultView.isEditable = false
        resultView.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        resultView.backgroundColor = SFDesignTokens.surfaceElevated
        resultView.layer.cornerRadius = SFDesignTokens.cornerCard
        resultView.layer.borderWidth = 0.6
        resultView.layer.borderColor = SFDesignTokens.hairlineBorder.cgColor
        resultView.textContainerInset = UIEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        resultView.text = "输入系数后点「求解并展示步骤」"

        let root = UIStackView(arrangedSubviews: [modeSeg, fieldsStack, btnRow, resultView])
        root.axis = .vertical
        root.spacing = 8
        root.translatesAutoresizingMaskIntoConstraints = false
        addSubview(root)
        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: topAnchor),
            root.bottomAnchor.constraint(equalTo: bottomAnchor),
            root.leadingAnchor.constraint(equalTo: leadingAnchor),
            root.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])

        rebuildFields()
    }

    private func rebuildFields() {
        fieldsStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        fields.removeAll()
        switch modeSeg.selectedSegmentIndex {
        case 0:
            fieldsStack.addArrangedSubview(makeRow([("a", "1"), ("b", "-3"), ("c", "2")]))
            let tip = makeHint("方程形式：ax² + bx + c = 0")
            fieldsStack.addArrangedSubview(tip)
        case 1:
            fieldsStack.addArrangedSubview(makeRow([("a", "2"), ("b", "-6")]))
            fieldsStack.addArrangedSubview(makeHint("方程形式：ax + b = 0"))
        case 2:
            fieldsStack.addArrangedSubview(makeRow([("a₁", "2"), ("b₁", "1"), ("c₁", "5")]))
            fieldsStack.addArrangedSubview(makeRow([("a₂", "1"), ("b₂", "-1"), ("c₂", "1")]))
            fieldsStack.addArrangedSubview(makeHint("a₁x + b₁y = c₁，a₂x + b₂y = c₂"))
        default:
            fieldsStack.addArrangedSubview(makeRow([("a₁", "1"), ("b₁", "1"), ("c₁", "1"), ("d₁", "6")]))
            fieldsStack.addArrangedSubview(makeRow([("a₂", "2"), ("b₂", "-1"), ("c₂", "1"), ("d₂", "3")]))
            fieldsStack.addArrangedSubview(makeRow([("a₃", "1"), ("b₃", "2"), ("c₃", "-1"), ("d₃", "2")]))
            fieldsStack.addArrangedSubview(makeHint("aᵢx + bᵢy + cᵢz = dᵢ（精确有理数克莱姆法则）"))
        }
        solve()
    }

    private func makeRow(_ defs: [(String, String)]) -> UIStackView {
        let row = UIStackView()
        row.spacing = 6
        row.distribution = .fillEqually
        for (label, def) in defs {
            let f = UITextField()
            f.placeholder = label
            f.text = def
            f.borderStyle = .roundedRect
            f.keyboardType = .numbersAndPunctuation
            f.font = .monospacedSystemFont(ofSize: 14, weight: .medium)
            f.textAlignment = .center
            f.accessibilityLabel = label
            fields.append(f)
            row.addArrangedSubview(f)
        }
        return row
    }

    private func makeHint(_ text: String) -> UILabel {
        let l = UILabel()
        l.text = text
        l.font = .systemFont(ofSize: 11.5)
        l.textColor = .secondaryLabel
        return l
    }

    private func num(_ idx: Int) -> Double? {
        guard fields.indices.contains(idx) else { return nil }
        let raw = fields[idx].text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return Double(raw)
    }

    private func fmt(_ v: Double) -> String {
        ScientificExpressionEvaluator.formatNumber(v)
    }

    private func solve() {
        switch modeSeg.selectedSegmentIndex {
        case 0:
            guard let a = num(0), let b = num(1), let c = num(2) else {
                resultView.text = "请输入有效数字系数 a, b, c"
                lastLatex = nil
                return
            }
            if abs(a) < 1e-12 {
                solveLinear(a: b, b: c)
                return
            }
            let delta = b * b - 4 * a * c
            var lines = [
                "① 判别式 Δ = b² - 4ac",
                "   = (\(fmt(b)))² - 4×(\(fmt(a)))×(\(fmt(c))) = \(fmt(delta))"
            ]
            if delta > 1e-12 {
                let s = sqrt(delta)
                let x1 = (-b + s) / (2 * a)
                let x2 = (-b - s) / (2 * a)
                lines.append("② Δ > 0，有两个不同实根：")
                lines.append("   x₁ = \(fmt(x1))")
                lines.append("   x₂ = \(fmt(x2))")
                lines.append("   对称轴 x = \(fmt(-b / (2 * a)))")
                lastLatex = "x_1 = \(fmt(x1)),\\; x_2 = \(fmt(x2))"
            } else if abs(delta) <= 1e-12 {
                let x = -b / (2 * a)
                lines.append("② Δ = 0，有两个相等实根：")
                lines.append("   x₁ = x₂ = \(fmt(x))")
                lastLatex = "x_1 = x_2 = \(fmt(x))"
            } else {
                let re = -b / (2 * a)
                let im = sqrt(-delta) / abs(2 * a)
                lines.append("② Δ < 0，无实根，有一对共轭复根：")
                lines.append("   x₁ = \(fmt(re)) + \(fmt(im))i")
                lines.append("   x₂ = \(fmt(re)) - \(fmt(im))i")
                lastLatex = "x = \(fmt(re)) \\pm \(fmt(im))i"
            }
            resultView.text = lines.joined(separator: "\n")
        case 1:
            guard let a = num(0), let b = num(1) else {
                resultView.text = "请输入有效数字系数 a, b"
                lastLatex = nil
                return
            }
            solveLinear(a: a, b: b)
        case 2:
            guard let a1 = num(0), let b1 = num(1), let c1 = num(2),
                  let a2 = num(3), let b2 = num(4), let c2 = num(5) else {
                resultView.text = "请输入全部 6 个有效数字系数"
                lastLatex = nil
                return
            }
            let d = a1 * b2 - a2 * b1
            let dx = c1 * b2 - c2 * b1
            let dy = a1 * c2 - a2 * c1
            var lines = [
                "① 行列式 D = a₁b₂ - a₂b₁ = \(fmt(d))",
                "   Dₓ = \(fmt(dx))，Dᵧ = \(fmt(dy))"
            ]
            if abs(d) < 1e-12 {
                if abs(dx) < 1e-12 && abs(dy) < 1e-12 {
                    lines.append("② 方程组有无穷多组解（两直线重合）")
                } else {
                    lines.append("② 方程组无解（两直线平行）")
                }
                lastLatex = nil
            } else {
                let x = dx / d
                let y = dy / d
                lines.append("② 克莱姆法则求解：")
                lines.append("   x = Dₓ / D = \(fmt(x))")
                lines.append("   y = Dᵧ / D = \(fmt(y))")
                lastLatex = "x = \(fmt(x)),\\; y = \(fmt(y))"
            }
            resultView.text = lines.joined(separator: "\n")
        default:
            var rows: [[SFRational]] = []
            for r in 0..<3 {
                var row: [SFRational] = []
                for c in 0..<4 {
                    guard let q = SFRational.parse(fields[r * 4 + c].text ?? "") else {
                        resultView.text = "请输入全部 12 个整数或分数系数（如 1/2）"
                        lastLatex = nil
                        return
                    }
                    row.append(q)
                }
                rows.append(row)
            }
            resultView.text = SFHighSchoolCalcEngine.solveLinear3x3(rows)
            lastLatex = nil
        }
    }

    private func solveLinear(a: Double, b: Double) {
        if abs(a) < 1e-12 {
            resultView.text = abs(b) < 1e-12 ? "无穷多解（0 = 0）" : "无解（常数方程不成立）"
            lastLatex = nil
            return
        }
        let x = -b / a
        resultView.text = "① 移项：\(fmt(a))x = \(fmt(-b))\n② 求解：x = \(fmt(-b)) / \(fmt(a)) = \(fmt(x))"
        lastLatex = "x = \(fmt(x))"
    }
}

/// Function / Sequence value table generator matching Android `CalcTableMode`.
final class CalcTablePanelView: UIView {
    var onPlotRequested: ((String) -> Void)?
    var onInsertText: ((String) -> Void)?

    private let exprField = UITextField()
    private let startField = UITextField()
    private let endField = UITextField()
    private let stepField = UITextField()
    private let tableView = UITextView()
    private var lastSummary = ""

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        setupUI()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    private func setupUI() {
        exprField.placeholder = "f(x) 或 a(n)，如 x^2 - 1"
        exprField.text = "x^2"
        exprField.borderStyle = .roundedRect
        exprField.autocapitalizationType = .none
        exprField.autocorrectionType = .no
        exprField.font = .monospacedSystemFont(ofSize: 15, weight: .medium)

        [startField, endField, stepField].forEach {
            $0.borderStyle = .roundedRect
            $0.keyboardType = .numbersAndPunctuation
            $0.font = .monospacedSystemFont(ofSize: 14, weight: .medium)
            $0.textAlignment = .center
        }
        startField.placeholder = "起点"; startField.text = "-3"
        endField.placeholder = "终点"; endField.text = "3"
        stepField.placeholder = "步长"; stepField.text = "1"
        let rangeRow = UIStackView(arrangedSubviews: [startField, endField, stepField])
        rangeRow.spacing = 6
        rangeRow.distribution = .fillEqually

        let genBtn = UIButton(type: .system)
        genBtn.setTitle("生成取值表", for: .normal)
        genBtn.titleLabel?.font = .systemFont(ofSize: 13, weight: .semibold)
        genBtn.backgroundColor = SFDesignTokens.accentBlue
        genBtn.setTitleColor(.white, for: .normal)
        genBtn.layer.cornerRadius = 10
        genBtn.heightAnchor.constraint(equalToConstant: 40).isActive = true
        genBtn.addAction(UIAction { [weak self] _ in self?.generate() }, for: .touchUpInside)

        let plotBtn = UIButton(type: .system)
        plotBtn.setTitle("绘函数", for: .normal)
        plotBtn.titleLabel?.font = .systemFont(ofSize: 13, weight: .semibold)
        plotBtn.backgroundColor = SFDesignTokens.accentIndigo.withAlphaComponent(0.15)
        plotBtn.setTitleColor(SFDesignTokens.accentIndigo, for: .normal)
        plotBtn.layer.cornerRadius = 10
        plotBtn.widthAnchor.constraint(equalToConstant: 78).isActive = true
        plotBtn.heightAnchor.constraint(equalToConstant: 40).isActive = true
        plotBtn.addAction(UIAction { [weak self] _ in
            guard let expr = self?.exprField.text?.trimmingCharacters(in: .whitespacesAndNewlines), !expr.isEmpty else { return }
            self?.onPlotRequested?(expr)
        }, for: .touchUpInside)

        let btnRow = UIStackView(arrangedSubviews: [genBtn, plotBtn])
        btnRow.spacing = 8

        tableView.isEditable = false
        tableView.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        tableView.backgroundColor = SFDesignTokens.surfaceElevated
        tableView.layer.cornerRadius = SFDesignTokens.cornerCard
        tableView.layer.borderWidth = 0.6
        tableView.layer.borderColor = SFDesignTokens.hairlineBorder.cgColor
        tableView.textContainerInset = UIEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)

        let root = UIStackView(arrangedSubviews: [exprField, rangeRow, btnRow, tableView])
        root.axis = .vertical
        root.spacing = 8
        root.translatesAutoresizingMaskIntoConstraints = false
        addSubview(root)
        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: topAnchor),
            root.bottomAnchor.constraint(equalTo: bottomAnchor),
            root.leadingAnchor.constraint(equalTo: leadingAnchor),
            root.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])
        generate()
    }

    private func generate() {
        let raw = (exprField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty,
              let start = Double(startField.text ?? ""),
              let end = Double(endField.text ?? ""),
              let step = Double(stepField.text ?? ""),
              step > 0, end >= start else {
            tableView.text = "请输入有效表达式与区间（终点 ≥ 起点，步长 > 0）"
            return
        }
        var lines = ["  x / n        |  f(x)", "---------------+----------------"]
        var x = start
        var count = 0
        while x <= end + step * 1e-6 && count < 100 {
            let cleanX = abs(x) < 1e-12 ? 0.0 : x
            let xStr = ScientificExpressionEvaluator.formatNumber(cleanX)
            let substituted = Self.substituteVar(in: raw, value: "(\(xStr))")
            let yStr: String
            switch ScientificExpressionEvaluator.evaluate(substituted, angleUnit: .rad, ans: 0) {
            case .success(let y): yStr = ScientificExpressionEvaluator.formatNumber(y)
            case .failure(let err): yStr = err.message
            }
            let paddedX = xStr.padding(toLength: 12, withPad: " ", startingAt: 0)
            lines.append("  \(paddedX) |  \(yStr)")
            x += step
            count += 1
        }
        lastSummary = lines.joined(separator: "\n")
        tableView.text = lastSummary
    }

    private static func substituteVar(in expr: String, value: String) -> String {
        guard let re = try? NSRegularExpression(pattern: #"(?<![A-Za-z])[xnXN](?![A-Za-z])"#) else {
            return expr
        }
        return re.stringByReplacingMatches(in: expr, range: NSRange(expr.startIndex..., in: expr), withTemplate: value)
    }
}

/// 2×2 / 3×3 / 4×4 exact rational Matrix panel matching Android `MatrixPanel` / `ExactMatrixEngine`.
final class CalcMatrixPanelView: UIView {
    var onInsertFormula: ((SFFormulaItem) -> Void)?

    private let dimSeg = UISegmentedControl(items: ["2×2", "3×3", "4×4"])
    private let scalarField = UITextField()
    private let gridAStack = UIStackView()
    private let gridBStack = UIStackView()
    private let resultView = UITextView()
    private var fieldsA: [UITextField] = []
    private var fieldsB: [UITextField] = []
    private var dim: Int { dimSeg.selectedSegmentIndex + 2 }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        setupUI()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    private func setupUI() {
        dimSeg.selectedSegmentIndex = 0
        dimSeg.addAction(UIAction { [weak self] _ in self?.rebuildGrids() }, for: .valueChanged)

        scalarField.text = "2"
        scalarField.placeholder = "k"
        scalarField.borderStyle = .roundedRect
        scalarField.keyboardType = .numbersAndPunctuation
        scalarField.textAlignment = .center
        scalarField.font = .monospacedSystemFont(ofSize: 13, weight: .medium)
        scalarField.widthAnchor.constraint(equalToConstant: 64).isActive = true

        let kRow = UIStackView(arrangedSubviews: [dimSeg, makeCaption("k="), scalarField])
        kRow.spacing = 6
        kRow.alignment = .center

        let labelA = makeCaption("矩阵 A（支持分数如 1/2）")
        let labelB = makeCaption("矩阵 B（A+B / A−B / A×B）")
        gridAStack.axis = .vertical; gridAStack.spacing = 3
        gridBStack.axis = .vertical; gridBStack.spacing = 3

        let opRow1 = makeOpRow([("det", 0), ("rank", 1), ("RREF", 2), ("Aᵀ", 3)])
        let opRow2 = makeOpRow([("A⁻¹", 4), ("伴随", 5), ("kA", 6), ("A^k", 7)])
        let opRow3 = makeOpRow([("A+B", 8), ("A−B", 9), ("A×B", 10), ("tr", 11)])

        resultView.isEditable = false
        resultView.font = .monospacedSystemFont(ofSize: 12.5, weight: .regular)
        resultView.backgroundColor = SFDesignTokens.surfaceElevated
        resultView.layer.cornerRadius = SFDesignTokens.cornerCard
        resultView.layer.borderWidth = 0.6
        resultView.layer.borderColor = SFDesignTokens.hairlineBorder.cgColor
        resultView.textContainerInset = UIEdgeInsets(top: 8, left: 10, bottom: 8, right: 10)
        resultView.text = "支持 2×2 / 3×3 / 4×4 精确分数矩阵运算"

        let root = UIStackView(arrangedSubviews: [kRow, labelA, gridAStack, labelB, gridBStack, opRow1, opRow2, opRow3, resultView])
        root.axis = .vertical
        root.spacing = 5
        root.translatesAutoresizingMaskIntoConstraints = false
        addSubview(root)
        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: topAnchor),
            root.bottomAnchor.constraint(equalTo: bottomAnchor),
            root.leadingAnchor.constraint(equalTo: leadingAnchor),
            root.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])
        rebuildGrids()
    }

    private func makeCaption(_ text: String) -> UILabel {
        let l = UILabel()
        l.text = text
        l.font = .systemFont(ofSize: 11, weight: .semibold)
        l.textColor = .secondaryLabel
        return l
    }

    private func makeOpRow(_ ops: [(String, Int)]) -> UIStackView {
        let row = UIStackView()
        row.spacing = 4
        row.distribution = .fillEqually
        for (title, tag) in ops {
            let b = UIButton(type: .system)
            b.setTitle(title, for: .normal)
            b.titleLabel?.font = .systemFont(ofSize: 12, weight: .semibold)
            b.backgroundColor = SFDesignTokens.accentBlue.withAlphaComponent(0.14)
            b.setTitleColor(SFDesignTokens.accentBlue, for: .normal)
            b.layer.cornerRadius = 8
            b.heightAnchor.constraint(equalToConstant: 32).isActive = true
            b.addAction(UIAction { [weak self] _ in self?.compute(op: tag) }, for: .touchUpInside)
            row.addArrangedSubview(b)
        }
        return row
    }

    private func rebuildGrids() {
        gridAStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        gridBStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        fieldsA.removeAll()
        fieldsB.removeAll()
        let n = dim
        for r in 0..<n {
            let rowA = UIStackView(); rowA.spacing = 3; rowA.distribution = .fillEqually
            let rowB = UIStackView(); rowB.spacing = 3; rowB.distribution = .fillEqually
            for c in 0..<n {
                let fa = makeCell(defaultText: r == c ? "1" : "0")
                let fb = makeCell(defaultText: r == c ? "2" : "0")
                fieldsA.append(fa); rowA.addArrangedSubview(fa)
                fieldsB.append(fb); rowB.addArrangedSubview(fb)
            }
            gridAStack.addArrangedSubview(rowA)
            gridBStack.addArrangedSubview(rowB)
        }
    }

    private func makeCell(defaultText: String) -> UITextField {
        let f = UITextField()
        f.text = defaultText
        f.borderStyle = .roundedRect
        f.keyboardType = .numbersAndPunctuation
        f.textAlignment = .center
        f.font = .monospacedSystemFont(ofSize: 12, weight: .medium)
        f.heightAnchor.constraint(equalToConstant: 28).isActive = true
        return f
    }

    private func readMatrix(_ fields: [UITextField]) -> SFExactMatrixEngine.Matrix? {
        let n = dim
        var m: SFExactMatrixEngine.Matrix = []
        for r in 0..<n {
            var row: [SFRational] = []
            for c in 0..<n {
                guard let q = SFRational.parse(fields[r * n + c].text ?? "") else { return nil }
                row.append(q)
            }
            m.append(row)
        }
        return m
    }

    private func compute(op: Int) {
        guard let a = readMatrix(fieldsA) else {
            resultView.text = "请输入完整的矩阵 A（支持整数/小数/分数如 1/2）"
            return
        }
        let n = a.count
        switch op {
        case 0:
            let d = SFExactMatrixEngine.determinant(a)
            resultView.text = "det(A) = \(d.description)\n≈ \(String(format: "%.6g", d.decimal))"
        case 1:
            let (_, rk) = SFExactMatrixEngine.rrefAndRank(a)
            resultView.text = "rank(A) = \(rk)"
        case 2:
            let (rref, rk) = SFExactMatrixEngine.rrefAndRank(a)
            resultView.text = "RREF(A) (rank=\(rk)):\n\(SFExactMatrixEngine.format(rref))"
        case 3:
            resultView.text = "Aᵀ =\n\(SFExactMatrixEngine.format(SFExactMatrixEngine.transpose(a)))"
        case 4:
            guard let inv = SFExactMatrixEngine.inverse(a) else {
                resultView.text = "det(A) = 0，矩阵不可逆"
                return
            }
            resultView.text = "A⁻¹ =\n\(SFExactMatrixEngine.format(inv))"
        case 5:
            if let adj = SFExactMatrixEngine.adjugate(a) {
                resultView.text = "adj(A) =\n\(SFExactMatrixEngine.format(adj))"
            } else {
                resultView.text = "无法计算伴随矩阵"
            }
        case 6:
            guard let k = SFRational.parse(scalarField.text ?? "") else {
                resultView.text = "请输入有效的标量 k"
                return
            }
            resultView.text = "\(k.description)·A =\n\(SFExactMatrixEngine.format(SFExactMatrixEngine.scalarMultiply(a, k: k)))"
        case 7:
            guard let exp = Int((scalarField.text ?? "").trimmingCharacters(in: .whitespaces)),
                  let p = SFExactMatrixEngine.power(a, exp: exp) else {
                resultView.text = "请输入 0–12 的整数幂 k"
                return
            }
            resultView.text = "A^\(exp) =\n\(SFExactMatrixEngine.format(p))"
        case 8:
            guard let b = readMatrix(fieldsB) else { resultView.text = "请输入完整的矩阵 B"; return }
            resultView.text = "A + B =\n\(SFExactMatrixEngine.format(SFExactMatrixEngine.add(a, b)))"
        case 9:
            guard let b = readMatrix(fieldsB) else { resultView.text = "请输入完整的矩阵 B"; return }
            resultView.text = "A − B =\n\(SFExactMatrixEngine.format(SFExactMatrixEngine.subtract(a, b)))"
        case 10:
            guard let b = readMatrix(fieldsB) else { resultView.text = "请输入完整的矩阵 B"; return }
            resultView.text = "A × B =\n\(SFExactMatrixEngine.format(SFExactMatrixEngine.multiply(a, b)))"
        default:
            let tr = (0..<n).reduce(SFRational.zero) { $0 + a[$1][$1] }
            resultView.text = "tr(A) = \(tr.description)"
        }
    }
}

/// High-school & university special calculator panel (Complex, Vector, ∑/∏, Binomial, Φ(z), Taylor, Regression, Statistics).
final class CalcSpecialPanelView: UIView {
    var onPlotRequested: ((String) -> Void)?

    private let opScroll = UIScrollView()
    private let opStack = UIStackView()
    private let inputField = UITextField()
    private let hintLabel = UILabel()
    private let resultView = UITextView()
    private let plotBtn = UIButton(type: .system)
    private var selectedOp = SFHighSchoolCalcEngine.operations[0]
    private var plottableExpr: String?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        setupUI()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    private func setupUI() {
        opScroll.showsHorizontalScrollIndicator = false
        opScroll.heightAnchor.constraint(equalToConstant: 34).isActive = true
        opStack.spacing = 6
        opStack.translatesAutoresizingMaskIntoConstraints = false
        opScroll.addSubview(opStack)
        NSLayoutConstraint.activate([
            opStack.topAnchor.constraint(equalTo: opScroll.contentLayoutGuide.topAnchor),
            opStack.bottomAnchor.constraint(equalTo: opScroll.contentLayoutGuide.bottomAnchor),
            opStack.leadingAnchor.constraint(equalTo: opScroll.contentLayoutGuide.leadingAnchor),
            opStack.trailingAnchor.constraint(equalTo: opScroll.contentLayoutGuide.trailingAnchor),
            opStack.heightAnchor.constraint(equalTo: opScroll.frameLayoutGuide.heightAnchor)
        ])

        for (i, op) in SFHighSchoolCalcEngine.operations.enumerated() {
            let b = UIButton(type: .system)
            b.tag = i
            b.setTitle(op.name, for: .normal)
            b.titleLabel?.font = .systemFont(ofSize: 12, weight: .semibold)
            b.layer.cornerRadius = 9
            b.contentEdgeInsets = UIEdgeInsets(top: 4, left: 10, bottom: 4, right: 10)
            b.addAction(UIAction { [weak self] _ in self?.selectOp(at: i) }, for: .touchUpInside)
            opStack.addArrangedSubview(b)
        }

        inputField.borderStyle = .roundedRect
        inputField.font = .monospacedSystemFont(ofSize: 13.5, weight: .medium)
        inputField.autocapitalizationType = .none
        inputField.autocorrectionType = .no
        inputField.clearButtonMode = .whileEditing

        hintLabel.font = .systemFont(ofSize: 11.5)
        hintLabel.textColor = .secondaryLabel
        hintLabel.numberOfLines = 0

        let runBtn = UIButton(type: .system)
        runBtn.setTitle("计算", for: .normal)
        runBtn.titleLabel?.font = .systemFont(ofSize: 13, weight: .semibold)
        runBtn.backgroundColor = SFDesignTokens.accentBlue
        runBtn.setTitleColor(.white, for: .normal)
        runBtn.layer.cornerRadius = 9
        runBtn.heightAnchor.constraint(equalToConstant: 36).isActive = true
        runBtn.addAction(UIAction { [weak self] _ in self?.execute() }, for: .touchUpInside)

        plotBtn.setTitle("绘回归直线", for: .normal)
        plotBtn.titleLabel?.font = .systemFont(ofSize: 13, weight: .semibold)
        plotBtn.backgroundColor = SFDesignTokens.accentTeal.withAlphaComponent(0.16)
        plotBtn.setTitleColor(SFDesignTokens.accentTeal, for: .normal)
        plotBtn.layer.cornerRadius = 9
        plotBtn.heightAnchor.constraint(equalToConstant: 36).isActive = true
        plotBtn.isHidden = true
        plotBtn.addAction(UIAction { [weak self] _ in
            guard let expr = self?.plottableExpr else { return }
            self?.onPlotRequested?(expr)
        }, for: .touchUpInside)

        let btnRow = UIStackView(arrangedSubviews: [runBtn, plotBtn])
        btnRow.spacing = 6
        btnRow.distribution = .fillEqually

        resultView.isEditable = false
        resultView.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        resultView.backgroundColor = SFDesignTokens.surfaceElevated
        resultView.layer.cornerRadius = SFDesignTokens.cornerCard
        resultView.layer.borderWidth = 0.6
        resultView.layer.borderColor = SFDesignTokens.hairlineBorder.cgColor
        resultView.textContainerInset = UIEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)

        let root = UIStackView(arrangedSubviews: [opScroll, hintLabel, inputField, btnRow, resultView])
        root.axis = .vertical
        root.spacing = 7
        root.translatesAutoresizingMaskIntoConstraints = false
        addSubview(root)
        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: topAnchor),
            root.bottomAnchor.constraint(equalTo: bottomAnchor),
            root.leadingAnchor.constraint(equalTo: leadingAnchor),
            root.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])

        selectOp(at: 0)
    }

    private func selectOp(at idx: Int) {
        selectedOp = SFHighSchoolCalcEngine.operations[idx]
        for case let b as UIButton in opStack.arrangedSubviews {
            let active = b.tag == idx
            b.backgroundColor = active ? SFDesignTokens.accentBlue : UIColor.tertiarySystemFill
            b.setTitleColor(active ? .white : .label, for: .normal)
        }
        hintLabel.text = "\(selectedOp.name) 参数格式：\(selectedOp.hint)"
        inputField.text = selectedOp.preset
        execute()
    }

    private func execute() {
        let out = SFHighSchoolCalcEngine.run(op: selectedOp.name, input: inputField.text ?? "")
        resultView.text = out.detail.isEmpty ? out.result : "\(out.result)\n\n\(out.detail)"
        plottableExpr = out.plottableExpression
        plotBtn.isHidden = (plottableExpr == nil)
    }
}
