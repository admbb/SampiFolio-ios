import Foundation

public struct SFFormulaEntry: Identifiable, Codable, Equatable {
    public let id: String
    public let stage: String
    public let module: String
    public let name: String
    public let latex: String
    public let keywords: String

    public init(id: String, stage: String, module: String, name: String, latex: String, keywords: String = "") {
        self.id = id
        self.stage = stage
        self.module = module
        self.name = name
        self.latex = latex
        self.keywords = keywords
    }
}

public struct SFFormulaSheetTable: Identifiable, Equatable {
    public let id: String
    public let stage: String
    public let title: String
    public let rows: [(label: String, latex: String)]

    public static func == (lhs: SFFormulaSheetTable, rhs: SFFormulaSheetTable) -> Bool {
        lhs.id == rhs.id &&
        lhs.stage == rhs.stage &&
        lhs.title == rhs.title &&
        lhs.rows.count == rhs.rows.count &&
        lhs.rows.elementsEqual(rhs.rows) { $0.label == $1.label && $0.latex == $1.latex }
    }

    /// Converts all rows into a KaTeX-compatible `\begin{array}{ll}...\end{array}` formula.
    public var asAlignedLatex: String {
        let escapedTitle = title
            .replacingOccurrences(of: "\\", with: "")
            .replacingOccurrences(of: "&", with: " ")
        let body = rows.map { row in
            "\\text{\(row.label)}: & \(row.latex)"
        }.joined(separator: " \\\\[6pt] ")
        return "\\textbf{\(escapedTitle)} \\\\[10pt] \\begin{array}{ll} \(body) \\end{array}"
    }
}

/// Complete port of Android V1.0.0 `FormulaLibraryWindow.kt`, `AdvancedFormulaSheets.kt`,
/// `UniversityFormulaSheets.kt`, and `MathFormulaTablePresets.kt` (20 formula tables + custom JSON packs).
public enum SFFormulaLibraryStore {
    private static func seed(_ stage: String, _ module: String, _ items: [(String, String, String)]) -> [SFFormulaEntry] {
        items.enumerated().map { idx, item in
            SFFormulaEntry(
                id: "builtin:\(stage):\(module):\(idx)",
                stage: stage,
                module: module,
                name: item.0,
                latex: item.1,
                keywords: item.2
            )
        }
    }

