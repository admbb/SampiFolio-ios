import UIKit
import SFModel
import SFMetalRenderer
import SFInkCanvas
import SFStorage
import SFUIKitDesign
import SFNotebookFeature
import SFCalculatorFeature
import SFCollabFeature
import SFMediaWindowFeature
import UniformTypeIdentifiers
import CSampiFolioCore

/// Cross-module coordinator routing pure UIKit workspace actions.
final class WorkspaceCoordinator {
    weak var presenter: UIViewController?
    private weak var canvasView: CanvasMetalView?

    init(presenter: UIViewController, canvasView: CanvasMetalView?) {
        self.presenter = presenter
        self.canvasView = canvasView
    }

    func presentNotebookSheet(onImportPDF: @escaping () -> Void) {
        let vc = NotebookShelfViewController()
        vc.onSelectPaper = { [weak self] style, theme in
            self?.canvasView?.applyPaper(style: style, theme: theme)
        }
        vc.onImportPDF = onImportPDF
        presentSheet(vc)
    }

    func presentCalculator() {
        presentSheet(CalculatorPanelViewController())
    }

    func presentCollab() {
        presentSheet(CollabRoomViewController())
    }

    func presentGeoGebra() {
        presentSheet(MediaWindowViewController())
    }

    private func presentSheet(_ vc: UIViewController) {
        let nav = UINavigationController(rootViewController: vc)
        vc.navigationItem.rightBarButtonItem = UIBarButtonItem(
            systemItem: .close,
            primaryAction: UIAction { [weak nav] _ in nav?.dismiss(animated: true) }
        )
        nav.modalPresentationStyle = .pageSheet
        presenter?.present(nav, animated: true)
    }
}

