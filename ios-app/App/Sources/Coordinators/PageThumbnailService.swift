import UIKit
import SFModel
import SFStorage
import SFUIKitDesign
import SFCalculatorFeature

/// Read-only, revision-gated page thumbnail renderer & bounded NSCache (V15 §23.2).
/// - Renders real paper style/theme OR optional PDF page image plus `OverlayCard` layers in order.
/// - Respects study tape occlusion (`revealed == false`) so answers never leak in previews.
/// - Never switches the main canvas, mutates camera state, or captures floating chrome.
@MainActor
final class PageThumbnailService {
    struct RequestKey: Equatable {
        let notebookId: String
        let pageId: String
        let revision: Int
        let widthPx: Int
        let heightPx: Int
        let resolvedPageARGB: UInt32
        let resolvedRuleARGB: UInt32
        let paperStyleRaw: UInt8
        let paperOpacity: UInt8

        let pdfPage: Int?
        let displayScale: CGFloat
        let isDarkAppearance: Bool

        var cacheKey: NSString {
            "v24|\(notebookId.utf8.count):\(notebookId)|\(pageId.utf8.count):\(pageId)|\(pdfPage ?? -1)|\(displayScale)|\(isDarkAppearance)|\(revision)|\(widthPx)x\(heightPx)|\(String(resolvedPageARGB, radix: 16))|\(String(resolvedRuleARGB, radix: 16))|\(paperStyleRaw)|\(paperOpacity)" as NSString
        }
    }

    struct SnapshotInput {
        let notebookId: String
        let pageId: String
        let pageIndex: Int
        let revision: Int
        let paperStyle: SFPaperStyle
        let paperTheme: SFPaperTheme
        let paperOpacity: UInt8
        let cards: [OverlayCard]
        let hasPDF: Bool
        let targetSize: CGSize
        let displayScale: CGFloat
        let isDarkAppearance: Bool
        let followSystemDark: Bool

        init(
            notebookId: String,
            pageId: String,
            pageIndex: Int,
            revision: Int,
            paperStyle: SFPaperStyle,
            paperTheme: SFPaperTheme,
            paperOpacity: UInt8,
            cards: [OverlayCard],
            hasPDF: Bool,
            targetSize: CGSize,
            displayScale: CGFloat,
            isDarkAppearance: Bool = false,
            followSystemDark: Bool = SFPaperAppearance.followSystemDark()
        ) {
            self.notebookId = notebookId
            self.pageId = pageId
            self.pageIndex = pageIndex
            self.revision = revision
            self.paperStyle = paperStyle
            self.paperTheme = paperTheme
            self.paperOpacity = paperOpacity
            self.cards = cards
            self.hasPDF = hasPDF
            self.targetSize = targetSize
            self.displayScale = displayScale
            self.isDarkAppearance = isDarkAppearance
            self.followSystemDark = followSystemDark
        }
    }

    private let cache = NSCache<NSString, UIImage>()
    private let blobStore: SFMediaBlobStore?
    private struct Page: Hashable {
        let notebook: String
        let id: String
    }

    private final class Flight {
        let page: Page
        var callbacks: [(UIImage?) -> Void] = []
        var decoding: Operation?
        var started = false
        init(page: Page) { self.page = page }
    }

    private var inFlight: [NSString: Flight] = [:]
    // Old cache entries are unreachable after revision changes and remain bounded
    // by NSCache. Do not maintain a second, unbounded index of evicted images.
    private var revisions: [Page: Int] = [:]
    private var notebookRevisions: [String: Int] = [:]
    nonisolated(unsafe) private var memoryObserver: NSObjectProtocol?

