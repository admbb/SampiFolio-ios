import Foundation
import CoreGraphics
import Metal
import SFModel
import CSampiFolioCore

/// Asynchronous `CGPDFPage` tile rasterizer writing 512×512 RGBA8 tiles into the
/// separate PDF textures in the same world coordinate space so PDF, paper,
/// formulas, and ink lock pixel-exact during pinch-zoom and inertia scrolling.
public final class PDFTileRasterizer {
    private let tilePool: SparseTilePool
    // Serial queue keeps CGPDFDocument / CGPDFPage rendering thread-safe across all iPadOS versions (B3 fix).
    private let queue = DispatchQueue(label: "com.sampifolio.pdf.tiler", qos: .utility)
    private var document: CGPDFDocument?
    private let lock = NSLock()
    private var cachedTextures: [TileCoord: MTLTexture] = [:]
    private var cacheOrder: [TileCoord] = []
    private var generation: UInt64 = 0
    private var inFlight: Set<TileCoord> = []
    private var pageSizeCache: [Int: CGSize] = [:]
    // Reused exclusively on `queue` to avoid allocating 1 MiB per tile bake.
    private var scratchPixels: [UInt8] = []

    public struct TileCoord: Hashable {
        public let pageIndex: Int
        public let lodLevel: Int
        public let tileX: Int
        public let tileY: Int
    }

    public init(tilePool: SparseTilePool) {
        self.tilePool = tilePool
    }

    public func loadPDF(url: URL) -> Int {
        lock.lock()
        defer { lock.unlock() }
        document = CGPDFDocument(url as CFURL)
        generation &+= 1
        cachedTextures.removeAll()
        cacheOrder.removeAll()
        inFlight.removeAll()
        pageSizeCache.removeAll()
        return document?.numberOfPages ?? 0
    }

    public func closePDF() {
        lock.lock()
        document = nil
        generation &+= 1
        cachedTextures.removeAll()
        cacheOrder.removeAll()
        inFlight.removeAll()
        pageSizeCache.removeAll()
        lock.unlock()
    }

    public func clearCache() {
        lock.lock()
        generation &+= 1
        cachedTextures.removeAll()
        cacheOrder.removeAll()
        inFlight.removeAll()
        lock.unlock()
    }

    /// Proactively trims cached PDF tiles for non-active pages before memory-heavy operations
    /// (e.g., Split Compare second engine or multi-page PDF export) to stay below M1 Jetsam limits.
    public func trimCache(keepingPage pageIndex: Int, maxRetained: Int = 24) {
        lock.lock()
        defer { lock.unlock() }
        let keepSet = Set(cachedTextures.keys.filter { $0.pageIndex == pageIndex })
        for key in Array(cachedTextures.keys) where !keepSet.contains(key) {
            cachedTextures.removeValue(forKey: key)
        }
        cacheOrder.removeAll { !keepSet.contains($0) }
        while cacheOrder.count > maxRetained {
            let oldest = cacheOrder.removeFirst()
            cachedTextures.removeValue(forKey: oldest)
        }
    }

