import UIKit
import SFModel
import SFUIKitDesign

extension Notification.Name {
    /// Posted whenever brush layout, bar group visibility, bar reset, or 4-slot quick actions change.
    static let sfBrushControlConfigDidChange = Notification.Name("sf.brushControl.configDidChange")
}

/// Active brush control layout (one visible at a time, sharing brush state & 4-slot config).
enum SFBrushControlLayout: String, CaseIterable {
    case quarterWheel
    case floatingBar

    var displayName: String {
        switch self {
        case .quarterWheel: return "四分之一圆盘"
        case .floatingBar: return "悬浮玻璃栏"
        }
    }
}

/// Six candidate actions available for the 4 quick-action slots shared by both brush layouts.
enum SFBrushQuickAction: String, CaseIterable, Codable {
    case formulaLibrary
    case geogebra
    case calculator
    case aiTutor
    case scratchpad
    case excalidraw

    static let defaultSlots: [SFBrushQuickAction] = [
        .formulaLibrary,
        .geogebra,
        .calculator,
        .aiTutor
    ]

    var displayName: String {
        switch self {
        case .formulaLibrary: return "公式速查库"
        case .geogebra: return "GeoGebra"
        case .calculator: return "科学计算器"
        case .aiTutor: return "AI 助教"
        case .scratchpad: return "随堂草稿纸"
        case .excalidraw: return "Excalidraw 素材库"
        }
    }

    var shortLabel: String {
        switch self {
        case .formulaLibrary: return "公式库"
        case .geogebra: return "GeoGebra"
        case .calculator: return "计算器"
        case .aiTutor: return "AI 助教"
        case .scratchpad: return "草稿纸"
        case .excalidraw: return "素材库"
        }
    }

    var sfSymbolName: String {
        switch self {
        case .formulaLibrary: return "sum"
        case .geogebra: return "point.3.connected.trianglepath.dotted"
        case .calculator: return "plus.slash.minus"
        case .aiTutor: return "sparkles"
        case .scratchpad: return "note.text"
        case .excalidraw: return "square.on.circle"
        }
    }

    var windowKind: SFFloatingWindowKind {
        switch self {
        case .formulaLibrary: return .formulaLibrary
        case .geogebra: return .geogebra
        case .calculator: return .calculator
        case .aiTutor: return .aiTutor
        case .scratchpad: return .scratchpad
        case .excalidraw: return .excalidraw
        }
    }
}

/// Shared width preset scale decoupled from continuous `brush.width` values.
enum SFBrushWidthScale {
    /// Graphic stroke widths (pt) for the 5 tapered arc/bar segments.
    static let graphicWidths: [CGFloat] = [2.0, 3.2, 4.6, 6.2, 8.0]

    static let penSteps: [Float] = [1, 2, 4, 8, 20]
    static let highlighterSteps: [Float] = [8, 12, 18, 26, 36]
    static let precisionEraserSteps: [Float] = [6, 12, 20, 32, 48]

    static func steps(for tool: SFToolType) -> [Float] {
        switch tool {
        case .highlighter: return highlighterSteps
        case .eraser: return precisionEraserSteps
        default: return penSteps
        }
    }

    static func range(for tool: SFToolType) -> (Float, Float) {
        let s = steps(for: tool)
        return (s.first ?? 1, s.last ?? 20)
    }

    static func value(at index: Int, tool: SFToolType) -> Float {
        let s = steps(for: tool)
        let clamped = max(0, min(s.count - 1, index))
        return s[clamped]
    }

    /// Read-only lookup for displaying the nearest active segment without quantizing `brush.width`.
    static func nearestStepIndex(for width: Float, tool: SFToolType) -> Int {
        let s = steps(for: tool)
        guard !s.isEmpty else { return 0 }
        var bestIdx = 0
        var bestDist = abs(width - s[0])
        for i in 1..<s.count {
            let d = abs(width - s[i])
            if d < bestDist {
                bestDist = d
                bestIdx = i
            }
        }
        return bestIdx
    }
}

/// Centralized UserDefaults persistence for brush layout, bar toggles, bar position, and 4 quick slots.
enum SFBrushControlPreferences {
    static let layoutKey = "sf.brushControl.layout"
    static let barShowQuickKey = "sf.brushControl.bar.showQuickActions"
    static let barShowPinSettingsKey = "sf.brushControl.bar.showPinAndSettings"
    static let quickSlotsKey = "sf.brushControl.quickSlots"
    static let pinnedKey = "sf.brushWheel.pinned"
    static let customPaletteKey = "sf.custom.inkPalette"
    static let barCenterPrefix = "sf.brushBar.center."

