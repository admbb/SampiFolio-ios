//! Pure-Rust symbolic calculus, expression evaluator, and LaTeX -> GeoGebra converter.
//! Ported from Android `sampifolio_core v3.1.0` with JNI shims removed.

mod calculus;
pub use calculus::calculate;

// ============================================================================
// 1. High-Speed Stroke Smoothing (Chaikin + Auto-Straighten) & Hit Testing
// ============================================================================

pub fn smooth_stroke_points(pts: &[f32], auto_straighten: bool) -> Vec<f32> {
    let n = pts.len() / 3;
    if n < 3 {
        return pts.to_vec();
    }

    if auto_straighten && n >= 6 {
        let x0 = pts[0];
        let y0 = pts[1];
        let p0 = pts[2];
        let x1 = pts[(n - 1) * 3];
        let y1 = pts[(n - 1) * 3 + 1];
        let p1 = pts[(n - 1) * 3 + 2];
        let dx = x1 - x0;
        let dy = y1 - y0;
        let chord = dx.hypot(dy);
        if chord > 45.0 {
            let mut max_dev = 0.0_f32;
            for i in 1..(n - 1) {
                let px = pts[i * 3];
                let py = pts[i * 3 + 1];
                let dist = ((dy * px - dx * py + x1 * y0 - y1 * x0).abs()) / chord;
                if dist > max_dev {
                    max_dev = dist;
                }
            }
            if max_dev <= (chord * 0.042).max(4.5) {
                let avg_p = (p0 + p1) * 0.5;
                return vec![x0, y0, avg_p, x1, y1, avg_p];
            }
        }
    }

    let mut out = Vec::with_capacity(n * 3 * 2);
    out.push(pts[0]);
    out.push(pts[1]);
    out.push(pts[2]);
    for i in 0..(n - 1) {
        let ax = pts[i * 3];
        let ay = pts[i * 3 + 1];
        let ap = pts[i * 3 + 2];
        let bx = pts[(i + 1) * 3];
        let by = pts[(i + 1) * 3 + 1];
        let bp = pts[(i + 1) * 3 + 2];
        out.push(ax * 0.75 + bx * 0.25);
        out.push(ay * 0.75 + by * 0.25);
        out.push(ap * 0.75 + bp * 0.25);
        out.push(ax * 0.25 + bx * 0.75);
        out.push(ay * 0.25 + by * 0.75);
        out.push(ap * 0.25 + bp * 0.75);
    }
    out.push(pts[(n - 1) * 3]);
    out.push(pts[(n - 1) * 3 + 1]);
    out.push(pts[(n - 1) * 3 + 2]);
    out
}

pub fn hit_test_polyline(pts: &[f32], ex: f32, ey: f32, radius: f32) -> bool {
    let n = pts.len() / 2;
    if n == 0 || !radius.is_finite() || radius < 0.0 {
        return false;
    }
    let r2 = radius * radius;
    if n == 1 {
        let dx = pts[0] - ex;
        let dy = pts[1] - ey;
        return dx * dx + dy * dy <= r2;
    }
    for i in 0..(n - 1) {
        let ax = pts[i * 2];
        let ay = pts[i * 2 + 1];
        let bx = pts[(i + 1) * 2];
        let by = pts[(i + 1) * 2 + 1];
        let abx = bx - ax;
        let aby = by - ay;
        let len2 = abx * abx + aby * aby;
        let t = if len2 == 0.0 {
            0.0
        } else {
            (((ex - ax) * abx + (ey - ay) * aby) / len2).clamp(0.0, 1.0)
        };
        let cx = ax + t * abx;
        let cy = ay + t * aby;
        let dx = ex - cx;
        let dy = ey - cy;
        if dx * dx + dy * dy <= r2 {
            return true;
        }
    }
    false
}

// ============================================================================
// 2. LaTeX -> GeoGebra Command Converter
// ============================================================================

fn convert_latex_expr(src: &str) -> Result<String, String> {
    convert_latex_at_depth(src, 0)
}

const MAX_LATEX_DEPTH: usize = 48;

