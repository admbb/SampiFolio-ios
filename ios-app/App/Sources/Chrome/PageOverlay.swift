import UIKit
import SFModel
import SFMetalRenderer
import SFStorage

/// The page's sfOverlay payload. Images reference external content-addressed blobs in
/// `sync-blobs/<sha256>` (with legacy inline `Data` fallback for backwards compatibility).
struct PageOverlay: Codable, Equatable {
    var androidExtras: String?
    var bookmarked = false
    var cards: [OverlayCard] = []

    var valid: Bool {
        cards.count <= 512 && cards.allSatisfy { card in
            let rect = card.rect
            guard card.rotationDegrees.isFinite, abs(rect.origin.x) <= 1e8, abs(rect.origin.y) <= 1e8,
                  (1...8192).contains(rect.width), (1...8192).contains(rect.height) else { return false }
            switch card {
            case .text(let v): return (1...512).contains(v.fontSize)
            case .formula(let v): return (1...512).contains(v.fontSize)
            case .graph(let v):
                for strings in [v.expressions, v.curveLabels ?? [], v.curveLatexLabels ?? []] {
                    guard strings.count <= 32, strings.allSatisfy({ $0.utf8.count <= 2048 }) else { return false }
                }
                if let indices = v.dashedCurveIndices {
                    guard indices.count <= 32, indices.allSatisfy({ v.expressions.indices.contains($0) }) else { return false }
                }
                if let shade = v.shadedIntegral {
                    guard shade.a.isFinite, shade.b.isFinite, (shade.b - shade.a).isFinite,
                          shade.expression.utf8.count <= 2048 else { return false }
                }
                return v.viewport?.isValid ?? true
            case .image(let v, let data):
                if let h = v.assetHash {
                    return SFMediaBlobStore.isValidHash(h) && data.count <= SFMediaBlobStore.maxBlobBytes
                }
                return data.count <= SFMediaBlobStore.maxBlobBytes
            case .geogebra(let v, let data):
                let hasValidInline = !data.isEmpty && data.count <= SFMediaBlobStore.maxBlobBytes
                let hasValidHash = v.assetHash.map(SFMediaBlobStore.isValidHash) == true
                let modelValid = v.ggbBase64.isEmpty
                    ? v.ggbAssetHash.map(SFMediaBlobStore.isValidHash) == true
                    : v.ggbBase64.utf8.count <= 2_500_000
                return modelValid && (hasValidInline || hasValidHash)
            default: return true
            }
        }
    }

    /// Returns deduplicated lowercase SHA-256 hashes referenced by externalized media cards on this page.
    func referencedAssetHashes() -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for card in cards {
            let candidate: String?
            switch card {
            case .image(let v, _): candidate = v.assetHash
            case .geogebra(let v, _):
                candidate = v.assetHash
                if let h = v.ggbAssetHash?.lowercased(), SFMediaBlobStore.isValidHash(h), seen.insert(h).inserted {
                    result.append(h)
                }
            default: candidate = nil
            }
            if let raw = candidate?.lowercased(),
               SFMediaBlobStore.isValidHash(raw),
               seen.insert(raw).inserted {
                result.append(raw)
            }
        }
        return result
    }
}

enum OverlayCard: Codable, Equatable {
    case text(SFTextCard)
    case image(SFImageCard, Data)
    case geogebra(SFGeoGebraCard, Data)
    case graph(SFGraphCard)
    case tape(SFTapeMask)
    case formula(SFFormulaItem)

    var rotationDegrees: Double {
        get {
            switch self {
            case .image(let v, _): return v.rotationDegrees
            case .geogebra(let v, _): return v.rotationDegrees
            case .graph(let v): return v.rotationDegrees
            case .text(let v): return v.rotationDegrees
            case .formula(let v): return v.rotationDegrees
            case .tape(let v): return v.rotationDegrees
            }
        }
        set {
            switch self {
            case .image(var v, let d): v.rotationDegrees = newValue; self = .image(v, d)
            case .geogebra(var v, let d): v.rotationDegrees = newValue; self = .geogebra(v, d)
            case .graph(var v): v.rotationDegrees = newValue; self = .graph(v)
            case .text(var v): v.rotationDegrees = newValue; self = .text(v)
            case .formula(var v): v.rotationDegrees = newValue; self = .formula(v)
            case .tape(var v): v.rotationDegrees = newValue; self = .tape(v)
            }
        }
    }

    var radians: CGFloat { CGFloat(rotationDegrees) * .pi / 180 }

    func croppedImage(_ result: SFImageCrop.Result) -> OverlayCard? {
        guard case .image(var card, _) = self else { return nil }
        let rect = SFImageCrop.map(result.rect, into: card.worldRect)
        guard rect.width >= 1, rect.height >= 1 else { return nil }
        let delta = CGPoint(x: rect.midX - card.worldRect.midX, y: rect.midY - card.worldRect.midY)
        let rotated = delta.applying(CGAffineTransform(rotationAngle: radians))
        card.worldRect = rect.offsetBy(dx: rotated.x - delta.x, dy: rotated.y - delta.y)
        card.assetHash = nil
        card.assetByteCount = nil
        card.fileName = (card.fileName as NSString).deletingPathExtension + "." + result.suffix
        // A crop changes the bitmap, so the original SVG no longer describes it.
        card.pythonSVG = nil
        return .image(card, result.data)
    }

    var canCopy: Bool {
        if case .tape = self { return false }
        return true
    }