    static func layout(defaults: UserDefaults = .standard) -> SFBrushControlLayout {
        guard let raw = defaults.string(forKey: layoutKey),
              let val = SFBrushControlLayout(rawValue: raw) else {
            return .quarterWheel
        }
        return val
    }

    static func setLayout(_ layout: SFBrushControlLayout, defaults: UserDefaults = .standard) {
        defaults.set(layout.rawValue, forKey: layoutKey)
        NotificationCenter.default.post(name: .sfBrushControlConfigDidChange, object: nil)
    }

    static func barShowsQuickActions(defaults: UserDefaults = .standard) -> Bool {
        if defaults.object(forKey: barShowQuickKey) == nil { return true }
        return defaults.bool(forKey: barShowQuickKey)
    }

    static func setBarShowsQuickActions(_ show: Bool, defaults: UserDefaults = .standard) {
        defaults.set(show, forKey: barShowQuickKey)
        NotificationCenter.default.post(name: .sfBrushControlConfigDidChange, object: nil)
    }

    static func barShowsPinAndSettings(defaults: UserDefaults = .standard) -> Bool {
        if defaults.object(forKey: barShowPinSettingsKey) == nil { return true }
        return defaults.bool(forKey: barShowPinSettingsKey)
    }

    static func setBarShowsPinAndSettings(_ show: Bool, defaults: UserDefaults = .standard) {
        defaults.set(show, forKey: barShowPinSettingsKey)
        NotificationCenter.default.post(name: .sfBrushControlConfigDidChange, object: nil)
    }

    /// Loads 4 unique valid actions, repairing missing/duplicate/unknown entries from unused defaults.
    static func quickSlots(defaults: UserDefaults = .standard) -> [SFBrushQuickAction] {
        let raw = defaults.stringArray(forKey: quickSlotsKey) ?? []
        return sanitizeQuickSlots(raw)
    }

    static func sanitizeQuickSlots(_ rawIDs: [String]) -> [SFBrushQuickAction] {
        var result: [SFBrushQuickAction?] = Array(repeating: nil, count: 4)
        var used = Set<SFBrushQuickAction>()
        for i in 0..<min(4, rawIDs.count) {
            if let action = SFBrushQuickAction(rawValue: rawIDs[i]), !used.contains(action) {
                result[i] = action
                used.insert(action)
            }
        }
        let fallbackPool = SFBrushQuickAction.defaultSlots + SFBrushQuickAction.allCases.filter { !SFBrushQuickAction.defaultSlots.contains($0) }
        var poolIdx = 0
        for i in 0..<4 where result[i] == nil {
            while poolIdx < fallbackPool.count && used.contains(fallbackPool[poolIdx]) {
                poolIdx += 1
            }
            if poolIdx < fallbackPool.count {
                let picked = fallbackPool[poolIdx]
                result[i] = picked
                used.insert(picked)
                poolIdx += 1
            }
        }
        return result.compactMap { $0 }
    }

    /// Sets `slotIndex` to `action`, swapping with the other slot if already occupied.
    @discardableResult
    static func setQuickSlot(_ slotIndex: Int, to action: SFBrushQuickAction, defaults: UserDefaults = .standard) -> [SFBrushQuickAction] {
        var slots = quickSlots(defaults: defaults)
        guard slots.indices.contains(slotIndex) else { return slots }
        if slots[slotIndex] == action { return slots }
        if let existing = slots.firstIndex(of: action) {
            slots.swapAt(slotIndex, existing)
        } else {
            slots[slotIndex] = action
        }
        defaults.set(slots.map(\.rawValue), forKey: quickSlotsKey)
        NotificationCenter.default.post(name: .sfBrushControlConfigDidChange, object: nil)
        return slots
    }

    static func resetQuickSlots(defaults: UserDefaults = .standard) {
        defaults.set(SFBrushQuickAction.defaultSlots.map(\.rawValue), forKey: quickSlotsKey)
        NotificationCenter.default.post(name: .sfBrushControlConfigDidChange, object: nil)
    }

    static func loadBarNormalizedCenter(workspaceId: String, defaults: UserDefaults = .standard) -> CGPoint? {
        guard let arr = defaults.array(forKey: barCenterPrefix + workspaceId) as? [Double],
              arr.count == 2,
              arr[0].isFinite, arr[1].isFinite else {
            return nil
        }
        return CGPoint(x: max(0, min(1, arr[0])), y: max(0, min(1, arr[1])))
    }

