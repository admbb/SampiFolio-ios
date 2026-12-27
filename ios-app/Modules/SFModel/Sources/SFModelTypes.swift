import Foundation
import CoreGraphics

public enum SFToolType: UInt8, CaseIterable, Codable {
    case pen = 0
    case pencil = 1
    case highlighter = 2
    case laser = 3
    case line = 4
    case arrow = 5
    case rect = 6
    case oval = 7
    case triangle = 8
    case axes = 9
    case eraser = 10
    case lasso = 11
    case text = 12
    case pointer = 13
    case hand = 14

    public var displayName: String {
        switch self {
        case .pen: return "钢笔"
        case .pencil: return "铅笔"
        case .highlighter: return "荧光笔"
        case .laser: return "激光笔"
        case .line: return "直线"
        case .arrow: return "箭头"
        case .rect: return "矩形"
        case .oval: return "椭圆"
        case .triangle: return "三角形"
        case .axes: return "坐标系"
        case .eraser: return "橡皮"
        case .lasso: return "套索"
        case .text: return "文本"
        case .pointer: return "选择"
        case .hand: return "抓手"
        }
    }

    public var sfSymbolName: String {
        switch self {
        case .pen: return "pencil.tip"
        case .pencil: return "pencil"
        case .highlighter: return "highlighter"
        case .laser:
            if #available(iOS 17.0, *) { return "laser.burst" }
            return "scope"
        case .line: return "line.diagonal"
        case .arrow: return "arrow.up.right"
        case .rect: return "rectangle"
        case .oval: return "oval"
        case .triangle: return "triangle"
        case .axes: return "chart.xyaxis.line"
        case .eraser: return "eraser"
        case .lasso: return "lasso"
        case .text: return "textformat"
        case .pointer: return "cursorarrow"
        case .hand: return "hand.raised"
        }
    }

    public var isGeometry: Bool {
        switch self {
        case .line, .arrow, .rect, .oval, .triangle, .axes: return true
        default: return false
        }
    }
}

public enum SFPenNibStyle: UInt8, CaseIterable, Codable {
    case fountain = 0
    case ballpoint = 1
    case calligraphy = 2

    public var displayName: String {
        switch self {
        case .fountain: return "钢笔尖"
        case .ballpoint: return "圆珠笔"
        case .calligraphy: return "平头书法"
        }
    }
}

public enum SFPencilGrade: UInt8, CaseIterable, Codable {
    case h2 = 0
    case hb = 1
    case b2 = 2
    case b4 = 3

    public var displayName: String {
        switch self {
        case .h2: return "2H"
        case .hb: return "HB"
        case .b2: return "2B"
        case .b4: return "4B"
        }
    }
}

public enum SFEraserMode: UInt8, CaseIterable, Codable {
    case stroke = 0
    case precision = 1

    public var displayName: String {
        switch self {
        case .stroke: return "整笔擦"
        case .precision: return "像素分割"
        }
    }
}

public enum SFCanvasMode: UInt8, CaseIterable, Codable {
    case a4Paged = 0
    case infinite = 1

    public var displayName: String {
        switch self {
        case .a4Paged: return "A4 分页"
        case .infinite: return "无限画布"
        }
    }
}

public enum SFTeachingStage: String, CaseIterable, Codable {
    case free = "自由对话"
    case example = "例题"
    case mistake = "易错点"
    case concept = "概念"
    case summary = "总结"
    case intro = "导入"
    case practice = "随堂练习"
}

public enum SFPaperStyle: UInt8, CaseIterable, Codable {
    case blank = 0
    case lined = 1
    case grid = 2
    case dot = 3
    case cornell = 4
    case engineering = 5
    case trigonometric = 6
    case oblique = 7
    case polar = 8
    case numberLines = 9
    case threeColumns = 10

    public var displayName: String {
        switch self {
        case .blank: return "空白"
        case .lined: return "横线"
        case .grid: return "方格"
        case .dot: return "点阵"
        case .cornell: return "康奈尔"
        case .engineering: return "工程主副格"
        case .trigonometric: return "三角函数坐标纸"
        case .oblique: return "斜二测 45°"
        case .polar: return "极坐标"
        case .numberLines: return "多行数轴"
        case .threeColumns: return "10-45-45 分栏"
        }
    }
}

