"""Run with desktop SymPy, NumPy, Matplotlib and antlr4 4.11.1."""
import json
from pathlib import Path
import sys
import time
import unittest
import xml.etree.ElementTree as ET
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "ios-app/App/Resources/Bundled/python_app"))
import sf_runner


def execute(code, session="test"):
    return json.loads(sf_runner.run(code, session))


class EmbeddedGuardTests(unittest.TestCase):
    """Run the bridge's exact Python prelude with a controllable monotonic clock."""

    def setUp(self):
        bridge = Path(__file__).resolve().parents[1] / "ios-app/Modules/SFPythonFeature/Sources/SFPythonRuntime.mm"
        prelude = bridge.read_text(encoding="utf-8").split('R"PY(', 1)[1].split(')PY"', 1)[0]
        self.cancel_after = None

        def clock():
            if self.cancel_after is not None:
                self.cancel_after -= 1
                if self.cancel_after <= 0:
                    raise InterruptedError("Execution cancelled")
            return time.monotonic()

        original = patch.dict(vars(sf_runner))
        original.start()
        self.addCleanup(original.stop)
        exec(prelude, {"checked_clock": clock})
        sf_runner.run("", "test", reset=True)

    def test_cancel_rolls_back_and_restores_trace(self):
        self.assertFalse(execute("a=17")["stderr"])
        previous = sys.gettrace()
        self.cancel_after = 100
        result = execute("a=18\nwhile True: pass")
        self.assertIn("InterruptedError", result["stderr"])
        self.assertIs(sys.gettrace(), previous)
        self.cancel_after = None
        self.assertEqual(execute("a")["latex"], "17")

    def test_byte_budget_preserves_complete_unicode(self):
        result = execute("for i in range(2000): print('数学课堂演算')")
        self.assertIn("已截断", result["stderr"])
        self.assertLessEqual(len(result["stdout"].encode()), 32768)
        self.assertGreater(len(result["stdout"].encode()), 32764)
        self.assertNotIn("\ufffd", result["stdout"])
        self.assertEqual(execute("print('你好')")["stdout"], "你好\n")

    def test_capabilities_cannot_escape_into_session(self):
        for code in ["f=sp.solve", "a=plt", "abs=print", "a=[np.sin]", "for sum in range(1): pass"]:
            self.assertIn("PermissionError", execute(code)["stderr"], code)
        self.assertEqual(execute("print(sum([abs(-1),len([0])]))")["stdout"], "2\n")
        self.assertEqual(execute("sp.sin(sp.pi)")["latex"], "0")

    def test_precision_and_session_recovery(self):
        self.assertIn("精度", execute("sp.N(sp.pi, 4097)")["stderr"])
        self.assertIn("3.14159", execute("sp.N(sp.pi, 10)")["latex"])


