import XCTest
import UIKit
import Metal
import CSampiFolioCore
import SFModel
import SFMediaWindowFeature
@testable import SFMetalRenderer
@testable import SampiFolioApp

// MARK: - Shared helpers

private let pngMagic: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

/// Deterministic solid-color PNG at an exact pixel size (scale = 1).
private func makeSolidPNG(width: Int, height: Int, red: CGFloat = 1, green: CGFloat = 0, blue: CGFloat = 0) -> Data {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    format.opaque = false
    let renderer = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format)
    let image = renderer.image { ctx in
        UIColor(red: red, green: green, blue: blue, alpha: 1).setFill()
        ctx.fill(CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
    }
    return image.pngData()!
}

/// Incompressible pseudo-random RGBA image used to force the lossless downsample loop.
private func makeNoiseImage(width: Int, height: Int) -> UIImage {
    var state: UInt32 = 0x9E3779B9
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    for i in stride(from: 0, to: pixels.count, by: 4) {
        state &+= 0x6D2B79F5
        var x = state
        x ^= x << 13
        x ^= x >> 17
        x ^= x << 5
        pixels[i]     = UInt8((x >> 24) & 0xFF)
        pixels[i + 1] = UInt8((x >> 16) & 0xFF)
        pixels[i + 2] = UInt8((x >> 8) & 0xFF)
        pixels[i + 3] = 0xFF
    }
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    let provider = CGDataProvider(data: Data(pixels) as CFData)!
    let cgImage = CGImage(
        width: width,
        height: height,
        bitsPerComponent: 8,
        bitsPerPixel: 32,
        bytesPerRow: width * 4,
        space: colorSpace,
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
        provider: provider,
        decode: nil,
        shouldInterpolate: false,
        intent: .defaultIntent
    )!
    return UIImage(cgImage: cgImage)
}

/// Reads a pixel from a `premultipliedFirst | byteOrder32Little` BGRA8 image (the format
/// produced by `FrameCompositor.renderOffscreenPageImageAsync` / `SFColorSpace.makeBGRA8Image`).
private func sampleRGB(_ image: CGImage, x: Int, y: Int) -> (r: Int, g: Int, b: Int)? {
    guard let data = image.dataProvider?.data, let ptr = CFDataGetBytePtr(data) else { return nil }
    let bpp = image.bitsPerPixel / 8
    guard bpp >= 3 else { return nil }
    let offset = y * image.bytesPerRow + x * bpp
    guard offset + bpp <= CFDataGetLength(data) else { return nil }
    // Memory order for byteOrder32Little | premultipliedFirst is [B, G, R, A].
    return (Int(ptr[offset + 2]), Int(ptr[offset + 1]), Int(ptr[offset]))
}

// MARK: - 1. UnderInkCardTextureCache

final class UnderInkCardTextureCacheTests: XCTestCase {
    func testSameContentKeyReusesTextureAcrossWorldRectChanges() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let cache = UnderInkCardTextureCache(device: device)
        let png = makeSolidPNG(width: 8, height: 8)
        let cardA = SFUnderInkCard(id: "g1", worldRect: CGRect(x: 0, y: 0, width: 100, height: 100), imageData: png, opaqueBackdrop: true, contentKey: "shared")
        let cardB = SFUnderInkCard(id: "g1", worldRect: CGRect(x: 300, y: 300, width: 50, height: 50), imageData: png, opaqueBackdrop: true, contentKey: "shared")

