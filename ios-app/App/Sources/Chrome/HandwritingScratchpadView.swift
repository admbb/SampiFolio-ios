import UIKit
import PencilKit
import SFUIKitDesign

/// Independent dual-mode classroom Scratchpad (Brief v1 §05 / B3).
/// Completely isolated from the main notebook WAL, undo stack, exports, sync, and external display.
final class HandwritingScratchpadViewController: UIViewController, PKCanvasViewDelegate, UITextViewDelegate {
    enum PaperKind: Int, CaseIterable {
        case dots = 0
        case blank = 1
        case grid = 2
        var title: String {
            switch self {
            case .dots: return "点阵"
            case .blank: return "空白"
            case .grid: return "网格"
            }
        }
    }

    private let workspaceKey: String
    private let modeSeg = UISegmentedControl(items: ["手写草稿", "文本草稿"])
    private let paperBackdrop = ScratchpadPaperBackdropView()
    private let canvasView = PKCanvasView()
    private let textView = UITextView()
    private let colorButtonsStack = UIStackView()
    private let undoBtn = UIButton(type: .system)
    private let redoBtn = UIButton(type: .system)
    private let clearBtn = UIButton(type: .system)
    private let eraserBtn = UIButton(type: .system)
    private let moreBtn = UIButton(type: .system)

    private var activeColor: UIColor = UIColor(red: 0x0F / 255.0, green: 0x17 / 255.0, blue: 0x2A / 255.0, alpha: 1.0)
    private var activeInkType: PKInkingTool.InkType = .pen
    private var isEraserActive = false
    private var paperKind: PaperKind = .dots
    private var undoSnapshots: [PKDrawing] = []
    private var redoSnapshots: [PKDrawing] = []
    private var suppressUndoSnapshot = false
    private var saveWork: DispatchWorkItem?
    private let textPlaceholder = "临时演算草稿…"

    var onInsertImageToNote: ((UIImage) -> Void)?
    var onSendImageToOCR: ((UIImage) -> Void)?
    var onSendImageToAI: ((UIImage) -> Void)?