fn convert_latex_at_depth(src: &str, nesting: usize) -> Result<String, String> {
    if nesting > MAX_LATEX_DEPTH || src.len() > 8192 || src.matches('{').count() > 128 {
        return Err("LaTeX input too complex".into());
    }
    let chars: Vec<char> = src.chars().collect();
    let mut i = 0usize;

    fn skip_ws(chars: &[char], i: &mut usize) {
        while *i < chars.len() && chars[*i].is_whitespace() {
            *i += 1;
        }
    }

    fn read_group(
        chars: &[char],
        i: &mut usize,
        open: char,
        close: char,
        nesting: usize,
    ) -> Result<String, String> {
        if *i >= chars.len() || chars[*i] != open {
            return Err("missing group".into());
        }
        *i += 1;
        let mut depth = 1usize;
        let start = *i;
        while *i < chars.len() && depth > 0 {
            if chars[*i] == open {
                depth += 1;
            } else if chars[*i] == close {
                depth -= 1;
            }
            *i += 1;
        }
        if depth != 0 {
            return Err("unclosed group".into());
        }
        let inner: String = chars[start..(*i - 1)].iter().collect();
        convert_latex_at_depth(&inner, nesting + 1)
    }

    fn read_arg(chars: &[char], i: &mut usize, nesting: usize) -> Result<String, String> {
        if nesting > MAX_LATEX_DEPTH {
            return Err("LaTeX input too complex".into());
        }
        skip_ws(chars, i);
        if *i >= chars.len() {
            return Err("missing argument".into());
        }
        if chars[*i] == '}' {
            return Err("unexpected }".into());
        }
        if chars[*i] == '{' {
            return read_group(chars, i, '{', '}', nesting);
        }
        if chars[*i] == '\\' {
            *i += 1;
            let start = *i;
            while *i < chars.len() && chars[*i].is_ascii_alphabetic() {
                *i += 1;
            }
            let name: String = chars[start..*i].iter().collect();
            return match name.as_str() {
                "sqrt" => Ok(format!("sqrt({})", read_arg(chars, i, nesting + 1)?)),
                "pi" => Ok("pi".into()),
                _ => Err(format!("unknown arg \\{name}")),
            };
        }
        let c = chars[*i];
        *i += 1;
        Ok(c.to_string())
    }

    let mut out = String::new();
    while i < chars.len() {
        let ch = chars[i];
        i += 1;
        if ch == '\\' {
            let start = i;
            while i < chars.len() && chars[i].is_ascii_alphabetic() {
                i += 1;
            }
            if i == start {
                if i < chars.len() {
                    i += 1;
                }
                continue;
            }
            let name: String = chars[start..i].iter().collect();
            match name.as_str() {
                "frac" | "dfrac" | "tfrac" => {
                    let a = read_arg(&chars, &mut i, nesting)?;
                    let b = read_arg(&chars, &mut i, nesting)?;
                    out.push_str(&format!("(({a})/({b}))"));
                }
                "sqrt" => {
                    skip_ws(&chars, &mut i);
                    let root_n = if i < chars.len() && chars[i] == '[' {
                        Some(read_group(&chars, &mut i, '[', ']', nesting)?)
                    } else {
                        None
                    };
                    let a = read_arg(&chars, &mut i, nesting)?;
                    if let Some(n) = root_n {
                        out.push_str(&format!("(({a})^(1/({n})))"));
                    } else {
                        out.push_str(&format!("sqrt({a})"));
                    }
                }
                "boxed" | "mathrm" | "mathbf" | "text" => {
                    out.push_str(&read_arg(&chars, &mut i, nesting)?);
                }
                "displaystyle" | "textstyle" | "left" | "right" | "quad" | "qquad" => {
                    out.push(' ');
                }
                "sin" | "cos" | "tan" | "cot" | "sec" | "csc" | "ln" | "log" | "pi" => {
                    out.push_str(&format!(" {name} "));
                }
                "arcsin" => out.push_str(" asin "),
                "arccos" => out.push_str(" acos "),
                "arctan" => out.push_str(" atan "),
                "cdot" | "times" => out.push_str(" * "),
                "div" => out.push_str(" / "),
                "pm" => out.push_str(" ± "),
                "mp" => out.push_str(" ∓ "),
                _ => return Err(format!("unknown macro \\{name}")),
            }
        } else if ch == '{' {
            i -= 1;
            let g = read_group(&chars, &mut i, '{', '}', nesting)?;
            out.push_str(&format!("({g})"));
        } else if ch == '}' {
            return Err("unexpected }".into());
        } else {
            out.push(ch);
        }
    }
    Ok(out)
}

