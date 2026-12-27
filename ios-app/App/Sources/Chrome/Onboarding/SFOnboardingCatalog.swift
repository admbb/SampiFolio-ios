import SFUIKitDesign

struct SFGuidePage {
    let title: String
    let detail: String
    init(_ title: String, _ detail: String) {
        self.title = title
        self.detail = detail
    }
}

extension SFContextualTipID {
    var guide: (page: SFGuidePage, destination: SFGuideDestination) {
        switch self {
        case .twoFingerUndoGesture: return (SFGuidePage("双指撤销", "双指轻点撤销，三指轻点重做。"), .手势)
        case .eraserClearPage: return (SFGuidePage("橡皮擦", "再点橡皮擦可切换擦除方式，或清空本页笔迹。"), .画笔)
        case .smartShapeHold: return (SFGuidePage("一笔成型", "画完直线或圆后稍作停顿，等待图形规整。"), .画笔)
        case .dockDragEdge: return (SFGuidePage("移动工具栏", "长按工具栏空白边缘，拖向屏幕四边停靠。"), .工具栏)
        case .equalsAlignGuide: return (SFGuidePage("等号对齐", "在上一行等号下方书写，参考竖线对齐推导。"), .画笔)
        case .quickToolsCustomize: return (SFGuidePage("自定义快捷栏", "把常用操作加入快捷工具，减少来回切换。"), .快捷)
        case .lassoSelectionActions: return (SFGuidePage("套索选区", "圈住笔迹后，可移动、缩放、识别公式或交给助教。"), .套索)
        case .cardResizeAndRotate: return (SFGuidePage("卡片排版", "拖动角点缩放，使用旋转手柄调整角度。"), .插入)
        case .imageCropAndMark: return (SFGuidePage("图片裁剪", "选中图片，打开裁剪，只保留需要讲解的题目。"), .插入)
        case .excalidrawLibrary: return (SFGuidePage("贴纸与元件", "切换表情、图标或元件，轻点插入，也可以拖到纸面。"), .mini(.excalidrawLibrary))
        case .handwritingScratchpad: return (SFGuidePage("临时演算", "在草稿纸试算，正式板书保持原样。"), .mini(.scratchpadWindow))
        case .maskTapeReveal: return (SFGuidePage("胶带复习", "圈住答案添加遮盖胶带，轻点揭晓。"), .插入)
        case .geoGebraReopenEdit: return (SFGuidePage("重新编辑图形", "选中图形卡片，重新打开独立副本继续作图。"), .mini(.geoGebraEditor))
        case .importGgbFile: return (SFGuidePage("导入课件", "从插入菜单打开本地.ggb文件，编辑后插入笔记。"), .插入)
        case .slidevPresentationMode: return (SFGuidePage("外接屏演示", "连接外接屏后，在投影菜单选择课件画面。"), .mini(.slidevPresentation))
        case .pythonRunnerTip: return (SFGuidePage("Python结果", "运行代码后，将公式或图表插入当前笔记。"), .mini(.pythonWorkbench))
        case .formulaLibraryAndCalc: return (SFGuidePage("计算与公式", "使用计算器演算，或从公式库挑选模板。"), .mini(.scientificCalcPanel))
        case .ocrModelManager: return (SFGuidePage("离线识别", "在模型管理中准备识别模型，识别后请校对结果。"), .mini(.modelOcrWindow))
        case .floatingBrowser: return (SFGuidePage("查阅资料", "在浮窗中打开网页，留出画布继续书写。"), .mini(.floatingBrowser))
        case .videoLauncher: return (SFGuidePage("教学视频", "通过插入菜单选择视频，缩放窗口配合板书。"), .mini(.videoWindow))
        case .aiTutorStreamActions: return (SFGuidePage("AI解答", "选择画布或选区提问，核对回答后再插入笔记。"), .mini(.aiTutorDrawer))
        case .pageSummaryAndTagging: return (SFGuidePage("摘要与标签", "给页面添加摘要和题目标签，方便复习时检索。"), .更多)
        case .referenceShelfDrag: return (SFGuidePage("资料预览", "在参考架浏览素材，将需要的卡片引用到当前页。"), .参考)
        case .referencePdfPin: return (SFGuidePage("参考PDF", "在参考窗口独立翻页，主笔记保留当前进度。"), .mini(.refPdfWindow))
        case .splitCompareMode: return (SFGuidePage("双笔记对照", "左右独立翻页和书写，再点分屏可恢复单页。"), .mini(.splitCompareView))
        case .commandSheetShortcut: return (SFGuidePage("画布指令", "在指令面板输入关键词，查找画布操作。"), .指令)
        case .collabRoomQR: return (SFGuidePage("课堂协作", "创建房间后，学生可扫码加入或使用网页观看。"), .协作)
        case .handoutPdfExport: return (SFGuidePage("导出讲义", "在更多菜单中选择导出，将笔记整理为PDF讲义。"), .更多)
        case .trashRecoveryTip: return (SFGuidePage("回收站", "删除后可在回收站恢复，请留意保留期限。"), .回收)
        case .webDavSyncBackup: return (SFGuidePage("自动备份", "在应用设置中配置WebDAV，为当前笔记开启自动备份。"), .设置)
        }
    }
}

