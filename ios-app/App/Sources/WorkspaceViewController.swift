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
import SFPythonFeature
import CSampiFolioCore

/// Pure UIKit main workspace stage (ZERO SwiftUI).
/// Full Android feature parity: 15 tools, offline GeoGebra floating window, LaTeX editor,
/// Rust math workbench + plotter, multi-notebook shelf, .mathnote v2 I/O, WebDAV,
/// Problem Bank, LAN Collab, Vision OCR, SSE AI Tutor, Study Tape, Spotlight, Timer, Scratchpad.
enum PresentationContentSource: String, CaseIterable {
    case canvasOnly = "纯净画布"
    case mirrorWorkspace = "与我同屏"
    case splitClean = "纯净分屏（Slidev + 画布）"
    case slidevFullscreen = "仅投 Slidev 全屏"
    case geogebraFullscreen = "仅投 GeoGebra 全屏"
    case browserFullscreen = "仅投内置浏览器"
    case countdown = "练习倒计时"
}

enum ProjectionCommand {
    case source(PresentationContentSource), output(PresentationOutputMode), fit(Int)
    case countdown(Int), countdownBackdrop(Bool)
}

enum PresentationOutputMode: Int {
    case live = 0
    case frozen = 1
    case black = 2
}

final class WorkspaceViewController: UIViewController, UIDocumentPickerDelegate, UIColorPickerViewControllerDelegate, UIDropInteractionDelegate, UIGestureRecognizerDelegate {
    private static var scheduledStartupGC = false
    private static let workspaces = NSHashTable<WorkspaceViewController>.weakObjects()
    private static func isOpen(_ id: String) -> Bool {
        workspaces.allObjects.contains {
            ($0.engine != nil && $0.activeNotebookId == id)
                || $0.splitCompare.isOpen(notebookId: id)
        }
    }
    static weak var presentationSource: WorkspaceViewController?
    var presentationCanvas: CanvasMetalView? { canvasView }
    var presentationCards: [OverlayCard] { overlayStore.current.cards }
    private(set) var presentationRevision = UUID()
    private(set) var presentationMode: PresentationOutputMode = .live
    private(set) var presentationContentSource: PresentationContentSource = .canvasOnly
    private(set) var countdownUsesFrozenFrame = false
    var projectedSeconds: Int { timerPill.countdownRemaining ?? 0 }
    var projectionSplitRatio: CGFloat { 0.45 }
    var projectedSlides: WKWebView? {
        guard didConfigureSlidev, slidevSession.state.displayMode != .closed,
              slidevSession.state.currentURL != nil, let web = slidevSession.webView,
              web.url != nil, !web.isLoading else { return nil }
        return web
    }
    var projectedGeometry: WKWebView? { geoWindowView?.projectionWebView }
    var projectedBrowser: WKWebView? { browserWindowView?.projectionWebView }
    var projectedWebContentRevision: UInt64 {
        switch presentationContentSource {
        case .slidevFullscreen, .splitClean:
            return slidevSession.contentRevision
        case .geogebraFullscreen:
            return geoWindowView?.contentRevision ?? 0
        case .browserFullscreen:
            return browserWindowView?.contentRevision ?? 0
        default:
            return 0
        }
    }

    struct GeoGebraCardOrigin: Equatable {
        let notebookId: String
        let pageId: String
        let cardId: String
    }

    struct SFSlidevCaptureOrigin: Equatable {
        let workspaceId: String
        let notebookId: String
        let pageId: String
        let overlayRevision: UUID
        let slideURL: URL?
        let slideIndex: Int

        func matches(
            workspaceId: String,
            notebookId: String,
            pageId: String,
            overlayRevision: UUID,
            slideURL: URL?,
            slideIndex: Int
        ) -> Bool {
            self.workspaceId == workspaceId
                && self.notebookId == notebookId
                && self.pageId == pageId
                && self.overlayRevision == overlayRevision
                && self.slideURL == slideURL
                && self.slideIndex == slideIndex
        }
    }

    /// Re-evaluates whether an in-place Python card update can apply to the current page
    /// without relying on the global `presentationRevision` (which rotates on every save).
    static func resolvePythonCardUpdateTarget(
        originNotebookId: String,
        currentNotebookId: String,
        originPageId: String,
        currentPageId: String,
        targetCardID: String,
        expectedCard: OverlayCard,
        cards: [OverlayCard]
    ) -> Int? {
        guard originNotebookId == currentNotebookId,
              originPageId == currentPageId,
              let liveIndex = cards.firstIndex(where: { $0.cardID == targetCardID }),
              cards[liveIndex] == expectedCard else {
            return nil
        }
        return liveIndex
    }

    private var editingGeoGebraOrigin: GeoGebraCardOrigin?

