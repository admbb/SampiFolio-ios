use super::{derivative, eval_math, format_expr, format_num, parse_math, simpson_integral, Expr};

pub(super) fn outer_derivative(f: &str, u: &Expr) -> Expr {
    use Expr::*;
    let square = |x: Expr| Bin('^', Box::new(x), Box::new(Num(2.)));
    let inv = |x: Expr| Bin('/', Box::new(Num(1.)), Box::new(x));
    let call = |s: &str| Call(s.into(), Box::new(u.clone()));
    match f {
        "acos" | "asin" => {
            let rad = Bin('-', Box::new(Num(1.)), Box::new(square(u.clone())));
            let d = inv(Call("sqrt".into(), Box::new(rad)));
            if f == "acos" {
                Neg(Box::new(d))
            } else {
                d
            }
        }
        "atan" => inv(Bin('+', Box::new(Num(1.)), Box::new(square(u.clone())))),
        "abs" => Bin('/', Box::new(u.clone()), Box::new(call("abs"))),
        "log" => inv(Bin(
            '*',
            Box::new(u.clone()),
            Box::new(Call("ln".into(), Box::new(Num(10.)))),
        )),
        "sinh" => call("cosh"),
        "cosh" => call("sinh"),
        "tanh" => inv(square(call("cosh"))),
        _ => Num(0.),
    }
}

pub(super) fn integrate(e: &Expr, a: f64, b: f64) -> f64 {
    if !a.is_finite() || !b.is_finite() {
        return f64::NAN;
    }
    let mut last = simpson_integral(e, a, b, 256);
    if !last.is_finite() {
        return f64::NAN;
    }
    for n in [512, 1024, 2048, 4096, 8192, 16384, 32768] {
        let next = simpson_integral(e, a, b, n);
        if !next.is_finite() {
            return f64::NAN;
        }
        if (last - next).abs() < 1e-7 * (1. + next.abs()) {
            // Independently offset the sample grid to catch aliases and poles between nodes.
            let check = simpson_integral(e, a, b, n + 22);
            if (next - check).abs() < 1e-6 * (1. + next.abs()) {
                return next;
            }
        }
        last = next;
    }
    f64::NAN
}

const ROOT_STEPS: usize = 4096;
// Charge AST node visits, including bisection, local minimization and every
// cusp search in a single extrema request. A derivative can have 4096 nodes.
const MAX_SEARCH_WORK: usize = 32 * 1024 * 1024;

fn node_count(e: &Expr) -> usize {
    match e {
        Expr::Num(_) | Expr::Var(_) => 1,
        Expr::Neg(u) | Expr::Call(_, u) => 1 + node_count(u),
        Expr::Bin(_, l, r) => 1 + node_count(l) + node_count(r),
    }
}

pub(super) fn roots_in(e: &Expr, a: f64, b: f64) -> Result<Vec<f64>, String> {
    let mut remaining = MAX_SEARCH_WORK;
    search_roots(e, a, b, &mut remaining, false)
}

