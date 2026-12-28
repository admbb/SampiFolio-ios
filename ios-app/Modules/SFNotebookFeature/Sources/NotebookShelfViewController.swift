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
    public var isInline = false
    public var isCurrentNotebook: (() -> Bool)?
    private weak var darkSwitch: UISwitch?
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
        if isInline { view.backgroundColor = .clear }
        NotificationCenter.default.addObserver(self, selector: #selector(refreshPaperAppearance),
                                               name: .sfPaperFollowSystemDarkDidChange, object: nil)
        currentOpacity = min(100, currentOpacity)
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
        modeSeg.addAction(UIAction { [weak self, weak modeSeg] _ in
            guard let modeSeg, SFCanvasMode.allCases.indices.contains(modeSeg.selectedSegmentIndex) else { return }
            let mode = SFCanvasMode.allCases[modeSeg.selectedSegmentIndex]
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
            let resolved = theme.resolvedColors(darkMode: traitCollection.userInterfaceStyle == .dark)
            let pageRGB = SFColorUtil.rgbaTuple(argb: resolved.page)
            let ruleRGB = SFColorUtil.rgbaTuple(argb: resolved.rule)
            let ruleColor = UIColor(red: CGFloat(ruleRGB.0), green: CGFloat(ruleRGB.1), blue: CGFloat(ruleRGB.2), alpha: max(0.28, CGFloat(ruleRGB.3)))
            let tb = SFDesignTokens.button()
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
                self.applyPaperSelection()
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
        opSlider.accessibilityLabel = "网格透明度"
        opSlider.addAction(UIAction { [weak self, weak opSlider] _ in
            guard let opSlider else { return }
            guard let self = self else { return }
            guard opSlider.value.isFinite else { return }
            self.currentOpacity = UInt8(min(100, max(0, opSlider.value.rounded())))
            opacityHeader.text = "网格透明度：\(self.currentOpacity)%"
            self.applyPaperSelection()
        }, for: .valueChanged)
        stack.addArrangedSubview(opSlider)

        stack.addArrangedSubview(makeHeader("纸张密度"))
        let density = UISegmentedControl(items: ["紧凑", "标准", "宽松"])
        let values: [Float] = [0.75, 1.0, 1.25]
        density.accessibilityIdentifier = "settings.paper.density"
        density.accessibilityLabel = "纸张密度"
        density.selectedSegmentIndex = values.enumerated().min(by: { abs($0.element - storedDensity) < abs($1.element - storedDensity) })?.offset ?? 1
        density.addAction(UIAction { [weak self, weak density] _ in
            guard let self, let density, self.isCurrentNotebook?() != false else { return }
            guard values.indices.contains(density.selectedSegmentIndex) else { return }
            let value = values[density.selectedSegmentIndex]
            UserDefaults.standard.set(value, forKey: densityKey)
            self.onDensityChanged?(value)
        }, for: .valueChanged)
        stack.addArrangedSubview(density)

        let scopeSeg = UISegmentedControl(items: ["仅当前页", "整本笔记"])
        scopeSeg.selectedSegmentIndex = 0
        scopeSeg.addAction(UIAction { [weak self, weak scopeSeg, weak opSlider] _ in
            guard let scopeSeg else { return }
            self?.applyToWholeBook = (scopeSeg.selectedSegmentIndex == 1)
            // Applying to the whole book writes every page, so commit on release.
            opSlider?.isContinuous = scopeSeg.selectedSegmentIndex != 1
        }, for: .valueChanged)
        stack.addArrangedSubview(makeHeader("纸张作用范围"))
        stack.addArrangedSubview(scopeSeg)

        if !isInline {
            let followDarkLabel = UILabel()
            followDarkLabel.text = "纸张随系统深色模式"
            followDarkLabel.font = .preferredFont(forTextStyle: .body)
            followDarkLabel.adjustsFontForContentSizeCategory = true
            followDarkLabel.numberOfLines = 0
            let followDarkSwitch = UISwitch()
            followDarkSwitch.onTintColor = SFDesignTokens.switchTint
            followDarkSwitch.accessibilityLabel = "纸张随系统深色模式"
            followDarkSwitch.isOn = SFPaperAppearance.followSystemDark()
            darkSwitch = followDarkSwitch
            followDarkSwitch.addAction(UIAction { [weak followDarkSwitch] _ in
                guard let followDarkSwitch else { return }
                SFPaperAppearance.setFollowSystemDark(followDarkSwitch.isOn)
            }, for: .valueChanged)
            let followDarkRow = UIStackView(arrangedSubviews: [followDarkLabel, UIView(), followDarkSwitch])
            followDarkRow.alignment = .center
            stack.addArrangedSubview(followDarkRow)
        }

        let hideGridLabel = UILabel()
        hideGridLabel.text = "导出整本 PDF 时隐藏辅助网格"
        hideGridLabel.font = .preferredFont(forTextStyle: .body)
        hideGridLabel.adjustsFontForContentSizeCategory = true
        hideGridLabel.numberOfLines = 0
        let hideGridSwitch = UISwitch()
        hideGridSwitch.onTintColor = SFDesignTokens.switchTint
        hideGridSwitch.accessibilityLabel = "导出整本 PDF 时隐藏辅助网格"
        hideGridSwitch.accessibilityIdentifier = "settings.paper.hideGridInPdf"
        hideGridSwitch.isOn = UserDefaults.standard.bool(forKey: hideGridKey)
        hideGridSwitch.addAction(UIAction { [weak self, weak hideGridSwitch] _ in
            guard let self, let hideGridSwitch, self.isCurrentNotebook?() != false else { return }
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

    @objc private func refreshPaperAppearance() {
        darkSwitch?.isOn = SFPaperAppearance.followSystemDark()
        refreshThemeSwatches()
        paperGrid?.reloadData()
    }

    public override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        refreshThemeSwatches()
        paperGrid?.reloadData()
    }

    private func refreshThemeSwatches() {
        let isDark = traitCollection.userInterfaceStyle == .dark
        let resolvedAccent = SFDesignTokens.accent.resolvedColor(with: traitCollection).cgColor
        for entry in themeSwatches {
            let resolved = entry.theme.resolvedColors(darkMode: isDark)
            let pageRGB = SFColorUtil.rgbaTuple(argb: resolved.page)
            let ruleRGB = SFColorUtil.rgbaTuple(argb: resolved.rule)
            entry.swatch.backgroundColor = UIColor(red: CGFloat(pageRGB.0), green: CGFloat(pageRGB.1), blue: CGFloat(pageRGB.2), alpha: 1)
            let borderRule = UIColor(red: CGFloat(ruleRGB.0), green: CGFloat(ruleRGB.1), blue: CGFloat(ruleRGB.2), alpha: max(0.28, CGFloat(ruleRGB.3)))
            let selected = entry.theme == currentTheme
            entry.button.accessibilityTraits = selected ? [.button, .selected] : .button
            entry.swatch.layer.borderWidth = selected ? 2 : 1
            entry.swatch.layer.borderColor = selected ? resolvedAccent : borderRule.cgColor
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
        guard let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "paper", for: indexPath) as? PaperPreviewCell else {
            return UICollectionViewCell()
        }
        let style = SFPaperStyle.allCases[indexPath.item]
        cell.configure(style: style, theme: currentTheme, selected: style == currentStyle)
        return cell
    }

    public func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard SFPaperStyle.allCases.indices.contains(indexPath.item) else { return }
        currentStyle = SFPaperStyle.allCases[indexPath.item]
        collectionView.reloadData()
        applyPaperSelection()
    }

    private func applyPaperSelection() {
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
        l.font = .systemFont(ofSize: 12, weight: .semibold)
        l.numberOfLines = 0
        l.textColor = .secondaryLabel
        return l
    }

}

private final class PaperPreviewCell: UICollectionViewCell {
    private let preview = SFPaperPatternView()
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        preview.cellStep = 12
        preview.drawsBackgroundFill = true
        preview.layer.cornerRadius = 14
        preview.layer.cornerCurve = .continuous
        preview.layer.borderWidth = 0.5
        SFDesignTokens.setBorder(preview, color: SFDesignTokens.hairlineBorder, width: preview.layer.borderWidth)
        preview.clipsToBounds = true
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

    override func prepareForReuse() {
        super.prepareForReuse()
        preview.layer.borderWidth = 0.5
        SFDesignTokens.setBorder(preview, color: SFDesignTokens.hairlineBorder, width: preview.layer.borderWidth)
        label.text = nil
        accessibilityLabel = nil
        accessibilityTraits = .button
    }

    func configure(style: SFPaperStyle, theme: SFPaperTheme, selected: Bool) {
        preview.style = style
        preview.theme = theme
        preview.layer.borderWidth = selected ? 2 : 0.5
        SFDesignTokens.setBorder(preview, color: (selected ? SFDesignTokens.accent : UIColor.separator), width: preview.layer.borderWidth)
        label.text = style.displayName
        accessibilityLabel = style.displayName
        accessibilityTraits = selected ? [.button, .selected] : .button
        isAccessibilityElement = true
        preview.setNeedsDisplay()
    }
}
