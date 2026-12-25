import UIKit
import SFUIKitDesign

extension Notification.Name {
    static let sfInsertHubLayoutDidChange = Notification.Name("sf.insertHub.layout.didChange")
}

/// Stable string identifiers for all 16 Insert Hub entries (Slidev moved to Math Toolbox).
enum SFInsertItemID: String, CaseIterable, Codable {
    // Default hot 4
    case tape
    case paste
    case image
    case text
    // Default math & science (9)
    case formula
    case geogebra
    case excalidraw
    case scientificCalc
    case formulaLibrary
    case calculator
    case ggbFile
    case ocrFormula
    case ocrText
    // Default media & documents (3)
    case pdf
    case refPDF
    case video
}

enum SFInsertSectionKind: String, Codable, CaseIterable {
    case hot
    case math
    case media

    var title: String? {
        switch self {
        case .hot: return nil
        case .math: return "数学与科学"
        case .media: return "多媒体与文档"
        }
    }
}

struct SFInsertCatalogEntry {
    let id: SFInsertItemID
    let fullTitle: String
    let shortTitle: String
    let symbol: String
    let tint: UIColor
    let nativeSection: SFInsertSectionKind? // nil for default hot 4 items
    let hint: String
}

enum SFInsertCatalog {
    static let entries: [SFInsertCatalogEntry] = [
        // Hot 4
        .init(id: .tape, fullTitle: "答案胶带", shortTitle: "答案胶带", symbol: "rectangle.fill", tint: .systemOrange, nativeSection: nil, hint: "插入可遮挡与揭晓答案的胶带"),
        .init(id: .paste, fullTitle: "剪贴板粘贴", shortTitle: "剪贴板", symbol: "doc.on.clipboard", tint: SFDesignTokens.brandAccent, nativeSection: nil, hint: "自动识别图片、LaTeX 公式或文本"),
        .init(id: .image, fullTitle: "插入图片", shortTitle: "图片", symbol: "photo", tint: SFDesignTokens.brandAccent, nativeSection: nil, hint: "从文件选取图片并插入画布"),
        .init(id: .text, fullTitle: "文本注释", shortTitle: "文本", symbol: "doc.text", tint: SFDesignTokens.brandAccent, nativeSection: nil, hint: "进入文本放置模式，轻点画布插入"),
        // Math & Science (9)
        .init(id: .formula, fullTitle: "LaTeX 公式", shortTitle: "公式", symbol: "sum", tint: SFDesignTokens.brandAccent, nativeSection: .math, hint: "打开矢量公式编辑器"),
        .init(id: .geogebra, fullTitle: "GeoGebra", shortTitle: "几何", symbol: "globe", tint: .systemPurple, nativeSection: .math, hint: "打开离线动态几何浮窗"),
        .init(id: .excalidraw, fullTitle: "图形元件", shortTitle: "图形元件", symbol: "square.on.circle", tint: SFDesignTokens.brandAccent, nativeSection: .math, hint: "坐标系、数轴、单位圆与立体几何"),
        .init(id: .scientificCalc, fullTitle: "科学计算器", shortTitle: "科学计算", symbol: "plus.slash.minus", tint: SFDesignTokens.brandAccent, nativeSection: .math, hint: "打开独立科学计算器浮窗"),
        .init(id: .formulaLibrary, fullTitle: "公式速查库", shortTitle: "速查库", symbol: "books.vertical", tint: SFDesignTokens.accentIndigo, nativeSection: .math, hint: "按学段检索常用公式并导入"),
        .init(id: .calculator, fullTitle: "计算与绘图", shortTitle: "绘图", symbol: "chart.xyaxis.line", tint: SFDesignTokens.accentIndigo, nativeSection: .math, hint: "函数绘图、求导与积分工作台"),
        .init(id: .ggbFile, fullTitle: "导入 .ggb", shortTitle: "导入 .ggb", symbol: "doc.badge.arrow.up", tint: .systemPurple, nativeSection: .math, hint: "在 GeoGebra 中打开 .ggb 文件"),
        .init(id: .ocrFormula, fullTitle: "手写转公式", shortTitle: "转公式", symbol: "function", tint: SFDesignTokens.accentIndigo, nativeSection: .math, hint: "识别当前画布内容为 LaTeX"),
        .init(id: .ocrText, fullTitle: "手写转文字", shortTitle: "转文字", symbol: "text.viewfinder", tint: SFDesignTokens.accentIndigo, nativeSection: .math, hint: "识别当前画布内容为纯文本"),
        // Media & Documents (3)
        .init(id: .pdf, fullTitle: "导入 PDF", shortTitle: "导入 PDF", symbol: "doc.richtext", tint: .systemRed, nativeSection: .media, hint: "在 PDF 讲义页面上书写批注"),
        .init(id: .refPDF, fullTitle: "参考 PDF", shortTitle: "参考 PDF", symbol: "rectangle.stack", tint: SFDesignTokens.accentIndigo, nativeSection: .media, hint: "打开可缩放的独立参考 PDF 浮窗"),
        .init(id: .video, fullTitle: "视频笔记", shortTitle: "视频笔记", symbol: "play.circle", tint: SFDesignTokens.accentIndigo, nativeSection: .media, hint: "打开浮动视频播放窗口")
    ]

