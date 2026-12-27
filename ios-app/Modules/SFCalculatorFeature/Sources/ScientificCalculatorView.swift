import UIKit
import SFModel
import SFMath
import SFUIKitDesign

/// Self-contained offline scientific expression evaluator supporting DEG/RAD modes,
/// trig/inverse-trig, logarithms, roots, factorial, percent, `π`, `e`, `Ans`,
/// and implicit multiplication (`2π`, `2(3+4)`, `(2)(3)`).
public enum ScientificExpressionEvaluator {
    public enum AngleUnit: Int {
        case deg = 0
        case rad = 1
    }

    public static func evaluate(_ raw: String, angleUnit: AngleUnit, ans: Double) -> Result<Double, SFMathError> {
        do {
            return .success(try compile(raw, angleUnit: angleUnit, ans: ans)(nil))
        } catch let error as SFMathError {
            return .failure(error)
        } catch {
            return .failure(SFMathError("计算错误"))
        }
    }

    // Reuse immutable tokens across a table or series. Bind variables as numbers,
    // without rounding through presentation strings or rewriting identifiers.
    static func compile(_ raw: String, angleUnit: AngleUnit, ans: Double,
                        allowN: Bool = false) throws -> (Double?) throws -> Double {
        guard raw.utf8.count <= 16384 else { throw SFMathError("表达式过长") }
        let normalized = raw
            .replacingOccurrences(of: "×", with: "*")
            .replacingOccurrences(of: "÷", with: "/")
            .replacingOccurrences(of: "−", with: "-")
            .replacingOccurrences(of: "–", with: "-")
            .replacingOccurrences(of: "√", with: "sqrt")
            .replacingOccurrences(of: "²", with: "^2")
            .replacingOccurrences(of: "³", with: "^3")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let tokens = try tokenize(normalized)
        guard !tokens.isEmpty else { throw SFMathError("请输入表达式") }
        guard tokens.count <= 4096 else { throw SFMathError("表达式过长") }
        let prepared = insertImplicitMultiplication(tokens)
        return { x in
            var parser = Parser(tokens: prepared, angleUnit: angleUnit, ans: ans, x: x, allowN: allowN)
            let value = try parser.parseExpression()
            guard parser.index == prepared.count else { throw SFMathError("表达式格式错误") }
            return value
        }
    }

    public static func evaluate(_ raw: String, isDegrees: Bool, ans: Double, xValue: Double? = nil) throws -> Double {
        try compile(raw, angleUnit: isDegrees ? .deg : .rad, ans: ans)(xValue)
    }

    public static func formatNumber(_ value: Double) -> String {
        if !value.isFinite { return "未定义" }
        if value == 0 { return "0" }
        return String(format: "%.15g", value)
    }

