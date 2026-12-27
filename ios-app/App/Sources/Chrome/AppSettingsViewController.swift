import UIKit
import SFModel
import SFUIKitDesign
import SFOCRFeature
import SFMediaWindowFeature
import SFPythonFeature

extension Notification.Name {
    static let sfStatusBarPreferenceDidChange = Notification.Name("sf.ui.statusBarPreferenceDidChange")
}

/// Unified pure-UIKit App Settings center consolidating workspace wheels, Pencil input,
/// paper settings, formula OCR model management, AI tutor, WebDAV sync, collaboration,
/// and real-device performance/memory diagnostics.
final class AppSettingsViewController: UIViewController {
    struct State {
        var brushWheelPinned: Bool
        var brushLayout: SFBrushControlLayout = SFBrushControlPreferences.layout()
        var barShowQuickActions: Bool = SFBrushControlPreferences.barShowsQuickActions()
        var barShowPinAndSettings: Bool = SFBrushControlPreferences.barShowsPinAndSettings()
        var quickWheelPinned: Bool
        var quickWheelLabels: Bool
        var quickToolsLayout: SFQuickToolsLayout = SFQuickToolsPreferences.layout()
        var hideStatusBar: Bool = AppSettingsViewController.isStatusBarHiddenPreferred()
        var hideDockInkColors: Bool = SFDockPreferences.hideInkColors()
        var autoCollapseTopLeftPill: Bool = SFTopLeftPillPreferences.autoCollapseEnabled()
        var pencilOnlyMode: Bool
        var showPerfHUD: Bool
        var showResizeHUD: Bool = SFDesignTokens.isResizeHUDEnabled
    }

    static let hideStatusBarKey = "sf.ui.hideStatusBar"
    static func isStatusBarHiddenPreferred(defaults: UserDefaults = .standard) -> Bool {
        if defaults.object(forKey: hideStatusBarKey) == nil { return true }
        return defaults.bool(forKey: hideStatusBarKey)
    }

    var state: State

    var onBrushWheelPinnedChanged: ((Bool) -> Void)?
    var onBrushLayoutChanged: ((SFBrushControlLayout) -> Void)?
    var onBarShowQuickChanged: ((Bool) -> Void)?
    var onBarShowPinSettingsChanged: ((Bool) -> Void)?
    var onResetBarPosition: (() -> Void)?
    var onQuickSlotsChanged: (() -> Void)?
    var onQuickWheelPinnedChanged: ((Bool) -> Void)?
    var onQuickWheelLabelsChanged: ((Bool) -> Void)?
    var onQuickToolsChanged: (() -> Void)?
    var onOpenPaletteEditor: (() -> Void)?
    var onHideStatusBarChanged: ((Bool) -> Void)?
    var onPencilOnlyChanged: ((Bool) -> Void)?
    var onPerfHUDChanged: ((Bool) -> Void)?

    var onReplayOnboarding: (() -> Void)?
    var onOpenGuide: (() -> Void)?
    var onPractice: (() -> Void)?
    var onResetGuide: (() -> Void)?
    var onOpenPaperSettings: (() -> Void)?
    var onRenameNotebook: (() -> Void)?
    var onOpenFormulaModels: ((Bool) -> Void)?
    var onOpenAITutor: (() -> Void)?
    var onOpenWebDav: (() -> Void)?
    var onOpenTrash: (() -> Void)?
    var trashCount: Int = 0
    var onExportMathnote: (() -> Void)?
    var onImportMathnote: (() -> Void)?
    var onOpenCollab: (() -> Void)?
    var onReleaseModelMemory: (() -> Void)?
    var workspaceId: String = "default"

    private let memoryLabel = UILabel()
    private let columns = UIStackView()
    private let barOptionsStack = UIStackView()
    private let barPreviewView = BrushBarSettingsThumbnailView()
    private let quickToolsValueLabel = UILabel()
    private let fontSummary = UILabel()

    @objc private func updateFontSummary() {
        let store = SFFontCatalogStore.shared
        let name = store.ready.first { $0.id == store.defaultFontPostScriptName }?.displayName ?? "苹方"
        fontSummary.text = "\(name) · 已就绪 \(store.ready.count) 款"
    }

