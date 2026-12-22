import Foundation
import CoreGraphics
import CoreText
import Metal
import SFModel

/// Renders KaTeX Computer Modern `FormulaItem` cards into high-DPI Metal textures
/// keyed by zoom bucket so formulas composite inside the exact same Metal render pass
/// as paper, PDF tiles, baked ink tiles, and live strokes (zero drift).
public final class FormulaAtlasBridge {
    private let device: MTLDevice
    private var cache: [String: (texture: MTLTexture, scaleBucket: Int)] = [:]
    private let lock = NSLock()

    public init(device: MTLDevice) {
        self.device = device
    }

    public func texture(for item: SFFormulaItem, effectiveScale: CGFloat) -> MTLTexture? {
        let bucket = max(1, min(4, Int(ceil(effectiveScale))))
        lock.lock()
        if let hit = cache[item.id], hit.scaleBucket >= bucket {
            lock.unlock()
            return hit.texture
        }
        lock.unlock()

        let w = max(64, Int(ceil(item.worldRect.width * CGFloat(bucket))))
        let h = max(32, Int(ceil(item.worldRect.height * CGFloat(bucket))))
        let bytesPerRow = w * 4
        var buffer = [UInt8](repeating: 0, count: bytesPerRow * h)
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

        lock.lock()
        cache[item.id] = (tex, bucket)
        lock.unlock()
        return tex
    }

    public func clear() {
        lock.lock()
        cache.removeAll()
        lock.unlock()
    }
}