        let texA = try XCTUnwrap(cache.entrySync(for: cardA)?.texture)
        let texB = try XCTUnwrap(cache.entrySync(for: cardB)?.texture)
        XCTAssertTrue(texA === texB, "同一 contentKey 只改 worldRect 必须复用已解码纹理")
        XCTAssertEqual(cache.cachedCount, 1)
    }

    func testChangedImageDataProducesDistinctEntry() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let cache = UnderInkCardTextureCache(device: device)
        let red = SFUnderInkCard(id: "g1", worldRect: .zero, imageData: makeSolidPNG(width: 8, height: 8, red: 1, green: 0, blue: 0), opaqueBackdrop: true)
        let blue = SFUnderInkCard(id: "g1", worldRect: .zero, imageData: makeSolidPNG(width: 8, height: 8, red: 0, green: 0, blue: 1), opaqueBackdrop: true)
        XCTAssertNotEqual(red.contentKey, blue.contentKey, "imageData 变化必须改变 contentKey")

        _ = cache.entrySync(for: red)
        XCTAssertEqual(cache.cachedCount, 1)
        _ = cache.entrySync(for: blue)
        XCTAssertEqual(cache.cachedCount, 2, "不同 imageData 必须产生独立的缓存项")
    }

    func testBackdropIsPartOfTextureIdentityAndLargeDecodeFitsBudget() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal unavailable") }
        let cache = UnderInkCardTextureCache(device: device, maxBytes: 4 * 1024 * 1024)
        let png = makeSolidPNG(width: 32, height: 32)
        let plain = SFUnderInkCard(id: "a", worldRect: .zero, imageData: png, contentKey: "same")
        let opaque = SFUnderInkCard(id: "b", worldRect: .zero, imageData: png, opaqueBackdrop: true, contentKey: "same")
        let a = try XCTUnwrap(cache.entrySync(for: plain))
        let b = try XCTUnwrap(cache.entrySync(for: opaque))
        XCTAssertFalse(a.texture === b.texture)
        let large = SFUnderInkCard(id: "large", worldRect: .zero, imageData: makeSolidPNG(width: 1400, height: 1200))
        let image = try XCTUnwrap(cache.entrySync(for: large))
        XCTAssertEqual(image.naturalSize, CGSize(width: 1400, height: 1200))
        XCTAssertLessThanOrEqual(image.texture.width * image.texture.height * 4, cache.maxBytes)
        XCTAssertTrue(cache.entrySync(for: large)?.texture === image.texture)
    }

    func testLRUEvictsOldestBeyondMaxEntries() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let cache = UnderInkCardTextureCache(device: device, maxEntries: 8)

        let first = SFUnderInkCard(id: "first", worldRect: .zero, imageData: makeSolidPNG(width: 4, height: 4), opaqueBackdrop: false, contentKey: "first")
        let tex1 = cache.entrySync(for: first)?.texture
        XCTAssertNotNil(tex1)

        for i in 0..<9 {
            let card = SFUnderInkCard(id: "c\(i)", worldRect: .zero, imageData: makeSolidPNG(width: 4, height: 4, red: CGFloat(i) / 9, green: 0, blue: 0), opaqueBackdrop: false, contentKey: "c\(i)")
            _ = cache.entrySync(for: card)
        }
        XCTAssertEqual(cache.cachedCount, 8, "超过 maxEntries 必须触发 LRU 淘汰")

        let tex2 = cache.entrySync(for: first)?.texture
        XCTAssertNotNil(tex2)
        XCTAssertFalse(tex1 === tex2, "最久未用的 key 被淘汰后必须重新解码出新纹理")
    }
}

// MARK: - 2. FrameCompositor offscreen layer order

@MainActor
final class FrameCompositorUnderInkTests: XCTestCase {
    @MainActor
    func testDenseSubtileKeepsLastStrokeAndRejectsInvalidDimensions() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal unavailable") }
        let ctx = try XCTUnwrap(MetalContext())
        let compositor = try XCTUnwrap(FrameCompositor(context: ctx, tileCapacity: 32))
        var cfg = SFEngineConfig()
        cfg.tile_pool_capacity = 32
        let engine = try XCTUnwrap(sf_engine_create(cfg))
        defer {
            compositor.tearDown()
            sf_engine_destroy(engine)
        }
        let invalid = expectation(description: "Reject non-finite dimensions")
        compositor.renderOffscreenPageImageAsync(engine: engine, pageIndex: 0,
            pageSize: CGSize(width: CGFloat.infinity, height: 128), style: .blank,
            opacity: 1, densityScale: 1, theme: .pureWhite, pageFormulas: []) { image in
            XCTAssertNil(image)
            invalid.fulfill()
        }
        wait(for: [invalid], timeout: 2)

