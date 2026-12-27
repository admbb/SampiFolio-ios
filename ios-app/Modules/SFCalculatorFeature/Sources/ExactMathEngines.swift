import Foundation

/// Exact rational arithmetic (`num / den`, GCD-reduced) mirroring Android `Rational` / `ExactMatrixEngine`.
public struct SFRational: Equatable, CustomStringConvertible {
    public let num: Int64
    public let den: Int64

    public static let zero = SFRational(0, 1)
    public static let one = SFRational(1, 1)

    public init(_ n: Int64, _ d: Int64 = 1) {
        if d == 0 || n == Int64.min || d == Int64.min {
            self.num = 0
            self.den = 0
            return
        }
        let sign: Int64 = d < 0 ? -1 : 1
        let nn = n * sign
        let dd = d * sign
        let g = Self.gcd(abs(nn), dd)
        self.num = g > 0 ? nn / g : nn
        self.den = g > 0 ? dd / g : dd
    }

    private static func gcd(_ a: Int64, _ b: Int64) -> Int64 {
        var x = a, y = b
        while y != 0 {
            let t = x % y
            x = y
            y = t
        }
        return x == 0 ? 1 : x
    }

    public static func parse(_ raw: String) -> SFRational? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, s.utf8.count <= 128 else { return nil }
        if let slash = s.firstIndex(of: "/") {
            guard let a = Int64(s[..<slash].trimmingCharacters(in: .whitespaces)),
                  let b = Int64(s[s.index(after: slash)...].trimmingCharacters(in: .whitespaces)),
                  a != Int64.min, b != Int64.min, b != 0 else { return nil }
            return SFRational(a, b)
        }
        if let i = Int64(s) { return i == Int64.min ? nil : SFRational(i, 1) }
        // Parse decimal digits exactly. Reject values outside the Int64 fraction
        // range instead of rounding them to a fixed number of decimal places.
        let parts = s.lowercased().split(separator: "e", omittingEmptySubsequences: false)
        guard parts.count <= 2, let exponent = Int(parts.count == 2 ? String(parts[1]) : "0"),
              (-128...128).contains(exponent) else { return nil }
        var digits = String(parts[0])
        let negative = digits.first == "-"
        if negative || digits.first == "+" { digits.removeFirst() }
        var scale = -exponent
        if let dot = digits.firstIndex(of: ".") {
            scale += digits.distance(from: dot, to: digits.endIndex) - 1
            digits.remove(at: dot)
        }
        guard !digits.isEmpty, digits.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        while scale > 0 && digits.last == "0" {
            digits.removeLast()
            scale -= 1
        }
        if digits.isEmpty { return .zero }
        guard let magnitude = Int64(digits) else { return nil }
        var result = SFRational(negative ? -magnitude : magnitude)
        let factor = scale > 0 ? SFRational(1, 10) : SFRational(10)
        for _ in 0..<abs(scale) {
            result = result * factor
            if result.den == 0 { return nil }
        }
        return result
    }

    public var isZero: Bool { den != 0 && num == 0 }
    public var decimal: Double { den == 0 ? .nan : Double(num) / Double(den) }

    public var description: String {
        if den == 0 { return "NaN" }
        return den == 1 ? "\(num)" : "\(num)/\(den)"
    }

    public static func + (l: SFRational, r: SFRational) -> SFRational {
        guard l.den != 0, r.den != 0 else { return SFRational(0, 0) }
        let common = gcd(l.den, r.den)
        let (n1, o1) = l.num.multipliedReportingOverflow(by: r.den / common)
        let (n2, o2) = r.num.multipliedReportingOverflow(by: l.den / common)
        let (nn, o3) = n1.addingReportingOverflow(n2)
        let (dd, o4) = l.den.multipliedReportingOverflow(by: r.den / common)
        if o1 || o2 || o3 || o4 || dd == 0 {
            return SFRational(0, 0)
        }
        return SFRational(nn, dd)
    }

    public static func - (l: SFRational, r: SFRational) -> SFRational {
        l + SFRational(-r.num, r.den)
    }

    public static func * (l: SFRational, r: SFRational) -> SFRational {
        let g1 = gcd(abs(l.num), abs(r.den))
        let g2 = gcd(abs(r.num), abs(l.den))
        let (nn, o1) = (l.num / g1).multipliedReportingOverflow(by: r.num / g2)
        let (dd, o2) = (l.den / g2).multipliedReportingOverflow(by: r.den / g1)
        if o1 || o2 || dd == 0 {
            return SFRational(0, 0)
        }
        return SFRational(nn, dd)
    }

    public static func / (l: SFRational, r: SFRational) -> SFRational {
        guard r.den != 0, !r.isZero else { return SFRational(0, 0) }
        return l * SFRational(r.den, r.num)
    }
}