fn insert_implicit_mul(input: &str) -> String {
    let mut tokens: Vec<String> = Vec::new();
    let chars: Vec<char> = input.chars().collect();
    let mut i = 0;
    while i < chars.len() {
        let c = chars[i];
        if c.is_whitespace() {
            i += 1;
        } else if c.is_ascii_digit() || c == '.' {
            let s = i;
            while i < chars.len() && (chars[i].is_ascii_digit() || chars[i] == '.') {
                i += 1;
            }
            tokens.push(chars[s..i].iter().collect());
        } else if c.is_ascii_alphabetic() {
            let s = i;
            while i < chars.len() && chars[i].is_ascii_alphabetic() {
                i += 1;
            }
            tokens.push(chars[s..i].iter().collect());
        } else {
            tokens.push(c.to_string());
            i += 1;
        }
    }

    let is_func = |t: &str| {
        matches!(
            t,
            "f" | "g"
                | "sin"
                | "cos"
                | "tan"
                | "cot"
                | "sec"
                | "csc"
                | "sqrt"
                | "abs"
                | "exp"
                | "ln"
                | "log"
                | "cbrt"
                | "asin"
                | "acos"
                | "atan"
        )
    };
    let is_num_or_ident = |t: &str| {
        t.chars()
            .next()
            .map(|c| c.is_ascii_alphanumeric() || c == '.')
            .unwrap_or(false)
    };

    let mut res = String::new();
    for j in 0..tokens.len() {
        let t = &tokens[j];
        if j > 0 {
            let prev = &tokens[j - 1];
            let prev_ends_val = is_num_or_ident(prev) || prev == ")";
            let cur_starts_val = t == "(" || is_num_or_ident(t);
            if prev_ends_val && cur_starts_val && !(t == "(" && is_func(prev)) {
                res.push('*');
            }
        }
        res.push_str(t);
    }
    res
}

pub fn latex_to_geogebra_commands(raw_latex: &str) -> Result<Vec<String>, String> {
    if raw_latex.len() > 8192 {
        return Err("LaTeX input too complex".into());
    }
    let cleaned = raw_latex
        .trim()
        .trim_matches(['。', '，', ',', ';'])
        .trim_end_matches('.')
        .replace('$', "")
        .replace('~', " ")
        .replace('−', "-")
        .replace('×', "*")
        .replace('÷', "/")
        .replace('²', "^2")
        .replace('³', "^3");

    let converted = convert_latex_expr(&cleaned)?;
    let variants: Vec<String> = if converted.contains('±') || converted.contains('∓') {
        vec![
            converted.replace('±', "+").replace('∓', "-"),
            converted.replace('±', "-").replace('∓', "+"),
        ]
    } else {
        vec![converted]
    };

    let mut commands = Vec::new();
    for v in variants {
        let expr = insert_implicit_mul(&v);
        if expr.is_empty() {
            return Err("empty expression".into());
        }
        if !expr.contains('=') {
            commands.push(format!("f(x)={expr}"));
        } else {
            let parts: Vec<&str> = expr.split('=').collect();
            if parts.len() != 2 || parts[0].is_empty() || parts[1].is_empty() {
                return Err("invalid equation".into());
            }
            let (lhs, rhs) = (parts[0], parts[1]);
            if lhs == "y" || lhs == "f(x)" || lhs == "x" || expr.contains('y') {
                commands.push(expr);
            } else if rhs == "0" {
                commands.push(format!("f(x)={lhs}"));
            } else {
                commands.push(format!("f(x)=({lhs})-({rhs})"));
            }
        }
    }
    Ok(commands)
}

// ============================================================================
// 3. Symbolic Calculus & Function Evaluator
// ============================================================================

#[derive(Clone, Debug)]
pub enum Expr {
    Num(f64),
    Var(String),
    Neg(Box<Expr>),
    Bin(char, Box<Expr>, Box<Expr>),
    Call(String, Box<Expr>),
}

#[derive(Clone, Debug, PartialEq)]
enum Tok {
    Num(f64),
    Ident(String),
    Op(char),
    LParen,
    RParen,
}

