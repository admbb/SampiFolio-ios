import UIKit
import ImageIO
import SFUIKitDesign
import SFStorage

enum SFImageCrop {
    static let full = CGRect(x: 0, y: 0, width: 1, height: 1)

    static func map(_ unit: CGRect, into rect: CGRect) -> CGRect {
        CGRect(x: rect.minX + unit.minX * rect.width, y: rect.minY + unit.minY * rect.height,
               width: unit.width * rect.width, height: unit.height * rect.height)
    }

    static func normalized(_ rect: CGRect, in bounds: CGRect) -> CGRect {
        CGRect(x: (rect.minX - bounds.minX) / bounds.width, y: (rect.minY - bounds.minY) / bounds.height,
               width: rect.width / bounds.width, height: rect.height / bounds.height)
    }

    static func fit(_ ratio: CGFloat?, in bounds: CGRect) -> CGRect {
        guard let ratio else { return bounds }
        let w = min(bounds.width, bounds.height * ratio)
        return bounds.insetBy(dx: (bounds.width - w) / 2, dy: (bounds.height - w / ratio) / 2)
    }

    // A zero component keeps that axis centered for locked-ratio edge drags.
    static func drag(_ start: CGRect, in bounds: CGRect, handle: CGPoint, delta: CGPoint, ratio: CGFloat?) -> CGRect {
        let x = handle.x, y = handle.y
        if x == 0 && y == 0 {
            return start.offsetBy(dx: min(bounds.maxX - start.maxX, max(bounds.minX - start.minX, delta.x)),
                                  dy: min(bounds.maxY - start.maxY, max(bounds.minY - start.minY, delta.y)))
        }
        let anchor = CGPoint(x: start.midX - x * start.width / 2, y: start.midY - y * start.height / 2)
        let maxW = x == 0 ? 2 * min(anchor.x - bounds.minX, bounds.maxX - anchor.x)
            : (x < 0 ? anchor.x - bounds.minX : bounds.maxX - anchor.x)
        let maxH = y == 0 ? 2 * min(anchor.y - bounds.minY, bounds.maxY - anchor.y)
            : (y < 0 ? anchor.y - bounds.minY : bounds.maxY - anchor.y)
        var w = start.width + x * delta.x
        var h = start.height + y * delta.y
        if let ratio {
            let projected = (w * ratio + h) / (ratio * ratio + 1)
            let desired = x == 0 ? h : (y == 0 ? w / ratio : projected)
            h = min(maxH, maxW / ratio, max(36, 36 / ratio, desired))
            w = h * ratio
        } else {
            w = x == 0 ? start.width : min(maxW, max(36, w))
            h = y == 0 ? start.height : min(maxH, max(36, h))
        }
        return CGRect(x: anchor.x + (x - 1) * w / 2, y: anchor.y + (y - 1) * h / 2, width: w, height: h)
    }

    // Apply all EXIF rotations and reflections once, at the original pixel resolution.
    static func upright(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = info[kCGImagePropertyPixelWidth] as? Int, let h = info[kCGImagePropertyPixelHeight] as? Int,
              w > 0, h > 0, w <= 32_000_000 / h else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                       kCGImageSourceCreateThumbnailWithTransform: true,
                                       kCGImageSourceThumbnailMaxPixelSize: max(w, h),
                                       kCGImageSourceShouldCacheImmediately: true]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    struct Result {
        let rect: CGRect
        let data: Data
        let suffix: String
    }

    static func encode(_ image: CGImage, region: CGRect) -> Result? {
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let target = map(region, into: bounds).intersection(bounds)
        guard !target.isNull, !target.isEmpty else { return nil }
        let pixels = CGRect(x: target.minX.rounded(), y: target.minY.rounded(),
                            width: target.maxX.rounded() - target.minX.rounded(),
                            height: target.maxY.rounded() - target.minY.rounded())
        guard !pixels.isEmpty, let crop = image.cropping(to: pixels) else { return nil }
        let output = UIImage(cgImage: crop)
        let rect = normalized(pixels, in: bounds)
        if let png = output.pngData(), png.count <= SFMediaBlobStore.maxBlobBytes {
            return Result(rect: rect, data: png, suffix: "png")
        }
        guard [.none, .noneSkipFirst, .noneSkipLast].contains(crop.alphaInfo),
              let jpeg = output.jpegData(compressionQuality: 0.92), jpeg.count <= SFMediaBlobStore.maxBlobBytes else { return nil }
        return Result(rect: rect, data: jpeg, suffix: "jpg")
    }
}

private final class CropSurface: UIView {
    private let image: UIImage
    private var canvas: CGRect {
        let area = bounds.insetBy(dx: 20, dy: 20)
        return SFImageCrop.fit(image.size.width / image.size.height, in: area)
    }
    private var ratio: CGFloat?
    private(set) var region = SFImageCrop.full
    private var start = CGRect.zero
    private var handle = CGPoint.zero

