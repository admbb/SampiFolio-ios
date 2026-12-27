import UIKit

/// Centralized interaction thresholds for the three-state floating window system.
public enum SFFloatingThresholds {
    public static let bubbleSize: CGFloat = 44
    /// Visible width of a PiP 收纳标签 protruding from the left/right edge.
    public static let tabProtrusion: CGFloat = 36
    /// Visible height of a PiP 收纳标签.
    public static let tabHeight: CGFloat = 56
    /// Monochrome SF Symbol point size inside a PiP 收纳标签.
    public static let tabIconSize: CGFloat = 19
    /// Minimum touch hit target width/height.
    public static let minTouchTarget: CGFloat = 44
    /// Minimum gap between adjacent same-side PiP 收纳标签.
    public static let tabSpacing: CGFloat = 8
    /// Strictly less than 28pt snaps to edge tab (27 -> snap, 28/29 -> remain free).
    public static let snapEdgeDistance: CGFloat = 28
    /// Expanded floating window must overhang left/right safe bounds strictly > 24pt to collapse to tab;
    /// overhanging <= 24pt or resting within `snapEdgeDistance` parks cleanly along the edge while staying expanded.
    public static let expandedHideOverhangDistance: CGFloat = 24
    /// Maximum horizontal overhang (pt) allowed while dragging an expanded floating window.
    public static let expandedDragMaxOverhang: CGFloat = 72
    /// Strictly greater than 40pt pulls a PiP 收纳标签 out into a free bubble (39/40 -> stay tab, 41 -> bubble).
    public static let tabPullOutDistance: CGFloat = 40
    /// Minimum inward horizontal velocity (pt/s) on release to flick-expand a PiP 收纳标签.
    public static let tabFlickVelocity: CGFloat = 650
    /// Movement threshold (pt) to lock a PiP pan gesture to horizontal vs vertical.
    public static let directionLockDistance: CGFloat = 8
    /// Delay before idle bubble/tab icons soften (glass shell stays alpha = 1.0).
    public static let idleFadeDelay: TimeInterval = 3.0
    public static let idleIconAlpha: CGFloat = 0.55
    public static let minWindowWidth: CGFloat = 280
    public static let minWindowHeight: CGFloat = 220
    public static let schemaVersion: Int = 3
}

public enum SFFloatingWindowKind: String, Codable, CaseIterable {
    case scratchpad
    case calculator
    case graph
    case geogebra
    case video
    case web
    case browser
    case refPDF
    case ocrResult
    case aiTutor
    case formulaEditor
    case formulaLibrary
    case excalidraw
    case modelManager
    case problemBank
    case resourceCenter
    case python
    case slidev

    public var allowsMultipleInstances: Bool {
        switch self {
        case .video, .web, .refPDF, .geogebra:
            return true
        default:
            return false
        }
    }

    public var defaultSymbol: String {
        switch self {
        case .scratchpad: return "note.text"
        case .calculator: return "plus.slash.minus"
        case .graph: return "chart.xyaxis.line"
        case .geogebra: return "point.3.connected.trianglepath.dotted"
        case .video: return "play.circle"
        case .web, .browser: return "globe"
        case .refPDF: return "doc.richtext"
        case .ocrResult: return "text.viewfinder"
        case .aiTutor: return "sparkles"
        case .formulaEditor: return "sum"
        case .formulaLibrary: return "books.vertical"
        case .excalidraw: return "square.on.circle"
        case .modelManager: return "cpu"
        case .problemBank: return "checklist"
        case .resourceCenter: return "folder"
        case .python: return "chevron.left.forwardslash.chevron.right"
        case .slidev: return "rectangle.on.rectangle.angled"
        }
    }

    public var defaultTitle: String {
        switch self {
        case .scratchpad: return "随堂草稿纸"
        case .calculator: return "科学计算器"
        case .graph: return "绘图工作台"
        case .geogebra: return "GeoGebra"
        case .video: return "视频浮窗"
        case .web: return "网页资料"
        case .browser: return "浏览器"
        case .refPDF: return "参考 PDF"
        case .ocrResult: return "识别结果"
        case .aiTutor: return "AI 助教"
        case .formulaEditor: return "公式编辑"
        case .formulaLibrary: return "公式速查"
        case .excalidraw: return "数学元件库"
        case .modelManager: return "OCR 模型"
        case .problemBank: return "题库与错题"
        case .resourceCenter: return "资源中心"
        case .python: return "Python 演算"
        case .slidev: return "Slidev"
        }
    }
}