    static func saveBarNormalizedCenter(_ point: CGPoint, workspaceId: String, defaults: UserDefaults = .standard) {
        guard point.x.isFinite, point.y.isFinite else { return }
        let clamped = [Double(max(0, min(1, point.x))), Double(max(0, min(1, point.y)))]
        defaults.set(clamped, forKey: barCenterPrefix + workspaceId)
    }

    static func resetBarPosition(workspaceId: String, defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: barCenterPrefix + workspaceId)
        NotificationCenter.default.post(name: .sfBrushControlConfigDidChange, object: nil)
    }
}

/// Locked geometry and polar hit-testing for the 224pt 4-layer bottom-left quarter-disc wheel (Brief v2 §01–§03).
enum SFBrushWheelGeometry {
    static let discRadius: CGFloat = 224
    static let outerRadius: CGFloat = 192
    static let outerDiameter: CGFloat = 30
    static let inkCoreDiameter: CGFloat = 22
    static let outerIconSize: CGFloat = 15
    static let outerNominalHitRadius: CGFloat = 18 // 36×36 nominal

    static let arcRadius: CGFloat = 160 // exact (177 + 143) / 2
    static let arcBandMin: CGFloat = 145
    static let arcBandMax: CGFloat = 175
    static let arcMinAngleDeg: CGFloat = 8.0
    static let arcMaxAngleDeg: CGFloat = 82.0

    static let innerRadius: CGFloat = 127
    static let innerDiameter: CGFloat = 32
    static let innerIconSize: CGFloat = 16
    static let innerNominalHitRadius: CGFloat = 22 // 44×44 nominal

    static let previewClearRadius: CGFloat = 111
    static let previewOpticalCenterOffset = CGPoint(x: 48, y: 48) // (48, H - 48)

    static let collapsedBubbleSize: CGFloat = 44
    static let collapsedEdgeInset: CGFloat = 16

    struct ArcSegment: Equatable {
        let index: Int
        let startDeg: CGFloat
        let endDeg: CGFloat
        let strokeWidth: CGFloat

        var centerDeg: CGFloat { (startDeg + endDeg) * 0.5 }
        var radialClearance: CGFloat { 17.0 - strokeWidth * 0.5 }
    }

    static let arcSegments: [ArcSegment] = [
        ArcSegment(index: 0, startDeg: 8.0, endDeg: 19.2, strokeWidth: 2.0),
        ArcSegment(index: 1, startDeg: 23.7, endDeg: 34.9, strokeWidth: 3.2),
        ArcSegment(index: 2, startDeg: 39.4, endDeg: 50.6, strokeWidth: 4.6),
        ArcSegment(index: 3, startDeg: 55.1, endDeg: 66.3, strokeWidth: 6.2),
        ArcSegment(index: 4, startDeg: 70.8, endDeg: 82.0, strokeWidth: 8.0)
    ]

    /// Exact switching midpoints between adjacent arc segments.
    static let arcMidpointsDeg: [CGFloat] = [21.45, 37.15, 52.85, 68.55]
    static let arcHysteresisDeg: CGFloat = 1.0

    /// 8 outer angles from a single loop: `6° + i * 78° / 7`.
    static let outerAnglesDeg: [CGFloat] = (0..<8).map { CGFloat(6.0) + CGFloat($0) * (78.0 / 7.0) }
    static let eraserModeAnglesDeg: [CGFloat] = [28.0, 62.0]
    static let innerActionAnglesDeg: [CGFloat] = [12.0, 34.0, 56.0, 78.0]

    static func polarPoint(radius: CGFloat, angleDeg: CGFloat, height: CGFloat) -> CGPoint {
        let rad = angleDeg * .pi / 180.0
        return CGPoint(x: radius * cos(rad), y: height - radius * sin(rad))
    }

    static func polarCoords(point: CGPoint, height: CGFloat) -> (radius: CGFloat, angleDeg: CGFloat) {
        let dx = point.x
        let dy = height - point.y
        let r = hypot(dx, dy)
        let deg = atan2(dy, dx) * 180.0 / .pi
        return (r, deg)
    }

    static func isInsideQuarterDisc(_ point: CGPoint, height: CGFloat) -> Bool {
        let dx = point.x
        let dy = height - point.y
        return dx >= 0 && dx <= discRadius && dy >= 0 && dy <= discRadius && hypot(dx, dy) <= discRadius
    }

