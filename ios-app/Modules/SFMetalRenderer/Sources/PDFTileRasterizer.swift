import Foundation
import CoreGraphics
import Metal
import CSampiFolioCore

/// Asynchronous `CGPDFPage` tile rasterizer writing 512×512 RGBA8 tiles into the
/// exact same `SparseTilePool` coordinate space (`SF_LAYER_PDF_BG`) so PDF, paper,
/// formulas, and ink lock pixel-exact during pinch-zoom and inertia scrolling.
public final class PDFTileRasterizer {
    private let tilePool: SparseTilePool
    // Serial queue keeps CGPDFDocument / CGPDFPage rendering thread-safe across all iPadOS versions (B3 fix).
    private let queue = DispatchQueue(label: "com.sampifolio.pdf.tiler", qos: .utility)
    private var document: CGPDFDocument?
    private let lock = NSLock()
    private var cachedSlots: [TileCoord: Int] = [:]
    private var inFlight: Set<TileCoord> = []
    private var nextSlotOffset: Int

    public struct TileCoord: Hashable {
        public let pageIndex: Int
        public let lodLevel: Int
        public let tileX: Int
        public let tileY: Int
    }

    public init(tilePool: SparseTilePool) {
        self.tilePool = tilePool
        // Partition upper half of pool capacity for PDF background tiles.
        self.nextSlotOffset = max(16, tilePool.capacity / 2)
    }

    public func loadPDF(url: URL) -> Int {
        lock.lock()
        defer { lock.unlock() }
        document = CGPDFDocument(url as CFURL)
        cachedSlots.removeAll()
        inFlight.removeAll()
        return document?.numberOfPages ?? 0
    }

    public func pageSize(at index: Int) -> CGSize {
        lock.lock()
        let doc = document
        lock.unlock()
        guard let page = doc?.page(at: index + 1) else {
            return CGSize(width: 1190, height: 1684)
        }
        let box = page.getBoxRect(.mediaBox)
        return box.size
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
        if let slot = cachedSlots[coord] {
            lock.unlock()
            return tilePool.sharedUploadTexture(forSlot: slot)
        }
        guard !inFlight.contains(coord), let doc = document, let page = doc.page(at: pageIndex + 1) else {
            lock.unlock()
            return nil
        }
        inFlight.insert(coord)
        let slot = nextSlotOffset
        nextSlotOffset += 1
        if nextSlotOffset >= tilePool.capacity {
            nextSlotOffset = max(16, tilePool.capacity / 2)
        }
        lock.unlock()

        queue.async { [weak self] in
            guard let self = self else { return }
            let size = Int(SF_SHADER_TILE_SIZE_PX)
            let bytesPerRow = size * 4
            var pixels = [UInt8](repeating: 255, count: bytesPerRow * size)
            let colorSpace = CGColorSpaceCreateDeviceRGB()

            pixels.withUnsafeMutableBytes { rawBuf in
                guard let base = rawBuf.baseAddress,
                      let ctx = CGContext(
                        data: base,
                        width: size,
                        height: size,
                        bitsPerComponent: 8,
                        bytesPerRow: bytesPerRow,
                        space: colorSpace,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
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
                ctx.scaleBy(x: pdfScale, y: pdfScale)
                ctx.drawPDFPage(page)
            }

            if let tex = self.tilePool.sharedUploadTexture(forSlot: slot) {
                pixels.withUnsafeBytes { rawBuf in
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
                self.cachedSlots[coord] = slot
                self.inFlight.remove(coord)
                self.lock.unlock()
                onReady()
            } else {
                self.lock.lock()
                self.inFlight.remove(coord)
                self.lock.unlock()
            }
        }
        return nil
    }
}