    public var cachedTileCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return cachedTextures.count
    }

    func hasPage(at index: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return index >= 0 && index < (document?.numberOfPages ?? 0)
    }

    public func pageSize(at index: Int) -> CGSize {
        lock.lock()
        if let cached = pageSizeCache[index] {
            lock.unlock()
            return cached
        }
        let doc = document
        let reqGen = generation
        lock.unlock()
        guard let page = doc?.page(at: index + 1) else {
            return CGSize(width: 1190, height: 1684)
        }
        let size = page.getBoxRect(.mediaBox).size
        lock.lock()
        if generation == reqGen {
            pageSizeCache[index] = size
        }
        lock.unlock()
        return size
    }

    /// Renders a lightweight page thumbnail on the serial CGPDF queue (thread-safe, UIKit-free).
    public func renderThumbnail(
        pageIndex: Int,
        maxDimension: Int = 160,
        completion: @escaping (CGImage?) -> Void
    ) {
        lock.lock()
        guard let doc = document, let page = doc.page(at: pageIndex + 1) else {
            lock.unlock()
            DispatchQueue.main.async { completion(nil) }
            return
        }
        let requestGeneration = generation
        lock.unlock()

        queue.async { [weak self] in
            guard let self = self else { return }
            let box = page.getBoxRect(.mediaBox)
            let w = max(1, box.width)
            let h = max(1, box.height)
            let scale = min(CGFloat(maxDimension) / w, CGFloat(maxDimension) / h)
            guard w.isFinite, h.isFinite, scale.isFinite, scale > 0,
                  (w * scale) <= 16384, (h * scale) <= 16384 else {
                DispatchQueue.main.async { completion(nil) }
                return
            }
            let pxW = max(16, Int((w * scale).rounded()))
            let pxH = max(16, Int((h * scale).rounded()))
            guard let ctx = SFColorSpace.makeSRGBContext(
                width: pxW,
                height: pxH,
                bytesPerRow: pxW * 4,
                alphaInfo: .premultipliedLast
            ) else {
                DispatchQueue.main.async { completion(nil) }
                return
            }
            ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: pxW, height: pxH))
            ctx.scaleBy(x: scale, y: scale)
            ctx.translateBy(x: -box.minX, y: -box.minY)
            ctx.drawPDFPage(page)
            let cgImage = ctx.makeImage()

            self.lock.lock()
            let stillValid = (self.generation == requestGeneration)
            self.lock.unlock()
            DispatchQueue.main.async {
                completion(stillValid ? cgImage : nil)
            }
        }
    }

    public func requestTile(
        pageIndex: Int,
        lodLevel: Int,
        tileX: Int,
        tileY: Int,
        onReady: @escaping () -> Void
    ) -> MTLTexture? {
        let coord = TileCoord(pageIndex: pageIndex, lodLevel: lodLevel, tileX: tileX, tileY: tileY)
        lock.lock()
        if let texture = cachedTextures[coord] {
            cacheOrder.removeAll { $0 == coord }
            cacheOrder.append(coord)
            lock.unlock()
            return texture
        }
        guard !inFlight.contains(coord), let doc = document, let page = doc.page(at: pageIndex + 1) else {
            lock.unlock()
            return nil
        }
        inFlight.insert(coord)
        let requestGeneration = generation
        lock.unlock()

        queue.async { [weak self] in
            guard let self = self else { return }
            let size = Int(SF_SHADER_TILE_SIZE_PX)
            let bytesPerRow = size * 4
            let totalBytes = bytesPerRow * size
            if self.scratchPixels.count != totalBytes {
                self.scratchPixels = [UInt8](repeating: 255, count: totalBytes)
            }
            self.scratchPixels.withUnsafeMutableBytes { rawBuf in
                guard let base = rawBuf.baseAddress,
                      let ctx = SFColorSpace.makeSRGBContext(
                        data: base,
                        width: size,
                        height: size,
                        bytesPerRow: bytesPerRow,
                        alphaInfo: .premultipliedLast
                      ) else {
                    return
                }
                ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
                ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))

                let lodScale = pow(2.0, CGFloat(lodLevel))
                let worldExtent = CGFloat(size) / lodScale
                let worldOriginX = CGFloat(tileX) * worldExtent
                let worldOriginY = CGFloat(tileY) * worldExtent

                let mediaBox = page.getBoxRect(.mediaBox)
                let pdfScale = 1190.0 / max(mediaBox.width, 1.0)

                // Map tile-pixel rect to CGPDFPage coordinate space (bottom-left origin).
                ctx.translateBy(x: 0, y: CGFloat(size))
                ctx.scaleBy(x: lodScale, y: -lodScale)
                ctx.translateBy(x: -worldOriginX, y: -worldOriginY)
                ctx.scaleBy(x: pdfScale, y: -pdfScale)
                ctx.translateBy(x: -mediaBox.minX, y: -mediaBox.maxY)
                ctx.drawPDFPage(page)
            }

            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: size, height: size, mipmapped: false)
            desc.storageMode = .shared
            desc.usage = [.shaderRead]
            if let tex = self.tilePool.makePDFTexture(descriptor: desc) {
                self.scratchPixels.withUnsafeBytes { rawBuf in
                    if let base = rawBuf.baseAddress {
                        tex.replace(
                            region: MTLRegionMake2D(0, 0, size, size),
                            mipmapLevel: 0,
                            withBytes: base,
                            bytesPerRow: bytesPerRow
                        )
                    }
                }
                self.lock.lock()
                guard self.generation == requestGeneration else { self.lock.unlock(); return }
                self.cachedTextures[coord] = tex
                self.cacheOrder.append(coord)
                while self.cacheOrder.count > 128 {
                    self.cachedTextures.removeValue(forKey: self.cacheOrder.removeFirst())
                }
                self.inFlight.remove(coord)
                self.lock.unlock()
                onReady()
            } else {
                self.lock.lock()
                if self.generation == requestGeneration { self.inFlight.remove(coord) }
                self.lock.unlock()
            }
        }
        return nil
    }
}
