import UIKit
import SFModel
import SFUIKitDesign

extension Notification.Name {
    static let sfQuickToolsConfigDidChange = Notification.Name("sf.quickTools.configDidChange")
}

/// User-selected layout mode for the right-side quick tools (V9 §1–§2).
enum SFQuickToolsLayout: String, CaseIterable, Codable {
    case wheel
    case bar
    case hidden

    var displayName: String {
        switch self {
        case .wheel: return "圆盘"
        case .bar: return "条形"
        case .hidden: return "隐藏"
        }
    }
}

/// Canonical 10-tool catalog shared by dual-ring wheel, single-ring wheel, and 2-column bar (V9 §3).
enum SFQuickToolID: String, CaseIterable, Codable {
    case image
    case ocrFormula
    case formula
    case ocrText
    case graph
    case ai
    case geogebra
    case calculator
    case video
    case scratchpad

    var displayName: String {
        switch self {
        case .image: return "图片"
        case .ocrFormula: return "转式"
        case .formula: return "公式"
        case .ocrText: return "转字"
        case .graph: return "绘图"
        case .ai: return "AI"
        case .geogebra: return "几何"
        case .calculator: return "计算"
        case .video: return "视频"
        case .scratchpad: return "草稿"
        }
    }

    var sfSymbolName: String {
        switch self {
        case .image: return "photo"
        case .ocrFormula: return "function"
        case .formula: return "sum"
        case .ocrText: return "text.viewfinder"
        case .graph: return "chart.xyaxis.line"
        case .ai: return "sparkles"
        case .geogebra: return "point.3.connected.trianglepath.dotted"
        case .calculator: return "plus.slash.minus"
        case .video: return "play.circle"
        case .scratchpad: return "note.text"
        }
    }

    var defaultTint: UIColor {
        self == .ai ? SFDesignTokens.accent : .label.withAlphaComponent(0.82)
    }

    var windowKind: SFFloatingWindowKind? {
        switch self {
        case .image, .video: return nil
        case .ocrFormula, .ocrText: return .ocrResult
        case .formula: return .formulaEditor
        case .graph: return .graph
        case .ai: return .aiTutor
        case .geogebra: return .geogebra
        case .calculator: return .calculator
        case .scratchpad: return .scratchpad
        }
    }

    static let defaultDualSlots: [SFQuickToolID?] = [
        // Outer 1–5 (indices 0..4)
        .image, .formula, .graph, .geogebra, .video,
        // Inner 1–4 (indices 5..8)
        .ocrFormula, .ocrText, .ai, .calculator
    ]

    static let defaultSingleSlots: [SFQuickToolID?] = [
        .ocrFormula, .ocrText, .geogebra, .ai, .scratchpad, .calculator
    ]

    static let defaultBarSlots: [SFQuickToolID] = [
        .image, .ocrFormula,
        .formula, .ocrText,
        .graph, .ai,
        .geogebra, .calculator,
        .video, .scratchpad
    ]
}