    static let byID: [String: SFInsertCatalogEntry] = Dictionary(uniqueKeysWithValues: entries.map { ($0.id.rawValue, $0) })

    static func entry(for rawID: String) -> SFInsertCatalogEntry? { byID[rawID] }
}

/// Persisted layout state for the Insert Hub (V14 §19.4).
struct SFInsertHubLayoutState: Equatable, Codable {
    static let currentVersion = 1
    static let hotSlotCount = 4

    var version: Int
    var revision: Int
    var hot: [String]
    var math: [String]
    var media: [String]
    var returnGroups: [String: String]
    var returnAnchors: [String: String]
    var returnIndices: [String: Int]

    static func defaultState(revision: Int = 0) -> SFInsertHubLayoutState {
        SFInsertHubLayoutState(
            version: currentVersion,
            revision: revision,
            hot: [SFInsertItemID.tape, .paste, .image, .text].map(\.rawValue),
            math: [SFInsertItemID.formula, .geogebra, .excalidraw, .scientificCalc, .formulaLibrary, .calculator, .ggbFile, .ocrFormula, .ocrText].map(\.rawValue),
            media: [SFInsertItemID.pdf, .refPDF, .video].map(\.rawValue),
            returnGroups: [:],
            returnAnchors: [:],
            returnIndices: [:]
        )
    }

    func items(in section: SFInsertSectionKind) -> [String] {
        switch section {
        case .hot: return hot
        case .math: return math
        case .media: return media
        }
    }

    mutating func setItems(_ items: [String], in section: SFInsertSectionKind) {
        switch section {
        case .hot: hot = items
        case .math: math = items
        case .media: media = items
        }
    }

    func section(containing rawID: String) -> SFInsertSectionKind? {
        if hot.contains(rawID) { return .hot }
        if math.contains(rawID) { return .math }
        if media.contains(rawID) { return .media }
        return nil
    }

    /// Repairs deleted/unknown/duplicate entries (including legacy `"slidev"`) and enforces the 4-hot + union-of-16 invariant.
    static func sanitize(_ raw: SFInsertHubLayoutState) -> SFInsertHubLayoutState {
        let defaults = defaultState(revision: max(0, raw.revision))
        var seen = Set<String>()
        func clean(_ list: [String]) -> [String] {
            var out: [String] = []
            for id in list where SFInsertCatalog.entry(for: id) != nil && !seen.contains(id) {
                seen.insert(id)
                out.append(id)
            }
            return out
        }

        var hot = clean(raw.hot)
        var math = clean(raw.math)
        var media = clean(raw.media)

        // Append any missing catalog items to their native section (or math if originally hot).
        for entry in SFInsertCatalog.entries {
            let id = entry.id.rawValue
            guard !seen.contains(id) else { continue }
            seen.insert(id)
            switch entry.nativeSection {
            case .math: math.append(id)
            case .media: media.append(id)
            case .hot, .none:
                if hot.count < hotSlotCount {
                    hot.append(id)
                } else {
                    math.append(id)
                }
            }
        }

        // Enforce exactly 4 hot items.
        while hot.count > hotSlotCount {
            let overflow = hot.removeLast()
            if SFInsertCatalog.entry(for: overflow)?.nativeSection == .media {
                media.append(overflow)
            } else {
                math.append(overflow)
            }
        }
        while hot.count < hotSlotCount {
            if !math.isEmpty {
                hot.append(math.removeFirst())
            } else if !media.isEmpty {
                hot.append(media.removeFirst())
            } else {
                return defaults
            }
        }

        let cleanReturnGroups = raw.returnGroups.filter { SFInsertCatalog.entry(for: $0.key) != nil }
        let cleanReturnAnchors = raw.returnAnchors.filter {
            SFInsertCatalog.entry(for: $0.key) != nil && SFInsertCatalog.entry(for: $0.value) != nil
        }
        let cleanReturnIndices = raw.returnIndices.filter { SFInsertCatalog.entry(for: $0.key) != nil }

        return SFInsertHubLayoutState(
            version: currentVersion,
            revision: max(0, raw.revision),
            hot: hot,
            math: math,
            media: media,
            returnGroups: cleanReturnGroups,
            returnAnchors: cleanReturnAnchors,
            returnIndices: cleanReturnIndices
        )
    }

