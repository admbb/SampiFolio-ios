import XCTest
import CoreGraphics
import ImageIO
import SFModel

/// Unit tests for the V31 image preprocessor (long-edge ≤1024, keeps aspect ratio, sRGB JPEG).
final class SFImagePreparerTests: XCTestCase {

    private func makeImage(width: Int, height: Int) -> CGImage? {
        guard let colorSpace = SFColorSpace.sRGB else { return nil }
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    private func decodeDimensions(from data: Data) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }
        return (image.width, image.height)
    }

    func testInvalidBudgetsAndOverflowingBitmapSizes() throws {
        let image = try XCTUnwrap(makeImage(width: 20, height: 10))
        for edge in [CGFloat.nan, .infinity, -.infinity, 0, -1] {
            XCTAssertNil(SFImagePreparer.jpegData(from: image, maxLongEdge: edge))
        }
        XCTAssertNil(SFImagePreparer.jpegData(from: image, quality: .nan))
        let data = try XCTUnwrap(SFImagePreparer.jpegData(from: image, maxLongEdge: 9.9))
        XCTAssertEqual(decodeDimensions(from: data)?.width, 9)
        XCTAssertNil(SFColorSpace.makeSRGBContext(width: .max, height: 2))
        XCTAssertNil(SFColorSpace.makeSRGBContext(width: 1, height: .max))
        XCTAssertNil(SFColorSpace.makeBGRA8Image(data: Data(), width: 2, height: 2, bytesPerRow: .max))
    }

    func testJpegDataScalesDownLongEdge() throws {
        guard let image = makeImage(width: 2000, height: 1000) else {
            throw XCTSkip("无法创建测试图像")
        }
        guard let data = SFImagePreparer.jpegData(from: image) else {
            XCTFail("jpegData 返回 nil")
            return
        }
        guard let dims = decodeDimensions(from: data) else {
            XCTFail("无法解码输出 JPEG")
            return
        }
        // 长边 ≤ 1024，且 2000×1000 按比例缩到 1024×512。
        XCTAssertLessThanOrEqual(max(dims.width, dims.height), 1024)
        XCTAssertEqual(dims.width, 1024)
        XCTAssertEqual(dims.height, 512)
    }

    func testJpegDataDoesNotUpscaleSmallImage() throws {
        guard let image = makeImage(width: 500, height: 300) else {
            throw XCTSkip("无法创建测试图像")
        }
        guard let data = SFImagePreparer.jpegData(from: image) else {
            XCTFail("jpegData 返回 nil")
            return
        }
        guard let dims = decodeDimensions(from: data) else {
            XCTFail("无法解码输出 JPEG")
            return
        }
        // 小于预算的图不放大，保持原尺寸。
        XCTAssertEqual(dims.width, 500)
        XCTAssertEqual(dims.height, 300)
    }

    func testJpegDataProducesValidJPEG() throws {
        guard let image = makeImage(width: 120, height: 80) else {
            throw XCTSkip("无法创建测试图像")
        }
        guard let data = SFImagePreparer.jpegData(from: image), !data.isEmpty else {
            XCTFail("jpegData 返回空数据")
            return
        }
        // 数据头应为 JPEG SOI 标记。
        let bytes = [UInt8](data.prefix(2))
        XCTAssertEqual(bytes, [0xFF, 0xD8])
    }
}