/// Centralized persistence for right-side quick tools with independent dual/single/bar configs (V9 §2 & §4).
enum SFQuickToolsPreferences {
    static let layoutKey = "sf.quickTools.layout"
    static let pinnedKey = "sf.quickWheel.pinned"
    static let labelsKey = "sf.quickWheel.labels"
    static let showOuterKey = "sf.quickTools.wheel.showOuter"
    static let showSeparatorArcKey = "sf.quickTools.wheel.showSeparatorArc"
    static let dualSlotsKey = "sf.quickTools.dualSlots"
    static let singleSlotsKey = "sf.quickTools.singleSlots"
    static let barSlotsKey = "sf.quickTools.barSlots"
    static let barYRatioPrefix = "sf.quickTools.barYRatio."
    static let wheelScaleKey = "sf.quickWheel.scalePercent"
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
        NotificationCenter.default.post(name: .sfQuickToolsConfigDidChange, object: nil)
    }

    static func resetWheelScale(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: wheelScaleKey)
        NotificationCenter.default.post(name: .sfQuickToolsConfigDidChange, object: nil)
    }

    static func layout(defaults: UserDefaults = .standard) -> SFQuickToolsLayout {
        guard let raw = defaults.string(forKey: layoutKey),
              let val = SFQuickToolsLayout(rawValue: raw) else {
            return .wheel
        }
        return val
    }

    static func setLayout(_ value: SFQuickToolsLayout, defaults: UserDefaults = .standard) {
        defaults.set(value.rawValue, forKey: layoutKey)
        NotificationCenter.default.post(name: .sfQuickToolsConfigDidChange, object: nil)
    }

    static func isPinned(defaults: UserDefaults = .standard) -> Bool {
        if defaults.object(forKey: pinnedKey) == nil { return false }
        return defaults.bool(forKey: pinnedKey)
    }

    static func setPinned(_ value: Bool, defaults: UserDefaults = .standard) {
        defaults.set(value, forKey: pinnedKey)
        NotificationCenter.default.post(name: .sfQuickToolsConfigDidChange, object: nil)
    }

    static func showLabels(defaults: UserDefaults = .standard) -> Bool {
        if defaults.object(forKey: labelsKey) == nil { return true }
        return defaults.bool(forKey: labelsKey)
    }

    static func setShowLabels(_ value: Bool, defaults: UserDefaults = .standard) {
        defaults.set(value, forKey: labelsKey)
        NotificationCenter.default.post(name: .sfQuickToolsConfigDidChange, object: nil)
    }

    static func showOuterTools(defaults: UserDefaults = .standard) -> Bool {
        if defaults.object(forKey: showOuterKey) == nil { return true }
        return defaults.bool(forKey: showOuterKey)
    }

    static func setShowOuterTools(_ value: Bool, defaults: UserDefaults = .standard) {
        defaults.set(value, forKey: showOuterKey)
        NotificationCenter.default.post(name: .sfQuickToolsConfigDidChange, object: nil)
    }

    static func showSeparatorArc(defaults: UserDefaults = .standard) -> Bool {
        if defaults.object(forKey: showSeparatorArcKey) == nil { return true }
        return defaults.bool(forKey: showSeparatorArcKey)
    }

    static func setShowSeparatorArc(_ value: Bool, defaults: UserDefaults = .standard) {
        defaults.set(value, forKey: showSeparatorArcKey)
        NotificationCenter.default.post(name: .sfQuickToolsConfigDidChange, object: nil)
    }

    // MARK: - Dual-Ring (9 slots, nil = intentionally empty)

    static func dualSlots(defaults: UserDefaults = .standard) -> [SFQuickToolID?] {
        guard let raw = defaults.stringArray(forKey: dualSlotsKey), raw.count == 9 else {
            return SFQuickToolID.defaultDualSlots
        }
        return sanitizeOptionalSlots(raw, expectedCount: 9, defaults: SFQuickToolID.defaultDualSlots)
    }

    static func setDualSlots(_ slots: [SFQuickToolID?], defaults: UserDefaults = .standard) {
        let safe = sanitizeOptionalSlots(slots.map { $0?.rawValue ?? "" }, expectedCount: 9, defaults: SFQuickToolID.defaultDualSlots)
        defaults.set(safe.map { $0?.rawValue ?? "" }, forKey: dualSlotsKey)
        NotificationCenter.default.post(name: .sfQuickToolsConfigDidChange, object: nil)
    }

    static func resetDualSlots(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: dualSlotsKey)
        NotificationCenter.default.post(name: .sfQuickToolsConfigDidChange, object: nil)
    }

    // MARK: - Single-Ring (6 slots, nil = intentionally empty)

    static func singleSlots(defaults: UserDefaults = .standard) -> [SFQuickToolID?] {
        if let raw = defaults.stringArray(forKey: singleSlotsKey), !raw.isEmpty {
            return sanitizeOptionalSlots(raw, expectedCount: 6, defaults: SFQuickToolID.defaultSingleSlots)
        }
        // First-time migration from legacy custom dual-ring inner slots if saved (V9 §4).
        if let dualRaw = defaults.stringArray(forKey: dualSlotsKey), dualRaw.count == 9 {
            var migrated: [SFQuickToolID] = []
            for idx in 5..<9 {
                if let tool = SFQuickToolID(rawValue: dualRaw[idx]), !migrated.contains(tool) {
                    migrated.append(tool)
                }
            }
            if !migrated.isEmpty {
                for (targetIdx, candidate) in [(2, SFQuickToolID.geogebra), (4, SFQuickToolID.scratchpad)] {
                    if !migrated.contains(candidate) {
                        if targetIdx < migrated.count {
                            migrated.insert(candidate, at: targetIdx)
                        } else {
                            migrated.append(candidate)
                        }
                    }
                }
                let final: [SFQuickToolID?] = (0..<6).map { $0 < migrated.count ? migrated[$0] : nil }
                if final.contains(where: { $0 != nil }) {
                    defaults.set(final.map { $0?.rawValue ?? "" }, forKey: singleSlotsKey)
                    return final
                }
            }
        }
        return SFQuickToolID.defaultSingleSlots
    }

    static func setSingleSlots(_ slots: [SFQuickToolID?], defaults: UserDefaults = .standard) {
        let safe = sanitizeOptionalSlots(slots.map { $0?.rawValue ?? "" }, expectedCount: 6, defaults: SFQuickToolID.defaultSingleSlots)
        defaults.set(safe.map { $0?.rawValue ?? "" }, forKey: singleSlotsKey)
        NotificationCenter.default.post(name: .sfQuickToolsConfigDidChange, object: nil)
    }

    static func resetSingleSlots(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: singleSlotsKey)
        defaults.set(SFQuickToolID.defaultSingleSlots.map { $0?.rawValue ?? "" }, forKey: singleSlotsKey)
        NotificationCenter.default.post(name: .sfQuickToolsConfigDidChange, object: nil)
    }

    // MARK: - Bar (1...10 enabled unique tools, row-major L->R)

    static func barSlots(defaults: UserDefaults = .standard) -> [SFQuickToolID] {
        guard let raw = defaults.stringArray(forKey: barSlotsKey) else {
            return SFQuickToolID.defaultBarSlots
        }
        var out: [SFQuickToolID] = []
        var used = Set<SFQuickToolID>()
        for id in raw {
            if let tool = SFQuickToolID(rawValue: id), !used.contains(tool) {
                out.append(tool)
                used.insert(tool)
            }
        }
        return out.isEmpty ? SFQuickToolID.defaultBarSlots : out
    }

    static func setBarSlots(_ slots: [SFQuickToolID], defaults: UserDefaults = .standard) {
        var unique: [SFQuickToolID] = []
        var used = Set<SFQuickToolID>()
        for t in slots where !used.contains(t) {
            unique.append(t)
            used.insert(t)
        }
        guard !unique.isEmpty else { return }
        defaults.set(unique.map(\.rawValue), forKey: barSlotsKey)
        NotificationCenter.default.post(name: .sfQuickToolsConfigDidChange, object: nil)
    }

    static func resetBarSlots(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: barSlotsKey)
        NotificationCenter.default.post(name: .sfQuickToolsConfigDidChange, object: nil)
    }

    // MARK: - Bar vertical position per workspace

    static func loadBarYRatio(workspaceId: String, defaults: UserDefaults = .standard) -> CGFloat? {
        guard defaults.object(forKey: barYRatioPrefix + workspaceId) != nil else { return nil }
        let val = CGFloat(defaults.double(forKey: barYRatioPrefix + workspaceId))
        guard val.isFinite else { return nil }
        return max(0, min(1, val))
    }

    static func saveBarYRatio(_ ratio: CGFloat, workspaceId: String, defaults: UserDefaults = .standard) {
        guard ratio.isFinite else { return }
        defaults.set(Double(max(0, min(1, ratio))), forKey: barYRatioPrefix + workspaceId)
    }

    static func resetBarPosition(workspaceId: String, defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: barYRatioPrefix + workspaceId)
        NotificationCenter.default.post(name: .sfQuickToolsConfigDidChange, object: nil)
    }

    // MARK: - Sanitization

    static func sanitizeOptionalSlots(
        _ raw: [String],
        expectedCount: Int,
        defaults fallback: [SFQuickToolID?]
    ) -> [SFQuickToolID?] {
        var used = Set<SFQuickToolID>()
        var result: [SFQuickToolID?] = Array(repeating: nil, count: expectedCount)
        var anyUsableRecord = false
        for i in 0..<expectedCount {
            guard raw.indices.contains(i) else { continue }
            let token = raw[i].trimmingCharacters(in: .whitespacesAndNewlines)
            if token.isEmpty {
                result[i] = nil
                anyUsableRecord = true
            } else if let tool = SFQuickToolID(rawValue: token), !used.contains(tool) {
                result[i] = tool
                used.insert(tool)
                anyUsableRecord = true
            } else {
                // Unknown or duplicate entry: leave empty (repair per item).
                result[i] = nil
            }
        }
        if !anyUsableRecord || result.allSatisfy({ $0 == nil }) {
            return fallback
        }
        return result
    }
}

