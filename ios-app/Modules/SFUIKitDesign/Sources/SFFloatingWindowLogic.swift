import UIKit

/// Centralized interaction thresholds for the three-state floating window system (Brief v1 §04).
public enum SFFloatingThresholds {
    public static let bubbleSize: CGFloat = 44
    public static let tabProtrusion: CGFloat = 28
    public static let minTouchTarget: CGFloat = 44
    public static let tabSpacing: CGFloat = 8
    /// Strictly less than 28pt snaps to edge tab (27 -> snap, 28/29 -> remain free).
    public static let snapEdgeDistance: CGFloat = 28
    /// Strictly greater than 40pt pulls an edge tab out into a free bubble (39/40 -> stay tab, 41 -> bubble).
    public static let tabPullOutDistance: CGFloat = 40
    /// Minimum inward horizontal velocity (pt/s) on release to flick-expand an edge tab.
    public static let tabFlickVelocity: CGFloat = 650
    /// Movement threshold (pt) to lock an edge-tab pan gesture to horizontal vs vertical.
    public static let directionLockDistance: CGFloat = 8
    /// Delay before idle bubble/tab icons soften (glass shell stays alpha = 1.0).
    public static let idleFadeDelay: TimeInterval = 3.0
    public static let idleIconAlpha: CGFloat = 0.55
    public static let minWindowWidth: CGFloat = 280
    public static let minWindowHeight: CGFloat = 220
    public static let schemaVersion: Int = 2
}