public struct SFFloatingWindowID: Hashable, Codable {
    public let workspaceId: String
    public let kind: SFFloatingWindowKind
    public let instanceKey: String

    public init(workspaceId: String, kind: SFFloatingWindowKind, instanceKey: String = "default") {
        self.workspaceId = workspaceId
        self.kind = kind
        self.instanceKey = kind.allowsMultipleInstances ? instanceKey : "default"
    }

    public var storageKey: String {
        "\(workspaceId).\(kind.rawValue).\(instanceKey)"
    }
}

public enum SFFloatingWindowMode: String, Codable, Equatable {
    case expanded
    case bubble
    case tab
}

public enum SFDockSide: String, Codable, Equatable {
    case left
    case right
}

public enum SFTabPanAxis: Equatable {
    case undecided
    case horizontalPullOut
    case verticalReorder
}

/// Versioned layout snapshot persisted per workspace/window without sensitive content.
/// Collapse memory (`lastCollapsedMode`, `normalizedBubbleCenter`, `dockSide`, `tabEdgeRatio`)
/// is stored strictly independently from `lastExpandedFrame`.
public struct SFFloatingWindowRecord: Codable, Equatable {
    public var schemaVersion: Int
    public var mode: SFFloatingWindowMode
    public var dockSide: SFDockSide
    public var isMaximized: Bool
    /// Last user-chosen collapse target (`.bubble`, `.tab`, or `nil` when never collapsed yet).
    public var lastCollapsedMode: SFFloatingWindowMode?
    public var normalizedBubbleCenter: CGPoint
    public var hasCustomBubbleCenter: Bool
    public var lastExpandedFrame: CGRect
    public var preMaximizeFrame: CGRect?
    /// Normalized center Y within the unified usable edge band (`0...1`).
    public var tabEdgeRatio: CGFloat
    public var orderIndex: Int
    public var resourceKey: String?

    public init(
        schemaVersion: Int = SFFloatingThresholds.schemaVersion,
        mode: SFFloatingWindowMode = .expanded,
        dockSide: SFDockSide = .right,
        isMaximized: Bool = false,
        lastCollapsedMode: SFFloatingWindowMode? = nil,
        normalizedBubbleCenter: CGPoint = CGPoint(x: 0.85, y: 0.5),
        hasCustomBubbleCenter: Bool = false,
        lastExpandedFrame: CGRect = CGRect(x: 120, y: 120, width: 380, height: 420),
        preMaximizeFrame: CGRect? = nil,
        tabEdgeRatio: CGFloat = 0.5,
        orderIndex: Int = 0,
        resourceKey: String? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.mode = mode
        self.dockSide = dockSide
        self.isMaximized = isMaximized
        self.lastCollapsedMode = lastCollapsedMode
        self.normalizedBubbleCenter = normalizedBubbleCenter
        self.hasCustomBubbleCenter = hasCustomBubbleCenter
        self.lastExpandedFrame = lastExpandedFrame
        self.preMaximizeFrame = preMaximizeFrame
        self.tabEdgeRatio = tabEdgeRatio.isFinite ? max(0, min(1, tabEdgeRatio)) : 0.5
        self.orderIndex = orderIndex
        self.resourceKey = resourceKey
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = (try? c.decode(Int.self, forKey: .schemaVersion)) ?? 1
        mode = (try? c.decode(SFFloatingWindowMode.self, forKey: .mode)) ?? .expanded
        dockSide = (try? c.decode(SFDockSide.self, forKey: .dockSide)) ?? .right
        isMaximized = (try? c.decode(Bool.self, forKey: .isMaximized)) ?? false
        let rawBubble = (try? c.decode(CGPoint.self, forKey: .normalizedBubbleCenter)) ?? CGPoint(x: 0.85, y: 0.5)
        normalizedBubbleCenter = CGPoint(
            x: rawBubble.x.isFinite ? max(0, min(1, rawBubble.x)) : 0.85,
            y: rawBubble.y.isFinite ? max(0, min(1, rawBubble.y)) : 0.5
        )
        let decodedHasCustom = try? c.decodeIfPresent(Bool.self, forKey: .hasCustomBubbleCenter)
        if let decodedLast = try? c.decodeIfPresent(SFFloatingWindowMode.self, forKey: .lastCollapsedMode) {
            lastCollapsedMode = (decodedLast == .bubble || decodedLast == .tab) ? decodedLast : nil
        } else if mode == .bubble {
            lastCollapsedMode = .bubble
        } else if mode == .tab {
            lastCollapsedMode = .tab
        } else {
            lastCollapsedMode = nil
        }
        hasCustomBubbleCenter = decodedHasCustom ?? (lastCollapsedMode == .bubble || mode == .bubble)
        lastExpandedFrame = (try? c.decode(CGRect.self, forKey: .lastExpandedFrame)) ?? CGRect(x: 120, y: 120, width: 380, height: 420)
        preMaximizeFrame = try? c.decodeIfPresent(CGRect.self, forKey: .preMaximizeFrame)
        if !Self.isValidFiniteRect(lastExpandedFrame) {
            lastExpandedFrame = CGRect(x: 120, y: 120, width: 380, height: 420)
        }
        if let frame = preMaximizeFrame, !Self.isValidFiniteRect(frame) {
            preMaximizeFrame = nil
        }
        let rawRatio = (try? c.decode(CGFloat.self, forKey: .tabEdgeRatio)) ?? 0.5
        tabEdgeRatio = rawRatio.isFinite ? max(0, min(1, rawRatio)) : 0.5
        orderIndex = (try? c.decode(Int.self, forKey: .orderIndex)) ?? 0
        resourceKey = try? c.decodeIfPresent(String.self, forKey: .resourceKey)
    }