/// Pure geometry constants and deterministic hit-testing for dual-ring (196×392) and single-ring (128×256) wheels (V9 §4 & §12).
enum SFQuickWheelGeometry {
    static let dualRadius: CGFloat = 196
    static let singleRadius: CGFloat = 128

    // Single-ring outer tool arc
    static let singleOuterTrack: CGFloat = 100
    static let singleToolHitRadius: CGFloat = 24

    // Single-ring mid-ring 3 fixed brush buttons (V9 §12.1)
    static let midRingTrack: CGFloat = 63
    static let midRingDiameter: CGFloat = 30
    static let midRingHitRadius: CGFloat = 22
    static let midRingAnglesDeg: [CGFloat] = [-33, 0, 33]

    // Single-ring right control column
    static let singleControlVisualCenterX: CGFloat = 109
    static let singleControlHitCenterX: CGFloat = 106
    static let singlePinCenterY: CGFloat = 80
    static let singleEarCenterY: CGFloat = 128
    static let singleSettingsCenterY: CGFloat = 176

    // Shared collapsed glass edge tab (V9 §6)
    static let collapsedTabVisibleWidth: CGFloat = 28
    static let collapsedTabHeight: CGFloat = 52
    static let collapsedTabHitWidth: CGFloat = 44

    // 2-column bar (V9 §5)
    static let barWidth: CGFloat = 116
    static let barCornerRadius: CGFloat = 28
    static let barRightMargin: CGFloat = 16
    static let barColumnCentersX: [CGFloat] = [34, 82]
    static let barButtonWidth: CGFloat = 48
    static let barGripZoneHeight: CGFloat = 28
    static let barControlRowHeight: CGFloat = 44
    static let barSeparatorZoneHeight: CGFloat = 8
    static let barBottomPadding: CGFloat = 10
    static let barRowHeightWithLabels: CGFloat = 52
    static let barRowHeightCompact: CGFloat = 44