/// Exact rational matrix engine supporting 2×2, 3×3, and 4×4 matrices.
public enum SFExactMatrixEngine {
    public typealias Matrix = [[SFRational]]

    private static func width(_ a: Matrix) -> Int? {
        guard let columns = a.first?.count, columns > 0,
              a.allSatisfy({ $0.count == columns }) else { return nil }
        return columns
    }

    static func isValid(_ a: Matrix) -> Bool {
        width(a) != nil && a.allSatisfy { row in row.allSatisfy { $0.den != 0 } }
    }

    public static func format(_ m: Matrix) -> String {
        m.map { row in
            "[ " + row.map(\.description).joined(separator: " ,  ") + " ]"
        }.joined(separator: "\n")
    }

    public static func transpose(_ a: Matrix) -> Matrix {
        let n = a.count
        guard let m = width(a) else { return [] }
        return (0..<m).map { j in (0..<n).map { i in a[i][j] } }
    }

    public static func add(_ a: Matrix, _ b: Matrix) -> Matrix {
        guard let columns = width(a), width(b) == columns, a.count == b.count else { return [] }
        return zip(a, b).map { zip($0, $1).map(+) }
    }

    public static func subtract(_ a: Matrix, _ b: Matrix) -> Matrix {
        guard let columns = width(a), width(b) == columns, a.count == b.count else { return [] }
        return zip(a, b).map { zip($0, $1).map(-) }
    }

    public static func scalarMultiply(_ a: Matrix, k: SFRational) -> Matrix {
        a.map { $0.map { $0 * k } }
    }

    public static func multiply(_ a: Matrix, _ b: Matrix) -> Matrix {
        let n = a.count
        guard let m = width(b), width(a) == b.count else { return [] }
        let p = b.count
        return (0..<n).map { i in
            (0..<m).map { j in
                (0..<p).reduce(.zero) { acc, k in acc + a[i][k] * b[k][j] }
            }
        }
    }

    public static func power(_ a: Matrix, exp: Int) -> Matrix? {
        let n = a.count
        guard width(a) == n, isValid(a), exp >= 0, exp <= 12 else { return nil }
        var result: Matrix = (0..<n).map { i in (0..<n).map { j in i == j ? .one : .zero } }
        var base = a
        var e = exp
        while e > 0 {
            if e & 1 == 1 { result = multiply(result, base) }
            e >>= 1
            if e > 0 { base = multiply(base, base) }
        }
        return isValid(result) ? result : nil
    }

    public static func rrefAndRank(_ a: Matrix) -> (rref: Matrix, rank: Int) {
        var mat = a
        let rows = mat.count
        guard let cols = width(a), isValid(a) else { return ([], 0) }
        var r = 0
        for c in 0..<cols where r < rows {
            guard let pivotRow = (r..<rows).first(where: { !mat[$0][c].isZero }) else { continue }
            mat.swapAt(r, pivotRow)
            let pivot = mat[r][c]
            mat[r] = mat[r].map { $0 / pivot }
            for i in 0..<rows where i != r && !mat[i][c].isZero {
                let factor = mat[i][c]
                for j in c..<cols {
                    mat[i][j] = mat[i][j] - factor * mat[r][j]
                }
            }
            guard isValid(mat) else { return ([], 0) }
            r += 1
        }
        return (mat, r)
    }

    public static func determinant(_ a: Matrix) -> SFRational {
        let n = a.count
        var mat = a
        guard width(a) == n, isValid(a) else { return SFRational(0, 0) }
        var sign: SFRational = .one
        var det: SFRational = .one
        for i in 0..<n {
            guard let pivotRow = (i..<n).first(where: { !mat[$0][i].isZero }) else { return .zero }
            if pivotRow != i {
                mat.swapAt(i, pivotRow)
                sign = sign * SFRational(-1)
            }
            let pivot = mat[i][i]
            det = det * pivot
            guard det.den != 0 else { return det }
            for r in (i + 1)..<n where !mat[r][i].isZero {
                let factor = mat[r][i] / pivot
                for c in i..<n {
                    mat[r][c] = mat[r][c] - factor * mat[i][c]
                }
            }
        }
        return sign * det
    }