    /// Migrates a legacy v1 frame dictionary (`["x","y","w","h"]`) into a safe record.
    public static func migratingLegacy(frame: CGRect, resourceKey: String? = nil) -> SFFloatingWindowRecord {
        let safeFrame = isValidFiniteRect(frame) ? frame : CGRect(x: 120, y: 120, width: 380, height: 420)
        return SFFloatingWindowRecord(
            schemaVersion: SFFloatingThresholds.schemaVersion,
            mode: .expanded,
            dockSide: .right,
            isMaximized: false,
            lastCollapsedMode: nil,
            lastExpandedFrame: safeFrame,
            preMaximizeFrame: nil,
            tabEdgeRatio: 0.5,
            orderIndex: 0,
            resourceKey: resourceKey
        )
    }

    public static func isValidFiniteRect(_ r: CGRect) -> Bool {
        r.origin.x.isFinite && r.origin.y.isFinite && r.size.width > 0 && r.size.height > 0
            && r.maxX.isFinite && r.maxY.isFinite
    }
}

/// Deterministic, side-effect-free state machine enforcing independent collapse memory & PiP contracts.
public enum SFFloatingStateMachine {
    public enum Event: Equatable {
        case expand
        case minimize(available: CGRect)
        case minimizeToBubble(center: CGPoint?)
        case minimizeToTab(side: SFDockSide?)
        case toggleMaximize(available: CGRect)
        case commitExpandedFrame(CGRect, within: CGRect, tabBand: CGRect?)
        case commitBubbleRelease(center: CGPoint, within: CGRect, tabBand: CGRect?)
        case tabPanEnded(
            lockedAxis: SFTabPanAxis,
            inwardTranslation: CGFloat,
            inwardVelocity: CGFloat,
            verticalVelocity: CGFloat,
            verticalCenter: CGFloat,
            within: CGRect,
            tabBand: CGRect?
        )
        case cancelGesture
    }

    public struct Outcome: Equatable {
        public let record: SFFloatingWindowRecord
        public let snappedToEdge: Bool
        public let changedMode: Bool
    }

    // MARK: - Unified Edge Band Ratio Mapping

