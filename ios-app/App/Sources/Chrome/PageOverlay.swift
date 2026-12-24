import UIKit
import SFModel
import SFMetalRenderer

/// The page's sfOverlay payload. Images travel with the page in WAL and MathNote.
struct PageOverlay: Codable, Equatable {
    var androidExtras: String?
    var bookmarked = false
    var cards: [OverlayCard] = []

    var valid: Bool {
        cards.count <= 512 && cards.allSatisfy { card in
            let rect = card.rect
            guard abs(rect.origin.x) <= 1e8, abs(rect.origin.y) <= 1e8,
                  (1...8192).contains(rect.width), (1...8192).contains(rect.height) else { return false }
            switch card {
            case .text(let v): return (1...512).contains(v.fontSize)
            case .formula(let v): return (1...512).contains(v.fontSize)
            case .graph(let v): return v.expressions.count <= 32 && v.expressions.allSatisfy { $0.utf8.count <= 2048 }
            case .geogebra(let v, let data):
                return !v.ggbBase64.isEmpty
                    && v.ggbBase64.utf8.count <= 2_500_000
                    && !data.isEmpty
                    && data.count <= 4_000_000
            default: return true
            }
        }
    }
}

enum OverlayCard: Codable, Equatable {
    case text(SFTextCard)
    case image(SFImageCard, Data)
    case geogebra(SFGeoGebraCard, Data)
    case graph(SFGraphCard)
    case tape(SFTapeMask)
    case formula(SFFormulaItem)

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
            case .graph(var v): v.expressions = newValue.split(separator: ";").map(String.init); self = .graph(v)
            case .tape(var v): v.label = newValue; self = .tape(v)
            case .formula(var v): v.latex = newValue; self = .formula(v)
            }
        }
    }

    /// Maps a raster card (`.geogebra` / `.image`) to its Pass 2b render input.
    /// `.geogebra` gets an opaque white backdrop so its transparent edges never halo over
    /// paper/PDF; `.image` keeps its PNG alpha channel.
    var underInkCard: SFUnderInkCard? {
        switch self {
        case .geogebra(let v, let data):
            return SFUnderInkCard(id: v.id, worldRect: v.worldRect, imageData: data, opaqueBackdrop: true)
        case .image(let v, let data):
            return SFUnderInkCard(id: v.id, worldRect: v.worldRect, imageData: data, opaqueBackdrop: false)
        default:
            return nil
        }
    }
}
