import UIKit
import SFModel
import SFUIKitDesign

/// Paper appearance and canvas mode for the current notebook.
public final class NotebookShelfViewController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
    private var adaptiveRows: [UIStackView] = []
    private var themeSwatches: [(theme: SFPaperTheme, button: UIButton, swatch: UIView, ruleColor: UIColor)] = []
    private var paperGrid: UICollectionView!
    private var paperGridHeight: NSLayoutConstraint!
    private var lastGridWidth: CGFloat = 0
    public var activeNotebookId: String = "default-ipad-notebook"
    public var currentStyle: SFPaperStyle = .grid
    public var currentTheme: SFPaperTheme = .warmIvory
    public var currentOpacity: UInt8 = 100
    public var currentMode: SFCanvasMode = .a4Paged

    public var onSelectPaper: ((SFPaperStyle, SFPaperTheme, UInt8) -> Void)?
    public var onApplyWholeBook: ((SFPaperStyle, SFPaperTheme, UInt8) -> Void)?
    public var onSelectMode: ((SFCanvasMode) -> Void)?
    public var onDensityChanged: ((Float) -> Void)?
    private var applyToWholeBook = false

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "纸张与画布"
        SFDesignTokens.styleForm(view)
        let densityKey = "sf.paper.density.\(activeNotebookId)"
        let storedDensity = UserDefaults.standard.object(forKey: densityKey) as? Float ?? 1.0
        let hideGridKey = "sf.paper.hideGridInPdf.\(activeNotebookId)"

        let scroll = UIScrollView()
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 16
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
            let ruleColor = UIColor(red: CGFloat(ruleRGB.0), green: CGFloat(ruleRGB.1), blue: CGFloat(ruleRGB.2), alpha: 1)
            let tb = UIButton(type: .system)
            tb.accessibilityLabel = theme.displayName
            tb.accessibilityTraits = theme == currentTheme ? [.button, .selected] : .button
            let swatch = UIView()
            swatch.backgroundColor = UIColor(red: CGFloat(pageRGB.0), green: CGFloat(pageRGB.1), blue: CGFloat(pageRGB.2), alpha: 1)
            swatch.layer.cornerRadius = 21
            swatch.layer.borderWidth = theme == currentTheme ? 2 : 1
            swatch.layer.borderColor = (theme == currentTheme
                ? SFDesignTokens.accent.resolvedColor(with: traitCollection)
                : ruleColor).cgColor
            swatch.widthAnchor.constraint(equalToConstant: 42).isActive = true
            swatch.heightAnchor.constraint(equalToConstant: 42).isActive = true
            themeSwatches.append((theme: theme, button: tb, swatch: swatch, ruleColor: ruleColor))
            let caption = UILabel()
            caption.text = theme.displayName
            caption.font = .preferredFont(forTextStyle: .caption2)
            caption.adjustsFontForContentSizeCategory = true
            caption.textColor = .secondaryLabel
            caption.numberOfLines = 0
            caption.textAlignment = .center
            let content = UIStackView(arrangedSubviews: [swatch, caption])
            content.axis = .vertical
            content.alignment = .center
            content.spacing = 6
            content.isUserInteractionEnabled = false
            content.translatesAutoresizingMaskIntoConstraints = false
            tb.addSubview(content)
            NSLayoutConstraint.activate([
                content.topAnchor.constraint(equalTo: tb.topAnchor, constant: 2),
                content.bottomAnchor.constraint(equalTo: tb.bottomAnchor, constant: -2),
                content.leadingAnchor.constraint(greaterThanOrEqualTo: tb.leadingAnchor),
                content.trailingAnchor.constraint(lessThanOrEqualTo: tb.trailingAnchor),
                content.centerXAnchor.constraint(equalTo: tb.centerXAnchor),
                tb.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
            ])
            tb.addAction(UIAction { [weak self] _ in
                guard let self = self else { return }
                self.currentTheme = theme
                self.refreshThemeSwatches()
                self.paperGrid.reloadData()
                if self.applyToWholeBook {
                    self.onApplyWholeBook?(self.currentStyle, theme, self.currentOpacity)
                } else {
                    self.onSelectPaper?(self.currentStyle, theme, self.currentOpacity)
                }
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

        let scopeSeg = UISegmentedControl(items: ["仅当前页", "整本笔记"])
        scopeSeg.selectedSegmentIndex = 0
        scopeSeg.addAction(UIAction { [weak self] _ in
            self?.applyToWholeBook = (scopeSeg.selectedSegmentIndex == 1)
        }, for: .valueChanged)
        stack.addArrangedSubview(makeHeader("纸张作用范围"))
        stack.addArrangedSubview(scopeSeg)

        let hideGridLabel = UILabel()
        hideGridLabel.text = "导出 PDF 时隐藏辅助网格"
        hideGridLabel.font = .preferredFont(forTextStyle: .body)
        hideGridLabel.adjustsFontForContentSizeCategory = true
        hideGridLabel.numberOfLines = 0
        let hideGridSwitch = UISwitch()
        hideGridSwitch.onTintColor = SFDesignTokens.switchTint
        hideGridSwitch.accessibilityLabel = "导出 PDF 时隐藏辅助网格"
        hideGridSwitch.isOn = UserDefaults.standard.bool(forKey: hideGridKey)
        hideGridSwitch.addAction(UIAction { _ in
            UserDefaults.standard.set(hideGridSwitch.isOn, forKey: hideGridKey)
        }, for: .valueChanged)
        let hideGridRow = UIStackView(arrangedSubviews: [hideGridLabel, UIView(), hideGridSwitch])
        hideGridRow.alignment = .center
        stack.addArrangedSubview(hideGridRow)

        // Keep every existing style available in a three-column preview grid.
        stack.addArrangedSubview(makeHeader("纸张样式"))
        let layout = UICollectionViewFlowLayout()
        layout.minimumInteritemSpacing = 8
        layout.minimumLineSpacing = 12
        paperGrid = UICollectionView(frame: .zero, collectionViewLayout: layout)
        paperGrid.backgroundColor = .clear
        paperGrid.isScrollEnabled = false
        paperGrid.dataSource = self
        paperGrid.delegate = self
        paperGrid.register(PaperPreviewCell.self, forCellWithReuseIdentifier: "paper")
        paperGridHeight = paperGrid.heightAnchor.constraint(equalToConstant: 440)
        paperGridHeight.isActive = true
        stack.addArrangedSubview(paperGrid)

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -16),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -32)
        ])
    }

    public override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        refreshThemeSwatches()
        paperGrid?.reloadData()
    }

    private func refreshThemeSwatches() {
        let resolvedAccent = SFDesignTokens.accent.resolvedColor(with: traitCollection).cgColor
        for entry in themeSwatches {
            let selected = entry.theme == currentTheme
            entry.button.accessibilityTraits = selected ? [.button, .selected] : .button
            entry.swatch.layer.borderWidth = selected ? 2 : 1
            entry.swatch.layer.borderColor = selected ? resolvedAccent : entry.ruleColor.cgColor
        }
    }

    public override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let useVerticalRows = view.bounds.width < 260 || traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        for row in adaptiveRows {
            let axis: NSLayoutConstraint.Axis = useVerticalRows ? .vertical : .horizontal
            if row.axis != axis { row.axis = axis }
        }
        if abs(lastGridWidth - paperGrid.bounds.width) > 0.5 {
            lastGridWidth = paperGrid.bounds.width
            paperGrid.collectionViewLayout.invalidateLayout()
        }
        let rows = CGFloat((SFPaperStyle.allCases.count + 2) / 3)
        let height = rows * paperItemHeight + max(0, rows - 1) * 12
        if paperGridHeight.constant != height { paperGridHeight.constant = height }
    }

    public func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        SFPaperStyle.allCases.count
    }

    public func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "paper", for: indexPath) as! PaperPreviewCell
        let style = SFPaperStyle.allCases[indexPath.item]
        cell.configure(style: style, theme: currentTheme, selected: style == currentStyle)
        return cell
    }

    public func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        currentStyle = SFPaperStyle.allCases[indexPath.item]
        collectionView.reloadData()
        if applyToWholeBook {
            onApplyWholeBook?(currentStyle, currentTheme, currentOpacity)
        } else {
            onSelectPaper?(currentStyle, currentTheme, currentOpacity)
        }
    }

    public func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout, sizeForItemAt indexPath: IndexPath) -> CGSize {
        CGSize(width: max(1, floor((collectionView.bounds.width - 16) / 3)), height: paperItemHeight)
    }

    private var paperItemHeight: CGFloat {
        78 + UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traitCollection).lineHeight * 2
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