    public static func tabCenterYRange(
        within tabBand: CGRect,
        itemHeight: CGFloat = SFFloatingThresholds.tabHeight
    ) -> (minY: CGFloat, maxY: CGFloat) {
        guard SFFloatingWindowRecord.isValidFiniteRect(tabBand) else {
            return (itemHeight * 0.5, itemHeight * 0.5)
        }
        let half = max(0, itemHeight) * 0.5
        if tabBand.height <= itemHeight {
            return (tabBand.midY, tabBand.midY)
        }
        return (tabBand.minY + half, tabBand.maxY - half)
    }

    public static func tabEdgeRatio(
        forCenterY centerY: CGFloat,
        within tabBand: CGRect,
        itemHeight: CGFloat = SFFloatingThresholds.tabHeight
    ) -> CGFloat {
        guard centerY.isFinite else { return 0.5 }
        let range = tabCenterYRange(within: tabBand, itemHeight: itemHeight)
        let span = range.maxY - range.minY
        guard span > 0.001 else { return 0.5 }
        return max(0, min(1, (centerY - range.minY) / span))
    }

    public static func tabCenterY(
        forEdgeRatio ratio: CGFloat,
        within tabBand: CGRect,
        itemHeight: CGFloat = SFFloatingThresholds.tabHeight
    ) -> CGFloat {
        let safeRatio = ratio.isFinite ? max(0, min(1, ratio)) : 0.5
        let range = tabCenterYRange(within: tabBand, itemHeight: itemHeight)
        let span = range.maxY - range.minY
        guard span > 0.001 else { return range.minY }
        return range.minY + safeRatio * span
    }

    // MARK: - Threshold Helpers

    public static func snapSideIfWithinThreshold(frame: CGRect, within safe: CGRect) -> SFDockSide? {
        let distLeft = frame.minX - safe.minX
        let distRight = safe.maxX - frame.maxX
        let leftEligible = distLeft < SFFloatingThresholds.snapEdgeDistance
        let rightEligible = distRight < SFFloatingThresholds.snapEdgeDistance
        if leftEligible && rightEligible {
            return distLeft <= distRight ? .left : .right
        }
        if leftEligible { return .left }
        if rightEligible { return .right }
        return nil
    }

    public static func hideOverhangSideIfExceeded(frame: CGRect, within safe: CGRect) -> SFDockSide? {
        let overhangLeft = safe.minX - frame.minX
        let overhangRight = frame.maxX - safe.maxX
        let leftHide = overhangLeft > SFFloatingThresholds.expandedHideOverhangDistance
        let rightHide = overhangRight > SFFloatingThresholds.expandedHideOverhangDistance
        if leftHide && rightHide {
            return overhangRight >= overhangLeft ? .right : .left
        }
        if rightHide { return .right }
        if leftHide { return .left }
        return nil
    }

    public static func resolveTabPanAxis(
        current: SFTabPanAxis,
        inwardDelta: CGFloat,
        verticalDelta: CGFloat
    ) -> SFTabPanAxis {
        if current != .undecided { return current }
        let absX = abs(inwardDelta)
        let absY = abs(verticalDelta)
        guard max(absX, absY) >= SFFloatingThresholds.directionLockDistance else {
            return .undecided
        }
        if absY > absX { return .verticalReorder }
        return inwardDelta > 0 ? .horizontalPullOut : .undecided
    }

    public static func shouldPullTabToBubble(inwardDelta: CGFloat) -> Bool {
        inwardDelta.isFinite && inwardDelta > SFFloatingThresholds.tabPullOutDistance
    }

    public static func shouldFlickExpandTab(inwardVelocity: CGFloat, verticalVelocity: CGFloat) -> Bool {
        inwardVelocity.isFinite && verticalVelocity.isFinite
            && inwardVelocity >= SFFloatingThresholds.tabFlickVelocity
            && abs(inwardVelocity) >= abs(verticalVelocity)
    }

