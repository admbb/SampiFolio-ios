import Foundation
import CoreGraphics

/// Immutable render-input model for a raster "under-ink" card (`.geogebra` / `.image`).
///
/// These cards are composited by `FrameCompositor` in **Pass 2b** — above the paper
/// backdrop and PDF tiles, but **below** baked ink tiles, formula cards, and the live
/// stroke — so Apple Pencil can write directly on top of them.
///
/// The `contentKey` is stable across pure drag/scale gestures (only `worldRect` mutates),
/// so `UnderInkCardTextureCache` reuses the already-decoded `MTLTexture` every frame with
/// zero re-decode and zero flicker. It changes only when the underlying PNG bytes change
/// (e.g. after a GeoGebra edit re-export).
public struct SFUnderInkCard: Equatable {
    /// Stable identity, mirroring `SFGeoGebraCard.id` / `SFImageCard.id`.
    public let id: String
    /// World-space placement; the only field that mutates during drag / pinch.
    public var worldRect: CGRect
    public var rotationRadians: Float = 0
    /// PNG / JPEG payload backing the card (empty when externalized behind `imageDataProvider`).
    public let imageData: Data
    /// Optional lazy loader executed on the decode background queue (never on the main thread).
    public let imageDataProvider: (@Sendable () -> Data?)?
    /// Cache key. Two cards with the same key are treated as the same decoded texture.
    public let contentKey: String
    /// When `true` (GeoGebra cards), a white backdrop is filled behind the image during
    /// decode so transparent edges never leave a halo over the paper/PDF layer.
    public let opaqueBackdrop: Bool

    public init(
        id: String,
        worldRect: CGRect,
        imageData: Data,
        opaqueBackdrop: Bool = false,
        contentKey: String? = nil,
        imageDataProvider: (@Sendable () -> Data?)? = nil
    ) {
        self.id = id
        self.worldRect = worldRect
        self.imageData = imageData
        self.imageDataProvider = imageDataProvider
        self.opaqueBackdrop = opaqueBackdrop
        self.contentKey = contentKey ?? Self.fingerprint(id: id, data: imageData)
    }

    public func resolveImageData() -> Data? {
        if !imageData.isEmpty { return imageData }
        return imageDataProvider?()
    }

    public static func == (lhs: SFUnderInkCard, rhs: SFUnderInkCard) -> Bool {
        lhs.id == rhs.id
            && lhs.worldRect == rhs.worldRect
            && lhs.rotationRadians == rhs.rotationRadians
            && lhs.imageData == rhs.imageData
            && lhs.contentKey == rhs.contentKey
            && lhs.opaqueBackdrop == rhs.opaqueBackdrop
    }

    /// Deterministic, bounded content fingerprint: `id` + byte count + an FNV-1a over a
    /// 64-byte spread sample of the payload. O(64 + |id|) regardless of payload size, so
    /// rebuilding a card every drag frame never re-hashes a 4 MB GeoGebra preview. The
    /// spread sampling (rather than a prefix/suffix window) remains sensitive to edits
    /// anywhere inside a PNG/JPEG stream.
    public static func fingerprint(id: String, data: Data) -> String {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        func mix(_ byte: UInt8) {
            h = (h ^ UInt64(byte)) &* 0x0000_0100_0000_01B3
        }
        for b in id.utf8 { mix(b) }

        let n = data.count
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress, n > 0 else { return }
            let bytes = base.assumingMemoryBound(to: UInt8.self)
            let samples = 64
            if n <= samples {
                for i in 0..<n { mix(bytes[i]) }
            } else {
                for k in 0..<samples {
                    let idx = (k * (n - 1)) / (samples - 1)
                    mix(bytes[idx])
                }
            }
        }

        var count = UInt64(n)
        for _ in 0..<8 {
            mix(UInt8(count & 0xFF))
            count >>= 8
        }
        return "v1|" + String(h, radix: 16)
    }
}