    public static func inverse(_ a: Matrix) -> Matrix? {
        let n = a.count
        guard width(a) == n, isValid(a) else { return nil }
        let aug: Matrix = (0..<n).map { i in
            a[i] + (0..<n).map { j in i == j ? .one : .zero }
        }
        let (reduced, rank) = rrefAndRank(aug)
        // The identity half gives [A | I] full row rank even when A is singular.
        guard rank == n else { return nil }
        for i in 0..<n where reduced[i][i] != .one { return nil }
        for i in 0..<n {
            for j in 0..<n where i != j && !reduced[i][j].isZero { return nil }
        }
        return reduced.map { Array($0[n..<(2 * n)]) }
    }

    public static func adjugate(_ a: Matrix) -> Matrix? {
        let n = a.count
        guard n >= 2, width(a) == n, isValid(a) else { return nil }
        // Cofactors also work for singular matrices.
        let cofactors: Matrix = (0..<n).map { i in
            (0..<n).map { j in
                let minor: Matrix = (0..<n).compactMap { r in
                    r == i ? nil : (0..<n).compactMap { c in c == j ? nil : a[r][c] }
                }
                let s: SFRational = ((i + j) % 2 == 0) ? .one : SFRational(-1)
                return s * determinant(minor)
            }
        }
        return isValid(cofactors) ? transpose(cofactors) : nil
    }
}

/// High school / university special calculator modules (Complex, Vector, Sum/Prod, Binomial, Normal Φ,
/// Taylor, Linear Regression, Statistics, 3×3 Linear System) aligned with Android `HighSchoolCalcModule.kt`.
public enum SFHighSchoolCalcEngine {
    public static let operations: [(name: String, preset: String, hint: String)] = [
        ("复数+", "1,2;3,4", "a,b;c,d"),
        ("复数−", "1,2;3,4", "a,b;c,d"),
        ("复数×", "1,2;3,4", "a,b;c,d"),
        ("复数÷", "1,2;3,4", "a,b;c,d"),
        ("共轭", "1,2", "a,b"),
        ("极坐标", "1,2", "a,b → r,θ"),
        ("转直角", "2,pi/3", "r,θ(弧度)"),
        ("向量模", "1,2,3", "x,y,z"),
        ("点积", "1,2;3,4", "v1;v2"),
        ("叉积", "1,2,3;4,5,6", "v1;v2 (3维)"),
        ("夹角余弦", "1,2;3,4", "v1;v2"),
        ("∑", "x^2,1,10", "表达式,起点,终点"),
        ("∏", "x,1,6", "表达式,起点,终点"),
        ("二项概率", "10,0.5,3", "n,p,k"),
        ("Φ(z)", "1.96", "标准正态累积概率"),
        ("泰勒", "sin,5", "sin/cos/exp/ln(1+x),项数"),
        ("回归", "1,2;2,4;3,5", "x,y;x,y;..."),
        ("统计", "2,4,4,4,5,5,7,9", "逗号分隔数据"),
    ]

    public struct Output: Sendable {
        public let result: String
        public let detail: String
        public let plottableExpression: String?
    }

