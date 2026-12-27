import UIKit
import XCTest
import SFModel
@testable import SampiFolioApp

@MainActor
final class ExportAndThumbnailTests: XCTestCase {
    private func input(_ size: CGSize = CGSize(width: 64, height: 90),
                       page: Int = 0, revision: Int = 0, pdf: Bool = true) -> PageThumbnailService.SnapshotInput {
        PageThumbnailService.SnapshotInput(
            notebookId: "book", pageId: "p", pageIndex: page, revision: revision,
            paperStyle: .blank, paperTheme: .warmIvory, paperOpacity: 100,
            cards: [], hasPDF: pdf, targetSize: size, displayScale: 1
        )
    }

    private func image() -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 64, height: 90), format: format).image { ctx in
            UIColor.red.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 90))
        }
    }

    func testClearCancelsCoalescedWaitersAndOldProviderCannotConsumeNewFlight() async throws {
        let service = PageThumbnailService()
        var providers: [(UIImage?) -> Void] = []
        let provider: (Int, CGFloat, @escaping (UIImage?) -> Void) -> Void = { _, _, finish in
            providers.append(finish)
        }
        var cancellations = 0
        for _ in 0..<2 {
            service.requestThumbnail(input: input(), pdfProvider: provider) { _, result in
                XCTAssertNil(result)
                cancellations += 1
            }
        }
        XCTAssertEqual(providers.count, 1)
        let old = try XCTUnwrap(providers.first)
        service.clearAll()
        XCTAssertEqual(cancellations, 2)
        let rendered = expectation(description: "Replacement PDF thumbnail")
        var deliveries = 0
        service.requestThumbnail(input: input(), pdfProvider: provider) { _, result in
            XCTAssertNotNil(result)
            deliveries += 1
            rendered.fulfill()
        }
        XCTAssertEqual(providers.count, 2)
        old(nil)
        old(image())
        await Task.yield()
        XCTAssertEqual(deliveries, 0)
        let fresh = try XCTUnwrap(providers.last)
        fresh(image())
        fresh(image())
        await fulfillment(of: [rendered], timeout: 5)
        XCTAssertEqual(deliveries, 1)
        XCTAssertEqual(cancellations, 2)
    }

    func testNotebookInvalidationIncludesUncachedPagesAndRejectsStaleRevision() {
        let service = PageThumbnailService()
        var cancelled = 0
        service.requestThumbnail(input: input(), pdfProvider: { _, _, _ in }) { _, image in
            XCTAssertNil(image)
            cancelled += 1
        }
        service.invalidateNotebook("other")
        XCTAssertEqual(cancelled, 0)
        service.invalidateNotebook("book")
        XCTAssertEqual(cancelled, 1)
        XCTAssertEqual(service.revision(for: "book", pageId: "p"), 1)
        service.requestThumbnail(input: input(), pdfProvider: { _, _, _ in XCTFail("Stale request") }) { _, image in
            XCTAssertNil(image)
            cancelled += 1
        }
        XCTAssertEqual(cancelled, 2)
        service.invalidate(notebookId: "book", pageId: "p")
        XCTAssertEqual(service.revision(for: "book", pageId: "p"), 2)
    }

    func testThumbnailDimensionsAndPDFIdentity() {
        let service = PageThumbnailService()
        var rejected = 0
        for width in [CGFloat.nan, .infinity, -.infinity, -1, 0, 2049, .greatestFiniteMagnitude] {
            service.requestThumbnail(input: input(CGSize(width: width, height: 90)), pdfProvider: nil) { _, image in
                XCTAssertNil(image)
                rejected += 1
            }
        }
        XCTAssertEqual(rejected, 7)
        var keys = Set<NSString>()
        for snapshot in [input(pdf: false), input(), input(page: 1)] {
            service.requestThumbnail(input: snapshot, pdfProvider: nil) { key, _ in keys.insert(key.cacheKey) }
        }
        XCTAssertEqual(keys.count, 3)
    }

    func testLatestPageCaptureWinsAndCancellationIsSilent() throws {
        let coordinator = WorkspaceExportCoordinator()
        let presenter = UIViewController()
        var callbacks: [(UIImage?) -> Void] = []
        var errors: [String] = []
        @MainActor func start() {
            coordinator.exportCurrentPage(format: .png, notebookId: "book", pageNumber: 1,
                                          from: presenter, sourceView: presenter.view,
                                          onError: { errors.append($0) }, capture: { callbacks.append($0) })
        }
        start()
        start()
        XCTAssertEqual(callbacks.count, 2)
        let first = try XCTUnwrap(callbacks.first)
        first(nil)
        XCTAssertTrue(errors.isEmpty)
        let last = try XCTUnwrap(callbacks.last)
        last(nil)
        last(nil)
        XCTAssertEqual(errors.count, 1)
        start()
        coordinator.cancelPendingExports()
        callbacks.last?(nil)
        XCTAssertEqual(errors.count, 1)
    }

    func testMediaDownsamplingHonorsPixelBudgetAndRejectsCorruptBytes() throws {
        let data = try XCTUnwrap(image().pngData())
        let item = SFImageCard(worldRect: CGRect(x: 0, y: 0, width: 64, height: 90), fileName: "image.png")
        let small = try XCTUnwrap(ThumbnailMedia.decode(.image(item, data), store: nil, maxPixelSize: 32)?.cgImage)
        XCTAssertEqual(max(small.width, small.height), 32)
        XCTAssertNil(ThumbnailMedia.decode(.image(item, Data([0, 1])), store: nil, maxPixelSize: 32))
    }

    func testPageEncodersAndOrderedBookWriter() async throws {
        let source = image()
        let png = try XCTUnwrap(WorkspaceExportCoordinator.encodePage(source, format: .png))
        XCTAssertEqual(UIImage(data: png)?.cgImage?.width, 64)
        let pdf = try XCTUnwrap(WorkspaceExportCoordinator.encodePage(source, format: .pdf))
        let provider = try XCTUnwrap(CGDataProvider(data: pdf as CFData))
        let document = try XCTUnwrap(CGPDFDocument(provider))
        XCTAssertEqual(document.numberOfPages, 1)
        XCTAssertEqual(document.page(at: 1)?.getBoxRect(.mediaBox).size, source.size)
        let cg = try XCTUnwrap(source.cgImage)
        let writer = WorkspacePDFWriter(notebookId: "book", pageCount: 2, pageSize: source.size)
        let tape = SFTapeMask(worldRect: CGRect(x: 4, y: 10, width: 50, height: 32))
        let overlay = try XCTUnwrap(WorkspaceExportCoordinator.overlayPDF([.tape(tape)], size: source.size))
        let first = await writer.append(cg, overlay: overlay)
        let second = await writer.append(cg, overlay: nil)
        let closed = await writer.close(expectedPages: 2)
        XCTAssertTrue(first && second && closed)
        XCTAssertEqual(CGPDFDocument(writer.url as CFURL)?.numberOfPages, 2)
        let late = await writer.append(cg, overlay: nil)
        XCTAssertFalse(late)
        await writer.discard()
        XCTAssertFalse(FileManager.default.fileExists(atPath: writer.directory.path))
    }

    func testIncompletePDFIsRemovedAndGeoChromeStaysOutOfCapture() async throws {
        let source = image()
        let writer = WorkspacePDFWriter(notebookId: "book", pageCount: 2, pageSize: source.size)
        let cg = try XCTUnwrap(source.cgImage)
        let started = await writer.append(cg, overlay: nil)
        let closed = await writer.close(expectedPages: 2)
        XCTAssertTrue(started)
        XCTAssertFalse(closed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: writer.directory.path))

        let layer = CanvasOverlayLayerView(frame: CGRect(origin: .zero, size: source.size))
        layer.display([.geogebra(SFGeoGebraCard(worldRect: layer.bounds, ggbBase64: "YQ=="), Data())])
        let view = try XCTUnwrap(layer.cardViewsForTesting.first)
        layer.withChromeHidden { XCTAssertTrue(view.isHidden) }
        XCTAssertFalse(view.isHidden)
    }
}