    static func isInsideArcBand(_ point: CGPoint, height: CGFloat) -> Bool {
        let (r, deg) = polarCoords(point: point, height: height)
        return r >= arcBandMin && r <= arcBandMax && deg >= arcMinAngleDeg && deg <= arcMaxAngleDeg
    }

    /// Maps angle in degrees to step index `0...4`, applying `hysteresisDeg` around midpoints while dragging.
    static func arcStepIndex(forAngleDeg angleDeg: CGFloat, currentStep: Int? = nil, hysteresisDeg: CGFloat = arcHysteresisDeg) -> Int {
        let deg = max(arcMinAngleDeg, min(arcMaxAngleDeg, angleDeg))
        var raw = 0
        for (i, mid) in arcMidpointsDeg.enumerated() {
            if deg >= mid { raw = i + 1 }
        }
        guard let cur = currentStep, (0..<5).contains(cur), hysteresisDeg > 0 else {
            return raw
        }
        if raw == cur { return cur }
        if raw > cur {
            let boundary = arcMidpointsDeg[cur] + hysteresisDeg
            return deg >= boundary ? raw : cur
        } else {
            let boundary = arcMidpointsDeg[cur - 1] - hysteresisDeg
            return deg <= boundary ? raw : cur
        }
    }

    enum HitTarget: Equatable {
        case thicknessArc
        case pin
        case settings
        case color(Int) // 0...5
        case eraserMode(Int) // 0 = stroke, 1 = precision
        case quickAction(Int) // 0...3
    }

    /// Unified polar hit arbitration: thickness band wins inside `145...175 && 8°...82°`;
    /// outside picks the nearest valid button center within nominal hit radius.
    static func hitTarget(
        at point: CGPoint,
        height: CGFloat,
        isEraser: Bool,
        eraserMode: UInt8
    ) -> HitTarget? {
        guard isInsideQuarterDisc(point, height: height) else { return nil }
        let arcEnabled = !isEraser || eraserMode != 0
        if arcEnabled && isInsideArcBand(point, height: height) {
            return .thicknessArc
        }
        var candidates: [(HitTarget, CGPoint, CGFloat)] = []
        candidates.append((.pin, polarPoint(radius: outerRadius, angleDeg: outerAnglesDeg[0], height: height), outerNominalHitRadius))
        candidates.append((.settings, polarPoint(radius: outerRadius, angleDeg: outerAnglesDeg[7], height: height), outerNominalHitRadius))
        if isEraser {
            candidates.append((.eraserMode(0), polarPoint(radius: outerRadius, angleDeg: eraserModeAnglesDeg[0], height: height), 28))
            candidates.append((.eraserMode(1), polarPoint(radius: outerRadius, angleDeg: eraserModeAnglesDeg[1], height: height), 28))
        } else {
            for i in 0..<6 {
                candidates.append((.color(i), polarPoint(radius: outerRadius, angleDeg: outerAnglesDeg[i + 1], height: height), outerNominalHitRadius))
            }
        }
        for i in 0..<4 {
            candidates.append((.quickAction(i), polarPoint(radius: innerRadius, angleDeg: innerActionAnglesDeg[i], height: height), innerNominalHitRadius))
        }
        var best: (HitTarget, CGFloat)?
        for (target, center, maxDist) in candidates {
            let d = hypot(point.x - center.x, point.y - center.y)
            if d <= maxDist {
                if best == nil || d < best!.1 {
                    best = (target, d)
                }
            }
        }
        return best?.0
    }
}

/// Locked geometry and normalization helpers for the movable 52pt capsule floating glass bar (Brief v2 §05).
enum SFBrushBarGeometry {
    static let barHeight: CGFloat = 52
    static let cornerRadius: CGFloat = 26
    static let defaultBottomMargin: CGFloat = 20
    static let sidePadding: CGFloat = 12
    static let groupGap: CGFloat = 16
    static let separatorWidth: CGFloat = 0.5
    static let separatorHeight: CGFloat = 22

    static let groupAWidth: CGFloat = 216
    static let groupBWidth: CGFloat = 196
    static let groupCWidth: CGFloat = 176
    static let groupDWidth: CGFloat = 88

    static let borderGrabInset: CGFloat = 6.0
    static let longPressDuration: TimeInterval = 0.30
    static let longPressMovementTolerance: CGFloat = 8.0