    public static func toDisplayLatex(_ raw: String, result: String) -> String {
        let lhs = raw
            .replacingOccurrences(of: "×", with: "\\times ")
            .replacingOccurrences(of: "÷", with: "\\div ")
            .replacingOccurrences(of: "−", with: "-")
            .replacingOccurrences(of: "π", with: "\\pi ")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "√(", with: "\\sqrt{")
        let normalizedLHS = lhs.contains("\\sqrt{") ? closeUnmatchedSqrtBraces(lhs) : lhs
        return "\(normalizedLHS) = \(result)"
    }

    private static func closeUnmatchedSqrtBraces(_ s: String) -> String {
        var out = ""
        var closing: [Character] = []
        var i = s.startIndex
        while i < s.endIndex {
            if s[i...].hasPrefix("\\sqrt{") {
                out += "\\sqrt{"
                closing.append("}")
                i = s.index(i, offsetBy: 6)
                continue
            }
            let ch = s[i]
            if ch == "(" {
                out.append(ch)
                closing.append(")")
            } else if ch == ")" {
                out.append(closing.popLast() ?? ")")
            } else {
                out.append(ch)
            }
            i = s.index(after: i)
        }
        return out
    }

    private enum Token: Equatable {
        case number(Double)
        case ident(String)
        case op(Character)
        case lparen
        case rparen
        case factorial
        case percent
    }

    private static func tokenize(_ input: String) throws -> [Token] {
        var tokens: [Token] = []
        let chars = Array(input)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c.isWhitespace { i += 1; continue }
            if c.isNumber || c == "." {
                var numStr = ""
                var seenDot = false
                while i < chars.count && (chars[i].isNumber || chars[i] == ".") {
                    if chars[i] == "." {
                        if seenDot { throw SFMathError("小数点重复") }
                        seenDot = true
                    }
                    numStr.append(chars[i])
                    i += 1
                }
                // Parse optional scientific notation exponent `[eE][+-]?[0-9]+`
                // Only consume if followed by at least one digit so implicit multiplication like `2e` still works.
                if i < chars.count && (chars[i] == "e" || chars[i] == "E") {
                    var expIdx = i + 1
                    var expStr = String(chars[i])
                    if expIdx < chars.count && (chars[expIdx] == "+" || chars[expIdx] == "-") {
                        expStr.append(chars[expIdx])
                        expIdx += 1
                    }
                    let digitStart = expIdx
                    while expIdx < chars.count && chars[expIdx].isNumber {
                        expStr.append(chars[expIdx])
                        expIdx += 1
                    }
                    if expIdx > digitStart {
                        numStr.append(expStr)
                        i = expIdx
                    }
                }
                guard let val = Double(numStr), val.isFinite else { throw SFMathError("数字格式无效") }
                if case .number? = tokens.last { throw SFMathError("数字之间缺少运算符") }
                tokens.append(.number(val))
                continue
            }
            if c == "π" {
                tokens.append(.ident("pi"))
                i += 1
                continue
            }
            if c.isLetter {
                var ident = ""
                while i < chars.count && chars[i].isLetter && chars[i] != "π" {
                    ident.append(chars[i])
                    i += 1
                }
                tokens.append(.ident(ident.lowercased()))
                continue
            }
            switch c {
            case "+", "-", "*", "/", "^":
                tokens.append(.op(c))
            case "(":
                tokens.append(.lparen)
            case ")":
                tokens.append(.rparen)
            case "!":
                tokens.append(.factorial)
            case "%":
                tokens.append(.percent)
            default:
                throw SFMathError("不支持的字符：\(c)")
            }
            i += 1
        }
        return tokens
    }

    private static let functions: Set<String> = [
        "sin", "cos", "tan", "asin", "acos", "atan", "ln", "log", "sqrt", "abs", "exp"
    ]

    private static func insertImplicitMultiplication(_ tokens: [Token]) -> [Token] {
        guard tokens.count > 1 else { return tokens }
        var out: [Token] = []
        out.reserveCapacity(tokens.count + 4)
        for idx in 0..<tokens.count {
            if idx > 0 {
                let prev = tokens[idx - 1]
                let curr = tokens[idx]
                let prevEndsValue: Bool = {
                    switch prev {
                    case .number, .rparen, .factorial, .percent: return true
                    case .ident(let name): return !functions.contains(name)
                    default: return false
                    }
                }()
                let currStartsValue: Bool = {
                    switch curr {
                    case .number, .lparen, .ident: return true
                    default: return false
                    }
                }()
                if prevEndsValue && currStartsValue {
                    out.append(.op("*"))
                }
            }
            out.append(tokens[idx])
        }
        return out
    }

    private struct Parser {
        let tokens: [Token]
        let angleUnit: AngleUnit
        let ans: Double
        let x: Double?
        let allowN: Bool
        var index = 0
        var depth = 0

        mutating func parseExpression() throws -> Double {
            var left = try parseTerm()
            while index < tokens.count {
                if case .op(let c) = tokens[index], c == "+" || c == "-" {
                    index += 1
                    let right = try parseTerm()
                    left = (c == "+") ? (left + right) : (left - right)
                    guard left.isFinite else { throw SFMathError("结果超出数值范围") }
                } else {
                    break
                }
            }
            return left
        }

        mutating func parseTerm() throws -> Double {
            var left = try parseUnary()
            while index < tokens.count {
                if case .op(let c) = tokens[index], c == "*" || c == "/" {
                    index += 1
                    let right = try parseUnary()
                    if c == "/" {
                        guard abs(right) > 0 else { throw SFMathError("不能除以 0") }
                        left /= right
                    } else {
                        left *= right
                    }
                    guard left.isFinite else { throw SFMathError("结果超出数值范围") }
                } else {
                    break
                }
            }
            return left
        }

        mutating func parseUnary() throws -> Double {
            guard depth < 128 else { throw SFMathError("表达式嵌套过深") }
            depth += 1
            defer { depth -= 1 }
            if index < tokens.count, case .op(let c) = tokens[index], c == "+" || c == "-" {
                index += 1
                let val = try parseUnary()
                return (c == "-") ? -val : val
            }
            return try parsePower()
        }

        mutating func parsePower() throws -> Double {
            let base = try parsePostfix()
            if index < tokens.count, case .op("^") = tokens[index] {
                index += 1
                let exponent = try parseUnary()
                let result = pow(base, exponent)
                guard result.isFinite else { throw SFMathError("幂运算结果未定义") }
                return result
            }
            return base
        }

        mutating func parsePostfix() throws -> Double {
            var val = try parsePrimary()
            guard val.isFinite else { throw SFMathError("结果超出数值范围或未定义") }
            while index < tokens.count {
                switch tokens[index] {
                case .factorial:
                    index += 1
                    val = try Self.factorial(val)
                case .percent:
                    index += 1
                    val /= 100.0
                default:
                    return val
                }
            }
            return val
        }

        mutating func parsePrimary() throws -> Double {
            guard depth < 128 else { throw SFMathError("表达式嵌套过深") }
            depth += 1
            defer { depth -= 1 }
            guard index < tokens.count else { throw SFMathError("表达式不完整") }
            switch tokens[index] {
            case .number(let n):
                index += 1
                return n
            case .lparen:
                index += 1
                let val = try parseExpression()
                if index < tokens.count, case .rparen = tokens[index] {
                    index += 1
                } else {
                    throw SFMathError("缺少右括号 )")
                }
                return val
            case .ident(let name):
                index += 1
                switch name {
                case "pi": return .pi
                case "e": return M_E
                case "ans": return ans
                case "x", "n":
                    guard let x, name == "x" || allowN else {
                        throw SFMathError(name == "x" ? "含未知数 x，请切至「工作台」" : "未知变量：" + name)
                    }
                    return x
                default:
                    guard functions.contains(name) else {
                        throw SFMathError("未知符号：\(name)")
                    }
                    let arg: Double
                    if index < tokens.count, case .lparen = tokens[index] {
                        index += 1
                        arg = try parseExpression()
                        if index < tokens.count, case .rparen = tokens[index] {
                            index += 1
                        } else {
                            throw SFMathError("缺少右括号 )")
                        }
                    } else {
                        arg = try parsePrimary()
                    }
                    guard arg.isFinite else { throw SFMathError("函数参数超出数值范围") }
                    return try applyFunction(name, to: arg)
                }
            default:
                throw SFMathError("表达式语法错误")
            }
        }

        private func applyFunction(_ name: String, to arg: Double) throws -> Double {
            // Reduce degrees before conversion so exact quadrants stay exact even for large angles.
            let degrees: Double? = angleUnit == .deg ? arg.remainder(dividingBy: 360) : nil
            let radians = degrees.map { $0 * (.pi / 180) } ?? arg
            let invScale: Double = (angleUnit == .deg) ? (180.0 / .pi) : 1.0
            switch name {
            case "sin":
                if let degrees, abs(degrees) == 180 { return 0 }
                return sin(radians)
            case "cos":
                if let degrees, abs(degrees) == 90 { return 0 }
                return cos(radians)
            case "tan":
                if let degrees {
                    if abs(degrees) == 90 { throw SFMathError("tan 在此处未定义") }
                    if abs(degrees) == 180 { return 0 }
                } else if abs(radians.remainder(dividingBy: .pi)) == .pi / 2 {
                    throw SFMathError("tan 在此处未定义")
                }
                return tan(radians)
            case "asin":
                guard arg >= -1 && arg <= 1 else { throw SFMathError("asin 定义域为 [-1, 1]") }
                return asin(arg) * invScale
            case "acos":
                guard arg >= -1 && arg <= 1 else { throw SFMathError("acos 定义域为 [-1, 1]") }
                return acos(arg) * invScale
            case "atan": return atan(arg) * invScale
            case "ln":
                guard arg > 0 else { throw SFMathError("ln 参数须 > 0") }
                return log(arg)
            case "log":
                guard arg > 0 else { throw SFMathError("log 参数须 > 0") }
                return log10(arg)
            case "sqrt":
                guard arg >= 0 else { throw SFMathError("平方根参数须 ≥ 0") }
                return sqrt(arg)
            case "abs": return abs(arg)
            case "exp": return exp(arg)
            default: throw SFMathError("未知函数：\(name)")
            }
        }

        private static func factorial(_ n: Double) throws -> Double {
            guard n >= 0, n <= 170, n.rounded() == n else {
                throw SFMathError("阶乘仅支持 0–170 的整数")
            }
            if n <= 1 { return 1 }
            var acc = 1.0
            var k = 2
            while k <= Int(n) {
                acc *= Double(k)
                k += 1
            }
            return acc
        }
    }
}