    init(workspaceKey: String) {
        self.workspaceKey = workspaceKey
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
    private var textURL: URL { storageDir.appendingPathComponent("\(safeKey).txt") }

    var hasUnsavedContent: Bool {
        !canvasView.drawing.strokes.isEmpty || (textView.textColor != .placeholderText && !textView.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "随堂草稿"
        view.backgroundColor = .clear

        modeSeg.selectedSegmentIndex = 0
        modeSeg.selectedSegmentTintColor = SFDesignTokens.brandAccent
        modeSeg.setTitleTextAttributes([.foregroundColor: UIColor.white], for: .selected)
        modeSeg.addAction(UIAction { [weak self] _ in self?.syncModeVisibility() }, for: .valueChanged)

        // Palette dots (writing ink colors stay independent of UI brand blue).
        let swatches: [(String, UIColor)] = [
            ("墨黑", UIColor(red: 0.06, green: 0.09, blue: 0.16, alpha: 1)),
            ("教学蓝", UIColor(red: 0.11, green: 0.31, blue: 0.85, alpha: 1)),
            ("批注红", UIColor(red: 0.86, green: 0.15, blue: 0.15, alpha: 1)),
            ("松针绿", UIColor(red: 0.02, green: 0.59, blue: 0.41, alpha: 1))
        ]
        colorButtonsStack.spacing = 4
        colorButtonsStack.alignment = .center
        for (name, color) in swatches {
            let b = UIButton(type: .system)
            b.accessibilityLabel = "草稿颜色，\(name)"
            b.widthAnchor.constraint(equalToConstant: 36).isActive = true
            b.heightAnchor.constraint(equalToConstant: 44).isActive = true
            let dot = UIView()
            dot.isUserInteractionEnabled = false
            dot.backgroundColor = color
            dot.layer.cornerRadius = 9
            dot.translatesAutoresizingMaskIntoConstraints = false
            b.addSubview(dot)
            NSLayoutConstraint.activate([
                dot.centerXAnchor.constraint(equalTo: b.centerXAnchor),
                dot.centerYAnchor.constraint(equalTo: b.centerYAnchor),
                dot.widthAnchor.constraint(equalToConstant: 18),
                dot.heightAnchor.constraint(equalToConstant: 18)
            ])
            b.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                self.isEraserActive = false
                self.activeColor = color
                self.applyActiveTool()
            }, for: .touchUpInside)
            colorButtonsStack.addArrangedSubview(b)
        }

        configureIconBtn(eraserBtn, symbol: "eraser", label: "橡皮擦") { [weak self] in
            guard let self else { return }
            self.isEraserActive.toggle()
            self.applyActiveTool()
        }
        configureIconBtn(undoBtn, symbol: "arrow.uturn.backward", label: "撤销草稿") { [weak self] in
            self?.performUndo()
        }
        configureIconBtn(redoBtn, symbol: "arrow.uturn.forward", label: "重做草稿") { [weak self] in
            self?.performRedo()
        }
        configureIconBtn(clearBtn, symbol: "trash", label: "清空草稿") { [weak self] in
            self?.performClearUndoable()
        }
        moreBtn.setImage(UIImage(systemName: "ellipsis.circle"), for: .normal)
        moreBtn.tintColor = SFDesignTokens.brandAccent
        moreBtn.accessibilityLabel = "草稿更多操作"
        moreBtn.showsMenuAsPrimaryAction = true
        moreBtn.widthAnchor.constraint(equalToConstant: 44).isActive = true
        moreBtn.heightAnchor.constraint(equalToConstant: 44).isActive = true
        refreshMoreMenu()

        let barScroll = UIScrollView()
        barScroll.showsHorizontalScrollIndicator = false
        let bar = UIStackView(arrangedSubviews: [colorButtonsStack, eraserBtn, undoBtn, redoBtn, clearBtn, moreBtn])
        bar.alignment = .center
        bar.spacing = 2
        bar.translatesAutoresizingMaskIntoConstraints = false
        barScroll.addSubview(bar)
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: barScroll.contentLayoutGuide.topAnchor),
            bar.bottomAnchor.constraint(equalTo: barScroll.contentLayoutGuide.bottomAnchor),
            bar.leadingAnchor.constraint(equalTo: barScroll.contentLayoutGuide.leadingAnchor, constant: 6),
            bar.trailingAnchor.constraint(equalTo: barScroll.contentLayoutGuide.trailingAnchor, constant: -6),
            bar.heightAnchor.constraint(equalTo: barScroll.frameLayoutGuide.heightAnchor)
        ])

        paperBackdrop.paperKind = paperKind
        paperBackdrop.isUserInteractionEnabled = false
        paperBackdrop.translatesAutoresizingMaskIntoConstraints = false

        canvasView.backgroundColor = .clear
        canvasView.isOpaque = false
        canvasView.drawingPolicy = .anyInput
        canvasView.delegate = self
        canvasView.minimumZoomScale = 0.5
        canvasView.maximumZoomScale = 3.0
        canvasView.translatesAutoresizingMaskIntoConstraints = false
        applyActiveTool()

        textView.font = .preferredFont(forTextStyle: .body)
        textView.adjustsFontForContentSizeCategory = true
        textView.backgroundColor = .clear
        textView.delegate = self
        textView.translatesAutoresizingMaskIntoConstraints = false

        let surface = UIView()
        surface.translatesAutoresizingMaskIntoConstraints = false
        surface.clipsToBounds = true
        surface.addSubview(paperBackdrop)
        surface.addSubview(canvasView)
        surface.addSubview(textView)

        let root = UIStackView(arrangedSubviews: [modeSeg, barScroll, surface])
        root.axis = .vertical
        root.spacing = 6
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
            textView.topAnchor.constraint(equalTo: surface.topAnchor, constant: 6),
            textView.bottomAnchor.constraint(equalTo: surface.bottomAnchor, constant: -6),
            textView.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 8),
            textView.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -8),

            root.topAnchor.constraint(equalTo: view.topAnchor, constant: 8),
            root.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -8),
            root.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
            root.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8)
        ])

        restorePersistedState()
        syncModeVisibility()
        refreshUndoButtons()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        persistNow()
    }

    private func syncModeVisibility() {
        let isHandwriting = modeSeg.selectedSegmentIndex == 0
        canvasView.isHidden = !isHandwriting
        colorButtonsStack.isHidden = !isHandwriting
        eraserBtn.isHidden = !isHandwriting
        undoBtn.isHidden = !isHandwriting
        redoBtn.isHidden = !isHandwriting
        textView.isHidden = isHandwriting
        if isHandwriting { textView.resignFirstResponder() }
    }

    private func applyActiveTool() {
        if isEraserActive {
            canvasView.tool = PKEraserTool(.vector)
            eraserBtn.tintColor = SFDesignTokens.brandAccent
            eraserBtn.backgroundColor = SFDesignTokens.selectionFill
        } else {
            canvasView.tool = PKInkingTool(activeInkType, color: activeColor, width: activeInkType == .marker ? 14 : 3.2)
            eraserBtn.tintColor = .label
            eraserBtn.backgroundColor = .clear
        }
        eraserBtn.layer.cornerRadius = 10
        refreshMoreMenu()
    }

    private func refreshMoreMenu() {
        let penMenu = UIMenu(title: "笔刷类型", options: .displayInline, children: [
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
        let bgMenu = UIMenu(title: "底板样式", children: PaperKind.allCases.map { kind in
            UIAction(title: kind.title, state: paperKind == kind ? .on : .off) { [weak self] _ in
                self?.paperKind = kind
                self?.paperBackdrop.paperKind = kind
                self?.refreshMoreMenu()
            }
        })
        let exportMenu = UIMenu(title: "插入与识别", options: .displayInline, children: [
            UIAction(title: "插入正式笔记", image: UIImage(systemName: "plus.square.on.square")) { [weak self] _ in
                guard let self, let img = self.renderCleanScratchpadImage() else { return }
                self.onInsertImageToNote?(img)
            },
            UIAction(title: "发送当前草稿转公式", image: UIImage(systemName: "text.viewfinder")) { [weak self] _ in
                guard let self, let img = self.renderCleanScratchpadImage() else { return }
                self.onSendImageToOCR?(img)
            },
            UIAction(title: "发送当前草稿问 AI", image: UIImage(systemName: "sparkles")) { [weak self] _ in
                guard let self, let img = self.renderCleanScratchpadImage() else { return }
                self.onSendImageToAI?(img)
            }
        ])
        moreBtn.menu = UIMenu(children: [penMenu, bgMenu, exportMenu])
    }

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
        if modeSeg.selectedSegmentIndex == 0 {
            guard !canvasView.drawing.strokes.isEmpty else { return }
            suppressUndoSnapshot = true
            undoSnapshots.append(PKDrawing())
            redoSnapshots.removeAll()
            canvasView.drawing = PKDrawing()
            suppressUndoSnapshot = false
            refreshUndoButtons()
        } else {
            textView.text = ""
        }
        scheduleSave()
    }

    private func refreshUndoButtons() {
        undoBtn.isEnabled = undoSnapshots.count > 1
        undoBtn.alpha = undoBtn.isEnabled ? 1 : 0.35
        redoBtn.isEnabled = !redoSnapshots.isEmpty
        redoBtn.alpha = redoBtn.isEnabled ? 1 : 0.35
    }

    func textViewDidBeginEditing(_ textView: UITextView) {
        if textView.textColor == .placeholderText {
            textView.text = ""
            textView.textColor = .label
        }
    }

    func textViewDidEndEditing(_ textView: UITextView) {
        if textView.text.isEmpty {
            textView.text = textPlaceholder
            textView.textColor = .placeholderText
        }
        scheduleSave()
    }

    func textViewDidChange(_ textView: UITextView) {
        scheduleSave()
    }

    private func renderCleanScratchpadImage() -> UIImage? {
        if modeSeg.selectedSegmentIndex == 0 {
            let bounds = canvasView.drawing.bounds
            guard !bounds.isEmpty else { return nil }
            let padded = bounds.insetBy(dx: -16, dy: -16)
            return UIGraphicsImageRenderer(size: padded.size).image { ctx in
                UIColor.white.setFill()
                ctx.fill(CGRect(origin: .zero, size: padded.size))
                canvasView.drawing.image(from: padded, scale: 2.0).draw(in: CGRect(origin: .zero, size: padded.size))
            }
        }
        let text = textView.textColor == .placeholderText ? "" : textView.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let attrs: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 22), .foregroundColor: UIColor.black]
        let rect = (text as NSString).boundingRect(with: CGSize(width: 520, height: CGFloat.greatestFiniteMagnitude), options: .usesLineFragmentOrigin, attributes: attrs, context: nil)
        let size = CGSize(width: max(120, rect.width + 32), height: max(60, rect.height + 32))
        return UIGraphicsImageRenderer(size: size).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            (text as NSString).draw(in: CGRect(origin: CGPoint(x: 16, y: 16), size: rect.size), withAttributes: attrs)
        }
    }

    private func scheduleSave() {
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.persistNow() }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    func persistNow() {
        let drawingData = canvasView.drawing.dataRepresentation()
        let dURL = drawingURL
        let text = textView.textColor == .placeholderText ? "" : (textView.text ?? "")
        let tURL = textURL
        DispatchQueue.global(qos: .utility).async {
            try? drawingData.write(to: dURL, options: .atomic)
            try? Data(text.utf8).write(to: tURL, options: .atomic)
        }
    }

    private func restorePersistedState() {
        if let data = try? Data(contentsOf: drawingURL),
           let drawing = try? PKDrawing(data: data) {
            suppressUndoSnapshot = true
            canvasView.drawing = drawing
            undoSnapshots = [drawing]
            suppressUndoSnapshot = false
        } else {
            undoSnapshots = [PKDrawing()]
        }
        if let textData = try? Data(contentsOf: textURL),
           let saved = String(data: textData, encoding: .utf8), !saved.isEmpty {
            textView.text = saved
            textView.textColor = .label
        } else {
            textView.text = textPlaceholder
            textView.textColor = .placeholderText
        }
    }

    private func configureIconBtn(_ b: UIButton, symbol: String, label: String, action: @escaping () -> Void) {
        b.setImage(UIImage(systemName: symbol), for: .normal)
        b.tintColor = .label
        b.accessibilityLabel = label
        b.widthAnchor.constraint(equalToConstant: 44).isActive = true
        b.heightAnchor.constraint(equalToConstant: 44).isActive = true
        b.addAction(UIAction { _ in action() }, for: .touchUpInside)
    }
}