    public static func clampExpanded(
        _ rect: CGRect,
        within bounds: CGRect,
        minSize: CGSize = CGSize(width: SFFloatingThresholds.minWindowWidth, height: SFFloatingThresholds.minWindowHeight)
    ) -> CGRect {
        let usable = SFFloatingWindowRecord.isValidFiniteRect(bounds)
            ? bounds
            : CGRect(x: 0, y: 0, width: max(320, minSize.width), height: max(240, minSize.height))
        let padX = min(8, usable.width * 0.04)
        let padY = min(8, usable.height * 0.04)
        let maxW = max(1, usable.width - padX * 2)
        let maxH = max(1, usable.height - padY * 2)
        let effMinW = min(minSize.width, maxW)
        let effMinH = min(minSize.height, maxH)
        let rw = rect.width.isFinite ? rect.width : effMinW
        let rh = rect.height.isFinite ? rect.height : effMinH
        let w = min(maxW, max(effMinW, rw))
        let h = min(maxH, max(effMinH, rh))
        let minX = usable.minX + padX
        let maxX = max(minX, usable.maxX - w - padX)
        let minY = usable.minY + padY
        let maxY = max(minY, usable.maxY - h - padY)
        let rx = rect.origin.x.isFinite ? rect.origin.x : minX
        let ry = rect.origin.y.isFinite ? rect.origin.y : minY
        return CGRect(x: min(maxX, max(minX, rx)), y: min(maxY, max(minY, ry)), width: w, height: h)
    }

    public static func normalizePoint(_ p: CGPoint, within safe: CGRect) -> CGPoint {
        guard safe.width > 0, safe.height > 0, p.x.isFinite, p.y.isFinite else {
            return CGPoint(x: 0.5, y: 0.5)
        }
        return CGPoint(
            x: max(0, min(1, (p.x - safe.minX) / safe.width)),
            y: max(0, min(1, (p.y - safe.minY) / safe.height))
        )
    }

    public static func denormalizePoint(_ n: CGPoint, within safe: CGRect) -> CGPoint {
        let nx = n.x.isFinite ? max(0, min(1, n.x)) : 0.5
        let ny = n.y.isFinite ? max(0, min(1, n.y)) : 0.5
        let half = SFFloatingThresholds.bubbleSize * 0.5
        let x = safe.minX + nx * safe.width
        let y = safe.minY + ny * safe.height
        return CGPoint(
            x: min(max(safe.minX + half, safe.maxX - half), max(safe.minX + half, x)),
            y: min(max(safe.minY + half, safe.maxY - half), max(safe.minY + half, y))
        )
    }

    // MARK: - Transitions