fn search_roots(
    e: &Expr,
    a: f64,
    b: f64,
    remaining: &mut usize,
    extrema: bool,
) -> Result<Vec<f64>, String> {
    let n = ROOT_STEPS;
    let h = (b - a) / n as f64;
    if !h.is_finite() || h <= 0. {
        return Err("请检查求根区间范围和顺序".into());
    }
    let cost = node_count(e);
    let mut f = |x| {
        *remaining = remaining
            .checked_sub(cost)
            .ok_or("求根计算量过大，请缩小区间或简化表达式")?;
        Ok::<_, String>(eval_math(e, x))
    };
    let x_at = |i: usize| if i == n { b } else { a + i as f64 * h };
    let values: Vec<_> = (0..=n).map(|i| f(x_at(i))).collect::<Result<_, _>>()?;
    if values.iter().all(|v| !v.is_finite()) {
        return Err("区间内未找到可计算的点".into());
    }
    let mut roots: Vec<f64> = Vec::new();
    for i in 0..=n {
        let y = values[i];
        if !y.is_finite() {
            continue;
        }
        let x = x_at(i);
        let mut candidate = None;
        if y == 0. {
            if i > 0 && values[i - 1] == 0. && i < n && values[i + 1] == 0. {
                if extrema {
                    // A constant derivative has no isolated stationary points.
                    return Ok(Vec::new());
                }
                return Err("存在连续零值，无法列出离散零点".into());
            }
            candidate = Some(x);
        } else if i > 0
            && values[i - 1].is_finite()
            && values[i - 1] != 0.
            && values[i - 1].is_sign_negative() != y.is_sign_negative()
        {
            let (mut lo, mut hi) = (x_at(i - 1), x);
            for _ in 0..60 {
                let mid = lo.midpoint(hi);
                let v = f(mid)?;
                if !v.is_finite() {
                    break;
                }
                if v == 0. {
                    lo = mid;
                    hi = mid;
                    break;
                }
                if v.signum() == y.signum() {
                    hi = mid;
                } else {
                    lo = mid;
                }
            }
            let r = lo.midpoint(hi);
            if f(r)?.abs() <= 1e-8 * y.abs().max(values[i - 1].abs()).min(1.) {
                candidate = Some(r);
            }
        } else if i > 0
            && i < n
            && values[i - 1].is_finite()
            && values[i + 1].is_finite()
            && y.abs() < values[i - 1].abs()
            && y.abs() <= values[i + 1].abs()
        {
            // Even multiplicity roots do not change sign. Minimize |f| locally and verify the residual.
            let (mut lo, mut hi) = (x_at(i - 1), x_at(i + 1));
            for _ in 0..72 {
                let third = (hi - lo) / 3.;
                if f(lo + third)?.abs() < f(hi - third)?.abs() {
                    hi -= third;
                } else {
                    lo += third;
                }
            }
            let r = lo.midpoint(hi);
            if f(r)?.abs() <= 1e-9 * values[i - 1].abs().max(values[i + 1].abs()).min(1.) {
                candidate = Some(r);
            }
        } else if (i == 0 || i == n)
            && values[if i == 0 { 1 } else { n - 1 }].is_finite()
            && y.abs() < 1e-12
            && y.abs() < 1e-8 * values[if i == 0 { 1 } else { n - 1 }].abs()
        {
            candidate = Some(x);
        }
        if let Some(r) = candidate {
            if roots
                .iter()
                .all(|old| (old - r).abs() > (h * 1e-6).max(4. * f64::EPSILON * r.abs()))
            {
                roots.push(r);
            }
            if roots.len() > 128 {
                return Err("零点过多，请缩小区间".into());
            }
        }
    }
    roots.sort_by(f64::total_cmp);
    Ok(roots)
}

// Coefficients in increasing degree. Only expand actual polynomials and bound the work.
fn polynomial(e: &Expr) -> Option<Vec<f64>> {
    use Expr::*;
    fn product(a: &[f64], b: &[f64]) -> Option<Vec<f64>> {
        if a.len() + b.len() > 34 {
            return None;
        }
        let mut out = vec![0.; a.len() + b.len() - 1];
        for (i, x) in a.iter().enumerate() {
            for (j, y) in b.iter().enumerate() {
                out[i + j] += x * y;
            }
        }
        Some(out)
    }
    match e {
        Num(n) => Some(vec![*n]),
        Var(v) if v == "x" => Some(vec![0., 1.]),
        Neg(u) => Some(polynomial(u)?.into_iter().map(|x| -x).collect()),
        Bin(op, l, r) => {
            let mut a = polynomial(l)?;
            let b = polynomial(r)?;
            match op {
                '+' | '-' => {
                    a.resize(a.len().max(b.len()), 0.);
                    for (i, v) in b.iter().enumerate() {
                        a[i] += if *op == '+' { *v } else { -v };
                    }
                    Some(a)
                }
                '*' => product(&a, &b),
                '/' if b.len() == 1 && b[0] != 0. => Some(a.iter().map(|v| v / b[0]).collect()),
                '^' if b.len() == 1 && b[0].fract() == 0. && (0.0..=32.0).contains(&b[0]) => {
                    let mut out = vec![1.];
                    for _ in 0..b[0] as usize {
                        out = product(&out, &a)?;
                    }
                    Some(out)
                }
                _ => None,
            }
        }
        _ => None,
    }
}

