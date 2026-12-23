import UIKit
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
final class WorkspaceViewController: UIViewController, UIDocumentPickerDelegate {
    private static let workspaces = NSHashTable<WorkspaceViewController>.weakObjects()
    private static func isOpen(_ id: String) -> Bool {
        workspaces.allObjects.contains { $0.engine != nil && $0.activeNotebookId == id }
    }
    static weak var presentationSource: WorkspaceViewController?
    var presentationCanvas: CanvasMetalView? { canvasView }
    var presentationCards: [OverlayCard] { pageOverlay.cards }
    private(set) var presentationRevision = UUID()

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        Self.presentationSource = self
    }

    private var engine: OpaquePointer?
    private var metalContext: MetalContext?
    private var canvasView: CanvasMetalView?
    private let overlayView = CanvasOverlayLayerView()
    private let scratchpad = ScratchpadDrawerView()
    private let timerPill = ClassroomTimerPillView()
    private let spotlight = SpotlightOverlayView()
    private let topLeftPill = WorkspaceTopLeftPill()
    private let topRightPill = WorkspaceTopRightPill()
    private let pagePill = WorkspacePagePill()
    private let focusExitPill = SFFloatingPillView(axis: .horizontal)
    private let brushWheel = BrushQuickWheelView()
    private let quickWheel = QuickActionWheelView()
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
    private enum Pick { case mathnote, pdf, video, image }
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
        // BEFORE flushing and destroying the Rust engine handle.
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

        // Reserve corner space so the draggable dock never collides with BrushWheel or PagePill.
        let showBrush = !brushWheel.isHidden && !focusMode
        let bottomLeftReserve: CGFloat = showBrush ? (brushWheel.isExpanded ? 248 : 64) : 0
        let bottomRightReserve: CGFloat = !focusMode ? max(168, pagePill.bounds.width + 16) : 0
        let topClearance: CGFloat = dock.edge == .top ? 54 : 60
        dock.fit(in: safe, avoidBottomLeft: bottomLeftReserve, avoidBottomRight: bottomRightReserve, topOffset: topClearance)

        for case let window as FloatingWindowContainerView in view.subviews { window.fitInsideParent() }
        syncOverlayCards()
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
            self.view.setNeedsLayout()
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
        overlayView.onOcrTextSelection = { [weak self] in
            self?.presentOCR()
        }
        overlayView.onOcrFormulaSelection = { [weak self] in
            self?.presentOCR()
        }
        overlayView.onAskAISelection = { [weak self] in
            self?.presentAITutor(attachCanvas: true)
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

        // Top-right pill: [Expand classroom/collab | AI | GeoGebra | Bookmark | PageNav | More]
        topRightPill.onOpenCollab = { [weak self] in self?.presentCollaboration() }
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
        topRightPill.onOpenPageNav = { [weak self] in self?.presentPageManager() }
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

        // Bottom-left brush quick wheel (color + continuous width slider)
        brushWheel.syncBrush(brush)
        brushWheel.onBrushChanged = { [weak self] b in
            guard let self = self else { return }
            self.brush = b
            self.dock.syncBrush(b)
            self.canvasView?.applyBrush(b)
        }
        brushWheel.onExpansionChanged = { [weak self] _ in
            self?.view.setNeedsLayout()
        }
        view.addSubview(brushWheel)

        // Right-edge quick action wheel (9 Android shortcuts + pin toggle)
        quickWheel.onAction = { [weak self] action in
            self?.handleQuickWheelAction(action)
        }
        view.addSubview(quickWheel)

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

            brushWheel.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 12),
            brushWheel.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -10),

            quickWheel.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            quickWheel.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor),
            quickWheel.topAnchor.constraint(greaterThanOrEqualTo: topRightPill.bottomAnchor, constant: 10),
            quickWheel.bottomAnchor.constraint(lessThanOrEqualTo: pagePill.topAnchor, constant: -10),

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
        quickWheel.isHidden = focusMode || geoVisible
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

    private func handleDockAction(_ action: MovableToolDockView.DockAction) {
        switch action {
        case .undo:
            if let eng = engine, sf_engine_undo(eng) {
                canvasView?.wakeDisplayLink()
            } else {
                showToast("没有可撤销的操作")
            }
        case .redo:
            if let eng = engine, sf_engine_redo(eng) {
                canvasView?.wakeDisplayLink()
            } else {
                showToast("没有可重做的操作")
            }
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
            picking = .video
            openFilePicker(types: [.movie])
        case .ocrFormula, .ocrText:
            presentOCR()
        case .ai:
            presentAITutor(attachCanvas: true)
        }
    }

    private func presentInsertHub() {
        let vc = InsertHubViewController()
        vc.onSelect = { [weak self] item in
            guard let self = self else { return }
            switch item {
            case .tape:
                self.insert(.tape(SFTapeMask(worldRect: CGRect(x: 0, y: 0, width: 220, height: 56))))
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
            case .pdf:
                self.picking = .pdf
                self.openFilePicker(types: [.pdf])
            case .video:
                self.picking = .video
                self.openFilePicker(types: [.movie])
            case .ocrFormula, .ocrText:
                self.presentOCR()
            }
        }
        presentSheet(vc)
    }

    private func presentMoreHub() {
        let vc = MoreHubViewController()
        vc.pencilOnlyMode = canvasView?.pencilOnlyMode ?? false
        vc.tapeCount = pageOverlay.cards.reduce(0) { count, card in
            if case .tape = card { return count + 1 }
            return count
        }
        vc.onAction = { [weak self] action in
            guard let self = self else { return }
            switch action {
            case .exportPDF:
                self.exportCurrentPagePDF()
            case .exportPNG:
                self.exportCurrentPagePNG()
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
        presentSheet(vc)
    }

    private func presentFormulaEditor() {
        let vc = FormulaEditorViewController()
        vc.onInsertFormula = { [weak self] item in
            self?.insert(.formula(item))
        }
        vc.onSendToGeoGebra = { [weak self] cmds in
            self?.openOfflineGeoGebraWindow(initialCommands: cmds)
        }
        presentSheet(vc)
    }

    private func presentCalculator(initialExpression: String? = nil) {
        let vc = CalculatorPanelViewController()
        vc.initialExpression = initialExpression
        vc.onInsertFormula = { [weak self] item in
            self?.insert(.formula(item))
        }
        vc.onInsertGraphCard = { [weak self] card in
            self?.insert(.graph(card))
        }
        vc.onSendToGeoGebra = { [weak self] cmds in
            self?.openOfflineGeoGebraWindow(initialCommands: cmds)
        }
        presentSheet(vc)
    }

    private func presentOCR() {
        guard let img = captureCanvas() else { return }
        let vc = OCRResultViewController(sourceImage: img)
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

    private func presentAITutor(attachCanvas: Bool) {
        let vc = AITutorViewController()
        if attachCanvas {
            vc.attachedSnapshot = captureCanvas()
        }
        vc.onInsertAnswerCard = { [weak self] card in
            self?.insert(.text(card))
        }
        presentSheet(vc)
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
        focusMode.toggle()
        topLeftPill.isHidden = focusMode
        topRightPill.isHidden = focusMode
        pagePill.isHidden = focusMode
        dock.isHidden = focusMode
        let geoVisible = (geoFloatingWindow?.superview != nil && geoFloatingWindow?.isHidden == false)
        quickWheel.isHidden = focusMode || geoVisible
        focusExitPill.isHidden = !focusMode
        if focusMode {
            brushWheel.isHidden = true
        } else {
            brushWheel.syncBrush(brush)
        }
        view.setNeedsLayout()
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
        case .pdf: break
        }
        let pages = canvas.compositor.pdfRasterizer.loadPDF(url: url)
        if pages > 0 {
            canvas.compositor.hasPDF = true
            canvas.wakeDisplayLink()
        }
    }
}