    var cardID: String {
        switch self {
        case .text(let v): return v.id
        case .image(let v, _): return v.id
        case .geogebra(let v, _): return v.id
        case .graph(let v): return v.id
        case .tape(let v): return v.id
        case .formula(let v): return v.id
        }
    }

    var pythonSource: String? {
        switch self {
        case .formula(let item): return item.pythonSource
        case .image(let item, _): return item.pythonSource
        default: return nil
        }
    }

    var supportsDoubleTapEdit: Bool {
        if case .formula = self { return true }
        if case .text = self { return true }
        return pythonSource != nil
    }

    var rect: CGRect {
        get {
            switch self {
            case .text(let v): return v.worldRect
            case .image(let v, _): return v.worldRect
            case .geogebra(let v, _): return v.worldRect
            case .graph(let v): return v.worldRect
            case .tape(let v): return v.worldRect
            case .formula(let v): return v.worldRect
            }
        }
        set {
            switch self {
            case .text(var v):
                v.fontSize = min(512, max(1, v.fontSize * newValue.width / v.worldRect.width))
                v.worldRect = newValue
                self = .text(v)
            case .image(var v, let data): v.worldRect = newValue; self = .image(v, data)
            case .geogebra(var v, let data): v.worldRect = newValue; self = .geogebra(v, data)
            case .graph(var v): v.worldRect = newValue; self = .graph(v)
            case .tape(var v): v.worldRect = newValue; self = .tape(v)
            case .formula(var v):
                v.fontSize = min(512, max(1, v.fontSize * newValue.width / v.worldRect.width))
                v.worldRect = newValue
                self = .formula(v)
            }
        }
    }

    /// Limit one scale factor, keeping the center and aspect ratio even for legacy thin cards.
    func scaledRect(by factor: CGFloat) -> CGRect {
        let old = rect
        guard factor.isFinite, factor > 0, !old.isEmpty else { return old }
        let minimum = min(1, 20 / min(old.width, old.height))
        let maximum = 8192 / max(old.width, old.height)
        let scale = min(maximum, max(minimum, factor))
        let width = old.width * scale
        let height = old.height * scale
        return CGRect(x: old.midX - width / 2, y: old.midY - height / 2, width: width, height: height)
    }

    var content: String {
        get {
            switch self {
            case .text(let v): return v.text
            case .image(let v, _): return v.caption
            case .geogebra(let v, _): return v.title
            case .graph(let v): return v.expressions.joined(separator: ";")
            case .tape(let v): return v.label
            case .formula(let v): return v.latex
            }
        }
        set {
            switch self {
            case .text(var v): v.text = newValue; self = .text(v)
            case .image(var v, let data): v.caption = newValue; self = .image(v, data)
            case .geogebra(var v, let data): v.title = newValue; self = .geogebra(v, data)
            case .graph(var v):
                guard newValue != v.expressions.joined(separator: ";") else { return }
                let expressions = newValue.split(separator: ";")
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                guard expressions != v.expressions else { return }
                // A manually replaced function no longer describes the saved calculus result.
                v.expressions = expressions
                v.title = expressions.joined(separator: "; ")
                v.curveLabels = nil
                v.curveLatexLabels = nil
                v.dashedCurveIndices = nil
                v.shadedIntegral = nil
                self = .graph(v)
            case .tape(var v): v.label = newValue; self = .tape(v)
            case .formula(var v): v.latex = newValue; self = .formula(v)
            }
        }
    }

    /// Maps a raster card (`.geogebra` / `.image`) to its Pass 2b render input.
    /// `.geogebra` gets an opaque white backdrop so its transparent edges never halo over
    /// paper/PDF; `.image` keeps its PNG alpha channel. Externalized cards defer disk I/O
    /// to `UnderInkCardTextureCache`'s background decode queue.
    func underInkCard(blobStore: SFMediaBlobStore?) -> SFUnderInkCard? {
        var card = rasterCard(blobStore: blobStore)
        card?.rotationRadians = Float(radians)
        return card
    }

    private func rasterCard(blobStore: SFMediaBlobStore?) -> SFUnderInkCard? {
        switch self {
        case .geogebra(let v, let data):
            if !data.isEmpty {
                return SFUnderInkCard(id: v.id, worldRect: v.worldRect, imageData: data, opaqueBackdrop: true)
            }
            if let hash = v.assetHash?.lowercased(), SFMediaBlobStore.isValidHash(hash) {
                return SFUnderInkCard(
                    id: v.id,
                    worldRect: v.worldRect,
                    imageData: Data(),
                    opaqueBackdrop: true,
                    contentKey: "blob|\(hash)|1",
                    imageDataProvider: { [weak blobStore] in blobStore?.load(hash: hash) }
                )
            }
            return nil
        case .image(let v, let data):
            if !data.isEmpty {
                return SFUnderInkCard(id: v.id, worldRect: v.worldRect, imageData: data, opaqueBackdrop: false)
            }
            if let hash = v.assetHash?.lowercased(), SFMediaBlobStore.isValidHash(hash) {
                return SFUnderInkCard(
                    id: v.id,
                    worldRect: v.worldRect,
                    imageData: Data(),
                    opaqueBackdrop: false,
                    contentKey: "blob|\(hash)|0",
                    imageDataProvider: { [weak blobStore] in blobStore?.load(hash: hash) }
                )
            }
            return nil
        default:
            return nil
        }
    }

    var underInkCard: SFUnderInkCard? {
        underInkCard(blobStore: nil)
    }
}
