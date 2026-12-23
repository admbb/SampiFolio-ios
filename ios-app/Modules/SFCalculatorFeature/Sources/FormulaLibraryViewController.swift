import UIKit
import UniformTypeIdentifiers
import SFModel
import SFMath
import SFUIKitDesign

/// Independent searchable formula library & 20-sheet High School / University formula table browser.
/// Supports Chinese + pinyin/initials search and custom JSON formula pack import.
public final class FormulaLibraryViewController: UIViewController, UIDocumentPickerDelegate {
    public var isEmbedded: Bool = false
    public var onInsertFormula: ((SFFormulaItem) -> Void)?

    private let stageSeg = UISegmentedControl(items: ["全部", "小学", "初中", "高中", "大学", "公式表(20)"])
    private let searchField = UITextField()
    private let statusLabel = UILabel()
    private let listStack = UIStackView()

    private var entries: [SFFormulaEntry] = []
    private var entryIndex: [String: String] = [:]
    private var sheetIndex: [String: String] = [:]

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "公式速查库"
        SFDesignTokens.styleForm(view)

        rebuildData()

        searchField.placeholder = "搜索公式名 / 模块 / 拼音 / 首字母（如 wd、ds）"
        searchField.accessibilityLabel = "搜索公式"
        SFDesignTokens.styleInput(searchField)
        searchField.clearButtonMode = .whileEditing
        searchField.autocapitalizationType = .none
        searchField.autocorrectionType = .no
        searchField.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        let keyboardBar = UIToolbar()
        keyboardBar.sizeToFit()
        keyboardBar.items = [
            UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil),
            UIBarButtonItem(title: "收起键盘", style: .done, target: self, action: #selector(dismissKeyboard))
        ]
        searchField.inputAccessoryView = keyboardBar
        searchField.addAction(UIAction { [weak self] _ in self?.reloadList() }, for: .editingChanged)

        stageSeg.selectedSegmentIndex = 0
        stageSeg.accessibilityLabel = "学段筛选"
        stageSeg.addAction(UIAction { [weak self] _ in self?.reloadList() }, for: .valueChanged)

        let importBtn = UIButton(type: .system)
        importBtn.setTitle("导入 JSON 公式包", for: .normal)
        importBtn.setImage(UIImage(systemName: "square.and.arrow.down"), for: .normal)
        SFDesignTokens.styleActionButton(importBtn)
        importBtn.backgroundColor = SFDesignTokens.subtleFill
        importBtn.setTitleColor(.label, for: .normal)
        importBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        importBtn.addAction(UIAction { [weak self] _ in self?.pickFormulaPack() }, for: .touchUpInside)

        statusLabel.font = .preferredFont(forTextStyle: .footnote)
        statusLabel.adjustsFontForContentSizeCategory = true
        statusLabel.textColor = .secondaryLabel
        statusLabel.numberOfLines = 0

        let scroll = UIScrollView()
        scroll.keyboardDismissMode = .interactive
        scroll.translatesAutoresizingMaskIntoConstraints = false
        listStack.axis = .vertical
        listStack.spacing = 8
        listStack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(listStack)

