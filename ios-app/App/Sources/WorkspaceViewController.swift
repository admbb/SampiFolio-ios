import UIKit
import UniformTypeIdentifiers
import SFModel
import SFMetalRenderer
import SFInkCanvas
import SFStorage
import SFMath
import SFNetwork
import SFUIKitDesign
import SFNotebookFeature
import SFCalculatorFeature
import SFCollabFeature
import SFOCRFeature
import SFAIFeature
import SFMediaWindowFeature
import CSampiFolioCore

/// Pure UIKit main workspace stage (ZERO SwiftUI).
/// Full Android feature parity: 15 tools, offline GeoGebra floating window, LaTeX editor,
/// Rust math workbench + plotter, multi-notebook shelf, .mathnote v2 I/O, WebDAV,
/// Problem Bank, LAN Collab, Vision OCR, SSE AI Tutor, Study Tape, Spotlight, Timer, Scratchpad.
final class WorkspaceViewController: UIViewController, UIDocumentPickerDelegate {
    private var engine: OpaquePointer?
    private var metalContext: MetalContext?
    private var canvasView: CanvasMetalView?
    private let overlayView = CanvasOverlayLayerView()
    private let scratchpad = ScratchpadDrawerView()
    private let timerPill = ClassroomTimerPillView()
    private let spotlight = SpotlightOverlayView()
    private let dock = MovableToolDockView()

    private let walStore = WALNotebookStore()
    private let library = NotebookLibraryStore()
    private var brush = SFBrushState()
    private var paperStyle: SFPaperStyle = .grid
    private var paperTheme: SFPaperTheme = .warmIvory
    private var paperOpacity: UInt8 = 100
    private var canvasMode: SFCanvasMode = .a4Paged
    private var activeNotebookId = "default-ipad-notebook"
    private var bookmarkedPages: Set<Int> = []

