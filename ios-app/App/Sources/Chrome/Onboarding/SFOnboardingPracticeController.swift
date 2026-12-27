import UIKit
import SFModel
import SFUIKitDesign
import SFInkCanvas
import SFMetalRenderer
import SFCalculatorFeature
import CSampiFolioCore

/// No notebook, file store, undo coordinator, collaboration or export bindings.
final class SFOnboardingPracticeController: UIViewController {
    private let store: SFOnboardingStore
    private let canvas: CanvasMetalView
    private let overlay = CanvasOverlayLayerView()
    private let prompt = SFGuideSurface.label("", size: 16, bold: true)
    private let detail = SFGuideSurface.label("", size: 14)
    private let tools = UIStackView()
    private let header = SFGlassMaterialView(shape: .rounded(20))
    private var step = 0
    private var undone = false
    private var moved = false
    private var closed = false
    private let instructions = [
        ("写下一个等式", "用手指或 Apple Pencil 在下方写一笔。"),
        ("撤销与重做", "先写一笔，再双指轻点撤销，三指轻点重做。"),
        ("移动笔迹", "写几笔，点套索圈住笔迹，再用手指拖动选区。"),
        ("一笔成型", "画一条直线或一个圆，在终点停笔片刻。"),
        ("排版公式", "插入示例公式，再用手指拖动它的角点。"),
        ("数学工具", "打开科学计算器，试算一道题。")
    ]