        let top = UIStackView(arrangedSubviews: [searchField, stageSeg, importBtn, statusLabel, scroll])
        top.axis = .vertical
        top.spacing = 10
        top.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(top)

        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            top.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 14),
            top.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -14),
            top.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -10),
            listStack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            listStack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            listStack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            listStack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            listStack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor)
        ])

        reloadList()
    }

    @objc private func dismissKeyboard() { view.endEditing(true) }

    private func rebuildData() {
        entries = SFFormulaLibraryStore.loadCustomEntries() + SFFormulaLibraryStore.builtinEntries
        entryIndex = Dictionary(uniqueKeysWithValues: entries.map { e in
            (e.id, SFFormulaLibraryStore.pinyinKey(for: "\(e.name) \(e.module) \(e.stage) \(e.latex) \(e.keywords)"))
        })
        sheetIndex = Dictionary(uniqueKeysWithValues: SFFormulaLibraryStore.sheets.map { s in
            (s.id, SFFormulaLibraryStore.pinyinKey(for: "\(s.title) \(s.stage) " + s.rows.map(\.label).joined(separator: " ")))
        })
    }

    private func reloadList() {
        listStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let query = searchField.text?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let stageIdx = stageSeg.selectedSegmentIndex

        if stageIdx == 5 {
            let filtered = SFFormulaLibraryStore.sheets.filter { query.isEmpty || (sheetIndex[$0.id]?.contains(query) ?? false) }
            statusLabel.text = "共 \(filtered.count) 张公式表（点击整表插入到画布，或展开单条插入）。"
            for sheet in filtered {
                listStack.addArrangedSubview(makeSheetCard(sheet))
            }
            return
        }

        let stageNames = ["", "小学", "初中", "高中", "大学"]
        let targetStage = stageNames[max(0, min(4, stageIdx))]
        let filtered = entries.filter { e in
            (targetStage.isEmpty || e.stage == targetStage) &&
            (query.isEmpty || (entryIndex[e.id]?.contains(query) ?? false))
        }
        statusLabel.text = "匹配 \(filtered.count) 条公式（另含 \(SFFormulaLibraryStore.sheets.count) 张整表速查卡片）。"

        for entry in filtered {
            listStack.addArrangedSubview(makeEntryCard(entry))
        }

        if targetStage.isEmpty && !query.isEmpty {
            let matchingSheets = SFFormulaLibraryStore.sheets.filter { sheetIndex[$0.id]?.contains(query) ?? false }
            for sheet in matchingSheets {
                listStack.addArrangedSubview(makeSheetCard(sheet))
            }
        }
    }

    private func makeEntryCard(_ entry: SFFormulaEntry) -> UIView {
        let card = UIView()
        SFDesignTokens.styleContentSurface(card)

        let title = UILabel()
        title.text = "\(entry.name)  ·  \(entry.stage)/\(entry.module)"
        title.font = .preferredFont(forTextStyle: .subheadline)
        title.adjustsFontForContentSizeCategory = true
        title.textColor = .label
        title.numberOfLines = 0

        let latex = UILabel()
        latex.text = entry.latex
        latex.font = UIFontMetrics(forTextStyle: .footnote).scaledFont(for: .monospacedSystemFont(ofSize: 12.5, weight: .regular))
        latex.adjustsFontForContentSizeCategory = true
        latex.textColor = SFDesignTokens.accent
        latex.numberOfLines = 0

        let copyBtn = UIButton(type: .system)
        copyBtn.setTitle("复制", for: .normal)
        SFDesignTokens.styleActionButton(copyBtn)
        copyBtn.accessibilityLabel = "复制 \(entry.name) LaTeX"
        copyBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        copyBtn.addAction(UIAction { [weak self] _ in
            UIPasteboard.general.string = entry.latex
            self?.statusLabel.text = "已复制：\(entry.name)"
        }, for: .touchUpInside)

        let insertBtn = UIButton(type: .system)
        insertBtn.setTitle("插入公式", for: .normal)
        SFDesignTokens.styleActionButton(insertBtn)
        insertBtn.accessibilityLabel = "插入 \(entry.name) 公式到画布"
        insertBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        insertBtn.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            let clean = SFLatexSanitizer.sanitize(entry.latex)
            self.onInsertFormula?(SFFormulaItem(worldRect: CGRect(x: 0, y: 0, width: 420, height: 80), latex: clean))
            if !self.isEmbedded { self.dismiss(animated: true) }
        }, for: .touchUpInside)

        let row = UIStackView(arrangedSubviews: [UIView(), copyBtn, insertBtn])
        row.spacing = 12

        let v = UIStackView(arrangedSubviews: [title, latex, row])
        v.axis = .vertical
        v.spacing = 5
        v.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(v)
        NSLayoutConstraint.activate([
            v.topAnchor.constraint(equalTo: card.topAnchor, constant: 10),
            v.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -8),
            v.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
            v.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -12)
        ])
        return card
    }

    private func makeSheetCard(_ sheet: SFFormulaSheetTable) -> UIView {
        let card = UIView()
        SFDesignTokens.styleContentSurface(card)

        let header = UILabel()
        header.text = "[\(sheet.stage)] \(sheet.title)（\(sheet.rows.count) 条）"
        header.font = .preferredFont(forTextStyle: .subheadline)
        header.adjustsFontForContentSizeCategory = true
        header.textColor = .label
        header.numberOfLines = 0

        let preview = UILabel()
        preview.text = sheet.rows.prefix(4).map { "• \($0.label): \($0.latex)" }.joined(separator: "\n")
        preview.font = UIFontMetrics(forTextStyle: .caption1).scaledFont(for: .monospacedSystemFont(ofSize: 11.5, weight: .regular))
        preview.adjustsFontForContentSizeCategory = true
        preview.textColor = .secondaryLabel
        preview.numberOfLines = 5

        let insertAllBtn = UIButton(type: .system)
        insertAllBtn.setTitle("整表插入画布", for: .normal)
        SFDesignTokens.styleActionButton(insertAllBtn)
        insertAllBtn.tintColor = SFDesignTokens.accent
        insertAllBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        insertAllBtn.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            let h = max(180, CGFloat(sheet.rows.count) * 44 + 60)
            self.onInsertFormula?(SFFormulaItem(worldRect: CGRect(x: 0, y: 0, width: 640, height: h), latex: sheet.asAlignedLatex, fontSize: 26))
            if !self.isEmbedded { self.dismiss(animated: true) }
        }, for: .touchUpInside)

        let browseBtn = UIButton(type: .system)
        browseBtn.setTitle("逐条选择", for: .normal)
        SFDesignTokens.styleActionButton(browseBtn)
        browseBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        browseBtn.addAction(UIAction { [weak self] _ in
            self?.presentSheetRows(sheet)
        }, for: .touchUpInside)

        let actions = UIStackView(arrangedSubviews: [UIView(), browseBtn, insertAllBtn])
        actions.spacing = 12

        let v = UIStackView(arrangedSubviews: [header, preview, actions])
        v.axis = .vertical
        v.spacing = 6
        v.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(v)
        NSLayoutConstraint.activate([
            v.topAnchor.constraint(equalTo: card.topAnchor, constant: 10),
            v.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -8),
            v.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
            v.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -12)
        ])
        return card
    }

    private func presentSheetRows(_ sheet: SFFormulaSheetTable) {
        let alert = SFGlassDialog(title: sheet.title, message: "点击条目插入单条公式", preferredStyle: .actionSheet)
        for row in sheet.rows {
            alert.addAction(SFDialogAction(title: row.label, style: .default) { [weak self] _ in
                guard let self = self else { return }
                let clean = SFLatexSanitizer.sanitize(row.latex)
                self.onInsertFormula?(SFFormulaItem(worldRect: CGRect(x: 0, y: 0, width: 460, height: 84), latex: clean))
                if !self.isEmbedded { self.dismiss(animated: true) }
            })
        }
        alert.addAction(SFDialogAction(title: "取消", style: .cancel))
        present(alert, animated: true)
    }

    private func pickFormulaPack() {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.json], asCopy: true)
        picker.delegate = self
        present(picker, animated: true)
    }

    public func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            let imported = try SFFormulaLibraryStore.importPackJSON(data)
            rebuildData()
            reloadList()
            statusLabel.text = "✅ 已导入 \(imported.count) 条自定义公式"
        } catch {
            statusLabel.text = "❌ 导入失败：\(error.localizedDescription)"
        }
    }
}