private final class ScratchpadPaperBackdropView: UIView {
    var paperKind: HandwritingScratchpadViewController.PaperKind = .dots {
        didSet { setNeedsDisplay() }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        UIColor.secondarySystemGroupedBackground.withAlphaComponent(0.35).setFill()
        ctx.fill(rect)
        switch paperKind {
        case .blank:
            return
        case .dots:
            ctx.setFillColor(UIColor.separator.withAlphaComponent(0.55).cgColor)
            let step: CGFloat = 20
            var y: CGFloat = 10
            while y < rect.height {
                var x: CGFloat = 10
                while x < rect.width {
                    ctx.fillEllipse(in: CGRect(x: x - 1, y: y - 1, width: 2, height: 2))
                    x += step
                }
                y += step
            }
        case .grid:
            ctx.setStrokeColor(UIColor.separator.withAlphaComponent(0.35).cgColor)
            ctx.setLineWidth(0.75)
            let step: CGFloat = 24
            var x: CGFloat = step
            while x < rect.width {
                ctx.move(to: CGPoint(x: x, y: 0))
                ctx.addLine(to: CGPoint(x: x, y: rect.height))
                x += step
            }
            var y: CGFloat = step
            while y < rect.height {
                ctx.move(to: CGPoint(x: 0, y: y))
                ctx.addLine(to: CGPoint(x: rect.width, y: y))
                y += step
            }
            ctx.strokePath()
        }
    }
}