    init(image: CGImage) {
        self.image = UIImage(cgImage: image)
        super.init(frame: .zero)
        backgroundColor = .black
        contentMode = .redraw
        let pan = UIPanGestureRecognizer(target: self, action: #selector(drag(_:)))
        pan.maximumNumberOfTouches = 1
        addGestureRecognizer(pan)
    }

    required init?(coder: NSCoder) { fatalError() }

    func reset(_ aspect: CGFloat?) {
        ratio = aspect
        let size = CGRect(origin: .zero, size: image.size)
        region = SFImageCrop.normalized(SFImageCrop.fit(aspect, in: size), in: size)
        setNeedsDisplay()
    }

    @objc private func drag(_ pan: UIPanGestureRecognizer) {
        let area = canvas
        guard !area.isEmpty else { return }
        let delta = pan.translation(in: self)
        if pan.state == .began {
            start = SFImageCrop.map(region, into: area)
            let location = pan.location(in: self)
            let p = CGPoint(x: location.x - delta.x, y: location.y - delta.y)
            guard start.insetBy(dx: -22, dy: -22).contains(p) else { start = .zero; return }
            func side(_ value: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat {
                let radius = min(22, (high - low) / 3)
                return value <= low + radius ? -1 : (value >= high - radius ? 1 : 0)
            }
            handle = CGPoint(x: side(p.x, start.minX, start.maxX), y: side(p.y, start.minY, start.maxY))
        }
        guard !start.isEmpty else { return }
        let rect = pan.state == .cancelled ? start : SFImageCrop.drag(start, in: area, handle: handle, delta: delta, ratio: ratio)
        region = SFImageCrop.normalized(rect, in: area)
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        let area = canvas
        guard !area.isEmpty else { return }
        image.draw(in: area)
        let box = SFImageCrop.map(region, into: area)
        let shade = UIBezierPath(rect: bounds)
        shade.append(UIBezierPath(rect: box))
        shade.usesEvenOddFillRule = true
        UIColor.black.withAlphaComponent(0.58).setFill()
        shade.fill()
        let grid = UIBezierPath()
        for fraction in [CGFloat(1) / 3, CGFloat(2) / 3] {
            let x = box.minX + box.width * fraction, y = box.minY + box.height * fraction
            grid.move(to: CGPoint(x: x, y: box.minY))
            grid.addLine(to: CGPoint(x: x, y: box.maxY))
            grid.move(to: CGPoint(x: box.minX, y: y))
            grid.addLine(to: CGPoint(x: box.maxX, y: y))
        }
        UIColor.white.withAlphaComponent(0.6).setStroke()
        grid.stroke()
        UIColor.white.setStroke()
        UIColor.white.setFill()
        UIBezierPath(rect: box).stroke()
        for x in [box.minX, box.midX, box.maxX] {
            for y in [box.minY, box.midY, box.maxY] where x != box.midX || y != box.midY {
                UIBezierPath(ovalIn: CGRect(x: x - 5, y: y - 5, width: 10, height: 10)).fill()
            }
        }
    }
}

final class SFImageCropViewController: UIViewController {
    private let image: CGImage
    private let surface: CropSurface
    private let ratios = UISegmentedControl(items: ["自由", "1:1", "4:3", "16:9"])
    private let status = UILabel()
    var onCrop: ((SFImageCrop.Result) -> Void)?

    init(image: CGImage) {
        self.image = image
        surface = CropSurface(image: image)
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .formSheet
        preferredContentSize = CGSize(width: 740, height: 680)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        status.text = "拖动边角裁剪，拖动框内移动选区"
        status.font = .preferredFont(forTextStyle: .subheadline)
        status.textAlignment = .center
        status.numberOfLines = 2
        status.setContentHuggingPriority(.required, for: .vertical)
        ratios.selectedSegmentIndex = 0
        ratios.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            let choices: [CGFloat?] = [nil, 1, 4.0 / 3, 16.0 / 9]
            self.surface.reset(choices[self.ratios.selectedSegmentIndex])
        }, for: .valueChanged)
        let cancel = SFDesignTokens.floatingButton()
        cancel.setTitle("取消", for: .normal)
        cancel.addAction(UIAction { [weak self] _ in self?.dismiss(animated: true) }, for: .touchUpInside)
        let reset = SFDesignTokens.floatingButton()
        reset.setTitle("重置", for: .normal)
        reset.addAction(UIAction { [weak self] _ in
            self?.ratios.selectedSegmentIndex = 0
            self?.surface.reset(nil)
        }, for: .touchUpInside)
        let done = SFDesignTokens.floatingButton()
        var config = UIButton.Configuration.filled()
        config.title = "完成裁剪"
        config.cornerStyle = .capsule
        done.configuration = config
        done.addAction(UIAction { [weak self] _ in self?.finishCrop() }, for: .touchUpInside)
        let actions = UIStackView(arrangedSubviews: [cancel, reset, UIView(), done])
        actions.spacing = 16
        actions.heightAnchor.constraint(equalToConstant: 44).isActive = true
        let column = UIStackView(arrangedSubviews: [status, surface, ratios, actions])
        column.axis = .vertical
        column.spacing = 14
        column.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(column)
        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            column.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 16),
            column.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -16),
            column.topAnchor.constraint(equalTo: guide.topAnchor, constant: 16),
            column.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -16)
        ])
    }

    private func finishCrop() {
        let region = surface.region
        guard region != SFImageCrop.full else { dismiss(animated: true); return }
        view.isUserInteractionEnabled = false
        isModalInPresentation = true
        status.text = "正在裁剪…"
        DispatchQueue.global(qos: .userInitiated).async { [weak self, image] in
            let result = SFImageCrop.encode(image, region: region)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                guard let result else {
                    self.view.isUserInteractionEnabled = true
                    self.isModalInPresentation = false
                    self.status.text = "无法保存，请缩小选区后重试"
                    return
                }
                let callback = self.onCrop
                self.dismiss(animated: true) { callback?(result) }
            }
        }
    }
}