    private func showAssetLicenses() {
        let page = UIViewController()
        page.title = "开源许可"
        let text = UITextView()
        text.isEditable = false
        text.font = .preferredFont(forTextStyle: .body)
        text.textContainerInset = UIEdgeInsets(top: 16, left: 16, bottom: 24, right: 16)
        page.view = text
        page.navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak page] _ in
            page?.dismiss(animated: true)
        })
        let nav = UINavigationController(rootViewController: page)
        nav.modalPresentationStyle = .formSheet
        present(nav, animated: true)
        DispatchQueue.global(qos: .utility).async {
            let notices = ["fluent_smileys/LICENSE", "phosphor/LICENSE", "OFL", "Unicode"].compactMap { name -> String? in
                guard let url = Bundle.main.url(forResource: name, withExtension: "txt", subdirectory: "stickers") else { return nil }
                return try? String(contentsOf: url, encoding: .utf8)
            }.joined(separator: "\n\n")
            DispatchQueue.main.async {
                text.text = "Microsoft Fluent UI Emoji · MIT\nPhosphor Icons · MIT\n\n霞鹜文楷 Lite、Patrick Hand、Caveat、JetBrains Mono · SIL Open Font License 1.1\nhttps://openfontlicense.org/open-font-license-official-text/\n\n" + notices
            }
        }
    }

    private let modalPythonValueLabel = UILabel()
    private let paletteDotsStack = UIStackView()
    private var paletteObserver: NSObjectProtocol?
    private var quickToolsObserver: NSObjectProtocol?
    private var modalPythonObserver: NSObjectProtocol?

    init(state: State) {
        self.state = state
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    private let panel = SFGlassPanelView()
    private let modelName = UILabel()
    private let modelStatus = UILabel()
    private let sessionStatus = UILabel()
    private var memoryTimer: Timer?

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "应用设置"
        let isInNavSheet = (navigationController != nil)
        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        columns.accessibilityIdentifier = "settings.columns"
        columns.axis = .vertical
        columns.spacing = 20
        columns.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(columns)

        var standaloneHeader: UIStackView?
        var standaloneClose: UIButton?
        if isInNavSheet {
            SFDesignTokens.styleForm(view)
            scroll.contentInsetAdjustmentBehavior = .automatic
            view.addSubview(scroll)
        } else {
            view.accessibilityViewIsModal = true
            let backdrop = UIControl()
            backdrop.backgroundColor = UIColor.black.withAlphaComponent(0.16)
            backdrop.frame = view.bounds
            backdrop.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            backdrop.addAction(UIAction { [weak self] _ in self?.dismiss(animated: true) }, for: .touchUpInside)
            view.addSubview(backdrop)
            panel.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(panel)
            let heading = label("应用设置", .title1, weight: .bold)
            heading.accessibilityTraits = .header
            heading.numberOfLines = 1
            heading.adjustsFontSizeToFitWidth = true
            heading.minimumScaleFactor = 0.5
            let subtitle = label("App Settings · 系统配置", .subheadline, color: .secondaryLabel)
            subtitle.numberOfLines = 1
            let titles = vertical([heading, subtitle], gap: 3)
            let close = SFDesignTokens.button(type: .close)
            close.accessibilityLabel = "关闭设置"
            close.addAction(UIAction { [weak self] _ in self?.dismiss(animated: true) }, for: .touchUpInside)
            let header = UIStackView(arrangedSubviews: [titles, close])
            header.alignment = .top
            header.spacing = 12
            header.translatesAutoresizingMaskIntoConstraints = false
            panel.contentView.addSubview(header)
            scroll.contentInsetAdjustmentBehavior = .never
            panel.contentView.addSubview(scroll)
            standaloneHeader = header
            standaloneClose = close
        }
        let left = vertical([], gap: 10)
        let right = vertical([], gap: 10)
        columns.addArrangedSubview(left)
        columns.addArrangedSubview(right)

        left.addArrangedSubview(section("界面与输入", icon: "slider.horizontal.3"))

        // 画笔控件（双布局 + 共享四槽）
        let layoutSeg = UISegmentedControl(items: SFBrushControlLayout.allCases.map(\.displayName))
        layoutSeg.selectedSegmentIndex = state.brushLayout == .quarterWheel ? 0 : 1
        layoutSeg.selectedSegmentTintColor = SFDesignTokens.brandAccent
        layoutSeg.setTitleTextAttributes([.foregroundColor: UIColor.white], for: .selected)
        layoutSeg.accessibilityLabel = "画笔控件布局"
        layoutSeg.addAction(UIAction { [weak self, weak layoutSeg] _ in
            guard let self, let layoutSeg else { return }
            let next: SFBrushControlLayout = layoutSeg.selectedSegmentIndex == 0 ? .quarterWheel : .floatingBar
            self.state.brushLayout = next
            self.barOptionsStack.isHidden = (next != .floatingBar)
            SFBrushControlPreferences.setLayout(next)
            self.onBrushLayoutChanged?(next)
        }, for: .valueChanged)

        let layoutWrap = UIStackView(arrangedSubviews: [layoutSeg])
        layoutWrap.isLayoutMarginsRelativeArrangement = true
        layoutWrap.directionalLayoutMargins = .init(top: 10, leading: 16, bottom: 10, trailing: 16)

        barOptionsStack.axis = .vertical
        barOptionsStack.spacing = 0
        barOptionsStack.isHidden = (state.brushLayout != .floatingBar)

        barPreviewView.showQuick = state.barShowQuickActions
        barPreviewView.showPinSettings = state.barShowPinAndSettings
        barPreviewView.heightAnchor.constraint(equalToConstant: 44).isActive = true
        let previewHint = label("长按玻璃栏边缘，拖到顺手的位置", .caption1, color: .secondaryLabel)
        previewHint.textAlignment = .center
        barOptionsStack.addArrangedSubview(padded(vertical([barPreviewView, previewHint], gap: 6), inset: 10))
        barOptionsStack.addArrangedSubview(hairline(leading: 16))
        barOptionsStack.addArrangedSubview(toggle("显示快捷工具", icon: "sparkles", value: state.barShowQuickActions,
                                                 hint: "整组显示或隐藏 ∑、GeoGebra、计算器、AI 助教") { [weak self] on in
            guard let self else { return }
            self.state.barShowQuickActions = on
            self.barPreviewView.showQuick = on
            SFBrushControlPreferences.setBarShowsQuickActions(on)
            self.onBarShowQuickChanged?(on)
        })
        barOptionsStack.addArrangedSubview(hairline(leading: 50))
        barOptionsStack.addArrangedSubview(toggle("显示固定与设置", icon: "pin", value: state.barShowPinAndSettings,
                                                 hint: "整组显示或隐藏 Pin 和设置按钮") { [weak self] on in
            guard let self else { return }
            self.state.barShowPinAndSettings = on
            self.barPreviewView.showPinSettings = on
            SFBrushControlPreferences.setBarShowsPinAndSettings(on)
            self.onBarShowPinSettingsChanged?(on)
        })
        barOptionsStack.addArrangedSubview(hairline(leading: 50))
        let resetBarBtn = action("恢复玻璃栏位置", icon: "arrow.counterclockwise") { [weak self] in
            self?.onResetBarPosition?()
        }
        barOptionsStack.addArrangedSubview(padded(vertical([resetBarBtn], gap: 0), inset: 10))

        let quickSlotsRow = SFDesignTokens.button()
        quickSlotsRow.accessibilityLabel = "画笔快捷动作"
        let qsArrow = UIImageView(image: UIImage(systemName: "chevron.right", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)))
        qsArrow.tintColor = .tertiaryLabel
        let qsContent = row("画笔快捷动作", icon: "square.grid.2x2", accessory: qsArrow)
        qsContent.isUserInteractionEnabled = false
        qsContent.translatesAutoresizingMaskIntoConstraints = false
        quickSlotsRow.addSubview(qsContent)
        NSLayoutConstraint.activate([
            qsContent.topAnchor.constraint(equalTo: quickSlotsRow.topAnchor),
            qsContent.bottomAnchor.constraint(equalTo: quickSlotsRow.bottomAnchor),
            qsContent.leadingAnchor.constraint(equalTo: quickSlotsRow.leadingAnchor),
            qsContent.trailingAnchor.constraint(equalTo: quickSlotsRow.trailingAnchor)
        ])
        quickSlotsRow.configurationUpdateHandler = { btn in qsContent.alpha = btn.isHighlighted ? 0.5 : 1 }
        quickSlotsRow.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            let editor = BrushQuickSlotsSettingsViewController()
            editor.onChanged = { [weak self] in self?.onQuickSlotsChanged?() }
            let sheet = SFGlassPanelController(root: editor)
            self.present(sheet, animated: true)
        }, for: .touchUpInside)

        let brushCard = card([
            layoutWrap,
            toggle("固定展开", icon: "pencil.tip.crop.circle", value: state.brushWheelPinned,
                   hint: "选色或调档后是否保持展开") { [weak self] on in
                self?.state.brushWheelPinned = on
                self?.onBrushWheelPinnedChanged?(on)
            },
            barOptionsStack,
            quickSlotsRow
        ])
        left.addArrangedSubview(brushCard)
        left.setCustomSpacing(16, after: brushCard)

        let wheelScaleCard = makeWheelScaleCard()
        left.addArrangedSubview(wheelScaleCard)
        left.setCustomSpacing(16, after: wheelScaleCard)

        let quickToolsRow = makeValueNavigationRow(
            title: "右侧快捷工具",
            icon: "square.grid.2x2",
            trailingView: quickToolsValueLabel,
            hint: "配置圆盘、条形、隐藏及三套独立工具清单"
        ) { [weak self] in
            guard let self else { return }
            let editor = QuickToolsSettingsViewController(workspaceId: self.workspaceId)
            editor.onChanged = { [weak self] in
                self?.refreshQuickToolsSummary()
                self?.onQuickToolsChanged?()
            }
            self.present(editor, animated: true)
        }

        paletteDotsStack.axis = .horizontal
        paletteDotsStack.spacing = 4
        paletteDotsStack.alignment = .center
        refreshPaletteDots()
        let paletteRow = makeValueNavigationRow(
            title: "画笔色板",
            icon: "eyedropper",
            trailingView: paletteDotsStack,
            hint: "原地编辑六个全局画笔色位"
        ) { [weak self] in
            guard let self else { return }
            if let custom = self.onOpenPaletteEditor {
                self.dismiss(animated: true, completion: custom)
            } else {
                let editor = InkPaletteEditorViewController()
                editor.onSaved = { [weak self] _, _, _ in self?.refreshPaletteDots() }
                self.present(editor, animated: true)
            }
        }

        let resetInsertBtn = navigation(
            "插入面板 · 恢复默认排序",
            icon: "arrow.counterclockwise"
        ) { [weak self] in
            SFInsertHubLayoutStore.reset()
            let toast = SFGlassDialog(title: "已恢复插入面板默认排序", message: nil, preferredStyle: .alert)
            toast.addAction(SFDialogAction(title: "好", style: .default, allowsCommandReturn: true))
            self?.present(toast, animated: true)
        }

        let inputs = card([
            quickToolsRow,
            paletteRow,
            resetInsertBtn,
            toggle("隐藏系统状态栏", icon: "rectangle.fill", value: state.hideStatusBar,
                   hint: "在笔记工作区隐藏顶部状态栏并收紧边距") { [weak self] on in
                self?.state.hideStatusBar = on
                UserDefaults.standard.set(on, forKey: Self.hideStatusBarKey)
                NotificationCenter.default.post(name: .sfStatusBarPreferenceDidChange, object: nil)
                self?.onHideStatusBarChanged?(on)
            },
            toggle("隐藏工具坞色点", icon: "circle", subtitle: "用撤销、重做之后的分隔条显示当前笔色",
                   value: state.hideDockInkColors,
                   hint: "隐藏中央工具坞三枚快捷色点") { [weak self] on in
                self?.state.hideDockInkColors = on
                SFDockPreferences.setHideInkColors(on)
            },
            toggle("书写时自动收起左上角胶囊", icon: "books.vertical",
                   subtitle: "进入工作区、落笔、轻点空白处或展开后闲置 4 秒时收起。轻点圆形按钮可展开。",
                   value: state.autoCollapseTopLeftPill,
                   hint: "开启后书写时左上角收为 50×50 圆形按钮") { [weak self] on in
                self?.state.autoCollapseTopLeftPill = on
                SFTopLeftPillPreferences.setAutoCollapseEnabled(on)
            },
            toggle("仅 Apple Pencil 书写", icon: "pencil", value: state.pencilOnlyMode,
                   hint: "手指仅用于平移和缩放") { [weak self] on in
                self?.state.pencilOnlyMode = on
                self?.onPencilOnlyChanged?(on)
            },
            toggle("性能监控 HUD", icon: "chart.xyaxis.line", value: state.showPerfHUD,
                   hint: "在画布显示帧率、内存与瓦片数量") { [weak self] on in
                self?.state.showPerfHUD = on
                self?.onPerfHUDChanged?(on)
            },
            toggle("悬浮窗尺寸提示", icon: "ruler",
                   subtitle: "缩放悬浮窗或调整构图比例时显示实时宽高",
                   value: state.showResizeHUD,
                   hint: "开启后缩放悬浮窗时显示实时宽高胶囊") { [weak self] on in
                self?.state.showResizeHUD = on
                SFDesignTokens.isResizeHUDEnabled = on
            }
        ])
        refreshQuickToolsSummary()
        paletteObserver = NotificationCenter.default.addObserver(forName: .sfInkPaletteDidChange, object: nil, queue: .main) { [weak self] _ in
            self?.refreshPaletteDots()
        }
        quickToolsObserver = NotificationCenter.default.addObserver(forName: .sfQuickToolsConfigDidChange, object: nil, queue: .main) { [weak self] _ in
            self?.refreshQuickToolsSummary()
        }
        left.addArrangedSubview(inputs)
        left.setCustomSpacing(20, after: inputs)
        style(memoryLabel, .subheadline, weight: .semibold)
        style(sessionStatus, .caption1, color: .secondaryLabel)
        let release = action("释放内存", icon: "arrow.counterclockwise") { [weak self] in
            self?.onReleaseModelMemory?()
            self?.refreshMemory()
        }
        release.accessibilityHint = "卸载公式识别会话，下次识别时重新加载"
        let usage = SFAdaptiveActionStack(arrangedSubviews: [vertical([memoryLabel, sessionStatus], gap: 3), release])
        usage.minimumHorizontalWidth = 295
        usage.spacing = 8
        release.setContentCompressionResistancePriority(.required, for: .horizontal)
        left.addArrangedSubview(card([padded(usage, inset: 14)]))
        left.addArrangedSubview(card([navigation("重命名当前笔记", icon: "square.and.pencil", onRenameNotebook)]))

        right.addArrangedSubview(section("公式 OCR 模型", icon: "text.viewfinder"))
        style(modelName, .headline)
        style(modelStatus, .subheadline, weight: .medium)
        let sources = action("镜像源") { [weak self] in self?.openModel(mirrors: true) }
        let manage = action("管理模型", icon: "gearshape.fill") { [weak self] in self?.openModel(mirrors: false) }
        let tools = SFAdaptiveActionStack(arrangedSubviews: [sources, manage])
        tools.minimumHorizontalWidth = 255
        tools.spacing = 10
        tools.distribution = .fillEqually
        let model = card([padded(vertical([modelName, modelStatus, tools], gap: 9), inset: 16)])
        right.addArrangedSubview(model)
        right.setCustomSpacing(22, after: model)
        right.addArrangedSubview(section("数据与备份", icon: "icloud"))
        let trashRowTitle = trashCount > 0 ? "回收站（\(trashCount)）" : "回收站"
        right.addArrangedSubview(card([
            navigation("WebDAV 同步", icon: "icloud", onOpenWebDav),
            navigation(trashRowTitle, icon: "trash", onOpenTrash),
            navigation("备份 .mathnote", icon: "square.and.arrow.up", onExportMathnote),
            navigation("恢复 .mathnote", icon: "square.and.arrow.down") { [weak self] in
                guard let self else { return }
                let alert = SFGlassDialog(
                    title: "恢复 .mathnote 备份",
                    message: "将打开文件选择器导入备份文件，仅在确认并校验通过后替换对应内容。取消或无效文件不会修改当前笔记。",
                    preferredStyle: .alert
                )
                alert.addAction(SFDialogAction(title: "取消", style: .cancel))
                alert.addAction(SFDialogAction(title: "选择备份文件", style: .default) { [weak self] _ in
                    self?.onImportMathnote?()
                })
                self.present(alert, animated: true)
            }
        ]))
        right.setCustomSpacing(20, after: right.arrangedSubviews.last!)
        right.addArrangedSubview(section("新手指引与帮助", icon: "questionmark.circle"))
        let guideStore = SFOnboardingStore.shared
        var rows: [UIView] = [
            navigation("使用指南", icon: "questionmark.circle", onOpenGuide),
            navigation("重新查看新手指引", icon: "arrow.counterclockwise", onReplayOnboarding),
            navigation(guideStore.practiceStep == 0 ? "动手练习" : "继续动手练习", icon: "sparkles", onPractice)
        ]
        for preference in SFOnboardingStore.Preference.allCases {
            rows.append(toggle(preference.rawValue, icon: "slider.horizontal.3", value: guideStore[preference],
                               hint: "仅影响自动提示，仍可从使用指南主动查看") { enabled in
                guideStore[preference] = enabled
            })
        }
        rows.append(navigation("重置全部指引进度", icon: "arrow.counterclockwise", onResetGuide))
        right.addArrangedSubview(card(rows))
        right.addArrangedSubview(section("书写与显示", icon: "slider.horizontal.3"))

        let geoQualitySeg = UISegmentedControl(items: SFGeoGebraExportQuality.allCases.map(\.displayName))
        geoQualitySeg.selectedSegmentIndex = SFGeoGebraExportQuality.loadPreferred().rawValue
        geoQualitySeg.selectedSegmentTintColor = SFDesignTokens.brandAccent
        geoQualitySeg.setTitleTextAttributes([.foregroundColor: UIColor.white], for: .selected)
        geoQualitySeg.accessibilityLabel = "GeoGebra 卡片清晰度"
        geoQualitySeg.accessibilityHint = "仅对新插入或重新编辑保存的卡片生效；超清模式会增加单页体积"
        geoQualitySeg.addAction(UIAction { [weak geoQualitySeg] _ in
            guard let geoQualitySeg,
                  let quality = SFGeoGebraExportQuality(rawValue: geoQualitySeg.selectedSegmentIndex) else { return }
            quality.savePreferred()
        }, for: .valueChanged)
        let geoQualityTitle = label("GeoGebra 卡片清晰度", .body)
        let geoQualitySubtitle = label("仅对新插入或重新编辑保存的卡片生效；超清模式会增加单页体积。", .footnote, color: .secondaryLabel)
        let geoQualityHead = UIStackView(arrangedSubviews: [symbol("function"), vertical([geoQualityTitle, geoQualitySubtitle], gap: 2)])
        geoQualityHead.alignment = .center
        geoQualityHead.spacing = 12
        let geoQualityBlock = padded(vertical([geoQualityHead, geoQualitySeg], gap: 10), inset: 10)

        fontSummary.font = .preferredFont(forTextStyle: .caption1)
        fontSummary.adjustsFontSizeToFitWidth = true
        fontSummary.textColor = .secondaryLabel
        updateFontSummary()
        NotificationCenter.default.addObserver(self, selector: #selector(updateFontSummary), name: .sfFontCatalogDidChange, object: nil)
        let fontRow = makeValueNavigationRow(title: "笔记字体与按需下载", icon: "textformat", trailingView: fontSummary, hint: "预览、下载和设置新建文本卡片的字体") { [weak self] in
            self?.present(FontManagerViewController().makeFormSheetNavigationController(), animated: true)
        }
        let modalPythonRow = makeValueNavigationRow(
            title: "Python 云端引擎（Modal）",
            icon: "cpu",
            trailingView: modalPythonValueLabel,
            hint: "配置私有 Modal 地址与 Keychain Proxy Token"
        ) { [weak self] in
            guard let self else { return }
            let editor = SFModalPythonSettingsViewController()
            editor.onConfigChanged = { [weak self] in self?.refreshModalPythonSummary() }
            self.present(editor.makeFormSheetNavigationController(), animated: true)
        }
        refreshModalPythonSummary()
        modalPythonObserver = NotificationCenter.default.addObserver(forName: .sfModalPythonConfigDidChange, object: nil, queue: .main) { [weak self] _ in
            self?.refreshModalPythonSummary()
        }

        right.addArrangedSubview(card([
            fontRow,
            geoQualityBlock,
            toggle("关闭玻璃折射", icon: "rectangle.fill",
                   subtitle: "关闭液态玻璃边缘折射，改用简洁磨砂材质",
                   value: SFDesignTokens.isGlassRefractionDisabled,
                   hint: "关闭原生液态玻璃折射，改用简洁磨砂材质") { on in
                SFDesignTokens.isGlassRefractionDisabled = on
            },
            toggle("纸张随系统深色模式", icon: "doc.richtext",
                   subtitle: "深色模式下浅色纸张自动适配为深炭灰底与柔和格线，不改变原笔记本主题",
                   value: SFPaperAppearance.followSystemDark(),
                   hint: "开启后浅色纸张随系统深色模式自动变暗") { on in
                SFPaperAppearance.setFollowSystemDark(on)
            },
            navigation("纸张底纸与常用色", icon: "doc.richtext", onOpenPaperSettings),
            navigation("AI 教学助教配置", icon: "sparkles", onOpenAITutor),
            modalPythonRow,
            navigation("局域网课堂协作", icon: "person.2", onOpenCollab)
        ]))
        right.addArrangedSubview(card([navigation("关于与开源许可", icon: "doc.richtext") { [weak self] in self?.showAssetLicenses() }]))
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        let footer = label("SampiFolio  \(version) (\(build))", .caption1, color: .secondaryLabel)
        footer.textAlignment = .center
        left.addArrangedSubview(footer)

        let safe = view.safeAreaLayoutGuide
        if isInNavSheet {
            NSLayoutConstraint.activate([
                scroll.topAnchor.constraint(equalTo: safe.topAnchor),
                scroll.bottomAnchor.constraint(equalTo: safe.bottomAnchor),
                scroll.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
                scroll.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
                columns.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 12),
                columns.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -20),
                columns.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 16),
                columns.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -16),
                columns.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -32)
            ])
        } else if let header = standaloneHeader, let close = standaloneClose {
            let width = panel.widthAnchor.constraint(equalToConstant: 808)
            let height = panel.heightAnchor.constraint(equalToConstant: 598)
            width.priority = UILayoutPriority(999)
            height.priority = UILayoutPriority(999)
            let body = panel.contentView
            NSLayoutConstraint.activate([
                width, height,
                panel.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
                panel.centerYAnchor.constraint(equalTo: safe.centerYAnchor),
                panel.widthAnchor.constraint(lessThanOrEqualTo: safe.widthAnchor, constant: -24),
                panel.heightAnchor.constraint(lessThanOrEqualTo: safe.heightAnchor, constant: -24),
                close.widthAnchor.constraint(equalToConstant: 44),
                close.heightAnchor.constraint(equalToConstant: 44),
                header.topAnchor.constraint(equalTo: body.topAnchor, constant: 22),
                header.leadingAnchor.constraint(equalTo: body.leadingAnchor, constant: 24),
                header.trailingAnchor.constraint(equalTo: body.trailingAnchor, constant: -20),
                scroll.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 12),
                scroll.bottomAnchor.constraint(equalTo: body.bottomAnchor, constant: -16),
                scroll.leadingAnchor.constraint(equalTo: body.leadingAnchor, constant: 16),
                scroll.trailingAnchor.constraint(equalTo: body.trailingAnchor, constant: -16),
                columns.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 10),
                columns.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -10),
                columns.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 8),
                columns.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -8),
                columns.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -16)
            ])
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let hostWidth = (navigationController != nil) ? view.bounds.width : panel.bounds.width
        let wide = hostWidth >= 710 && traitCollection.preferredContentSizeCategory <= .extraLarge
        let axis: NSLayoutConstraint.Axis = wide ? .horizontal : .vertical
        if columns.axis != axis {
            columns.axis = axis
            columns.distribution = wide ? .fillEqually : .fill
            columns.alignment = wide ? .top : .fill
        }
    }

    override func accessibilityPerformEscape() -> Bool {
        dismiss(animated: true)
        return true
    }

    override var keyCommands: [UIKeyCommand]? {
        [SFGlassComponents.escapeKeyCommand(action: #selector(handleEscapeKey))]
    }

    @objc private func handleEscapeKey() {
        dismiss(animated: true)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refreshMemory()
        refreshModalPythonSummary()
        modelName.text = FormulaRecognitionService.shared.selectedModel.displayName
        modelStatus.text = "正在检查模型…"
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let service = FormulaRecognitionService.shared
            let installed = service.resolvedInstalledModel()
            let current = installed ?? service.selectedModel
            let store = service.store(for: current)
            var status = store.isDownloading ? "正在下载" : "未安装 · 使用 Apple Vision"
            if installed != nil {
                status = "已安装 · 本地推理"
                if let info = store.readMetadata() {
                    let bytes = info.onnxSizeBytes + (info.decoderSizeBytes ?? 0) + info.tokenizerSizeBytes
                    status += " · " + ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
                }
            }
            let summary = status
            DispatchQueue.main.async { [weak self] in
                self?.modelName.text = current.displayName
                self?.modelStatus.text = summary
                self?.modelStatus.textColor = installed == nil ? .secondaryLabel : .systemGreen
            }
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        memoryTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            self?.refreshMemory()
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        memoryTimer?.invalidate()
        memoryTimer = nil
    }

    deinit {
        if let paletteObserver { NotificationCenter.default.removeObserver(paletteObserver) }
        if let quickToolsObserver { NotificationCenter.default.removeObserver(quickToolsObserver) }
        if let modalPythonObserver { NotificationCenter.default.removeObserver(modalPythonObserver) }
    }

    private func makeWheelScaleCard() -> UIView {
        let heading = label("圆盘大小", .subheadline, weight: .semibold)
        heading.accessibilityTraits = .header
        let headingWrap = padded(vertical([heading], gap: 0), inset: 10)

        let brushRow = makeWheelScaleRow(
            title: "左下画笔圆盘",
            baselineLabel: "基准 224 pt",
            getPercent: { SFBrushControlPreferences.wheelScalePercent() },
            setPercent: { SFBrushControlPreferences.setWheelScalePercent($0) },
            resetPercent: { SFBrushControlPreferences.resetWheelScale() }
        )
        let quickRow = makeWheelScaleRow(
            title: "右侧快捷圆盘",
            baselineLabel: "双圈 196 / 单圈 128 pt",
            getPercent: { SFQuickToolsPreferences.wheelScalePercent() },
            setPercent: { SFQuickToolsPreferences.setWheelScalePercent($0) },
            resetPercent: { SFQuickToolsPreferences.resetWheelScale() }
        )

        let resetAllBtn = SFDesignTokens.button()
        resetAllBtn.configuration = SFDesignTokens.actionConfiguration("恢复两个圆盘默认大小", role: .secondary)
        resetAllBtn.accessibilityHint = "将左右两个圆盘同时恢复为 100%"
        resetAllBtn.addAction(UIAction { [weak self] _ in
            SFBrushControlPreferences.resetWheelScale()
            SFQuickToolsPreferences.resetWheelScale()
            self?.onQuickToolsChanged?()
            brushRow.refresh()
            quickRow.refresh()
        }, for: .touchUpInside)
        let resetWrap = padded(vertical([resetAllBtn], gap: 0), inset: 10)

        return card([headingWrap, brushRow.view, quickRow.view, resetWrap])
    }

    private func makeWheelScaleRow(
        title: String,
        baselineLabel: String,
        getPercent: @escaping () -> Int,
        setPercent: @escaping (Int) -> Void,
        resetPercent: @escaping () -> Void
    ) -> (view: UIView, refresh: () -> Void) {
        let titleLabel = label(title, .body)
        let subLabel = label(baselineLabel, .caption1, color: .secondaryLabel)
        let valueLabel = label("\(getPercent())%", .subheadline, weight: .semibold, color: SFDesignTokens.brandText)
        valueLabel.font = .monospacedDigitSystemFont(ofSize: 15, weight: .semibold)
        valueLabel.textAlignment = .right
        valueLabel.setContentHuggingPriority(.required, for: .horizontal)

        let titleRow = UIStackView(arrangedSubviews: [vertical([titleLabel, subLabel], gap: 1), valueLabel])
        titleRow.alignment = .center
        titleRow.spacing = 8

        let minusBtn = SFDesignTokens.button()
        minusBtn.setImage(UIImage(systemName: "minus", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)), for: .normal)
        minusBtn.accessibilityLabel = "缩小\(title)"
        minusBtn.widthAnchor.constraint(equalToConstant: 36).isActive = true
        minusBtn.heightAnchor.constraint(equalToConstant: 36).isActive = true

        let slider = UISlider()
        slider.minimumValue = Float(SFBrushControlPreferences.minScalePercent)
        slider.maximumValue = Float(SFBrushControlPreferences.maxScalePercent)
        slider.value = Float(getPercent())
        slider.tintColor = SFDesignTokens.brandAccent
        slider.accessibilityLabel = "\(title)大小百分比"
        slider.setContentHuggingPriority(.defaultLow, for: .horizontal)
        slider.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let plusBtn = SFDesignTokens.button()
        plusBtn.setImage(UIImage(systemName: "plus", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)), for: .normal)
        plusBtn.accessibilityLabel = "放大\(title)"
        plusBtn.widthAnchor.constraint(equalToConstant: 36).isActive = true
        plusBtn.heightAnchor.constraint(equalToConstant: 36).isActive = true

        let resetBtn = SFDesignTokens.button()
        resetBtn.setImage(UIImage(systemName: "arrow.counterclockwise", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)), for: .normal)
        resetBtn.tintColor = .secondaryLabel
        resetBtn.accessibilityLabel = "重置\(title)为 100%"
        resetBtn.widthAnchor.constraint(equalToConstant: 36).isActive = true
        resetBtn.heightAnchor.constraint(equalToConstant: 36).isActive = true

        let applyUI: (Int) -> Void = { [weak slider, weak minusBtn, weak plusBtn, weak resetBtn, weak valueLabel] pct in
            guard let slider, let minusBtn, let plusBtn, let resetBtn, let valueLabel else { return }
            let snapped = SFBrushControlPreferences.sanitizeScalePercent(pct)
            slider.value = Float(snapped)
            valueLabel.text = "\(snapped)%"
            slider.accessibilityValue = "\(snapped)%"
            minusBtn.isEnabled = snapped > SFBrushControlPreferences.minScalePercent
            plusBtn.isEnabled = snapped < SFBrushControlPreferences.maxScalePercent
            resetBtn.isEnabled = snapped != SFBrushControlPreferences.defaultScalePercent
        }
        applyUI(getPercent())

        slider.addAction(UIAction { [weak slider] _ in
            guard let slider else { return }
            let snapped = SFBrushControlPreferences.sanitizeScalePercent(Int(slider.value.rounded()))
            applyUI(snapped)
            setPercent(snapped)
        }, for: .valueChanged)
        minusBtn.addAction(UIAction { _ in
            let next = SFBrushControlPreferences.sanitizeScalePercent(getPercent() - SFBrushControlPreferences.scaleStepPercent)
            applyUI(next)
            setPercent(next)
        }, for: .touchUpInside)
        plusBtn.addAction(UIAction { _ in
            let next = SFBrushControlPreferences.sanitizeScalePercent(getPercent() + SFBrushControlPreferences.scaleStepPercent)
            applyUI(next)
            setPercent(next)
        }, for: .touchUpInside)
        resetBtn.addAction(UIAction { _ in
            resetPercent()
            applyUI(getPercent())
        }, for: .touchUpInside)

        let controlRow = UIStackView(arrangedSubviews: [minusBtn, slider, plusBtn, resetBtn])
        controlRow.alignment = .center
        controlRow.spacing = 6

        let stack = vertical([titleRow, controlRow], gap: 8)
        let wrap = padded(stack, inset: 10)
        return (wrap, { applyUI(getPercent()) })
    }

    private func refreshQuickToolsSummary() {
        let layout = SFQuickToolsPreferences.layout()
        state.quickToolsLayout = layout
        quickToolsValueLabel.font = .preferredFont(forTextStyle: .subheadline)
        quickToolsValueLabel.adjustsFontForContentSizeCategory = true
        quickToolsValueLabel.textColor = .secondaryLabel
        quickToolsValueLabel.text = layout.displayName
    }

    private func refreshModalPythonSummary() {
        let configured = SFModalPythonConfig.shared.isConfigured
        modalPythonValueLabel.font = .preferredFont(forTextStyle: .subheadline)
        modalPythonValueLabel.adjustsFontForContentSizeCategory = true
        modalPythonValueLabel.text = configured ? "已配置" : "未配置"
        modalPythonValueLabel.textColor = configured ? .systemGreen : .secondaryLabel
    }

    private func refreshPaletteDots() {
        paletteDotsStack.arrangedSubviews.forEach {
            paletteDotsStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        for argb in SFInkPaletteStore.loadColors() {
            let dot = UIView()
            dot.backgroundColor = SFInkPaletteStore.color(from: argb)
            dot.layer.cornerRadius = 6
            dot.layer.borderWidth = 0.5
            SFDesignTokens.setBorder(dot, color: UIColor.label.withAlphaComponent(0.18), width: dot.layer.borderWidth)
            dot.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                dot.widthAnchor.constraint(equalToConstant: 12),
                dot.heightAnchor.constraint(equalToConstant: 12)
            ])
            paletteDotsStack.addArrangedSubview(dot)
        }
    }

    private func makeValueNavigationRow(
        title: String,
        icon: String,
        trailingView: UIView,
        hint: String,
        onTap: @escaping () -> Void
    ) -> UIButton {
        let button = SFDesignTokens.button()
        button.accessibilityLabel = title
        button.accessibilityHint = hint
        let arrow = UIImageView(image: UIImage(systemName: "chevron.right", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)))
        arrow.tintColor = .tertiaryLabel
        let tail = UIStackView(arrangedSubviews: [trailingView, arrow])
        tail.alignment = .center
        tail.spacing = 6
        let content = row(title, icon: icon, accessory: tail)
        content.isUserInteractionEnabled = false
        content.translatesAutoresizingMaskIntoConstraints = false
        button.addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: button.topAnchor),
            content.bottomAnchor.constraint(equalTo: button.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: button.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: button.trailingAnchor)
        ])
        button.configurationUpdateHandler = { btn in content.alpha = btn.isHighlighted ? 0.5 : 1 }
        button.addAction(UIAction { _ in onTap() }, for: .touchUpInside)
        return button
    }

    private func refreshMemory() {
        memoryLabel.text = String(format: "内存占用 %.0f MB", MemoryBudgetCoordinator.currentFootprintMB())
        sessionStatus.text = FormulaRecognitionService.shared.isModelResident ? "推理会话已加载" : "推理会话未加载"
    }

    private func openModel(mirrors: Bool) {
        let mgr = FormulaModelManagerViewController()
        mgr.opensDownloadSources = mirrors
        mgr.onModelChanged = { [weak self] in
            self?.modelName.text = FormulaRecognitionService.shared.selectedModel.displayName
        }
        mgr.navigationItem.rightBarButtonItem = UIBarButtonItem(
            image: UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .bold)),
            style: .plain,
            target: self,
            action: #selector(closeSettingsModal)
        )
        if let nav = navigationController {
            nav.pushViewController(mgr, animated: true)
        } else {
            let nav = UINavigationController(rootViewController: mgr)
            nav.modalPresentationStyle = .formSheet
            present(nav, animated: true)
        }
    }

    @objc func closeSettingsModal() {
        dismiss(animated: true)
    }

    private func style(_ label: UILabel, _ font: UIFont.TextStyle, weight: UIFont.Weight = .regular,
                       color: UIColor = .label) {
        let size = UIFont.preferredFont(forTextStyle: font, compatibleWith: UITraitCollection(preferredContentSizeCategory: .large)).pointSize
        label.font = UIFontMetrics(forTextStyle: font).scaledFont(for: .systemFont(ofSize: size, weight: weight))
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 0
        label.textColor = color
    }

    private func label(_ text: String, _ font: UIFont.TextStyle, weight: UIFont.Weight = .regular,
                       color: UIColor = .label) -> UILabel {
        let result = UILabel()
        result.text = text
        style(result, font, weight: weight, color: color)
        return result
    }

    private func vertical(_ items: [UIView], gap: CGFloat) -> UIStackView {
        let stack = UIStackView(arrangedSubviews: items)
        stack.axis = .vertical
        stack.spacing = gap
        return stack
    }

    private func padded(_ stack: UIStackView, inset: CGFloat) -> UIStackView {
        stack.isLayoutMarginsRelativeArrangement = true
        stack.directionalLayoutMargins = .init(top: inset, leading: 16, bottom: inset, trailing: 16)
        return stack
    }

    private func symbol(_ name: String) -> UIImageView {
        let image = UIImageView(image: UIImage(systemName: name, withConfiguration: SFDesignTokens.actionSymbolConfiguration))
        image.contentMode = .scaleAspectFit
        image.tintColor = .label
        image.widthAnchor.constraint(equalToConstant: 22).isActive = true
        return image
    }

    private func section(_ text: String, icon: String) -> UIView {
        let heading = label(text, .subheadline, weight: .semibold)
        heading.accessibilityTraits = .header
        let row = UIStackView(arrangedSubviews: [symbol(icon), heading])
        row.alignment = .center
        row.spacing = 9
        return padded(row, inset: 0)
    }

    private func card(_ rows: [UIView]) -> UIView {
        SFGlassComponents.card(rows, displayScale: traitCollection.displayScale)
    }

    private func row(_ text: String, icon: String, accessory: UIView) -> UIStackView {
        let title = label(text, .body)
        title.isAccessibilityElement = false
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        accessory.setContentCompressionResistancePriority(.required, for: .horizontal)
        accessory.setContentHuggingPriority(.required, for: .horizontal)
        let stack = UIStackView(arrangedSubviews: [symbol(icon), title, accessory])
        stack.spacing = 12
        stack.alignment = .center
        stack.heightAnchor.constraint(greaterThanOrEqualToConstant: 52).isActive = true
        return padded(stack, inset: 10)
    }

    private func toggle(_ text: String, icon: String, subtitle: String? = nil, value: Bool, hint: String,
                        changed: @escaping (Bool) -> Void) -> UIView {
        let control = UISwitch()
        control.isOn = value
        control.onTintColor = SFDesignTokens.switchTint
        control.accessibilityLabel = text
        control.accessibilityHint = hint
        control.addAction(UIAction { [weak control] _ in
            if let control { changed(control.isOn) }
        }, for: .valueChanged)
        if let subtitle, !subtitle.isEmpty {
            return SFGlassComponents.row(text, icon: icon, subtitle: subtitle, accessory: control)
        }
        return row(text, icon: icon, accessory: control)
    }

    private func navigation(_ text: String, icon: String, _ open: (() -> Void)?) -> UIButton {
        let button = SFDesignTokens.button()
        button.accessibilityLabel = text
        let arrow = UIImageView(image: UIImage(systemName: "chevron.right", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)))
        arrow.tintColor = .tertiaryLabel
        let content = row(text, icon: icon, accessory: arrow)
        content.isUserInteractionEnabled = false
        content.translatesAutoresizingMaskIntoConstraints = false
        button.addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: button.topAnchor),
            content.bottomAnchor.constraint(equalTo: button.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: button.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: button.trailingAnchor)
        ])
        button.configurationUpdateHandler = { button in content.alpha = button.isHighlighted ? 0.5 : 1 }
        button.addAction(UIAction { [weak self] _ in self?.dismiss(animated: true, completion: open) }, for: .touchUpInside)
        return button
    }

    private func hairline(leading: CGFloat) -> UIView {
        let inset = UIView()
        let line = UIView()
        line.translatesAutoresizingMaskIntoConstraints = false
        line.backgroundColor = .separator
        inset.addSubview(line)
        NSLayoutConstraint.activate([
            line.leadingAnchor.constraint(equalTo: inset.leadingAnchor, constant: leading),
            line.trailingAnchor.constraint(equalTo: inset.trailingAnchor, constant: -16),
            line.topAnchor.constraint(equalTo: inset.topAnchor),
            line.bottomAnchor.constraint(equalTo: inset.bottomAnchor),
            line.heightAnchor.constraint(equalToConstant: 1 / max(1, traitCollection.displayScale))
        ])
        return inset
    }

    private func action(_ text: String, icon: String? = nil, run: @escaping () -> Void) -> UIButton {
        var config = UIButton.Configuration.gray()
        config.cornerStyle = .capsule
        config.baseForegroundColor = .label
        config.title = text
        config.buttonSize = .small
        config.titleLineBreakMode = .byWordWrapping
        config.image = icon.flatMap { UIImage(systemName: $0) }
        config.imagePadding = 5
        let button = SFDesignTokens.button(configuration: config, primaryAction: UIAction { _ in run() })
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        return button
    }
}