    /// Shift-inserts `itemID` within its current section (head/tail supported).
    func movingWithinSection(_ itemID: String, section: SFInsertSectionKind, toIndex targetIndex: Int) -> SFInsertHubLayoutState {
        var next = self
        var list = next.items(in: section)
        guard let from = list.firstIndex(of: itemID) else { return self }
        list.remove(at: from)
        let clamped = max(0, min(list.count, targetIndex))
        list.insert(itemID, at: clamped)
        next.setItems(list, in: section)
        return next
    }

    /// 1:1 swap across the hot-row boundary implementing V14 §19.4.5–6 return-to-origin rules.
    func swappingAcrossHot(hotID: String, otherID: String) -> SFInsertHubLayoutState {
        guard let hotIndex = hot.firstIndex(of: hotID),
              let otherSection = section(containing: otherID),
              otherSection != .hot else { return self }

        var next = self
        var otherList = next.items(in: otherSection)
        guard let otherIndex = otherList.firstIndex(of: otherID) else { return self }

        // Save the promoted item's return anchor before removing it from its lower section.
        let prevNeighbor: String? = otherIndex > 0 ? otherList[otherIndex - 1] : (otherIndex + 1 < otherList.count ? otherList[otherIndex + 1] : nil)
        next.returnIndices[otherID] = otherIndex
        if let prevNeighbor {
            next.returnAnchors[otherID] = prevNeighbor
        } else {
            next.returnAnchors.removeValue(forKey: otherID)
        }

        // Remove promoted item from its lower section.
        otherList.remove(at: otherIndex)
        next.setItems(otherList, in: otherSection)

        // Put promoted item into the exact hot slot.
        next.hot[hotIndex] = otherID

        // Decide where the demoted hot item goes.
        let demotedNative = SFInsertCatalog.entry(for: hotID)?.nativeSection
        let targetGroup: SFInsertSectionKind
        if let demotedNative, demotedNative != .hot {
            targetGroup = demotedNative
        } else if let savedRaw = next.returnGroups[hotID],
                  let saved = SFInsertSectionKind(rawValue: savedRaw),
                  saved != .hot {
            targetGroup = saved
        } else {
            targetGroup = otherSection
            next.returnGroups[hotID] = otherSection.rawValue
        }

        var targetList = next.items(in: targetGroup)
        if targetGroup == otherSection {
            // Same group: fill the exact vacated slot directly.
            let idx = max(0, min(targetList.count, otherIndex))
            targetList.insert(hotID, at: idx)
        } else if let anchor = next.returnAnchors[hotID], let anchorIdx = targetList.firstIndex(of: anchor) {
            // Cross-group return: restore right after saved neighbor if it still exists.
            targetList.insert(hotID, at: min(targetList.count, anchorIdx + 1))
        } else if let savedIdx = next.returnIndices[hotID] {
            let idx = max(0, min(targetList.count, savedIdx))
            targetList.insert(hotID, at: idx)
        } else {
            targetList.append(hotID)
        }
        next.setItems(targetList, in: targetGroup)

        return SFInsertHubLayoutState.sanitize(next)
    }
}

enum SFInsertHubLayoutStore {
    static let storageKey = "sf.insertHub.layout.v1"

    static func load(defaults: UserDefaults = .standard) -> SFInsertHubLayoutState {
        guard let data = defaults.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode(SFInsertHubLayoutState.self, from: data),
              decoded.version == SFInsertHubLayoutState.currentVersion else {
            return .defaultState()
        }
        return .sanitize(decoded)
    }

    /// Atomically saves `state` if `expectedRevision` matches the persisted revision.
    @discardableResult
    static func save(
        _ state: SFInsertHubLayoutState,
        expectedRevision: Int? = nil,
        defaults: UserDefaults = .standard
    ) -> Bool {
        let current = load(defaults: defaults)
        if let expectedRevision, current.revision != expectedRevision {
            return false
        }
        var clean = SFInsertHubLayoutState.sanitize(state)
        clean.revision = current.revision + 1
        guard let encoded = try? JSONEncoder().encode(clean) else { return false }
        defaults.set(encoded, forKey: storageKey)
        NotificationCenter.default.post(name: .sfInsertHubLayoutDidChange, object: clean)
        return true
    }

    static func reset(defaults: UserDefaults = .standard) {
        let current = load(defaults: defaults)
        var resetState = SFInsertHubLayoutState.defaultState(revision: current.revision + 1)
        resetState.version = SFInsertHubLayoutState.currentVersion
        if let encoded = try? JSONEncoder().encode(resetState) {
            defaults.set(encoded, forKey: storageKey)
        } else {
            defaults.removeObject(forKey: storageKey)
        }
        NotificationCenter.default.post(name: .sfInsertHubLayoutDidChange, object: resetState)
    }
}
