# PiP 收纳标签、窗口记忆与纯手写草稿纸审计

基于基线提交 `2af4b80`，覆盖全部悬浮工具窗入口、状态机、布局与随堂草稿纸重构。

## 1. 入口映射表（触发入口 → 窗口 ID → 状态事件 → 布局 → 保存与恢复）

| 触发入口 | 窗口 ID (`SFFloatingWindowKind`) | 状态事件 | 布局策略 | 保存与恢复 |
| --- | --- | --- | --- | --- |
| 窗口标题栏 `−`（`SFFloatingToolWindow`） | 当前窗 `windowID` | `Event.minimize(available:)` | 首次无记录 → 默认自由球（靠近当前窗）；有记录 → 回到上次球或 PiP 收纳标签 | `sf.floating.v2.<workspace>.<kind>.<instance>`（schemaVersion=3，独立保存 `lastCollapsedMode`、`normalizedBubbleCenter`、`dockSide`、`tabEdgeRatio`、`lastExpandedFrame`、`preMaximizeFrame`、`isMaximized`） |
| 窗口标题栏最大化/还原 | 当前窗 `windowID` | `Event.toggleMaximize(available:)` | 铺满工作区可用矩形（避开安全区与侧边栏），禁用普通拖拽与缩放 | 保留 `preMaximizeFrame`；最大化→最小化→展开→还原精确恢复原普通窗 |
| 窗口/自由球拖拽松手 | 当前窗 `windowID` | `Event.commitExpandedFrame` / `Event.commitBubbleRelease` | `< 28pt` 贴边成为 PiP 收纳标签（轻触反馈）；普通拖动不覆盖 `normalizedBubbleCenter` | 拖拽结束立即持久化 |
| PiP 收纳标签纵向拖动 | 当前窗 `windowID` | `onVerticalDragChanged` → `Event.tabPanEnded(.verticalReorder)` | 1:1 跟手（保留 `grabOffsetY`），仅临时推开碰撞邻居（间距 `>= 8pt`），支持越过换序 | 松手按统一 `tabBand` 归一化写入 `tabEdgeRatio`；取消恢复原位置 |
| PiP 收纳标签向内拉出 / 短滑 | 当前窗 `windowID` | `Event.tabPanEnded` | `> 40pt` 转自由球（优先且仅触发一次）；`<= 40pt` 且真实双轴速度满足向内轻扫时展开并保留 `lastCollapsedMode = .tab` | 状态切换立即持久化 |
| 顶部右上角 `GeoGebra` 开关 | `.geogebra` | 展开调 `openOrRecall`，收起调 `floatingWindows.minimize` | 共享 `SFFloatingToolWindow`（保留 `2af4b80` 离线 GeoGebra 视图与命令注入） | 复用同一子控制器，不丢曲线与状态 |
| OCR 面板关闭按钮 `onClosePanel` | `.ocrResult` | `floatingWindows.minimize` | 共享 `SFFloatingToolWindow` | 遵循独立收纳记忆 |
| 顶部菜单 / 更多面板 / 快捷菜单 / Esc — 随堂草稿纸 | `.scratchpad` | `openHandwritingScratchpad()` → `openOrRecall` / `minimize` | 单一纯手写悬浮窗（标题「随堂草稿纸」），已移除 `ScratchpadDrawerView` 与文本抽屉 | `.drawing` 独立保存；历史 `.txt` 原样保留、不读取不截断不删除；模板按工作区独立持久化 `sf.scratchpad.paperStyle.<safeKey>` |
| 科学计算器 / 绘图 / 公式 / AI / Excalidraw / 模型 / 题库 / 资源中心 | 对应 `SFFloatingWindowKind` | `openOrRecall` / `minimize` / `expand` | 共享 `SFFloatingToolWindow`、`SFFloatingBubbleView`、`SFFloatingEdgeTabView` | 同上 |
| 在线视频 / 网页资料（`launchOnlineMediaURL`） | `.video` / `.web`（按 URL 多实例） | 已从 `FloatingWindowContainerView` 迁入 `openOrRecall` | 共享三态悬浮窗与 PiP 收纳标签 | 按 `instanceKey` 独立记忆 |
| 本地视频 / 参考 PDF（`documentPicker`、拖入 PDF） | `.video` / `.refPDF`（按文件名多实例） | 已从 `FloatingWindowContainerView` 迁入 `openOrRecall` | 共享三态悬浮窗与 PiP 收纳标签 | 按 `instanceKey` 独立记忆 |
| 后台保存（`flushWAL`） | 当前工作区全部已开窗口 | `floatingWindows.saveAllRecords()` | 无变更 | 全量同步写入 `UserDefaults` |

## 2. 已确认并修复的根因

1. **单枚 PiP 标签松手自动回中**：`SFFloatingTabLayout.layout` 原先忽略 `tabEdgeRatio`，固定以 `usableRange.midY` 居中排布。现改为基于统一 `tabBand` 与每枚标签期望 `tabEdgeRatio` 布局，无碰撞零位移，拖动时锁定目标标签、仅临时推开碰撞邻居。
2. **向内轻扫展开分支不可达**：`resolveTabPanAxis` 在 `>= 8pt` 即锁定 `.horizontalPullOut`，而 `tabPanEnded` 原先要求 `lockedAxis != .horizontalPullOut`，且垂直速度写死 `0`。现传入真实双轴速度，在 `inwardTranslation <= 40pt` 时允许轻扫展开，`> 40pt` 时独占转自由球。
3. **最小化丢失自由球偏好**：标题栏硬编码 `.minimizeToTab(side: nil)`，`commitExpandedFrame` 与 `minimizeToBubble` 均覆写 `normalizedBubbleCenter`，且记录缺少 `lastCollapsedMode`。现统一走 `Event.minimize(available:)` 并完全解耦展开框与自由球中心。
4. **右侧 PiP 标签四角全圆**：`SFDesignTokens.GlassShape` 缺少 `.leftCorners`，iOS 26 `cornerConfiguration` 覆盖 `layer.maskedCorners`。现补齐 `.leftCorners`（`.uniformEdges(leftRadius:rightRadius:0)`），尺寸更新为可见 `36×56pt`、图标 `19pt`、触控宽 `44pt`。
5. **方向菜单与窗口更多按钮残留**：已删除标题栏 `moreBtn`、所有「贴到左侧 / 贴到右侧 / 全部贴边 / 全部贴到左侧 / 全部贴到右侧」及用户可见「边舌」文案，自由球与标签长按仅保留展开与关闭。
6. **草稿双入口与文本模式残留**：已移除 `ScratchpadDrawerView`、文本分段、`UITextView`、`moreBtn` 与 `.txt` 自动读写（历史 `.txt` 字节保持不变）；单行分组工具栏与 11 种共享 `SFPaperPatternView` 玻璃模板选择器已上线，正式画布（`NotebookShelfViewController`）与草稿纸复用同一渲染器。

## 3. 验证状态区分

- **Windows 本地静态与 Rust 检查**：已完成禁止字符串清查、Zero SwiftUI 检查、SF Symbols 清单一致性（87/87，新增 `minus`）、大括号配对、`check-architecture.sh` 前三项。
- **GitHub Actions `macos-26` CI（Xcode 26 SDK + iPad Simulator）**：待本轮推送后执行并回填结论与整屏截图。
- **需真机 / 独立系统环境复核项**：iPadOS 16 回退运行、iPadOS 27 预览 SDK、物理 Apple Pencil 防误触与系统边缘手势、外接显示器投屏与实际操作录屏。
