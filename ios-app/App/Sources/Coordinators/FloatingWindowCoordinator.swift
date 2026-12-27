import UIKit
import SFUIKitDesign

/// Captures source ownership for async OCR / AI / export callbacks so late results
/// after switching notebooks, pages, or closing a window never overwrite the wrong target.
struct SFAsyncTaskContext: Equatable {
    let workspaceId: String
    let notebookId: String
    let pageId: String
    let requestId: UUID
    let revision: UUID

    func matches(workspaceId: String, notebookId: String, pageId: String, revision: UUID? = nil) -> Bool {
        guard self.workspaceId == workspaceId,
              self.notebookId == notebookId,
              self.pageId == pageId else { return false }
        if let revision { return self.revision == revision }
        return true
    }
}

/// Per-workspace `@MainActor` coordinator managing three-state floating tool windows
/// (`expanded`, `bubble`, `tab` / PiP 收纳标签), z-order, independent collapse memory,
/// obstacle avoidance, and versioned layout persistence.
@MainActor
final class FloatingWindowCoordinator {
    struct Entry {
        let id: SFFloatingWindowID
        var title: String
        let symbol: String
        let controller: UIViewController?
        let windowView: SFFloatingToolWindow
        var bubbleView: SFFloatingBubbleView?
        var tabView: SFFloatingEdgeTabView?
        var record: SFFloatingWindowRecord
        var isExternallyDocked: Bool = false
        var tabBadgeText: String? = nil
        var onCustomExpand: ((SFFloatingWindowID) -> Bool)? = nil
        var onCustomMinimize: ((SFFloatingWindowID) -> Bool)? = nil
        var onBeforeClose: ((@escaping @MainActor (Bool) -> Void) -> Void)?
        var onVisibilityChanged: ((Bool) -> Void)?
        var onCloseCleanup: ((UIViewController) -> Void)?
    }

    let workspaceId: String
    private weak var host: UIViewController?
    private weak var containerView: UIView?
    private(set) var entries: [SFFloatingWindowID: Entry] = [:]
    private var order: [SFFloatingWindowID] = []
    private var pendingClose: [SFFloatingWindowID: UUID] = [:]
    private var opening = Set<SFFloatingWindowID>()
    private var overflowGroups: [SFDockSide: SFFloatingTabGroupView] = [:]
    private var overflowMembers: [SFDockSide: [SFFloatingWindowID]] = [:]
    private var draggingTabID: SFFloatingWindowID?
    private var draggingTabCenterY: CGFloat?
    private var keyboardOffsets: [SFFloatingWindowID: (originalY: CGFloat, shiftedY: CGFloat)] = [:]
    nonisolated(unsafe) private var keyboardObservers: [NSObjectProtocol] = []
    private let layoutPrefix = "sf.floating.v2."

    var onWindowExpanded: ((SFFloatingWindowKind, SFFloatingToolWindow) -> Void)?
    var onWindowCollapsedOrClosed: ((SFFloatingWindowKind, SFFloatingToolWindow) -> Void)?
    var onWindowGeometryChanged: ((UIView) -> Void)?
    var usableBoundsProvider: (() -> CGRect)?
    var onRegistryChanged: (() -> Void)?

    init(workspaceId: String, host: UIViewController, containerView: UIView) {
        self.workspaceId = workspaceId
        self.host = host
        self.containerView = containerView
        installKeyboardObservers()
    }

