import UIKit
import SFModel
import SFMetalRenderer
import SFInkCanvas
import SFStorage
import CSampiFolioCore

/// Owns the single-window secondary engine, canvas, overlay, divider, and header bar
/// for side-by-side Split Compare mode, preserving strict teardown order (C2/H4).
final class WorkspaceSplitCompareController {
    let compareContainer = UIView()
    let compareDivider = CompareDividerView()
    let compareHeader = CompareHeaderBar()
    let compareOverlayView = CanvasOverlayLayerView()

    private(set) var compareEngine: OpaquePointer?
    private(set) var compareCanvasView: CanvasMetalView?
    private(set) var compareNotebookId: String?
    private(set) var comparePageOverlay = PageOverlay()
    private var compareUndoCoordinator: SFWorkspaceUndoCoordinator?
    private var compareOverlayRevision = UUID()
    private var cardsReady = false {
        didSet { compareHeader.canCopyCards = cardsReady }
    }
    private var compareFraction: CGFloat = 0.5
    private var compareLeadingConstraint: NSLayoutConstraint?
    private var dividerLeadingConstraint: NSLayoutConstraint?

    var onStateChanged: (() -> Void)?
    var onCopyCardsRequested: (([OverlayCard]) -> Void)?
    var blobStore: SFMediaBlobStore?

    var isOpen: Bool { compareEngine != nil }

    func isOpen(notebookId: String) -> Bool {
        compareEngine != nil && compareNotebookId == notebookId
    }

    func attach(to hostView: UIView, layoutChanged: @escaping () -> Void) {
        compareContainer.translatesAutoresizingMaskIntoConstraints = false
        compareContainer.clipsToBounds = true
        compareContainer.isHidden = true
        hostView.addSubview(compareContainer)

        compareOverlayView.translatesAutoresizingMaskIntoConstraints = false
        compareOverlayView.isUserInteractionEnabled = false
        compareContainer.addSubview(compareOverlayView)

        compareDivider.translatesAutoresizingMaskIntoConstraints = false
        compareDivider.isHidden = true
        compareDivider.onDragDelta = { [weak self, weak hostView] dx in
            guard let self = self, let hostView = hostView, hostView.bounds.width > 1 else { return }
            self.compareFraction = max(0.28, min(0.72, self.compareFraction + dx / hostView.bounds.width))
            layoutChanged()
            hostView.layoutIfNeeded()
        }
        hostView.addSubview(compareDivider)

        compareHeader.isHidden = true
        compareHeader.onClose = { [weak self] in self?.close() }
        compareHeader.onCopyCardsToMain = { [weak self] in
            guard let self = self else { return }
            guard self.cardsReady else { return }
            self.onCopyCardsRequested?(self.comparePageOverlay.cards)
        }
        hostView.addSubview(compareHeader)

        let cLead = compareContainer.leadingAnchor.constraint(equalTo: hostView.leadingAnchor)
        let dLead = compareDivider.leadingAnchor.constraint(equalTo: hostView.leadingAnchor)
        compareLeadingConstraint = cLead
        dividerLeadingConstraint = dLead

        NSLayoutConstraint.activate([
            cLead,
            compareContainer.topAnchor.constraint(equalTo: hostView.topAnchor),
            compareContainer.bottomAnchor.constraint(equalTo: hostView.bottomAnchor),
            compareContainer.trailingAnchor.constraint(equalTo: hostView.trailingAnchor),

            compareOverlayView.topAnchor.constraint(equalTo: compareContainer.topAnchor),
            compareOverlayView.bottomAnchor.constraint(equalTo: compareContainer.bottomAnchor),
            compareOverlayView.leadingAnchor.constraint(equalTo: compareContainer.leadingAnchor),
            compareOverlayView.trailingAnchor.constraint(equalTo: compareContainer.trailingAnchor),

            dLead,
            compareDivider.topAnchor.constraint(equalTo: hostView.topAnchor),
            compareDivider.bottomAnchor.constraint(equalTo: hostView.bottomAnchor),
            compareDivider.widthAnchor.constraint(equalToConstant: 24),

            compareHeader.topAnchor.constraint(equalTo: hostView.safeAreaLayoutGuide.topAnchor, constant: 60),
            compareHeader.centerXAnchor.constraint(equalTo: compareContainer.centerXAnchor)
        ])
    }

    func layout(
        in hostView: UIView,
        primaryTrailing: NSLayoutConstraint?,
        overlayTrailing: NSLayoutConstraint?
    ) {
        let isSplit = (compareEngine != nil) && !compareContainer.isHidden
        guard isSplit, hostView.bounds.width > 0 else {
            primaryTrailing?.constant = 0
            overlayTrailing?.constant = 0
            return
        }
        let dividerW: CGFloat = 24
        let splitX = (hostView.bounds.width * compareFraction).rounded()
        primaryTrailing?.constant = -(hostView.bounds.width - splitX)
        overlayTrailing?.constant = -(hostView.bounds.width - splitX)
        dividerLeadingConstraint?.constant = splitX - dividerW * 0.5
        compareLeadingConstraint?.constant = splitX
        if let cCanvas = compareCanvasView {
            compareOverlayView.position(worldToScreen: cCanvas.physics.worldToScreen, scale: cCanvas.physics.scale)
        }
    }

