#if DEBUG
import UIKit
import SFModel
import SFUIKitDesign
import CSampiFolioCore

/// Developer-only floating tuning panel for real-time `SFInkFeelConfig` adjustment on
/// Ballpoint and Fountain nibs. Pure UIKit (zero SwiftUI), single-layer glass with
/// `interactive: false`, non-modal (no dimming backdrop so users can write while tuning).
final class InkFeelDebugPanelView: UIView {
    var onFeelChanged: ((SFPenNibStyle) -> Void)?
    var onClose: (() -> Void)?

    private let engine: OpaquePointer
    private let nibSegment = UISegmentedControl(items: ["圆珠笔", "钢笔"])
    private let scrollView = UIScrollView()
    private let formStack = UIStackView()
    private let copyFeedbackLabel = UILabel()
    private var activeNib: SFPenNibStyle = .ballpoint
    private var currentConfig: SFInkFeelConfig
    private var rows: [SliderRow] = []

    private struct SliderRow {
        let slider: UISlider
        let valueLabel: UILabel
        let get: (SFInkFeelConfig) -> Float
        let set: (inout SFInkFeelConfig, Float) -> Void
        let format: (Float) -> String
    }

    init(engine: OpaquePointer, initialNib: SFPenNibStyle = .fountain) {
        self.engine = engine
        self.activeNib = (initialNib == .ballpoint) ? .ballpoint : .fountain
        self.currentConfig = sf_engine_get_feel_config(engine, self.activeNib.rawValue)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        isHidden = true

        SFDesignTokens.addGlass(to: self, shape: .rounded(18), interactive: false)
        accessibilityIdentifier = "debug.inkFeelPanel"

        // Header (draggable)
        let header = UIView()
        header.translatesAutoresizingMaskIntoConstraints = false
        let iconView = UIImageView(image: UIImage(
            systemName: "slider.horizontal.3",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
        ))
        iconView.tintColor = .label
        iconView.translatesAutoresizingMaskIntoConstraints = false

        let titleLabel = UILabel()
        titleLabel.text = "笔锋手感实时调试"
        titleLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        titleLabel.textColor = .label
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        let closeBtn = UIButton(type: .system)
        closeBtn.setImage(UIImage(
            systemName: "xmark",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .bold)
        ), for: .normal)
        closeBtn.tintColor = .secondaryLabel
        closeBtn.accessibilityLabel = "关闭笔锋调试面板"
        closeBtn.translatesAutoresizingMaskIntoConstraints = false
        closeBtn.addTarget(self, action: #selector(handleClose), for: .touchUpInside)

        header.addSubview(iconView)
        header.addSubview(titleLabel)
        header.addSubview(closeBtn)

        let drag = UIPanGestureRecognizer(target: self, action: #selector(handleDrag(_:)))
        drag.allowedTouchTypes = [
            NSNumber(value: UITouch.TouchType.direct.rawValue),
            NSNumber(value: UITouch.TouchType.pencil.rawValue)
        ]
        header.addGestureRecognizer(drag)

        // Nib selector
        nibSegment.selectedSegmentIndex = (activeNib == .ballpoint) ? 0 : 1
        nibSegment.translatesAutoresizingMaskIntoConstraints = false
        nibSegment.addTarget(self, action: #selector(handleNibChanged), for: .valueChanged)

        // Scrollable sliders
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.showsVerticalScrollIndicator = true
        scrollView.alwaysBounceVertical = true
        formStack.axis = .vertical
        formStack.spacing = 10
        formStack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(formStack)

        buildParameterRows()

        // Footer actions
        let resetBtn = makeActionButton(title: "恢复默认", symbol: "arrow.counterclockwise")
        resetBtn.addTarget(self, action: #selector(handleReset), for: .touchUpInside)
        let copyBtn = makeActionButton(title: "复制 Rust 默认值", symbol: "doc.on.doc")
        copyBtn.addTarget(self, action: #selector(handleCopyRust), for: .touchUpInside)

        let footer = UIStackView(arrangedSubviews: [resetBtn, copyBtn])
        footer.axis = .horizontal
        footer.spacing = 8
        footer.distribution = .fillEqually
        footer.translatesAutoresizingMaskIntoConstraints = false

        copyFeedbackLabel.font = .systemFont(ofSize: 11, weight: .medium)
        copyFeedbackLabel.textColor = .secondaryLabel
        copyFeedbackLabel.textAlignment = .center
        copyFeedbackLabel.text = "拖动滑块即时生效，可直接在一旁书写测试"
        copyFeedbackLabel.translatesAutoresizingMaskIntoConstraints = false

        let dividerTop = makeHairline()
        let dividerBottom = makeHairline()

        addSubview(header)
        addSubview(nibSegment)
        addSubview(dividerTop)
        addSubview(scrollView)
        addSubview(dividerBottom)
        addSubview(footer)
        addSubview(copyFeedbackLabel)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 332),
            heightAnchor.constraint(lessThanOrEqualToConstant: 560),

            header.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            header.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            header.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            header.heightAnchor.constraint(equalToConstant: 32),

            iconView.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            iconView.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 7),
            titleLabel.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            closeBtn.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            closeBtn.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            closeBtn.widthAnchor.constraint(equalToConstant: 32),
            closeBtn.heightAnchor.constraint(equalToConstant: 32),

            nibSegment.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 8),
            nibSegment.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            nibSegment.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),

            dividerTop.topAnchor.constraint(equalTo: nibSegment.bottomAnchor, constant: 10),
            dividerTop.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            dividerTop.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            dividerTop.heightAnchor.constraint(equalToConstant: 0.5),

            scrollView.topAnchor.constraint(equalTo: dividerTop.bottomAnchor, constant: 6),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.heightAnchor.constraint(equalToConstant: 356),

            formStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 6),
            formStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -10),
            formStack.leadingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.leadingAnchor, constant: 14),
            formStack.trailingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.trailingAnchor, constant: -14),

            dividerBottom.topAnchor.constraint(equalTo: scrollView.bottomAnchor, constant: 4),
            dividerBottom.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            dividerBottom.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            dividerBottom.heightAnchor.constraint(equalToConstant: 0.5),

            footer.topAnchor.constraint(equalTo: dividerBottom.bottomAnchor, constant: 10),
            footer.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            footer.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            footer.heightAnchor.constraint(equalToConstant: 34),

            copyFeedbackLabel.topAnchor.constraint(equalTo: footer.bottomAnchor, constant: 6),
            copyFeedbackLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            copyFeedbackLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            copyFeedbackLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10)
        ])

        syncUI(from: currentConfig)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    func show(for nibStyle: SFPenNibStyle) {
        let target: SFPenNibStyle = (nibStyle == .ballpoint) ? .ballpoint : .fountain
        activeNib = target
        nibSegment.selectedSegmentIndex = (target == .ballpoint) ? 0 : 1
        currentConfig = sf_engine_get_feel_config(engine, activeNib.rawValue)
        syncUI(from: currentConfig)
        isHidden = false
    }

    private func makeHairline() -> UIView {
        let v = UIView()
        v.backgroundColor = SFDesignTokens.hairlineBorder
        v.translatesAutoresizingMaskIntoConstraints = false
        return v
    }

    private func makeActionButton(title: String, symbol: String) -> UIButton {
        let btn = UIButton(type: .system)
        var cfg = UIButton.Configuration.filled()
        cfg.title = title
        cfg.image = UIImage(
            systemName: symbol,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        )
        cfg.imagePadding = 5
        cfg.baseBackgroundColor = SFDesignTokens.surfaceSecondary
        cfg.baseForegroundColor = .label
        cfg.cornerStyle = .capsule
        cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 12, weight: .semibold)
            return out
        }
        btn.configuration = cfg
        btn.translatesAutoresizingMaskIntoConstraints = false
        return btn
    }

    private func addSectionHeader(_ title: String) {
        let lbl = UILabel()
        lbl.text = title
        lbl.font = .systemFont(ofSize: 11, weight: .bold)
        lbl.textColor = .secondaryLabel
        formStack.addArrangedSubview(lbl)
    }

    private func addSlider(
        title: String,
        min: Float,
        max: Float,
        get: @escaping (SFInkFeelConfig) -> Float,
        set: @escaping (inout SFInkFeelConfig, Float) -> Void,
        format: @escaping (Float) -> String = { String(format: "%.2f", $0) }
    ) {
        let container = UIStackView()
        container.axis = .vertical
        container.spacing = 2

        let top = UIStackView()
        top.axis = .horizontal
        top.alignment = .center

        let nameLabel = UILabel()
        nameLabel.text = title
        nameLabel.font = .systemFont(ofSize: 12, weight: .medium)
        nameLabel.textColor = .label

        let valueLabel = UILabel()
        valueLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        valueLabel.textColor = .secondaryLabel
        valueLabel.textAlignment = .right
        valueLabel.setContentHuggingPriority(.required, for: .horizontal)

        top.addArrangedSubview(nameLabel)
        top.addArrangedSubview(valueLabel)

        let slider = UISlider()
        slider.minimumValue = min
        slider.maximumValue = max
        slider.tag = rows.count
        slider.addTarget(self, action: #selector(handleSliderChanged(_:)), for: .valueChanged)

        container.addArrangedSubview(top)
        container.addArrangedSubview(slider)
        formStack.addArrangedSubview(container)

        rows.append(SliderRow(slider: slider, valueLabel: valueLabel, get: get, set: set, format: format))
    }

    private func buildParameterRows() {
        addSectionHeader("1. One-Euro 滤波")
        addSlider(title: "min_cutoff", min: 0.5, max: 60.0, get: { $0.one_euro_min_cutoff }, set: { $0.one_euro_min_cutoff = $1 }, format: { String(format: "%.1f", $0) })
        addSlider(title: "beta", min: 0.0, max: 2.0, get: { $0.one_euro_beta }, set: { $0.one_euro_beta = $1 })
        addSlider(title: "d_cutoff", min: 0.1, max: 20.0, get: { $0.one_euro_d_cutoff }, set: { $0.one_euro_d_cutoff = $1 }, format: { String(format: "%.1f", $0) })

        addSectionHeader("2. 压感曲线")
        addSlider(title: "pressure_gamma", min: 0.3, max: 2.5, get: { $0.pressure_gamma }, set: { $0.pressure_gamma = $1 })
        addSlider(title: "pressure_base", min: 0.1, max: 2.0, get: { $0.pressure_base }, set: { $0.pressure_base = $1 })
        addSlider(title: "pressure_range", min: 0.0, max: 2.5, get: { $0.pressure_range }, set: { $0.pressure_range = $1 })

        addSectionHeader("3. 速度变细")
        addSlider(title: "vel_thin_start_speed", min: 0.0, max: 2000.0, get: { $0.vel_thin_start_speed }, set: { $0.vel_thin_start_speed = $1 }, format: { String(format: "%.0f pt/s", $0) })
        addSlider(title: "vel_thin_max_speed", min: 50.0, max: 4000.0, get: { $0.vel_thin_max_speed }, set: { $0.vel_thin_max_speed = $1 }, format: { String(format: "%.0f pt/s", $0) })
        addSlider(title: "vel_thin_ratio", min: 0.0, max: 0.6, get: { $0.vel_thin_ratio }, set: { $0.vel_thin_ratio = $1 })

        addSectionHeader("4. 起收笔收尖")
        addSlider(title: "taper_in_scale", min: 0.0, max: 8.0, get: { $0.taper_in_scale }, set: { $0.taper_in_scale = $1 })
        addSlider(title: "taper_out_scale", min: 0.0, max: 10.0, get: { $0.taper_out_scale }, set: { $0.taper_out_scale = $1 })
        addSlider(title: "taper_in_min_ratio", min: 0.2, max: 1.0, get: { $0.taper_in_min_ratio }, set: { $0.taper_in_min_ratio = $1 })
        addSlider(title: "taper_out_min_ratio", min: 0.2, max: 1.0, get: { $0.taper_out_min_ratio }, set: { $0.taper_out_min_ratio = $1 })

        addSectionHeader("5. 预测触控剪枝")
        addSlider(title: "pred_min_speed_pt_s", min: 0.0, max: 1200.0, get: { $0.pred_min_speed_pt_s }, set: { $0.pred_min_speed_pt_s = $1 }, format: { String(format: "%.0f pt/s", $0) })
        addSlider(
            title: "pred_sharp_turn_cos",
            min: -1.0,
            max: 1.0,
            get: { $0.pred_sharp_turn_cos_threshold },
            set: { $0.pred_sharp_turn_cos_threshold = $1 },
            format: { cosVal in
                let clamped = max(-1.0, min(1.0, cosVal))
                let deg = acos(clamped) * 180.0 / .pi
                return String(format: "%.2f (%.0f°)", cosVal, deg)
            }
        )
        addSlider(
            title: "pred_max_count",
            min: 0.0,
            max: 3.0,
            get: { Float($0.pred_max_count) },
            set: { $0.pred_max_count = UInt32(max(0, min(3, $1.rounded()))) },
            format: { String(format: "%.0f", $0.rounded()) }
        )
    }

    private func syncUI(from cfg: SFInkFeelConfig) {
        for row in rows {
            let v = row.get(cfg)
            row.slider.value = v
            row.valueLabel.text = row.format(v)
        }
    }

    @objc private func handleSliderChanged(_ sender: UISlider) {
        guard sender.tag >= 0 && sender.tag < rows.count else { return }
        let row = rows[sender.tag]
        row.set(&currentConfig, sender.value)
        sf_engine_set_feel_config(engine, activeNib.rawValue, currentConfig)
        currentConfig = sf_engine_get_feel_config(engine, activeNib.rawValue)
        row.valueLabel.text = row.format(row.get(currentConfig))
        onFeelChanged?(activeNib)
    }

    @objc private func handleNibChanged() {
        activeNib = (nibSegment.selectedSegmentIndex == 0) ? .ballpoint : .fountain
        currentConfig = sf_engine_get_feel_config(engine, activeNib.rawValue)
        syncUI(from: currentConfig)
    }

    @objc private func handleReset() {
        currentConfig = sf_engine_reset_feel_config(engine, activeNib.rawValue)
        syncUI(from: currentConfig)
        onFeelChanged?(activeNib)
        copyFeedbackLabel.text = "已恢复默认参数"
    }

    @objc private func handleCopyRust() {
        let bp = sf_engine_get_feel_config(engine, SFPenNibStyle.ballpoint.rawValue)
        let ft = sf_engine_get_feel_config(engine, SFPenNibStyle.fountain.rawValue)
        let snippet = """
        \(Self.formatRustConstant(name: "BALLPOINT_DEFAULT_FEEL", cfg: bp))

        \(Self.formatRustConstant(name: "FOUNTAIN_DEFAULT_FEEL", cfg: ft))
        """
        UIPasteboard.general.string = snippet
        copyFeedbackLabel.text = "已复制 Rust 默认常量到剪贴板"
    }

    @objc private func handleClose() {
        isHidden = true
        onClose?()
    }

    @objc private func handleDrag(_ gr: UIPanGestureRecognizer) {
        guard let host = superview else { return }
        let t = gr.translation(in: host)
        gr.setTranslation(.zero, in: host)
        transform = transform.translatedBy(x: t.x, y: t.y)
    }

    private static func formatRustConstant(name: String, cfg: SFInkFeelConfig) -> String {
        String(
            format: """
            pub const %@: SFInkFeelConfig = SFInkFeelConfig {
                one_euro_min_cutoff: %.1f,
                one_euro_beta: %.2f,
                one_euro_d_cutoff: %.1f,
                pressure_gamma: %.2f,
                pressure_base: %.2f,
                pressure_range: %.2f,
                vel_thin_start_speed: %.1f,
                vel_thin_max_speed: %.1f,
                vel_thin_ratio: %.2f,
                taper_in_scale: %.2f,
                taper_out_scale: %.2f,
                taper_in_min_ratio: %.2f,
                taper_out_min_ratio: %.2f,
                pred_min_speed_pt_s: %.1f,
                pred_sharp_turn_cos_threshold: %.2f,
                pred_max_count: %u,
            };
            """,
            name,
            cfg.one_euro_min_cutoff,
            cfg.one_euro_beta,
            cfg.one_euro_d_cutoff,
            cfg.pressure_gamma,
            cfg.pressure_base,
            cfg.pressure_range,
            cfg.vel_thin_start_speed,
            cfg.vel_thin_max_speed,
            cfg.vel_thin_ratio,
            cfg.taper_in_scale,
            cfg.taper_out_scale,
            cfg.taper_in_min_ratio,
            cfg.taper_out_min_ratio,
            cfg.pred_min_speed_pt_s,
            cfg.pred_sharp_turn_cos_threshold,
            cfg.pred_max_count
        )
    }
}
#endif
