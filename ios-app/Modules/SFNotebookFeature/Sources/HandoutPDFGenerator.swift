import UIKit
import SFModel
import SFUIKitDesign

/// Pure UIKit / CoreGraphics handout PDF generator (zero SwiftUI, zero PDFKit dependency).
///
/// Student Edition security (AC-37):
/// - When `options.isTeacherEdition == false`, `answer`, `solution`, and `answerHint` are NEVER drawn
///   into the PDF stream, annotations, metadata, or hidden layers.
/// - Problem images in Student Edition (and any masked answer regions) are flattened directly into
///   opaque bitmap bytes via `UIGraphicsImageRenderer` so masked answers can never be separated or extracted.
public enum HandoutPDFGenerator {
    public static let a4PageSize = CGSize(width: 595, height: 842)

    public struct HandoutOptions: Equatable {
        public var problemsPerPage: Int
        public var isTeacherEdition: Bool
        public var title: String
        public var includeSolutions: Bool

        public init(
            problemsPerPage: Int = 2,
            isTeacherEdition: Bool = false,
            title: String = "数学讲义",
            includeSolutions: Bool = true
        ) {
            self.problemsPerPage = (problemsPerPage <= 1) ? 1 : 2
            self.isTeacherEdition = isTeacherEdition
            self.title = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "数学讲义" : title
            self.includeSolutions = includeSolutions
        }
    }

    /// Generates an A4 handout PDF preserving the exact order of `problems`.
    public static func generatePDF(
        problems: [SFProblemMeta],
        imageLoader: (String) -> UIImage?,
        options: HandoutOptions
    ) -> Data {
        generatePDF(
            problems: problems,
            imageLoader: imageLoader,
            maskedRegionsProvider: nil,
            options: options
        )
    }

    /// Overload allowing normalized `[0, 1]` mask rects to be flattened into opaque bitmap pixels in Student Edition.
    public static func generatePDF(
        problems: [SFProblemMeta],
        imageLoader: (String) -> UIImage?,
        maskedRegionsProvider: ((SFProblemMeta) -> [CGRect])?,
        options: HandoutOptions
    ) -> Data {
        let pageRect = CGRect(origin: .zero, size: a4PageSize)
        let perPage = (options.problemsPerPage <= 1) ? 1 : 2
        let editionSuffix = options.isTeacherEdition ? "（教师版）" : "（学生版）"
        let fullTitle = options.title + editionSuffix

        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [
            kCGPDFContextTitle as String: fullTitle,
            kCGPDFContextCreator as String: "SampiFolio"
        ]

        let renderer = UIGraphicsPDFRenderer(bounds: pageRect, format: format)
        let totalPages = max(1, Int(ceil(Double(problems.count) / Double(perPage))))

        return renderer.pdfData { pdfContext in
            if problems.isEmpty {
                pdfContext.beginPage()
                let cg = pdfContext.cgContext
                drawPageChrome(
                    cg: cg,
                    pageRect: pageRect,
                    title: options.title,
                    isTeacherEdition: options.isTeacherEdition,
                    pageNumber: 1,
                    totalPages: 1
                )
                let emptyText = "暂无选定题目"
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: 16, weight: .medium),
                    .foregroundColor: UIColor(white: 0.45, alpha: 1.0)
                ]
                let size = (emptyText as NSString).size(withAttributes: attrs)
                (emptyText as NSString).draw(
                    at: CGPoint(x: (pageRect.width - size.width) * 0.5, y: pageRect.midY - size.height * 0.5),
                    withAttributes: attrs
                )
                return
            }

            let marginX: CGFloat = 36
            let topY: CGFloat = 58
            let bottomMargin: CGFloat = 36
            let slotGap: CGFloat = 18
            let contentWidth = pageRect.width - marginX * 2
            let contentHeight = pageRect.height - topY - bottomMargin