public extension Notification.Name {
    static let sfPaperFollowSystemDarkDidChange = Notification.Name("sf.paper.followSystemDark.didChange")
}

/// Persisted preference controlling whether light paper themes auto-adapt in system dark mode (V16 §II.2).
public enum SFPaperAppearance {
    public static let followSystemDarkKey = "sf.paper.followSystemDark"

    public static func followSystemDark(defaults: UserDefaults = .standard) -> Bool {
        if defaults.object(forKey: followSystemDarkKey) == nil { return true }
        return defaults.bool(forKey: followSystemDarkKey)
    }

    public static func setFollowSystemDark(_ enabled: Bool, defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: followSystemDarkKey)
        NotificationCenter.default.post(name: .sfPaperFollowSystemDarkDidChange, object: nil)
    }
}

public enum SFPaperTheme: UInt8, CaseIterable, Codable {
    case warmIvory = 0
    case pureWhite = 1
    case eyeGreen = 2
    case darkSlate = 3
    case blackboardGreen = 4

    public var displayName: String {
        switch self {
        case .warmIvory: return "柔和米白"
        case .pureWhite: return "纯白纸张"
        case .eyeGreen: return "护眼浅绿"
        case .darkSlate: return "暗夜深灰"
        case .blackboardGreen: return "黑板墨绿"
        }
    }

    public var deskARGB: UInt32 {
        switch self {
        case .warmIvory: return 0xFFE6E3DC
        case .pureWhite: return 0xFFE5E7EB
        case .eyeGreen: return 0xFFDCE6DD
        case .darkSlate: return 0xFF16181C
        case .blackboardGreen: return 0xFF16181C
        }
    }

    public var pageARGB: UInt32 {
        switch self {
        case .warmIvory: return 0xFFFAF8F2
        case .pureWhite: return 0xFFFFFFFF
        case .eyeGreen: return 0xFFEFF6EE
        case .darkSlate: return 0xFF1E2126
        case .blackboardGreen: return 0xFF18352B
        }
    }

    public var ruleARGB: UInt32 {
        switch self {
        case .warmIvory: return 0xFFD8D3C8
        case .pureWhite: return 0xFFD1D5DB
        case .eyeGreen: return 0xFFC2D6C4
        case .darkSlate: return 0x17FFFFFF
        case .blackboardGreen: return 0xFF487367
        }
    }

    public var isDark: Bool {
        self == .darkSlate || self == .blackboardGreen
    }

    /// Resolves effective rendering colors for the current system appearance without mutating stored theme.
    public func resolvedColors(
        darkMode: Bool,
        followSystemDark: Bool = SFPaperAppearance.followSystemDark()
    ) -> (desk: UInt32, page: UInt32, rule: UInt32, isDark: Bool) {
        if darkMode {
            if isDark {
                return (desk: 0xFF16181C, page: pageARGB, rule: ruleARGB, isDark: true)
            }
            if followSystemDark {
                // Desk #16181C, Page #1E2126, Rule rgba(255,255,255,0.09)
                return (desk: 0xFF16181C, page: 0xFF1E2126, rule: 0x17FFFFFF, isDark: true)
            }
        }
        return (desk: deskARGB, page: pageARGB, rule: ruleARGB, isDark: isDark)
    }
}

public func normalizedCardAngle(_ degrees: Double) -> Double {
    guard degrees.isFinite else { return 0 }
    let a = degrees.truncatingRemainder(dividingBy: 360)
    return a > 180 ? a - 360 : (a < -180 ? a + 360 : a)
}

public struct SFFormulaItem: Identifiable, Codable, Equatable {
    public let id: String
    public var rotationDegrees: Double = 0 {
        didSet { rotationDegrees = normalizedCardAngle(rotationDegrees) }
    }
    public var worldRect: CGRect
    public var latex: String
    public var fontSize: CGFloat
    public var tintARGB: UInt32
    public var bgColorARGB: UInt32

    public var pythonSource: String?