    init?(configuration: SFEngineConfig, context: MetalContext, store: SFOnboardingStore? = nil) {
        self.store = store ?? .shared
        guard let engine = sf_engine_create(configuration) else { return nil }
        guard let surface = CanvasMetalView(frame: CGRect(x: 0, y: 0, width: 320, height: 320), engine: engine, context: context) else {
            sf_engine_destroy(engine)
            return nil
        }
        canvas = surface
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
    }
    required init?(coder: NSCoder) { nil }
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        let exit = SFGuideSurface.action("退出练习") { [weak self] in self?.dismiss(animated: true) }
        let skip = SFGuideSurface.action("跳过") { [weak self] in self?.advance() }
        skip.accessibilityIdentifier = "onboarding.practice.skip"
        exit.accessibilityIdentifier = "onboarding.practice.exit"
        let row = UIStackView(arrangedSubviews: [prompt, skip, exit])
        row.alignment = .center
        tools.distribution = .fillEqually
        let stack = UIStackView(arrangedSubviews: [row, detail, tools])
        stack.axis = .vertical
        stack.spacing = 6
        header.contentView.addSubview(stack)
        [canvas, overlay, header].forEach { view.addSubview($0); $0.translatesAutoresizingMaskIntoConstraints = false }
        stack.translatesAutoresizingMaskIntoConstraints = false
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: safe.topAnchor, constant: 6),
            header.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 8),
            header.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -8),
            stack.topAnchor.constraint(equalTo: header.contentView.topAnchor, constant: 8),
            stack.bottomAnchor.constraint(equalTo: header.contentView.bottomAnchor, constant: -10),
            stack.leadingAnchor.constraint(equalTo: header.contentView.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: header.contentView.trailingAnchor, constant: -12),
            canvas.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 8),
            canvas.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            canvas.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            canvas.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            overlay.topAnchor.constraint(equalTo: canvas.topAnchor), overlay.bottomAnchor.constraint(equalTo: canvas.bottomAnchor),
            overlay.leadingAnchor.constraint(equalTo: canvas.leadingAnchor), overlay.trailingAnchor.constraint(equalTo: canvas.trailingAnchor)
        ])
        canvas.pencilOnlyMode = false
        canvas.holdToSnapEnabled = true
        canvas.onFrameRendered = { [weak self] in
            guard let self, self.step == 0, !self.canvas.isStrokeActive, sf_engine_can_undo(self.canvas.engine) else { return }
            self.advance()
        }
        canvas.onRequestUndoRedo = { [weak self] undo in
            guard let self, self.step == 1 else { return }
            let engine = self.canvas.engine
            if undo && sf_engine_undo(engine) {
                self.undone = true
                self.detail.text = "已撤销。现在用三指轻点画布重做。"
            } else if !undo && self.undone && sf_engine_redo(engine) {
                self.store.record(.twoFingerUndoGesture, .mastered)
                self.advance()
            }
            self.canvas.wakeDisplayLink()
        }
        canvas.onSelectionChanged = { [weak self] rect in
            if self?.step == 2 { self?.overlay.lassoScreenRect = rect }
        }
        canvas.onCameraChanged = { [weak self] in self?.position() }
        overlay.onBeginTransformSelection = { [weak self] in
            guard let self else { return false }
            self.moved = false
            return sf_engine_begin_selection_transform(self.canvas.engine) > 0
        }
        overlay.onPreviewTransformSelection = { [weak self] x, y, scale, anchor in
            guard let self else { return false }
            self.moved = abs(x) + abs(y) > 1
            self.canvas.wakeDisplayLink()
            return sf_engine_preview_selection_transform(self.canvas.engine, Float(x), Float(y), Float(scale), Float(anchor.x), Float(anchor.y)) > 0
        }
        overlay.onCommitTransformSelection = { [weak self] cancel in
            guard let self else { return }
            let changed = sf_engine_commit_selection_transform(self.canvas.engine, cancel)
            self.canvas.wakeDisplayLink()
            if !cancel && changed > 0 && self.moved && self.step == 2 {
                self.store.record(.lassoSelectionActions, .mastered)
                self.advance()
            }
        }
        canvas.onSmartShapeSnapped = { [weak self] _ in
            if let self, self.step == 3 {
                self.store.record(.smartShapeHold, .mastered)
                self.advance()
            }
        }
        step = max(0, min(5, store.practiceStep))
        render()
    }
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        position()
    }
    private func position() {
        guard !closed else { return }
        overlay.position(worldToScreen: canvas.physics.worldToScreen, scale: canvas.physics.scale)
        if step == 2 { overlay.lassoScreenRect = canvas.querySelectionScreenRect() }
    }
    private func select(_ tool: SFToolType) {
        var brush = SFBrushState()
        brush.tool = tool
        canvas.applyBrush(brush)
    }
    private func advance() {
        guard !closed, step < instructions.count else { return }
        step += 1
        store.practiceStep = step == instructions.count ? 0 : step
        render()
    }
    private func render() {
        tools.arrangedSubviews.forEach { $0.removeFromSuperview() }
        guard step < instructions.count else {
            prompt.text = "练习结束"
            detail.text = "退出后练习内容会清除，原笔记保持不变。"
            store.finishedGuide()
            return
        }
        prompt.text = "\(step + 1) / 6  " + instructions[step].0
        detail.text = instructions[step].1
        overlay.lassoScreenRect = nil
        if step != 4 && overlay.editingCards {
            overlay.display([])
            overlay.editingCards = false
            canvas.compositor.formulas = []
            canvas.wakeDisplayLink()
        }
        sf_engine_clear_selection(canvas.engine)
        select(.pen)
        if step == 2 {
            tools.addArrangedSubview(SFGuideSurface.action("画笔") { [weak self] in self?.select(.pen) })
            tools.addArrangedSubview(SFGuideSurface.action("套索", filled: true) { [weak self] in self?.select(.lasso) })
        } else if step == 4 {
            tools.addArrangedSubview(SFGuideSurface.action("插入示例公式", filled: true) { [weak self] in self?.insertFormula() })
        } else if step == 5 {
            tools.addArrangedSubview(SFGuideSurface.action("打开计算器", filled: true) { [weak self] in
                guard let self else { return }
                let vc = UIViewController()
                vc.title = "科学计算器"
                vc.navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak vc] _ in
                    vc?.dismiss(animated: true)
                })
                vc.view = ScientificCalculatorView(frame: .zero)
                vc.view.backgroundColor = .systemBackground
                let nav = UINavigationController(rootViewController: vc)
                nav.modalPresentationStyle = .formSheet
                self.present(nav, animated: true) { [weak self] in self?.advance() }
            })
        }
        UIAccessibility.post(notification: .announcement, argument: detail.text)
    }
    private func insertFormula() {
        let center = canvas.physics.screenToWorld(canvas.physics.visibleCenterScreen)
        let size = CGSize(width: 186 / canvas.physics.scale, height: 64 / canvas.physics.scale)
        let rect = CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height)
        let item = SFFormulaItem(worldRect: rect, latex: "x^2+2x+1")
        canvas.compositor.formulas = [item]
        overlay.editingCards = true
        overlay.display([.formula(item)])
        position()
        if let card = overlay.cardAnchor(at: 0) {
            overlay.handleCanvasTapIfNeeded(at: card.center)
        }
        overlay.onLiveChange = { [weak self] _, card in
            if case .formula(let formula) = card { self?.canvas.compositor.formulas = [formula] }
        }
        overlay.onChange = { [weak self] _, card in
            guard let self, self.step == 4, card.rect.size != size else { return }
            self.store.record(.cardResizeAndRotate, .mastered)
            self.advance()
        }
        canvas.wakeDisplayLink()
    }
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || presentingViewController == nil { closePractice() }
    }
    private func closePractice() {
        guard !closed else { return }
        closed = true
        overlay.cancelLassoTransform()
        canvas.tearDown()
        sf_engine_destroy(canvas.engine)
    }
    deinit { MainActor.assumeIsolated { closePractice() } }
}
