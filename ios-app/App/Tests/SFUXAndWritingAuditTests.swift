import XCTest
import UIKit
import SFModel
import SFInkCanvas
import SFMetalRenderer
import SFOCRFeature
import SFCalculatorFeature
import SFUIKitDesign
import CSampiFolioCore
@testable import SampiFolioApp

/// Regression tests covering Apple Pencil passthrough, OCR icon parity, vector KaTeX buckets,
/// math workbench LaTeX legends, formula thumb keys with `|`, Reference Shelf grouping,
/// and velocity-adaptive predicted touch limits.
@MainActor
final class SFUXAndWritingAuditTests: XCTestCase {

    // MARK: - Task 1 & 2: CanvasOverlayLayerView gesture touch types & graph zoom sync

    func testOverlayCardGestureTouchTypesAndGraphZoomScaleSync() {
        let overlay = CanvasOverlayLayerView(frame: CGRect(x: 0, y: 0, width: 1024, height: 768))
        overlay.fingerObjectEditingEnabled = true
        overlay.editingCards = false
        overlay.display([
            .geogebra(
                SFGeoGebraCard(worldRect: CGRect(x: 50, y: 50, width: 320, height: 220), title: "函数", ggbBase64: "Z2di"),
                Data()
            ),
            .graph(
                SFGraphCard(worldRect: CGRect(x: 420, y: 50, width: 300, height: 200), expressions: ["x^2"])
            )
        ])

        let pencilType = NSNumber(value: UITouch.TouchType.pencil.rawValue)
        let directType = NSNumber(value: UITouch.TouchType.direct.rawValue)

        let cardViews = overlay.cardViewsForTesting
        XCTAssertEqual(cardViews.count, 2)

        for v in cardViews {
            XCTAssertTrue(v.isMultipleTouchEnabled)
            for gr in v.gestureRecognizers ?? [] {
                XCTAssertTrue(gr.allowedTouchTypes.contains(directType))
                XCTAssertFalse(gr.allowedTouchTypes.contains(pencilType), "Pencil must not trigger card gestures when editingCards == false")
            }
        }

        overlay.editingCards = true
        for v in cardViews {
            for gr in v.gestureRecognizers ?? [] {
                XCTAssertTrue(gr.allowedTouchTypes.contains(pencilType), "Pencil must trigger card gestures when editingCards == true")
            }
        }

        overlay.position(worldToScreen: { CGPoint(x: $0.x * 2.0, y: $0.y * 2.0) }, scale: 2.0)
        let scales = overlay.graphCardZoomScalesForTesting
        guard let zoomScale = scales.first else {
            XCTFail("Expected GraphViewportView zoom scale")
            return
        }
        XCTAssertEqual(zoomScale, 2.0, accuracy: 0.001)
    }

    func testEveryCardHasFourCornersAndRotationWithOneCommit() throws {
        let r = CGRect(x: 200, y: 240, width: 200, height: 100)
        let cards: [OverlayCard] = [
            .text(SFTextCard(worldRect: r, text: "A")),
            .formula(SFFormulaItem(worldRect: r, latex: "x^2")),
            .image(SFImageCard(worldRect: r, fileName: "test.png"), Data()),
            .geogebra(SFGeoGebraCard(worldRect: r, ggbBase64: "YQ=="), Data()),
            .graph(SFGraphCard(worldRect: r, expressions: ["x^2"])),
            .tape(SFTapeMask(worldRect: r))
        ]
        for card in cards {
            let overlay = CanvasOverlayLayerView(frame: CGRect(x: 0, y: 0, width: 900, height: 700))
            overlay.editingCards = true
            for tag in 0..<4 {
                overlay.display([card])
                overlay.position(worldToScreen: { $0 }, scale: 1)
                let body = try XCTUnwrap(overlay.cardViewsForTesting.first)
                let geo = body as? GeoGebraCardView
                body.layoutIfNeeded()
                XCTAssertTrue(overlay.handleCanvasTapIfNeeded(at: CGPoint(x: r.midX, y: r.midY)))
                let handles = overlay.subviews.filter { $0.accessibilityLabel == "拖动等比缩放卡片" }
                XCTAssertEqual(handles.filter { !$0.isHidden }.count, 4)
                XCTAssertTrue(overlay.subviews.contains { $0.accessibilityLabel == "旋转卡片，双击复位" && !$0.isHidden })
                if let geo {
                    XCTAssertTrue(geo.badgeButton.isHidden)
                    XCTAssertFalse(geo.hitTest(geo.badgeButton.center, with: nil) === geo.badgeButton)
                }
                var commits: [OverlayCard] = []
                var live: OverlayCard?
                overlay.onChange = { _, value in commits.append(value) }
                overlay.onLiveChange = { _, value in live = value }
                let delta = CGPoint(x: tag % 2 == 0 ? -100 : 100, y: tag < 2 ? -50 : 50)
                overlay.resizeCard(cornerTag: tag, phase: .began, translation: .zero)
                overlay.resizeCard(cornerTag: tag, phase: .changed, translation: delta)
                XCTAssertTrue(commits.isEmpty)
                XCTAssertEqual(live?.rect.width, 300)
                if let geo { XCTAssertTrue(geo.badgeButton.isHidden) }
                overlay.resizeCard(cornerTag: tag, phase: .ended, translation: delta)
                XCTAssertEqual(commits.count, 1)
                let expected = CGRect(x: tag % 2 == 0 ? 100 : 200, y: tag < 2 ? 190 : 240, width: 300, height: 150)
                XCTAssertEqual(commits.first?.rect, expected)
                if let graph = body as? GraphViewportView {
                    XCTAssertTrue(graph.transform.isIdentity)
                    XCTAssertEqual(graph.bounds.size, expected.size)
                }
                overlay.deselectAll()
                XCTAssertTrue(handles.allSatisfy { $0.isHidden })
                if let geo {
                    XCTAssertFalse(geo.badgeButton.isHidden)
                    XCTAssertEqual(geo.layer.borderWidth, 1)
                    XCTAssertTrue(geo.hitTest(geo.badgeButton.center, with: nil) === geo.badgeButton)
                }
            }
        }
    }

