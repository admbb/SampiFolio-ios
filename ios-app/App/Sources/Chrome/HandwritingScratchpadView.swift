import UIKit
import PencilKit
import SFModel
import SFUIKitDesign

/// Pure-handwriting classroom Scratchpad (`随堂草稿纸`).
/// Completely isolated from the main notebook WAL, undo stack, exports, sync, and external display.
/// Legacy `.txt` files on disk are intentionally untouched and never truncated or deleted.
final class HandwritingScratchpadViewController: UIViewController, PKCanvasViewDelegate, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
    private let workspaceKey: String
    private let initialPaperStyle: SFPaperStyle
    private let currentCanvasPaperStyleProvider: (() -> SFPaperStyle)?

    private let paperBackdrop = SFPaperPatternView()
    var guideTargets: [UIView] { [canvasView, clearBtn] }
    private let canvasView = PKCanvasView()
    private let paperBtn = SFDesignTokens.button()
    private let paperBtnPreview = SFPaperPatternView()
    private let colorButtonsStack = UIStackView()
    private var colorDotRings: [UIView] = []
    private let thicknessBtn = SFDesignTokens.button()
    private let eraserBtn = SFDesignTokens.button()
    private let undoBtn = SFDesignTokens.button()
    private let redoBtn = SFDesignTokens.button()
    private let insertBtn = SFDesignTokens.button()
    private let ocrBtn = SFDesignTokens.button()
    private let aiBtn = SFDesignTokens.button()
    private let clearBtn = SFDesignTokens.button()

    // In-place glass 11-template picker overlay
    private let pickerDimmer = UIControl()
    private let pickerGlass = SFGlassMaterialView(shape: .rounded(20), fallbackColor: .systemGroupedBackground)
    private var templateCollection: UICollectionView!

    private let inkSwatches: [(name: String, color: UIColor)] = [
        ("主墨色", UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 0xEC / 255.0, green: 0xEE / 255.0, blue: 0xF2 / 255.0, alpha: 1.0)
                : UIColor(red: 0.06, green: 0.09, blue: 0.16, alpha: 1.0)
        }),
        ("教学蓝", UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 0x40 / 255.0, green: 0x9C / 255.0, blue: 1.0, alpha: 1.0)
                : UIColor(red: 0.11, green: 0.31, blue: 0.85, alpha: 1.0)
        }),
        ("批注红", UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 0xFF / 255.0, green: 0x6B / 255.0, blue: 0x6B / 255.0, alpha: 1.0)
                : UIColor(red: 0.86, green: 0.15, blue: 0.15, alpha: 1.0)
        }),
        ("松针绿", UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 0x34 / 255.0, green: 0xD3 / 255.0, blue: 0x99 / 255.0, alpha: 1.0)
                : UIColor(red: 0.02, green: 0.59, blue: 0.41, alpha: 1.0)
        })
    ]
    private var activeColorIndex = 0
    private var activeInkType: PKInkingTool.InkType = .pen
    private var activeStrokeWidth: CGFloat = 3.0
    private var isEraserActive = false
    private(set) var paperStyle: SFPaperStyle = .dot
    private var undoSnapshots: [PKDrawing] = []
    private var redoSnapshots: [PKDrawing] = []
    private var suppressUndoSnapshot = false
    private var saveWork: DispatchWorkItem?

    var onInsertImageToNote: ((UIImage) -> Void)?
    var onSendImageToOCR: ((UIImage) -> Void)?
    var onSendImageToAI: ((UIImage) -> Void)?

    init(
        workspaceKey: String,
        initialPaperStyle: SFPaperStyle = .dot,
        currentCanvasPaperStyleProvider: (() -> SFPaperStyle)? = nil
    ) {
        self.workspaceKey = workspaceKey
        self.initialPaperStyle = initialPaperStyle
        self.currentCanvasPaperStyleProvider = currentCanvasPaperStyleProvider
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    private var storageDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = base.appendingPathComponent("SampiFolioScratchpad", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private var safeKey: String {
        workspaceKey.replacingOccurrences(of: #"[^A-Za-z0-9_-]"#, with: "_", options: .regularExpression)
    }

    private var drawingURL: URL { storageDir.appendingPathComponent("\(safeKey).drawing") }
    private var paperStyleDefaultsKey: String { "sf.scratchpad.paperStyle.\(safeKey)" }

    var hasUnsavedContent: Bool {
        !canvasView.drawing.strokes.isEmpty
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "随堂草稿纸"
        view.backgroundColor = .clear

        // Independent per-workspace template memory; copies current canvas template on first use only.
        if let savedRaw = UserDefaults.standard.object(forKey: paperStyleDefaultsKey) as? Int,
           let saved = SFPaperStyle(rawValue: UInt8(clamping: savedRaw)) {
            paperStyle = saved
        } else {
            paperStyle = initialPaperStyle
            UserDefaults.standard.set(Int(paperStyle.rawValue), forKey: paperStyleDefaultsKey)
        }

        buildToolbarAndCanvas()
        buildTemplatePicker()
        restorePersistedDrawing()
        syncPaperPreview()
        applyActiveTool()
        refreshUndoButtons()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        persistNow()
    }

    // MARK: - UI Construction

    private func buildToolbarAndCanvas() {
        // 1. Persistent paper template button with live mini SFPaperPatternView preview
        paperBtn.widthAnchor.constraint(equalToConstant: 44).isActive = true
        paperBtn.heightAnchor.constraint(equalToConstant: 44).isActive = true
        paperBtn.backgroundColor = SFDesignTokens.surfaceSecondary
        paperBtn.layer.cornerRadius = 10
        paperBtn.layer.cornerCurve = .continuous
        paperBtn.layer.cornerCurve = .continuous
        paperBtn.addAction(UIAction { [weak self] _ in self?.toggleTemplatePicker() }, for: .touchUpInside)

        paperBtnPreview.isUserInteractionEnabled = false
        paperBtnPreview.cellStep = 7
        paperBtnPreview.drawsBackgroundFill = true
        paperBtnPreview.layer.cornerRadius = 6
        paperBtnPreview.layer.cornerCurve = .continuous
        paperBtnPreview.clipsToBounds = true
        paperBtnPreview.layer.borderWidth = 1
        paperBtnPreview.layer.borderColor = UIColor.separator.resolvedColor(with: traitCollection).cgColor
        paperBtnPreview.translatesAutoresizingMaskIntoConstraints = false
        paperBtn.addSubview(paperBtnPreview)
        NSLayoutConstraint.activate([
            paperBtnPreview.centerXAnchor.constraint(equalTo: paperBtn.centerXAnchor),
            paperBtnPreview.centerYAnchor.constraint(equalTo: paperBtn.centerYAnchor),
            paperBtnPreview.widthAnchor.constraint(equalToConstant: 26),
            paperBtnPreview.heightAnchor.constraint(equalToConstant: 26)
        ])

        // 2. Ink swatches + thickness menu + eraser
        colorButtonsStack.spacing = 0
        colorButtonsStack.alignment = .center
        colorDotRings.removeAll()
        for (idx, item) in inkSwatches.enumerated() {
            let b = SFDesignTokens.button()
            b.accessibilityLabel = "草稿颜色，\(item.name)"
            b.widthAnchor.constraint(equalToConstant: 34).isActive = true
            b.heightAnchor.constraint(equalToConstant: 44).isActive = true

            let ring = UIView()
            ring.isUserInteractionEnabled = false
            ring.layer.cornerRadius = 12
            ring.layer.borderWidth = 2
            ring.layer.borderColor = UIColor.clear.cgColor
            ring.translatesAutoresizingMaskIntoConstraints = false
            b.addSubview(ring)

            let dot = UIView()
            dot.isUserInteractionEnabled = false
            dot.backgroundColor = item.color
            dot.layer.cornerRadius = 8.5
            dot.translatesAutoresizingMaskIntoConstraints = false
            b.addSubview(dot)

            NSLayoutConstraint.activate([
                ring.centerXAnchor.constraint(equalTo: b.centerXAnchor),
                ring.centerYAnchor.constraint(equalTo: b.centerYAnchor),
                ring.widthAnchor.constraint(equalToConstant: 24),
                ring.heightAnchor.constraint(equalToConstant: 24),
                dot.centerXAnchor.constraint(equalTo: b.centerXAnchor),
                dot.centerYAnchor.constraint(equalTo: b.centerYAnchor),
                dot.widthAnchor.constraint(equalToConstant: 17),
                dot.heightAnchor.constraint(equalToConstant: 17)
            ])
            colorDotRings.append(ring)
            b.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                self.isEraserActive = false
                self.activeColorIndex = idx
                self.applyActiveTool()
            }, for: .touchUpInside)
            colorButtonsStack.addArrangedSubview(b)
        }

        thicknessBtn.setImage(UIImage(systemName: "slider.horizontal.3"), for: .normal)
        thicknessBtn.tintColor = .label
        thicknessBtn.accessibilityLabel = "笔刷与粗细"
        thicknessBtn.showsMenuAsPrimaryAction = true
        thicknessBtn.widthAnchor.constraint(equalToConstant: 40).isActive = true
        thicknessBtn.heightAnchor.constraint(equalToConstant: 44).isActive = true
        refreshThicknessMenu()

        configureIconBtn(eraserBtn, symbol: "eraser", label: "橡皮擦", width: 40) { [weak self] in
            guard let self else { return }
            self.isEraserActive.toggle()
            self.applyActiveTool()
        }

        // 3. Undo / Redo
        configureIconBtn(undoBtn, symbol: "arrow.uturn.backward", label: "撤销草稿", width: 40) { [weak self] in
            self?.performUndo()
        }
        configureIconBtn(redoBtn, symbol: "arrow.uturn.forward", label: "重做草稿", width: 40) { [weak self] in
            self?.performRedo()
        }

        // 4. Insert / OCR Formula / Ask AI
        configureIconBtn(insertBtn, symbol: "plus.square.on.square", label: "插入正式笔记", tint: SFDesignTokens.brandAccent, width: 40) { [weak self] in
            guard let self, let img = self.renderCleanScratchpadImage() else { return }
            self.onInsertImageToNote?(img)
        }
        configureIconBtn(ocrBtn, symbol: "text.viewfinder", label: "转公式", tint: SFDesignTokens.brandAccent, width: 40) { [weak self] in
            guard let self, let img = self.renderCleanScratchpadImage() else { return }
            self.onSendImageToOCR?(img)
        }
        configureIconBtn(aiBtn, symbol: "sparkles", label: "问 AI", tint: SFDesignTokens.brandAccent, width: 40) { [weak self] in
            guard let self, let img = self.renderCleanScratchpadImage() else { return }
            self.onSendImageToAI?(img)
        }

        // 5. Undoable clear
        configureIconBtn(clearBtn, symbol: "trash", label: "清空草稿", tint: .systemRed, width: 40) { [weak self] in
            self?.performClearUndoable()
        }

        // Exact requested grouping: 纸张 ｜ 笔色、粗细、橡皮 ｜ 撤销、重做 ｜ 插入、转公式、问 AI ｜ 清空
        let bar = UIStackView(arrangedSubviews: [
            paperBtn,
            makeSeparator(),
            colorButtonsStack,
            thicknessBtn,
            eraserBtn,
            makeSeparator(),
            undoBtn,
            redoBtn,
            makeSeparator(),
            insertBtn,
            ocrBtn,
            aiBtn,
            makeSeparator(),
            clearBtn
        ])
        bar.alignment = .center
        bar.spacing = 2
        bar.translatesAutoresizingMaskIntoConstraints = false

        let barScroll = UIScrollView()
        barScroll.showsHorizontalScrollIndicator = true
        barScroll.alwaysBounceHorizontal = false
        barScroll.addSubview(bar)
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: barScroll.contentLayoutGuide.topAnchor),
            bar.bottomAnchor.constraint(equalTo: barScroll.contentLayoutGuide.bottomAnchor),
            bar.leadingAnchor.constraint(equalTo: barScroll.contentLayoutGuide.leadingAnchor, constant: 4),
            bar.trailingAnchor.constraint(equalTo: barScroll.contentLayoutGuide.trailingAnchor, constant: -4),
            bar.heightAnchor.constraint(equalTo: barScroll.frameLayoutGuide.heightAnchor)
        ])

        let barDivider = SFGlassComponents.separator(leading: 0, trailing: 0, displayScale: traitCollection.displayScale)

        paperBackdrop.style = paperStyle
        paperBackdrop.theme = nil
        paperBackdrop.drawsBackgroundFill = true
        paperBackdrop.cellStep = 24
        paperBackdrop.isUserInteractionEnabled = false
        paperBackdrop.translatesAutoresizingMaskIntoConstraints = false

        canvasView.backgroundColor = .clear
        canvasView.isOpaque = false
        canvasView.drawingPolicy = .anyInput
        canvasView.delegate = self
        canvasView.minimumZoomScale = 0.5
        canvasView.maximumZoomScale = 3.0
        canvasView.translatesAutoresizingMaskIntoConstraints = false

        let surface = UIView()
        surface.translatesAutoresizingMaskIntoConstraints = false
        surface.clipsToBounds = true
        surface.layer.cornerRadius = 14
        surface.layer.cornerCurve = .continuous
        surface.addSubview(paperBackdrop)
        surface.addSubview(canvasView)

        let root = UIStackView(arrangedSubviews: [barScroll, barDivider, surface])
        root.axis = .vertical
        root.spacing = 4
        root.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(root)

        NSLayoutConstraint.activate([
            barScroll.heightAnchor.constraint(equalToConstant: 44),
            paperBackdrop.topAnchor.constraint(equalTo: surface.topAnchor),
            paperBackdrop.bottomAnchor.constraint(equalTo: surface.bottomAnchor),
            paperBackdrop.leadingAnchor.constraint(equalTo: surface.leadingAnchor),
            paperBackdrop.trailingAnchor.constraint(equalTo: surface.trailingAnchor),
            canvasView.topAnchor.constraint(equalTo: surface.topAnchor),
            canvasView.bottomAnchor.constraint(equalTo: surface.bottomAnchor),
            canvasView.leadingAnchor.constraint(equalTo: surface.leadingAnchor),
            canvasView.trailingAnchor.constraint(equalTo: surface.trailingAnchor),

            root.topAnchor.constraint(equalTo: view.topAnchor, constant: 4),
            root.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -6),
            root.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 6),
            root.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -6)
        ])
    }

    private func buildTemplatePicker() {
        pickerDimmer.backgroundColor = SFDesignTokens.surfaceSecondary
        pickerDimmer.isHidden = true
        pickerDimmer.translatesAutoresizingMaskIntoConstraints = false
        pickerDimmer.addAction(UIAction { [weak self] _ in self?.setTemplatePickerVisible(false) }, for: .touchUpInside)

        pickerGlass.isHidden = true
        pickerGlass.translatesAutoresizingMaskIntoConstraints = false

        let headerTitle = UILabel()
        headerTitle.text = "草稿纸张模板"
        headerTitle.font = .preferredFont(forTextStyle: .subheadline)
        headerTitle.adjustsFontForContentSizeCategory = true
        headerTitle.textColor = .label

        let copyBtn = SFDesignTokens.button()
        var copyCfg = UIButton.Configuration.tinted()
        copyCfg.title = "采用当前画布模板"
        copyCfg.baseForegroundColor = SFDesignTokens.brandText
        copyCfg.baseBackgroundColor = SFDesignTokens.selectionFill
        copyCfg.cornerStyle = .capsule
        copyCfg.contentInsets = NSDirectionalEdgeInsets(top: 5, leading: 10, bottom: 5, trailing: 10)
        copyBtn.configuration = copyCfg
        copyBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 32).isActive = true
        copyBtn.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            let target = self.currentCanvasPaperStyleProvider?() ?? self.initialPaperStyle
            self.setPaperStyle(target)
            self.setTemplatePickerVisible(false)
        }, for: .touchUpInside)

        let closeBtn = SFDesignTokens.button()
        closeBtn.setImage(UIImage(systemName: "xmark"), for: .normal)
        closeBtn.tintColor = .secondaryLabel
        closeBtn.accessibilityLabel = "关闭模板选择"
        closeBtn.widthAnchor.constraint(equalToConstant: 36).isActive = true
        closeBtn.heightAnchor.constraint(equalToConstant: 36).isActive = true
        closeBtn.addAction(UIAction { [weak self] _ in self?.setTemplatePickerVisible(false) }, for: .touchUpInside)

        let header = UIStackView(arrangedSubviews: [headerTitle, UIView(), copyBtn, closeBtn])
        header.alignment = .center
        header.spacing = 6
        header.translatesAutoresizingMaskIntoConstraints = false

        let layout = UICollectionViewFlowLayout()
        layout.minimumInteritemSpacing = 8
        layout.minimumLineSpacing = 10
        layout.sectionInset = UIEdgeInsets(top: 6, left: 10, bottom: 10, right: 10)

        templateCollection = UICollectionView(frame: .zero, collectionViewLayout: layout)
        templateCollection.backgroundColor = .clear
        templateCollection.dataSource = self
        templateCollection.delegate = self
        templateCollection.register(ScratchpadTemplateCell.self, forCellWithReuseIdentifier: ScratchpadTemplateCell.reuseID)
        templateCollection.translatesAutoresizingMaskIntoConstraints = false

        pickerGlass.contentView.addSubview(header)
        pickerGlass.contentView.addSubview(templateCollection)

        view.addSubview(pickerDimmer)
        view.addSubview(pickerGlass)

        let maxH = pickerGlass.heightAnchor.constraint(equalToConstant: 310)
        maxH.priority = .defaultHigh
        NSLayoutConstraint.activate([
            pickerDimmer.topAnchor.constraint(equalTo: view.topAnchor),
            pickerDimmer.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            pickerDimmer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            pickerDimmer.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            pickerGlass.topAnchor.constraint(equalTo: view.topAnchor, constant: 52),
            pickerGlass.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
            pickerGlass.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            pickerGlass.bottomAnchor.constraint(lessThanOrEqualTo: view.bottomAnchor, constant: -8),
            maxH,

            header.topAnchor.constraint(equalTo: pickerGlass.contentView.topAnchor, constant: 8),
            header.leadingAnchor.constraint(equalTo: pickerGlass.contentView.leadingAnchor, constant: 12),
            header.trailingAnchor.constraint(equalTo: pickerGlass.contentView.trailingAnchor, constant: -6),

            templateCollection.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 4),
            templateCollection.leadingAnchor.constraint(equalTo: pickerGlass.contentView.leadingAnchor),
            templateCollection.trailingAnchor.constraint(equalTo: pickerGlass.contentView.trailingAnchor),
            templateCollection.bottomAnchor.constraint(equalTo: pickerGlass.contentView.bottomAnchor)
        ])
    }

    private func toggleTemplatePicker() {
        setTemplatePickerVisible(pickerGlass.isHidden)
    }

    private func setTemplatePickerVisible(_ visible: Bool) {
        if visible {
            templateCollection.reloadData()
        }
        pickerDimmer.isHidden = !visible
        pickerGlass.isHidden = !visible
    }

    /// Changes ONLY the paper backdrop pattern; preserves stroke coordinates, zoom, undo stack, and tool.
    func setPaperStyle(_ next: SFPaperStyle) {
        guard paperStyle != next else { return }
        paperStyle = next
        UserDefaults.standard.set(Int(next.rawValue), forKey: paperStyleDefaultsKey)
        syncPaperPreview()
        templateCollection?.reloadData()
    }

    private func syncPaperPreview() {
        paperBackdrop.style = paperStyle
        paperBtnPreview.style = paperStyle
        paperBtn.accessibilityLabel = "纸张模板，当前：\(paperStyle.displayName)"
        paperBtnPreview.layer.borderColor = UIColor.separator.resolvedColor(with: traitCollection).cgColor
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        paperBtnPreview.layer.borderColor = UIColor.separator.resolvedColor(with: traitCollection).cgColor
    }

    // MARK: - Tool State

    private func applyActiveTool() {
        let color = inkSwatches[activeColorIndex].color
        for (idx, ring) in colorDotRings.enumerated() {
            let active = !isEraserActive && idx == activeColorIndex
            ring.layer.borderColor = active ? SFDesignTokens.brandAccent.resolvedColor(with: traitCollection).cgColor : UIColor.clear.cgColor
        }
        if isEraserActive {
            canvasView.tool = PKEraserTool(.vector)
            eraserBtn.tintColor = SFDesignTokens.brandAccent
            eraserBtn.backgroundColor = SFDesignTokens.selectionFill
        } else {
            let width = activeInkType == .marker ? max(12, activeStrokeWidth * 3.5) : activeStrokeWidth
            canvasView.tool = PKInkingTool(activeInkType, color: color, width: width)
            eraserBtn.tintColor = .label
            eraserBtn.backgroundColor = .clear
        }
        eraserBtn.layer.cornerRadius = 10
        eraserBtn.layer.cornerCurve = .continuous
        refreshThicknessMenu()
    }

    private func refreshThicknessMenu() {
        let typeMenu = UIMenu(title: "笔刷类型", options: .displayInline, children: [
            UIAction(title: "钢笔", state: !isEraserActive && activeInkType == .pen ? .on : .off) { [weak self] _ in
                self?.isEraserActive = false; self?.activeInkType = .pen; self?.applyActiveTool()
            },
            UIAction(title: "铅笔", state: !isEraserActive && activeInkType == .pencil ? .on : .off) { [weak self] _ in
                self?.isEraserActive = false; self?.activeInkType = .pencil; self?.applyActiveTool()
            },
            UIAction(title: "荧光笔", state: !isEraserActive && activeInkType == .marker ? .on : .off) { [weak self] _ in
                self?.isEraserActive = false; self?.activeInkType = .marker; self?.applyActiveTool()
            }
        ])
        let widths: [(String, CGFloat)] = [("细 (2pt)", 2.0), ("中 (3pt)", 3.0), ("粗 (5pt)", 5.0), ("特粗 (8pt)", 8.0)]
        let widthMenu = UIMenu(title: "笔触粗细", options: .displayInline, children: widths.map { label, w in
            UIAction(title: label, state: abs(activeStrokeWidth - w) < 0.2 ? .on : .off) { [weak self] _ in
                self?.isEraserActive = false; self?.activeStrokeWidth = w; self?.applyActiveTool()
            }
        })
        thicknessBtn.menu = UIMenu(children: [typeMenu, widthMenu])
    }

    // MARK: - UICollectionView (11 Templates)

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        SFPaperStyle.allCases.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: ScratchpadTemplateCell.reuseID, for: indexPath) as! ScratchpadTemplateCell
        let style = SFPaperStyle.allCases[indexPath.item]
        cell.configure(style: style, selected: style == paperStyle)
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        let style = SFPaperStyle.allCases[indexPath.item]
        setPaperStyle(style)
        setTemplatePickerVisible(false)
    }

    func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout, sizeForItemAt indexPath: IndexPath) -> CGSize {
        let available = max(220, collectionView.bounds.width - 20)
        let columns: CGFloat = available >= 420 ? 4 : 3
        let gap: CGFloat = 8 * (columns - 1)
        let w = floor((available - gap) / columns)
        return CGSize(width: w, height: 78)
    }

    // MARK: - Drawing Undo / Redo / Clear

    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        guard !suppressUndoSnapshot else { return }
        if let last = undoSnapshots.last, last.strokes.count == canvasView.drawing.strokes.count {
            scheduleSave()
            return
        }
        undoSnapshots.append(canvasView.drawing)
        if undoSnapshots.count > 64 { undoSnapshots.removeFirst() }
        redoSnapshots.removeAll()
        refreshUndoButtons()
        scheduleSave()
    }

    private func performUndo() {
        guard undoSnapshots.count > 1 else { return }
        suppressUndoSnapshot = true
        let current = undoSnapshots.removeLast()
        redoSnapshots.append(current)
        canvasView.drawing = undoSnapshots.last ?? PKDrawing()
        suppressUndoSnapshot = false
        refreshUndoButtons()
        scheduleSave()
    }

    private func performRedo() {
        guard let next = redoSnapshots.popLast() else { return }
        suppressUndoSnapshot = true
        undoSnapshots.append(next)
        canvasView.drawing = next
        suppressUndoSnapshot = false
        refreshUndoButtons()
        scheduleSave()
    }

    private func performClearUndoable() {
        guard !canvasView.drawing.strokes.isEmpty else { return }
        suppressUndoSnapshot = true
        undoSnapshots.append(PKDrawing())
        redoSnapshots.removeAll()
        canvasView.drawing = PKDrawing()
        suppressUndoSnapshot = false
        refreshUndoButtons()
        scheduleSave()
    }

    private func refreshUndoButtons() {
        undoBtn.isEnabled = undoSnapshots.count > 1
        undoBtn.alpha = undoBtn.isEnabled ? 1 : 0.35
        redoBtn.isEnabled = !redoSnapshots.isEmpty
        redoBtn.alpha = redoBtn.isEnabled ? 1 : 0.35
        let hasInk = !canvasView.drawing.strokes.isEmpty
        clearBtn.isEnabled = hasInk
        clearBtn.alpha = hasInk ? 1 : 0.35
    }

    /// Renders pure ink strokes on solid white — excludes glass chrome, grabber, grid, and template lines.
    func renderCleanScratchpadImage() -> UIImage? {
        let bounds = canvasView.drawing.bounds
        guard !bounds.isEmpty else { return nil }
        let padded = bounds.insetBy(dx: -16, dy: -16)
        return SFDesignTokens.renderSRGBImage(size: padded.size, scale: 2.0, opaque: true) { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: padded.size))
            canvasView.drawing.image(from: padded, scale: 2.0).draw(in: CGRect(origin: .zero, size: padded.size))
        }
    }

    // MARK: - Persistence (Drawing Only — Never Touch Legacy .txt Files)

    private func scheduleSave() {
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.persistNow() }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    func persistNow() {
        let drawingData = canvasView.drawing.dataRepresentation()
        let dURL = drawingURL
        DispatchQueue.global(qos: .utility).async {
            try? drawingData.write(to: dURL, options: .atomic)
        }
    }

    private func restorePersistedDrawing() {
        if let data = try? Data(contentsOf: drawingURL),
           let drawing = try? PKDrawing(data: data) {
            suppressUndoSnapshot = true
            canvasView.drawing = drawing
            undoSnapshots = [drawing]
            suppressUndoSnapshot = false
        } else {
            undoSnapshots = [PKDrawing()]
        }
    }

    // MARK: - Helpers

    private func makeSeparator() -> UIView {
        let v = UIView()
        v.backgroundColor = UIColor.separator.withAlphaComponent(0.6)
        v.translatesAutoresizingMaskIntoConstraints = false
        v.widthAnchor.constraint(equalToConstant: 1).isActive = true
        v.heightAnchor.constraint(equalToConstant: 20).isActive = true
        return v
    }

    private func configureIconBtn(
        _ b: UIButton,
        symbol: String,
        label: String,
        tint: UIColor = .label,
        width: CGFloat = 44,
        action: @escaping () -> Void
    ) {
        b.setImage(UIImage(systemName: symbol), for: .normal)
        b.tintColor = tint
        b.accessibilityLabel = label
        b.widthAnchor.constraint(equalToConstant: width).isActive = true
        b.heightAnchor.constraint(equalToConstant: 44).isActive = true
        b.addAction(UIAction { _ in action() }, for: .touchUpInside)
    }
}

