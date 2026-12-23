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
/// (`expanded`, `bubble`, `tab`), z-order, focus, obstacle avoidance, and versioned layout persistence.
@MainActor
final class FloatingWindowCoordinator {
    struct Entry {
        let id: SFFloatingWindowID
        let title: String
        let symbol: String
        let controller: UIViewController?
        let windowView: SFFloatingToolWindow
        var bubbleView: SFFloatingBubbleView?
        var tabView: SFFloatingEdgeTabView?
        var record: SFFloatingWindowRecord
        var onBeforeClose: ((@escaping (Bool) -> Void) -> Void)?
        var onVisibilityChanged: ((Bool) -> Void)?
        var onCloseCleanup: (() -> Void)?
    }

    let workspaceId: String
    private weak var host: UIViewController?
    private weak var containerView: UIView?
    private(set) var entries: [SFFloatingWindowID: Entry] = [:]
    private var order: [SFFloatingWindowID] = []
    private var overflowGroups: [SFDockSide: SFFloatingTabGroupView] = [:]
    private let layoutPrefix = "sf.floating.v2."

    var usableBoundsProvider: (() -> CGRect)?
    var onRegistryChanged: (() -> Void)?

    init(workspaceId: String, host: UIViewController, containerView: UIView) {
        self.workspaceId = workspaceId
        self.host = host
        self.containerView = containerView
    }

    var activeCount: Int { entries.count }

