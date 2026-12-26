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
    for node in nodes:
        if not isinstance(node, _ALLOWED):
            raise PermissionError("课堂模式禁用 " + type(node).__name__)
        if isinstance(node, ast.Name):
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
                    and node.func.id in ("print", "parse_latex", "plot_expr", "abs", "round", "sum", "len")):
                raise PermissionError("只允许数学函数、绘图与打印")
            if any(k.arg not in ("color", "label", "linewidth", "alpha", "marker", "positive", "real", "integer")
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


class _Limits(ast.NodeTransformer):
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


def run(source, session="default", reset=False):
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
            plt.rcParams.update({"svg.fonttype": "none", "text.usetex": False, "figure.figsize": (6, 4)})
            env["plt"] = SimpleNamespace(**{k: getattr(plt, k) for k in _PLOT})
        env.update(_sessions.get(session, {}))
        tree = _Limits().visit(tree)
        if tree.body and isinstance(tree.body[-1], ast.Expr):
            tree.body[-1] = ast.Assign([ast.Name("_answer", ast.Store())], tree.body[-1].value)
        code = compile(ast.fix_missing_locations(tree), "<classroom>", "exec")
        deadline = time.monotonic() + 5

        def check_time():
            if time.monotonic() >= deadline:
                raise TimeoutError("演算超过 5 秒")

        def trace(frame, event, arg):
            check_time()
            return trace if frame.f_code.co_filename == "<classroom>" else None

        env["_check_time"] = check_time
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err), warnings.catch_warnings():
            warnings.filterwarnings("ignore", message="Glyph .* missing from font.*")
            warnings.filterwarnings("ignore", message="Glyph .* missing from current font.*")
            sys.settrace(trace)
            exec(code, env)
            if plt and plt.get_fignums():
                buf = io.StringIO()
                plt.savefig(buf, format="svg", transparent=True)
                svg = buf.getvalue()
                if len(svg) > 1500000:
                    raise ValueError("图形过大，请减少采样点")
                result["svgs"] = [svg]
            answer = env.get("_answer")
            if answer is not None and not result["svgs"]:
                result["latex"] = sp.latex(answer)
                if len(result["latex"]) > 16384:
                    raise ValueError("公式过长，请简化输出")
            values = {k: v for k, v in env.items() if not k.startswith("_")
                      and k not in (*_MODULES, "print", "parse_latex", "plot_expr", "sum", "len", "round", "abs")}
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