        // Enough earlier segments to cross the old 4096 global scan limit.
        // A final blue stroke must cover the red strokes at the same pixel.
        sf_engine_set_brush(engine, 0, 0, 0xFFFF0000, 12, 1)
        for i in 0...4200 {
            if i == 4200 { sf_engine_set_brush(engine, 0, 0, 0xFF0000FF, 12, 1) }
            let point: Float = i < 4100 ? 24 : 72
            for phase in [UInt8(SF_SAMPLE_PHASE_BEGAN), UInt8(SF_SAMPLE_PHASE_ENDED)] {
                var sample = SFRawInputSample()
                sample.phase = phase
                sample.force = 1
                sample.altitude = 1.5
                sample.stroke_seq = UInt32(i + 1)
                sample.timestamp_ns = UInt64(i) * 10_000_000 + UInt64(phase) * 1_000_000
                sample.x = point + Float(phase)
                sample.y = point
                XCTAssertTrue(sf_input_push_sample(engine, sample))
            }
            if i % 256 == 255 { sf_engine_flush_input(engine) }
        }
        sf_engine_flush_input(engine)
        let rendered = expectation(description: "Dense tile completed")
        var output: CGImage?
        compositor.renderOffscreenPageImageAsync(engine: engine, pageIndex: 0,
            pageSize: CGSize(width: 128, height: 128), style: .blank, opacity: 1, densityScale: 1,
            theme: .pureWhite, pageFormulas: [], maxWaitSec: 8) { image in
            output = image
            rendered.fulfill()
        }
        wait(for: [rendered], timeout: 10)
        let image = try XCTUnwrap(output)
        let color = try XCTUnwrap(sampleRGB(image, x: 72, y: 72))
        XCTAssertGreaterThan(color.b, 180)
        XCTAssertLessThan(color.r, 100)
    }

    func testUnderInkCardRendersAbovePaperInOffscreenExport() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { return }
        guard let ctx = MetalContext(), let compositor = FrameCompositor(context: ctx) else {
            return XCTFail("Failed to build FrameCompositor")
        }
        let deviceID: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                       UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8) =
            (1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16)
        let cfg = SFEngineConfig(device_id: deviceID, tile_pool_capacity: 64, max_live_vertices: 1024,
                                 max_compute_cubics: 2048, max_compute_styles: 256)
        guard let engine = sf_engine_create(cfg) else {
            return XCTFail("Failed to create Rust engine")
        }
        defer { sf_engine_destroy(engine) }

        // Solid red card centered on the A4 page (pageSize 1190 × 1684 world points).
        let card = SFUnderInkCard(
            id: "red",
            worldRect: CGRect(x: 595 - 200, y: 842 - 200, width: 400, height: 400),
            imageData: makeSolidPNG(width: 8, height: 8, red: 1, green: 0, blue: 0),
            opaqueBackdrop: true
        )

        let done = expectation(description: "offscreen render")
        var rendered: CGImage?
        compositor.renderOffscreenPageImageAsync(
            engine: engine,
            pageIndex: 0,
            renderScale: 1.0,
            style: .blank,
            opacity: 1.0,
            densityScale: 1.0,
            theme: .pureWhite,
            pageFormulas: [],
            pageUnderInkCards: [card],
            maxWaitSec: 5.0,
            darkMode: false,
            followSystemDark: false
        ) { image in
            rendered = image
            done.fulfill()
        }
        wait(for: [done], timeout: 10)

        let image = try XCTUnwrap(rendered)
        XCTAssertEqual(image.width, 1190)
        XCTAssertEqual(image.height, 1684)

        // Card center must be red (Pass 2b rendered above the paper backdrop).
        let center = try XCTUnwrap(sampleRGB(image, x: 595, y: 842))
        XCTAssertGreaterThan(center.r, 200, "卡片中心应为红色")
        XCTAssertLessThan(center.g, 100, "卡片中心不应混入绿色")
        XCTAssertLessThan(center.b, 100, "卡片中心不应混入蓝色")

        // A point far outside the card must stay pure-white paper (card is localized).
        let paper = try XCTUnwrap(sampleRGB(image, x: 100, y: 100))
        XCTAssertGreaterThan(paper.r, 240)
        XCTAssertGreaterThan(paper.g, 240)
        XCTAssertGreaterThan(paper.b, 240)
    }
}

// MARK: - 3 & 4. GeoGebraCardView / CanvasOverlayLayerView pass-through

@MainActor
final class GeoGebraCardUITests: XCTestCase {
    private func makeCardView() -> GeoGebraCardView {
        let view = GeoGebraCardView(title: "测试图形")
        view.frame = CGRect(x: 100, y: 100, width: 300, height: 200)
        view.setNeedsLayout()
        view.layoutIfNeeded()
        return view
    }

    func testGeoGebraCardViewIsTransparentHotRegion() throws {
        let view = makeCardView()
        XCTAssertEqual(view.backgroundColor, .clear, "GeoGebra 卡片必须是透明热区，让底纸/PDF 透出")
        XCTAssertTrue(view.imageView.isHidden, "GeoGebra 卡片不得再持有预览 UIImageView")
        XCTAssertFalse(view.allowBodyHit, "非编辑模式下卡片本体必须穿透")

        // 命中 badgeButton
        let badgePoint = view.badgeButton.center
        XCTAssertTrue(view.hitTest(badgePoint, with: nil) === view.badgeButton, "必须命中 badgeButton")

        // 本体穿透
        XCTAssertNil(view.hitTest(CGPoint(x: 30, y: 30), with: nil), "卡片本体必须穿透（返回 nil）")
    }

