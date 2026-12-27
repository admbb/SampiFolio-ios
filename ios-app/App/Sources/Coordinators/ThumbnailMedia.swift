import UIKit
import ImageIO
import SFStorage

/// Bound concurrent blob reads and decode only the pixels needed by the shelf.
enum ThumbnailMedia {
    static let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "org.sampifolio.thumbnail.media"
        queue.qualityOfService = .utility
        queue.maxConcurrentOperationCount = 2
        return queue
    }()

    static func decode(_ card: OverlayCard, store: SFMediaBlobStore?, maxPixelSize: Int) -> UIImage? {
        let data: Data
        let hash: String?
        switch card {
        case .image(let item, let bytes): (hash, data) = (item.assetHash, bytes)
        case .geogebra(let item, let bytes): (hash, data) = (item.assetHash, bytes)
        default: return nil
        }
        guard let bytes = store?.resolve(assetHash: hash, fallbackInline: data) ?? (data.isEmpty ? nil : data),
              let source = CGImageSourceCreateWithData(bytes as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, min(2048, maxPixelSize))
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }
}