enum SFGuideDestination: Equatable {
    case 手势, 画笔, 工具栏, 快捷, 套索, 插入, 更多, 参考, 指令, 协作, 回收, 设置
    case mini(SFMiniTourID)
}

extension SFMiniTourID {
    static func window(_ kind: SFFloatingWindowKind) -> Self {
        switch kind {
        case .scratchpad: return .scratchpadWindow
        case .calculator, .graph: return .scientificCalcPanel
        case .geogebra: return .geoGebraEditor
        case .video: return .videoWindow
        case .web, .browser: return .floatingBrowser
        case .refPDF: return .refPdfWindow
        case .ocrResult, .modelManager: return .modelOcrWindow
        case .aiTutor: return .aiTutorDrawer
        case .formulaEditor, .formulaLibrary: return .formulaWindow
        case .excalidraw: return .excalidrawLibrary
        case .problemBank, .resourceCenter: return .problemWindow
        case .python: return .pythonWorkbench
        case .slidev: return .slidevPresentation
        }
    }
    var guide: (name: String, pages: [SFGuidePage]) {
        switch self {
        case .floatingShell:
            return ("浮窗操作", [SFGuidePage("收起与恢复", "顶栏可收起或关闭窗口，轻点气泡或侧边标签恢复。"),
                SFGuidePage("调整大小", "拖动顶栏移动窗口，拖动底角为板书留出空间。")])
        case .mathToolboxHub:
            return ("数学工具箱", [SFGuidePage("选择数学工具", "从这里进行公式识别、AI解题、互动绘图或演算。")])
        case .aiTutorDrawer:
            return ("AI助教", [SFGuidePage("带着上下文提问", "选择画布或套索选区，检查附件后发送问题。"),
                SFGuidePage("使用回答", "核对回答内容，再将需要的解答插入笔记。")])
        case .geoGebraEditor:
            return ("GeoGebra", [SFGuidePage("选择计算器", "切换绘图、几何、三维或代数模式。"),
                SFGuidePage("保存图形", "插入画布后，可重新打开图形卡片继续编辑。")])
        case .scratchpadWindow:
            return ("草稿纸", [SFGuidePage("临时试算", "在这里书写不会修改正式板书。"),
                SFGuidePage("结束试算", "清除草稿或收起窗口，回到主画布。")])
        case .scientificCalcPanel:
            return ("科学计算器", [SFGuidePage("输入算式", "选择计算模式，输入表达式。"),
                SFGuidePage("使用结果", "检查计算结果，按需插入笔记。")])
        case .excalidrawLibrary:
            return ("贴纸与元件", [SFGuidePage("查找素材", "切换分类，搜索表情、图标或数学元件。"),
                SFGuidePage("放到纸面", "轻点插入或长按拖到纸面。元件页还支持市场与本地导入。")])
        case .floatingBrowser:
            return ("浏览器", [SFGuidePage("查找资料", "在地址栏输入网址或打开书签。"),
                SFGuidePage("边看边写", "拖动顶栏，将网页移到板书旁边。")])
        case .slidevPresentation:
            return ("Slidev课件", [SFGuidePage("打开课件", "轻点地址栏，输入课件网址或从历史记录选择。"),
                SFGuidePage("截取课件", "截取重点内容插入画布，连接外接屏后可从投影菜单演示。")])
        case .pythonWorkbench:
            return ("Python演算", [SFGuidePage("编辑和运行", "输入代码，检查运行环境后执行。"),
                SFGuidePage("查看输出", "检查输出，选择可用的公式或图表插入笔记。")])
        case .splitCompareView:
            return ("分屏对照", [SFGuidePage("独立翻页", "右侧笔记可独立翻页、缩放和书写。"),
                SFGuidePage("恢复单页", "通过对照栏关闭右侧笔记，回到完整画布。")])
        case .videoWindow:
            return ("视频", [SFGuidePage("播放教学片段", "使用播放控制条定位讲解片段。"),
                SFGuidePage("调整声音", "按需静音，暂停视频后在旁边书写。")])
        case .refPdfWindow:
            return ("参考PDF", [SFGuidePage("打开参考资料", "通过插入菜单选择参考PDF和本地文件。"),
                SFGuidePage("独立阅读", "在参考窗口翻页，主画布保持原位。")])
        case .formulaWindow:
            return ("公式库", [SFGuidePage("选择模板", "查找公式或输入LaTeX。"),
                SFGuidePage("确认插入", "校对预览后插入，拖动角点调整大小。")])
        case .problemWindow:
            return ("题库与资源", [SFGuidePage("浏览素材", "选择题目或资源，查看内容。"),
                SFGuidePage("筛选题目", "展开筛选条件，找到对应专题，再选择引用。")])
        case .modelOcrWindow:
            return ("公式识别", [SFGuidePage("准备识别", "先在画布圈选笔迹，再启动识别。"),
                SFGuidePage("准备模型", "在模型管理中按需下载，识别后核对上下标和符号。")])
        }
    }
}