    public static func apply(
        _ event: Event, to current: SFFloatingWindowRecord,
        minSize: CGSize = CGSize(width: SFFloatingThresholds.minWindowWidth, height: SFFloatingThresholds.minWindowHeight)
    ) -> Outcome {
        var next = current
        switch event {
        case .cancelGesture:
            return Outcome(record: current, snappedToEdge: false, changedMode: false)

        case .expand:
            let changed = next.mode != .expanded
            next.mode = .expanded
            return Outcome(record: next, snappedToEdge: false, changedMode: changed)

        case .minimize(let available):
            // Unified minimize: always return to the user's last collapsed form & position.
            // First-ever minimize defaults to a free bubble near the current window (never auto-docks).
            switch current.lastCollapsedMode {
            case .tab:
                let changed = next.mode != .tab
                next.mode = .tab
                return Outcome(record: next, snappedToEdge: false, changedMode: changed)
            case .bubble:
                let changed = next.mode != .bubble
                next.mode = .bubble
                return Outcome(record: next, snappedToEdge: false, changedMode: changed)
            default:
                let changed = next.mode != .bubble
                if !current.hasCustomBubbleCenter {
                    let source = current.isMaximized ? (current.preMaximizeFrame ?? current.lastExpandedFrame) : current.lastExpandedFrame
                    let anchor = CGPoint(x: source.midX, y: source.midY)
                    next.normalizedBubbleCenter = normalizePoint(anchor, within: available)
                    next.hasCustomBubbleCenter = true
                }
                next.lastCollapsedMode = .bubble
                next.mode = .bubble
                return Outcome(record: next, snappedToEdge: false, changedMode: changed)
            }

        case .minimizeToBubble(let center):
            let changed = next.mode != .bubble
            if let center {
                next.normalizedBubbleCenter = CGPoint(
                    x: center.x.isFinite ? max(0, min(1, center.x)) : next.normalizedBubbleCenter.x,
                    y: center.y.isFinite ? max(0, min(1, center.y)) : next.normalizedBubbleCenter.y
                )
                next.hasCustomBubbleCenter = true
            }
            next.lastCollapsedMode = .bubble
            next.mode = .bubble
            return Outcome(record: next, snappedToEdge: false, changedMode: changed)

        case .minimizeToTab(let side):
            let changed = next.mode != .tab
            if let side { next.dockSide = side }
            next.lastCollapsedMode = .tab
            next.mode = .tab
            return Outcome(record: next, snappedToEdge: true, changedMode: changed)

        case .toggleMaximize(let available):
            guard next.mode == .expanded else {
                return Outcome(record: current, snappedToEdge: false, changedMode: false)
            }
            if next.isMaximized {
                next.isMaximized = false
                if let pre = next.preMaximizeFrame {
                    next.lastExpandedFrame = clampExpanded(pre, within: available, minSize: minSize)
                }
                next.preMaximizeFrame = nil
            } else {
                next.preMaximizeFrame = next.lastExpandedFrame
                next.isMaximized = true
                next.lastExpandedFrame = clampExpanded(available.insetBy(dx: 8, dy: 8), within: available, minSize: minSize)
            }
            return Outcome(record: next, snappedToEdge: false, changedMode: false)

        case .commitExpandedFrame(let frame, let safe, let tabBand):
            // Normal dragging/resizing is disabled while maximized.
            guard !next.isMaximized else {
                return Outcome(record: current, snappedToEdge: false, changedMode: false)
            }
            let clamped = clampExpanded(frame, within: safe, minSize: minSize)
            if let side = hideOverhangSideIfExceeded(frame: frame, within: safe) {
                let effectiveBand = tabBand ?? safe
                next.dockSide = side
                next.mode = .tab
                next.lastCollapsedMode = .tab
                next.tabEdgeRatio = tabEdgeRatio(forCenterY: clamped.midY, within: effectiveBand)
                return Outcome(record: next, snappedToEdge: true, changedMode: current.mode != .tab)
            }
            if let side = snapSideIfWithinThreshold(frame: frame, within: safe) {
                let padX = min(8, safe.width * 0.04)
                var parked = clamped
                parked.origin.x = (side == .left)
                    ? (safe.minX + padX)
                    : max(safe.minX + padX, safe.maxX - clamped.width - padX)
                next.lastExpandedFrame = parked
                return Outcome(record: next, snappedToEdge: true, changedMode: false)
            }
            next.lastExpandedFrame = clamped
            // IMPORTANT: Do NOT overwrite normalizedBubbleCenter when moving/resizing the expanded window!
            return Outcome(record: next, snappedToEdge: false, changedMode: false)

        case .commitBubbleRelease(let center, let safe, let tabBand):
            let half = SFFloatingThresholds.bubbleSize * 0.5
            let bubbleRect = CGRect(x: center.x - half, y: center.y - half, width: SFFloatingThresholds.bubbleSize, height: SFFloatingThresholds.bubbleSize)
            if let side = snapSideIfWithinThreshold(frame: bubbleRect, within: safe) {
                let effectiveBand = tabBand ?? safe
                next.dockSide = side
                next.mode = .tab
                next.lastCollapsedMode = .tab
                next.tabEdgeRatio = tabEdgeRatio(forCenterY: center.y, within: effectiveBand)
                return Outcome(record: next, snappedToEdge: true, changedMode: current.mode != .tab)
            }
            next.mode = .bubble
            next.lastCollapsedMode = .bubble
            next.hasCustomBubbleCenter = true
            next.normalizedBubbleCenter = normalizePoint(center, within: safe)
            return Outcome(record: next, snappedToEdge: false, changedMode: current.mode != .bubble)

        case .tabPanEnded(let lockedAxis, let inwardTranslation, let inwardVelocity, let verticalVelocity, let verticalCenter, let safe, let tabBand):
            guard current.mode == .tab else {
                return Outcome(record: current, snappedToEdge: false, changedMode: false)
            }
            let effectiveBand = tabBand ?? safe
            if lockedAxis == .verticalReorder {
                next.tabEdgeRatio = tabEdgeRatio(forCenterY: verticalCenter, within: effectiveBand)
                next.lastCollapsedMode = .tab
                return Outcome(record: next, snappedToEdge: false, changedMode: false)
            }
            // Long pull-out (>40pt) wins exclusively and transitions into a free bubble.
            if shouldPullTabToBubble(inwardDelta: inwardTranslation) {
                next.mode = .bubble
                next.lastCollapsedMode = .bubble
                next.hasCustomBubbleCenter = true
                let x = current.dockSide == .left
                    ? safe.minX + inwardTranslation + SFFloatingThresholds.bubbleSize * 0.5
                    : safe.maxX - inwardTranslation - SFFloatingThresholds.bubbleSize * 0.5
                next.normalizedBubbleCenter = normalizePoint(CGPoint(x: x, y: verticalCenter), within: safe)
                return Outcome(record: next, snappedToEdge: false, changedMode: true)
            }
            // Short, fast inward flick (<=40pt, reachable even after horizontal lock!) expands cleanly
            // while preserving the tab collapse target for the next minimize.
            if shouldFlickExpandTab(inwardVelocity: inwardVelocity, verticalVelocity: verticalVelocity) {
                next.mode = .expanded
                next.lastCollapsedMode = .tab
                return Outcome(record: next, snappedToEdge: false, changedMode: true)
            }
            return Outcome(record: current, snappedToEdge: false, changedMode: false)
        }
    }
}

