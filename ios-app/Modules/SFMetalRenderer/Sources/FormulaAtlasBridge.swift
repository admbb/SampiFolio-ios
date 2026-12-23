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
/// - Async WebKit rasterization with lock-guarded `inFlightKeys` deduplication so
///   pinch-zoom LOD upgrades never stall the 120Hz render thread or duplicate work.
public final class FormulaAtlasBridge {
    private struct CacheEntry {
        let texture: MTLTexture
        let naturalSize: CGSize
        let scaleBucket: Int
        let byteSize: Int
        var lastUsedTick: UInt64
    }

    public let maxEntries: Int
    public let maxBytes: Int

    private let device: MTLDevice
    // WebKit must be created and used on the main thread.
    private var renderTasks: [String: KaTeXRenderTask] = [:]
    private var cache: [String: CacheEntry] = [:]
    private var inFlightKeys: Set<String> = []
    private var totalBytes: Int = 0
    private var tick: UInt64 = 0
    private var generation: UInt64 = 0
    private var failed: Set<String> = []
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

    /// Returns a cached texture and its natural KaTeX size immediately when available.
    /// When `onReady` is supplied, missing or lower-LOD textures are rasterized asynchronously
    /// with in-flight deduplication so the frame loop does not wait for KaTeX layout.
    public func textureEntry(
        for item: SFFormulaItem,
        effectiveScale: CGFloat,
        onReady: (() -> Void)? = nil
    ) -> (texture: MTLTexture, naturalSize: CGSize)? {
        let bucket = max(1, min(4, Int(ceil(effectiveScale))))
        let normalizedLatex = SFLatexSanitizer.sanitize(item.latex)
        let cacheKey = "\(item.id)|\(normalizedLatex)|\(item.fontSize)|\(item.tintARGB)"
        let flightKey = "\(cacheKey)@\(bucket)"

        lock.lock()
        tick &+= 1
        let existing = cache[cacheKey]
        if let hit = existing, hit.scaleBucket >= bucket {
            cache[cacheKey]?.lastUsedTick = tick
            lock.unlock()
            return (hit.texture, hit.naturalSize)
        }
        if existing != nil {
            cache[cacheKey]?.lastUsedTick = tick
        }

        if let onReady = onReady {
            let shouldStart = !failed.contains(flightKey) && inFlightKeys.count < 2 && inFlightKeys.insert(flightKey).inserted
            let requestGeneration = generation
            let taskKey = "\(flightKey)#\(requestGeneration)"
            lock.unlock()
            if shouldStart {
                DispatchQueue.main.async { [weak self] in
                    guard let self = self else { return }
                    let task = KaTeXRenderTask(item: item, bucket: bucket) { [weak self] output in
                        guard let self = self else { return }
                        self.renderTasks.removeValue(forKey: taskKey)
                        let rendered = output.flatMap { out in
                            self.makeTexture(from: out.image).map { ($0.0, $0.1, out.naturalSize) }
                        }
                        self.lock.lock()
                        guard self.generation == requestGeneration else { self.lock.unlock(); return }
                        self.inFlightKeys.remove(flightKey)
                        if let (tex, bytes, naturalSize) = rendered {
                            self.storeLocked(id: cacheKey, texture: tex, naturalSize: naturalSize, bucket: bucket, byteSize: bytes)
                        } else {
                            self.failed.insert(flightKey)
                        }
                        self.lock.unlock()
                        onReady()
                    }
                    self.renderTasks[taskKey] = task
                    task.start()
                }
            }
            // Return existing lower-LOD texture if present (zero blank flash during zoom upgrade).
            return existing.map { ($0.texture, $0.naturalSize) }
        }
        lock.unlock()

        // Formula rendering requires the asynchronous WebKit callback.
        return existing.map { ($0.texture, $0.naturalSize) }
    }

    public func texture(
        for item: SFFormulaItem,
        effectiveScale: CGFloat,
        onReady: (() -> Void)? = nil
    ) -> MTLTexture? {
        textureEntry(for: item, effectiveScale: effectiveScale, onReady: onReady)?.texture
    }

    public func clear() {
        lock.lock()
        generation &+= 1
        cache.removeAll()
        inFlightKeys.removeAll()
        failed.removeAll()
        totalBytes = 0
        lock.unlock()
    }

    private func storeLocked(id: String, texture: MTLTexture, naturalSize: CGSize, bucket: Int, byteSize: Int) {
        if let old = cache[id] {
            if old.scaleBucket > bucket {
                return
            }
            totalBytes -= old.byteSize
        }
        tick &+= 1
        cache[id] = CacheEntry(
            texture: texture,
            naturalSize: naturalSize,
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

    private func makeTexture(from image: CGImage) -> (MTLTexture, Int)? {
        let w = image.width, h = image.height
        guard w > 0, h > 0, w <= 8192, h <= 8192, w * h <= maxBytes / 4 else { return nil }
        let bytesPerRow = w * 4
        let byteSize = bytesPerRow * h
        var buffer = [UInt8](repeating: 0, count: byteSize)
        let ok = buffer.withUnsafeMutableBytes { raw -> Bool in
            guard let ptr = raw.baseAddress,
                  let ctx = CGContext(data: ptr, width: w, height: h, bitsPerComponent: 8,
                      bytesPerRow: bytesPerRow, space: CGColorSpaceCreateDeviceRGB(),
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            // CGContext.draw places a top-left-origin CGImage upright with row 0 at the top of `buffer`,
            // matching `tile_quad_vs` uv=(0,0) -> world top-left. Do NOT flip Y here.
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(w), height: CGFloat(h)))
            return true
        }
        guard ok else { return nil }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: w, height: h, mipmapped: false)
        desc.usage = [.shaderRead]
        desc.storageMode = .shared
        guard let tex = device.makeTexture(descriptor: desc) else { return nil }
        buffer.withUnsafeBytes { raw in
            if let ptr = raw.baseAddress {
                tex.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0,
                            withBytes: ptr, bytesPerRow: bytesPerRow)
            }
        }
        return (tex, byteSize)
    }
}