            for pageIdx in 0..<totalPages {
                pdfContext.beginPage()
                let cg = pdfContext.cgContext

                drawPageChrome(
                    cg: cg,
                    pageRect: pageRect,
                    title: options.title,
                    isTeacherEdition: options.isTeacherEdition,
                    pageNumber: pageIdx + 1,
                    totalPages: totalPages
                )

                let slotHeight = (perPage == 1)
                    ? contentHeight
                    : (contentHeight - slotGap) * 0.5

                let startIdx = pageIdx * perPage
                let endIdx = min(startIdx + perPage, problems.count)

                for localSlot in 0..<(endIdx - startIdx) {
                    let problemIdx = startIdx + localSlot
                    let problem = problems[problemIdx]
                    let slotY = topY + CGFloat(localSlot) * (slotHeight + slotGap)
                    let slotRect = CGRect(x: marginX, y: slotY, width: contentWidth, height: slotHeight)

                    autoreleasepool {
                        let rawImage = problem.imageFileName.flatMap { imageLoader($0) }
                        let renderedImage: UIImage?
                        if let img = rawImage {
                            if options.isTeacherEdition {
                                renderedImage = img
                            } else {
                                let masks = maskedRegionsProvider?(problem) ?? []
                                renderedImage = flattenImage(img, maskingNormalizedRects: masks, scale: 2.0, fitting: slotRect.size)
                            }
                        } else {
                            renderedImage = nil
                        }

                        drawProblemSlot(
                            cg: cg,
                            rect: slotRect,
                            displayNumber: problemIdx + 1,
                            problem: problem,
                            image: renderedImage,
                            options: options
                        )
                    }

                    if perPage == 2 && localSlot == 0 && (startIdx + 1) < endIdx {
                        let dividerY = slotY + slotHeight + slotGap * 0.5
                        cg.saveGState()
                        cg.setStrokeColor(UIColor(white: 0.84, alpha: 1.0).cgColor)
                        cg.setLineWidth(0.6)
                        cg.setLineDash(phase: 0, lengths: [4, 4])
                        cg.move(to: CGPoint(x: marginX, y: dividerY))
                        cg.addLine(to: CGPoint(x: pageRect.maxX - marginX, y: dividerY))
                        cg.strokePath()
                        cg.restoreGState()
                    }
                }
            }
        }
    }

    /// Flattens a problem image onto an opaque white bitmap and paints solid opaque mask blocks
    /// over any normalized `[0, 1]` answer rects so masked pixels cannot be recovered from the PDF.
    public static func flattenImage(
        _ image: UIImage,
        maskingNormalizedRects rects: [CGRect],
        scale: CGFloat = 2.0,
        fitting slot: CGSize? = nil
    ) -> UIImage {
        var baseSize = CGSize(width: max(1, image.size.width), height: max(1, image.size.height))
        if let slot {
            let ratio = min(1, slot.width / baseSize.width, slot.height / baseSize.height)
            baseSize = CGSize(width: max(1, baseSize.width * ratio), height: max(1, baseSize.height * ratio))
        }
        let clampedScale = scale.isFinite ? max(1.0, min(scale, 3.0)) : 1
        let drawBody: (CGContext) -> Void = { cg in
            let bounds = CGRect(origin: .zero, size: baseSize)
            UIColor.white.setFill()
            cg.fill(bounds)
            image.draw(in: bounds)

            if !rects.isEmpty {
                let maskFill = SFDesignTokens.uiColor(argb: 0xFFF0F2F7, forceOpaque: true)
                let maskBorder = SFDesignTokens.uiColor(argb: 0xFFC7D1E0, forceOpaque: true)
                for norm in rects {
                    guard norm.origin.x.isFinite, norm.origin.y.isFinite,
                      norm.width.isFinite, norm.height.isFinite else { continue }
                let clipped = norm.standardized.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
                guard !clipped.isNull, !clipped.isEmpty else { continue }
                // Round outwards in device pixels. Even a sub-point mask must
                // cover its entire source area without a translucent edge.
                let deviceRect = clipped.applying(CGAffineTransform(
                    scaleX: baseSize.width * clampedScale, y: baseSize.height * clampedScale
                )).integral
                let pixelRect = deviceRect.applying(CGAffineTransform(
                    scaleX: 1 / clampedScale, y: 1 / clampedScale
                ))
                maskFill.setFill()
                    cg.fill(pixelRect)
                    maskBorder.setStroke()
                    cg.setLineWidth(1.0)
                    cg.stroke(pixelRect)
                }
            }
        }
        if let rendered = SFDesignTokens.renderSRGBImage(size: baseSize, scale: clampedScale, opaque: true, draw: drawBody) {
            return rendered
        }
        let format = SFDesignTokens.makeSRGBRendererFormat(scale: clampedScale, opaque: true)
        return UIGraphicsImageRenderer(size: baseSize, format: format).image { ctx in
            drawBody(ctx.cgContext)
        }
    }

    private static func drawPageChrome(
        cg: CGContext,
        pageRect: CGRect,
        title: String,
        isTeacherEdition: Bool,
        pageNumber: Int,
        totalPages: Int
    ) {
        let brandBlue = UIColor(red: 0x00 / 255.0, green: 0x5F / 255.0, blue: 0xCC / 255.0, alpha: 1.0)
        let softBlue = UIColor(red: 0xE8 / 255.0, green: 0xF1 / 255.0, blue: 0xFF / 255.0, alpha: 1.0)

        // Header title
        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: UIColor(white: 0.12, alpha: 1.0)
        ]
        (title as NSString).draw(at: CGPoint(x: 36, y: 22), withAttributes: titleAttrs)

        // Edition badge
        let badgeText = isTeacherEdition ? "教师版" : "学生版"
        let badgeAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 10, weight: .semibold),
            .foregroundColor: isTeacherEdition ? brandBlue : UIColor(white: 0.30, alpha: 1.0)
        ]
        let badgeSize = (badgeText as NSString).size(withAttributes: badgeAttrs)
        let badgeRect = CGRect(
            x: pageRect.width - 36 - badgeSize.width - 14,
            y: 20,
            width: badgeSize.width + 14,
            height: 18
        )
        let badgePath = UIBezierPath(roundedRect: badgeRect, cornerRadius: 9)
        (isTeacherEdition ? softBlue : UIColor(white: 0.93, alpha: 1.0)).setFill()
        badgePath.fill()
        (badgeText as NSString).draw(
            at: CGPoint(x: badgeRect.origin.x + 7, y: badgeRect.origin.y + (badgeRect.height - badgeSize.height) * 0.5),
            withAttributes: badgeAttrs
        )

        // Header separator
        cg.saveGState()
        cg.setStrokeColor(UIColor(white: 0.85, alpha: 1.0).cgColor)
        cg.setLineWidth(0.75)
        cg.move(to: CGPoint(x: 36, y: 46))
        cg.addLine(to: CGPoint(x: pageRect.width - 36, y: 46))
        cg.strokePath()
        cg.restoreGState()

        // Footer
        let footerAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 9.5, weight: .regular),
            .foregroundColor: UIColor(white: 0.52, alpha: 1.0)
        ]
        let footerLeft = isTeacherEdition ? "SampiFolio · 教师讲义" : "SampiFolio · 学生练习"
        (footerLeft as NSString).draw(at: CGPoint(x: 36, y: pageRect.height - 24), withAttributes: footerAttrs)

        let pageStr = "第 \(pageNumber) / \(totalPages) 页"
        let pageSize = (pageStr as NSString).size(withAttributes: footerAttrs)
        (pageStr as NSString).draw(
            at: CGPoint(x: pageRect.width - 36 - pageSize.width, y: pageRect.height - 24),
            withAttributes: footerAttrs
        )
    }

    private static func drawProblemSlot(
        cg: CGContext,
        rect: CGRect,
        displayNumber: Int,
        problem: SFProblemMeta,
        image: UIImage?,
        options: HandoutOptions
    ) {
        let brandBlue = UIColor(red: 0x00 / 255.0, green: 0x5F / 255.0, blue: 0xCC / 255.0, alpha: 1.0)
        let answerBg = UIColor(red: 0xF1 / 255.0, green: 0xF6 / 255.0, blue: 0xFF / 255.0, alpha: 1.0)
        let secondaryInk = UIColor(white: 0.40, alpha: 1.0)
        var cursorY = rect.minY

        // Number pill
        let numText = "\(displayNumber)"
        let numAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 11, weight: .bold),
            .foregroundColor: UIColor.white
        ]
        let numSize = (numText as NSString).size(withAttributes: numAttrs)
        let pillWidth = max(22, numSize.width + 12)
        let pillRect = CGRect(x: rect.minX, y: cursorY + 1, width: pillWidth, height: 20)
        brandBlue.setFill()
        UIBezierPath(roundedRect: pillRect, cornerRadius: 6).fill()
        (numText as NSString).draw(
            at: CGPoint(x: pillRect.minX + (pillRect.width - numSize.width) * 0.5, y: pillRect.minY + (pillRect.height - numSize.height) * 0.5),
            withAttributes: numAttrs
        )

        // Problem title
        let titleX = pillRect.maxX + 8
        let titleWidth = rect.maxX - titleX
        let titleParagraph = NSMutableParagraphStyle()
        titleParagraph.lineBreakMode = .byWordWrapping
        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 13.5, weight: .semibold),
            .foregroundColor: UIColor(white: 0.10, alpha: 1.0),
            .paragraphStyle: titleParagraph
        ]
        let titleBounds = (problem.title as NSString).boundingRect(
            with: CGSize(width: titleWidth, height: 60),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: titleAttrs,
            context: nil
        )
        (problem.title as NSString).draw(
            in: CGRect(x: titleX, y: cursorY, width: titleWidth, height: ceil(titleBounds.height) + 2),
            withAttributes: titleAttrs
        )
        cursorY += max(24, ceil(titleBounds.height) + 4)

        // Metadata line: stage · subject · tags · difficulty
        let diff = max(1, min(5, problem.difficulty))
        let starText = String(repeating: "★", count: diff) + String(repeating: "☆", count: 5 - diff)
        var metaParts: [String] = [problem.stage.rawValue, problem.subject]
        let tagList = problem.effectiveTags.prefix(4)
        if !tagList.isEmpty {
            metaParts.append(tagList.map { "#\($0)" }.joined(separator: " "))
        }
        metaParts.append("难度 \(diff)/5 \(starText)")
        let metaLine = metaParts.joined(separator: "  ·  ")

        let metaAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 9.5, weight: .regular),
            .foregroundColor: secondaryInk
        ]
        let metaBounds = (metaLine as NSString).boundingRect(
            with: CGSize(width: rect.width, height: 32),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: metaAttrs,
            context: nil
        )
        (metaLine as NSString).draw(
            in: CGRect(x: rect.minX, y: cursorY, width: rect.width, height: ceil(metaBounds.height) + 2),
            withAttributes: metaAttrs
        )
        cursorY += ceil(metaBounds.height) + 8

        // Reserve bottom budget for teacher answer box or student workspace
        let hasTeacherContent = options.isTeacherEdition && (
            !problem.answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
            !problem.answerHint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
            (options.includeSolutions && !problem.solution.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        )
        let reservedBottom: CGFloat = hasTeacherContent ? min(rect.height * 0.42, 220) : 0

        // Stem / LaTeX
        let trimmedLatex = problem.latex.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedLatex.isEmpty {
            let stemParagraph = NSMutableParagraphStyle()
            stemParagraph.lineSpacing = 3
            stemParagraph.lineBreakMode = .byWordWrapping
            let stemAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedSystemFont(ofSize: 11, weight: .regular),
                .foregroundColor: UIColor(white: 0.14, alpha: 1.0),
                .paragraphStyle: stemParagraph
            ]
            let maxStemHeight = max(36, rect.maxY - cursorY - reservedBottom - (image != nil ? 120 : 28))
            let stemBounds = (trimmedLatex as NSString).boundingRect(
                with: CGSize(width: rect.width, height: maxStemHeight),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: stemAttrs,
                context: nil
            )
            (trimmedLatex as NSString).draw(
                in: CGRect(x: rect.minX, y: cursorY, width: rect.width, height: min(ceil(stemBounds.height) + 4, maxStemHeight)),
                withAttributes: stemAttrs
            )
            cursorY += min(ceil(stemBounds.height) + 4, maxStemHeight) + 8
        }

        // Problem image (already flattened opaque bitmap in Student Edition)
        if let image = image, image.size.width > 0, image.size.height > 0 {
            let remainingHeight = rect.maxY - cursorY - reservedBottom - 16
            if remainingHeight > 44 {
                let maxW = rect.width
                let maxH = min(remainingHeight, options.problemsPerPage == 1 ? 340 : 190)
                let scale = min(maxW / image.size.width, maxH / image.size.height)
                let drawW = image.size.width * scale
                let drawH = image.size.height * scale
                let imgRect = CGRect(x: rect.minX, y: cursorY, width: drawW, height: drawH)
                image.draw(in: imgRect)
                cg.saveGState()
                cg.setStrokeColor(UIColor(white: 0.86, alpha: 1.0).cgColor)
                cg.setLineWidth(0.5)
                cg.stroke(imgRect)
                cg.restoreGState()
                cursorY += drawH + 10
            }
        }

        // CRITICAL AC-37: Only render answer/hint/solution when options.isTeacherEdition == true.
        if options.isTeacherEdition {
            guard hasTeacherContent else { return }
            let boxHeight = max(44, rect.maxY - cursorY - 4)
            let boxRect = CGRect(x: rect.minX, y: cursorY, width: rect.width, height: boxHeight)
            answerBg.setFill()
            UIBezierPath(roundedRect: boxRect, cornerRadius: 8).fill()

            let accentBar = CGRect(x: boxRect.minX, y: boxRect.minY, width: 3.5, height: boxRect.height)
            brandBlue.setFill()
            UIBezierPath(roundedRect: accentBar, cornerRadius: 1.75).fill()

            var lines: [String] = []
            let ans = problem.answer.trimmingCharacters(in: .whitespacesAndNewlines)
            if !ans.isEmpty { lines.append("答案：\(ans)") }
            let hint = problem.answerHint.trimmingCharacters(in: .whitespacesAndNewlines)
            if !hint.isEmpty { lines.append("提示：\(hint)") }
            if options.includeSolutions {
                let sol = problem.solution.trimmingCharacters(in: .whitespacesAndNewlines)
                if !sol.isEmpty { lines.append("解析：\n\(sol)") }
            }
            let combined = lines.joined(separator: "\n")
            let pStyle = NSMutableParagraphStyle()
            pStyle.lineSpacing = 3
            pStyle.lineBreakMode = .byWordWrapping
            let ansAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 10.5, weight: .regular),
                .foregroundColor: UIColor(white: 0.14, alpha: 1.0),
                .paragraphStyle: pStyle
            ]
            (combined as NSString).draw(
                in: boxRect.inset(by: UIEdgeInsets(top: 8, left: 12, bottom: 8, right: 10)),
                withAttributes: ansAttrs
            )
        } else {
            // Student Edition: completely omit answer/solution/answerHint and provide clean writing area.
            let areaTop = max(cursorY, rect.minY + 72)
            let areaHeight = rect.maxY - areaTop - 4
            if areaHeight >= 48 {
                let areaRect = CGRect(x: rect.minX, y: areaTop, width: rect.width, height: areaHeight)
                cg.saveGState()
                cg.setStrokeColor(UIColor(white: 0.85, alpha: 1.0).cgColor)
                cg.setLineWidth(0.75)
                let boxPath = UIBezierPath(roundedRect: areaRect, cornerRadius: 8)
                boxPath.stroke()

                let labelAttrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: 9, weight: .medium),
                    .foregroundColor: UIColor(white: 0.62, alpha: 1.0)
                ]
                ("作答区" as NSString).draw(at: CGPoint(x: areaRect.minX + 10, y: areaRect.minY + 6), withAttributes: labelAttrs)

                // Subtle writing guide lines
                cg.setStrokeColor(UIColor(white: 0.91, alpha: 1.0).cgColor)
                cg.setLineWidth(0.5)
                var lineY = areaRect.minY + 28
                while lineY < areaRect.maxY - 10 {
                    cg.move(to: CGPoint(x: areaRect.minX + 10, y: lineY))
                    cg.addLine(to: CGPoint(x: areaRect.maxX - 10, y: lineY))
                    lineY += 22
                }
                cg.strokePath()
                cg.restoreGState()
            }
        }
    }
}