    func testGraphSnapshotRoundTripCloneAndLegacyReset() throws {
        let r = CGRect(x: 10, y: 20, width: 380, height: 240)
        let graph = GraphViewportView(frame: r)
        graph.expressions = ["sin(x)", "cos(x)"]
        graph.curveLabels = ["f(x) = sin(x)", "f'(x) = cos(x)"]
        graph.curveLatexLabels = ["f(x) = \\sin(x)", "f'(x) = \\cos(x)"]
        graph.dashedCurveIndices = [1]
        graph.shadedIntegralRange = ("sin(x)", 0, .pi)
        graph.xMin = -1
        graph.xMax = 7
        graph.yMin = -2
        graph.yMax = 3
        var saved = graph.makeCard(worldRect: r)
        saved.rotationDegrees = 45
        let bytes = try JSONEncoder().encode(saved)
        let decoded = try JSONDecoder().decode(SFGraphCard.self, from: bytes)
        XCTAssertEqual(decoded, saved)
        XCTAssertTrue(PageOverlay(cards: [.graph(decoded)]).valid)
        guard case .graph(let copy) = WorkspaceOverlayStore.cloneCard(.graph(decoded), offsetBy: 12) else {
            return XCTFail("Expected a graph")
        }
        XCTAssertNotEqual(copy.id, saved.id)
        XCTAssertEqual(copy.worldRect, r.offsetBy(dx: 12, dy: 12))
        XCTAssertEqual(copy.rotationDegrees, 45)
        let restored = GraphViewportView(frame: r)
        restored.apply(card: copy)
        XCTAssertEqual(restored.curveLabels, graph.curveLabels)
        XCTAssertEqual(restored.curveLatexLabels, graph.curveLatexLabels)
        XCTAssertEqual(restored.dashedCurveIndices, [1])
        XCTAssertEqual(restored.shadedIntegralRange?.expression, "sin(x)")
        XCTAssertEqual(restored.shadedIntegralRange?.b, Double.pi)
        XCTAssertEqual(restored.makeCard(worldRect: r).viewport, saved.viewport)
        let original = try XCTUnwrap(graph.renderOffscreen(size: r.size).pngData())
        XCTAssertEqual(restored.renderOffscreen(size: r.size).pngData(), original)
        let legacy = #"{"id":"old","worldRect":[[10,20],[380,240]],"title":"函数","expressions":["x","x^2"]}"#
        let old = try JSONDecoder().decode(SFGraphCard.self, from: Data(legacy.utf8))
        XCTAssertNil(old.viewport)
        restored.apply(card: old)
        XCTAssertEqual(restored.curveLabels, ["f(x) = x", "g(x) = x^2"])
        XCTAssertNil(restored.curveLatexLabels)
        XCTAssertNil(restored.shadedIntegralRange)
        XCTAssertTrue(restored.dashedCurveIndices.isEmpty)
        XCTAssertEqual(restored.xMin, -5)
        XCTAssertEqual(restored.yMax, 5)
        var edited = OverlayCard.graph(decoded)
        edited.content = "x^3"
        guard case .graph(let changed) = edited else { return XCTFail() }
        XCTAssertNil(changed.shadedIntegral)
        XCTAssertNil(changed.curveLatexLabels)
        XCTAssertEqual(changed.viewport, saved.viewport)
    }

    func testTapeRotationAndGraphLimits() throws {
        let old = #"{"id":"t","worldRect":[[10,20],[200,40]],"revealed":false,"label":"揭晓"}"#
        var tape = OverlayCard.tape(try JSONDecoder().decode(SFTapeMask.self, from: Data(old.utf8)))
        XCTAssertEqual(tape.rotationDegrees, 0)
        tape.rotationDegrees = 270
        let cloned = WorkspaceOverlayStore.cloneCard(tape, offsetBy: 0)
        XCTAssertEqual(cloned.rotationDegrees, -90)
        XCTAssertEqual(try JSONDecoder().decode(OverlayCard.self, from: JSONEncoder().encode(cloned)), cloned)
        var graph = SFGraphCard(worldRect: tape.rect, expressions: ["x"])
        func valid() -> Bool { PageOverlay(cards: [.graph(graph)]).valid }
        graph.curveLabels = Array(repeating: "x", count: 33)
        XCTAssertFalse(valid())
        graph.curveLabels = nil
        graph.curveLatexLabels = [String(repeating: "x", count: 2049)]
        XCTAssertFalse(valid())
        graph.curveLatexLabels = nil
        graph.dashedCurveIndices = [1]
        XCTAssertFalse(valid())
        graph.dashedCurveIndices = nil
        graph.shadedIntegral = SFShadedIntegral(expression: "x", a: .nan, b: 1)
        XCTAssertFalse(valid())
        graph.shadedIntegral = nil
        graph.viewport = SFGraphViewport(xMin: 5, xMax: 5, yMin: 0, yMax: 1)
        XCTAssertFalse(valid())
    }

    func testPencilForwardTargetIsWeakAndDoesNotRetain() {
        let overlay = CanvasOverlayLayerView(frame: CGRect(x: 0, y: 0, width: 200, height: 200))
        let spotlight = SpotlightOverlayView(frame: CGRect(x: 0, y: 0, width: 200, height: 200))

        weak var weakTarget: UIView?
        autoreleasepool {
            let target = UIView(frame: CGRect(x: 0, y: 0, width: 200, height: 200))
            overlay.pencilForwardTarget = target
            spotlight.pencilForwardTarget = target
            weakTarget = target
        }

        XCTAssertNil(weakTarget)
        XCTAssertNil(overlay.pencilForwardTarget)
        XCTAssertNil(spotlight.pencilForwardTarget)
        XCTAssertTrue(overlay.isMultipleTouchEnabled)
        XCTAssertTrue(spotlight.isMultipleTouchEnabled)
    }