fn tokenize_math(raw: &str) -> Result<Vec<Tok>, String> {
    let s = raw
        .to_ascii_lowercase()
        .replace('·', "*")
        .replace('（', "(")
        .replace('）', ")")
        .replace('√', "sqrt")
        .replace('−', "-")
        .replace('×', "*")
        .replace('÷', "/")
        .replace('π', " pi ")
        .replace('²', "^2")
        .replace('³', "^3");
    let chars: Vec<char> = s.chars().collect();
    let mut raw_toks = Vec::new();
    let mut i = 0;
    while i < chars.len() {
        let c = chars[i];
        if c.is_whitespace() {
            i += 1;
        } else if c.is_ascii_digit() || c == '.' {
            let start = i;
            while i < chars.len() && (chars[i].is_ascii_digit() || chars[i] == '.') {
                i += 1;
            }
            if chars.get(i) == Some(&'e') {
                let j = i + 1 + usize::from(matches!(chars.get(i + 1), Some('+' | '-')));
                if chars.get(j).is_some_and(char::is_ascii_digit) {
                    i = j;
                    while i < chars.len() && chars[i].is_ascii_digit() {
                        i += 1;
                    }
                }
            }
            let num: f64 = chars[start..i]
                .iter()
                .collect::<String>()
                .parse()
                .map_err(|_| "数字格式错误".to_string())?;
            if !num.is_finite() {
                return Err("数字超出范围".into());
            }
            raw_toks.push(Tok::Num(num));
        } else if c.is_ascii_alphabetic() {
            let start = i;
            while i < chars.len() && chars[i].is_ascii_alphabetic() {
                i += 1;
            }
            let ident: String = chars[start..i].iter().collect();
            raw_toks.push(Tok::Ident(ident));
        } else if matches!(c, '+' | '-' | '*' | '/' | '^') {
            raw_toks.push(Tok::Op(c));
            i += 1;
        } else if c == '(' {
            raw_toks.push(Tok::LParen);
            i += 1;
        } else if c == ')' {
            raw_toks.push(Tok::RParen);
            i += 1;
        } else {
            return Err(format!("无法识别字符 '{c}'"));
        }
    }

    let mut out = Vec::with_capacity(raw_toks.len() * 2);
    for t in raw_toks {
        if let Some(prev) = out.last() {
            let prev_val = matches!(prev, Tok::Num(_) | Tok::Ident(_) | Tok::RParen);
            let cur_val = matches!(t, Tok::Ident(_) | Tok::LParen | Tok::Num(_));
            let is_fn_call = matches!(prev, Tok::Ident(id) if !matches!(id.as_str(),"x"|"e"|"pi"))
                && matches!(t, Tok::LParen);
            if matches!(prev, Tok::Num(_)) && matches!(t, Tok::Num(_)) {
                return Err("数字之间缺少运算符".into());
            }
            if prev_val && cur_val && !is_fn_call {
                out.push(Tok::Op('*'));
            }
        }
        out.push(t);
    }
    Ok(out)
}

// Bound recursive descent separately from the total number of tokens. Each nested
// group re-enters the entire precedence chain before a closing token is checked.
const MAX_PARSE_DEPTH: usize = 48;

struct MathParser {
    toks: Vec<Tok>,
    pos: usize,
}

impl MathParser {
    fn peek(&self) -> Option<&Tok> {
        self.toks.get(self.pos)
    }
    fn next(&mut self) -> Option<Tok> {
        if self.pos < self.toks.len() {
            let t = self.toks[self.pos].clone();
            self.pos += 1;
            Some(t)
        } else {
            None
        }
    }
    fn parse_add(&mut self, depth: usize) -> Result<Expr, String> {
        let mut lhs = self.parse_mul(depth)?;
        while let Some(Tok::Op(op @ ('+' | '-'))) = self.peek().cloned() {
            self.next();
            let rhs = self.parse_mul(depth)?;
            lhs = Expr::Bin(op, Box::new(lhs), Box::new(rhs));
        }
        Ok(lhs)
    }
    fn parse_mul(&mut self, depth: usize) -> Result<Expr, String> {
        let mut lhs = self.parse_unary(depth)?;
        while let Some(Tok::Op(op @ ('*' | '/'))) = self.peek().cloned() {
            self.next();
            let rhs = self.parse_unary(depth)?;
            lhs = Expr::Bin(op, Box::new(lhs), Box::new(rhs));
        }
        Ok(lhs)
    }
    fn parse_unary(&mut self, depth: usize) -> Result<Expr, String> {
        if depth > MAX_PARSE_DEPTH {
            return Err("表达式嵌套过深".into());
        }
        if let Some(Tok::Op('-')) = self.peek() {
            self.next();
            return Ok(Expr::Neg(Box::new(self.parse_unary(depth + 1)?)));
        }
        if let Some(Tok::Op('+')) = self.peek() {
            self.next();
            return self.parse_unary(depth + 1);
        }
        self.parse_pow(depth)
    }
    fn parse_pow(&mut self, depth: usize) -> Result<Expr, String> {
        let base = self.parse_primary(depth)?;
        if let Some(Tok::Op('^')) = self.peek() {
            self.next();
            let exp = self.parse_unary(depth + 1)?;
            return Ok(Expr::Bin('^', Box::new(base), Box::new(exp)));
        }
        Ok(base)
    }
    fn parse_primary(&mut self, depth: usize) -> Result<Expr, String> {
        match self.next() {
            Some(Tok::Num(v)) => Ok(Expr::Num(v)),
            Some(Tok::Ident(name)) => {
                if let Some(Tok::LParen) = self.peek() {
                    self.next();
                    let arg = self.parse_add(depth + 1)?;
                    if self.next() != Some(Tok::RParen) {
                        return Err("缺少右括号".into());
                    }
                    if !matches!(
                        name.as_str(),
                        "sin"
                            | "cos"
                            | "tan"
                            | "asin"
                            | "acos"
                            | "atan"
                            | "exp"
                            | "ln"
                            | "log"
                            | "sqrt"
                            | "abs"
                            | "sinh"
                            | "cosh"
                            | "tanh"
                    ) {
                        return Err(format!("不支持的函数 {name}"));
                    }
                    Ok(Expr::Call(name, Box::new(arg)))
                } else {
                    if !matches!(name.as_str(), "x" | "pi" | "e") {
                        return Err(format!("未知变量 {name}，函数需要括号"));
                    }
                    Ok(Expr::Var(name))
                }
            }
            Some(Tok::LParen) => {
                let inner = self.parse_add(depth + 1)?;
                if self.next() != Some(Tok::RParen) {
                    return Err("缺少右括号".into());
                }
                Ok(inner)
            }
            _ => Err("请检查运算符和括号".into()),
        }
    }
}