    deinit {
        for obs in keyboardObservers {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    private func installKeyboardObservers() {
        let change = NotificationCenter.default.addObserver(
            forName: UIResponder.keyboardWillChangeFrameNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            Task { @MainActor [weak self] in
                self?.handleKeyboardFrameChange(note, hiding: false)
            }
        }
        let hide = NotificationCenter.default.addObserver(
            forName: UIResponder.keyboardWillHideNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            Task { @MainActor [weak self] in
                self?.handleKeyboardFrameChange(note, hiding: true)
            }
        }
        keyboardObservers = [change, hide]
    }

    private func handleKeyboardFrameChange(_ note: Notification, hiding: Bool) {
        guard let containerView, let userInfo = note.userInfo else { return }
        let duration = (userInfo[UIResponder.keyboardAnimationDurationUserInfoKey] as? TimeInterval) ?? 0.25
        let curveRaw = (userInfo[UIResponder.keyboardAnimationCurveUserInfoKey] as? UInt) ?? 7
        let options = UIView.AnimationOptions(rawValue: curveRaw << 16).union(.beginFromCurrentState)
        if hiding {
            restoreKeyboardAvoidedWindows(duration: duration, options: options)
            return
        }
        guard let endRectScreen = (userInfo[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue,
              let window = containerView.window else { return }
        let kbRect = containerView.convert(endRectScreen, from: window.screen.coordinateSpace)
        let overlap = kbRect.intersection(containerView.bounds)
        guard !overlap.isNull && overlap.height > 20 else {
            restoreKeyboardAvoidedWindows(duration: duration, options: options)
            return
        }
        let safeTop = containerView.safeAreaInsets.top + 8
        let safe = usableBounds()
        for (id, entry) in entries where !entry.isExternallyDocked && entry.record.mode == .expanded {
            let current = entry.windowView.frame
            let saved = keyboardOffsets[id]
            var baseline = current
            if let saved, abs(current.minY - saved.shiftedY) <= 2 { baseline.origin.y = saved.originalY }
            baseline = SFFloatingStateMachine.clampExpanded(baseline, within: safe, minSize: entry.windowView.minSize)
            let needsShift = Self.containsFirstResponder(in: entry.windowView) && baseline.intersects(kbRect)
            let newY = needsShift ? max(safeTop, overlap.minY - 12 - baseline.height) : baseline.minY
            if needsShift {
                keyboardOffsets[id] = (originalY: baseline.minY, shiftedY: newY)
            } else {
                keyboardOffsets[id] = nil
            }
            var target = baseline
            target.origin.y = newY
            guard target != current else { continue }
            UIView.animate(withDuration: duration, delay: 0, options: options) {
                entry.windowView.frame = target
            }
        }
    }

    private func restoreKeyboardAvoidedWindows(duration: TimeInterval, options: UIView.AnimationOptions) {
        let pending = keyboardOffsets
        keyboardOffsets.removeAll()
        for (id, saved) in pending {
            guard let entry = entries[id], entry.record.mode == .expanded else { continue }
            // Keep the user's new position if they dragged the window while shifted.
            guard abs(entry.windowView.frame.origin.y - saved.shiftedY) <= 2 else { continue }
            var target = entry.windowView.frame
            target.origin.y = saved.originalY
            let restored = SFFloatingStateMachine.clampExpanded(target, within: usableBounds(), minSize: entry.windowView.minSize)
            UIView.animate(withDuration: duration, delay: 0, options: options) {
                entry.windowView.frame = restored
            }
        }
    }

    private static func containsFirstResponder(in view: UIView) -> Bool {
        if view.isFirstResponder { return true }
        return view.subviews.contains(where: containsFirstResponder(in:))
    }

    var activeCount: Int { entries.count }

    func isOpen(_ id: SFFloatingWindowID) -> Bool {
        entries[id] != nil
    }

    func expandedKinds() -> Set<SFFloatingWindowKind> {
        var out = Set<SFFloatingWindowKind>()
        for (_, e) in entries where !e.isExternallyDocked && e.record.mode == .expanded {
            out.insert(e.id.kind)
        }
        return out
    }

    func collapsedKinds() -> Set<SFFloatingWindowKind> {
        var out = Set<SFFloatingWindowKind>()
        for (_, e) in entries where !e.isExternallyDocked && e.record.mode != .expanded {
            out.insert(e.id.kind)
        }
        return out
    }

    func activeOCRMode() -> String? {
        guard let e = entries.values.first(where: { $0.id.kind == .ocrResult }) else { return nil }
        if let vcTitle = e.controller?.title {
            if vcTitle.contains("公式") { return "formula" }
            if vcTitle.contains("文字") { return "text" }
        }
        if e.title.contains("公式") { return "formula" }
        if e.title.contains("文字") { return "text" }
        return nil
    }

    func saveAllRecords() {
        for (id, entry) in entries {
            saveRecord(entry.record, for: id)
        }
    }

    @discardableResult
    func openOrRecall(
        kind: SFFloatingWindowKind,
        instanceKey: String = "default",
        title: String? = nil,
        symbol: String? = nil,
        defaultFrame: CGRect? = nil,
        minSize: CGSize = CGSize(width: SFFloatingThresholds.minWindowWidth, height: SFFloatingThresholds.minWindowHeight),
        resourceKey: String? = nil,
        onBeforeClose: ((@escaping @MainActor (Bool) -> Void) -> Void)? = nil,
        onVisibilityChanged: ((Bool) -> Void)? = nil,
        onCloseCleanup: ((UIViewController) -> Void)? = nil,
        onShellCreated: ((SFFloatingToolWindow, UIViewController) -> Void)? = nil,
        makeController: () -> UIViewController
    ) -> SFFloatingWindowID {
        let id = SFFloatingWindowID(workspaceId: workspaceId, kind: kind, instanceKey: instanceKey)
        if entries[id] != nil {
            expand(id)
            return id
        }
        guard let host, let containerView, opening.insert(id).inserted else { return id }
        defer { opening.remove(id) }

        let safe = usableBounds()
        let fallback = defaultFrame ?? defaultRect(for: kind, within: safe, offsetIndex: entries.count)
        var rec = loadRecord(for: id, defaultFrame: fallback, resourceKey: resourceKey)
        rec.mode = .expanded
        let desired = rec.isMaximized ? safe.insetBy(dx: 8, dy: 8) : rec.lastExpandedFrame
        rec.lastExpandedFrame = SFFloatingStateMachine.clampExpanded(desired, within: safe, minSize: minSize)
        rec.orderIndex = order.count

        let winTitle = title ?? kind.defaultTitle
        let winSymbol = symbol ?? kind.defaultSymbol
        let windowView = SFFloatingToolWindow(id: id, title: winTitle, symbol: winSymbol, record: rec)
        windowView.minSize = minSize
        windowView.usableBoundsProvider = { [weak self] in self?.usableBounds() ?? .zero }
        windowView.tabBandProvider = { [weak self] in self?.tabBand() ?? .zero }
        windowView.onActivate = { [weak self, weak windowView] wid in
            guard let self, let windowView, self.entries[wid]?.windowView === windowView else { return }
            self.bringToFront(wid)
        }
        windowView.onRecordChanged = { [weak self, weak windowView] wid, updated, persist in
            guard let self, var entry = self.entries[wid], entry.windowView === windowView,
                  entry.record.mode == .expanded, !entry.isExternallyDocked else { return }
            entry.record = updated
            self.keyboardOffsets[wid] = nil
            self.entries[wid] = entry
            self.onWindowGeometryChanged?(entry.windowView)
            if persist { self.saveRecord(updated, for: wid) }
            self.layoutTabs()
        }
        windowView.onRequestClose = { [weak self, weak windowView] wid in
            guard let self, let windowView, self.entries[wid]?.windowView === windowView else { return }
            self.requestClose(wid)
        }
        windowView.onTransition = { [weak self, weak windowView] wid, outcome in
            guard let self, let entry = self.entries[wid], entry.windowView === windowView,
                  entry.record.mode == .expanded, !entry.isExternallyDocked else { return }
            self.applyTransition(wid, outcome: outcome)
        }

        let vc = makeController()
        host.addChild(vc)
        vc.loadViewIfNeeded()
        vc.view.backgroundColor = .clear
        vc.view.translatesAutoresizingMaskIntoConstraints = false
        windowView.contentContainer.addSubview(vc.view)
        NSLayoutConstraint.activate([
            vc.view.topAnchor.constraint(equalTo: windowView.contentContainer.topAnchor),
            vc.view.bottomAnchor.constraint(equalTo: windowView.contentContainer.bottomAnchor),
            vc.view.leadingAnchor.constraint(equalTo: windowView.contentContainer.leadingAnchor),
            vc.view.trailingAnchor.constraint(equalTo: windowView.contentContainer.trailingAnchor)
        ])
        vc.didMove(toParent: host)
        onShellCreated?(windowView, vc)
        containerView.addSubview(windowView)

        let entry = Entry(
            id: id,
            title: winTitle,
            symbol: winSymbol,
            controller: vc,
            windowView: windowView,
            bubbleView: nil,
            tabView: nil,
            record: rec,
            onBeforeClose: onBeforeClose,
            onVisibilityChanged: onVisibilityChanged,
            onCloseCleanup: onCloseCleanup
        )
        entries[id] = entry
        order.append(id)
        saveRecord(rec, for: id)
        onVisibilityChanged?(true)
        onWindowExpanded?(kind, windowView)
        onRegistryChanged?()
        return id
    }

    func expand(_ id: SFFloatingWindowID, bypassCustomHandler: Bool = false) {
        guard let entry = entries[id] else { return }
        if entry.isExternallyDocked {
            setExternallyDocked(false, for: id)
            return
        }
        if entry.record.mode == .expanded {
            bringToFront(id)
            return
        }
        let outcome = SFFloatingStateMachine.apply(.expand, to: entry.record)
        applyTransition(id, outcome: outcome, bypassCustomExpand: bypassCustomHandler)
    }

    func minimizeIfExpanded(_ window: SFFloatingToolWindow) -> Bool {
        guard let entry = entries[window.windowID], entry.windowView === window,
              !entry.isExternallyDocked, entry.record.mode == .expanded else { return false }
        minimize(window.windowID)
        return true
    }

    /// Unified minimize returning the window to its last collapsed form & position
    /// (defaults to free bubble near the window on very first minimize).
    func minimize(_ id: SFFloatingWindowID) {
        guard let entry = entries[id], entry.record.mode == .expanded, !entry.isExternallyDocked else { return }
        if entry.onCustomMinimize?(id) == true {
            return
        }
        let outcome = SFFloatingStateMachine.apply(.minimize(available: usableBounds()), to: entry.record)
        applyTransition(id, outcome: outcome)
    }

    /// Minimizes all currently expanded (non-externally-docked) windows matching `kind`,
    /// preserving their controller/state in the last collapsed form (edge tab or floating bubble).
    /// - Returns: `true` if at least one expanded window of `kind` was minimized.
    @discardableResult
    func minimizeExpanded(kind: SFFloatingWindowKind) -> Bool {
        let targets = order.filter { id in
            guard let entry = entries[id] else { return false }
            return id.kind == kind && !entry.isExternallyDocked && entry.record.mode == .expanded
        }
        guard !targets.isEmpty else { return false }
        for id in targets {
            minimize(id)
        }
        return true
    }

    /// Recalls (expands and brings to front) all currently collapsed (`.bubble` / `.tab`) windows matching `kind`
    /// without recreating controllers or re-running async canvas capture.
    /// - Returns: `true` if at least one collapsed window of `kind` was recalled.
    @discardableResult
    func recallCollapsed(kind: SFFloatingWindowKind) -> Bool {
        let targets = order.filter { id in
            guard let entry = entries[id] else { return false }
            return id.kind == kind && !entry.isExternallyDocked && entry.record.mode != .expanded
        }
        guard !targets.isEmpty else { return false }
        for id in targets {
            expand(id)
        }
        return true
    }

    func updateWindowTitle(_ newTitle: String, for id: SFFloatingWindowID) {
        guard var entry = entries[id], entry.title != newTitle else { return }
        entry.title = newTitle
        entry.windowView.titleText = newTitle
        entry.bubbleView?.accessibilityLabel = "\(newTitle)，已折叠悬浮球"
        entry.tabView?.accessibilityLabel = "\(newTitle)，PiP 收纳标签"
        entries[id] = entry
        if overflowMembers[entry.record.dockSide]?.contains(id) == true {
            overflowMembers[entry.record.dockSide] = nil
            layoutTabs()
        }
        onRegistryChanged?()
    }

    /// Collapses a window directly to a unified edge PiP tab (leaving external splitDock if needed).
    func collapseToTab(_ id: SFFloatingWindowID, side: SFDockSide? = nil) {
        guard var entry = entries[id] else { return }
        entry.isExternallyDocked = false
        entries[id] = entry
        let outcome = SFFloatingStateMachine.apply(.minimizeToTab(side: side), to: entry.record)
        applyTransition(id, outcome: outcome)
    }

    /// Temporarily lends/reclaims a window's content view to an external container (e.g. Split-Dock)
    /// without destroying the coordinator entry or persisted geometry record.
    func setExternallyDocked(_ docked: Bool, for id: SFFloatingWindowID) {
        guard var entry = entries[id], entry.isExternallyDocked != docked else { return }
        entry.isExternallyDocked = docked
        if docked {
            entry.record.mode = .expanded
            onWindowCollapsedOrClosed?(id.kind, entry.windowView)
            entry.windowView.isHidden = true
            entry.bubbleView?.removeFromSuperview()
            entry.bubbleView = nil
            entry.tabView?.removeFromSuperview()
            entry.tabView = nil
            keyboardOffsets[id] = nil
        }
        entries[id] = entry
        if !docked {
            syncViews(for: id)
            relayoutAll()
        } else {
            layoutTabs()
        }
        onRegistryChanged?()
    }

    func updateTabBadge(_ badgeText: String?, for id: SFFloatingWindowID) {
        guard var entry = entries[id] else { return }
        entry.tabBadgeText = badgeText
        entry.tabView?.badgeText = badgeText
        entries[id] = entry
    }

    func setCustomLifecycleHandlers(
        for id: SFFloatingWindowID,
        onCustomExpand: ((SFFloatingWindowID) -> Bool)?,
        onCustomMinimize: ((SFFloatingWindowID) -> Bool)?
    ) {
        guard var entry = entries[id] else { return }
        entry.onCustomExpand = onCustomExpand
        entry.onCustomMinimize = onCustomMinimize
        entries[id] = entry
    }

    func requestClose(_ id: SFFloatingWindowID) {
        guard let entry = entries[id], pendingClose[id] == nil else { return }
        if let before = entry.onBeforeClose {
            let request = UUID()
            pendingClose[id] = request
            before { [weak self] allow in
                guard let self, self.pendingClose[id] == request else { return }
                self.pendingClose[id] = nil
                if allow { self.forceClose(id) }
            }
        } else {
            forceClose(id)
        }
    }

    func forceClose(_ id: SFFloatingWindowID) {
        guard let entry = entries.removeValue(forKey: id) else { return }
        pendingClose[id] = nil
        onWindowCollapsedOrClosed?(id.kind, entry.windowView)
        entry.windowView.endEditing(true)
        if draggingTabID == id {
            draggingTabID = nil
            draggingTabCenterY = nil
        }
        keyboardOffsets.removeValue(forKey: id)
        order.removeAll { $0 == id }
        entry.bubbleView?.removeFromSuperview()
        entry.tabView?.removeFromSuperview()
        if let vc = entry.controller {
            vc.willMove(toParent: nil)
            vc.view.removeFromSuperview()
            vc.removeFromParent()
            entry.onCloseCleanup?(vc)
        }
        entry.windowView.removeFromSuperview()
        entry.onVisibilityChanged?(false)
        layoutTabs()
        onRegistryChanged?()
    }

    func bringToFront(_ id: SFFloatingWindowID) {
        guard let entry = entries[id], !entry.isExternallyDocked, let containerView else { return }
        if order.last != id {
            order.removeAll { $0 == id }
            order.append(id)
        }
        switch entry.record.mode {
        case .expanded: containerView.bringSubviewToFront(entry.windowView)
        case .bubble: if let b = entry.bubbleView { containerView.bringSubviewToFront(b) }
        case .tab: if let t = entry.tabView { containerView.bringSubviewToFront(t) }
        }
    }

    // MARK: - Batch Window Management

    func expandAll() { order.forEach { expand($0) } }
    func minimizeAll() { order.forEach { minimize($0) } }

    func resetLayouts() {
        let safe = usableBounds()
        for (idx, id) in order.enumerated() {
            guard let original = entries[id], !original.isExternallyDocked else { continue }
            if original.record.mode != .expanded { expand(id) }
            guard var entry = entries[id], entry.windowView === original.windowView,
                  entry.record.mode == .expanded else { continue }
            keyboardOffsets[id] = nil
            var rec = SFFloatingWindowRecord(
                mode: .expanded,
                dockSide: .right,
                isMaximized: false,
                lastCollapsedMode: nil,
                lastExpandedFrame: defaultRect(for: id.kind, within: safe, offsetIndex: idx),
                orderIndex: idx,
                resourceKey: entry.record.resourceKey
            )
            rec.lastExpandedFrame = SFFloatingStateMachine.clampExpanded(rec.lastExpandedFrame, within: safe, minSize: entry.windowView.minSize)
            entry.record = rec
            entries[id] = entry
            syncViews(for: id)
            saveRecord(rec, for: id)
        }
        layoutTabs()
        onRegistryChanged?()
    }

    func closeAll() {
        for id in order {
            requestClose(id)
        }
    }

    func makeManagerMenu() -> UIMenu {
        var children: [UIMenuElement] = []
        if !order.isEmpty {
            let recall = order.compactMap { id -> UIAction? in
                guard let e = entries[id] else { return nil }
                let stateTag: String
                if e.isExternallyDocked {
                    stateTag = "分屏停靠"
                } else {
                    stateTag = e.record.mode == .expanded ? "展开" : (e.record.mode == .bubble ? "悬浮球" : "PiP 收纳标签")
                }
                return UIAction(title: "\(e.title)（\(stateTag)）", image: UIImage(systemName: e.symbol)) { [weak self] _ in
                    self?.expand(id)
                }
            }
            children.append(UIMenu(title: "已打开窗口（\(order.count)）", options: .displayInline, children: recall))
        }
        children.append(UIMenu(options: .displayInline, children: [
            UIAction(title: "全部展开", image: UIImage(systemName: "arrow.up.left.and.arrow.down.right")) { [weak self] _ in self?.expandAll() },
            UIAction(title: "全部最小化", image: UIImage(systemName: "minus")) { [weak self] _ in self?.minimizeAll() }
        ]))
        children.append(UIMenu(options: .displayInline, children: [
            UIAction(title: "重置布局（保留内容）", image: UIImage(systemName: "arrow.counterclockwise")) { [weak self] _ in self?.resetLayouts() },
            UIAction(title: "全部关闭", image: UIImage(systemName: "xmark"), attributes: .destructive) { [weak self] _ in self?.closeAll() }
        ]))
        return UIMenu(title: "浮窗管理", children: children)
    }

    func relayoutAll() {
        let safe = usableBounds()
        for id in order {
            guard let entry = entries[id], !entry.isExternallyDocked else { continue }
            switch entry.record.mode {
            case .expanded:
                if let offset = keyboardOffsets[id] {
                    var frame = entry.windowView.frame
                    frame.origin.y = offset.originalY
                    let baseline = SFFloatingStateMachine.clampExpanded(frame, within: safe, minSize: entry.windowView.minSize)
                    if baseline == frame { continue }
                    keyboardOffsets[id] = nil
                    entry.windowView.frame = baseline
                }
                entry.windowView.fitInside(safe)
                entries[id]?.record.lastExpandedFrame = entry.windowView.record.lastExpandedFrame
            case .bubble:
                if let b = entry.bubbleView {
                    b.center = SFFloatingStateMachine.denormalizePoint(entry.record.normalizedBubbleCenter, within: safe)
                }
            case .tab:
                break
            }
        }
        layoutTabs()
    }

    // MARK: - Internal Transitions & Layout

    private func applyTransition(
        _ id: SFFloatingWindowID,
        outcome: SFFloatingStateMachine.Outcome,
        bypassCustomExpand: Bool = false
    ) {
        guard var entry = entries[id] else { return }
        if !bypassCustomExpand && entry.record.mode != .expanded && outcome.changedMode
            && outcome.record.mode == .expanded
            && entry.onCustomExpand?(id) == true {
            return
        }
        guard entries[id]?.windowView === entry.windowView else { return }
        let wasExpanded = entry.record.mode == .expanded
        if draggingTabID == id && outcome.record.mode != .tab {
            draggingTabID = nil
            draggingTabCenterY = nil
        }
        entry.record = outcome.record
        if entry.record.mode == .expanded {
            let safe = usableBounds()
            let desired = entry.record.isMaximized ? safe.insetBy(dx: 8, dy: 8) : entry.record.lastExpandedFrame
            entry.record.lastExpandedFrame = SFFloatingStateMachine.clampExpanded(
                desired, within: safe, minSize: entry.windowView.minSize
            )
        } else {
            keyboardOffsets[id] = nil
            entry.windowView.endEditing(true)
        }
        entries[id] = entry
        saveRecord(entry.record, for: id)
        syncViews(for: id)
        let isExpanded = outcome.record.mode == .expanded
        if isExpanded { bringToFront(id) }
        if wasExpanded != isExpanded { entry.onVisibilityChanged?(isExpanded) }
        layoutTabs()
        onRegistryChanged?()
    }

    private func syncViews(for id: SFFloatingWindowID) {
        guard var entry = entries[id], let containerView else { return }
        if entry.isExternallyDocked {
            onWindowCollapsedOrClosed?(id.kind, entry.windowView)
            entry.windowView.isHidden = true
            entry.bubbleView?.removeFromSuperview()
            entry.bubbleView = nil
            entry.tabView?.removeFromSuperview()
            entry.tabView = nil
            entries[id] = entry
            return
        }
        let safe = usableBounds()
        switch entry.record.mode {
        case .expanded:
            entry.bubbleView?.removeFromSuperview()
            entry.bubbleView = nil
            entry.tabView?.removeFromSuperview()
            entry.tabView = nil
            entry.windowView.isHidden = false
            entry.windowView.updateRecord(entry.record, animated: true)
            onWindowExpanded?(id.kind, entry.windowView)
            containerView.bringSubviewToFront(entry.windowView)

        case .bubble:
            onWindowCollapsedOrClosed?(id.kind, entry.windowView)
            entry.windowView.isHidden = true
            entry.tabView?.removeFromSuperview()
            entry.tabView = nil
            let bubble = entry.bubbleView ?? makeBubble(for: entry)
            bubble.center = SFFloatingStateMachine.denormalizePoint(entry.record.normalizedBubbleCenter, within: safe)
            if bubble.superview == nil { containerView.addSubview(bubble) }
            containerView.bringSubviewToFront(bubble)
            entry.bubbleView = bubble

        case .tab:
            onWindowCollapsedOrClosed?(id.kind, entry.windowView)
            entry.windowView.isHidden = true
            entry.bubbleView?.removeFromSuperview()
            entry.bubbleView = nil
            if let existing = entry.tabView, existing.side != entry.record.dockSide {
                existing.removeFromSuperview()
                entry.tabView = nil
            }
            let tab = entry.tabView ?? makeTab(for: entry)
            if tab.superview == nil { containerView.addSubview(tab) }
            containerView.bringSubviewToFront(tab)
            entry.tabView = tab
        }
        entries[id] = entry
    }

    private func makeBubble(for entry: Entry) -> SFFloatingBubbleView {
        let bubble = SFFloatingBubbleView(id: entry.id, title: entry.title, symbol: entry.symbol)
        bubble.usableBoundsProvider = { [weak self] in self?.usableBounds() ?? .zero }
        bubble.onTapExpand = { [weak self, weak bubble] wid in
            guard let self, let bubble, self.entries[wid]?.bubbleView === bubble else { return }
            self.expand(wid)
        }
        bubble.onRelease = { [weak self, weak bubble] wid, center in
            guard let self, let bubble, let e = self.entries[wid], e.bubbleView === bubble else { return }
            let outcome = SFFloatingStateMachine.apply(
                .commitBubbleRelease(center: center, within: self.usableBounds(), tabBand: self.tabBand()),
                to: e.record
            )
            if outcome.snappedToEdge { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
            self.applyTransition(wid, outcome: outcome)
        }
        bubble.onMenuAction = { [weak self, weak bubble] wid, action in
            guard let self, let bubble, self.entries[wid]?.bubbleView === bubble else { return }
            self.handleMenuAction(wid, action: action)
        }
        return bubble
    }

    private func makeTab(for entry: Entry) -> SFFloatingEdgeTabView {
        let tab = SFFloatingEdgeTabView(id: entry.id, title: entry.title, symbol: entry.symbol, side: entry.record.dockSide)
        tab.badgeText = entry.tabBadgeText
        tab.usableBoundsProvider = { [weak self] in self?.usableBounds() ?? .zero }
        tab.tabBandProvider = { [weak self] in self?.tabBand() ?? .zero }
        tab.onTapExpand = { [weak self, weak tab] wid in
            guard let self, let tab, self.entries[wid]?.tabView === tab else { return }
            self.expand(wid)
        }
        tab.onVerticalDragChanged = { [weak self, weak tab] wid, centerY in
            guard let self, let tab, self.entries[wid]?.tabView === tab else { return }
            self.draggingTabID = wid
            self.draggingTabCenterY = centerY
            self.layoutTabs()
        }
        tab.onVerticalDragCancelled = { [weak self, weak tab] wid in
            guard let self, let tab, self.entries[wid]?.tabView === tab else { return }
            if self.draggingTabID == wid {
                self.draggingTabID = nil
                self.draggingTabCenterY = nil
            }
            self.layoutTabs()
        }
        tab.onPanEnded = { [weak self, weak tab] wid, axis, inwardDelta, inwardVel, verticalVel, y in
            guard let self, let tab, let e = self.entries[wid], e.tabView === tab else { return }
            if self.draggingTabID == wid {
                self.draggingTabID = nil
                self.draggingTabCenterY = nil
            }
            let band = self.tabBand()
            let outcome = SFFloatingStateMachine.apply(
                .tabPanEnded(
                    lockedAxis: axis,
                    inwardTranslation: inwardDelta,
                    inwardVelocity: inwardVel,
                    verticalVelocity: verticalVel,
                    verticalCenter: y,
                    within: self.usableBounds(),
                    tabBand: band
                ),
                to: e.record
            )
            self.applyTransition(wid, outcome: outcome)
            if axis == .verticalReorder {
                self.reorderTab(wid, side: e.record.dockSide, targetY: y, band: band)
                self.layoutTabs()
            }
        }
        tab.onAccessibilityNudge = { [weak self, weak tab] wid, deltaY in
            guard let self, let tab, var e = self.entries[wid], e.tabView === tab else { return }
            let band = self.tabBand()
            let currentY = SFFloatingStateMachine.tabCenterY(forEdgeRatio: e.record.tabEdgeRatio, within: band)
            let newY = currentY + deltaY
            e.record.tabEdgeRatio = SFFloatingStateMachine.tabEdgeRatio(forCenterY: newY, within: band)
            self.entries[wid] = e
            self.reorderTab(wid, side: e.record.dockSide, targetY: newY, band: band)
            self.layoutTabs()
        }
        tab.onMenuAction = { [weak self, weak tab] wid, action in
            guard let self, let tab, self.entries[wid]?.tabView === tab else { return }
            self.handleMenuAction(wid, action: action)
        }
        return tab
    }

    private func reorderTab(_ id: SFFloatingWindowID, side: SFDockSide, targetY: CGFloat, band: CGRect) {
        let sameSide = order.filter { entries[$0]?.record.mode == .tab && entries[$0]?.record.dockSide == side }
        let sorted = sameSide.sorted { a, b in
            let ya = a == id ? targetY : SFFloatingStateMachine.tabCenterY(forEdgeRatio: entries[a]?.record.tabEdgeRatio ?? 0.5, within: band)
            let yb = b == id ? targetY : SFFloatingStateMachine.tabCenterY(forEdgeRatio: entries[b]?.record.tabEdgeRatio ?? 0.5, within: band)
            if ya != yb { return ya < yb }
            return (entries[a]?.record.orderIndex ?? 0) < (entries[b]?.record.orderIndex ?? 0)
        }
        for (idx, wid) in sorted.enumerated() {
            guard var e = entries[wid] else { continue }
            e.record.orderIndex = idx
            entries[wid] = e
            saveRecord(e.record, for: wid)
        }
    }

    private func handleMenuAction(_ id: SFFloatingWindowID, action: SFFloatingMenuAction) {
        switch action {
        case .expand: expand(id)
        case .close: requestClose(id)
        }
    }

    private func layoutTabs() {
        guard let containerView else { return }
        let band = tabBand()

        for side in [SFDockSide.left, .right] {

            let ids = order
                .filter { entries[$0]?.isExternallyDocked == false && entries[$0]?.record.mode == .tab && entries[$0]?.record.dockSide == side }
                .sorted { (entries[$0]?.record.orderIndex ?? 0) < (entries[$1]?.record.orderIndex ?? 0) }
            guard !ids.isEmpty else {
                overflowGroups[side]?.isHidden = true
                if overflowMembers.removeValue(forKey: side) != nil { overflowGroups[side]?.menu = nil }
                continue
            }

            let inputs: [SFFloatingTabLayout.TabInput] = ids.map { wid in
                let rec = entries[wid]?.record
                let ratio: CGFloat
                if wid == draggingTabID, let dragY = draggingTabCenterY {
                    ratio = SFFloatingStateMachine.tabEdgeRatio(forCenterY: dragY, within: band)
                } else {
                    ratio = rec?.tabEdgeRatio ?? 0.5
                }
                return SFFloatingTabLayout.TabInput(desiredRatio: ratio, orderIndex: rec?.orderIndex ?? 0)
            }
            let preferredIndex = draggingTabID.flatMap { ids.firstIndex(of: $0) }
            let result = SFFloatingTabLayout.layout(
                tabs: inputs,
                side: side,
                within: band,
                preferredIndex: preferredIndex
            )

            for slot in result.slots {
                let wid = ids[slot.index]
                guard let tab = entries[wid]?.tabView else { continue }
                if tab.isHidden {
                    tab.isHidden = false
                    containerView.bringSubviewToFront(tab)
                }
                // Never overwrite the actively dragged tab's live finger position.
                if wid != draggingTabID && !tab.isInteracting && tab.frame != slot.frame {
                    tab.frame = slot.frame
                }
            }
            for idx in result.overflowIndices {
                entries[ids[idx]]?.tabView?.isHidden = true
            }
            guard let frame = result.overflowGroupFrame, !result.overflowIndices.isEmpty else {
                overflowGroups[side]?.isHidden = true
                if overflowMembers.removeValue(forKey: side) != nil { overflowGroups[side]?.menu = nil }
                continue
            }
            let members = result.overflowIndices.map { ids[$0] }
            if overflowMembers[side] != members {
                let actions = members.compactMap { id -> UIAction? in
                    guard let entry = entries[id] else { return nil }
                    return UIAction(title: entry.title, image: UIImage(systemName: entry.symbol)) { [weak self] _ in
                        self?.expand(id)
                    }
                }
                let menu = UIMenu(children: actions)
                if let group = overflowGroups[side] {
                    group.menu = menu
                    group.setTitle("+\(members.count)", for: .normal)
                    group.accessibilityLabel = "还有 \(members.count) 个折叠的 PiP 收纳标签"
                } else {
                    let group = SFFloatingTabGroupView(count: members.count, menu: menu)
                    containerView.addSubview(group)
                    overflowGroups[side] = group
                }
                overflowMembers[side] = members
            }
            if let group = overflowGroups[side] {
                if group.frame != frame { group.frame = frame }
                group.isHidden = false
            }
        }
    }

    private func usableBounds() -> CGRect {
        if let provided = usableBoundsProvider?(), SFFloatingWindowRecord.isValidFiniteRect(provided) {
            return provided
        }
        if let safe = containerView?.safeAreaLayoutGuide.layoutFrame, SFFloatingWindowRecord.isValidFiniteRect(safe) {
            return safe
        }
        return containerView?.bounds ?? .zero
    }

    private func tabBand() -> CGRect {
        let safe = usableBounds()
        guard SFFloatingWindowRecord.isValidFiniteRect(safe) else { return .zero }
        let topPad: CGFloat = min(68, max(0, safe.height * 0.12))
        let bottomPad: CGFloat = min(72, max(0, safe.height * 0.12))
        let inset = safe.inset(by: UIEdgeInsets(top: topPad, left: 0, bottom: bottomPad, right: 0))
        return inset.height > 0 ? inset : safe
    }

    private func defaultRect(for kind: SFFloatingWindowKind, within safe: CGRect, offsetIndex: Int) -> CGRect {
        let size: CGSize
        switch kind {
        case .scratchpad: size = CGSize(width: 400, height: 360)
        case .calculator: size = CGSize(width: 360, height: 500)
        case .graph, .geogebra: size = CGSize(width: 500, height: 420)
        case .video, .web, .refPDF: size = CGSize(width: 440, height: 340)
        case .browser: size = CGSize(width: 640, height: 520)
        case .excalidraw: size = CGSize(width: 384, height: 580)
        case .aiTutor, .problemBank, .resourceCenter, .modelManager, .python: size = CGSize(width: 460, height: 540)
        case .ocrResult, .formulaEditor: size = CGSize(width: 420, height: 460)
        case .formulaLibrary: size = CGSize(width: 520, height: 600)
        case .slidev:
            let w = max(SFFloatingThresholds.minWindowWidth, (safe.width * 0.48).rounded())
            let h = max(SFFloatingThresholds.minWindowHeight, 52 + (w * 9.0 / 16.0).rounded())
            size = CGSize(width: w, height: h)
        }
        let step = CGFloat((offsetIndex % 5) * 24)
        let origin = CGPoint(x: max(safe.minX + 16, safe.maxX - size.width - 24 - step), y: safe.minY + 72 + step)
        return SFFloatingStateMachine.clampExpanded(CGRect(origin: origin, size: size), within: safe)
    }

    private func saveRecord(_ record: SFFloatingWindowRecord, for id: SFFloatingWindowID) {
        if let data = try? JSONEncoder().encode(record) {
            UserDefaults.standard.set(data, forKey: layoutPrefix + id.storageKey)
        }
    }

    private func loadRecord(for id: SFFloatingWindowID, defaultFrame: CGRect, resourceKey: String?) -> SFFloatingWindowRecord {
        if let data = UserDefaults.standard.data(forKey: layoutPrefix + id.storageKey),
           let decoded = try? JSONDecoder().decode(SFFloatingWindowRecord.self, from: data) {
            return decoded
        }
        // Migrate legacy WindowLayoutStore frame if present.
        let legacyKey = "sf.windowLayout.\(id.kind.rawValue)"
        if let dict = UserDefaults.standard.dictionary(forKey: legacyKey) as? [String: Double],
           let x = dict["x"], let y = dict["y"], let w = dict["w"], let h = dict["h"],
           x.isFinite, y.isFinite, w.isFinite, h.isFinite {
            return SFFloatingWindowRecord.migratingLegacy(frame: CGRect(x: x, y: y, width: w, height: h), resourceKey: resourceKey)
        }
        return SFFloatingWindowRecord(lastExpandedFrame: defaultFrame, resourceKey: resourceKey)
    }
}