private final class PaperPreviewCell: UICollectionViewCell {
    private let preview = PaperPatternPreview()
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        preview.translatesAutoresizingMaskIntoConstraints = false
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = .preferredFont(forTextStyle: .caption1)
        label.adjustsFontForContentSizeCategory = true
        label.textAlignment = .center
        label.numberOfLines = 2
        contentView.addSubview(preview)
        contentView.addSubview(label)
        NSLayoutConstraint.activate([
            preview.topAnchor.constraint(equalTo: contentView.topAnchor),
            preview.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            preview.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            preview.heightAnchor.constraint(equalToConstant: 72),
            label.topAnchor.constraint(equalTo: preview.bottomAnchor, constant: 6),
            label.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            label.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            label.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    func configure(style: SFPaperStyle, theme: SFPaperTheme, selected: Bool) {
        preview.style = style
        preview.theme = theme
        preview.layer.borderWidth = selected ? 2 : 0.5
        preview.layer.borderColor = (selected ? SFDesignTokens.accent : UIColor.separator).resolvedColor(with: traitCollection).cgColor
        label.text = style.displayName
        accessibilityLabel = style.displayName
        accessibilityTraits = selected ? [.button, .selected] : .button
        isAccessibilityElement = true
        preview.setNeedsDisplay()
    }
}

/// Illustrative preview of the same paper categories rendered by the Metal canvas.
private final class PaperPatternPreview: UIView {
    var style: SFPaperStyle = .blank
    var theme: SFPaperTheme = .warmIvory

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerRadius = 10
        layer.cornerCurve = .continuous
        clipsToBounds = true
        isOpaque = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let page = SFColorUtil.rgbaTuple(argb: theme.pageARGB)
        let rule = SFColorUtil.rgbaTuple(argb: theme.ruleARGB)
        ctx.setFillColor(UIColor(red: CGFloat(page.0), green: CGFloat(page.1), blue: CGFloat(page.2), alpha: 1).cgColor)
        ctx.fill(rect)
        ctx.setStrokeColor(UIColor(red: CGFloat(rule.0), green: CGFloat(rule.1), blue: CGFloat(rule.2), alpha: 1).cgColor)
        ctx.setFillColor(UIColor(red: CGFloat(rule.0), green: CGFloat(rule.1), blue: CGFloat(rule.2), alpha: 1).cgColor)
        ctx.setLineWidth(0.7)
        let step: CGFloat = 12
        func line(_ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat) {
            ctx.move(to: CGPoint(x: x1, y: y1)); ctx.addLine(to: CGPoint(x: x2, y: y2))
        }
        if [.lined, .grid, .cornell, .engineering, .trigonometric, .oblique, .numberLines, .threeColumns].contains(style) {
            let spacing: CGFloat = style == .numberLines ? step * 2 : step
            for y in stride(from: step, through: rect.height, by: spacing) { line(0, y, rect.width, y) }
        }
        if [.grid, .engineering, .trigonometric].contains(style) {
            for x in stride(from: step, through: rect.width, by: step) { line(x, 0, x, rect.height) }
        }
        if style == .dot {
            for x in stride(from: step, through: rect.width, by: step) {
                for y in stride(from: step, through: rect.height, by: step) { ctx.fillEllipse(in: CGRect(x: x, y: y, width: 1.5, height: 1.5)) }
            }
        }
        if style == .cornell { line(rect.width * 0.28, 0, rect.width * 0.28, rect.height); line(0, rect.height * 0.8, rect.width, rect.height * 0.8) }
        if style == .threeColumns { line(rect.width * 0.1, 0, rect.width * 0.1, rect.height); line(rect.width * 0.55, 0, rect.width * 0.55, rect.height) }
        if style == .trigonometric { line(rect.midX, 0, rect.midX, rect.height); line(0, rect.midY, rect.width, rect.midY) }
        if style == .oblique { for x in stride(from: -rect.height, through: rect.width, by: step) { line(x, rect.height, x + rect.height, 0) } }
        if style == .numberLines {
            for y in stride(from: step, through: rect.height, by: step * 2) {
                for x in stride(from: step, through: rect.width, by: step) { line(x, y - 3, x, y + 3) }
            }
        }
        if style == .polar {
            let c = CGPoint(x: rect.midX, y: rect.midY)
            for radius in stride(from: step, through: max(rect.width, rect.height), by: step) { ctx.addEllipse(in: CGRect(x: c.x - radius, y: c.y - radius, width: radius * 2, height: radius * 2)) }
            for angle in stride(from: 0.0, to: Double.pi, by: Double.pi / 6) {
                let d = max(rect.width, rect.height)
                let x = CGFloat(cos(angle)) * d, y = CGFloat(sin(angle)) * d
                line(c.x - x, c.y - y, c.x + x, c.y + y)
            }
        }
        ctx.strokePath()
    }
}