    public init(
        id: String = UUID().uuidString,
        worldRect: CGRect,
        latex: String,
        fontSize: CGFloat = 34.0,
        tintARGB: UInt32 = 0xFF0F172A,
        bgColorARGB: UInt32 = 0x00000000,
        pythonSource: String? = nil
    ) {
        self.pythonSource = pythonSource
        self.id = id
        self.worldRect = worldRect
        self.latex = latex
        self.fontSize = fontSize
        self.tintARGB = tintARGB
        self.bgColorARGB = bgColorARGB
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rotationDegrees = normalizedCardAngle(try c.decodeIfPresent(Double.self, forKey: .rotationDegrees) ?? 0)
        pythonSource = try c.decodeIfPresent(String.self, forKey: .pythonSource)
        id = try c.decode(String.self, forKey: .id)
        worldRect = try c.decode(CGRect.self, forKey: .worldRect)
        latex = try c.decode(String.self, forKey: .latex)
        fontSize = try c.decodeIfPresent(CGFloat.self, forKey: .fontSize) ?? 34.0
        tintARGB = try c.decodeIfPresent(UInt32.self, forKey: .tintARGB) ?? 0xFF0F172A
        bgColorARGB = try c.decodeIfPresent(UInt32.self, forKey: .bgColorARGB) ?? 0x00000000
    }
}

public struct SFTextCard: Identifiable, Codable, Equatable {
    public let id: String
    public var rotationDegrees: Double = 0 {
        didSet { rotationDegrees = normalizedCardAngle(rotationDegrees) }
    }
    public var worldRect: CGRect
    public var text: String
    public var fontName: String? = nil
    public var colorARGB: UInt32
    public var fontSize: CGFloat
    public var bgColorARGB: UInt32

    public init(
        id: String = UUID().uuidString,
        worldRect: CGRect,
        text: String,
        colorARGB: UInt32 = 0xFF0F172A,
        fontSize: CGFloat = 20,
        bgColorARGB: UInt32 = 0x00000000,
        fontName: String? = nil
    ) {
        self.id = id
        self.worldRect = worldRect
        self.text = text
        self.fontName = fontName
        self.colorARGB = colorARGB
        self.fontSize = fontSize
        self.bgColorARGB = bgColorARGB
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rotationDegrees = normalizedCardAngle(try c.decodeIfPresent(Double.self, forKey: .rotationDegrees) ?? 0)
        id = try c.decode(String.self, forKey: .id)
        worldRect = try c.decode(CGRect.self, forKey: .worldRect)
        fontName = try c.decodeIfPresent(String.self, forKey: .fontName)
        text = try c.decode(String.self, forKey: .text)
        colorARGB = try c.decodeIfPresent(UInt32.self, forKey: .colorARGB) ?? 0xFF0F172A
        fontSize = try c.decodeIfPresent(CGFloat.self, forKey: .fontSize) ?? 20
        bgColorARGB = try c.decodeIfPresent(UInt32.self, forKey: .bgColorARGB) ?? 0x00000000
    }
}

public struct SFImageCard: Identifiable, Codable, Equatable {
    public let id: String
    public var rotationDegrees: Double = 0 {
        didSet { rotationDegrees = normalizedCardAngle(rotationDegrees) }
    }
    public var worldRect: CGRect
    public var fileName: String
    public var caption: String
    public var assetHash: String?
    public var assetByteCount: Int?

    public var pythonSource: String?
    public var pythonSVG: String?

    public init(
        id: String = UUID().uuidString,
        worldRect: CGRect,
        fileName: String,
        caption: String = "",
        assetHash: String? = nil,
        assetByteCount: Int? = nil,
        pythonSource: String? = nil,
        pythonSVG: String? = nil
    ) {
        self.pythonSource = pythonSource
        self.pythonSVG = pythonSVG
        self.id = id
        self.worldRect = worldRect
        self.fileName = fileName
        self.caption = caption
        self.assetHash = assetHash
        self.assetByteCount = assetByteCount
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rotationDegrees = normalizedCardAngle(try c.decodeIfPresent(Double.self, forKey: .rotationDegrees) ?? 0)
        pythonSource = try c.decodeIfPresent(String.self, forKey: .pythonSource)
        pythonSVG = try c.decodeIfPresent(String.self, forKey: .pythonSVG)
        id = try c.decode(String.self, forKey: .id)
        worldRect = try c.decode(CGRect.self, forKey: .worldRect)
        fileName = try c.decode(String.self, forKey: .fileName)
        caption = try c.decodeIfPresent(String.self, forKey: .caption) ?? ""
        assetHash = try c.decodeIfPresent(String.self, forKey: .assetHash)
        assetByteCount = try c.decodeIfPresent(Int.self, forKey: .assetByteCount)
    }
}