    init(costLimitBytes: Int = 64 * 1024 * 1024, blobStore: SFMediaBlobStore? = nil) {
        self.blobStore = blobStore
        cache.totalCostLimit = max(1, costLimitBytes)
        cache.countLimit = 256
        memoryObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.clearAll()
            }
        }
    }

    deinit {
        if let memoryObserver { NotificationCenter.default.removeObserver(memoryObserver) }
    }

    func revision(for notebookId: String, pageId: String) -> Int {
        let page = Page(notebook: notebookId, id: pageId)
        return (notebookRevisions[notebookId] ?? 0) &+ (revisions[page] ?? 0)
    }

    func invalidate(notebookId: String, pageId: String) {
        let page = Page(notebook: notebookId, id: pageId)
        revisions[page, default: 0] &+= 1
        cancel { $0 == page }
    }

    func invalidateNotebook(_ notebookId: String) {
        notebookRevisions[notebookId, default: 0] &+= 1
        cancel { $0.notebook == notebookId }
    }

    func clearAll() {
        cache.removeAllObjects()
        cancel { _ in true }
    }

    private func cancel(where matches: (Page) -> Bool) {
        // Detach the entire batch first. A completion can synchronously request a replacement.
        let cancelled = inFlight.filter { matches($0.value.page) }
        for (key, flight) in cancelled {
            inFlight[key] = nil
            flight.decoding?.cancel()
        }
        for flight in cancelled.values {
            for callback in flight.callbacks { callback(nil) }
        }
    }

    func requestThumbnail(
        input: SnapshotInput,
        pdfProvider: ((Int, CGFloat, @escaping (UIImage?) -> Void) -> Void)?,
        completion: @escaping (RequestKey, UIImage?) -> Void
    ) {
        let scale = input.displayScale.isFinite ? max(1, min(3, input.displayScale)) : 1
        let wPx = Int(exactly: (input.targetSize.width * scale).rounded()) ?? 0
        let hPx = Int(exactly: (input.targetSize.height * scale).rounded()) ?? 0
        let resolvedColors = input.paperTheme.resolvedColors(
            darkMode: input.isDarkAppearance,
            followSystemDark: input.followSystemDark
        )
        let key = RequestKey(
            notebookId: input.notebookId,
            pageId: input.pageId,
            revision: input.revision,
            widthPx: wPx,
            heightPx: hPx,
            resolvedPageARGB: resolvedColors.page,
            resolvedRuleARGB: resolvedColors.rule,
            paperStyleRaw: input.paperStyle.rawValue,
            paperOpacity: input.paperOpacity,
            pdfPage: input.hasPDF ? input.pageIndex : nil,
            displayScale: scale,
            isDarkAppearance: input.isDarkAppearance
        )
        guard (1...2048).contains(wPx), (1...2048).contains(hPx), input.pageIndex >= 0,
              input.revision == revision(for: input.notebookId, pageId: input.pageId) else {
            completion(key, nil)
            return
        }
        let nsKey = key.cacheKey
        if let hit = cache.object(forKey: nsKey) {
            completion(key, hit)
            return
        }
        if let flight = inFlight[nsKey] {
            flight.callbacks.append { completion(key, $0) }
            return
        }
        let flight = Flight(page: Page(notebook: input.notebookId, id: input.pageId))
        flight.callbacks.append { completion(key, $0) }
        inFlight[nsKey] = flight

        let draw: (UIImage?, [Int: UIImage]) -> Void = { [weak self, weak flight] pdfImage, media in
            guard let self, let flight, self.inFlight[nsKey] === flight else { return }
            let size = input.targetSize
            let rendered = SFDesignTokens.renderSRGBImage(size: size, scale: scale, opaque: true) { cg in
                Self.drawPaper(
                    in: CGRect(origin: .zero, size: size),
                    style: input.paperStyle,
                    theme: input.paperTheme,
                    opacity: input.paperOpacity,
                    isDarkAppearance: input.isDarkAppearance,
                    followSystemDark: input.followSystemDark,
                    context: cg
                )
                if let pdfImage, pdfImage.size.width > 0, pdfImage.size.height > 0 {
                    let s = min(size.width / pdfImage.size.width, size.height / pdfImage.size.height)
                    let dw = pdfImage.size.width * s
                    let dh = pdfImage.size.height * s
                    pdfImage.draw(in: CGRect(x: (size.width - dw) * 0.5, y: (size.height - dh) * 0.5, width: dw, height: dh))
                }
                let worldScale = min(size.width / 1190.0, size.height / 1684.0)
                cg.saveGState()
                cg.scaleBy(x: worldScale, y: worldScale)
                Self.drawCards(input.cards, media: media, in: cg)
                cg.restoreGState()
            }
            self.inFlight[nsKey] = nil
            if let rendered, !input.hasPDF || pdfImage != nil {
                self.cache.setObject(rendered, forKey: nsKey, cost: wPx * hPx * 4)
            }
            for callback in flight.callbacks {
                let valid = input.revision == self.revision(for: input.notebookId, pageId: input.pageId)
                callback(valid ? rendered : nil)
            }
        }

        let renderWithPDF: (UIImage?) -> Void = { [weak self, weak flight] pdfImage in
            guard let self, let flight, self.inFlight[nsKey] === flight, !flight.started else { return }
            flight.started = true
            let indices = input.cards.indices.filter { index in
                switch input.cards[index] {
                case .image, .geogebra: return true
                default: return false
                }
            }
            guard !indices.isEmpty else { draw(pdfImage, [:]); return }
            let store = self.blobStore
            let operation = BlockOperation()
            flight.decoding = operation
            operation.addExecutionBlock { [weak operation] in
                var media: [Int: UIImage] = [:]
                let ratio = min(CGFloat(wPx) / 1190, CGFloat(hPx) / 1684)
                // Bound the total decoded area even for a page full of overlapping images.
                let limit = sqrt(4_194_304 / CGFloat(indices.count))
                for index in indices {
                    guard operation?.isCancelled == false else { return }
                    let card = input.cards[index]
                    let dimension = min(limit.rounded(.down), ceil(max(card.rect.width, card.rect.height) * ratio))
                    guard let pixels = Int(exactly: dimension), pixels > 0 else { continue }
                    media[index] = autoreleasepool {
                        ThumbnailMedia.decode(card, store: store, maxPixelSize: pixels)
                    }
                }
                let images = media
                DispatchQueue.main.async { draw(pdfImage, images) }
            }
            ThumbnailMedia.queue.addOperation(operation)
        }

        if input.hasPDF, let pdfProvider {
            let maxDim = CGFloat(max(wPx, hPx))
            pdfProvider(input.pageIndex, maxDim) { [weak self] pdfImg in
                Task { @MainActor [weak self] in
                    guard self != nil else { return }
                    renderWithPDF(pdfImg)
                }
            }
        } else {
            renderWithPDF(nil)
        }
    }

    static func paperBackgroundColor(
        for theme: SFPaperTheme,
        darkMode: Bool = false,
        followSystemDark: Bool = false
    ) -> UIColor {
        let resolved = theme.resolvedColors(darkMode: darkMode, followSystemDark: followSystemDark)
        return SFDesignTokens.uiColor(argb: resolved.page, forceOpaque: true)
    }

    private static func drawPaper(
        in rect: CGRect,
        style: SFPaperStyle,
        theme: SFPaperTheme,
        opacity: UInt8,
        isDarkAppearance: Bool,
        followSystemDark: Bool,
        context: CGContext
    ) {
        let resolved = theme.resolvedColors(darkMode: isDarkAppearance, followSystemDark: followSystemDark)
        SFDesignTokens.uiColor(argb: resolved.page, forceOpaque: true).setFill()
        context.fill(rect)
        let ruleTuple = SFColorUtil.rgbaTuple(argb: resolved.rule)
        // Match Compositor.metal: paper_opacity * rule.a (each counted exactly once).
        let effectiveAlpha = CGFloat(min(100, opacity)) / 100.0 * CGFloat(ruleTuple.3)
        guard effectiveAlpha > 0.005, style != .blank else { return }
        let ruleColor = SFDesignTokens.uiColor(argb: resolved.rule, forceOpaque: true).withAlphaComponent(effectiveAlpha)
        context.setStrokeColor(ruleColor.cgColor)
        context.setFillColor(ruleColor.cgColor)
        context.setLineWidth(0.5)
        let step = max(6, rect.width / 14)

        switch style {
        case .blank:
            break
        case .lined, .cornell:
            var y = step
            while y < rect.height {
                context.move(to: CGPoint(x: 0, y: y))
                context.addLine(to: CGPoint(x: rect.width, y: y))
                y += step
            }
            if style == .cornell {
                let marginX = rect.width * 0.25
                context.move(to: CGPoint(x: marginX, y: 0))
                context.addLine(to: CGPoint(x: marginX, y: rect.height))
            }
            context.strokePath()
        case .dot:
            var y = step
            while y < rect.height {
                var x = step
                while x < rect.width {
                    context.fillEllipse(in: CGRect(x: x - 0.6, y: y - 0.6, width: 1.2, height: 1.2))
                    x += step
                }
                y += step
            }
        default:
            var x = step
            while x < rect.width {
                context.move(to: CGPoint(x: x, y: 0))
                context.addLine(to: CGPoint(x: x, y: rect.height))
                x += step
            }
            var y = step
            while y < rect.height {
                context.move(to: CGPoint(x: 0, y: y))
                context.addLine(to: CGPoint(x: rect.width, y: y))
                y += step
            }
            context.strokePath()
        }
    }

    private static func drawCards(_ cards: [OverlayCard], media: [Int: UIImage], in ctx: CGContext) {
        for (index, card) in cards.enumerated() {
            let rect = card.rect
            ctx.saveGState()
            defer { ctx.restoreGState() }
            ctx.translateBy(x: rect.midX, y: rect.midY)
            ctx.rotate(by: card.radians)
            ctx.translateBy(x: -rect.midX, y: -rect.midY)
            switch card {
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
                guard let img = media[index], img.size.width > 0, img.size.height > 0 else { continue }
                let s = min(rect.width / img.size.width, rect.height / img.size.height)
                let dw = img.size.width * s
                let dh = img.size.height * s
                img.draw(in: CGRect(x: rect.midX - dw * 0.5, y: rect.midY - dh * 0.5, width: dw, height: dh))
            case .graph(let g):
                let gv = GraphViewportView(frame: CGRect(origin: .zero, size: rect.size))
                gv.apply(card: g)
                gv.drawCard(in: rect)
            case .formula(let f):
                if ((f.bgColorARGB >> 24) & 0xFF) > 0 {
                    let path = UIBezierPath(roundedRect: rect, cornerRadius: 10)
                    SFDesignTokens.uiColor(argb: f.bgColorARGB).setFill()
                    path.fill()
                    SFDesignTokens.uiColor(argb: 0x140F172A).setStroke()
                    path.lineWidth = 0.5
                    path.stroke()
                }
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.monospacedSystemFont(ofSize: 22, weight: .medium),
                    .foregroundColor: ((f.bgColorARGB >> 24) & 0xFF) > 0
                        ? SFDesignTokens.uiColor(argb: f.tintARGB)
                        : UIColor.label
                ]
                (f.latex as NSString).draw(in: rect.insetBy(dx: 10, dy: 8), withAttributes: attrs)
            case .tape(let mask):
                if mask.revealed { continue }
                UIColor(red: 0.996, green: 0.875, blue: 0.560, alpha: 0.96).setFill()
                UIBezierPath(roundedRect: rect, cornerRadius: 10).fill()
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: 18, weight: .semibold),
                    .foregroundColor: UIColor(red: 0.45, green: 0.28, blue: 0.04, alpha: 1)
                ]
                let sz = (mask.label as NSString).size(withAttributes: attrs)
                (mask.label as NSString).draw(
                    at: CGPoint(x: rect.midX - sz.width * 0.5, y: rect.midY - sz.height * 0.5),
                    withAttributes: attrs
                )
            }
        }
    }
}
