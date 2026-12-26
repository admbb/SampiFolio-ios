import Foundation
import CoreGraphics
import ImageIO
import Metal
import SFModel

/// Byte-budgeted LRU cache of decoded card textures for `FrameCompositor` Pass 2b.
///
/// Follows the same pattern as `FormulaAtlasBridge`:
/// - `NSLock`-guarded dictionary keyed by `SFUnderInkCard.contentKey`.
/// - Strict V23 sRGB decode via `SFColorSpace.makeSRGBContext` + `.premultipliedLast`
///   into an `.rgba8Unorm` `MTLTexture` (matching `tile_quad_fs` sampling).
/// - Async decode on a background serial queue for the live 120 Hz path (`requestEntry`),
///   with in-flight deduplication and generation guards for `clear()`.
/// - Synchronous decode (`entrySync`) for export / thumbnail / OCR paths.
///
/// A drag/scale gesture only mutates `worldRect`, never `contentKey`, so the already-decoded
/// texture is reused every frame and `FrameCompositor` merely updates the draw quad's
/// `world_rect` — zero re-decode, zero flicker.
public final class UnderInkCardTextureCache {
    /// Decoded result handed back to the compositor.
    public struct Entry {
        public let texture: MTLTexture
        public let naturalSize: CGSize
    }

    private struct CacheEntry {
        let texture: MTLTexture
        let naturalSize: CGSize
        let byteSize: Int
        var lastUsedTick: UInt64
    }

    public let maxEntries: Int
    public let maxBytes: Int
    /// Long-edge cap for a single texture; larger images are aspect-scaled down on decode.
    public let maxDimension: Int

    private let device: MTLDevice
    private let decodeQueue = DispatchQueue(label: "com.sampifolio.ipad.underink.decode", qos: .userInitiated)
    private var cache: [String: CacheEntry] = [:]
    private var inFlightKeys: Set<String> = []
    private var failedKeys = Set<String>()
    private var totalBytes = 0
    private var tick: UInt64 = 0
    private var generation: UInt64 = 0
    private let lock = NSLock()

    public init(
        device: MTLDevice,
        maxEntries: Int = 32,
        maxBytes: Int = 64 * 1024 * 1024,
        maxDimension: Int = 2048
    ) {
        self.device = device
        self.maxEntries = max(8, maxEntries)
        self.maxBytes = max(4 * 1024 * 1024, maxBytes)
        self.maxDimension = min(8192, max(64, maxDimension))
    }

    /// Live render path. Returns the cached texture immediately on a hit; on a miss it kicks
    /// off an async decode (deduplicated) and returns `nil`, then invokes `onReady` on the
    /// main thread once the texture is stored so the caller can wake the display link.
    public func requestEntry(for card: SFUnderInkCard, onReady: @escaping () -> Void) -> Entry? {
        let key = card.contentKey

        lock.lock()
        tick &+= 1
        if let hit = cache[key] {
            cache[key]?.lastUsedTick = tick
            lock.unlock()
            return Entry(texture: hit.texture, naturalSize: hit.naturalSize)
        }
        if failedKeys.contains(key) { lock.unlock(); return nil }
        let isNew = !inFlightKeys.contains(key)
        if isNew { inFlightKeys.insert(key) }
        let snapshot = generation
        lock.unlock()

        guard isNew else { return nil }

        let inlineData = card.imageData
        let provider = card.imageDataProvider
        let opaque = card.opaqueBackdrop
        decodeQueue.async { [weak self] in
            guard let self = self else { return }
            let resolvedData = !inlineData.isEmpty ? inlineData : (provider?() ?? Data())
            let made = resolvedData.isEmpty ? nil : self.makeTexture(from: resolvedData, opaqueBackdrop: opaque)

            self.lock.lock()
            let stillCurrent = self.generation == snapshot
            if stillCurrent {
                self.inFlightKeys.remove(key)
                if let made = made {
                    self.storeLocked(key: key, texture: made.texture, naturalSize: made.naturalSize, byteSize: made.byteSize)
                } else {
                    if self.failedKeys.count >= self.maxEntries { self.failedKeys.removeAll(keepingCapacity: true) }
                    self.failedKeys.insert(key)
                }
            }
            self.lock.unlock()
            if stillCurrent && made != nil { DispatchQueue.main.async(execute: onReady) }
        }
        return nil
    }

