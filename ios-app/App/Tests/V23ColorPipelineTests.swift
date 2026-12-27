import UIKit
import XCTest
import ImageIO
import Metal
import SFModel
import SFUIKitDesign
import SFInkCanvas
import SFNotebookFeature
@testable import SampiFolioApp

@MainActor
final class V23ColorPipelineTests: XCTestCase {

    // Helper: read 8-bit sRGB RGBA pixel from a CGImage converted into named sRGB.
    private func sampleRGBA(_ cgImage: CGImage, x: Int, y: Int) throws -> (r: Int, g: Int, b: Int, a: Int) {
        guard let ctx = SFColorSpace.makeSRGBContext(
            width: cgImage.width,
            height: cgImage.height,
            alphaInfo: .premultipliedLast
        ) else {
            XCTFail("Failed to allocate sRGB sampling context")
            return (0, 0, 0, 0)
        }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height))
        let ptr = try XCTUnwrap(ctx.data).assumingMemoryBound(to: UInt8.self)
        let cx = max(0, min(cgImage.width - 1, x))
        let cy = max(0, min(cgImage.height - 1, y))
        let offset = cy * ctx.bytesPerRow + cx * 4
        return (Int(ptr[offset]), Int(ptr[offset + 1]), Int(ptr[offset + 2]), Int(ptr[offset + 3]))
    }

    private func maxChannelError(_ a: (r: Int, g: Int, b: Int, a: Int), _ expectedARGB: UInt32) -> Int {
        let er = Int((expectedARGB >> 16) & 0xFF)
        let eg = Int((expectedARGB >> 8) & 0xFF)
        let eb = Int(expectedARGB & 0xFF)
        return max(abs(a.r - er), abs(a.g - eg), abs(a.b - eb))
    }

    // MARK: - 01–03: ARGB Round-Trip, Dynamic/P3 Conversion & Invalid Color Rejection

    func testV23ARGBRoundTripDynamicP3AndInvalidRejection() throws {
        let traits = UITraitCollection(userInterfaceStyle: .light)
        let samples: [UInt32] = Array(SFDesignTokens.inkPalette.prefix(6)) + [
            0xFF000000, 0xFFFFFFFF, 0xFF808080, 0xFF404040,
            0x80000000, 0x73F59E0B, 0x17FFFFFF, 0x00000000
        ]
        for expected in samples {
            let color = SFDesignTokens.uiColor(argb: expected)
            let roundTrip = try XCTUnwrap(SFDesignTokens.argb(from: color, traitCollection: traits))
            XCTAssertEqual(roundTrip, expected, String(format: "Expected 0x%08X, got 0x%08X", expected, roundTrip))
        }

        // Dynamic light/dark resolution uses the caller's traitCollection
        let dynamic = UIColor { t in
            t.userInterfaceStyle == .dark
                ? SFDesignTokens.uiColor(argb: 0xFF1E2126)
                : SFDesignTokens.uiColor(argb: 0xFFFAF8F2)
        }
        XCTAssertEqual(SFDesignTokens.argb(from: dynamic, traitCollection: UITraitCollection(userInterfaceStyle: .light)), 0xFFFAF8F2)
        XCTAssertEqual(SFDesignTokens.argb(from: dynamic, traitCollection: UITraitCollection(userInterfaceStyle: .dark)), 0xFF1E2126)

        // Display P3 color matches independent CGColor.converted(to: sRGB) within <= 1/255
        let p3 = UIColor(displayP3Red: 0.25, green: 0.55, blue: 0.85, alpha: 1.0)
        let convertedARGB = try XCTUnwrap(SFDesignTokens.argb(from: p3, traitCollection: traits))
        let srgb = try XCTUnwrap(SFColorSpace.sRGB)
        let refCG = try XCTUnwrap(p3.cgColor.converted(to: srgb, intent: .defaultIntent, options: nil))
        let refComps = try XCTUnwrap(refCG.components)
        let refARGB = try XCTUnwrap(SFColorSpace.packSRGB8(r: refComps[0], g: refComps[1], b: refComps[2], a: refCG.alpha))
        let err = maxChannelError(
            (Int((convertedARGB >> 16) & 0xFF), Int((convertedARGB >> 8) & 0xFF), Int(convertedARGB & 0xFF), 255),
            refARGB
        )
        XCTAssertLessThanOrEqual(err, 1)

        // Pattern color & non-finite components must be rejected (return nil)
        let tinyImg = try XCTUnwrap(SFDesignTokens.renderSRGBImage(size: CGSize(width: 4, height: 4), scale: 1.0, opaque: true) { _ in
            UIColor.red.setFill()
            UIRectFill(CGRect(x: 0, y: 0, width: 4, height: 4))
        })
        XCTAssertNil(SFDesignTokens.argb(from: UIColor(patternImage: tinyImg), traitCollection: traits))
        XCTAssertNil(SFColorSpace.packSRGB8(r: .nan, g: 0.5, b: 0.5, a: 1.0))
        XCTAssertNil(SFColorSpace.packSRGB8(r: .infinity, g: 0.5, b: 0.5, a: 1.0))
    }

    // MARK: - 05–06 & 17: Unified Paper Themes, Single Rule Alpha & Cache Key Differentiation

    func testV23ThumbnailPaperColorsAndCacheKeyDifferentiation() throws {
        let thumbs = PageThumbnailService()
        for theme in SFPaperTheme.allCases {
            for (dark, follow) in [(false, false), (true, false), (true, true)] {
                let expected = theme.resolvedColors(darkMode: dark, followSystemDark: follow)
                let input = PageThumbnailService.SnapshotInput(
                    notebookId: "v23-nb",
                    pageId: "theme-\(theme.rawValue)",
                    pageIndex: 0,
                    revision: 0,
                    paperStyle: .blank,
                    paperTheme: theme,
                    paperOpacity: 100,
                    cards: [],
                    hasPDF: false,
                    targetSize: CGSize(width: 64, height: 64),
                    displayScale: 1.0,
                    isDarkAppearance: dark,
                    followSystemDark: follow
                )
                let exp = expectation(description: "thumb-\(theme.rawValue)-\(dark)-\(follow)")
                var outImg: UIImage?
                thumbs.requestThumbnail(input: input, pdfProvider: nil) { _, img in
                    outImg = img
                    exp.fulfill()
                }
                wait(for: [exp], timeout: 5)
                let cg = try XCTUnwrap(outImg?.cgImage)
                XCTAssertTrue(SFColorSpace.isSRGB(cg.colorSpace), "Thumbnail must be tagged sRGB")
                let px = try sampleRGBA(cg, x: 32, y: 32)
                let delta = maxChannelError(px, expected.page)
                XCTAssertLessThanOrEqual(
                    delta, 1,
                    "Theme \(theme.displayName) dark=\(dark) follow=\(follow) expected \(String(format: "#%06X", expected.page & 0xFFFFFF)) got (\(px.r),\(px.g),\(px.b))"
                )
            }
        }

        // Verify grid opacity 0 vs 50 vs 100 produce distinct RequestKeys and distinct thumbnails on darkSlate
        var keys: [NSString] = []
        for op: UInt8 in [0, 50, 100] {
            let input = PageThumbnailService.SnapshotInput(
                notebookId: "v23-grid",
                pageId: "p-grid",
                pageIndex: 0,
                revision: 0,
                paperStyle: .grid,
                paperTheme: .darkSlate,
                paperOpacity: op,
                cards: [],
                hasPDF: false,
                targetSize: CGSize(width: 90, height: 90),
                displayScale: 1.0,
                isDarkAppearance: true,
                followSystemDark: true
            )
            let exp = expectation(description: "grid-\(op)")
            thumbs.requestThumbnail(input: input, pdfProvider: nil) { key, img in
                XCTAssertNotNil(img)
                keys.append(key.cacheKey)
                exp.fulfill()
            }
            wait(for: [exp], timeout: 5)
        }
        XCTAssertEqual(Set(keys).count, 3, "Changing paper opacity must invalidate RequestKey cache")
    }

    // MARK: - 09: Channel Order (No Red/Blue Swap in RGBA Upload / BGRA Readback)

    func testV23ChannelOrderNoRedBlueSwap() throws {
        // BGRA8 little-endian memory order: [B, G, R, A]
        let bgraBytes: [UInt8] = [
            0, 0, 255, 255,   // pure red
            255, 0, 0, 255    // pure blue
        ]
        let bgraImg = try XCTUnwrap(
            SFColorSpace.makeBGRA8Image(data: Data(bgraBytes), width: 2, height: 1, bytesPerRow: 8)
        )
        XCTAssertTrue(SFColorSpace.isSRGB(bgraImg.colorSpace))
        let pRed = try sampleRGBA(bgraImg, x: 0, y: 0)
        let pBlue = try sampleRGBA(bgraImg, x: 1, y: 0)
        XCTAssertEqual(maxChannelError(pRed, 0xFFFF0000), 0)
        XCTAssertEqual(maxChannelError(pBlue, 0xFF0000FF), 0)
    }

    // MARK: - 10–11: PDF RGB/Gray/CMYK Rasterization & Formula CGColor Tagging

    func testV23PDFMultiColorSpaceRasterizationAndFormulaCGColor() throws {
        let fColor = try XCTUnwrap(SFColorSpace.cgColor(argb: 0xFF2563EB))
        XCTAssertTrue(SFColorSpace.isSRGB(fColor.colorSpace))

        // Build in-memory 300×100 PDF containing RGB red, Gray 0.5, and CMYK cyan swatches
        let pdfData = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 300, height: 100)
        let consumer = try XCTUnwrap(CGDataConsumer(data: pdfData))
        let pdfCtx = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &box, nil))
        pdfCtx.beginPDFPage(nil)
        pdfCtx.setFillColor(try XCTUnwrap(SFColorSpace.cgColor(argb: 0xFFFF0000)))
        pdfCtx.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
        pdfCtx.setFillColor(gray: 0.5, alpha: 1.0)
        pdfCtx.fill(CGRect(x: 100, y: 0, width: 100, height: 100))
        pdfCtx.setFillColor(cyan: 1.0, magenta: 0.0, yellow: 0.0, black: 0.0, alpha: 1.0)
        pdfCtx.fill(CGRect(x: 200, y: 0, width: 100, height: 100))
        pdfCtx.endPDFPage()
        pdfCtx.closePDF()

        let provider = try XCTUnwrap(CGDataProvider(data: pdfData))
        let doc = try XCTUnwrap(CGPDFDocument(provider))
        let page = try XCTUnwrap(doc.page(at: 1))
        let rasterCtx = try XCTUnwrap(SFColorSpace.makeSRGBContext(width: 300, height: 100, alphaInfo: .premultipliedLast))
        rasterCtx.drawPDFPage(page)
        let rasterCG = try XCTUnwrap(rasterCtx.makeImage())
        XCTAssertTrue(SFColorSpace.isSRGB(rasterCG.colorSpace))

        let rgbPx = try sampleRGBA(rasterCG, x: 50, y: 50)
        XCTAssertLessThanOrEqual(maxChannelError(rgbPx, 0xFFFF0000), 2)
        let grayPx = try sampleRGBA(rasterCG, x: 150, y: 50)
        XCTAssertEqual(grayPx.r, grayPx.g, accuracy: 2)
        XCTAssertEqual(grayPx.g, grayPx.b, accuracy: 2)
        let cmykPx = try sampleRGBA(rasterCG, x: 250, y: 50)
        XCTAssertLessThan(cmykPx.r, cmykPx.b, "CMYK cyan swatch must map to cyan-dominant sRGB")
    }

    // MARK: - 14–16: 16-Color sRGB Chart PNG/PDF Round-Trip & Handout Flatten

    func testV23SRGB16ChartPNGAndPDFAndHandoutFlatten() throws {
        let hexColors: [UInt32] = [
            0xFF000000, 0xFFFFFFFF, 0xFF808080, 0xFF404040,
            0xFFFF0000, 0xFF00FF00, 0xFF0000FF, 0xFF007AFF,
            0xFF2563EB, 0xFFF59E0B, 0xFF1D273B, 0xFFFAF8F2,
            0xFFEFF6EE, 0xFF1E2126, 0xFF18352B, 0xFFD8D3C8
        ]
        let chartImg = try XCTUnwrap(SFDesignTokens.renderSRGBImage(size: CGSize(width: 256, height: 256), scale: 1.0, opaque: true) { ctx in
            for (i, argb) in hexColors.enumerated() {
                let x = (i % 4) * 64
                let y = (i / 4) * 64
                SFDesignTokens.uiColor(argb: argb, forceOpaque: true).setFill()
                ctx.fill(CGRect(x: x, y: y, width: 64, height: 64))
            }
        })
        let pngData = try XCTUnwrap(chartImg.pngData())
        let imgSrc = try XCTUnwrap(CGImageSourceCreateWithData(pngData as CFData, nil))
        let decodedCG = try XCTUnwrap(CGImageSourceCreateImageAtIndex(imgSrc, 0, nil))
        XCTAssertEqual(decodedCG.bitsPerComponent, 8)
        XCTAssertTrue(SFColorSpace.isSRGB(decodedCG.colorSpace), "Exported PNG must carry sRGB color space")
        for (i, expected) in hexColors.enumerated() {
            let cx = (i % 4) * 64 + 32
            let cy = (i / 4) * 64 + 32
            let px = try sampleRGBA(decodedCG, x: cx, y: cy)
            XCTAssertLessThanOrEqual(maxChannelError(px, expected), 1, "PNG swatch #\(i) mismatch")
        }

        // PDF export + sRGB re-rasterization
        let pdfRenderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 256, height: 256))
        let pdfBytes = pdfRenderer.pdfData { ctx in
            ctx.beginPage()
            chartImg.draw(in: CGRect(x: 0, y: 0, width: 256, height: 256))
        }
        let pdfProvider = try XCTUnwrap(CGDataProvider(data: pdfBytes as CFData))
        let pdfDoc = try XCTUnwrap(CGPDFDocument(pdfProvider))
        let pdfPage = try XCTUnwrap(pdfDoc.page(at: 1))
        let pdfRaster = try XCTUnwrap(SFColorSpace.makeSRGBContext(width: 256, height: 256, alphaInfo: .noneSkipLast))
        pdfRaster.drawPDFPage(pdfPage)
        let pdfCG = try XCTUnwrap(pdfRaster.makeImage())
        for (i, expected) in hexColors.enumerated() {
            let cx = (i % 4) * 64 + 32
            let cy = (i / 4) * 64 + 32
            let px = try sampleRGBA(pdfCG, x: cx, y: cy)
            XCTAssertLessThanOrEqual(maxChannelError(px, expected), 2, "PDF swatch #\(i) mismatch")
        }

        // Handout student flattenImage must be opaque 8-bit sRGB and replace answer region solidly
        let flattened = HandoutPDFGenerator.flattenImage(
            chartImg,
            maskingNormalizedRects: [CGRect(x: 0, y: 0, width: 0.5, height: 0.5)],
            scale: 1.0
        )
        let flatCG = try XCTUnwrap(flattened.cgImage)
        XCTAssertEqual(flatCG.bitsPerComponent, 8)
        XCTAssertTrue(SFColorSpace.isSRGB(flatCG.colorSpace))
        let maskedPx = try sampleRGBA(flatCG, x: 32, y: 32)
        XCTAssertLessThanOrEqual(maxChannelError(maskedPx, 0xFFF0F2F7), 1)
    }

    // MARK: - Layer Color Space Tag

    func testHandoutMaskFitsPrintSlotAndStaysOpaque() throws {
        let source = try XCTUnwrap(SFDesignTokens.renderSRGBImage(
            size: CGSize(width: 640, height: 320), scale: 1, opaque: true
        ) { context in
            context.setFillColor(UIColor.black.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: 640, height: 320))
        })
        let image = HandoutPDFGenerator.flattenImage(source, maskingNormalizedRects: [
            CGRect(x: 0, y: 0, width: 0.5, height: 1)
        ], scale: 2, fitting: CGSize(width: 100, height: 100))
        let cg = try XCTUnwrap(image.cgImage)
        XCTAssertEqual(cg.width, 200)
        XCTAssertEqual(cg.height, 100)
        let covered = try sampleRGBA(cg, x: 50, y: 50)
        XCTAssertLessThanOrEqual(maxChannelError(covered, 0xFFF0F2F7), 1)
        let visible = try sampleRGBA(cg, x: 150, y: 50)
        XCTAssertLessThan(visible.r, 5)
    }

    func testStudentHandoutCoversReversedAndSubpixelMasks() throws {
        let source = try XCTUnwrap(SFDesignTokens.renderSRGBImage(
            size: CGSize(width: 32, height: 32), scale: 1, opaque: true
        ) { context in
            context.setFillColor(UIColor.black.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        })
        let image = HandoutPDFGenerator.flattenImage(source, maskingNormalizedRects: [
            CGRect(x: 0.5, y: 1, width: -0.5, height: -1),
            CGRect(x: 0.75, y: 0, width: 0.001, height: 1)
        ], scale: 1)
        let cg = try XCTUnwrap(image.cgImage)
        let broad = try sampleRGBA(cg, x: 8, y: 16)
        XCTAssertLessThanOrEqual(maxChannelError(broad, 0xFFF0F2F7), 1)
        let thin = try sampleRGBA(cg, x: 24, y: 16)
        XCTAssertGreaterThan(thin.r, 180)
        XCTAssertEqual(try sampleRGBA(cg, x: 30, y: 16).r, 0)
    }

    func testV23NamedSRGBColorSpaceAvailable() {
        XCTAssertNotNil(SFColorSpace.sRGB)
        XCTAssertTrue(SFColorSpace.isSRGB(SFColorSpace.sRGB))
    }
}
