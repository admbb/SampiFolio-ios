"""Run with desktop SymPy, NumPy, Matplotlib and antlr4 4.11.1."""
import json
from pathlib import Path
import sys
import time
import unittest
import xml.etree.ElementTree as ET

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "ios-app/App/Resources/Bundled/python_app"))
import sf_runner


def execute(code, session="test"):
    return json.loads(sf_runner.run(code, session))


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
            self.assertTrue(ET.fromstring(svg).tag.endswith("svg"))
            self.assertIn("二次函数", svg)
            self.assertIn("fill: none", svg)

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
        start = time.monotonic()
        self.assertIn("TimeoutError", execute("while True: pass")["stderr"])
        self.assertTrue(5 <= time.monotonic() - start < 6)
        self.assertEqual(execute("2+3")["latex"], "5")


if __name__ == "__main__":
    unittest.main()
