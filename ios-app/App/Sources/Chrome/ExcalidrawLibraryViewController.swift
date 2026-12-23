import UIKit
import SFModel
import SFUIKitDesign

/// Bundled Excalidraw math stencil library parsed from `excalidraw_libs/math.excalidrawlib`.
/// Renders crisp transparent vector PNG cards inserted straight into the existing `OverlayCard.image` pipeline.
final class ExcalidrawLibraryViewController: UIViewController {
    private struct LibraryFile: Decodable {
        let libraryItems: [LibraryItem]
    }

    private struct LibraryItem: Decodable {
        let id: String
        let name: String
        let elements: [Element]
    }

    private struct Element: Decodable {
        let type: String
        let x: CGFloat
        let y: CGFloat
        let width: CGFloat
        let height: CGFloat
        let points: [[CGFloat]]?
        let strokeColor: String?
        let strokeWidth: CGFloat?
        let strokeStyle: String?
    }

    var onInsertStencil: ((String, CGSize, Data) -> Void)?

    private var items: [LibraryItem] = []

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Excalidraw 数学元件库"
        view.backgroundColor = .systemGroupedBackground
        loadBundledLibrary()

        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
        view.addSubview(scroll)

        if items.isEmpty {
            let empty = UILabel()
            empty.text = "未找到随包元件库（excalidraw_libs/math.excalidrawlib）。"
            empty.textColor = .secondaryLabel
            empty.numberOfLines = 0
            empty.textAlignment = .center
            stack.addArrangedSubview(empty)
        } else {
            let hint = UILabel()
            hint.text = "轻点数学图形元件，即可插入画布并调整位置和大小。"
            hint.font = .preferredFont(forTextStyle: .footnote)
            hint.textColor = .secondaryLabel
            hint.numberOfLines = 0
            stack.addArrangedSubview(hint)

            // 2-column grid matching tablet layout
            var rowStack: UIStackView?
            for (idx, item) in items.enumerated() {
                if idx % 2 == 0 {
                    let row = UIStackView()
                    row.axis = .horizontal
                    row.spacing = 12
                    row.distribution = .fillEqually
                    stack.addArrangedSubview(row)
                    rowStack = row
                }
                rowStack?.addArrangedSubview(makeCard(for: item))
            }
            if items.count % 2 == 1 {
                rowStack?.addArrangedSubview(UIView())
            }
        }

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -16),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -32)
        ])
    }

    private func loadBundledLibrary() {
        let url = Bundle.main.url(forResource: "math", withExtension: "excalidrawlib", subdirectory: "excalidraw_libs")
            ?? Bundle.main.url(forResource: "math", withExtension: "excalidrawlib")
        guard let fileURL = url,
              let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode(LibraryFile.self, from: data) else {
            return
        }
        items = decoded.libraryItems.filter { !$0.elements.isEmpty }
    }

    private func makeCard(for item: LibraryItem) -> UIView {
        let card = UIButton(type: .system)
        card.accessibilityLabel = item.name
        card.accessibilityHint = "插入图形到画布"
        card.backgroundColor = .secondarySystemGroupedBackground
        card.layer.cornerRadius = 14
        card.layer.cornerCurve = .continuous
        card.layer.borderWidth = 0.5
        card.layer.borderColor = UIColor.separator.withAlphaComponent(0.4).cgColor
        card.heightAnchor.constraint(equalToConstant: 148).isActive = true

        let preview = UIImageView(image: render(item: item, targetMax: 160, scale: 2.0))
        preview.contentMode = .scaleAspectFit
        preview.isUserInteractionEnabled = false
        preview.translatesAutoresizingMaskIntoConstraints = false

        let nameLabel = UILabel()
        nameLabel.text = item.name
        nameLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        nameLabel.textColor = .label
        nameLabel.textAlignment = .center
        nameLabel.isUserInteractionEnabled = false
        nameLabel.translatesAutoresizingMaskIntoConstraints = false

        card.addSubview(preview)
        card.addSubview(nameLabel)
        NSLayoutConstraint.activate([
            preview.topAnchor.constraint(equalTo: card.topAnchor, constant: 14),
            preview.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
            preview.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -12),
            preview.bottomAnchor.constraint(equalTo: nameLabel.topAnchor, constant: -8),

            nameLabel.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 8),
            nameLabel.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -8),
            nameLabel.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -12)
        ])

        card.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            let rendered = self.render(item: item, targetMax: 340, scale: 2.0)
            guard let png = rendered.pngData() else { return }
            let size = CGSize(width: max(80, rendered.size.width), height: max(80, rendered.size.height))
            let callback = self.onInsertStencil
            self.dismiss(animated: true) {
                callback?(item.name, size, png)
            }
        }, for: .touchUpInside)

        return card
    }

    private func computeBounds(for elements: [Element]) -> CGRect {
        var minX = CGFloat.greatestFiniteMagnitude
        var minY = CGFloat.greatestFiniteMagnitude
        var maxX = -CGFloat.greatestFiniteMagnitude
        var maxY = -CGFloat.greatestFiniteMagnitude

        func include(_ x: CGFloat, _ y: CGFloat) {
            minX = min(minX, x)
            minY = min(minY, y)
            maxX = max(maxX, x)
            maxY = max(maxY, y)
        }

        for el in elements {
            if let pts = el.points, !pts.isEmpty {
                for p in pts where p.count >= 2 {
                    include(el.x + p[0], el.y + p[1])
                }
            } else {
                include(el.x, el.y)
                include(el.x + el.width, el.y + el.height)
            }
        }
        guard minX.isFinite, minY.isFinite, maxX > minX, maxY > minY else {
            return CGRect(x: 0, y: 0, width: 200, height: 160)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    private func render(item: LibraryItem, targetMax: CGFloat, scale: CGFloat) -> UIImage {
        let raw = computeBounds(for: item.elements)
        let pad: CGFloat = 14
        let contentW = max(1, raw.width)
        let contentH = max(1, raw.height)
        let fit = min((targetMax - pad * 2) / contentW, (targetMax - pad * 2) / contentH)
        let size = CGSize(width: max(40, contentW * fit + pad * 2), height: max(40, contentH * fit + pad * 2))

        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = scale
        fmt.opaque = false
        return UIGraphicsImageRenderer(size: size, format: fmt).image { rendererCtx in
            let ctx = rendererCtx.cgContext
            ctx.translateBy(x: pad - raw.minX * fit, y: pad - raw.minY * fit)
            ctx.scaleBy(x: fit, y: fit)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)

            for el in item.elements {
                let stroke = Self.color(hex: el.strokeColor) ?? UIColor(red: 0.145, green: 0.220, blue: 0.361, alpha: 1.0)
                let lw = max(1.6, el.strokeWidth ?? 2.0) / max(0.35, min(1.8, fit))
                ctx.setStrokeColor(stroke.cgColor)
                ctx.setLineWidth(lw)
                if el.strokeStyle == "dashed" {
                    ctx.setLineDash(phase: 0, lengths: [6 / fit, 4 / fit])
                } else if el.strokeStyle == "dotted" {
                    ctx.setLineDash(phase: 0, lengths: [2 / fit, 4 / fit])
                } else {
                    ctx.setLineDash(phase: 0, lengths: [])
                }

                switch el.type {
                case "rectangle":
                    ctx.stroke(CGRect(x: el.x, y: el.y, width: el.width, height: el.height))
                case "ellipse":
                    ctx.strokeEllipse(in: CGRect(x: el.x, y: el.y, width: el.width, height: el.height))
                case "diamond":
                    let cx = el.x + el.width * 0.5
                    let cy = el.y + el.height * 0.5
                    ctx.beginPath()
                    ctx.move(to: CGPoint(x: cx, y: el.y))
                    ctx.addLine(to: CGPoint(x: el.x + el.width, y: cy))
                    ctx.addLine(to: CGPoint(x: cx, y: el.y + el.height))
                    ctx.addLine(to: CGPoint(x: el.x, y: cy))
                    ctx.closePath()
                    ctx.strokePath()
                case "line", "arrow":
                    guard let pts = el.points, pts.count >= 2, pts[0].count >= 2 else { continue }
                    ctx.beginPath()
                    ctx.move(to: CGPoint(x: el.x + pts[0][0], y: el.y + pts[0][1]))
                    for p in pts.dropFirst() where p.count >= 2 {
                        ctx.addLine(to: CGPoint(x: el.x + p[0], y: el.y + p[1]))
                    }
                    ctx.strokePath()
                    if el.type == "arrow",
                       let last = pts.last, last.count >= 2,
                       pts[pts.count - 2].count >= 2 {
                        let prev = pts[pts.count - 2]
                        let end = CGPoint(x: el.x + last[0], y: el.y + last[1])
                        let start = CGPoint(x: el.x + prev[0], y: el.y + prev[1])
                        let angle = atan2(end.y - start.y, end.x - start.x)
                        let headLen = max(8, lw * 4.2)
                        let spread: CGFloat = 0.45
                        ctx.setLineDash(phase: 0, lengths: [])
                        ctx.beginPath()
                        ctx.move(to: end)
                        ctx.addLine(to: CGPoint(x: end.x - headLen * cos(angle - spread), y: end.y - headLen * sin(angle - spread)))
                        ctx.move(to: end)
                        ctx.addLine(to: CGPoint(x: end.x - headLen * cos(angle + spread), y: end.y - headLen * sin(angle + spread)))
                        ctx.strokePath()
                    }
                default:
                    continue
                }
            }
        }
    }

    private static func color(hex: String?) -> UIColor? {
        guard let raw = hex?.trimmingCharacters(in: CharacterSet(charactersIn: "#")), raw.count == 6,
              let value = UInt32(raw, radix: 16) else { return nil }
        return UIColor(
            red: CGFloat((value >> 16) & 0xFF) / 255.0,
            green: CGFloat((value >> 8) & 0xFF) / 255.0,
            blue: CGFloat(value & 0xFF) / 255.0,
            alpha: 1.0
        )
    }
}
