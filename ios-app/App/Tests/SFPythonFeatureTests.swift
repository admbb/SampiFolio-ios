import XCTest
import SFPythonFeature
import SFModel

final class SFPythonFeatureTests: XCTestCase {
    private lazy var executor = SFOfflinePythonExecutor()

    private func runCode(_ code: String) async throws -> SFPythonResult {
        let done = expectation(description: "Python callback")
        var output: SFPythonResult?
        executor.execute(code) { result in
            XCTAssertTrue(Thread.isMainThread)
            output = result
            done.fulfill()
        }
        await fulfillment(of: [done], timeout: 30)
        return try XCTUnwrap(output)
    }

    func testSolve() async throws {
        let result = try await runCode("sp.solve(x**2 - 5*x + 6, x)")
        XCTAssertEqual(result.stderr, "")
        XCTAssertTrue(result.latex.contains("2") && result.latex.contains("3"))
    }

    func testOCR() async throws {
        let ocr = try await runCode("from sympy.parsing.latex import parse_latex\nsp.simplify(parse_latex('x+x'))")
        XCTAssertEqual(ocr.stderr, "")
        XCTAssertEqual(ocr.latex, "2 x")
    }

    func testChinesePlot() async throws {
        let result = try await runCode("plt.plot([-2, 0, 2], [4, 0, 4])\nplt.title('二次函数')")
        XCTAssertEqual(result.stderr, "")
        let svg = try XCTUnwrap(result.svgs.first)
        XCTAssertTrue(svg.contains("<svg") && svg.contains("二次函数") && svg.contains("</svg>"))
        XCTAssertFalse(svg.contains("�"))
        XCTAssertTrue(svg.contains("font-family"))
        XCTAssertFalse(svg.contains("−"))
    }

    func testBoundedClassroomCode() async throws {
        let result = try await runCode("a,b=0,1\nfor i in range(10):\n a,b=b,a+b\nprint(a, [i if i>0 else -i for i in range(-1,2)])")
        XCTAssertEqual(result.stderr, "")
        XCTAssertEqual(result.stdout, "55 [1, 0, 1]\n")
        let denied = try await runCode("for i in range(10**8): pass")
        XCTAssertTrue(denied.stderr.contains("2000"))
    }

    func testRestrictedModules() async throws {
        for module in ["ctypes", "socket", "subprocess", "urllib", "http", "pip"] {
            let result = try await runCode("import " + module)
            XCTAssertTrue(result.stderr.contains("禁用"), module)
        }
    }

    func testTimeoutAndRecovery() async throws {
        _ = try await runCode("1")
        let start = ProcessInfo.processInfo.systemUptime
        let heartbeat = expectation(description: "main queue remains responsive")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - start, 4)
            heartbeat.fulfill()
        }
        let result = try await runCode("while True: pass")
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        XCTAssertTrue(result.stderr.contains("TimeoutError"))
        XCTAssertGreaterThanOrEqual(elapsed, 4.8)
        XCTAssertLessThan(elapsed, 12.0)
        await fulfillment(of: [heartbeat], timeout: 1)
        let recovery = try await runCode("1+2")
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
