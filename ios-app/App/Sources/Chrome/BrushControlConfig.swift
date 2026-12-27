import UIKit
import SFModel
import SFUIKitDesign

extension Notification.Name {
    /// Posted whenever brush layout, bar group visibility, bar reset, or 4-slot quick actions change.
    static let sfBrushControlConfigDidChange = Notification.Name("sf.brushControl.configDidChange")
    /// Posted whenever the global 6-slot ink palette is saved.
    static let sfInkPaletteDidChange = Notification.Name("sf.inkPalette.didChange")
}

/// Stable-identity slot in the global 6-color ink palette (V9 §13).
struct SFInkPaletteSlot: Equatable, Codable {
    let id: String
    var colorARGB: UInt32

    init(id: String = UUID().uuidString, colorARGB: UInt32) {
        self.id = id
        self.colorARGB = 0xFF000000 | (colorARGB & 0x00FFFFFF)
    }
}

struct SFInkPaletteCommitResult: Equatable {
    let version: Int
    let oldSlots: [SFInkPaletteSlot]
    let newSlots: [SFInkPaletteSlot]
    let didResetDefaults: Bool
}

/// Centralized manager for the global 6-slot ink palette (`sf.custom.inkPalette`).
/// Preserves legacy `[UInt32]` compatibility while storing stable slot IDs & version numbers.
enum SFInkPaletteStore {
    static let paletteKey = SFBrushControlPreferences.customPaletteKey
    static let slotIDsKey = "sf.custom.inkPalette.slotIDs"
    static let versionKey = "sf.custom.inkPalette.version"
    static let slotCount = 6

    enum SaveError: Error, LocalizedError {
        case versionConflict

        var errorDescription: String? {
            "色板已在其他窗口更新，请重新打开后再保存。"
        }
    }

    static var defaultColors: [UInt32] {
        Array(SFDesignTokens.inkPalette.prefix(slotCount))
    }

    static func defaultSlots() -> [SFInkPaletteSlot] {
        defaultColors.enumerated().map { idx, argb in
            SFInkPaletteSlot(id: "default-slot-\(idx)", colorARGB: argb)
        }
    }

    static func version(defaults: UserDefaults = .standard) -> Int {
        defaults.integer(forKey: versionKey)
    }

    /// Loads 6 palette slots preserving valid colors and order (including legitimate duplicates).
    static func loadSlots(defaults: UserDefaults = .standard) -> [SFInkPaletteSlot] {
        let defs = defaultColors
        let rawObj = defaults.array(forKey: paletteKey)
        let savedIDs = defaults.stringArray(forKey: slotIDsKey) ?? []
        var usedIDs = Set<String>()
        var slots: [SFInkPaletteSlot] = []
        slots.reserveCapacity(slotCount)

        for i in 0..<slotCount {
            let fallbackColor = defs.indices.contains(i) ? defs[i] : 0xFF0F172A
            let color: UInt32
            if let rawObj, rawObj.indices.contains(i), let num = rawObj[i] as? NSNumber {
                color = 0xFF000000 | (num.uint32Value & 0x00FFFFFF)
            } else {
                color = fallbackColor
            }
            let rawID = savedIDs.indices.contains(i) ? savedIDs[i].trimmingCharacters(in: .whitespacesAndNewlines) : ""
            let id: String
            if !rawID.isEmpty && !usedIDs.contains(rawID) {
                id = rawID
            } else {
                id = "default-slot-\(i)"
            }
            usedIDs.insert(id)
            slots.append(SFInkPaletteSlot(id: id, colorARGB: color))
        }
        return slots
    }

    static func loadColors(defaults: UserDefaults = .standard) -> [UInt32] {
        loadSlots(defaults: defaults).map(\.colorARGB)
    }