    func open(
        notebook meta: SFNotebookMeta,
        metalContext: MetalContext?,
        primaryCanvas: CanvasMetalView?,
        engineConfig: SFEngineConfig,
        walStore: WALNotebookStore,
        library: NotebookLibraryStore,
        brush: SFBrushState,
        in hostView: UIView,
        bringChromeToFront: () -> Void,
        layoutNow: () -> Void,
        onError: (String) -> Void,
        onToast: (String) -> Void
    ) {
        guard let ctx = metalContext else {
            onError("Metal 3 不可用，无法开启分屏对照。")
            return
        }
        // Release idle ONNX session & non-current PDF tiles before allocating a second engine/pool.
        MemoryBudgetCoordinator.prepareForHeavyOperation(
            canvas: primaryCanvas,
            keepPageIndex: Int(primaryCanvas?.currentPageIndex ?? 0)
        )

        close(notify: false)
        guard let eng = sf_engine_create(engineConfig) else {
            onError("无法初始化对照引擎。")
            return
        }
        guard walStore.openNotebook(engine: eng, notebookId: meta.id) else {
            sf_engine_destroy(eng)
            onError("无法打开对照笔记本。")
            return
        }
        guard let cCanvas = CanvasMetalView(frame: compareContainer.bounds, engine: eng, context: ctx) else {
            _ = sf_wal_flush_interactive(eng)
            sf_engine_destroy(eng)
            onError("无法创建对照画布。")
            return
        }
        compareEngine = eng
        compareNotebookId = meta.id
        compareCanvasView = cCanvas
        compareUndoCoordinator = SFWorkspaceUndoCoordinator(backend: SFWorkspaceUndoBackend(
            inkPushSeq: { [weak self] in guard let engine = self?.compareEngine else { return 0 }; return sf_engine_undo_push_seq(engine) },
            undoInk: { [weak self] in guard let engine = self?.compareEngine else { return false }; return sf_engine_undo(engine) },
            redoInk: { [weak self] in guard let engine = self?.compareEngine else { return false }; return sf_engine_redo(engine) },
            canUndoInk: { [weak self] in guard let engine = self?.compareEngine else { return false }; return sf_engine_can_undo(engine) },
            applyOverlay: { _, _, completion in completion(false) },
            wakeCanvas: { [weak self] in self?.compareCanvasView?.wakeDisplayLink() }, onStateChanged: {}
        ))
        cCanvas.onFrameRendered = { [weak self] in self?.compareUndoCoordinator?.syncInkMutationIfCommitted() }
        cCanvas.onRequestUndoRedo = { [weak self] undo in
            if undo { self?.compareUndoCoordinator?.undo { _ in } }
            else { self?.compareUndoCoordinator?.redo { _ in } }
        }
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

        compareHeader.onPrevPage = { [weak self] in
            guard let self = self, let c = self.compareCanvasView else { return }
            self.switchPage(to: Int(c.currentPageIndex) - 1, library: library)
        }
        compareHeader.onNextPage = { [weak self] in
            guard let self = self, let c = self.compareCanvasView else { return }
            self.switchPage(to: Int(c.currentPageIndex) + 1, library: library)
        }

        compareContainer.isHidden = false
        compareDivider.isHidden = false
        compareHeader.isHidden = false
        hostView.bringSubviewToFront(compareDivider)
        hostView.bringSubviewToFront(compareHeader)
        bringChromeToFront()
        layoutNow()
        switchPage(to: 0, library: library)
        onStateChanged?()
        onToast("已开启分屏对照：\(meta.title)")
    }

    func close(notify: Bool = true) {
        tearDown()
        compareContainer.isHidden = true
        compareDivider.isHidden = true
        compareHeader.isHidden = true
        if notify { onStateChanged?() }
    }

    /// Strict C2/H4 teardown order: stop CADisplayLink and async bake callbacks
    /// before flushing and destroying the Rust engine handle.
    func tearDown() {
        compareOverlayRevision = UUID()
        cardsReady = false
        compareCanvasView?.tearDown()
        compareUndoCoordinator = nil
        compareCanvasView?.removeFromSuperview()
        compareCanvasView = nil
        if let eng = compareEngine {
            _ = sf_wal_flush_interactive(eng)
            sf_engine_destroy(eng)
        }
        compareEngine = nil
        compareNotebookId = nil
        comparePageOverlay = PageOverlay()
        compareOverlayView.display([])
    }

    @discardableResult
    func flushWAL(using walStore: WALNotebookStore) -> Bool {
        guard let eng = compareEngine else { return true }
        return walStore.flush(engine: eng)
    }

    func handleMemoryWarning() {
        compareCanvasView?.handleMemoryWarning()
    }

    func applyBrush(_ brush: SFBrushState) {
        compareCanvasView?.applyBrush(brush)
    }

    func switchPage(to idx: Int, library: NotebookLibraryStore) {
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
        cardsReady = false
        comparePageOverlay = PageOverlay()
        compareOverlayView.display([])
        cCanvas.compositor.formulas = []
        cCanvas.applyUnderInkCards([])
        cCanvas.wakeDisplayLink()
        let res = sf_engine_page_overlay(eng, page)
        defer { sf_string_free(res.ptr) }
        guard res.ok, let ptr = res.ptr else { return }
        let raw = String(cString: ptr)
        DispatchQueue.global(qos: .userInitiated).async {
            let decoded = raw == "{}" ? PageOverlay() : (try? JSONDecoder().decode(PageOverlay.self, from: Data(raw.utf8)))
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.compareOverlayRevision == rev, let decoded, decoded.valid else { return }
                self.comparePageOverlay = decoded
                self.cardsReady = true
                self.compareCanvasView?.compositor.formulas = decoded.cards.compactMap {
                    if case .formula(let item) = $0 { return item }
                    return nil
                }
                self.compareCanvasView?.applyUnderInkCards(decoded.cards.compactMap { $0.underInkCard(blobStore: self.blobStore) })
                self.compareOverlayView.display(decoded.cards)
                if let c = self.compareCanvasView {
                    self.compareOverlayView.position(worldToScreen: c.physics.worldToScreen, scale: c.physics.scale)
                    c.wakeDisplayLink()
                }
            }
        }
    }
}