/// Pure UIKit floating scientific calculator matching Android `CalculatorSheet` keypad layout:
/// live expression preview, DEG/RAD switch, history chips, scientific function rows,
/// 0–9 numeric keypad, and one-tap formula insertion / jump to Calculus Workbench.
public final class ScientificCalculatorView: UIView {
    public var onInsertFormula: ((SFFormulaItem) -> Void)?
    public var onOpenWorkbench: ((String) -> Void)?

    public var guideTargets: [UIView] { [tabSeg, calcFooterBar] }
    private let tabSeg = UISegmentedControl(items: ["计算", "方程", "取值表", "矩阵", "专项"])
    private let calcContainer = UIStackView()
    private let eqPanel = CalcEquationSolverPanelView()
    private let tablePanel = CalcTablePanelView()
    private let matrixPanel = CalcMatrixPanelView()
    private let specialPanel = CalcSpecialPanelView()

    private let angleSeg = UISegmentedControl(items: ["DEG", "RAD"])
    private let historyScroll = UIScrollView()
    private let historyStack = UIStackView()
    private let expressionField = UITextField()
    private let resultLabel = UILabel()

    private var lastAnswer: Double = 0
    private var committed = false
    private var historySeq = 0
    private var historyItems: [(id: Int, expr: String, result: String, value: Double)] = []

    public override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        setupUI()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    private let sciGridContainer = UIStackView()
    private let sciToggleBtn = SFDesignTokens.button()
    private let historyWrap = UIView()
    private let historyFadeMask = CAGradientLayer()
    private let calcFooterBar = UIView()
    private var calculatorBottom: NSLayoutConstraint?
    private var panelBottom: NSLayoutConstraint?
    private let keyHaptic = UIImpactFeedbackGenerator(style: .light)
    private var sciCollapsed = false