public struct SFGeoGebraCard: Identifiable, Codable, Equatable {
    public let id: String
    public var rotationDegrees: Double = 0 {
        didSet { rotationDegrees = normalizedCardAngle(rotationDegrees) }
    }
    public var worldRect: CGRect
    public var title: String
    public var mode: String
    public var ggbBase64: String
    public var ggbAssetHash: String?
    public var ggbByteCount: Int?
    public var aspectPreset: String
    public var updatedAt: TimeInterval
    public var assetHash: String?
    public var assetByteCount: Int?

    public init(
        id: String = UUID().uuidString,
        worldRect: CGRect,
        title: String = "GeoGebra",
        mode: String = "graphing",
        ggbBase64: String,
        ggbAssetHash: String? = nil,
        ggbByteCount: Int? = nil,
        aspectPreset: String = "window",
        updatedAt: TimeInterval = Date().timeIntervalSince1970,
        assetHash: String? = nil,
        assetByteCount: Int? = nil
    ) {
        self.id = id
        self.worldRect = worldRect
        self.title = title
        self.mode = mode
        self.ggbBase64 = ggbBase64
        self.ggbAssetHash = ggbAssetHash
        self.ggbByteCount = ggbByteCount
        self.aspectPreset = aspectPreset
        self.updatedAt = updatedAt
        self.assetHash = assetHash
        self.assetByteCount = assetByteCount
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rotationDegrees = normalizedCardAngle(try c.decodeIfPresent(Double.self, forKey: .rotationDegrees) ?? 0)
        id = try c.decode(String.self, forKey: .id)
        worldRect = try c.decode(CGRect.self, forKey: .worldRect)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? "GeoGebra"
        mode = try c.decodeIfPresent(String.self, forKey: .mode) ?? "graphing"
        ggbBase64 = try c.decodeIfPresent(String.self, forKey: .ggbBase64) ?? ""
        ggbAssetHash = try c.decodeIfPresent(String.self, forKey: .ggbAssetHash)
        ggbByteCount = try c.decodeIfPresent(Int.self, forKey: .ggbByteCount)
        aspectPreset = try c.decodeIfPresent(String.self, forKey: .aspectPreset) ?? "window"
        updatedAt = try c.decodeIfPresent(TimeInterval.self, forKey: .updatedAt) ?? 0
        assetHash = try c.decodeIfPresent(String.self, forKey: .assetHash)
        assetByteCount = try c.decodeIfPresent(Int.self, forKey: .assetByteCount)
    }
}

public struct SFShadedIntegral: Codable, Equatable {
    public let expression: String
    public let a: Double
    public let b: Double

    public init(expression: String, a: Double, b: Double) {
        self.expression = expression
        self.a = a
        self.b = b
    }
}

public struct SFGraphViewport: Codable, Equatable {
    public let xMin: Double
    public let xMax: Double
    public let yMin: Double
    public let yMax: Double

    public init(xMin: Double, xMax: Double, yMin: Double, yMax: Double) {
        self.xMin = xMin
        self.xMax = xMax
        self.yMin = yMin
        self.yMax = yMax
    }

    public var isValid: Bool {
        xMax > xMin && yMax > yMin && (xMax - xMin).isFinite && (yMax - yMin).isFinite
    }
}

public struct SFGraphCard: Identifiable, Codable, Equatable {
    public let id: String
    public var rotationDegrees: Double = 0 {
        didSet { rotationDegrees = normalizedCardAngle(rotationDegrees) }
    }
    public var worldRect: CGRect
    public var title: String
    public var expressions: [String]
    public var curveLabels: [String]?
    public var curveLatexLabels: [String]?
    public var dashedCurveIndices: [Int]?
    public var shadedIntegral: SFShadedIntegral?
    public var viewport: SFGraphViewport?