fn expanded(ast: &Expr) -> Result<String, String> {
    let coeff = polynomial(ast).ok_or("仅支持 32 次以内的实系数多项式展开")?;
    render_polynomial(&coeff)
}
fn render_polynomial(coeff: &[f64]) -> Result<String, String> {
    let mut s = String::new();
    for (i, &v) in coeff.iter().enumerate().rev() {
        if !v.is_finite() || v.abs() > 1e100 {
            return Err("系数超出计算范围".into());
        }
        if v == 0. {
            continue;
        }
        if !s.is_empty() {
            s.push_str(if v < 0. { " - " } else { " + " });
        } else if v < 0. {
            s.push('-');
        }
        if i == 0 || v.abs() != 1. {
            s.push_str(&format_num(v.abs()));
            if i > 0 {
                s.push('*');
            }
        }
        if i > 0 {
            s.push('x');
            if i > 1 {
                s.push_str(&format!("^{i}"));
            }
        }
    }
    Ok(if s.is_empty() { "0".to_string() } else { s })
}

// Lower degree mode once, so sampling, differentiation and roots share the same semantics.
fn degrees(e: Expr) -> Expr {
    use Expr::*;
    let scale = |u: Expr, inverse: bool| {
        let pi = Var("pi".into());
        let n = Num(180.);
        let (l, r) = if inverse { (n, pi) } else { (pi, n) };
        Bin(
            '*',
            Box::new(u),
            Box::new(Bin('/', Box::new(l), Box::new(r))),
        )
    };
    match e {
        Call(f, u) => {
            let u = degrees(*u);
            match f.as_str() {
                "sin" | "cos" | "tan" => Call(f, Box::new(scale(u, false))),
                "asin" | "acos" | "atan" => scale(Call(f, Box::new(u)), true),
                _ => Call(f, Box::new(u)),
            }
        }
        Neg(u) => Neg(Box::new(degrees(*u))),
        Bin(op, l, r) => Bin(op, Box::new(degrees(*l)), Box::new(degrees(*r))),
        other => other,
    }
}

fn extrema(ast: &Expr, a: f64, b: f64) -> Result<Vec<f64>, String> {
    let derivative = derivative(ast, "x")?;
    let mut remaining = MAX_SEARCH_WORK;
    let mut points = search_roots(&derivative, a, b, &mut remaining, true)?;
    // At a cusp the derivative may be undefined. Include roots of |u|'s
    // argument. Nested |abs(u)| has the same zeros as |u|.
    fn cusps(
        e: &Expr,
        a: f64,
        b: f64,
        points: &mut Vec<f64>,
        remaining: &mut usize,
    ) -> Result<(), String> {
        match e {
            Expr::Call(f, u) => {
                if f == "abs" && !matches!(&**u, Expr::Call(g,_) if g == "abs") {
                    points.extend(search_roots(u, a, b, remaining, true)?);
                }
                cusps(u, a, b, points, remaining)?;
            }
            Expr::Bin(_, l, r) => {
                cusps(l, a, b, points, remaining)?;
                cusps(r, a, b, points, remaining)?;
            }
            Expr::Neg(u) => cusps(u, a, b, points, remaining)?,
            _ => {}
        }
        Ok(())
    }
    cusps(ast, a, b, &mut points, &mut remaining)?;
    points.sort_by(f64::total_cmp);
    points.dedup_by(|x, y| (*x - *y).abs() < (b - a) * 1e-9);
    points.retain(|&x| {
        let h = ((b - a) * 1e-5).min((x - a).min(b - x) * 0.5);
        if h <= 0. {
            return false;
        }
        let y = eval_math(ast, x);
        let l = eval_math(ast, x - h) - y;
        let r = eval_math(ast, x + h) - y;
        y.is_finite()
            && l.is_finite()
            && r.is_finite()
            && ((l > 0. && r > 0.) || (l < 0. && r < 0.))
    });
    Ok(points)
}

fn latex(e: &Expr) -> String {
    use Expr::*;
    let wrapped = |t: &Expr| format!("\\left({}\\right)", latex(t));
    let factor = |t: &Expr| {
        if matches!(t, Bin('+' | '-', _, _) | Neg(_)) {
            wrapped(t)
        } else {
            latex(t)
        }
    };
    match e {
        Var(v) if v == "pi" => "\\pi".into(),
        Var(_) | Num(_) => format_expr(e),
        Neg(u) => format!("-{}", factor(u)),
        Call(f, u) => match f.as_str() {
            "sqrt" => format!("\\sqrt{{{}}}", latex(u)),
            "abs" => format!("\\left|{}\\right|", latex(u)),
            _ => format!("\\mathrm{{{f}}}{}", wrapped(u)),
        },
        Bin(op, l, r) => match op {
            '/' => format!("\\frac{{{}}}{{{}}}", latex(l), latex(r)),
            '^' => {
                let base = if matches!(**l, Var(_) | Call(_, _)) || matches!(**l,Num(n) if n>=0.) {
                    latex(l)
                } else {
                    wrapped(l)
                };
                format!("{base}^{{{}}}", latex(r))
            }
            '*' if matches!(**l, Num(_))
                && matches!(**r, Var(_) | Call(_, _) | Bin('+' | '-', _, _)) =>
            {
                format!("{}{}", factor(l), factor(r))
            }
            '*' if matches!(**l, Num(_))
                && matches!(&**r, Bin('^',base,_) if matches!(**base,Var(_))) =>
            {
                format!("{}{}", factor(l), factor(r))
            }
            '*' => format!("{} \\cdot {}", factor(l), factor(r)),
            '-' => format!("{} - {}", latex(l), factor(r)),
            _ => format!("{} {op} {}", latex(l), latex(r)),
        },
    }
}

