import Foundation
import CoreGraphics

/// Exactly one page is submitted at a time. Keep the file-backed PDF context
/// off the main actor, including creation, compression, validation and cleanup.
actor WorkspacePDFWriter {
    nonisolated let directory: URL
    nonisolated let url: URL
    let bounds: CGRect
    private var context: CGContext?
    private var closed = false

    init(notebookId: String, pageCount: Int, pageSize: CGSize) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        directory = folder
        url = folder.appendingPathComponent("\(notebookId)-all-\(pageCount)p.pdf")
        bounds = CGRect(origin: .zero, size: pageSize)
    }

    func append(_ image: CGImage, overlay: Data?) -> Bool {
        guard !closed else { return false }
        if context == nil {
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            } catch { return false }
            var box = bounds
            context = CGContext(url as CFURL, mediaBox: &box, nil)
        }
        guard let context else { return false }
        let overlayPage: CGPDFPage?
        if let overlay {
            guard let provider = CGDataProvider(data: overlay as CFData),
                  let document = CGPDFDocument(provider), let page = document.page(at: 1) else { return false }
            overlayPage = page
        } else {
            overlayPage = nil
        }
        context.beginPDFPage(nil)
        context.draw(image, in: bounds)
        if let overlayPage { context.drawPDFPage(overlayPage) }
        context.endPDFPage()
        return true
    }

    func close(expectedPages: Int) -> Bool {
        guard !closed else { return false }
        closed = true
        context?.closePDF()
        context = nil
        guard expectedPages > 0, let document = CGPDFDocument(url as CFURL),
              document.numberOfPages == expectedPages else {
            try? FileManager.default.removeItem(at: directory)
            return false
        }
        return true
    }

    func discard() {
        if !closed { _ = close(expectedPages: 0) }
        else { try? FileManager.default.removeItem(at: directory) }
    }
}