pub fn parse_math(raw: &str) -> Result<Expr, String> {
    if raw.len() > 1024 {
        return Err("表达式过长".into());
    }
    let input = raw.trim().replace('\\', "");
    let input = input
        .split_once('=')
        .and_then(|(lhs, rhs)| {
            matches!(lhs.trim().to_ascii_lowercase().as_str(), "y" | "f(x)").then_some(rhs)
        })
        .unwrap_or(&input);
    let toks = tokenize_math(input)?;
    if toks.len() > 192 {
        return Err("表达式过于复杂，请分段输入".into());
    }
    let mut p = MathParser { toks, pos: 0 };
    let e = p.parse_add(0)?;
    if p.pos != p.toks.len() {
        return Err("表达式末尾有多余字符".into());
    }
    Ok(e)
}

pub fn eval_math(e: &Expr, x: f64) -> f64 {
    match e {
        Expr::Num(v) => *v,
        Expr::Var(name) => match name.as_str() {
            "x" => x,
            "pi" => std::f64::consts::PI,
            "e" => std::f64::consts::E,
            _ => f64::NAN,
        },
        Expr::Neg(inner) => -eval_math(inner, x),
        Expr::Bin(op, l, r) => {
            let a = eval_math(l, x);
            let b = eval_math(r, x);
            if !a.is_finite() || !b.is_finite() {
                return f64::NAN;
            }
            match op {
                '+' => a + b,
                '-' => a - b,
                '*' => a * b,
                '/' => a / b,
                '^' => a.powf(b),
                _ => f64::NAN,
            }
        }
        Expr::Call(fn_name, arg) => {
            let v = eval_math(arg, x);
            if !v.is_finite() {
                return f64::NAN;
            }
            match fn_name.as_str() {
                "sinh" => v.sinh(),
                "cosh" => v.cosh(),
                "tanh" => v.tanh(),
                "tan" if v.cos().abs() < 1e-14 => f64::NAN,
                "sin" => v.sin(),
                "cos" => v.cos(),
                "tan" => v.tan(),
                "asin" => v.asin(),
                "acos" => v.acos(),
                "atan" => v.atan(),
                "sqrt" => v.sqrt(),
                "abs" => v.abs(),
                "ln" => v.ln(),
                "log" => v.log10(),
                "exp" => v.exp(),
                _ => f64::NAN,
            }
        }
    }
}

pub(crate) fn derivative(e: &Expr, variable: &str) -> Result<Expr, String> {
    const MAX_DERIVATIVE_NODES: usize = 4096;
    fn measure(e: &Expr, depth: usize) -> Option<(usize, usize)> {
        if depth > 128 {
            return None;
        }
        let (input, output) = match e {
            Expr::Num(_) | Expr::Var(_) => (1, 1),
            Expr::Neg(u) => {
                let (size, diff) = measure(u, depth + 1)?;
                (1 + size, 1 + diff)
            }
            Expr::Call(_, u) => {
                let (size, diff) = measure(u, depth + 1)?;
                (1 + size, 10 + 2 * size + diff)
            }
            Expr::Bin(op, l, r) => {
                let (left, dl) = measure(l, depth + 1)?;
                let (right, dr) = measure(r, depth + 1)?;
                let added = match op {
                    '+' | '-' => 1,
                    '*' => 3 + left + right,
                    '/' => 6 + left + 2 * right,
                    _ => 8 + 3 * left + 2 * right,
                };
                (1 + left + right, added + dl + dr)
            }
        };
        (input <= MAX_DERIVATIVE_NODES && output <= MAX_DERIVATIVE_NODES).then_some((input, output))
    }
    measure(e, 0).ok_or("导数过于复杂，请分段计算")?;
    Ok(simplify_math(&diff_raw(e, variable)))
}

