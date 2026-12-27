import XCTest
import UIKit
import SFModel
@testable import SFMetalRenderer
@testable import SampiFolioApp

@MainActor
final class CanvasMenuAndFormulaLODTests: XCTestCase {
    private let rect = CGRect(x: 10, y: 20, width: 180, height: 70)

    // KaTeXRenderTask chooses the foreground key window. Give its WKWebView a live
    // scene for all levels and restore the app's previous key window after the test.
    private func withRenderHost(_ body: () async throws -> Void) async throws {
        func activeScene() -> UIWindowScene? {
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                .first { $0.activationState == .foregroundActive && $0.session.role == .windowApplication }
        }
        for _ in 0..<100 {
            if activeScene() != nil { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let scene = try XCTUnwrap(activeScene(), "No active scene for KaTeX")
        let previous = scene.windows.first(where: { $0.isKeyWindow })
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIViewController()
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKey()
        }
        window.layoutIfNeeded()
        try await body()
    }

    private func render(_ latex: String, bucket: Int) async throws -> KaTeXRenderTask.Output {
        let item = SFFormulaItem(worldRect: rect, latex: latex)
        // A task has its own 8s deadline and returns nil on process loss or timeout.
        // Retry one fresh WebKit process only on nil, never on invalid output.
        var output: KaTeXRenderTask.Output?
        for attempt in 1...2 {
            let done = expectation(description: "KaTeX \(latex) @\(bucket), attempt \(attempt)")
            let task = KaTeXRenderTask(item: item, bucket: bucket) {
                output = $0
                done.fulfill()
            }
            task.start()
            await fulfillment(of: [done], timeout: 15)
            task.cancel()
            if let output { return output }
            await Task.yield()
        }
        return try XCTUnwrap(output, "WebKit returned nil twice for \(latex) @\(bucket)")
    }

    private func checkInkBounds(_ image: CGImage) throws {
        let w = image.width, h = image.height
        XCTAssertLessThanOrEqual(max(w, h), 4096)
        XCTAssertLessThanOrEqual(w * h, 4_194_304)
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        try rgba.withUnsafeMutableBytes { bytes in
            let context = try XCTUnwrap(CGContext(data: bytes.baseAddress, width: w, height: h,
                bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        func alpha(_ index: Int) -> UInt8 { rgba[index * 4 + 3] }
        XCTAssertTrue((0..<(w * h)).contains { alpha($0) > 128 }, "Empty formula")
        XCTAssertFalse((0..<w).contains { alpha($0) > 16 || alpha((h - 1) * w + $0) > 16 })
        XCTAssertFalse((0..<h).contains { alpha($0 * w) > 16 || alpha($0 * w + w - 1) > 16 })
    }

    func testNaturalBoundsAndSnapshotDensity() async throws {
        try await withRenderHost {
            for latex in [#"\int_0^{\pi} \sin^2 x\,dx"#, "x^2", #"\frac{x^2+1}{2}"#] {
                let low = try await render(latex, bucket: 2)
                let high = try await render(latex, bucket: 5)
                for output in [low, high] {
                    XCTAssertEqual(output.pageZoom, 1)
                    XCTAssertNil(output.parseError)
                    try checkInkBounds(output.image)
                }
                let a = low.naturalSize.width / low.naturalSize.height
                let b = high.naturalSize.width / high.naturalSize.height
                XCTAssertLessThan(abs(a / b - 1), 0.02)
                let expected = 5 / max(2, UIScreen.main.scale)
                XCTAssertEqual(CGFloat(high.image.width) / CGFloat(low.image.width), expected, accuracy: 0.08)
                XCTAssertEqual(CGFloat(high.image.height) / CGFloat(low.image.height), expected, accuracy: 0.08)
            }
        }
    }

    func testAllLevelsPreserveCardScale() async throws {
        try await withRenderHost {
            for latex in ["x^2", "a_{n+1}^{2}", "e^{-x^2/2}", #"\frac{x^2 + 1}{2x - 1}"#,
                          #"\sqrt{x^2 + y^2}"#, #"\sqrt[3]{a^2}"#, #"\int_0^{\pi} \sin^2 x\,dx"#, #"\sum_{k=1}^{n} k^2"#] {
                var baseline: CGSize?
                for level in 2...6 {
                    let output = try await render(latex, bucket: level)
                    XCTAssertNil(output.parseError)
                    XCTAssertEqual(output.pageZoom, 1)
                    if let base = baseline {
                        XCTAssertEqual(output.naturalSize.width / base.width, 1, accuracy: 0.02, latex)
                        XCTAssertEqual(output.naturalSize.height / base.height, 1, accuracy: 0.02, latex)
                    } else {
                        baseline = output.naturalSize
                    }
                    try checkInkBounds(output.image)
                    let aspect = CGFloat(output.image.width) / CGFloat(output.image.height)
                    let natural = output.naturalSize.width / output.naturalSize.height
                    XCTAssertEqual(aspect / natural, 1, accuracy: 0.02, "\(latex) @\(level)")
                }
            }
        }
    }

    func testPrivateClipboardAndExternalReplacement() throws {
        let board = UIPasteboard.withUniqueName()
        defer { UIPasteboard.remove(withName: board.name) }
        let clip = SFCanvasClipboard(board: board)
        XCTAssertFalse(clip.canPaste)
        let formula = SFFormulaItem(worldRect: rect, latex: "x^2", fontSize: 41, tintARGB: 0xFF226644, bgColorARGB: 0xFFFFCC00)
        XCTAssertTrue(clip.copy(.formula(formula)))
        XCTAssertEqual(board.string, "x^2")
        guard case .card(.formula(let a))? = clip.read(), case .card(.formula(let b))? = clip.read() else {
            return XCTFail("Expected editable formula")
        }
        XCTAssertNotEqual(a.id, b.id)
        XCTAssertNotEqual(a.id, formula.id)
        XCTAssertEqual(a.fontSize, formula.fontSize)
        XCTAssertEqual(a.tintARGB, formula.tintARGB)
        XCTAssertEqual(a.bgColorARGB, formula.bgColorARGB)
        let text = SFTextCard(worldRect: rect, text: "批注", colorARGB: 0xFF101010, fontSize: 29, bgColorARGB: 0xFFAABBCC)
        XCTAssertTrue(clip.copy(.text(text)))
        guard case .card(.text(let pasted))? = clip.read() else { return XCTFail("Expected text") }
        XCTAssertEqual(board.string, text.text)
        XCTAssertEqual(pasted.colorARGB, text.colorARGB)
        XCTAssertEqual(pasted.bgColorARGB, text.bgColorARGB)
        XCTAssertEqual(pasted.fontSize, text.fontSize)
        let png = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).pngData { ctx in
            UIColor.red.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
        XCTAssertTrue(clip.copy(.image(SFImageCard(worldRect: rect, fileName: "a.png", caption: "A"), png)))
        guard case .card(.image(let image, let bytes))? = clip.read() else { return XCTFail("Expected image") }
        XCTAssertTrue(board.hasImages)
        XCTAssertEqual(bytes, png)
        XCTAssertEqual(image.caption, "A")
        let geo = SFGeoGebraCard(worldRect: rect, mode: "geometry", ggbBase64: "YQ==", aspectPreset: "square")
        XCTAssertTrue(clip.copy(.geogebra(geo, png)))
        let fresh = SFCanvasClipboard(board: board)
        guard case .card(.geogebra(let restored, _))? = fresh.read() else { return XCTFail("Lost construction") }
        XCTAssertEqual(restored.ggbBase64, geo.ggbBase64)
        XCTAssertNotEqual(restored.id, geo.id)
        guard case .card(.geogebra(let pastedGeo, let preview))? = clip.read() else { return XCTFail("Expected construction") }
        XCTAssertEqual(pastedGeo.ggbBase64, geo.ggbBase64)
        XCTAssertEqual(pastedGeo.mode, geo.mode)
        XCTAssertEqual(pastedGeo.aspectPreset, geo.aspectPreset)
        XCTAssertEqual(pastedGeo.updatedAt, geo.updatedAt)
        XCTAssertEqual(preview, png)
        XCTAssertNotEqual(pastedGeo.id, geo.id)
        XCTAssertTrue(clip.copyImage(try XCTUnwrap(UIImage(data: png))))
        XCTAssertNil(clip.copiedCard)
        guard case .image? = clip.read() else { return XCTFail("Selection must replace editable card") }
        XCTAssertTrue(clip.copy(.formula(formula)))
        board.string = "外部文本"
        guard case .string(let raw)? = clip.read() else { return XCTFail("External clipboard must win") }
        XCTAssertEqual(raw, "外部文本")
        XCTAssertNil(clip.copiedCard)
        let page = CGSize(width: 500, height: 600)
        let point = CGPoint(x: 240, y: 350)
        let placed = SFCanvasClipboard.placedRect(size: rect.size, center: point, page: page)
        XCTAssertEqual(placed.midX, point.x)
        XCTAssertEqual(placed.midY, point.y)
        XCTAssertEqual(SFCanvasClipboard.placedRect(size: rect.size, center: .zero, page: page).origin, .zero)
        XCTAssertEqual(SFCanvasClipboard.placedRect(size: rect.size, center: .zero, page: nil).minX, -90)
    }

    func testPointerMenuAndHitPrecedence() {
        XCTAssertTrue(WorkspaceViewController.acceptsCanvasTouch(.indirectPointer, tap: true, pointerTool: false))
        XCTAssertTrue(WorkspaceViewController.acceptsCanvasTouch(.pencil, tap: true, pointerTool: true))
        XCTAssertFalse(WorkspaceViewController.acceptsCanvasTouch(.pencil, tap: true, pointerTool: false))
        XCTAssertFalse(WorkspaceViewController.acceptsCanvasTouch(.pencil, tap: false, pointerTool: true))
        let host = WorkspaceViewController()
        let press = WorkspaceViewController.makeCanvasLongPress(target: host)
        XCTAssertEqual(press.allowedTouchTypes, [UITouch.TouchType.direct, .indirectPointer].map { NSNumber(value: $0.rawValue) })
        XCTAssertFalse(press.allowedTouchTypes.contains(NSNumber(value: UITouch.TouchType.pencil.rawValue)))
        XCTAssertEqual(press.minimumPressDuration, 0.42, accuracy: 0.001)
        XCTAssertEqual(press.allowableMovement, 12)
        let overlay = CanvasOverlayLayerView(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        overlay.display([.text(SFTextCard(worldRect: rect, text: "A")),
                         .formula(SFFormulaItem(worldRect: rect, latex: "x^2"))])
        overlay.position(worldToScreen: { $0 }, scale: 1)
        overlay.lassoScreenRect = CGRect(x: 0, y: 0, width: 300, height: 180)
        let card = overlay.menuTarget(at: CGPoint(x: 50, y: 50))
        let selection = overlay.menuTarget(at: CGPoint(x: 250, y: 120))
        let blank = overlay.menuTarget(at: CGPoint(x: 450, y: 350))
        XCTAssertEqual(card, .card(1, editable: true))
        XCTAssertEqual(selection, .selection)
        XCTAssertEqual(blank, .blank)
        func titles(_ target: CanvasMenuTarget, _ paste: Bool = false) -> [String] {
            let menu = CanvasMenuCommand.menu(for: target, canPaste: paste) { _ in }
            return menu.children.map(\.title)
        }
        XCTAssertEqual(titles(card), ["拷贝", "剪切", "创建副本", "编辑", "删除"])
        XCTAssertEqual(titles(.card(0, editable: false)), ["拷贝", "剪切", "创建副本", "删除"])
        XCTAssertEqual(titles(selection), ["拷贝", "创建副本", "转公式", "转文字", "删除"])
        XCTAssertEqual(titles(blank), ["插入文本", "插入公式", "插入图片"])
        XCTAssertEqual(titles(blank, true), ["粘贴", "插入文本", "插入公式", "插入图片"])
    }
}