    // MARK: - Task 4: OCR altInsertBtn symbol configuration parity

    func testOCRAltInsertButtonMatchesSecondaryTransferSymbolSize() {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 24, height: 24))
        let sampleImg = renderer.image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 24, height: 24))
        }

        for mode in [SFOCRMode.formula, SFOCRMode.text] {
            let vc = OCRResultViewController(sourceImage: sampleImg, mode: mode)
            vc.onSendToGeoGebra = { _ in }
            vc.onSendToCalculator = { _ in }
            vc.loadViewIfNeeded()

            let altCfg = vc.altInsertButtonForTesting.configuration?.image?.configuration as? UIImage.SymbolConfiguration
            let ggbCfg = vc.ggbButtonForTesting.configuration?.image?.configuration as? UIImage.SymbolConfiguration
            let calcCfg = vc.calcButtonForTesting.configuration?.image?.configuration as? UIImage.SymbolConfiguration

            XCTAssertNotNil(altCfg, "altInsertBtn must have explicit SymbolConfiguration in \(mode)")
            XCTAssertEqual(altCfg, ggbCfg)
            XCTAssertEqual(altCfg, calcCfg)
        }
    }

    // MARK: - Task 5: FormulaAtlasBridge bucket elevation & clamping

    func testFormulaAtlasBridgeTargetBucketElevatesAndClamps() {
        let smallItem = SFFormulaItem(worldRect: CGRect(x: 0, y: 0, width: 100, height: 40), latex: "x+1", fontSize: 34)
        XCTAssertEqual(FormulaAtlasBridge.targetBucket(for: smallItem, effectiveScale: 1.0, cachedNaturalSize: nil), 2)

        let upscaledItem = SFFormulaItem(worldRect: CGRect(x: 0, y: 0, width: 400, height: 160), latex: "x+1", fontSize: 34)
        let elevated = FormulaAtlasBridge.targetBucket(for: upscaledItem, effectiveScale: 2.0, cachedNaturalSize: CGSize(width: 200, height: 80))
        XCTAssertEqual(elevated, 4)

        let hugeItem = SFFormulaItem(worldRect: CGRect(x: 0, y: 0, width: 1600, height: 800), latex: "x+1", fontSize: 34)
        let clamped = FormulaAtlasBridge.targetBucket(for: hugeItem, effectiveScale: 4.0, cachedNaturalSize: CGSize(width: 200, height: 100))
        XCTAssertEqual(clamped, 6)
    }

    // MARK: - Task 6 & 7: CalculatorPanelViewController resultWebView visibility & curveLatexLabels

    func testCalculatorWorkbenchResultWebViewVisibleAndCurveLatexLabelsPopulated() {
        let vc = CalculatorPanelViewController()
        vc.isEmbedded = true
        vc.initialExpression = "x^3 - 3*x"
        vc.loadViewIfNeeded()

        XCTAssertFalse(vc.resultWebViewForTesting.isHidden, "resultWebView must remain unhidden during loading")

        vc.runCalc(op: 3, autoPlot: true)
        let derivLabels = vc.graphViewForTesting.curveLatexLabels ?? []
        XCTAssertEqual(derivLabels.count, 2)
        XCTAssertTrue(derivLabels[0].contains("x^{3}"))
        XCTAssertFalse(derivLabels[0].contains("*"))
        XCTAssertTrue(derivLabels[1].contains("x^{2}"))
        XCTAssertFalse(derivLabels[1].contains("*"))
        let r = CGRect(x: 0, y: 0, width: 380, height: 240)
        let derivative = vc.graphViewForTesting.makeCard(worldRect: r)
        XCTAssertEqual(derivative.dashedCurveIndices, [1])
        XCTAssertEqual(derivative.curveLatexLabels, derivLabels)
        XCTAssertTrue(derivative.curveLabels?.last?.hasPrefix("f'(x) = ") == true)

        vc.triggerPlotOpForTesting()
        let plotLabels = vc.graphViewForTesting.curveLatexLabels ?? []
        XCTAssertEqual(plotLabels.count, 1)
        XCTAssertTrue(plotLabels[0].contains("x^{3}"))
        vc.inputFieldForTesting.text = "sin(x)"
        vc.runCalc(op: 6, autoPlot: true)
        let integral = vc.graphViewForTesting.makeCard(worldRect: r)
        XCTAssertEqual(integral.shadedIntegral, SFShadedIntegral(expression: "sin(x)", a: 0, b: 2))
        XCTAssertEqual(integral.curveLabels, ["f(x) = sin(x)"])
        XCTAssertNil(integral.dashedCurveIndices)
        vc.inputFieldForTesting.text = "x;x^2;x^3;x^4"
        vc.triggerPlotOpForTesting()
        let graph = vc.graphViewForTesting
        XCTAssertEqual(graph.curveLabels, ["f(x) = x", "g(x) = x^2", "h(x) = x^3", "f_4(x) = x^4"])
        XCTAssertTrue(graph.curveLatexLabels?.last?.hasPrefix("f_4(x) = ") == true)
    }

    // MARK: - Task 8: FormulaEditor strongly typed thumb cache key preserves `|`

    func testFormulaThumbCacheKeyPreservesPipeCharacters() {
        let formulas = [
            "d=\\frac{|Ax_0+By_0+C|}{\\sqrt{A^2+B^2}}",
            "|AB|=\\sqrt{1+k^2}|x_1-x_2|"
        ]
        var cache: [FormulaEditorViewController.SFFormulaThumbCacheKey: Int] = [:]
        for (idx, tex) in formulas.enumerated() {
            let lightKey = FormulaEditorViewController.SFFormulaThumbCacheKey(latex: tex, isDark: false)
            let darkKey = FormulaEditorViewController.SFFormulaThumbCacheKey(latex: tex, isDark: true)
            XCTAssertEqual(lightKey.latex, tex)
            XCTAssertEqual(darkKey.latex, tex)
            XCTAssertNotEqual(lightKey, darkKey)
            cache[lightKey] = idx
            cache[darkKey] = idx + 100
        }
        XCTAssertEqual(cache[FormulaEditorViewController.SFFormulaThumbCacheKey(latex: formulas[0], isDark: false)], 0)
        XCTAssertEqual(cache[FormulaEditorViewController.SFFormulaThumbCacheKey(latex: formulas[1], isDark: true)], 101)
    }

    // MARK: - Task 9: ReferenceShelf grouping and originalIndex callbacks

    func testReferenceShelfSectionOrderAndOriginalIndexMapping() {
        let shelf = ReferenceShelfViewController()
        shelf.isEmbedded = true
        shelf.pageCount = 2
        shelf.currentCards = [
            .formula(SFFormulaItem(worldRect: CGRect(x: 0, y: 0, width: 100, height: 40), latex: "a^2+b^2=c^2")),
            .image(SFImageCard(worldRect: CGRect(x: 0, y: 50, width: 100, height: 80), fileName: "img.png"), Data()),
            .geogebra(SFGeoGebraCard(worldRect: CGRect(x: 0, y: 140, width: 200, height: 150), title: "抛物线", ggbBase64: "Z2di"), Data())
        ]
        shelf.loadViewIfNeeded()
        shelf.view.frame = CGRect(x: 0, y: 0, width: 360, height: 570)
        shelf.view.layoutIfNeeded()

        // imports (0), pages (1), formulaCards (2), geoCards (3), otherCards (4)
        XCTAssertEqual(shelf.collectionViewForTesting.numberOfSections, 5)
        XCTAssertEqual(shelf.collectionViewForTesting.numberOfItems(inSection: 2), 1)
        XCTAssertEqual(shelf.collectionViewForTesting.numberOfItems(inSection: 3), 1)
        XCTAssertEqual(shelf.collectionViewForTesting.numberOfItems(inSection: 4), 1)

        var duplicatedIndices: [Int] = []
        shelf.onDuplicateCard = { duplicatedIndices.append($0) }

        // Selecting geo card (section 3, item 0) must pass originalIndex == 2.
        shelf.collectionView(shelf.collectionViewForTesting, didSelectItemAt: IndexPath(item: 0, section: 3))
        // Selecting image card in otherCards (section 4, item 0) must pass originalIndex == 1.
        shelf.collectionView(shelf.collectionViewForTesting, didSelectItemAt: IndexPath(item: 0, section: 4))
        // Selecting formula card (section 2, item 0) must pass originalIndex == 0.
        shelf.collectionView(shelf.collectionViewForTesting, didSelectItemAt: IndexPath(item: 0, section: 2))

        XCTAssertEqual(duplicatedIndices, [2, 1, 0])
    }

    // MARK: - Spec 2 Task 1.3: Adaptive predicted touch limit

    func testCanvasMetalViewAdaptivePredictedTouchLimit() {
        XCTAssertEqual(CanvasMetalView.predictedTouchLimit(forScreenSpeedPtPerSec: 0), 0)
        XCTAssertEqual(CanvasMetalView.predictedTouchLimit(forScreenSpeedPtPerSec: 179.9), 0)
        XCTAssertEqual(CanvasMetalView.predictedTouchLimit(forScreenSpeedPtPerSec: 180.0), 1)
        XCTAssertEqual(CanvasMetalView.predictedTouchLimit(forScreenSpeedPtPerSec: 549.9), 1)
        XCTAssertEqual(CanvasMetalView.predictedTouchLimit(forScreenSpeedPtPerSec: 550.0), 2)
        XCTAssertEqual(CanvasMetalView.predictedTouchLimit(forScreenSpeedPtPerSec: 1500.0), 2)
        XCTAssertEqual(CanvasMetalView.predictedTouchLimit(forScreenSpeedPtPerSec: .nan), 0)
        XCTAssertEqual(CanvasMetalView.predictedTouchLimit(forScreenSpeedPtPerSec: -50.0), 0)
        // Sharp turn pruning (default threshold cos = 0.82 -> ~35°)
        XCTAssertEqual(CanvasMetalView.predictedTouchLimit(forScreenSpeedPtPerSec: 1000.0, turnCos: 0.5), 0)
        XCTAssertEqual(CanvasMetalView.predictedTouchLimit(forScreenSpeedPtPerSec: 1000.0, turnCos: 0.9), 2)
        // Custom SFInkFeelConfig
        var custom = SFInkFeelConfig(
            one_euro_min_cutoff: 18,
            one_euro_beta: 0.35,
            one_euro_d_cutoff: 1.5,
            pressure_gamma: 0.75,
            pressure_base: 0.58,
            pressure_range: 0.78,
            vel_thin_start_speed: 120,
            vel_thin_max_speed: 1220,
            vel_thin_ratio: 0.30,
            taper_in_scale: 2.2,
            taper_out_scale: 3.0,
            taper_in_min_ratio: 0.72,
            taper_out_min_ratio: 0.58,
            pred_min_speed_pt_s: 300,
            pred_sharp_turn_cos_threshold: 0.9,
            pred_max_count: 3
        )
        XCTAssertEqual(CanvasMetalView.predictedTouchLimit(forScreenSpeedPtPerSec: 250.0, turnCos: 1.0, config: custom), 0)
        XCTAssertEqual(CanvasMetalView.predictedTouchLimit(forScreenSpeedPtPerSec: 1200.0, turnCos: 0.95, config: custom), 3)
        XCTAssertEqual(CanvasMetalView.predictedTouchLimit(forScreenSpeedPtPerSec: 1200.0, turnCos: 0.85, config: custom), 0)
        custom.pred_max_count = 0
        XCTAssertEqual(CanvasMetalView.predictedTouchLimit(forScreenSpeedPtPerSec: 1200.0, turnCos: 1.0, config: custom), 0)
    }

    // MARK: - Spec A & B: Clear Current Page UI surfaces & Feel Config C-ABI

    private func allDescendants(of root: UIView) -> [UIView] {
        var out: [UIView] = []
        for sub in root.subviews {
            out.append(sub)
            out.append(contentsOf: allDescendants(of: sub))
        }
        return out
    }

    func testClearPageSurfacesAcrossWheelBarAndQuickWheel() {
        let h: CGFloat = SFBrushWheelGeometry.discRadius
        let clearCenter = SFBrushWheelGeometry.polarPoint(
            radius: SFBrushWheelGeometry.outerRadius,
            angleDeg: SFBrushWheelGeometry.eraserClearAngleDeg,
            height: h
        )
        XCTAssertEqual(
            SFBrushWheelGeometry.hitTarget(at: clearCenter, height: h, isEraser: true, eraserMode: 1),
            .clearCurrentPage
        )
        XCTAssertNotEqual(
            SFBrushWheelGeometry.hitTarget(at: clearCenter, height: h, isEraser: false, eraserMode: 0),
            .clearCurrentPage
        )

        var eraserBrush = SFBrushState()
        eraserBrush.tool = .eraser
        eraserBrush.eraserMode = SFEraserMode.stroke.rawValue

        // BrushQuickWheelView
        let wheel = BrushQuickWheelView(frame: CGRect(x: 0, y: 0, width: h, height: h))
        var wheelCleared = false
        wheel.onClearCurrentPage = { wheelCleared = true }
        wheel.syncBrush(eraserBrush, allowedByLayout: true)
        wheel.setExpanded(true, animated: false)
        wheel.layoutIfNeeded()
        let wheelBtn = allDescendants(of: wheel).compactMap { $0 as? UIButton }.first { $0.accessibilityIdentifier == "brushWheel.eraser.clearPage" }
        XCTAssertNotNil(wheelBtn)
        wheelBtn?.sendActions(for: .touchUpInside)
        XCTAssertTrue(wheelCleared)

        // BrushFloatingBarView
        let bar = BrushFloatingBarView(workspaceId: "test-clear-page-\(UUID().uuidString)")
        var barCleared = false
        bar.onClearCurrentPage = { barCleared = true }
        bar.syncBrush(eraserBrush, allowedByLayout: true)
        bar.layoutIfNeeded()
        let barBtn = allDescendants(of: bar).compactMap { $0 as? UIButton }.first { $0.accessibilityIdentifier == "brushBar.eraser.clearPage" }
        XCTAssertNotNil(barBtn)
        barBtn?.sendActions(for: .touchUpInside)
        XCTAssertTrue(barCleared)

        // QuickActionWheelView exposes clear-page intent via eraser custom action in single-ring mode
        let savedShowOuter = SFQuickToolsPreferences.showOuterTools()
        SFQuickToolsPreferences.setShowOuterTools(false)
        defer { SFQuickToolsPreferences.setShowOuterTools(savedShowOuter) }
        let quick = QuickActionWheelView(frame: CGRect(x: 0, y: 0, width: 128, height: 256))
        var quickIntent: QuickActionWheelView.BrushIntent?
        quick.onBrushIntent = { quickIntent = $0 }
        quick.syncBrush(eraserBrush)
        quick.layoutIfNeeded()
        let clearAction = allDescendants(of: quick).compactMap(\.accessibilityCustomActions).flatMap { $0 }.first { $0.name == "清空本页" }
        XCTAssertNotNil(clearAction)
        if let action = clearAction, let handler = action.actionHandler {
            _ = handler(action)
        }
        XCTAssertEqual(quickIntent, .clearCurrentPage)
    }

    func testFeelConfigFFIRoundTripAndReset() {
        let cfg = SFEngineConfig(
            device_id: (1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16),
            tile_pool_capacity: 16,
            max_live_vertices: 256,
            max_compute_cubics: 256,
            max_compute_styles: 16
        )
        guard let engine = sf_engine_create(cfg) else {
            XCTFail("sf_engine_create returned nil")
            return
        }
        defer { sf_engine_destroy(engine) }

        let bp = UInt8(SFPenNibStyle.ballpoint.rawValue)
        let ft = UInt8(SFPenNibStyle.fountain.rawValue)
        let defaultBP = sf_engine_get_feel_config(engine, bp)
        let defaultFT = sf_engine_get_feel_config(engine, ft)
        XCTAssertNotEqual(defaultBP.pressure_range, defaultFT.pressure_range)

        var tweaked = defaultBP
        tweaked.one_euro_min_cutoff = 24.5
        tweaked.pred_max_count = 3
        sf_engine_set_feel_config(engine, bp, tweaked)

        let readBP = sf_engine_get_feel_config(engine, bp)
        let readFT = sf_engine_get_feel_config(engine, ft)
        XCTAssertEqual(readBP.one_euro_min_cutoff, 24.5, accuracy: 0.01)
        XCTAssertEqual(readBP.pred_max_count, 3)
        XCTAssertEqual(readFT.one_euro_min_cutoff, defaultFT.one_euro_min_cutoff, accuracy: 0.01)

        let resetBP = sf_engine_reset_feel_config(engine, bp)
        XCTAssertEqual(resetBP.one_euro_min_cutoff, defaultBP.one_euro_min_cutoff, accuracy: 0.01)
        XCTAssertEqual(resetBP.pred_max_count, defaultBP.pred_max_count)
    }

    // MARK: - Quick Action Toggle & Keep-Alive

    func testQuickActionThreeTapToggleKeepAliveAndKeyboardDismissal() throws {
        let host = UIViewController()
        let container = UIView(frame: CGRect(x: 0, y: 0, width: 1024, height: 768))
        host.view = container
        container.layoutIfNeeded()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1024, height: 768))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }

        let coordinator = FloatingWindowCoordinator(
            workspaceId: "test-toggle-\(UUID().uuidString)",
            host: host,
            containerView: container
        )

        let textField = UITextField(frame: CGRect(x: 12, y: 12, width: 160, height: 34))
        let calcID = coordinator.openOrRecall(kind: .calculator) {
            let vc = UIViewController()
            vc.view.addSubview(textField)
            return vc
        }
        defer {
            UserDefaults.standard.removeObject(forKey: "sf.floating.v2.\(calcID.storageKey)")
        }

        let initialVC = try XCTUnwrap(coordinator.entries[calcID]?.controller)
        let initialPtr = ObjectIdentifier(initialVC)
        XCTAssertTrue(coordinator.expandedKinds().contains(.calculator))
        XCTAssertFalse(coordinator.collapsedKinds().contains(.calculator))

        container.layoutIfNeeded()
        textField.becomeFirstResponder()
        XCTAssertTrue(textField.isFirstResponder)

        XCTAssertTrue(coordinator.minimizeExpanded(kind: .calculator))
        XCTAssertFalse(textField.isFirstResponder, "Minimizing should resign keyboard focus inside the window")
        XCTAssertFalse(coordinator.expandedKinds().contains(.calculator))
        XCTAssertTrue(coordinator.collapsedKinds().contains(.calculator))
        XCTAssertEqual(ObjectIdentifier(try XCTUnwrap(coordinator.entries[calcID]?.controller)), initialPtr)

        XCTAssertFalse(coordinator.minimizeExpanded(kind: .calculator), "Second minimize on collapsed window must return false")

        XCTAssertTrue(coordinator.recallCollapsed(kind: .calculator))
        XCTAssertTrue(coordinator.expandedKinds().contains(.calculator))
        XCTAssertFalse(coordinator.collapsedKinds().contains(.calculator))
        XCTAssertEqual(ObjectIdentifier(try XCTUnwrap(coordinator.entries[calcID]?.controller)), initialPtr)
    }

    func testOCRDualQuickActionsToggleSameModeAndSwitchCrossMode() throws {
        let vc = WorkspaceViewController()
        vc.loadViewIfNeeded()
        vc.view.frame = CGRect(x: 0, y: 0, width: 1024, height: 768)
        vc.view.layoutIfNeeded()

        let img = UIGraphicsImageRenderer(size: CGSize(width: 24, height: 24)).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 24, height: 24))
        }
        let coordinator = vc.floatingWindowsForTesting
        let ocrID = coordinator.openOrRecall(kind: .ocrResult, title: "公式识别") { [weak vc] in
            let ocr = OCRResultViewController(sourceImage: img, mode: .formula)
            ocr.isEmbedded = true
            ocr.onModeChanged = { [weak vc] nextMode in
                guard let vc else { return }
                let id = SFFloatingWindowID(workspaceId: vc.floatingWindowsForTesting.workspaceId, kind: .ocrResult)
                vc.floatingWindowsForTesting.updateWindowTitle(nextMode == .formula ? "公式识别" : "文字识别", for: id)
            }
            return ocr
        }
        defer {
            UserDefaults.standard.removeObject(forKey: "sf.floating.v2.\(ocrID.storageKey)")
        }

        let initialOCR = try XCTUnwrap(coordinator.entries[ocrID]?.controller as? OCRResultViewController)
        let initialPtr = ObjectIdentifier(initialOCR)
        XCTAssertEqual(coordinator.activeOCRMode(), "formula")
        XCTAssertTrue(coordinator.expandedKinds().contains(.ocrResult))

        // Cross-mode tap (.ocrText while in .formula) must switch to text without collapsing.
        vc.triggerQuickToolActionForTesting(.ocrText)
        XCTAssertEqual(coordinator.activeOCRMode(), "text")
        XCTAssertTrue(coordinator.expandedKinds().contains(.ocrResult))
        XCTAssertEqual(ObjectIdentifier(try XCTUnwrap(coordinator.entries[ocrID]?.controller)), initialPtr)

        // Same-mode tap (.ocrText while in .text) must collapse while keeping controller alive.
        vc.triggerQuickToolActionForTesting(.ocrText)
        XCTAssertFalse(coordinator.expandedKinds().contains(.ocrResult))
        XCTAssertTrue(coordinator.collapsedKinds().contains(.ocrResult))
        XCTAssertEqual(ObjectIdentifier(try XCTUnwrap(coordinator.entries[ocrID]?.controller)), initialPtr)

        // Third tap on same mode (.ocrText) must recall the exact same controller instance.
        vc.triggerQuickToolActionForTesting(.ocrText)
        XCTAssertTrue(coordinator.expandedKinds().contains(.ocrResult))
        XCTAssertFalse(coordinator.collapsedKinds().contains(.ocrResult))
        XCTAssertEqual(ObjectIdentifier(try XCTUnwrap(coordinator.entries[ocrID]?.controller)), initialPtr)

        // Switch back to .formula via OCR segmented control sync, then tap .ocrFormula to collapse.
        initialOCR.switchMode(.formula)
        XCTAssertEqual(coordinator.activeOCRMode(), "formula")
        vc.triggerQuickToolActionForTesting(.ocrFormula)
        XCTAssertFalse(coordinator.expandedKinds().contains(.ocrResult))
        XCTAssertTrue(coordinator.collapsedKinds().contains(.ocrResult))
    }

    func testWorkspaceLeftAndRightQuickActionHighlightsAndGeoGebraToggle() throws {
        let savedRightLayout = SFQuickToolsPreferences.layout()
        SFQuickToolsPreferences.setLayout(.wheel)
        defer { SFQuickToolsPreferences.setLayout(savedRightLayout) }

        let vc = WorkspaceViewController()
        vc.loadViewIfNeeded()
        vc.view.frame = CGRect(x: 0, y: 0, width: 1024, height: 768)
        vc.view.layoutIfNeeded()

        let coordinator = vc.floatingWindowsForTesting
        let calcID = SFFloatingWindowID(workspaceId: coordinator.workspaceId, kind: .calculator)
        let geoID = SFFloatingWindowID(workspaceId: coordinator.workspaceId, kind: .geogebra)
        defer {
            UserDefaults.standard.removeObject(forKey: "sf.floating.v2.\(calcID.storageKey)")
            UserDefaults.standard.removeObject(forKey: "sf.floating.v2.\(geoID.storageKey)")
        }

        // Left-side brush quick action three-tap cycle and highlight state parity
        let expectedAccent = SFDesignTokens.brandAccent.resolvedColor(with: vc.traitCollection)
        vc.triggerBrushQuickActionForTesting(.calculator)
        let wheelCalcBtn = allDescendants(of: vc.brushWheelForTesting).compactMap { $0 as? UIButton }.first { $0.accessibilityLabel == SFBrushQuickAction.calculator.displayName }
        let barCalcBtn = allDescendants(of: vc.brushBarForTesting).compactMap { $0 as? UIButton }.first { $0.accessibilityLabel == SFBrushQuickAction.calculator.displayName }
        XCTAssertEqual(wheelCalcBtn?.accessibilityValue, "已展开")
        XCTAssertEqual(barCalcBtn?.accessibilityValue, "已展开")
        XCTAssertEqual(wheelCalcBtn?.tintColor.resolvedColor(with: vc.traitCollection), expectedAccent)
        XCTAssertEqual(barCalcBtn?.tintColor.resolvedColor(with: vc.traitCollection), expectedAccent)

        vc.triggerBrushQuickActionForTesting(.calculator)
        XCTAssertEqual(wheelCalcBtn?.accessibilityValue, "已收起")
        XCTAssertEqual(barCalcBtn?.accessibilityValue, "已收起")
        XCTAssertNotEqual(wheelCalcBtn?.tintColor.resolvedColor(with: vc.traitCollection), expectedAccent)
        XCTAssertNotEqual(barCalcBtn?.tintColor.resolvedColor(with: vc.traitCollection), expectedAccent)

        vc.triggerBrushQuickActionForTesting(.calculator)
        XCTAssertEqual(wheelCalcBtn?.accessibilityValue, "已展开")
        XCTAssertEqual(barCalcBtn?.accessibilityValue, "已展开")

        // Right-side GeoGebra toggle must NOT hide right quick tools when expanded
        vc.quickWheelForTesting.setExpanded(true, animated: false)
        vc.triggerQuickToolActionForTesting(.geogebra)
        let initialGeo = try XCTUnwrap(coordinator.entries[geoID]?.controller)
        let geoPtr = ObjectIdentifier(initialGeo)
        XCTAssertTrue(coordinator.expandedKinds().contains(.geogebra))
        XCTAssertFalse(vc.quickWheelForTesting.isHidden, "Right quick wheel must remain accessible while GeoGebra is expanded")

        vc.triggerQuickToolActionForTesting(.geogebra)
        XCTAssertFalse(coordinator.expandedKinds().contains(.geogebra))
        XCTAssertTrue(coordinator.collapsedKinds().contains(.geogebra))
        XCTAssertEqual(ObjectIdentifier(try XCTUnwrap(coordinator.entries[geoID]?.controller)), geoPtr)

        vc.triggerQuickToolActionForTesting(.geogebra)
        XCTAssertTrue(coordinator.expandedKinds().contains(.geogebra))
        XCTAssertEqual(ObjectIdentifier(try XCTUnwrap(coordinator.entries[geoID]?.controller)), geoPtr)
    }

    // MARK: - FormulaLibrary Redesign & Offscreen KaTeX Reuse Guard

    func testFormulaLibraryStageAndModuleFilteringAndReset() {
        let vc = FormulaLibraryViewController()
        vc.loadViewIfNeeded()
        vc.view.frame = CGRect(x: 0, y: 0, width: 520, height: 600)
        vc.view.layoutIfNeeded()

        let allCount = vc.displayedEntryIDsForTesting.count
        XCTAssertGreaterThan(allCount, 0)
        XCTAssertFalse(vc.isModuleBarHiddenForTesting)

        let expectedHighSchoolModules = Array(NSOrderedSet(array: SFFormulaLibraryStore.builtinEntries.filter { $0.stage == "高中" }.map(\.module))) as? [String] ?? []
        vc.selectStageForTesting(3) // 高中
        XCTAssertEqual(vc.availableModulesForTesting, expectedHighSchoolModules)
        XCTAssertNil(vc.selectedModuleForTesting)
        XCTAssertFalse(vc.isModuleBarHiddenForTesting)

        vc.selectModuleForTesting("导数")
        XCTAssertEqual(vc.selectedModuleForTesting, "导数")
        let filteredIDs = vc.displayedEntryIDsForTesting
        XCTAssertFalse(filteredIDs.isEmpty)
        let entryMap = Dictionary(uniqueKeysWithValues: (SFFormulaLibraryStore.loadCustomEntries() + SFFormulaLibraryStore.builtinEntries).map { ($0.id, $0) })
        for id in filteredIDs {
            let entry = entryMap[id]
            XCTAssertEqual(entry?.stage, "高中")
            XCTAssertEqual(entry?.module, "导数")
        }

        vc.selectStageForTesting(0) // 全部
        XCTAssertNil(vc.selectedModuleForTesting)
        XCTAssertEqual(vc.displayedEntryIDsForTesting.count, allCount)
    }

    func testFormulaLibrarySheetInPageDetailFlowAndStageReset() throws {
        let vc = FormulaLibraryViewController()
        vc.loadViewIfNeeded()
        vc.view.frame = CGRect(x: 0, y: 0, width: 520, height: 600)
        vc.view.layoutIfNeeded()

        vc.selectStageForTesting(5) // 公式表(20)
        XCTAssertEqual(vc.displayedSheetIDsForTesting.count, 20)
        XCTAssertTrue(vc.isModuleBarHiddenForTesting)
        XCTAssertTrue(vc.isSheetDetailBarHiddenForTesting)
        XCTAssertNil(vc.activeSheetIDForTesting)

        let firstSheet = try XCTUnwrap(SFFormulaLibraryStore.sheets.first)
        vc.openSheetDetailForTesting(sheetID: firstSheet.id)
        XCTAssertEqual(vc.activeSheetIDForTesting, firstSheet.id)
        XCTAssertFalse(vc.isSheetDetailBarHiddenForTesting)
        XCTAssertTrue(vc.isModuleBarHiddenForTesting)
        XCTAssertEqual(vc.displayedEntryIDsForTesting.count, firstSheet.rows.count)

        vc.exitSheetDetailForTesting()
        XCTAssertNil(vc.activeSheetIDForTesting)
        XCTAssertTrue(vc.isSheetDetailBarHiddenForTesting)
        XCTAssertEqual(vc.displayedSheetIDsForTesting.count, 20)

        vc.openSheetDetailForTesting(sheetID: firstSheet.id)
        XCTAssertEqual(vc.activeSheetIDForTesting, firstSheet.id)
        vc.selectStageForTesting(3) // 切换学段自动退出详情态
        XCTAssertNil(vc.activeSheetIDForTesting)
        XCTAssertTrue(vc.isSheetDetailBarHiddenForTesting)
        XCTAssertFalse(vc.isModuleBarHiddenForTesting)
    }

    func testFormulaRenderKeyIsolationAndCellReuseGuard() {
        let pipeLatex = "d=\\frac{|Ax_0+By_0+C|}{\\sqrt{A^2+B^2}}"
        let kLight22 = SFFormulaRenderKey(latex: pipeLatex, fontSize: 22, isDark: false, maxWidth: 325, displayMode: true)
        let kDark22 = SFFormulaRenderKey(latex: pipeLatex, fontSize: 22, isDark: true, maxWidth: 325, displayMode: true)
        let kLight16 = SFFormulaRenderKey(latex: pipeLatex, fontSize: 16, isDark: false, maxWidth: 325, displayMode: true)
        let kInline22 = SFFormulaRenderKey(latex: pipeLatex, fontSize: 22, isDark: false, maxWidth: 325, displayMode: false)
        let kSameBucket = SFFormulaRenderKey(latex: pipeLatex, fontSize: 22, isDark: false, maxWidth: 332, displayMode: true)
        let kNextBucket = SFFormulaRenderKey(latex: pipeLatex, fontSize: 22, isDark: false, maxWidth: 336, displayMode: true)

        XCTAssertNotEqual(kLight22, kDark22)
        XCTAssertNotEqual(kLight22.cacheKeyString, kDark22.cacheKeyString)
        XCTAssertNotEqual(kLight22, kLight16)
        XCTAssertNotEqual(kLight22, kInline22)
        XCTAssertEqual(kLight22, kSameBucket, "325 and 332 should floor to the same 16pt bucket (320)")
        XCTAssertNotEqual(kLight22, kNextBucket, "336 should floor to the next 16pt bucket (336)")

        let imgA = UIGraphicsImageRenderer(size: CGSize(width: 12, height: 12)).image { ctx in
            UIColor.red.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 12, height: 12))
        }
        let imgB = UIGraphicsImageRenderer(size: CGSize(width: 12, height: 12)).image { ctx in
            UIColor.blue.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 12, height: 12))
        }

        let cell = SFFormulaLibraryEntryCell(frame: CGRect(x: 0, y: 0, width: 492, height: 126))
        let entryA = SFFormulaEntry(id: "a", stage: "高中", module: "解析几何", name: "点线距离", latex: pipeLatex)
        let entryB = SFFormulaEntry(id: "b", stage: "高中", module: "导数", name: "自然对数", latex: "(\\ln x)'=\\frac{1}{x}")
        let keyB = SFFormulaRenderKey(latex: entryB.latex, fontSize: 22, isDark: false, maxWidth: 444, displayMode: true)

        cell.configure(entry: entryA, renderKey: kLight22, isSourceExpanded: false, cachedImage: nil, onToggleSource: {}, onCopy: {}, onInsert: {})
        cell.prepareForReuse()
        cell.configure(entry: entryB, renderKey: keyB, isSourceExpanded: false, cachedImage: nil, onToggleSource: {}, onCopy: {}, onInsert: {})

        XCTAssertFalse(cell.applyRenderedImage(imgA, for: kLight22), "Stale async image for keyA must be dropped")
        XCTAssertNil(cell.renderedImageForTesting)

        XCTAssertTrue(cell.applyRenderedImage(imgB, for: keyB))
        XCTAssertTrue(cell.renderedImageForTesting === imgB)
    }
}
