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
@MainActor
final class WorkspaceExportCoordinator {
    private(set) var isExportingAllPDF = false

    enum PageFormat: String { case pdf, png }

    private var pageRequest: UUID?
    private var pageEncoding: Operation?
    private let encodingQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "org.sampifolio.export.page"
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        return queue
    }()
    private var cancelBook = false

    func cancelPendingExports() {
        pageRequest = nil
        pageEncoding?.cancel()
        pageEncoding = nil
        if isExportingAllPDF { cancelBook = true }
    }

    func exportCurrentPage(
        format: PageFormat,
        notebookId: String,
        pageNumber: Int,
        from presenter: UIViewController,
        sourceView: UIView,
        onError: @escaping (String) -> Void,
        capture: (@escaping (UIImage?) -> Void) -> Void
    ) {
        guard WALNotebookStore.isSafeIdentifier(notebookId), pageNumber > 0 else {
            onError("笔记或页码无效，无法导出。")
            return
        }
        guard !isExportingAllPDF else { return }
        cancelPendingExports()
        let request = UUID()
        pageRequest = request
        capture { [weak self, weak presenter, weak sourceView] image in
            guard let self, self.pageRequest == request, self.pageEncoding == nil else { return }
            guard let image, image.size.width > 0, image.size.height > 0, image.cgImage != nil else {
                self.pageRequest = nil
                onError("无法导出当前页面。")
                return
            }
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let out = directory.appendingPathComponent("\(notebookId)-p\(pageNumber).\(format.rawValue)")
            let operation = BlockOperation()
            self.pageEncoding = operation
            operation.addExecutionBlock { [weak self, weak presenter, weak sourceView, weak operation] in
                guard operation?.isCancelled == false else { return }
                do {
                    guard let data = Self.encodePage(image, format: format), !data.isEmpty else {
                        throw CocoaError(.fileWriteUnknown)
                    }
                    guard operation?.isCancelled == false else { return }
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
                    try data.write(to: out, options: .atomic)
                    DispatchQueue.main.async { [weak self, weak presenter, weak sourceView] in
                        guard let self, self.pageRequest == request else { Self.cleanup(directory); return }
                        self.pageRequest = nil
                        self.pageEncoding = nil
                        guard let presenter, let sourceView else { Self.cleanup(directory); return }
                        Self.shareFile(out, cleanupDirectory: directory, from: presenter, sourceView: sourceView, onError: onError)
                    }
                } catch {
                    try? FileManager.default.removeItem(at: directory)
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.pageRequest == request else { return }
                        self.pageRequest = nil
                        self.pageEncoding = nil
                        onError("导出失败：\(error.localizedDescription)")
                    }
                }
            }
            self.encodingQueue.addOperation(operation)
        }
    }

    nonisolated static func encodePage(_ image: UIImage, format: PageFormat) -> Data? {
        guard let cg = image.cgImage, image.size.width > 0, image.size.height > 0 else { return nil }
        let srgb: UIImage
        if SFColorSpace.isSRGB(cg.colorSpace), cg.bitsPerComponent == 8 {
            srgb = image
        } else if let converted = SFColorSpace.convertImageToSRGB8(cg, opaque: false) {
            srgb = UIImage(cgImage: converted, scale: image.scale, orientation: image.imageOrientation)
        } else { return nil }
        switch format {
        case .png: return srgb.pngData()
        case .pdf:
            let bounds = CGRect(origin: .zero, size: srgb.size)
            return UIGraphicsPDFRenderer(bounds: bounds).pdfData { context in
                context.beginPage()
                srgb.draw(in: bounds)
            }
        }
    }

    nonisolated private static func cleanup(_ directory: URL) {
        DispatchQueue.global(qos: .utility).async {
            try? FileManager.default.removeItem(at: directory)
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
                                Self.cleanup(directory)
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
                    var target = presenter
                    while let next = target.presentedViewController, !next.isBeingDismissed {
                        target = next
                    }
                    guard target.viewIfLoaded?.window != nil, !target.isBeingDismissed,
                          target.presentedViewController == nil, !(target is UIActivityViewController) else {
                        onError("无法显示备份资源不完整提示，请稍后重试。")
                        return
                    }
                    target.present(alert, animated: true)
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
        let writer = WorkspacePDFWriter(notebookId: notebookId, pageCount: pageCount, pageSize: pageSize)
        cancelPendingExports()
        cancelBook = false
        isExportingAllPDF = true
        canvas.isSuspendedForExport = true
        let lockedView = presenter.view
        if let lockedView = lockedView {
            WorkspaceInteractionLock.acquire(lockedView)
        }
        var didFinish = false
        let hideGrid = UserDefaults.standard.bool(forKey: "sf.paper.hideGridInPdf.\(notebookId)")
        onToast("正在导出整本 PDF（共 \(pageCount) 页）…")

        @MainActor func valid() -> Bool {
            !self.cancelBook && isStillValid() && presenter.viewIfLoaded?.window != nil
        }

        @MainActor func finishExport(success: Bool, error: String? = nil) {
            guard !didFinish else { return }
            didFinish = true
            Task { @MainActor in
                let written = await writer.close(expectedPages: success ? pageCount : 0)
                let cancelled = self.cancelBook
                let share = written && valid()
                self.isExportingAllPDF = false
                canvas.isSuspendedForExport = false
                if let lockedView { WorkspaceInteractionLock.release(lockedView) }
                canvas.wakeDisplayLink()
                guard share else {
                    if written { await writer.discard() }
                    if !cancelled { onError(error ?? "整本 PDF 导出失败，请重试。") }
                    return
                }
                Self.shareFile(writer.url, cleanupDirectory: writer.directory, from: presenter, sourceView: sourceView, onError: onError)
            }
        }

        @MainActor func exportPage(_ idx: Int) {
            guard !didFinish, valid() else { finishExport(success: false); return }
            if idx >= pageCount {
                finishExport(success: true)
                return
            }
            let pIdx = UInt32(idx)
            var styleRaw: UInt8 = fallbackStyle.rawValue
            var opacityRaw: UInt8 = fallbackOpacity
            _ = sf_engine_page_paper_info(eng, pIdx, &styleRaw, &opacityRaw)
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
                let decoded: PageOverlay?
                if let rawOverlay {
                    decoded = rawOverlay == "{}" ? PageOverlay() : try? JSONDecoder().decode(PageOverlay.self, from: Data(rawOverlay.utf8))
                } else {
                    decoded = nil
                }
                // A missing tape mask could expose an answer in a shared document.
                guard let decoded, decoded.valid else {
                    DispatchQueue.main.async {
                        finishExport(success: false, error: "第 \(idx + 1) 页卡片读取失败，已取消导出。")
                    }
                    return
                }
                let pageFormulas = decoded.cards.compactMap { card -> SFFormulaItem? in
                    if case .formula(let item) = card { return item }
                    return nil
                }
                let pageUnderInkCards = decoded.cards.compactMap { $0.underInkCard(blobStore: blobStore) }
                let pageCards = decoded.cards
                DispatchQueue.main.async {
                    guard !didFinish, valid() else { finishExport(success: false); return }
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
                        guard !didFinish, valid() else { finishExport(success: false); return }
                        guard let img = cgImage else {
                            finishExport(success: false, error: "第 \(idx + 1) 页离屏渲染失败，已取消导出以避免空白页。")
                            return
                        }
                        // Keep UIKit graph drawing on main. Pass only the vector layer and
                        // Metal image to the writer, with backpressure before the next page.
                        let overlay = Self.overlayPDF(pageCards, size: pageSize)
                        Task { @MainActor in
                            guard valid(), await writer.append(img, overlay: overlay) else {
                                finishExport(success: false)
                                return
                            }
                            exportPage(idx + 1)
                        }
                    }
                }
            }
        }

        DispatchQueue.main.async { exportPage(0) }
    }

    static func overlayPDF(_ cards: [OverlayCard], size: CGSize) -> Data? {
        guard cards.contains(where: {
            switch $0 {
            case .text, .graph: return true
            case .tape(let mask): return !mask.revealed
            default: return false
            }
        }) else { return nil }
        return UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: size)).pdfData { context in
            context.beginPage()
            drawOverlayCardsForPDF(cards)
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
                    .font: SFFontCatalogStore.resolveFont(postScriptName: t.fontName, size: t.fontSize),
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
        guard !(target is UIActivityViewController), !target.isBeingDismissed, target.presentedViewController == nil else {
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
