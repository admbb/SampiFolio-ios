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

        var cacheKey: NSString {
            "v23|\(notebookId)|\(pageId)|\(revision)|\(widthPx)x\(heightPx)|\(String(resolvedPageARGB, radix: 16))|\(String(resolvedRuleARGB, radix: 16))|\(paperStyleRaw)|\(paperOpacity)" as NSString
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
    private var inFlight: [NSString: [((UIImage?) -> Void)]] = [:]
    private var cachedKeysByPage: [String: Set<NSString>] = [:]
    private var notebookRevisions: [String: Int] = [:]
    private var memoryObserver: NSObjectProtocol?

    init(costLimitBytes: Int = 64 * 1024 * 1024, blobStore: SFMediaBlobStore? = nil) {
        self.blobStore = blobStore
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
            paperOpacity: input.paperOpacity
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
                let store = self.blobStore
                cg.saveGState()
                cg.scaleBy(x: worldScale, y: worldScale)
                Self.drawCards(input.cards, blobStore: store, in: cg)
                cg.restoreGState()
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

    private static func drawCards(_ cards: [OverlayCard], blobStore: SFMediaBlobStore?, in ctx: CGContext) {
        for card in cards {
            let rect = card.rect
            switch card {
            case .text(let t):
                if ((t.bgColorARGB >> 24) & 0xFF) > 0 {
                    SFDesignTokens.uiColor(argb: t.bgColorARGB).setFill()
                    UIBezierPath(roundedRect: rect, cornerRadius: 10).fill()
                }
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: max(12, t.fontSize)),
                    .foregroundColor: SFDesignTokens.uiColor(argb: t.colorARGB)
                ]
                (t.text as NSString).draw(in: rect.insetBy(dx: 8, dy: 6), withAttributes: attrs)
            case .image(let item, let data):
                guard let resolved = blobStore?.resolve(assetHash: item.assetHash, fallbackInline: data) ?? (data.isEmpty ? nil : data),
                      let img = UIImage(data: resolved),
                      img.size.width > 0, img.size.height > 0 else { continue }
                let s = min(rect.width / img.size.width, rect.height / img.size.height)
                let dw = img.size.width * s
                let dh = img.size.height * s
                img.draw(in: CGRect(x: rect.midX - dw * 0.5, y: rect.midY - dh * 0.5, width: dw, height: dh))
            case .geogebra(let item, let data):
                guard let resolved = blobStore?.resolve(assetHash: item.assetHash, fallbackInline: data) ?? (data.isEmpty ? nil : data),
                      let img = UIImage(data: resolved),
                      img.size.width > 0, img.size.height > 0 else { continue }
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
