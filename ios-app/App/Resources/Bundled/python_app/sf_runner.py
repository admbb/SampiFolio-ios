"""Offline classroom Python. Only explicit math capabilities enter user code."""
import ast
import contextlib
import io
import json
import os
import re
import sys
import time
import warnings
from types import SimpleNamespace

os.environ["MPLBACKEND"] = "svg"
os.environ["OPENBLAS_NUM_THREADS"] = "1"
os.environ["OMP_NUM_THREADS"] = "1"

_MATH = "solve Eq simplify factor expand cancel diff integrate limit series summation N Rational Integer sqrt sin cos tan asin acos atan exp log pi E oo Abs Matrix det symbols Symbol".split()
_PLOT = "plot bar scatter title xlabel ylabel grid legend xlim ylim axhline axvline".split()
_NUMERIC = "linspace sin cos tan exp log sqrt pi mean std array".split()
_MODULES = {"sp": _MATH, "np": _NUMERIC, "plt": _PLOT}
_ALLOWED = (ast.Module, ast.Assign, ast.Name, ast.Load, ast.Store, ast.Expr, ast.Constant,
            ast.Tuple, ast.List, ast.Call, ast.Attribute, ast.keyword, ast.BinOp, ast.UnaryOp,
            ast.UAdd, ast.USub, ast.Add, ast.Sub, ast.Mult, ast.Div, ast.Pow, ast.Mod,
            ast.IfExp, ast.BoolOp, ast.And, ast.Or, ast.Not, ast.For, ast.ListComp, ast.comprehension,
            ast.While, ast.Pass, ast.Compare, ast.Lt, ast.Gt, ast.LtE, ast.GtE, ast.Eq, ast.NotEq)
_sessions = {}


def _check(source):
    if len(source.encode()) > 16384:
        raise ValueError("代码过长")
    tree = ast.parse(source, "<classroom>")
    modules = set()
    statements = []
    for stmt in tree.body:
        if isinstance(stmt, ast.Import):
            for alias in stmt.names:
                name = {"sympy": "sp", "numpy": "np", "matplotlib.pyplot": "plt"}.get(alias.name)
                if not name or alias.asname != name:
                    raise ImportError("禁用模块或别名：" + alias.name)
                modules.add(name)
        elif isinstance(stmt, ast.ImportFrom):
            if (stmt.level or stmt.module != "sympy.parsing.latex" or len(stmt.names) != 1
                    or stmt.names[0].name != "parse_latex" or stmt.names[0].asname):
                raise ImportError("禁用导入")
        else:
            statements.append(stmt)
    tree.body = statements
    nodes = list(ast.walk(tree))
    if len(nodes) > 1200:
        raise ValueError("表达式过长")
    ranges = set()

    def validate_loops(node, depth=0):
        if isinstance(node, ast.For):
            if node.orelse:
                raise PermissionError("课堂模式不支持 for ... else")
            depth += 1
        if isinstance(node, ast.ListComp):
            depth += len(node.generators)
        if depth > 2:
            raise ValueError("循环和列表推导最多嵌套两层")
        if isinstance(node, (ast.For, ast.comprehension)):
            it = node.iter
            if (not isinstance(node.target, ast.Name) or getattr(node, "is_async", False)
                    or not isinstance(it, ast.Call) or not isinstance(it.func, ast.Name)
                    or it.func.id != "range" or it.keywords):
                raise PermissionError("循环仅允许单个变量遍历 range")
            ranges.add(it.func)
        for child in ast.iter_child_nodes(node):
            validate_loops(child, depth)

    validate_loops(tree)
    for node in nodes:
        if not isinstance(node, _ALLOWED):
            raise PermissionError("课堂模式禁用 " + type(node).__name__)
        if isinstance(node, ast.Name):
            if node.id == "range" and node not in ranges:
                raise PermissionError("range 只能用于 for 或列表推导")
            if node.id.startswith("_") or (isinstance(node.ctx, ast.Store) and node.id in (*_MODULES, "print", "parse_latex", "plot_expr")):
                raise PermissionError("禁用名称 " + node.id)
            if node.id == "plot_expr":
                modules.add("plt")
            if node.id in _MODULES:
                modules.add(node.id)
        if isinstance(node, ast.Attribute):
            if not isinstance(node.value, ast.Name) or node.attr not in _MODULES.get(node.value.id, ()):
                raise PermissionError("禁用属性 " + node.attr)
        if isinstance(node, ast.Call):
            if not isinstance(node.func, ast.Attribute) and not (isinstance(node.func, ast.Name)
                    and node.func.id in ("range", "print", "parse_latex", "plot_expr", "abs", "round", "sum", "len")):
                raise PermissionError("只允许数学函数、绘图与打印")
            if any(k.arg not in ("color", "label", "width", "linewidth", "alpha", "marker", "positive", "real", "integer")
                   for k in node.keywords):
                raise PermissionError("不支持该命名参数")
        if isinstance(node, ast.While) and (node.orelse or not all(isinstance(t, ast.Pass) for t in node.body)):
            raise PermissionError("课堂模式不允许循环修改变量或反复绘图")
        if isinstance(node, ast.Assign) and any(not isinstance(t, ast.Name) and not (
                isinstance(t, ast.Tuple) and all(isinstance(v, ast.Name) for v in t.elts)) for t in node.targets):
            raise PermissionError("只能为变量赋值")
        if isinstance(node, ast.Constant):
            if not isinstance(node.value, (int, float, complex, str, bool)) or len(str(node.value)) > 1024:
                raise ValueError("常量超限")
    return tree, modules


