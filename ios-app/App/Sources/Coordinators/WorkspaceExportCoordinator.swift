import UIKit
import SFModel
import SFMetalRenderer
import SFInkCanvas
import SFStorage
import SFCalculatorFeature
import CSampiFolioCore

/// Coordinates PNG, single-page PDF, multi-page offscreen Metal PDF, and `.mathnote` v2 exports
/// outside `WorkspaceViewController`.
final class WorkspaceExportCoordinator {
    private(set) var isExportingAllPDF = false

    func exportCurrentPagePDF(
        image: UIImage?,
        notebookId: String,
        pageNumber: Int,
        from presenter: UIViewController,
        sourceView: UIView,
        onError: @escaping (String) -> Void
    ) {
        guard let image = image else {
            onError("无法导出当前页面 PDF。")
            return
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let out = directory.appendingPathComponent("\(notebookId)-p\(pageNumber).pdf")
        let pageBounds = CGRect(origin: .zero, size: image.size)
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let renderer = UIGraphicsPDFRenderer(bounds: pageBounds)
                let data = renderer.pdfData { ctx in
                    ctx.beginPage()
                    image.draw(in: pageBounds)
                }
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
                try data.write(to: out, options: .atomic)
                DispatchQueue.main.async {
                    Self.shareFile(out, cleanupDirectory: directory, from: presenter, sourceView: sourceView)
                }
            } catch {
                DispatchQueue.main.async { onError("导出失败：\(error.localizedDescription)") }
            }
        }
    }

    func exportCurrentPagePNG(
        image: UIImage?,
        notebookId: String,
        pageNumber: Int,
        from presenter: UIViewController,
        sourceView: UIView,
        onError: @escaping (String) -> Void
    ) {
        guard let image = image else {
            onError("无法导出当前页面截图。")
            return
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let out = directory.appendingPathComponent("\(notebookId)-p\(pageNumber).png")
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                guard let png = image.pngData() else {
                    DispatchQueue.main.async { onError("PNG 编码失败。") }
                    return
                }
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
                try png.write(to: out, options: .atomic)
                DispatchQueue.main.async {
                    Self.shareFile(out, cleanupDirectory: directory, from: presenter, sourceView: sourceView)
                }
            } catch {
                DispatchQueue.main.async { onError("导出失败：\(error.localizedDescription)") }
            }
        }
    }

    func exportMathnote(
        engine: OpaquePointer?,
        walStore: WALNotebookStore,
        notebookId: String,
        from presenter: UIViewController,
        sourceView: UIView,
        onError: @escaping (String) -> Void
    ) {
        guard let eng = engine, let json = walStore.exportMathnoteV2(engine: eng) else { return }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let out = directory.appendingPathComponent("\(notebookId).mathnote")
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
                try json.write(to: out, atomically: true, encoding: .utf8)
                DispatchQueue.main.async {
                    Self.shareFile(out, cleanupDirectory: directory, from: presenter, sourceView: sourceView)
                }
            } catch {
                DispatchQueue.main.async { onError("导出失败：\(error.localizedDescription)") }
            }
        }
    }

    func exportAllPagesPDF(
        engine: OpaquePointer?,
        canvas: CanvasMetalView?,
        notebookId: String,
        paperTheme: SFPaperTheme,
        fallbackStyle: SFPaperStyle,
        fallbackOpacity: UInt8,
        density: Float,
        isStillValid: @escaping () -> Bool,
        from presenter: UIViewController,
        sourceView: UIView,
        onToast: @escaping (String) -> Void,
        onError: @escaping (String) -> Void
    ) {
        guard !isExportingAllPDF, let canvas = canvas, let eng = engine else { return }
        // Proactively release ONNX session & non-active PDF tiles before multi-page offscreen rendering.
        MemoryBudgetCoordinator.prepareForHeavyOperation(
            canvas: canvas,
            keepPageIndex: Int(canvas.currentPageIndex)
        )

        let pageCount = max(1, Int(sf_engine_page_count(eng)))
        let pageSize = CGSize(width: 1190, height: 1684)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let out = directory.appendingPathComponent("\(notebookId)-all-\(pageCount)p.pdf")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        } catch {
            onError("无法创建导出目录：\(error.localizedDescription)")
            return
        }

        var mediaBox = CGRect(origin: .zero, size: pageSize)
        guard let pdfCtx = CGContext(out as CFURL, mediaBox: &mediaBox, nil) else {
            try? FileManager.default.removeItem(at: directory)
            onError("无法创建 PDF 文档上下文。")
            return
        }

        isExportingAllPDF = true
        canvas.isSuspendedForExport = true
        presenter.view.isUserInteractionEnabled = false
        onToast("正在导出整本 PDF（共 \(pageCount) 页）…")

        func finishExport(success: Bool) {
            pdfCtx.closePDF()
            self.isExportingAllPDF = false
            canvas.isSuspendedForExport = false
            presenter.view.isUserInteractionEnabled = true
            canvas.wakeDisplayLink()
            guard success else {
                try? FileManager.default.removeItem(at: directory)
                onError("整本 PDF 导出失败，请重试。")
                return
            }
            Self.shareFile(out, cleanupDirectory: directory, from: presenter, sourceView: sourceView)
        }

        func exportPage(_ idx: Int) {
            guard isStillValid() else {
                finishExport(success: false)
                return
            }
            if idx >= pageCount {
                finishExport(success: true)
                return
            }
            let pIdx = UInt32(idx)
            var styleRaw: UInt8 = fallbackStyle.rawValue
            var opacityRaw: UInt8 = fallbackOpacity
            _ = sf_engine_page_paper_info(eng, pIdx, &styleRaw, &opacityRaw)
            let hideGrid = UserDefaults.standard.bool(forKey: "sf.paper.hideGridInPdf.\(notebookId)")
            let pStyle: SFPaperStyle = hideGrid ? .blank : (SFPaperStyle(rawValue: styleRaw) ?? fallbackStyle)
            let pOpacity: Float = hideGrid ? 0.0 : (Float(opacityRaw) / 100.0)

            let res = sf_engine_page_overlay(eng, pIdx)
            defer { sf_string_free(res.ptr) }
            let rawOverlay = (res.ok && res.ptr != nil) ? String(cString: res.ptr!) : "{}"
            let decoded = (rawOverlay == "{}")
                ? PageOverlay()
                : ((try? JSONDecoder().decode(PageOverlay.self, from: Data(rawOverlay.utf8))) ?? PageOverlay())
            let pageFormulas = decoded.cards.compactMap { card -> SFFormulaItem? in
                if case .formula(let item) = card { return item }
                return nil
            }

            canvas.compositor.renderOffscreenPageImageAsync(
                engine: eng,
                pageIndex: pIdx,
                pageSize: pageSize,
                renderScale: 1.0,
                style: pStyle,
                opacity: pOpacity,
                densityScale: density,
                theme: paperTheme,
                pageFormulas: pageFormulas
            ) { cgImage in
                pdfCtx.beginPDFPage(nil)
                if let img = cgImage {
                    pdfCtx.draw(img, in: CGRect(origin: .zero, size: pageSize))
                } else {
                    let bg = SFColorUtil.rgbaTuple(argb: paperTheme.pageARGB)
                    pdfCtx.setFillColor(red: CGFloat(bg.0), green: CGFloat(bg.1), blue: CGFloat(bg.2), alpha: 1)
                    pdfCtx.fill(CGRect(origin: .zero, size: pageSize))
                }
                pdfCtx.saveGState()
                pdfCtx.translateBy(x: 0, y: pageSize.height)
                pdfCtx.scaleBy(x: 1, y: -1)
                UIGraphicsPushContext(pdfCtx)
                Self.drawOverlayCardsForPDF(decoded.cards)
                UIGraphicsPopContext()
                pdfCtx.restoreGState()
                pdfCtx.endPDFPage()
                exportPage(idx + 1)
            }
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            exportPage(0)
        }
    }

    private static func drawOverlayCardsForPDF(_ cards: [OverlayCard]) {
        for card in cards {
            let rect = card.rect
            switch card {
            case .formula:
                continue
            case .text(let t):
                let bg = SFColorUtil.rgbaTuple(argb: t.bgColorARGB)
                UIColor(red: CGFloat(bg.0), green: CGFloat(bg.1), blue: CGFloat(bg.2), alpha: CGFloat(bg.3)).setFill()
                UIBezierPath(roundedRect: rect, cornerRadius: 10).fill()
                let fg = SFColorUtil.rgbaTuple(argb: t.colorARGB)
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: t.fontSize),
                    .foregroundColor: UIColor(red: CGFloat(fg.0), green: CGFloat(fg.1), blue: CGFloat(fg.2), alpha: CGFloat(fg.3))
                ]
                (t.text as NSString).draw(in: rect.insetBy(dx: 8, dy: 6), withAttributes: attrs)
            case .image(_, let data):
                guard let img = UIImage(data: data), img.size.width > 0, img.size.height > 0 else { continue }
                let scale = min(rect.width / img.size.width, rect.height / img.size.height)
                let drawSize = CGSize(width: img.size.width * scale, height: img.size.height * scale)
                let drawRect = CGRect(
                    x: rect.midX - drawSize.width * 0.5,
                    y: rect.midY - drawSize.height * 0.5,
                    width: drawSize.width,
                    height: drawSize.height
                )
                img.draw(in: drawRect)
            case .graph(let g):
                let gv = GraphViewportView(frame: CGRect(origin: .zero, size: rect.size))
                gv.expressions = g.expressions
                gv.layoutIfNeeded()
                let renderer = UIGraphicsImageRenderer(size: rect.size)
                let img = renderer.image { ctx in gv.layer.render(in: ctx.cgContext) }
                img.draw(in: rect)
            case .tape(let mask):
                if mask.revealed { continue }
                UIColor(red: 0.996, green: 0.875, blue: 0.560, alpha: 0.96).setFill()
                UIBezierPath(roundedRect: rect, cornerRadius: 10).fill()
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: 13, weight: .semibold),
                    .foregroundColor: UIColor(red: 0.45, green: 0.28, blue: 0.04, alpha: 1)
                ]
                let size = (mask.label as NSString).size(withAttributes: attrs)
                (mask.label as NSString).draw(
                    at: CGPoint(x: rect.midX - size.width * 0.5, y: rect.midY - size.height * 0.5),
                    withAttributes: attrs
                )
            }
        }
    }

    private static func shareFile(_ fileURL: URL, cleanupDirectory: URL, from presenter: UIViewController, sourceView: UIView) {
        let share = UIActivityViewController(activityItems: [fileURL], applicationActivities: nil)
        share.popoverPresentationController?.sourceView = sourceView
        share.popoverPresentationController?.sourceRect = sourceView.bounds
        share.completionWithItemsHandler = { _, _, _, _ in
            DispatchQueue.global().async { try? FileManager.default.removeItem(at: cleanupDirectory) }
        }
        presenter.present(share, animated: true)
    }
}