    public static func run(op: String, input: String) -> Output {
        guard input.utf8.count <= 16384 else { return Output(result: "输入过长", detail: "", plottableExpression: nil) }
        let raw = input
            .replacingOccurrences(of: "，", with: ",")
            .replacingOccurrences(of: "；", with: ";")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        func parseNums(_ s: String) -> [Double] {
            var values: [Double] = []
            for part in s.split(separator: ",", omittingEmptySubsequences: false) {
                guard let value = try? ScientificExpressionEvaluator.evaluate(String(part), isDegrees: false, ans: 0) else { return [] }
                values.append(value)
            }
            return values
        }
        func parsePairs(_ s: String) -> [[Double]] {
            s.split(separator: ";", omittingEmptySubsequences: false).map { parseNums(String($0)) }
        }
        func fmt(_ v: Double) -> String {
            if v == 0 { return "0" }
            return v.isFinite ? String(format: "%.6g", v) : "未定义"
        }

        switch op {
        case "复数+", "复数−", "复数×", "复数÷":
            let ps = parsePairs(raw)
            guard ps.count == 2, ps[0].count == 2, ps[1].count == 2 else { return Output(result: "输入格式: a,b;c,d", detail: "", plottableExpression: nil) }
            let (a, b, c, d) = (ps[0][0], ps[0][1], ps[1][0], ps[1][1])
            let (re, im): (Double, Double)
            switch op {
            case "复数+": (re, im) = (a + c, b + d)
            case "复数−": (re, im) = (a - c, b - d)
            case "复数×": (re, im) = (a * c - b * d, a * d + b * c)
            default:
                // Normalize before squaring to avoid overflow and underflow in |c + di|².
                let scale = max(abs(c), abs(d))
                guard scale > 0 else { return Output(result: "除数不能为 0", detail: "", plottableExpression: nil) }
                let u = c / scale, v = d / scale
                let denom = u * u + v * v
                let x = a / scale, y = b / scale
                (re, im) = ((x * u + y * v) / denom, (y * u - x * v) / denom)
            }
            let sign = im >= 0 ? "+" : ""
            return Output(result: "\(fmt(re))\(sign)\(fmt(im))i", detail: "模 = \(fmt(hypot(re, im)))", plottableExpression: nil)

        case "共轭":
            let v = parseNums(raw)
            guard v.count == 2 else { return Output(result: "输入格式: a,b", detail: "", plottableExpression: nil) }
            let sign = (-v[1]) >= 0 ? "+" : ""
            return Output(result: "\(fmt(v[0]))\(sign)\(fmt(-v[1]))i", detail: "|z| = \(fmt(hypot(v[0], v[1])))", plottableExpression: nil)

        case "极坐标":
            let v = parseNums(raw)
            guard v.count == 2 else { return Output(result: "输入格式: a,b", detail: "", plottableExpression: nil) }
            let r = hypot(v[0], v[1])
            let theta = atan2(v[1], v[0])
            return Output(result: "r=\(fmt(r)), θ=\(fmt(theta)) rad", detail: "角度 = \(fmt(theta * 180 / .pi))°", plottableExpression: nil)

        case "转直角":
            let v = parseNums(raw)
            guard v.count == 2 else { return Output(result: "输入格式: r,θ(弧度)", detail: "", plottableExpression: nil) }
            let x = v[0] * cos(v[1])
            let y = v[0] * sin(v[1])
            return Output(result: "(\(fmt(x)), \(fmt(y)))", detail: "\(fmt(x)) + \(fmt(y))i", plottableExpression: nil)

        case "向量模":
            let v = parseNums(raw)
            guard !v.isEmpty else { return Output(result: "输入向量分量", detail: "", plottableExpression: nil) }
            let norm = v.reduce(0.0) { hypot($0, $1) }
            return Output(result: "‖v‖ = \(fmt(norm))", detail: "维度 = \(v.count)", plottableExpression: nil)

        case "点积":
            let ps = parsePairs(raw)
            guard ps.count == 2, ps[0].count == ps[1].count, !ps[0].isEmpty else { return Output(result: "输入格式: v1;v2 (同维)", detail: "", plottableExpression: nil) }
            let dot = zip(ps[0], ps[1]).reduce(0) { $0 + $1.0 * $1.1 }
            return Output(result: "v₁·v₂ = \(fmt(dot))", detail: "", plottableExpression: nil)

        case "叉积":
            let ps = parsePairs(raw)
            guard ps.count == 2, ps[0].count == 3, ps[1].count == 3 else { return Output(result: "输入格式: x1,y1,z1;x2,y2,z2", detail: "", plottableExpression: nil) }
            let (a, b) = (ps[0], ps[1])
            let c = [a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]]
            return Output(result: "(\(fmt(c[0])), \(fmt(c[1])), \(fmt(c[2])))", detail: "面积 = \(fmt(hypot(hypot(c[0], c[1]), c[2])))", plottableExpression: nil)

        case "夹角余弦":
            let ps = parsePairs(raw)
            guard ps.count == 2, ps[0].count == ps[1].count, !ps[0].isEmpty else { return Output(result: "输入格式: v1;v2 (同维)", detail: "", plottableExpression: nil) }
            func unit(_ v: [Double]) -> [Double]? {
                guard let scale = v.map({ abs($0) }).max(), scale > 0 else { return nil }
                let scaled = v.map { $0 / scale }
                let length = sqrt(scaled.reduce(0.0) { $0 + $1 * $1 })
                return scaled.map { $0 / length }
            }
            guard let a = unit(ps[0]), let b = unit(ps[1]) else { return Output(result: "不能为零向量", detail: "", plottableExpression: nil) }
            let dot = zip(a, b).reduce(0.0) { $0 + $1.0 * $1.1 }
            let cosT = max(-1.0, min(1.0, dot))
            return Output(result: "cosθ = \(fmt(cosT))", detail: "θ = \(fmt(acos(cosT) * 180 / .pi))°", plottableExpression: nil)

        case "∑", "∏":
            let parts = raw.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 3, let lo = Int(parts[1]), let hi = Int(parts[2]), lo <= hi,
                  !hi.subtractingReportingOverflow(lo).overflow, hi - lo <= 10_000 else {
                return Output(result: "输入格式: 表达式,起点,终点", detail: "", plottableExpression: nil)
            }
            let expr = parts[0]
            guard let evaluate = try? ScientificExpressionEvaluator.compile(expr, angleUnit: .rad, ans: 0) else {
                return Output(result: "表达式求值失败", detail: "", plottableExpression: nil)
            }
            var acc: Double = (op == "∑") ? 0 : 1
            var correction = 0.0
            for k in lo...hi {
                guard !Task.isCancelled, let v = try? evaluate(Double(k)) else {
                    return Output(result: "表达式求值失败", detail: "", plottableExpression: nil)
                }
                if op == "∑" {
                    let sum = acc + v
                    correction += abs(acc) >= abs(v) ? (acc - sum) + v : (v - sum) + acc
                    acc = sum
                } else {
                    acc *= v
                }
                guard acc.isFinite, correction.isFinite else {
                    return Output(result: "计算超出数值范围", detail: "", plottableExpression: nil)
                }
            }
            return Output(result: fmt(acc + correction), detail: "\(op)[\(lo)..\(hi)] \(expr)", plottableExpression: nil)

        case "二项概率":
            let v = parseNums(raw)
            guard v.count == 3 else { return Output(result: "输入格式: n,p,k", detail: "", plottableExpression: nil) }
            let p = v[1]
            guard let n = Int(exactly: v[0]), let k = Int(exactly: v[2]),
                  n >= 0, n <= 1000, k >= 0, k <= n, (0...1).contains(p) else { return Output(result: "参数越界", detail: "", plottableExpression: nil) }
            let logC = lgamma(Double(n + 1)) - lgamma(Double(k + 1)) - lgamma(Double(n - k + 1))
            let prob: Double
            if p == 0 || p == 1 {
                prob = k == (p == 0 ? 0 : n) ? 1 : 0
            } else {
                prob = exp(logC + Double(k) * log(p) + Double(n - k) * log1p(-p))
            }
            return Output(result: "P(X=\(k)) = \(fmt(prob))", detail: "E(X)=\(fmt(Double(n)*p)), D(X)=\(fmt(Double(n)*p*(1-p)))", plottableExpression: nil)

        case "Φ(z)":
            let v = parseNums(raw)
            guard v.count == 1, let z = v.first else { return Output(result: "输入标准分数 z", detail: "", plottableExpression: nil) }
            let phi = 0.5 * erfc(-z / sqrt(2.0))
            let tail = 0.5 * erfc(z / sqrt(2.0))
            return Output(result: "Φ(\(fmt(z))) = \(fmt(phi))", detail: "1 − Φ(z) = \(fmt(tail))", plottableExpression: nil)

        case "泰勒":
            let parts = raw.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2, let n = Int(parts[1]), (1...12).contains(n) else {
                return Output(result: "支持 sin/cos/exp/ln(1+x), 1–12项", detail: "", plottableExpression: nil)
            }
            let fn = parts[0]
            var terms: [String] = []
            for i in 0..<n {
                let k: Int
                switch fn {
                case "sin": k = 2 * i + 1
                case "cos": k = 2 * i
                case "exp": k = i
                case "ln(1+x)": k = i + 1
                default: return Output(result: "不支持的函数: \(fn)", detail: "", plottableExpression: nil)
                }
                let sign = (fn != "exp" && i % 2 == 1) ? "−" : (i == 0 ? "" : "+")
                let denom = fn == "ln(1+x)" ? "\(k)" : "\(k)!"
                let xPart = k == 0 ? "1" : (k == 1 ? "x" : "x^\(k)")
                if k == 0 {
                    terms.append("\(sign)1")
                } else {
                    terms.append("\(sign)\(xPart)/\(denom)")
                }
            }
            return Output(result: terms.joined(separator: " ") + " + …", detail: "\(fn) 在 x=0 的 \(n) 项展开", plottableExpression: nil)

        case "回归":
            let ps = parsePairs(raw)
            guard ps.count >= 2, ps.allSatisfy({ $0.count == 2 }) else {
                return Output(result: "输入格式: x1,y1;x2,y2;...", detail: "", plottableExpression: nil)
            }
            let n = Double(ps.count)
            let mx = ps.reduce(0) { $0 + $1[0] } / n
            let my = ps.reduce(0) { $0 + $1[1] } / n
            var num = 0.0, den = 0.0, sy = 0.0
            for p in ps {
                num += (p[0] - mx) * (p[1] - my)
                den += (p[0] - mx) * (p[0] - mx)
                sy += (p[1] - my) * (p[1] - my)
            }
            guard den > 0 else { return Output(result: "x 方差为 0", detail: "", plottableExpression: nil) }
            let slope = num / den
            let intercept = my - slope * mx
            guard slope.isFinite, intercept.isFinite, den.isFinite, sy.isFinite else {
                return Output(result: "计算超出数值范围", detail: "", plottableExpression: nil)
            }
            let r2 = sy > 0 ? min(1, pow(num / sqrt(den) / sqrt(sy), 2)) : 1.0
            let sign = intercept >= 0 ? "+" : ""
            return Output(
                result: "y = \(fmt(slope))x \(sign) \(fmt(intercept))",
                detail: "R² = \(fmt(r2)), n = \(ps.count)",
                plottableExpression: "\(fmt(slope))*x\(sign)\(fmt(intercept))"
            )

        case "统计":
            let vals = parseNums(raw).sorted()
            guard !vals.isEmpty else { return Output(result: "请输入逗号分隔数值", detail: "", plottableExpression: nil) }
            let n = Double(vals.count)
            let scale = vals.reduce(0.0) { max($0, abs($1)) }
            let mean = scale == 0 ? 0 : (vals.reduce(0.0) { $0 + $1 / scale } / n) * scale
            let std = vals.reduce(0.0) { hypot($0, ($1 - mean) / sqrt(n)) }
            let variance = std * std
            let mid = vals.count / 2
            let med: Double
            if vals.count.isMultiple(of: 2) {
                let a = vals[mid - 1], b = vals[mid]
                med = a.sign == b.sign ? a + (b - a) / 2 : (a + b) / 2
            } else {
                med = vals[mid]
            }
            let range = (vals.last ?? 0) - (vals.first ?? 0)
            return Output(
                result: "均值 = \(fmt(mean)) · 中位数 = \(fmt(med))",
                detail: "样本数 \(vals.count) · 方差 s² = \(fmt(variance)) · 标准差 s = \(fmt(std)) · 极差 = \(fmt(range))",
                plottableExpression: nil
            )

        default:
            return Output(result: "未知操作", detail: "", plottableExpression: nil)
        }
    }

    /// Solves a 3×3 linear system using Cramer's rule with exact rationals.
    public static func solveLinear3x3(_ rows: [[SFRational]]) -> String {
        guard rows.count == 3, rows.allSatisfy({ $0.count == 4 }) else { return "需要 3×4 增广系数矩阵" }
        let a: SFExactMatrixEngine.Matrix = rows.map { Array($0[0..<3]) }
        let det = SFExactMatrixEngine.determinant(a)
        guard det.den != 0 else { return "分数运算超出范围" }
        guard !det.isZero else { return "系数行列式 D = 0，无唯一解（可能无解或无穷多解）" }
        var ans: [String] = []
        let names = ["x", "y", "z"]
        for col in 0..<3 {
            var mat = a
            for r in 0..<3 { mat[r][col] = rows[r][3] }
            let dCol = SFExactMatrixEngine.determinant(mat)
            let v = dCol / det
            guard v.den != 0 else { return "分数运算超出范围" }
            ans.append("\(names[col]) = \(v.description) (≈ \(String(format: "%.5g", v.decimal)))")
        }
        return "D = \(det.description)\n" + ans.joined(separator: "\n")
    }
}