    private let zoomLabel = UILabel()
    private let pageLabel = UILabel()
    private var lastZoomPercent = -1
    private var pickingMathnote = false
    private weak var geoFloatingWindow: FloatingWindowContainerView?
    private weak var geoWindowView: GeoGebraWindowView?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 0.90, green: 0.89, blue: 0.86, alpha: 1.0)
        setupEngineAndCanvas()
        setupFloatingChrome()
        seedDemoFormula()
    }

    deinit {
        // C2 & H4 teardown order: stop CADisplayLink and async Metal bake callbacks
        // BEFORE flushing and destroying the Rust engine handle.
        canvasView?.tearDown()
        if let engine = engine {
            _ = sf_wal_flush(engine)
            sf_engine_destroy(engine)
        }
    }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        canvasView?.handleMemoryWarning()
    }

    func flushWAL() {
        if let engine = engine {
            walStore.flush(engine: engine)
        }
    }

    private func setupEngineAndCanvas() {
        var uuid = UIDevice.current.identifierForVendor?.uuid ?? UUID().uuid
        let cfg = withUnsafeBytes(of: &uuid) { raw -> SFEngineConfig in
            var devId: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8) = (0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0)
            withUnsafeMutableBytes(of: &devId) { dst in dst.copyBytes(from: raw.prefix(16)) }
            return SFEngineConfig(
                device_id: devId,
                tile_pool_capacity: 256,
                max_live_vertices: UInt32(UnifiedBufferPool.maxLiveVertices),
                max_compute_cubics: UInt32(UnifiedBufferPool.maxComputeCubics),
                max_compute_styles: UInt32(UnifiedBufferPool.maxComputeStyles)
            )
        }

        let eng = sf_engine_create(cfg)
        self.engine = eng
        if let eng = eng {
            walStore.openNotebook(engine: eng, notebookId: activeNotebookId)
        }

        guard let ctx = MetalContext(),
              let eng = eng,
              let canvas = CanvasMetalView(frame: view.bounds, engine: eng, context: ctx) else {
            let fallback = UILabel()
            fallback.text = "Metal 3 不可用（请在真机 iPad 或支持 Metal 的模拟器运行）"
            fallback.textAlignment = .center
            fallback.numberOfLines = 0
            fallback.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(fallback)
            NSLayoutConstraint.activate([
                fallback.centerXAnchor.constraint(equalTo: view.centerXAnchor),
                fallback.centerYAnchor.constraint(equalTo: view.centerYAnchor)
            ])
            return
        }

        self.metalContext = ctx
        self.canvasView = canvas
        canvas.translatesAutoresizingMaskIntoConstraints = false
        canvas.applyBrush(brush)
        canvas.applyPaper(style: paperStyle, theme: paperTheme, opacity: paperOpacity)
        canvas.applyCanvasMode(canvasMode.rawValue)

        // Zero-thrash zoom label update (only updates when integer percentage changes)
        canvas.onZoomChanged = { [weak self] scale in
            guard let self = self else { return }
            let pct = Int((scale * 100.0).rounded())
            if pct != self.lastZoomPercent {
                self.lastZoomPercent = pct
                self.zoomLabel.text = "\(pct)%"
            }
            self.syncOverlayCards()
        }
        canvas.onPencilDoubleTap = { [weak self] action in
            guard let self = self else { return }
            self.brush.tool = (action == .switchEraser)
                ? (self.brush.tool == .eraser ? .pen : .eraser)
                : (self.brush.tool == .pen ? .highlighter : .pen)
            self.dock.syncBrush(self.brush)
            self.canvasView?.applyBrush(self.brush)
        }
        canvas.onSelectionChanged = { [weak self] rect in
            self?.overlayView.lassoScreenRect = rect
        }
        canvas.onTextTapRequested = { [weak self] worldPt in
            self?.promptTextCard(at: worldPt)
        }

        view.addSubview(canvas)
        overlayView.translatesAutoresizingMaskIntoConstraints = false
        overlayView.onDeleteSelection = { [weak self] in
            guard let self = self, let eng = self.engine else { return }
            _ = sf_engine_delete_selection(eng)
            self.overlayView.lassoScreenRect = nil
            self.canvasView?.wakeDisplayLink()
        }
        overlayView.onMoveSelection = { [weak self] dx, dy in
            guard let self = self, let eng = self.engine else { return }
            _ = sf_engine_translate_selection(eng, Float(dx), Float(dy))
            self.overlayView.lassoScreenRect = self.canvasView?.querySelectionScreenRect()
            self.canvasView?.wakeDisplayLink()
        }
        overlayView.onClearSelection = { [weak self] in
            guard let self = self, let eng = self.engine else { return }
            sf_engine_clear_selection(eng)
            self.overlayView.lassoScreenRect = nil
        }
        view.addSubview(overlayView)

        NSLayoutConstraint.activate([
            canvas.topAnchor.constraint(equalTo: view.topAnchor),
            canvas.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            canvas.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            canvas.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            overlayView.topAnchor.constraint(equalTo: view.topAnchor),
            overlayView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            overlayView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            overlayView.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
    }

    private func seedDemoFormula() {
        canvasView?.compositor.formulas = [
            SFFormulaItem(
                worldRect: CGRect(x: 90, y: 72, width: 420, height: 68),
                latex: "∫ f(x) dx = F(x) + C",
                fontSize: 34,
                tintARGB: 0xFF0F172A
            )
        ]
    }

    private func syncOverlayCards() {
        guard let canvas = canvasView else { return }
        overlayView.rebuild(worldToScreen: { [weak canvas] pt in
            canvas?.physics.worldToScreen(pt) ?? pt
        }, scale: canvas.physics.scale)
    }

    private func setupFloatingChrome() {
        let topPill = SFFloatingPillView(axis: .horizontal)
        let titleLabel = UILabel()
        titleLabel.text = "SampiFolio"
        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        zoomLabel.text = "100%"
        zoomLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        zoomLabel.textColor = .secondaryLabel
        pageLabel.text = "P1/1"
        pageLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        pageLabel.textColor = .secondaryLabel
        let hzBadge = UILabel()
        hzBadge.text = "120Hz"
        hzBadge.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        hzBadge.textColor = SFDesignTokens.accentBlue
        [titleLabel, zoomLabel, pageLabel, hzBadge].forEach { topPill.contentStack.addArrangedSubview($0) }
        view.addSubview(topPill)

        dock.onSelectTool = { [weak self] tool in
            self?.brush.tool = tool
            if tool != .lasso {
                if let eng = self?.engine { sf_engine_clear_selection(eng) }
                self?.overlayView.lassoScreenRect = nil
            }
        }
        dock.onBrushChanged = { [weak self] b in
            self?.brush = b
            self?.canvasView?.applyBrush(b)
        }
        dock.onAction = { [weak self] action in
            self?.handleDockAction(action)
        }
        view.addSubview(dock)

        scratchpad.translatesAutoresizingMaskIntoConstraints = false
        scratchpad.isHidden = true
        view.addSubview(scratchpad)

        timerPill.translatesAutoresizingMaskIntoConstraints = false
        timerPill.isHidden = true
        view.addSubview(timerPill)

        spotlight.translatesAutoresizingMaskIntoConstraints = false
        spotlight.isHidden = true
        view.addSubview(spotlight)

        NSLayoutConstraint.activate([
            topPill.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            topPill.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            timerPill.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            timerPill.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
            dock.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -14),
            dock.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            dock.leadingAnchor.constraint(greaterThanOrEqualTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 12),
            dock.trailingAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -12),
            scratchpad.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
            scratchpad.bottomAnchor.constraint(equalTo: dock.topAnchor, constant: -12),
            scratchpad.widthAnchor.constraint(equalToConstant: 290),
            scratchpad.heightAnchor.constraint(equalToConstant: 220),
            spotlight.topAnchor.constraint(equalTo: view.topAnchor),
            spotlight.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            spotlight.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            spotlight.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
    }

    private func handleDockAction(_ action: MovableToolDockView.DockAction) {
        switch action {
        case .undo:
            if let eng = engine, sf_engine_undo(eng) { canvasView?.wakeDisplayLink() }
        case .redo:
            if let eng = engine, sf_engine_redo(eng) { canvasView?.wakeDisplayLink() }
        case .notebook:
            presentNotebookShelf()
        case .pages:
            presentPageManager()
        case .formula:
            let vc = FormulaEditorViewController()
            vc.onInsertFormula = { [weak self] item in
                self?.canvasView?.compositor.formulas.append(item)
                self?.canvasView?.wakeDisplayLink()
            }
            presentSheet(vc)
        case .calculator:
            let vc = CalculatorPanelViewController()
            vc.onInsertFormula = { [weak self] item in
                self?.canvasView?.compositor.formulas.append(item)
                self?.canvasView?.wakeDisplayLink()
            }
            vc.onInsertGraphCard = { [weak self] card in
                self?.overlayView.graphCards.append(card)
                self?.syncOverlayCards()
            }
            vc.onSendToGeoGebra = { [weak self] cmds in
                self?.openOfflineGeoGebraWindow(initialCommands: cmds)
            }
            presentSheet(vc)
        case .geogebra:
            openOfflineGeoGebraWindow(initialCommands: nil)
        case .ocr:
            guard let img = canvasView?.captureSnapshotImage() else { return }
            let vc = OCRResultViewController(sourceImage: img)
            vc.onInsertFormula = { [weak self] item in
                self?.canvasView?.compositor.formulas.append(item)
                self?.canvasView?.wakeDisplayLink()
            }
            vc.onInsertText = { [weak self] card in
                self?.overlayView.textCards.append(card)
                self?.syncOverlayCards()
            }
            vc.onSendToGeoGebra = { [weak self] latex in
                self?.openOfflineGeoGebraWindow(initialCommands: latex)
            }
            presentSheet(vc)
        case .ai:
            let vc = AITutorViewController()
            vc.attachedSnapshot = canvasView?.captureSnapshotImage()
            vc.onInsertAnswerCard = { [weak self] card in
                self?.overlayView.textCards.append(card)
                self?.syncOverlayCards()
            }
            presentSheet(vc)
        case .collab:
            presentSheet(CollabRoomViewController())
        case .quickWheel:
            showQuickMenu()
        }
    }

    private func showQuickMenu() {
        let sheet = UIAlertController(title: "课堂辅助工具", message: nil, preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: "随堂草稿纸", style: .default) { [weak self] _ in
            self?.scratchpad.isHidden.toggle()
        })
        sheet.addAction(UIAlertAction(title: "课堂计时器", style: .default) { [weak self] _ in
            self?.timerPill.isHidden.toggle()
        })
        sheet.addAction(UIAlertAction(title: "聚光灯演示", style: .default) { [weak self] _ in
            self?.spotlight.isHidden.toggle()
        })
        sheet.addAction(UIAlertAction(title: "放置记忆遮挡胶带", style: .default) { [weak self] _ in
            self?.overlayView.tapeMasks.append(SFTapeMask(worldRect: CGRect(x: 160, y: 260, width: 220, height: 56)))
            self?.syncOverlayCards()
        })
        sheet.addAction(UIAlertAction(title: "切换仅 Pencil 书写", style: .default) { [weak self] _ in
            self?.canvasView?.pencilOnlyMode.toggle()
        })
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
        if let pop = sheet.popoverPresentationController {
            pop.sourceView = dock
            pop.sourceRect = dock.bounds
        }
        present(sheet, animated: true)
    }

    private func openOfflineGeoGebraWindow(initialCommands: String?) {
        if let existing = geoFloatingWindow, existing.superview != nil {
            view.bringSubviewToFront(existing)
            if let cmds = initialCommands { geoWindowView?.evalCommands(cmds) }
            return
        }
        let w = min(680, view.bounds.width - 48)
        let h = min(520, view.bounds.height - 140)
        let win = FloatingWindowContainerView(title: "GeoGebra（100% 离线）", frame: CGRect(x: 40, y: 90, width: w, height: h))
        let gv = GeoGebraWindowView(frame: .zero)
        gv.translatesAutoresizingMaskIntoConstraints = false
        gv.onSnapshotExported = { [weak self] img in
            let card = SFImageCard(worldRect: CGRect(x: 140, y: 220, width: 380, height: 280), fileName: "ggb-snapshot.png", caption: "GeoGebra")
            self?.overlayView.imageCards.append((card, img))
            self?.syncOverlayCards()
        }
        win.contentContainer.addSubview(gv)
        NSLayoutConstraint.activate([
            gv.topAnchor.constraint(equalTo: win.contentContainer.topAnchor),
            gv.bottomAnchor.constraint(equalTo: win.contentContainer.bottomAnchor),
            gv.leadingAnchor.constraint(equalTo: win.contentContainer.leadingAnchor),
            gv.trailingAnchor.constraint(equalTo: win.contentContainer.trailingAnchor)
        ])
        view.addSubview(win)
        self.geoFloatingWindow = win
        self.geoWindowView = gv
        if let cmds = initialCommands, !cmds.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                gv.evalCommands(cmds)
            }
        }
    }

    private func presentNotebookShelf() {
        let vc = NotebookShelfViewController()
        vc.activeNotebookId = activeNotebookId
        vc.currentStyle = paperStyle
        vc.currentTheme = paperTheme
        vc.currentOpacity = paperOpacity
        vc.currentMode = canvasMode
        vc.onSelectPaper = { [weak self] style, theme, opacity in
            guard let self = self else { return }
            self.paperStyle = style
            self.paperTheme = theme
            self.paperOpacity = opacity
            self.canvasView?.applyPaper(style: style, theme: theme, opacity: opacity)
        }
        vc.onSelectMode = { [weak self] mode in
            self?.canvasMode = mode
            self?.canvasView?.applyCanvasMode(mode.rawValue)
        }
        vc.onSelectNotebook = { [weak self] meta in
            self?.switchNotebook(to: meta)
        }
        vc.onImportPDF = { [weak self] in
            self?.pickingMathnote = false
            self?.openFilePicker(types: [.pdf])
        }
        vc.onImportMathnote = { [weak self] in
            self?.pickingMathnote = true
            self?.openFilePicker(types: [.json])
        }
        vc.onExportMathnote = { [weak self] in
            self?.exportMathnoteShare()
        }
        vc.onOpenProblemBank = { [weak self] in
            let pb = ProblemBankViewController()
            pb.currentPageIndex = Int(self?.canvasView?.currentPageIndex ?? 0)
            pb.onJumpToPage = { [weak self] idx in self?.switchPage(to: idx) }
            self?.presentSheet(pb)
        }
        vc.onOpenWebDav = { [weak self] in
            let wv = WebDavSettingsViewController()
            wv.onBackupRequested = { [weak self] client, user, pass in
                guard let self = self,
                      let url = self.walStore.walURL(for: self.activeNotebookId) else {
                    return "未找到当前 `.sfwal` 文件"
                }
                self.flushWAL()
                do {
                    try await client.uploadFile(localURL: url, remotePath: "notebooks/\(self.activeNotebookId)/wal/ipad.sfwal", username: user, password: pass)
                    return "✅ 已上传备份 \(self.activeNotebookId).sfwal"
                } catch {
                    return "❌ 上传失败：\(error.localizedDescription)"
                }
            }
            self?.presentSheet(wv)
        }
        presentSheet(vc)
    }

    private func presentPageManager() {
        guard let eng = engine else { return }
        let count = Int(sf_engine_page_count(eng))
        let vc = PageManagerSheetViewController()
        vc.pageCount = max(1, count)
        vc.currentPageIndex = Int(canvasView?.currentPageIndex ?? 0)
        vc.bookmarkedPages = bookmarkedPages
        vc.onSelectPage = { [weak self] idx in self?.switchPage(to: idx) }
        vc.onAddPage = { [weak self] in
            guard let self = self, let eng = self.engine else { return }
            let id = "page-\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(4).lowercased())"
            let idx = id.withCString { sf_engine_add_page(eng, $0, self.paperStyle.rawValue, self.paperOpacity) }
            if idx >= 0 { self.switchPage(to: Int(idx)) }
        }
        vc.onDuplicatePage = { [weak self] _ in
            guard let self = self, let eng = self.engine else { return }
            let id = "page-dup-\(Int(Date().timeIntervalSince1970))"
            let idx = id.withCString { sf_engine_add_page(eng, $0, self.paperStyle.rawValue, self.paperOpacity) }
            if idx >= 0 { self.switchPage(to: Int(idx)) }
        }
        vc.onDeletePage = { [weak self] idx in
            guard let self = self, let eng = self.engine else { return }
            if sf_engine_delete_page(eng, UInt32(idx)) {
                self.switchPage(to: max(0, idx - 1))
            }
        }
        vc.onToggleBookmark = { [weak self] idx in
            guard let self = self else { return }
            if self.bookmarkedPages.contains(idx) { self.bookmarkedPages.remove(idx) }
            else { self.bookmarkedPages.insert(idx) }
        }
        presentSheet(vc)
    }

    private func switchPage(to idx: Int) {
        guard let eng = engine else { return }
        let count = max(1, Int(sf_engine_page_count(eng)))
        let safe = max(0, min(count - 1, idx))
        canvasView?.currentPageIndex = UInt32(safe)
        pageLabel.text = "P\(safe + 1)/\(count)"
        canvasView?.wakeDisplayLink()
    }

    private func switchNotebook(to meta: SFNotebookMeta) {
        guard let eng = engine else { return }
        walStore.flush(engine: eng)
        activeNotebookId = meta.id
        paperStyle = meta.paperStyle
        paperTheme = meta.paperTheme
        canvasMode = meta.canvasMode
        walStore.openNotebook(engine: eng, notebookId: meta.id)
        canvasView?.applyPaper(style: paperStyle, theme: paperTheme, opacity: paperOpacity)
        canvasView?.applyCanvasMode(canvasMode.rawValue)
        switchPage(to: 0)
    }

    private func promptTextCard(at worldPt: CGPoint) {
        let alert = UIAlertController(title: "插入文本卡片", message: nil, preferredStyle: .alert)
        alert.addTextField { $0.placeholder = "输入笔记要点或批注" }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "插入", style: .default) { [weak self] _ in
            let txt = alert.textFields?.first?.text ?? ""
            guard !txt.isEmpty else { return }
            self?.overlayView.textCards.append(SFTextCard(worldRect: CGRect(x: worldPt.x, y: worldPt.y, width: 320, height: 84), text: txt))
            self?.syncOverlayCards()
        })
        present(alert, animated: true)
    }

    private func presentSheet(_ vc: UIViewController) {
        let nav = UINavigationController(rootViewController: vc)
        vc.navigationItem.rightBarButtonItem = UIBarButtonItem(
            systemItem: .close,
            primaryAction: UIAction { [weak nav] _ in nav?.dismiss(animated: true) }
        )
        nav.modalPresentationStyle = .pageSheet
        present(nav, animated: true)
    }

    private func openFilePicker(types: [UTType]) {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        picker.delegate = self
        present(picker, animated: true)
    }

    private func exportMathnoteShare() {
        guard let eng = engine, let json = walStore.exportMathnoteV2(engine: eng) else { return }
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("\(activeNotebookId).mathnote")
        try? json.write(to: out, atomically: true, encoding: .utf8)
        let share = UIActivityViewController(activityItems: [out], applicationActivities: nil)
        share.popoverPresentationController?.sourceView = dock
        present(share, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first, let canvas = canvasView else { return }
        if pickingMathnote {
            if let eng = engine, let json = try? String(contentsOf: url, encoding: .utf8) {
                if walStore.importMathnoteV2(engine: eng, json: json) {
                    switchPage(to: 0)
                }
            }
            pickingMathnote = false
            return
        }
        let pages = canvas.compositor.pdfRasterizer.loadPDF(url: url)
        if pages > 0 {
            canvas.compositor.hasPDF = true
            canvas.wakeDisplayLink()
        }
    }
}
