import XCTest
import UIKit
import WebKit
import SFCalculatorFeature

final class SFCalculatorRegressionTests: XCTestCase {
    private typealias Matrix = SFExactMatrixEngine
    private typealias Eval = ScientificExpressionEvaluator

    func testPrecedenceAndImplicitProducts() throws {
        XCTAssertEqual(try Eval.evaluate("-2^2+2^-2", isDegrees: false, ans: 0), -3.75)
        XCTAssertEqual(try Eval.evaluate("2^3^2", isDegrees: false, ans: 0), 512)
        XCTAssertEqual(try Eval.evaluate("2πsin(30)", isDegrees: true, ans: 0), .pi, accuracy: 1e-12)
        XCTAssertEqual(try Eval.evaluate("2(3+4)(5) + 50%", isDegrees: false, ans: 0), 70.5)
    }

    func testVariableBindingAndSmallResults() throws {
        XCTAssertEqual(try Eval.evaluate("2X^2+exp(x)", isDegrees: false, ans: 0, xValue: -2),
                       8 + exp(-2.0), accuracy: 1e-12)
        XCTAssertEqual(try Eval.evaluate("1/x", isDegrees: false, ans: 0, xValue: 1e-15),
                       1e15, accuracy: 1)
        XCTAssertEqual(Double(Eval.formatNumber(1e-15)), 1e-15)
        XCTAssertEqual(Eval.formatNumber(-0.0), "0")
        XCTAssertThrowsError(try Eval.evaluate("x", isDegrees: false, ans: 0))
    }

    func testInvalidInputsAndMaskedOverflow() {
        for input in ["", "1..2", "1/0", "(-1)!", "171!", "tan(90)", "sqrt(-1)", "ln(0)",
                      "1/1e999", "1/exp(1000)", "(1e308*10)^0", "(1e308+1e308)^0",
                      "Ans^0", String(repeating: "-", count: 150) + "1", String(repeating: "1", count: 16385)] {
            XCTAssertThrowsError(try Eval.evaluate(input, isDegrees: true, ans: .infinity), input)
        }
    }

    func testNumericTokenBoundariesAndQuadrants() throws {
        for input in ["1 2", "1e2.3", "1 / cos(90)", "tan(-270)", "1 / sin(180)"] {
            XCTAssertThrowsError(try Eval.evaluate(input, isDegrees: true, ans: 0), input)
        }
        XCTAssertEqual(try Eval.evaluate("2 \t sin (30)", isDegrees: true, ans: 0), 1, accuracy: 1e-12)
        XCTAssertEqual(try Eval.evaluate("sin(3600000000180)", isDegrees: true, ans: 0), 0)
        XCTAssertThrowsError(try Eval.evaluate("tan(pi/2)", isDegrees: false, ans: 0))
        XCTAssertTrue(try Eval.evaluate("tan(89.99999999999)", isDegrees: true, ans: 0).isFinite)
    }

    func testNestedRadicalsAndPercentInLatex() {
        XCTAssertEqual(Eval.toDisplayLatex("√(√((16)))+50%", result: "2.5"),
                       "\\sqrt{\\sqrt{(16)}}+50\\% = 2.5")
    }

    func testRationalParsingAndCommonDenominator() {
        XCTAssertEqual(SFRational.parse("-0.0000125"), SFRational(-1, 80_000))
        XCTAssertEqual(SFRational.parse("1.25E-5"), SFRational(1, 80_000))
        XCTAssertEqual(SFRational.parse("3 / -9"), SFRational(-1, 3))
        for input in ["", "0/0", "1/2/3", "1e-40", "NaN", "1.2.3", ".", "1e"] {
            XCTAssertNil(SFRational.parse(input), input)
        }
        let small = SFRational(1, 4_000_000_000)
        XCTAssertEqual(small + small, SFRational(1, 2_000_000_000))
        XCTAssertEqual((SFRational(Int64.max) + .one).den, 0)
    }