    /// Atomically commits all 6 slots if `expectedVersion` matches the stored version.
    @discardableResult
    static func commit(
        slots: [SFInkPaletteSlot],
        expectedVersion: Int? = nil,
        didResetDefaults: Bool = false,
        defaults: UserDefaults = .standard
    ) throws -> SFInkPaletteCommitResult {
        let currentVersion = version(defaults: defaults)
        if let expectedVersion, expectedVersion != currentVersion {
            throw SaveError.versionConflict
        }
        let oldSlots = loadSlots(defaults: defaults)
        let normalized = sanitize(slots)
        let nextVersion = currentVersion + 1
        defaults.set(normalized.map { NSNumber(value: $0.colorARGB) }, forKey: paletteKey)
        defaults.set(normalized.map(\.id), forKey: slotIDsKey)
        defaults.set(nextVersion, forKey: versionKey)
        let result = SFInkPaletteCommitResult(
            version: nextVersion,
            oldSlots: oldSlots,
            newSlots: normalized,
            didResetDefaults: didResetDefaults
        )
        NotificationCenter.default.post(name: .sfInkPaletteDidChange, object: result)
        return result
    }

    static func sanitize(_ slots: [SFInkPaletteSlot]) -> [SFInkPaletteSlot] {
        let defs = defaultColors
        var usedIDs = Set<String>()
        var out: [SFInkPaletteSlot] = []
        for i in 0..<slotCount {
            if slots.indices.contains(i) {
                var candidate = slots[i]
                let id = (!candidate.id.isEmpty && !usedIDs.contains(candidate.id)) ? candidate.id : UUID().uuidString
                usedIDs.insert(id)
                candidate = SFInkPaletteSlot(id: id, colorARGB: candidate.colorARGB)
                out.append(candidate)
            } else {
                let fallbackColor = defs.indices.contains(i) ? defs[i] : 0xFF0F172A
                var id = "default-slot-\(i)"
                if usedIDs.contains(id) { id = UUID().uuidString }
                usedIDs.insert(id)
                out.append(SFInkPaletteSlot(id: id, colorARGB: fallbackColor))
            }
        }
        return out
    }

    static func reorder(_ slots: [SFInkPaletteSlot], from: Int, to: Int) -> [SFInkPaletteSlot] {
        guard slots.indices.contains(from), slots.indices.contains(to), from != to else { return slots }
        var copy = slots
        let moved = copy.remove(at: from)
        copy.insert(moved, at: to)
        return copy
    }

    static func resolveActiveColorAfterCommit(
        previousColor: UInt32,
        previousSlotID: String?,
        oldSlots: [SFInkPaletteSlot],
        newSlots: [SFInkPaletteSlot],
        didResetDefaults: Bool
    ) -> (color: UInt32, slotID: String?) {
        let normalizedPrev = 0xFF000000 | (previousColor & 0x00FFFFFF)
        if didResetDefaults {
            if let existing = newSlots.first(where: { $0.colorARGB == normalizedPrev }) {
                return (existing.colorARGB, existing.id)
            }
            if let sid = previousSlotID,
               let oldIdx = oldSlots.firstIndex(where: { $0.id == sid }),
               newSlots.indices.contains(oldIdx) {
                return (newSlots[oldIdx].colorARGB, newSlots[oldIdx].id)
            }
            return (normalizedPrev, nil)
        }
        if let sid = previousSlotID,
           let match = newSlots.first(where: { $0.id == sid }) {
            return (match.colorARGB, match.id)
        }
        if let sid = previousSlotID,
           let oldIdx = oldSlots.firstIndex(where: { $0.id == sid }),
           newSlots.indices.contains(oldIdx) {
            return (newSlots[oldIdx].colorARGB, newSlots[oldIdx].id)
        }
        return (normalizedPrev, nil)
    }

    static func color(from argb: UInt32) -> UIColor {
        SFDesignTokens.uiColor(argb: argb, forceOpaque: true)
    }

    static func argb(from color: UIColor, traitCollection: UITraitCollection = .current) -> UInt32? {
        SFDesignTokens.argb(from: color, traitCollection: traitCollection, forceOpaque: true)
    }

    static func components(of argb: UInt32) -> (r: Int, g: Int, b: Int) {
        (Int((argb >> 16) & 0xFF), Int((argb >> 8) & 0xFF), Int(argb & 0xFF))
    }

