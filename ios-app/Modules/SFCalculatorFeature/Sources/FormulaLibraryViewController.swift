import UIKit
import UniformTypeIdentifiers
import SFModel
import SFMath
import SFUIKitDesign

/// Searchable formula library & 20-sheet High School / University formula table browser
/// with single-column 22pt offscreen KaTeX cards, `RecessedMicroGridView` slots,
/// horizontal module filter chips, and in-page formula sheet detail browsing (100% pure UIKit).
public final class FormulaLibraryViewController: UIViewController, UIDocumentPickerDelegate, UICollectionViewDataSource, UICollectionViewDelegate {
    private enum DisplayItem {
        case entry(SFFormulaEntry, fromSheet: Bool)
        case sheet(SFFormulaSheetTable)
    }

    private static let stageNames = ["", "小学", "初中", "高中", "大学"]
    private static let sheetTabIndex = 5
    private static let entryCellID = "SFFormulaLibraryEntryCell"
    private static let sheetCellID = "SFFormulaLibrarySheetCell"

    public var isEmbedded: Bool = false
    public var onInsertFormula: ((SFFormulaItem) -> Void)?

    public let renderer = SFFormulaThumbnailRenderer()

    // Top chrome (compact 3 layers)
    public var guideTargets: [UIView] { [searchField, moduleChipBar] }
    private let searchField = UITextField()
    private let importBtn = SFDesignTokens.button()
    private let stageSeg = UISegmentedControl(items: ["全部", "小学", "初中", "高中", "大学", "公式表(20)"])

    // Layer 3A: Horizontal module filter chips + count
    private let moduleChipBar = UIView()
    private let moduleChipScroll = UIScrollView()
    private let moduleChipStack = UIStackView()
    private let matchCountLabel = UILabel()
    private var moduleChipButtons: [(module: String?, button: UIButton)] = []

    // Layer 3B: In-page formula sheet detail toolbar
    private let sheetDetailBar = UIView()
    private let sheetBackBtn = SFDesignTokens.button()
    private let sheetDetailTitleLabel = UILabel()
    private let sheetInsertAllBtn = SFDesignTokens.button()

    // Reusable single-column list
    private var collectionView: UICollectionView!
    private let emptyStateLabel = UILabel()

    // Floating toast (does not consume vertical list space)
    private let toastContainer = UIView()
    private let toastLabel = UILabel()
    private var toastDismissWork: DispatchWorkItem?

    // Data & view state
    private var allEntries: [SFFormulaEntry] = []
    private var entryIndex: [String: String] = [:]
    private var sheetIndex: [String: String] = [:]
    private var availableModules: [String] = []
    private var selectedModule: String?
    private var activeSheet: SFFormulaSheetTable?
    private var displayedItems: [DisplayItem] = []
    private var expandedSourceIDs = Set<String>()

    // MARK: - Testing Hooks

    public var selectedStageIndexForTesting: Int { stageSeg.selectedSegmentIndex }
    public var selectedModuleForTesting: String? { selectedModule }
    public var availableModulesForTesting: [String] { availableModules }
    public var activeSheetIDForTesting: String? { activeSheet?.id }
    public var isModuleBarHiddenForTesting: Bool { moduleChipBar.isHidden }
    public var isSheetDetailBarHiddenForTesting: Bool { sheetDetailBar.isHidden }
    public var displayedEntryIDsForTesting: [String] {
        displayedItems.compactMap {
            if case .entry(let e, _) = $0 { return e.id }
            return nil
        }
    }
    public var displayedSheetIDsForTesting: [String] {
        displayedItems.compactMap {
            if case .sheet(let s) = $0 { return s.id }
            return nil
        }
    }

    public func selectStageForTesting(_ index: Int) {
        loadViewIfNeeded()
        stageSeg.selectedSegmentIndex = max(0, min(Self.sheetTabIndex, index))
        handleStageChanged()
    }

    public func selectModuleForTesting(_ module: String?) {
        loadViewIfNeeded()
        selectedModule = module
        updateModuleChipStyles()
        reloadList()
    }

    public func setSearchQueryForTesting(_ query: String) {
        loadViewIfNeeded()
        searchField.text = query
        reloadList()
    }

    public func openSheetDetailForTesting(sheetID: String) {
        loadViewIfNeeded()
        guard let sheet = SFFormulaLibraryStore.sheets.first(where: { $0.id == sheetID }) else { return }
        enterSheetDetail(sheet)
    }

    public func exitSheetDetailForTesting() {
        loadViewIfNeeded()
        exitSheetDetail()
    }

    // MARK: - Lifecycle

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "公式速查库"
        SFDesignTokens.styleForm(view)

        rebuildData()
        renderer.attach(to: view)

        let searchRow = buildSearchRow()
        configureStageControl()
        buildModuleChipBar()
        buildSheetDetailBar()
        buildCollectionView()
        buildToast()

        let headerStack = UIStackView(arrangedSubviews: [searchRow, stageSeg, moduleChipBar, sheetDetailBar])
        headerStack.axis = .vertical
        headerStack.spacing = 8
        headerStack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(headerStack)
        view.addSubview(collectionView)
        view.addSubview(toastContainer)