    public static let builtinEntries: [SFFormulaEntry] = [
        // 小学
        seed("小学", "四则运算", [
            ("加法交换律", "a+b=b+a", "jfjhl"),
            ("加法结合律", "(a+b)+c=a+(b+c)", "jfjhl"),
            ("乘法交换律", "ab=ba", "cfjhl"),
            ("乘法结合律", "(ab)c=a(bc)", "cfjhl"),
            ("乘法分配律", "a(b+c)=ab+ac", "cffpl"),
            ("减法性质", "a-b-c=a-(b+c)", "jfxz"),
            ("除法性质", "a\\div b\\div c=a\\div(bc)", "cfxz"),
        ]),
        seed("小学", "平面图形", [
            ("长方形面积", "S=ab", "cfxmj"),
            ("正方形面积", "S=a^2", "zfxmj"),
            ("平行四边形面积", "S=ah", "pxsbxmj"),
            ("三角形面积", "S=\\frac{ah}{2}", "sjxmj"),
            ("梯形面积", "S=\\frac{(a+b)h}{2}", "txmj"),
            ("圆面积", "S=\\pi r^2", "ymj"),
            ("长方形周长", "C=2(a+b)", "cfxzc"),
            ("正方形周长", "C=4a", "zfxzc"),
        ]),
        seed("小学", "立体图形", [
            ("长方体体积", "V=abh", "cfttj"),
            ("正方体体积", "V=a^3", "zfttj"),
            ("圆柱体积", "V=Sh", "yztj"),
            ("圆锥体积", "V=\\frac{Sh}{3}", "yztj"),
            ("长方体表面积", "S=2(ab+ah+bh)", "cftbmj"),
            ("正方体表面积", "S=6a^2", "zftbmj"),
            ("圆柱侧面积", "S=2\\pi rh", "yzcmj"),
            ("圆柱表面积", "S=2\\pi rh+2\\pi r^2", "yzbmj"),
        ]),
        seed("小学", "分数百分数", [
            ("分数乘法", "\\frac{a}{b}\\times\\frac{c}{d}=\\frac{ac}{bd}", "fscf"),
            ("分数除法", "a\\div b=a\\times\\frac{1}{b}", "fscuf"),
            ("同分母加法", "\\frac{a}{c}+\\frac{b}{c}=\\frac{a+b}{c}", "tfmjf"),
            ("同分母减法", "\\frac{a}{c}-\\frac{b}{c}=\\frac{a-b}{c}", "tfmjian"),
            ("百分数", "p\\%=\\frac{p}{100}", "bfs"),
            ("百分率", "\\text{百分率}=\\frac{\\text{部分}}{\\text{总数}}\\times 100\\%", "bfl"),
        ]),
        seed("小学", "常用数量", [
            ("路程", "s=vt", "lc"),
            ("速度", "v=\\frac{s}{t}", "sd"),
            ("时间", "t=\\frac{s}{v}", "sj"),
            ("工作量", "\\text{工作量}=\\text{效率}\\times\\text{时间}", "gzl"),
            ("总价", "\\text{总价}=\\text{单价}\\times\\text{数量}", "zj"),
            ("平均数", "\\text{平均数}=\\frac{\\text{总数量}}{\\text{份数}}", "pjs"),
        ]),
        // 初中
        seed("初中", "整式", [
            ("平方差", "(a+b)(a-b)=a^2-b^2", "pfc"),
            ("完全平方和", "(a+b)^2=a^2+2ab+b^2", "wqpf"),
            ("完全平方差", "(a-b)^2=a^2-2ab+b^2", "wqpf"),
            ("同底数幂乘法", "a^m a^n=a^{m+n}", "tdsm"),
            ("幂的乘方", "(a^m)^n=a^{mn}", "mcf"),
            ("积的乘方", "(ab)^n=a^nb^n", "jdcf"),
            ("同底数幂除法", "\\frac{a^m}{a^n}=a^{m-n}", "tdsmcf"),
            ("零指数幂", "a^0=1", "lzs"),
        ]),
        seed("初中", "方程", [
            ("一元一次方程", "ax+b=0", "yyyc"),
            ("一元二次方程", "ax^2+bx+c=0", "yyec"),
            ("求根公式", "x=\\frac{-b\\pm\\sqrt{b^2-4ac}}{2a}", "qggs"),
            ("判别式", "\\Delta=b^2-4ac", "pbs"),
            ("韦达定理", "x_1+x_2=-\\frac{b}{a},\\ x_1x_2=\\frac{c}{a}", "wd weida"),
        ]),
        seed("初中", "函数", [
            ("正比例函数", "y=kx", "zblhs"),
            ("一次函数", "y=kx+b", "ychs"),
            ("反比例函数", "y=\\frac{k}{x}", "fblhs"),
            ("二次函数", "y=ax^2+bx+c", "echs"),
            ("二次函数对称轴", "x=-\\frac{b}{2a}", "dcz dd"),
            ("两点斜率", "k=\\frac{y_2-y_1}{x_2-x_1}", "xl"),
        ]),
        seed("初中", "几何", [
            ("勾股定理", "a^2+b^2=c^2", "ggdl"),
            ("圆周长", "C=2\\pi r", "yzc"),
            ("圆面积", "S=\\pi r^2", "ymj"),
            ("圆环面积", "S=\\pi(R^2-r^2)", "yhmj"),
            ("三角形内角和", "A+B+C=180^\\circ", "njh"),
        ]),
        seed("初中", "统计概率", [
            ("平均数", "\\bar{x}=\\frac{x_1+\\cdots+x_n}{n}", "pjs"),
            ("加权平均数", "\\bar{x}=\\frac{\\sum w_i x_i}{\\sum w_i}", "jqpjs"),
            ("方差", "s^2=\\frac{\\sum(x_i-\\bar{x})^2}{n}", "fc"),
            ("互补事件", "P(A)+P(\\bar{A})=1", "hbsj"),
        ]),
        // 高中
        seed("高中", "三角函数", [
            ("正弦平方和", "\\sin^2x+\\cos^2x=1", "sin cos zx yx"),
            ("正弦二倍角", "\\sin 2x=2\\sin x\\cos x", "sin ebj"),
            ("余弦二倍角", "\\cos 2x=\\cos^2x-\\sin^2x", "cos ebj"),
            ("正弦和角", "\\sin(a+b)=\\sin a\\cos b+\\cos a\\sin b", "sin hj"),
            ("余弦和角", "\\cos(a+b)=\\cos a\\cos b-\\sin a\\sin b", "cos hj"),
            ("辅助角", "a\\sin x+b\\cos x=\\sqrt{a^2+b^2}\\sin(x+\\varphi)", "fzj"),
        ]),
        seed("高中", "导数", [
            ("常数导数", "(C)'=0", "ds cs"),
            ("幂函数导数", "(x^n)'=nx^{n-1}", "ds mhs"),
            ("指数导数", "(e^x)'=e^x", "ds zs"),
            ("对数导数", "(\\ln x)'=\\frac{1}{x}", "ds ln"),
            ("正弦导数", "(\\sin x)'=\\cos x", "sin ds"),
            ("余弦导数", "(\\cos x)'=-\\sin x", "cos ds"),
            ("积的导数", "(uv)'=u'v+uv'", "jds"),
        ]),
        seed("高中", "数列", [
            ("等差通项", "a_n=a_1+(n-1)d", "dc tx"),
            ("等差求和", "S_n=\\frac{n(a_1+a_n)}{2}", "dc qh"),
            ("等比通项", "a_n=a_1q^{n-1}", "db tx"),
            ("等比求和", "S_n=\\frac{a_1(1-q^n)}{1-q}", "dbqh"),
            ("等差中项", "2a_n=a_{n-1}+a_{n+1}", "dczx"),
            ("等比中项", "a_n^2=a_{n-1}a_{n+1}", "dbzx"),
        ]),
        seed("高中", "解析几何", [
            ("两点距离", "d=\\sqrt{(x_1-x_2)^2+(y_1-y_2)^2}", "ldjl"),
            ("中点坐标", "\\left(\\frac{x_1+x_2}{2},\\frac{y_1+y_2}{2}\\right)", "zdzb"),
            ("点到直线距离", "d=\\frac{|Ax_0+By_0+C|}{\\sqrt{A^2+B^2}}", "ddzxjl"),
            ("圆的方程", "(x-a)^2+(y-b)^2=r^2", "ydfc"),
            ("椭圆标准方程", "\\frac{x^2}{a^2}+\\frac{y^2}{b^2}=1", "tyfc"),
        ]),
        seed("高中", "概率统计", [
            ("条件概率", "P(A\\mid B)=\\frac{P(AB)}{P(B)}", "tjgl"),
            ("独立事件", "P(AB)=P(A)P(B)", "dlsj"),
            ("二项分布", "P(X=k)=C_n^kp^k(1-p)^{n-k}", "exfb"),
            ("期望", "E(X)=\\sum x_ip_i", "qw"),
            ("方差", "D(X)=E((X-E(X))^2)", "fc"),
        ]),
        // 大学
        seed("大学", "微积分", [
            ("牛顿-莱布尼茨", "\\int_a^b f(x)\\,dx=F(b)-F(a)", "nd lbn wjf"),
            ("分部积分", "\\int u\\,dv=uv-\\int v\\,du", "fbjf"),
            ("洛必达法则", "\\lim_{x\\to a}\\frac{f(x)}{g(x)}=\\lim_{x\\to a}\\frac{f'(x)}{g'(x)}", "lbd"),
            ("欧拉公式", "e^{i\\pi}+1=0", "ol euler"),
            ("高斯积分", "\\int_{-\\infty}^{\\infty}e^{-x^2}\\,dx=\\sqrt{\\pi}", "gsjf"),
            ("特征值方程", "\\det(A-\\lambda I)=0", "tzz"),
        ]),
    ].flatMap { $0 }