    static func makeARGB(r: Int, g: Int, b: Int) -> UInt32? {
        guard (0...255).contains(r), (0...255).contains(g), (0...255).contains(b) else { return nil }
        return 0xFF000000 | (UInt32(r) << 16) | (UInt32(g) << 8) | UInt32(b)
    }

    static func formatHex(_ argb: UInt32) -> String {
        String(format: "#%06X", argb & 0x00FFFFFF)
    }

    static func parseHex(_ text: String) -> UInt32? {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("#") {
            trimmed.removeFirst()
        }
        guard trimmed.count == 6,
              trimmed.allSatisfy({ $0.isASCII && ($0.isNumber || ("a"..."f").contains($0.lowercased())) }),
              let value = UInt32(trimmed, radix: 16) else {
            return nil
        }
        return 0xFF000000 | value
    }

    static func parseRGBComponent(_ text: String) -> Int? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.allSatisfy({ $0.isASCII && $0.isNumber }),
              let value = Int(trimmed),
              (0...255).contains(value) else {
            return nil
        }
        return value
    }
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
    static let precisionEraserSteps: [Float] = [8, 16, 26, 40, 56]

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
    static let barDockSidePrefix = "sf.brushBar.dockSide."
    static let barOrientationPrefix = "sf.brushBar.orientation."
    static let barEdgeSnapEnabledKey = "sf.brushBar.edgeSnapEnabled"

    static func loadBarOrientation(workspaceId: String, defaults: UserDefaults = .standard) -> SFBrushBarOrientation {
        if let raw = defaults.string(forKey: barOrientationPrefix + workspaceId),
           let value = SFBrushBarOrientation(rawValue: raw) { return value }
        return loadBarDockSide(workspaceId: workspaceId, defaults: defaults).isVertical ? .vertical : .horizontal
    }

    static func saveBarOrientation(_ value: SFBrushBarOrientation, workspaceId: String, defaults: UserDefaults = .standard) {
        defaults.set(value.rawValue, forKey: barOrientationPrefix + workspaceId)
    }

    static var edgeSnapEnabled: Bool {
        get { UserDefaults.standard.object(forKey: barEdgeSnapEnabledKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: barEdgeSnapEnabledKey) }
    }

    static let barVerticalRatioPrefix = "sf.brushBar.verticalRatio."
    static let wheelScaleKey = "sf.brushWheel.scalePercent"
    static let minScalePercent = 80
    static let maxScalePercent = 130
    static let scaleStepPercent = 5
    static let defaultScalePercent = 100

    static func sanitizeScalePercent(_ raw: Int) -> Int {
        let clamped = max(minScalePercent, min(maxScalePercent, raw))
        let steps = ((Double(clamped - minScalePercent)) / Double(scaleStepPercent)).rounded()
        return min(maxScalePercent, max(minScalePercent, minScalePercent + Int(steps) * scaleStepPercent))
    }

    static func wheelScalePercent(defaults: UserDefaults = .standard) -> Int {
        guard let obj = defaults.object(forKey: wheelScaleKey) as? NSNumber else { return defaultScalePercent }
        let value = obj.doubleValue
        guard value.isFinite else { return defaultScalePercent }
        return sanitizeScalePercent(Int(value.rounded()))
    }

    static func setWheelScalePercent(_ percent: Int, defaults: UserDefaults = .standard) {
        defaults.set(sanitizeScalePercent(percent), forKey: wheelScaleKey)
        NotificationCenter.default.post(name: .sfBrushControlConfigDidChange, object: nil)
    }

    static func resetWheelScale(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: wheelScaleKey)
        NotificationCenter.default.post(name: .sfBrushControlConfigDidChange, object: nil)
    }

    static func loadBarDockSide(workspaceId: String, defaults: UserDefaults = .standard) -> SFBrushBarDockSide {
        guard let raw = defaults.string(forKey: barDockSidePrefix + workspaceId),
              let side = SFBrushBarDockSide(rawValue: raw) else { return .none }
        return side
    }

    static func saveBarDockSide(_ side: SFBrushBarDockSide, workspaceId: String, defaults: UserDefaults = .standard) {
        defaults.set(side.rawValue, forKey: barDockSidePrefix + workspaceId)
    }

    static func loadBarVerticalRatio(workspaceId: String, defaults: UserDefaults = .standard) -> CGFloat? {
        guard let num = defaults.object(forKey: barVerticalRatioPrefix + workspaceId) as? NSNumber else { return nil }
        let v = CGFloat(num.doubleValue)
        return v.isFinite ? max(0, min(1, v)) : nil
    }

    static func saveBarVerticalRatio(_ ratio: CGFloat, workspaceId: String, defaults: UserDefaults = .standard) {
        let clamped = ratio.isFinite ? max(0, min(1, ratio)) : 0.5
        defaults.set(Double(clamped), forKey: barVerticalRatioPrefix + workspaceId)
    }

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
        defaults.removeObject(forKey: barOrientationPrefix + workspaceId)
        defaults.removeObject(forKey: barDockSidePrefix + workspaceId)
        defaults.removeObject(forKey: barVerticalRatioPrefix + workspaceId)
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
    static let eraserModeAnglesDeg: [CGFloat] = [24.0, 46.0]
    static let eraserClearAngleDeg: CGFloat = 68.0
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
        case clearCurrentPage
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
            candidates.append((.eraserMode(0), polarPoint(radius: outerRadius, angleDeg: eraserModeAnglesDeg[0], height: height), 26))
            candidates.append((.eraserMode(1), polarPoint(radius: outerRadius, angleDeg: eraserModeAnglesDeg[1], height: height), 26))
            candidates.append((.clearCurrentPage, polarPoint(radius: outerRadius, angleDeg: eraserClearAngleDeg, height: height), outerNominalHitRadius))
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

