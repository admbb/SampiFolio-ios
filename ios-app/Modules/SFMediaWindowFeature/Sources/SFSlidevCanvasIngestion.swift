import UIKit
import WebKit
import SFUIKitDesign

/// High-DPI WebKit snapshot including the slide SVG, normalized-rect cropping,
/// and sRGB JPEG payload encoding for inserting Slidev slides onto the Metal 3 canvas.
@MainActor
public enum SFSlidevCanvasIngestion {
    public struct PreparedPayload {
        public let size: CGSize
        public let fileName: String
        public let caption: String
        public let jpegData: Data
    }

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
              normalizedRect.size.width.isFinite, normalizedRect.size.height.isFinite else {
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

    public static func captureFullSlide(
        session: SFSlidevSession
    ) async -> UIImage? {
        guard !Task.isCancelled, let webView = session.webView, !webView.isLoading,
              webView.bounds.width >= 1,
              webView.bounds.height >= 1 else {
            return nil
        }
        let revision = session.contentRevision
        let bounds = webView.bounds
        let config = makeSnapshotConfiguration(for: bounds)
        let snapshot: UIImage? = await withCheckedContinuation { continuation in
            webView.takeSnapshot(with: config) { image, _ in
                continuation.resume(returning: image)
            }
        }
        guard !Task.isCancelled, session.webView === webView, !webView.isLoading,
              session.contentRevision == revision, webView.bounds == bounds else { return nil }
        return snapshot
    }

    public static func captureCroppedRegion(
        session: SFSlidevSession,
        normalizedRect: CGRect
    ) async -> UIImage? {
        guard let full = await captureFullSlide(session: session) else {
            return nil
        }
        return cropNormalizedRegion(normalizedRect, from: full)
    }

    /// Encodes a captured slide image into an explicit sRGB JPEG payload ready for `SFImageCard`.
    public static func prepareCanvasImagePayload(
        image: UIImage,
        slideIndex: Int,
        maxPixelDimension: CGFloat = 2048,
        jpegQuality: CGFloat = 0.85
    ) -> PreparedPayload? {
        let pxW = image.size.width * image.scale
        let pxH = image.size.height * image.scale
        guard pxW.isFinite, pxH.isFinite, pxW >= 1, pxH >= 1,
              maxPixelDimension.isFinite, maxPixelDimension >= 1,
              (0...1).contains(jpegQuality) else { return nil }

        let maxPx = max(pxW, pxH)
        let encodeScale = maxPx > maxPixelDimension ? (maxPixelDimension / maxPx) : 1.0
        let encodeSize = CGSize(
            width: max(1, (pxW * encodeScale).rounded()),
            height: max(1, (pxH * encodeScale).rounded())
        )
        guard let srgb = SFDesignTokens.renderSRGBImage(size: encodeSize, scale: 1.0, opaque: true, draw: { _ in
            image.draw(in: CGRect(origin: .zero, size: encodeSize))
        }), let jpegData = srgb.jpegData(compressionQuality: jpegQuality) else {
            return nil
        }

        let longEdgeWorld: CGFloat = 480
        let worldSize: CGSize = pxW >= pxH
            ? CGSize(width: longEdgeWorld, height: max(90, (longEdgeWorld * pxH / pxW).rounded()))
            : CGSize(width: max(90, (longEdgeWorld * pxW / pxH).rounded()), height: longEdgeWorld)

        let page = max(1, slideIndex)
        return PreparedPayload(
            size: worldSize,
            fileName: "slidev_p\(page).jpg",
            caption: "Slidev 第 \(page) 页",
            jpegData: jpegData
        )
    }
}