    func isOpen(_ id: SFFloatingWindowID) -> Bool {
        entries[id] != nil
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
        extraMenuItems: [UIMenuElement] = [],
        onBeforeClose: ((@escaping (Bool) -> Void) -> Void)? = nil,
        onVisibilityChanged: ((Bool) -> Void)? = nil,
        onCloseCleanup: (() -> Void)? = nil,
        makeController: () -> UIViewController
    ) -> SFFloatingWindowID {
        let id = SFFloatingWindowID(workspaceId: workspaceId, kind: kind, instanceKey: instanceKey)
        if entries[id] != nil {
            expand(id)
            return id
        }
        guard let host, let containerView else { return id }

        let safe = usableBounds()
        let fallback = defaultFrame ?? defaultRect(for: kind, within: safe, offsetIndex: entries.count)
        var rec = loadRecord(for: id, defaultFrame: fallback, resourceKey: resourceKey)
        rec.mode = .expanded
        rec.lastExpandedFrame = SFFloatingStateMachine.clampExpanded(rec.lastExpandedFrame, within: safe, minSize: minSize)
        rec.orderIndex = order.count

        let winTitle = title ?? kind.defaultTitle
        let winSymbol = symbol ?? kind.defaultSymbol
        let windowView = SFFloatingToolWindow(id: id, title: winTitle, record: rec)
        windowView.minSize = minSize
        windowView.extraMenuItems = extraMenuItems
        windowView.usableBoundsProvider = { [weak self] in self?.usableBounds() ?? .zero }
        windowView.onActivate = { [weak self] wid in self?.bringToFront(wid) }
        windowView.onRecordChanged = { [weak self] wid, updated, persist in
            guard let self, var entry = self.entries[wid] else { return }
            entry.record = updated
            self.entries[wid] = entry
            if persist { self.saveRecord(updated, for: wid) }
            self.layoutTabs()
        }
        windowView.onRequestClose = { [weak self] wid in self?.requestClose(wid) }
        windowView.onTransition = { [weak self] wid, outcome in
            self?.applyTransition(wid, outcome: outcome)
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
        onRegistryChanged?()
        return id
    }

    func expand(_ id: SFFloatingWindowID) {
        guard let entry = entries[id] else { return }
        let outcome = SFFloatingStateMachine.apply(.expand, to: entry.record)
        applyTransition(id, outcome: outcome)
        bringToFront(id)
    }

    func minimizeToBubble(_ id: SFFloatingWindowID) {
        guard let entry = entries[id] else { return }
        let safe = usableBounds()
        let norm = SFFloatingStateMachine.normalizePoint(
            CGPoint(x: entry.windowView.frame.midX, y: entry.windowView.frame.midY),
            within: safe
        )
        let outcome = SFFloatingStateMachine.apply(.minimizeToBubble(center: norm), to: entry.record)
        applyTransition(id, outcome: outcome)
    }

    func minimizeToTab(_ id: SFFloatingWindowID, side: SFDockSide? = nil) {
        guard let entry = entries[id] else { return }
        let outcome = SFFloatingStateMachine.apply(.minimizeToTab(side: side), to: entry.record)
        applyTransition(id, outcome: outcome)
    }

    func requestClose(_ id: SFFloatingWindowID) {
        guard let entry = entries[id] else { return }
        if let before = entry.onBeforeClose {
            before { [weak self] allow in
                if allow { self?.forceClose(id) }
            }
        } else {
            forceClose(id)
        }
    }

    func forceClose(_ id: SFFloatingWindowID) {
        guard let entry = entries.removeValue(forKey: id) else { return }
        order.removeAll { $0 == id }
        entry.bubbleView?.removeFromSuperview()
        entry.tabView?.removeFromSuperview()
        if let vc = entry.controller {
            vc.willMove(toParent: nil)
            vc.view.removeFromSuperview()
            vc.removeFromParent()
        }
        entry.windowView.removeFromSuperview()
        entry.onCloseCleanup?()
        entry.onVisibilityChanged?(false)
        layoutTabs()
        onRegistryChanged?()
    }

    func bringToFront(_ id: SFFloatingWindowID) {
        guard let entry = entries[id], let containerView else { return }
        switch entry.record.mode {
        case .expanded: containerView.bringSubviewToFront(entry.windowView)
        case .bubble: if let b = entry.bubbleView { containerView.bringSubviewToFront(b) }
        case .tab: if let t = entry.tabView { containerView.bringSubviewToFront(t) }
        }
    }

    // MARK: - Batch Dock Management (Brief v1 §04)

    func expandAll() { order.forEach { expand($0) } }
    func bubbleAll() { order.forEach { minimizeToBubble($0) } }
    func dockAll(side: SFDockSide) { order.forEach { minimizeToTab($0, side: side) } }

    func resetLayouts() {
        let safe = usableBounds()
        for (idx, id) in order.enumerated() {
            guard var entry = entries[id] else { continue }
            var rec = SFFloatingWindowRecord(
                mode: .expanded,
                dockSide: .right,
                isMaximized: false,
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
                let stateTag: String = e.record.mode == .expanded ? "展开" : (e.record.mode == .bubble ? "球" : "边舌")
                return UIAction(title: "\(e.title)（\(stateTag)）", image: UIImage(systemName: e.symbol)) { [weak self] _ in
                    self?.expand(id)
                }
            }
            children.append(UIMenu(title: "已打开窗口（\(order.count)）", options: .displayInline, children: recall))
        }
        children.append(UIMenu(options: .displayInline, children: [
            UIAction(title: "全部展开", image: UIImage(systemName: "arrow.up.left.and.arrow.down.right")) { [weak self] _ in self?.expandAll() },
            UIAction(title: "全部收为自由球", image: UIImage(systemName: "square.on.circle")) { [weak self] _ in self?.bubbleAll() },
            UIAction(title: "全部贴到左侧", image: UIImage(systemName: "chevron.left")) { [weak self] _ in self?.dockAll(side: .left) },
            UIAction(title: "全部贴到右侧", image: UIImage(systemName: "chevron.right")) { [weak self] _ in self?.dockAll(side: .right) }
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
            guard let entry = entries[id] else { continue }
            switch entry.record.mode {
            case .expanded:
                entry.windowView.fitInside(safe)
            case .bubble:
                entry.bubbleView?.center = SFFloatingStateMachine.denormalizePoint(entry.record.normalizedBubbleCenter, within: safe)
            case .tab:
                break
            }
        }
        layoutTabs()
    }

    // MARK: - Internal Transitions & Layout

    private func applyTransition(_ id: SFFloatingWindowID, outcome: SFFloatingStateMachine.Outcome) {
        guard var entry = entries[id] else { return }
        entry.record = outcome.record
        entries[id] = entry
        saveRecord(outcome.record, for: id)
        syncViews(for: id)
        let isExpanded = outcome.record.mode == .expanded
        entry.onVisibilityChanged?(isExpanded)
        layoutTabs()
        onRegistryChanged?()
    }

    private func syncViews(for id: SFFloatingWindowID) {
        guard var entry = entries[id], let containerView else { return }
        let safe = usableBounds()
        switch entry.record.mode {
        case .expanded:
            entry.bubbleView?.removeFromSuperview()
            entry.bubbleView = nil
            entry.tabView?.removeFromSuperview()
            entry.tabView = nil
            entry.windowView.isHidden = false
            entry.windowView.updateRecord(entry.record, animated: true)
            containerView.bringSubviewToFront(entry.windowView)

        case .bubble:
            entry.windowView.isHidden = true
            entry.tabView?.removeFromSuperview()
            entry.tabView = nil
            let bubble = entry.bubbleView ?? makeBubble(for: entry)
            bubble.center = SFFloatingStateMachine.denormalizePoint(entry.record.normalizedBubbleCenter, within: safe)
            if bubble.superview == nil { containerView.addSubview(bubble) }
            containerView.bringSubviewToFront(bubble)
            entry.bubbleView = bubble

        case .tab:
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
        bubble.onTapExpand = { [weak self] wid in self?.expand(wid) }
        bubble.onRelease = { [weak self] wid, center in
            guard let self, let e = self.entries[wid] else { return }
            let outcome = SFFloatingStateMachine.apply(.commitBubbleRelease(center: center, within: self.usableBounds()), to: e.record)
            if outcome.snappedToEdge { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
            self.applyTransition(wid, outcome: outcome)
        }
        bubble.onMenuAction = { [weak self] wid, action in
            self?.handleMenuAction(wid, action: action)
        }
        return bubble
    }

    private func makeTab(for entry: Entry) -> SFFloatingEdgeTabView {
        let tab = SFFloatingEdgeTabView(id: entry.id, title: entry.title, symbol: entry.symbol, side: entry.record.dockSide)
        tab.usableBoundsProvider = { [weak self] in self?.usableBounds() ?? .zero }
        tab.onTapExpand = { [weak self] wid in self?.expand(wid) }
        tab.onPanEnded = { [weak self] wid, axis, inwardDelta, inwardVel, y in
            guard let self, let e = self.entries[wid] else { return }
            let outcome = SFFloatingStateMachine.apply(
                .tabPanEnded(lockedAxis: axis, inwardTranslation: inwardDelta, inwardVelocity: inwardVel, verticalCenter: y, within: self.usableBounds()),
                to: e.record
            )
            if axis == .verticalReorder {
                self.reorderTab(wid, side: e.record.dockSide, targetY: y)
            }
            self.applyTransition(wid, outcome: outcome)
        }
        tab.onMenuAction = { [weak self] wid, action in
            self?.handleMenuAction(wid, action: action)
        }
        return tab
    }

    private func reorderTab(_ id: SFFloatingWindowID, side: SFDockSide, targetY: CGFloat) {
        let sameSide = order.filter { entries[$0]?.record.mode == .tab && entries[$0]?.record.dockSide == side }
        let sorted = sameSide.sorted { (a, b) in
            let ya = a == id ? targetY : (entries[a]?.tabView?.center.y ?? 0)
            let yb = b == id ? targetY : (entries[b]?.tabView?.center.y ?? 0)
            return ya < yb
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
        case .dockLeft: minimizeToTab(id, side: .left)
        case .dockRight: minimizeToTab(id, side: .right)
        case .dockAll: dockAll(side: entries[id]?.record.dockSide ?? .right)
        case .close: requestClose(id)
        }
    }

    private func layoutTabs() {
        guard let containerView else { return }
        let safe = usableBounds()
        // Reserve vertical breathing room for top/bottom corner chrome.
        let tabBand = safe.inset(by: UIEdgeInsets(top: 68, left: 0, bottom: 72, right: 0))

        for side in [SFDockSide.left, .right] {
            overflowGroups[side]?.removeFromSuperview()
            overflowGroups[side] = nil

            let ids = order
                .filter { entries[$0]?.record.mode == .tab && entries[$0]?.record.dockSide == side }
                .sorted { (entries[$0]?.record.orderIndex ?? 0) < (entries[$1]?.record.orderIndex ?? 0) }
            let result = SFFloatingTabLayout.layout(count: ids.count, side: side, within: tabBand)

            for slot in result.slots {
                guard let tab = entries[ids[slot.index]]?.tabView else { continue }
                tab.isHidden = false
                tab.frame = slot.frame
                containerView.bringSubviewToFront(tab)
            }
            for idx in result.overflowIndices {
                entries[ids[idx]]?.tabView?.isHidden = true
            }
            if let groupFrame = result.overflowGroupFrame, !result.overflowIndices.isEmpty {
                let actions = result.overflowIndices.compactMap { idx -> UIAction? in
                    guard let e = entries[ids[idx]] else { return nil }
                    return UIAction(title: e.title, image: UIImage(systemName: e.symbol)) { [weak self] _ in
                        self?.expand(e.id)
                    }
                }
                let group = SFFloatingTabGroupView(count: result.overflowIndices.count, menu: UIMenu(children: actions))
                group.frame = groupFrame
                containerView.addSubview(group)
                containerView.bringSubviewToFront(group)
                overflowGroups[side] = group
            }
        }
    }

    private func usableBounds() -> CGRect {
        usableBoundsProvider?() ?? containerView?.safeAreaLayoutGuide.layoutFrame ?? containerView?.bounds ?? .zero
    }

    private func defaultRect(for kind: SFFloatingWindowKind, within safe: CGRect, offsetIndex: Int) -> CGRect {
        let size: CGSize
        switch kind {
        case .scratchpad: size = CGSize(width: 380, height: 340)
        case .calculator: size = CGSize(width: 360, height: 500)
        case .graph, .geogebra: size = CGSize(width: 500, height: 420)
        case .video, .web, .refPDF: size = CGSize(width: 440, height: 340)
        case .aiTutor, .problemBank, .resourceCenter, .excalidraw, .modelManager: size = CGSize(width: 460, height: 540)
        case .ocrResult, .formulaEditor, .formulaLibrary: size = CGSize(width: 420, height: 460)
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