    static func dualPoint(index: Int, radius: CGFloat = dualRadius) -> CGPoint {
        let degrees: CGFloat
        let track: CGFloat
        switch index {
        case 0...4:
            degrees = CGFloat((index - 2) * 27)
            track = radius * 0.78
        case 5...8:
            degrees = CGFloat(index * 48 - 312)
            track = radius * 0.425
        case 9:
            degrees = -78
            track = radius * 0.82
        default:
            degrees = 78
            track = radius * 0.82
        }
        let rad = degrees * .pi / 180.0
        return CGPoint(x: radius - track * cos(rad), y: radius + track * sin(rad))
    }

    static func singlePoint(radius r: CGFloat = singleRadius, track: CGFloat, angleDeg: CGFloat) -> CGPoint {
        let rad = angleDeg * .pi / 180.0
        return CGPoint(x: r - track * cos(rad), y: r + track * sin(rad))
    }

    static func singleOuterAngles(count: Int) -> [CGFloat] {
        switch count {
        case 0: return []
        case 1: return [0]
        case 2: return [-24, 24]
        default:
            let step = (74.5 - (-74.5)) / CGFloat(count - 1)
            return (0..<count).map { -74.5 + CGFloat($0) * step }
        }
    }

    static func singleTempAngles(count: Int) -> [CGFloat] {
        switch count {
        case 2: return [-24, 24]
        case 5: return [-74.5, -37.25, 0, 37.25, 74.5]
        default: return singleOuterAngles(count: count)
        }
    }