fn diff_raw(e: &Expr, v: &str) -> Expr {
    match e {
        Expr::Num(_) => Expr::Num(0.0),
        Expr::Var(name) => Expr::Num(if name.eq_ignore_ascii_case(v) {
            1.0
        } else {
            0.0
        }),
        Expr::Neg(inner) => Expr::Neg(Box::new(diff_raw(inner, v))),
        Expr::Bin(op, l, r) => match op {
            '+' => Expr::Bin('+', Box::new(diff_raw(l, v)), Box::new(diff_raw(r, v))),
            '-' => Expr::Bin('-', Box::new(diff_raw(l, v)), Box::new(diff_raw(r, v))),
            '*' => Expr::Bin(
                '+',
                Box::new(Expr::Bin('*', Box::new(diff_raw(l, v)), r.clone())),
                Box::new(Expr::Bin('*', l.clone(), Box::new(diff_raw(r, v)))),
            ),
            '/' => Expr::Bin(
                '/',
                Box::new(Expr::Bin(
                    '-',
                    Box::new(Expr::Bin('*', Box::new(diff_raw(l, v)), r.clone())),
                    Box::new(Expr::Bin('*', l.clone(), Box::new(diff_raw(r, v)))),
                )),
                Box::new(Expr::Bin('^', r.clone(), Box::new(Expr::Num(2.0)))),
            ),
            '^' => {
                if let Expr::Num(n) = simplify_math(r) {
                    if n == 0.0 {
                        return Expr::Num(0.0);
                    }
                    Expr::Bin(
                        '*',
                        Box::new(Expr::Bin(
                            '*',
                            Box::new(Expr::Num(n)),
                            Box::new(Expr::Bin('^', l.clone(), Box::new(Expr::Num(n - 1.0)))),
                        )),
                        Box::new(diff_raw(l, v)),
                    )
                } else {
                    Expr::Bin(
                        '*',
                        Box::new(e.clone()),
                        Box::new(Expr::Bin(
                            '+',
                            Box::new(Expr::Bin(
                                '*',
                                Box::new(diff_raw(r, v)),
                                Box::new(Expr::Call("ln".into(), l.clone())),
                            )),
                            Box::new(Expr::Bin(
                                '/',
                                Box::new(Expr::Bin('*', r.clone(), Box::new(diff_raw(l, v)))),
                                l.clone(),
                            )),
                        )),
                    )
                }
            }
            _ => Expr::Num(0.0),
        },
        Expr::Call(f, arg) => {
            let du = diff_raw(arg, v);
            let outer = match f.to_ascii_lowercase().as_str() {
                "asin" | "acos" | "atan" | "log" | "abs" | "sinh" | "cosh" | "tanh" => {
                    calculus::outer_derivative(f, arg)
                }
                "sin" => Expr::Call("cos".into(), arg.clone()),
                "cos" => Expr::Neg(Box::new(Expr::Call("sin".into(), arg.clone()))),
                "tan" => Expr::Bin(
                    '/',
                    Box::new(Expr::Num(1.0)),
                    Box::new(Expr::Bin(
                        '^',
                        Box::new(Expr::Call("cos".into(), arg.clone())),
                        Box::new(Expr::Num(2.0)),
                    )),
                ),
                "exp" => Expr::Call("exp".into(), arg.clone()),
                "ln" => Expr::Bin('/', Box::new(Expr::Num(1.0)), arg.clone()),
                "sqrt" => Expr::Bin(
                    '/',
                    Box::new(Expr::Num(1.0)),
                    Box::new(Expr::Bin(
                        '*',
                        Box::new(Expr::Num(2.0)),
                        Box::new(Expr::Call("sqrt".into(), arg.clone())),
                    )),
                ),
                _ => Expr::Num(0.0),
            };
            Expr::Bin('*', Box::new(outer), Box::new(du))
        }
    }
}

// Only discard a subtree in 0*u or u^0 when it cannot hide a domain error.
fn defined_for_real_x(e: &Expr) -> bool {
    match e {
        Expr::Num(v) => v.is_finite(),
        Expr::Var(name) => matches!(name.as_str(), "x" | "pi" | "e"),
        Expr::Neg(u) => defined_for_real_x(u),
        Expr::Bin('+' | '-' | '*', l, r) => defined_for_real_x(l) && defined_for_real_x(r),
        Expr::Bin('/', l, r) => {
            matches!(**r, Expr::Num(v) if v.is_finite() && v != 0.) && defined_for_real_x(l)
        }
        Expr::Bin('^', l, r) => {
            matches!(**r, Expr::Num(v) if v.fract() == 0. && v >= 0.) && defined_for_real_x(l)
        }
        Expr::Call(name, u) => {
            matches!(
                name.as_str(),
                "sin" | "cos" | "atan" | "abs" | "exp" | "sinh" | "cosh" | "tanh"
            ) && defined_for_real_x(u)
        }
        _ => false,
    }
}