def _number(value):
    if isinstance(value, (str, bytes)):
        raise TypeError("数学参数请使用数值或符号变量")
    if isinstance(value, (list, tuple)):
        for item in value:
            _number(item)
    return value


def _symbols(fn):
    def call(name, **kwargs):
        if not isinstance(name, str) or not re.fullmatch(r"[\w ,]{1,96}", name):
            raise ValueError("请使用简短的符号名称")
        if not all(isinstance(v, bool) for v in kwargs.values()):
            raise ValueError("符号假设必须为布尔值")
        return fn(name, **kwargs)
    return call


def _math(fn):
    def call(*args, **kwargs):
        for arg in args:
            _number(arg)
        if kwargs:
            raise PermissionError("数学函数只接受位置参数")
        if fn.__name__ == "Matrix" and len(args) != 1:
            raise ValueError("请以二维列表构造矩阵")
        return fn(*args)
    return call


def _samples(start, stop, count=50):
    import numpy as np
    if not isinstance(count, int) or not 1 <= count <= 10000:
        raise ValueError("采样点数应在 1–10000")
    if not isinstance(start, (int, float)) or not isinstance(stop, (int, float)):
        raise ValueError("采样区间必须为数值")
    return np.linspace(start, stop, count)


def _numpy(fn):
    def call(value):
        import numpy as np
        result = fn(_number(value))
        if isinstance(result, np.ndarray) and (result.ndim > 1 or result.size > 10000):
            raise ValueError("只允许一维采样数据")
        return result
    return call


def _plot_expr(expr, variable):
    import matplotlib.pyplot as plt
    import sympy as sp
    if not isinstance(expr, sp.Expr) or not isinstance(variable, sp.Symbol):
        raise ValueError("绘图需要一个含 x 的表达式")
    if expr.free_symbols - {variable}:
        raise ValueError("请先给其他变量赋值")
    points = [i / 20 for i in range(-100, 101)]
    values = []
    for point in points:
        try:
            values.append(float(expr.evalf(subs={variable: point})))
        except (TypeError, ValueError, ZeroDivisionError):
            values.append(float("nan"))
    plt.plot(points, values)
    plt.grid(True)


def _parse(text):
    from sympy.parsing.latex import parse_latex
    if not isinstance(text, str) or len(text) > 512:
        raise ValueError("LaTeX 过长")
    return parse_latex(text)


class _Output(io.StringIO):
    def write(self, text):
        if self.tell() + len(text) > 32768:
            raise ValueError("输出超过 32 KB")
        return super().write(text)