    static func isInsideHalfDisc(_ point: CGPoint, radius: CGFloat) -> Bool {
        let dx = radius - point.x
        let dy = point.y - radius
        return dx >= 0 && dx <= radius && hypot(dx, dy) <= radius
    }

    enum SingleHitTarget: Equatable {
        case outerTool(Int)
        case tempCandidate(Int)
        case midBrush(Int) // 0 = nib/eraser, 1 = color/mode, 2 = width/size
        case pin
        case ear
        case settings
    }

    /// Unified single-ring hit arbitration (V9 §12.1):
    /// protects visible button graphics first, then assigns overlapping margin to the nearest visible center
    /// with deterministic tie-breaking. Returns at most one target per point.
    static func singleRingHitTarget(
        at point: CGPoint,
        outerCenters: [CGPoint],
        showingTempCandidates: Bool,
        tempCenters: [CGPoint],
        midEnabled: [Bool]
    ) -> SingleHitTarget? {
        guard isInsideHalfDisc(point, radius: singleRadius) else { return nil }

        let midCenters = midRingAnglesDeg.map { singlePoint(track: midRingTrack, angleDeg: $0) }
        let pinCenter = CGPoint(x: singleControlVisualCenterX, y: singlePinCenterY)
        let earCenter = CGPoint(x: singleControlVisualCenterX, y: singleEarCenterY)
        let settingsCenter = CGPoint(x: singleControlVisualCenterX, y: singleSettingsCenterY)

        if showingTempCandidates {
            var best: (SingleHitTarget, CGFloat)?
            for (i, c) in tempCenters.enumerated() {
                let d = hypot(point.x - c.x, point.y - c.y)
                if d <= singleToolHitRadius, (best == nil || d < best!.1) {
                    best = (.tempCandidate(i), d)
                }
            }
            return best?.0
        }

        // Phase 1: protect visible graphic cores
        let visualSpecs: [(SingleHitTarget, CGPoint, CGFloat)] =
            (0..<3).compactMap { i in
                midEnabled.indices.contains(i) && midEnabled[i]
                    ? (.midBrush(i), midCenters[i], midRingDiameter * 0.5)
                    : nil
            }
            + [(.pin, pinCenter, 15), (.settings, settingsCenter, 15)]
        if CGRect(x: earCenter.x - 10, y: earCenter.y - 20, width: 20, height: 40).contains(point) {
            return .ear
        }
        if let visual = visualSpecs
            .map({ ($0.0, hypot(point.x - $0.1.x, point.y - $0.1.y), $0.2) })
            .filter({ $0.1 <= $0.2 })
            .min(by: { $0.1 < $1.1 }) {
            return visual.0
        }

        // Phase 2: nearest visible center among valid expanded hit areas
        var candidates: [(SingleHitTarget, CGPoint, CGFloat)] = []
        for (i, c) in outerCenters.enumerated() {
            candidates.append((.outerTool(i), c, singleToolHitRadius))
        }
        for i in 0..<3 where midEnabled.indices.contains(i) && midEnabled[i] {
            candidates.append((.midBrush(i), midCenters[i], midRingHitRadius))
        }
        if CGRect(x: 84, y: 58, width: 44, height: 44).contains(point) {
            candidates.append((.pin, pinCenter, 44))
        }
        if CGRect(x: 84, y: 104, width: 44, height: 48).contains(point) {
            candidates.append((.ear, earCenter, 44))
        }
        if CGRect(x: 84, y: 154, width: 44, height: 44).contains(point) {
            candidates.append((.settings, settingsCenter, 44))
        }

        var best: (SingleHitTarget, CGFloat)?
        for (target, center, maxDist) in candidates {
            let d = hypot(point.x - center.x, point.y - center.y)
            if d <= maxDist {
                if best == nil || d < best!.1 - 0.001 {
                    best = (target, d)
                }
            }
        }
        return best?.0
    }

    static func barHeight(toolCount: Int, showLabels: Bool) -> CGFloat {
        let rows = max(1, (max(1, toolCount) + 1) / 2)
        let rowH = showLabels ? barRowHeightWithLabels : barRowHeightCompact
        return barGripZoneHeight + barControlRowHeight + barSeparatorZoneHeight + CGFloat(rows) * rowH + barBottomPadding
    }
}
