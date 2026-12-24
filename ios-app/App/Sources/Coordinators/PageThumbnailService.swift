import UIKit
import SFModel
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

        var cacheKey: NSString {
            "\(notebookId)|\(pageId)|\(revision)|\(widthPx)x\(heightPx)" as NSString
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
    }

    private let cache = NSCache<NSString, UIImage>()
    private var inFlight: [NSString: [((UIImage?) -> Void)]] = [:]
    private var cachedKeysByPage: [String: Set<NSString>] = [:]
    private var notebookRevisions: [String: Int] = [:]
    private var memoryObserver: NSObjectProtocol?

    init(costLimitBytes: Int = 64 * 1024 * 1024) {
        cache.totalCostLimit = costLimitBytes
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
        notebookRevisions["\(notebookId)|\(pageId)"] ?? 0
    }

    func invalidate(notebookId: String, pageId: String) {
        let pageKey = "\(notebookId)|\(pageId)"
        notebookRevisions[pageKey] = (notebookRevisions[pageKey] ?? 0) + 1
        if let keys = cachedKeysByPage.removeValue(forKey: pageKey) {
            for k in keys { cache.removeObject(forKey: k) }
        }
    }

    func invalidateNotebook(_ notebookId: String) {
        let prefix = "\(notebookId)|"
        for key in Array(cachedKeysByPage.keys) where key.hasPrefix(prefix) {
            if let keys = cachedKeysByPage.removeValue(forKey: key) {
                for k in keys { cache.removeObject(forKey: k) }
            }
            notebookRevisions[key] = (notebookRevisions[key] ?? 0) + 1
        }
    }

    func clearAll() {
        cache.removeAllObjects()
        cachedKeysByPage.removeAll()
        inFlight.removeAll()
    }

    func requestThumbnail(
        input: SnapshotInput,
        pdfProvider: ((Int, CGFloat, @escaping (UIImage?) -> Void) -> Void)?,
        completion: @escaping (RequestKey, UIImage?) -> Void
    ) {
        let scale = max(1, min(3, input.displayScale))
        let wPx = max(1, Int((input.targetSize.width * scale).rounded()))
        let hPx = max(1, Int((input.targetSize.height * scale).rounded()))
        let key = RequestKey(
            notebookId: input.notebookId,
            pageId: input.pageId,
            revision: input.revision,
            widthPx: wPx,
            heightPx: hPx
        )
        let nsKey = key.cacheKey
        if let hit = cache.object(forKey: nsKey) {
            completion(key, hit)
            return
        }
        if inFlight[nsKey] != nil {
            inFlight[nsKey]?.append { img in completion(key, img) }
            return
        }
        inFlight[nsKey] = [{ img in completion(key, img) }]

        let finish: (UIImage?) -> Void = { [weak self] image in
            guard let self else { return }
            let callbacks = self.inFlight.removeValue(forKey: nsKey) ?? []
            if let image {
                let cost = Int(image.size.width * image.size.height * image.scale * image.scale * 4)
                self.cache.setObject(image, forKey: nsKey, cost: max(1, cost))
                let pageKey = "\(input.notebookId)|\(input.pageId)"
                self.cachedKeysByPage[pageKey, default: []].insert(nsKey)
            }
            for cb in callbacks { cb(image) }
        }

        let renderWithPDF: (UIImage?) -> Void = { pdfImage in
            let size = input.targetSize
            let format = UIGraphicsImageRendererFormat()
            format.scale = scale
            format.opaque = true
            let rendered = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
                Self.drawPaper(
                    in: CGRect(origin: .zero, size: size),
                    style: input.paperStyle,
                    theme: input.paperTheme,
                    opacity: input.paperOpacity,
                    context: ctx.cgContext
                )
                if let pdfImage, pdfImage.size.width > 0, pdfImage.size.height > 0 {
                    let s = min(size.width / pdfImage.size.width, size.height / pdfImage.size.height)
                    let dw = pdfImage.size.width * s
                    let dh = pdfImage.size.height * s
                    pdfImage.draw(in: CGRect(x: (size.width - dw) * 0.5, y: (size.height - dh) * 0.5, width: dw, height: dh))
                }
                let worldScale = min(size.width / 1190.0, size.height / 1684.0)
                ctx.cgContext.saveGState()
                ctx.cgContext.scaleBy(x: worldScale, y: worldScale)
                Self.drawCards(input.cards, in: ctx.cgContext)
                ctx.cgContext.restoreGState()
            }
            finish(rendered)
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

    static func paperBackgroundColor(for theme: SFPaperTheme) -> UIColor {
        switch theme {
        case .warmIvory: return UIColor(red: 0.992, green: 0.976, blue: 0.941, alpha: 1)
        case .pureWhite: return .white
        case .eyeGreen: return UIColor(red: 0.914, green: 0.957, blue: 0.918, alpha: 1)
        case .darkSlate: return UIColor(red: 0.118, green: 0.129, blue: 0.157, alpha: 1)
        case .blackboardGreen: return UIColor(red: 0.086, green: 0.212, blue: 0.161, alpha: 1)
        }
    }

    private static func drawPaper(
        in rect: CGRect,
        style: SFPaperStyle,
        theme: SFPaperTheme,
        opacity: UInt8,
        context: CGContext
    ) {
        paperBackgroundColor(for: theme).setFill()
        context.fill(rect)
        let alpha = CGFloat(min(100, opacity)) / 100.0 * (theme.isDark ? 0.22 : 0.34)
        guard alpha > 0.01, style != .blank else { return }
        let lineColor = (theme.isDark ? UIColor.white : UIColor(red: 0.40, green: 0.50, blue: 0.65, alpha: 1))
            .withAlphaComponent(alpha)
        context.setStrokeColor(lineColor.cgColor)
        context.setFillColor(lineColor.cgColor)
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

    private static func drawCards(_ cards: [OverlayCard], in ctx: CGContext) {
        for card in cards {
            let rect = card.rect
            switch card {
            case .text(let t):
                if ((t.bgColorARGB >> 24) & 0xFF) > 0 {
                    let bg = SFColorUtil.rgbaTuple(argb: t.bgColorARGB)
                    UIColor(red: CGFloat(bg.0), green: CGFloat(bg.1), blue: CGFloat(bg.2), alpha: CGFloat(bg.3)).setFill()
                    UIBezierPath(roundedRect: rect, cornerRadius: 10).fill()
                }
                let fg = SFColorUtil.rgbaTuple(argb: t.colorARGB)
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: max(12, t.fontSize)),
                    .foregroundColor: UIColor(red: CGFloat(fg.0), green: CGFloat(fg.1), blue: CGFloat(fg.2), alpha: CGFloat(fg.3))
                ]
                (t.text as NSString).draw(in: rect.insetBy(dx: 8, dy: 6), withAttributes: attrs)
            case .image(_, let data), .geogebra(_, let data):
                guard let img = UIImage(data: data), img.size.width > 0, img.size.height > 0 else { continue }
                let s = min(rect.width / img.size.width, rect.height / img.size.height)
                let dw = img.size.width * s
                let dh = img.size.height * s
                img.draw(in: CGRect(x: rect.midX - dw * 0.5, y: rect.midY - dh * 0.5, width: dw, height: dh))
            case .graph(let g):
                let size = CGSize(width: max(40, rect.width), height: max(40, rect.height))
                let gv = GraphViewportView(frame: CGRect(origin: .zero, size: size))
                gv.expressions = g.expressions
                gv.curveLabels = g.expressions.count > 1 ? g.expressions : g.expressions.first.map { ["f(x) = \($0)"] }
                let img = gv.renderOffscreen(size: size, scale: 2.0)
                img.draw(in: rect)
            case .formula(let f):
                if ((f.bgColorARGB >> 24) & 0xFF) > 0 {
                    let bg = SFColorUtil.rgbaTuple(argb: f.bgColorARGB)
                    let path = UIBezierPath(roundedRect: rect, cornerRadius: 10)
                    UIColor(red: CGFloat(bg.0), green: CGFloat(bg.1), blue: CGFloat(bg.2), alpha: CGFloat(bg.3)).setFill()
                    path.fill()
                    UIColor(red: 15.0 / 255.0, green: 23.0 / 255.0, blue: 42.0 / 255.0, alpha: 0.08).setStroke()
                    path.lineWidth = 0.5
                    path.stroke()
                }
                let fg = SFColorUtil.rgbaTuple(argb: f.tintARGB)
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.monospacedSystemFont(ofSize: 22, weight: .medium),
                    .foregroundColor: ((f.bgColorARGB >> 24) & 0xFF) > 0
                        ? UIColor(red: CGFloat(fg.0), green: CGFloat(fg.1), blue: CGFloat(fg.2), alpha: CGFloat(fg.3))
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
