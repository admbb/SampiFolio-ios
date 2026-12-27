import UIKit
import WebKit

@MainActor
public enum SFWebSnapshotCropper {
    /// Builds a `WKSnapshotConfiguration` whose `snapshotWidth` is strictly in **points**
    /// (UIKit automatically multiplies by screen scale; multiplying manually would cause 4x OOM).
    public static func makeSnapshotConfiguration(for webViewBounds: CGRect) -> WKSnapshotConfiguration {
        let config = WKSnapshotConfiguration()
        config.afterScreenUpdates = true
        config.rect = webViewBounds
        config.snapshotWidth = NSNumber(value: Double(max(1, webViewBounds.width)))
        return config
    }

    /// Crops `image` using a normalized `[0, 1] × [0, 1]` rectangle mapped directly to `CGImage` pixels
    /// so 2x / 3x DPR differences never cause cropping drift.
    public static func cropNormalizedRegion(_ normalizedRect: CGRect, from image: UIImage) -> UIImage? {
        guard let cg = image.cgImage,
              normalizedRect.origin.x.isFinite, normalizedRect.origin.y.isFinite,
              normalizedRect.size.width.isFinite, normalizedRect.size.height.isFinite,
              normalizedRect.size.width > 0, normalizedRect.size.height > 0 else {
            return nil
        }
        let clamped = normalizedRect.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !clamped.isNull, clamped.width > 0.001, clamped.height > 0.001 else {
            return nil
        }
        let imgW = CGFloat(cg.width)
        let imgH = CGFloat(cg.height)
        let x0 = max(0, min(cg.width - 1, Int((clamped.minX * imgW).rounded())))
        let y0 = max(0, min(cg.height - 1, Int((clamped.minY * imgH).rounded())))
        let x1 = max(x0 + 1, min(cg.width, Int((clamped.maxX * imgW).rounded())))
        let y1 = max(y0 + 1, min(cg.height, Int((clamped.maxY * imgH).rounded())))
        let pxRect = CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
        guard let cropped = cg.cropping(to: pxRect) else { return nil }
        return UIImage(cgImage: cropped, scale: image.scale, orientation: image.imageOrientation)
    }
}