        NSLayoutConstraint.activate([
            headerStack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 10),
            headerStack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 14),
            headerStack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -14),

            collectionView.topAnchor.constraint(equalTo: headerStack.bottomAnchor, constant: 8),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),

            toastContainer.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            toastContainer.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -14),
            toastContainer.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 24),
            toastContainer.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -24)
        ])

        rebuildModuleChips()
        reloadList()
    }

    public override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
            updateModuleChipStyles()
            updateSearchChromeColors()
            toastContainer.layer.borderColor = SFDesignTokens.hairlineBorder.resolvedColor(with: traitCollection).cgColor
            collectionView.reloadData()
        }
    }

    deinit {
        toastDismissWork?.cancel()
    }

    @objc private func dismissKeyboard() { view.endEditing(true) }

    // MARK: - UI Construction

    private func buildSearchRow() -> UIStackView {
        searchField.placeholder = "搜索公式名 / 模块 / 拼音 / 首字母（如 wd、ds）"
        searchField.accessibilityLabel = "搜索公式"
        searchField.borderStyle = .none
        searchField.backgroundColor = .tertiarySystemFill
        searchField.layer.cornerRadius = 12
        searchField.layer.cornerCurve = .continuous
        searchField.layer.borderWidth = 0.5
        searchField.layer.borderColor = SFDesignTokens.hairlineBorder.resolvedColor(with: traitCollection).cgColor
        searchField.tintColor = SFDesignTokens.brandAccent
        searchField.font = .preferredFont(forTextStyle: .subheadline)
        searchField.adjustsFontForContentSizeCategory = true
        searchField.clearButtonMode = .whileEditing
        searchField.autocapitalizationType = .none
        searchField.autocorrectionType = .no
        searchField.returnKeyType = .search
        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.heightAnchor.constraint(equalToConstant: 38).isActive = true

        let iconWrap = UIView(frame: CGRect(x: 0, y: 0, width: 34, height: 38))
        let iconView = UIImageView(image: UIImage(
            systemName: "magnifyingglass",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .medium)
        ))
        iconView.tintColor = .secondaryLabel
        iconView.contentMode = .scaleAspectFit
        iconView.frame = CGRect(x: 11, y: 11, width: 16, height: 16)
        iconWrap.addSubview(iconView)
        searchField.leftView = iconWrap
        searchField.leftViewMode = .always

        let keyboardBar = UIToolbar()
        keyboardBar.sizeToFit()
        keyboardBar.items = [
            UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil),
            UIBarButtonItem(title: "收起键盘", style: .done, target: self, action: #selector(dismissKeyboard))
        ]
        searchField.inputAccessoryView = keyboardBar
        searchField.addAction(UIAction { [weak self] _ in self?.reloadList() }, for: .editingChanged)

        var importCfg = UIButton.Configuration.filled()
        importCfg.image = UIImage(
            systemName: "square.and.arrow.down",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
        )
        importCfg.baseBackgroundColor = SFDesignTokens.subtleFill
        importCfg.baseForegroundColor = .label
        importCfg.cornerStyle = .fixed
        importCfg.background.cornerRadius = 12
        importCfg.contentInsets = .zero
        importBtn.configuration = importCfg
        importBtn.layer.borderWidth = 0.5
        importBtn.layer.borderColor = SFDesignTokens.hairlineBorder.resolvedColor(with: traitCollection).cgColor
        importBtn.layer.cornerRadius = 12
        importBtn.layer.cornerCurve = .continuous
        importBtn.translatesAutoresizingMaskIntoConstraints = false
        importBtn.widthAnchor.constraint(equalToConstant: 38).isActive = true
        importBtn.heightAnchor.constraint(equalToConstant: 38).isActive = true
        SFDesignTokens.applyIconInteraction(to: importBtn, tooltip: "导入 JSON 公式包")
        importBtn.addAction(UIAction { [weak self] _ in self?.pickFormulaPack() }, for: .touchUpInside)

        let row = UIStackView(arrangedSubviews: [searchField, importBtn])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 8
        return row
    }

    private func configureStageControl() {
        stageSeg.selectedSegmentIndex = 0
        stageSeg.accessibilityLabel = "学段筛选"
        stageSeg.addAction(UIAction { [weak self] _ in self?.handleStageChanged() }, for: .valueChanged)
    }

    private func buildModuleChipBar() {
        moduleChipBar.translatesAutoresizingMaskIntoConstraints = false
        moduleChipBar.heightAnchor.constraint(equalToConstant: 30).isActive = true

        moduleChipScroll.showsHorizontalScrollIndicator = true
        moduleChipScroll.alwaysBounceHorizontal = true
        moduleChipScroll.translatesAutoresizingMaskIntoConstraints = false

        moduleChipStack.axis = .horizontal
        moduleChipStack.alignment = .center
        moduleChipStack.spacing = 6
        moduleChipStack.translatesAutoresizingMaskIntoConstraints = false
        moduleChipScroll.addSubview(moduleChipStack)

        matchCountLabel.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
        matchCountLabel.textColor = .secondaryLabel
        matchCountLabel.textAlignment = .right
        matchCountLabel.setContentHuggingPriority(.required, for: .horizontal)
        matchCountLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        matchCountLabel.translatesAutoresizingMaskIntoConstraints = false

        moduleChipBar.addSubview(moduleChipScroll)
        moduleChipBar.addSubview(matchCountLabel)

        NSLayoutConstraint.activate([
            moduleChipScroll.leadingAnchor.constraint(equalTo: moduleChipBar.leadingAnchor),
            moduleChipScroll.topAnchor.constraint(equalTo: moduleChipBar.topAnchor),
            moduleChipScroll.bottomAnchor.constraint(equalTo: moduleChipBar.bottomAnchor),
            moduleChipScroll.trailingAnchor.constraint(equalTo: matchCountLabel.leadingAnchor, constant: -8),

            matchCountLabel.trailingAnchor.constraint(equalTo: moduleChipBar.trailingAnchor),
            matchCountLabel.centerYAnchor.constraint(equalTo: moduleChipBar.centerYAnchor),

            moduleChipStack.topAnchor.constraint(equalTo: moduleChipScroll.contentLayoutGuide.topAnchor),
            moduleChipStack.bottomAnchor.constraint(equalTo: moduleChipScroll.contentLayoutGuide.bottomAnchor),
            moduleChipStack.leadingAnchor.constraint(equalTo: moduleChipScroll.contentLayoutGuide.leadingAnchor),
            moduleChipStack.trailingAnchor.constraint(equalTo: moduleChipScroll.contentLayoutGuide.trailingAnchor),
            moduleChipStack.heightAnchor.constraint(equalTo: moduleChipScroll.frameLayoutGuide.heightAnchor)
        ])
    }

    private func buildSheetDetailBar() {
        sheetDetailBar.translatesAutoresizingMaskIntoConstraints = false
        sheetDetailBar.heightAnchor.constraint(equalToConstant: 34).isActive = true
        sheetDetailBar.isHidden = true

        var backCfg = UIButton.Configuration.filled()
        backCfg.title = "返回公式表"
        backCfg.image = UIImage(
            systemName: "chevron.left",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .bold)
        )
        backCfg.imagePadding = 4
        backCfg.cornerStyle = .capsule
        backCfg.baseBackgroundColor = SFDesignTokens.subtleFill
        backCfg.baseForegroundColor = .label
        backCfg.contentInsets = NSDirectionalEdgeInsets(top: 5, leading: 10, bottom: 5, trailing: 12)
        backCfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 12.5, weight: .semibold)
            return out
        }
        sheetBackBtn.configuration = backCfg
        sheetBackBtn.accessibilityLabel = "返回公式表"
        sheetBackBtn.setContentHuggingPriority(.required, for: .horizontal)
        sheetBackBtn.setContentCompressionResistancePriority(.required, for: .horizontal)
        sheetBackBtn.addAction(UIAction { [weak self] _ in self?.exitSheetDetail() }, for: .touchUpInside)

        sheetDetailTitleLabel.font = .preferredFont(forTextStyle: .subheadline).withTraits(.traitBold)
        sheetDetailTitleLabel.textColor = .label
        sheetDetailTitleLabel.textAlignment = .center
        sheetDetailTitleLabel.lineBreakMode = .byTruncatingTail
        sheetDetailTitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        var insertAllCfg = UIButton.Configuration.filled()
        insertAllCfg.cornerStyle = .capsule
        insertAllCfg.baseBackgroundColor = SFDesignTokens.actionFill
        insertAllCfg.baseForegroundColor = SFDesignTokens.onActionFill
        insertAllCfg.contentInsets = NSDirectionalEdgeInsets(top: 5, leading: 12, bottom: 5, trailing: 12)
        insertAllCfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 12.5, weight: .semibold)
            return out
        }
        sheetInsertAllBtn.configuration = insertAllCfg
        sheetInsertAllBtn.setContentHuggingPriority(.required, for: .horizontal)
        sheetInsertAllBtn.setContentCompressionResistancePriority(.required, for: .horizontal)
        sheetInsertAllBtn.addAction(UIAction { [weak self] _ in
            guard let self, let sheet = self.activeSheet else { return }
            self.insertSheet(sheet)
        }, for: .touchUpInside)

        let row = UIStackView(arrangedSubviews: [sheetBackBtn, sheetDetailTitleLabel, sheetInsertAllBtn])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        sheetDetailBar.addSubview(row)

        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: sheetDetailBar.topAnchor),
            row.bottomAnchor.constraint(equalTo: sheetDetailBar.bottomAnchor),
            row.leadingAnchor.constraint(equalTo: sheetDetailBar.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: sheetDetailBar.trailingAnchor)
        ])
    }

    private func buildCollectionView() {
        let itemSize = NSCollectionLayoutSize(
            widthDimension: .fractionalWidth(1.0),
            heightDimension: .estimated(126)
        )
        let item = NSCollectionLayoutItem(layoutSize: itemSize)
        let group = NSCollectionLayoutGroup.vertical(layoutSize: itemSize, subitems: [item])
        let section = NSCollectionLayoutSection(group: group)
        section.interGroupSpacing = 10
        section.contentInsets = NSDirectionalEdgeInsets(top: 2, leading: 14, bottom: 18, trailing: 14)
        let layout = UICollectionViewCompositionalLayout(section: section)

        collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        collectionView.backgroundColor = .clear
        collectionView.keyboardDismissMode = .interactive
        collectionView.alwaysBounceVertical = true
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.register(SFFormulaLibraryEntryCell.self, forCellWithReuseIdentifier: Self.entryCellID)
        collectionView.register(FormulaSheetCell.self, forCellWithReuseIdentifier: Self.sheetCellID)

        emptyStateLabel.font = .preferredFont(forTextStyle: .subheadline)
        emptyStateLabel.textColor = .secondaryLabel
        emptyStateLabel.textAlignment = .center
        emptyStateLabel.numberOfLines = 0
        collectionView.backgroundView = emptyStateLabel
    }

    private func buildToast() {
        toastContainer.translatesAutoresizingMaskIntoConstraints = false
        toastContainer.isUserInteractionEnabled = false
        toastContainer.alpha = 0
        toastContainer.backgroundColor = SFDesignTokens.surfaceElevated
        toastContainer.layer.cornerRadius = 18
        toastContainer.layer.cornerCurve = .continuous
        toastContainer.layer.borderWidth = 0.5
        toastContainer.layer.borderColor = SFDesignTokens.hairlineBorder.resolvedColor(with: traitCollection).cgColor
        SFDesignTokens.applyFloatingShadow(to: toastContainer, opacity: 0.14, radius: 12, offsetY: 4)

        toastLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        toastLabel.textColor = .label
        toastLabel.textAlignment = .center
        toastLabel.numberOfLines = 2
        toastLabel.translatesAutoresizingMaskIntoConstraints = false
        toastContainer.addSubview(toastLabel)

        NSLayoutConstraint.activate([
            toastLabel.topAnchor.constraint(equalTo: toastContainer.topAnchor, constant: 8),
            toastLabel.bottomAnchor.constraint(equalTo: toastContainer.bottomAnchor, constant: -8),
            toastLabel.leadingAnchor.constraint(equalTo: toastContainer.leadingAnchor, constant: 14),
            toastLabel.trailingAnchor.constraint(equalTo: toastContainer.trailingAnchor, constant: -14)
        ])
    }

    private func updateSearchChromeColors() {
        let border = SFDesignTokens.hairlineBorder.resolvedColor(with: traitCollection).cgColor
        searchField.layer.borderColor = border
        importBtn.layer.borderColor = border
    }

    // MARK: - Data & Filtering

    private func rebuildData() {
        allEntries = SFFormulaLibraryStore.loadCustomEntries() + SFFormulaLibraryStore.builtinEntries
        entryIndex = Dictionary(uniqueKeysWithValues: allEntries.map { e in
            (e.id, SFFormulaLibraryStore.pinyinKey(for: "\(e.name) \(e.module) \(e.stage) \(e.latex) \(e.keywords)"))
        })
        sheetIndex = Dictionary(uniqueKeysWithValues: SFFormulaLibraryStore.sheets.map { s in
            (s.id, SFFormulaLibraryStore.pinyinKey(for: "\(s.title) \(s.stage) " + s.rows.map(\.label).joined(separator: " ")))
        })
    }

    private func currentTargetStageName() -> String {
        let idx = stageSeg.selectedSegmentIndex
        guard idx >= 0 && idx < Self.stageNames.count else { return "" }
        return Self.stageNames[idx]
    }

    private func handleStageChanged() {
        selectedModule = nil
        activeSheet = nil
        rebuildModuleChips()
        reloadList()
    }

    private func rebuildModuleChips() {
        moduleChipStack.arrangedSubviews.forEach {
            moduleChipStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        moduleChipButtons.removeAll()

        let stageIdx = stageSeg.selectedSegmentIndex
        guard stageIdx != Self.sheetTabIndex else {
            availableModules = []
            return
        }

        let targetStage = currentTargetStageName()
        var seen = Set<String>()
        var modules: [String] = []
        for entry in allEntries {
            guard targetStage.isEmpty || entry.stage == targetStage else { continue }
            if seen.insert(entry.module).inserted {
                modules.append(entry.module)
            }
        }
        availableModules = modules

        let chipItems: [(String?, String)] = [(nil, "全部模块")] + modules.map { ($0, $0) }
        for (mod, title) in chipItems {
            let b = SFDesignTokens.button()
            var cfg = UIButton.Configuration.filled()
            cfg.title = title
            cfg.cornerStyle = .capsule
            cfg.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 11, bottom: 4, trailing: 11)
            cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var out = incoming
                out.font = .systemFont(ofSize: 12, weight: .semibold)
                return out
            }
            b.configuration = cfg
            b.layer.cornerRadius = 13
            b.layer.cornerCurve = .continuous
            b.layer.borderWidth = 0.8
            b.heightAnchor.constraint(equalToConstant: 26).isActive = true
            b.setContentHuggingPriority(.required, for: .horizontal)
            b.setContentCompressionResistancePriority(.required, for: .horizontal)
            b.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                self.selectedModule = mod
                self.updateModuleChipStyles()
                self.reloadList()
            }, for: .touchUpInside)
            moduleChipStack.addArrangedSubview(b)
            moduleChipButtons.append((mod, b))
        }
        updateModuleChipStyles()
    }

    private func updateModuleChipStyles() {
        for (mod, btn) in moduleChipButtons {
            let selected = (mod == selectedModule)
            var cfg = btn.configuration ?? .filled()
            cfg.baseBackgroundColor = selected ? SFDesignTokens.selectionFill : SFDesignTokens.surfaceElevated
            cfg.baseForegroundColor = selected ? SFDesignTokens.brandText : .secondaryLabel
            btn.configuration = cfg
            let borderColor = selected ? SFDesignTokens.brandAccent : SFDesignTokens.hairlineBorder
            btn.layer.borderColor = borderColor.resolvedColor(with: traitCollection).cgColor
        }
    }

    private func enterSheetDetail(_ sheet: SFFormulaSheetTable) {
        activeSheet = sheet
        sheetDetailTitleLabel.text = sheet.title
        var insertAllCfg = sheetInsertAllBtn.configuration
        insertAllCfg?.title = "整表插入 (\(sheet.rows.count) 条)"
        sheetInsertAllBtn.configuration = insertAllCfg
        reloadList()
        collectionView.setContentOffset(.zero, animated: false)
    }

    private func exitSheetDetail() {
        activeSheet = nil
        reloadList()
        collectionView.setContentOffset(.zero, animated: false)
    }

    private func reloadList() {
        let query = searchField.text?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let stageIdx = stageSeg.selectedSegmentIndex

        if let sheet = activeSheet {
            moduleChipBar.isHidden = true
            sheetDetailBar.isHidden = false
            let rows: [DisplayItem] = sheet.rows.enumerated().compactMap { idx, row in
                if !query.isEmpty {
                    let key = SFFormulaLibraryStore.pinyinKey(for: "\(row.label) \(row.latex)")
                    guard key.contains(query) else { return nil }
                }
                let synthetic = SFFormulaEntry(
                    id: "sheet:\(sheet.id):\(idx)",
                    stage: sheet.stage,
                    module: sheet.title,
                    name: row.label,
                    latex: row.latex,
                    keywords: ""
                )
                return .entry(synthetic, fromSheet: true)
            }
            displayedItems = rows
            emptyStateLabel.text = rows.isEmpty ? "表内未匹配到公式\n清空搜索关键词即可查看全部 \(sheet.rows.count) 条" : nil
            emptyStateLabel.isHidden = !rows.isEmpty
            collectionView.reloadData()
            return
        }

        sheetDetailBar.isHidden = true

        if stageIdx == Self.sheetTabIndex {
            moduleChipBar.isHidden = true
            let sheets = SFFormulaLibraryStore.sheets.filter {
                query.isEmpty || (sheetIndex[$0.id]?.contains(query) ?? false)
            }
            displayedItems = sheets.map { .sheet($0) }
            emptyStateLabel.text = sheets.isEmpty ? "未找到匹配的公式表" : nil
            emptyStateLabel.isHidden = !sheets.isEmpty
            collectionView.reloadData()
            return
        }

        moduleChipBar.isHidden = false
        let targetStage = currentTargetStageName()
        let filteredEntries = allEntries.filter { e in
            let matchesStage = targetStage.isEmpty || e.stage == targetStage
            let matchesModule = (selectedModule == nil) || (e.module == selectedModule)
            let matchesQuery = query.isEmpty || (entryIndex[e.id]?.contains(query) ?? false)
            return matchesStage && matchesModule && matchesQuery
        }

        var items = filteredEntries.map { DisplayItem.entry($0, fromSheet: false) }
        if targetStage.isEmpty && selectedModule == nil && !query.isEmpty {
            let matchingSheets = SFFormulaLibraryStore.sheets.filter { sheetIndex[$0.id]?.contains(query) ?? false }
            items.append(contentsOf: matchingSheets.map { .sheet($0) })
        }

        displayedItems = items
        matchCountLabel.text = "\(filteredEntries.count) 条"
        emptyStateLabel.text = items.isEmpty ? "未找到匹配公式\n可尝试拼音首字母（如 ds、qggs）或切换学段与模块" : nil
        emptyStateLabel.isHidden = !items.isEmpty
        collectionView.reloadData()
    }

    // MARK: - Actions

    private func insertEntry(_ entry: SFFormulaEntry, fromSheet: Bool) {
        let clean = SFLatexSanitizer.sanitize(entry.latex)
        let rect = fromSheet
            ? CGRect(x: 0, y: 0, width: 460, height: 84)
            : CGRect(x: 0, y: 0, width: 420, height: 80)
        onInsertFormula?(SFFormulaItem(worldRect: rect, latex: clean))
        if !isEmbedded { dismiss(animated: true) }
    }

    private func insertSheet(_ sheet: SFFormulaSheetTable) {
        let h = max(180, CGFloat(sheet.rows.count) * 44 + 60)
        onInsertFormula?(SFFormulaItem(worldRect: CGRect(x: 0, y: 0, width: 640, height: h), latex: sheet.asAlignedLatex, fontSize: 26))
        if !isEmbedded { dismiss(animated: true) }
    }

    private func toggleSource(for entryID: String) {
        if expandedSourceIDs.contains(entryID) {
            expandedSourceIDs.remove(entryID)
        } else {
            expandedSourceIDs.insert(entryID)
        }
        guard let idx = displayedItems.firstIndex(where: {
            if case .entry(let e, _) = $0 { return e.id == entryID }
            return false
        }) else { return }
        let ip = IndexPath(item: idx, section: 0)
        if let cell = collectionView.cellForItem(at: ip) as? SFFormulaLibraryEntryCell {
            cell.setSourceExpanded(expandedSourceIDs.contains(entryID))
        }
        collectionView.performBatchUpdates(nil)
    }

    private func showToast(_ message: String) {
        toastDismissWork?.cancel()
        toastLabel.text = message
        UIView.animate(withDuration: 0.16) {
            self.toastContainer.alpha = 1.0
        }
        let work = DispatchWorkItem { [weak self] in
            UIView.animate(withDuration: 0.28) {
                self?.toastContainer.alpha = 0.0
            }
        }
        toastDismissWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8, execute: work)
    }

    private func pickFormulaPack() {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.json], asCopy: true)
        picker.delegate = self
        present(picker, animated: true)
    }

    public func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        Task { [weak self] in
            do {
                let count = try await FormulaPackImporter.shared.load(url)
                guard let self else { return }
                self.rebuildData()
                self.rebuildModuleChips()
                self.reloadList()
                self.showToast("已导入 \(count) 条自定义公式")
            } catch {
                self?.showToast("导入失败：\(error.localizedDescription)")
            }
        }
    }

    // MARK: - UICollectionViewDataSource & Delegate

    public func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        displayedItems.count
    }

    public func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let item = displayedItems[indexPath.item]
        let isDark = traitCollection.userInterfaceStyle == .dark
        let hostWidth = collectionView.bounds.width > 0 ? collectionView.bounds.width : 520

        switch item {
        case .entry(let entry, let fromSheet):
            guard let cell = collectionView.dequeueReusableCell(withReuseIdentifier: Self.entryCellID, for: indexPath) as? SFFormulaLibraryEntryCell else {
                return UICollectionViewCell()
            }
            let maxWidth = Int(max(200, hostWidth - 76))
            let key = SFFormulaRenderKey(latex: entry.latex, fontSize: 22, isDark: isDark, maxWidth: maxWidth, displayMode: true)
            let isExpanded = expandedSourceIDs.contains(entry.id)
            cell.configure(
                entry: entry,
                renderKey: key,
                isSourceExpanded: isExpanded,
                cachedImage: renderer.cachedImage(for: key),
                onToggleSource: { [weak self] in self?.toggleSource(for: entry.id) },
                onCopy: { [weak self] in
                    UIPasteboard.general.string = entry.latex
                    self?.showToast("已复制：\(entry.name)")
                },
                onInsert: { [weak self] in self?.insertEntry(entry, fromSheet: fromSheet) }
            )
            if renderer.cachedImage(for: key) == nil {
                renderer.render(key: key) { [weak cell] image in
                    cell?.applyRenderedImage(image, for: key)
                }
            }
            return cell

        case .sheet(let sheet):
            guard let cell = collectionView.dequeueReusableCell(withReuseIdentifier: Self.sheetCellID, for: indexPath) as? FormulaSheetCell else {
                return UICollectionViewCell()
            }
            let maxWidth = Int(max(140, hostWidth - 160))
            let previews = Array(sheet.rows.prefix(2))
            let keys = previews.map {
                SFFormulaRenderKey(latex: $0.latex, fontSize: 16, isDark: isDark, maxWidth: maxWidth, displayMode: false)
            }
            let cached = keys.map { renderer.cachedImage(for: $0) }
            cell.configure(
                sheet: sheet,
                previewKeys: keys,
                cachedImages: cached,
                onBrowse: { [weak self] in self?.enterSheetDetail(sheet) },
                onInsertAll: { [weak self] in self?.insertSheet(sheet) }
            )
            for (idx, key) in keys.enumerated() where cached[idx] == nil {
                renderer.render(key: key) { [weak cell] image in
                    cell?.applyPreviewImage(image, for: key, at: idx)
                }
            }
            return cell
        }
    }

    public func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        let item = displayedItems[indexPath.item]
        switch item {
        case .entry(let entry, let fromSheet):
            insertEntry(entry, fromSheet: fromSheet)
        case .sheet(let sheet):
            enterSheetDetail(sheet)
        }
    }
}