/// Pure UIKit main workspace stage (ZERO SwiftUI).
/// Hosts the full-screen `CanvasMetalView` plus minimal floating tool dock & status pills.
final class WorkspaceViewController: UIViewController, UIDocumentPickerDelegate {
    private var engine: OpaquePointer?
    private var metalContext: MetalContext?
    private var canvasView: CanvasMetalView?
    private let walStore = WALNotebookStore()
    private var coordinator: WorkspaceCoordinator?
    private var brush = SFBrushState()
    private let zoomLabel = UILabel()
    private var activeNotebookId = "default-ipad-notebook"

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 0.90, green: 0.89, blue: 0.86, alpha: 1.0)

        setupEngineAndCanvas()
        coordinator = WorkspaceCoordinator(presenter: self, canvasView: canvasView)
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
            withUnsafeMutableBytes(of: &devId) { dst in
                dst.copyBytes(from: raw.prefix(16))
            }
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
                fallback.centerYAnchor.constraint(equalTo: view.centerYAnchor),
                fallback.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 24),
                fallback.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -24)
            ])
            return
        }

        self.metalContext = ctx
        self.canvasView = canvas
        canvas.translatesAutoresizingMaskIntoConstraints = false
        canvas.applyBrush(brush)
        canvas.applyPaper(style: .grid, theme: .warmIvory)
        canvas.onZoomChanged = { [weak self] scale in
            self?.zoomLabel.text = String(format: "%.0f%%", scale * 100.0)
        }
        canvas.onPencilDoubleTap = { [weak self] action in
            guard let self = self else { return }
            if action == .switchEraser {
                self.brush.tool = (self.brush.tool == .eraser) ? .pen : .eraser
            } else {
                self.brush.tool = (self.brush.tool == .pen) ? .highlighter : .pen
            }
            self.canvasView?.applyBrush(self.brush)
        }

        view.addSubview(canvas)
        NSLayoutConstraint.activate([
            canvas.topAnchor.constraint(equalTo: view.topAnchor),
            canvas.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            canvas.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            canvas.trailingAnchor.constraint(equalTo: view.trailingAnchor)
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

    private func setupFloatingChrome() {
        // Top-left title & status pill
        let topPill = SFFloatingPillView(axis: .horizontal)
        let titleLabel = UILabel()
        titleLabel.text = "SampiFolio"
        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        titleLabel.textColor = .label
        zoomLabel.text = "100%"
        zoomLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        zoomLabel.textColor = .secondaryLabel
        let hzBadge = UILabel()
        hzBadge.text = "120Hz"
        hzBadge.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        hzBadge.textColor = SFDesignTokens.accentBlue
        topPill.contentStack.addArrangedSubview(titleLabel)
        topPill.contentStack.addArrangedSubview(zoomLabel)
        topPill.contentStack.addArrangedSubview(hzBadge)
        view.addSubview(topPill)

        // Bottom floating tool dock
        let dock = SFFloatingPillView(axis: .horizontal)
        dock.contentStack.spacing = 10

        for tool in [SFToolType.pen, .pencil, .highlighter, .eraser] {
            let btn = makeIconButton(symbol: tool.sfSymbolName, tint: .label) { [weak self] in
                guard let self = self else { return }
                self.brush.tool = tool
                self.canvasView?.applyBrush(self.brush)
            }
            dock.contentStack.addArrangedSubview(btn)
        }

        for argb in SFDesignTokens.inkPalette.prefix(5) {
            let swatch = UIButton(type: .system)
            swatch.backgroundColor = UIColor(
                red: CGFloat((argb >> 16) & 0xFF) / 255.0,
                green: CGFloat((argb >> 8) & 0xFF) / 255.0,
                blue: CGFloat(argb & 0xFF) / 255.0,
                alpha: 1.0
            )
            swatch.layer.cornerRadius = 11
            swatch.layer.borderWidth = 1
            swatch.layer.borderColor = UIColor.black.withAlphaComponent(0.15).cgColor
            swatch.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                swatch.widthAnchor.constraint(equalToConstant: 22),
                swatch.heightAnchor.constraint(equalToConstant: 22)
            ])
            swatch.addAction(UIAction { [weak self] _ in
                guard let self = self else { return }
                self.brush.colorARGB = argb
                self.canvasView?.applyBrush(self.brush)
            }, for: .touchUpInside)
            dock.contentStack.addArrangedSubview(swatch)
        }

        dock.contentStack.addArrangedSubview(makeIconButton(symbol: "arrow.uturn.backward", tint: .label) { [weak self] in
            if let eng = self?.engine, sf_engine_undo(eng) {
                self?.canvasView?.wakeDisplayLink()
            }
        })
        dock.contentStack.addArrangedSubview(makeIconButton(symbol: "arrow.uturn.forward", tint: .label) { [weak self] in
            if let eng = self?.engine, sf_engine_redo(eng) {
                self?.canvasView?.wakeDisplayLink()
            }
        })
        dock.contentStack.addArrangedSubview(makeIconButton(symbol: "doc.text", tint: SFDesignTokens.accentBlue) { [weak self] in
            self?.coordinator?.presentNotebookSheet(onImportPDF: { self?.openPDFPicker() })
        })
        dock.contentStack.addArrangedSubview(makeIconButton(symbol: "function", tint: SFDesignTokens.accentBlue) { [weak self] in
            self?.coordinator?.presentCalculator()
        })
        dock.contentStack.addArrangedSubview(makeIconButton(symbol: "person.2", tint: SFDesignTokens.accentBlue) { [weak self] in
            self?.coordinator?.presentCollab()
        })
        dock.contentStack.addArrangedSubview(makeIconButton(symbol: "globe", tint: SFDesignTokens.accentBlue) { [weak self] in
            self?.coordinator?.presentGeoGebra()
        })
        view.addSubview(dock)

        NSLayoutConstraint.activate([
            topPill.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            topPill.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            dock.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16),
            dock.centerXAnchor.constraint(equalTo: view.centerXAnchor)
        ])
    }

    private func makeIconButton(symbol: String, tint: UIColor, action: @escaping () -> Void) -> UIButton {
        let btn = UIButton(type: .system)
        btn.setImage(UIImage(systemName: symbol), for: .normal)
        btn.tintColor = tint
        btn.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            btn.widthAnchor.constraint(equalToConstant: 36),
            btn.heightAnchor.constraint(equalToConstant: 36)
        ])
        btn.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return btn
    }

    private func openPDFPicker() {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.pdf], asCopy: true)
        picker.delegate = self
        present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first, let canvas = canvasView else { return }
        let pages = canvas.compositor.pdfRasterizer.loadPDF(url: url)
        if pages > 0 {
            canvas.compositor.hasPDF = true
            canvas.wakeDisplayLink()
        }
    }
}