    public init(
        id: String = UUID().uuidString, worldRect: CGRect, title: String = "函数图像",
        expressions: [String],
        curveLabels: [String]? = nil,
        curveLatexLabels: [String]? = nil,
        dashedCurveIndices: [Int]? = nil,
        shadedIntegral: SFShadedIntegral? = nil,
        viewport: SFGraphViewport? = nil
    ) {
        self.id = id
        self.worldRect = worldRect
        self.title = title
        self.expressions = expressions
        self.curveLabels = curveLabels
        self.curveLatexLabels = curveLatexLabels
        self.dashedCurveIndices = dashedCurveIndices
        self.shadedIntegral = shadedIntegral
        self.viewport = viewport
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rotationDegrees = normalizedCardAngle(try c.decodeIfPresent(Double.self, forKey: .rotationDegrees) ?? 0)
        id = try c.decode(String.self, forKey: .id)
        worldRect = try c.decode(CGRect.self, forKey: .worldRect)
        title = try c.decode(String.self, forKey: .title)
        expressions = try c.decode([String].self, forKey: .expressions)
        curveLabels = try c.decodeIfPresent([String].self, forKey: .curveLabels)
        curveLatexLabels = try c.decodeIfPresent([String].self, forKey: .curveLatexLabels)
        dashedCurveIndices = try c.decodeIfPresent([Int].self, forKey: .dashedCurveIndices)
        shadedIntegral = try c.decodeIfPresent(SFShadedIntegral.self, forKey: .shadedIntegral)
        viewport = try c.decodeIfPresent(SFGraphViewport.self, forKey: .viewport)
    }
}

public struct SFTapeMask: Identifiable, Codable, Equatable {
    public let id: String
    public var worldRect: CGRect
    public var rotationDegrees: Double = 0 {
        didSet { rotationDegrees = normalizedCardAngle(rotationDegrees) }
    }
    public var revealed: Bool
    public var label: String

    public init(id: String = UUID().uuidString, worldRect: CGRect, revealed: Bool = false, label: String = "点击揭晓") {
        self.id = id
        self.worldRect = worldRect
        self.revealed = revealed
        self.label = label
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        worldRect = try c.decode(CGRect.self, forKey: .worldRect)
        rotationDegrees = normalizedCardAngle(try c.decodeIfPresent(Double.self, forKey: .rotationDegrees) ?? 0)
        revealed = try c.decode(Bool.self, forKey: .revealed)
        label = try c.decode(String.self, forKey: .label)
    }
}

public enum SFProblemMastery: String, CaseIterable, Codable {
    case notStarted = "not_started"
    case learning = "learning"
    case mastered = "mastered"

    public var displayName: String {
        switch self {
        case .notStarted: return "未学习"
        case .learning: return "学习中"
        case .mastered: return "已掌握"
        }
    }

    public var next: SFProblemMastery {
        switch self {
        case .notStarted: return .learning
        case .learning: return .mastered
        case .mastered: return .notStarted
        }
    }
}

public struct SFProblemMeta: Identifiable, Codable, Equatable {
    public let id: String
    public var notebookId: String
    public var title: String
    public var knowledgeTag: String
    public var topic: String
    public var subject: String
    public var tags: [String]
    public var difficulty: Int // 1..=5
    public var isFavorite: Bool
    public var isMistake: Bool
    public var mastery: SFProblemMastery
    public var stage: SFTeachingStage
    public var pageIndex: Int
    public var sourcePageId: String?
    public var sourceRect: CGRect?
    public var imageFileName: String?
    public var latex: String
    public var answerHint: String
    public var answer: String
    public var solution: String
    public var sourceStatus: String // "linked", "pendingLink", "sourceRemoved"
    public var updatedAt: Date
    public var schemaVersion: Int

    public static let validSourceStatuses: Set<String> = ["linked", "pendingLink", "sourceRemoved"]

    public init(
        id: String = UUID().uuidString,
        title: String,
        knowledgeTag: String = "函数与导数",
        difficulty: Int = 3,
        isMistake: Bool = false,
        stage: SFTeachingStage = .example,
        pageIndex: Int = 0,
        answerHint: String = "",
        notebookId: String = "default-ipad-notebook",
        topic: String? = nil,
        subject: String = "数学",
        tags: [String] = [],
        isFavorite: Bool = false,
        mastery: SFProblemMastery = .notStarted,
        sourcePageId: String? = nil,
        sourceRect: CGRect? = nil,
        imageFileName: String? = nil,
        latex: String = "",
        answer: String = "",
        solution: String = "",
        sourceStatus: String = "linked",
        updatedAt: Date = Date(),
        schemaVersion: Int = 2
    ) {
        self.id = id
        self.notebookId = notebookId
        self.title = title
        self.knowledgeTag = knowledgeTag
        self.topic = topic ?? knowledgeTag
        self.subject = subject
        self.tags = tags
        self.difficulty = max(1, min(5, difficulty))
        self.isFavorite = isFavorite
        self.isMistake = isMistake
        self.mastery = mastery
        self.stage = stage
        self.pageIndex = max(0, pageIndex)
        self.sourcePageId = sourcePageId
        self.sourceRect = sourceRect
        self.imageFileName = imageFileName
        self.latex = latex
        self.answerHint = answerHint
        self.answer = answer
        self.solution = solution
        self.sourceStatus = Self.validSourceStatuses.contains(sourceStatus) ? sourceStatus : "linked"
        self.updatedAt = updatedAt
        self.schemaVersion = schemaVersion
    }