    func testSingularMatrixHasAdjugateButNoInverse() {
        let a = [[SFRational(1), SFRational(2)], [SFRational(2), SFRational(4)]]
        XCTAssertEqual(Matrix.rrefAndRank(a).rank, 1)
        XCTAssertNil(Matrix.inverse(a))
        XCTAssertEqual(Matrix.adjugate(a), [[SFRational(4), SFRational(-2)], [SFRational(-2), SFRational(1)]])
        XCTAssertNil(Matrix.inverse([[.zero, .zero], [.zero, .zero]]))
    }

    func testPivotSwapAndExactInverse() throws {
        let a: Matrix.Matrix = [[.zero, SFRational(2)], [.one, SFRational(3)]]
        XCTAssertEqual(Matrix.determinant(a), SFRational(-2))
        let inverse = try XCTUnwrap(Matrix.inverse(a))
        XCTAssertEqual(Matrix.multiply(a, inverse), [[.one, .zero], [.zero, .one]])
        XCTAssertNil(Matrix.power([[SFRational(Int64.max)]], exp: 2))
    }

    func testMalformedMatrixShapesAreRejected() {
        let ragged: Matrix.Matrix = [[.one, .one], [.one]]
        XCTAssertTrue(Matrix.transpose(ragged).isEmpty)
        XCTAssertTrue(Matrix.multiply([[.one]], []).isEmpty)
        XCTAssertTrue(Matrix.multiply([[.one]], [[.one], [.one]]).isEmpty)
        XCTAssertTrue(Matrix.add([[.one]], [[.one, .one]]).isEmpty)
        XCTAssertTrue(Matrix.subtract(ragged, ragged).isEmpty)
        XCTAssertTrue(Matrix.rrefAndRank(ragged).rref.isEmpty)
        XCTAssertEqual(Matrix.determinant(ragged).den, 0)
        XCTAssertNil(Matrix.inverse([]))
        XCTAssertNil(Matrix.adjugate(ragged))
        XCTAssertNil(Matrix.power([[.one, .one]], exp: 0))
    }

    func testSpecialOperationsRejectPartialData() {
        for input in ["1,bad,3", "1,,3", "1,2,", "1,1/0,3"] {
            XCTAssertTrue(SFHighSchoolCalcEngine.run(op: "统计", input: input).result.contains("请输入"))
        }
        XCTAssertNil(SFHighSchoolCalcEngine.run(op: "回归", input: "1,2;2,3;4,bad,5").plottableExpression)
        XCTAssertEqual(SFHighSchoolCalcEngine.run(op: "∑", input: "x^2,-2,2").result, "10")
        XCTAssertEqual(SFHighSchoolCalcEngine.run(op: "∏", input: "x,1,6").result, "720")
    }

    func testScaledArithmeticAndCompensatedSum() {
        for z in ["1e300,1e300", "1e-300,1e-300"] {
            XCTAssertEqual(SFHighSchoolCalcEngine.run(op: "复数÷", input: z + ";" + z).result, "1+0i")
        }
        let stats = SFHighSchoolCalcEngine.run(op: "统计", input: "1e308,1e308")
        XCTAssertEqual(stats.result, "均值 = 1e+308 · 中位数 = 1e+308")
        XCTAssertTrue(stats.detail.contains("标准差 s = 0"))
        XCTAssertEqual(SFHighSchoolCalcEngine.run(op: "∑", input: "1e16*x+1,-1,1").result, "1")
    }

    func testProbabilityTailsAndLargeVectors() {
        XCTAssertTrue(SFHighSchoolCalcEngine.run(op: "Φ(z)", input: "-10").result.contains("7.61985"))
        XCTAssertTrue(SFHighSchoolCalcEngine.run(op: "Φ(z)", input: "10").detail.contains("7.61985"))
        XCTAssertEqual(SFHighSchoolCalcEngine.run(op: "二项概率", input: "10,1,10").result, "P(X=10) = 1")
        XCTAssertEqual(SFHighSchoolCalcEngine.run(op: "二项概率", input: "10,0,1").result, "P(X=1) = 0")
        XCTAssertEqual(SFHighSchoolCalcEngine.run(op: "夹角余弦", input: "1e300,0;0,1e300").result, "cosθ = 0")
    }
}