public enum SFFloatingWindowKind: String, Codable, CaseIterable {
    case scratchpad
    case calculator
    case graph
    case geogebra
    case video
    case web
    case refPDF
    case ocrResult
    case aiTutor
    case formulaEditor
    case formulaLibrary
    case excalidraw
    case modelManager
    case problemBank
    case resourceCenter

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
        case .web: return "globe"
        case .refPDF: return "doc.richtext"
        case .ocrResult: return "text.viewfinder"
        case .aiTutor: return "sparkles"
        case .formulaEditor: return "sum"
        case .formulaLibrary: return "books.vertical"
        case .excalidraw: return "square.on.circle"
        case .modelManager: return "cpu"
        case .problemBank: return "checklist"
        case .resourceCenter: return "folder"
        }
    }

    public var defaultTitle: String {
        switch self {
        case .scratchpad: return "随堂草稿"
        case .calculator: return "科学计算器"
        case .graph: return "绘图工作台"
        case .geogebra: return "GeoGebra"
        case .video: return "视频浮窗"
        case .web: return "网页资料"
        case .refPDF: return "参考 PDF"
        case .ocrResult: return "识别结果"
        case .aiTutor: return "AI 助教"
        case .formulaEditor: return "公式编辑"
        case .formulaLibrary: return "公式速查"
        case .excalidraw: return "数学元件库"
        case .modelManager: return "OCR 模型"
        case .problemBank: return "题库与错题"
        case .resourceCenter: return "资源中心"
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
public struct SFFloatingWindowRecord: Codable, Equatable {
    public var schemaVersion: Int
    public var mode: SFFloatingWindowMode
    public var dockSide: SFDockSide
    public var isMaximized: Bool
    public var normalizedBubbleCenter: CGPoint
    public var lastExpandedFrame: CGRect
    public var preMaximizeFrame: CGRect?
    public var tabEdgeRatio: CGFloat
    public var orderIndex: Int
    public var resourceKey: String?

    public init(
        schemaVersion: Int = SFFloatingThresholds.schemaVersion,
        mode: SFFloatingWindowMode = .expanded,
        dockSide: SFDockSide = .right,
        isMaximized: Bool = false,
        normalizedBubbleCenter: CGPoint = CGPoint(x: 0.85, y: 0.5),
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
        self.normalizedBubbleCenter = normalizedBubbleCenter
        self.lastExpandedFrame = lastExpandedFrame
        self.preMaximizeFrame = preMaximizeFrame
        self.tabEdgeRatio = tabEdgeRatio
        self.orderIndex = orderIndex
        self.resourceKey = resourceKey
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = (try? c.decode(Int.self, forKey: .schemaVersion)) ?? 1
        mode = (try? c.decode(SFFloatingWindowMode.self, forKey: .mode)) ?? .expanded
        dockSide = (try? c.decode(SFDockSide.self, forKey: .dockSide)) ?? .right
        isMaximized = (try? c.decode(Bool.self, forKey: .isMaximized)) ?? false
        normalizedBubbleCenter = (try? c.decode(CGPoint.self, forKey: .normalizedBubbleCenter)) ?? CGPoint(x: 0.85, y: 0.5)
        lastExpandedFrame = (try? c.decode(CGRect.self, forKey: .lastExpandedFrame)) ?? CGRect(x: 120, y: 120, width: 380, height: 420)
        preMaximizeFrame = try? c.decodeIfPresent(CGRect.self, forKey: .preMaximizeFrame)
        tabEdgeRatio = (try? c.decode(CGFloat.self, forKey: .tabEdgeRatio)) ?? 0.5
        orderIndex = (try? c.decode(Int.self, forKey: .orderIndex)) ?? 0
        resourceKey = try? c.decodeIfPresent(String.self, forKey: .resourceKey)
    }

    /// Migrates a legacy v1 frame dictionary (`["x","y","w","h"]`) into a safe v2 record.
    public static func migratingLegacy(frame: CGRect, resourceKey: String? = nil) -> SFFloatingWindowRecord {
        let safeFrame = isValidFiniteRect(frame) ? frame : CGRect(x: 120, y: 120, width: 380, height: 420)
        return SFFloatingWindowRecord(
            schemaVersion: SFFloatingThresholds.schemaVersion,
            mode: .expanded,
            dockSide: .right,
            isMaximized: false,
            lastExpandedFrame: safeFrame,
            preMaximizeFrame: nil,
            tabEdgeRatio: 0.5,
            orderIndex: 0,
            resourceKey: resourceKey
        )
    }

    public static func isValidFiniteRect(_ r: CGRect) -> Bool {
        r.origin.x.isFinite && r.origin.y.isFinite && r.width.isFinite && r.height.isFinite && r.width > 0 && r.height > 0
    }
}

/// Deterministic, side-effect-free state machine enforcing Brief v1 §04 contracts.
public enum SFFloatingStateMachine {
    public enum Event: Equatable {
        case expand
        case minimizeToBubble(center: CGPoint?)
        case minimizeToTab(side: SFDockSide?)
        case toggleMaximize(available: CGRect)
        case commitExpandedFrame(CGRect, within: CGRect)
        case commitBubbleRelease(center: CGPoint, within: CGRect)
        case tabPanEnded(
            lockedAxis: SFTabPanAxis,
            inwardTranslation: CGFloat,
            inwardVelocity: CGFloat,
            verticalCenter: CGFloat,
            within: CGRect
        )
        case cancelGesture
    }

    public struct Outcome: Equatable {
        public let record: SFFloatingWindowRecord
        public let snappedToEdge: Bool
        public let changedMode: Bool
    }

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
        inwardDelta > SFFloatingThresholds.tabPullOutDistance
    }

    public static func shouldFlickExpandTab(inwardVelocity: CGFloat, verticalVelocity: CGFloat) -> Bool {
        inwardVelocity >= SFFloatingThresholds.tabFlickVelocity && abs(inwardVelocity) >= abs(verticalVelocity)
    }

    public static func clampExpanded(_ rect: CGRect, within bounds: CGRect, minSize: CGSize = CGSize(width: SFFloatingThresholds.minWindowWidth, height: SFFloatingThresholds.minWindowHeight)) -> CGRect {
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

    public static func apply(_ event: Event, to current: SFFloatingWindowRecord) -> Outcome {
        var next = current
        switch event {
        case .cancelGesture:
            return Outcome(record: current, snappedToEdge: false, changedMode: false)

        case .expand:
            let changed = next.mode != .expanded
            next.mode = .expanded
            return Outcome(record: next, snappedToEdge: false, changedMode: changed)

        case .minimizeToBubble(let center):
            let changed = next.mode != .bubble
            if let center {
                next.normalizedBubbleCenter = CGPoint(
                    x: center.x.isFinite ? max(0, min(1, center.x)) : next.normalizedBubbleCenter.x,
                    y: center.y.isFinite ? max(0, min(1, center.y)) : next.normalizedBubbleCenter.y
                )
            }
            next.mode = .bubble
            return Outcome(record: next, snappedToEdge: false, changedMode: changed)

        case .minimizeToTab(let side):
            let changed = next.mode != .tab
            if let side { next.dockSide = side }
            next.mode = .tab
            return Outcome(record: next, snappedToEdge: true, changedMode: changed)

        case .toggleMaximize(let available):
            guard next.mode == .expanded else {
                return Outcome(record: current, snappedToEdge: false, changedMode: false)
            }
            if next.isMaximized {
                next.isMaximized = false
                if let pre = next.preMaximizeFrame {
                    next.lastExpandedFrame = clampExpanded(pre, within: available)
                }
                next.preMaximizeFrame = nil
            } else {
                next.preMaximizeFrame = next.lastExpandedFrame
                next.isMaximized = true
                next.lastExpandedFrame = clampExpanded(available.insetBy(dx: 8, dy: 8), within: available)
            }
            return Outcome(record: next, snappedToEdge: false, changedMode: false)

        case .commitExpandedFrame(let frame, let safe):
            let clamped = clampExpanded(frame, within: safe)
            if let side = snapSideIfWithinThreshold(frame: frame, within: safe) {
                next.dockSide = side
                next.mode = .tab
                next.tabEdgeRatio = safe.height > 0 ? max(0, min(1, (clamped.midY - safe.minY) / safe.height)) : 0.5
                return Outcome(record: next, snappedToEdge: true, changedMode: current.mode != .tab)
            }
            if !next.isMaximized {
                next.lastExpandedFrame = clamped
            }
            next.normalizedBubbleCenter = normalizePoint(CGPoint(x: clamped.midX, y: clamped.midY), within: safe)
            return Outcome(record: next, snappedToEdge: false, changedMode: false)

        case .commitBubbleRelease(let center, let safe):
            let half = SFFloatingThresholds.bubbleSize * 0.5
            let bubbleRect = CGRect(x: center.x - half, y: center.y - half, width: SFFloatingThresholds.bubbleSize, height: SFFloatingThresholds.bubbleSize)
            if let side = snapSideIfWithinThreshold(frame: bubbleRect, within: safe) {
                next.dockSide = side
                next.mode = .tab
                next.tabEdgeRatio = safe.height > 0 ? max(0, min(1, (center.y - safe.minY) / safe.height)) : 0.5
                return Outcome(record: next, snappedToEdge: true, changedMode: current.mode != .tab)
            }
            next.mode = .bubble
            next.normalizedBubbleCenter = normalizePoint(center, within: safe)
            return Outcome(record: next, snappedToEdge: false, changedMode: current.mode != .bubble)

        case .tabPanEnded(let lockedAxis, let inwardTranslation, let inwardVelocity, let verticalCenter, let safe):
            guard current.mode == .tab else {
                return Outcome(record: current, snappedToEdge: false, changedMode: false)
            }
            if lockedAxis == .verticalReorder {
                next.tabEdgeRatio = safe.height > 0 ? max(0, min(1, (verticalCenter - safe.minY) / safe.height)) : next.tabEdgeRatio
                return Outcome(record: next, snappedToEdge: false, changedMode: false)
            }
            // Pull-out locked wins and must NEVER simultaneously expand!
            if shouldPullTabToBubble(inwardDelta: inwardTranslation) {
                next.mode = .bubble
                let x = current.dockSide == .left
                    ? safe.minX + inwardTranslation + SFFloatingThresholds.bubbleSize * 0.5
                    : safe.maxX - inwardTranslation - SFFloatingThresholds.bubbleSize * 0.5
                next.normalizedBubbleCenter = normalizePoint(CGPoint(x: x, y: verticalCenter), within: safe)
                return Outcome(record: next, snappedToEdge: false, changedMode: true)
            }
            // Fast inward flick on release expands cleanly.
            if lockedAxis != .horizontalPullOut && shouldFlickExpandTab(inwardVelocity: inwardVelocity, verticalVelocity: 0) {
                next.mode = .expanded
                return Outcome(record: next, snappedToEdge: false, changedMode: true)
            }
            return Outcome(record: current, snappedToEdge: false, changedMode: false)
        }
    }
}

/// Computes non-overlapping same-side edge tab positions, folding excess tabs into a group pill.
public enum SFFloatingTabLayout {
    public struct TabSlot: Equatable {
        public let index: Int
        public let frame: CGRect
    }

    public struct Result: Equatable {
        public let slots: [TabSlot]
        public let overflowGroupFrame: CGRect?
        public let overflowIndices: [Int]
    }

    public static func layout(
        count: Int,
        side: SFDockSide,
        within usableRange: CGRect,
        itemHeight: CGFloat = SFFloatingThresholds.minTouchTarget,
        spacing: CGFloat = SFFloatingThresholds.tabSpacing
    ) -> Result {
        guard count > 0, usableRange.height >= itemHeight else {
            return Result(slots: [], overflowGroupFrame: nil, overflowIndices: Array(0..<max(0, count)))
        }
        let step = itemHeight + spacing
        let maxVisible = max(1, Int(floor((usableRange.height + spacing) / step)))
        let width = SFFloatingThresholds.minTouchTarget
        let x = side == .left ? usableRange.minX : usableRange.maxX - width

        if count <= maxVisible {
            let totalH = CGFloat(count) * itemHeight + CGFloat(count - 1) * spacing
            let startY = usableRange.midY - totalH * 0.5
            let slots = (0..<count).map { i in
                TabSlot(index: i, frame: CGRect(x: x, y: startY + CGFloat(i) * step, width: width, height: itemHeight))
            }
            return Result(slots: slots, overflowGroupFrame: nil, overflowIndices: [])
        }

        let visibleCount = max(0, maxVisible - 1)
        let totalSlots = visibleCount + 1
        let totalH = CGFloat(totalSlots) * itemHeight + CGFloat(max(0, totalSlots - 1)) * spacing
        let startY = usableRange.midY - totalH * 0.5
        let slots = (0..<visibleCount).map { i in
            TabSlot(index: i, frame: CGRect(x: x, y: startY + CGFloat(i) * step, width: width, height: itemHeight))
        }
        let overflowFrame = CGRect(x: x, y: startY + CGFloat(visibleCount) * step, width: width, height: itemHeight)
        return Result(slots: slots, overflowGroupFrame: overflowFrame, overflowIndices: Array(visibleCount..<count))
    }
}
