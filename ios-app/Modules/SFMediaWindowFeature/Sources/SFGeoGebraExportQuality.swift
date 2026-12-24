import Foundation

/// GeoGebra card raster export quality tiers (Task D §6.4), persisted under
/// `sf.geogebra.exportQuality` with a `.high` default.
///
/// Each tier drives two independent knobs:
/// - `exportScale(forDrawWidth:)` — the `getPNGBase64(scale, …)` scale passed to the
///   GeoGebra web engine when a card is exported.
/// - `maxLongEdgePx` / `maxByteBudget` — the downsampling budget applied by
///   `optimizeGeoGebraPreviewData` to keep every card under the 4 MB `PageOverlay` red line
///   while removing the lossy JPEG fallback entirely.
public enum SFGeoGebraExportQuality: Int, CaseIterable {
    case standard = 0
    case high = 1
    case ultra = 2

    public static let defaultsKey = "sf.geogebra.exportQuality"

    public var displayName: String {
        switch self {
        case .standard: return "标准"
        case .high: return "高清"
        case .ultra: return "超清"
        }
    }

    /// `getPNGBase64` scale. `.high` auto-bumps to `3.5` when the drawing area is narrower
    /// than 450 pt so small windows still export crisp lines.
    public func exportScale(forDrawWidth drawWidth: CGFloat) -> CGFloat {
        switch self {
        case .standard: return 2.0
        case .ultra: return 4.0
        case .high: return drawWidth < 450 ? 3.5 : 3.0
        }
    }

    /// Longest pixel edge the card preview is allowed to keep before proportional downsampling.
    public var maxLongEdgePx: Int {
        switch self {
        case .standard: return 1200
        case .high: return 2400
        case .ultra: return 3200
        }
    }

    /// Encoded preview byte budget (still safely below the 4_000_000-byte PageOverlay cap).
    public var maxByteBudget: Int {
        switch self {
        case .standard: return 600 * 1024          // 600 KB
        case .high: return 2 * 1024 * 1024         // 2.0 MB
        case .ultra: return 3_500_000              // 3.5 MB
        }
    }

    public static func loadPreferred(from defaults: UserDefaults = .standard) -> SFGeoGebraExportQuality {
        // `.standard` is rawValue 0, so `integer(forKey:)` alone would report `.standard` for a
        // missing key. Guard on object presence to honor the `.high` default instead.
        guard defaults.object(forKey: defaultsKey) != nil else { return .high }
        let raw = defaults.integer(forKey: defaultsKey)
        return SFGeoGebraExportQuality(rawValue: raw) ?? .high
    }

    public func savePreferred(to defaults: UserDefaults = .standard) {
        defaults.set(rawValue, forKey: Self.defaultsKey)
    }
}