/// Compact live thumbnail preview of the 4-group capsule floating glass bar inside App Settings.
private final class BrushBarSettingsThumbnailView: UIView {
    var showQuick: Bool = true { didSet { setNeedsDisplay() } }
    var showPinSettings: Bool = true { didSet { setNeedsDisplay() } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let barH: CGFloat = 30
        let totalGroups = 2 + (showQuick ? 1 : 0) + (showPinSettings ? 1 : 0)
        let barW = min(rect.width - 12, CGFloat(totalGroups) * 58 + 20)
        let barRect = CGRect(x: (rect.width - barW) * 0.5, y: (rect.height - barH) * 0.5, width: barW, height: barH)
        let pill = UIBezierPath(roundedRect: barRect, cornerRadius: barH * 0.5)
        ctx.setFillColor(UIColor.tertiarySystemBackground.resolvedColor(with: traitCollection).withAlphaComponent(0.9).cgColor)
        ctx.addPath(pill.cgPath)
        ctx.fillPath()
        ctx.setStrokeColor(UIColor.separator.resolvedColor(with: traitCollection).cgColor)
        ctx.setLineWidth(0.75)
        ctx.addPath(pill.cgPath)
        ctx.strokePath()

        var x = barRect.minX + 12
        let midY = barRect.midY
        // Group A dots
        let dots: [UIColor] = [.label, SFDesignTokens.brandAccent, .systemRed, .systemGreen]
        for c in dots {
            ctx.setFillColor(c.cgColor)
            ctx.fillEllipse(in: CGRect(x: x, y: midY - 4, width: 8, height: 8))
            x += 11
        }
        func drawSep() {
            x += 4
            ctx.setFillColor(UIColor.separator.resolvedColor(with: traitCollection).cgColor)
            ctx.fill(CGRect(x: x, y: midY - 8, width: 0.75, height: 16))
            x += 8
        }
        drawSep()
        // Group B tapered lines
        for i in 0..<4 {
            let lw = CGFloat(1.2 + Double(i) * 0.9)
            ctx.setStrokeColor((i <= 1 ? SFDesignTokens.brandAccent : UIColor.tertiaryLabel).cgColor)
            ctx.setLineWidth(lw)
            ctx.setLineCap(.round)
            ctx.move(to: CGPoint(x: x, y: midY))
            ctx.addLine(to: CGPoint(x: x + 8, y: midY))
            ctx.strokePath()
            x += 12
        }
        if showQuick {
            drawSep()
            for _ in 0..<4 {
                ctx.setStrokeColor(UIColor.secondaryLabel.cgColor)
                ctx.setLineWidth(1)
                ctx.strokeEllipse(in: CGRect(x: x, y: midY - 5, width: 10, height: 10))
                x += 13
            }
        }
        if showPinSettings {
            drawSep()
            for _ in 0..<2 {
                ctx.setFillColor(UIColor.secondaryLabel.withAlphaComponent(0.55).cgColor)
                ctx.fillEllipse(in: CGRect(x: x, y: midY - 4, width: 8, height: 8))
                x += 12
            }
        }
    }
}