// MARK: - Single-Column 22pt Formula Entry Cell

public final class SFFormulaLibraryEntryCell: UICollectionViewCell {
    private let cardView = UIView()
    private let nameLabel = UILabel()
    private let badgeContainer = UIView()
    private let badgeLabel = UILabel()
    private let sourceBtn = SFDesignTokens.compactButton()
    private let copyBtn = SFDesignTokens.compactButton()
    private let insertBtn = SFDesignTokens.button()
    private let formulaGrid = RecessedMicroGridView(cornerRadius: 12)
    private let formulaImageView = UIImageView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let fallbackLabel = UILabel()
    private let sourceDrawer = UIView()
    private let sourceLabel = UILabel()

    public private(set) var representedKey: SFFormulaRenderKey?
    public var renderedImageForTesting: UIImage? { formulaImageView.image }

    private var onToggleSource: (() -> Void)?
    private var onCopy: (() -> Void)?
    private var onInsert: (() -> Void)?

    public override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentView.backgroundColor = .clear

        SFDesignTokens.styleContentSurface(cardView)
        cardView.layer.cornerRadius = SFDesignTokens.cornerCard
        cardView.layer.cornerCurve = .continuous
        cardView.layer.borderWidth = 0.5
        cardView.layer.borderColor = SFDesignTokens.hairlineBorder.resolvedColor(with: traitCollection).cgColor
        cardView.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(cardView)