    private enum CodingKeys: String, CodingKey {
        case id, notebookId, title, knowledgeTag, topic, subject, tags
        case difficulty, isFavorite, isMistake, mastery, stage, pageIndex
        case sourcePageId, sourceRect, imageFileName, latex
        case answerHint, answer, solution, sourceStatus, updatedAt, schemaVersion
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.title = try container.decodeIfPresent(String.self, forKey: .title) ?? "未命名题目"
        let decodedTag = try container.decodeIfPresent(String.self, forKey: .knowledgeTag)
        let decodedTopic = try container.decodeIfPresent(String.self, forKey: .topic)
        let resolvedTag = decodedTag ?? decodedTopic ?? "数学"
        self.knowledgeTag = resolvedTag
        self.topic = decodedTopic ?? resolvedTag
        self.notebookId = (try? container.decodeIfPresent(String.self, forKey: .notebookId)) ?? "default-ipad-notebook"
        self.subject = (try? container.decodeIfPresent(String.self, forKey: .subject)) ?? "数学"
        if let decodedTags = try? container.decodeIfPresent([String].self, forKey: .tags) {
            self.tags = decodedTags
        } else if !resolvedTag.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            self.tags = [resolvedTag]
        } else {
            self.tags = []
        }
        let rawDifficulty = (try? container.decodeIfPresent(Int.self, forKey: .difficulty)) ?? 3
        self.difficulty = max(1, min(5, rawDifficulty))
        self.isFavorite = (try? container.decodeIfPresent(Bool.self, forKey: .isFavorite)) ?? false
        self.isMistake = (try? container.decodeIfPresent(Bool.self, forKey: .isMistake)) ?? false
        self.mastery = (try? container.decodeIfPresent(SFProblemMastery.self, forKey: .mastery)) ?? .notStarted
        self.stage = (try? container.decodeIfPresent(SFTeachingStage.self, forKey: .stage)) ?? .example
        let rawPageIndex = (try? container.decodeIfPresent(Int.self, forKey: .pageIndex)) ?? 0
        self.pageIndex = max(0, rawPageIndex)
        self.sourcePageId = try? container.decodeIfPresent(String.self, forKey: .sourcePageId)
        self.sourceRect = try? container.decodeIfPresent(CGRect.self, forKey: .sourceRect)
        self.imageFileName = try? container.decodeIfPresent(String.self, forKey: .imageFileName)
        self.latex = (try? container.decodeIfPresent(String.self, forKey: .latex)) ?? ""
        self.answerHint = (try? container.decodeIfPresent(String.self, forKey: .answerHint)) ?? ""
        self.answer = (try? container.decodeIfPresent(String.self, forKey: .answer)) ?? ""
        self.solution = (try? container.decodeIfPresent(String.self, forKey: .solution)) ?? ""
        let rawStatus = (try? container.decodeIfPresent(String.self, forKey: .sourceStatus)) ?? "linked"
        self.sourceStatus = Self.validSourceStatuses.contains(rawStatus) ? rawStatus : "linked"
        self.updatedAt = (try? container.decodeIfPresent(Date.self, forKey: .updatedAt)) ?? Date()
        self.schemaVersion = (try? container.decodeIfPresent(Int.self, forKey: .schemaVersion)) ?? 1
    }

    public var isSourceLinked: Bool {
        sourceStatus == "linked"
    }

    /// Deduplicated display tags combining `tags` and legacy `knowledgeTag`/`topic`.
    public var effectiveTags: [String] {
        var result: [String] = []
        var seen: Set<String> = []
        for candidate in tags + [knowledgeTag, topic] {
            let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !seen.contains(trimmed) else { continue }
            seen.insert(trimmed)
            result.append(trimmed)
        }
        return result
    }
}

