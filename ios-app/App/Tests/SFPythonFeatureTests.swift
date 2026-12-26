import XCTest
import SFPythonFeature
import SFModel

final class SFPythonFeatureTests: XCTestCase {
    private lazy var executor = SFOfflinePythonExecutor()

    private func runCode(_ code: String) async -> SFPythonResult {
        await withCheckedContinuation { continuation in
            executor.execute(code) { result in
                XCTAssertTrue(Thread.isMainThread)
                continuation.resume(returning: result)
            }
        }
    }

    func testSolveAndOCR() async {
        let result = await runCode("sp.solve(x**2 - 5*x + 6, x)")
        XCTAssertEqual(result.stderr, "")
        XCTAssertTrue(result.latex.contains("2") && result.latex.contains("3"))
        let ocr = await runCode("from sympy.parsing.latex import parse_latex\nsp.simplify(parse_latex('x+x'))")
        XCTAssertEqual(ocr.stderr, "")
        XCTAssertEqual(ocr.latex, "2 x")
    }

    func testChinesePlot() async throws {
        let result = await runCode("plt.plot([0, 1, 2], [0, 1, 4])\nplt.title('二次函数')")
        XCTAssertEqual(result.stderr, "")
        let svg = try XCTUnwrap(result.svgs.first)
        XCTAssertTrue(svg.contains("<svg") && svg.contains("二次函数") && svg.contains("</svg>"))
        XCTAssertFalse(svg.contains("�"))
    }

    func testRestrictedModules() async {
        for module in ["ctypes", "socket", "subprocess", "urllib", "http", "pip"] {
            let result = await runCode("import " + module)
            XCTAssertTrue(result.stderr.contains("禁用"), module)
        }
    }

    func testTimeoutAndRecovery() async {
        _ = await runCode("1")
        let start = ProcessInfo.processInfo.systemUptime
        let heartbeat = expectation(description: "main queue remains responsive")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - start, 4)
            heartbeat.fulfill()
        }
        let result = await runCode("while True: pass")
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        XCTAssertTrue(result.stderr.contains("TimeoutError"))
        XCTAssertGreaterThanOrEqual(elapsed, 5)
        XCTAssertLessThan(elapsed, 6)
        await fulfillment(of: [heartbeat], timeout: 1)
        let recovery = await runCode("1+2")
        XCTAssertEqual(recovery.latex, "3")
    }

    func testCardRoundTripAndLegacyDecoding() throws {
        let rect = CGRect(x: 10, y: 15, width: 240, height: 160)
        let formula = SFFormulaItem(worldRect: rect, latex: "x", pythonSource: "x")
        let image = SFImageCard(worldRect: rect, fileName: "Python.png", pythonSource: "plt.grid()", pythonSVG: "<svg/>")
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        XCTAssertEqual(try decoder.decode(SFFormulaItem.self, from: encoder.encode(formula)), formula)
        XCTAssertEqual(try decoder.decode(SFImageCard.self, from: encoder.encode(image)), image)
        let old = SFFormulaItem(worldRect: rect, latex: "1")
        XCTAssertNil(try decoder.decode(SFFormulaItem.self, from: encoder.encode(old)).pythonSource)
    }
}