        nameLabel.font = .preferredFont(forTextStyle: .subheadline).withTraits(.traitBold)
        nameLabel.textColor = .label
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        badgeContainer.backgroundColor = SFDesignTokens.subtleFill
        badgeContainer.layer.cornerRadius = 8
        badgeContainer.layer.cornerCurve = .continuous
        badgeLabel.font = .systemFont(ofSize: 11, weight: .medium)
        badgeLabel.textColor = .secondaryLabel
        badgeLabel.lineBreakMode = .byTruncatingTail
        badgeLabel.translatesAutoresizingMaskIntoConstraints = false
        badgeContainer.addSubview(badgeLabel)
        badgeContainer.setContentHuggingPriority(.required, for: .horizontal)
        badgeContainer.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

        let titleGroup = UIStackView(arrangedSubviews: [nameLabel, badgeContainer])
        titleGroup.axis = .horizontal
        titleGroup.alignment = .center
        titleGroup.spacing = 6

        let iconCfg = UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        configureCompactIconButton(sourceBtn, symbol: "chevron.left.forwardslash.chevron.right", label: "展开或收起 LaTeX 源码", cfg: iconCfg) { [weak self] in
            self?.onToggleSource?()
        }
        configureCompactIconButton(copyBtn, symbol: "doc.on.doc", label: "复制 LaTeX", cfg: iconCfg) { [weak self] in
            self?.onCopy?()
        }

