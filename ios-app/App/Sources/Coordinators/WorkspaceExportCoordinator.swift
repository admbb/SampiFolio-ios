import UIKit
import SFModel
import SFUIKitDesign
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
        guard WALNotebookStore.isSafeIdentifier(notebookId) else {
            onError("笔记标识无效，无法导出。")
            return
        }
        guard let image = image else {
            onError("无法导出当前页面 PDF。")
            return
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let out = directory.appendingPathComponent("\(notebookId)-p\(pageNumber).pdf")
        let pageBounds = CGRect(origin: .zero, size: image.size)
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let srgbImage: UIImage
                if let cg = image.cgImage, SFColorSpace.isSRGB(cg.colorSpace), cg.bitsPerComponent == 8 {
                    srgbImage = image
                } else if let cg = image.cgImage, let conv = SFColorSpace.convertImageToSRGB8(cg, opaque: false) {
                    srgbImage = UIImage(cgImage: conv, scale: image.scale, orientation: .up)
                } else {
                    srgbImage = image
                }
                let renderer = UIGraphicsPDFRenderer(bounds: pageBounds)
                let data = renderer.pdfData { ctx in
                    ctx.beginPage()
                    srgbImage.draw(in: pageBounds)
                }
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
                try data.write(to: out, options: .atomic)
                DispatchQueue.main.async {
                    Self.shareFile(out, cleanupDirectory: directory, from: presenter, sourceView: sourceView, onError: onError)
                }
            } catch {
                try? FileManager.default.removeItem(at: directory)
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
        guard WALNotebookStore.isSafeIdentifier(notebookId) else {
            onError("笔记标识无效，无法导出。")
            return
        }
        guard let image = image else {
            onError("无法导出当前页面截图。")
            return
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let out = directory.appendingPathComponent("\(notebookId)-p\(pageNumber).png")
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let srgbImage: UIImage
                if let cg = image.cgImage, SFColorSpace.isSRGB(cg.colorSpace), cg.bitsPerComponent == 8 {
                    srgbImage = image
                } else if let cg = image.cgImage, let conv = SFColorSpace.convertImageToSRGB8(cg, opaque: false) {
                    srgbImage = UIImage(cgImage: conv, scale: image.scale, orientation: .up)
                } else {
                    DispatchQueue.main.async { onError("无法转换图像为 sRGB 8 位格式。") }
                    return
                }
                guard let png = srgbImage.pngData() else {
                    DispatchQueue.main.async { onError("PNG 编码失败。") }
                    return
                }
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
                try png.write(to: out, options: .atomic)
                DispatchQueue.main.async {
                    Self.shareFile(out, cleanupDirectory: directory, from: presenter, sourceView: sourceView, onError: onError)
                }
            } catch {
                try? FileManager.default.removeItem(at: directory)
                DispatchQueue.main.async { onError("导出失败：\(error.localizedDescription)") }
            }
        }
    }

    func exportMathnote(
        engine: OpaquePointer?,
        walStore: WALNotebookStore,
        notebookId: String,
        blobStore: SFMediaBlobStore? = nil,
        from presenter: UIViewController,
        sourceView: UIView,
        onError: @escaping (String) -> Void
    ) {
        guard WALNotebookStore.isSafeIdentifier(notebookId) else {
            onError("笔记标识无效，无法导出。")
            return
        }
        guard let eng = engine else {
            onError("当前笔记引擎未就绪，无法导出 .mathnote。")
            return
        }
        guard let json = walStore.exportMathnoteV2(engine: eng) else {
            onError("导出 .mathnote 数据失败，请重试。")
            return
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let out = directory.appendingPathComponent("\(notebookId).mathnote")
        DispatchQueue.global(qos: .userInitiated).async { [weak presenter, weak sourceView] in
            let report: SFMathnoteExportReport
            if let blobStore {
                report = SFMathnoteBlobCodec.hydrateMediaBlobsForExportChecked(mathnoteJSON: json, blobStore: blobStore)
            } else {
                report = SFMathnoteExportReport(json: json)
            }
            func writeAndShare(_ content: String) {
                DispatchQueue.global(qos: .userInitiated).async { [weak presenter, weak sourceView] in
                    do {
                        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
                        try content.write(to: out, atomically: true, encoding: .utf8)
                        DispatchQueue.main.async {
                            guard let presenter, let sourceView else {
                                try? FileManager.default.removeItem(at: directory)
                                return
                            }
                            Self.shareFile(out, cleanupDirectory: directory, from: presenter, sourceView: sourceView, onError: onError)
                        }
                    } catch {
                        try? FileManager.default.removeItem(at: directory)
                        DispatchQueue.main.async { onError("导出失败：\(error.localizedDescription)") }
                    }
                }
            }
            guard report.isComplete else {
                DispatchQueue.main.async {
                    guard let presenter else { return }
                    let pagesText = report.affectedPages.map(String.init).joined(separator: "、")
                    var details: [String] = []
                    if !report.missingHashes.isEmpty { details.append("缺失 \(report.missingHashes.count) 项") }
                    if !report.corruptedHashes.isEmpty { details.append("损坏 \(report.corruptedHashes.count) 项") }
                    let summary = "检测到以下资源不完整（\(details.joined(separator: "，"))），涉及第 \(pagesText) 页。已暂停完整备份导出。"
                    let alert = SFGlassDialog(
                        title: "备份资源不完整",
                        message: summary,
                        preferredStyle: .alert
                    )
                    alert.addAction(SFDialogAction(title: "取消", style: .cancel))
                    alert.addAction(SFDialogAction(title: "仍导出不完整备份", style: .destructive) { _ in
                        writeAndShare(report.json)
                    })
                    presenter.present(alert, animated: true)
                }
                return
            }
            writeAndShare(report.json)
        }
    }

    func exportAllPagesPDF(
        engine: OpaquePointer?,
        canvas: CanvasMetalView?,
        notebookId: String,
        blobStore: SFMediaBlobStore? = nil,
        paperTheme: SFPaperTheme,
        fallbackStyle: SFPaperStyle,
        fallbackOpacity: UInt8,
        density: Float,
        isDarkAppearance: Bool = false,
        followSystemDark: Bool = SFPaperAppearance.followSystemDark(),
        isStillValid: @escaping () -> Bool,
        from presenter: UIViewController,
        sourceView: UIView,
        onToast: @escaping (String) -> Void,
        onError: @escaping (String) -> Void
    ) {
        guard WALNotebookStore.isSafeIdentifier(notebookId) else {
            onError("笔记标识无效，无法导出。")
            return
        }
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
        let lockedView = presenter.view
        if let lockedView = lockedView {
            WorkspaceInteractionLock.acquire(lockedView)
        }
        var didFinish = false
        var failedOverlayPages: [Int] = []
        onToast("正在导出整本 PDF（共 \(pageCount) 页）…")

        func finishExport(success: Bool) {
            guard !didFinish else { return }
            didFinish = true
            pdfCtx.closePDF()
            self.isExportingAllPDF = false
            canvas.isSuspendedForExport = false
            if let lockedView = lockedView {
                WorkspaceInteractionLock.release(lockedView)
            }
            canvas.wakeDisplayLink()
            guard success else {
                try? FileManager.default.removeItem(at: directory)
                onError("整本 PDF 导出失败，请重试。")
                return
            }
            if !failedOverlayPages.isEmpty {
                let pagesText = failedOverlayPages.map(String.init).joined(separator: "、")
                onToast("已导出 PDF，但第 \(pagesText) 页卡片读取失败，部分卡片可能缺失。")
            }
            Self.shareFile(out, cleanupDirectory: directory, from: presenter, sourceView: sourceView, onError: onError)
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
            let rawOverlay: String?
            if !res.ok || res.ptr == nil {
                rawOverlay = nil
                if let ptr = res.ptr { sf_string_free(ptr) }
            } else {
                rawOverlay = String(cString: res.ptr!)
                sf_string_free(res.ptr)
            }
            DispatchQueue.global(qos: .userInitiated).async {
                var decoded = PageOverlay()
                var decodeFailed = false
                if let rawOverlay {
                    if rawOverlay != "{}" {
                        do {
                            decoded = try JSONDecoder().decode(PageOverlay.self, from: Data(rawOverlay.utf8))
                        } catch {
                            decodeFailed = true
                            NSLog("WorkspaceExportCoordinator: failed to decode overlay on page %d for notebook %@: %@", idx + 1, notebookId, error.localizedDescription)
                        }
                    }
                } else {
                    decodeFailed = true
                    NSLog("WorkspaceExportCoordinator: failed to read overlay on page %d for notebook %@", idx + 1, notebookId)
                }
                if let blobStore {
                    for hash in decoded.referencedAssetHashes() {
                        _ = blobStore.load(hash: hash)
                    }
                }
                let pageFormulas = decoded.cards.compactMap { card -> SFFormulaItem? in
                    if case .formula(let item) = card { return item }
                    return nil
                }
                let pageUnderInkCards = decoded.cards.compactMap { $0.underInkCard(blobStore: blobStore) }
                let pageCards = decoded.cards
                DispatchQueue.main.async {
                    guard isStillValid() else {
                        finishExport(success: false)
                        return
                    }
                    if decodeFailed {
                        failedOverlayPages.append(idx + 1)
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
                        pageFormulas: pageFormulas,
                        pageUnderInkCards: pageUnderInkCards,
                        darkMode: isDarkAppearance,
                        followSystemDark: followSystemDark
                    ) { cgImage in
                        guard let img = cgImage else {
                            onError("第 \(idx + 1) 页离屏渲染失败，已取消导出以避免空白页。")
                            finishExport(success: false)
                            return
                        }
                        pdfCtx.beginPDFPage(nil)
                        pdfCtx.draw(img, in: CGRect(origin: .zero, size: pageSize))
                        pdfCtx.saveGState()
                        pdfCtx.translateBy(x: 0, y: pageSize.height)
                        pdfCtx.scaleBy(x: 1, y: -1)
                        UIGraphicsPushContext(pdfCtx)
                        Self.drawOverlayCardsForPDF(pageCards)
                        UIGraphicsPopContext()
                        pdfCtx.restoreGState()
                        pdfCtx.endPDFPage()
                        exportPage(idx + 1)
                    }
                }
            }
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            exportPage(0)
        }
    }

    private static func drawOverlayCardsForPDF(_ cards: [OverlayCard]) {
        for card in cards {
            let rect = card.rect
            guard let ctx = UIGraphicsGetCurrentContext() else { return }
            ctx.saveGState()
            defer { ctx.restoreGState() }
            ctx.translateBy(x: rect.midX, y: rect.midY)
            ctx.rotate(by: card.radians)
            ctx.translateBy(x: -rect.midX, y: -rect.midY)
            switch card {
            case .formula:
                continue
            case .text(let t):
                if ((t.bgColorARGB >> 24) & 0xFF) > 0 {
                    SFDesignTokens.uiColor(argb: t.bgColorARGB).setFill()
                    UIBezierPath(roundedRect: rect, cornerRadius: 10).fill()
                }
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: t.fontSize),
                    .foregroundColor: SFDesignTokens.uiColor(argb: t.colorARGB)
                ]
                (t.text as NSString).draw(in: rect.insetBy(dx: 8, dy: 6), withAttributes: attrs)
            case .image, .geogebra:
                // Rendered under ink by FrameCompositor Pass 2b; skip to avoid double-draw.
                continue
            case .graph(let g):
                let gv = GraphViewportView(frame: CGRect(origin: .zero, size: rect.size))
                gv.apply(card: g)
                gv.drawCard(in: rect)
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

    private static func shareFile(
        _ fileURL: URL,
        cleanupDirectory: URL,
        from presenter: UIViewController,
        sourceView: UIView,
        onError: ((String) -> Void)? = nil
    ) {
        let cleanup = {
            DispatchQueue.global(qos: .utility).async {
                try? FileManager.default.removeItem(at: cleanupDirectory)
            }
        }
        guard presenter.viewIfLoaded?.window != nil, !presenter.isBeingDismissed else {
            cleanup()
            onError?("当前界面无法弹出分享面板，请重试。")
            return
        }
        var target: UIViewController = presenter
        while let next = target.presentedViewController, !next.isBeingDismissed {
            target = next
        }
        guard !target.isBeingDismissed, target.presentedViewController == nil else {
            cleanup()
            onError?("当前界面正在切换，无法弹出分享面板，请稍后重试。")
            return
        }
        let share = UIActivityViewController(activityItems: [fileURL], applicationActivities: nil)
        if let popover = share.popoverPresentationController {
            if sourceView.window != nil && sourceView.window === target.view.window {
                popover.sourceView = sourceView
                popover.sourceRect = sourceView.bounds
            } else {
                popover.sourceView = target.view
                popover.sourceRect = CGRect(x: target.view.bounds.midX, y: target.view.bounds.midY, width: 1, height: 1)
            }
        }
        share.completionWithItemsHandler = { _, _, _, _ in cleanup() }
        target.present(share, animated: true) {
            if share.presentingViewController == nil {
                cleanup()
                onError?("无法打开分享面板，请重试。")
            }
        }
    }
}
