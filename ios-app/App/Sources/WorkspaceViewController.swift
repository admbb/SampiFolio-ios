import UIKit
import WebKit
import ImageIO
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
enum PresentationOutputMode: Int {
    case live = 0
    case frozen = 1
    case black = 2
}

final class WorkspaceViewController: UIViewController, UIDocumentPickerDelegate, UIColorPickerViewControllerDelegate {
    private static let workspaces = NSHashTable<WorkspaceViewController>.weakObjects()
    private static func isOpen(_ id: String) -> Bool {
        workspaces.allObjects.contains {
            ($0.engine != nil && $0.activeNotebookId == id)
                || ($0.compareEngine != nil && $0.compareNotebookId == id)
        }
    }
    static weak var presentationSource: WorkspaceViewController?
    var presentationCanvas: CanvasMetalView? { canvasView }
    var presentationCards: [OverlayCard] { pageOverlay.cards }
    private(set) var presentationRevision = UUID()
    private(set) var presentationMode: PresentationOutputMode = .live

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        Self.presentationSource = self
    }

    private var engine: OpaquePointer?
    private var metalContext: MetalContext?
    private var canvasView: CanvasMetalView?
    private let overlayView = CanvasOverlayLayerView()
    private var canvasTrailingConstraint: NSLayoutConstraint?
    private var overlayTrailingConstraint: NSLayoutConstraint?

    // Single-window dual-engine Split Compare state
    private let compareContainer = UIView()
    private let compareDivider = CompareDividerView()
    private let compareHeader = CompareHeaderBar()
    private let compareOverlayView = CanvasOverlayLayerView()
    private var compareEngine: OpaquePointer?
    private var compareCanvasView: CanvasMetalView?
    private var compareNotebookId: String?
    private var comparePageOverlay = PageOverlay()
    private var compareOverlayRevision = UUID()
    private var compareFraction: CGFloat = 0.5
    private var compareLeadingConstraint: NSLayoutConstraint?
    private var dividerLeadingConstraint: NSLayoutConstraint?
    private var isExportingAllPDF = false
    private let scratchpad = ScratchpadDrawerView()
    private let timerPill = ClassroomTimerPillView()
    private let spotlight = SpotlightOverlayView()
    private let topLeftPill = WorkspaceTopLeftPill()
    private let topRightPill = WorkspaceTopRightPill()
    private let pagePill = WorkspacePagePill()
    private let focusExitPill = SFFloatingPillView(axis: .horizontal)
    private let brushWheel = BrushQuickWheelView()
    private let quickWheel = QuickActionWheelView()
    private let sidePanel = SideDockedPanelHostView()
    private let bookshelfDrawer = BookshelfDrawerView()
    private let dock = MovableToolDockView()

    private let walStore = WALNotebookStore()
    private let library = NotebookLibraryStore()
    private var brush = SFBrushState()
    private var paperStyle: SFPaperStyle = .grid
    private var paperTheme: SFPaperTheme = .warmIvory
    private var paperOpacity: UInt8 = 100
    private var canvasMode: SFCanvasMode = .a4Paged
    private var activeNotebookId = "default-ipad-notebook"
    private var pageOverlay = PageOverlay()
    private var overlayRevision = UUID()
    private var overlayReadable = true
    private var deferredRemote: Data?
    private var density: Float {
        UserDefaults.standard.object(forKey: "sf.paper.density.\(activeNotebookId)") as? Float ?? 1
    }
    private let collaboration = CollabRoomViewController()
    private lazy var roomSync = RoomSync(collaboration)
    private let deviceID = UIDevice.current.identifierForVendor ?? UUID()

    private var lastZoomPercent = -1
    private var focusMode = false
    private var currentPageCount = 1
    private enum Pick { case mathnote, pdf, refPDF, video, image, ggb }
    private var picking: Pick = .pdf
    private weak var geoFloatingWindow: FloatingWindowContainerView?
    private weak var geoWindowView: GeoGebraWindowView?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 0.90, green: 0.89, blue: 0.86, alpha: 1.0)
        let books = library.loadNotebooks()
        let last = UserDefaults.standard.string(forKey: "sf.lastNotebook")
        let available = books.filter { !Self.isOpen($0.id) }
        activeNotebookId = (available.first { $0.id == last } ?? available.first
            ?? library.createNotebook(title: "新窗口笔记")).id
        Self.workspaces.add(self)
        setupEngineAndCanvas()
        setupFloatingChrome()
        switchPage(to: 0)
    }

    deinit {
        // C2 & H4 teardown order: stop CADisplayLink and async Metal bake callbacks
        // BEFORE flushing and destroying the Rust engine handles.
        compareCanvasView?.tearDown()
        if let compareEngine = compareEngine {
            _ = sf_wal_flush(compareEngine)
            sf_engine_destroy(compareEngine)
        }
        canvasView?.tearDown()
        if let engine = engine {
            _ = sf_wal_flush(engine)
            sf_engine_destroy(engine)
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let safe = view.safeAreaLayoutGuide.layoutFrame
        let isCompact = safe.width < 600
        topRightPill.updateCompact(isCompact: isCompact)

        // Reserve corner space so the draggable dock never collides with top pills, BrushWheel, or PagePill.
        let showBrush = !brushWheel.isHidden && !focusMode
        let topLeftReserve: CGFloat = !focusMode ? max(160, topLeftPill.bounds.width + 12) : 0
        let topRightReserve: CGFloat = !focusMode ? max(180, topRightPill.bounds.width + 12) : 0
        let bottomLeftReserve: CGFloat = showBrush ? (brushWheel.isExpanded ? 210 : 68) : 0
        let bottomRightReserve: CGFloat = !focusMode ? max(168, pagePill.bounds.width + 16) : 0
        let topClearance: CGFloat = dock.edge == .top ? 54 : 60
        dock.fit(
            in: safe,
            avoidTopLeft: topLeftReserve,
            avoidTopRight: topRightReserve,
            avoidBottomLeft: bottomLeftReserve,
            avoidBottomRight: bottomRightReserve,
            topOffset: topClearance
        )

        for case let window as FloatingWindowContainerView in view.subviews { window.fitInsideParent() }
        layoutSplitPanes()
        syncOverlayCards()
    }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        canvasView?.handleMemoryWarning()
        compareCanvasView?.handleMemoryWarning()
        FormulaRecognitionService.shared.releaseMemory()
    }

    func flushWAL() {
        if let engine = engine {
            walStore.flush(engine: engine)
        }
        if let compareEngine = compareEngine {
            walStore.flush(engine: compareEngine)
        }
    }

    private func engineConfiguration() -> SFEngineConfig {
        var uuid = deviceID.uuid
        return withUnsafeBytes(of: &uuid) { raw -> SFEngineConfig in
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

    }

    private func setupEngineAndCanvas() {
        let eng = sf_engine_create(engineConfiguration())
        self.engine = eng
        if let eng = eng {
            guard walStore.openNotebook(engine: eng, notebookId: activeNotebookId) else {
                sf_engine_destroy(eng)
                engine = nil
                DispatchQueue.main.async { [weak self] in self?.report("无法打开笔记") }
                return
            }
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

        // Zero-thrash zoom label update (only updates when integer percentage changes)
        canvas.onCameraChanged = { [weak self] in self?.syncOverlayCards() }
        canvas.onZoomChanged = { [weak self] scale in
            guard let self = self else { return }
            let pct = Int((scale * 100.0).rounded())
            if pct != self.lastZoomPercent {
                self.lastZoomPercent = pct
                self.pagePill.updateZoomPercent(pct)
            }
        }
        canvas.pencilBridge.onSqueeze = { [weak self] in
            guard let self, self.presentedViewController == nil else { return }
            self.showQuickMenu()
        }
        canvas.onPencilDoubleTap = { [weak self] action in
            guard let self = self else { return }
            self.brush.tool = (action == .switchEraser)
                ? (self.brush.tool == .eraser ? .pen : .eraser)
                : (self.brush.tool == .pen ? .highlighter : .pen)
            self.overlayView.editingCards = self.brush.tool == .pointer
            self.dock.syncBrush(self.brush)
            self.brushWheel.syncBrush(self.brush)
            self.canvasView?.applyBrush(self.brush)
            self.compareCanvasView?.applyBrush(self.brush)
            self.view.setNeedsLayout()
        }
        canvas.onSelectionChanged = { [weak self] rect in
            self?.overlayView.lassoScreenRect = rect
            self?.syncUndoRedoState()
        }
        canvas.onStrokeCommitted = { [weak self] in
            self?.syncUndoRedoState()
        }
        canvas.onUndoRedoTriggered = { [weak self] _ in
            self?.syncUndoRedoState()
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
            self.syncUndoRedoState()
            self.canvasView?.wakeDisplayLink()
        }
        overlayView.onMoveSelection = { [weak self] dx, dy in
            guard let self = self, let eng = self.engine else { return }
            _ = sf_engine_translate_selection(eng, Float(dx), Float(dy))
            self.overlayView.lassoScreenRect = self.canvasView?.querySelectionScreenRect()
            self.syncUndoRedoState()
            self.canvasView?.wakeDisplayLink()
        }
        overlayView.onScaleSelection = { [weak self] factor in
            guard let self = self, let eng = self.engine else { return }
            if sf_engine_scale_selection(eng, Float(factor)) > 0 {
                self.overlayView.lassoScreenRect = self.canvasView?.querySelectionScreenRect()
                self.syncUndoRedoState()
                self.canvasView?.wakeDisplayLink()
            }
        }
        overlayView.onDuplicateSelection = { [weak self] in
            guard let self = self, let eng = self.engine else { return }
            if sf_engine_duplicate_selection(eng, 28, 28) > 0 {
                self.overlayView.lassoScreenRect = self.canvasView?.querySelectionScreenRect()
                self.syncUndoRedoState()
                self.canvasView?.wakeDisplayLink()
                self.showToast("已复制选中笔迹")
            }
        }
        overlayView.onClearSelection = { [weak self] in
            guard let self = self, let eng = self.engine else { return }
            sf_engine_clear_selection(eng)
            self.overlayView.lassoScreenRect = nil
        }
        overlayView.onOcrTextSelection = { [weak self] in
            self?.presentOCR(mode: .text, preferSelection: true)
        }
        overlayView.onOcrFormulaSelection = { [weak self] in
            self?.presentOCR(mode: .formula, preferSelection: true)
        }
        overlayView.onAskAISelection = { [weak self] in
            self?.presentAITutor(attachCanvas: true, preferSelection: true)
        }
        overlayView.onMaskSelection = { [weak self] in
            self?.maskSelectedInkWithTape()
        }
        overlayView.onChange = { [weak self] i, card in
            guard let self, self.pageOverlay.cards.indices.contains(i) else { return }
            var next = self.pageOverlay
            next.cards[i] = card
            self.store(next)
        }
        overlayView.onEdit = { [weak self] in self?.editCard($0) }
        overlayView.onDuplicate = { [weak self] in self?.duplicateCard($0) }
        overlayView.onScale = { [weak self] i, factor in self?.scaleCard(i, factor: factor) }
        overlayView.onDelete = { [weak self] i in
            guard let self, self.pageOverlay.cards.indices.contains(i) else { return }
            var next = self.pageOverlay
            next.cards.remove(at: i)
            self.store(next)
        }
        view.addSubview(overlayView)

        let cTrail = canvas.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        let oTrail = overlayView.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        canvasTrailingConstraint = cTrail
        overlayTrailingConstraint = oTrail
        NSLayoutConstraint.activate([
            canvas.topAnchor.constraint(equalTo: view.topAnchor),
            canvas.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            canvas.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            cTrail,
            overlayView.topAnchor.constraint(equalTo: view.topAnchor),
            overlayView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            overlayView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            oTrail
        ])

        // Split Compare right-side pane (hidden until toggled)
        compareContainer.translatesAutoresizingMaskIntoConstraints = false
        compareContainer.clipsToBounds = true
        compareContainer.isHidden = true
        view.addSubview(compareContainer)

        compareOverlayView.translatesAutoresizingMaskIntoConstraints = false
        compareOverlayView.isUserInteractionEnabled = false
        compareContainer.addSubview(compareOverlayView)

        compareDivider.translatesAutoresizingMaskIntoConstraints = false
        compareDivider.isHidden = true
        compareDivider.onDragDelta = { [weak self] dx in
            guard let self = self, self.view.bounds.width > 1 else { return }
            self.compareFraction = max(0.28, min(0.72, self.compareFraction + dx / self.view.bounds.width))
            self.layoutSplitPanes()
            self.view.layoutIfNeeded()
        }
        view.addSubview(compareDivider)

        compareHeader.isHidden = true
        compareHeader.onPrevPage = { [weak self] in
            guard let self = self, let c = self.compareCanvasView else { return }
            self.switchComparePage(to: Int(c.currentPageIndex) - 1)
        }
        compareHeader.onNextPage = { [weak self] in
            guard let self = self, let c = self.compareCanvasView else { return }
            self.switchComparePage(to: Int(c.currentPageIndex) + 1)
        }
        compareHeader.onCopyCardsToMain = { [weak self] in
            self?.copyCompareCardsToPrimary()
        }
        compareHeader.onClose = { [weak self] in
            self?.closeSplitCompare()
        }
        view.addSubview(compareHeader)

        let cLead = compareContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor)
        let dLead = compareDivider.leadingAnchor.constraint(equalTo: view.leadingAnchor)
        compareLeadingConstraint = cLead
        dividerLeadingConstraint = dLead
        NSLayoutConstraint.activate([
            cLead,
            compareContainer.topAnchor.constraint(equalTo: view.topAnchor),
            compareContainer.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            compareContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            compareOverlayView.topAnchor.constraint(equalTo: compareContainer.topAnchor),
            compareOverlayView.bottomAnchor.constraint(equalTo: compareContainer.bottomAnchor),
            compareOverlayView.leadingAnchor.constraint(equalTo: compareContainer.leadingAnchor),
            compareOverlayView.trailingAnchor.constraint(equalTo: compareContainer.trailingAnchor),

            dLead,
            compareDivider.topAnchor.constraint(equalTo: view.topAnchor),
            compareDivider.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            compareDivider.widthAnchor.constraint(equalToConstant: 14),

            compareHeader.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 60),
            compareHeader.centerXAnchor.constraint(equalTo: compareContainer.centerXAnchor)
        ])
    }

    private func syncOverlayCards() {
        guard let canvas = canvasView else { return }
        overlayView.position(worldToScreen: canvas.physics.worldToScreen, scale: canvas.physics.scale)
        if overlayView.lassoScreenRect != nil { overlayView.lassoScreenRect = canvas.querySelectionScreenRect() }
    }

    private func showOverlay(_ page: PageOverlay) {
        presentationRevision = UUID()
        pageOverlay = page
        canvasView?.compositor.formulas = page.cards.compactMap {
            if case .formula(let item) = $0 { return item }
            return nil
        }
        overlayView.display(page.cards)
        topRightPill.updateBookmark(page.bookmarked)
        syncOverlayCards()
        canvasView?.wakeDisplayLink()
    }

    private func report(_ message: String) {
        let alert = UIAlertController(title: "SampiFolio", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "好", style: .default))
        (presentedViewController ?? self).present(alert, animated: true)
    }

    private func readOverlay(at index: UInt32, completion: @escaping (PageOverlay) -> Void) {
        guard let engine else { return }
        let result = sf_engine_page_overlay(engine, index)
        defer { sf_string_free(result.ptr) }
        guard result.ok, let ptr = result.ptr else { return }
        let raw = String(cString: ptr)
        let revision = overlayRevision
        DispatchQueue.global(qos: .userInitiated).async {
            let page = raw == "{}" ? PageOverlay() : try? JSONDecoder().decode(PageOverlay.self, from: Data(raw.utf8))
            DispatchQueue.main.async { [weak self] in
                guard let self, revision == self.overlayRevision else { return }
                guard let page, page.valid else {
                    self.report("此页卡片格式不受支持，已保留原数据。")
                    return
                }
                completion(page)
            }
        }
    }

    private func store(_ page: PageOverlay, at otherPage: UInt32? = nil) {
        guard let canvas = canvasView, overlayReadable else { return }
        let index = otherPage ?? canvas.currentPageIndex
        let revision = overlayRevision
        // Keep structural changes out of this short encode/commit interval.
        view.isUserInteractionEnabled = false
        DispatchQueue.global(qos: .userInitiated).async {
            let encoded = page.valid ? try? JSONEncoder().encode(page) : nil
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.view.isUserInteractionEnabled = true
                defer {
                    if let remote = self.deferredRemote {
                        self.deferredRemote = nil
                        _ = self.merge(remote)
                    }
                }
                guard revision == self.overlayRevision, let engine = self.engine else { return }
                guard let encoded, encoded.count <= 1_048_576,
                      String(decoding: encoded, as: UTF8.self).withCString({ sf_engine_set_page_overlay(engine, index, $0) }) else {
                    self.showOverlay(self.pageOverlay)
                    self.report("无法保存卡片。每页卡片总大小上限为 1 MiB，请缩小图片或减少内容。")
                    return
                }
                if index == self.canvasView?.currentPageIndex { self.showOverlay(page) }
            }
        }
    }

    private func insert(_ item: OverlayCard, at point: CGPoint? = nil) {
        guard let canvas = canvasView else { return }
        var card = item
        let center = canvas.physics.screenToWorld(CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY))
        let delta = CGFloat(pageOverlay.cards.count % 11) * 22 / canvas.physics.scale
        var rect = card.rect
        rect.origin = point ?? CGPoint(x: center.x - rect.width / 2 + delta, y: center.y - rect.height / 2 + delta)
        while pageOverlay.cards.contains(where: { $0.rect.origin == rect.origin }) {
            rect.origin.y += 24
        }
        card.rect = rect
        var next = pageOverlay
        next.cards.append(card)
        store(next)
    }

    private func editCard(_ index: Int) {
        guard pageOverlay.cards.indices.contains(index) else { return }
        let revision = overlayRevision
        let card = pageOverlay.cards[index]
        let alert = UIAlertController(title: "编辑卡片", message: "拖动可移动，双指捏合可缩放。多条函数用英文分号分隔。", preferredStyle: .alert)
        alert.addTextField { $0.text = card.content }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "删除", style: .destructive) { [weak self] _ in
            guard let self, self.overlayRevision == revision else { return }
            var page = self.pageOverlay
            page.cards.remove(at: index)
            self.store(page)
        })
        alert.addAction(UIAlertAction(title: "保存", style: .default) { [weak self, weak alert] _ in
            guard let self, self.overlayRevision == revision, let value = alert?.textFields?.first?.text else { return }
            var page = self.pageOverlay
            page.cards[index].content = value
            self.store(page)
        })
        present(alert, animated: true)
    }

    private func setupFloatingChrome() {
        // Top-left pill: [Bookshelf | Title (rename) | A4/无限▾]
        topLeftPill.onOpenBookshelf = { [weak self] in
            guard let self = self else { return }
            self.bookshelfDrawer.activeNotebookId = self.activeNotebookId
            self.bookshelfDrawer.isOpenInWorkspace = Self.isOpen
            self.bookshelfDrawer.presentDrawer()
        }
        topLeftPill.onRenameNotebook = { [weak self] in
            guard let self = self,
                  let meta = self.library.loadNotebooks().first(where: { $0.id == self.activeNotebookId }) else { return }
            self.promptRenameNotebook(meta)
        }
        topLeftPill.onSelectMode = { [weak self] mode in
            guard let self = self else { return }
            self.canvasMode = mode
            self.canvasView?.applyCanvasMode(mode.rawValue)
            self.syncTopChrome()
        }
        topLeftPill.onOpenNotebookSettings = { [weak self] in
            self?.presentNotebookShelf()
        }
        view.addSubview(topLeftPill)

        // Top-right pill: [Expand reference/compare/collab/cast/classroom | GeoGebra | AI | Bookmark | More]
        topRightPill.onOpenReference = { [weak self] in self?.presentReferenceShelf() }
        topRightPill.onToggleCompare = { [weak self] in self?.toggleSplitCompare() }
        topRightPill.onOpenCollab = { [weak self] in self?.presentCollaboration() }
        topRightPill.onSelectPresentationMode = { [weak self] raw in
            guard let self = self, let mode = PresentationOutputMode(rawValue: raw) else { return }
            self.presentationMode = mode
            self.topRightPill.updatePresentationMode(raw)
            let msg: String
            switch mode {
            case .live: msg = "外接投影：已恢复实时同步"
            case .frozen: msg = "外接投影：已冻结当前画面"
            case .black: msg = "外接投影：已黑屏遮盖"
            }
            self.showToast(msg)
        }
        topRightPill.onToggleTimer = { [weak self] in
            guard let self = self else { return }
            self.timerPill.isHidden.toggle()
            if self.timerPill.isHidden { self.timerPill.pause() }
            self.syncTopChrome()
        }
        topRightPill.onToggleSpotlight = { [weak self] in
            guard let self = self else { return }
            self.spotlight.isHidden.toggle()
            self.syncTopChrome()
        }
        topRightPill.onToggleScratchpad = { [weak self] in
            guard let self = self else { return }
            self.scratchpad.isHidden.toggle()
            self.syncTopChrome()
        }
        topRightPill.onOpenAI = { [weak self] in self?.presentAITutor(attachCanvas: true) }
        topRightPill.onToggleGeoGebra = { [weak self] in self?.openOfflineGeoGebraWindow(initialCommands: nil) }
        topRightPill.onToggleBookmark = { [weak self] in self?.toggleCurrentPageBookmark() }
        topRightPill.onOpenMore = { [weak self] in self?.presentMoreHub() }
        view.addSubview(topRightPill)

        // Focus mode exit pill (visible only in focus mode)
        let exitBtn = UIButton(type: .system)
        exitBtn.setImage(UIImage(systemName: "arrow.down.right.and.arrow.up.left"), for: .normal)
        exitBtn.setTitle(" 退出专注", for: .normal)
        exitBtn.titleLabel?.font = .systemFont(ofSize: 13, weight: .semibold)
        exitBtn.tintColor = .label
        exitBtn.contentEdgeInsets = UIEdgeInsets(top: 4, left: 6, bottom: 4, right: 6)
        exitBtn.addAction(UIAction { [weak self] _ in self?.toggleFocusMode() }, for: .touchUpInside)
        focusExitPill.contentStack.addArrangedSubview(exitBtn)
        focusExitPill.isHidden = true
        view.addSubview(focusExitPill)

        // Bottom-right page & zoom pill: [< 1/N > | 100%]
        pagePill.onPrevPage = { [weak self] in
            guard let self = self, let canvas = self.canvasView else { return }
            self.switchPage(to: Int(canvas.currentPageIndex) - 1)
        }
        pagePill.onNextPage = { [weak self] in
            guard let self = self, let canvas = self.canvasView else { return }
            self.switchPage(to: Int(canvas.currentPageIndex) + 1)
        }
        pagePill.onOpenPageManager = { [weak self] in self?.presentPageManager() }
        pagePill.onResetZoom = { [weak self] in
            guard let self = self, let canvas = self.canvasView else { return }
            canvas.physics.resetZoom(viewportSize: canvas.bounds.size)
            self.lastZoomPercent = -1
            self.pagePill.updateZoomPercent(Int((canvas.physics.scale * 100).rounded()))
            self.syncOverlayCards()
            canvas.wakeDisplayLink()
        }
        view.addSubview(pagePill)

        // Bottom-left true quarter-disc Brush Wheel
        brushWheel.syncBrush(brush)
        brushWheel.onBrushChanged = { [weak self] b in
            guard let self = self else { return }
            self.brush = b
            self.dock.syncBrush(b)
            self.canvasView?.applyBrush(b)
            self.compareCanvasView?.applyBrush(b)
        }
        brushWheel.onExpansionChanged = { [weak self] _ in
            self?.view.setNeedsLayout()
        }
        brushWheel.onOpenColorPicker = { [weak self] in
            guard let self = self else { return }
            let picker = UIColorPickerViewController()
            picker.delegate = self
            picker.supportsAlpha = false
            let rgb = SFColorUtil.rgbaTuple(argb: self.brush.colorARGB)
            picker.selectedColor = UIColor(red: CGFloat(rgb.0), green: CGFloat(rgb.1), blue: CGFloat(rgb.2), alpha: 1)
            self.present(picker, animated: true)
        }
        brushWheel.onOpenPaperSettings = { [weak self] in
            self?.presentNotebookShelf()
        }
        view.addSubview(brushWheel)

        // Right-edge quick action wheel (9 Android shortcuts + pin toggle)
        quickWheel.onAction = { [weak self] action in
            self?.handleQuickWheelAction(action)
        }
        view.addSubview(quickWheel)

        // Wide-screen non-modal right-edge side panel (Insert / More hubs)
        sidePanel.onVisibilityChanged = { [weak self] _ in
            self?.syncTopChrome()
        }
        view.addSubview(sidePanel)

        // Draggable slimmed-down tool dock matching Android CanvasToolDock
        dock.onSelectTool = { [weak self] tool in
            self?.brush.tool = tool
            if tool != .lasso {
                if let eng = self?.engine { sf_engine_clear_selection(eng) }
                self?.overlayView.lassoScreenRect = nil
            }
        }
        dock.onBrushChanged = { [weak self] b in
            guard let self = self else { return }
            self.overlayView.editingCards = b.tool == .pointer
            self.brush = b
            self.brushWheel.syncBrush(b)
            self.canvasView?.applyBrush(b)
            self.view.setNeedsLayout()
        }
        dock.onAction = { [weak self] action in
            self?.handleDockAction(action)
        }
        view.addSubview(dock)

        // Classroom overlays
        scratchpad.translatesAutoresizingMaskIntoConstraints = false
        scratchpad.isHidden = true
        scratchpad.onClose = { [weak self] in self?.syncTopChrome() }
        view.addSubview(scratchpad)

        timerPill.translatesAutoresizingMaskIntoConstraints = false
        timerPill.isHidden = true
        timerPill.onFinish = { [weak self] in self?.report("倒计时结束") }
        view.addSubview(timerPill)

        spotlight.translatesAutoresizingMaskIntoConstraints = false
        spotlight.isHidden = true
        view.addSubview(spotlight)

        // Left-sliding bookshelf drawer (sits above floating bars)
        bookshelfDrawer.activeNotebookId = activeNotebookId
        bookshelfDrawer.isOpenInWorkspace = Self.isOpen
        bookshelfDrawer.onSelectNotebook = { [weak self] meta in self?.switchNotebook(to: meta) }
        bookshelfDrawer.onCreateNotebook = { [weak self] title, subject in
            guard let self = self else { return }
            let meta = self.library.createNotebook(title: title, subject: subject, style: self.paperStyle, theme: self.paperTheme)
            self.switchNotebook(to: meta)
        }
        bookshelfDrawer.onRenameNotebook = { [weak self] meta in self?.promptRenameNotebook(meta) }
        bookshelfDrawer.onDeleteNotebook = { [weak self] meta in self?.library.deleteNotebook(id: meta.id) }
        bookshelfDrawer.onImportMathnote = { [weak self] in
            self?.picking = .mathnote
            self?.openFilePicker(types: [UTType(importedAs: "org.sampifolio.mathnote", conformingTo: .json), .json])
        }
        bookshelfDrawer.onOpenProblemBank = { [weak self] in self?.presentProblemBank() }
        bookshelfDrawer.onOpenWebDav = { [weak self] in self?.presentWebDav() }
        bookshelfDrawer.onOpenPaperSettings = { [weak self] in self?.presentNotebookShelf() }
        bookshelfDrawer.onRequestAlert = { [weak self] alert in self?.present(alert, animated: true) }
        view.addSubview(bookshelfDrawer)

        NSLayoutConstraint.activate([
            topLeftPill.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 10),
            topLeftPill.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 12),

            topRightPill.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 10),
            topRightPill.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -12),
            topRightPill.leadingAnchor.constraint(greaterThanOrEqualTo: topLeftPill.trailingAnchor, constant: 10),

            focusExitPill.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 10),
            focusExitPill.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -12),

            pagePill.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -12),
            pagePill.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -10),

            brushWheel.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            brushWheel.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            quickWheel.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            quickWheel.centerYAnchor.constraint(equalTo: view.centerYAnchor),

            sidePanel.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -12),
            sidePanel.topAnchor.constraint(equalTo: topRightPill.bottomAnchor, constant: 10),
            sidePanel.bottomAnchor.constraint(equalTo: pagePill.topAnchor, constant: -10),
            sidePanel.widthAnchor.constraint(equalToConstant: 360),

            timerPill.topAnchor.constraint(equalTo: topRightPill.bottomAnchor, constant: 10),
            timerPill.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),

            scratchpad.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
            scratchpad.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -72),
            scratchpad.widthAnchor.constraint(equalToConstant: 290),
            scratchpad.heightAnchor.constraint(equalToConstant: 220),

            spotlight.topAnchor.constraint(equalTo: view.topAnchor),
            spotlight.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            spotlight.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            spotlight.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            bookshelfDrawer.topAnchor.constraint(equalTo: view.topAnchor),
            bookshelfDrawer.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            bookshelfDrawer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bookshelfDrawer.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
        syncTopChrome()
    }

    private func syncTopChrome() {
        let title = library.loadNotebooks().first(where: { $0.id == activeNotebookId })?.title ?? "数学讲义"
        topLeftPill.update(title: title, mode: canvasMode)
        topRightPill.updateBookmark(pageOverlay.bookmarked)
        let geoVisible = (geoFloatingWindow?.superview != nil && geoFloatingWindow?.isHidden == false)
        topRightPill.updateGeoGebraActive(geoVisible)
        topRightPill.updateCompareActive(compareEngine != nil)
        quickWheel.isHidden = focusMode || geoVisible || sidePanel.isShowing
        topRightPill.updateClassroomStates(
            timerVisible: !timerPill.isHidden,
            spotlightVisible: !spotlight.isHidden,
            scratchpadVisible: !scratchpad.isHidden
        )
    }

    private func captureCanvas() -> UIImage? {
        guard let canvas = canvasView, let image = canvas.captureSnapshotImage() else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = image.scale
        return UIGraphicsImageRenderer(bounds: canvas.bounds, format: format).image { context in
            image.draw(in: canvas.bounds)
            overlayView.layer.render(in: context.cgContext)
        }
    }

    private func captureSelectionOrCanvas(preferSelection: Bool) -> UIImage? {
        guard let full = captureCanvas() else { return nil }
        guard preferSelection, let rect = overlayView.lassoScreenRect, let cg = full.cgImage else {
            return full
        }
        let scale = full.scale
        let padded = rect.insetBy(dx: -16, dy: -16)
        let imgBounds = CGRect(x: 0, y: 0, width: cg.width, height: cg.height)
        let pxRect = CGRect(
            x: padded.minX * scale,
            y: padded.minY * scale,
            width: padded.width * scale,
            height: padded.height * scale
        ).integral.intersection(imgBounds)
        guard pxRect.width >= 8, pxRect.height >= 8, let cropped = cg.cropping(to: pxRect) else {
            return full
        }
        return UIImage(cgImage: cropped, scale: scale, orientation: .up)
    }

    private func pasteFromClipboard() {
        if let img = UIPasteboard.general.image {
            let revision = overlayRevision
            DispatchQueue.global(qos: .userInitiated).async {
                let maxSide = max(img.size.width, img.size.height)
                let scaleFactor = maxSide > 1200 ? 1200 / maxSide : 1.0
                let targetSize = CGSize(width: max(1, img.size.width * scaleFactor), height: max(1, img.size.height * scaleFactor))
                let resized = UIGraphicsImageRenderer(size: targetSize).image { _ in
                    img.draw(in: CGRect(origin: .zero, size: targetSize))
                }
                guard let data = resized.jpegData(compressionQuality: 0.78) else { return }
                let dispScale = 400 / max(1, max(targetSize.width, targetSize.height))
                let rect = CGRect(x: 0, y: 0, width: max(80, targetSize.width * dispScale), height: max(60, targetSize.height * dispScale))
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.overlayRevision == revision else { return }
                    self.insert(.image(SFImageCard(worldRect: rect, fileName: "clipboard.jpg", caption: "剪贴板图片"), data))
                    self.showToast("已粘贴图片")
                }
            }
            return
        }
        let raw = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !raw.isEmpty else {
            showToast("剪贴板为空")
            return
        }
        let looksLikeLatex = raw.contains("\\") || raw.contains("∫") || raw.contains("∑") || raw.contains("√") || raw.contains("^")
        if looksLikeLatex {
            insert(.formula(SFFormulaItem(worldRect: CGRect(x: 0, y: 0, width: 420, height: 80), latex: raw)))
            showToast("已粘贴为 LaTeX 公式")
        } else {
            insert(.text(SFTextCard(worldRect: CGRect(x: 0, y: 0, width: 360, height: 100), text: raw)))
            showToast("已粘贴为文本卡片")
        }
    }

    private func handleDockAction(_ action: MovableToolDockView.DockAction) {
        switch action {
        case .undo:
            if let eng = engine, sf_engine_undo(eng) {
                canvasView?.wakeDisplayLink()
            } else {
                showToast("没有可撤销的操作")
            }
            syncUndoRedoState()
        case .redo:
            if let eng = engine, sf_engine_redo(eng) {
                canvasView?.wakeDisplayLink()
            } else {
                showToast("没有可重做的操作")
            }
            syncUndoRedoState()
        case .paperSettings:
            presentNotebookShelf()
        case .insert:
            presentInsertHub()
        }
    }

    private func handleQuickWheelAction(_ action: QuickActionWheelView.Action) {
        switch action {
        case .image:
            picking = .image
            openFilePicker(types: [.image])
        case .formula:
            presentFormulaEditor()
        case .graph, .calculator:
            presentCalculator()
        case .geogebra:
            openOfflineGeoGebraWindow(initialCommands: nil)
        case .video:
            presentVideoLauncher()
        case .ocrFormula:
            presentOCR(mode: .formula)
        case .ocrText:
            presentOCR(mode: .text)
        case .ai:
            presentAITutor(attachCanvas: true)
        }
    }

    private func presentInsertHub() {
        let vc = InsertHubViewController()
        let useSideDock = view.safeAreaLayoutGuide.layoutFrame.width >= 900
        vc.isEmbedded = useSideDock
        vc.onSelect = { [weak self] item in
            guard let self = self else { return }
            if useSideDock { self.sidePanel.hideIfUnpinned() }
            switch item {
            case .tape:
                self.insert(.tape(SFTapeMask(worldRect: CGRect(x: 0, y: 0, width: 220, height: 56))))
            case .paste:
                self.pasteFromClipboard()
            case .image:
                self.picking = .image
                self.openFilePicker(types: [.image])
            case .text:
                self.brush.tool = .text
                self.overlayView.editingCards = false
                self.dock.syncBrush(self.brush)
                self.brushWheel.syncBrush(self.brush)
                self.canvasView?.applyBrush(self.brush)
                self.view.setNeedsLayout()
                self.showToast("轻点画布插入文本卡片")
            case .excalidraw:
                self.presentExcalidrawLibrary()
            case .formula:
                self.presentFormulaEditor()
            case .calculator:
                self.presentCalculator()
            case .geogebra:
                self.openOfflineGeoGebraWindow(initialCommands: nil)
            case .ggbFile:
                self.picking = .ggb
                self.openFilePicker(types: [UTType(filenameExtension: "ggb") ?? .data, .data])
            case .pdf:
                self.picking = .pdf
                self.openFilePicker(types: [.pdf])
            case .refPDF:
                self.picking = .refPDF
                self.openFilePicker(types: [.pdf])
            case .video:
                self.presentVideoLauncher()
            case .slidev:
                self.presentSlidevLauncher()
            case .ocrFormula:
                self.presentOCR(mode: .formula)
            case .ocrText:
                self.presentOCR(mode: .text)
            }
        }
        if useSideDock {
            sidePanel.show(vc, title: "插入到画布", in: self)
        } else {
            presentSheet(vc)
        }
    }

    private func presentMoreHub() {
        let vc = MoreHubViewController()
        let useSideDock = view.safeAreaLayoutGuide.layoutFrame.width >= 900
        vc.isEmbedded = useSideDock
        vc.pencilOnlyMode = canvasView?.pencilOnlyMode ?? false
        vc.tapeCount = pageOverlay.cards.reduce(0) { count, card in
            if case .tape = card { return count + 1 }
            return count
        }
        vc.onAction = { [weak self] action in
            guard let self = self else { return }
            if useSideDock {
                if case .togglePencilOnly = action {} else { self.sidePanel.hideIfUnpinned() }
            }
            switch action {
            case .exportPDF:
                self.exportCurrentPagePDF()
            case .exportAllPDF:
                self.exportAllPagesPDF()
            case .exportPNG:
                self.exportCurrentPagePNG()
            case .toggleCompare:
                self.toggleSplitCompare()
            case .toggleFocusMode:
                self.toggleFocusMode()
            case .exportMathnote:
                self.exportMathnoteShare()
            case .importMathnote:
                self.picking = .mathnote
                self.openFilePicker(types: [UTType(importedAs: "org.sampifolio.mathnote", conformingTo: .json), .json])
            case .openCollab:
                self.presentCollaboration()
            case .openWebDav:
                self.presentWebDav()
            case .openProblemBank:
                self.presentProblemBank()
            case .openPaperSettings:
                self.presentNotebookShelf()
            case .renameNotebook:
                if let meta = self.library.loadNotebooks().first(where: { $0.id == self.activeNotebookId }) {
                    self.promptRenameNotebook(meta)
                }
            case .openScratchpad:
                self.scratchpad.isHidden.toggle()
                self.syncTopChrome()
            case .openTimer:
                self.timerPill.isHidden.toggle()
                if self.timerPill.isHidden { self.timerPill.pause() }
                self.syncTopChrome()
            case .openSpotlight:
                self.spotlight.isHidden.toggle()
                self.syncTopChrome()
            case .tapeHideAll:
                self.applyTapeBulkAction(revealed: false)
            case .tapeRevealAll:
                self.applyTapeBulkAction(revealed: true)
            case .tapeClearAll:
                self.applyTapeBulkAction(revealed: nil)
            case .togglePencilOnly(let enabled):
                self.canvasView?.pencilOnlyMode = enabled
                self.showToast(enabled ? "已开启仅 Apple Pencil 书写" : "已允许手指书写")
            }
        }
        if useSideDock {
            sidePanel.show(vc, title: "导出、同步与偏好", in: self)
        } else {
            presentSheet(vc)
        }
    }

    private func presentFormulaEditor() {
        let vc = FormulaEditorViewController()
        let useSideDock = view.safeAreaLayoutGuide.layoutFrame.width >= 900
        vc.isEmbedded = useSideDock
        vc.onInsertFormula = { [weak self] item in
            guard let self = self else { return }
            self.insert(.formula(item))
            if useSideDock { self.sidePanel.hideIfUnpinned() }
            self.showToast("已插入公式")
        }
        vc.onSendToGeoGebra = { [weak self] cmds in
            guard let self = self else { return }
            if useSideDock { self.sidePanel.hideIfUnpinned() }
            self.openOfflineGeoGebraWindow(initialCommands: cmds)
        }
        if useSideDock {
            sidePanel.show(vc, title: "公式编辑器（LaTeX）", in: self)
        } else {
            presentSheet(vc)
        }
    }

    private func presentCalculator(initialExpression: String? = nil) {
        let vc = CalculatorPanelViewController()
        let useSideDock = view.safeAreaLayoutGuide.layoutFrame.width >= 900
        vc.isEmbedded = useSideDock
        vc.initialExpression = initialExpression
        vc.onInsertFormula = { [weak self] item in
            guard let self = self else { return }
            self.insert(.formula(item))
            if useSideDock { self.sidePanel.hideIfUnpinned() }
            self.showToast("已插入公式")
        }
        vc.onInsertGraphCard = { [weak self] card in
            guard let self = self else { return }
            self.insert(.graph(card))
            if useSideDock { self.sidePanel.hideIfUnpinned() }
            self.showToast("已插入图像卡")
        }
        vc.onSendToGeoGebra = { [weak self] cmds in
            guard let self = self else { return }
            if useSideDock { self.sidePanel.hideIfUnpinned() }
            self.openOfflineGeoGebraWindow(initialCommands: cmds)
        }
        if useSideDock {
            sidePanel.show(vc, title: "Rust 数学工作台", in: self)
        } else {
            presentSheet(vc)
        }
    }

    private func presentOCR(mode: SFOCRMode = .formula, preferSelection: Bool = false) {
        guard let img = captureSelectionOrCanvas(preferSelection: preferSelection) else { return }
        let vc = OCRResultViewController(sourceImage: img, mode: mode)
        vc.onInsertFormula = { [weak self] item in
            self?.insert(.formula(item))
        }
        vc.onInsertText = { [weak self] card in
            self?.insert(.text(card))
        }
        vc.onSendToGeoGebra = { [weak self] latex in
            self?.openOfflineGeoGebraWindow(initialCommands: latex)
        }
        vc.onSendToCalculator = { [weak self] expr in
            self?.presentCalculator(initialExpression: expr)
        }
        presentSheet(vc)
    }

    private func presentAITutor(attachCanvas: Bool, preferSelection: Bool = false) {
        let vc = AITutorViewController()
        let useSideDock = view.safeAreaLayoutGuide.layoutFrame.width >= 900
        vc.isEmbedded = useSideDock
        if attachCanvas {
            vc.attachedSnapshot = captureSelectionOrCanvas(preferSelection: preferSelection)
        }
        vc.onInsertAnswerCard = { [weak self] card in
            guard let self = self else { return }
            self.insert(.text(card))
            if useSideDock { self.sidePanel.hideIfUnpinned() }
            self.showToast("已插入解答卡片")
        }
        if useSideDock {
            sidePanel.show(vc, title: "AI 数学助教", in: self)
        } else {
            presentSheet(vc)
        }
    }

    private func presentReferenceShelf() {
        guard let eng = engine else { return }
        let count = max(1, Int(sf_engine_page_count(eng)))
        let vc = ReferenceShelfViewController()
        vc.pageCount = count
        vc.currentPageIndex = Int(canvasView?.currentPageIndex ?? 0)
        vc.hasPDF = canvasView?.compositor.hasPDF == true
        vc.bookmarkedPages = Set((0..<count).filter { sf_engine_page_bookmarked(eng, UInt32($0)) })
        vc.currentCards = pageOverlay.cards
        if let rasterizer = canvasView?.compositor.pdfRasterizer, vc.hasPDF {
            vc.thumbnailProvider = { pageIndex, done in
                rasterizer.renderThumbnail(pageIndex: pageIndex, maxDimension: 140) { cg in
                    done(cg.map { UIImage(cgImage: $0) })
                }
            }
        }
        vc.onJumpToPage = { [weak self] idx in
            self?.switchPage(to: idx)
        }
        vc.onDuplicateCard = { [weak self] idx in
            self?.duplicateCard(idx)
        }
        vc.onImportPDF = { [weak self] in
            self?.picking = .pdf
            self?.openFilePicker(types: [.pdf])
        }
        vc.onImportImage = { [weak self] in
            self?.picking = .image
            self?.openFilePicker(types: [.image])
        }
        vc.onImportGgb = { [weak self] in
            self?.picking = .ggb
            self?.openFilePicker(types: [UTType(filenameExtension: "ggb") ?? .data, .data])
        }
        if view.safeAreaLayoutGuide.layoutFrame.width >= 900 {
            vc.isEmbedded = true
            sidePanel.show(vc, title: "资料预览", in: self)
        } else {
            vc.isEmbedded = false
            presentSheet(vc)
        }
    }

    private func presentProblemBank() {
        let pb = ProblemBankViewController()
        pb.notebookId = activeNotebookId
        pb.currentPageIndex = Int(canvasView?.currentPageIndex ?? 0)
        pb.onJumpToPage = { [weak self] idx in self?.switchPage(to: idx) }
        presentSheet(pb)
    }

    private func presentWebDav() {
        let wv = WebDavSettingsViewController()
        wv.onBackupRequested = { [weak self] client, user, pass in
            guard let self = self,
                  let url = self.walStore.walURL(for: self.activeNotebookId) else {
                return "未找到当前 `.sfwal` 文件"
            }
            guard let engine = self.engine, sf_wal_flush(engine) else { return "笔记保存失败，已停止上传" }
            do {
                try await client.uploadFile(localURL: url, remotePath: "notebooks/\(self.activeNotebookId)/wal/\(self.deviceID.uuidString).sfwal", username: user, password: pass)
                return "✅ 已上传设备 \(self.deviceID.uuidString) 的备份"
            } catch {
                return "❌ 上传失败：\(error.localizedDescription)"
            }
        }
        wv.onMergeRequested = { [weak self] client, user, pass, device in
            guard let self else { return "笔记已关闭" }
            let book = self.activeNotebookId
            do {
                let data = try await client.downloadFile(remotePath: "notebooks/\(book)/wal/\(device).sfwal", username: user, password: pass)
                guard book == self.activeNotebookId else { return "当前笔记已改变" }
                let count = self.merge(data)
                return count > 0 ? "已合并 \(count) 条记录" : "没有可合并的更新，请确认备份有效且属于当前笔记。"
            } catch { return "下载失败：\(error.localizedDescription)" }
        }
        presentSheet(wv)
    }

    private func toggleFocusMode() {
        dock.dismissOptionsBubble()
        sidePanel.hide()
        focusMode.toggle()
        topLeftPill.isHidden = focusMode
        topRightPill.isHidden = focusMode
        pagePill.isHidden = focusMode
        dock.isHidden = focusMode
        let geoVisible = (geoFloatingWindow?.superview != nil && geoFloatingWindow?.isHidden == false)
        quickWheel.isHidden = focusMode || geoVisible || sidePanel.isShowing
        focusExitPill.isHidden = !focusMode
        if focusMode {
            brushWheel.isHidden = true
        } else {
            brushWheel.syncBrush(brush)
        }
        view.setNeedsLayout()
    }

    private func syncUndoRedoState() {
        guard let eng = engine else {
            dock.setUndoRedoEnabled(canUndo: false, canRedo: false)
            return
        }
        dock.setUndoRedoEnabled(
            canUndo: sf_engine_can_undo(eng),
            canRedo: sf_engine_can_redo(eng)
        )
    }

    private func maskSelectedInkWithTape() {
        guard let eng = engine else { return }
        var b: [Float] = [0, 0, 0, 0]
        guard sf_engine_selection_bounds(eng, &b) > 0 else { return }
        let pad: CGFloat = 10
        let rect = CGRect(
            x: CGFloat(b[0]) - pad,
            y: CGFloat(b[1]) - pad,
            width: max(60, CGFloat(b[2] - b[0]) + pad * 2),
            height: max(36, CGFloat(b[3] - b[1]) + pad * 2)
        )
        sf_engine_clear_selection(eng)
        overlayView.lassoScreenRect = nil
        insert(.tape(SFTapeMask(worldRect: rect)), at: rect.origin)
        showToast("已添加记忆遮挡胶带")
    }

    func colorPickerViewControllerDidSelectColor(_ viewController: UIColorPickerViewController) {
        brushWheel.addCustomColor(viewController.selectedColor)
    }

    private func toggleCurrentPageBookmark() {
        guard let canvas = canvasView, overlayReadable else { return }
        var next = pageOverlay
        next.bookmarked.toggle()
        store(next, at: canvas.currentPageIndex)
        showToast(next.bookmarked ? "已添加书签" : "已取消书签")
    }

    private func duplicateCard(_ index: Int) {
        guard pageOverlay.cards.indices.contains(index) else { return }
        var copy: OverlayCard
        switch pageOverlay.cards[index] {
        case .text(let v):
            copy = .text(SFTextCard(worldRect: v.worldRect.offsetBy(dx: 28, dy: 28), text: v.text, colorARGB: v.colorARGB, fontSize: v.fontSize, bgColorARGB: v.bgColorARGB))
        case .image(let v, let data):
            copy = .image(SFImageCard(worldRect: v.worldRect.offsetBy(dx: 28, dy: 28), fileName: v.fileName, caption: v.caption), data)
        case .graph(let v):
            copy = .graph(SFGraphCard(worldRect: v.worldRect.offsetBy(dx: 28, dy: 28), title: v.title, expressions: v.expressions))
        case .tape(let v):
            copy = .tape(SFTapeMask(worldRect: v.worldRect.offsetBy(dx: 28, dy: 28), revealed: v.revealed, label: v.label))
        case .formula(let v):
            copy = .formula(SFFormulaItem(worldRect: v.worldRect.offsetBy(dx: 28, dy: 28), latex: v.latex, fontSize: v.fontSize, tintARGB: v.tintARGB))
        }
        var next = pageOverlay
        next.cards.append(copy)
        store(next)
        showToast("已复制卡片")
    }

    private func scaleCard(_ index: Int, factor: CGFloat) {
        guard pageOverlay.cards.indices.contains(index) else { return }
        var next = pageOverlay
        let old = next.cards[index].rect
        let nw = max(48, min(4096, old.width * factor))
        let nh = max(32, min(4096, old.height * factor))
        next.cards[index].rect = CGRect(x: old.midX - nw * 0.5, y: old.midY - nh * 0.5, width: nw, height: nh)
        store(next)
    }

    private func presentExcalidrawLibrary() {
        let vc = ExcalidrawLibraryViewController()
        vc.onInsertStencil = { [weak self] name, size, png in
            guard let self = self else { return }
            let card = SFImageCard(worldRect: CGRect(origin: .zero, size: size), fileName: "\(name).png", caption: name)
            self.insert(.image(card, png))
            self.showToast("已插入元件：\(name)")
        }
        presentSheet(vc)
    }

    private func exportAllPagesPDF() {
        guard !isExportingAllPDF, let canvas = canvasView, let eng = engine else { return }
        let pageCount = max(1, Int(sf_engine_page_count(eng)))
        let pageSize = CGSize(width: 1190, height: 1684)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let out = directory.appendingPathComponent("\(activeNotebookId)-all-\(pageCount)p.pdf")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        } catch {
            report("无法创建导出目录：\(error.localizedDescription)")
            return
        }

        var mediaBox = CGRect(origin: .zero, size: pageSize)
        guard let pdfCtx = CGContext(out as CFURL, mediaBox: &mediaBox, nil) else {
            try? FileManager.default.removeItem(at: directory)
            report("无法创建 PDF 文档上下文。")
            return
        }

        isExportingAllPDF = true
        canvas.isSuspendedForExport = true
        view.isUserInteractionEnabled = false
        showToast("正在导出整本 PDF（共 \(pageCount) 页）…")

        let currentTheme = self.paperTheme
        let currentDensity = self.density
        let fallbackStyle = self.paperStyle
        let fallbackOpacity = self.paperOpacity
        let bookRevision = self.overlayRevision

        func finishExport(success: Bool) {
            pdfCtx.closePDF()
            self.isExportingAllPDF = false
            canvas.isSuspendedForExport = false
            self.view.isUserInteractionEnabled = true
            canvas.wakeDisplayLink()
            guard success else {
                try? FileManager.default.removeItem(at: directory)
                self.report("整本 PDF 导出失败，请重试。")
                return
            }
            let share = UIActivityViewController(activityItems: [out], applicationActivities: nil)
            share.popoverPresentationController?.sourceView = self.topRightPill
            share.popoverPresentationController?.sourceRect = self.topRightPill.bounds
            share.completionWithItemsHandler = { _, _, _, _ in
                DispatchQueue.global().async { try? FileManager.default.removeItem(at: directory) }
            }
            self.present(share, animated: true)
        }

        func exportPage(_ idx: Int) {
            guard self.overlayRevision == bookRevision, let eng = self.engine else {
                finishExport(success: false)
                return
            }
            if idx >= pageCount {
                finishExport(success: true)
                return
            }
            let pIdx = UInt32(idx)
            var styleRaw: UInt8 = fallbackStyle.rawValue
            var opacityRaw: UInt8 = fallbackOpacity
            _ = sf_engine_page_paper_info(eng, pIdx, &styleRaw, &opacityRaw)
            let pStyle = SFPaperStyle(rawValue: styleRaw) ?? fallbackStyle
            let pOpacity = Float(opacityRaw) / 100.0

            let res = sf_engine_page_overlay(eng, pIdx)
            defer { sf_string_free(res.ptr) }
            let rawOverlay = (res.ok && res.ptr != nil) ? String(cString: res.ptr!) : "{}"
            let decoded = (rawOverlay == "{}")
                ? PageOverlay()
                : ((try? JSONDecoder().decode(PageOverlay.self, from: Data(rawOverlay.utf8))) ?? PageOverlay())
            let pageFormulas = decoded.cards.compactMap { card -> SFFormulaItem? in
                if case .formula(let item) = card { return item }
                return nil
            }

            canvas.compositor.renderOffscreenPageImageAsync(
                engine: eng,
                pageIndex: pIdx,
                pageSize: pageSize,
                renderScale: 1.0,
                style: pStyle,
                opacity: pOpacity,
                densityScale: currentDensity,
                theme: currentTheme,
                pageFormulas: pageFormulas
            ) { [weak self] cgImage in
                guard let self = self else {
                    finishExport(success: false)
                    return
                }
                pdfCtx.beginPDFPage(nil)
                if let img = cgImage {
                    pdfCtx.draw(img, in: CGRect(origin: .zero, size: pageSize))
                } else {
                    let bg = SFColorUtil.rgbaTuple(argb: currentTheme.pageARGB)
                    pdfCtx.setFillColor(red: CGFloat(bg.0), green: CGFloat(bg.1), blue: CGFloat(bg.2), alpha: 1)
                    pdfCtx.fill(CGRect(origin: .zero, size: pageSize))
                }
                // Flip into world Y-down coordinates so UIKit cards align pixel-locked on top of the Metal page.
                pdfCtx.saveGState()
                pdfCtx.translateBy(x: 0, y: pageSize.height)
                pdfCtx.scaleBy(x: 1, y: -1)
                UIGraphicsPushContext(pdfCtx)
                self.drawOverlayCardsForPDF(decoded.cards)
                UIGraphicsPopContext()
                pdfCtx.restoreGState()
                pdfCtx.endPDFPage()
                exportPage(idx + 1)
            }
        }

        // Wait one short tick so any in-flight CADisplayLink frame settles cleanly.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            exportPage(0)
        }
    }

    private func drawOverlayCardsForPDF(_ cards: [OverlayCard]) {
        for card in cards {
            let rect = card.rect
            switch card {
            case .formula:
                // Already rendered in the Metal offscreen pass.
                continue
            case .text(let t):
                let bg = SFColorUtil.rgbaTuple(argb: t.bgColorARGB)
                UIColor(red: CGFloat(bg.0), green: CGFloat(bg.1), blue: CGFloat(bg.2), alpha: CGFloat(bg.3)).setFill()
                UIBezierPath(roundedRect: rect, cornerRadius: 10).fill()
                let fg = SFColorUtil.rgbaTuple(argb: t.colorARGB)
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: t.fontSize),
                    .foregroundColor: UIColor(red: CGFloat(fg.0), green: CGFloat(fg.1), blue: CGFloat(fg.2), alpha: CGFloat(fg.3))
                ]
                (t.text as NSString).draw(in: rect.insetBy(dx: 8, dy: 6), withAttributes: attrs)
            case .image(_, let data):
                guard let img = UIImage(data: data), img.size.width > 0, img.size.height > 0 else { continue }
                let scale = min(rect.width / img.size.width, rect.height / img.size.height)
                let drawSize = CGSize(width: img.size.width * scale, height: img.size.height * scale)
                let drawRect = CGRect(
                    x: rect.midX - drawSize.width * 0.5,
                    y: rect.midY - drawSize.height * 0.5,
                    width: drawSize.width,
                    height: drawSize.height
                )
                img.draw(in: drawRect)
            case .graph(let g):
                let gv = GraphViewportView(frame: CGRect(origin: .zero, size: rect.size))
                gv.expressions = g.expressions
                gv.layoutIfNeeded()
                let renderer = UIGraphicsImageRenderer(size: rect.size)
                let img = renderer.image { ctx in gv.layer.render(in: ctx.cgContext) }
                img.draw(in: rect)
            case .tape(let mask):
                if mask.revealed { continue }
                UIColor(red: 0.996, green: 0.875, blue: 0.560, alpha: 0.96).setFill()
                UIBezierPath(roundedRect: rect, cornerRadius: 10).fill()
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: 13, weight: .semibold),
                    .foregroundColor: UIColor(red: 0.45, green: 0.28, blue: 0.04, alpha: 1)
                ]
                let size = (mask.label as NSString).size(withAttributes: attrs)
                (mask.label as NSString).draw(
                    at: CGPoint(x: rect.midX - size.width * 0.5, y: rect.midY - size.height * 0.5),
                    withAttributes: attrs
                )
            }
        }
    }

    // MARK: - Single-Window Dual-Engine Split Compare

    private func layoutSplitPanes() {
        let isSplit = (compareEngine != nil) && !compareContainer.isHidden
        guard isSplit, view.bounds.width > 0 else {
            canvasTrailingConstraint?.constant = 0
            overlayTrailingConstraint?.constant = 0
            return
        }
        let dividerW: CGFloat = 14
        let splitX = (view.bounds.width * compareFraction).rounded()
        canvasTrailingConstraint?.constant = -(view.bounds.width - splitX)
        overlayTrailingConstraint?.constant = -(view.bounds.width - splitX)
        dividerLeadingConstraint?.constant = splitX - dividerW * 0.5
        compareLeadingConstraint?.constant = splitX
        if let cCanvas = compareCanvasView {
            compareOverlayView.position(worldToScreen: cCanvas.physics.worldToScreen, scale: cCanvas.physics.scale)
        }
    }

    private func toggleSplitCompare() {
        if compareEngine != nil {
            closeSplitCompare()
            return
        }
        let candidates = library.loadNotebooks().filter { $0.id != activeNotebookId && !Self.isOpen($0.id) }
        let sheet = UIAlertController(
            title: "左右双引擎分屏对照",
            message: "选择右侧对照笔记本（可独立翻页、缩放、书写并一键复制卡片到主笔记）",
            preferredStyle: .actionSheet
        )
        for meta in candidates.prefix(12) {
            sheet.addAction(UIAlertAction(title: "\(meta.title)（\(meta.subject)）", style: .default) { [weak self] _ in
                self?.openSplitCompare(notebook: meta)
            })
        }
        sheet.addAction(UIAlertAction(title: "新建对照草稿笔记", style: .default) { [weak self] _ in
            guard let self = self else { return }
            let meta = self.library.createNotebook(title: "对照草稿", subject: "草稿", style: self.paperStyle, theme: self.paperTheme)
            self.openSplitCompare(notebook: meta)
        })
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
        if let pop = sheet.popoverPresentationController {
            pop.sourceView = topRightPill
            pop.sourceRect = topRightPill.bounds
        }
        present(sheet, animated: true)
    }

    private func openSplitCompare(notebook meta: SFNotebookMeta) {
        guard let ctx = metalContext else {
            report("Metal 3 不可用，无法开启分屏对照。")
            return
        }
        closeSplitCompare()
        guard let eng = sf_engine_create(engineConfiguration()) else {
            report("无法初始化对照引擎。")
            return
        }
        guard walStore.openNotebook(engine: eng, notebookId: meta.id) else {
            sf_engine_destroy(eng)
            report("无法打开对照笔记本。")
            return
        }
        guard let cCanvas = CanvasMetalView(frame: compareContainer.bounds, engine: eng, context: ctx) else {
            _ = sf_wal_flush(eng)
            sf_engine_destroy(eng)
            report("无法创建对照画布。")
            return
        }
        compareEngine = eng
        compareNotebookId = meta.id
        compareCanvasView = cCanvas
        cCanvas.translatesAutoresizingMaskIntoConstraints = false
        cCanvas.applyBrush(brush)
        cCanvas.onCameraChanged = { [weak self] in
            guard let self = self, let c = self.compareCanvasView else { return }
            self.compareOverlayView.position(worldToScreen: c.physics.worldToScreen, scale: c.physics.scale)
        }
        compareContainer.insertSubview(cCanvas, belowSubview: compareOverlayView)
        NSLayoutConstraint.activate([
            cCanvas.topAnchor.constraint(equalTo: compareContainer.topAnchor),
            cCanvas.bottomAnchor.constraint(equalTo: compareContainer.bottomAnchor),
            cCanvas.leadingAnchor.constraint(equalTo: compareContainer.leadingAnchor),
            cCanvas.trailingAnchor.constraint(equalTo: compareContainer.trailingAnchor)
        ])
        compareContainer.isHidden = false
        compareDivider.isHidden = false
        compareHeader.isHidden = false
        view.bringSubviewToFront(compareDivider)
        view.bringSubviewToFront(compareHeader)
        view.bringSubviewToFront(topLeftPill)
        view.bringSubviewToFront(topRightPill)
        view.bringSubviewToFront(pagePill)
        view.bringSubviewToFront(dock)
        view.bringSubviewToFront(brushWheel)
        view.bringSubviewToFront(quickWheel)
        view.bringSubviewToFront(sidePanel)
        view.bringSubviewToFront(timerPill)
        view.bringSubviewToFront(scratchpad)
        view.bringSubviewToFront(spotlight)
        view.bringSubviewToFront(bookshelfDrawer)
        layoutSplitPanes()
        switchComparePage(to: 0)
        syncTopChrome()
        showToast("已开启分屏对照：\(meta.title)")
    }

    private func closeSplitCompare() {
        compareCanvasView?.tearDown()
        compareCanvasView?.removeFromSuperview()
        compareCanvasView = nil
        if let eng = compareEngine {
            _ = sf_wal_flush(eng)
            sf_engine_destroy(eng)
        }
        compareEngine = nil
        compareNotebookId = nil
        comparePageOverlay = PageOverlay()
        compareOverlayView.display([])
        compareContainer.isHidden = true
        compareDivider.isHidden = true
        compareHeader.isHidden = true
        layoutSplitPanes()
        syncTopChrome()
    }

    private func switchComparePage(to idx: Int) {
        guard let eng = compareEngine, let cCanvas = compareCanvasView else { return }
        let count = max(1, Int(sf_engine_page_count(eng)))
        let safe = max(0, min(count - 1, idx))
        let page = UInt32(safe)
        var style: UInt8 = 0
        var opacity: UInt8 = 100
        let hasPaperInfo = sf_engine_page_paper_info(eng, page, &style, &opacity)
        let cStyle = hasPaperInfo ? (SFPaperStyle(rawValue: style) ?? .grid) : .grid
        let cOpacity = hasPaperInfo ? opacity : 100
        let cTheme = SFPaperTheme(rawValue: sf_engine_paper_theme(eng)) ?? .warmIvory
        cCanvas.currentTheme = cTheme
        cCanvas.compositor.paperStyle = cStyle
        cCanvas.compositor.paperOpacity = Float(cOpacity) / 100
        cCanvas.compositor.canvasMode = UInt32(sf_engine_canvas_mode(eng))
        cCanvas.currentPageIndex = page

        let title = library.loadNotebooks().first(where: { $0.id == compareNotebookId })?.title ?? "对照笔记"
        compareHeader.update(title: title, pageIndex: safe, pageCount: count)

        let rev = UUID()
        compareOverlayRevision = rev
        let res = sf_engine_page_overlay(eng, page)
        defer { sf_string_free(res.ptr) }
        let raw = (res.ok && res.ptr != nil) ? String(cString: res.ptr!) : "{}"
        DispatchQueue.global(qos: .userInitiated).async {
            let decoded = raw == "{}" ? PageOverlay() : (try? JSONDecoder().decode(PageOverlay.self, from: Data(raw.utf8)))
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.compareOverlayRevision == rev, let decoded = decoded else { return }
                self.comparePageOverlay = decoded
                self.compareCanvasView?.compositor.formulas = decoded.cards.compactMap {
                    if case .formula(let item) = $0 { return item }
                    return nil
                }
                self.compareOverlayView.display(decoded.cards)
                if let c = self.compareCanvasView {
                    self.compareOverlayView.position(worldToScreen: c.physics.worldToScreen, scale: c.physics.scale)
                    c.wakeDisplayLink()
                }
            }
        }
    }

    private func copyCompareCardsToPrimary() {
        guard overlayReadable else { return }
        guard !comparePageOverlay.cards.isEmpty else {
            showToast("当前对照页没有可复制的卡片")
            return
        }
        var next = pageOverlay
        for card in comparePageOverlay.cards {
            switch card {
            case .text(let v):
                next.cards.append(.text(SFTextCard(worldRect: v.worldRect.offsetBy(dx: 24, dy: 24), text: v.text, colorARGB: v.colorARGB, fontSize: v.fontSize, bgColorARGB: v.bgColorARGB)))
            case .image(let v, let data):
                next.cards.append(.image(SFImageCard(worldRect: v.worldRect.offsetBy(dx: 24, dy: 24), fileName: v.fileName, caption: v.caption), data))
            case .graph(let v):
                next.cards.append(.graph(SFGraphCard(worldRect: v.worldRect.offsetBy(dx: 24, dy: 24), title: v.title, expressions: v.expressions)))
            case .tape(let v):
                next.cards.append(.tape(SFTapeMask(worldRect: v.worldRect.offsetBy(dx: 24, dy: 24), revealed: v.revealed, label: v.label)))
            case .formula(let v):
                next.cards.append(.formula(SFFormulaItem(worldRect: v.worldRect.offsetBy(dx: 24, dy: 24), latex: v.latex, fontSize: v.fontSize, tintARGB: v.tintARGB)))
            }
        }
        store(next)
        showToast("已复制 \(comparePageOverlay.cards.count) 张卡片到主笔记")
    }

    private func exportCurrentPagePDF() {
        guard let image = captureCanvas() else {
            report("无法导出当前页面 PDF。")
            return
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let pageNum = Int(canvasView?.currentPageIndex ?? 0) + 1
        let out = directory.appendingPathComponent("\(activeNotebookId)-p\(pageNum).pdf")
        let pageBounds = CGRect(origin: .zero, size: image.size)
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let renderer = UIGraphicsPDFRenderer(bounds: pageBounds)
                let data = renderer.pdfData { ctx in
                    ctx.beginPage()
                    image.draw(in: pageBounds)
                }
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
                try data.write(to: out, options: .atomic)
                DispatchQueue.main.async { [weak self] in
                    guard let self = self else { return }
                    let share = UIActivityViewController(activityItems: [out], applicationActivities: nil)
                    share.popoverPresentationController?.sourceView = self.topRightPill
                    share.popoverPresentationController?.sourceRect = self.topRightPill.bounds
                    share.completionWithItemsHandler = { _, _, _, _ in
                        DispatchQueue.global().async { try? FileManager.default.removeItem(at: directory) }
                    }
                    self.present(share, animated: true)
                }
            } catch {
                DispatchQueue.main.async { [weak self] in self?.report("导出失败：\(error.localizedDescription)") }
            }
        }
    }

    private func showToast(_ text: String) {
        let pill = SFFloatingPillView(axis: .horizontal)
        pill.alpha = 0
        pill.isUserInteractionEnabled = false
        let label = UILabel()
        label.text = text
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        label.textColor = .label
        pill.contentStack.addArrangedSubview(label)
        view.addSubview(pill)
        NSLayoutConstraint.activate([
            pill.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            pill.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 62)
        ])
        UIView.animate(withDuration: 0.18) {
            pill.alpha = 1
        } completion: { _ in
            UIView.animate(withDuration: 0.25, delay: 1.4, options: []) {
                pill.alpha = 0
            } completion: { _ in
                pill.removeFromSuperview()
            }
        }
    }

    private func applyTapeBulkAction(revealed: Bool?) {
        guard overlayReadable else { return }
        var next = pageOverlay
        if let revealed = revealed {
            next.cards = next.cards.map { card in
                if case .tape(var tape) = card {
                    tape.revealed = revealed
                    return .tape(tape)
                }
                return card
            }
        } else {
            next.cards.removeAll {
                if case .tape = $0 { return true }
                return false
            }
        }
        store(next)
    }

    private func promptRenameNotebook(_ meta: SFNotebookMeta) {
        let alert = UIAlertController(title: "编辑笔记本信息", message: nil, preferredStyle: .alert)
        alert.addTextField { $0.text = meta.title; $0.placeholder = "标题" }
        alert.addTextField { $0.text = meta.subject; $0.placeholder = "学科" }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "保存", style: .default) { [weak self, weak alert] _ in
            guard let self = self else { return }
            let newTitle = alert?.textFields?[0].text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let newSubject = alert?.textFields?[1].text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            var books = self.library.loadNotebooks()
            guard let idx = books.firstIndex(where: { $0.id == meta.id }) else { return }
            if !newTitle.isEmpty { books[idx].title = newTitle }
            if !newSubject.isEmpty { books[idx].subject = newSubject }
            books[idx].updatedAt = Date()
            self.library.saveNotebooks(books)
            self.syncTopChrome()
        })
        present(alert, animated: true)
    }

    private func exportCurrentPagePNG() {
        guard let image = captureCanvas() else {
            report("无法导出当前页面截图。")
            return
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let pageNum = Int(canvasView?.currentPageIndex ?? 0) + 1
        let out = directory.appendingPathComponent("\(activeNotebookId)-p\(pageNum).png")
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                guard let png = image.pngData() else {
                    DispatchQueue.main.async { [weak self] in self?.report("PNG 编码失败。") }
                    return
                }
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
                try png.write(to: out, options: .atomic)
                DispatchQueue.main.async { [weak self] in
                    guard let self = self else { return }
                    let share = UIActivityViewController(activityItems: [out], applicationActivities: nil)
                    share.popoverPresentationController?.sourceView = self.topRightPill
                    share.popoverPresentationController?.sourceRect = self.topRightPill.bounds
                    share.completionWithItemsHandler = { _, _, _, _ in
                        DispatchQueue.global().async { try? FileManager.default.removeItem(at: directory) }
                    }
                    self.present(share, animated: true)
                }
            } catch {
                DispatchQueue.main.async { [weak self] in self?.report("导出失败：\(error.localizedDescription)") }
            }
        }
    }

    private func presentCollaboration() {
        roomSync.configure(notebook: activeNotebookId)
        roomSync.revision = { [weak self] in
            guard let engine = self?.engine else { return nil }
            return sf_wal_revision(engine)
        }
        roomSync.snapshot = { [weak self] in
            guard let self, let engine = self.engine else { return nil }
            let count = sf_wal_export_bytes(engine, nil, 0)
            guard count > 0, count < 1_570_000 else {
                self.collaboration.showStatus("当前笔记超过协作消息上限，请使用 WebDAV 备份。")
                return nil
            }
            var data = Data(count: count)
            let written = data.withUnsafeMutableBytes { bytes in
                sf_wal_export_bytes(engine, bytes.bindMemory(to: UInt8.self).baseAddress, count)
            }
            guard written == count else { return nil }
            return (sf_wal_revision(engine), data)
        }
        roomSync.receive = { [weak self] data in
            guard let self else { return }
            if !self.view.isUserInteractionEnabled { self.deferredRemote = data }
            else { _ = self.merge(data) }
        }
        presentSheet(collaboration)
    }

    private func merge(_ data: Data) -> UInt32 {
        guard let engine, !data.isEmpty else { return 0 }
        let count = data.withUnsafeBytes { raw in
            sf_wal_merge_bytes(engine, raw.bindMemory(to: UInt8.self).baseAddress, raw.count)
        }
        if count > 0 {
            canvasView?.compositor.bakeScheduler.invalidatePending()
            canvasView?.compositor.clearCaches()
            switchPage(to: Int(canvasView?.currentPageIndex ?? 0))
        }
        return count
    }

    private func showQuickMenu() {
        let sheet = UIAlertController(title: "课堂辅助工具", message: nil, preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: "插入图片", style: .default) { [weak self] _ in
            self?.picking = .image
            self?.openFilePicker(types: [.image])
        })
        sheet.addAction(UIAlertAction(title: "打开视频浮窗", style: .default) { [weak self] _ in
            self?.picking = .video
            self?.openFilePicker(types: [.movie])
        })
        sheet.addAction(UIAlertAction(title: "随堂草稿纸", style: .default) { [weak self] _ in
            self?.scratchpad.isHidden.toggle()
        })
        sheet.addAction(UIAlertAction(title: "课堂计时器", style: .default) { [weak self] _ in
            self?.timerPill.isHidden.toggle()
            if self?.timerPill.isHidden == true { self?.timerPill.pause() }
        })
        sheet.addAction(UIAlertAction(title: "聚光灯演示", style: .default) { [weak self] _ in
            self?.spotlight.isHidden.toggle()
        })
        sheet.addAction(UIAlertAction(title: "放置记忆遮挡胶带", style: .default) { [weak self] _ in
            self?.insert(.tape(SFTapeMask(worldRect: CGRect(x: 0, y: 0, width: 220, height: 56))))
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
            if let cmds = initialCommands, !cmds.isEmpty {
                existing.isHidden = false
                view.bringSubviewToFront(existing)
                geoWindowView?.evalCommands(cmds)
            } else {
                existing.isHidden.toggle()
                if !existing.isHidden { view.bringSubviewToFront(existing) }
            }
            syncTopChrome()
            return
        }
        let w = min(680, view.bounds.width - 48)
        let h = min(520, view.bounds.height - 140)
        let win = FloatingWindowContainerView(title: "GeoGebra（100% 离线）", frame: CGRect(x: 40, y: 90, width: w, height: h))
        let gv = GeoGebraWindowView(frame: .zero)
        gv.translatesAutoresizingMaskIntoConstraints = false
        gv.onSnapshotExported = { [weak self] img in
            let card = SFImageCard(worldRect: CGRect(x: 140, y: 220, width: 380, height: 280), fileName: "ggb-snapshot.png", caption: "GeoGebra")
            guard let self else { return }
            let revision = self.overlayRevision
            DispatchQueue.global(qos: .userInitiated).async {
                guard let data = img.jpegData(compressionQuality: 0.8) else { return }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.overlayRevision == revision else { return }
                    self.insert(.image(card, data))
                }
            }
        }
        win.contentContainer.addSubview(gv)
        NSLayoutConstraint.activate([
            gv.topAnchor.constraint(equalTo: win.contentContainer.topAnchor),
            gv.bottomAnchor.constraint(equalTo: win.contentContainer.bottomAnchor),
            gv.leadingAnchor.constraint(equalTo: win.contentContainer.leadingAnchor),
            gv.trailingAnchor.constraint(equalTo: win.contentContainer.trailingAnchor)
        ])
        win.onClose = { [weak self] in
            self?.geoFloatingWindow = nil
            self?.geoWindowView = nil
            self?.syncTopChrome()
        }
        view.addSubview(win)
        self.geoFloatingWindow = win
        self.geoWindowView = gv
        syncTopChrome()
        if let cmds = initialCommands, !cmds.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                gv.evalCommands(cmds)
            }
        }
    }

    private func presentNotebookShelf() {
        let vc = NotebookShelfViewController()
        vc.activeNotebookId = activeNotebookId
        vc.isOpenInWorkspace = Self.isOpen
        vc.currentStyle = paperStyle
        vc.currentTheme = paperTheme
        vc.currentOpacity = paperOpacity
        vc.currentMode = canvasMode
        vc.onSelectPaper = { [weak self] style, theme, opacity in
            guard let self = self else { return }
            self.paperStyle = style
            self.paperTheme = theme
            self.paperOpacity = opacity
            self.canvasView?.applyPaper(style: style, theme: theme, opacity: opacity, densityScale: self.density)
        }
        vc.onDensityChanged = { [weak self] value in
            self?.canvasView?.compositor.paperDensityScale = value
            self?.canvasView?.wakeDisplayLink()
        }
        vc.onSelectMode = { [weak self] mode in
            self?.canvasMode = mode
            self?.canvasView?.applyCanvasMode(mode.rawValue)
            self?.syncTopChrome()
        }
        vc.onSelectNotebook = { [weak self] meta in
            self?.switchNotebook(to: meta)
        }
        vc.onImportPDF = { [weak self] in
            self?.picking = .pdf
            self?.openFilePicker(types: [.pdf])
        }
        vc.onImportMathnote = { [weak self] in
            self?.picking = .mathnote
            self?.openFilePicker(types: [UTType(importedAs: "org.sampifolio.mathnote", conformingTo: .json), .json])
        }
        vc.onExportMathnote = { [weak self] in
            self?.exportMathnoteShare()
        }
        vc.onOpenProblemBank = { [weak self] in
            self?.presentProblemBank()
        }
        vc.onOpenWebDav = { [weak self] in
            self?.presentWebDav()
        }
        presentSheet(vc)
    }

    private func presentPageManager() {
        guard let eng = engine else { return }
        let count = Int(sf_engine_page_count(eng))
        let vc = PageManagerSheetViewController()
        vc.pageCount = max(1, count)
        vc.currentPageIndex = Int(canvasView?.currentPageIndex ?? 0)
        vc.bookmarkedPages = Set((0..<count).filter { sf_engine_page_bookmarked(eng, UInt32($0)) })
        if let rasterizer = canvasView?.compositor.pdfRasterizer, canvasView?.compositor.hasPDF == true {
            vc.thumbnailProvider = { pageIndex, done in
                rasterizer.renderThumbnail(pageIndex: pageIndex, maxDimension: 140) { cg in
                    done(cg.map { UIImage(cgImage: $0) })
                }
            }
        }
        vc.onSelectPage = { [weak self] idx in self?.switchPage(to: idx) }
        vc.onAddPage = { [weak self] in
            guard let self = self, let eng = self.engine else { return }
            let id = UUID().uuidString
            let idx = id.withCString { sf_engine_add_page(eng, $0, self.paperStyle.rawValue, self.paperOpacity) }
            if idx >= 0 { self.switchPage(to: Int(idx)) }
        }
        vc.onDuplicatePage = { [weak self] source in
            guard let self, let eng = self.engine else { return }
            let id = UUID().uuidString
            let idx = id.withCString { sf_engine_duplicate_page(eng, UInt32(source), $0) }
            if idx >= 0 { self.switchPage(to: Int(idx)) }
        }
        vc.onDeletePage = { [weak self] idx in
            guard let self = self, let eng = self.engine else { return }
            if sf_engine_delete_page(eng, UInt32(idx)) {
                self.canvasView?.compositor.bakeScheduler.invalidatePending()
                self.canvasView?.compositor.clearCaches()
                self.switchPage(to: max(0, idx - 1))
            }
        }
        vc.onToggleBookmark = { [weak self] idx in
            guard let self = self else { return }
            self.readOverlay(at: UInt32(idx)) { [weak self] page in
                var updated = page
                updated.bookmarked.toggle()
                self?.store(updated, at: UInt32(idx))
            }
        }
        presentSheet(vc)
    }

    private func switchPage(to idx: Int) {
        guard let eng = engine else { return }
        let count = max(1, Int(sf_engine_page_count(eng)))
        let safe = max(0, min(count - 1, idx))
        overlayRevision = UUID()
        overlayReadable = false
        sf_engine_clear_selection(eng)
        overlayView.lassoScreenRect = nil
        let page = UInt32(safe)
        var style: UInt8 = 0
        var opacity: UInt8 = 100
        if sf_engine_page_paper_info(eng, page, &style, &opacity) {
            paperStyle = SFPaperStyle(rawValue: style) ?? .grid
            paperOpacity = opacity
        }
        paperTheme = SFPaperTheme(rawValue: sf_engine_paper_theme(eng)) ?? .warmIvory
        canvasMode = SFCanvasMode(rawValue: sf_engine_canvas_mode(eng)) ?? .a4Paged
        canvasView?.currentTheme = paperTheme
        canvasView?.compositor.paperStyle = paperStyle
        canvasView?.compositor.paperOpacity = Float(paperOpacity) / 100
        canvasView?.compositor.paperDensityScale = density
        canvasView?.compositor.canvasMode = UInt32(canvasMode.rawValue)
        canvasView?.currentPageIndex = page
        showOverlay(PageOverlay())
        readOverlay(at: UInt32(safe)) { [weak self] page in
            self?.overlayReadable = true
            self?.showOverlay(page)
        }
        currentPageCount = count
        pagePill.updatePage(index: safe, count: count)
        syncTopChrome()
        syncUndoRedoState()
        canvasView?.wakeDisplayLink()
    }

    private func switchNotebook(to meta: SFNotebookMeta) {
        guard let eng = engine, activeNotebookId != meta.id else { return }
        guard !Self.isOpen(meta.id) else { report("这本笔记已在另一个窗口打开。"); return }
        guard sf_wal_flush(eng) else { report("当前笔记保存失败，未切换。"); return }
        guard walStore.openNotebook(engine: eng, notebookId: meta.id) else {
            report("无法打开笔记，已保留当前笔记。")
            return
        }
        deferredRemote = nil
        roomSync.stop()
        collaboration.disconnect()
        canvasView?.compositor.resetDocument()
        activeNotebookId = meta.id
        UserDefaults.standard.set(meta.id, forKey: "sf.lastNotebook")
        canvasView?.applyBrush(brush)
        if let canvas = canvasView {
            canvas.physics.resetZoom(viewportSize: canvas.bounds.size)
            pagePill.updateZoomPercent(Int((canvas.physics.scale * 100).rounded()))
            lastZoomPercent = -1
        }
        switchPage(to: 0)
    }

    private func promptTextCard(at worldPt: CGPoint) {
        let revision = overlayRevision
        let alert = UIAlertController(title: "插入文本卡片", message: nil, preferredStyle: .alert)
        alert.addTextField { $0.placeholder = "输入笔记要点或批注" }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "插入", style: .default) { [weak self, weak alert] _ in
            guard self?.overlayRevision == revision else { return }
            let txt = alert?.textFields?.first?.text ?? ""
            guard !txt.isEmpty else { return }
            self?.insert(.text(SFTextCard(worldRect: CGRect(x: worldPt.x, y: worldPt.y, width: 320, height: 84), text: txt)), at: worldPt)
        })
        present(alert, animated: true)
    }

    private func presentSheet(_ vc: UIViewController) {
        dock.dismissOptionsBubble()
        let nav = UINavigationController(rootViewController: vc)
        vc.navigationItem.rightBarButtonItem = UIBarButtonItem(
            systemItem: .close,
            primaryAction: UIAction { [weak nav] _ in nav?.dismiss(animated: true) }
        )
        nav.modalPresentationStyle = .pageSheet
        present(nav, animated: true)
    }

    private func presentVideoLauncher() {
        let sheet = UIAlertController(title: "视频与参考浮窗", message: nil, preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: "选择本地视频文件", style: .default) { [weak self] _ in
            self?.picking = .video
            self?.openFilePicker(types: [.movie])
        })
        sheet.addAction(UIAlertAction(title: "输入在线视频 / 网页链接 (HTTPS)", style: .default) { [weak self] _ in
            self?.promptOnlineVideoURL()
        })
        sheet.addAction(UIAlertAction(title: "打开 Slidev 课件（逐页批注层）", style: .default) { [weak self] _ in
            self?.presentSlidevLauncher()
        })
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
        if let pop = sheet.popoverPresentationController {
            pop.sourceView = view
            pop.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
            pop.permittedArrowDirections = []
        }
        present(sheet, animated: true)
    }

    private func presentSlidevLauncher() {
        let alert = UIAlertController(
            title: "打开 Slidev 课件",
            message: "输入 HTTPS Slidev 课件链接，每一页将自动绑定独立手写批注层",
            preferredStyle: .alert
        )
        alert.addTextField {
            $0.placeholder = "https://..."
            $0.keyboardType = .URL
            $0.autocapitalizationType = .none
            $0.autocorrectionType = .no
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "打开", style: .default) { [weak self, weak alert] _ in
            guard let self = self,
                  let raw = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines),
                  let url = URL(string: raw),
                  url.scheme?.lowercased() == "https",
                  url.host != nil else {
                self?.report("请输入有效的 HTTPS Slidev 课件链接。")
                return
            }
            let vc = SlidevCoursewareViewController(url: url)
            vc.modalPresentationStyle = .fullScreen
            self.present(vc, animated: true)
        })
        present(alert, animated: true)
    }

    private func promptOnlineVideoURL() {
        let alert = UIAlertController(title: "打开在线视频 / 课件链接", message: "支持 HTTPS 直链（MP4 / M3U8）或 Bilibili / YouTube / Slidev 网页", preferredStyle: .alert)
        alert.addTextField {
            $0.placeholder = "https://..."
            $0.keyboardType = .URL
            $0.autocapitalizationType = .none
            $0.autocorrectionType = .no
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "打开", style: .default) { [weak self, weak alert] _ in
            guard let self = self,
                  let raw = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines),
                  let url = URL(string: raw),
                  url.scheme?.lowercased() == "https",
                  url.host != nil else {
                self?.report("请输入有效的 HTTPS 链接。")
                return
            }
            let ext = url.pathExtension.lowercased()
            let isDirectMedia = ["mp4", "m3u8", "mov", "m4v"].contains(ext)
            let win = FloatingWindowContainerView(title: url.host ?? "视频浮窗", frame: CGRect(x: 36, y: 90, width: min(640, self.view.bounds.width - 48), height: 400))
            if isDirectMedia {
                let player = VideoPlayerWindowView(url: url, frame: win.contentContainer.bounds)
                player.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                win.contentContainer.addSubview(player)
            } else {
                let web = WKWebView(frame: win.contentContainer.bounds)
                web.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                web.load(URLRequest(url: url))
                win.contentContainer.addSubview(web)
            }
            self.view.addSubview(win)
            win.fitInsideParent()
        })
        present(alert, animated: true)
    }

    private func openFilePicker(types: [UTType]) {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        picker.delegate = self
        present(picker, animated: true)
    }

    private func exportMathnoteShare() {
        guard let eng = engine, let json = walStore.exportMathnoteV2(engine: eng) else { return }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let out = directory.appendingPathComponent("\(activeNotebookId).mathnote")
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
                try json.write(to: out, atomically: true, encoding: .utf8)
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    let share = UIActivityViewController(activityItems: [out], applicationActivities: nil)
                    share.popoverPresentationController?.sourceView = self.dock
                    share.popoverPresentationController?.sourceRect = self.dock.bounds
                    share.completionWithItemsHandler = { _, _, _, _ in
                        DispatchQueue.global().async { try? FileManager.default.removeItem(at: directory) }
                    }
                    self.present(share, animated: true)
                }
            } catch {
                DispatchQueue.main.async { [weak self] in self?.report("导出失败：\(error.localizedDescription)") }
            }
        }
    }

    /// Parse and persist in a separate engine before offering the new notebook.
    /// A failed import never replaces or truncates the open notebook.
    func importDocument(_ url: URL) {
        let cfg = engineConfiguration()
        let store = walStore
        let id = UUID().uuidString
        let title = url.deletingPathExtension().lastPathComponent
        DispatchQueue.global(qos: .userInitiated).async {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let success: Bool = {
                guard let file = try? FileHandle(forReadingFrom: url) else { return false }
                defer { try? file.close() }
                let limit = 64 * 1024 * 1024
                guard let data = try? file.read(upToCount: limit + 1), data.count <= limit,
                      !data.contains(0), let json = String(data: data, encoding: .utf8),
                      let temporary = sf_engine_create(cfg) else { return false }
                defer { sf_engine_destroy(temporary) }
                return store.openNotebook(engine: temporary, notebookId: id)
                    && store.importMathnoteV2(engine: temporary, json: json)
                    && sf_wal_flush(temporary)
            }()
            if !success, let file = store.walURL(for: id) { try? FileManager.default.removeItem(at: file) }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                guard success else {
                    self.report("无法导入。请检查文件是否为有效的 MathNote v2，且不超过 64 MiB。")
                    return
                }
                let meta = SFNotebookMeta(id: id, title: title)
                self.library.saveNotebooks([meta] + self.library.loadNotebooks())
                self.switchNotebook(to: meta)
            }
        }
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first, let canvas = canvasView else { return }
        switch picking {
        case .mathnote:
            importDocument(url)
            return
        case .video:
            let window = FloatingWindowContainerView(title: url.lastPathComponent, frame: CGRect(x: 32, y: 90, width: 580, height: 380))
            let player = VideoPlayerWindowView(url: url, frame: window.contentContainer.bounds)
            player.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            window.contentContainer.addSubview(player)
            view.addSubview(window)
            window.fitInsideParent()
            return
        case .image:
            let revision = overlayRevision
            DispatchQueue.global(qos: .userInitiated).async {
                let options = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                               kCGImageSourceCreateThumbnailWithTransform: true,
                               kCGImageSourceThumbnailMaxPixelSize: 1200] as CFDictionary
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                      let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options),
                      let data = UIImage(cgImage: thumb).jpegData(compressionQuality: 0.72) else {
                    DispatchQueue.main.async { [weak self] in self?.report("无法读取这张图片。") }
                    return
                }
                let factor = 400 / CGFloat(max(thumb.width, thumb.height))
                let rect = CGRect(x: 0, y: 0, width: CGFloat(thumb.width) * factor, height: CGFloat(thumb.height) * factor)
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.overlayRevision == revision else { return }
                    self.insert(.image(SFImageCard(worldRect: rect, fileName: url.lastPathComponent), data))
                }
            }
            return
        case .ggb:
            DispatchQueue.global(qos: .userInitiated).async {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                guard let handle = try? FileHandle(forReadingFrom: url) else {
                    DispatchQueue.main.async { [weak self] in self?.report("无法读取 .ggb 文件。") }
                    return
                }
                defer { try? handle.close() }
                let limit = 16 * 1024 * 1024
                guard let data = try? handle.read(upToCount: limit + 1), data.count <= limit, !data.isEmpty else {
                    DispatchQueue.main.async { [weak self] in self?.report(".ggb 文件无效或超过 16 MiB 限制。") }
                    return
                }
                let b64 = data.base64EncodedString()
                DispatchQueue.main.async { [weak self] in
                    guard let self = self else { return }
                    self.openOfflineGeoGebraWindow(initialCommands: nil)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                        self?.geoWindowView?.loadGgbBase64(b64)
                    }
                    self.showToast("正在加载：\(url.lastPathComponent)")
                }
            }
            return
        case .refPDF:
            let w = min(560, view.bounds.width - 48)
            let h = min(640, view.bounds.height - 140)
            let window = FloatingWindowContainerView(title: "参考 PDF · \(url.lastPathComponent)", frame: CGRect(x: 32, y: 84, width: w, height: h))
            let pdfView = ReferencePDFWindowView(url: url, frame: window.contentContainer.bounds)
            pdfView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            window.contentContainer.addSubview(pdfView)
            view.addSubview(window)
            window.fitInsideParent()
            return
        case .pdf: break
        }
        let pages = canvas.compositor.pdfRasterizer.loadPDF(url: url)
        if pages > 0 {
            canvas.compositor.hasPDF = true
            canvas.wakeDisplayLink()
        }
    }
}