enum SFBrushBarOrientation: String, Codable { case horizontal, vertical }

struct SFBrushBarSnapResult: Equatable {
    enum Edge: Hashable { case left, right, top, bottom }
    var center: CGPoint
    var snappedEdges: Set<Edge> = []
}

/// Legacy position for workspaces saved before free rotation.
enum SFBrushBarDockSide: String, Codable {
    case none
    case left
    case right

    var isVertical: Bool { self != .none }
}

/// Locked geometry and normalization helpers for the movable 52pt capsule floating glass bar (Brief v2 §05 + V10 §15.3).
enum SFBrushBarGeometry {
    static let barHeight: CGFloat = 52
    static let cornerRadius: CGFloat = 26
    static let defaultBottomMargin: CGFloat = 20
    static let edgeMargin: CGFloat = 12
    static let edgeSnapThreshold: CGFloat = 44
    static let centerAlignThreshold: CGFloat = 28
    static let twistSnapThresholdDegrees: CGFloat = 30
    static let twistMaxPreviewDegrees: CGFloat = 65

    static func magneticSnapCenter(_ point: CGPoint, barSize: CGSize, within safe: CGRect,
                                   snapThreshold: CGFloat = edgeSnapThreshold,
                                   edgeSnapEnabled: Bool = true) -> SFBrushBarSnapResult {
        var result = SFBrushBarSnapResult(center: clampCenter(point, barSize: barSize, within: safe))
        guard edgeSnapEnabled else { return result }
        let lo = clampCenter(safe.origin, barSize: barSize, within: safe)
        let hi = clampCenter(CGPoint(x: safe.maxX, y: safe.maxY), barSize: barSize, within: safe)
        let left = result.center.x - lo.x, right = hi.x - result.center.x
        let top = result.center.y - lo.y, bottom = hi.y - result.center.y
        if min(left, right) <= snapThreshold {
            result.center.x = left <= right ? lo.x : hi.x
            result.snappedEdges.insert(left <= right ? .left : .right)
        }
        if min(top, bottom) <= snapThreshold {
            if result.snappedEdges.isEmpty && barSize.width > barSize.height &&
                abs(result.center.x - safe.midX) <= centerAlignThreshold {
                result.center.x = safe.midX
            }
            result.center.y = top <= bottom ? lo.y : hi.y
            result.snappedEdges.insert(top <= bottom ? .top : .bottom)
        }
        return result
    }