def _bounded(op, a, b):
    if isinstance(a, (str, list, tuple)) or isinstance(b, (str, list, tuple)):
        raise ValueError("不支持序列乘法或幂运算")
    if getattr(a, "is_Integer", False):
        a = int(a)
    if getattr(b, "is_Integer", False):
        b = int(b)
    if op == "pow":
        if isinstance(b, (int, float)) and abs(b) > 4096:
            raise ValueError("指数过大")
        if isinstance(a, int) and isinstance(b, int) and a.bit_length() * b > 14000:
            raise ValueError("整数过大")
        return a ** b
    if isinstance(a, int) and isinstance(b, int) and a.bit_length() + b.bit_length() > 14000:
        raise ValueError("整数过大")
    return a * b


def _range(*args):
    if not 1 <= len(args) <= 3 or any(type(v) is not int for v in args):
        raise ValueError("range 只接受一到三个整数")
    if len(args) == 3 and args[2] == 0:
        raise ValueError("range 步长不能为零")
    values = range(*args)
    if len(values[:2001]) > 2000:
        raise ValueError("单次 range 最多 2000 步")
    return values


class _Limits(ast.NodeTransformer):
    def visit_For(self, node):
        self.generic_visit(node)
        node.body.insert(0, ast.Expr(ast.Call(ast.Name("_check_time", ast.Load()), [], [])))
        return node

    def visit_ListComp(self, node):
        self.generic_visit(node)
        node.elt = ast.Call(ast.Name("_element", ast.Load()), [node.elt], [])
        return node

    def visit_BinOp(self, node):
        self.generic_visit(node)
        if isinstance(node.op, (ast.Mult, ast.Pow)):
            op = "pow" if isinstance(node.op, ast.Pow) else "mul"
            return ast.copy_location(ast.Call(ast.Name("_bounded", ast.Load()),
                                              [ast.Constant(op), node.left, node.right], []), node)
        if isinstance(node.op, ast.Mod):
            raise PermissionError("不支持字符串格式化")
        if isinstance(node.op, ast.Add):
            return ast.copy_location(ast.Call(ast.Name("_add", ast.Load()),
                                              [node.left, node.right], []), node)
        return node

    def visit_While(self, node):
        self.generic_visit(node)
        node.body.insert(0, ast.Expr(ast.Call(ast.Name("_check_time", ast.Load()), [], [])))
        return node


def _add(a, b):
    _number(a)
    _number(b)
    if isinstance(a, (list, tuple)) or isinstance(b, (list, tuple)):
        raise ValueError("不支持序列拼接")
    return a + b