class RunnerTests(unittest.TestCase):
    def setUp(self):
        sf_runner.run("", "test", reset=True)

    def test_templates(self):
        for source, expected in [
            ("sp.solve(x**2 - 5*x + 6, x)", "2, 3"),
            ("sp.diff(x**2, x)", "2 x"),
            ("sp.integrate(x**2, (x, 0, 3))", "9"),
            ("from sympy.parsing.latex import parse_latex\nsp.simplify(parse_latex('x+x'))", "2 x"),
        ]:
            result = execute(source)
            self.assertFalse(result["stderr"])
            self.assertIn(expected, " ".join(result["latex"].replace("\\ ", " ").split()))

    def test_plot(self):
        for code in ["plot_expr(parse_latex('x+x'),x)", "u=np.linspace(-3, 3, 201)\nplt.plot(u,u**2)", "plt.bar(['甲','乙'], [1,2])"]:
            result = execute(code + "\nplt.title('二次函数')")
            self.assertFalse(result["stderr"])
            svg, = result["svgs"]
            root = ET.fromstring(svg)
            self.assertTrue(root.tag.endswith("svg"))
            self.assertTrue(any(el.tag.endswith("}path") or el.tag.endswith("}rect") for el in root.iter()))
            labels = [v.text for v in root.iter() if v.tag.endswith("}text") and v.text]
            self.assertIn("二次函数", labels)

    def test_negative_axis_and_chinese(self):
        result = execute("plt.plot([-2, 0, 2], [-1, 0, 1], label='斜率')\nplt.legend()\nplt.title('负半轴')")
        self.assertFalse(result["stderr"])
        svg, = result["svgs"]
        labels = [v.text for v in ET.fromstring(svg).iter() if v.tag.endswith("}text")]
        self.assertIn("负半轴", labels)
        self.assertIn("斜率", labels)
        self.assertIn("PingFang SC", svg)
        self.assertTrue(any(t and t.startswith("-") for t in labels))

    def test_classroom_math(self):
        for code, answer in [
            ("a,b=0,1\nfor i in range(10):\n a,b=b,a+b\nprint(a)", "55"),
            ("s=0\nfor i in range(1,5):\n s=s+i/16\nprint(s)", "0.625"),
            ("print([i if i>0 and not i==2 or i==0 else -i for i in range(-2,3)])", "[2, 1, 0, 1, -2]"),
            ("print([[i*j for j in range(2)] for i in range(2)])", "[[0, 0], [0, 1]]"),
            ("print(sum([i for i in range(2000)]))", "1999000"),
        ]:
            result = execute(code)
            self.assertFalse(result["stderr"])
            self.assertEqual(result["stdout"].strip(), answer)

    def test_loop_guards(self):
        for code in ["for i in range(10**8): pass", "[i for i in range(2.5)]",
                     "[i for i in range(3,0,0)]", "range(2)", "r=range",
                     "for i in range(2): pass\nelse: pass", "for i in [1,2]: pass",
                     "[i for i in range(2) for j in range(2) for k in range(2)]",
                     "for i in range(2):\n a=[[k for k in range(1)] for j in range(1)]",
                     "[i for i in range(50) for j in range(50)]",
                     "for i in range(100):\n for j in range(200): pass",
                     "[open('x') for i in range(2)]", "for sp in range(1): pass",
                     "[i.__class__ for i in range(2)]", "def f(): pass"]:
            self.assertRegex(execute(code)["stderr"], r"[\u4e00-\u9fff]", code)

    def test_policy(self):
        for name in "ctypes subprocess pip socket urllib http os sys".split():
            self.assertIn("禁用", execute("import " + name)["stderr"])
        for source in ["open('a')", "sp.__dict__", "sp.Symbol('x:9999999')", "np.linspace(0,1,20000000)",
                       "sp.solve('x')", "x,sp.pi=1,2", "while True: plt.plot([1])", "2**9999999"]:
            self.assertTrue(execute(source)["stderr"], source)

    def test_session(self):
        self.assertEqual(execute("a=12\nprint(a)")["stdout"], "12\n")
        self.assertEqual(execute("a+1")["latex"], "13")
        self.assertIn("NameError", execute("a", "other")["stderr"])
        sf_runner.run("", "test", reset=True)
        self.assertIn("NameError", execute("a")["stderr"])

    def test_timeout(self):
        execute("1")
        # Fast deterministic timeout check with injected budget
        fast_res = json.loads(sf_runner.run("while True: pass", "test", timeout_seconds=0.25))
        self.assertIn("TimeoutError", fast_res["stderr"])
        self.assertEqual(execute("2+3")["latex"], "5")

        # Full default 5-second timeout integration & recovery check with generous CI slack
        start = time.monotonic()
        self.assertIn("TimeoutError", execute("while True: pass")["stderr"])
        elapsed = time.monotonic() - start
        self.assertGreaterEqual(elapsed, 4.8)
        self.assertLess(elapsed, 12.0)
        self.assertEqual(execute("2+3")["latex"], "5")


if __name__ == "__main__":
    unittest.main()
