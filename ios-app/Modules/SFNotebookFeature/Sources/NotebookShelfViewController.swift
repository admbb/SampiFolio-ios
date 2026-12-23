import UIKit
import SFModel
import SFUIKitDesign

/// Paper appearance and canvas mode for the current notebook.
public final class NotebookShelfViewController: UIViewController {
    private var adaptiveRows: [UIStackView] = []
    public var activeNotebookId: String = "default-ipad-notebook"
    public var currentStyle: SFPaperStyle = .grid
    public var currentTheme: SFPaperTheme = .warmIvory
    public var currentOpacity: UInt8 = 100
    public var currentMode: SFCanvasMode = .a4Paged

    public var onSelectPaper: ((SFPaperStyle, SFPaperTheme, UInt8) -> Void)?
    public var onSelectMode: ((SFCanvasMode) -> Void)?
    public var onDensityChanged: ((Float) -> Void)?

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "纸张与画布"
        view.backgroundColor = .systemGroupedBackground
        let densityKey = "sf.paper.density.\(activeNotebookId)"
        let storedDensity = UserDefaults.standard.object(forKey: densityKey) as? Float ?? 1.0
        onDensityChanged?(storedDensity)

        let scroll = UIScrollView()
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
        view.addSubview(scroll)

        // Canvas mode toggle
        let modeSeg = UISegmentedControl(items: SFCanvasMode.allCases.map(\.displayName))
        modeSeg.selectedSegmentIndex = Int(currentMode.rawValue)
        modeSeg.addAction(UIAction { [weak self] _ in
            guard let mode = SFCanvasMode(rawValue: UInt8(modeSeg.selectedSegmentIndex)) else { return }
            self?.currentMode = mode
            self?.onSelectMode?(mode)
        }, for: .valueChanged)
        stack.addArrangedSubview(makeHeader("画布模式"))
        stack.addArrangedSubview(modeSeg)

        // Paper themes with live color swatches
        stack.addArrangedSubview(makeHeader("纸张颜色"))
        let themeRow = UIStackView()
        themeRow.spacing = 6
        themeRow.distribution = .fillEqually
        adaptiveRows.append(themeRow)
        for theme in SFPaperTheme.allCases {
            let pageRGB = SFColorUtil.rgbaTuple(argb: theme.pageARGB)
            let ruleRGB = SFColorUtil.rgbaTuple(argb: theme.ruleARGB)
            let tb = UIButton(type: .system)
            tb.setTitle(theme.displayName, for: .normal)
            tb.titleLabel?.font = .preferredFont(forTextStyle: .subheadline)
            tb.titleLabel?.adjustsFontForContentSizeCategory = true
            tb.backgroundColor = UIColor(red: CGFloat(pageRGB.0), green: CGFloat(pageRGB.1), blue: CGFloat(pageRGB.2), alpha: 1)
            tb.setTitleColor(theme.isDark ? .white : .label, for: .normal)
            tb.layer.cornerRadius = 10
            tb.layer.borderWidth = theme == currentTheme ? 2.5 : 1.0
            tb.layer.borderColor = (theme == currentTheme
                ? SFDesignTokens.accentBlue
                : UIColor(red: CGFloat(ruleRGB.0), green: CGFloat(ruleRGB.1), blue: CGFloat(ruleRGB.2), alpha: 1)).cgColor
            tb.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            tb.addAction(UIAction { [weak self] _ in
                guard let self = self else { return }
                self.currentTheme = theme
                self.onSelectPaper?(self.currentStyle, theme, self.currentOpacity)
                self.dismiss(animated: true)
            }, for: .touchUpInside)
            themeRow.addArrangedSubview(tb)
        }
        stack.addArrangedSubview(themeRow)

        // Opacity slider
        let opacityHeader = makeHeader("网格透明度：\(currentOpacity)%")
        stack.addArrangedSubview(opacityHeader)
        let opSlider = UISlider()
        opSlider.minimumValue = 0
        opSlider.maximumValue = 100
        opSlider.value = Float(currentOpacity)
        opSlider.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            self.currentOpacity = UInt8(opSlider.value.rounded())
            opacityHeader.text = "网格透明度：\(self.currentOpacity)%"
            self.onSelectPaper?(self.currentStyle, self.currentTheme, self.currentOpacity)
        }, for: .valueChanged)
        stack.addArrangedSubview(opSlider)

        stack.addArrangedSubview(makeHeader("纸张密度"))
        let density = UISegmentedControl(items: ["紧凑", "标准", "宽松"])
        let values: [Float] = [0.75, 1.0, 1.25]
        density.selectedSegmentIndex = values.enumerated().min(by: { abs($0.element - storedDensity) < abs($1.element - storedDensity) })?.offset ?? 1
        density.addAction(UIAction { [weak self] _ in
            guard values.indices.contains(density.selectedSegmentIndex) else { return }
            let value = values[density.selectedSegmentIndex]
            UserDefaults.standard.set(value, forKey: densityKey)
            self?.onDensityChanged?(value)
        }, for: .valueChanged)
        stack.addArrangedSubview(density)

        // 11 Paper styles
        stack.addArrangedSubview(makeHeader("纸张样式"))
        for style in SFPaperStyle.allCases {
            let btn = UIButton(type: .system)
            btn.setTitle(style.displayName + (style == currentStyle ? "  ✓" : ""), for: .normal)
            btn.titleLabel?.font = .preferredFont(forTextStyle: .body)
            btn.titleLabel?.adjustsFontForContentSizeCategory = true
            btn.contentHorizontalAlignment = .leading
            btn.backgroundColor = style == currentStyle ? SFDesignTokens.accentSoft : SFDesignTokens.surfaceElevated
            btn.layer.cornerRadius = SFDesignTokens.cornerCard
            btn.layer.cornerCurve = .continuous
            btn.layer.borderWidth = 0
            btn.contentEdgeInsets = UIEdgeInsets(top: 11, left: 16, bottom: 11, right: 16)
            btn.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            btn.addAction(UIAction { [weak self] _ in
                guard let self = self else { return }
                self.currentStyle = style
                self.onSelectPaper?(style, self.currentTheme, self.currentOpacity)
                self.dismiss(animated: true)
            }, for: .touchUpInside)
            stack.addArrangedSubview(btn)
        }

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: scroll.bottomAnchor, constant: -24),
            stack.leadingAnchor.constraint(equalTo: scroll.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: scroll.trailingAnchor, constant: -16),
            stack.widthAnchor.constraint(equalTo: scroll.widthAnchor, constant: -32)
        ])
    }

    public override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let useVerticalRows = view.bounds.width < 520 || traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        for row in adaptiveRows {
            let axis: NSLayoutConstraint.Axis = useVerticalRows ? .vertical : .horizontal
            if row.axis != axis { row.axis = axis }
        }
    }

    private func makeHeader(_ text: String) -> UILabel {
        let l = UILabel()
        l.text = text
        l.font = .preferredFont(forTextStyle: .subheadline)
        l.adjustsFontForContentSizeCategory = true
        l.numberOfLines = 0
        l.textColor = .secondaryLabel
        return l
    }

}