        var insCfg = UIButton.Configuration.filled()
        insCfg.title = "插入"
        insCfg.cornerStyle = .capsule
        insCfg.baseBackgroundColor = SFDesignTokens.selectionFill
        insCfg.baseForegroundColor = SFDesignTokens.brandText
        insCfg.contentInsets = NSDirectionalEdgeInsets(top: 5, leading: 11, bottom: 5, trailing: 11)
        insCfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 12.5, weight: .semibold)
            return out
        }
        insertBtn.configuration = insCfg
        insertBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 36).isActive = true
        insertBtn.setContentHuggingPriority(.required, for: .horizontal)
        insertBtn.setContentCompressionResistancePriority(.required, for: .horizontal)
        insertBtn.addAction(UIAction { [weak self] _ in self?.onInsert?() }, for: .touchUpInside)

        let topRow = UIStackView(arrangedSubviews: [titleGroup, UIView(), sourceBtn, copyBtn, insertBtn])
        topRow.axis = .horizontal
        topRow.alignment = .center
        topRow.spacing = 4

        formulaGrid.translatesAutoresizingMaskIntoConstraints = false
        formulaGrid.heightAnchor.constraint(greaterThanOrEqualToConstant: 68).isActive = true

        formulaImageView.contentMode = .scaleAspectFit
        formulaImageView.translatesAutoresizingMaskIntoConstraints = false
        formulaImageView.isUserInteractionEnabled = false
        let preferredImgH = formulaImageView.heightAnchor.constraint(equalToConstant: 56)
        preferredImgH.priority = .defaultLow
        preferredImgH.isActive = true

        spinner.hidesWhenStopped = true
        spinner.color = .secondaryLabel
        spinner.translatesAutoresizingMaskIntoConstraints = false

        fallbackLabel.font = .monospacedSystemFont(ofSize: 15, weight: .regular)
        fallbackLabel.textColor = .secondaryLabel
        fallbackLabel.textAlignment = .center
        fallbackLabel.numberOfLines = 0
        fallbackLabel.isHidden = true
        fallbackLabel.translatesAutoresizingMaskIntoConstraints = false

        formulaGrid.addSubview(formulaImageView)
        formulaGrid.addSubview(spinner)
        formulaGrid.addSubview(fallbackLabel)

        sourceDrawer.backgroundColor = SFDesignTokens.subtleFill
        sourceDrawer.layer.cornerRadius = 10
        sourceDrawer.layer.cornerCurve = .continuous
        sourceDrawer.isHidden = true

        sourceLabel.font = .monospacedSystemFont(ofSize: 12.5, weight: .regular)
        sourceLabel.textColor = SFDesignTokens.brandText
        sourceLabel.numberOfLines = 0
        sourceLabel.translatesAutoresizingMaskIntoConstraints = false
        sourceDrawer.addSubview(sourceLabel)

        let vStack = UIStackView(arrangedSubviews: [topRow, formulaGrid, sourceDrawer])
        vStack.axis = .vertical
        vStack.spacing = 8
        vStack.translatesAutoresizingMaskIntoConstraints = false
        cardView.addSubview(vStack)

        NSLayoutConstraint.activate([
            cardView.topAnchor.constraint(equalTo: contentView.topAnchor),
            cardView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            cardView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            cardView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),

            badgeLabel.topAnchor.constraint(equalTo: badgeContainer.topAnchor, constant: 3),
            badgeLabel.bottomAnchor.constraint(equalTo: badgeContainer.bottomAnchor, constant: -3),
            badgeLabel.leadingAnchor.constraint(equalTo: badgeContainer.leadingAnchor, constant: 7),
            badgeLabel.trailingAnchor.constraint(equalTo: badgeContainer.trailingAnchor, constant: -7),

            formulaImageView.topAnchor.constraint(equalTo: formulaGrid.topAnchor, constant: 12),
            formulaImageView.bottomAnchor.constraint(equalTo: formulaGrid.bottomAnchor, constant: -12),
            formulaImageView.leadingAnchor.constraint(equalTo: formulaGrid.leadingAnchor, constant: 12),
            formulaImageView.trailingAnchor.constraint(equalTo: formulaGrid.trailingAnchor, constant: -12),
            formulaImageView.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            formulaImageView.heightAnchor.constraint(lessThanOrEqualToConstant: 96),

            spinner.centerXAnchor.constraint(equalTo: formulaGrid.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: formulaGrid.centerYAnchor),

            fallbackLabel.topAnchor.constraint(equalTo: formulaGrid.topAnchor, constant: 10),
            fallbackLabel.bottomAnchor.constraint(equalTo: formulaGrid.bottomAnchor, constant: -10),
            fallbackLabel.leadingAnchor.constraint(equalTo: formulaGrid.leadingAnchor, constant: 12),
            fallbackLabel.trailingAnchor.constraint(equalTo: formulaGrid.trailingAnchor, constant: -12),

            sourceLabel.topAnchor.constraint(equalTo: sourceDrawer.topAnchor, constant: 8),
            sourceLabel.bottomAnchor.constraint(equalTo: sourceDrawer.bottomAnchor, constant: -8),
            sourceLabel.leadingAnchor.constraint(equalTo: sourceDrawer.leadingAnchor, constant: 10),
            sourceLabel.trailingAnchor.constraint(equalTo: sourceDrawer.trailingAnchor, constant: -10),

            vStack.topAnchor.constraint(equalTo: cardView.topAnchor, constant: 10),
            vStack.bottomAnchor.constraint(equalTo: cardView.bottomAnchor, constant: -11),
            vStack.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 12),
            vStack.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -12)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    private func configureCompactIconButton(
        _ button: UIButton,
        symbol: String,
        label: String,
        cfg: UIImage.SymbolConfiguration,
        action: @escaping () -> Void
    ) {
        button.setImage(UIImage(systemName: symbol, withConfiguration: cfg), for: .normal)
        button.tintColor = .secondaryLabel
        button.translatesAutoresizingMaskIntoConstraints = false
        button.widthAnchor.constraint(equalToConstant: 36).isActive = true
        button.heightAnchor.constraint(equalToConstant: 36).isActive = true
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        SFDesignTokens.applyIconInteraction(to: button, tooltip: label)
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
    }

    public override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        cardView.layer.borderColor = SFDesignTokens.hairlineBorder.resolvedColor(with: traitCollection).cgColor
    }

    public override func prepareForReuse() {
        super.prepareForReuse()
        representedKey = nil
        formulaImageView.image = nil
        formulaImageView.isHidden = false
        fallbackLabel.text = nil
        fallbackLabel.isHidden = true
        spinner.stopAnimating()
        sourceDrawer.isHidden = true
        onToggleSource = nil
        onCopy = nil
        onInsert = nil
    }

    public func configure(
        entry: SFFormulaEntry,
        renderKey: SFFormulaRenderKey,
        isSourceExpanded: Bool,
        cachedImage: UIImage?,
        onToggleSource: @escaping () -> Void,
        onCopy: @escaping () -> Void,
        onInsert: @escaping () -> Void
    ) {
        self.representedKey = renderKey
        self.onToggleSource = onToggleSource
        self.onCopy = onCopy
        self.onInsert = onInsert

        nameLabel.text = entry.name
        badgeLabel.text = "\(entry.stage) · \(entry.module)"
        copyBtn.accessibilityLabel = "复制 \(entry.name) LaTeX"
        insertBtn.accessibilityLabel = "插入 \(entry.name) 公式到画布"
        sourceLabel.text = entry.latex
        fallbackLabel.text = entry.latex
        setSourceExpanded(isSourceExpanded)

        if let cachedImage {
            formulaImageView.image = cachedImage
            formulaImageView.isHidden = false
            fallbackLabel.isHidden = true
            spinner.stopAnimating()
        } else {
            formulaImageView.image = nil
            formulaImageView.isHidden = false
            fallbackLabel.isHidden = true
            spinner.startAnimating()
        }
    }

    public func setSourceExpanded(_ expanded: Bool) {
        sourceDrawer.isHidden = !expanded
        sourceBtn.tintColor = expanded ? SFDesignTokens.brandAccent : .secondaryLabel
    }

    /// Applies an async rendered bitmap strictly if `key` still matches the cell's current item.
    @discardableResult
    public func applyRenderedImage(_ image: UIImage?, for key: SFFormulaRenderKey) -> Bool {
        guard representedKey == key else { return false }
        spinner.stopAnimating()
        if let image {
            formulaImageView.image = image
            formulaImageView.isHidden = false
            fallbackLabel.isHidden = true
        } else {
            formulaImageView.image = nil
            formulaImageView.isHidden = true
            fallbackLabel.isHidden = false
        }
        return true
    }
}