pub fn simplify_math(e: &Expr) -> Expr {
    match e {
        Expr::Num(_) | Expr::Var(_) => e.clone(),
        Expr::Neg(inner) => match simplify_math(inner) {
            Expr::Num(v) => Expr::Num(-v),
            Expr::Neg(x) => *x,
            other => Expr::Neg(Box::new(other)),
        },
        Expr::Call(f, arg) => Expr::Call(f.clone(), Box::new(simplify_math(arg))),
        Expr::Bin(op, l, r) => {
            let sl = simplify_math(l);
            let sr = simplify_math(r);
            if let (Expr::Num(a), Expr::Num(b)) = (&sl, &sr) {
                let res = eval_math(
                    &Expr::Bin(*op, Box::new(Expr::Num(*a)), Box::new(Expr::Num(*b))),
                    0.0,
                );
                if res.is_finite() {
                    return Expr::Num(res);
                }
            }
            match op {
                '+' => match (&sl, &sr) {
                    (Expr::Num(v), _) if *v == 0.0 => sr,
                    (_, Expr::Num(v)) if *v == 0.0 => sl,
                    _ => Expr::Bin('+', Box::new(sl), Box::new(sr)),
                },
                '-' => match (&sl, &sr) {
                    (_, Expr::Num(v)) if *v == 0.0 => sl,
                    (Expr::Num(v), _) if *v == 0.0 => match sr {
                        Expr::Neg(x) => *x,
                        other => Expr::Neg(Box::new(other)),
                    },
                    _ => Expr::Bin('-', Box::new(sl), Box::new(sr)),
                },
                '*' => match (&sl, &sr) {
                    (Expr::Num(v), _) if *v == 0.0 && defined_for_real_x(&sr) => Expr::Num(0.0),
                    (_, Expr::Num(v)) if *v == 0.0 && defined_for_real_x(&sl) => Expr::Num(0.0),
                    (Expr::Num(v), _) if *v == 1.0 => sr,
                    (_, Expr::Num(v)) if *v == 1.0 => sl,
                    _ => Expr::Bin('*', Box::new(sl), Box::new(sr)),
                },
                '/' => match (&sl, &sr) {
                    (Expr::Num(v), Expr::Num(d)) if *v == 0.0 && *d != 0.0 && d.is_finite() => {
                        Expr::Num(0.0)
                    }
                    (_, Expr::Num(v)) if *v == 1.0 => sl,
                    _ => Expr::Bin('/', Box::new(sl), Box::new(sr)),
                },
                '^' => match (&sl, &sr) {
                    (_, Expr::Num(v)) if *v == 0.0 && defined_for_real_x(&sl) => Expr::Num(1.0),
                    (_, Expr::Num(v)) if *v == 1.0 => sl,
                    _ => Expr::Bin('^', Box::new(sl), Box::new(sr)),
                },
                _ => Expr::Bin(*op, Box::new(sl), Box::new(sr)),
            }
        }
    }
}

pub fn format_num(v: f64) -> String {
    if v == 0.0 {
        "0".into()
    } else {
        v.to_string()
    }
}

pub fn format_expr(e: &Expr) -> String {
    match e {
        Expr::Num(v) => format_num(*v),
        Expr::Var(name) => name.clone(),
        Expr::Neg(inner) => format!("-{}", wrap_bin(inner)),
        Expr::Call(f, arg) => format!("{f}({})", format_expr(arg)),
        Expr::Bin(op, l, r) => match op {
            '+' => format!("{} + {}", format_expr(l), wrap_add_sub(r)),
            '-' => format!("{} - {}", format_expr(l), wrap_add_sub(r)),
            '*' => {
                let rhs = if matches!(**r, Expr::Bin('*' | '/', _, _)) {
                    wrap_bin(r)
                } else {
                    wrap_add_sub(r)
                };
                format!("{}*{}", wrap_add_sub(l), rhs)
            }
            '/' => format!("{}/{}", wrap_add_sub(l), wrap_bin(r)),
            '^' => format!("{}^{}", wrap_bin(l), wrap_bin(r)),
            _ => format!("{}{op}{}", format_expr(l), format_expr(r)),
        },
    }
}

fn wrap_add_sub(e: &Expr) -> String {
    if matches!(e, Expr::Bin('+' | '-', _, _)) {
        format!("({})", format_expr(e))
    } else {
        format_expr(e)
    }
}

fn wrap_bin(e: &Expr) -> String {
    if matches!(e, Expr::Bin(_, _, _) | Expr::Neg(_)) || matches!(e, Expr::Num(n) if *n < 0.0) {
        format!("({})", format_expr(e))
    } else {
        format_expr(e)
    }
}