public enum SFBookCover: String, CaseIterable, Codable {
    case navy = "深海蓝"
    case emerald = "松针绿"
    case burgundy = "酒红"
    case amber = "琥珀金"
    case slate = "石板灰"
    case indigo = "靛青"
    case sage = "鼠尾草"
    case terracotta = "赤陶"
}

public struct SFNotebookMeta: Identifiable, Codable, Equatable {
    public let id: String
    public var title: String
    public var subject: String
    public var cover: SFBookCover
    public var pageCount: Int
    public var updatedAt: Date
    public var paperTheme: SFPaperTheme
    public var paperStyle: SFPaperStyle
    public var canvasMode: SFCanvasMode
    public var customCoverImageName: String?
    public var isFavorite: Bool

    public init(
        id: String,
        title: String,
        subject: String = "数学",
        cover: SFBookCover = .navy,
        pageCount: Int = 1,
        updatedAt: Date = Date(),
        paperTheme: SFPaperTheme = .warmIvory,
        paperStyle: SFPaperStyle = .grid,
        canvasMode: SFCanvasMode = .a4Paged,
        customCoverImageName: String? = nil,
        isFavorite: Bool = false
    ) {
        self.id = id
        self.title = title
        self.subject = subject
        self.cover = cover
        self.pageCount = pageCount
        self.updatedAt = updatedAt
        self.paperTheme = paperTheme
        self.paperStyle = paperStyle
        self.canvasMode = canvasMode
        self.customCoverImageName = customCoverImageName
        self.isFavorite = isFavorite
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, subject, cover, pageCount, updatedAt, paperTheme, paperStyle, canvasMode, customCoverImageName, isFavorite
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.title = try container.decodeIfPresent(String.self, forKey: .title) ?? "未命名笔记"
        self.subject = try container.decodeIfPresent(String.self, forKey: .subject) ?? "数学"
        self.cover = (try? container.decodeIfPresent(SFBookCover.self, forKey: .cover)) ?? .navy
        self.pageCount = max(1, (try? container.decodeIfPresent(Int.self, forKey: .pageCount)) ?? 1)
        self.updatedAt = (try? container.decodeIfPresent(Date.self, forKey: .updatedAt)) ?? Date()
        self.paperTheme = (try? container.decodeIfPresent(SFPaperTheme.self, forKey: .paperTheme)) ?? .warmIvory
        self.paperStyle = (try? container.decodeIfPresent(SFPaperStyle.self, forKey: .paperStyle)) ?? .grid
        self.canvasMode = (try? container.decodeIfPresent(SFCanvasMode.self, forKey: .canvasMode)) ?? .a4Paged
        self.customCoverImageName = try? container.decodeIfPresent(String.self, forKey: .customCoverImageName)
        self.isFavorite = (try? container.decodeIfPresent(Bool.self, forKey: .isFavorite)) ?? false
    }
}

public struct SFNotebookSummary: Identifiable, Codable, Equatable {
    public let id: String
    public var title: String
    public var pageCount: Int
    public var updatedAt: Date
    public var paperTheme: SFPaperTheme

    public init(id: String, title: String, pageCount: Int, updatedAt: Date, paperTheme: SFPaperTheme) {
        self.id = id
        self.title = title
        self.pageCount = pageCount
        self.updatedAt = updatedAt
        self.paperTheme = paperTheme
    }
}

public struct SFBrushState: Equatable {
    public var tool: SFToolType = .pen
    public var nibStyle: SFPenNibStyle = .fountain
    public var pencilGrade: UInt8 = SFPencilGrade.hb.rawValue
    public var eraserMode: UInt8 = SFEraserMode.stroke.rawValue
    public var colorARGB: UInt32 = 0xFF0F172A
    public var width: Float = 3.2
    public var alpha: Float = 1.0
    public var dashed: Bool = false
    public var filled: Bool = false
    public var doubleArrow: Bool = false

    public init() {}
}

public enum SFColorUtil {
    public static func rgbaTuple(argb: UInt32) -> (Float, Float, Float, Float) {
        let a = Float((argb >> 24) & 0xFF) / 255.0
        let r = Float((argb >> 16) & 0xFF) / 255.0
        let g = Float((argb >> 8) & 0xFF) / 255.0
        let b = Float(argb & 0xFF) / 255.0
        return (r, g, b, a)
    }
}