// MARK: - Formula Sheet Card Cell (with 2 KaTeX preview rows)

private final class FormulaSheetCell: UICollectionViewCell {
    private let cardView = UIView()
    private let titleLabel = UILabel()
    private let badgeContainer = UIView()
    private let badgeLabel = UILabel()
    private let browseBtn = SFDesignTokens.button()
    private let insertAllBtn = SFDesignTokens.button()
    private let previewStack = UIStackView()

    private var previewSlots: [(grid: RecessedMicroGridView, label: UILabel, imageView: UIImageView, fallback: UILabel, key: SFFormulaRenderKey?)] = []
    private var onBrowse: (() -> Void)?
    private var onInsertAll: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentView.backgroundColor = .clear

        SFDesignTokens.styleContentSurface(cardView)
        cardView.layer.cornerRadius = SFDesignTokens.cornerCard
        cardView.layer.cornerCurve = .continuous
        cardView.layer.borderWidth = 0.5
        cardView.layer.borderColor = SFDesignTokens.hairlineBorder.resolvedColor(with: traitCollection).cgColor
        cardView.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(cardView)

        titleLabel.font = .preferredFont(forTextStyle: .subheadline).withTraits(.traitBold)
        titleLabel.textColor = .label
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        badgeContainer.backgroundColor = SFDesignTokens.subtleFill
        badgeContainer.layer.cornerRadius = 8
        badgeContainer.layer.cornerCurve = .continuous
        badgeLabel.font = .systemFont(ofSize: 11, weight: .medium)
        badgeLabel.textColor = .secondaryLabel
        badgeLabel.translatesAutoresizingMaskIntoConstraints = false
        badgeContainer.addSubview(badgeLabel)
        badgeContainer.setContentHuggingPriority(.required, for: .horizontal)
        badgeContainer.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