private final class ScratchpadTemplateCell: UICollectionViewCell {
    static let reuseID = "ScratchpadTemplateCell"
    private let preview = SFPaperPatternView()
    private let titleLabel = UILabel()
    private let badge = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        preview.cellStep = 10
        preview.drawsBackgroundFill = true
        preview.layer.cornerRadius = 10
        preview.layer.cornerCurve = .continuous
        preview.clipsToBounds = true
        preview.translatesAutoresizingMaskIntoConstraints = false

        badge.backgroundColor = SFDesignTokens.brandAccent
        badge.layer.cornerRadius = 5
        badge.layer.cornerCurve = .continuous
        badge.translatesAutoresizingMaskIntoConstraints = false
        badge.isHidden = true

        titleLabel.font = .preferredFont(forTextStyle: .caption2)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 1
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        contentView.addSubview(preview)
        contentView.addSubview(badge)
        contentView.addSubview(titleLabel)
        NSLayoutConstraint.activate([
            preview.topAnchor.constraint(equalTo: contentView.topAnchor),
            preview.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            preview.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            preview.heightAnchor.constraint(equalToConstant: 52),

            badge.topAnchor.constraint(equalTo: preview.topAnchor, constant: 6),
            badge.trailingAnchor.constraint(equalTo: preview.trailingAnchor, constant: -6),
            badge.widthAnchor.constraint(equalToConstant: 10),
            badge.heightAnchor.constraint(equalToConstant: 10),

            titleLabel.topAnchor.constraint(equalTo: preview.bottomAnchor, constant: 4),
            titleLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            titleLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            titleLabel.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    func configure(style: SFPaperStyle, selected: Bool) {
        preview.style = style
        preview.theme = nil
        preview.layer.borderWidth = selected ? 2.2 : 0.6
        SFDesignTokens.setBorder(preview, color: (selected ? SFDesignTokens.brandAccent : UIColor.separator), width: preview.layer.borderWidth)
        badge.isHidden = !selected
        titleLabel.text = style.displayName
        titleLabel.textColor = selected ? SFDesignTokens.brandText : .label
        accessibilityLabel = style.displayName
        accessibilityTraits = selected ? [.button, .selected] : .button
        isAccessibilityElement = true
    }
}