    func testOverlayPassThroughBodyAndHitsBadge() throws {
        let overlay = CanvasOverlayLayerView(frame: CGRect(x: 0, y: 0, width: 1024, height: 768))
        let ggb = SFGeoGebraCard(id: "g1", worldRect: CGRect(x: 100, y: 100, width: 300, height: 200), ggbBase64: "eA==")
        overlay.display([.geogebra(ggb, Data())])

        let geoView = try XCTUnwrap(overlay.subviews.compactMap { $0 as? GeoGebraCardView }.first)
        geoView.frame = CGRect(x: 100, y: 100, width: 300, height: 200)
        geoView.setNeedsLayout()
        geoView.layoutIfNeeded()
        overlay.layoutIfNeeded()

        // 本体：穿透（返回 nil），让 Apple Pencil 直接书写
        XCTAssertNil(overlay.hitTest(CGPoint(x: 130, y: 130), with: nil), "Pencil 应穿透卡片本体")

        // badgeButton：命中
        let badgePoint = geoView.convert(geoView.badgeButton.center, to: overlay)
        XCTAssertTrue(overlay.hitTest(badgePoint, with: nil) === geoView.badgeButton, "必须命中 badgeButton")
    }

    func testBadgeAndDoubleTapWireToEditCallback() throws {
        let overlay = CanvasOverlayLayerView(frame: CGRect(x: 0, y: 0, width: 1024, height: 768))
        let ggb = SFGeoGebraCard(id: "g1", worldRect: CGRect(x: 100, y: 100, width: 300, height: 200), ggbBase64: "eA==")
        overlay.display([.geogebra(ggb, Data())])
        let geoView = try XCTUnwrap(overlay.subviews.compactMap { $0 as? GeoGebraCardView }.first)

        var editedIndex: Int?
        var editedItem: SFGeoGebraCard?
        overlay.onEditGeoGebraCard = { index, item in
            editedIndex = index
            editedItem = item
        }

        // badgeButton 触发编辑
        geoView.badgeButton.sendActions(for: .touchUpInside)
        XCTAssertEqual(editedIndex, 0)
        XCTAssertEqual(editedItem?.id, "g1")

        // 双击手势已接线（numberOfTapsRequired == 2）
        let doubleTap = geoView.gestureRecognizers?
            .compactMap { $0 as? UITapGestureRecognizer }
            .first { $0.numberOfTapsRequired == 2 }
        XCTAssertNotNil(doubleTap, "GeoGebra 卡片必须挂接双击编辑手势")
    }
}

// MARK: - 5. SFGeoGebraExportQuality

final class SFGeoGebraExportQualityTests: XCTestCase {
    func testDefaultIsHighAndPersistenceRoundTrips() {
        let key = SFGeoGebraExportQuality.defaultsKey
        let defaults = UserDefaults.standard
        let original = defaults.object(forKey: key)
        defer { defaults.set(original, forKey: key) }

        defaults.removeObject(forKey: key)
        XCTAssertEqual(SFGeoGebraExportQuality.loadPreferred(), .high, "缺省档位必须是 .high")

        for quality in SFGeoGebraExportQuality.allCases {
            quality.savePreferred()
            XCTAssertEqual(SFGeoGebraExportQuality.loadPreferred(), quality)
        }
        XCTAssertEqual(SFGeoGebraExportQuality.allCases.map(\.displayName), ["标准", "高清", "超清"])
    }
}

// MARK: - 6. optimizeGeoGebraPreviewData

final class GeoGebraPreviewOptimizeTests: XCTestCase {
    func testThreeTiersAlwaysOutputPNGWithinBudget() {
        let key = SFGeoGebraExportQuality.defaultsKey
        let defaults = UserDefaults.standard
        let original = defaults.object(forKey: key)
        defer { defaults.set(original, forKey: key) }

        // Incompressible noise forces the lossless downsample loop (never JPEG).
        let image = makeNoiseImage(width: 1536, height: 1536)
        let originalPNG = image.pngData()!
        XCTAssertGreaterThan(originalPNG.count, 4_000_000, "噪声 PNG 应超过 4 MB 红线以触发降采样")

        for quality in SFGeoGebraExportQuality.allCases {
            quality.savePreferred()
            let out = WorkspaceViewController.optimizeGeoGebraPreviewData(image, pngData: originalPNG)
            XCTAssertLessThanOrEqual(out.count, 4_000_000, "\(quality) 输出必须 ≤ 4 MB")
            XCTAssertEqual(Array(out.prefix(8)), pngMagic, "\(quality) 输出前 8 字节必须是 PNG 魔数（不得回退 JPEG）")
        }
    }

    func testSmallInputWithinBudgetIsReturnedUntouched() {
        let key = SFGeoGebraExportQuality.defaultsKey
        let defaults = UserDefaults.standard
        let original = defaults.object(forKey: key)
        defer { defaults.set(original, forKey: key) }

        let image = makeNoiseImage(width: 200, height: 200)
        let png = image.pngData()!
        SFGeoGebraExportQuality.high.savePreferred()
        let out = WorkspaceViewController.optimizeGeoGebraPreviewData(image, pngData: png)
        XCTAssertEqual(out, png, "预算内的输入应原样返回，避免无损重编码")
    }
}