def run(source, session="default", reset=False, timeout_seconds=5.0):
    result = {"stdout": "", "stderr": "", "latex": "", "svgs": []}
    out, err = _Output(), _Output()
    plt = None
    previous = sys.gettrace()
    try:
        if reset:
            _sessions.pop(session, None)
            return json.dumps(result)
        tree, modules = _check(source)
        if os.environ.get("XCTestConfigurationFilePath"):
            import faulthandler
            faulthandler.dump_traceback_later(15)
        import sympy as sp
        env = {"__builtins__": {}, "print": print, "parse_latex": _parse, "plot_expr": _plot_expr, "sum": sum,
               "len": len, "round": round, "abs": abs, "_bounded": _bounded, "_add": _add}
        env["sp"] = SimpleNamespace(**{k: (getattr(sp, k) if k in ("pi", "E", "oo")
                                         else _symbols(getattr(sp, k)) if k in ("symbols", "Symbol")
                                         else _math(getattr(sp, k))) for k in _MATH})
        env.update(zip("xyzt", sp.symbols("x y z t")))
        if "np" in modules:
            import numpy as np
            env["np"] = SimpleNamespace(**{k: np.pi if k == "pi" else _numpy(getattr(np, k)) for k in _NUMERIC})
            env["np"].linspace = _samples
        if "plt" in modules:
            import matplotlib.pyplot as plt
            plt.rcParams.update({
                "svg.fonttype": "none", "text.usetex": False, "figure.figsize": (6, 4),
                "font.family": "sans-serif",
                "font.sans-serif": ["PingFang SC", "Hiragino Sans GB", "Heiti SC", "Arial Unicode MS", "DejaVu Sans"],
                "axes.unicode_minus": False,
            })
            plot_calls = bars = 0

            def plot_call(fn):
                def draw(*args, **kwargs):
                    nonlocal plot_calls, bars
                    plot_calls += 1
                    if plot_calls > 256:
                        raise ValueError("请合并绘图数据，绘图调用最多 256 次")
                    if fn == plt.bar:
                        bars += max((len(v) if hasattr(v, "__len__") else 1 for v in args), default=1)
                        if bars > 2000:
                            raise ValueError("柱状图最多绘制 2000 个矩形")
                    fn(*args, **kwargs)
                return draw

            env["plt"] = SimpleNamespace(**{k: plot_call(getattr(plt, k)) for k in _PLOT})
            env["plot_expr"] = plot_call(_plot_expr)
        env.update(_sessions.get(session, {}))
        tree = _Limits().visit(tree)
        if tree.body and isinstance(tree.body[-1], ast.Expr):
            tree.body[-1] = ast.Assign([ast.Name("_answer", ast.Store())], tree.body[-1].value)
        code = compile(ast.fix_missing_locations(tree), "<classroom>", "exec")
        deadline = time.monotonic() + float(timeout_seconds)

        def check_time():
            if time.monotonic() >= deadline:
                raise TimeoutError("演算超过 5 秒")

        def trace(frame, event, arg):
            check_time()
            return trace if frame.f_code.co_filename == "<classroom>" else None

        steps = elements = 0

        def classroom_range(*args):
            nonlocal steps
            values = _range(*args)
            steps += len(values)
            if steps > 10000:
                raise ValueError("本次演算循环累计超过 10000 步")
            for value in values:
                check_time()
                yield value

        def element(value):
            nonlocal elements
            elements += 1
            if elements > 2000:
                raise ValueError("列表推导累计最多生成 2000 项")
            if isinstance(value, SimpleNamespace) or callable(value) or getattr(value, "size", 0) > 1:
                raise ValueError("列表推导请使用标量或短列表")
            return value

        env.update(_check_time=check_time, _element=element, range=classroom_range)
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err), warnings.catch_warnings():
            warnings.filterwarnings("ignore", message="Glyph .* missing from font.*")
            warnings.filterwarnings("ignore", message="Glyph .* missing from current font.*")
            sys.settrace(trace)
            exec(code, env)
            if plt and plt.get_fignums():
                buf = io.StringIO()
                plt.savefig(buf, format="svg", transparent=True)
                # Matplotlib 3.6 serializes only the generic family in inline styles.
                # Resolve Chinese glyphs in WebKit using the device's system fonts.
                svg = buf.getvalue().replace("</defs>", (
                    '<style type="text/css">text{font-family:"PingFang SC","Hiragino Sans GB",'
                    '"Heiti SC","Arial Unicode MS","DejaVu Sans",sans-serif !important}</style></defs>'
                ), 1)
                if len(svg) > 1500000:
                    raise ValueError("图形过大，请减少采样点")
                result["svgs"] = [svg]
            answer = env.get("_answer")
            if answer is not None and not result["svgs"]:
                result["latex"] = sp.latex(answer)
                if len(result["latex"]) > 16384:
                    raise ValueError("公式过长，请简化输出")
            values = {k: v for k, v in env.items() if not k.startswith("_")
                      and k not in (*_MODULES, "range", "print", "parse_latex", "plot_expr", "sum", "len", "round", "abs")}
            if len(values) > 128:
                raise ValueError("变量过多，请重置环境")
            check_time()
            _sessions[session] = values
    except Exception as exc:
        sys.settrace(previous)
        result["svgs"] = []
        result["latex"] = ""
        result["stderr"] = type(exc).__name__ + ": " + str(exc)[:2000]
    finally:
        sys.settrace(previous)
        if os.environ.get("XCTestConfigurationFilePath") and "faulthandler" in locals():
            faulthandler.cancel_dump_traceback_later()
        if plt is not None:
            plt.close("all")
    result["stdout"] = out.getvalue()
    result["stderr"] += err.getvalue()
    return json.dumps(result, ensure_ascii=False)