    /// Synchronous path for export / thumbnail / OCR captures. Decodes on the calling thread
    /// when uncached, guaranteeing no blank card is composited into an offline render.
    public func entrySync(for card: SFUnderInkCard) -> Entry? {
        let key = card.contentKey

        lock.lock()
        tick &+= 1
        if let hit = cache[key] {
            cache[key]?.lastUsedTick = tick
            lock.unlock()
            return Entry(texture: hit.texture, naturalSize: hit.naturalSize)
        }
        lock.unlock()

        guard let data = card.resolveImageData(),
              !data.isEmpty,
              let made = makeTexture(from: data, opaqueBackdrop: card.opaqueBackdrop) else {
            return nil
        }

        lock.lock()
        tick &+= 1
        if let hit = cache[key] {
            cache[key]?.lastUsedTick = tick
            lock.unlock()
            return Entry(texture: hit.texture, naturalSize: hit.naturalSize)
        }
        storeLocked(key: key, texture: made.texture, naturalSize: made.naturalSize, byteSize: made.byteSize)
        lock.unlock()
        return Entry(texture: made.texture, naturalSize: made.naturalSize)
    }

    /// Thread-safe check whether decoding `card` previously failed in the current cache epoch.
    public func hasFailed(for card: SFUnderInkCard) -> Bool {
        lock.lock()
        let failed = failedKeys.contains(card.contentKey)
        lock.unlock()
        return failed
    }

    /// Drops all decoded textures and cancels acceptance of any in-flight async decode.
    /// Call on page switch / memory warnings.
    public func clear() {
        lock.lock()
        generation &+= 1
        cache.removeAll()
        inFlightKeys.removeAll()
        failedKeys.removeAll()
        totalBytes = 0
        lock.unlock()
    }

    /// Drops cached failed keys so newly arrived remote blobs can decode without flushing valid textures.
    public func invalidateFailedKeys() {
        lock.lock()
        failedKeys.removeAll()
        lock.unlock()
    }

    /// Number of currently cached entries (for tests / diagnostics).
    public var cachedCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return cache.count
    }

    // MARK: - Internals

    private func storeLocked(key: String, texture: MTLTexture, naturalSize: CGSize, byteSize: Int) {
        if let old = cache[key] {
            totalBytes -= old.byteSize
        }
        tick &+= 1
        cache[key] = CacheEntry(texture: texture, naturalSize: naturalSize, byteSize: byteSize, lastUsedTick: tick)
        totalBytes += byteSize
        evictLocked()
    }

    private func evictLocked() {
        while cache.count > maxEntries || totalBytes > maxBytes {
            guard let oldest = cache.min(by: { $0.value.lastUsedTick < $1.value.lastUsedTick }) else { break }
            totalBytes -= oldest.value.byteSize
            cache.removeValue(forKey: oldest.key)
        }
    }

    /// Decodes PNG/JPEG → sRGB `CGContext` (`.premultipliedLast`) → `.rgba8Unorm` `MTLTexture`,
    /// aspect-scaling the long edge to `maxDimension` without upscaling. `naturalSize` reports
    /// the original pixel dimensions so `FrameCompositor.aspectFitRect` preserves the source ratio.
    private func makeTexture(from data: Data, opaqueBackdrop: Bool) -> (texture: MTLTexture, naturalSize: CGSize, byteSize: Int)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }
        let srcW = cgImage.width
        let srcH = cgImage.height
        guard srcW > 0, srcH > 0 else { return nil }

        let longSide = max(srcW, srcH)
        let scale = longSide > maxDimension ? CGFloat(maxDimension) / CGFloat(longSide) : 1.0
        let w = max(1, Int((CGFloat(srcW) * scale).rounded()))
        let h = max(1, Int((CGFloat(srcH) * scale).rounded()))
        let bytesPerRow = w * 4
        let byteSize = bytesPerRow * h

        var buffer = [UInt8](repeating: 0, count: byteSize)
        let ok = buffer.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) -> Bool in
            guard let ptr = raw.baseAddress,
                  let ctx = SFColorSpace.makeSRGBContext(
                      data: ptr,
                      width: w,
                      height: h,
                      bytesPerRow: bytesPerRow,
                      alphaInfo: .premultipliedLast
                  ) else { return false }
            if opaqueBackdrop {
                ctx.setFillColor(SFColorSpace.cgColor(argb: 0xFFFFFFFF) ?? CGColor(gray: 1, alpha: 1))
                ctx.fill(CGRect(x: 0, y: 0, width: CGFloat(w), height: CGFloat(h)))
            }
            ctx.interpolationQuality = .high
            // CGContext.draw places a top-left-origin CGImage upright, matching `tile_quad_vs`
            // uv=(0,0) -> world top-left. Do NOT flip Y here.
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: CGFloat(w), height: CGFloat(h)))
            return true
        }
        guard ok else { return nil }

        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: w, height: h, mipmapped: false)
        desc.usage = [.shaderRead]
        desc.storageMode = .shared
        guard let tex = device.makeTexture(descriptor: desc) else { return nil }
        buffer.withUnsafeBytes { raw in
            if let ptr = raw.baseAddress {
                tex.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: ptr, bytesPerRow: bytesPerRow)
            }
        }
        return (tex, CGSize(width: srcW, height: srcH), byteSize)
    }
}