/// Returns NaN on invalid samples, non-finite bounds or more than 2^20 steps.
pub fn simpson_integral(expr: &Expr, a: f64, b: f64, n: usize) -> f64 {
    if n > 1 << 20 || !(b - a).is_finite() {
        return f64::NAN;
    }
    let steps = if n.is_multiple_of(2) { n.max(2) } else { n + 1 };
    let h = (b - a) / (steps as f64);
    let mut sum = eval_math(expr, a) + eval_math(expr, b);
    if !sum.is_finite() {
        return f64::NAN;
    }
    for i in 1..steps {
        let x = a + (i as f64) * h;
        let y = eval_math(expr, x);
        if !y.is_finite() {
            return f64::NAN;
        }
        sum += (if i % 2 == 0 { 2.0 } else { 4.0 }) * y;
    }
    sum * h / 3.0
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn nested_input_is_bounded_in_every_recursive_production() {
        for input in [
            "(".repeat(100),
            "-".repeat(80) + "x",
            "x^".repeat(80) + "x",
            "sin(".repeat(50) + "x" + &")".repeat(50),
        ] {
            assert!(parse_math(&input).is_err());
        }
        assert!(
            parse_math(&("(".repeat(MAX_PARSE_DEPTH) + "x" + &")".repeat(MAX_PARSE_DEPTH))).is_ok()
        );
        assert!(latex_to_geogebra_commands(&"$".repeat(8193)).is_err());
        assert!(latex_to_geogebra_commands(&r"\sqrt ".repeat(60)).is_err());
        assert!(latex_to_geogebra_commands(r"\frac{1}}").is_err());
    }

    #[test]
    fn decimal_coefficients_and_grouping_survive_conversion() {
        assert_eq!(
            latex_to_geogebra_commands(".5(x+1)2").unwrap(),
            ["f(x)=.5*(x+1)*2"]
        );
        for src in ["Y = 1e20 + (-1e20 + 1)", "f(x) = 1e200*(1e200/1e200)"] {
            let expr = parse_math(src).unwrap();
            let restored = parse_math(&format_expr(&expr)).unwrap();
            assert_eq!(eval_math(&expr, 0.), eval_math(&restored, 0.));
        }
    }

    #[test]
    fn simplification_keeps_singularities() {
        for (src, x) in [("0*(1/x)", 0.), ("sqrt(x)*0", -1.), ("ln(x)^0", 0.)] {
            let expr = simplify_math(&parse_math(src).unwrap());
            assert!(!eval_math(&expr, x).is_finite(), "{src}");
        }
        assert_eq!(calculate("x^0", 3, 0., 0.).unwrap(), "0");
        assert_eq!(calculate("0*x", 3, 0., 0.).unwrap(), "0");
    }

    #[test]
    fn simpson_rejects_invalid_bounds_steps_and_endpoints() {
        let e = parse_math("1/x").unwrap();
        assert!(simpson_integral(&e, 1., 2., usize::MAX).is_nan());
        assert!(simpson_integral(&e, 1., 2., usize::MAX - 1).is_nan());
        assert!(simpson_integral(&e, 0., 1., 3).is_nan());
        assert!(simpson_integral(&e, -f64::MAX, f64::MAX, 2).is_nan());
        assert_eq!(simpson_integral(&parse_math("x").unwrap(), 0., 1., 1), 0.5);
    }

    #[test]
    fn latex_to_ggb_basic() {
        let cmds = latex_to_geogebra_commands(r"y = \frac{1}{2}x^2 + \sqrt{x}").unwrap();
        assert_eq!(cmds.len(), 1);
        assert!(cmds[0].starts_with("y="));
        assert!(cmds[0].contains("sqrt(x)"));
    }

    #[test]
    fn polyline_hit_test_works() {
        assert!(!hit_test_polyline(&[0., 0.], 0., 0., -1.));
        assert!(hit_test_polyline(&[0., 0., 0.0001, 0.], 0.0001, 0., 0.));
        assert!(hit_test_polyline(&[0.0, 0.0, 100.0, 0.0], 50.0, 3.0, 5.0));
        assert!(!hit_test_polyline(&[0.0, 0.0, 100.0, 0.0], 50.0, 12.0, 5.0));
    }

    #[test]
    fn simplify_math_preserves_zero_over_zero_and_zero_over_var() {
        let zero_over_zero = Expr::Bin('/', Box::new(Expr::Num(0.0)), Box::new(Expr::Num(0.0)));
        assert!(matches!(
            simplify_math(&zero_over_zero),
            Expr::Bin('/', _, _)
        ));

        let zero_over_x = Expr::Bin(
            '/',
            Box::new(Expr::Num(0.0)),
            Box::new(Expr::Var("x".into())),
        );
        assert!(matches!(simplify_math(&zero_over_x), Expr::Bin('/', _, _)));

        let zero_over_five = Expr::Bin('/', Box::new(Expr::Num(0.0)), Box::new(Expr::Num(5.0)));
        assert!(matches!(simplify_math(&zero_over_five), Expr::Num(v) if v == 0.0));
    }
}