    /// All 20 teaching formula sheets (2 base + 11 high-school + 7 university) matching Android V1.0.0.
    public static let sheets: [SFFormulaSheetTable] = [
        // Base 2
        SFFormulaSheetTable(id: "sheet-trig-id", stage: "高中", title: "三角恒等", rows: [
            ("平方和", "\\sin^2\\alpha+\\cos^2\\alpha=1"),
            ("正弦二倍角", "\\sin 2\\alpha=2\\sin\\alpha\\cos\\alpha"),
            ("余弦二倍角", "\\cos 2\\alpha=\\cos^2\\alpha-\\sin^2\\alpha"),
            ("正弦和差", "\\sin(\\alpha\\pm\\beta)=\\sin\\alpha\\cos\\beta\\pm\\cos\\alpha\\sin\\beta"),
            ("余弦和差", "\\cos(\\alpha\\pm\\beta)=\\cos\\alpha\\cos\\beta\\mp\\sin\\alpha\\sin\\beta"),
        ]),
        SFFormulaSheetTable(id: "sheet-geom", stage: "高中", title: "几何公式", rows: [
            ("球体积", "V=\\frac{4}{3}\\pi R^3"),
            ("球表面积", "S=4\\pi R^2"),
            ("圆锥体积", "V=\\frac{1}{3}Sh"),
            ("点线距离", "d=\\frac{|Ax_0+By_0+C|}{\\sqrt{A^2+B^2}}"),
            ("弦长", "|AB|=\\sqrt{1+k^2}|x_1-x_2|"),
        ]),
        // Advanced High-School 11
        SFFormulaSheetTable(id: "sheet-adv-deriv", stage: "高中", title: "基本初等函数求导公式", rows: [
            ("常数", "(C)'=0"),
            ("幂函数", "(x^a)'=ax^{a-1}\\quad(x>0)"),
            ("指数", "(a^x)'=a^x\\ln a\\quad(a>0,a\\ne1)"),
            ("自然指数", "(e^x)'=e^x"),
            ("对数", "(\\log_a x)'=\\frac{1}{x\\ln a}\\quad(x>0,a>0,a\\ne1)"),
            ("自然对数", "(\\ln x)'=\\frac{1}{x}\\quad(x>0)"),
            ("正弦", "(\\sin x)'=\\cos x"),
            ("余弦", "(\\cos x)'=-\\sin x"),
            ("正切", "(\\tan x)'=\\frac{1}{\\cos^2 x}\\quad(\\cos x\\ne0)"),
            ("余切", "(\\cot x)'=-\\frac{1}{\\sin^2 x}\\quad(\\sin x\\ne0)"),
        ]),
        SFFormulaSheetTable(id: "sheet-adv-deriv-rules", stage: "高中", title: "导数的四则运算法则", rows: [
            ("加减", "(u\\pm v)'=u'\\pm v'"),
            ("常数倍", "(cu)'=cu'"),
            ("乘积", "(uv)'=u'v+uv'"),
            ("三项乘积", "(uvw)'=u'vw+uv'w+uvw'"),
            ("商法则", "\\left(\\frac{u}{v}\\right)'=\\frac{u'v-uv'}{v^2}\\quad(v\\ne0)"),
            ("倒数", "\\left(\\frac{1}{v}\\right)'=-\\frac{v'}{v^2}\\quad(v\\ne0)"),
        ]),
        SFFormulaSheetTable(id: "sheet-adv-chain", stage: "高中", title: "复合函数链式法则", rows: [
            ("链式法则", "[f(g(x))]'=f'(g(x))g'(x)"),
            ("莱布尼茨", "\\frac{dy}{dx}=\\frac{dy}{du}\\frac{du}{dx}"),
            ("复合幂", "(u^n)'=nu^{n-1}u'"),
            ("复合指数", "(e^u)'=e^u u'"),
            ("复合对数", "(\\ln u)'=\\frac{u'}{u}\\quad(u>0)"),
            ("复合正弦", "(\\sin u)'=\\cos u\\cdot u'"),
            ("复合余弦", "(\\cos u)'=-\\sin u\\cdot u'"),
            ("幂指函数", "(u^v)'=u^v\\left(v'\\ln u+v\\frac{u'}{u}\\right)\\quad(u>0)"),
        ]),
        SFFormulaSheetTable(id: "sheet-adv-antideriv", stage: "高中", title: "原函数构造对照表", rows: [
            ("和式", "(e^x f)'=e^x(f'+f)"),
            ("差式", "(e^{-x}f)'=e^{-x}(f'-f)"),
            ("一般指数", "(e^{kx}f)'=e^{kx}(f'+kf)"),
            ("一次乘积", "(xf)'=xf'+f"),
            ("一次商", "\\left(\\frac{f}{x}\\right)'=\\frac{xf'-f}{x^2}\\quad(x\\ne0)"),
            ("幂乘积", "(x^nf)'=x^{n-1}(xf'+nf)"),
            ("幂商", "\\left(\\frac{f}{x^n}\\right)'=\\frac{xf'-nf}{x^{n+1}}\\quad(x>0)"),
            ("正弦乘积", "(f\\sin x)'=f'\\sin x+f\\cos x"),
            ("正弦商", "\\left(\\frac{f}{\\sin x}\\right)'=\\frac{f'\\sin x-f\\cos x}{\\sin^2x}"),
            ("余弦乘积", "(f\\cos x)'=f'\\cos x-f\\sin x"),
            ("余弦商", "\\left(\\frac{f}{\\cos x}\\right)'=\\frac{f'\\cos x+f\\sin x}{\\cos^2x}"),
        ]),
        SFFormulaSheetTable(id: "sheet-adv-exp", stage: "高中", title: "指数函数 eˣ 放缩族", rows: [
            ("切线下界", "e^x\\ge1+x\\quad(x\\in\\mathbb{R})"),
            ("有理上界", "e^x\\le\\frac{1}{1-x}\\quad(x<1)"),
            ("二阶下界", "e^x\\ge1+x+\\frac{x^2}{2}\\quad(x\\ge0)"),
            ("负轴二阶", "e^x\\le1+x+\\frac{x^2}{2}\\quad(x\\le0)"),
            ("三阶下界", "e^x\\ge1+x+\\frac{x^2}{2}+\\frac{x^3}{6}\\quad(x\\ge0)"),
            ("幂次下界", "e^x\\ge\\left(\\frac{e}{n}\\right)^nx^n\\quad(x\\ge0,n\\in\\mathbb{N}^*)"),
            ("二次幂界", "e^x\\ge\\frac{e^2}{4}x^2\\quad(x\\ge0)"),
            ("跨点切线", "e^x\\ge ex\\quad(x\\in\\mathbb{R})"),
            ("有理逼近", "e^x\\le\\frac{2+x}{2-x}\\quad(0\\le x<2)"),
            ("负轴逼近", "e^x\\ge\\frac{2+x}{2-x}\\quad(x\\le0)"),
        ]),
        SFFormulaSheetTable(id: "sheet-adv-ln", stage: "高中", title: "对数函数 ln x 放缩族", rows: [
            ("切线上界", "\\ln x\\le x-1\\quad(x>0)"),
            ("对称下界", "\\ln x\\ge1-\\frac{1}{x}\\quad(x>0)"),
            ("飘带下界", "\\ln x\\ge\\frac{2(x-1)}{x+1}\\quad(x\\ge1)"),
            ("飘带上界", "\\ln x\\le\\frac{2(x-1)}{x+1}\\quad(0<x\\le1)"),
            ("根式界", "\\ln x\\le\\frac{x-1}{\\sqrt{x}}\\quad(x\\ge1)"),
            ("对称界", "\\ln x\\le\\frac{x-\\frac{1}{x}}{2}\\quad(x\\ge1)"),
            ("二阶下界", "\\ln(1+x)\\ge x-\\frac{x^2}{2}\\quad(x\\ge0)"),
            ("三阶上界", "\\ln(1+x)\\le x-\\frac{x^2}{2}+\\frac{x^3}{3}\\quad(x\\ge0)"),
            ("负轴二阶", "\\ln(1+x)\\le x-\\frac{x^2}{2}\\quad(-1<x\\le0)"),
            ("根式反向", "\\ln x\\ge\\frac{x-1}{\\sqrt{x}}\\quad(0<x\\le1)"),
            ("跨点切线", "\\ln x\\le\\frac{x}{e}\\quad(x>0)"),
            ("乘积界", "x\\ln x\\ge x-1\\quad(x>0)"),
        ]),
        SFFormulaSheetTable(id: "sheet-adv-ln-chain", stage: "高中", title: "对数核心精度链", rows: [
            ("弱下界", "1-\\frac{1}{x}<\\frac{2(x-1)}{x+1}\\quad(x>1)"),
            ("强下界", "\\frac{2(x-1)}{x+1}<\\ln x\\quad(x>1)"),
            ("强上界", "\\ln x<\\frac{x-1}{\\sqrt{x}}\\quad(x>1)"),
            ("中上界", "\\frac{x-1}{\\sqrt{x}}<\\frac{x-\\frac{1}{x}}{2}\\quad(x>1)"),
            ("弱上界", "\\frac{x-\\frac{1}{x}}{2}<x-1\\quad(x>1)"),
            ("反向", "0<x<1\\quad\\text{以上不等号反向}"),
        ]),
        SFFormulaSheetTable(id: "sheet-adv-trig", stage: "高中", title: "三角函数放缩体系", rows: [
            ("基本夹逼", "\\sin x<x<\\tan x\\quad(0<x<\\frac{\\pi}{2})"),
            ("乔丹", "\\frac{2x}{\\pi}\\le\\sin x\\le x\\quad(0\\le x\\le\\frac{\\pi}{2})"),
            ("正弦下界", "\\sin x>x-\\frac{x^3}{6}\\quad(x>0)"),
            ("正弦上界", "\\sin x<x-\\frac{x^3}{6}+\\frac{x^5}{120}\\quad(x>0)"),
            ("余弦下界", "\\cos x>1-\\frac{x^2}{2}\\quad(x\\ne0)"),
            ("余弦上界", "\\cos x<1-\\frac{x^2}{2}+\\frac{x^4}{24}\\quad(x\\ne0)"),
            ("正切下界", "\\tan x>x+\\frac{x^3}{3}\\quad(0<x<\\frac{\\pi}{2})"),
            ("库萨", "\\sin x<\\frac{x(2+\\cos x)}{3}\\quad(0<x<\\frac{\\pi}{2})"),
        ]),
        SFFormulaSheetTable(id: "sheet-adv-alg", stage: "高中", title: "对数均值不等式（ALG 链）与双变量放缩", rows: [
            ("定义", "L(a,b)=\\frac{a-b}{\\ln a-\\ln b}\\quad(a,b>0,a\\ne b)"),
            ("调和均值", "H=\\frac{2ab}{a+b}\\quad(a,b>0)"),
            ("几何均值", "G=\\sqrt{ab}"),
            ("算术均值", "A=\\frac{a+b}{2}"),
            ("均值链", "H<G<L<A\\quad(a,b>0,a\\ne b)"),
            ("精细上界", "L<\\frac{a+4\\sqrt{ab}+b}{6}\\quad(a,b>0,a\\ne b)"),
            ("中间均值", "\\frac{a+4\\sqrt{ab}+b}{6}<\\left(\\frac{\\sqrt a+\\sqrt b}{2}\\right)^2"),
            ("对称上界", "\\left(\\frac{\\sqrt a+\\sqrt b}{2}\\right)^2<\\frac{a+\\sqrt{ab}+b}{3}<\\frac{a+b}{2}"),
            ("二元夹逼", "\\sqrt{ab}<\\frac{a-b}{\\ln a-\\ln b}<\\frac{a+b}{2}\\quad(a,b>0,a\\ne b)"),
        ]),
        SFFormulaSheetTable(id: "sheet-adv-seq", stage: "高中", title: "数列求和型放缩体系", rows: [
            ("平方粗界", "\\frac{1}{n^2}<\\frac{1}{n-1}-\\frac{1}{n}\\quad(n\\ge2)"),
            ("平方中界", "\\frac{1}{n^2}<\\frac{1}{2}\\left(\\frac{1}{n-1}-\\frac{1}{n+1}\\right)\\quad(n\\ge2)"),
            ("平方精界", "\\frac{1}{n^2}<\\frac{1}{n-\\frac{1}{2}}-\\frac{1}{n+\\frac{1}{2}}\\quad(n\\ge1)"),
            ("平方下界", "\\frac{1}{n^2}>\\frac{1}{n}-\\frac{1}{n+1}\\quad(n\\ge1)"),
            ("根式下界", "2(\\sqrt{n+1}-\\sqrt n)<\\frac{1}{\\sqrt n}\\quad(n\\ge1)"),
            ("根式上界", "\\frac{1}{\\sqrt n}<2(\\sqrt n-\\sqrt{n-1})\\quad(n\\ge1)"),
            ("阶乘界", "\\frac{1}{n!}\\le\\frac{1}{2^{n-1}}\\quad(n\\ge1)"),
            ("阶乘裂项", "\\frac{1}{n!}\\le\\frac{1}{n(n-1)}\\quad(n\\ge2)"),
            ("等比控制", "\\frac{1}{2^n-1}\\le\\frac{4}{3}\\cdot\\frac{1}{2^n}\\quad(n\\ge2)"),
            ("调和界", "\\ln(n+1)<\\sum_{k=1}^n\\frac{1}{k}\\le1+\\ln n"),
            ("奇倒数", "\\sum_{k=1}^n\\frac{1}{2k+1}<\\frac{1}{2}\\ln(n+1)"),
        ]),
        SFFormulaSheetTable(id: "sheet-adv-convex", stage: "高中", title: "经典代数与凸性放缩工具", rows: [
            ("伯努利", "(1+x)^r\\ge1+rx\\quad(x>-1,r\\ge1)"),
            ("负指数", "(1+x)^r\\ge1+rx\\quad(x>-1,r\\le0)"),
            ("根式", "(1+x)^r\\le1+rx\\quad(x>-1,0<r<1)"),
            ("权方和", "\\sum\\frac{a_i^2}{b_i}\\ge\\frac{(\\sum a_i)^2}{\\sum b_i}\\quad(b_i>0)"),
            ("琴生", "\\frac{\\sum f(x_i)}{n}\\ge f\\left(\\frac{\\sum x_i}{n}\\right)\\quad(f''\\ge0)"),
            ("糖水", "\\frac{a}{b}<\\frac{a+m}{b+m}\\quad(b>a>0,m>0)"),
            ("基本不等式", "\\frac{a+b}{2}\\ge\\sqrt{ab}\\quad(a,b\\ge0)"),
            ("积化指数", "\\prod_{k=1}^n(1+a_k)\\le e^{\\sum_{k=1}^na_k}\\quad(a_k>-1)"),
        ]),
        // University 7
        SFFormulaSheetTable(id: "sheet-uni-indef", stage: "大学", title: "不定积分表", rows: [
            ("幂函数", "\\int x^a\\,dx=\\frac{x^{a+1}}{a+1}+C\\quad(x>0,a\\ne-1)"),
            ("倒数", "\\int\\frac{dx}{x}=\\ln|x|+C\\quad(x\\ne0)"),
            ("自然指数", "\\int e^x\\,dx=e^x+C"),
            ("一般指数", "\\int a^x\\,dx=\\frac{a^x}{\\ln a}+C\\quad(a>0,a\\ne1)"),
            ("正弦", "\\int\\sin x\\,dx=-\\cos x+C"),
            ("余弦", "\\int\\cos x\\,dx=\\sin x+C"),
            ("正割平方", "\\int\\sec^2x\\,dx=\\tan x+C\\quad(\\cos x\\ne0)"),
            ("余割平方", "\\int\\csc^2x\\,dx=-\\cot x+C\\quad(\\sin x\\ne0)"),
            ("割切", "\\int\\sec x\\tan x\\,dx=\\sec x+C\\quad(\\cos x\\ne0)"),
            ("余割余切", "\\int\\csc x\\cot x\\,dx=-\\csc x+C\\quad(\\sin x\\ne0)"),
            ("双曲正弦", "\\int\\sinh x\\,dx=\\cosh x+C"),
            ("双曲余弦", "\\int\\cosh x\\,dx=\\sinh x+C"),
        ]),
        SFFormulaSheetTable(id: "sheet-uni-indef-ext", stage: "大学", title: "扩展不定积分", rows: [
            ("二次和", "\\int\\frac{dx}{x^2+a^2}=\\frac{1}{a}\\arctan\\frac{x}{a}+C\\quad(a>0)"),
            ("二次差", "\\int\\frac{dx}{x^2-a^2}=\\frac{1}{2a}\\ln\\left|\\frac{x-a}{x+a}\\right|+C\\quad(a>0,x\\ne\\pm a)"),
            ("根式分母", "\\int\\frac{dx}{\\sqrt{a^2-x^2}}=\\arcsin\\frac{x}{a}+C\\quad(a>0,|x|<a)"),
            ("根式和", "\\int\\frac{dx}{\\sqrt{x^2+a^2}}=\\ln|x+\\sqrt{x^2+a^2}|+C\\quad(a>0)"),
            ("根式差", "\\int\\frac{dx}{\\sqrt{x^2-a^2}}=\\ln|x+\\sqrt{x^2-a^2}|+C\\quad(a>0,|x|>a)"),
            ("半圆", "\\int\\sqrt{a^2-x^2}\\,dx=\\frac{x\\sqrt{a^2-x^2}}{2}+\\frac{a^2}{2}\\arcsin\\frac{x}{a}+C"),
            ("正切", "\\int\\tan x\\,dx=-\\ln|\\cos x|+C\\quad(\\cos x\\ne0)"),
            ("余切", "\\int\\cot x\\,dx=\\ln|\\sin x|+C\\quad(\\sin x\\ne0)"),
            ("正割", "\\int\\sec x\\,dx=\\ln|\\sec x+\\tan x|+C\\quad(\\cos x\\ne0)"),
            ("余割", "\\int\\csc x\\,dx=\\ln|\\csc x-\\cot x|+C\\quad(\\sin x\\ne0)"),
            ("对数", "\\int\\ln x\\,dx=x\\ln x-x+C\\quad(x>0)"),
            ("指数正弦", "\\int e^{ax}\\sin bx\\,dx=\\frac{e^{ax}(a\\sin bx-b\\cos bx)}{a^2+b^2}+C"),
            ("指数余弦", "\\int e^{ax}\\cos bx\\,dx=\\frac{e^{ax}(a\\cos bx+b\\sin bx)}{a^2+b^2}+C"),
        ]),
        SFFormulaSheetTable(id: "sheet-uni-def", stage: "大学", title: "定积分与反常积分核心表", rows: [
            ("华莱士递推", "I_n=\\int_0^{\\pi/2}\\sin^n x\\,dx=\\frac{n-1}{n}I_{n-2}\\quad(I_0=\\frac{\\pi}{2},I_1=1)"),
            ("区间对称", "\\int_a^b f(x)\\,dx=\\int_a^b f(a+b-x)\\,dx"),
            ("高斯积分", "\\int_0^\\infty e^{-ax^2}\\,dx=\\frac{1}{2}\\sqrt{\\frac{\\pi}{a}}\\quad(a>0)"),
            ("Gamma", "\\Gamma(a)=\\int_0^\\infty x^{a-1}e^{-x}\\,dx\\quad(a>0)"),
            ("Beta", "B(p,q)=\\int_0^1 x^{p-1}(1-x)^{q-1}\\,dx=\\frac{\\Gamma(p)\\Gamma(q)}{\\Gamma(p+q)}"),
            ("狄利克雷", "\\int_0^\\infty\\frac{\\sin x}{x}\\,dx=\\frac{\\pi}{2}\\quad\\text{条件收敛}"),
            ("对数三角", "\\int_0^{\\pi/2}\\ln(\\sin x)\\,dx=-\\frac{\\pi}{2}\\ln2"),
            ("菲涅尔", "\\int_0^\\infty\\sin(x^2)\\,dx=\\int_0^\\infty\\cos(x^2)\\,dx=\\frac{1}{2}\\sqrt{\\frac{\\pi}{2}}"),
            ("无穷限判别", "\\int_a^\\infty\\frac{dx}{x^p}\\quad\\text{收敛当且仅当 }p>1"),
            ("瑕积分判别", "\\int_a^b\\frac{dx}{(x-a)^p}\\quad\\text{收敛当且仅当 }p<1"),
        ]),
        SFFormulaSheetTable(id: "sheet-uni-lim", stage: "大学", title: "极限与高阶等价无穷小替换表（x → 0）", rows: [
            ("正弦", "\\sin x\\sim x"),
            ("正切", "\\tan x\\sim x"),
            ("对数", "\\ln(1+x)\\sim x"),
            ("指数", "e^x-1\\sim x"),
            ("余弦差", "1-\\cos x\\sim\\frac{x^2}{2}"),
            ("对数差", "x-\\ln(1+x)\\sim\\frac{x^2}{2}"),
            ("正弦三阶", "x-\\sin x\\sim\\frac{x^3}{6}"),
            ("反正弦", "\\arcsin x-x\\sim\\frac{x^3}{6}"),
            ("正切三阶", "\\tan x-x\\sim\\frac{x^3}{3}"),
            ("反正切", "x-\\arctan x\\sim\\frac{x^3}{3}"),
            ("正切正弦", "\\tan x-\\sin x\\sim\\frac{x^3}{2}"),
        ]),
        SFFormulaSheetTable(id: "sheet-uni-taylor", stage: "大学", title: "麦克劳林（泰勒）级数展开表", rows: [
            ("指数", "e^x=\\sum_{n=0}^{\\infty}\\frac{x^n}{n!}\\quad(x\\in\\mathbb R)"),
            ("正弦", "\\sin x=\\sum_{n=0}^{\\infty}\\frac{(-1)^nx^{2n+1}}{(2n+1)!}\\quad(x\\in\\mathbb R)"),
            ("余弦", "\\cos x=\\sum_{n=0}^{\\infty}\\frac{(-1)^nx^{2n}}{(2n)!}\\quad(x\\in\\mathbb R)"),
            ("几何级数", "\\frac{1}{1-x}=\\sum_{n=0}^{\\infty}x^n\\quad(|x|<1)"),
            ("对数", "\\ln(1+x)=\\sum_{n=1}^{\\infty}\\frac{(-1)^{n-1}x^n}{n}\\quad(-1<x\\le1)"),
            ("反正切", "\\arctan x=\\sum_{n=0}^{\\infty}\\frac{(-1)^nx^{2n+1}}{2n+1}\\quad(|x|\\le1)"),
            ("二项级数", "(1+x)^a=\\sum_{n=0}^{\\infty}C_a^n x^n\\quad(|x|<1)"),
        ]),
        SFFormulaSheetTable(id: "sheet-uni-mvt", stage: "大学", title: "高阶导数、含参积分与微分中值定理表", rows: [
            ("莱布尼茨", "(uv)^{(n)}=\\sum_{k=0}^nC_n^k u^{(k)}v^{(n-k)}"),
            ("变限积分", "\\frac{d}{dx}\\int_{\\varphi(x)}^{\\psi(x)}f(t)\\,dt=f(\\psi(x))\\psi'(x)-f(\\varphi(x))\\varphi'(x)"),
            ("含参积分", "\\frac{d}{d\\alpha}\\int_a^b f(x,\\alpha)\\,dx=\\int_a^b\\frac{\\partial f}{\\partial\\alpha}\\,dx+f(b,\\alpha)b'-f(a,\\alpha)a'"),
            ("罗尔定理", "f(a)=f(b)\\Rightarrow f'(\\xi)=0\\quad(\\xi\\in(a,b))"),
            ("拉格朗日", "f(b)-f(a)=f'(\\xi)(b-a)\\quad(\\xi\\in(a,b))"),
            ("柯西中值", "[f(b)-f(a)]g'(\\xi)=[g(b)-g(a)]f'(\\xi)"),
            ("泰勒余项", "f(x)=\\sum_{k=0}^n\\frac{f^{(k)}(a)}{k!}(x-a)^k+\\frac{f^{(n+1)}(\\xi)}{(n+1)!}(x-a)^{n+1}"),
        ]),
        SFFormulaSheetTable(id: "sheet-uni-ode", stage: "大学", title: "常微分方程（ODE）通解公式表", rows: [
            ("一阶线性", "y=e^{-\\int P\\,dx}\\left(\\int Qe^{\\int P\\,dx}\\,dx+C\\right)\\quad(y'+Py=Q)"),
            ("伯努利", "y'+Py=Qy^n,\\quad z=y^{1-n},\\quad z'+(1-n)Pz=(1-n)Q"),
            ("不同实根", "y=C_1e^{r_1x}+C_2e^{r_2x}\\quad(r_1\\ne r_2)"),
            ("重实根", "y=(C_1+C_2x)e^{rx}"),
            ("共轭复根", "y=e^{\\alpha x}(C_1\\cos\\beta x+C_2\\sin\\beta x)"),
            ("欧拉方程", "x^2y''+pxy'+qy=f(x),\\quad x=e^t\\quad(x>0)"),
        ]),
    ]

