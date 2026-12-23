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
    case intro = "导入"
    case concept = "概念"
    case example = "例题"
    case practice = "随堂练习"
    case summary = "总结"
    case mistake = "易错点"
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
        case .darkSlate: return 0xFF111318
        case .blackboardGreen: return 0xFF101F1A
        }
    }

    public var pageARGB: UInt32 {
        switch self {
        case .warmIvory: return 0xFFFAF8F2
        case .pureWhite: return 0xFFFFFFFF
        case .eyeGreen: return 0xFFEFF6EE
        case .darkSlate: return 0xFF1C2028
        case .blackboardGreen: return 0xFF18352B
        }
    }

    public var ruleARGB: UInt32 {
        switch self {
        case .warmIvory: return 0xFFD8D3C8
        case .pureWhite: return 0xFFD1D5DB
        case .eyeGreen: return 0xFFC2D6C4
        case .darkSlate: return 0xFF2E3442
        case .blackboardGreen: return 0xFF487367
        }
    }

    public var isDark: Bool {
        self == .darkSlate || self == .blackboardGreen
    }
}

public struct SFFormulaItem: Identifiable, Codable, Equatable {
    public let id: String
    public var worldRect: CGRect
    public var latex: String
    public var fontSize: CGFloat
    public var tintARGB: UInt32

    public init(
        id: String = UUID().uuidString,
        worldRect: CGRect,
        latex: String,
        fontSize: CGFloat = 34.0,
        tintARGB: UInt32 = 0xFF0F172A
    ) {
        self.id = id
        self.worldRect = worldRect
        self.latex = latex
        self.fontSize = fontSize
        self.tintARGB = tintARGB
    }
}

public struct SFTextCard: Identifiable, Codable, Equatable {
    public let id: String
    public var worldRect: CGRect
    public var text: String
    public var colorARGB: UInt32
    public var fontSize: CGFloat
    public var bgColorARGB: UInt32

    public init(
        id: String = UUID().uuidString,
        worldRect: CGRect,
        text: String,
        colorARGB: UInt32 = 0xFF0F172A,
        fontSize: CGFloat = 20,
        bgColorARGB: UInt32 = 0xE6FFFFFF
    ) {
        self.id = id
        self.worldRect = worldRect
        self.text = text
        self.colorARGB = colorARGB
        self.fontSize = fontSize
        self.bgColorARGB = bgColorARGB
    }
}

public struct SFImageCard: Identifiable, Codable, Equatable {
    public let id: String
    public var worldRect: CGRect
    public var fileName: String
    public var caption: String

    public init(id: String = UUID().uuidString, worldRect: CGRect, fileName: String, caption: String = "") {
        self.id = id
        self.worldRect = worldRect
        self.fileName = fileName
        self.caption = caption
    }
}

public struct SFGraphCard: Identifiable, Codable, Equatable {
    public let id: String
    public var worldRect: CGRect
    public var title: String
    public var expressions: [String]

    public init(id: String = UUID().uuidString, worldRect: CGRect, title: String = "函数图像", expressions: [String]) {
        self.id = id
        self.worldRect = worldRect
        self.title = title
        self.expressions = expressions
    }
}

public struct SFTapeMask: Identifiable, Codable, Equatable {
    public let id: String
    public var worldRect: CGRect
    public var revealed: Bool
    public var label: String

    public init(id: String = UUID().uuidString, worldRect: CGRect, revealed: Bool = false, label: String = "点击揭晓") {
        self.id = id
        self.worldRect = worldRect
        self.revealed = revealed
        self.label = label
    }
}

public struct SFProblemMeta: Identifiable, Codable, Equatable {
    public let id: String
    public var title: String
    public var knowledgeTag: String
    public var difficulty: Int // 1..=5
    public var isMistake: Bool
    public var stage: SFTeachingStage
    public var pageIndex: Int
    public var answerHint: String

    public init(
        id: String = UUID().uuidString,
        title: String,
        knowledgeTag: String = "函数与导数",
        difficulty: Int = 3,
        isMistake: Bool = false,
        stage: SFTeachingStage = .example,
        pageIndex: Int = 0,
        answerHint: String = ""
    ) {
        self.id = id
        self.title = title
        self.knowledgeTag = knowledgeTag
        self.difficulty = max(1, min(5, difficulty))
        self.isMistake = isMistake
        self.stage = stage
        self.pageIndex = pageIndex
        self.answerHint = answerHint
    }
}

public enum SFBookCover: String, CaseIterable, Codable {
    case navy = "深海蓝"
    case emerald = "松针绿"
    case burgundy = "酒红"
    case amber = "琥珀金"
    case slate = "石板灰"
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

    public init(
        id: String,
        title: String,
        subject: String = "数学",
        cover: SFBookCover = .navy,
        pageCount: Int = 1,
        updatedAt: Date = Date(),
        paperTheme: SFPaperTheme = .warmIvory,
        paperStyle: SFPaperStyle = .grid,
        canvasMode: SFCanvasMode = .a4Paged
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
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, subject, cover, pageCount, updatedAt, paperTheme, paperStyle, canvasMode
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