/// Shared 4-slot quick action configurator (`画笔快捷动作`) used by both wheel and floating bar.
final class BrushQuickSlotsSettingsViewController: UIViewController {
    var onChanged: (() -> Void)?
    private let listStack = UIStackView()
    private let previewStack = UIStackView()

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "画笔快捷动作"
        SFDesignTokens.styleForm(view)

        let heading = SFDesignTokens.sectionLabel("画笔快捷动作")
        let desc = UILabel()
        desc.text = "圆盘内圈（从右下向左上 12°→78°）与悬浮玻璃栏共用以下四个动作。选择已被占用的动作将自动互换槽位。"
        desc.font = .preferredFont(forTextStyle: .footnote)
        desc.adjustsFontForContentSizeCategory = true
        desc.textColor = .secondaryLabel
        desc.numberOfLines = 0

        previewStack.axis = .horizontal
        previewStack.alignment = .center
        previewStack.distribution = .equalCentering
        previewStack.isLayoutMarginsRelativeArrangement = true
        previewStack.directionalLayoutMargins = .init(top: 12, leading: 20, bottom: 12, trailing: 20)
        SFDesignTokens.styleContentSurface(previewStack)

        listStack.axis = .vertical
        listStack.spacing = 8

        let resetBtn = SFDesignTokens.button()
        var rcfg = UIButton.Configuration.gray()
        rcfg.title = "恢复默认排列"
        rcfg.image = UIImage(systemName: "arrow.counterclockwise")
        rcfg.imagePadding = 6
        rcfg.cornerStyle = .capsule
        rcfg.baseForegroundColor = .label
        resetBtn.configuration = rcfg
        resetBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        resetBtn.addAction(UIAction { [weak self] _ in
            SFBrushControlPreferences.resetQuickSlots()
            self?.reloadSlots()
            self?.onChanged?()
        }, for: .touchUpInside)