    private static var customURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = base.appendingPathComponent("SampiFolioFormulaPacks", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("custom.json")
    }

    public static func loadCustomEntries() -> [SFFormulaEntry] {
        guard let data = try? Data(contentsOf: customURL),
              let items = try? JSONDecoder().decode([SFFormulaEntry].self, from: data) else {
            return []
        }
        // Older or externally restored stores can contain duplicate IDs.
        var seen = Set<String>()
        return items.filter { !$0.id.hasPrefix("builtin:") && seen.insert($0.id).inserted }
    }

    public static func saveCustomEntries(_ entries: [SFFormulaEntry]) throws {
        let data = try JSONEncoder().encode(entries)
        try data.write(to: customURL, options: .atomic)
    }

    static let maximumPackBytes = 2 * 1024 * 1024

    /// Parses Android-compatible formula pack JSON (`{"version":1,"formulas":[...]}`).
    public static func importPackJSON(_ data: Data) throws -> [SFFormulaEntry] {
        guard data.count <= maximumPackBytes,
              let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              (root["version"] as? Int) == 1,
              let arr = root["formulas"] as? [[String: Any]],
              (1...500).contains(arr.count) else {
            throw NSError(domain: "FormulaPack", code: 1, userInfo: [NSLocalizedDescriptionKey: "格式无效：需要 version=1 且 formulas 数量为 1–500"])
        }
        let validStages: Set<String> = ["小学", "初中", "高中", "大学"]
        var seen = Set<String>()
        var imported: [SFFormulaEntry] = []
        for (idx, obj) in arr.enumerated() {
            func req(_ k: String) throws -> String {
                guard let v = (obj[k] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !v.isEmpty, v.count <= 500 else {
                    throw NSError(domain: "FormulaPack", code: 2, userInfo: [NSLocalizedDescriptionKey: "第 \(idx + 1) 条的 \(k) 无效"])
                }
                return v
            }
            let id = try req("id")
            guard seen.insert(id).inserted, !id.hasPrefix("builtin:") else {
                throw NSError(domain: "FormulaPack", code: 3, userInfo: [NSLocalizedDescriptionKey: "公式 ID 重复或使用了保留前缀 builtin:"])
            }
            let stage = try req("stage")
            guard validStages.contains(stage) else {
                throw NSError(domain: "FormulaPack", code: 4, userInfo: [NSLocalizedDescriptionKey: "学段须为 小学/初中/高中/大学"])
            }
            imported.append(SFFormulaEntry(
                id: id,
                stage: stage,
                module: try req("module"),
                name: try req("name"),
                latex: try req("latex"),
                keywords: (obj["keywords"] as? String) ?? ""
            ))
        }
        var existing = loadCustomEntries()
        let importedIds = Set(imported.map(\.id))
        existing.removeAll { importedIds.contains($0.id) }
        existing.insert(contentsOf: imported, at: 0)
        try saveCustomEntries(existing)
        return imported
    }

    public static func pinyinKey(for text: String) -> String {
        let mutable = NSMutableString(string: text) as CFMutableString
        CFStringTransform(mutable, nil, kCFStringTransformToLatin, false)
        CFStringTransform(mutable, nil, kCFStringTransformStripDiacritics, false)
        let latin = (mutable as String).lowercased()
        let initials = latin.split(separator: " ").compactMap(\.first).map(String.init).joined()
        return "\(text.lowercased()) \(latin) \(initials)"
    }
}