/// Computes non-overlapping same-side PiP 收纳标签 positions from each tab's desired height ratio.
/// Non-colliding tabs NEVER move; when collisions occur, the preferred/dragged tab holds its exact
/// target height and only colliding neighbors shift away temporarily (`>= spacing`).
public enum SFFloatingTabLayout {
    public struct TabInput: Equatable {
        public let desiredRatio: CGFloat
        public let orderIndex: Int

        public init(desiredRatio: CGFloat, orderIndex: Int = 0) {
            self.desiredRatio = desiredRatio
            self.orderIndex = orderIndex
        }
    }

    public struct TabSlot: Equatable {
        public let index: Int
        public let frame: CGRect
    }

    public struct Result: Equatable {
        public let slots: [TabSlot]
        public let overflowGroupFrame: CGRect?
        public let overflowIndices: [Int]
    }

    /// Desired-height layout supporting exact single-tab positioning, minimal neighbor push, and reorder.
    public static func layout(
        tabs: [TabInput],
        side: SFDockSide,
        within usableRange: CGRect,
        preferredIndex: Int? = nil,
        itemHeight: CGFloat = SFFloatingThresholds.tabHeight,
        spacing: CGFloat = SFFloatingThresholds.tabSpacing
    ) -> Result {
        let count = tabs.count
        guard count > 0, SFFloatingWindowRecord.isValidFiniteRect(usableRange),
              itemHeight.isFinite, itemHeight > 0, usableRange.height >= itemHeight,
              spacing.isFinite, spacing >= 0 else {
            return Result(slots: [], overflowGroupFrame: nil, overflowIndices: Array(0..<max(0, count)))
        }
        let step = itemHeight + spacing
        // One item fits already. Bound the remaining capacity before converting to Int.
        let extra = (usableRange.height - itemHeight) / step
        let maxVisible = extra >= CGFloat(count - 1) ? count : 1 + Int(extra)
        let width = SFFloatingThresholds.minTouchTarget
        let x = side == .left ? usableRange.minX : usableRange.maxX - width
        let range = SFFloatingStateMachine.tabCenterYRange(within: usableRange, itemHeight: itemHeight)

        let overflowGroupFrame: CGRect?
        let visibleOriginalIndices: [Int]
        let overflowIndices: [Int]

        if count <= maxVisible {
            visibleOriginalIndices = Array(0..<count)
            overflowIndices = []
            overflowGroupFrame = nil
        } else {
            let visibleCount = max(0, maxVisible - 1)
            let byOrder = Array(0..<count).sorted {
                if tabs[$0].orderIndex != tabs[$1].orderIndex {
                    return tabs[$0].orderIndex < tabs[$1].orderIndex
                }
                return $0 < $1
            }
            var chosen = Array(byOrder.prefix(visibleCount))
            if !chosen.isEmpty, let preferredIndex, tabs.indices.contains(preferredIndex), !chosen.contains(preferredIndex) {
                chosen.removeLast()
                chosen.append(preferredIndex)
            }
            let chosenSet = Set(chosen)
            visibleOriginalIndices = chosen
            overflowIndices = (0..<count).filter { !chosenSet.contains($0) }
            overflowGroupFrame = CGRect(
                x: x,
                y: usableRange.maxY - itemHeight,
                width: width,
                height: itemHeight
            )
        }

        let effectiveMaxCenter: CGFloat = {
            if let overflowGroupFrame {
                return max(range.minY, overflowGroupFrame.minY - spacing - itemHeight * 0.5)
            }
            return range.maxY
        }()

        guard !visibleOriginalIndices.isEmpty else {
            return Result(slots: [], overflowGroupFrame: overflowGroupFrame, overflowIndices: overflowIndices)
        }

        struct Working {
            let originalIndex: Int
            let desiredY: CGFloat
            let orderIndex: Int
        }

        var items: [Working] = visibleOriginalIndices.map { idx in
            let raw = SFFloatingStateMachine.tabCenterY(forEdgeRatio: tabs[idx].desiredRatio, within: usableRange, itemHeight: itemHeight)
            let clamped = min(effectiveMaxCenter, max(range.minY, raw))
            return Working(originalIndex: idx, desiredY: clamped, orderIndex: tabs[idx].orderIndex)
        }
        items.sort {
            if $0.desiredY != $1.desiredY {
                return $0.desiredY < $1.desiredY
            }
            if $0.orderIndex != $1.orderIndex {
                return $0.orderIndex < $1.orderIndex
            }
            return $0.originalIndex < $1.originalIndex
        }

        var centers = items.map { $0.desiredY }
        let n = centers.count
        if let preferredIndex, let p = items.firstIndex(where: { $0.originalIndex == preferredIndex }) {
            centers[p] = items[p].desiredY
            if p > 0 {
                for i in stride(from: p - 1, through: 0, by: -1) {
                    centers[i] = min(items[i].desiredY, centers[i + 1] - step)
                }
            }
            if p + 1 < n {
                for i in (p + 1)..<n {
                    centers[i] = max(items[i].desiredY, centers[i - 1] + step)
                }
            }
            // Clamp against band boundaries only if pushed past top/bottom.
            if let first = centers.first, first < range.minY {
                centers[0] = range.minY
                for i in 1..<n {
                    centers[i] = max(centers[i], centers[i - 1] + step)
                }
            }
            if let last = centers.last, last > effectiveMaxCenter {
                centers[n - 1] = effectiveMaxCenter
                if n > 1 {
                    for i in stride(from: n - 2, through: 0, by: -1) {
                        centers[i] = min(centers[i], centers[i + 1] - step)
                    }
                }
            }
        } else {
            if n > 1 {
                for i in 1..<n {
                    if centers[i] < centers[i - 1] + step {
                        centers[i] = centers[i - 1] + step
                    }
                }
                if centers[n - 1] > effectiveMaxCenter {
                    centers[n - 1] = effectiveMaxCenter
                    for i in stride(from: n - 2, through: 0, by: -1) {
                        if centers[i] > centers[i + 1] - step {
                            centers[i] = centers[i + 1] - step
                        }
                    }
                }
            }
        }

        let slots = (0..<n).map { i in
            TabSlot(
                index: items[i].originalIndex,
                frame: CGRect(x: x, y: centers[i] - itemHeight * 0.5, width: width, height: itemHeight)
            )
        }
        return Result(slots: slots, overflowGroupFrame: overflowGroupFrame, overflowIndices: overflowIndices)
    }

    /// Convenience wrapper distributing `count` evenly around the center of `usableRange`.
    public static func layout(
        count: Int,
        side: SFDockSide,
        within usableRange: CGRect,
        itemHeight: CGFloat = SFFloatingThresholds.tabHeight,
        spacing: CGFloat = SFFloatingThresholds.tabSpacing
    ) -> Result {
        let tabs = (0..<max(0, count)).map { i in
            TabInput(desiredRatio: 0.5, orderIndex: i)
        }
        return layout(tabs: tabs, side: side, within: usableRange, preferredIndex: nil, itemHeight: itemHeight, spacing: spacing)
    }
}