    private func setupUI() {
        // 1. Top compact control bar (30 pt): DEG/RAD + f(x) collapse toggle + 求导/绘图 capsule
        angleSeg.selectedSegmentIndex = 0
        angleSeg.accessibilityLabel = "角度单位"
        angleSeg.heightAnchor.constraint(equalToConstant: 28).isActive = true
        angleSeg.widthAnchor.constraint(equalToConstant: 92).isActive = true
        angleSeg.addAction(UIAction { [weak self] _ in
            self?.committed = false
            self?.refreshPreview()
        }, for: .valueChanged)

        var sciCfg = UIButton.Configuration.filled()
        sciCfg.title = "f(x) ▾"
        sciCfg.cornerStyle = .capsule
        sciCfg.baseBackgroundColor = UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? .tertiarySystemFill
                : UIColor(red: 0.937, green: 0.945, blue: 0.953, alpha: 1.0)
        }
        sciCfg.baseForegroundColor = .secondaryLabel
        sciCfg.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 10, bottom: 4, trailing: 10)
        sciCfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attr in
            var copy = attr
            copy.font = .systemFont(ofSize: 12, weight: .semibold)
            return copy
        }
        sciToggleBtn.configuration = sciCfg
        sciToggleBtn.heightAnchor.constraint(equalToConstant: 28).isActive = true
        sciToggleBtn.accessibilityLabel = "展开或收起科学函数区"
        sciToggleBtn.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.sciCollapsed.toggle()
            self.sciGridContainer.isHidden = self.sciCollapsed
            var next = self.sciToggleBtn.configuration
            next?.title = self.sciCollapsed ? "f(x) ▴" : "f(x) ▾"
            self.sciToggleBtn.configuration = next
        }, for: .touchUpInside)

        let workbenchBtn = SFDesignTokens.button()
        var wbCfg = UIButton.Configuration.filled()
        wbCfg.title = "求导 / 绘图"
        wbCfg.image = UIImage(systemName: "chart.xyaxis.line", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold))
        wbCfg.imagePadding = 4
        wbCfg.cornerStyle = .capsule
        wbCfg.baseBackgroundColor = UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? SFDesignTokens.selectionFill.resolvedColor(with: traits)
                : UIColor(red: 0.910, green: 0.937, blue: 0.980, alpha: 1.0)
        }
        wbCfg.baseForegroundColor = UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? .white
                : UIColor(red: 0.114, green: 0.153, blue: 0.231, alpha: 1.0)
        }
        wbCfg.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 10, bottom: 4, trailing: 10)
        wbCfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attr in
            var copy = attr
            copy.font = .systemFont(ofSize: 12, weight: .semibold)
            return copy
        }
        workbenchBtn.configuration = wbCfg
        workbenchBtn.heightAnchor.constraint(equalToConstant: 28).isActive = true
        workbenchBtn.accessibilityLabel = "打开求导与绘图工作台"
        workbenchBtn.addAction(UIAction { [weak self] _ in
            let expr = self?.expressionField.text ?? ""
            self?.onOpenWorkbench?(expr)
        }, for: .touchUpInside)

        let modeBar = UIStackView(arrangedSubviews: [angleSeg, sciToggleBtn, UIView(), workbenchBtn])
        modeBar.alignment = .center
        modeBar.spacing = 6
        modeBar.heightAnchor.constraint(equalToConstant: 30).isActive = true

        // 2. Paper micro-grid recessed display card
        let displayCard = CalcMicroGridDisplayView()

        historyWrap.translatesAutoresizingMaskIntoConstraints = false
        let historyHeight = historyWrap.heightAnchor.constraint(equalToConstant: 28)
        historyHeight.priority = UILayoutPriority(999)
        historyHeight.isActive = true
        historyWrap.isHidden = true
        historyScroll.showsHorizontalScrollIndicator = true
        historyScroll.translatesAutoresizingMaskIntoConstraints = false
        historyWrap.addSubview(historyScroll)
        historyStack.axis = .horizontal
        historyStack.spacing = 6
        historyStack.alignment = .center
        historyStack.translatesAutoresizingMaskIntoConstraints = false
        historyScroll.addSubview(historyStack)
        historyFadeMask.startPoint = CGPoint(x: 0, y: 0.5)
        historyFadeMask.endPoint = CGPoint(x: 1, y: 0.5)
        historyFadeMask.colors = [UIColor.black.cgColor, UIColor.black.cgColor, UIColor.clear.cgColor]

        expressionField.placeholder = "输入算式或点击下方按键"
        expressionField.font = .monospacedSystemFont(ofSize: 17, weight: .medium)
        expressionField.textColor = .secondaryLabel
        expressionField.textAlignment = .right
        expressionField.autocapitalizationType = .none
        expressionField.autocorrectionType = .no
        expressionField.accessibilityLabel = "计算表达式"
        expressionField.inputView = UIView()
        let toolbar = UIToolbar()
        toolbar.sizeToFit()
        toolbar.items = [
            UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil),
            UIBarButtonItem(title: "收起键盘", style: .done, target: self, action: #selector(dismissKeyboard))
        ]
        expressionField.inputAccessoryView = toolbar
        expressionField.addAction(UIAction { [weak self] _ in
            self?.committed = false
            self?.refreshPreview()
        }, for: .editingChanged)

        resultLabel.text = "0"
        resultLabel.font = .monospacedDigitSystemFont(ofSize: 30, weight: .bold)
        resultLabel.textColor = UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? .label
                : UIColor(red: 0.114, green: 0.153, blue: 0.231, alpha: 1.0)
        }
        resultLabel.textAlignment = .right
        resultLabel.adjustsFontSizeToFitWidth = true
        resultLabel.minimumScaleFactor = 0.55
        resultLabel.accessibilityHint = "轻点两下复制计算结果"
        resultLabel.accessibilityTraits.insert(.button)
        resultLabel.isUserInteractionEnabled = true
        resultLabel.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(copyResultTap)))

        let displayStack = UIStackView(arrangedSubviews: [historyWrap, expressionField, resultLabel])
        displayStack.axis = .vertical
        displayStack.spacing = 4
        displayStack.translatesAutoresizingMaskIntoConstraints = false
        displayCard.addSubview(displayStack)
        NSLayoutConstraint.activate([
            displayStack.topAnchor.constraint(equalTo: displayCard.topAnchor, constant: 10),
            displayStack.bottomAnchor.constraint(equalTo: displayCard.bottomAnchor, constant: -12),
            displayStack.leadingAnchor.constraint(equalTo: displayCard.leadingAnchor, constant: 14),
            displayStack.trailingAnchor.constraint(equalTo: displayCard.trailingAnchor, constant: -14),

            historyScroll.topAnchor.constraint(equalTo: historyWrap.topAnchor),
            historyScroll.bottomAnchor.constraint(equalTo: historyWrap.bottomAnchor),
            historyScroll.leadingAnchor.constraint(equalTo: historyWrap.leadingAnchor),
            historyScroll.trailingAnchor.constraint(equalTo: historyWrap.trailingAnchor),
            historyStack.topAnchor.constraint(equalTo: historyScroll.contentLayoutGuide.topAnchor),
            historyStack.bottomAnchor.constraint(equalTo: historyScroll.contentLayoutGuide.bottomAnchor),
            historyStack.leadingAnchor.constraint(equalTo: historyScroll.contentLayoutGuide.leadingAnchor),
            historyStack.trailingAnchor.constraint(equalTo: historyScroll.contentLayoutGuide.trailingAnchor, constant: -14),
            historyStack.heightAnchor.constraint(equalTo: historyScroll.frameLayoutGuide.heightAnchor),

            expressionField.heightAnchor.constraint(greaterThanOrEqualToConstant: 26),
            resultLabel.heightAnchor.constraint(greaterThanOrEqualToConstant: 38)
        ])

        // 3. Collapsible scientific function keypad (4×5, 44 pt, calm gray)
        let sciRows: [[String]] = [
            ["sin(", "cos(", "tan(", "ln(", "log("],
            ["asin(", "acos(", "atan(", "√(", "x²"],
            ["π", "e", "^", "(", ")"],
            ["x", "!", "abs(", "%", "exp("]
        ]
        sciGridContainer.axis = .vertical
        sciGridContainer.spacing = 5
        for row in sciRows {
            sciGridContainer.addArrangedSubview(makeKeyRow(row, height: 44, isScientific: true))
        }
        let sciSep = UIView()
        sciSep.backgroundColor = SFDesignTokens.hairlineBorder
        sciSep.heightAnchor.constraint(equalToConstant: 0.5).isActive = true
        sciGridContainer.addArrangedSubview(UIView.spacer(height: 5))
        sciGridContainer.addArrangedSubview(sciSep)

        // 4. Primary numeric & operator keypad (4×5, 44 pt, row 4 has double-wide "0")
        let numRows: [[String]] = [
            ["7", "8", "9", "⌫", "AC"],
            ["4", "5", "6", "×", "÷"],
            ["1", "2", "3", "+", "−"]
        ]
        let numGrid = UIStackView()
        numGrid.axis = .vertical
        numGrid.spacing = 6
        for row in numRows {
            numGrid.addArrangedSubview(makeKeyRow(row, height: 44, isScientific: false))
        }
        numGrid.addArrangedSubview(makeLastNumericRow())

        // Fixed bottom dual-capsule bar (复制结果 + 插公式到画布)
        buildCalcFooterBar()

        tabSeg.selectedSegmentIndex = 0
        tabSeg.backgroundColor = UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? .tertiarySystemFill
                : UIColor(red: 0.918, green: 0.925, blue: 0.914, alpha: 1.0)
        }
        tabSeg.selectedSegmentTintColor = UIColor { traits in
            traits.userInterfaceStyle == .dark ? .secondarySystemGroupedBackground : .white
        }
        tabSeg.setTitleTextAttributes([
            .foregroundColor: UIColor { traits in
                traits.userInterfaceStyle == .dark
                    ? .white
                    : UIColor(red: 0.114, green: 0.153, blue: 0.231, alpha: 1.0)
            },
            .font: UIFont.systemFont(ofSize: 13, weight: .semibold)
        ], for: .selected)
        tabSeg.setTitleTextAttributes([
            .foregroundColor: UIColor.secondaryLabel,
            .font: UIFont.systemFont(ofSize: 13, weight: .medium)
        ], for: .normal)
        tabSeg.heightAnchor.constraint(equalToConstant: 34).isActive = true
        tabSeg.accessibilityLabel = "计算器模式"
        tabSeg.addAction(UIAction { [weak self] _ in self?.switchTab() }, for: .valueChanged)

        eqPanel.onInsertFormula = { [weak self] item in self?.onInsertFormula?(item) }
        tablePanel.onPlotRequested = { [weak self] expr in self?.onOpenWorkbench?(expr) }
        tablePanel.onInsertFormula = { [weak self] item in self?.onInsertFormula?(item) }
        matrixPanel.onInsertFormula = { [weak self] item in self?.onInsertFormula?(item) }
        specialPanel.onPlotRequested = { [weak self] expr in self?.onOpenWorkbench?(expr) }

        calcContainer.axis = .vertical
        calcContainer.spacing = 8
        calcContainer.translatesAutoresizingMaskIntoConstraints = false
        calcContainer.addArrangedSubview(modeBar)
        calcContainer.addArrangedSubview(displayCard)
        calcContainer.addArrangedSubview(sciGridContainer)
        calcContainer.addArrangedSubview(numGrid)

        let calcScroll = UIScrollView()
        calcScroll.keyboardDismissMode = .interactive
        calcScroll.showsVerticalScrollIndicator = false
        calcScroll.translatesAutoresizingMaskIntoConstraints = false
        calcScroll.addSubview(calcContainer)
        NSLayoutConstraint.activate([
            calcContainer.topAnchor.constraint(equalTo: calcScroll.contentLayoutGuide.topAnchor),
            calcContainer.bottomAnchor.constraint(equalTo: calcScroll.contentLayoutGuide.bottomAnchor, constant: -6),
            calcContainer.leadingAnchor.constraint(equalTo: calcScroll.contentLayoutGuide.leadingAnchor),
            calcContainer.trailingAnchor.constraint(equalTo: calcScroll.contentLayoutGuide.trailingAnchor),
            calcContainer.widthAnchor.constraint(equalTo: calcScroll.frameLayoutGuide.widthAnchor)
        ])

        let contentStack = UIStackView(arrangedSubviews: [calcScroll, eqPanel, tablePanel, matrixPanel, specialPanel])
        contentStack.axis = .vertical
        contentStack.translatesAutoresizingMaskIntoConstraints = false

        tabSeg.translatesAutoresizingMaskIntoConstraints = false
        addSubview(tabSeg)
        addSubview(contentStack)
        addSubview(calcFooterBar)
        calculatorBottom = contentStack.bottomAnchor.constraint(equalTo: calcFooterBar.topAnchor)
        panelBottom = contentStack.bottomAnchor.constraint(equalTo: keyboardLayoutGuide.topAnchor)

        NSLayoutConstraint.activate([
            tabSeg.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor, constant: 10),
            tabSeg.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: 12),
            tabSeg.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -12),

            contentStack.topAnchor.constraint(equalTo: tabSeg.bottomAnchor, constant: 10),
            contentStack.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: 12),
            contentStack.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -12),

            calcFooterBar.leadingAnchor.constraint(equalTo: leadingAnchor),
            calcFooterBar.trailingAnchor.constraint(equalTo: trailingAnchor),
            calcFooterBar.bottomAnchor.constraint(equalTo: keyboardLayoutGuide.topAnchor)
        ])
        switchTab()
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        let w = historyWrap.bounds.width
        if w > 24 {
            historyFadeMask.frame = historyWrap.bounds
            let fadeStart = NSNumber(value: Float(max(0.5, (w - 14) / w)))
            historyFadeMask.locations = [0, fadeStart, 1]
            historyWrap.layer.mask = historyFadeMask
        }
    }

    @objc private func dismissKeyboard() { endEditing(true) }

    @objc private func copyResultTap() {
        let text = resultLabel.text ?? ""
        let number = text.hasPrefix("= ") ? String(text.dropFirst(2)) : text
        guard let value = Double(number), value.isFinite else { return }
        UIPasteboard.general.string = number
        keyHaptic.impactOccurred()
        UIAccessibility.post(notification: .announcement, argument: "已复制计算结果")
    }

    private func buildCalcFooterBar() {
        calcFooterBar.translatesAutoresizingMaskIntoConstraints = false
        let sep = UIView()
        sep.backgroundColor = SFDesignTokens.hairlineBorder
        sep.translatesAutoresizingMaskIntoConstraints = false
        calcFooterBar.addSubview(sep)

        let copyBtn = SFDesignTokens.button()
        var cCfg = UIButton.Configuration.filled()
        cCfg.title = "复制结果"
        cCfg.image = UIImage(systemName: "doc.on.doc", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold))
        cCfg.imagePadding = 5
        cCfg.cornerStyle = .capsule
        cCfg.baseBackgroundColor = UIColor { traits in
            traits.userInterfaceStyle == .dark ? .tertiarySystemFill : UIColor(red: 0.925, green: 0.933, blue: 0.922, alpha: 1)
        }
        cCfg.baseForegroundColor = .label
        cCfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attr in
            var copy = attr
            copy.font = .systemFont(ofSize: 13, weight: .semibold)
            return copy
        }
        copyBtn.configuration = cCfg
        copyBtn.heightAnchor.constraint(equalToConstant: 38).isActive = true
        copyBtn.addAction(UIAction { [weak self] _ in self?.copyResultTap() }, for: .touchUpInside)

        let insertBtn = SFDesignTokens.button()
        var iCfg = UIButton.Configuration.filled()
        iCfg.title = "插公式到画布"
        iCfg.image = UIImage(systemName: "function", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold))
        iCfg.imagePadding = 5
        iCfg.cornerStyle = .capsule
        iCfg.baseBackgroundColor = SFDesignTokens.actionFill
        iCfg.baseForegroundColor = SFDesignTokens.onActionFill
        iCfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attr in
            var copy = attr
            copy.font = .systemFont(ofSize: 13, weight: .semibold)
            return copy
        }
        insertBtn.configuration = iCfg
        insertBtn.heightAnchor.constraint(equalToConstant: 38).isActive = true
        insertBtn.addAction(UIAction { [weak self] _ in self?.handleKey("插公式") }, for: .touchUpInside)

        let row = UIStackView(arrangedSubviews: [copyBtn, insertBtn])
        row.axis = .horizontal
        row.spacing = 8
        row.distribution = .fillEqually
        row.translatesAutoresizingMaskIntoConstraints = false
        calcFooterBar.addSubview(row)

        NSLayoutConstraint.activate([
            sep.topAnchor.constraint(equalTo: calcFooterBar.topAnchor),
            sep.leadingAnchor.constraint(equalTo: calcFooterBar.leadingAnchor),
            sep.trailingAnchor.constraint(equalTo: calcFooterBar.trailingAnchor),
            sep.heightAnchor.constraint(equalToConstant: 0.5),

            row.topAnchor.constraint(equalTo: sep.bottomAnchor, constant: 8),
            row.leadingAnchor.constraint(equalTo: calcFooterBar.leadingAnchor, constant: 12),
            row.trailingAnchor.constraint(equalTo: calcFooterBar.trailingAnchor, constant: -12),
            row.bottomAnchor.constraint(equalTo: calcFooterBar.bottomAnchor, constant: -10)
        ])
    }

    private func switchTab() {
        endEditing(true)
        let idx = tabSeg.selectedSegmentIndex
        if let calcScroll = calcContainer.superview {
            calcScroll.isHidden = (idx != 0)
        }
        calcFooterBar.isHidden = (idx != 0)
        let inactive = idx == 0 ? panelBottom : calculatorBottom
        let active = idx == 0 ? calculatorBottom : panelBottom
        inactive?.isActive = false
        active?.isActive = true
        eqPanel.isHidden = (idx != 1)
        tablePanel.isHidden = (idx != 2)
        matrixPanel.isHidden = (idx != 3)
        specialPanel.isHidden = (idx != 4)
    }

    private func makeLastNumericRow() -> UIStackView {
        let row = UIStackView()
        row.axis = .horizontal
        row.spacing = 6
        row.distribution = .fill
        let zeroBtn = makeCalcKeyButton("0", height: 44, isScientific: false)
        let dotBtn = makeCalcKeyButton(".", height: 44, isScientific: false)
        let ansBtn = makeCalcKeyButton("Ans", height: 44, isScientific: false)
        let eqBtn = makeCalcKeyButton("=", height: 44, isScientific: false)
        row.addArrangedSubview(zeroBtn)
        row.addArrangedSubview(dotBtn)
        row.addArrangedSubview(ansBtn)
        row.addArrangedSubview(eqBtn)
        // 0 spans 2 columns (2:1:1:1 ratio matching 5-column rows above)
        dotBtn.widthAnchor.constraint(equalTo: ansBtn.widthAnchor).isActive = true
        ansBtn.widthAnchor.constraint(equalTo: eqBtn.widthAnchor).isActive = true
        zeroBtn.widthAnchor.constraint(equalTo: dotBtn.widthAnchor, multiplier: 2, constant: 6).isActive = true
        return row
    }

    private func makeKeyRow(_ keys: [String], height: CGFloat, isScientific: Bool) -> UIStackView {
        let row = UIStackView()
        row.axis = .horizontal
        row.spacing = isScientific ? 5 : 6
        row.distribution = .fillEqually
        for key in keys {
            row.addArrangedSubview(makeCalcKeyButton(key, height: height, isScientific: isScientific))
        }
        return row
    }

    private func makeCalcKeyButton(_ key: String, height: CGFloat, isScientific: Bool) -> UIButton {
        let btn = SFDesignTokens.button()
        btn.setTitle(key, for: .normal)
        btn.layer.cornerRadius = isScientific ? 10 : 12
        btn.layer.cornerCurve = .continuous
        btn.heightAnchor.constraint(equalToConstant: height).isActive = true
        btn.titleLabel?.adjustsFontSizeToFitWidth = true
        btn.titleLabel?.minimumScaleFactor = 0.72
        btn.accessibilityLabel = {
            switch key {
            case "⌫": return "退格"
            case "AC": return "清空"
            case "=": return "等于"
            case "√(": return "平方根"
            case "x²": return "平方"
            case "π": return "圆周率派"
            case "Ans": return "上次结果"
            default: return key
            }
        }()

        let isDigit = !isScientific && key.count == 1 && (key.first!.isNumber || key == ".")
        let isOp = ["+", "−", "×", "÷"].contains(key)
        let isFn = ["⌫", "AC", "Ans"].contains(key)

        if isScientific {
            btn.backgroundColor = SFDesignTokens.recessed
            btn.setTitleColor(.label, for: .normal)
            btn.titleLabel?.font = .systemFont(ofSize: 13, weight: .medium)
        } else if key == "=" {
            btn.backgroundColor = SFDesignTokens.actionFill
            btn.setTitleColor(SFDesignTokens.onActionFill, for: .normal)
            btn.titleLabel?.font = .systemFont(ofSize: 20, weight: .bold)
        } else if isOp {
            btn.backgroundColor = SFDesignTokens.selectionFill
            btn.setTitleColor(.label, for: .normal)
            btn.titleLabel?.font = .systemFont(ofSize: 19, weight: .semibold)
        } else if isFn {
            btn.backgroundColor = SFDesignTokens.recessed
            btn.setTitleColor(key == "AC" ? UIColor(red: 0.788, green: 0.357, blue: 0.282, alpha: 1.0) : .label, for: .normal)
            btn.titleLabel?.font = .systemFont(ofSize: key == "Ans" ? 13 : 16, weight: .semibold)
        } else if isDigit {
            btn.backgroundColor = SFDesignTokens.surfaceElevated
            btn.setTitleColor(.label, for: .normal)
            btn.titleLabel?.font = .monospacedDigitSystemFont(ofSize: 18, weight: .semibold)
            SFDesignTokens.setBorder(btn)
        } else {
            btn.backgroundColor = SFDesignTokens.recessed
            btn.setTitleColor(.label, for: .normal)
            btn.titleLabel?.font = .systemFont(ofSize: 15, weight: .medium)
        }

        SFDesignTokens.applyNoPlatterHover(to: btn)
        btn.addAction(UIAction { [weak self, weak btn] _ in
            self?.keyHaptic.impactOccurred()
            if let btn, !UIAccessibility.isReduceMotionEnabled {
                UIView.animate(withDuration: 0.08, animations: {
                    btn.transform = CGAffineTransform(scaleX: 0.96, y: 0.96)
                }) { _ in
                    UIView.animate(withDuration: 0.08) { btn.transform = .identity }
                }
            }
            self?.handleKey(key)
        }, for: .touchUpInside)
        return btn
    }

    private func handleKey(_ key: String) {
        switch key {
        case "AC":
            expressionField.text = ""
            resultLabel.text = "0"
            resultLabel.textColor = SFDesignTokens.accent
            committed = false
        case "⌫":
            if expressionField.isFirstResponder {
                expressionField.deleteBackward()
                committed = false
                refreshPreview()
                return
            }
            var text = expressionField.text ?? ""
            if !text.isEmpty {
                let funcs = ["asin(", "acos(", "atan(", "sqrt(", "abs(", "exp(", "sin(", "cos(", "tan(", "log(", "ln(", "Ans", "√("]
                if let matched = funcs.first(where: { text.hasSuffix($0) }) {
                    text.removeLast(matched.count)
                } else {
                    text.removeLast()
                }
            }
            expressionField.text = text
            committed = false
            refreshPreview()
        case "=":
            commitEvaluation()
        case "插公式":
            let expr = (expressionField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !expr.isEmpty else { return }
            let unit = ScientificExpressionEvaluator.AngleUnit(rawValue: angleSeg.selectedSegmentIndex) ?? .deg
            let latex: String
            let expanded = expandHistoryRefs(in: expr)
            if committed {
                latex = ScientificExpressionEvaluator.toDisplayLatex(expanded, result: ScientificExpressionEvaluator.formatNumber(lastAnswer))
            } else if case .success(let val) = ScientificExpressionEvaluator.evaluate(expanded, angleUnit: unit, ans: lastAnswer) {
                latex = ScientificExpressionEvaluator.toDisplayLatex(expanded, result: ScientificExpressionEvaluator.formatNumber(val))
            } else {
                latex = expr
            }
            onInsertFormula?(SFFormulaItem(worldRect: CGRect(x: 120, y: 200, width: 380, height: 72), latex: latex, fontSize: 32))
        case "x²":
            appendToken("^2")
        default:
            appendToken(key)
        }
    }

    private func appendToken(_ token: String) {
        let isBinaryOp = ["+", "−", "×", "÷", "^", "!", "^2", "%"].contains(token)
        if committed {
            expressionField.text = isBinaryOp ? "Ans" : ""
            committed = false
        }
        if expressionField.isFirstResponder, let range = expressionField.selectedTextRange {
            expressionField.replace(range, withText: token)
        } else {
            expressionField.text = (expressionField.text ?? "") + token
        }
        refreshPreview()
    }

    private func containsVariableX(_ expr: String) -> Bool {
        let stripped = expr.lowercased().replacingOccurrences(of: "exp", with: "")
        return stripped.contains("x")
    }

    private func expandHistoryRefs(in raw: String) -> String {
        guard raw.contains("#"), raw.utf8.count <= 16384 else { return raw }
        var output = ""
        var rest = raw[...]
        while let hash = rest.firstIndex(of: "#") {
            output += rest[..<hash]
            rest = rest[rest.index(after: hash)...]
            let digits = rest.prefix(while: { $0.isNumber })
            guard let id = Int(digits), let item = historyItems.first(where: { $0.id == id }) else { return raw }
            output += "(\(item.value))"
            rest = rest.dropFirst(digits.count)
        }
        return output + String(rest)
    }

    private func refreshPreview() {
        let expr = (expressionField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !expr.isEmpty else {
            resultLabel.text = "0"
            resultLabel.textColor = SFDesignTokens.accent
            return
        }
        if containsVariableX(expr) {
            resultLabel.text = "含 x · 点「求导 / 绘图」"
            resultLabel.textColor = .secondaryLabel
            return
        }
        let unit = ScientificExpressionEvaluator.AngleUnit(rawValue: angleSeg.selectedSegmentIndex) ?? .deg
        switch ScientificExpressionEvaluator.evaluate(expandHistoryRefs(in: expr), angleUnit: unit, ans: lastAnswer) {
        case .success(let val):
            resultLabel.text = "= \(ScientificExpressionEvaluator.formatNumber(val))"
            resultLabel.textColor = SFDesignTokens.accent
        case .failure:
            resultLabel.text = "…"
            resultLabel.textColor = .secondaryLabel
        }
    }

    private func commitEvaluation() {
        let expr = (expressionField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !expr.isEmpty else { return }
        if containsVariableX(expr) {
            onOpenWorkbench?(expr)
            return
        }
        let unit = ScientificExpressionEvaluator.AngleUnit(rawValue: angleSeg.selectedSegmentIndex) ?? .deg
        switch ScientificExpressionEvaluator.evaluate(expandHistoryRefs(in: expr), angleUnit: unit, ans: lastAnswer) {
        case .success(let val):
            let formatted = ScientificExpressionEvaluator.formatNumber(val)
            lastAnswer = val
            committed = true
            resultLabel.text = formatted
            resultLabel.textColor = SFDesignTokens.accent
            pushHistory(expr: expr, result: formatted)
        case .failure(let err):
            resultLabel.text = err.message
            resultLabel.textColor = SFDesignTokens.accentRose
        }
    }

    private func pushHistory(expr: String, result: String) {
        historySeq += 1
        historyItems.insert((historySeq, expr, result, lastAnswer), at: 0)
        if historyItems.count > 12 {
            historyItems = Array(historyItems.prefix(12))
        }
        historyStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for item in historyItems {
            let chip = SFDesignTokens.button()
            chip.setTitle("#\(item.id) \(item.expr) = \(item.result)", for: .normal)
            chip.titleLabel?.font = .monospacedSystemFont(ofSize: 11, weight: .medium)
            chip.setTitleColor(.secondaryLabel, for: .normal)
            chip.backgroundColor = traitCollection.userInterfaceStyle == .dark ? .tertiarySystemFill : UIColor(red: 0.937, green: 0.945, blue: 0.953, alpha: 1.0)
            chip.layer.cornerRadius = 12
            chip.layer.cornerCurve = .continuous
            chip.heightAnchor.constraint(equalToConstant: 24).isActive = true
            chip.contentEdgeInsets = UIEdgeInsets(top: 0, left: 9, bottom: 0, right: 9)
            chip.accessibilityLabel = "历史记录 \(item.id)：\(item.expr) 等于 \(item.result)"
            chip.addAction(UIAction { [weak self] _ in
                self?.expressionField.text = item.expr
                self?.committed = false
                self?.refreshPreview()
            }, for: .touchUpInside)
            chip.menu = UIMenu(children: [
                UIAction(title: "回填表达式") { [weak self] _ in
                    self?.expressionField.text = item.expr
                    self?.committed = false
                    self?.refreshPreview()
                },
                UIAction(title: "插入引用 #\(item.id)") { [weak self] _ in
                    guard let self = self else { return }
                    self.expressionField.text = (self.expressionField.text ?? "") + "#\(item.id)"
                    self.committed = false
                    self.refreshPreview()
                }
            ])
            historyStack.addArrangedSubview(chip)
        }
        historyWrap.isHidden = historyItems.isEmpty
    }
}

private extension UIView {
    static func spacer(height: CGFloat) -> UIView {
        let v = UIView()
        v.heightAnchor.constraint(equalToConstant: height).isActive = true
        return v
    }
}

private final class CalcMicroGridDisplayView: UIView {
    private let gridLayer = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerRadius = 14
        layer.cornerCurve = .continuous
        layer.borderWidth = 1
        clipsToBounds = true
        gridLayer.fillColor = UIColor.clear.cgColor
        gridLayer.lineWidth = 0.5
        layer.addSublayer(gridLayer)
        updateColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        updateColors()
    }

    private func updateColors() {
        let isDark = traitCollection.userInterfaceStyle == .dark
        backgroundColor = isDark
            ? UIColor(red: 0.11, green: 0.12, blue: 0.14, alpha: 1.0)
            : UIColor(red: 0.98, green: 0.984, blue: 0.976, alpha: 1.0)
        layer.borderColor = SFDesignTokens.hairlineBorder.resolvedColor(with: traitCollection).cgColor
        gridLayer.strokeColor = (isDark ? UIColor.white : UIColor(red: 0.847, green: 0.867, blue: 0.886, alpha: 1.0))
            .withAlphaComponent(isDark ? 0.08 : 0.40).cgColor
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let path = UIBezierPath()
        let step: CGFloat = 12
        var x: CGFloat = step
        while x < bounds.width {
            path.move(to: CGPoint(x: x, y: 0))
            path.addLine(to: CGPoint(x: x, y: bounds.height))
            x += step
        }
        var y: CGFloat = step
        while y < bounds.height {
            path.move(to: CGPoint(x: 0, y: y))
            path.addLine(to: CGPoint(x: bounds.width, y: y))
            y += step
        }
        gridLayer.path = path.cgPath
    }
}