    @objc private func syncExternalDisplay(_ notification: Notification? = nil) {
        onboardingCoordinator.relayoutIfVisible()
        topLeftPill.updateProjectionActive(PresentationSceneDelegate.hasConnectedExternalDisplay)
    }


    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        DispatchQueue.main.async { [weak self] in self?.onboardingCoordinator.presentInitialTourIfNeeded() }
        Self.presentationSource = self
        syncExternalDisplay()
        syncBrushControls()
        updateRightQuickTools()
        view.setNeedsLayout()
        if !isEditingTextInput() {
            becomeFirstResponder()
        }
    }

    private var engine: OpaquePointer?
    private var metalContext: MetalContext?
    private var canvasView: CanvasMetalView?
    private let overlayView = CanvasOverlayLayerView()
    private let clipboard = SFCanvasClipboard.shared
    private lazy var canvasEditMenu = UIEditMenuInteraction(delegate: self)
    private lazy var canvasLongPress = Self.makeCanvasLongPress(target: self)
    private var canvasMenu: UIMenu?
    private var imagePlacement: (point: CGPoint, revision: UUID)?
    private var canPaste: Bool { clipboard.canPaste }
    private var canvasTrailingConstraint: NSLayoutConstraint?
    private var overlayTrailingConstraint: NSLayoutConstraint?
    private var canvasLeadingConstraint: NSLayoutConstraint?
    private var overlayLeadingConstraint: NSLayoutConstraint?
    private var chromeLeadingConstraint: NSLayoutConstraint?
    private var hudLeadingConstraint: NSLayoutConstraint?
    private var brushBottomConstraint: NSLayoutConstraint?
    private var brushLeadingConstraint: NSLayoutConstraint?
    private var topLeftTopHiddenConstraint: NSLayoutConstraint?
    private var topLeftTopShownConstraint: NSLayoutConstraint?
    private var topRightTopHiddenConstraint: NSLayoutConstraint?
    private var topRightTopShownConstraint: NSLayoutConstraint?
    private var focusExitTopHiddenConstraint: NSLayoutConstraint?
    private var focusExitTopShownConstraint: NSLayoutConstraint?
    private var timerTrailingFreeConstraint: NSLayoutConstraint?
    private var timerTrailingBesidePanelConstraint: NSLayoutConstraint?
    private var sidebarWidth: CGFloat = 0
    private var topInsetOffset: CGFloat = 0

    override var prefersStatusBarHidden: Bool {
        AppSettingsViewController.isStatusBarHiddenPreferred()
    }

    override var preferredStatusBarUpdateAnimation: UIStatusBarAnimation { .fade }

    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge { [.top, .bottom] }

    // Extracted thin coordinators (keep WorkspaceViewController focused on orchestration)
    private let overlayStore = WorkspaceOverlayStore()
    private let splitCompare = WorkspaceSplitCompareController()
    private let exportCoordinator = WorkspaceExportCoordinator()
    private lazy var router = WorkspacePresentationRouter(host: self, sidePanel: sidePanel)
    private lazy var floatingWindows = FloatingWindowCoordinator(
        workspaceId: view.window?.windowScene?.session.persistentIdentifier ?? "workspace-\(activeNotebookId)",
        host: self,
        containerView: view
    )
    private let floatingHostLayer = UIView()
    private let perfHUD = PerformanceHUDView()
    #if DEBUG
    private var inkFeelDebugPanel: InkFeelDebugPanelView?
    #endif
    private var showPerfHUD: Bool {
        get { UserDefaults.standard.bool(forKey: "sf.debug.showPerfHUD") }
        set { UserDefaults.standard.set(newValue, forKey: "sf.debug.showPerfHUD") }
    }

    private let timerPill = ClassroomTimerPillView()
    private let spotlight = SpotlightOverlayView()
    private let topLeftPill = WorkspaceTopLeftPill()
    private let topRightPill = WorkspaceTopRightPill()
    private let pagePill = WorkspacePagePill()
    private let focusExitPill = SFFloatingPillView(axis: .horizontal)
    private let brushWheel = BrushQuickWheelView()
    private lazy var brushBar = BrushFloatingBarView(workspaceId: floatingWindows.workspaceId)
    private var brushConfigObserver: NSObjectProtocol?
    private var inkPaletteObserver: NSObjectProtocol?
    private var quickToolsObserver: NSObjectProtocol?
    private var statusBarObserver: NSObjectProtocol?
    private var bgObserver: NSObjectProtocol?
    private var viewerQualityObserver: NSObjectProtocol?
    private var trashObserver: NSObjectProtocol?
    private var foregroundObserver: NSObjectProtocol?
    private var paperDarkObserver: NSObjectProtocol?
    private weak var undoToastView: UIView?
    private let quickWheel = QuickActionWheelView()
    private lazy var quickBar = QuickToolsBarView(workspaceId: floatingWindows.workspaceId)
    private let quickCollapsedTab = SFQuickToolsCollapsedTabView()
    private var quickToolsManuallyCollapsed = false
    private var compactWheelState: (brush: Bool, quick: Bool)?
    private var pendingWritingAutoCollapse = false
    private var ggbImportRequest = UUID()
    private var activeBrushSlotID: String?
    private var lastWritingBrushTool: SFToolType = .pen
    private var lastWritingBrushNib: SFPenNibStyle = .fountain
    private let sidePanel = SideDockedPanelHostView()
    private let bookshelfDrawer = BookshelfDrawerView()
    private let dock = MovableToolDockView()
    private lazy var onboardingCoordinator = SFOnboardingCoordinator(workspace: self)
    private var observedAlignments = 0

    override func present(_ viewControllerToPresent: UIViewController, animated flag: Bool,
                          completion: (() -> Void)? = nil) {
        onboardingCoordinator.dismissActiveTip()
        super.present(viewControllerToPresent, animated: flag, completion: completion)
    }

    private let walStore = WALNotebookStore()
    private let library = NotebookLibraryStore()
    private lazy var blobStore = SFMediaBlobStore(rootURL: library.rootURL)
    private lazy var trashStore = TrashStore(rootURL: library.rootURL)
    private lazy var syncCoordinator = SFWebDavSyncCoordinator(rootURL: library.rootURL)
    /// 本地免费小助理（V31），由工厂按编译环境创建；老系统自动降级。
    private lazy var localAssistant: LocalAssistantService = SFLocalAssistantFactory.makeDefault()
    /// 本地 OCR 识别器（Apple Vision，本地识别），桥接到题库表单的「识别图片文字」。
    private let ocrEngine = LocalVisionOCREngine()
    private lazy var ocrRecognizer: LocalOCRRecognizer = { [weak self] data in
        guard let self, let image = UIImage(data: data), let cgImage = image.cgImage else { return nil }
        return await withCheckedContinuation { continuation in
            self.ocrEngine.recognizeText(in: cgImage) { result in
                continuation.resume(returning: try? result.get())
            }
        }
    }
    private var pageSummaryTask: Task<Void, Never>?
    private var pageSummaryGeneration = 0
    private var brush = SFBrushState()
    private var paperStyle: SFPaperStyle = .grid
    private var paperTheme: SFPaperTheme = .warmIvory
    private var paperOpacity: UInt8 = 100
    private var canvasMode: SFCanvasMode = .a4Paged
    private var activeNotebookId = "default-ipad-notebook"
    private var selectionGeneration: UInt64 = 0
    private var pageOverlay: PageOverlay { overlayStore.current }
    private var overlayRevision: UUID { overlayStore.revision }
    private var overlayReadable: Bool { overlayStore.isReadable }
    private var density: Float {
        UserDefaults.standard.object(forKey: "sf.paper.density.\(activeNotebookId)") as? Float ?? 1
    }
    private let collaboration = CollabRoomViewController()
    private lazy var roomSync = RoomSync(collaboration)
    private var webPageRevision: UInt64 = 0
    private var webSnapshotWork: DispatchWorkItem?
    private var webLiveFlushWork: DispatchWorkItem?
    private var pendingWebStrokeSeq: UInt64?
    private var pendingWebStrokeTool: SFToolType = .pen
    private var pendingWebStrokePoints: [[Double]] = []
    private var pendingWebLaserPoints: [[Double]] = []
    private let deviceID = UIDevice.current.identifierForVendor ?? UUID()

    private var focusMode = false
    private var currentPageCount = 1
    private var isAddingPage = false
    private var lastSwipeNewPageTime: CFTimeInterval = 0
    private lazy var thumbnailService = PageThumbnailService(blobStore: blobStore)
    private weak var activeReferenceShelf: ReferenceShelfViewController?
    private weak var activeProblemBank: ProblemBankViewController?
    private weak var activeResourceCenter: ResourceCenterViewController?
    private enum Pick { case mathnote, pdf, refPDF, video, image, ggb }
    private var picking: Pick = .pdf
    private lazy var undoCoordinator = SFWorkspaceUndoCoordinator(backend: SFWorkspaceUndoBackend(
        inkPushSeq: { [weak self] in guard let engine = self?.engine else { return 0 }; return sf_engine_undo_push_seq(engine) },
        undoInk: { [weak self] in guard let engine = self?.engine else { return false }; return sf_engine_undo(engine) },
        redoInk: { [weak self] in guard let engine = self?.engine else { return false }; return sf_engine_redo(engine) },
        canUndoInk: { [weak self] in guard let engine = self?.engine else { return false }; return sf_engine_can_undo(engine) },
        applyOverlay: { [weak self] page, index, completion in
            guard let self else { completion(false); return }
            self.store(page, at: index, recordUndo: false, completion: completion)
        },
        wakeCanvas: { [weak self] in self?.canvasView?.wakeDisplayLink() },
        onStateChanged: { [weak self] in self?.syncUndoRedoState() }
    ))
    private var pythonWindowID: SFFloatingWindowID {
        SFFloatingWindowID(workspaceId: floatingWindows.workspaceId, kind: .python)
    }
    private var pythonExpanded: Bool { floatingWindows.entries[pythonWindowID]?.record.mode == .expanded }
    private var browserWindowID: SFFloatingWindowID {
        SFFloatingWindowID(workspaceId: floatingWindows.workspaceId, kind: .browser)
    }
    private var browserExpanded: Bool { floatingWindows.entries[browserWindowID]?.record.mode == .expanded }
    private var geoWindowID: SFFloatingWindowID {
        SFFloatingWindowID(workspaceId: floatingWindows.workspaceId, kind: .geogebra)
    }
    private var geoExpanded: Bool { floatingWindows.entries[geoWindowID]?.record.mode == .expanded }
    private var scratchpadWindowID: SFFloatingWindowID {
        SFFloatingWindowID(workspaceId: floatingWindows.workspaceId, kind: .scratchpad)
    }
    private var scratchpadExpanded: Bool { floatingWindows.entries[scratchpadWindowID]?.record.mode == .expanded }
    private var slidevWindowID: SFFloatingWindowID {
        SFFloatingWindowID(workspaceId: floatingWindows.workspaceId, kind: .slidev)
    }
    private var slidevExpanded: Bool {
        slidevSession.state.displayMode == .float
    }
    private lazy var slidevSession = SFSlidevSession()
    private var lastSlidevState: SFSlidevSessionState?
    private let slidevHeaderBar = SFSlidevHeaderBar()
    private let slidevStageView = SFSlidevStageView()
    private var slidevHostVC: UIViewController?
    private var didConfigureSlidev = false
    private weak var geoWindowView: GeoGebraWindowView?
    private weak var browserWindowView: FloatingBrowserWindowView?
    private var autoBackupTimer: Timer?
    private var isAutoBackupRunning = false
    private var didWireRoomSync = false

    @objc private func refreshNoteFonts() {
        thumbnailService.clearAll()
        overlayView.refreshTextFonts()
        splitCompare.compareOverlayView.refreshTextFonts()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        NotificationCenter.default.addObserver(self, selector: #selector(refreshNoteFonts), name: .sfFontAvailabilityChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(syncExternalDisplay(_:)),
                                               name: .sfExternalDisplayConnectionChanged, object: nil)
        topLeftPill.projectionMenuProvider = { [weak self] in self?.makeProjectionMenu() ?? UIMenu() }
        view.backgroundColor = SFDesignTokens.workspace
        SFOnboardingStore.shared.migrate(existing: library.hasSavedCatalog)
        let books = library.loadNotebooks().filter { !trashStore.isNotebookTrashed($0.id) }
        let last = UserDefaults.standard.string(forKey: "sf.lastNotebook")
        let available = books.filter { !Self.isOpen($0.id) }
        activeNotebookId = (available.first { $0.id == last } ?? available.first
            ?? library.createNotebook(title: "新窗口笔记")).id
        _ = trashStore.purgeExpiredItems(library: library)
        // A failed overlay transaction may leave shared content-addressed blobs.
        // Sweep once per launch, after recovery, with the normal grace period.
        if !Self.scheduledStartupGC {
            Self.scheduledStartupGC = true
            let root = library.rootURL
            let store = blobStore
            DispatchQueue.global(qos: .utility).async {
                _ = SFMediaBlobGC.collectGarbage(rootURL: root, blobStore: store)
            }
        }
        Self.workspaces.add(self)
        setupEngineAndCanvas()
        view.addInteraction(canvasEditMenu)
        view.addGestureRecognizer(canvasLongPress)
        bindGuides()
        setupFloatingChrome()
        configureAutoBackupTimer()
        bookshelfDrawer.trashCount = trashStore.activeCount()
        trashObserver = NotificationCenter.default.addObserver(
            forName: .sfTrashDidChange,
            object: trashStore,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.refreshNotebookLists()
        }
        foregroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            _ = self.trashStore.purgeExpiredItems(library: self.library)
            self.bookshelfDrawer.trashCount = self.trashStore.activeCount()
        }
        viewerQualityObserver = NotificationCenter.default.addObserver(
            forName: .sfCollabViewerQualityDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self, self.roomSync.hosting, self.roomSync.webViewerCount > 0 else { return }
            self.scheduleWebPageSnapshot(delay: 0.02)
        }
        view.addInteraction(UIDropInteraction(delegate: self))
        switchPage(to: 0)
        refreshNotebookLists()
    }

    deinit {
        // C2 & H4 teardown order: stop CADisplayLink and async Metal bake callbacks
        // BEFORE flushing and destroying the Rust engine handles.
        autoBackupTimer?.invalidate()
        autoBackupTimer = nil
        if let brushConfigObserver { NotificationCenter.default.removeObserver(brushConfigObserver) }
        if let inkPaletteObserver { NotificationCenter.default.removeObserver(inkPaletteObserver) }
        if let quickToolsObserver { NotificationCenter.default.removeObserver(quickToolsObserver) }
        if let statusBarObserver { NotificationCenter.default.removeObserver(statusBarObserver) }
        if let bgObserver { NotificationCenter.default.removeObserver(bgObserver) }
        if let viewerQualityObserver { NotificationCenter.default.removeObserver(viewerQualityObserver) }
        if let trashObserver { NotificationCenter.default.removeObserver(trashObserver) }
        if let foregroundObserver { NotificationCenter.default.removeObserver(foregroundObserver) }
        if let paperDarkObserver { NotificationCenter.default.removeObserver(paperDarkObserver) }
        splitCompare.tearDown()
        canvasView?.tearDown()
        if let engine = engine {
            _ = sf_wal_flush_interactive(engine)
            sf_engine_destroy(engine)
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let safe = view.safeAreaLayoutGuide.layoutFrame
        let isCompact = safe.width < 800
        topLeftPill.updateCompact(isCompact: isCompact)
        topRightPill.updateCompact(isCompact: isCompact)

        // Reserve corner space only for the currently active brush control layout.
        let useWheel = SFBrushControlPreferences.layout() == .quarterWheel
        let showWheel = useWheel && !brushWheel.isHidden && !focusMode
        let showBar = !useWheel && !brushBar.isHidden && !focusMode
        let topLeftReserve: CGFloat = !focusMode
            ? ((topLeftPill.isCollapsedToCircle ? 50 : topLeftPill.bounds.width) + 12)
            : 0
        let topRightReserve: CGFloat = !focusMode ? topRightPill.bounds.width + 12 : 0
        let availableWidth = safe.width
        let pillWidth = pagePill.bounds.width > 0 ? pagePill.bounds.width : WorkspacePagePill.collapsedMinWidth
        let pillHeight = pagePill.bounds.height > 0 ? pagePill.bounds.height : WorkspacePagePill.standardHeight
        brushWheel.updateScale(maxAvailableSize: CGSize(width: max(120, availableWidth - pillWidth - 16), height: max(120, safe.height - 64)))
        quickWheel.updateScale(maxAvailableSize: CGSize(width: max(100, availableWidth - 48), height: max(200, safe.height - 96)))
        let brushRadius = brushWheel.effectiveRadius
        let shortWindow = safe.height < 420
        if shortWindow {
            if compactWheelState == nil {
                compactWheelState = (brushWheel.isExpanded, quickWheel.isExpanded)
            }
            if brushWheel.isExpanded { brushWheel.setExpanded(false) }
            if quickWheel.isExpanded {
                quickWheel.setExpanded(false, animated: false)
                updateRightQuickTools()
            }
        } else if let previous = compactWheelState {
            compactWheelState = nil
            if previous.brush && useWheel { brushWheel.setExpanded(true, animated: false) }
            if previous.quick && !quickToolsManuallyCollapsed { quickWheel.setExpanded(true, animated: false) }
            updateRightQuickTools()
        }
        if brushBottomConstraint?.constant != 0 { brushBottomConstraint?.constant = 0 }
        let bottomLeftReserve: CGFloat = showWheel ? (brushWheel.isExpanded ? brushRadius : 68) : 0
        let bottomRightReserve: CGFloat = !focusMode ? (pillWidth + 24) : 0
        let topBarHidden = AppSettingsViewController.isStatusBarHiddenPreferred()
        let dockTopY = topBarHidden ? view.bounds.minY : safe.minY - 6
        let topClearance: CGFloat = 58
        let rightLayout = SFQuickToolsPreferences.layout()
        let temporarilySuppressed = focusMode || sidePanel.isShowing
        var effectiveRightClearance: CGFloat = 0
        if rightLayout == .bar && !temporarilySuppressed && !quickToolsManuallyCollapsed {
            let fits = quickBar.fit(
                in: CGRect(x: safe.minX, y: safe.minY, width: max(0, safe.width), height: safe.height),
                avoidTop: topClearance,
                avoidBottom: max(56, pillHeight + 24)
            )
            quickBar.isHidden = !fits
            quickCollapsedTab.isHidden = fits
            effectiveRightClearance = fits ? (SFQuickWheelGeometry.barWidth + SFQuickWheelGeometry.barRightMargin) : 42
        } else if !temporarilySuppressed && rightLayout == .wheel {
            effectiveRightClearance = quickWheel.isExpanded && !quickToolsManuallyCollapsed ? quickWheel.effectiveRadius : 42
        } else if !temporarilySuppressed && rightLayout == .bar {
            effectiveRightClearance = 42
        }
        if showBar {
            brushBar.fit(in: safe, avoidTop: focusMode ? 0 : topClearance, avoidRight: effectiveRightClearance,
                         avoidBottomRight: focusMode ? .zero : CGSize(width: pillWidth + 24, height: max(56, pillHeight + 24)))
        }
        dock.fit(
            in: CGRect(x: safe.minX, y: dockTopY, width: max(0, safe.width), height: max(0, view.bounds.maxY - dockTopY - view.safeAreaInsets.bottom)),
            avoidTopLeft: topLeftReserve,
            avoidTopRight: topRightReserve,
            avoidBottomLeft: bottomLeftReserve,
            avoidBottomRight: bottomRightReserve,
            topOffset: topClearance,
            rightClearance: effectiveRightClearance,
            rightPanelOpen: false
        )
        if !perfHUD.isHidden {
            let anchor = CGPoint(x: view.bounds.minX + sidebarWidth + 10,
                                 y: max(0, focusMode ? 0 : topLeftPill.frame.maxY) + 6)
            perfHUD.position(from: anchor, within: view.bounds, avoiding: dock.isHidden ? .null : dock.frame)
        }

        floatingWindows.relayoutAll()
        onboardingCoordinator.relayoutIfVisible()
        layoutSplitPanes()
        syncOverlayCards()
    }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        canvasView?.handleMemoryWarning()
        splitCompare.handleMemoryWarning()
        NotebookCoverThumbnailView.clearCache()
        blobStore.purgeMemoryCache()
        FormulaRecognitionService.shared.releaseMemory()
    }

    @discardableResult
    func flushWAL() -> Bool {
        var ok = true
        if let engine = engine {
            ok = walStore.flush(engine: engine)
        }
        ok = splitCompare.flushWAL(using: walStore) && ok
        floatingWindows.saveAllRecords()
        if !ok {
            NSLog("WorkspaceViewController: flushWAL failed for notebook=%@", activeNotebookId)
            if viewIfLoaded?.window != nil && view.window?.windowScene?.activationState == .foregroundActive {
                report("笔记保存失败，请检查存储空间")
            }
        }
        return ok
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
        _ = undoCoordinator
        if let eng = eng {
            guard walStore.openNotebook(engine: eng, notebookId: activeNotebookId) else {
                sf_engine_destroy(eng)
                engine = nil
                DispatchQueue.main.async { [weak self] in self?.report("无法打开笔记") }
                return
            }
            sf_engine_set_lasso_mode(eng, SFDockPreferences.lassoMode())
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
        canvas.newPageAccent = SFDesignTokens.brandAccent
        self.canvasView = canvas
        overlayView.pencilForwardTarget = canvas
        spotlight.pencilForwardTarget = canvas
        canvas.translatesAutoresizingMaskIntoConstraints = false
        UserDefaults.standard.register(defaults: ["sf.input.pencilOnly": true])
        let pencilOnly = UserDefaults.standard.bool(forKey: "sf.input.pencilOnly")
        canvas.pencilOnlyMode = pencilOnly
        overlayView.fingerObjectEditingEnabled = pencilOnly
        canvas.canSwipePage = { [weak self] delta in
            guard let self, let eng = self.engine, self.canvasMode == .a4Paged else { return false }
            let count = max(1, Int(sf_engine_page_count(eng)))
            let target = Int(self.canvasView?.currentPageIndex ?? 0) + delta
            if delta == 1 {
                return target >= 0 && target <= count
            }
            return target >= 0 && target < count
        }
        canvas.isOnLastPageForSwipeNew = { [weak self] in
            guard let self, let eng = self.engine, self.canvasMode == .a4Paged else { return false }
            let count = max(1, Int(sf_engine_page_count(eng)))
            return Int(self.canvasView?.currentPageIndex ?? 0) >= count - 1
        }
        canvas.onPageSwipeRequested = { [weak self] delta in
            guard let self, let eng = self.engine, let cv = self.canvasView else { return }
            let count = max(1, Int(sf_engine_page_count(eng)))
            let target = Int(cv.currentPageIndex) + delta
            if delta == 1 && target >= count && self.canvasMode == .a4Paged {
                let now = CACurrentMediaTime()
                guard now - self.lastSwipeNewPageTime >= 0.45 else { return }
                self.lastSwipeNewPageTime = now
                self.addNewPage()
                self.showToast("已新建第 \(count + 1) 页")
                return
            }
            guard target >= 0 && target < count else { return }
            self.switchPage(to: target)
        }
        canvas.applyBrush(brush)

        // Zero-thrash zoom label update (only updates when integer percentage changes)
        canvas.onFrameRendered = { [weak self] in
            guard let self else { return }
            self.onboardingCoordinator.flushStrokeEvents()
            self.undoCoordinator.syncInkMutationIfCommitted()
            self.perfHUD.recordRenderedFrame()
            if !self.spotlight.isHidden, self.spotlight.isFollowingPencil, !self.spotlight.isPinnedState,
               let c = self.canvasView, c.hasActivePencilPoint {
                let pt = c.convert(c.latestPencilScreenPoint, to: self.spotlight)
                self.spotlight.updatePencilLocation(pt)
            }
        }
        canvas.onCameraChanged = { [weak self] in
            guard let self = self else { return }
            self.dismissCanvasMenu()
            self.syncOverlayCards()
            if let c = self.canvasView {
                let center = c.physics.screenToWorld(CGPoint(x: c.bounds.midX, y: c.bounds.midY))
                self.roomSync.broadcastViewport(RoomSync.ViewportSync(
                    pageIndex: c.currentPageIndex,
                    centerX: Double(center.x),
                    centerY: Double(center.y),
                    scale: Double(c.physics.scale)
                ))
            }
        }
        canvas.onZoomChanged = { [weak self] scale in
            guard let self = self else { return }
            self.brushWheel.setCanvasScale(scale)
            self.pagePill.updateZoomScale(scale)
        }
        canvas.pencilBridge.onSqueeze = { [weak self] in
            guard let self, self.presentedViewController == nil else { return }
            self.showQuickMenu()
        }
        canvas.onPencilDoubleTap = { [weak self] action in
            guard let self = self else { return }
            self.overlayView.onClearSelection?()
            self.brush.tool = (action == .switchEraser)
                ? (self.brush.tool == .eraser ? .pen : .eraser)
                : (self.brush.tool == .pen ? .highlighter : .pen)
            self.overlayView.editingCards = self.brush.tool == .pointer
            self.dock.syncBrush(self.brush)
            self.syncBrushControls()
            self.canvasView?.applyBrush(self.brush)
            self.splitCompare.applyBrush(self.brush)
            self.view.setNeedsLayout()
        }
        canvas.onSelectionChanged = { [weak self] rect in
            guard let self else { return }
            self.overlayView.cancelLassoTransform()
            self.selectionGeneration &+= 1
            self.overlayView.lassoScreenRect = rect
            if let rect, !rect.isEmpty {
                self.onboardingCoordinator.offer(.lassoSelectionActions, near: self.overlayView.selectionAnchor) { [weak self] in
                    self?.overlayView.lassoScreenRect != nil
                }
            }
            self.syncUndoRedoState()
        }
        canvas.onStrokeBegan = { [weak self] touchType, tool in
            guard let self else { return }
            self.onboardingCoordinator.strokeBegan()
            self.dismissCanvasMenu()
            self.webSnapshotWork?.cancel()
            self.webSnapshotWork = nil
            guard touchType == .pencil, [.pen, .pencil, .highlighter].contains(tool) else { return }
            self.pendingWritingAutoCollapse = true
        }
        canvas.onStrokeCommitted = { [weak self] in
            guard let self else { return }
            if let canvas = self.canvasView {
                if canvas.activeTool == .pen || canvas.activeTool == .pencil || canvas.activeTool == .highlighter {
                    self.onboardingCoordinator.committed()
                }
                if canvas.equalsGuide.alignmentCount != self.observedAlignments {
                    self.observedAlignments = canvas.equalsGuide.alignmentCount
                    self.onboardingCoordinator.aligned = true
                }
            }
            if self.pendingWritingAutoCollapse {
                self.pendingWritingAutoCollapse = false
                self.topLeftPill.handleCanvasWritingStarted()
                self.quickWheel.collapseIfUnpinned(animated: true)
                if !self.brushWheel.isPinned {
                    self.brushWheel.setExpanded(false, animated: true)
                }
            }
            self.scheduleWebPageSnapshot(delay: 0.8)
        }
        let blankTap = UITapGestureRecognizer(target: self, action: #selector(handleWorkspaceBlankTap(_:)))
        blankTap.numberOfTapsRequired = 1
        blankTap.numberOfTouchesRequired = 1
        blankTap.cancelsTouchesInView = false
        blankTap.delaysTouchesBegan = false
        blankTap.delaysTouchesEnded = false
        blankTap.allowedTouchTypes = [UITouch.TouchType.direct, .indirectPointer, .pencil].map { NSNumber(value: $0.rawValue) }
        blankTap.delegate = self
        canvas.addGestureRecognizer(blankTap)
        for gesture in canvas.gestureRecognizers ?? [] where gesture is UIPinchGestureRecognizer || gesture is UIPanGestureRecognizer {
            blankTap.require(toFail: gesture)
            gesture.addTarget(self, action: #selector(canvasNavigationBegan(_:)))
        }
        canvas.onRequestUndoRedo = { [weak self] undo in
            if undo { self?.onboardingCoordinator.mastered(.twoFingerUndoGesture) }
            self?.handleDockAction(undo ? .undo : .redo)
        }
        canvas.onTextTapRequested = { [weak self] worldPt in
            self?.promptTextCard(at: worldPt)
        }
        canvas.onSmartShapeSnapped = { [weak self] shapeKind in
            let name: String
            switch shapeKind {
            case 1: name = "直线"
            case 2: name = "矩形"
            case 3: name = "椭圆"
            case 4: name = "三角形"
            case 5: name = "圆形"
            case 6: name = "正方形"
            default: return
            }
            self?.onboardingCoordinator.mastered(.smartShapeHold)
            self?.showToast("一笔成型：已规整为\(name)")
        }

        view.addSubview(canvas)
        overlayView.translatesAutoresizingMaskIntoConstraints = false
        overlayView.onDeleteSelection = { [weak self] in
            guard let self = self, let eng = self.engine else { return }
            _ = sf_engine_delete_selection(eng)
            self.undoCoordinator.syncInkMutationIfCommitted(label: "删除笔迹")
            self.refreshSelectionOutputs()
            self.overlayView.lassoScreenRect = nil
            self.syncUndoRedoState()
            self.canvasView?.wakeDisplayLink()
        }
        overlayView.onMoveSelection = { [weak self] dx, dy in
            guard let self, let eng = self.engine, sf_engine_translate_selection(eng, Float(dx), Float(dy)) > 0 else { return }
            self.selectionDidTransform(label: "移动笔迹")
        }
        overlayView.onScaleSelection = { [weak self] factor in
            guard let self, let eng = self.engine, sf_engine_scale_selection(eng, Float(factor)) > 0 else { return }
            self.selectionDidTransform(label: "缩放笔迹")
        }
        overlayView.onBeginTransformSelection = { [weak self] in
            guard let self, let eng = self.engine, self.canvasView?.isPencilContactActive == false else { return false }
            return sf_engine_begin_selection_transform(eng) > 0
        }
        overlayView.onPreviewTransformSelection = { [weak self] dx, dy, scale, anchor in
            guard let self, let eng = self.engine,
                  sf_engine_preview_selection_transform(eng, Float(dx), Float(dy), Float(scale), Float(anchor.x), Float(anchor.y)) > 0 else { return false }
            self.canvasView?.wakeDisplayLink()
            return true
        }
        overlayView.onCommitTransformSelection = { [weak self] cancel in
            guard let self, let eng = self.engine else { return }
            let changed = sf_engine_commit_selection_transform(eng, cancel)
            if !cancel && changed > 0 {
                self.selectionDidTransform(label: "变换笔迹")
            } else {
                self.canvasView?.wakeDisplayLink()
            }
        }
        overlayView.onCopySelection = { [weak self] in self?.copyLassoSelection() }
        overlayView.onDuplicateSelection = { [weak self] in
            guard let self = self, let eng = self.engine else { return }
            if sf_engine_duplicate_selection(eng, 28, 28) > 0 {
                self.undoCoordinator.syncInkMutationIfCommitted(label: "复制笔迹")
                self.refreshSelectionOutputs()
                self.overlayView.lassoScreenRect = self.canvasView?.querySelectionScreenRect()
                self.syncUndoRedoState()
                self.canvasView?.wakeDisplayLink()
                self.showToast("已复制选中笔迹")
            }
        }
        overlayView.onClearSelection = { [weak self] in
            guard let self = self, let eng = self.engine else { return }
            self.overlayView.cancelLassoTransform()
            sf_engine_clear_selection(eng)
            self.overlayView.lassoScreenRect = nil
            self.canvasView?.wakeDisplayLink()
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
            if let self, self.pageOverlay.cards.indices.contains(i) {
                let old = self.pageOverlay.cards[i]
                if old.rect.size != card.rect.size || old.radians != card.radians {
                    self.onboardingCoordinator.mastered(.cardResizeAndRotate)
                }
                if case .tape = card { self.onboardingCoordinator.mastered(.maskTapeReveal) }
            }
            guard let self, self.pageOverlay.cards.indices.contains(i), self.pageOverlay.cards[i].cardID == card.cardID else { return }
            var next = self.pageOverlay
            next.cards[i] = card
            self.store(next)
        }
        overlayView.onLiveChange = { [weak self] i, card in
            guard let self, self.pageOverlay.cards.indices.contains(i) else { return }
            // Transient render-state update only — no WAL write. The model is committed by
            // onChange on gesture end; this keeps Metal Pass 2b / formulas frame-locked.
            guard let canvas = self.canvasView else { return }
            if case .formula(let item) = card,
               let index = canvas.compositor.formulas.firstIndex(where: { $0.id == item.id }) {
                canvas.compositor.formulas[index] = item
            } else if let index = canvas.compositor.underInkCards.firstIndex(where: { $0.id == card.cardID }) {
                canvas.compositor.underInkCards[index].worldRect = card.rect
                canvas.compositor.underInkCards[index].rotationRadians = Float(card.radians)
            }
            canvas.wakeDisplayLink()
        }
        overlayView.onCropImage = { [weak self] in self?.cropImageCard($0) }
        overlayView.onEdit = { [weak self] in self?.editCard($0) }
        overlayView.onEditGeoGebraCard = { [weak self] _, item in
            self?.openGeoGebraCardForEditing(item)
        }
        overlayView.onCopy = { [weak self] i in self?.copyCanvasCard(at: i) }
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
        let cLead = canvas.leadingAnchor.constraint(equalTo: view.leadingAnchor)
        let oLead = overlayView.leadingAnchor.constraint(equalTo: view.leadingAnchor)
        canvasLeadingConstraint = cLead
        overlayLeadingConstraint = oLead
        canvasTrailingConstraint = cTrail
        overlayTrailingConstraint = oTrail
        NSLayoutConstraint.activate([
            canvas.topAnchor.constraint(equalTo: view.topAnchor),
            canvas.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            cLead,
            cTrail,
            overlayView.topAnchor.constraint(equalTo: view.topAnchor),
            overlayView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            oLead,
            oTrail
        ])

        // Split Compare right-side pane (managed by WorkspaceSplitCompareController)
        splitCompare.blobStore = blobStore
        splitCompare.attach(to: view) { [weak self] in self?.layoutSplitPanes() }
        splitCompare.onStateChanged = { [weak self] in
            if let self, !self.splitCompare.isOpen { self.onboardingCoordinator.remove(from: self.splitCompare.compareContainer) }
            self?.layoutSplitPanes()
            self?.syncTopChrome()
        }
        splitCompare.onCopyCardsRequested = { [weak self] cards in
            self?.copyCompareCardsToPrimary(cards)
        }
    }

    private func syncOverlayCards() {
        guard let canvas = canvasView else { return }
        overlayView.position(worldToScreen: canvas.physics.worldToScreen, scale: canvas.physics.scale)
        if overlayView.lassoScreenRect != nil { overlayView.lassoScreenRect = canvas.querySelectionScreenRect() }
    }

    private func showOverlay(_ page: PageOverlay) {
        dismissCanvasMenu()
        presentationRevision = UUID()
        overlayStore.applyTransient(page)
        canvasView?.compositor.formulas = page.cards.compactMap {
            if case .formula(let item) = $0 { return item }
            return nil
        }
        canvasView?.applyUnderInkCards(page.cards.compactMap { $0.underInkCard(blobStore: blobStore) })
        let missingHashes = page.referencedAssetHashes().filter { !blobStore.exists(hash: $0) }
        if !missingHashes.isEmpty {
            roomSync.requestMissingAssets(missingHashes)
        }
        overlayView.display(page.cards)
        topRightPill.updateBookmark(page.bookmarked)
        syncOverlayCards()
        canvasView?.wakeDisplayLink()
    }

    private func report(_ message: String) {
        router.report(message)
    }

    private func readOverlay(at index: UInt32, loadingCurrent: Bool = false, onFailure: @escaping () -> Void = {}, completion: @escaping (PageOverlay) -> Void) {
        guard let engine else { onFailure(); return }
        overlayStore.read(
            engine: engine,
            at: index,
            loadingCurrent: loadingCurrent,
            onFailure: onFailure,
            onError: { [weak self] msg in self?.report(msg) },
            completion: completion
        )
    }

    private func store(_ page: PageOverlay, at otherPage: UInt32? = nil, recordUndo: Bool = true, completion: @escaping (Bool) -> Void = { _ in }) {
        guard let canvas = canvasView else { completion(false); return }
        let index = otherPage ?? canvas.currentPageIndex
        let before = index == canvas.currentPageIndex ? pageOverlay : nil
        var committedPage = page
        overlayStore.store(
            page,
            engine: engine,
            targetPageIndex: index,
            activePageIndex: canvas.currentPageIndex,
            lockView: view,
            blobStore: blobStore,
            onRestoreCurrent: { [weak self] restored in self?.showOverlay(restored) },
            onAppliedCurrent: { [weak self] applied in self?.showOverlay(applied) },
            onError: { [weak self] msg in self?.report(msg) },
            onExternalizedBlobs: { [weak self] newBlobs in
                guard let self else { return }
                for blob in newBlobs {
                    self.roomSync.broadcastAsset(hash: blob.hash, name: blob.name, data: blob.data)
                }
            },
            onCommittedPage: { externalized in
                committedPage = externalized
            },
            onComplete: { [weak self] success in
                if success, recordUndo, let self, let before {
                    self.undoCoordinator.recordOverlayMutation(pageIndex: index, before: before, after: committedPage)
                }
                if success, let self {
                    self.thumbnailService.invalidate(notebookId: self.activeNotebookId, pageId: self.pageIDString(at: Int(index)))
                    self.refreshActiveReferenceShelf()
                    self.scheduleWebPageSnapshot()
                }
                completion(success)
            }
        )
    }

    private func insert(_ item: OverlayCard, at point: CGPoint? = nil, centeredAt target: CGPoint? = nil, preserveStyle: Bool = false, successMessage: String? = nil, completion: ((Bool) -> Void)? = nil) {
        guard let canvas = canvasView else { completion?(false); return }
        var card = item
        if !preserveStyle, case .text(var text) = card, text.fontName == nil {
            text.fontName = SFFontCatalogStore.shared.defaultFontPostScriptName
            card = .text(text)
        }
        // Auto-adapt default dark ink only when the card has a transparent background on dark themes.
        if !preserveStyle, case .formula(var f) = card, paperTheme.isDark, ((f.bgColorARGB >> 24) & 0xFF) == 0, f.tintARGB == 0xFF0F172A {
            f.tintARGB = 0xFFF8FAFC
            card = .formula(f)
        } else if !preserveStyle, case .text(var t) = card, paperTheme.isDark, ((t.bgColorARGB >> 24) & 0xFF) == 0, t.colorARGB == 0xFF0F172A {
            t.colorARGB = 0xFFF8FAFC
            card = .text(t)
        }
        let center = canvas.physics.screenToWorld(canvas.physics.visibleCenterScreen)
        let delta = CGFloat(pageOverlay.cards.count % 11) * 22 / canvas.physics.scale
        var rect = card.rect
        if let target {
            rect = SFCanvasClipboard.placedRect(size: rect.size, center: target,
                                               page: canvas.physics.isPagedA4 ? canvas.physics.pageSize : nil)
        } else {
            rect.origin = point ?? CGPoint(x: center.x - rect.width / 2 + delta, y: center.y - rect.height / 2 + delta)
            while pageOverlay.cards.contains(where: { $0.rect.origin == rect.origin }) {
                rect.origin.y += 24
            }
        }
        card.rect = rect
        var next = pageOverlay
        next.cards.append(card)
        store(next) { [weak self] success in
            if success, let self {
                let target = self.overlayView.cardAnchor(at: next.cards.count - 1)
                switch card {
                case .geogebra: self.onboardingCoordinator.offer(.geoGebraReopenEdit, near: target)
                case .image: self.onboardingCoordinator.offer(.imageCropAndMark, near: target)
                case .tape: self.onboardingCoordinator.offer(.maskTapeReveal, near: target)
                default: break
                }
            }
            if success, let successMessage { self?.showToast(successMessage) }
            completion?(success)
        }
    }

    private func openPython(source: String? = nil, replacing index: Int? = nil) {
        let id = floatingWindows.openOrRecall(
            kind: .python, title: "Python 演算", minSize: CGSize(width: 360, height: 420),
            onShellCreated: { shell, controller in
                guard let python = controller as? SFPythonFloatingViewController else { return }
                shell.installCustomHeader(python.headerView, showsMaximizeButton: false, cornerMaskDisabled: true)
            }
        ) { SFPythonFloatingViewController() }
        guard let python = floatingWindows.entries[id]?.controller as? SFPythonFloatingViewController else { return }
        python.onExecutionResult = { [weak self, weak python] target in
            self?.onboardingCoordinator.offer(.pythonRunnerTip, near: target, host: python?.view)
        }
        python.usesDarkPaper = { [weak self] in self?.paperTheme.isDark ?? false }
        python.onInsert = { [weak self] result, code in
            guard let self else { return }
            switch result {
            case .formula(let latex, let size):
                let rect = CGRect(x: 0, y: 0, width: max(80, size.width), height: max(40, size.height))
                self.insert(.formula(SFFormulaItem(worldRect: rect, latex: latex, fontSize: 22, pythonSource: code)))
            case .image(let svg, let png):
                let rect = CGRect(x: 0, y: 0, width: 432, height: 288)
                self.insert(.image(SFImageCard(worldRect: rect, fileName: "Python.png",
                                              pythonSource: code, pythonSVG: svg), png))
            case .text(let text):
                self.insert(.text(SFTextCard(worldRect: CGRect(x: 0, y: 0, width: 340, height: 120), text: text)))
            }
        }
        guard let source else { return }
        python.loadSource(source)
        python.onUpdate = nil
        guard let index, pageOverlay.cards.indices.contains(index) else { return }
        let targetNotebookId = activeNotebookId
        let targetPageId = pageIDString(at: Int(canvasView?.currentPageIndex ?? 0))
        let targetCardID = pageOverlay.cards[index].cardID
        var expectedCard = pageOverlay.cards[index]
        python.onUpdate = { [weak self] value, code in
            guard let self else { return }
            let currentPageId = self.pageIDString(at: Int(self.canvasView?.currentPageIndex ?? 0))
            guard let liveIndex = Self.resolvePythonCardUpdateTarget(
                originNotebookId: targetNotebookId,
                currentNotebookId: self.activeNotebookId,
                originPageId: targetPageId,
                currentPageId: currentPageId,
                targetCardID: targetCardID,
                expectedCard: expectedCard,
                cards: self.pageOverlay.cards
            ) else {
                self.showToast("原卡片已变化，请重新双击打开")
                return
            }
            var next = self.pageOverlay
            switch (expectedCard, value) {
            case (.formula(var item), .formula(let latex, _)):
                item.latex = latex
                item.pythonSource = code
                next.cards[liveIndex] = .formula(item)
            case (.image(var item, _), .image(let svg, let png)):
                item.pythonSource = code
                item.pythonSVG = svg
                item.assetHash = nil
                item.assetByteCount = nil
                next.cards[liveIndex] = .image(item, png)
            default:
                self.showToast("结果类型与原卡片不同，请插入新卡片")
                return
            }
            self.store(next) { [weak self] success in
                guard success, let self else { return }
                let committedPageId = self.pageIDString(at: Int(self.canvasView?.currentPageIndex ?? 0))
                guard self.activeNotebookId == targetNotebookId,
                      committedPageId == targetPageId,
                      let committedCard = self.pageOverlay.cards.first(where: { $0.cardID == targetCardID }) else {
                    return
                }
                expectedCard = committedCard
                self.showToast("原卡片已更新")
            }
        }
    }

    private func cropImageCard(_ index: Int) {
        guard pageOverlay.cards.indices.contains(index),
              case .image(let card, let inline) = pageOverlay.cards[index] else { return }
        let revision = presentationRevision
        let blobs = blobStore
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let data = inline.isEmpty ? card.assetHash.flatMap { blobs.load(hash: $0, verifyChecksum: true) } : inline
            let image = data.flatMap(SFImageCrop.upright)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.presentationRevision == revision, self.presentedViewController == nil,
                      self.pageOverlay.cards.indices.contains(index),
                      self.pageOverlay.cards[index].cardID == card.id else { return }
                guard let image else { self.showToast("图片缺失、损坏或过大，无法裁剪"); return }
                let editor = SFImageCropViewController(image: image)
                editor.onCrop = { [weak self] result in
                    guard let self else { return }
                    var page = self.pageOverlay
                    guard self.presentationRevision == revision, page.cards.indices.contains(index),
                          page.cards[index].cardID == card.id,
                          let replacement = page.cards[index].croppedImage(result) else {
                        self.showToast("原卡片已变化或选区过小，未保存裁剪")
                        return
                    }
                    page.cards[index] = replacement
                    self.store(page) { [weak self] success in
                        if success { self?.showToast("已裁剪图片，可撤销") }
                    }
                }
                self.present(editor, animated: true)
            }
        }
    }

    private func editCard(_ index: Int) {
        guard pageOverlay.cards.indices.contains(index) else { return }
        let revision = presentationRevision
        let card = pageOverlay.cards[index]
        if let code = card.pythonSource {
            let alert = SFGlassDialog(title: "Python 活卡片", message: "请检查源码后再运行。", preferredStyle: .alert)
            alert.addAction(SFDialogAction(title: "取消", style: .cancel))
            alert.addAction(SFDialogAction(title: "重新编辑 Python 源码", style: .default) { [weak self] _ in
                guard let self, self.presentationRevision == revision, self.pageOverlay.cards.indices.contains(index),
                      self.pageOverlay.cards[index] == card else { return }
                self.openPython(source: code, replacing: index)
            })
            present(alert, animated: true)
            return
        }
        if case .formula(let item) = card {
            let editor = FormulaEditorViewController()
            editor.initialFormula = item
            editor.onInsertFormula = { [weak self] updated in
                guard let self, self.presentationRevision == revision,
                      self.pageOverlay.cards.indices.contains(index), self.pageOverlay.cards[index] == card else { return }
                var edited = item
                edited.latex = updated.latex
                edited.fontSize = updated.fontSize
                edited.bgColorARGB = updated.bgColorARGB
                if item.latex != edited.latex || item.fontSize != edited.fontSize {
                    let ratio = max(1, edited.fontSize) / max(1, item.fontSize)
                    let aspect = updated.worldRect.width / max(1, updated.worldRect.height)
                    let height = item.worldRect.height * ratio
                    edited.worldRect = SFCanvasClipboard.placedRect(size: CGSize(width: height * aspect, height: height),
                        center: CGPoint(x: item.worldRect.midX, y: item.worldRect.midY),
                        page: self.canvasMode == .a4Paged ? self.canvasView?.physics.pageSize : nil)
                }
                var next = self.pageOverlay
                next.cards[index] = .formula(edited)
                self.store(next)
            }
            editor.onSendToGeoGebra = { [weak self] in self?.openOfflineGeoGebraWindow(initialCommands: $0) }
            presentSheet(editor)
            return
        }
        if case .geogebra(let item, _) = card {
            openGeoGebraCardForEditing(item)
            return
        }
        let alert = SFGlassDialog(title: "编辑卡片", message: "拖动可移动，双指捏合可缩放。多条函数用英文分号分隔。", preferredStyle: .alert)
        var editedFont: String?
        alert.addTextField { field in
            field.text = card.content
            guard case .text(let text) = card else { return }
            editedFont = text.fontName
            field.font = SFFontCatalogStore.resolveFont(postScriptName: editedFont, size: 16)
            let picker = SFDesignTokens.button()
            picker.frame = CGRect(x: 0, y: 0, width: 60, height: 36)
            picker.setTitle("字体", for: .normal)
            picker.showsMenuAsPrimaryAction = true
            picker.menu = UIMenu(options: .singleSelection, children: SFFontCatalogStore.shared.ready.map { item in
                UIAction(title: item.displayName, state: item.id == editedFont ? .on : .off) { [weak field] _ in
                    editedFont = item.id
                    field?.font = SFFontCatalogStore.resolveFont(postScriptName: item.id, size: 16)
                }
            })
            field.rightView = picker
            field.rightViewMode = .always
        }
        alert.addAction(SFDialogAction(title: "取消", style: .cancel))
        alert.addAction(SFDialogAction(title: "删除", style: .destructive) { [weak self] _ in
            guard let self, self.presentationRevision == revision, self.pageOverlay.cards.indices.contains(index),
                  self.pageOverlay.cards[index] == card else { return }
            var page = self.pageOverlay
            page.cards.remove(at: index)
            self.store(page)
        })
        alert.addAction(SFDialogAction(title: "保存", style: .default, allowsCommandReturn: true) { [weak self, weak alert] _ in
            guard let self, self.presentationRevision == revision, self.pageOverlay.cards.indices.contains(index),
                  self.pageOverlay.cards[index] == card, let value = alert?.textFields?.first?.text else { return }
            var page = self.pageOverlay
            page.cards[index].content = value
            if case .text(var text) = page.cards[index] {
                text.fontName = editedFont
                page.cards[index] = .text(text)
            }
            self.store(page)
        })
        present(alert, animated: true)
    }

    private func setupFloatingChrome() {
        // Top-left pill: [Bookshelf | Title (rename) | A4/无限▾]
        topLeftPill.onOpenBookshelf = { [weak self] in
            guard let self = self else { return }
            if self.bookshelfDrawer.isOpen { self.bookshelfDrawer.dismissDrawer(); return }
            self.bookshelfDrawer.activeNotebookId = self.activeNotebookId
            self.bookshelfDrawer.currentPaperStyle = self.paperStyle
            self.bookshelfDrawer.isOpenInWorkspace = Self.isOpen
            self.bookshelfDrawer.presentDrawer()
            self.offerBackup(in: self.view, near: self.topRightPill)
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
        topLeftPill.onCollapseStateChanged = { [weak self] in
            self?.view.setNeedsLayout()
        }
        view.addSubview(topLeftPill)

        paperDarkObserver = NotificationCenter.default.addObserver(
            forName: .sfPaperFollowSystemDarkDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.handleAppearanceOrPaperThemeChanged()
        }
        if #available(iOS 17.0, *) {
            registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (vc: WorkspaceViewController, _) in
                vc.handleAppearanceOrPaperThemeChanged()
            }
        }
        // Top-right: references, bookmark, Math Toolbox custom glass hub, and minimal More hub (V16 §I).
        topRightPill.onOpenReference = { [weak self] in self?.presentReferenceShelf() }
        topRightPill.onToggleBookmark = { [weak self] in self?.toggleCurrentPageBookmark() }
        topRightPill.onOpenTools = { [weak self] in self?.presentMathToolboxHub() }
        topRightPill.onOpenMore = { [weak self] in self?.presentMoreHub() }
        view.addSubview(topRightPill)

        // Focus mode exit pill (visible only in focus mode)
        let exitBtn = SFDesignTokens.button()
        exitBtn.setImage(UIImage(systemName: "arrow.down.right.and.arrow.up.left"), for: .normal)
        exitBtn.setTitle(" 退出专注", for: .normal)
        exitBtn.titleLabel?.font = .systemFont(ofSize: 13, weight: .semibold)
        exitBtn.tintColor = .label
        SFDesignTokens.padButton(exitBtn, vertical: 4, horizontal: 6)
        exitBtn.addAction(UIAction { [weak self] _ in self?.toggleFocusMode() }, for: .touchUpInside)
        focusExitPill.contentStack.addArrangedSubview(exitBtn)
        focusExitPill.isHidden = true
        view.addSubview(focusExitPill)

        // Bottom-right minimal page & zoom capsule (V12 §17): `1/N` or `1/N · 50%`
        pagePill.menuStateProvider = { [weak self] in
            guard let self, let eng = self.engine else {
                return WorkspacePagePill.PageMenuState(
                    pageIndex: 0, pageCount: 1, hasDocument: false, canNavigate: false, canAddPage: false
                )
            }
            let count = max(1, Int(sf_engine_page_count(eng)))
            let index = max(0, min(count - 1, Int(self.canvasView?.currentPageIndex ?? 0)))
            return WorkspacePagePill.PageMenuState(
                pageIndex: index,
                pageCount: count,
                hasDocument: true,
                canNavigate: true,
                canAddPage: true
            )
        }
        pagePill.onPrevPage = { [weak self] in
            guard let self, let canvas = self.canvasView else { return }
            let target = Int(canvas.currentPageIndex) - 1
            guard target >= 0 else { return }
            self.switchPage(to: target)
        }
        pagePill.onNextPage = { [weak self] in
            guard let self, let eng = self.engine, let canvas = self.canvasView else { return }
            let count = max(1, Int(sf_engine_page_count(eng)))
            let target = Int(canvas.currentPageIndex) + 1
            guard target < count else { return }
            self.switchPage(to: target)
        }
        pagePill.onJumpToPage = { [weak self] in self?.promptJumpToPage() }
        pagePill.onAddPage = { [weak self] in self?.addNewPage() }
        pagePill.onOpenPageManager = { [weak self] in self?.presentPageManager() }
        pagePill.onResetZoom = { [weak self] in
            guard let self, let canvas = self.canvasView else { return }
            _ = canvas.resetToActualSize()
        }
        if let scale = canvasView?.physics.scale {
            pagePill.updateZoomScale(scale, animated: false)
        }
        view.addSubview(pagePill)

        // Bottom-left 224pt quarter-disc Brush Wheel & movable capsule Floating Glass Bar (one visible at a time)
        let handleBrushUpdate: (SFBrushState) -> Void = { [weak self] b in
            guard let self = self else { return }
            self.brush = b
            self.dock.syncBrush(b)
            self.syncBrushControls()
            self.canvasView?.applyBrush(b)
            self.splitCompare.applyBrush(b)
        }
        let handleOpenColorPicker: () -> Void = { [weak self] in
            self?.presentPaletteEditor(initialSlotIndex: nil)
        }
        let handleEditPaletteSlot: (Int?) -> Void = { [weak self] idx in
            self?.presentPaletteEditor(initialSlotIndex: idx)
        }

        brushWheel.onBrushChanged = handleBrushUpdate
        brushWheel.onClearCurrentPage = { [weak self] in self?.confirmAndClearCurrentPage() }
        brushWheel.onExpansionChanged = { [weak self] _ in self?.view.setNeedsLayout() }
        brushWheel.onQuickAction = { [weak self] action in self?.handleBrushQuickAction(action) }
        brushWheel.onOpenColorPicker = handleOpenColorPicker
        brushWheel.onEditPaletteSlot = handleEditPaletteSlot
        brushWheel.onOpenPaperSettings = { [weak self] in self?.presentNotebookShelf() }
        brushWheel.onOpenAppSettings = { [weak self] in self?.presentAppSettings() }
        view.addSubview(brushWheel)

        brushBar.onBrushChanged = handleBrushUpdate
        brushBar.onClearCurrentPage = { [weak self] in self?.confirmAndClearCurrentPage() }
        brushBar.onExpansionChanged = { [weak self] _ in self?.view.setNeedsLayout() }
        brushBar.onQuickAction = { [weak self] action in self?.handleBrushQuickAction(action) }
        brushBar.onOpenColorPicker = handleOpenColorPicker
        brushBar.onEditPaletteSlot = handleEditPaletteSlot
        brushBar.onOpenPaperSettings = { [weak self] in self?.presentNotebookShelf() }
        brushBar.onOpenAppSettings = { [weak self] in self?.presentAppSettings() }
        brushBar.onRequestLayout = { [weak self] in self?.view.setNeedsLayout() }
        view.addSubview(brushBar)

        brushConfigObserver = NotificationCenter.default.addObserver(
            forName: .sfBrushControlConfigDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.brushWheel.reloadQuickSlots()
                self.brushWheel.updateScale()
                self.brushBar.reloadPreferences()
                self.syncBrushControls()
                self.view.setNeedsLayout()
            }
        }
        inkPaletteObserver = NotificationCenter.default.addObserver(
            forName: .sfInkPaletteDidChange,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let commit = note.object as? SFInkPaletteCommitResult
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.brushWheel.reloadPalette()
                self.brushBar.reloadPalette()
                if let commit {
                    let resolved = SFInkPaletteStore.resolveActiveColorAfterCommit(
                        previousColor: self.brush.colorARGB,
                        previousSlotID: self.activeBrushSlotID,
                        oldSlots: commit.oldSlots,
                        newSlots: commit.newSlots,
                        didResetDefaults: commit.didResetDefaults
                    )
                    self.activeBrushSlotID = resolved.slotID
                    if self.brush.colorARGB != resolved.color {
                        self.brush.colorARGB = resolved.color
                        self.dock.syncBrush(self.brush)
                        self.canvasView?.applyBrush(self.brush)
                        self.splitCompare.applyBrush(self.brush)
                    }
                }
                self.syncBrushControls()
            }
        }
        quickToolsObserver = NotificationCenter.default.addObserver(
            forName: .sfQuickToolsConfigDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.quickWheel.reloadPreferences()
                self.quickBar.reloadPreferences()
                self.quickToolsManuallyCollapsed = !SFQuickToolsPreferences.isPinned() && SFQuickToolsPreferences.layout() == .wheel ? self.quickToolsManuallyCollapsed : false
                self.updateRightQuickTools()
                self.view.setNeedsLayout()
            }
        }
        statusBarObserver = NotificationCenter.default.addObserver(
            forName: .sfStatusBarPreferenceDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.applyStatusBarPreference()
            }
        }
        bgObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.quickWheel.cancelMidRingSlide()
                self?.topLeftPill.cancelTimersForLifecycle()
            }
        }
        syncBrushControls()

        // Right-edge quick tools (wheel, 2-column bar, shared collapsed tab)
        quickWheel.onToolAction = { [weak self] tool in
            self?.handleQuickToolAction(tool)
        }
        quickWheel.onBrushIntent = { [weak self] intent in
            self?.handleQuickWheelBrushIntent(intent)
        }
        quickWheel.onOpenSettings = { [weak self] in
            self?.presentQuickToolsSettings()
        }
        quickWheel.onOpenPalette = { [weak self] in
            self?.presentPaletteEditor(initialSlotIndex: nil)
        }
        quickWheel.onCollapseRequested = { [weak self] in
            self?.quickToolsManuallyCollapsed = true
            self?.updateRightQuickTools()
            self?.view.setNeedsLayout()
        }
        view.addSubview(quickWheel)

        quickBar.onAction = { [weak self] tool in
            if let self { self.onboardingCoordinator.offer(.quickToolsCustomize, near: self.quickBar) }
            self?.handleQuickToolAction(tool)
        }
        quickBar.onCollapseRequested = { [weak self] in
            self?.quickToolsManuallyCollapsed = true
            self?.updateRightQuickTools()
            self?.view.setNeedsLayout()
        }
        quickBar.onOpenSettings = { [weak self] in
            self?.onboardingCoordinator.mastered(.quickToolsCustomize)
            self?.presentQuickToolsSettings()
        }
        quickBar.onOpenPalette = { [weak self] in
            self?.presentPaletteEditor(initialSlotIndex: nil)
        }
        quickBar.onRequestLayout = { [weak self] in
            self?.view.setNeedsLayout()
        }
        view.addSubview(quickBar)

        quickCollapsedTab.onExpand = { [weak self] in
            guard let self else { return }
            self.quickToolsManuallyCollapsed = false
            self.quickWheel.setExpanded(true)
            self.updateRightQuickTools()
            self.view.setNeedsLayout()
        }
        view.addSubview(quickCollapsedTab)

        // Wide-screen non-modal right-edge side panel (Insert / More hubs)
        sidePanel.onVisibilityChanged = { [weak self] showing in
            guard let self else { return }
            self.timerTrailingFreeConstraint?.isActive = !showing
            self.timerTrailingBesidePanelConstraint?.isActive = showing
            self.view.setNeedsLayout()
            self.syncTopChrome()
        }
        view.addSubview(sidePanel)

        // Draggable slimmed-down tool dock matching Android CanvasToolDock
        dock.onSelectTool = { [weak self] tool in
            if let self, self.brush.tool != tool { self.onboardingCoordinator.toolChanged(self.dock.toolsAnchorView) }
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
            self.syncBrushControls()
            self.canvasView?.applyBrush(b)
            self.splitCompare.applyBrush(b)
            self.view.setNeedsLayout()
        }
        dock.onAction = { [weak self] action in
            if case .undo = action, let self { self.onboardingCoordinator.undoButton(self.dock.undoAnchorView) }
            self?.handleDockAction(action)
        }
        dock.onLassoModeChanged = { [weak self] mode in
            guard let self, let eng = self.engine else { return }
            sf_engine_set_lasso_mode(eng, mode)
            self.showToast(mode == 1 ? "已切换为矩形框选" : "已切换为自由套索")
        }
        view.addSubview(dock)

        dock.windowManagerMenuProvider = { [weak self] in
            self?.floatingWindows.makeManagerMenu() ?? UIMenu()
        }
        floatingWindows.usableBoundsProvider = { [weak self] in
            guard let self else { return .zero }
            let safe = self.view.safeAreaLayoutGuide.layoutFrame
            return CGRect(
                x: safe.minX + self.sidebarWidth,
                y: max(safe.minY, self.topInsetOffset),
                width: max(0, safe.width - self.sidebarWidth),
                height: max(0, safe.maxY - max(safe.minY, self.topInsetOffset))
            )
        }
        floatingWindows.onRegistryChanged = { [weak self] in
            guard let self else { return }
            self.dock.refreshWindowManagerButton(openCount: self.floatingWindows.activeCount)
            self.syncBrushQuickActionHighlights()
            self.syncTopChrome()
        }

        // Classroom overlays
        timerPill.translatesAutoresizingMaskIntoConstraints = false
        timerPill.isHidden = true
        timerPill.onFinish = { [weak self] in self?.report("倒计时结束") }
        view.addSubview(timerPill)

        spotlight.translatesAutoresizingMaskIntoConstraints = false
        spotlight.isHidden = true
        spotlight.onClose = { [weak self] in self?.syncTopChrome() }
        view.addSubview(spotlight)

        router.beforePresentSheetAsync = { [weak self] done in
            guard let self else { done(); return }
            self.dock.dismissOptionsBubble(completion: done)
        }

        // Optional real-device Performance & Memory HUD (zero timer cost when hidden)
        perfHUD.metricsProvider = { [weak self] in
            guard let self = self else {
                return PerformanceHUDView.Snapshot(activeTiles: 0, tileCapacity: 256, pdfTiles: 0, onnxResident: false, walBytes: 0)
            }
            let pPool = self.canvasView?.compositor.tilePool
            let cPool = self.splitCompare.compareCanvasView?.compositor.tilePool
            let activeTiles = (pPool?.allocatedSlotCount ?? 0) + (cPool?.allocatedSlotCount ?? 0)
            let tileCapacity = (pPool?.capacity ?? 256) + (cPool?.capacity ?? 0)
            let pdfTiles = (self.canvasView?.compositor.pdfRasterizer.cachedTileCount ?? 0)
                + (self.splitCompare.compareCanvasView?.compositor.pdfRasterizer.cachedTileCount ?? 0)
            var walBytes: Int64 = 0
            if let url = self.walStore.walURL(for: self.activeNotebookId),
               let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
               let size = attrs[.size] as? NSNumber {
                walBytes += size.int64Value
            }
            if let cid = self.splitCompare.compareNotebookId,
               let url = self.walStore.walURL(for: cid),
               let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
               let size = attrs[.size] as? NSNumber {
                walBytes += size.int64Value
            }
            let lat: (p50Ms: Double, p95Ms: Double) = self.canvasView?.currentLatencyStats() ?? (p50Ms: 0, p95Ms: 0)
            return PerformanceHUDView.Snapshot(
                activeTiles: activeTiles,
                tileCapacity: tileCapacity,
                pdfTiles: pdfTiles,
                onnxResident: FormulaRecognitionService.shared.isModelResident,
                walBytes: walBytes,
                latencyP50Ms: lat.p50Ms,
                latencyP95Ms: lat.p95Ms
            )
        }
        view.addSubview(perfHUD)
        perfHUD.setVisible(showPerfHUD)
        #if DEBUG
        perfHUD.onRequestInkFeelDebug = { [weak self] in
            self?.toggleInkFeelDebugPanel()
        }
        #endif

        // Left-sliding bookshelf drawer (sits above floating bars)
        bookshelfDrawer.activeNotebookId = activeNotebookId
        bookshelfDrawer.currentPaperStyle = paperStyle
        bookshelfDrawer.isOpenInWorkspace = Self.isOpen
        bookshelfDrawer.onSelectNotebook = { [weak self] meta in self?.switchNotebook(to: meta) }
        bookshelfDrawer.onCreateNotebook = { [weak self] title, subject, cover, customCoverJPEG, style in
            guard let self else { return }
            switch self.library.createNotebookChecked(title: title, subject: subject, cover: cover, style: style, theme: self.paperTheme) {
            case .success(var meta):
                if let jpeg = customCoverJPEG, let savedName = self.library.saveCoverImageData(jpeg, for: meta.id) {
                    meta.customCoverImageName = savedName
                    _ = self.library.updateNotebook(meta)
                    NotebookCoverThumbnailView.invalidateCache(for: self.library.coverImageURL(fileName: savedName))
                }
                self.switchNotebook(to: meta)
                self.refreshNotebookLists()
            case .failure(let err):
                self.report("创建笔记失败：\(err.localizedDescription)")
            }
        }
        bookshelfDrawer.onUpdateNotebookMeta = { [weak self] _ in
            self?.syncTopChrome()
            self?.refreshNotebookLists()
        }
        bookshelfDrawer.onPresentPanel = { [weak self] vc in
            self?.present(vc, animated: true)
        }
        bookshelfDrawer.onDropImportURL = { [weak self] url in
            guard let self else { return }
            let ext = url.pathExtension.lowercased()
            if ext == "pdf", let canvas = self.canvasView {
                let pages = canvas.compositor.pdfRasterizer.loadPDF(url: url)
                if pages > 0 {
                    canvas.compositor.hasPDF = true
                    canvas.wakeDisplayLink()
                    self.showToast("已导入 PDF（\(pages) 页）")
                } else {
                    self.report("无法加载该 PDF 文件，请检查文件是否损坏或受密码保护。")
                }
            } else {
                self.importDocument(url)
            }
        }
        bookshelfDrawer.onRenameNotebook = { [weak self] meta in self?.promptRenameNotebook(meta) }
        bookshelfDrawer.onDeleteNotebook = { [weak self] meta in self?.requestSoftDeleteNotebook(meta) }
        bookshelfDrawer.onOpenTrash = { [weak self] in self?.presentTrash() }
        bookshelfDrawer.onImportMathnote = { [weak self] in
            self?.picking = .mathnote
            self?.openFilePicker(types: [UTType(importedAs: "org.sampifolio.mathnote", conformingTo: .json), .json])
        }
        bookshelfDrawer.onOpenAppSettings = { [weak self] in self?.presentAppSettings() }
        bookshelfDrawer.onRequestAlert = { [weak self] alert in self?.present(alert, animated: true) }
        bookshelfDrawer.onDockedWidthChanged = { [weak self] _ in
            guard let self else { return }
            self.sidebarWidth = 0
            self.canvasLeadingConstraint?.constant = 0
            self.overlayLeadingConstraint?.constant = 0
            self.chromeLeadingConstraint?.constant = 12
            self.hudLeadingConstraint?.constant = 12
            self.brushLeadingConstraint?.constant = 0
        }
        view.addSubview(bookshelfDrawer)

        let chromeLeading = topLeftPill.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12)
        let hudLeading = perfHUD.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12)
        let topLeftHidden = topLeftPill.topAnchor.constraint(equalTo: view.topAnchor, constant: 10)
        let topLeftShown = topLeftPill.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 4)
        let topRightHidden = topRightPill.topAnchor.constraint(equalTo: view.topAnchor, constant: 10)
        let topRightShown = topRightPill.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 4)
        let focusHidden = focusExitPill.topAnchor.constraint(equalTo: view.topAnchor, constant: 10)
        let focusShown = focusExitPill.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 4)
        topLeftTopHiddenConstraint = topLeftHidden
        topLeftTopShownConstraint = topLeftShown
        topRightTopHiddenConstraint = topRightHidden
        topRightTopShownConstraint = topRightShown
        focusExitTopHiddenConstraint = focusHidden
        focusExitTopShownConstraint = focusShown

        let brushBottom = brushWheel.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        brushBottomConstraint = brushBottom
        let brushLeading = brushWheel.leadingAnchor.constraint(equalTo: view.leadingAnchor)
        chromeLeadingConstraint = chromeLeading
        hudLeadingConstraint = hudLeading
        brushLeadingConstraint = brushLeading

        let preferredPanelWidth = sidePanel.widthAnchor.constraint(equalToConstant: 360)
        preferredPanelWidth.priority = UILayoutPriority(999)
        let preferredPanelBottom = sidePanel.bottomAnchor.constraint(equalTo: pagePill.topAnchor, constant: -10)
        preferredPanelBottom.priority = UILayoutPriority(750)
        let timerFree = timerPill.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16)
        let timerBeside = timerPill.trailingAnchor.constraint(equalTo: sidePanel.leadingAnchor, constant: -10)
        timerTrailingFreeConstraint = timerFree
        timerTrailingBesidePanelConstraint = timerBeside
        NSLayoutConstraint.activate([
            chromeLeading,

            perfHUD.topAnchor.constraint(equalTo: topLeftPill.bottomAnchor, constant: 6),
            hudLeading,
            perfHUD.widthAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.widthAnchor, constant: -20),

            topRightPill.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10),
            topRightPill.leadingAnchor.constraint(greaterThanOrEqualTo: topLeftPill.trailingAnchor, constant: 10),

            focusExitPill.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10),

            pagePill.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            pagePill.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -12),

            brushLeading,
            brushBottom,

            quickWheel.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            quickWheel.centerYAnchor.constraint(equalTo: view.centerYAnchor),

            quickCollapsedTab.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            quickCollapsedTab.centerYAnchor.constraint(equalTo: view.centerYAnchor),

            sidePanel.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -12),
            sidePanel.topAnchor.constraint(equalTo: topRightPill.bottomAnchor, constant: 10),
            sidePanel.bottomAnchor.constraint(lessThanOrEqualTo: pagePill.topAnchor, constant: -10),
            sidePanel.bottomAnchor.constraint(lessThanOrEqualTo: view.keyboardLayoutGuide.topAnchor, constant: -8),
            preferredPanelBottom,
            preferredPanelWidth,
            sidePanel.widthAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.widthAnchor, constant: -24),

            timerPill.topAnchor.constraint(equalTo: topRightPill.bottomAnchor, constant: 10),
            timerFree,

            spotlight.topAnchor.constraint(equalTo: view.topAnchor),
            spotlight.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            spotlight.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            spotlight.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            bookshelfDrawer.topAnchor.constraint(equalTo: view.topAnchor),
            bookshelfDrawer.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            bookshelfDrawer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bookshelfDrawer.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
        applyStatusBarPreference()
        syncTopChrome()
    }

    private func syncTopChrome() {
        collaboration.onSessionStateChanged = { [weak self] _ in
            self?.onboardingCoordinator.relayoutIfVisible()
            self?.syncTopChrome()
        }
        topLeftPill.updateCollabActive(collaboration.sessionState.isActive)
        if bookshelfDrawer.isOpen && bookshelfDrawer.activeNotebookId != activeNotebookId {
            bookshelfDrawer.activeNotebookId = activeNotebookId
            bookshelfDrawer.reloadList()
        }
        let title = library.loadNotebooks().first(where: { $0.id == activeNotebookId })?.title ?? "数学讲义"
        topLeftPill.update(title: title, mode: canvasMode)
        topRightPill.updateBookmark(pageOverlay.bookmarked)
        let geoVisible = geoExpanded
        topRightPill.updateGeoGebraActive(geoVisible)
        updateRightQuickTools()
        topRightPill.updateClassroomStates(scratchpadVisible: scratchpadExpanded)
    }

    private func captureCanvas(completion: @escaping (UIImage?) -> Void) {
        guard let canvas = canvasView else { completion(nil); return }
        let revision = overlayRevision
        let presentation = presentationRevision
        let notebook = activeNotebookId
        let bounds = canvas.bounds
        let offset = canvas.physics.offset
        let scale = canvas.physics.scale
        canvas.captureSnapshotImage { [weak self, weak canvas] image in
            guard let self, let canvas, let image, self.canvasView === canvas,
                  self.overlayRevision == revision, self.presentationRevision == presentation, self.activeNotebookId == notebook,
                  canvas.bounds == bounds, canvas.physics.offset == offset, canvas.physics.scale == scale else {
                completion(nil)
                return
            }
            let composed = self.overlayView.withChromeHidden {
                SFDesignTokens.renderSRGBImage(size: bounds.size, scale: image.scale, opaque: true) { context in
                    image.draw(in: bounds)
                    self.overlayView.layer.render(in: context)
                }
            }
            completion(composed)
        }
    }

    private func captureSelectionOrCanvas(preferSelection: Bool, completion: @escaping (UIImage?) -> Void) {
        captureCanvas { [weak self] full in
            guard let self, let full else { completion(nil); return }
            completion(self.croppedSnapshot(full, preferSelection: preferSelection))
        }
    }

    private func copyLassoSelection() {
        guard let selection = overlayView.lassoScreenRect else { return }
        let generation = selectionGeneration
        captureCanvas { [weak self] full in
            guard let self, generation == self.selectionGeneration,
                  self.overlayView.lassoScreenRect == selection else { return }
            guard let full, let image = self.croppedSnapshot(full, preferSelection: true, requireSelection: true),
                  self.clipboard.copyImage(image) else {
                self.showToast("选区截图失败，请重新圈选")
                return
            }
            self.showToast("已拷贝选区，可跨页或跨应用粘贴")
        }
    }

    private func croppedSnapshot(_ full: UIImage, preferSelection: Bool, requireSelection: Bool = false) -> UIImage? {
        guard preferSelection, let rect = overlayView.lassoScreenRect, let cg = full.cgImage else {
            return requireSelection ? nil : full
        }
        let scale = full.scale
        // Selection chrome is hidden by `captureCanvas()`; keep a tight 4pt clean margin.
        let padded = rect.insetBy(dx: -4, dy: -4)
        let imgBounds = CGRect(x: 0, y: 0, width: cg.width, height: cg.height)
        let pxRect = CGRect(
            x: padded.minX * scale,
            y: padded.minY * scale,
            width: padded.width * scale,
            height: padded.height * scale
        ).integral.intersection(imgBounds)
        guard pxRect.width >= 8, pxRect.height >= 8, let cropped = cg.cropping(to: pxRect) else {
            return requireSelection ? nil : full
        }
        return UIImage(cgImage: cropped, scale: scale, orientation: .up)
    }

    /// Renders a clean, grid-free, selection-chrome-free image strictly for OCR / Formula recognition.
    /// Uses pure white background for light themes (or pure black for chalk-on-dark themes so preprocessors
    /// auto-invert cleanly to black ink on white paper).
    private func captureCleanForOCR(preferSelection: Bool, completion: @escaping (UIImage?) -> Void) {
        guard let canvas = canvasView, let eng = engine else {
            completion(nil)
            return
        }
        let targetWorldRect: CGRect
        if preferSelection, let selWorld = canvas.querySelectionWorldRect() {
            let pad = max(8.0, min(20.0, min(selWorld.width, selWorld.height) * 0.08))
            targetWorldRect = selWorld.insetBy(dx: -pad, dy: -pad)
        } else {
            let tl = canvas.physics.screenToWorld(.zero)
            let br = canvas.physics.screenToWorld(CGPoint(x: canvas.bounds.width, y: canvas.bounds.height))
            let viewWorld = CGRect(
                x: min(tl.x, br.x),
                y: min(tl.y, br.y),
                width: abs(br.x - tl.x),
                height: abs(br.y - tl.y)
            )
            targetWorldRect = viewWorld.width >= 16 && viewWorld.height >= 16
                ? viewWorld
                : CGRect(x: 0, y: 0, width: 1190, height: 1684)
        }
        let formulas = pageOverlay.cards.compactMap { card -> SFFormulaItem? in
            if case .formula(let item) = card { return item }
            return nil
        }
        let expectedRev = overlayRevision
        canvas.compositor.renderOffscreenCleanRegionAsync(
            engine: eng,
            pageIndex: canvas.currentPageIndex,
            worldRect: targetWorldRect,
            isDarkInkTheme: paperTheme.isDark,
            pageFormulas: formulas,
            includePDF: canvas.compositor.hasPDF,
            maxOutputDim: 1536
        ) { [weak self] cgImage in
            guard let self = self, self.overlayRevision == expectedRev else { return }
            if let cg = cgImage {
                completion(UIImage(cgImage: cg, scale: 1.0, orientation: .up))
            } else {
                // Fallback to chrome-free screen snapshot only if offscreen render failed.
                self.captureSelectionOrCanvas(preferSelection: preferSelection, completion: completion)
            }
        }
    }

    private func pasteFromClipboard(at worldPoint: CGPoint? = nil) {
        guard overlayReadable, let payload = clipboard.read() else {
            showToast("剪贴板为空")
            return
        }
        switch payload {
        case .card(let card):
            insert(card, centeredAt: worldPoint, preserveStyle: true, successMessage: "已粘贴卡片")
        case .image(let img):
            let revision = overlayRevision
            DispatchQueue.global(qos: .userInitiated).async {
                let maxSide = max(img.size.width, img.size.height)
                let scaleFactor = maxSide > 1200 ? 1200 / maxSide : 1.0
                let targetSize = CGSize(width: max(1, img.size.width * scaleFactor), height: max(1, img.size.height * scaleFactor))
                guard let resized = SFDesignTokens.renderSRGBImage(size: targetSize, scale: 1.0, opaque: true, draw: { _ in
                    img.draw(in: CGRect(origin: .zero, size: targetSize))
                }), let data = resized.jpegData(compressionQuality: 0.78) else { return }
                let dispScale = 400 / max(1, max(targetSize.width, targetSize.height))
                let rect = CGRect(x: 0, y: 0, width: max(80, targetSize.width * dispScale), height: max(60, targetSize.height * dispScale))
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.overlayRevision == revision else { return }
                    self.insert(.image(SFImageCard(worldRect: rect, fileName: "clipboard.jpg", caption: "剪贴板图片"), data), centeredAt: worldPoint, successMessage: "已粘贴图片")
                }
            }
        case .string(let raw):
            let looksLikeLatex = raw.contains("\\") || raw.contains("∫") || raw.contains("∑") || raw.contains("√") || raw.contains("^")
            if looksLikeLatex {
                let cleaned = SFLatexSanitizer.sanitize(raw)
                insert(.formula(SFFormulaItem(worldRect: CGRect(x: 0, y: 0, width: 420, height: 80), latex: cleaned)), centeredAt: worldPoint, successMessage: "已粘贴为 LaTeX 公式")
            } else {
                insert(.text(SFTextCard(worldRect: CGRect(x: 0, y: 0, width: 360, height: 100), text: raw)), centeredAt: worldPoint, successMessage: "已粘贴为文本卡片")
            }
        }
    }

    private func handleDockAction(_ action: MovableToolDockView.DockAction) {
        switch action {
        case .undo:
            undoCoordinator.undo { [weak self] record in
                guard let self else { return }
                self.showToast(record.map { "已撤销\($0.label)" } ?? "没有可撤销的操作")
                self.scheduleWebPageSnapshot()
            }
        case .redo:
            undoCoordinator.redo { [weak self] record in
                guard let self else { return }
                self.showToast(record.map { "已重做\($0.label)" } ?? "没有可重做的操作")
                self.scheduleWebPageSnapshot()
            }
        case .dockSettings:
            present(ToolDockSettingsViewController(), animated: true)
        case .paperSettings:
            presentNotebookShelf()
        case .insert:
            presentInsertHub()
        case .clearPage:
            confirmAndClearCurrentPage()
        }
    }

    private func confirmAndClearCurrentPage() {
        guard engine != nil else { return }
        let alert = SFGlassDialog(
            title: "清空本页笔迹？",
            message: "将清除当前页全部手写笔迹（不影响 PDF 背景与浮层卡片），清空后可通过撤销恢复。",
            preferredStyle: .alert
        )
        alert.addAction(SFDialogAction(title: "取消", style: .cancel))
        alert.addAction(SFDialogAction(title: "清空本页", style: .destructive) { [weak self] _ in
            self?.performClearCurrentPage()
        })
        present(alert, animated: true)
    }

    private func performClearCurrentPage() {
        guard let eng = engine else { return }
        canvasView?.prepareForClear()
        pendingWebLaserPoints.removeAll()
        pendingWebStrokePoints.removeAll()
        let removed = sf_engine_clear_page(eng)
        scheduleWebPageSnapshot(delay: 0.05)
        overlayView.lassoScreenRect = nil
        if removed > 0 {
            undoCoordinator.syncInkMutationIfCommitted(label: "清空本页")
            let pid = pageIDString(at: Int(canvasView?.currentPageIndex ?? 0))
            thumbnailService.invalidate(notebookId: activeNotebookId, pageId: pid)
            refreshActiveReferenceShelf()
            showToast("已清空本页 \(removed) 条笔迹（可撤销）")
        } else {
            showToast("当前页暂无可清空笔迹")
        }
        syncUndoRedoState()
        canvasView?.wakeDisplayLink()
    }

    private func handleQuickWheelAction(_ action: QuickActionWheelView.Action) {
        handleQuickToolAction(action.toolID)
    }

    private func handleQuickToolAction(_ tool: SFQuickToolID) {
        if let kind = tool.windowKind {
            switch tool {
            case .ocrFormula, .ocrText:
                let targetMode: SFOCRMode = (tool == .ocrFormula) ? .formula : .text
                let targetModeKey = (tool == .ocrFormula) ? "formula" : "text"
                let ocrID = SFFloatingWindowID(workspaceId: floatingWindows.workspaceId, kind: .ocrResult)
                if floatingWindows.activeOCRMode() == targetModeKey {
                    if floatingWindows.minimizeExpanded(kind: .ocrResult) { return }
                    if floatingWindows.recallCollapsed(kind: .ocrResult) { return }
                } else if let existing = floatingWindows.entries[ocrID]?.controller as? OCRResultViewController {
                    existing.switchMode(targetMode)
                    floatingWindows.updateWindowTitle(targetMode == .formula ? "公式识别" : "文字识别", for: ocrID)
                    floatingWindows.expand(ocrID)
                    return
                }
            default:
                if floatingWindows.minimizeExpanded(kind: kind) { return }
                if floatingWindows.recallCollapsed(kind: kind) { return }
            }
        }
        switch tool {
        case .image:
            picking = .image
            openFilePicker(types: [.image])
        case .formula:
            presentFormulaEditor()
        case .graph:
            presentCalculator()
        case .calculator:
            openFloatingScientificCalculator()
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
        case .scratchpad:
            openHandwritingScratchpad()
        }
    }

    private func applyStatusBarPreference() {
        let hide = AppSettingsViewController.isStatusBarHiddenPreferred()
        let baseHidden: CGFloat = 10
        let baseShown: CGFloat = 4
        topLeftTopHiddenConstraint?.constant = baseHidden
        topLeftTopShownConstraint?.constant = baseShown
        topRightTopHiddenConstraint?.constant = baseHidden
        topRightTopShownConstraint?.constant = baseShown
        focusExitTopHiddenConstraint?.constant = baseHidden
        focusExitTopShownConstraint?.constant = baseShown
        topLeftTopHiddenConstraint?.isActive = hide
        topLeftTopShownConstraint?.isActive = !hide
        topRightTopHiddenConstraint?.isActive = hide
        topRightTopShownConstraint?.isActive = !hide
        focusExitTopHiddenConstraint?.isActive = hide
        focusExitTopShownConstraint?.isActive = !hide
        setNeedsStatusBarAppearanceUpdate()
        setNeedsUpdateOfScreenEdgesDeferringSystemGestures()
        view.setNeedsLayout()
    }

    private func updateRightQuickTools() {
        let layout = SFQuickToolsPreferences.layout()
        let temporarilySuppressed = focusMode || sidePanel.isShowing
        let expandedKinds = floatingWindows.expandedKinds()
        let collapsedKinds = floatingWindows.collapsedKinds()
        let ocrMode = floatingWindows.activeOCRMode()
        quickWheel.updateWindowStates(expanded: expandedKinds, collapsed: collapsedKinds, activeOCRMode: ocrMode)
        quickBar.updateWindowStates(expanded: expandedKinds, collapsed: collapsedKinds, activeOCRMode: ocrMode)

        if layout == .hidden || temporarilySuppressed {
            quickWheel.cancelMidRingSlide()
            quickWheel.isHidden = true
            quickBar.isHidden = true
            quickCollapsedTab.isHidden = true
            quickWheel.accessibilityElementsHidden = true
            quickBar.accessibilityElementsHidden = true
            quickCollapsedTab.accessibilityElementsHidden = true
            return
        }

        switch layout {
        case .wheel:
            quickBar.isHidden = true
            quickBar.accessibilityElementsHidden = true
            if quickWheel.isCollapsingAnimation {
                quickWheel.isHidden = false
                quickWheel.accessibilityElementsHidden = true
                return
            }
            let expanded = !quickToolsManuallyCollapsed && quickWheel.isExpanded
            quickWheel.isHidden = !expanded
            quickWheel.accessibilityElementsHidden = !expanded
            quickCollapsedTab.isHidden = expanded
            quickCollapsedTab.accessibilityElementsHidden = expanded
        case .bar:
            quickWheel.cancelMidRingSlide()
            quickWheel.isHidden = true
            quickWheel.accessibilityElementsHidden = true
            let collapsed = quickToolsManuallyCollapsed
            quickBar.isHidden = collapsed
            quickBar.accessibilityElementsHidden = collapsed
            quickCollapsedTab.isHidden = !collapsed
            quickCollapsedTab.accessibilityElementsHidden = !collapsed
        case .hidden:
            break
        }
    }

    private func presentQuickToolsSettings() {
        let vc = QuickToolsSettingsViewController(workspaceId: floatingWindows.workspaceId)
        vc.onChanged = { [weak self] in
            self?.quickWheel.reloadPreferences()
            self?.quickBar.reloadPreferences()
            self?.updateRightQuickTools()
            self?.view.setNeedsLayout()
        }
        present(vc, animated: true)
    }

    private func presentPaletteEditor(initialSlotIndex: Int?) {
        present(makeConfiguredPaletteEditor(initialSlotIndex: initialSlotIndex), animated: true)
    }

    private func makeConfiguredPaletteEditor(initialSlotIndex: Int?) -> InkPaletteEditorViewController {
        let editor = InkPaletteEditorViewController(
            initialSlotIndex: initialSlotIndex,
            currentBrushColorARGB: brush.colorARGB,
            activeSlotID: activeBrushSlotID,
            isErasing: brush.tool == .eraser
        )
        editor.onSaved = { [weak self] _, resolvedColor, resolvedSlotID in
            guard let self else { return }
            self.activeBrushSlotID = resolvedSlotID
            if self.brush.tool != .eraser {
                self.brush.colorARGB = resolvedColor
                self.dock.syncBrush(self.brush)
                self.canvasView?.applyBrush(self.brush)
                self.splitCompare.applyBrush(self.brush)
            }
            self.brushWheel.reloadPalette()
            self.brushBar.reloadPalette()
            self.syncBrushControls()
        }
        return editor
    }

    private func handleQuickWheelBrushIntent(_ intent: QuickActionWheelView.BrushIntent) {
        if [.pen, .pencil, .highlighter].contains(brush.tool) {
            lastWritingBrushTool = brush.tool
            if brush.tool == .pen { lastWritingBrushNib = brush.nibStyle }
        }
        var next = brush
        switch intent {
        case .toggleWritingAndEraser:
            if next.tool == .eraser {
                next.tool = lastWritingBrushTool
                if next.tool == .pen { next.nibStyle = lastWritingBrushNib }
            } else {
                next.tool = .eraser
            }
        case .selectTool(let tool, let nib):
            next.tool = tool
            if let nib { next.nibStyle = nib }
            if [.pen, .pencil, .highlighter].contains(tool) {
                lastWritingBrushTool = tool
                if let nib { lastWritingBrushNib = nib }
            }
        case .cycleColor:
            guard [.pen, .pencil, .highlighter].contains(next.tool) else { return }
            let slots = SFInkPaletteStore.loadSlots()
            guard !slots.isEmpty else { return }
            if let idx = slots.firstIndex(where: { $0.colorARGB == (0xFF000000 | (next.colorARGB & 0x00FFFFFF)) }) {
                let target = slots[(idx + 1) % slots.count]
                next.colorARGB = target.colorARGB
                activeBrushSlotID = target.id
            } else {
                next.colorARGB = slots[0].colorARGB
                activeBrushSlotID = slots[0].id
            }
        case .selectColor(let argb):
            guard [.pen, .pencil, .highlighter].contains(next.tool) else { return }
            next.colorARGB = argb
            activeBrushSlotID = SFInkPaletteStore.loadSlots().first(where: { $0.colorARGB == (0xFF000000 | (argb & 0x00FFFFFF)) })?.id
        case .toggleEraserMode:
            guard next.tool == .eraser else { return }
            next.eraserMode = next.eraserMode == SFEraserMode.stroke.rawValue
                ? SFEraserMode.precision.rawValue
                : SFEraserMode.stroke.rawValue
        case .selectEraserMode(let mode):
            guard next.tool == .eraser else { return }
            next.eraserMode = mode
        case .cycleWidthStep:
            let isStrokeEraser = next.tool == .eraser && next.eraserMode == SFEraserMode.stroke.rawValue
            guard !isStrokeEraser, [.pen, .pencil, .highlighter, .eraser].contains(next.tool) else { return }
            let steps = SFBrushWidthScale.steps(for: next.tool)
            if let strictlyGreater = steps.first(where: { $0 > next.width + 0.01 }) {
                next.width = strictlyGreater
            } else if let first = steps.first {
                next.width = first
            }
        case .selectWidth(let width):
            let isStrokeEraser = next.tool == .eraser && next.eraserMode == SFEraserMode.stroke.rawValue
            guard !isStrokeEraser else { return }
            next.width = width
        case .openPaletteEditor:
            guard [.pen, .pencil, .highlighter].contains(next.tool) else { return }
            presentPaletteEditor(initialSlotIndex: nil)
            return
        case .clearCurrentPage:
            confirmAndClearCurrentPage()
            return
        }
        guard next != brush else { return }
        brush = next
        overlayView.editingCards = next.tool == .pointer
        if next.tool != .lasso, let engine {
            sf_engine_clear_selection(engine)
            overlayView.lassoScreenRect = nil
        }
        dock.syncBrush(next)
        syncBrushControls()
        canvasView?.applyBrush(next)
        splitCompare.applyBrush(next)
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
                self.overlayView.onClearSelection?()
                self.brush.tool = .text
                self.overlayView.editingCards = false
                self.dock.syncBrush(self.brush)
                self.syncBrushControls()
                self.canvasView?.applyBrush(self.brush)
                self.view.setNeedsLayout()
                self.showToast("轻点画布插入文本卡片")
            case .excalidraw:
                self.presentAssetHub()
            case .formula:
                self.presentFormulaEditor()
            case .formulaLibrary:
                self.presentFormulaLibrary()
            case .scientificCalc:
                self.openFloatingScientificCalculator()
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
            case .ocrFormula:
                self.presentOCR(mode: .formula)
            case .ocrText:
                self.presentOCR(mode: .text)
            }
        }
        if useSideDock {
            sidePanel.show(vc, title: "插入画布", in: self, style: .insertOnly)
        } else {
            presentSheet(vc)
        }
    }

    private func handleAppearanceOrPaperThemeChanged() {
        canvasView?.applyPaper(style: paperStyle, theme: paperTheme, opacity: paperOpacity, densityScale: density)
        splitCompare.compareCanvasView?.syncAppearance()
        thumbnailService.invalidateNotebook(activeNotebookId)
        refreshActiveReferenceShelf()
    }

    private func presentMathToolboxHub() {
        let vc = MathToolboxHubViewController()
        let useSideDock = view.safeAreaLayoutGuide.layoutFrame.width >= 900
        vc.isEmbedded = useSideDock
        vc.isCompact = topRightPill.isCompact
        vc.bookmarked = pageOverlay.bookmarked
        vc.geoActive = geoExpanded
        vc.scratchpadActive = scratchpadExpanded
        vc.browserActive = browserExpanded
        vc.slidevActive = slidevExpanded
        vc.pythonActive = pythonExpanded
        vc.onAction = { [weak self] action in
            guard let self else { return }
            if useSideDock { self.sidePanel.hide() }
            switch action {
            case .openReference:
                self.presentReferenceShelf()
            case .toggleBookmark:
                self.toggleCurrentPageBookmark()
            case .ocrFormula:
                self.presentOCR(mode: .formula)
            case .ocrText:
                self.presentOCR(mode: .text)
            case .openAI:
                self.presentAITutor(attachCanvas: true)
            case .toggleGeoGebra:
                if self.geoExpanded {
                    self.floatingWindows.minimize(self.geoWindowID)
                } else {
                    self.openOfflineGeoGebraWindow(initialCommands: nil)
                }
            case .toggleScratchpad:
                if self.scratchpadExpanded {
                    self.floatingWindows.minimize(self.scratchpadWindowID)
                } else {
                    self.openHandwritingScratchpad()
                }
                self.syncTopChrome()
            case .openScientificCalc:
                self.openFloatingScientificCalculator()
            case .openExcalidraw:
                self.presentAssetHub()
            case .toggleBrowser:
                if self.browserExpanded {
                    self.floatingWindows.minimize(self.browserWindowID)
                } else {
                    self.openFloatingBrowser(initialURL: nil)
                }
            case .togglePython:
                if self.pythonExpanded { self.floatingWindows.minimize(self.pythonWindowID) }
                else { self.openPython() }
            case .toggleSlidev:
                self.toggleSlidevFromToolbox()
            }
        }
        if useSideDock {
            sidePanel.show(vc, title: "数学工具箱", in: self, style: .minimal)
        } else {
            presentSheet(vc)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self, weak vc] in
            guard let self, let vc else { return }
            self.onboardingCoordinator.panel(.mathToolboxHub, host: vc.view, targets: [vc.guideAnchor])
        }
    }

    private func presentMoreHub() {
        let vc = MoreHubViewController()
        let useSideDock = view.safeAreaLayoutGuide.layoutFrame.width >= 900
        vc.isEmbedded = useSideDock
        vc.compareActive = splitCompare.isOpen
        vc.focusActive = focusMode
        vc.timerActive = !timerPill.isHidden
        vc.spotlightActive = !spotlight.isHidden
        vc.projectionMenuProvider = { [weak self] in self?.makeProjectionMenu() ?? UIMenu() }
        vc.tapeCount = pageOverlay.cards.reduce(0) { count, card in
            if case .tape = card { return count + 1 }
            return count
        }
        vc.onAction = { [weak self] action in
            guard let self else { return }
            if useSideDock {
                self.sidePanel.hide()
            }
            switch action {
            case .exportPDF:
                self.exportCurrentPage(.pdf)
            case .exportAllPDF:
                self.exportAllPagesPDF()
            case .exportPNG:
                self.exportCurrentPage(.png)
            case .toggleCompare:
                self.toggleSplitCompare()
            case .toggleFocusMode:
                self.toggleFocusMode()
            case .openCollab:
                self.presentCollaboration()
            case .openProblemBank:
                self.presentProblemBank()
            case .openResourceCenter:
                self.presentResourceCenter()
            case .openFormulaLibrary:
                self.presentFormulaLibrary()
            case .openAppSettings:
                self.presentAppSettings()
            case .openTimer:
                self.timerPill.isHidden.toggle()
                if self.timerPill.isHidden { self.timerPill.pause() }
                self.syncTopChrome()
            case .openSpotlight:
                if self.spotlight.isHidden {
                    self.spotlight.presentSpotlight()
                } else {
                    self.spotlight.closeSpotlight()
                }
                self.syncTopChrome()
            case .tapeHideAll:
                self.applyTapeBulkAction(revealed: false)
            case .tapeRevealAll:
                self.applyTapeBulkAction(revealed: true)
            case .tapeClearAll:
                self.confirmClearAllTapes()
            }
        }
        if useSideDock {
            sidePanel.show(
                vc,
                title: "更多",
                in: self,
                style: .minimal,
                trailingAction: .init(symbol: "gearshape.fill", accessibilityLabel: "应用设置") { [weak self] in
                    self?.sidePanel.hide()
                    self?.presentAppSettings()
                }
            )
        } else {
            presentSheet(vc)
        }
        panelHint(.handoutPdfExport, vc)
    }

    private func makeProjectionMenu() -> UIMenu {
        ProjectionMenu.make(source: presentationContentSource, mode: presentationMode,
                            fit: UserDefaults.standard.integer(forKey: "sf.projection.fitMode"),
                            frozenBackdrop: countdownUsesFrozenFrame,
                            hasCountdown: timerPill.countdownRemaining != nil) { [weak self] command in
            self?.selectProjection(command)
        }
    }

    private func refreshBrowserProjection() {
        guard presentationContentSource == .browserFullscreen, presentationMode == .live else { return }
        NotificationCenter.default.post(name: .sfProjectionChanged, object: self)
    }

    func selectProjection(_ command: ProjectionCommand) {
        switch command {
        case .source(let source):
            if source == .splitClean && projectedSlides == nil {
                presentationContentSource = .canvasOnly
                showToast("未打开 Slidev 课件，已切回纯净画布")
            } else {
                presentationContentSource = source
            }
        case .countdown(let minutes):
            timerPill.startCountdown(minutes: minutes)
            timerPill.isHidden = false
            presentationContentSource = .countdown
        case .countdownBackdrop(let frozen):
            countdownUsesFrozenFrame = frozen
        case .output(let mode):
            presentationMode = mode
        case .fit(let value):
            UserDefaults.standard.set(value, forKey: "sf.projection.fitMode")
        }
        NotificationCenter.default.post(name: .sfProjectionChanged, object: self)
        if case .source(.splitClean) = command, presentationContentSource == .canvasOnly { return }
        let connected = PresentationSceneDelegate.hasConnectedExternalDisplay
        if case .source(.browserFullscreen) = command, projectedBrowser == nil {
            showToast(connected ? "等待内置浏览器加载网页，加载后将自动投影" : "未连接外接显示器，已保存设置。连接并加载内置浏览器网页后将自动投影")
        } else if !connected {
            showToast("未连接外接显示器（已保存投影设置）")
        } else {
            switch command {
            case .output(.live): showToast("外接投影：已恢复实时同步")
            case .output(.frozen): showToast("外接投影：已冻结当前画面")
            case .output(.black): showToast("外接投影：已黑屏遮盖")
            case .fit(let value): showToast(value == 0 ? "外接投影：完整适配画面" : "外接投影：铺满裁切")
            default: break
            }
        }
    }

    private func confirmClearAllTapes() {
        let tapeCount = pageOverlay.cards.reduce(0) { count, card in
            if case .tape = card { return count + 1 }
            return count
        }
        guard tapeCount > 0 else { return }
        let pageIdx = canvasView?.currentPageIndex ?? 0
        let alert = SFGlassDialog(
            title: "清除本页 \(tapeCount) 条答案胶带？",
            message: "其他笔迹、图片与卡片将保留。",
            preferredStyle: .alert
        )
        alert.addAction(SFDialogAction(title: "取消", style: .cancel))
        alert.addAction(SFDialogAction(title: "清除", style: .destructive) { [weak self] _ in
            guard let self, self.canvasView?.currentPageIndex == pageIdx else { return }
            self.applyTapeBulkAction(revealed: nil)
        })
        present(alert, animated: true)
    }

    private func currentTaskContext() -> SFAsyncTaskContext {
        let pageIdx = Int(canvasView?.currentPageIndex ?? 0)
        return SFAsyncTaskContext(
            workspaceId: floatingWindows.workspaceId,
            notebookId: activeNotebookId,
            pageId: pageIDString(at: pageIdx),
            requestId: UUID(),
            revision: overlayRevision
        )
    }

    private func openHandwritingScratchpad() {
        floatingWindows.openOrRecall(
            kind: .scratchpad,
            title: "随堂草稿纸",
            minSize: CGSize(width: 300, height: 260),
            onBeforeClose: { [weak self] allow in
                guard let self else { allow(true); return }
                let id = SFFloatingWindowID(workspaceId: self.floatingWindows.workspaceId, kind: .scratchpad)
                if let vc = self.floatingWindows.entries[id]?.controller as? HandwritingScratchpadViewController {
                    vc.persistNow()
                }
                allow(true)
            }
        ) { [weak self] in
            let vc = HandwritingScratchpadViewController(
                workspaceKey: self?.floatingWindows.workspaceId ?? "default",
                initialPaperStyle: self?.paperStyle ?? .dot,
                currentCanvasPaperStyleProvider: { [weak self] in self?.paperStyle ?? .dot }
            )
            vc.onInsertImageToNote = { [weak self] img in
                guard let self, let data = img.pngData() else { return }
                let sz = CGSize(width: min(360, max(120, img.size.width * 0.6)), height: min(280, max(80, img.size.height * 0.6)))
                let card = SFImageCard(worldRect: CGRect(origin: CGPoint(x: 40, y: 40), size: sz), fileName: "scratchpad-\(UUID().uuidString.prefix(6)).png", caption: "草稿")
                self.insert(.image(card, data), successMessage: "已将草稿插入当前页")
            }
            vc.onSendImageToOCR = { [weak self] img in
                self?.openOCRWindow(sourceImage: img, mode: .formula, sourceLabel: "随堂草稿纸")
            }
            vc.onSendImageToAI = { [weak self] img in
                self?.presentAITutor(attachCanvas: true, explicitSource: img, explicitLabel: "随堂草稿纸")
            }
            return vc
        }
    }

    private func insertProblemToCurrentPage(_ problem: SFProblemMeta) {
        if let fileName = problem.imageFileName,
           let data = library.loadProblemImage(fileName: fileName),
           let img = UIImage(data: data) {
            let maxW: CGFloat = 360
            let scale = img.size.width > 0 ? min(1, maxW / img.size.width) : 1
            let size = CGSize(width: max(120, img.size.width * scale), height: max(80, img.size.height * scale))
            let card = SFImageCard(worldRect: CGRect(origin: CGPoint(x: 36, y: 48), size: size), fileName: fileName, caption: problem.title)
            insert(.image(card, data), successMessage: "已插入题目：\(problem.title)")
        } else if !problem.latex.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let cleaned = SFLatexSanitizer.sanitize(problem.latex)
            insert(.formula(SFFormulaItem(worldRect: CGRect(x: 36, y: 48, width: 420, height: 96), latex: cleaned)), successMessage: "已插入题目：\(problem.title)")
        } else {
            let tags = problem.effectiveTags.joined(separator: " / ")
            let body = [problem.title, tags.isEmpty ? nil : "标签：\(tags)", problem.stage.rawValue].compactMap { $0 }.joined(separator: "\n")
            insert(.text(SFTextCard(worldRect: CGRect(x: 36, y: 48, width: 380, height: 110), text: body)), successMessage: "已插入题目：\(problem.title)")
        }
    }

    private func openOCRWindow(sourceImage: UIImage, mode: SFOCRMode, sourceLabel: String, selection: (rect: CGRect, generation: UInt64, inkSequence: UInt64)? = nil) {
        let origin = currentTaskContext()
        let noteTitle = library.loadNotebooks().first(where: { $0.id == activeNotebookId })?.title ?? activeNotebookId
        let pageNum = Int(canvasView?.currentPageIndex ?? 0) + 1
        let tag = "\(sourceLabel) · \(noteTitle) 第 \(pageNum) 页"
        floatingWindows.forceClose(SFFloatingWindowID(workspaceId: floatingWindows.workspaceId, kind: .ocrResult))
        floatingWindows.openOrRecall(
            kind: .ocrResult,
            title: mode == .formula ? "公式识别" : "文字识别",
            minSize: CGSize(width: 320, height: 320)
        ) { [weak self] in
            let vc = OCRResultViewController(sourceImage: sourceImage, mode: mode, sourceTag: tag)
            vc.canReplaceOriginal = selection != nil
            vc.isEmbedded = true
            vc.onModeChanged = { [weak self] nextMode in
                guard let self else { return }
                let ocrID = SFFloatingWindowID(workspaceId: self.floatingWindows.workspaceId, kind: .ocrResult)
                self.floatingWindows.updateWindowTitle(nextMode == .formula ? "公式识别" : "文字识别", for: ocrID)
            }
            vc.onClosePanel = { [weak self] in
                guard let self else { return }
                self.floatingWindows.minimize(SFFloatingWindowID(workspaceId: self.floatingWindows.workspaceId, kind: .ocrResult))
            }
            vc.onConfirmInsert = { [weak self] _ in
                guard let self else { return false }
                let pageIdx = Int(self.canvasView?.currentPageIndex ?? 0)
                return origin.matches(workspaceId: self.floatingWindows.workspaceId, notebookId: self.activeNotebookId,
                                      pageId: self.pageIDString(at: pageIdx), revision: self.overlayRevision)
            }
            vc.onCommitFormula = { [weak self] item, completion in
                guard let self else { completion(false); return }
                self.insert(.formula(item), successMessage: "已插入公式", completion: completion)
            }
            vc.onInsertFormula = { [weak self] item in
                self?.insert(.formula(item), successMessage: "已插入公式")
            }
            vc.onReplaceFormula = { [weak self] item, completion in
                guard let self, let selection, let eng = self.engine,
                      self.selectionGeneration == selection.generation,
                      sf_engine_undo_push_seq(eng) == selection.inkSequence,
                      let current = self.canvasView?.querySelectionWorldRect(), current == selection.rect,
                      let page = self.canvasView?.currentPageIndex else {
                    completion(false); return
                }
                var positioned = item
                positioned.worldRect.origin = CGPoint(x: current.midX - item.worldRect.width / 2, y: current.midY - item.worldRect.height / 2)
                let before = self.pageOverlay
                var after = before
                after.cards.append(.formula(positioned))
                self.undoCoordinator.performCompositeTransaction(label: "公式替换", pageIndex: page, before: before, after: after, mutateInk: {
                    sf_engine_delete_selection(eng) > 0
                }) { [weak self] success in
                    if success {
                        if let self {
                            self.selectionGeneration &+= 1
                            self.overlayView.lassoScreenRect = nil
                            self.showToast("已替换为公式（可一键撤销）")
                        }
                    }
                    completion(success)
                }
            }
            vc.onCommitText = { [weak self] card, completion in
                guard let self else { completion(false); return }
                self.insert(.text(card), successMessage: "已插入文本卡片", completion: completion)
            }
            vc.onInsertText = { [weak self] card in
                self?.insert(.text(card), successMessage: "已插入文本卡片")
            }
            vc.onSendToAI = { [weak self] content, mode in
                let prompt = mode == .formula ? "$$\n\(content)\n$$" : content
                self?.presentAITutor(attachCanvas: false, initialPrompt: prompt)
            }
            vc.onSendToPython = { [weak self] latex in
                let quoted = latex.replacingOccurrences(of: "\\", with: "\\\\")
                    .replacingOccurrences(of: "'", with: "\\'")
                    .replacingOccurrences(of: "\n", with: "\\n")
                    .replacingOccurrences(of: "\r", with: "\\r")
                self?.openPython(source: "from sympy.parsing.latex import parse_latex\nexpr = parse_latex('\(quoted)')\nsp.simplify(expr)")
            }
            vc.onSendToGeoGebra = { [weak self] latex in
                self?.openOfflineGeoGebraWindow(initialCommands: latex)
            }
            vc.onSendToCalculator = { [weak self] expr in
                self?.presentCalculator(initialExpression: expr)
            }
            return vc
        }
    }

    private func presentFormulaLibrary() {
        floatingWindows.openOrRecall(kind: .formulaLibrary, title: "公式速查库") { [weak self] in
            let vc = FormulaLibraryViewController()
            vc.isEmbedded = true
            vc.onInsertFormula = { [weak self] item in
                self?.insert(.formula(item), successMessage: "已插入公式")
            }
            return vc
        }
    }

    private func refreshNotebookLists() {
        activeProblemBank?.refreshLibrary()
        let trashCount = trashStore.activeCount()
        bookshelfDrawer.activeNotebookId = activeNotebookId
        bookshelfDrawer.trashCount = trashCount
        bookshelfDrawer.reloadList()
        if let rc = activeResourceCenter {
            rc.trashCount = trashCount
            rc.reloadContent()
        }
    }

    private func presentResourceCenter() {
        floatingWindows.openOrRecall(kind: .resourceCenter, title: "资源中心") { [weak self] in
            let vc = ResourceCenterViewController()
            vc.isEmbedded = true
            if let lib = self?.library { vc.library = lib }
            vc.isNotebookTrashed = { [weak self] id in self?.trashStore.isNotebookTrashed(id) ?? false }
            self?.activeResourceCenter = vc
            vc.onSelectNotebook = { [weak self] meta in self?.switchNotebook(to: meta) }
            vc.onCreateNotebook = { [weak self] in
                guard let self else { return }
                let sheet = NewNotebookSheetViewController(mode: .create(defaultStyle: self.paperStyle))
                sheet.onCreate = { [weak self] title, subject, cover, customJPEG, style in
                    guard let self else { return }
                    switch self.library.createNotebookChecked(title: title, subject: subject, cover: cover, style: style, theme: self.paperTheme) {
                    case .success(var meta):
                        if let jpeg = customJPEG, let savedName = self.library.saveCoverImageData(jpeg, for: meta.id) {
                            meta.customCoverImageName = savedName
                            _ = self.library.updateNotebook(meta)
                            NotebookCoverThumbnailView.invalidateCache(for: self.library.coverImageURL(fileName: savedName))
                        }
                        self.switchNotebook(to: meta)
                        self.refreshNotebookLists()
                    case .failure(let err):
                        self.report("创建笔记失败：\(err.localizedDescription)")
                    }
                }
                self.present(SFGlassPanelController(root: sheet, width: 460), animated: true)
            }
            vc.trashCount = self?.trashStore.activeCount() ?? 0
            vc.onOpenTrash = { [weak self] in self?.presentTrash() }
            vc.onDeleteNotebook = { [weak self] meta in
                self?.requestSoftDeleteNotebook(meta)
            }
            vc.onUpdateNotebookMeta = { [weak self] _ in
                self?.syncTopChrome()
                self?.refreshNotebookLists()
            }
            vc.onDropImportURL = { [weak self] url in
                guard let self else { return }
                let ext = url.pathExtension.lowercased()
                if ext == "pdf", let canvas = self.canvasView {
                    let pages = canvas.compositor.pdfRasterizer.loadPDF(url: url)
                    if pages > 0 {
                        canvas.compositor.hasPDF = true
                        canvas.wakeDisplayLink()
                        self.showToast("已导入 PDF（\(pages) 页）")
                    } else {
                        self.report("无法加载该 PDF 文件，请检查文件是否损坏或受密码保护。")
                    }
                } else {
                    self.importDocument(url)
                }
            }
            vc.onOpenProblemBank = { [weak self] in self?.presentProblemBank() }
            vc.onOpenSlidev = { [weak self] in self?.openSlidev(initialURL: nil) }
            vc.onImportPDF = { [weak self] in
                self?.picking = .pdf
                self?.openFilePicker(types: [.pdf])
            }
            vc.onOpenGeoGebra = { [weak self] in self?.openOfflineGeoGebraWindow(initialCommands: nil) }
            vc.onOpenLibrary = { [weak self] in self?.presentExcalidrawLibrary() }
            vc.onOpenVideo = { [weak self] in self?.presentVideoLauncher() }
            return vc
        }
    }

    private func presentFormulaEditor() {
        floatingWindows.openOrRecall(kind: .formulaEditor, title: "公式编辑器（LaTeX）") { [weak self] in
            let vc = FormulaEditorViewController()
            vc.isEmbedded = true
            vc.onInsertFormula = { [weak self] item in
                self?.insert(.formula(item), successMessage: "已插入公式")
            }
            vc.onSendToGeoGebra = { [weak self] cmds in
                self?.openOfflineGeoGebraWindow(initialCommands: cmds)
            }
            return vc
        }
    }

    private func presentCalculator(initialExpression: String? = nil) {
        let id = floatingWindows.openOrRecall(kind: .graph, title: "数学工作台") { [weak self] in
            let vc = CalculatorPanelViewController()
            vc.isEmbedded = true
            vc.initialExpression = initialExpression
            vc.onInsertFormula = { [weak self] item in
                self?.insert(.formula(item), successMessage: "已插入公式")
            }
            vc.onInsertGraphCard = { [weak self] card in
                self?.insert(.graph(card), successMessage: "已插入图像卡")
            }
            vc.onSendToGeoGebra = { [weak self] cmds in
                self?.openOfflineGeoGebraWindow(initialCommands: cmds)
            }
            return vc
        }
        if let expr = initialExpression,
           let vc = floatingWindows.entries[id]?.controller as? CalculatorPanelViewController {
            vc.initialExpression = expr
        }
    }

    private func presentOCR(mode: SFOCRMode = .formula, preferSelection: Bool = false) {
        let selection: (rect: CGRect, generation: UInt64, inkSequence: UInt64)?
        if preferSelection, let rect = canvasView?.querySelectionWorldRect(), let engine {
            selection = (rect, selectionGeneration, sf_engine_undo_push_seq(engine))
        } else { selection = nil }
        captureCleanForOCR(preferSelection: preferSelection) { [weak self] img in
            guard let self = self else { return }
            if let img {
                self.openOCRWindow(sourceImage: img, mode: mode, sourceLabel: selection != nil ? "套索选区" : "当前画布", selection: selection)
            } else {
                let ocrID = SFFloatingWindowID(workspaceId: self.floatingWindows.workspaceId, kind: .ocrResult)
                if let existing = self.floatingWindows.entries[ocrID]?.controller as? OCRResultViewController {
                    existing.switchMode(mode)
                    self.floatingWindows.updateWindowTitle(mode == .formula ? "公式识别" : "文字识别", for: ocrID)
                    self.floatingWindows.expand(ocrID)
                }
            }
        }
    }

    private func presentAITutor(
        attachCanvas: Bool,
        preferSelection: Bool = false,
        explicitSource: UIImage? = nil,
        explicitLabel: String? = nil,
        initialPrompt: String? = nil
    ) {
        let snapshot: UIImage?
        let sourceLabel: String?
        if let explicitSource {
            snapshot = explicitSource
            sourceLabel = explicitLabel ?? "随堂草稿纸"
        } else if attachCanvas {
            let label = (preferSelection && overlayView.lassoScreenRect != nil) ? "选区" : "画布"
            captureSelectionOrCanvas(preferSelection: preferSelection) { [weak self] image in
                guard let image else { self?.report("画布截图失败，请重试"); return }
                self?.presentAITutor(attachCanvas: false, explicitSource: image, explicitLabel: label)
            }
            return
        } else {
            snapshot = nil
            sourceLabel = nil
        }

        let id = floatingWindows.openOrRecall(
            kind: .aiTutor,
            title: "AI",
            minSize: CGSize(width: 280, height: 220),
            onCloseCleanup: { controller in
                (controller as? AITutorViewController)?.cancelPendingRequest()
            },
            onShellCreated: { shell, vc in
                (vc as? AITutorViewController)?.attachHeader(to: shell)
            }
        ) { [weak self] in
            let vc = AITutorViewController()
            vc.onFirstResponse = { [weak self, weak vc] target in
                self?.onboardingCoordinator.offer(.aiTutorStreamActions, near: target, host: vc?.view)
            }
            vc.isEmbedded = true
            vc.workspaceID = self?.floatingWindows.workspaceId ?? "default"
            vc.onInsertAnswerCard = { [weak self] card in
                self?.insert(.text(card), successMessage: "已插入解答卡片")
            }
            vc.onInsertFormula = { [weak self] latex in
                guard let self = self else { return }
                let cleaned = SFLatexSanitizer.sanitize(latex)
                self.insert(.formula(SFFormulaItem(worldRect: CGRect(x: 0, y: 0, width: 420, height: 84), latex: cleaned)), successMessage: "已插入 AI 公式")
            }
            vc.onSummarizePage = { [weak self] in
                self?.presentPageSummary()
            }
            vc.onCanvasCommand = { [weak self] in
                self?.presentCanvasCommand()
            }
            return vc
        }
        // OCR appends to the draft without replacing an existing attachment.
        if let vc = floatingWindows.entries[id]?.controller as? AITutorViewController {
            vc.workspaceID = floatingWindows.workspaceId
            if let initialPrompt { vc.appendOrPrefillPrompt(initialPrompt) }
            else { vc.updateAttachmentSource(image: snapshot, label: sourceLabel) }
        }
    }

    /// V31「本页总结」：采集当前页文本卡/公式/截图，调用本地模型生成标题与课堂要点。
    private func presentPageSummary() {
        pageSummaryGeneration += 1
        let generation = pageSummaryGeneration
        pageSummaryTask?.cancel()

        var textCards: [String] = []
        var formulaLatex: [String] = []
        for card in pageOverlay.cards {
            switch card {
            case .text(let v): textCards.append(v.text)
            case .formula(let v): formulaLatex.append(v.latex)
            default: break
            }
        }

        let pageIdx = Int(canvasView?.currentPageIndex ?? 0)
        let notebookID = activeNotebookId
        let pageID = pageIDString(at: pageIdx)
        let revision = overlayRevision.uuidString
        let assistant = localAssistant

        captureCleanForOCR(preferSelection: false) { [weak self] snapshot in
            guard let self else { return }
            let task = Task { [weak self] in
                guard let self else { return }
                guard generation == self.pageSummaryGeneration else { return }

                // 后台：压缩截图 + 构建输入。
                let imageData = snapshot?.cgImage.flatMap { SFImagePreparer.jpegData(from: $0) }
                let input = PageAssistantInput(
                    notebookID: notebookID,
                    pageID: pageID,
                    pageRevision: revision,
                    textCards: textCards,
                    formulaLatex: formulaLatex,
                    imageData: imageData,
                    scope: .fullPage
                )
                guard input.hasContent else {
                    await MainActor.run {
                        if generation == self.pageSummaryGeneration {
                            self.showToast("本页没有可总结的文字、公式或图片内容。")
                        }
                    }
                    return
                }

                do {
                    let availability = await assistant.availability()
                    guard availability.state.isUsable else {
                        await MainActor.run {
                            if generation == self.pageSummaryGeneration {
                                self.showToast(availability.message)
                            }
                        }
                        return
                    }
                    let suggestion = try await assistant.summarizePage(input)
                    await MainActor.run {
                        if generation == self.pageSummaryGeneration, self.activeNotebookId == notebookID,
                           self.overlayRevision.uuidString == revision, self.pageIDString(at: pageIdx) == pageID {
                            self.presentSummarySheet(suggestion)
                        }
                    }
                } catch is CancellationError {
                    // 已取消：忽略。
                } catch {
                    let message = (error as? LocalAssistantError)?.errorDescription ?? error.localizedDescription
                    await MainActor.run {
                        if generation == self.pageSummaryGeneration {
                            self.showToast("总结失败：\(message)")
                        }
                    }
                }
            }
            self.pageSummaryTask = task
        }
    }

    private func presentWorkspaceForm(_ root: UIViewController) {
        let nav = UINavigationController(rootViewController: root)
        nav.modalPresentationStyle = .formSheet
        nav.preferredContentSize = root is AppSettingsViewController
            ? CGSize(width: 860, height: 640) : CGSize(width: 760, height: 620)
        nav.view.backgroundColor = SFDesignTokens.formBackground
        nav.view.tintColor = SFDesignTokens.brandText
        nav.sheetPresentationController?.prefersGrabberVisible = false
        nav.sheetPresentationController?.preferredCornerRadius = SFDesignTokens.cornerPanel
        present(nav, animated: true) { [weak self, weak root] in
            guard let self, let root else { return }
            if root is AppSettingsViewController {
                self.offerBackup(in: root.view, near: root.navigationController?.navigationBar)
            } else if root is CollabRoomViewController {
                self.panelHint(.collabRoomQR, root)
            } else if root is TrashViewController {
                self.panelHint(.trashRecoveryTip, root)
            }
        }
    }

    private func presentSummarySheet(_ suggestion: PageSummarySuggestion) {
        let revision = overlayRevision
        let book = activeNotebookId
        let sheet = PageSummarySheetViewController(suggestion: suggestion) { [weak self] text in
            guard let self, self.overlayRevision == revision, self.activeNotebookId == book else { return }
            self.insertSummaryText(text)
        }
        present(SFGlassPanelController(root: sheet, width: 540), animated: true)
        panelHint(.pageSummaryAndTagging, sheet)
    }

    private func insertSummaryText(_ text: String) {
        let lines = max(1, text.components(separatedBy: "\n").count)
        let height = min(560, max(72, CGFloat(lines) * 24 + 36))
        let card = SFTextCard(worldRect: CGRect(x: 36, y: 48, width: 420, height: height), text: text)
        insert(.text(card), successMessage: "已插入本页总结")
    }

    /// V31「本地快捷指令」：输入一句话 → 解析为绘图/公式/文字 → 确认执行。
    private func presentCanvasCommand() {
        let sheet = CanvasCommandSheetViewController(assistant: localAssistant) { [weak self] suggestion in
            self?.executeCanvasCommand(suggestion)
        }
        present(SFGlassPanelController(root: sheet, width: 540), animated: true)
        panelHint(.commandSheetShortcut, sheet)
    }

    private func executeCanvasCommand(_ suggestion: CanvasCommandSuggestion) {
        switch suggestion.kind {
        case .plotGeoGebra:
            guard !suggestion.ggbCommands.isEmpty else { return }
            // 追加到已有 GeoGebra 内容（不静默重置）；首开/召回/加载中的就绪队列由 evalCommands 保证。
            openOfflineGeoGebraWindow(initialCommands: suggestion.ggbCommands.joined(separator: "\n"))
            showToast("已执行 GeoGebra 绘图")
        case .insertFormula:
            guard let latex = suggestion.formulaLatex, !latex.isEmpty else { return }
            let cleaned = SFLatexSanitizer.sanitize(latex)
            insert(.formula(SFFormulaItem(worldRect: CGRect(x: 36, y: 48, width: 420, height: 84), latex: cleaned)), successMessage: "已插入公式（由模型生成，请核对）")
        case .insertNote:
            guard let text = suggestion.noteText, !text.isEmpty else { return }
            let card = SFTextCard(worldRect: CGRect(x: 36, y: 48, width: 420, height: 110), text: text)
            insert(.text(card), successMessage: "已插入文字")
        case .unknown:
            break
        }
    }

    private func pageIDString(at index: Int) -> String {
        guard let eng = engine else { return "p\(index)" }
        let res = sf_engine_page_id(eng, UInt32(max(0, index)))
        defer { if let ptr = res.ptr { sf_string_free(ptr) } }
        guard res.ok, let ptr = res.ptr else { return "p\(index)" }
        return String(cString: ptr)
    }

    private func refreshActiveReferenceShelf(centerCurrentPage: Bool = false) {
        guard let eng = engine, let shelf = activeReferenceShelf else { return }
        shelf.viewIfLoaded?.isUserInteractionEnabled = true
        let count = max(1, Int(sf_engine_page_count(eng)))
        let cur = Int(canvasView?.currentPageIndex ?? 0)
        let ids = (0..<count).map { pageIDString(at: $0) }
        let marks = Set((0..<count).filter { sf_engine_page_bookmarked(eng, UInt32($0)) })
        shelf.notebookId = activeNotebookId
        shelf.hasPDF = canvasView?.compositor.hasPDF == true
        shelf.updateContent(
            pageCount: count,
            currentPageIndex: cur,
            pageIDs: ids,
            bookmarkedPages: marks,
            cards: pageOverlay.cards,
            centerCurrentPage: centerCurrentPage
        )
    }

    private func isCurrentShelfCard(_ index: Int) -> Bool {
        guard overlayReadable, let shelf = activeReferenceShelf,
              shelf.notebookId == activeNotebookId,
              shelf.currentPageIndex == Int(canvasView?.currentPageIndex ?? 0),
              shelf.currentCards.indices.contains(index), pageOverlay.cards.indices.contains(index) else { return false }
        return shelf.currentCards[index] == pageOverlay.cards[index]
    }

    private func presentReferenceShelf() {
        guard let eng = engine else { return }
        let count = max(1, Int(sf_engine_page_count(eng)))
        let vc = ReferenceShelfViewController()
        vc.blobStore = blobStore
        vc.notebookId = activeNotebookId
        vc.pageCount = count
        vc.currentPageIndex = Int(canvasView?.currentPageIndex ?? 0)
        vc.pageIDs = (0..<count).map { pageIDString(at: $0) }
        vc.hasPDF = canvasView?.compositor.hasPDF == true
        vc.bookmarkedPages = Set((0..<count).filter { sf_engine_page_bookmarked(eng, UInt32($0)) })
        vc.currentCards = pageOverlay.cards
        vc.thumbnailProvider = { [weak self] pageIndex, targetSize, done in
            guard let self, let eng = self.engine else { done(nil); return }
            guard pageIndex >= 0, pageIndex < Int(sf_engine_page_count(eng)) else { done(nil); return }
            let pid = self.pageIDString(at: pageIndex)
            var styleRaw: UInt8 = self.paperStyle.rawValue
            var opacity: UInt8 = self.paperOpacity
            _ = sf_engine_page_paper_info(eng, UInt32(pageIndex), &styleRaw, &opacity)
            let pStyle = SFPaperStyle(rawValue: styleRaw) ?? self.paperStyle
            let pTheme = self.paperTheme
            let book = self.activeNotebookId
            let revision = self.thumbnailService.revision(for: book, pageId: pid)
            let render: (PageOverlay) -> Void = { [weak self] page in
                guard let self, self.activeNotebookId == book, self.pageIDString(at: pageIndex) == pid else {
                    done(nil)
                    return
                }
                let input = PageThumbnailService.SnapshotInput(
                    notebookId: self.activeNotebookId,
                    pageId: pid,
                    pageIndex: pageIndex,
                    revision: revision,
                    paperStyle: pStyle,
                    paperTheme: pTheme,
                    paperOpacity: opacity,
                    cards: page.cards,
                    hasPDF: self.canvasView?.compositor.hasPDF == true,
                    targetSize: targetSize,
                    displayScale: self.view.traitCollection.displayScale,
                    isDarkAppearance: self.traitCollection.userInterfaceStyle == .dark,
                    followSystemDark: SFPaperAppearance.followSystemDark()
                )
                let rasterizer = self.canvasView?.compositor.pdfRasterizer
                let pdfProvider: ((Int, CGFloat, @escaping (UIImage?) -> Void) -> Void)? = rasterizer.map { r in
                    { idx, maxDim, cb in
                        r.renderThumbnail(pageIndex: idx, maxDimension: Int(maxDim)) { cg in
                            cb(cg.map { UIImage(cgImage: $0) })
                        }
                    }
                }
                self.thumbnailService.requestThumbnail(input: input, pdfProvider: pdfProvider) { _, image in
                    done(image)
                }
            }
            if pageIndex == Int(self.canvasView?.currentPageIndex ?? 0) {
                guard self.overlayReadable else { done(nil); return }
                render(self.pageOverlay)
            } else {
                self.overlayStore.read(engine: eng, at: UInt32(pageIndex), onFailure: { done(nil) },
                                       onError: { _ in }, completion: render)
            }
        }
        vc.onJumpToPage = { [weak self] idx in
            self?.switchPage(to: idx)
        }
        vc.onAddPage = { [weak self] in
            self?.addNewPage()
        }
        vc.onDuplicatePage = { [weak self] idx in
            self?.duplicatePage(at: idx)
        }
        vc.onDeletePage = { [weak self] idx in
            guard let self, let shelf = self.activeReferenceShelf,
                  shelf.notebookId == self.activeNotebookId, shelf.pageIDs.indices.contains(idx),
                  shelf.pageIDs[idx] == self.pageIDString(at: idx) else { return }
            self.confirmDeletePage(at: idx)
        }
        vc.onMovePage = { [weak self] from, to in
            self?.movePage(from: from, to: to) ?? false
        }
        vc.onDuplicateCard = { [weak self] idx in
            guard let self, self.isCurrentShelfCard(idx) else { return }
            self.duplicateCard(idx)
        }
        vc.onFocusCard = { [weak self] idx in
            guard let self, self.isCurrentShelfCard(idx) else { return }
            self.focusCard(at: idx)
        }
        vc.onDeleteCard = { [weak self] idx in
            guard let self, self.isCurrentShelfCard(idx) else { return }
            self.deleteCard(at: idx)
        }
        vc.onImportPDF = { [weak self] in
            self?.sidePanel.hide()
            self?.picking = .pdf
            self?.openFilePicker(types: [.pdf])
        }
        vc.onImportImage = { [weak self] in
            self?.sidePanel.hide()
            self?.picking = .image
            self?.openFilePicker(types: [.image])
        }
        vc.onImportGgb = { [weak self] in
            self?.sidePanel.hide()
            self?.picking = .ggb
            self?.openFilePicker(types: [UTType(filenameExtension: "ggb") ?? .data, .data])
        }
        activeReferenceShelf = vc
        if view.safeAreaLayoutGuide.layoutFrame.width >= 900 {
            vc.isEmbedded = true
            sidePanel.show(vc, title: "资料预览", in: self, style: .minimal)
        } else {
            vc.isEmbedded = false
            presentSheet(vc)
        }
        panelHint(.referenceShelfDrag, vc)
    }

    private func duplicatePage(at source: Int) {
        guard let eng = engine else { return }
        let result = sf_engine_page_overlay(eng, UInt32(source))
        defer { sf_string_free(result.ptr) }
        guard result.ok, let ptr = result.ptr else { report("无法读取原页"); return }
        let raw = String(cString: ptr)
        let book = activeNotebookId
        let sourceID = pageIDString(at: source)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let copy = WorkspaceOverlayStore.duplicatedOverlay(raw)
            DispatchQueue.main.async {
                guard let self, self.activeNotebookId == book, let engine = self.engine,
                      self.pageIDString(at: source) == sourceID else { return }
                let check = sf_engine_page_overlay(engine, UInt32(source))
                defer { sf_string_free(check.ptr) }
                guard check.ok, let current = check.ptr, String(cString: current) == raw else {
                    self.report("原页已变更，请重新复制")
                    return
                }
                guard let copy else {
                    self.report("卡片数据无效或超过单页容量，已保留原页")
                    return
                }
                self.finishPageDuplication(source, cloned: copy == raw ? nil : copy)
            }
        }
    }

    private func finishPageDuplication(_ source: Int, cloned: String?) {
        guard let eng = engine else { return }
        let id = UUID().uuidString
        let idx = id.withCString { sf_engine_duplicate_page(eng, UInt32(source), $0) }
        if idx >= 0 {
            if let cloned, !cloned.withCString({ sf_engine_set_page_overlay(eng, UInt32(idx), $0) }) {
                let removed = sf_engine_delete_page(eng, UInt32(idx))
                report(removed ? "复制卡片失败，已撤回新页" : "复制卡片失败，请检查新页和存储空间")
                return
            }
            thumbnailService.invalidateNotebook(activeNotebookId)
            switchPage(to: Int(idx))
        } else {
            report("复制页面失败，已保留原页。")
        }
    }

    private func confirmDeletePage(at idx: Int) {
        guard let eng = engine else { return }
        let count = Int(sf_engine_page_count(eng))
        guard count > 1 else {
            report("至少保留一页，无法删除最后一页。")
            return
        }
        guard (0..<count).contains(idx) else { return }
        let book = activeNotebookId
        let targetPageID = pageIDString(at: idx)
        let prevPageID = idx > 0 ? pageIDString(at: idx - 1) : nil
        let nextPageID = (idx + 1 < count) ? pageIDString(at: idx + 1) : nil
        let alert = SFGlassDialog(
            title: "将第 \(idx + 1) 页移到回收站？",
            message: "该页面将在回收站保留 30 天，期间可按原位置恢复。",
            preferredStyle: .alert
        )
        alert.addAction(SFDialogAction(title: "取消", style: .cancel))
        alert.addAction(SFDialogAction(title: "移到回收站", style: .destructive) { [weak self] _ in
            guard let self, self.activeNotebookId == book, !self.overlayStore.hasPendingWrites else { return }
            self.performSoftDeletePage(
                pageID: targetPageID,
                prevPageID: prevPageID,
                nextPageID: nextPageID
            )
        })
        present(alert, animated: true)
    }

    private func performSoftDeletePage(pageID: String, prevPageID: String?, nextPageID: String?) {
        guard let eng = engine else { return }
        let liveCount = Int(sf_engine_page_count(eng))
        guard liveCount > 1 else {
            report("至少保留一页，无法删除最后一页。")
            return
        }
        guard let liveIndex = (0..<liveCount).first(where: { pageIDString(at: $0) == pageID }) else { return }
        guard liveIndex >= 0, liveIndex < liveCount else { return }
        let cur = Int(canvasView?.currentPageIndex ?? 0)
        let snapRes = pageID.withCString { sf_engine_export_page_snapshot(eng, $0) }
        defer { sf_string_free(snapRes.ptr) }
        guard snapRes.ok, let snapPtr = snapRes.ptr else {
            report("保存页面快照失败，已取消删除。")
            return
        }
        let snapJSON = String(cString: snapPtr)
        let nbTitle = library.loadNotebooks().first(where: { $0.id == activeNotebookId })?.title ?? activeNotebookId
        let activeSyncScope = currentDeltaSyncScope(for: activeNotebookId)
        var engineDeleted = false
        let deleteResult = trashStore.softDeletePage(
            notebookID: activeNotebookId,
            notebookTitle: nbTitle,
            pageID: pageID,
            prevPageID: prevPageID,
            nextPageID: nextPageID,
            originalIndex: liveIndex,
            snapshotJSON: snapJSON,
            accountScope: activeSyncScope?.scopeKey ?? "local",
            isSynced: activeSyncScope != nil,
            deviceID: deviceID.uuidString,
            flushAfterDelete: { sf_wal_flush_interactive(eng) },
            commitEngineDelete: {
                guard pageID.withCString({ sf_engine_delete_page_by_id(eng, $0) }) else { return false }
                engineDeleted = true
                undoCoordinator.reset()
                return true
            }
        )
        switch deleteResult {
        case .success(let trashed):
            thumbnailService.invalidateNotebook(activeNotebookId)
            canvasView?.compositor.bakeScheduler.invalidatePending()
            canvasView?.compositor.clearCaches()
            let nextTarget = (liveIndex == cur)
                ? min(liveIndex, liveCount - 2)
                : (liveIndex < cur ? max(0, cur - 1) : cur)
            switchPage(to: nextTarget)
            showUndoToast(message: "已将第 \(liveIndex + 1) 页移到回收站（保留 30 天）") { [weak self] in
                self?.restoreTrashedPage(trashed)
            }
        case .failure(let err):
            if engineDeleted {
                realignAfterFailedPageDelete(deletedIndex: liveIndex, previousIndex: cur)
            }
            report("删除页面失败：\(err.localizedDescription)")
        }
    }

    func realignAfterFailedPageDelete(deletedIndex: Int, previousIndex: Int) {
        guard let eng = engine else { return }
        let newCount = max(1, Int(sf_engine_page_count(eng)))
        thumbnailService.invalidateNotebook(activeNotebookId)
        canvasView?.compositor.bakeScheduler.invalidatePending()
        canvasView?.compositor.clearCaches()
        sf_engine_clear_selection(eng)
        overlayView.lassoScreenRect = nil
        undoCoordinator.reset()
        let alignedTarget: Int
        if deletedIndex == previousIndex {
            alignedTarget = min(deletedIndex, newCount - 1)
        } else if deletedIndex < previousIndex {
            alignedTarget = max(0, min(previousIndex - 1, newCount - 1))
        } else {
            alignedTarget = min(previousIndex, newCount - 1)
        }
        switchPage(to: alignedTarget)
    }

    private func requestSoftDeleteNotebook(_ meta: SFNotebookMeta) {
        let wasActive = (meta.id == activeNotebookId)
        guard !overlayStore.hasPendingWrites else { report("请等待当前页面保存完成。"); return }
        if wasActive, let eng = engine, !sf_wal_flush_interactive(eng) {
            report("当前笔记保存失败，已取消移到回收站。")
            return
        }
        if !wasActive && Self.isOpen(meta.id) {
            report("请先关闭正在使用这本笔记的窗口或对照页。")
            return
        }
        if wasActive {
            let existingCandidate = library.loadNotebooks().first {
                $0.id != meta.id && !trashStore.isNotebookTrashed($0.id) && !Self.isOpen($0.id)
            }
            let next: SFNotebookMeta
            if let existingCandidate {
                next = existingCandidate
            } else {
                switch library.createNotebookChecked(title: "新建笔记") {
                case .success(let created):
                    next = created
                case .failure(let err):
                    report("无法创建替补笔记，已取消删除：\(err.localizedDescription)")
                    return
                }
            }
            switchNotebook(to: next)
            guard activeNotebookId == next.id else { return }
        }
        let activeSyncScope = currentDeltaSyncScope(for: meta.id)
        let res = trashStore.softDeleteNotebook(
            meta: meta,
            library: library,
            walStore: walStore,
            accountScope: activeSyncScope?.scopeKey ?? "local",
            isSynced: activeSyncScope != nil,
            deviceID: deviceID.uuidString
        )
        switch res {
        case .success(let trashed):
            refreshNotebookLists()
            showUndoToast(message: "已将「\(meta.title)」移到回收站（保留 30 天）") { [weak self] in
                self?.restoreTrashedNotebook(trashed)
            }
        case .failure(let err):
            if wasActive { switchNotebook(to: meta) }
            report("移到回收站失败：\(err.localizedDescription)")
        }
    }

    private func restoreTrashedNotebook(_ item: SFTrashItem) {
        switch trashStore.restoreNotebook(deleteID: item.deleteID, library: library, walStore: walStore, deviceID: deviceID.uuidString) {
        case .success(let meta):
            refreshNotebookLists()
            showToast("已恢复「\(meta.title)」")
        case .failure(let err):
            report("恢复笔记本失败：\(err.localizedDescription)")
        }
    }

    private func restoreTrashedPage(_ item: SFTrashItem, forceStandaloneNewNotebook: Bool = false) {
        let outcome = trashStore.restorePage(
            deleteID: item.deleteID,
            library: library,
            forceStandaloneNewNotebook: forceStandaloneNewNotebook,
            deviceID: deviceID.uuidString,
            existingPageIndex: { [weak self] notebookID, pageID in
                guard let self, let eng = self.engine, notebookID == self.activeNotebookId else { return nil }
                let count = Int(sf_engine_page_count(eng))
                return (0..<count).first { self.pageIDString(at: $0) == pageID }
            },
            confirmDurabilityInParent: { [weak self] in
                guard let self, let eng = self.engine else { return false }
                return sf_wal_flush_interactive(eng)
            },
            commitToNewNotebook: { [weak self] meta, snapshot in
                guard let self, let temporary = sf_engine_create(self.engineConfiguration()) else { return false }
                defer { sf_engine_destroy(temporary) }
                guard self.walStore.openNotebook(engine: temporary, notebookId: meta.id) else { return false }
                let inserted = snapshot.withCString {
                    sf_engine_restore_page_snapshot(temporary, $0, nil, nil, 0, true)
                }
                return inserted >= 0 && sf_wal_flush_interactive(temporary)
            }
        ) { [weak self] trashed, snapJSON in
            guard let self, let eng = self.engine, trashed.notebookID == self.activeNotebookId else { return nil }
            let idx = snapJSON.withCString { sPtr -> Int32 in
                let prev = trashed.prevPageID ?? ""
                let next = trashed.nextPageID ?? ""
                return prev.withCString { pPtr in
                    next.withCString { nPtr in
                        sf_engine_restore_page_snapshot(eng, sPtr, pPtr, nPtr, UInt32(trashed.originalPageIndex), false)
                    }
                }
            }
            guard idx >= 0 else { return nil }
            self.undoCoordinator.reset()
            guard sf_wal_flush_interactive(eng) else { return nil }
            return Int(idx)
        }
        switch outcome {
        case .success(.restoredInParent(_, let pageIndex)):
            thumbnailService.invalidateNotebook(activeNotebookId)
            canvasView?.compositor.bakeScheduler.invalidatePending()
            canvasView?.compositor.clearCaches()
            switchPage(to: pageIndex)
            showToast("已恢复页面至第 \(pageIndex + 1) 页")
        case .success(.needsParentRestore(let parentDeleteID, _)):
            let alert = SFGlassDialog(
                title: "父笔记本仍在回收站",
                message: "是否先恢复父笔记本后再恢复该页面？",
                preferredStyle: .alert
            )
            alert.addAction(SFDialogAction(title: "取消", style: .cancel))
            alert.addAction(SFDialogAction(title: "恢复父笔记本", style: .default) { [weak self] _ in
                guard let self else { return }
                if let parentItem = self.trashStore.activeTrashItems().first(where: { $0.deleteID == parentDeleteID }) {
                    self.restoreTrashedNotebook(parentItem)
                }
            })
            present(alert, animated: true)
        case .success(.restoredToNewNotebook(let meta)):
            refreshNotebookLists()
            showToast("原笔记本已清除，已恢复到新本「\(meta.title)」")
        case .failure(let err):
            report("恢复页面失败：\(err.localizedDescription)")
        }
    }

    private func presentTrash() {
        _ = trashStore.purgeExpiredItems(library: library)
        let vc = TrashViewController(trashStore: trashStore, library: library, walStore: walStore)
        vc.onRestoreNotebook = { [weak self] item in self?.restoreTrashedNotebook(item) }
        vc.onRestorePage = { [weak self] item in self?.restoreTrashedPage(item) }
        vc.onSavePageAsNewNotebook = { [weak self] item in self?.restoreTrashedPage(item, forceStandaloneNewNotebook: true) }
        vc.onDidPurgeItems = { [weak self] in
            guard let self else { return }
            let rootURL = self.library.rootURL
            let store = self.blobStore
            var extraHashes = Set(self.pageOverlay.referencedAssetHashes())
            if let copied = self.clipboard.copiedCard {
                switch copied {
                case .image(let c, _):
                    if let h = c.assetHash { extraHashes.insert(h.lowercased()) }
                case .geogebra(let c, _):
                    if let h = c.ggbAssetHash { extraHashes.insert(h.lowercased()) }
                    if let h = c.assetHash { extraHashes.insert(h.lowercased()) }
                default:
                    break
                }
            }
            DispatchQueue.global(qos: .utility).async {
                _ = SFMediaBlobGC.collectGarbage(
                    rootURL: rootURL,
                    blobStore: store,
                    extraLiveHashes: extraHashes
                )
            }
        }
        presentWorkspaceForm(vc)
    }

    private func showUndoToast(message: String, onUndo: @escaping () -> Void) {
        undoToastView?.removeFromSuperview()
        let bar = UIView()
        bar.backgroundColor = UIColor { traits in
            traits.userInterfaceStyle == .dark ? UIColor(white: 0.16, alpha: 0.96) : UIColor(red: 0x1D/255, green: 0x27/255, blue: 0x3B/255, alpha: 0.95)
        }
        bar.layer.cornerRadius = 18
        bar.layer.cornerCurve = .continuous
        bar.translatesAutoresizingMaskIntoConstraints = false

        let msg = UILabel()
        msg.text = message
        msg.font = .systemFont(ofSize: 13, weight: .medium)
        msg.textColor = .white
        msg.numberOfLines = 1

        let undoBtn = SFDesignTokens.button()
        undoBtn.setTitle("撤销", for: .normal)
        undoBtn.titleLabel?.font = .systemFont(ofSize: 13, weight: .bold)
        undoBtn.setTitleColor(UIColor(red: 0x60/255, green: 0xA5/255, blue: 1.0, alpha: 1.0), for: .normal)
        undoBtn.addAction(UIAction { [weak bar] _ in
            bar?.removeFromSuperview()
            onUndo()
        }, for: .touchUpInside)

        let row = UIStackView(arrangedSubviews: [msg, undoBtn])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 12
        row.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(row)
        view.addSubview(bar)
        undoToastView = bar
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: bar.topAnchor, constant: 9),
            row.bottomAnchor.constraint(equalTo: bar.bottomAnchor, constant: -9),
            row.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -14),
            bar.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            bar.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -76)
        ])
        DispatchQueue.main.asyncAfter(deadline: .now() + 5.0) { [weak bar] in
            UIView.animate(withDuration: 0.25, animations: { bar?.alpha = 0 }) { _ in
                bar?.removeFromSuperview()
            }
        }
    }

    @discardableResult
    private func movePage(from: Int, to: Int) -> Bool {
        guard let eng = engine else { return false }
        guard overlayReadable, !overlayStore.hasPendingWrites else { return false }
        let count = Int(sf_engine_page_count(eng))
        guard from >= 0, to >= 0, from < count, to < count else { return false }
        let activeID = pageIDString(at: Int(canvasView?.currentPageIndex ?? 0))
        guard sf_engine_move_page(eng, UInt32(from), UInt32(to)) else { return false }
        pageSummaryGeneration &+= 1
        pageSummaryTask?.cancel()
        undoCoordinator.reset()
        thumbnailService.invalidateNotebook(activeNotebookId)
        let newActiveIndex = (0..<count).first { pageIDString(at: $0) == activeID } ?? to
        canvasView?.currentPageIndex = UInt32(newActiveIndex)
        activeProblemBank?.updateContext(notebook: activeNotebookId, page: newActiveIndex)
        pagePill.updatePage(index: newActiveIndex, count: count, hasDocument: true, canNavigate: true, canAddPage: true)
        syncTopChrome()
        refreshActiveReferenceShelf(centerCurrentPage: true)
        canvasView?.wakeDisplayLink()
        return true
    }

    private func focusCard(at index: Int) {
        guard pageOverlay.cards.indices.contains(index), let canvas = canvasView else { return }
        let rect = pageOverlay.cards[index].rect
        let centerScreen = canvas.physics.visibleCenterScreen
        canvas.physics.stopInertia()
        let targetScreen = canvas.physics.worldToScreen(CGPoint(x: rect.midX, y: rect.midY))
        canvas.physics.pan(delta: CGPoint(x: centerScreen.x - targetScreen.x, y: centerScreen.y - targetScreen.y))
        publishCameraChange(canvas)
    }

    private func copyCanvasCard(at index: Int, cut: Bool = false) {
        guard overlayReadable, pageOverlay.cards.indices.contains(index), pageOverlay.cards[index].canCopy else { return }
        guard clipboard.copy(pageOverlay.cards[index], blobStore: blobStore) else {
            showToast("拷贝失败，已保留原卡片")
            return
        }
        if cut { deleteCard(at: index) }
        else { showToast("已拷贝卡片") }
    }

    private func deleteCard(at index: Int) {
        guard overlayReadable, pageOverlay.cards.indices.contains(index) else { return }
        var next = pageOverlay
        next.cards.remove(at: index)
        store(next)
    }

    private func presentProblemBank() {
        floatingWindows.openOrRecall(kind: .problemBank, title: "题库与错题") { [weak self] in
            let pb = ProblemBankViewController()
            if let self {
                pb.library = self.library
                pb.localAssistant = self.localAssistant
                pb.ocrRecognizer = self.ocrRecognizer
                pb.notebookId = self.activeNotebookId
                pb.currentPageIndex = Int(self.canvasView?.currentPageIndex ?? 0)
                pb.notebookTitles = Dictionary(self.library.loadNotebooks().map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
                self.activeProblemBank = pb
                pb.onJumpToPage = { [weak self] idx in self?.switchPage(to: idx) }
                pb.onInsertProblem = { [weak self] problem in self?.insertProblemToCurrentPage(problem) }
                pb.onSwitchTab = { [weak self] tab in
                    if tab == 0 { self?.presentPageManager() }
                }
            }
            return pb
        }
    }

    private func presentWebDav() {
        presentSheet(makeWebDav())
    }

    private func makeWebDav() -> WebDavSettingsViewController {
        let wv = WebDavSettingsViewController()
        wv.currentDeviceID = deviceID.uuidString
        let currentMeta = library.loadNotebooks().first(where: { $0.id == activeNotebookId })
        wv.currentNotebookTitle = currentMeta?.title ?? activeNotebookId
        if let rawURL = UserDefaults.standard.string(forKey: "sf.webdav.url"), let ep = URL(string: rawURL) {
            let scope = SFSyncAccountScope(endpoint: ep, username: UserDefaults.standard.string(forKey: "sf.webdav.user") ?? "")
            wv.isDeltaSyncEnabledForBook = syncCoordinator.cursorStore.enabledNotebookIDs(scope: scope).contains(activeNotebookId)
        }
        wv.onDeltaSyncEnabledChanged = { [weak self] enabled in
            guard let self,
                  let rawURL = UserDefaults.standard.string(forKey: "sf.webdav.url"),
                  let ep = URL(string: rawURL) else { return }
            let scope = SFSyncAccountScope(endpoint: ep, username: UserDefaults.standard.string(forKey: "sf.webdav.user") ?? "")
            self.syncCoordinator.cursorStore.setNotebookEnabled(enabled, notebookID: self.activeNotebookId, scope: scope)
        }
        wv.onOpenTrashRequested = { [weak self, weak wv] in
            guard let self else { return }
            wv?.dismiss(animated: true) { self.presentTrash() }
        }
        wv.onIncrementalSyncRequested = { [weak self] client, user, pass in
            struct SyncPrep {
                let book: String
                let deviceID: UUID
                let trashStore: TrashStore
                let library: NotebookLibraryStore
                let syncCoordinator: SFWebDavSyncCoordinator
                let blobStore: SFMediaBlobStore
                let referencedHashes: [String]
            }
            let prep: SyncPrep? = await MainActor.run {
                guard let self, let eng = self.engine else { return nil }
                _ = sf_wal_flush_interactive(eng)
                let pageCount = max(0, Int(sf_engine_page_count(eng)))
                var seen = Set<String>()
                var hashes: [String] = []
                for pIdx in 0..<pageCount {
                    let res = sf_engine_page_overlay(eng, UInt32(pIdx))
                    defer { sf_string_free(res.ptr) }
                    guard res.ok, let ptr = res.ptr else { continue }
                    let raw = String(cString: ptr)
                    guard raw != "{}",
                          let decoded = try? JSONDecoder().decode(PageOverlay.self, from: Data(raw.utf8)) else {
                        continue
                    }
                    for h in decoded.referencedAssetHashes() where seen.insert(h).inserted {
                        hashes.append(h)
                    }
                }
                for h in self.pageOverlay.referencedAssetHashes() where seen.insert(h).inserted {
                    hashes.append(h)
                }
                return SyncPrep(
                    book: self.activeNotebookId,
                    deviceID: self.deviceID,
                    trashStore: self.trashStore,
                    library: self.library,
                    syncCoordinator: self.syncCoordinator,
                    blobStore: self.blobStore,
                    referencedHashes: hashes
                )
            }
            guard let prep else {
                return SFSyncStatusSnapshot(phase: .offline)
            }
            var localBlobs: [String: Data] = [:]
            for h in prep.referencedHashes {
                if let data = prep.blobStore.load(hash: h) {
                    localBlobs[h] = data
                }
            }
            let scope = SFSyncAccountScope(endpoint: client.endpoint, username: user)
            let book = prep.book
            let status = await prep.syncCoordinator.synchronizeBook(
                notebookID: book,
                deviceID: prep.deviceID,
                scope: scope,
                transport: client,
                username: user,
                password: pass,
                trashStore: prep.trashStore,
                library: prep.library,
                exportLocalDelta: { devBytes, afterClock, afterSeq in
                    await MainActor.run {
                        guard let self, let liveEng = self.engine, self.activeNotebookId == book else {
                            return (Data(), afterClock, afterSeq, 0)
                        }
                        var outClock: UInt64 = afterClock
                        var outSeq: UInt64 = afterSeq
                        var outCount: UInt32 = 0
                        let res = devBytes.withUnsafeBufferPointer { ptr in
                            sf_wal_export_local_delta_bytes(liveEng, ptr.baseAddress, afterClock, afterSeq, &outClock, &outSeq, &outCount)
                        }
                        defer { sf_bytes_free(res) }
                        guard let p = res.ptr, res.len > 0 else {
                            return (Data(), outClock, outSeq, 0)
                        }
                        return (Data(bytes: p, count: res.len), outClock, outSeq, Int(outCount))
                    }
                },
                mergeRemoteDeltaConfirmed: { data in
                    await MainActor.run {
                        guard let self, self.activeNotebookId == book, let liveEng = self.engine, !self.overlayStore.hasPendingWrites else {
                            return .retryNeeded("笔记已切换或正在保存，请稍后重新同步。")
                        }
                        guard data.count >= 64 else {
                            return .incompatible("增量 WAL 长度不足 64 字节")
                        }
                        let headerBytes = Array(data.prefix(64))
                        let magicOK = headerBytes[0] == 0x53 && headerBytes[1] == 0x46 && headerBytes[2] == 0x57 && headerBytes[3] == 0x4C
                        let version = UInt32(headerBytes[4]) | (UInt32(headerBytes[5]) << 8) | (UInt32(headerBytes[6]) << 16) | (UInt32(headerBytes[7]) << 24)
                        let expectedBookID = WALNotebookStore.notebookIDBytes16(book)
                        guard magicOK, version == 1, Array(headerBytes[8..<24]) == expectedBookID else {
                            return .incompatible("增量批次头或笔记本身份不匹配")
                        }
                        let errBefore = sf_engine_wal_error_count(liveEng)
                        let applied = Int(self.merge(data))
                        if sf_engine_wal_error_count(liveEng) > errBefore {
                            return .retryNeeded("本地 WAL 追加暂未成功，请稍后重试")
                        }
                        guard sf_wal_flush_interactive(liveEng) else {
                            return .retryNeeded("本地 WAL 持久化刷盘失败")
                        }
                        return applied > 0 ? .persisted(appliedCount: applied) : .alreadyPresent
                    }
                },
                localBlobsToUpload: localBlobs
            )
            _ = prep.trashStore.purgeExpiredItems(library: prep.library)
            if status.blobsDownloaded > 0 || status.logicalRecordsApplied > 0 {
                await MainActor.run { [weak self] in
                    self?.refreshAfterRemoteBlobUpdate()
                }
            }
            return status
        }
        wv.onBackupRequested = { [weak self] client, user, pass in
            enum PrepResult {
                case missingFile
                case flushFailed
                case snapshotFailed(String)
                case ready(snapshotURL: URL, notebookId: String, deviceId: String)
            }
            let prep: PrepResult = await MainActor.run {
                guard let self,
                      let url = self.walStore.walURL(for: self.activeNotebookId) else {
                    return .missingFile
                }
                guard let engine = self.engine, sf_wal_flush_interactive(engine) else {
                    return .flushFailed
                }
                do {
                    let snap = try WebDavSyncClient.makeImmutableBackupSnapshot(of: url)
                    return .ready(snapshotURL: snap, notebookId: self.activeNotebookId, deviceId: self.deviceID.uuidString)
                } catch {
                    return .snapshotFailed(error.localizedDescription)
                }
            }
            switch prep {
            case .missingFile: return "未找到当前 `.sfwal` 文件"
            case .flushFailed: return "笔记保存失败，已停止上传"
            case .snapshotFailed(let msg): return "无法创建一致性备份快照：\(msg)"
            case .ready(let snapshotURL, let notebookId, let deviceId):
                defer { try? FileManager.default.removeItem(at: snapshotURL) }
                do {
                    let res = try await client.uploadContentAddressedBackup(
                        localURL: snapshotURL,
                        notebookId: notebookId,
                        deviceId: deviceId,
                        assumeImmutableSnapshot: true,
                        username: user,
                        password: pass
                    )
                    try await client.uploadFile(localURL: snapshotURL, remotePath: "notebooks/\(notebookId)/wal/\(deviceId).sfwal", username: user, password: pass)
                    return res.deduplicated
                        ? "✅ 内容未变化（SHA-256 去重命中，已刷新 manifest）"
                        : "✅ 已增量上传 blob (\(res.manifest.byteCount) B) 与设备日志"
                } catch {
                    return "❌ 上传失败：\(error.localizedDescription)"
                }
            }
        }
        wv.onListDevicesRequested = { [weak self] client, user, pass in
            let notebookId: String? = await MainActor.run { self?.activeNotebookId }
            guard let notebookId else { return .success([]) }
            do {
                let ids = try await client.listRemoteDeviceIDs(notebookId: notebookId, username: user, password: pass)
                return .success(ids)
            } catch {
                return .failure(error)
            }
        }
        wv.onAutoBackupPolicyChanged = { [weak self] in
            self?.configureAutoBackupTimer()
        }
        wv.onMergeRequested = { [weak self] client, user, pass, device in
            let book: String? = await MainActor.run { self?.activeNotebookId }
            guard let book else { return "笔记已关闭" }
            let staging = FileManager.default.temporaryDirectory
                .appendingPathComponent("sf-merge-remote-\(UUID().uuidString).sfwal")
            defer { try? FileManager.default.removeItem(at: staging) }
            do {
                try await client.downloadFile(
                    remotePath: "notebooks/\(book)/wal/\(device).sfwal",
                    to: staging,
                    username: user,
                    password: pass
                )
                return await MainActor.run {
                    guard let self, book == self.activeNotebookId else { return "当前笔记已改变" }
                    guard !self.overlayStore.hasPendingWrites else { return "页面正在保存，请稍后重新合并。" }
                    let count = self.mergeFile(at: staging)
                    return count > 0 ? "已合并 \(count) 条记录" : "没有可合并的更新，请确认备份有效且属于当前笔记。"
                }
            } catch { return "下载失败：\(error.localizedDescription)" }
        }
        return wv
    }

    override var prefersHomeIndicatorAutoHidden: Bool { focusMode }

    private func toggleFocusMode() {
        dock.dismissOptionsBubble()
        sidePanel.hide()
        topLeftPill.cancelTimersForLifecycle()
        focusMode.toggle()
        onboardingCoordinator.relayoutIfVisible()
        setNeedsUpdateOfHomeIndicatorAutoHidden()
        topLeftPill.isHidden = focusMode
        topRightPill.isHidden = focusMode
        pagePill.isHidden = focusMode
        dock.isHidden = focusMode
        updateRightQuickTools()
        focusExitPill.isHidden = !focusMode
        if focusMode {
            brushWheel.isHidden = true
            brushBar.isHidden = true
        } else {
            syncBrushControls()
        }
        view.setNeedsLayout()
    }

    private func syncUndoRedoState() {
        dock.setUndoRedoEnabled(canUndo: undoCoordinator.canUndo, canRedo: undoCoordinator.canRedo)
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
        insert(.tape(SFTapeMask(worldRect: rect)), at: rect.origin, successMessage: "已添加记忆遮挡胶带")
    }

    func colorPickerViewControllerDidSelectColor(_ viewController: UIColorPickerViewController) {
        _ = viewController
        presentPaletteEditor(initialSlotIndex: nil)
    }

    @objc private func handleWorkspaceBlankTap(_ gr: UITapGestureRecognizer) {
        guard gr.state == .ended else { return }
        if overlayView.handleCanvasTapIfNeeded(at: gr.location(in: overlayView)) { return }
        var consumedSelection = false
        if let eng = engine, overlayView.lassoScreenRect != nil {
            sf_engine_clear_selection(eng)
            overlayView.lassoScreenRect = nil
            canvasView?.wakeDisplayLink()
            consumedSelection = true
        }
        if consumedSelection { return }
        if !topLeftPill.isCollapsedToCircle {
            topLeftPill.handleBlankCanvasTapped()
        }
        quickWheel.collapseIfUnpinned(animated: true)
        if !brushWheel.isPinned {
            brushWheel.setExpanded(false, animated: true)
        }
    }

    static func acceptsCanvasTouch(_ type: UITouch.TouchType, tap: Bool, pointerTool: Bool) -> Bool {
        type == .direct || type == .indirectPointer || (type == .pencil && tap && pointerTool)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let view = touch.view,
              Self.acceptsCanvasTouch(touch.type, tap: gestureRecognizer is UITapGestureRecognizer,
                                      pointerTool: brush.tool == .pointer) else { return false }
        if gestureRecognizer === canvasLongPress {
            return view === canvasView || overlayView.acceptsCanvasMenuTouch(view)
        }
        return view === canvasView && (touch.type == .pencil || canvasView?.isPencilContactActive == false)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        // Navigation and multi-finger undo must win over a blank tap.
        return false
    }

    private func toggleCurrentPageBookmark() {
        guard let canvas = canvasView, overlayReadable else { return }
        var next = pageOverlay
        next.bookmarked.toggle()
        store(next, at: canvas.currentPageIndex) { [weak self] ok in
            if ok { self?.showToast(next.bookmarked ? "已添加书签" : "已取消书签") }
        }
    }

    private func duplicateCard(_ index: Int) {
        guard pageOverlay.cards.indices.contains(index) else { return }
        let copy = WorkspaceOverlayStore.cloneCard(pageOverlay.cards[index], offsetBy: 28)
        var next = pageOverlay
        next.cards.append(copy)
        store(next) { [weak self] ok in
            if ok { self?.showToast("已复制卡片") }
        }
    }

    private func scaleCard(_ index: Int, factor: CGFloat) {
        guard pageOverlay.cards.indices.contains(index) else { return }
        var next = pageOverlay
        let scaled = next.cards[index].scaledRect(by: factor)
        guard scaled != next.cards[index].rect else { return }
        next.cards[index].rect = scaled
        store(next)
    }

    private func presentExcalidrawLibrary() { presentAssetHub(.excalidraw) }

    private func presentAssetHub(_ tab: SFAssetHubTab = .recent) {
        let id = floatingWindows.openOrRecall(kind: .excalidraw, title: "素材库", onShellCreated: { window, vc in
            (vc as? StickerAndAssetHubViewController)?.attach(window)
        }) { [weak self] in
            let hub = StickerAndAssetHubViewController()
            hub.select(tab)
            hub.onInsertAsset = { [weak self] payload in self?.insertAsset(payload) }
            return hub
        }
        (floatingWindows.entries[id]?.controller as? StickerAndAssetHubViewController)?.select(tab)
    }

    private func insertAsset(_ payload: SFDraggedAssetPayload, at point: CGPoint? = nil) {
        let name = payload.record.item.zh
        let card = SFImageCard(worldRect: CGRect(origin: .zero, size: payload.record.size),
                               fileName: name + ".png", caption: name)
        insert(.image(card, payload.png), centeredAt: point, successMessage: "已插入：" + name) { success in
            if success { StickerAssetStore.shared.recordRecent(payload) }
        }
    }

    private func exportAllPagesPDF() {
        guard overlayReadable, !overlayStore.hasPendingWrites else {
            report("页面尚未就绪，请稍后再试。")
            return
        }
        let bookRevision = overlayRevision
        exportCoordinator.exportAllPagesPDF(
            engine: engine,
            canvas: canvasView,
            notebookId: activeNotebookId,
            blobStore: blobStore,
            paperTheme: paperTheme,
            fallbackStyle: paperStyle,
            fallbackOpacity: paperOpacity,
            density: density,
            isDarkAppearance: traitCollection.userInterfaceStyle == .dark,
            followSystemDark: SFPaperAppearance.followSystemDark(),
            isStillValid: { [weak self] in
                guard let self = self else { return false }
                return self.overlayRevision == bookRevision && self.engine != nil
            },
            from: self,
            sourceView: topRightPill,
            onToast: { [weak self] msg in self?.showToast(msg) },
            onError: { [weak self] msg in self?.report(msg) }
        )
    }

    // MARK: - Single-Window Dual-Engine Split Compare

    private func layoutSplitPanes() {
        splitCompare.layout(
            in: view,
            primaryTrailing: canvasTrailingConstraint,
            overlayTrailing: overlayTrailingConstraint
        )
    }

    private func toggleSplitCompare() {
        if splitCompare.isOpen {
            splitCompare.close()
            return
        }
        let candidates = library.loadNotebooks().filter { $0.id != activeNotebookId && !Self.isOpen($0.id) }
        let sheet = SFGlassDialog(
            title: "左右双引擎分屏对照",
            message: "选择右侧对照笔记本（可独立翻页、缩放、书写并一键复制卡片到主笔记）",
            preferredStyle: .actionSheet
        )
        for meta in candidates.prefix(12) {
            sheet.addAction(SFDialogAction(title: "\(meta.title)（\(meta.subject)）", style: .default) { [weak self] _ in
                self?.openSplitCompare(notebook: meta)
            })
        }
        sheet.addAction(SFDialogAction(title: "新建对照草稿笔记", style: .default) { [weak self] _ in
            guard let self = self else { return }
            switch self.library.createNotebookChecked(title: "对照草稿", subject: "草稿", style: self.paperStyle, theme: self.paperTheme) {
            case .success(let meta):
                self.refreshNotebookLists()
                self.openSplitCompare(notebook: meta)
            case .failure(let err):
                self.report("创建对照草稿失败：\(err.localizedDescription)")
            }
        })
        sheet.addAction(SFDialogAction(title: "取消", style: .cancel) { [weak self] _ in
            self?.onboardingCoordinator.cancelRequest()
        })
        present(sheet, animated: true)
    }

    private func openSplitCompare(notebook meta: SFNotebookMeta) {
        splitCompare.open(
            notebook: meta,
            metalContext: metalContext,
            primaryCanvas: canvasView,
            engineConfig: engineConfiguration(),
            walStore: walStore,
            library: library,
            brush: brush,
            in: view,
            bringChromeToFront: { [weak self] in self?.bringChromeToFront() },
            layoutNow: { [weak self] in self?.layoutSplitPanes() },
            onError: { [weak self] msg in self?.report(msg) },
            onToast: { [weak self] msg in self?.showToast(msg) }
        )
        if splitCompare.isOpen {
            let host = splitCompare.compareContainer
            splitCompare.compareCanvasView?.onStrokeBegan = { [weak self] _, _ in
                self?.onboardingCoordinator.strokeBegan()
            }
            let render = splitCompare.compareCanvasView?.onFrameRendered
            splitCompare.compareCanvasView?.onFrameRendered = { [weak self] in
                render?()
                self?.onboardingCoordinator.flushStrokeEvents()
            }
            onboardingCoordinator.panel(.splitCompareView, host: host, targets: splitCompare.compareHeader.guideTargets)
            onboardingCoordinator.offer(.splitCompareMode, near: splitCompare.compareHeader)
        }
    }

    private func bringChromeToFront() {
        view.bringSubviewToFront(topLeftPill)
        view.bringSubviewToFront(topRightPill)
        view.bringSubviewToFront(perfHUD)
        #if DEBUG
        if let debugPanel = inkFeelDebugPanel {
            view.bringSubviewToFront(debugPanel)
        }
        #endif
        view.bringSubviewToFront(pagePill)
        view.bringSubviewToFront(dock)
        view.bringSubviewToFront(brushWheel)
        view.bringSubviewToFront(brushBar)
        view.bringSubviewToFront(quickWheel)
        view.bringSubviewToFront(quickBar)
        view.bringSubviewToFront(quickCollapsedTab)
        view.bringSubviewToFront(sidePanel)
        view.bringSubviewToFront(timerPill)
        view.bringSubviewToFront(spotlight)
        view.bringSubviewToFront(bookshelfDrawer)
    }

    private func copyCompareCardsToPrimary(_ cards: [OverlayCard]) {
        guard overlayReadable else { return }
        guard !cards.isEmpty else {
            showToast("当前对照页没有可复制的卡片")
            return
        }
        var next = pageOverlay
        for card in cards {
            next.cards.append(WorkspaceOverlayStore.cloneCard(card, offsetBy: 24))
        }
        store(next) { [weak self] ok in
            if ok { self?.showToast("已复制 \(cards.count) 张卡片到主笔记") }
        }
    }

    private func exportCurrentPage(_ format: WorkspaceExportCoordinator.PageFormat) {
        guard let canvas = canvasView, overlayReadable, !overlayStore.hasPendingWrites else {
            report("页面尚未就绪，请稍后再试。")
            return
        }
        exportCoordinator.exportCurrentPage(
            format: format, notebookId: activeNotebookId, pageNumber: Int(canvas.currentPageIndex) + 1,
            from: self, sourceView: topRightPill,
            onError: { [weak self] msg in self?.report(msg) },
            capture: captureCanvas(completion:)
        )
    }

    func cancelWorkspaceExports() {
        exportCoordinator.cancelPendingExports()
    }

    private func showToast(_ text: String) {
        router.showToast(text)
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

    enum NotebookRenameError: Error, Equatable {
        case emptyTitle
        case notFound
        case saveFailed
    }

    static func applyNotebookRename(
        id: String,
        rawTitle: String,
        rawSubject: String,
        in library: NotebookLibraryStore
    ) -> Result<SFNotebookMeta, NotebookRenameError> {
        let trimmedTitle = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else {
            return .failure(.emptyTitle)
        }
        let newTitle = String(trimmedTitle.prefix(80))
        let trimmedSubject = rawSubject.trimmingCharacters(in: .whitespacesAndNewlines)
        var books = library.loadNotebooks()
        guard let idx = books.firstIndex(where: { $0.id == id }) else {
            return .failure(.notFound)
        }
        books[idx].title = newTitle
        if !trimmedSubject.isEmpty {
            books[idx].subject = String(trimmedSubject.prefix(30))
        }
        books[idx].updatedAt = Date()
        guard library.saveNotebooks(books) else {
            return .failure(.saveFailed)
        }
        return .success(books[idx])
    }

    private func promptRenameNotebook(_ meta: SFNotebookMeta) {
        let alert = SFGlassDialog(title: "编辑笔记本信息", message: nil, preferredStyle: .alert)
        alert.addTextField { $0.text = meta.title; $0.placeholder = "标题" }
        alert.addTextField { $0.text = meta.subject; $0.placeholder = "学科" }
        alert.addAction(SFDialogAction(title: "取消", style: .cancel))
        alert.addAction(SFDialogAction(title: "保存", style: .default, allowsCommandReturn: true) { [weak self, weak alert] _ in
            guard let self else { return }
            let fields = alert?.textFields ?? []
            let rawTitle = fields.first?.text ?? ""
            let rawSubject = fields.count > 1 ? (fields[1].text ?? "") : ""
            switch Self.applyNotebookRename(id: meta.id, rawTitle: rawTitle, rawSubject: rawSubject, in: self.library) {
            case .success:
                self.syncTopChrome()
                self.refreshNotebookLists()
            case .failure(.emptyTitle):
                self.report("笔记本标题不能为空")
            case .failure(.notFound):
                break
            case .failure(.saveFailed):
                self.report("重命名保存失败，请检查存储空间")
            }
        })
        present(alert, animated: true)
    }

    private func presentCollaboration() {
        roomSync.configure(notebook: activeNotebookId)
        if !didWireRoomSync {
            didWireRoomSync = true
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
            roomSync.receiveAndConfirm = { [weak self] data, confirm in
                guard let self else {
                    confirm(.failed)
                    return
                }
                let expectedBook = self.activeNotebookId
                let session = self.roomSync.session
                let epoch = self.roomSync.notebookEpoch
                let applyAndVerify: (Data) -> RoomSync.MergeReceiptOutcome = { [weak self] payload in
                    guard let self, self.roomSync.session == session,
                          self.roomSync.notebookEpoch == epoch,
                          self.activeNotebookId == expectedBook, let liveEng = self.engine else {
                        return .failed
                    }
                    guard payload.count >= 64 else { return .failed }
                    let hdr = Array(payload.prefix(64))
                    let magicOK = hdr[0] == 0x53 && hdr[1] == 0x46 && hdr[2] == 0x57 && hdr[3] == 0x4C
                    let version = UInt32(hdr[4]) | (UInt32(hdr[5]) << 8) | (UInt32(hdr[6]) << 16) | (UInt32(hdr[7]) << 24)
                    guard magicOK, version == 1, Array(hdr[8..<24]) == WALNotebookStore.notebookIDBytes16(expectedBook) else {
                        return .failed
                    }
                    let errBefore = sf_engine_wal_error_count(liveEng)
                    _ = self.merge(payload)
                    guard sf_engine_wal_error_count(liveEng) == errBefore,
                          sf_wal_flush_interactive(liveEng) else {
                        return .failed
                    }
                    return .merged
                }
                if !self.view.isUserInteractionEnabled {
                    WorkspaceInteractionLock.whenUnlocked(self.view) {
                        confirm(applyAndVerify(data))
                    }
                } else {
                    confirm(applyAndVerify(data))
                }
            }
            roomSync.onReceiveViewport = { [weak self] vp in
                guard let self else { return }
                let book = self.activeNotebookId
                WorkspaceInteractionLock.whenUnlocked(self.view, replacingViewport: true) { [weak self] in
                    guard let self, self.activeNotebookId == book, let canvas = self.canvasView,
                          let engine = self.engine, vp.pageIndex < sf_engine_page_count(engine),
                          let offset = Self.followedOffset(vp, anchor: canvas.physics.visibleCenterScreen) else { return }
                    if canvas.currentPageIndex != vp.pageIndex {
                        self.switchPage(to: Int(vp.pageIndex))
                    }
                    canvas.physics.stopInertia()
                    canvas.physics.scale = CGFloat(vp.scale)
                    canvas.physics.offset = offset
                    self.publishCameraChange(canvas)
                }
            }
            roomSync.onWebViewerCountChanged = { [weak self] count in
                self?.updateWebStreamingState(viewerCount: count)
            }
            roomSync.loadAssetFromDisk = { [weak self] hash in
                self?.blobStore.load(hash: hash)
            }
            roomSync.onReceiveAsset = { [weak self] hash, _, data in
                guard let self else { return }
                try? self.blobStore.putVerified(data, expectedHash: hash)
                self.refreshAfterRemoteBlobUpdate()
            }
        }
        guard collaboration.presentingViewController == nil else { return }
        if let oldNav = collaboration.navigationController {
            oldNav.setViewControllers([], animated: false)
        } else if collaboration.parent != nil {
            collaboration.willMove(toParent: nil)
            collaboration.view.removeFromSuperview()
            collaboration.removeFromParent()
        }
        collaboration.onRequestPanelDismiss = nil
        presentWorkspaceForm(collaboration)
    }

    private func updateWebStreamingState(viewerCount: Int) {
        if viewerCount <= 0 || !roomSync.hosting {
            canvasView?.onLiveStrokeEvent = nil
            webSnapshotWork?.cancel()
            webSnapshotWork = nil
            webLiveFlushWork?.cancel()
            webLiveFlushWork = nil
            pendingWebStrokeSeq = nil
            pendingWebStrokePoints.removeAll()
            pendingWebLaserPoints.removeAll()
            return
        }
        canvasView?.onLiveStrokeEvent = { [weak self] phase, tool, worldPt, seq in
            self?.handleLiveStrokeEventForWeb(phase: phase, tool: tool, worldPoint: worldPt, strokeSeq: seq)
        }
        scheduleWebPageSnapshot(delay: 0.05)
    }

    private func handleLiveStrokeEventForWeb(phase: UInt8, tool: SFToolType, worldPoint: CGPoint, strokeSeq: UInt64) {
        guard roomSync.hosting, roomSync.webViewerCount > 0 else { return }
        let pt: [Double] = [
            (Double(worldPoint.x) * 10).rounded() / 10,
            (Double(worldPoint.y) * 10).rounded() / 10
        ]
        if tool == .laser {
            if phase == UInt8(SF_SAMPLE_PHASE_ENDED) || phase == UInt8(SF_SAMPLE_PHASE_CANCELLED) {
                flushWebLiveBatch()
                roomSync.sendWebEvent([
                    "type": "web_laser",
                    "page": Int(canvasView?.currentPageIndex ?? 0),
                    "color": "#EF4444",
                    "points": [],
                    "ended": true
                ])
                return
            }
            pendingWebLaserPoints.append(pt)
            scheduleWebLiveFlush()
            return
        }
        pendingWebStrokeSeq = strokeSeq
        pendingWebStrokeTool = tool
        pendingWebStrokePoints.append(pt)
        if phase == UInt8(SF_SAMPLE_PHASE_ENDED) || phase == UInt8(SF_SAMPLE_PHASE_CANCELLED) {
            flushWebLiveBatch()
            roomSync.sendWebEvent([
                "type": "web_stroke_end",
                "page": Int(canvasView?.currentPageIndex ?? 0),
                "seq": strokeSeq,
                "rev": webPageRevision
            ])
        } else {
            scheduleWebLiveFlush()
        }
    }

    private func scheduleWebLiveFlush() {
        guard webLiveFlushWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            self?.webLiveFlushWork = nil
            self?.flushWebLiveBatch()
        }
        webLiveFlushWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03, execute: work)
    }

    private func flushWebLiveBatch() {
        webLiveFlushWork?.cancel()
        webLiveFlushWork = nil
        let page = Int(canvasView?.currentPageIndex ?? 0)
        if !pendingWebLaserPoints.isEmpty {
            let pts = pendingWebLaserPoints
            pendingWebLaserPoints.removeAll(keepingCapacity: true)
            roomSync.sendWebEvent([
                "type": "web_laser",
                "page": page,
                "color": "#EF4444",
                "points": pts,
                "ended": false
            ])
        }
        if !pendingWebStrokePoints.isEmpty, let seq = pendingWebStrokeSeq {
            let pts = pendingWebStrokePoints
            pendingWebStrokePoints.removeAll(keepingCapacity: true)
            let toolName: String
            switch pendingWebStrokeTool {
            case .highlighter: toolName = "highlighter"
            case .pencil: toolName = "pencil"
            case .eraser: toolName = "eraser"
            default: toolName = "pen"
            }
            let hex = String(format: "#%06X", brush.colorARGB & 0xFFFFFF)
            roomSync.sendWebEvent([
                "type": "web_stroke_live",
                "page": page,
                "seq": seq,
                "rev": webPageRevision,
                "tool": toolName,
                "color": hex,
                "alpha": pendingWebStrokeTool == .highlighter ? 0.35 : 1.0,
                "width": Double(brush.width),
                "points": pts
            ])
        }
    }

    private func scheduleWebPageSnapshot(delay: TimeInterval = 0.35) {
        guard roomSync.hosting, roomSync.webViewerCount > 0 else { return }
        webSnapshotWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.webSnapshotWork = nil
            guard self.roomSync.hosting, self.roomSync.webViewerCount > 0,
                  let eng = self.engine, let canvas = self.canvasView else { return }
            // Defer offscreen snapshot while user is actively writing a stroke.
            if canvas.isStrokeActive {
                self.scheduleWebPageSnapshot(delay: 0.8)
                return
            }
            self.webPageRevision &+= 1
            let rev = self.webPageRevision
            let pageIdx = Int(canvas.currentPageIndex)
            let pageSize = canvas.physics.pageSize
            let quality = CollabViewerQuality.current
            let maxSide = max(pageSize.width, pageSize.height)
            let clampedScale = maxSide > 0 ? min(quality.renderScale, 4096.0 / maxSide) : quality.renderScale
            let pageFormulas = self.pageOverlay.cards.compactMap { card -> SFFormulaItem? in
                if case .formula(let f) = card { return f }
                return nil
            }
            let pageUnderInkCards = self.pageOverlay.cards.compactMap { $0.underInkCard(blobStore: self.blobStore) }
            canvas.compositor.renderOffscreenPageImageAsync(
                engine: eng,
                pageIndex: UInt32(pageIdx),
                pageSize: pageSize,
                renderScale: clampedScale,
                style: self.paperStyle,
                opacity: Float(self.paperOpacity) / 100.0,
                densityScale: self.density,
                theme: self.paperTheme,
                pageFormulas: pageFormulas,
                pageUnderInkCards: pageUnderInkCards
            ) { [weak self] cgImage in
                guard let self, let cgImage else { return }
                DispatchQueue.global(qos: .utility).async { [weak self] in
                    let uiImg = UIImage(cgImage: cgImage)
                    let encodedData: Data?
                    switch quality {
                    case .standard:
                        var d = uiImg.jpegData(compressionQuality: 0.82)
                        if let v = d, v.count > 600 * 1024 { d = uiImg.jpegData(compressionQuality: 0.72) }
                        encodedData = d
                    case .hd:
                        var d = uiImg.jpegData(compressionQuality: 0.88)
                        if let v = d, v.count > 1_200 * 1024 { d = uiImg.jpegData(compressionQuality: 0.80) }
                        encodedData = d
                    case .ultra:
                        encodedData = uiImg.jpegData(compressionQuality: 0.92)
                    case .lossless:
                        encodedData = uiImg.pngData()
                    }
                    guard let finalData = encodedData else { return }
                    DispatchQueue.main.async { [weak self] in
                        self?.roomSync.publishWebPageSnapshot(
                            pageIndex: pageIdx,
                            revision: rev,
                            worldSize: pageSize,
                            jpegData: finalData
                        )
                    }
                }
            }
        }
        webSnapshotWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func currentDeltaSyncScope(for notebookID: String) -> SFSyncAccountScope? {
        guard let rawURL = UserDefaults.standard.string(forKey: "sf.webdav.url"),
              let ep = URL(string: rawURL) else { return nil }
        let user = UserDefaults.standard.string(forKey: "sf.webdav.user") ?? ""
        let scope = SFSyncAccountScope(endpoint: ep, username: user)
        return syncCoordinator.cursorStore.enabledNotebookIDs(scope: scope).contains(notebookID) ? scope : nil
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

    private func mergeFile(at url: URL) -> UInt32 {
        guard let engine else { return 0 }
        let count = url.path.withCString { cPath in
            sf_wal_merge_file(engine, cPath)
        }
        if count > 0 {
            canvasView?.compositor.bakeScheduler.invalidatePending()
            canvasView?.compositor.clearCaches()
            switchPage(to: Int(canvasView?.currentPageIndex ?? 0))
        }
        return count
    }

    private func showQuickMenu() {
        let sheet = SFGlassDialog(title: "课堂辅助工具", message: nil, preferredStyle: .actionSheet)
        sheet.addAction(SFDialogAction(title: "插入图片", style: .default) { [weak self] _ in
            self?.picking = .image
            self?.openFilePicker(types: [.image])
        })
        sheet.addAction(SFDialogAction(title: "打开视频浮窗", style: .default) { [weak self] _ in
            self?.picking = .video
            self?.openFilePicker(types: [.movie])
        })
        sheet.addAction(SFDialogAction(title: "随堂草稿纸", style: .default) { [weak self] _ in
            self?.openHandwritingScratchpad()
            self?.syncTopChrome()
        })
        sheet.addAction(SFDialogAction(title: "课堂计时器", style: .default) { [weak self] _ in
            self?.timerPill.isHidden.toggle()
            if self?.timerPill.isHidden == true { self?.timerPill.pause() }
            self?.syncTopChrome()
        })
        sheet.addAction(SFDialogAction(title: "聚光灯演示", style: .default) { [weak self] _ in
            guard let self else { return }
            if self.spotlight.isHidden {
                self.spotlight.presentSpotlight()
            } else {
                self.spotlight.closeSpotlight()
            }
            self.syncTopChrome()
        })
        sheet.addAction(SFDialogAction(title: "放置记忆遮挡胶带", style: .default) { [weak self] _ in
            self?.insert(.tape(SFTapeMask(worldRect: CGRect(x: 0, y: 0, width: 220, height: 56))))
        })
        sheet.addAction(SFDialogAction(title: "切换仅 Pencil 书写", style: .default) { [weak self] _ in
            guard let self else { return }
            let enabled = !(self.canvasView?.pencilOnlyMode ?? UserDefaults.standard.bool(forKey: "sf.input.pencilOnly"))
            UserDefaults.standard.set(enabled, forKey: "sf.input.pencilOnly")
            self.canvasView?.pencilOnlyMode = enabled
            self.overlayView.fingerObjectEditingEnabled = enabled
            self.splitCompare.compareCanvasView?.pencilOnlyMode = enabled
            self.showToast(enabled ? "已开启仅 Apple Pencil 书写" : "已允许手指书写")
        })
        sheet.addAction(SFDialogAction(title: "取消", style: .cancel))
        present(sheet, animated: true)
    }

    private func configureAutoBackupTimer() {
        autoBackupTimer?.invalidate()
        autoBackupTimer = nil
        let enabled = UserDefaults.standard.bool(forKey: "sf.webdav.autoBackup")
        let intervalMode = UserDefaults.standard.integer(forKey: "sf.webdav.autoInterval")
        guard enabled && intervalMode == 1 else { return }
        autoBackupTimer = Timer.scheduledTimer(withTimeInterval: 15 * 60, repeats: true) { [weak self] _ in
            self?.triggerAutoBackupIfEnabled(reason: "定时自动备份")
        }
    }

    func triggerAutoBackupIfEnabled(reason: String) {
        guard UserDefaults.standard.bool(forKey: "sf.webdav.autoBackup"),
              !isAutoBackupRunning,
              let engine = engine,
              let rawURL = UserDefaults.standard.string(forKey: "sf.webdav.url")?.trimmingCharacters(in: .whitespacesAndNewlines),
              let endpoint = URL(string: rawURL),
              endpoint.scheme?.lowercased() == "https",
              endpoint.host != nil,
              let localURL = walStore.walURL(for: activeNotebookId) else { return }
        let user = UserDefaults.standard.string(forKey: "sf.webdav.user") ?? ""
        let pass = KeychainStore.read(key: "webdav-password." + rawURL) ?? KeychainStore.read(key: "webdav-password") ?? ""
        guard !pass.isEmpty || user.isEmpty else { return }
        guard sf_wal_flush_interactive(engine) else {
            UserDefaults.standard.set("\(reason)失败：本地 WAL 写入异常", forKey: "sf.webdav.lastBackupStatus")
            return
        }

        let bookId = activeNotebookId
        let devId = deviceID.uuidString
        isAutoBackupRunning = true
        let client = WebDavSyncClient(endpoint: endpoint)
        var bgTask: UIBackgroundTaskIdentifier = .invalid
        var backupTask: Task<Void, Never>?
        let endTask = {
            if bgTask != .invalid {
                UIApplication.shared.endBackgroundTask(bgTask)
                bgTask = .invalid
            }
        }
        bgTask = UIApplication.shared.beginBackgroundTask(withName: "SampiFolioWebDavAutoBackup") {
            backupTask?.cancel()
            endTask()
        }
        let snapshotURL: URL
        do {
            snapshotURL = try WebDavSyncClient.makeImmutableBackupSnapshot(of: localURL)
        } catch {
            isAutoBackupRunning = false
            endTask()
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "sf.webdav.lastBackupAt")
            UserDefaults.standard.set("❌ \(reason)失败：\(error.localizedDescription)", forKey: "sf.webdav.lastBackupStatus")
            return
        }
        backupTask = Task { @MainActor [weak self] in
            defer {
                try? FileManager.default.removeItem(at: snapshotURL)
                self?.isAutoBackupRunning = false
                endTask()
            }
            do {
                let res = try await client.uploadContentAddressedBackup(
                    localURL: snapshotURL,
                    notebookId: bookId,
                    deviceId: devId,
                    assumeImmutableSnapshot: true,
                    username: user,
                    password: pass
                )
                try await client.uploadFile(
                    localURL: snapshotURL,
                    remotePath: "notebooks/\(bookId)/wal/\(devId).sfwal",
                    username: user,
                    password: pass
                )
                UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "sf.webdav.lastBackupAt")
                UserDefaults.standard.set(res.deduplicated ? "✅ \(reason)（无变化去重）" : "✅ \(reason)成功", forKey: "sf.webdav.lastBackupStatus")
            } catch {
                UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "sf.webdav.lastBackupAt")
                UserDefaults.standard.set("❌ \(reason)失败：\(error.localizedDescription)", forKey: "sf.webdav.lastBackupStatus")
            }
        }
    }

    private func openFloatingScientificCalculator() {
        let safe = view.safeAreaLayoutGuide.layoutFrame
        let w: CGFloat = min(376, max(320, safe.width - 32))
        let h: CGFloat = min(580, max(420, safe.height - 96))
        let defaultFrame = CGRect(
            x: max(safe.minX + 16, safe.midX - w * 0.5 + 80),
            y: max(safe.minY + 62, safe.midY - h * 0.5),
            width: w,
            height: h
        )
        floatingWindows.openOrRecall(
            kind: .calculator,
            title: "科学计算器",
            defaultFrame: defaultFrame,
            minSize: CGSize(width: 320, height: 420)
        ) { [weak self] in
            let hostVC = UIViewController()
            let calcView = ScientificCalculatorView(frame: .zero)
            calcView.translatesAutoresizingMaskIntoConstraints = false
            calcView.onInsertFormula = { [weak self] item in
                self?.insert(.formula(item), successMessage: "已插入公式")
            }
            calcView.onOpenWorkbench = { [weak self] expr in
                self?.presentCalculator(initialExpression: expr)
            }
            hostVC.view.addSubview(calcView)
            NSLayoutConstraint.activate([
                calcView.topAnchor.constraint(equalTo: hostVC.view.topAnchor),
                calcView.bottomAnchor.constraint(equalTo: hostVC.view.bottomAnchor),
                calcView.leadingAnchor.constraint(equalTo: hostVC.view.leadingAnchor),
                calcView.trailingAnchor.constraint(equalTo: hostVC.view.trailingAnchor)
            ])
            return hostVC
        }
    }

    static func optimizeGeoGebraPreviewData(_ image: UIImage, pngData: Data) -> Data {
        let quality = SFGeoGebraExportQuality.loadPreferred()
        let maxLongEdge = CGFloat(quality.maxLongEdgePx)
        let budget = min(quality.maxByteBudget, 4_000_000)

        // Pixel dimensions (authoritative from the CGImage; `size` is in points).
        let pxW = CGFloat(image.cgImage?.width ?? Int(image.size.width * image.scale))
        let pxH = CGFloat(image.cgImage?.height ?? Int(image.size.height * image.scale))
        let longestPx = max(pxW, pxH)

        // 1. Within the size + byte budget: keep the original PNG untouched (no re-draw).
        if longestPx <= maxLongEdge && pngData.count <= budget {
            return pngData
        }

        // 2. Progressively downsample to a lossless PNG, stepping 0.85× until it fits both the
        //    byte budget and the 4 MB PageOverlay red line. JPEG fallback is removed entirely.
        var scale: CGFloat = (longestPx > maxLongEdge && longestPx > 0) ? maxLongEdge / longestPx : 1.0
        while true {
            let targetSize = CGSize(
                width: max(1, (pxW * scale).rounded()),
                height: max(1, (pxH * scale).rounded())
            )
            if let rendered = SFDesignTokens.renderSRGBImage(size: targetSize, scale: 1.0, opaque: false, draw: { _ in
                image.draw(in: CGRect(origin: .zero, size: targetSize))
            }), let outPNG = rendered.pngData(), outPNG.count <= budget {
                return outPNG
            }
            if targetSize.width <= 1 && targetSize.height <= 1 {
                break
            }
            scale *= 0.85
        }
        return pngData
    }

    private func computeGeoGebraWorldSize(for image: UIImage, aspectPreset: String) -> CGSize {
        let w = image.size.width
        let h = image.size.height
        guard w > 0, h > 0 else {
            return CGSize(width: 420, height: 315)
        }
        let isSquare = aspectPreset == GeoGebraAspectPreset.ratio1x1.rawValue || abs(w - h) / max(w, h) < 0.03
        if isSquare {
            return CGSize(width: 340, height: 340)
        }
        let longEdge: CGFloat = 420
        if w >= h {
            let shortEdge = max(140, (longEdge * h / w).rounded())
            return CGSize(width: longEdge, height: shortEdge)
        } else {
            let shortEdge = max(140, (longEdge * w / h).rounded())
            return CGSize(width: shortEdge, height: longEdge)
        }
    }

    private var geoReadToken = UUID()

    private func openGeoGebraCardForEditing(_ item: SFGeoGebraCard) {
        onboardingCoordinator.mastered(.geoGebraReopenEdit)
        let token = UUID()
        geoReadToken = token
        guard item.ggbBase64.isEmpty else {
            presentGeoCard(item, model: item.ggbBase64)
            return
        }
        guard let hash = item.ggbAssetHash, SFMediaBlobStore.isValidHash(hash) else {
            showToast("该卡片缺少模型数据，无法加载")
            return
        }
        let store = blobStore
        let book = activeNotebookId
        let page = pageIDString(at: Int(canvasView?.currentPageIndex ?? 0))
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let bytes = store.load(hash: hash, verifyChecksum: true)
            let model = bytes.flatMap { String(data: $0, encoding: .utf8) }
            DispatchQueue.main.async {
                guard let self, self.geoReadToken == token, self.activeNotebookId == book,
                      self.pageIDString(at: Int(self.canvasView?.currentPageIndex ?? 0)) == page else { return }
                guard let model, !model.isEmpty, model.utf8.count <= 2_500_000,
                      item.ggbByteCount == nil || item.ggbByteCount == bytes?.count else {
                    self.roomSync.requestMissingAssets([hash])
                    self.showToast("模型缺失或损坏，已请求同步，请稍后重试")
                    return
                }
                self.presentGeoCard(item, model: model)
            }
        }
    }

    private func presentGeoCard(_ item: SFGeoGebraCard, model: String) {
        let currentIdx = Int(canvasView?.currentPageIndex ?? 0)
        editingGeoGebraOrigin = GeoGebraCardOrigin(
            notebookId: activeNotebookId,
            pageId: pageIDString(at: currentIdx),
            cardId: item.id
        )
        openOfflineGeoGebraWindow(initialCommands: nil)
        if geoWindowView == nil {
            geoWindowView = floatingWindows.entries[geoWindowID]?.controller?.view as? GeoGebraWindowView
        }
        guard let geoWindowView else {
            editingGeoGebraOrigin = nil
            showToast("无法打开 GeoGebra 浮窗")
            return
        }
        geoWindowView.loadCardForEditing(
            cardID: item.id,
            ggbBase64: model,
            mode: item.mode,
            aspectPreset: item.aspectPreset
        )
    }

    private func handleGeoGebraCardExport(
        editingCardID: String?,
        image: UIImage,
        pngData: Data,
        ggbBase64: String,
        mode: String,
        aspectPreset: String,
        completion: ((Bool, String) -> Void)? = nil
    ) {
        if overlayStore.hasPendingWrites {
            let book = activeNotebookId
            WorkspaceInteractionLock.whenUnlocked(view) { [weak self] in
                guard let self, self.activeNotebookId == book else {
                    completion?(false, "当前笔记已切换，未保存 GeoGebra 卡片")
                    return
                }
                self.handleGeoGebraCardExport(
                    editingCardID: editingCardID,
                    image: image,
                    pngData: pngData,
                    ggbBase64: ggbBase64,
                    mode: mode,
                    aspectPreset: aspectPreset,
                    completion: completion
                )
            }
            return
        }
        let previewData = Self.optimizeGeoGebraPreviewData(image, pngData: pngData)
        if let targetID = editingCardID {
            func applyUpdate(in overlay: PageOverlay, at idx: Int, pageIndex: Int, isCurrentPage: Bool) {
                guard case .geogebra(var existing, _) = overlay.cards[idx] else {
                    completion?(false, "未找到原卡片，请选择「另插新卡」")
                    return
                }
                existing.mode = mode
                existing.ggbBase64 = ggbBase64
                existing.ggbAssetHash = nil
                existing.ggbByteCount = nil
                existing.assetHash = nil
                existing.assetByteCount = nil
                existing.aspectPreset = aspectPreset
                existing.updatedAt = Date().timeIntervalSince1970
                let oldRect = existing.worldRect
                let targetSize = computeGeoGebraWorldSize(for: image, aspectPreset: aspectPreset)
                let newW: CGFloat
                let newH: CGFloat
                if isCurrentPage {
                    let scaleFactor = max(oldRect.width, oldRect.height) / max(1, max(targetSize.width, targetSize.height))
                    newW = max(120, min(900, (targetSize.width * max(0.5, min(2.0, scaleFactor))).rounded()))
                    newH = max(120, min(900, (targetSize.height * max(0.5, min(2.0, scaleFactor))).rounded()))
                } else {
                    newW = targetSize.width
                    newH = targetSize.height
                }
                existing.worldRect = CGRect(x: oldRect.midX - newW * 0.5, y: oldRect.midY - newH * 0.5, width: newW, height: newH)
                var next = overlay
                next.cards[idx] = .geogebra(existing, previewData)
                let okMsg = isCurrentPage ? "已更新 GeoGebra 卡片" : "已更新第 \(pageIndex + 1) 页 GeoGebra 卡片"
                let failMsg = "保存失败：超出单页 1 MiB 容量上限或日志不可写"
                if isCurrentPage {
                    store(next) { [weak self] ok in
                        if ok { self?.showToast(okMsg) }
                        completion?(ok, ok ? okMsg : failMsg)
                    }
                } else {
                    store(next, at: UInt32(pageIndex), recordUndo: false) { [weak self] ok in
                        if ok, let self {
                            self.undoCoordinator.recordOverlayMutation(pageIndex: UInt32(pageIndex), before: overlay, after: next)
                            self.showToast(okMsg)
                        }
                        completion?(ok, ok ? okMsg : failMsg)
                    }
                }
            }

            // 1. Try current page in-place update
            let currentIdx = Int(canvasView?.currentPageIndex ?? 0)
            if let idx = pageOverlay.cards.firstIndex(where: {
                if case .geogebra(let existing, _) = $0 { return existing.id == targetID }
                return false
            }) {
                applyUpdate(in: pageOverlay, at: idx, pageIndex: currentIdx, isCurrentPage: true)
                return
            }

            // 2. Try direct origin page lookup before scanning all pages, and decode candidates off-main.
            guard let eng = engine else {
                let msg = "未找到原卡片，请选择「另插新卡」"
                showToast(msg)
                completion?(false, msg)
                return
            }
            let expectedNotebook = activeNotebookId
            var candidateOrder: [Int] = []
            if let origin = editingGeoGebraOrigin,
               origin.notebookId == expectedNotebook,
               origin.cardId == targetID,
               let originIdx = (0..<currentPageCount).first(where: { pageIDString(at: $0) == origin.pageId }),
               originIdx != currentIdx {
                candidateOrder.append(originIdx)
            }
            for p in 0..<currentPageCount where p != currentIdx && !candidateOrder.contains(p) {
                candidateOrder.append(p)
            }
            var candidates: [(pageIndex: Int, pageId: String, rawJSON: String)] = []
            for p in candidateOrder {
                let res = sf_engine_page_overlay(eng, UInt32(p))
                guard res.ok, let ptr = res.ptr else {
                    if let ptr = res.ptr { sf_string_free(ptr) }
                    continue
                }
                let raw = String(cString: ptr)
                sf_string_free(ptr)
                if raw != "{}" && raw.contains(targetID) {
                    candidates.append((pageIndex: p, pageId: pageIDString(at: p), rawJSON: raw))
                }
            }
            guard !candidates.isEmpty else {
                let msg = "未找到原卡片，请选择「另插新卡」"
                showToast(msg)
                completion?(false, msg)
                return
            }
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                var matched: (pageIndex: Int, pageId: String, overlay: PageOverlay, cardIndex: Int)?
                for item in candidates {
                    guard let beforeOverlay = try? JSONDecoder().decode(PageOverlay.self, from: Data(item.rawJSON.utf8)),
                          let idx = beforeOverlay.cards.firstIndex(where: {
                              if case .geogebra(let existing, _) = $0 { return existing.id == targetID }
                              return false
                          }) else {
                        continue
                    }
                    matched = (item.pageIndex, item.pageId, beforeOverlay, idx)
                    break
                }
                DispatchQueue.main.async { [weak self] in
                    guard let self else { completion?(false, "工作区已关闭"); return }
                    guard self.activeNotebookId == expectedNotebook,
                          let matched,
                          self.pageIDString(at: matched.pageIndex) == matched.pageId else {
                        let msg = "未找到原卡片，请选择「另插新卡」"
                        self.showToast(msg)
                        completion?(false, msg)
                        return
                    }
                    applyUpdate(in: matched.overlay, at: matched.cardIndex, pageIndex: matched.pageIndex, isCurrentPage: false)
                }
            }
            return
        }
        insertNewGeoGebraCard(
            image: image,
            previewData: previewData,
            ggbBase64: ggbBase64,
            mode: mode,
            aspectPreset: aspectPreset,
            successMessage: "已插入 GeoGebra 卡片",
            completion: completion
        )
    }

    private func insertNewGeoGebraCard(
        image: UIImage,
        previewData: Data,
        ggbBase64: String,
        mode: String,
        aspectPreset: String,
        successMessage: String,
        completion: ((Bool, String) -> Void)? = nil
    ) {
        let size = computeGeoGebraWorldSize(for: image, aspectPreset: aspectPreset)
        let card = SFGeoGebraCard(
            worldRect: CGRect(x: 140, y: 220, width: size.width, height: size.height),
            title: "GeoGebra",
            mode: mode,
            ggbBase64: ggbBase64,
            aspectPreset: aspectPreset
        )
        insert(.geogebra(card, previewData), successMessage: successMessage) { ok in
            completion?(ok, ok ? successMessage : "保存失败：超出单页 1 MiB 容量上限或日志不可写")
        }
    }

    private func openOfflineGeoGebraWindow(initialCommands: String?) {
        let safe = view.safeAreaLayoutGuide.layoutFrame
        let initial = CGRect(x: safe.minX + 32, y: safe.minY + 72,
                             width: min(800, max(360, safe.width - 64)),
                             height: min(600, max(360, safe.height - 104)))
        let frame = WindowLayoutStore.load(key: "geogebra", defaultFrame: initial, within: safe)
        floatingWindows.openOrRecall(
            kind: .geogebra, title: "GeoGebra", defaultFrame: frame,
            minSize: CGSize(width: 352, height: 360),
            onCloseCleanup: { [weak self] _ in
                self?.ggbImportRequest = UUID()
                self?.geoReadToken = UUID()
                self?.editingGeoGebraOrigin = nil
                self?.geoWindowView = nil
            },
            onShellCreated: { shell, vc in
                (vc.view as? GeoGebraWindowView)?.attachHeader(to: shell)
            }
        ) {
            let controller = UIViewController()
            let gv = GeoGebraWindowView(frame: .zero)
            controller.view = gv
            self.geoWindowView = gv
            gv.onRequestPresenter = { [weak self] in self }
            gv.onRequestImportGgb = { [weak self] in
                self?.picking = .ggb
                self?.openFilePicker(types: [UTType(filenameExtension: "ggb") ?? .data, .data])
            }
            gv.onCommitCardExport = { [weak self, weak gv] editingCardID, image, pngData, ggbBase64, mode, aspectPreset, completion in
                DispatchQueue.main.async { [weak self, weak gv] in
                    guard let self, let gv, self.geoWindowView === gv else {
                        completion(false, "工作区或图形窗口已关闭")
                        return
                    }
                    self.handleGeoGebraCardExport(
                        editingCardID: editingCardID,
                        image: image,
                        pngData: pngData,
                        ggbBase64: ggbBase64,
                        mode: mode,
                        aspectPreset: aspectPreset,
                        completion: completion
                    )
                }
            }
            gv.onCardExported = { [weak self, weak gv] editingCardID, image, pngData, ggbBase64, mode, aspectPreset in
                DispatchQueue.main.async { [weak self, weak gv] in
                    guard let self, let gv, self.geoWindowView === gv else { return }
                    self.handleGeoGebraCardExport(
                        editingCardID: editingCardID,
                        image: image,
                        pngData: pngData,
                        ggbBase64: ggbBase64,
                        mode: mode,
                        aspectPreset: aspectPreset
                    )
                }
            }
            gv.onSnapshotExported = { [weak self, weak gv] image, pngData in
                guard let self else { return }
                let size = self.computeGeoGebraWorldSize(for: image, aspectPreset: GeoGebraAspectPreset.window.rawValue)
                let card = SFImageCard(worldRect: CGRect(x: 140, y: 220, width: size.width, height: size.height), fileName: "ggb-snapshot-\(UUID().uuidString.prefix(6)).png", caption: "GeoGebra")
                let revision = self.overlayRevision
                DispatchQueue.main.async { [weak self, weak gv] in
                    guard let self, let gv, self.geoWindowView === gv, self.overlayRevision == revision else { return }
                    self.insert(.image(card, pngData))
                }
            }
            return controller
        }
        if let commands = initialCommands, !commands.isEmpty {
            geoWindowView?.evalCommands(commands)
        }
    }

    private func bindWebCapture(to browser: FloatingBrowserWindowView) {
        browser.onCaptureToCanvas = { [weak self, weak browser] image, data, _ in
            guard let self, let browser, image.size.width > 0, image.size.height > 0 else { return }
            guard data.count <= SFMediaBlobStore.maxBlobBytes else {
                self.showToast("截图过大，请缩小选区后重试")
                return
            }
            let ratio = 460 / max(image.size.width, image.size.height)
            let size = CGSize(width: image.size.width * ratio, height: image.size.height * ratio)
            let card = SFImageCard(worldRect: CGRect(origin: .zero, size: size),
                                   fileName: "web-capture-\(UUID().uuidString.prefix(6)).png")
            let copy = browser.copiesSnapshots
            self.insert(.image(card, data), successMessage: copy ? "已插入画布并复制到剪贴板" : "已插入画布") { success in
                if success && copy { UIPasteboard.general.image = image }
            }
        }
    }

    private func openFloatingBrowser(initialURL: URL?) {
        let safe = view.safeAreaLayoutGuide.layoutFrame
        let initial = CGRect(
            x: max(safe.minX + 16, safe.midX - 320),
            y: safe.minY + 72,
            width: min(760, max(360, safe.width - 48)),
            height: min(600, max(360, safe.height - 108))
        )
        let wasOpen = (browserWindowView != nil)
        floatingWindows.openOrRecall(
            kind: .browser,
            title: "浏览器",
            defaultFrame: initial,
            minSize: CGSize(width: 340, height: 320),
            onCloseCleanup: { [weak self] _ in
                self?.browserWindowView = nil
                self?.refreshBrowserProjection()
            },
            onShellCreated: { shell, vc in
                (vc.view as? FloatingBrowserWindowView)?.attachHeader(to: shell)
            }
        ) {
            let controller = UIViewController()
            let bv = FloatingBrowserWindowView(initialURL: initialURL, frame: .zero)
            self.browserWindowView = bv
            bv.onProjectionContentChanged = { [weak self] in self?.refreshBrowserProjection() }
            bv.onRequestPresenter = { [weak self] in self }
            self.bindWebCapture(to: bv)
            controller.view = bv
            return controller
        }
        if wasOpen, let initialURL {
            browserWindowView?.loadURL(initialURL)
        }
    }

    private func syncBrushControls() {
        let layout = SFBrushControlPreferences.layout()
        let allowWheel = !focusMode && layout == .quarterWheel
        let allowBar = !focusMode && layout == .floatingBar
        brushWheel.syncBrush(brush, allowedByLayout: allowWheel)
        brushBar.syncBrush(brush, allowedByLayout: allowBar)
        quickWheel.syncBrush(brush)
        syncBrushQuickActionHighlights()
    }

    private func syncBrushQuickActionHighlights() {
        let expanded = floatingWindows.expandedKinds()
        let collapsed = floatingWindows.collapsedKinds()
        brushWheel.setActiveQuickActionKinds(expanded, collapsedKinds: collapsed)
        brushBar.setActiveQuickActionKinds(expanded, collapsedKinds: collapsed)
    }

    private func handleBrushQuickAction(_ action: SFBrushQuickAction) {
        if floatingWindows.minimizeExpanded(kind: action.windowKind) {
            return
        }
        if floatingWindows.recallCollapsed(kind: action.windowKind) {
            return
        }
        switch action {
        case .formulaLibrary: presentFormulaLibrary()
        case .geogebra: openOfflineGeoGebraWindow(initialCommands: nil)
        case .calculator: openFloatingScientificCalculator()
        case .aiTutor: presentAITutor(attachCanvas: true)
        case .scratchpad: openHandwritingScratchpad()
        case .excalidraw: presentAssetHub()
        }
    }

    private func presentAppSettings() {
        let vc = AppSettingsViewController(
            state: AppSettingsViewController.State(
                brushWheelPinned: brushWheel.isPinned,
                brushLayout: SFBrushControlPreferences.layout(),
                barShowQuickActions: SFBrushControlPreferences.barShowsQuickActions(),
                barShowPinAndSettings: SFBrushControlPreferences.barShowsPinAndSettings(),
                quickWheelPinned: quickWheel.isPinned,
                quickWheelLabels: quickWheel.showLabels,
                quickToolsLayout: SFQuickToolsPreferences.layout(),
                hideStatusBar: AppSettingsViewController.isStatusBarHiddenPreferred(),
                pencilOnlyMode: canvasView?.pencilOnlyMode ?? UserDefaults.standard.bool(forKey: "sf.input.pencilOnly"),
                showPerfHUD: showPerfHUD
            )
        )
        vc.workspaceId = floatingWindows.workspaceId
        vc.onReplayOnboarding = { [weak self] in self?.onboardingCoordinator.replayTourFromSettings() }
        vc.onOpenGuide = { [weak self] in self?.showGuide() }
        vc.onPractice = { [weak self] in self?.startGuidePractice() }
        vc.onResetGuide = { [weak self] in self?.confirmGuideReset() }
        vc.onQuickToolsChanged = { [weak self] in
            self?.quickWheel.reloadPreferences()
            self?.quickBar.reloadPreferences()
            self?.updateRightQuickTools()
            self?.view.setNeedsLayout()
        }
        vc.onOpenPaletteEditor = { [weak self] in
            self?.presentPaletteEditor(initialSlotIndex: nil)
        }
        vc.onHideStatusBarChanged = { [weak self] _ in
            self?.applyStatusBarPreference()
        }
        vc.onBrushWheelPinnedChanged = { [weak self] pinned in
            guard let self = self else { return }
            self.brushWheel.setPinned(pinned)
            self.brushBar.setPinned(pinned)
            self.view.setNeedsLayout()
        }
        vc.onBrushLayoutChanged = { [weak self] _ in
            self?.syncBrushControls()
            self?.view.setNeedsLayout()
        }
        vc.onBarShowQuickChanged = { [weak self] _ in
            self?.brushBar.reloadPreferences()
            self?.view.setNeedsLayout()
        }
        vc.onBarShowPinSettingsChanged = { [weak self] _ in
            self?.brushBar.reloadPreferences()
            self?.view.setNeedsLayout()
        }
        vc.onResetBarPosition = { [weak self] in
            guard let self else { return }
            SFBrushControlPreferences.resetBarPosition(workspaceId: self.floatingWindows.workspaceId)
            self.showToast("已恢复悬浮玻璃栏位置")
            self.view.setNeedsLayout()
        }
        vc.onQuickSlotsChanged = { [weak self] in
            self?.brushWheel.reloadQuickSlots()
            self?.brushBar.reloadPreferences()
            self?.syncBrushQuickActionHighlights()
        }
        vc.onQuickWheelPinnedChanged = { [weak self] pinned in
            self?.quickWheel.setPinned(pinned)
        }
        vc.onQuickWheelLabelsChanged = { [weak self] show in
            self?.quickWheel.setShowLabels(show)
        }
        vc.onPencilOnlyChanged = { [weak self] enabled in
            UserDefaults.standard.set(enabled, forKey: "sf.input.pencilOnly")
            self?.canvasView?.pencilOnlyMode = enabled
            self?.overlayView.fingerObjectEditingEnabled = enabled
            self?.splitCompare.compareCanvasView?.pencilOnlyMode = enabled
            self?.showToast(enabled ? "已开启仅 Apple Pencil 书写" : "已允许手指书写")
        }
        vc.onPerfHUDChanged = { [weak self] enabled in
            guard let self = self else { return }
            self.showPerfHUD = enabled
            self.perfHUD.setVisible(enabled)
            self.view.bringSubviewToFront(self.perfHUD)
        }
        vc.makePaletteEditor = { [weak self] in
            self?.makeConfiguredPaletteEditor(initialSlotIndex: nil) ?? InkPaletteEditorViewController()
        }
        vc.makePaperEditor = { [weak self] in self?.makeNotebookShelf() }
        vc.makeWebDavEditor = { [weak self] in self?.makeWebDav() }
        vc.onOpenPaperSettings = { [weak self] in self?.presentNotebookShelf() }
        vc.onOpenToolDockSettings = { [weak vc] in vc?.present(ToolDockSettingsViewController(), animated: true) }
        vc.onOpenFormulaModels = { [weak self] mirrors in
            guard let self else { return }
            self.floatingWindows.openOrRecall(kind: .modelManager, title: "公式识别模型") {
                let mgr = FormulaModelManagerViewController()
                mgr.opensDownloadSources = mirrors
                return mgr
            }
        }
        vc.onOpenAITutor = { [weak self] in self?.presentAITutor(attachCanvas: false) }
        vc.trashCount = trashStore.activeCount()
        vc.onOpenTrash = { [weak self] in self?.presentTrash() }
        vc.onOpenWebDav = { [weak self] in self?.presentWebDav() }
        vc.onExportMathnote = { [weak self] in self?.exportMathnoteShare() }
        vc.onImportMathnote = { [weak self] in
            self?.picking = .mathnote
            self?.openFilePicker(types: [UTType(importedAs: "org.sampifolio.mathnote", conformingTo: .json), .json])
        }
        vc.onOpenCollab = { [weak self] in self?.presentCollaboration() }
        vc.onReleaseModelMemory = { [weak self] in
            FormulaRecognitionService.shared.releaseMemory()
            self?.showToast("已释放 ONNX 推理会话内存")
        }
        vc.navigationItem.rightBarButtonItem = UIBarButtonItem(
            image: UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .bold)),
            style: .plain,
            target: vc,
            action: #selector(AppSettingsViewController.closeSettingsModal)
        )
        presentWorkspaceForm(vc)
    }

    private func presentNotebookShelf() {
        presentSheet(makeNotebookShelf())
    }

    private func makeNotebookShelf() -> NotebookShelfViewController {
        let vc = NotebookShelfViewController()
        let book = activeNotebookId
        vc.activeNotebookId = book
        vc.isCurrentNotebook = { [weak self] in self?.activeNotebookId == book }
        vc.currentStyle = paperStyle
        vc.currentTheme = paperTheme
        vc.currentOpacity = paperOpacity
        vc.currentMode = canvasMode
        vc.onSelectPaper = { [weak self] style, theme, opacity in
            guard let self, self.activeNotebookId == book else { return }
            self.paperStyle = style
            self.paperTheme = theme
            self.paperOpacity = opacity
            self.canvasView?.applyPaper(style: style, theme: theme, opacity: opacity, densityScale: self.density)
        }
        vc.onApplyWholeBook = { [weak self] style, theme, opacity in
            guard let self, self.activeNotebookId == book, let eng = self.engine else { return }
            self.paperStyle = style
            self.paperTheme = theme
            self.paperOpacity = opacity
            let total = Int(sf_engine_page_count(eng))
            for i in 0..<max(1, total) {
                _ = sf_engine_set_page_paper(eng, UInt32(i), style.rawValue, opacity)
            }
            self.canvasView?.applyPaper(style: style, theme: theme, opacity: opacity, densityScale: self.density)
            self.showToast("已应用到整本共 \(max(1, total)) 页")
        }
        vc.onDensityChanged = { [weak self] value in
            self?.canvasView?.compositor.paperDensityScale = value
            self?.canvasView?.wakeDisplayLink()
        }
        vc.onSelectMode = { [weak self] mode in
            guard let self, self.activeNotebookId == book else { return }
            self.canvasMode = mode
            self.canvasView?.applyCanvasMode(mode.rawValue)
            self.syncTopChrome()
        }
        return vc
    }

    private func presentPageManager() {
        guard let eng = engine else { return }
        let count = Int(sf_engine_page_count(eng))
        let vc = PageManagerSheetViewController()
        let book = activeNotebookId
        let ids = (0..<count).map { pageIDString(at: $0) }
        vc.notebookId = book
        vc.pageCount = max(1, count)
        vc.currentPageIndex = Int(canvasView?.currentPageIndex ?? 0)
        vc.bookmarkedPages = Set((0..<count).filter { sf_engine_page_bookmarked(eng, UInt32($0)) })
        vc.onSwitchTab = { [weak self] tab in
            if tab == 1 { self?.presentProblemBank() }
        }
        vc.onInsertProblem = { [weak self] problem in
            self?.insertProblemToCurrentPage(problem)
        }
        if let rasterizer = canvasView?.compositor.pdfRasterizer, canvasView?.compositor.hasPDF == true {
            vc.thumbnailProvider = { pageIndex, done in
                rasterizer.renderThumbnail(pageIndex: pageIndex, maxDimension: 140) { cg in
                    done(cg.map { UIImage(cgImage: $0) })
                }
            }
        }
        vc.onSelectPage = { [weak self] idx in
            guard let self, self.activeNotebookId == book, ids.indices.contains(idx),
                  self.pageIDString(at: idx) == ids[idx] else { return }
            self.switchPage(to: idx)
        }
        vc.onAddPage = { [weak self] in
            guard let self, self.activeNotebookId == book else { return }
            self.addNewPage()
        }
        vc.onDuplicatePage = { [weak self] source in
            guard let self, self.activeNotebookId == book, ids.indices.contains(source),
                  self.pageIDString(at: source) == ids[source] else { return }
            self.duplicatePage(at: source)
        }
        vc.onDeletePage = { [weak self] idx in
            guard let self, self.activeNotebookId == book, ids.indices.contains(idx),
                  self.pageIDString(at: idx) == ids[idx] else { return }
            self.confirmDeletePage(at: idx)
        }
        vc.onSetBookmark = { [weak self] idx, desired, done in
            guard let self, self.activeNotebookId == book, ids.indices.contains(idx),
                  self.pageIDString(at: idx) == ids[idx] else { done(false); return }
            let index = UInt32(idx)
            let apply: (PageOverlay) -> Void = { [weak self] page in
                guard let self, self.activeNotebookId == book, self.pageIDString(at: idx) == ids[idx] else { done(false); return }
                var updated = page
                updated.bookmarked = desired
                let isCurrent = self.canvasView?.currentPageIndex == index
                self.store(updated, at: index, recordUndo: isCurrent) { [weak self] ok in
                    if ok && !isCurrent {
                        self?.undoCoordinator.recordOverlayMutation(pageIndex: index, before: page, after: updated)
                    }
                    done(ok)
                }
            }
            if self.canvasView?.currentPageIndex == index {
                apply(self.pageOverlay)
            } else {
                self.readOverlay(at: index, onFailure: { done(false) }, completion: apply)
            }
        }
        presentSheet(vc)
    }

    private func addNewPage() {
        guard !isAddingPage, let eng = engine else { return }
        isAddingPage = true
        defer { isAddingPage = false }
        let id = UUID().uuidString
        let idx = id.withCString { sf_engine_add_page(eng, $0, paperStyle.rawValue, paperOpacity) }
        if idx >= 0 {
            switchPage(to: Int(idx))
        } else {
            report("新建页面失败，已保留当前页面。")
        }
    }

    private func promptJumpToPage() {
        guard let eng = engine else { return }
        let notebookId = activeNotebookId
        let total = max(1, Int(sf_engine_page_count(eng)))
        let alert = SFGlassDialog(
            title: "跳转指定页",
            message: "输入 1 到 \(total) 之间的页码",
            preferredStyle: .alert
        )
        alert.addTextField { tf in
            tf.placeholder = "1…\(total)"
            tf.keyboardType = .numberPad
        }
        alert.addAction(SFDialogAction(title: "取消", style: .cancel))
        alert.addAction(SFDialogAction(title: "跳转", style: .default, allowsCommandReturn: true) { [weak self, weak alert] _ in
            guard let self, let liveEng = self.engine, self.activeNotebookId == notebookId else { return }
            let liveTotal = max(1, Int(sf_engine_page_count(liveEng)))
            let raw = (alert?.textFields?.first?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty,
                  raw.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let pageNumber = Int(raw),
                  pageNumber >= 1,
                  pageNumber <= liveTotal else {
                self.report("请输入 1 到 \(liveTotal) 之间的有效整数页码。")
                return
            }
            let targetIndex = pageNumber - 1
            if targetIndex == Int(self.canvasView?.currentPageIndex ?? 0) {
                return
            }
            self.switchPage(to: targetIndex)
        })
        present(alert, animated: true)
    }

    private func switchPage(to idx: Int) {
        dismissCanvasMenu()
        guard let eng = engine else { return }
        let count = max(1, Int(sf_engine_page_count(eng)))
        let safe = max(0, min(count - 1, idx))
        if overlayStore.hasPendingWrites {
            let book = activeNotebookId
            WorkspaceInteractionLock.whenUnlocked(view) { [weak self] in
                guard let self, self.activeNotebookId == book else { return }
                self.switchPage(to: safe)
            }
            return
        }
        pageSummaryGeneration &+= 1
        pageSummaryTask?.cancel()
        pageSummaryTask = nil
        cancelWorkspaceExports()
        overlayView.cancelLassoTransform()
        overlayStore.beginPageSwitch()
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
        canvasView?.physics.isPagedA4 = (canvasMode == .a4Paged)
        canvasView?.currentPageIndex = page
        canvasView?.recenterPagedViewport()
        scheduleWebPageSnapshot()
        showOverlay(PageOverlay())
        activeReferenceShelf?.viewIfLoaded?.isUserInteractionEnabled = false
        readOverlay(at: page, loadingCurrent: true, onFailure: { [weak self] in
            self?.refreshActiveReferenceShelf()
        }) { [weak self] page in
            self?.overlayStore.markReadable(page)
            self?.showOverlay(page)
            self?.refreshActiveReferenceShelf(centerCurrentPage: true)
        }
        currentPageCount = count
        activeProblemBank?.updateContext(notebook: activeNotebookId, page: safe)
        pagePill.updatePage(index: safe, count: count, hasDocument: true, canNavigate: true, canAddPage: true)
        syncTopChrome()
        syncUndoRedoState()
        canvasView?.wakeDisplayLink()
    }

    private func switchNotebook(to meta: SFNotebookMeta) {
        dismissCanvasMenu()
        guard let eng = engine, activeNotebookId != meta.id else { return }
        if overlayStore.hasPendingWrites {
            WorkspaceInteractionLock.whenUnlocked(view) { [weak self] in self?.switchNotebook(to: meta) }
            return
        }
        guard !Self.isOpen(meta.id) else { report("这本笔记已在另一个窗口打开。"); return }
        guard sf_wal_flush_interactive(eng) else { report("当前笔记保存失败，未切换。"); return }
        guard walStore.openNotebook(engine: eng, notebookId: meta.id) else {
            report("无法打开笔记，已保留当前笔记。")
            return
        }
        ggbImportRequest = UUID()
        undoCoordinator.reset()
        roomSync.stop()
        collaboration.disconnect()
        canvasView?.compositor.resetDocument()
        thumbnailService.invalidateNotebook(activeNotebookId)
        activeNotebookId = meta.id
        UserDefaults.standard.set(meta.id, forKey: "sf.lastNotebook")
        canvasView?.applyBrush(brush)
        if let canvas = canvasView {
            canvas.physics.resetZoom(viewportSize: canvas.bounds.size)
            pagePill.updateZoomScale(canvas.physics.scale, animated: false)
        }
        switchPage(to: 0)
        refreshNotebookLists()
    }

    private func promptTextCard(at worldPt: CGPoint, centered: Bool = false) {
        let revision = overlayRevision
        let alert = SFGlassDialog(title: "插入文本卡片", message: nil, preferredStyle: .alert)
        alert.addTextField { $0.placeholder = "输入笔记要点或批注" }
        alert.addAction(SFDialogAction(title: "取消", style: .cancel))
        alert.addAction(SFDialogAction(title: "插入", style: .default) { [weak self, weak alert] _ in
            guard self?.overlayRevision == revision else { return }
            let txt = alert?.textFields?.first?.text ?? ""
            guard !txt.isEmpty else { return }
            self?.insert(.text(SFTextCard(worldRect: CGRect(x: worldPt.x, y: worldPt.y, width: 320, height: 84), text: txt)), at: worldPt, centeredAt: centered ? worldPt : nil)
        })
        present(alert, animated: true)
    }

    private func presentSheet(_ vc: UIViewController) {
        router.presentSheet(vc)
    }

    private func presentVideoLauncher() {
        let vc = VideoLauncherViewController()
        vc.onPickLocalVideo = { [weak self] in
            self?.picking = .video
            self?.openFilePicker(types: [.movie])
        }
        vc.onLaunchURL = { [weak self] url, mode in
            self?.launchOnlineMediaURL(url, mode: mode)
        }
        presentSheet(vc)
        panelHint(.videoLauncher, vc)
    }

    private func launchOnlineMediaURL(_ url: URL, mode: VideoLauncherViewController.LaunchMode) {
        if mode == .slidev {
            openSlidev(initialURL: url)
            return
        }
        let ext = url.pathExtension.lowercased()
        let isDirectMedia = (mode == .auto) && ["mp4", "m3u8", "mov", "m4v"].contains(ext)
        let defaultFrame = CGRect(x: 36, y: 90, width: min(640, view.bounds.width - 48), height: 400)
        let savedFrame = WindowLayoutStore.load(key: "video", defaultFrame: defaultFrame, within: view.safeAreaLayoutGuide.layoutFrame)
        let kind: SFFloatingWindowKind = isDirectMedia ? .video : .web
        floatingWindows.openOrRecall(
            kind: kind,
            instanceKey: url.absoluteString,
            title: url.host ?? (isDirectMedia ? "视频浮窗" : "网页资料"),
            defaultFrame: savedFrame,
            minSize: CGSize(width: 320, height: 240),
            resourceKey: url.absoluteString,
            onShellCreated: isDirectMedia ? nil : { shell, vc in
                (vc.view as? FloatingBrowserWindowView)?.attachHeader(to: shell)
            }
        ) {
            let hostVC = UIViewController()
            if isDirectMedia {
                let player = VideoPlayerWindowView(url: url, frame: .zero)
                hostVC.view = player
            } else {
                let browser = FloatingBrowserWindowView(initialURL: url, frame: .zero)
                browser.onRequestPresenter = { [weak self] in self }
                self.bindWebCapture(to: browser)
                hostVC.view = browser
            }
            return hostVC
        }
    }

    // MARK: - Slidev Pure Floating Presentation Container & Ingestion

    private func configureSlidevIfNeeded() {
        guard !didConfigureSlidev else { return }
        didConfigureSlidev = true

        slidevHeaderBar.onTapURLPill = { [weak self] in
            guard let self else { return }
            if self.slidevStageView.isAddressPickerVisible {
                guard self.slidevSession.state.currentURL != nil else { return }
                self.slidevStageView.hideAddressPicker()
            } else {
                self.slidevStageView.showAddressPicker(
                    historyStore: self.slidevSession.historyStore,
                    bookmarkStore: self.slidevSession.bookmarkStore,
                    currentURL: self.slidevSession.state.currentURL,
                    focusInput: true
                )
            }
        }
        slidevHeaderBar.onToggleAspectLock = { [weak self] in
            guard let self else { return }
            let locked = !self.slidevSession.state.aspectRatioLocked
            self.slidevSession.setAspectRatioLocked(locked)
            if let entry = self.floatingWindows.entries[self.slidevWindowID] {
                entry.windowView.lockedContentAspectRatio = locked ? SFSlidevStageView.webAspectRatio : nil
                if locked {
                    let safe = self.view.safeAreaLayoutGuide.layoutFrame
                    entry.windowView.applyAspectRatioLockIfNeeded(within: safe)
                }
            }
        }
        slidevHeaderBar.onMinimizeToTab = { [weak self] in
            self?.collapseSlidevToEdgeTab(side: nil)
        }
        slidevHeaderBar.onCaptureFull = { [weak self] in
            self?.captureSlidevToCanvas(normalizedRect: nil)
        }
        slidevHeaderBar.onStartCrop = { [weak self] in
            guard let self else { return }
            guard self.slidevSession.state.currentURL != nil else {
                self.showToast("请先打开 Slidev 课件链接")
                return
            }
            self.slidevStageView.setCropMode(true)
        }
        slidevHeaderBar.onToggleAnnotation = { [weak self] in
            guard let self else { return }
            let drawing = self.slidevSession.state.drauu
            guard drawing.isAvailable else {
                self.showToast("当前课件未启用 Slidev 批注功能")
                return
            }
            self.slidevSession.send(.toggleDrawing(!drawing.isEnabled))
        }
        slidevStageView.onDrauuCommand = { [weak self] in
            self?.slidevSession.send($0)
        }
        slidevStageView.onToggleBookmark = { [weak self] url in
            guard let self else { return }
            self.showBookmarkResult(self.slidevSession.toggleBookmark(url))
        }
        slidevStageView.onRenameBookmark = { [weak self] item in
            guard let self else { return }
            let alert = SFGlassDialog(title: "重命名收藏", message: nil, preferredStyle: .alert)
            alert.addTextField { $0.text = item.title }
            alert.addAction(SFDialogAction(title: "取消", style: .cancel))
            alert.addAction(SFDialogAction(title: "保存", style: .default, allowsCommandReturn: true) { [weak self, weak alert] _ in
                guard let self, let name = alert?.textFields?.first?.text else { return }
                self.slidevSession.bookmarkStore.rename(item.url, title: name)
                self.slidevSession.refreshBookmarkMetadata()
                self.slidevStageView.refreshLists()
            })
            self.present(alert, animated: true)
        }
        slidevHeaderBar.onClose = { [weak self] in
            self?.closeSlidevCompletely()
        }

        slidevStageView.onSubmitURL = { [weak self] url in
            self?.slidevSession.loadURL(url)
        }
        slidevStageView.onCropConfirmed = { [weak self] normRect in
            guard let self else { return }
            self.captureSlidevToCanvas(normalizedRect: normRect)
        }

        slidevSession.onResignFocusRequested = { [weak self] in
            self?.slidevStageView.resignAnyInput()
            self?.view.endEditing(true)
        }
        slidevSession.onProgressChanged = { [weak self] progress, loading in
            self?.slidevStageView.updateProgress(progress, isLoading: loading)
        }
        slidevSession.onStateChanged = { [weak self] state in
            guard let self else { return }
            if let old = self.lastSlidevState, old.displayMode == state.displayMode,
               old.aspectRatioLocked == state.aspectRatioLocked {
                self.slidevHeaderBar.update(state: state)
                self.slidevStageView.updateDrawingState(state.drauu)
                self.floatingWindows.updateTabBadge(state.badgeText, for: self.slidevWindowID)
                self.lastSlidevState = state
                return
            }
            self.applySlidevState(state)
        }
    }

    private func ensureSlidevCoordinatorEntry() {
        let id = slidevWindowID
        if floatingWindows.entries[id] != nil { return }
        let safe = view.safeAreaLayoutGuide.layoutFrame
        let w = min(max(360, (safe.width * 0.46).rounded()), 560)
        let inset = SFSlidevStageView.webInset
        let h = SFFloatingToolWindow.titleBarHeight + 2 * inset + (w - 2 * inset) / SFSlidevStageView.webAspectRatio
        let defaultFrame = CGRect(
            x: max(safe.minX + 16, min(safe.maxX - w - 16, safe.minX + 20)),
            y: max(safe.minY + 64, min(safe.maxY - h - 24, safe.minY + 68)),
            width: w,
            height: h
        )
        floatingWindows.openOrRecall(
            kind: .slidev,
            title: "Slidev",
            defaultFrame: defaultFrame,
            minSize: CGSize(width: 320, height: 232),
            onVisibilityChanged: { [weak self] isExpanded in
                guard let self else { return }
                if !isExpanded && self.slidevSession.state.displayMode == .float {
                    self.slidevSession.setDisplayMode(.edgeTab)
                }
            },
            onCloseCleanup: { [weak self] _ in
                guard let self else { return }
                self.slidevHostVC = nil
                if self.slidevSession.state.displayMode != .closed {
                    self.slidevSession.close()
                }
            },
            onShellCreated: { [weak self] shell, _ in
                guard let self else { return }
                shell.lockedContentInsets = UIEdgeInsets(top: inset, left: inset, bottom: inset, right: inset)
                shell.lockedContentAspectRatio = self.slidevSession.state.aspectRatioLocked ? SFSlidevStageView.webAspectRatio : nil
            }
        ) { [weak self] in
            let vc = UIViewController()
            self?.slidevHostVC = vc
            return vc
        }
        floatingWindows.setCustomLifecycleHandlers(
            for: id,
            onCustomExpand: { [weak self] _ in
                guard let self else { return false }
                self.slidevSession.restoreFromEdgeTab()
                return true
            },
            onCustomMinimize: { [weak self] _ in
                guard let self else { return false }
                if self.slidevSession.state.displayMode == .float {
                    self.collapseSlidevToEdgeTab(side: nil)
                    return true
                }
                return false
            }
        )
        floatingWindows.updateTabBadge(slidevSession.state.badgeText, for: id)
    }

    private func toggleSlidevFromToolbox() {
        configureSlidevIfNeeded()
        if slidevSession.state.displayMode == .closed {
            openSlidev(initialURL: nil)
        } else {
            slidevSession.toggleFromToolbox()
        }
    }

    private func openSlidev(initialURL: URL?) {
        configureSlidevIfNeeded()
        ensureSlidevCoordinatorEntry()
        slidevSession.open(initialURL: initialURL)
        slidevStageView.reparentWebView(slidevSession.webView)
        if slidevSession.state.currentURL == nil {
            slidevStageView.showAddressPicker(
                historyStore: slidevSession.historyStore,
                bookmarkStore: slidevSession.bookmarkStore,
                currentURL: nil,
                focusInput: true
            )
        } else {
            slidevStageView.hideAddressPicker()
        }
        syncTopChrome()
    }

    private func collapseSlidevToEdgeTab(side: SFDockSide?) {
        slidevStageView.setCropMode(false)
        slidevStageView.resignAnyInput()
        slidevSession.setDisplayMode(.edgeTab)
        floatingWindows.updateTabBadge(slidevSession.state.badgeText, for: slidevWindowID)
        floatingWindows.collapseToTab(slidevWindowID, side: side)
    }

    private func closeSlidevCompletely() {
        slidevStageView.setCropMode(false)
        slidevStageView.hideAddressPicker()
        slidevStageView.removeFromSuperview()
        slidevHeaderBar.removeFromSuperview()
        slidevSession.close()
        floatingWindows.forceClose(slidevWindowID)
        syncTopChrome()
    }

    private func applySlidevState(_ state: SFSlidevSessionState) {
        slidevHeaderBar.update(state: state)
        slidevStageView.updateDrawingState(state.drauu)
        lastSlidevState = state
        onboardingCoordinator.relayoutIfVisible()
        if state.currentURL == nil && presentationContentSource == .splitClean {
            selectProjection(.source(.splitClean))
        }
        slidevStageView.reparentWebView(slidevSession.webView)
        floatingWindows.updateTabBadge(state.badgeText, for: slidevWindowID)

        switch state.displayMode {
        case .closed:
            break
        case .float:
            ensureSlidevCoordinatorEntry()
            if let entry = floatingWindows.entries[slidevWindowID] {
                entry.windowView.lockedContentAspectRatio = state.aspectRatioLocked ? SFSlidevStageView.webAspectRatio : nil
                entry.windowView.installCustomHeader(
                    slidevHeaderBar,
                    showsMaximizeButton: false,
                    allowsDoubleTapMaximize: false,
                    cornerMaskDisabled: false,
                    hidesBuiltInWindowControls: true
                )
                if slidevStageView.superview !== entry.windowView.contentContainer {
                    slidevStageView.removeFromSuperview()
                    slidevStageView.translatesAutoresizingMaskIntoConstraints = false
                    entry.windowView.contentContainer.addSubview(slidevStageView)
                    NSLayoutConstraint.activate([
                        slidevStageView.topAnchor.constraint(equalTo: entry.windowView.contentContainer.topAnchor),
                        slidevStageView.bottomAnchor.constraint(equalTo: entry.windowView.contentContainer.bottomAnchor),
                        slidevStageView.leadingAnchor.constraint(equalTo: entry.windowView.contentContainer.leadingAnchor),
                        slidevStageView.trailingAnchor.constraint(equalTo: entry.windowView.contentContainer.trailingAnchor)
                    ])
                }
                floatingWindows.expand(slidevWindowID, bypassCustomHandler: true)
                if state.aspectRatioLocked {
                    entry.windowView.applyAspectRatioLockIfNeeded(within: view.safeAreaLayoutGuide.layoutFrame)
                }
            }
        case .edgeTab:
            if floatingWindows.entries[slidevWindowID]?.record.mode != .tab {
                floatingWindows.collapseToTab(slidevWindowID, side: nil)
            }
        }
        syncTopChrome()
    }

    private func showBookmarkResult(_ added: Bool?) {
        slidevStageView.refreshLists()
        guard let added else {
            showToast("此地址无效或包含敏感信息，无法收藏")
            return
        }
        showToast(added ? "已收藏课件" : "已取消收藏")
    }

    private func captureSlidevToCanvas(normalizedRect: CGRect?) {
        let originPageIdx = Int(canvasView?.currentPageIndex ?? 0)
        let origin = SFSlidevCaptureOrigin(
            workspaceId: floatingWindows.workspaceId,
            notebookId: activeNotebookId,
            pageId: pageIDString(at: originPageIdx),
            overlayRevision: overlayRevision,
            slideURL: slidevSession.state.currentURL,
            slideIndex: slidevSession.state.currentSlideIndex
        )
        Task { @MainActor [weak self] in
            guard let self else { return }
            let captured: UIImage?
            if let norm = normalizedRect {
                captured = await SFSlidevCanvasIngestion.captureCroppedRegion(
                    session: self.slidevSession,
                    normalizedRect: norm
                )
            } else {
                captured = await SFSlidevCanvasIngestion.captureFullSlide(session: self.slidevSession)
            }
            let currentPageIdx = Int(self.canvasView?.currentPageIndex ?? 0)
            guard origin.matches(
                workspaceId: self.floatingWindows.workspaceId,
                notebookId: self.activeNotebookId,
                pageId: self.pageIDString(at: currentPageIdx),
                overlayRevision: self.overlayRevision,
                slideURL: self.slidevSession.state.currentURL,
                slideIndex: self.slidevSession.state.currentSlideIndex
            ) else {
                self.showToast("页面或幻灯片已切换，已取消自动插入截图")
                return
            }
            guard let captured,
                  let payload = SFSlidevCanvasIngestion.prepareCanvasImagePayload(image: captured, slideIndex: origin.slideIndex),
                  let canvas = self.canvasView else {
                self.showToast("抓取幻灯片失败，请确认课件已加载完成")
                return
            }
            let visibleCenterWorld = canvas.physics.screenToWorld(canvas.physics.visibleCenterScreen)
            let card = SFImageCard(
                worldRect: CGRect(origin: .zero, size: payload.size),
                fileName: payload.fileName,
                caption: payload.caption
            )
            self.insert(
                .image(card, payload.jpegData),
                centeredAt: visibleCenterWorld,
                successMessage: "已抓取幻灯片到画布"
            )
        }
    }

    private func openFilePicker(types: [UTType], at point: CGPoint? = nil) {
        imagePlacement = point.map { ($0, overlayRevision) }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        picker.delegate = self
        present(picker, animated: true)
    }

    private func refreshAfterRemoteBlobUpdate() {
        canvasView?.compositor.underInkCardCache.invalidateFailedKeys()
        thumbnailService.invalidateNotebook(activeNotebookId)
        refreshActiveReferenceShelf()
        canvasView?.wakeDisplayLink()
    }

    private func exportMathnoteShare() {
        exportCoordinator.exportMathnote(
            engine: engine,
            walStore: walStore,
            notebookId: activeNotebookId,
            blobStore: blobStore,
            from: self,
            sourceView: dock,
            onError: { [weak self] msg in self?.report(msg) }
        )
    }

    /// Parse and persist in a separate engine before offering the new notebook.
    /// A failed import never replaces or truncates the open notebook.
    func importDocument(_ url: URL) {
        let cfg = engineConfiguration()
        let store = walStore
        let mediaStore = blobStore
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
                      !data.contains(0), let rawJSON = String(data: data, encoding: .utf8),
                      let temporary = sf_engine_create(cfg) else { return false }
                defer { sf_engine_destroy(temporary) }
                let normalizedJSON = SFMathnoteBlobCodec.externalizeMediaBlobsForImport(
                    mathnoteData: data,
                    blobStore: mediaStore
                ) ?? rawJSON
                return store.openNotebook(engine: temporary, notebookId: id)
                    && store.importMathnoteV2(engine: temporary, json: normalizedJSON)
                    && sf_wal_flush_interactive(temporary)
            }()
            if !success, let file = store.walURL(for: id) { try? FileManager.default.removeItem(at: file) }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                guard success else {
                    self.report("无法导入。请检查文件是否为有效的 MathNote v2，且不超过 64 MiB。")
                    return
                }
                let meta = SFNotebookMeta(id: id, title: title)
                guard self.library.saveNotebooks([meta] + self.library.loadNotebooks()) else {
                    if let file = store.walURL(for: id) { try? FileManager.default.removeItem(at: file) }
                    self.report("书架目录保存失败，未能完成导入。")
                    return
                }
                self.switchNotebook(to: meta)
            }
        }
    }

    private func restorePickerChrome(after picker: UIDocumentPickerViewController) {
        let refresh: () -> Void = { [weak self] in
            guard let self, self.viewIfLoaded?.window != nil else { return }
            self.syncBrushControls()
            self.updateRightQuickTools()
            self.view.setNeedsLayout()
            if !self.isEditingTextInput() { self.becomeFirstResponder() }
        }
        if picker.transitionCoordinator?.animate(alongsideTransition: nil, completion: { _ in refresh() }) != true {
            DispatchQueue.main.async(execute: refresh)
        }
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        onboardingCoordinator.cancelRequest()
        imagePlacement = nil
        restorePickerChrome(after: controller)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        let placement = imagePlacement
        imagePlacement = nil
        defer { restorePickerChrome(after: controller) }
        guard let url = urls.first, let canvas = canvasView else { return }
        let pickedBook = activeNotebookId
        switch picking {
        case .mathnote:
            importDocument(url)
            return
        case .video:
            let defaultFrame = CGRect(x: 32, y: 90, width: 580, height: 380)
            let savedFrame = WindowLayoutStore.load(key: "video", defaultFrame: defaultFrame, within: view.safeAreaLayoutGuide.layoutFrame)
            floatingWindows.openOrRecall(
                kind: .video,
                instanceKey: url.standardizedFileURL.path,
                title: url.lastPathComponent,
                defaultFrame: savedFrame,
                minSize: CGSize(width: 320, height: 240),
                resourceKey: url.path
            ) {
                let hostVC = UIViewController()
                hostVC.view = VideoPlayerWindowView(url: url, frame: .zero)
                return hostVC
            }
            return
        case .image:
            let revision = overlayRevision
            if let placement, placement.revision != revision { return }
            DispatchQueue.global(qos: .userInitiated).async {
                let options = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                               kCGImageSourceCreateThumbnailWithTransform: true,
                               kCGImageSourceThumbnailMaxPixelSize: 1200] as CFDictionary
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                      let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options),
                      let data = UIImage(cgImage: thumb).jpegData(compressionQuality: 0.72) else {
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.overlayRevision == revision else { return }
                        self.report("无法读取这张图片。")
                    }
                    return
                }
                let factor = 400 / CGFloat(max(thumb.width, thumb.height))
                let rect = CGRect(x: 0, y: 0, width: CGFloat(thumb.width) * factor, height: CGFloat(thumb.height) * factor)
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.activeNotebookId == pickedBook, self.overlayRevision == revision else { return }
                    self.insert(.image(SFImageCard(worldRect: rect, fileName: url.lastPathComponent), data), centeredAt: placement?.point)
                }
            }
            return
        case .ggb:
            let request = UUID()
            ggbImportRequest = request
            let book = activeNotebookId
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                guard let handle = try? FileHandle(forReadingFrom: url) else {
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.ggbImportRequest == request else { return }
                        self.report("无法读取 .ggb 文件。")
                    }
                    return
                }
                defer { try? handle.close() }
                let limit = 16 * 1024 * 1024
                guard let data = try? handle.read(upToCount: limit + 1), data.count <= limit, !data.isEmpty else {
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.ggbImportRequest == request else { return }
                        self.report(".ggb 文件无效或超过 16 MiB 限制。")
                    }
                    return
                }
                let b64 = data.base64EncodedString()
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.ggbImportRequest == request, self.activeNotebookId == book else { return }
                    self.openOfflineGeoGebraWindow(initialCommands: nil)
                    self.geoWindowView?.loadGgbBase64(b64)
                    self.onboardingCoordinator.offer(.importGgbFile, near: self.geoWindowView?.headerView)
                    self.showToast("正在加载：\(url.lastPathComponent)")
                }
            }
            return
        case .refPDF:
            let w = min(560, view.bounds.width - 48)
            let h = min(640, view.bounds.height - 140)
            let defaultFrame = CGRect(x: 32, y: 84, width: w, height: h)
            let savedFrame = WindowLayoutStore.load(key: "refPDF", defaultFrame: defaultFrame, within: view.safeAreaLayoutGuide.layoutFrame)
            floatingWindows.openOrRecall(
                kind: .refPDF,
                instanceKey: url.standardizedFileURL.path,
                title: "参考 PDF · \(url.lastPathComponent)",
                defaultFrame: savedFrame,
                minSize: CGSize(width: 300, height: 320),
                resourceKey: url.path
            ) {
                let hostVC = UIViewController()
                hostVC.view = ReferencePDFWindowView(url: url, frame: .zero)
                return hostVC
            }
            return
        case .pdf: break
        }
        let pages = canvas.compositor.pdfRasterizer.loadPDF(url: url)
        if pages > 0 {
            canvas.compositor.hasPDF = true
            canvas.wakeDisplayLink()
        } else {
            report("无法加载该 PDF 文件，请检查文件是否损坏或受密码保护。")
        }
    }

    // MARK: - Keyboard & Presentation Clicker Shortcuts (UIKeyCommand)

    override var canBecomeFirstResponder: Bool { true }

    override var keyCommands: [UIKeyCommand]? {
        guard presentedViewController == nil, view.isUserInteractionEnabled else { return nil }
        let escape = UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(handleEscapeOverlayCommand))
        if isEditingTextInput() { return [escape] }
        let undo = UIKeyCommand(input: "z", modifierFlags: .command, action: #selector(handleUndoCommand))
        undo.discoverabilityTitle = "撤销"
        let redo = UIKeyCommand(input: "z", modifierFlags: [.command, .shift], action: #selector(handleRedoCommand))
        redo.discoverabilityTitle = "重做"
        let prevArrow = UIKeyCommand(input: UIKeyCommand.inputLeftArrow, modifierFlags: [], action: #selector(handlePrevPageCommand))
        prevArrow.discoverabilityTitle = "上一页"
        let nextArrow = UIKeyCommand(input: UIKeyCommand.inputRightArrow, modifierFlags: [], action: #selector(handleNextPageCommand))
        nextArrow.discoverabilityTitle = "下一页"
        let prevClick = UIKeyCommand(input: UIKeyCommand.inputPageUp, modifierFlags: [], action: #selector(handlePrevPageCommand))
        let nextClick = UIKeyCommand(input: UIKeyCommand.inputPageDown, modifierFlags: [], action: #selector(handleNextPageCommand))
        let focus = UIKeyCommand(input: "f", modifierFlags: .command, action: #selector(handleToggleFocusCommand))
        focus.discoverabilityTitle = "专注全屏书写"
        let zoomReset = UIKeyCommand(input: "0", modifierFlags: .command, action: #selector(handleZoomResetCommand))
        zoomReset.discoverabilityTitle = "重置缩放为 100%"
        let zoomInEq = UIKeyCommand(input: "=", modifierFlags: .command, action: #selector(handleZoomInCommand))
        zoomInEq.discoverabilityTitle = "放大画布"
        let zoomInPlus = UIKeyCommand(input: "+", modifierFlags: .command, action: #selector(handleZoomInCommand))
        zoomInPlus.discoverabilityTitle = "放大画布"
        let zoomOut = UIKeyCommand(input: "-", modifierFlags: .command, action: #selector(handleZoomOutCommand))
        zoomOut.discoverabilityTitle = "缩小画布"
        let tools: [(String, String)] = [
            ("1", "钢笔"),
            ("2", "铅笔"),
            ("3", "荧光笔"),
            ("4", "橡皮擦"),
            ("5", "套索选择")
        ]
        var cmds: [UIKeyCommand] = [undo, redo, prevArrow, nextArrow, prevClick, nextClick, focus, zoomReset, zoomInEq, zoomInPlus, zoomOut, escape]
        for (key, title) in [("c", "拷贝"), ("x", "剪切"), ("v", "粘贴")] {
            let command = UIKeyCommand(input: key, modifierFlags: .command, action: #selector(handleCanvasClipboard(_:)))
            command.discoverabilityTitle = title
            cmds.append(command)
        }
        for (key, title) in tools {
            let cmd = UIKeyCommand(input: key, modifierFlags: [], action: #selector(handleBrushShortcut(_:)))
            cmd.discoverabilityTitle = "切换到\(title)"
            cmds.append(cmd)
        }
        return cmds
    }

    @objc private func handleCanvasClipboard(_ command: UIKeyCommand) {
        guard !isEditingTextInput(), overlayReadable, let canvas = canvasView else { return }
        switch command.input {
        case "c":
            if let i = overlayView.selectedCardIndex { overlayView.onCopy?(i) }
            else if overlayView.lassoScreenRect != nil { overlayView.onCopySelection?() }
        case "x":
            if let i = overlayView.selectedCardIndex { copyCanvasCard(at: i, cut: true) }
        case "v":
            if clipboard.canPaste {
                pasteFromClipboard(at: canvas.physics.screenToWorld(canvas.physics.visibleCenterScreen))
            }
        default: break
        }
    }

    @objc private func handleEscapeOverlayCommand() {
        guard presentedViewController == nil, view.isUserInteractionEnabled else { return }
        if SFDesignTokens.endTextEditing(in: view) { return }
        // The frontmost surface owns Escape, including when it is a custom dockable tool.
        for surface in view.subviews.reversed() where !surface.isHidden && surface.alpha > 0.01 {
            if surface === spotlight { spotlight.closeSpotlight(); return }
            if surface === sidePanel && sidePanel.isShowing { sidePanel.hide(); return }
            if surface === bookshelfDrawer && bookshelfDrawer.isOpen { bookshelfDrawer.dismissDrawer(); return }
            if surface === timerPill { timerPill.pause(); timerPill.isHidden = true; syncTopChrome(); return }
            if let window = surface as? SFFloatingToolWindow, floatingWindows.minimizeIfExpanded(window) { return }
        }
    }

    private func isEditingTextInput() -> Bool {
        if presentedViewController != nil || !view.isUserInteractionEnabled { return true }
        guard let root = view.window else { return false }
        return Self.hasEditingResponder(in: root)
    }

    private static func hasEditingResponder(in view: UIView) -> Bool {
        if (view is UITextField || view is UITextView), view.isFirstResponder {
            return true
        }
        let className = NSStringFromClass(type(of: view))
        if className.contains("WKContentView"), view.isFirstResponder {
            return true
        }
        for sub in view.subviews {
            if hasEditingResponder(in: sub) { return true }
        }
        return false
    }

    @objc private func handleUndoCommand() {
        guard !isEditingTextInput() else { return }
        handleDockAction(.undo)
    }

    @objc private func handleRedoCommand() {
        guard !isEditingTextInput() else { return }
        handleDockAction(.redo)
    }

    @objc private func handlePrevPageCommand() {
        guard !isEditingTextInput(), let canvas = canvasView else { return }
        switchPage(to: Int(canvas.currentPageIndex) - 1)
    }

    @objc private func handleNextPageCommand() {
        guard !isEditingTextInput(), let canvas = canvasView else { return }
        switchPage(to: Int(canvas.currentPageIndex) + 1)
    }

    @objc private func handleToggleFocusCommand() {
        guard !isEditingTextInput() else { return }
        toggleFocusMode()
    }

    @objc private func handleZoomResetCommand() {
        guard !isEditingTextInput(), let canvas = canvasView, !canvas.isPencilContactActive else { return }
        let oldOffset = canvas.physics.offset
        if !canvas.resetToActualSize(), canvas.physics.offset != oldOffset { publishCameraChange(canvas) }
    }

    @objc private func handleZoomInCommand() { zoomCanvas(by: 1.2) }

    @objc private func handleZoomOutCommand() { zoomCanvas(by: 1 / 1.2) }

    private func zoomCanvas(by factor: CGFloat) {
        guard !isEditingTextInput(), let canvas = canvasView, !canvas.isPencilContactActive else { return }
        let oldOffset = canvas.physics.offset
        let changed = canvas.physics.setScale(canvas.physics.scale * factor, anchorScreen: canvas.physics.visibleCenterScreen)
        // setScale may clamp an overscrolled offset even at the zoom limit.
        if changed || oldOffset != canvas.physics.offset { publishCameraChange(canvas) }
    }

    static func followedOffset(_ viewport: RoomSync.ViewportSync, anchor: CGPoint) -> CGPoint? {
        guard (0.1...8).contains(viewport.scale) else { return nil }
        let x = anchor.x - CGFloat(viewport.centerX * viewport.scale)
        let y = anchor.y - CGFloat(viewport.centerY * viewport.scale)
        guard Float(x).isFinite, Float(y).isFinite else { return nil }
        return CGPoint(x: x, y: y)
    }

    private func publishCameraChange(_ canvas: CanvasMetalView) {
        canvas.equalsGuide.updateViewport(worldToScreen: canvas.physics.worldToScreen, scale: canvas.physics.scale)
        canvas.onZoomChanged?(canvas.physics.scale)
        canvas.onCameraChanged?()
        canvas.wakeDisplayLink()
    }

    @objc private func handleBrushShortcut(_ sender: UIKeyCommand) {
        guard !isEditingTextInput() else { return }
        let tool: SFToolType
        switch sender.input {
        case "1": tool = .pen
        case "2": tool = .pencil
        case "3": tool = .highlighter
        case "4": tool = .eraser
        case "5": tool = .lasso
        default: return
        }
        brush.tool = tool
        if tool != .lasso, let eng = engine {
            sf_engine_clear_selection(eng)
            overlayView.lassoScreenRect = nil
        }
        overlayView.editingCards = false
        dock.syncBrush(brush)
        syncBrushControls()
        canvasView?.applyBrush(brush)
        splitCompare.applyBrush(brush)
        view.setNeedsLayout()
    }

    // MARK: - Global Drag & Drop Import (UIDropInteractionDelegate)

    func dropInteraction(_ interaction: UIDropInteraction, canHandle session: UIDropSession) -> Bool {
        session.canLoadObjects(ofClass: UIImage.self)
            || session.hasItemsConforming(toTypeIdentifiers: [UTType.pdf.identifier, UTType.plainText.identifier])
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidUpdate session: UIDropSession) -> UIDropProposal {
        UIDropProposal(operation: .copy)
    }

    func dropInteraction(_ interaction: UIDropInteraction, performDrop session: UIDropSession) {
        guard let canvas = canvasView else { return }
        let worldPt = canvas.physics.screenToWorld(session.location(in: canvas))
        let revision = overlayRevision

        if let payload = session.items.first?.localObject as? SFDraggedAssetPayload {
            insertAsset(payload, at: worldPt)
            return
        }
        if let stencil = session.items.first?.localObject as? ExcalidrawLibraryViewController.DraggedStencilPayload,
           let png = stencil.image.pngData() {
            let size = CGSize(width: max(80, stencil.image.size.width), height: max(80, stencil.image.size.height))
            insertAsset(.stencil(stencil.name, size, png), at: worldPt)
            return
        }

        if session.canLoadObjects(ofClass: UIImage.self) {
            session.loadObjects(ofClass: UIImage.self) { [weak self] objects in
                guard let self = self, let images = objects as? [UIImage], !images.isEmpty else { return }
                DispatchQueue.global(qos: .userInitiated).async {
                    var pending: [(SFImageCard, Data)] = []
                    for (idx, img) in images.enumerated() {
                        let maxSide = max(img.size.width, img.size.height)
                        let scaleFactor = maxSide > 1200 ? 1200 / maxSide : 1.0
                        let targetSize = CGSize(width: max(1, img.size.width * scaleFactor), height: max(1, img.size.height * scaleFactor))
                        guard let resized = SFDesignTokens.renderSRGBImage(size: targetSize, scale: 1.0, opaque: true, draw: { _ in
                            img.draw(in: CGRect(origin: .zero, size: targetSize))
                        }), let data = resized.jpegData(compressionQuality: 0.78) else { continue }
                        let dispScale = 420 / max(1, max(targetSize.width, targetSize.height))
                        let rect = CGRect(
                            x: worldPt.x + CGFloat(idx) * 28,
                            y: worldPt.y + CGFloat(idx) * 28,
                            width: max(80, targetSize.width * dispScale),
                            height: max(60, targetSize.height * dispScale)
                        )
                        pending.append((SFImageCard(worldRect: rect, fileName: "dropped.jpg", caption: "拖入图片"), data))
                    }
                    DispatchQueue.main.async { [weak self] in
                        guard let self = self, self.overlayRevision == revision, !pending.isEmpty else { return }
                        var next = self.pageOverlay
                        next.cards.append(contentsOf: pending.map { OverlayCard.image($0.0, $0.1) })
                        let count = pending.count
                        self.store(next) { [weak self] success in
                            if success { self?.showToast("已拖入 \(count) 张图片") }
                        }
                    }
                }
            }
            return
        }

        if let pdfItem = session.items.first(where: { $0.itemProvider.hasItemConformingToTypeIdentifier(UTType.pdf.identifier) }) {
            let provider = pdfItem.itemProvider
            provider.loadFileRepresentation(forTypeIdentifier: UTType.pdf.identifier) { [weak self] tempURL, _ in
                guard let tempURL = tempURL else { return }
                let dest = FileManager.default.temporaryDirectory
                    .appendingPathComponent("drop-\(UUID().uuidString)-\(tempURL.lastPathComponent)")
                do {
                    try FileManager.default.copyItem(at: tempURL, to: dest)
                } catch {
                    return
                }
                DispatchQueue.main.async { [weak self] in
                    self?.promptDroppedPDF(url: dest)
                }
            }
            return
        }

        if session.canLoadObjects(ofClass: NSString.self) {
            session.loadObjects(ofClass: NSString.self) { [weak self] items in
                guard let self = self,
                      let raw = (items.first as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !raw.isEmpty else { return }
                DispatchQueue.main.async { [weak self] in
                    guard let self = self, self.overlayRevision == revision else { return }
                    let looksLikeLatex = raw.contains("\\") || raw.contains("∫") || raw.contains("∑") || raw.contains("√") || raw.contains("^")
                    if looksLikeLatex {
                        let cleaned = SFLatexSanitizer.sanitize(raw)
                        self.insert(.formula(SFFormulaItem(worldRect: CGRect(origin: worldPt, size: CGSize(width: 420, height: 80)), latex: cleaned)), at: worldPt, successMessage: "已拖入 LaTeX 公式")
                    } else {
                        self.insert(.text(SFTextCard(worldRect: CGRect(origin: worldPt, size: CGSize(width: 340, height: 96)), text: raw)), at: worldPt, successMessage: "已拖入文本卡片")
                    }
                }
            }
        }
    }

    private func promptDroppedPDF(url: URL) {
        let alert = SFGlassDialog(
            title: "导入拖入的 PDF",
            message: url.lastPathComponent,
            preferredStyle: .actionSheet
        )
        alert.addAction(SFDialogAction(title: "作为底图瓦片加载", style: .default) { [weak self] _ in
            guard let self = self, let canvas = self.canvasView else { return }
            let pages = canvas.compositor.pdfRasterizer.loadPDF(url: url)
            if pages > 0 {
                canvas.compositor.hasPDF = true
                canvas.wakeDisplayLink()
                self.showToast("已加载 \(pages) 页 PDF 底图")
            } else {
                self.report("无法读取拖入的 PDF 文件。")
            }
        })
        alert.addAction(SFDialogAction(title: "在参考 PDF 浮窗打开", style: .default) { [weak self] _ in
            guard let self = self else { return }
            let w = min(560, self.view.bounds.width - 48)
            let h = min(640, self.view.bounds.height - 140)
            self.floatingWindows.openOrRecall(
                kind: .refPDF,
                instanceKey: url.standardizedFileURL.path,
                title: "参考 PDF · \(url.lastPathComponent)",
                defaultFrame: CGRect(x: 32, y: 84, width: w, height: h),
                minSize: CGSize(width: 300, height: 320),
                resourceKey: url.path
            ) {
                let hostVC = UIViewController()
                hostVC.view = ReferencePDFWindowView(url: url, frame: .zero)
                return hostVC
            }
        })
        alert.addAction(SFDialogAction(title: "取消", style: .cancel) { _ in
            try? FileManager.default.removeItem(at: url)
        })
        present(alert, animated: true)
    }

    #if DEBUG
    private func toggleInkFeelDebugPanel() {
        if let existing = inkFeelDebugPanel {
            if existing.isHidden {
                existing.show(for: brush.nibStyle)
                view.bringSubviewToFront(existing)
            } else {
                existing.isHidden = true
            }
            return
        }
        guard let eng = engine else { return }
        let panel = InkFeelDebugPanelView(engine: eng, initialNib: brush.nibStyle)
        panel.onFeelChanged = { [weak self] nib in
            guard let self else { return }
            self.canvasView?.reloadInkFeelConfig(nibStyle: self.brush.nibStyle)
            if nib == self.brush.nibStyle {
                self.canvasView?.wakeDisplayLink()
            }
        }
        view.addSubview(panel)
        NSLayoutConstraint.activate([
            panel.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 14),
            panel.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor)
        ])
        panel.show(for: brush.nibStyle)
        view.bringSubviewToFront(panel)
        inkFeelDebugPanel = panel
    }
    #endif
}

extension WorkspaceViewController: UIEditMenuInteractionDelegate {
    static func makeCanvasLongPress(target: WorkspaceViewController) -> UILongPressGestureRecognizer {
        let press = UILongPressGestureRecognizer(target: target, action: #selector(WorkspaceViewController.showCanvasMenu(_:)))
        press.allowedTouchTypes = [UITouch.TouchType.direct, .indirectPointer].map { NSNumber(value: $0.rawValue) }
        press.numberOfTouchesRequired = 1
        press.minimumPressDuration = 0.42
        press.allowableMovement = 12
        press.delaysTouchesBegan = false
        press.delaysTouchesEnded = false
        // Only the recognized finger contact is cancelled, so a hold cannot leave a dot.
        press.cancelsTouchesInView = true
        press.delegate = target
        return press
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer is UITapGestureRecognizer {
            return (brush.tool == .pointer || canvasView?.isPencilContactActive == false) && canvasMenu == nil
        }
        guard gestureRecognizer === canvasLongPress else { return true }
        guard let canvas = canvasView, overlayReadable, !overlayStore.hasPendingWrites,
              !canvas.isPencilContactActive, presentedViewController == nil, canvasMenu == nil,
              !bookshelfDrawer.isOpen, !isEditingTextInput(),
              canvas.bounds.contains(gestureRecognizer.location(in: canvas)) else { return false }

        func dragging(_ view: UIView) -> Bool {
            guard !view.isHidden, view.alpha > 0.01 else { return false }
            if view.gestureRecognizers?.contains(where: {
                ($0 is UIPanGestureRecognizer || $0 is UIPinchGestureRecognizer)
                    && ($0.state == .began || $0.state == .changed)
            }) == true { return true }
            return view.subviews.contains(where: dragging)
        }
        return !dragging(canvas) && !dragging(overlayView)
            && !floatingWindows.entries.values.contains { dragging($0.windowView) }
    }

    @objc private func canvasNavigationBegan(_ gesture: UIGestureRecognizer) {
        if gesture.state == .began { dismissCanvasMenu() }
    }

    @objc private func showCanvasMenu(_ press: UILongPressGestureRecognizer) {
        guard press.state == .began, let canvas = canvasView, !canvas.isPencilContactActive else { return }
        let source = press.location(in: view)
        let target = overlayView.menuTarget(at: press.location(in: overlayView))
        let point = canvas.physics.screenToWorld(press.location(in: canvas))
        let revision = overlayRevision
        let presentation = presentationRevision
        let selection = selectionGeneration
        canvasMenu = CanvasMenuCommand.menu(for: target, canPaste: target == .blank && canPaste) { [weak self] command in
            guard let self, self.overlayRevision == revision, self.presentationRevision == presentation,
                  self.overlayReadable, !self.overlayStore.hasPendingWrites, self.canvasView?.isPencilContactActive == false else { return }
            if target == .selection && self.selectionGeneration != selection { return }
            self.performCanvasCommand(command, target: target, at: point)
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        canvasEditMenu.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: source))
    }

    func editMenuInteraction(_ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration,
                             suggestedActions: [UIMenuElement]) -> UIMenu? {
        canvasMenu
    }

    func editMenuInteraction(_ interaction: UIEditMenuInteraction, willDismissMenuFor configuration: UIEditMenuConfiguration,
                             animator: UIEditMenuInteractionAnimating) {
        canvasMenu = nil
    }

    private func dismissCanvasMenu() {
        guard canvasMenu != nil else { return }
        canvasMenu = nil
        canvasEditMenu.dismissMenu()
    }

    private func selectionDidTransform(label: String) {
        onboardingCoordinator.mastered(.lassoSelectionActions)
        selectionGeneration &+= 1
        undoCoordinator.syncInkMutationIfCommitted(label: label)
        overlayView.lassoScreenRect = canvasView?.querySelectionScreenRect()
        syncUndoRedoState()
        refreshSelectionOutputs()
        canvasView?.wakeDisplayLink()
    }

    private func refreshSelectionOutputs() {
        guard let canvas = canvasView else { return }
        thumbnailService.invalidate(notebookId: activeNotebookId, pageId: pageIDString(at: Int(canvas.currentPageIndex)))
        refreshActiveReferenceShelf()
        scheduleWebPageSnapshot()
    }

    private func performCanvasCommand(_ command: CanvasMenuCommand, target: CanvasMenuTarget, at point: CGPoint) {
        switch target {
        case .card(let index, _):
            guard pageOverlay.cards.indices.contains(index) else { return }
            switch command {
            case .copy, .cut:
                copyCanvasCard(at: index, cut: command == .cut)
            case .duplicate: duplicateCard(index)
            case .edit: editCard(index)
            case .delete: deleteCard(at: index)
            default: break
            }
        case .selection:
            guard overlayView.lassoScreenRect != nil else { return }
            switch command {
            case .copy: overlayView.onCopySelection?()
            case .duplicate: overlayView.onDuplicateSelection?()
            case .formulaOCR: overlayView.onOcrFormulaSelection?()
            case .textOCR: overlayView.onOcrTextSelection?()
            case .delete: overlayView.onDeleteSelection?()
            default: break
            }
        case .blank:
            switch command {
            case .paste: pasteFromClipboard(at: point)
            case .text: promptTextCard(at: point, centered: true)
            case .formula:
                // A one-shot editor must not change the destination of an existing floating editor.
                let revision = overlayRevision
                let editor = FormulaEditorViewController()
                editor.onInsertFormula = { [weak self] item in
                    guard let self, self.overlayRevision == revision else { return }
                    self.insert(.formula(item), centeredAt: point, successMessage: "已插入公式")
                }
                editor.onSendToGeoGebra = { [weak self] in self?.openOfflineGeoGebraWindow(initialCommands: $0) }
                presentSheet(editor)
            case .image:
                picking = .image
                openFilePicker(types: [.image], at: point)
            default: break
            }
        }
    }

    // MARK: - Internal Testing Accessors

    var floatingWindowsForTesting: FloatingWindowCoordinator { floatingWindows }
    var brushWheelForTesting: BrushQuickWheelView { brushWheel }
    var brushBarForTesting: BrushFloatingBarView { brushBar }
    var quickWheelForTesting: QuickActionWheelView { quickWheel }
    var quickBarForTesting: QuickToolsBarView { quickBar }
    func triggerBrushQuickActionForTesting(_ action: SFBrushQuickAction) { handleBrushQuickAction(action) }
    func triggerQuickToolActionForTesting(_ tool: SFQuickToolID) { handleQuickToolAction(tool) }
}

// MARK: - Onboarding adapter (feature modules only publish UIKit anchors)
extension WorkspaceViewController {
    var guideAlignmentAnchor: UIView? { canvasView?.equalsGuide }
    func alignmentRect(in surface: UIView) -> CGRect? {
        guard let guide = canvasView?.equalsGuide, let point = guide.activeAlignmentPoint else { return nil }
        let center = guide.convert(point, to: surface)
        guard surface.bounds.contains(center) else { return nil }
        return CGRect(x: center.x - 5, y: center.y - 5, width: 10, height: 10)
    }
    func prepareQuickTour() {
        if focusMode { toggleFocusMode() }
        if sidePanel.isShowing { sidePanel.hide() }
        if bookshelfDrawer.isOpen { bookshelfDrawer.dismissDrawer() }
        dock.setToolPage(.primary, animated: false)
        view.layoutIfNeeded()
        dock.revealGuideTool(.lasso)
    }
    var guideReady: Bool { engine != nil && canvasView != nil }
    var guideClassroom: Bool {
        focusMode || collaboration.sessionState.isActive || PresentationSceneDelegate.hasConnectedExternalDisplay ||
            (slidevExpanded && slidevSession.state.currentURL != nil)
    }
    var guideBusy: Bool {
        guard let window = viewIfLoaded?.window else { return true }
        return canvasView?.isStrokeActive == true || splitCompare.compareCanvasView?.isStrokeActive == true ||
            Self.hasEditingResponder(in: window) || dock.guideDragging || overlayView.guideTransforming ||
            (canvasView?.gestureRecognizers?.contains { $0.state == .began || $0.state == .changed } ?? false)
    }
    var guideSteps: [SFSpotlightTourOverlayView.Step] {
        [
            .init(page: SFGuidePage("从这里开始书写", "再次轻点画笔调整笔锋和粗细。长按工具栏边缘可以移动。"),
                  anchor: { [weak self] in self?.dock.toolsAnchorView }, shape: .pill, allowsCutoutPassThrough: true),
            .init(page: SFGuidePage("圈选笔迹", "套索圈选后可以移动、缩放、识别公式，或交给 AI。"),
                  anchor: { [weak self] in self?.dock.toolAnchorView(for: .lasso) ?? self?.dock.toolsAnchorView }, shape: .circle, allowsCutoutPassThrough: true),
            .init(page: SFGuidePage("丰富数学笔记", "轻点加号，插入图片、公式、文本或互动课件。"),
                  anchor: { [weak self] in self?.dock.insertAnchorView }, shape: .circle, allowsCutoutPassThrough: true),
            .init(page: SFGuidePage("打开数学工作台", "从工具箱进入绘图与演算。在应用设置里随时查看使用指南。"),
                  anchor: { [weak self] in self?.topRightPill }, shape: .pill, allowsCutoutPassThrough: true)
        ]
    }
    func guideTargets(_ window: SFFloatingToolWindow) -> [UIView] {
        let controller = floatingWindows.entries[window.windowID]?.controller
        if let python = controller as? SFPythonFloatingViewController { return python.guideTargets }
        if let tutor = controller as? AITutorViewController { return tutor.guideTargets }
        if window.windowID.kind == .geogebra, let geoWindowView { return geoWindowView.guideTargets }
        if window.windowID.kind == .slidev { return slidevHeaderBar.guideTargets }
        if window.windowID.kind == .browser, let browserWindowView { return browserWindowView.guideTargets }
        if let scratch = controller as? HandwritingScratchpadViewController { return scratch.guideTargets }
        if let hub = controller as? StickerAndAssetHubViewController { return hub.guideTargets }
        if let library = controller as? ExcalidrawLibraryViewController { return library.guideTargets }
        if let formulas = controller as? FormulaLibraryViewController { return formulas.guideTargets }
        if let models = controller as? FormulaModelManagerViewController { return models.guideTargets }
        if let problems = controller as? ProblemBankViewController { return problems.guideTargets }
        if let video = controller?.viewIfLoaded as? VideoPlayerWindowView { return video.guideTargets }
        if let calc = controller?.viewIfLoaded?.subviews.first(where: { $0 is ScientificCalculatorView }) as? ScientificCalculatorView {
            return calc.guideTargets
        }
        return [window.windowHeaderAnchor, window.contentContainer]
    }
    private func bindGuides() {
        floatingWindows.onWindowExpanded = { [weak self] kind, host in
            self?.onboardingCoordinator.expanded(kind, host)
        }
        floatingWindows.onWindowCollapsedOrClosed = { [weak self] _, host in
            self?.onboardingCoordinator.remove(from: host)
        }
        floatingWindows.onWindowGeometryChanged = { [weak self] _ in self?.onboardingCoordinator.relayoutIfVisible() }
        dock.onDockMoved = { [weak self] in self?.onboardingCoordinator.mastered(.dockDragEdge) }
        dock.onOptionsBubblePresented = { [weak self] tool, anchor in
            guard tool == .eraser else { return }
            self?.onboardingCoordinator.offer(.eraserClearPage, near: anchor, host: self?.presentedViewController?.view)
        }
        overlayView.onCardSelected = { [weak self] card in
            self?.onboardingCoordinator.offer(.cardResizeAndRotate, near: card) { [weak self, weak card] in
                guard let self, let i = self.overlayView.selectedCardIndex else { return false }
                return self.overlayView.cardAnchor(at: i) === card
            }
        }
    }
    private func offerBackup(in host: UIView, near anchor: UIView?) {
        guard !SFOnboardingStore.shared.testing,
              (UserDefaults.standard.string(forKey: "sf.webdav.url") ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              library.loadNotebooks().filter({ !trashStore.isNotebookTrashed($0.id) }).count >= 2 else { return }
        onboardingCoordinator.offer(.webDavSyncBackup, near: anchor, host: host)
    }
    private func panelHint(_ id: SFContextualTipID, _ controller: UIViewController) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self, weak controller] in
            guard let host = controller?.viewIfLoaded, host.window != nil else { return }
            self?.onboardingCoordinator.offer(id, near: host.subviews.first ?? host, host: host)
        }
    }
    func startGuidePractice() {
        guard let metalContext,
              let practice = SFOnboardingPracticeController(configuration: engineConfiguration(), context: metalContext) else {
            report("练习画布无法启动，请稍后重试。")
            return
        }
        present(practice, animated: true)
    }
    private func confirmGuideReset() {
        let alert = SFGlassDialog(title: "重置全部指引进度？", message: "清除导览、操作技巧和练习进度，保留显示偏好和所有笔记。", preferredStyle: .alert)
        alert.addAction(SFDialogAction(title: "取消", style: .cancel))
        alert.addAction(SFDialogAction(title: "重置", style: .destructive) { [weak self] _ in
            SFOnboardingStore.shared.resetAll()
            self?.onboardingCoordinator.presentInitialTourIfNeeded()
        })
        present(alert, animated: true)
    }
    private func showGuide() {
        let help = SFOnboardingHelpViewController(style: .insetGrouped)
        help.open = { [weak self] in self?.locateGuide($0) }
        help.replay = { [weak self] in self?.onboardingCoordinator.replayTourFromSettings() }
        help.practice = { [weak self] in self?.startGuidePractice() }
        presentWorkspaceForm(help)
    }
    private func locateGuide(_ destination: SFGuideDestination) {
        onboardingCoordinator.cancelRequest()
        switch destination {
        case .手势:
            prepareQuickTour()
            dock.revealUndo()
            onboardingCoordinator.locate(.twoFingerUndoGesture, anchor: dock.undoAnchorView ?? dock.toolsAnchorView)
        case .工具栏:
            prepareQuickTour()
            onboardingCoordinator.locate(.dockDragEdge, anchor: dock.toolsAnchorView)
        case .画笔, .套索:
            if focusMode { toggleFocusMode() }
            let tool: SFToolType = destination == .套索 ? .lasso : .pen
            dock.revealGuideTool(tool)
            var next = brush
            next.tool = tool
            dock.onSelectTool?(tool)
            dock.syncBrush(next)
            dock.onBrushChanged?(next)
        case .快捷: presentQuickToolsSettings()
        case .插入: presentInsertHub()
        case .更多: presentMoreHub()
        case .参考: presentReferenceShelf()
        case .指令: presentCanvasCommand()
        case .协作: presentCollaboration()
        case .回收: presentTrash()
        case .设置: presentAppSettings()
        case .mini(let id):
            onboardingCoordinator.request(id)
            if let entry = floatingWindows.entries.values.first(where: {
                !$0.isExternallyDocked && (id == .floatingShell || SFMiniTourID.window($0.id.kind) == id)
            }) {
                floatingWindows.expand(entry.id)
                if entry.record.mode == .expanded { onboardingCoordinator.expanded(entry.id.kind, entry.windowView) }
                return
            }
            switch id {
            case .floatingShell, .scratchpadWindow: openHandwritingScratchpad()
            case .mathToolboxHub: presentMathToolboxHub()
            case .aiTutorDrawer: presentAITutor(attachCanvas: false)
            case .geoGebraEditor: openOfflineGeoGebraWindow(initialCommands: nil)
            case .scientificCalcPanel: openFloatingScientificCalculator()
            case .excalidrawLibrary: presentExcalidrawLibrary()
            case .floatingBrowser: openFloatingBrowser(initialURL: nil)
            case .slidevPresentation: openSlidev(initialURL: nil)
            case .pythonWorkbench: openPython()
            case .splitCompareView:
                if splitCompare.isOpen {
                    onboardingCoordinator.panel(id, host: splitCompare.compareContainer, targets: splitCompare.compareHeader.guideTargets)
                } else { toggleSplitCompare() }
            case .videoWindow: presentVideoLauncher()
            case .refPdfWindow:
                picking = .refPDF
                openFilePicker(types: [.pdf])
            case .formulaWindow: presentFormulaLibrary()
            case .problemWindow: presentProblemBank()
            case .modelOcrWindow:
                floatingWindows.openOrRecall(kind: .modelManager, title: "公式识别模型") { FormulaModelManagerViewController() }
            }
        }
    }
}