        let root = UIStackView(arrangedSubviews: [heading, desc, previewStack, listStack, resetBtn])
        root.axis = .vertical
        root.spacing = 14
        root.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(root)
        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 16),
            root.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            root.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            root.bottomAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16)
        ])
        reloadSlots()
    }

    private func reloadSlots() {
        let slots = SFBrushControlPreferences.quickSlots()
        previewStack.arrangedSubviews.forEach { previewStack.removeArrangedSubview($0); $0.removeFromSuperview() }
        listStack.arrangedSubviews.forEach { listStack.removeArrangedSubview($0); $0.removeFromSuperview() }

        for action in slots {
            let circle = UIView()
            circle.layer.cornerRadius = 18
            circle.layer.borderWidth = 1.2
            SFDesignTokens.setBorder(circle, color: SFDesignTokens.brandAccent, width: circle.layer.borderWidth)
            circle.translatesAutoresizingMaskIntoConstraints = false
            circle.widthAnchor.constraint(equalToConstant: 36).isActive = true
            circle.heightAnchor.constraint(equalToConstant: 36).isActive = true
            let icon = UIImageView(image: UIImage(systemName: action.sfSymbolName, withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold)))
            icon.tintColor = SFDesignTokens.brandAccent
            icon.translatesAutoresizingMaskIntoConstraints = false
            circle.addSubview(icon)
            NSLayoutConstraint.activate([
                icon.centerXAnchor.constraint(equalTo: circle.centerXAnchor),
                icon.centerYAnchor.constraint(equalTo: circle.centerYAnchor)
            ])
            previewStack.addArrangedSubview(circle)
        }

        let angleLabels = ["槽位 1 · 12°", "槽位 2 · 34°", "槽位 3 · 56°", "槽位 4 · 78°"]
        for i in 0..<4 {
            let current = slots[i]
            let rowBox = UIStackView()
            rowBox.alignment = .center
            rowBox.spacing = 12
            rowBox.isLayoutMarginsRelativeArrangement = true
            rowBox.directionalLayoutMargins = .init(top: 8, leading: 14, bottom: 8, trailing: 10)
            SFDesignTokens.styleContentSurface(rowBox)
            rowBox.heightAnchor.constraint(greaterThanOrEqualToConstant: 50).isActive = true

            let badge = SFDesignTokens.makeIconBadge(symbol: current.sfSymbolName, tint: SFDesignTokens.brandAccent, size: 32)
            let slotTitle = UILabel()
            slotTitle.text = angleLabels[i]
            slotTitle.font = .preferredFont(forTextStyle: .subheadline)
            slotTitle.adjustsFontForContentSizeCategory = true
            slotTitle.textColor = .secondaryLabel

            let picker = SFDesignTokens.button()
            var pcfg = UIButton.Configuration.tinted()
            pcfg.title = current.displayName
            pcfg.image = UIImage(systemName: "chevron.down")
            pcfg.imagePlacement = .trailing
            pcfg.imagePadding = 6
            pcfg.cornerStyle = .capsule
            pcfg.baseForegroundColor = SFDesignTokens.brandText
            pcfg.baseBackgroundColor = SFDesignTokens.selectionFill
            picker.configuration = pcfg
            picker.showsMenuAsPrimaryAction = true
            picker.menu = UIMenu(title: angleLabels[i], children: SFBrushQuickAction.allCases.map { candidate in
                UIAction(
                    title: candidate.displayName,
                    image: UIImage(systemName: candidate.sfSymbolName),
                    state: candidate == current ? .on : .off
                ) { [weak self] _ in
                    SFBrushControlPreferences.setQuickSlot(i, to: candidate)
                    self?.reloadSlots()
                    self?.onChanged?()
                }
            })

            rowBox.addArrangedSubview(badge)
            rowBox.addArrangedSubview(slotTitle)
            rowBox.addArrangedSubview(UIView())
            rowBox.addArrangedSubview(picker)
            listStack.addArrangedSubview(rowBox)
        }
    }
}
