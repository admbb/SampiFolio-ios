import UIKit
import SFUIKitDesign

@MainActor
final class SFOnboardingCoordinator {
    typealias Step = SFSpotlightTourOverlayView.Step
    private weak var workspace: WorkspaceViewController?
    private let store = SFOnboardingStore.shared
    private weak var tour: SFSpotlightTourOverlayView?
    private weak var welcome: SFGuideSurface?
    private weak var tip: SFContextualTooltipView?
    private static weak var active: SFOnboardingCoordinator?
    private var pending: DispatchWorkItem?
    private var priority = Int.max
    private var lastStroke: CFTimeInterval = 0
    private var strokes = 0
    private var buttonUndos = 0
    private var switches = 0
    private var automatic = false
    var aligned = false
    private var interrupted = false
    private var requested: SFMiniTourID?
    private var occupied: Bool { tour?.window != nil || welcome?.window != nil || tip?.window != nil }
    private var available: Bool {
        guard let workspace, workspace.viewIfLoaded?.window?.isKeyWindow == true,
              !workspace.guideBusy, !store.testing else { return false }
        return !(store[.quiet] && workspace.guideClassroom)
    }
    init(workspace: WorkspaceViewController) { self.workspace = workspace }

    func presentInitialTourIfNeeded() {
        guard store.shouldShowInitialTour(), available, let workspace, workspace.presentedViewController == nil,
              Self.active?.occupied != true, workspace.guideReady else { return }
        Self.active = self
        let view = SFGuideSurface(frame: workspace.view.bounds)
        view.backgroundColor = UIColor.black.withAlphaComponent(0.35)
        view.accessibilityViewIsModal = true
        let title = SFGuideSurface.label("欢迎使用 SampiFolio", size: 21, bold: true)
        view.stack.addArrangedSubview(title)
        view.stack.addArrangedSubview(SFGuideSurface.label("从自由书写到数学互动教学", size: 15))
        view.stack.addArrangedSubview(SFGuideSurface.action("快速认识 · 约 30 秒", filled: true) { [weak self] in
            self?.leaveWelcome()
            self?.replayTourFromSettings()
        })
        view.stack.addArrangedSubview(SFGuideSurface.action("动手体验 · 约 2 分钟") { [weak self] in
            self?.leaveWelcome()
            self?.workspace?.startGuidePractice()
        })
        view.stack.addArrangedSubview(SFGuideSurface.action("直接开始使用") { [weak self] in self?.leaveWelcome() })
        workspace.view.addSubview(view)
        welcome = view
        UIAccessibility.post(notification: .screenChanged, argument: title)
    }
    private func leaveWelcome() {
        welcome?.removeFromSuperview()
        store.markTourCompleted()
        store.finishedGuide()
    }
    func replayTourFromSettings() {
        guard let workspace else { return }
        store.markTourCompleted()
        workspace.prepareQuickTour()
        let steps = workspace.guideSteps.filter { SFGuideLayout.visible($0.anchor(), in: workspace.view) != nil }
        show(steps.isEmpty ? workspace.guideSteps : steps, in: workspace.view, manual: true, id: nil)
    }
    private func show(_ steps: [Step], in host: UIView, manual: Bool, id: SFMiniTourID?) {
        guard !steps.isEmpty, host.window != nil, !host.isHidden else { return }
        dismissActiveTip()
        tour?.removeFromSuperview()
        let overlay = SFSpotlightTourOverlayView(frame: host.bounds)
        host.addSubview(overlay)
        tour = overlay
        Self.active = self
        automatic = !manual
        overlay.allowsInteraction = { _ in id == nil }
        overlay.finish = { [weak self, weak overlay] in
            guard let self, let overlay, self.tour === overlay else { return }
            if let id { self.store.markMiniTourCompleted(id) }
            self.store.finishedGuide()
            overlay.removeFromSuperview()
            self.workspace?.becomeFirstResponder()
        }
        overlay.start(steps, finishText: id == nil ? "开始书写" : "知道了")
    }
    func locate(_ id: SFContextualTipID, anchor: UIView) {
        guard let workspace else { return }
        let page = id.guide.page
        let step = Step(page: page, anchor: { [weak anchor] in anchor }, shape: .pill, allowsCutoutPassThrough: true)
        show([step], in: workspace.view, manual: true, id: nil)
    }
    func request(_ id: SFMiniTourID) {
        requested = id
        // File and notebook selection can take longer than a panel transition.
        let wait: TimeInterval = [SFMiniTourID.videoWindow, .refPdfWindow, .splitCompareView].contains(id) ? 120 : 2
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            if self?.requested == id { self?.requested = nil }
        }
    }
    func cancelRequest() { requested = nil }
    func expanded(_ kind: SFFloatingWindowKind, _ window: SFFloatingToolWindow) {
        DispatchQueue.main.async { [weak self, weak window] in
            guard let self, let window, window.window != nil, !window.isHidden else { return }
            window.layoutIfNeeded()
            let id = SFMiniTourID.window(kind)
            if self.requested != id && self.requested != .floatingShell { self.requested = nil }
            let shell = self.requested == .floatingShell ||
                (self.requested == nil && self.store.shouldShowMiniTour(.floatingShell))
            let targets = shell ? [window.windowControlsAnchor, window.windowResizeAnchor] :
                self.workspace?.guideTargets(window) ?? []
            self.panel(shell ? .floatingShell : id, host: window, targets: targets)
            if !shell && self.tour == nil, let hint = SFContextualTipID.allCases.first(where: {
                $0.guide.destination == .mini(id) && ![.pythonRunnerTip, .aiTutorStreamActions, .geoGebraReopenEdit].contains($0)
            }) {
                self.offer(hint, near: window.windowHeaderAnchor, host: window)
            }
        }
    }
    func panel(_ id: SFMiniTourID, host: UIView, targets: [UIView]) {
        let manual = requested == id
        if manual { requested = nil }
        guard host.window != nil, !host.isHidden, manual || (available && id.automatic &&
            store.shouldShowMiniTour(id) && Self.active?.occupied != true && (workspace?.presentedViewController == nil || id == .mathToolboxHub)) else { return }
        let steps = id.guide.pages.enumerated().map { index, page -> Step in
            let anchor = targets.indices.contains(index) ? targets[index] : nil
            return Step(page: page, anchor: { [weak anchor] in anchor }, allowsCutoutPassThrough: id == .floatingShell)
        }
        show(steps, in: host, manual: manual, id: id)
    }
    func remove(from host: UIView) {
        if tour?.superview === host { tour?.removeFromSuperview() }
        if tip?.superview === host { dismissActiveTip() }
    }
    func relayoutIfVisible() {
        guard tour != nil || tip != nil || welcome != nil else { return }
        if store[.quiet] && workspace?.guideClassroom == true {
            if automatic { tour?.removeFromSuperview() }
            welcome?.removeFromSuperview()
            dismissActiveTip()
        }
        tour?.setNeedsLayout()
        tip?.setNeedsLayout()
    }
    func strokeBegan() {
        lastStroke = CACurrentMediaTime()
        // No preference writes, layer removal or animations inside touchesBegan.
        interrupted = true
    }
    func flushStrokeEvents() {
        guard interrupted || aligned else { return }
        if interrupted {
            interrupted = false
            if tip != nil || pending != nil { dismissActiveTip() }
            if automatic { tour?.removeFromSuperview() }
        }
        if aligned {
            aligned = false
            offer(.equalsAlignGuide, near: workspace?.guideAlignmentAnchor)
        }
    }
    func committed() { strokes = min(strokes + 1, 4) }
    func undoButton(_ button: UIView?) {
        buttonUndos += 1
        if strokes >= 3 && buttonUndos >= 2 { offer(.twoFingerUndoGesture, near: button) }
    }
    func toolChanged(_ dock: UIView) {
        switches += 1
        if switches >= 5 { offer(.dockDragEdge, near: dock) }
    }
    func mastered(_ id: SFContextualTipID) {
        guard !store.testing else { return }
        store.record(id, .mastered)
    }
    func dismissActiveTip() {
        pending?.cancel()
        pending = nil
        priority = Int.max
        guard let tip else { return }
        tip.dismiss?(CACurrentMediaTime() - tip.started >= 3 ? .read : .interrupted)
    }
    func offer(_ id: SFContextualTipID, near anchor: UIView?, host: UIView? = nil,
               delay: Double = 0.85, valid: @escaping () -> Bool = { true }) {
        guard store.shouldShowTip(id), priority >= id.priority, Self.active?.occupied != true else { return }
        pending?.cancel()
        priority = id.priority
        let work = DispatchWorkItem { [weak self, weak anchor, weak host] in
            guard let self else { return }
            self.pending = nil
            self.priority = Int.max
            guard let workspace = self.workspace, let anchor, let window = anchor.window, !anchor.isHidden,
                  self.available, valid(), self.store.shouldShowTip(id), Self.active?.occupied != true,
                  CACurrentMediaTime() - self.lastStroke > 0.75 else { return }
            let root = host ?? workspace.view!
            guard root.window === window, root.bounds.width >= 200, root.bounds.height >= 100 else { return }
            if let modal = workspace.presentedViewController,
               (!root.isDescendant(of: modal.view) || modal.presentedViewController != nil) { return }
            let bubble = SFContextualTooltipView(frame: root.bounds)
            bubble.anchor = { [weak anchor] in anchor }
            if id == .equalsAlignGuide {
                guard workspace.alignmentRect(in: root) != nil else { return }
                bubble.anchorRect = { [weak workspace] in workspace?.alignmentRect(in: $0) }
            }
            bubble.dismiss = { [weak self, weak bubble] reason in
                guard let self, let bubble, self.tip === bubble else { return }
                self.tip = nil
                self.store.markTipShown(id, as: reason)
                bubble.isUserInteractionEnabled = false
                UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.15,
                               animations: { bubble.alpha = 0 }, completion: { _ in bubble.removeFromSuperview() })
            }
            self.tip = bubble
            Self.active = self
            root.addSubview(bubble)
            bubble.configure(id.guide.page.detail)
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
}