    static let sidePadding: CGFloat = 12
    static let groupGap: CGFloat = 16
    static let separatorThickness: CGFloat = 1
    static let separatorLength: CGFloat = 24
    static let separatorWidth: CGFloat = 1
    static let separatorHeight: CGFloat = 24

    static let groupAWidth: CGFloat = 216
    static let groupBWidth: CGFloat = 196
    static let groupCWidth: CGFloat = 176
    static let groupDWidth: CGFloat = 88

    static let verticalGroupBHeight: CGFloat = 164 // 5 × 28pt + 24pt readout
    static let verticalEraserGroupHeight: CGFloat = 106 // 3 × 28pt + 2 × 6pt gap + 10pt margin
    static let verticalReadoutHeight: CGFloat = 24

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

    static func naturalLength(vertical: Bool, isEraser: Bool, showQuick: Bool, showPinSettings: Bool) -> CGFloat {
        let groupALen: CGFloat = (vertical && isEraser) ? verticalEraserGroupHeight : groupAWidth
        let groupBLen: CGFloat = vertical ? verticalGroupBHeight : groupBWidth
        var total = sidePadding * 2 + groupALen + groupBLen
        if showQuick { total += groupCWidth }
        if showPinSettings { total += groupDWidth }
        total += CGFloat(separatorCount(showQuick: showQuick, showPinSettings: showPinSettings)) * groupGap
        return total
    }

    static func naturalSize(vertical: Bool, isEraser: Bool, showQuick: Bool, showPinSettings: Bool) -> CGSize {
        let len = naturalLength(vertical: vertical, isEraser: isEraser, showQuick: showQuick, showPinSettings: showPinSettings)
        return vertical ? CGSize(width: barHeight, height: len) : CGSize(width: len, height: barHeight)
    }

    /// Maps a local point inside the 5-segment view to index 0...4 along the active axis.
    static func stepIndex(forPoint point: CGPoint, size: CGSize, vertical: Bool) -> Int? {
        let axisLength = vertical ? size.height : size.width
        guard axisLength > 0.001 else { return nil }
        let axisPoint = vertical ? point.y : point.x
        let raw = Int(floor(axisPoint / (axisLength / 5.0)))
        return max(0, min(4, raw))
    }

    /// True if `point` lies within `inset` pt of the capsule's rounded outer perimeter along either axis.
    static func isPointOnCapsuleBorder(_ point: CGPoint, size: CGSize, inset: CGFloat = borderGrabInset) -> Bool {
        guard size.width > 0, size.height > 0 else { return false }
        let r = min(size.width, size.height) * 0.5
        let spinePoint: CGPoint
        if size.width >= size.height {
            let clampedX = max(r, min(size.width - r, point.x))
            spinePoint = CGPoint(x: clampedX, y: size.height * 0.5)
        } else {
            let clampedY = max(r, min(size.height - r, point.y))
            spinePoint = CGPoint(x: size.width * 0.5, y: clampedY)
        }
        let distFromSpine = hypot(point.x - spinePoint.x, point.y - spinePoint.y)
        return distFromSpine <= r + 1.0 && distFromSpine >= max(0, r - inset)
    }

    static func defaultCenter(barSize: CGSize, within safe: CGRect) -> CGPoint {
        let raw = CGPoint(x: safe.midX, y: safe.maxY - defaultBottomMargin - barSize.height * 0.5)
        return clampCenter(raw, barSize: barSize, within: safe)
    }

    static func clampCenter(_ center: CGPoint, barSize: CGSize, within safe: CGRect) -> CGPoint {
        let pad = edgeMargin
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
        let pad = edgeMargin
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
        let pad = edgeMargin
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