pub fn calculate(raw: &str, op: i32, a: f64, b: f64) -> Result<String, String> {
    let ast = parse_math(raw)?;
    let finite = |v: f64| {
        if v.is_finite() {
            Ok(format_num(v))
        } else {
            Err("该点无定义或超出数值范围".to_string())
        }
    };
    match op {
        0 => Ok(format_expr(&ast)),
        1 if !a.is_finite() => Err("自变量超出数值范围".into()),
        1 => finite(eval_math(&ast, a)),
        2 => expanded(&ast),
        3 | 4 => {
            let mut d = derivative(&ast, "x")?;
            if op == 4 {
                if format_expr(&d).len() > 640 {
                    return Err("导数过于复杂，请分段计算".into());
                }
                d = derivative(&d, "x")?;
            }
            Ok(expanded(&d).unwrap_or_else(|_| format_expr(&d)))
        }
        5 => Ok(roots_in(&ast, a, b)?
            .into_iter()
            .map(format_num)
            .collect::<Vec<_>>()
            .join(",")),
        6 => finite(integrate(&ast, a, b))
            .map_err(|_| "区间内有无定义点或积分未收敛，请检查上下限".into()),
        7 => Ok(latex(&ast)),
        8 => {
            let coeff = polynomial(&ast).ok_or("原函数计算支持 32 次以内的多项式")?;
            let mut anti = vec![0.];
            anti.extend(coeff.iter().enumerate().map(|(i, c)| c / (i + 1) as f64));
            render_polynomial(&anti)
        }
        9 => {
            if !a.is_finite() {
                return Err("自变量超出数值范围".into());
            }
            let y = eval_math(&ast, a);
            let slope = eval_math(&derivative(&ast, "x")?, a);
            if !y.is_finite() || !slope.is_finite() {
                return Err("该点函数值或斜率无定义".into());
            }
            render_polynomial(&[y - slope * a, slope])
        }
        10 => Ok(format_expr(&degrees(ast))),
        11 => Ok(extrema(&ast, a, b)?
            .into_iter()
            .map(format_num)
            .collect::<Vec<_>>()
            .join(",")),
        _ => Err("未知计算类型".into()),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn workbench_degree_conversion_and_variable_evaluation() {
        let numeric = |expr: &str, x| calculate(expr, 1, x, 0.0).unwrap().parse::<f64>().unwrap();
        for (expr, expected) in [("sin(x+30)", 1.0), ("sin(asin(0.5))", 0.5)] {
            let converted = calculate(expr, 10, 0.0, 0.0).unwrap();
            assert!(
                (numeric(&converted, 60.0) - expected).abs() < 1e-6,
                "{converted}"
            );
        }
        assert!((numeric("exp(x)", 1.0) - std::f64::consts::E).abs() < 1e-6);
    }

    #[test]
    fn syntax() {
        for bad in ["foo(x)", "bad", "x(", "2 5", "sin", "3..4"] {
            assert!(parse_math(bad).is_err());
        }
        assert_eq!(calculate("-x²+2x(x-1)", 1, 3., 0.).unwrap(), "3");
        assert_eq!(calculate("2^3^2", 1, 0., 0.).unwrap(), "512");
        assert!(parse_math(&"(".repeat(300)).is_err());
    }
    #[test]
    fn derivatives() {
        for expr in [
            "log(x)", "asin(x)", "acos(x)", "atan(x)", "abs(x)", "sinh(2x)", "tanh(x)", "x^x",
            "x^(-2)", "(-x)^2",
        ] {
            let x = 0.4;
            let d = calculate(expr, 3, 0., 0.).unwrap();
            let v = eval_math(&parse_math(&d).unwrap(), x);
            let ast = parse_math(expr).unwrap();
            let diff = (eval_math(&ast, x + 1e-6) - eval_math(&ast, x - 1e-6)) / 2e-6;
            assert!((diff - v).abs() < 1e-5, "{expr}: {d}");
        }
    }
    #[test]
    fn expansion() {
        assert_eq!(
            calculate("(x-2)^3", 2, 0., 0.).unwrap(),
            "x^3 - 6*x^2 + 12*x - 8"
        );
        assert_eq!(calculate("x^4-2x", 4, 0., 0.).unwrap(), "12*x^2");
    }
    #[test]
    fn zeros() {
        let roots = |s| roots_in(&parse_math(s).unwrap(), -2., 2.).unwrap();
        assert_eq!(roots("x^2-4"), vec![-2., 2.]);
        assert_eq!(roots("tan(x)").len(), 1);
        assert!(roots("1/(x-0.12)").is_empty());
        assert!(roots("0.000000001").is_empty());
        assert!((roots("(x-0.12)^2")[0] - 0.12).abs() < 1e-8);
    }
    #[test]
    fn root_search_handles_shifted_intervals_and_tiny_scales() {
        let e = parse_math("(x-1000000000)*(x-1000000001)").unwrap();
        assert_eq!(
            roots_in(&e, 999999999., 1000000003.).unwrap(),
            [1e9, 1e9 + 1.]
        );
        let small = parse_math("1e-200*(x-0.3)").unwrap();
        assert_eq!(roots_in(&small, 0., 1.).unwrap(), [0.3]);
        for op in [5, 11] {
            assert!(calculate("x", op, 2., 1.).is_err());
            assert!(calculate("x", op, -f64::MAX, f64::MAX).is_err());
        }
        assert!(calculate("3", 1, f64::NAN, 0.).is_err());
    }

    #[test]
    fn extrema_propagate_search_errors_and_bound_refinement() {
        let e = parse_math("x-0.123").unwrap();
        let mut remaining = (ROOT_STEPS + 1) * node_count(&e);
        assert!(search_roots(&e, 0., 1., &mut remaining, false).is_err());
        assert_eq!(remaining, 0);
        assert!(calculate("sin(1000*x)", 11, -1., 1.).is_err());
        assert_eq!(calculate("3", 11, -1., 1.).unwrap(), "");
        assert_eq!(calculate("abs(abs(x))", 11, -1., 1.).unwrap(), "0");
    }

    #[test]
    fn graph_analysis() {
        let deg = |s| calculate(s, 10, 0., 0.).unwrap();
        assert_eq!(calculate(&deg("sin(x)"), 1, 90., 0.).unwrap(), "1");
        assert!(
            (calculate(&deg("asin(sin(x))"), 1, 30., 0.)
                .unwrap()
                .parse::<f64>()
                .unwrap()
                - 30.)
                .abs()
                < 1e-9
        );
        for (f, expected) in [
            ("x^3-3x", "-1,1"),
            ("x^3", ""),
            ("1/x", ""),
            ("abs(x)", "0"),
        ] {
            assert_eq!(calculate(f, 11, -3., 3.).unwrap(), expected, "{f}");
        }
        assert_eq!(calculate("2x^2-3x", 7, 0., 0.).unwrap(), "2x^{2} - 3x");
    }
    #[test]
    fn output() {
        assert_eq!(calculate("x^2", 9, 2., 0.).unwrap(), "4*x - 4");
        assert!(calculate("abs(x)", 9, 0., 0.).is_err());
        assert_eq!(calculate("3x^2-2", 8, 0., 0.).unwrap(), "x^3 - 2*x");
        assert_eq!(calculate("1e-4*x", 1, 2., 0.).unwrap(), "0.0002");
        assert_eq!(calculate("x^12/3", 7, 0., 0.).unwrap(), r"\frac{x^{12}}{3}");
    }
    #[test]
    fn integral() {
        assert!((integrate(&parse_math("x^2").unwrap(), 3., 0.) + 9.).abs() < 1e-7);
        assert!(integrate(&parse_math("1/x").unwrap(), -1., 1.).is_nan());
        assert!(integrate(&parse_math("1/(x-0.13)").unwrap(), -1., 1.).is_nan());
    }
}
