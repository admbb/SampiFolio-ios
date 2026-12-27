import Foundation
import CoreGraphics
import ImageIO

/// 图片预处理工具：把题目截图 / 页面截图缩放到长边不超过预算，并编码为 JPEG `Data`。
///
/// - 输出用于本地小助理的 `imageData` 输入（长边 ≤1024，保持宽高比）。
/// - 始终走 sRGB（`SFColorSpace.sRGB`），透明区域填充白色（JPEG 无 alpha）。
/// - 不处理 EXIF 方向：调用方需先传入「方向已规范化」的 `CGImage`（见 ProblemEditor 侧）。
public enum SFImagePreparer {
    public static let defaultMaxLongEdge: CGFloat = 1024
    public static let defaultJPEGQuality: CGFloat = 0.8

    /// 缩放 `source` 使长边 ≤ `maxLongEdge`（比例不变），编码为 JPEG `Data`。
    /// 返回 `nil` 表示输入无效或编码失败。
    public static func jpegData(
        from source: CGImage,
        maxLongEdge: CGFloat = defaultMaxLongEdge,
        quality: CGFloat = defaultJPEGQuality
    ) -> Data? {
        let width = CGFloat(source.width)
        let height = CGFloat(source.height)
        guard width > 0, height > 0, maxLongEdge.isFinite, maxLongEdge >= 1,
              (0...1).contains(quality) else { return nil }

        let scale = min(1.0, maxLongEdge.rounded(.down) / max(width, height))
        let newW = max(1, Int((width * scale).rounded()))
        let newH = max(1, Int((height * scale).rounded()))

        guard let colorSpace = SFColorSpace.sRGB else { return nil }
        guard let context = CGContext(
            data: nil,
            width: newW,
            height: newH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        let bounds = CGRect(x: 0, y: 0, width: newW, height: newH)
        // JPEG 无 alpha：先铺白底，避免透明区域在编码后变黑。
        if let white = SFColorSpace.cgColor(argb: 0xFFFFFFFF) {
            context.setFillColor(white)
            context.fill(bounds)
        }
        context.interpolationQuality = .high
        context.draw(source, in: bounds)
        guard let scaled = context.makeImage() else { return nil }

        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output as CFMutableData, "public.jpeg" as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(
            destination,
            scaled,
            [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
        )
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
}