@MainActor
final class SFCalculatorPanelRegressionTests: XCTestCase {
    func testSwitchingPanelsReclaimsFooterHeight() throws {
        // Both bottom constraints depend on the keyboard guide of a window-hosted view.
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 768, height: 1024))
        let host = UIViewController()
        window.rootViewController = host
        let calculator = ScientificCalculatorView(frame: .zero)
        calculator.translatesAutoresizingMaskIntoConstraints = false
        host.view.addSubview(calculator)
        NSLayoutConstraint.activate([
            calculator.centerXAnchor.constraint(equalTo: host.view.centerXAnchor),
            calculator.centerYAnchor.constraint(equalTo: host.view.centerYAnchor),
            calculator.widthAnchor.constraint(equalToConstant: 360),
            calculator.heightAnchor.constraint(equalToConstant: 520)
        ])
        window.isHidden = false
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        window.layoutIfNeeded()
        XCTAssertEqual(calculator.bounds.height, 520, accuracy: 1)
        let tabs = try XCTUnwrap(calculator.subviews.compactMap { $0 as? UISegmentedControl }.first)
        let content = try XCTUnwrap(calculator.subviews.compactMap { $0 as? UIStackView }.first)
        let initialHeight = content.bounds.height
        XCTAssertGreaterThan(initialHeight, 0)
        tabs.selectedSegmentIndex = 1
        tabs.sendActions(for: .valueChanged)
        window.layoutIfNeeded()
        XCTAssertGreaterThan(content.bounds.height, initialHeight)
        XCTAssertEqual(content.frame.maxY, calculator.keyboardLayoutGuide.layoutFrame.minY, accuracy: 1)
        tabs.selectedSegmentIndex = 0
        tabs.sendActions(for: .valueChanged)
        window.layoutIfNeeded()
        XCTAssertEqual(content.bounds.height, initialHeight, accuracy: 1)
    }

    func testGraphSamplingClampsBeforeIntegerConversion() {
        XCTAssertEqual(GraphViewportView.sampleStepCount(plotWidthPoints: .greatestFiniteMagnitude, scale: 3), 640)
        XCTAssertEqual(GraphViewportView.sampleStepCount(plotWidthPoints: .nan, scale: 2), 160)
    }

    func testUnsupportedExpressionClearsPriorResult() {
        let panel = CalculatorPanelViewController()
        panel.loadViewIfNeeded()
        panel.inputFieldForTesting.text = "x^2"
        panel.triggerPlotOpForTesting()
        XCTAssertNotNil(panel.lastResultLatexForTesting)
        panel.inputFieldForTesting.text = "x=1"
        panel.runCalc(op: 3)
        XCTAssertNil(panel.lastResultLatexForTesting)
        XCTAssertEqual(panel.resultWebViewForTesting.alpha, 0)
    }

    func testEditingInvalidatesGraphAndFormula() {
        let panel = CalculatorPanelViewController()
        panel.loadViewIfNeeded()
        panel.triggerPlotOpForTesting()
        XCTAssertFalse(panel.graphViewForTesting.expressions.isEmpty)
        panel.inputFieldForTesting.text = "sin("
        panel.inputFieldForTesting.sendActions(for: .editingChanged)
        XCTAssertTrue(panel.graphViewForTesting.expressions.isEmpty)
        XCTAssertNil(panel.lastResultLatexForTesting)
        panel.inputFieldForTesting.text = "x=1"
        panel.triggerPlotOpForTesting()
        XCTAssertTrue(panel.graphViewForTesting.expressions.isEmpty)
    }

    func testInvalidatedRendererCompletesQueuedAndNewRequestsOnce() {
        let renderer = SFFormulaThumbnailRenderer()
        let key = SFFormulaRenderKey(latex: "x", fontSize: 20, isDark: false, maxWidth: 240, displayMode: true)
        var calls = 0
        renderer.render(key: key) { image in XCTAssertNil(image); calls += 1 }
        renderer.storeCachedImageForTesting(UIImage(), for: key)
        renderer.invalidate()
        renderer.invalidate()
        XCTAssertNil(renderer.cachedImage(for: key))
        renderer.render(key: key) { image in XCTAssertNil(image); calls += 1 }
        XCTAssertEqual(calls, 2)
    }
}