    static let segmentSlotWidth: CGFloat = 28
    static let segmentTotalLength: CGFloat = 22
    static let segmentVisibleGap: CGFloat = 6
    static let readoutWidth: CGFloat = 56

    static func separatorCount(showQuick: Bool, showPinSettings: Bool) -> Int {
        let visibleGroups = 2 + (showQuick ? 1 : 0) + (showPinSettings ? 1 : 0)
        return max(0, visibleGroups - 1)
    }

    static func naturalWidth(showQuick: Bool, showPinSettings: Bool) -> CGFloat {
        var total = sidePadding * 2 + groupAWidth + groupBWidth
        if showQuick { total += groupCWidth }
        if showPinSettings { total += groupDWidth }
        total += CGFloat(separatorCount(showQuick: showQuick, showPinSettings: showPinSettings)) * groupGap
        return total
    }

    /// True if `point` lies within `inset` pt of the capsule's rounded outer perimeter.
    static func isPointOnCapsuleBorder(_ point: CGPoint, size: CGSize, inset: CGFloat = borderGrabInset) -> Bool {
        guard size.width > 0, size.height > 0 else { return false }
        let r = min(size.width, size.height) * 0.5
        let clampedX = max(r, min(size.width - r, point.x))
        let distFromSpine = hypot(point.x - clampedX, point.y - size.height * 0.5)
        return distFromSpine <= r + 1.0 && distFromSpine >= max(0, r - inset)
    }

    static func defaultCenter(barSize: CGSize, within safe: CGRect) -> CGPoint {
        let raw = CGPoint(x: safe.midX, y: safe.maxY - defaultBottomMargin - barSize.height * 0.5)
        return clampCenter(raw, barSize: barSize, within: safe)
    }

    static func clampCenter(_ center: CGPoint, barSize: CGSize, within safe: CGRect) -> CGPoint {
        let pad: CGFloat = 4
        let halfW = min(barSize.width * 0.5, max(0, safe.width * 0.5 - pad))
        let halfH = min(barSize.height * 0.5, max(0, safe.height * 0.5 - pad))
        let minX = safe.minX + pad + halfW
        let maxX = max(minX, safe.maxX - pad - halfW)
        let minY = safe.minY + pad + halfH
        let maxY = max(minY, safe.maxY - pad - halfH)
        let cx = center.x.isFinite ? center.x : safe.midX
        let cy = center.y.isFinite ? center.y : safe.maxY - defaultBottomMargin - halfH
        return CGPoint(
            x: min(maxX, max(minX, cx)),
            y: min(maxY, max(minY, cy))
        )
    }

    static func normalizeCenter(_ center: CGPoint, barSize: CGSize, within safe: CGRect) -> CGPoint {
        let pad: CGFloat = 4
        let halfW = min(barSize.width * 0.5, max(0, safe.width * 0.5 - pad))
        let halfH = min(barSize.height * 0.5, max(0, safe.height * 0.5 - pad))
        let minX = safe.minX + pad + halfW
        let maxX = safe.maxX - pad - halfW
        let minY = safe.minY + pad + halfH
        let maxY = safe.maxY - pad - halfH
        let spanX = maxX - minX
        let spanY = maxY - minY
        let nx = spanX > 0.001 && center.x.isFinite ? max(0, min(1, (center.x - minX) / spanX)) : 0.5
        let ny = spanY > 0.001 && center.y.isFinite ? max(0, min(1, (center.y - minY) / spanY)) : 0.5
        return CGPoint(x: nx, y: ny)
    }

    static func denormalizeCenter(_ normalized: CGPoint, barSize: CGSize, within safe: CGRect) -> CGPoint {
        let pad: CGFloat = 4
        let halfW = min(barSize.width * 0.5, max(0, safe.width * 0.5 - pad))
        let halfH = min(barSize.height * 0.5, max(0, safe.height * 0.5 - pad))
        let minX = safe.minX + pad + halfW
        let maxX = max(minX, safe.maxX - pad - halfW)
        let minY = safe.minY + pad + halfH
        let maxY = max(minY, safe.maxY - pad - halfH)
        let nx = normalized.x.isFinite ? max(0, min(1, normalized.x)) : 0.5
        let ny = normalized.y.isFinite ? max(0, min(1, normalized.y)) : 0.5
        return CGPoint(
            x: minX + nx * (maxX - minX),
            y: minY + ny * (maxY - minY)
        )
    }
}
