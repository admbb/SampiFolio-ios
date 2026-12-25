import UIKit
import WebKit
import PencilKit
import SFUIKitDesign

/// High-DPI static snapshot, optional PencilKit ink baking, normalized-rect cropping,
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

    /// Composites a WebView snapshot with an optional `PKDrawing` in an explicit sRGB bitmap.
    public static func composeSnapshot(
        baseImage: UIImage,
        drawing: PKDrawing?,
        canvasBounds: CGRect,
        includeInk: Bool,
        scale: CGFloat = UIScreen.main.scale
    ) -> UIImage? {
        let safeScale = (scale.isFinite && scale > 0) ? scale : 2.0
        let targetSize = (canvasBounds.width >= 1 && canvasBounds.height >= 1) ? canvasBounds.size : baseImage.size
        guard targetSize.width >= 1, targetSize.height >= 1 else { return nil }

        let drawRect = CGRect(origin: .zero, size: targetSize)
        return SFDesignTokens.renderSRGBImage(size: targetSize, scale: safeScale, opaque: true) { _ in
            baseImage.draw(in: drawRect)
            if includeInk, let drawing, !drawing.strokes.isEmpty {
                let inkBounds = (canvasBounds.width >= 1 && canvasBounds.height >= 1) ? canvasBounds : drawRect
                let inkImage = drawing.image(from: inkBounds, scale: safeScale)
                inkImage.draw(in: drawRect)
            }
        }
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
        session: SFSlidevSession,
        includeInk: Bool,
        scale: CGFloat = UIScreen.main.scale
    ) async -> UIImage? {
        guard let webView = session.webView,
              webView.bounds.width >= 1,
              webView.bounds.height >= 1 else {
            return nil
        }
        let bounds = webView.bounds
        let config = makeSnapshotConfiguration(for: bounds)
        let snapshot: UIImage? = await withCheckedContinuation { continuation in
            webView.takeSnapshot(with: config) { image, _ in
                continuation.resume(returning: image)
            }
        }
        guard let snapshot else { return nil }
        let drawing = includeInk ? session.currentDrawing : nil
        return composeSnapshot(
            baseImage: snapshot,
            drawing: drawing,
            canvasBounds: bounds,
            includeInk: includeInk,
            scale: scale
        )
    }

    public static func captureCroppedRegion(
        session: SFSlidevSession,
        normalizedRect: CGRect,
        includeInk: Bool,
        scale: CGFloat = UIScreen.main.scale
    ) async -> UIImage? {
        guard let full = await captureFullSlide(session: session, includeInk: includeInk, scale: scale) else {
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
        let pxW = CGFloat(image.cgImage?.width ?? Int(image.size.width * image.scale))
        let pxH = CGFloat(image.cgImage?.height ?? Int(image.size.height * image.scale))
        guard pxW >= 1, pxH >= 1 else { return nil }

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