        var browseCfg = UIButton.Configuration.filled()
        browseCfg.title = "展开逐条"
        browseCfg.cornerStyle = .capsule
        browseCfg.baseBackgroundColor = SFDesignTokens.subtleFill
        browseCfg.baseForegroundColor = .label
        browseCfg.contentInsets = NSDirectionalEdgeInsets(top: 5, leading: 10, bottom: 5, trailing: 10)
        browseCfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 12, weight: .semibold)
            return out
        }
        browseBtn.configuration = browseCfg
        browseBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 34).isActive = true
        browseBtn.setContentHuggingPriority(.required, for: .horizontal)
        browseBtn.setContentCompressionResistancePriority(.required, for: .horizontal)
        browseBtn.addAction(UIAction { [weak self] _ in self?.onBrowse?() }, for: .touchUpInside)

        var allCfg = UIButton.Configuration.filled()
        allCfg.title = "整表插入"
        allCfg.cornerStyle = .capsule
        allCfg.baseBackgroundColor = SFDesignTokens.selectionFill
        allCfg.baseForegroundColor = SFDesignTokens.brandText
        allCfg.contentInsets = NSDirectionalEdgeInsets(top: 5, leading: 10, bottom: 5, trailing: 10)
        allCfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 12, weight: .semibold)
            return out
        }
        insertAllBtn.configuration = allCfg
        insertAllBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 34).isActive = true
        insertAllBtn.setContentHuggingPriority(.required, for: .horizontal)
        insertAllBtn.setContentCompressionResistancePriority(.required, for: .horizontal)
        insertAllBtn.addAction(UIAction { [weak self] _ in self?.onInsertAll?() }, for: .touchUpInside)

        let titleRow = UIStackView(arrangedSubviews: [titleLabel, badgeContainer, UIView()])
        titleRow.axis = .horizontal
        titleRow.alignment = .center
        titleRow.spacing = 6

        let actionRow = UIStackView(arrangedSubviews: [UIView(), browseBtn, insertAllBtn])
        actionRow.axis = .horizontal
        actionRow.alignment = .center
        actionRow.spacing = 8

        previewStack.axis = .vertical
        previewStack.spacing = 6

        for _ in 0..<2 {
            let grid = RecessedMicroGridView(cornerRadius: 10)
            grid.translatesAutoresizingMaskIntoConstraints = false
            grid.heightAnchor.constraint(equalToConstant: 46).isActive = true

            let nameLbl = UILabel()
            nameLbl.font = .systemFont(ofSize: 12.5, weight: .medium)
            nameLbl.textColor = .secondaryLabel
            nameLbl.lineBreakMode = .byTruncatingTail
            nameLbl.setContentHuggingPriority(.required, for: .horizontal)
            nameLbl.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

            let iv = UIImageView()
            iv.contentMode = .scaleAspectFit
            iv.translatesAutoresizingMaskIntoConstraints = false
            iv.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

            let fallback = UILabel()
            fallback.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
            fallback.textColor = .secondaryLabel
            fallback.textAlignment = .right
            fallback.lineBreakMode = .byTruncatingTail
            fallback.isHidden = true

            let row = UIStackView(arrangedSubviews: [nameLbl, iv, fallback])
            row.axis = .horizontal
            row.alignment = .center
            row.spacing = 10
            row.translatesAutoresizingMaskIntoConstraints = false
            grid.addSubview(row)

            NSLayoutConstraint.activate([
                row.topAnchor.constraint(equalTo: grid.topAnchor, constant: 6),
                row.bottomAnchor.constraint(equalTo: grid.bottomAnchor, constant: -6),
                row.leadingAnchor.constraint(equalTo: grid.leadingAnchor, constant: 10),
                row.trailingAnchor.constraint(equalTo: grid.trailingAnchor, constant: -10),
                iv.heightAnchor.constraint(equalToConstant: 32)
            ])
            previewStack.addArrangedSubview(grid)
            previewSlots.append((grid: grid, label: nameLbl, imageView: iv, fallback: fallback, key: nil))
        }

        let vStack = UIStackView(arrangedSubviews: [titleRow, previewStack, actionRow])
        vStack.axis = .vertical
        vStack.spacing = 8
        vStack.translatesAutoresizingMaskIntoConstraints = false
        cardView.addSubview(vStack)

        NSLayoutConstraint.activate([
            cardView.topAnchor.constraint(equalTo: contentView.topAnchor),
            cardView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            cardView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            cardView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),

            badgeLabel.topAnchor.constraint(equalTo: badgeContainer.topAnchor, constant: 3),
            badgeLabel.bottomAnchor.constraint(equalTo: badgeContainer.bottomAnchor, constant: -3),
            badgeLabel.leadingAnchor.constraint(equalTo: badgeContainer.leadingAnchor, constant: 7),
            badgeLabel.trailingAnchor.constraint(equalTo: badgeContainer.trailingAnchor, constant: -7),

            vStack.topAnchor.constraint(equalTo: cardView.topAnchor, constant: 10),
            vStack.bottomAnchor.constraint(equalTo: cardView.bottomAnchor, constant: -10),
            vStack.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 12),
            vStack.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -12)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        cardView.layer.borderColor = SFDesignTokens.hairlineBorder.resolvedColor(with: traitCollection).cgColor
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        onBrowse = nil
        onInsertAll = nil
        for i in previewSlots.indices {
            previewSlots[i].key = nil
            previewSlots[i].imageView.image = nil
            previewSlots[i].imageView.isHidden = false
            previewSlots[i].fallback.text = nil
            previewSlots[i].fallback.isHidden = true
        }
    }

    func configure(
        sheet: SFFormulaSheetTable,
        previewKeys: [SFFormulaRenderKey],
        cachedImages: [UIImage?],
        onBrowse: @escaping () -> Void,
        onInsertAll: @escaping () -> Void
    ) {
        self.onBrowse = onBrowse
        self.onInsertAll = onInsertAll

        titleLabel.text = sheet.title
        badgeLabel.text = "\(sheet.stage) · \(sheet.rows.count) 条"
        let previews = Array(sheet.rows.prefix(2))

        for i in previewSlots.indices {
            if i < previews.count && i < previewKeys.count {
                previewSlots[i].grid.isHidden = false
                previewSlots[i].label.text = previews[i].label
                previewSlots[i].fallback.text = previews[i].latex
                previewSlots[i].key = previewKeys[i]
                if i < cachedImages.count, let img = cachedImages[i] {
                    previewSlots[i].imageView.image = img
                    previewSlots[i].imageView.isHidden = false
                    previewSlots[i].fallback.isHidden = true
                } else {
                    previewSlots[i].imageView.image = nil
                    previewSlots[i].imageView.isHidden = false
                    previewSlots[i].fallback.isHidden = true
                }
            } else {
                previewSlots[i].grid.isHidden = true
                previewSlots[i].key = nil
            }
        }
    }

    func applyPreviewImage(_ image: UIImage?, for key: SFFormulaRenderKey, at index: Int) {
        guard previewSlots.indices.contains(index), previewSlots[index].key == key else { return }
        if let image {
            previewSlots[index].imageView.image = image
            previewSlots[index].imageView.isHidden = false
            previewSlots[index].fallback.isHidden = true
        } else {
            previewSlots[index].imageView.image = nil
            previewSlots[index].imageView.isHidden = true
            previewSlots[index].fallback.isHidden = false
        }
    }
}

private extension UIFont {
    func withTraits(_ traits: UIFontDescriptor.SymbolicTraits) -> UIFont {
        guard let descriptor = fontDescriptor.withSymbolicTraits(traits) else { return self }
        return UIFont(descriptor: descriptor, size: 0)
    }
}

// Serialize the store's read/merge/write sequence across open library panels.
private actor FormulaPackImporter {
    static let shared = FormulaPackImporter()

    func load(_ url: URL) throws -> Int {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let limit = SFFormulaLibraryStore.maximumPackBytes
        var data = Data()
        while data.count <= limit {
            guard let chunk = try file.read(upToCount: min(65536, limit + 1 - data.count)),
                  !chunk.isEmpty else { break }
            data.append(chunk)
        }
        return try SFFormulaLibraryStore.importPackJSON(data).count
    }
}
