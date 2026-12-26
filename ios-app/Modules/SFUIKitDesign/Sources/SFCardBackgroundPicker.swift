import UIKit
import SFModel

/// Shared 5-swatch card background picker for Formula & Text cards (100% pure UIKit).
/// Default selection is transparent (`0x00000000`, rendered with a diagonal slash).
public final class SFCardBackgroundPicker: UIView {
    public struct Preset: Equatable {
        public let argb: UInt32
        public let accessibilityName: String

        public init(argb: UInt32, accessibilityName: String) {
            self.argb = argb
            self.accessibilityName = accessibilityName
        }
    }

    public static let presets: [Preset] = [
        Preset(argb: 0x00000000, accessibilityName: "无背景（透明）"),
        Preset(argb: 0xF2FFFFFF, accessibilityName: "纯白纸卡"),
        Preset(argb: 0xEBFEF3C7, accessibilityName: "暖黄高亮"),
        Preset(argb: 0xEBE8EFFA, accessibilityName: "淡蓝标注"),
        Preset(argb: 0xEBDCFCE7, accessibilityName: "淡绿标注")
    ]

    public var selectedARGB: UInt32 = 0x00000000 {
        didSet {
            if oldValue != selectedARGB {
                updateSelectionVisuals()
            }
        }
    }

    public var onSelectionChanged: ((UInt32) -> Void)?

    private let stack = UIStackView()
    private var buttons: [SwatchButton] = []

    public static func uiColor(for argb: UInt32) -> UIColor? {
        guard ((argb >> 24) & 0xFF) > 0 else { return nil }
        let rgba = SFColorUtil.rgbaTuple(argb: argb)
        return UIColor(red: CGFloat(rgba.0), green: CGFloat(rgba.1), blue: CGFloat(rgba.2), alpha: CGFloat(rgba.3))
    }

    public override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        heightAnchor.constraint(equalToConstant: 44).isActive = true

        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.heightAnchor.constraint(equalToConstant: 44)
        ])

        for preset in Self.presets {
            let btn = SwatchButton(preset: preset)
            btn.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                self.selectedARGB = preset.argb
                self.updateSelectionVisuals()
                self.onSelectionChanged?(preset.argb)
            }, for: .touchUpInside)
            buttons.append(btn)
            stack.addArrangedSubview(btn)
        }
        updateSelectionVisuals()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    public override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.hasDifferentColorAppearance(comparedTo: traitCollection) == true {
            updateSelectionVisuals()
        }
    }

    private func updateSelectionVisuals() {
        for btn in buttons {
            btn.isSelectedSwatch = (btn.preset.argb == selectedARGB)
        }
    }

    private final class SwatchButton: UIControl, UIPointerInteractionDelegate {
        let preset: Preset
        private let ringLayer = CAShapeLayer()
        private let fillView = UIView()
        private let slashLayer = CAShapeLayer()

        var isSelectedSwatch = false {
            didSet { updateAppearance() }
        }

        init(preset: Preset) {
            self.preset = preset
            super.init(frame: .zero)
            translatesAutoresizingMaskIntoConstraints = false
            widthAnchor.constraint(equalToConstant: 32).isActive = true
            heightAnchor.constraint(equalToConstant: 44).isActive = true
            addInteraction(UIPointerInteraction(delegate: self))
            accessibilityLabel = preset.accessibilityName
            accessibilityTraits = .button

            ringLayer.fillColor = UIColor.clear.cgColor
            ringLayer.lineWidth = 2.0
            layer.addSublayer(ringLayer)

            fillView.isUserInteractionEnabled = false
            fillView.layer.cornerRadius = 11
            fillView.layer.masksToBounds = true
            fillView.translatesAutoresizingMaskIntoConstraints = false
            addSubview(fillView)
            NSLayoutConstraint.activate([
                fillView.centerXAnchor.constraint(equalTo: centerXAnchor),
                fillView.centerYAnchor.constraint(equalTo: centerYAnchor),
                fillView.widthAnchor.constraint(equalToConstant: 22),
                fillView.heightAnchor.constraint(equalToConstant: 22)
            ])

            if let color = SFCardBackgroundPicker.uiColor(for: preset.argb) {
                fillView.backgroundColor = color
                fillView.layer.borderWidth = 0.5
            } else {
                fillView.backgroundColor = .clear
                fillView.layer.borderWidth = 1.0
                slashLayer.lineWidth = 1.5
                slashLayer.lineCap = .round
                slashLayer.fillColor = UIColor.clear.cgColor
                fillView.layer.addSublayer(slashLayer)
            }
            updateAppearance()
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

        func pointerInteraction(_ interaction: UIPointerInteraction, styleFor region: UIPointerRegion) -> UIPointerStyle? {
            UIPointerStyle(shape: .roundedRect(fillView.frame, radius: 11), constrainedAxes: [])
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            let ringRect = CGRect(x: bounds.midX - 12, y: bounds.midY - 12, width: 24, height: 24)
            ringLayer.frame = bounds
            ringLayer.path = UIBezierPath(ovalIn: ringRect).cgPath

            if preset.argb == 0x00000000 {
                let d: CGFloat = 18
                slashLayer.frame = fillView.bounds
                let p = UIBezierPath()
                p.move(to: CGPoint(x: 4, y: d))
                p.addLine(to: CGPoint(x: d, y: 4))
                slashLayer.path = p.cgPath
            }
            updateAppearance()
        }

        private func updateAppearance() {
            accessibilityTraits = isSelectedSwatch ? [.button, .selected] : .button
            let ringColor = SFDesignTokens.brandAccent.resolvedColor(with: traitCollection)
            ringLayer.strokeColor = isSelectedSwatch ? ringColor.cgColor : UIColor.clear.cgColor
            if preset.argb == 0x00000000 {
                fillView.layer.borderColor = UIColor.secondaryLabel.resolvedColor(with: traitCollection).withAlphaComponent(0.55).cgColor
                slashLayer.strokeColor = UIColor.systemRed.resolvedColor(with: traitCollection).withAlphaComponent(0.75).cgColor
            } else {
                fillView.layer.borderColor = SFDesignTokens.hairlineBorder.resolvedColor(with: traitCollection).cgColor
            }
            fillView.transform = isSelectedSwatch ? CGAffineTransform(scaleX: 0.88, y: 0.88) : .identity
        }
    }
}
