import Foundation
import CoreGraphics
import CoreText
import Metal
import QuartzCore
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
    private var retryAfter: [String: CFTimeInterval] = [:]
    private var attemptCounts: [String: Int] = [:]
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

    /// Computes the target KaTeX rasterization scale bucket (`2...6`), accounting for both
    /// viewport zoom (`effectiveScale`) and the formula card's own upscale relative to its natural size.
    public static func targetBucket(
        for item: SFFormulaItem,
        effectiveScale: CGFloat,
        cachedNaturalSize: CGSize?
    ) -> Int {
        let cardZoom: CGFloat
        if let nat = cachedNaturalSize, nat.width >= 1, nat.height >= 1 {
            let fitScale = min(item.worldRect.width / nat.width, item.worldRect.height / nat.height)
            cardZoom = max(1.0, fitScale)
        } else {
            let estNaturalH = max(24.0, CGFloat(item.fontSize) * 1.8)
            cardZoom = max(1.0, min(3.0, item.worldRect.height / estNaturalH))
        }
        return max(2, min(6, Int(ceil(max(0.5, effectiveScale) * cardZoom))))
    }

    /// Returns a cached texture and its natural KaTeX size immediately when available.
    /// When `onReady` is supplied, missing or lower-LOD textures are rasterized asynchronously
    /// with in-flight deduplication so the frame loop does not wait for KaTeX layout.
    public func textureEntry(
        for item: SFFormulaItem,
        effectiveScale: CGFloat,
        onReady: (() -> Void)? = nil
    ) -> (texture: MTLTexture, naturalSize: CGSize)? {
        let normalizedLatex = SFLatexSanitizer.sanitize(item.latex)
        let cacheKey = "v23|\(item.id)|\(normalizedLatex)|\(item.fontSize)|\(item.tintARGB)|\(item.bgColorARGB)"

        lock.lock()
        tick &+= 1
        let existing = cache[cacheKey]
        let natForBucket = (existing?.scaleBucket ?? 0) > 0 ? existing?.naturalSize : nil
        let bucket = Self.targetBucket(for: item, effectiveScale: effectiveScale, cachedNaturalSize: natForBucket)
        let flightKey = "\(cacheKey)@\(bucket)"
        if let hit = existing, hit.scaleBucket >= bucket {
            cache[cacheKey]?.lastUsedTick = tick
            lock.unlock()
            return (hit.texture, hit.naturalSize)
        }
        if existing != nil {
            cache[cacheKey]?.lastUsedTick = tick
        }

        if let onReady = onReady {
            let now = CACurrentMediaTime()
            let cooledDown = (retryAfter[flightKey] ?? 0) <= now
            let attempts = attemptCounts[flightKey] ?? 0
            let shouldStart = cooledDown && attempts < 3 && inFlightKeys.count < 2 && inFlightKeys.insert(flightKey).inserted
            let requestGeneration = generation
            let taskKey = "\(flightKey)#\(requestGeneration)"
            lock.unlock()
            if shouldStart {
                DispatchQueue.main.async { [weak self] in
                    guard let self = self else { return }
                    self.lock.lock()
                    let stillCurrent = (self.generation == requestGeneration)
                    self.lock.unlock()
                    guard stillCurrent else { return }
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
                            self.attemptCounts.removeValue(forKey: flightKey)
                            self.retryAfter.removeValue(forKey: flightKey)
                            self.storeLocked(id: cacheKey, texture: tex, naturalSize: naturalSize, bucket: bucket, byteSize: bytes)
                        } else {
                            let nextAttempt = (self.attemptCounts[flightKey] ?? 0) + 1
                            self.attemptCounts[flightKey] = nextAttempt
                            self.retryAfter[flightKey] = CACurrentMediaTime() + (nextAttempt == 1 ? 1.5 : 4.0)
                            // Fall back to a crisp CoreText glyph texture so an inserted formula
                            // is ALWAYS visible on the canvas even if WebKit stalls or fails.
                            if self.cache[cacheKey] == nil,
                               let fb = self.makeCoreTextFallback(latex: normalizedLatex, fontSize: item.fontSize, tintARGB: item.tintARGB, bgColorARGB: item.bgColorARGB, scale: CGFloat(bucket)),
                               let (tex, bytes) = self.makeTexture(from: fb.image) {
                                self.storeLocked(id: cacheKey, texture: tex, naturalSize: fb.naturalSize, bucket: 0, byteSize: bytes)
                            }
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

    /// Kicks off async KaTeX rasterization for an item if it isn't cached at the requested scale bucket.
    /// Safe to call from offscreen export/OCR paths that need rendering to start even when no draw callback is attached.
    public func ensureFormulaRequested(
        for item: SFFormulaItem,
        effectiveScale: CGFloat,
        onReady: @escaping () -> Void = {}
    ) {
        _ = textureEntry(for: item, effectiveScale: effectiveScale, onReady: onReady)
    }

    public func clear() {
        lock.lock()
        generation &+= 1
        cache.removeAll()
        inFlightKeys.removeAll()
        retryAfter.removeAll()
        attemptCounts.removeAll()
        totalBytes = 0
        lock.unlock()

        let teardown = { [weak self] in
            guard let self = self else { return }
            let tasks = Array(self.renderTasks.values)
            self.renderTasks.removeAll()
            for task in tasks {
                task.cancel()
            }
        }
        if Thread.isMainThread {
            teardown()
        } else {
            DispatchQueue.main.async(execute: teardown)
        }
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
                  let ctx = SFColorSpace.makeSRGBContext(
                      data: ptr,
                      width: w,
                      height: h,
                      bytesPerRow: bytesPerRow,
                      alphaInfo: .premultipliedLast
                  ) else { return false }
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

    /// Emergency CoreText raster fallback so a formula card is never invisible on the canvas
    /// if `WKWebView` times out or is terminated under memory pressure.
    private func makeCoreTextFallback(
        latex: String,
        fontSize: CGFloat,
        tintARGB: UInt32,
        bgColorARGB: UInt32 = 0x00000000,
        scale: CGFloat
    ) -> (image: CGImage, naturalSize: CGSize)? {
        let text = latex.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let safeSize = max(16.0, min(64.0, fontSize))
        let font = CTFontCreateWithName("HelveticaNeue" as CFString, safeSize, nil)
        let rgba = SFColorUtil.rgbaTuple(argb: tintARGB)
        let alphaByte = UInt32((max(0.2, min(1.0, CGFloat(rgba.3))) * 255.0).rounded())
        guard let color = SFColorSpace.cgColor(argb: (alphaByte << 24) | (tintARGB & 0x00FFFFFF)) else {
            return nil
        }
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color
        ]
        let attrStr = NSAttributedString(string: text, attributes: attrs)
        let line = CTLineCreateWithAttributedString(attrStr)
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
        let padX: CGFloat = 14
        let padY: CGFloat = 10
        let naturalSize = CGSize(
            width: max(64, min(1400, ceil(width + padX * 2))),
            height: max(40, min(400, ceil(ascent + descent + padY * 2)))
        )
        let renderScale = max(1.0, min(2.0, scale))
        let pxW = Int((naturalSize.width * renderScale).rounded())
        let pxH = Int((naturalSize.height * renderScale).rounded())
        guard let ctx = SFColorSpace.makeSRGBContext(
            width: pxW,
            height: pxH,
            bytesPerRow: pxW * 4,
            alphaInfo: .premultipliedLast
        ) else { return nil }
        ctx.scaleBy(x: renderScale, y: renderScale)
        if ((bgColorARGB >> 24) & 0xFF) > 0, let bgCG = SFColorSpace.cgColor(argb: bgColorARGB) {
            let box = CGRect(origin: .zero, size: naturalSize).insetBy(dx: 0.5, dy: 0.5)
            let path = CGPath(roundedRect: box, cornerWidth: 10, cornerHeight: 10, transform: nil)
            ctx.addPath(path)
            ctx.setFillColor(bgCG)
            ctx.fillPath()
            ctx.addPath(path)
            if let strokeCG = SFColorSpace.cgColor(argb: 0x140F172A) {
                ctx.setStrokeColor(strokeCG)
            }
            ctx.setLineWidth(0.5)
            ctx.strokePath()
        }
        ctx.textPosition = CGPoint(x: padX, y: padY + descent)
        CTLineDraw(line, ctx)
        guard let image = ctx.makeImage() else { return nil }
        return (image, naturalSize)
    }
}
