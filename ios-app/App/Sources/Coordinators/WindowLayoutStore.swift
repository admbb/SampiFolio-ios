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
              let x = dict["x"], let y = dict["y"], let w = dict["w"], let h = dict["h"],
              x.isFinite, y.isFinite, w.isFinite, h.isFinite else {
            return clamp(defaultFrame, within: bounds)
        }
        let raw = CGRect(x: x, y: y, width: w, height: h)
        return clamp(raw, within: bounds)
    }

    private static func clamp(_ rect: CGRect, within bounds: CGRect) -> CGRect {
        let usable = bounds.isNull || bounds.isEmpty
            || !bounds.origin.x.isFinite || !bounds.origin.y.isFinite
            || !bounds.width.isFinite || !bounds.height.isFinite
            ? CGRect(x: 0, y: 0, width: minWidth, height: minHeight)
            : bounds
        let padX = min(8, usable.width * 0.05)
        let padY = min(8, usable.height * 0.05)
        let maxW = max(0, usable.width - padX * 2)
        let maxH = max(0, usable.height - padY * 2)
        let effMinW = min(minWidth, maxW)
        let effMinH = min(minHeight, maxH)
        let rawW = rect.width.isFinite ? rect.width : effMinW
        let rawH = rect.height.isFinite ? rect.height : effMinH
        let w = min(maxW, max(effMinW, rawW))
        let h = min(maxH, max(effMinH, rawH))
        let minX = usable.minX + padX
        let maxX = max(minX, usable.maxX - w - padX)
        let minY = usable.minY + padY
        let maxY = max(minY, usable.maxY - h - padY)
        let rawX = rect.origin.x.isFinite ? rect.origin.x : minX
        let rawY = rect.origin.y.isFinite ? rect.origin.y : minY
        let x = min(max(minX, rawX), maxX)
        let y = min(max(minY, rawY), maxY)
        return CGRect(x: x, y: y, width: w, height: h)
    }
}
