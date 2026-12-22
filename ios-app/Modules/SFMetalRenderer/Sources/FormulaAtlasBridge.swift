import Foundation
import CoreGraphics
import CoreText
import Metal
import SFModel

/// Renders KaTeX Computer Modern `FormulaItem` cards into high-DPI Metal textures
/// keyed by zoom bucket so formulas composite inside the exact same Metal render pass
/// as paper, PDF tiles, baked ink tiles, and live strokes (zero drift).
///
/// Optimizations (P4 + P5):
/// - Byte-budgeted LRU cache (`maxEntries = 128`, `maxBytes = 64 MiB`).
/// - Async background rasterization with lock-guarded `inFlightKeys` deduplication so
///   pinch-zoom LOD upgrades never stall the 120Hz render thread or duplicate work.
public final class FormulaAtlasBridge {
    private struct CacheEntry {
        let texture: MTLTexture
        let scaleBucket: Int
        let byteSize: Int
        var lastUsedTick: UInt64
    }

    public let maxEntries: Int
    public let maxBytes: Int

    private let device: MTLDevice
    private let renderQueue = DispatchQueue(label: "com.sampifolio.formula.atlas", qos: .userInitiated)
    private var cache: [String: CacheEntry] = [:]
    private var inFlightKeys: Set<String> = []
    private var totalBytes: Int = 0
    private var tick: UInt64 = 0
    private let lock = NSLock()

    public init(
        device: MTLDevice,
        maxEntries: Int = 128,
        maxBytes: Int = 64 * 1024 * 1024
    ) {
        self.device = device
        self.maxEntries = max(16, maxEntries)
        self.maxBytes = max(4 * 1024 * 1024, maxBytes)
    }

    /// Returns a cached texture immediately when available.
    /// When `onReady` is supplied, missing or lower-LOD textures are rasterized asynchronously
    /// with in-flight deduplication so the 120Hz frame loop never blocks on CoreText/CGContext.
    public func texture(
        for item: SFFormulaItem,
        effectiveScale: CGFloat,
        onReady: (() -> Void)? = nil
    ) -> MTLTexture? {
        let bucket = max(1, min(4, Int(ceil(effectiveScale))))
        let flightKey = "\(item.id)@\(bucket)"

        lock.lock()
        tick &+= 1
        let existing = cache[item.id]
        if let hit = existing, hit.scaleBucket >= bucket {
            cache[item.id]?.lastUsedTick = tick
            lock.unlock()
            return hit.texture
        }
        if let hit = existing {
            cache[item.id]?.lastUsedTick = tick
        }

        if let onReady = onReady {
            let shouldStart = inFlightKeys.insert(flightKey).inserted
            lock.unlock()
            if shouldStart {
                renderQueue.async { [weak self] in
                    guard let self = self else { return }
                    let rendered = self.rasterize(item: item, bucket: bucket)
                    self.lock.lock()
                    self.inFlightKeys.remove(flightKey)
                    if let (tex, bytes) = rendered {
                        self.storeLocked(id: item.id, texture: tex, bucket: bucket, byteSize: bytes)
                    }
                    self.lock.unlock()
                    if rendered != nil {
                        onReady()
                    }
                }
            }
            // Return existing lower-LOD texture if present (zero blank flash during zoom upgrade).
            return existing?.texture
        }
        lock.unlock()

        // Synchronous fallback when no async callback is provided.
        guard let (tex, bytes) = rasterize(item: item, bucket: bucket) else {
            return existing?.texture
        }
        lock.lock()
        storeLocked(id: item.id, texture: tex, bucket: bucket, byteSize: bytes)
        lock.unlock()
        return tex
    }

    public func clear() {
        lock.lock()
        cache.removeAll()
        totalBytes = 0
        lock.unlock()
    }

    private func storeLocked(id: String, texture: MTLTexture, bucket: Int, byteSize: Int) {
        if let old = cache[id] {
            if old.scaleBucket > bucket {
                return
            }
            totalBytes -= old.byteSize
        }
        tick &+= 1
        cache[id] = CacheEntry(
            texture: texture,
            scaleBucket: bucket,
            byteSize: byteSize,
            lastUsedTick: tick
        )
        totalBytes += byteSize
        evictLocked()
    }

    private func evictLocked() {
        while cache.count > maxEntries || totalBytes > maxBytes {
            guard let oldest = cache.min(by: { $0.value.lastUsedTick < $1.value.lastUsedTick }) else {
                break
            }
            totalBytes -= oldest.value.byteSize
            cache.removeValue(forKey: oldest.key)
        }
    }

    private func rasterize(item: SFFormulaItem, bucket: Int) -> (MTLTexture, Int)? {
        let w = max(64, Int(ceil(item.worldRect.width * CGFloat(bucket))))
        let h = max(32, Int(ceil(item.worldRect.height * CGFloat(bucket))))
        let bytesPerRow = w * 4
        let byteSize = bytesPerRow * h
        var buffer = [UInt8](repeating: 0, count: byteSize)
        let colorSpace = CGColorSpaceCreateDeviceRGB()

        buffer.withUnsafeMutableBytes { raw in
            guard let ptr = raw.baseAddress,
                  let ctx = CGContext(
                    data: ptr,
                    width: w,
                    height: h,
                    bitsPerComponent: 8,
                    bytesPerRow: bytesPerRow,
                    space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else { return }

            ctx.scaleBy(x: CGFloat(bucket), y: CGFloat(bucket))
            let (r, g, b, a) = SFColorUtil.rgbaTuple(argb: item.tintARGB)
            let fontName = "KaTeX_Main-Regular"
            let font = CTFontCreateWithName(fontName as CFString, item.fontSize, nil)
            let attr: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(
                    red: CGFloat(r), green: CGFloat(g), blue: CGFloat(b), alpha: CGFloat(a)
                )
            ]
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: item.latex, attributes: attr))
            ctx.textPosition = CGPoint(x: 8, y: max(8, item.worldRect.height * 0.30))
            CTLineDraw(line, ctx)
        }

        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm, width: w, height: h, mipmapped: false
        )
        desc.usage = [.shaderRead]
        desc.storageMode = .shared
        guard let tex = device.makeTexture(descriptor: desc) else { return nil }
        buffer.withUnsafeBytes { raw in
            if let ptr = raw.baseAddress {
                tex.replace(
                    region: MTLRegionMake2D(0, 0, w, h),
                    mipmapLevel: 0,
                    withBytes: ptr,
                    bytesPerRow: bytesPerRow
                )
            }
        }
        return (tex, byteSize)
    }
}
