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
    private let access: RendererCacheAccess
    private var cachedTextures: [TileCoord: MTLTexture] = [:]
    private var cacheOrder: [TileCoord] = []
    private final class Epoch {}
    private var epoch = Epoch()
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

    public convenience init(tilePool: SparseTilePool) {
        self.init(tilePool: tilePool, access: .concurrent(NSLock()))
    }

    init(tilePool: SparseTilePool, access: RendererCacheAccess) {
        self.access = access
        self.tilePool = tilePool
    }

    public func loadPDF(url: URL) -> Int {
        access.enter()
        defer { access.leave() }
        document = CGPDFDocument(url as CFURL)
        generation &+= 1
        epoch = Epoch()
        cachedTextures.removeAll()
        cacheOrder.removeAll()
        inFlight.removeAll()
        pageSizeCache.removeAll()
        return document?.numberOfPages ?? 0
    }

    public func closePDF() {
        access.enter()
        document = nil
        generation &+= 1
        epoch = Epoch()
        cachedTextures.removeAll()
        cacheOrder.removeAll()
        inFlight.removeAll()
        pageSizeCache.removeAll()
        access.leave()
    }

    public func clearCache() {
        access.enter()
        generation &+= 1
        epoch = Epoch()
        cachedTextures.removeAll()
        cacheOrder.removeAll()
        inFlight.removeAll()
        access.leave()
    }

    /// Proactively trims cached PDF tiles for non-active pages before memory-heavy operations
    /// (e.g., Split Compare second engine or multi-page PDF export) to stay below M1 Jetsam limits.
    public func trimCache(keepingPage pageIndex: Int, maxRetained: Int = 24) {
        access.enter()
        defer { access.leave() }
        let keepSet = Set(cachedTextures.keys.filter { $0.pageIndex == pageIndex })
        for key in Array(cachedTextures.keys) where !keepSet.contains(key) {
            cachedTextures.removeValue(forKey: key)
        }
        cacheOrder.removeAll { !keepSet.contains($0) }
        while cacheOrder.count > max(0, maxRetained) {
            let oldest = cacheOrder.removeFirst()
            cachedTextures.removeValue(forKey: oldest)
        }
    }

    public var cachedTileCount: Int {
        access.enter()
        defer { access.leave() }
        return cachedTextures.count
    }

    func hasPage(at index: Int) -> Bool {
        access.enter()
        defer { access.leave() }
        return index >= 0 && index < (document?.numberOfPages ?? 0)
    }

    private static func mediaSize(_ page: CGPDFPage) -> CGSize {
        let size = page.getBoxRect(.mediaBox).size
        return page.rotationAngle % 180 == 0 ? size : CGSize(width: size.height, height: size.width)
    }

    public func pageSize(at index: Int) -> CGSize {
        access.enter()
        if let cached = pageSizeCache[index] {
            access.leave()
            return cached
        }
        let doc = document
        let reqGen = generation
        access.leave()
        guard index >= 0, let doc, index < doc.numberOfPages, let page = doc.page(at: index + 1) else {
            return CGSize(width: 1190, height: 1684)
        }
        let size = Self.mediaSize(page)
        access.enter()
        if generation == reqGen {
            pageSizeCache[index] = size
        }
        access.leave()
        return size
    }

    /// Renders a lightweight page thumbnail on the serial CGPDF queue (thread-safe, UIKit-free).
    public func renderThumbnail(
        pageIndex: Int,
        maxDimension: Int = 160,
        completion: @escaping (CGImage?) -> Void
    ) {
        access.enter()
        guard let doc = document, pageIndex >= 0, pageIndex < doc.numberOfPages, maxDimension > 0 else {
            access.leave()
            DispatchQueue.main.async { completion(nil) }
            return
        }
        let requestGeneration = generation
        access.leave()

        queue.async { [weak self] in
            guard let self, let page = doc.page(at: pageIndex + 1) else {
                DispatchQueue.main.async { completion(nil) }
                return
            }
            let box = Self.mediaSize(page)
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
            let rect = CGRect(x: 0, y: 0, width: w * scale, height: h * scale)
            ctx.concatenate(page.getDrawingTransform(.mediaBox, rect: rect, rotate: 0, preserveAspectRatio: true))
            ctx.drawPDFPage(page)
            let cgImage = ctx.makeImage()
            DispatchQueue.main.async {
                self.access.enter()
                let stillValid = self.generation == requestGeneration
                self.access.leave()
                completion(stillValid ? cgImage : nil)
            }
        }
    }

    /// The display can sample a resident ancestor until the requested LOD is ready.
    /// Export continues to use requestTile directly and waits for an exact hit.
    func displayTile(pageIndex: Int, lodLevel: Int, tileX: Int, tileY: Int, onReady: @escaping () -> Void)
        -> (texture: MTLTexture, uv: sf_float4_t)? {
        guard (-1...4).contains(lodLevel), tileX >= 0, tileY >= 0 else { return nil }
        if let exact = requestTile(pageIndex: pageIndex, lodLevel: lodLevel, tileX: tileX, tileY: tileY, onReady: onReady) {
            return (exact, sf_float4_t(x: 0, y: 0, z: 1, w: 1))
        }
        access.enter()
        defer { access.leave() }
        var parent = lodLevel - 1
        while parent >= -1 {
            let n = 1 << (lodLevel - parent)
            let key = TileCoord(pageIndex: pageIndex, lodLevel: parent, tileX: tileX / n, tileY: tileY / n)
            if let texture = cachedTextures[key] {
                let step = 1 / Float(n)
                let u = Float(tileX % n) * step, v = Float(tileY % n) * step
                return (texture, sf_float4_t(x: u, y: v, z: u + step, w: v + step))
            }
            parent -= 1
        }
        return nil
    }

    public func requestTile(
        pageIndex: Int,
        lodLevel: Int,
        tileX: Int,
        tileY: Int,
        onReady: @escaping () -> Void
    ) -> MTLTexture? {
        guard pageIndex >= 0, (-1...4).contains(lodLevel), tileX >= 0, tileY >= 0 else { return nil }
        let coord = TileCoord(pageIndex: pageIndex, lodLevel: lodLevel, tileX: tileX, tileY: tileY)
        access.enter()
        if let texture = cachedTextures[coord] {
            cacheOrder.removeAll { $0 == coord }
            cacheOrder.append(coord)
            access.leave()
            return texture
        }
        guard !inFlight.contains(coord), let doc = document, pageIndex < doc.numberOfPages else {
            access.leave()
            return nil
        }
        inFlight.insert(coord)
        let requestGeneration = generation
        let currentEpoch = epoch
        access.leave()

        queue.async { [weak self, weak currentEpoch] in
            guard let self, currentEpoch != nil else { return }
            var result: MTLTexture?
            defer {
                let tile = result
                DispatchQueue.main.async {
                    self.access.enter()
                    guard self.generation == requestGeneration else { self.access.leave(); return }
                    self.inFlight.remove(coord)
                    if let tile {
                        self.cachedTextures[coord] = tile
                        self.cacheOrder.append(coord)
                        while self.cacheOrder.count > 128 {
                            self.cachedTextures.removeValue(forKey: self.cacheOrder.removeFirst())
                        }
                    }
                    self.access.leave()
                    if tile != nil { onReady() }
                }
            }
            guard let page = doc.page(at: pageIndex + 1) else { return }
            let size = Int(SF_SHADER_TILE_SIZE_PX)
            let bytesPerRow = size * 4
            let totalBytes = bytesPerRow * size
            if self.scratchPixels.count != totalBytes {
                self.scratchPixels = [UInt8](repeating: 255, count: totalBytes)
            }
            let rendered = self.scratchPixels.withUnsafeMutableBytes { rawBuf -> Bool in
                guard let base = rawBuf.baseAddress,
                      let ctx = SFColorSpace.makeSRGBContext(
                        data: base,
                        width: size,
                        height: size,
                        bytesPerRow: bytesPerRow,
                        alphaInfo: .premultipliedLast
                      ) else { return false }
                let media = Self.mediaSize(page)
                guard media.width.isFinite, media.height.isFinite, media.width > 0, media.height > 0 else { return false }
                let width = 1190 * pow(2.0, CGFloat(lodLevel))
                let height = width * media.height / media.width
                guard height.isFinite, height > 0 else { return false }
                // Quartz draws upward, but bitmap row zero is the top of the Metal
                // tile. Place the page's top at the tile top plus its row offset.
                // getDrawingTransform handles the media box origin and rotation.
                let side = CGFloat(size)
                let pageRect = CGRect(x: -CGFloat(tileX) * side,
                                      y: side + CGFloat(tileY) * side - height,
                                      width: width, height: height)
                ctx.clear(CGRect(x: 0, y: 0, width: size, height: size))
                ctx.clip(to: pageRect)
                ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
                ctx.fill(pageRect)
                ctx.concatenate(page.getDrawingTransform(.mediaBox, rect: pageRect, rotate: 0, preserveAspectRatio: true))
                ctx.drawPDFPage(page)
                return true
            }
            guard rendered else { return }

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
                result = tex
            }
        }
        return nil
    }
}
