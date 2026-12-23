import UIKit

/// Persists floating tool window frames (`geogebra`, `scientificCalc`, `refPDF`, `video`)
/// in `UserDefaults`, safely clamped inside the visible safe area when restored.
enum WindowLayoutStore {
    private static let keyPrefix = "sf.windowLayout."
    private static let minWidth: CGFloat = 280
    private static let minHeight: CGFloat = 220

    static func save(_ frame: CGRect, key: String) {
        guard frame.width.isFinite, frame.height.isFinite,
              frame.origin.x.isFinite, frame.origin.y.isFinite,
              frame.width >= 120, frame.height >= 120 else { return }
        let dict: [String: Double] = [
            "x": Double(frame.origin.x),
            "y": Double(frame.origin.y),
            "w": Double(frame.size.width),
            "h": Double(frame.size.height)
        ]
        UserDefaults.standard.set(dict, forKey: keyPrefix + key)
    }

    static func load(key: String, defaultFrame: CGRect, within bounds: CGRect) -> CGRect {
        guard let dict = UserDefaults.standard.dictionary(forKey: keyPrefix + key) as? [String: Double],
              let x = dict["x"], let y = dict["y"], let w = dict["w"], let h = dict["h"] else {
            return clamp(defaultFrame, within: bounds)
        }
        let raw = CGRect(x: x, y: y, width: w, height: h)
        return clamp(raw, within: bounds)
    }

    private static func clamp(_ rect: CGRect, within bounds: CGRect) -> CGRect {
        let usable = bounds.width > minWidth && bounds.height > minHeight
            ? bounds
            : CGRect(x: 0, y: 0, width: max(minWidth, bounds.width), height: max(minHeight, bounds.height))
        let w = min(usable.width - 16, max(minWidth, rect.width))
        let h = min(usable.height - 16, max(minHeight, rect.height))
        let x = min(max(usable.minX + 8, rect.origin.x), usable.maxX - w - 8)
        let y = min(max(usable.minY + 8, rect.origin.y), usable.maxY - h - 8)
        return CGRect(x: x, y: y, width: max(minWidth, w), height: max(minHeight, h))
    }
}