/// Shared named sRGB color space and strict conversion / bitmap helpers (V23 §49.1).
/// Never silently falls back to `CGColorSpaceCreateDeviceRGB()`.
public enum SFColorSpace {
    public static let sRGB: CGColorSpace? = CGColorSpace(name: CGColorSpace.sRGB)

    public static func isSRGB(_ space: CGColorSpace?) -> Bool {
        space?.name == CGColorSpace.sRGB
    }

    public static func cgColor(argb: UInt32) -> CGColor? {
        guard let srgb = sRGB else { return nil }
        let t = SFColorUtil.rgbaTuple(argb: argb)
        return CGColor(
            colorSpace: srgb,
            components: [CGFloat(t.0), CGFloat(t.1), CGFloat(t.2), CGFloat(t.3)]
        )
    }

    public static func packSRGB8(r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat = 1.0) -> UInt32? {
        guard r.isFinite, g.isFinite, b.isFinite, a.isFinite else { return nil }
        let ai = UInt32((max(0, min(1, a)) * 255.0).rounded())
        let ri = UInt32((max(0, min(1, r)) * 255.0).rounded())
        let gi = UInt32((max(0, min(1, g)) * 255.0).rounded())
        let bi = UInt32((max(0, min(1, b)) * 255.0).rounded())
        return (ai << 24) | (ri << 16) | (gi << 8) | bi
    }

    public static func argb(from cgColor: CGColor) -> UInt32? {
        if cgColor.colorSpace?.model == .pattern { return nil }
        guard let srgb = sRGB,
              let converted = cgColor.converted(to: srgb, intent: .defaultIntent, options: nil),
              let comps = converted.components, comps.count >= 3 else {
            return nil
        }
        return packSRGB8(r: comps[0], g: comps[1], b: comps[2], a: converted.alpha)
    }

    public static func makeSRGBContext(
        data: UnsafeMutableRawPointer? = nil,
        width: Int,
        height: Int,
        bytesPerRow: Int? = nil,
        alphaInfo: CGImageAlphaInfo = .premultipliedLast,
        byteOrder32Little: Bool = false
    ) -> CGContext? {
        guard width > 0, width <= Int.max / 4, height > 0, let srgb = sRGB else { return nil }
        let bpr = bytesPerRow ?? (width * 4)
        guard bpr >= width * 4, bpr <= Int.max / height else { return nil }
        let bitmapInfo = alphaInfo.rawValue | (byteOrder32Little ? CGBitmapInfo.byteOrder32Little.rawValue : 0)
        return CGContext(
            data: data,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bpr,
            space: srgb,
            bitmapInfo: bitmapInfo
        )
    }

    public static func makeBGRA8Image(
        data: Data,
        width: Int,
        height: Int,
        bytesPerRow: Int,
        shouldInterpolate: Bool = false
    ) -> CGImage? {
        guard let srgb = sRGB, width > 0, width <= Int.max / 4, height > 0,
              bytesPerRow >= width * 4, bytesPerRow <= data.count / height,
              let provider = CGDataProvider(data: data as CFData) else {
            return nil
        }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: bytesPerRow,
            space: srgb,
            bitmapInfo: CGBitmapInfo(
                rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            ),
            provider: provider,
            decode: nil,
            shouldInterpolate: shouldInterpolate,
            intent: .defaultIntent
        )
    }

    public static func convertImageToSRGB8(_ cgImage: CGImage, opaque: Bool = false) -> CGImage? {
        let w = cgImage.width
        let h = cgImage.height
        guard w > 0, h > 0,
              let ctx = makeSRGBContext(
                  width: w,
                  height: h,
                  alphaInfo: opaque ? .noneSkipLast : .premultipliedLast
              ) else {
            return nil
        }
        let bounds = CGRect(x: 0, y: 0, width: CGFloat(w), height: CGFloat(h))
        if opaque {
            ctx.setFillColor(cgColor(argb: 0xFFFFFFFF) ?? CGColor(gray: 1, alpha: 1))
            ctx.fill(bounds)
        }
        ctx.draw(cgImage, in: bounds)
        return ctx.makeImage()
    }
}
