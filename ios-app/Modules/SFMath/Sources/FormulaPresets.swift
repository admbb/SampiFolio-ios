import Foundation

public struct SFFormulaPreset: Equatable {
    public let category: String
    public let title: String
    public let latex: String

    public init(category: String, title: String, latex: String) {
        self.category = category
        self.title = title
        self.latex = latex
    }
}

/// Curated High School & University math formula presets aligned with Android `FormulaDialog`.
public enum SFFormulaPresets {
    public static let all: [SFFormulaPreset] = [
        // High School
        .init(category: "高中", title: "求根公式", latex: "x = \\frac{-b \\pm \\sqrt{b^2 - 4ac}}{2a}"),
        .init(category: "高中", title: "余弦定理", latex: "a^2 = b^2 + c^2 - 2bc\\cos A"),
        .init(category: "高中", title: "正弦定理", latex: "\\frac{a}{\\sin A} = \\frac{b}{\\sin B} = \\frac{c}{\\sin C} = 2R"),
        .init(category: "高中", title: "等比数列求和", latex: "S_n = \\frac{a_1(1 - q^n)}{1 - q}"),
        .init(category: "高中", title: "点到直线距离", latex: "d = \\frac{|Ax_0 + By_0 + C|}{\\sqrt{A^2 + B^2}}"),
        .init(category: "高中", title: "二项式定理", latex: "(a+b)^n = \\sum_{k=0}^{n} C_n^k a^{n-k} b^k"),
        .init(category: "高中", title: "三角辅助角", latex: "a\\sin x + b\\cos x = \\sqrt{a^2+b^2}\\sin(x+\\varphi)"),
        .init(category: "高中", title: "均值不等式", latex: "\\frac{a+b}{2} \\ge \\sqrt{ab}"),
        // University
        .init(category: "大学", title: "牛顿-莱布尼茨", latex: "\\int_a^b f(x)\\,dx = F(b) - F(a)"),
        .init(category: "大学", title: "泰勒展开", latex: "e^x = \\sum_{n=0}^{\\infty} \\frac{x^n}{n!}"),
        .init(category: "大学", title: "欧拉公式", latex: "e^{i\\pi} + 1 = 0"),
        .init(category: "大学", title: "高斯积分", latex: "\\int_{-\\infty}^{\\infty} e^{-x^2}\\,dx = \\sqrt{\\pi}"),
        .init(category: "大学", title: "柯西-施瓦茨", latex: "|\\langle u, v \\rangle| \\le \\|u\\|\\|v\\|"),
        .init(category: "大学", title: "洛必达法则", latex: "\\lim_{x\\to a}\\frac{f(x)}{g(x)} = \\lim_{x\\to a}\\frac{f'(x)}{g'(x)}"),
        .init(category: "大学", title: "分部积分", latex: "\\int u\\,dv = uv - \\int v\\,du"),
        .init(category: "大学", title: "特征值方程", latex: "\\det(A - \\lambda I) = 0")
    ]

    public static let symbols: [String] = [
        "\\frac{}{}", "\\sqrt{}", "^2", "_{n}", "\\int_{a}^{b}", "\\sum_{i=1}^{n}",
        "\\lim_{x\\to 0}", "\\sin", "\\cos", "\\tan", "\\ln", "\\pi",
        "\\alpha", "\\beta", "\\theta", "\\lambda", "\\pm", "\\ge", "\\le", "\\neq", "\\infty", "\\to"
    ]
}
