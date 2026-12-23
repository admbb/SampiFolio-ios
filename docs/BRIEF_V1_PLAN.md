# SampiFolio Brief v1 架构与迁移计划（B0–B9）

- **开工基线**：`main` @ `24c952bc2747bf152bacddf195e505581e04af11`（Forgejo 与 GitHub 一致，GitHub Actions `51377918493` `macos-26` 全绿，未签名 `.ipa` 19,514,782 B）。
- **目标平台**：iPadOS 27 / 26 原生 `UIGlassEffect` + `UIGlassContainerEffect`，兼容 iPadOS 16.0+（`.systemThinMaterial`）与「降低透明度」实色回退。
- **技术红线**：纯 UIKit + Metal 3 + Rust，零 SwiftUI，保留既有 `.sfwal` / `.mathnote` / `PagedStore v2` / `CollabProtocol` / `WebDAV` 兼容性。

## B0 入口矩阵与基线

| 入口/模块 | 当前实现 | 升级目标 |
| --- | --- | --- |
| `SFUIKitDesign` | 青绿品牌色、`SFGlassMaterialView`、`SFGlassComponents`、`SFGlassPanelController` | 迁移至品牌蓝 `#007AFF`（深色 `#409CFF`，`primaryFill #005FCC`，`brandText #0059C7/#80BEFF`），新增三态逻辑与外壳 |
| `FloatingGeoGebraWindow` / `MediaWindowViewController` | 可拖拽/缩放/最大化浮窗 | 纳入 `FloatingWindowCoordinator` 三态管理，支持多实例 PDF/视频/网页 |
| `WorkspacePresentationRouter` | 宽屏 `sidePanel` / 窄屏模态 | 工作型工具统一走三态浮窗（<900pt 亦不挡满画布），保留「应用设置」居中双栏 |
| `ClassroomOverlays.ScratchpadDrawerView` | `UITextView` 文本草稿 | 双模独立草稿纸（独立 `PKCanvasView` 手写面 + 兼容旧文本草稿），隔离主 WAL/撤销栈/投影 |
| `ClassroomOverlays.SpotlightOverlayView` | 圆形/矩形遮罩 + 顶部 Segmented | 顶部单暗色退出胶囊（单击退/长按菜单/Esc），跟随笔尖 vs 固定互斥，允许板书，外接屏隔离 |
| `ExcalidrawLibraryViewController` | 3 Tab ScrollView 列表 | `UICollectionView` 自适应 1/2/3/4/5–6 列、`.excalidrawlib` 导入、异步缩略图、矢量回编元数据 |
| `FormulaModelManagerViewController` | 单选切换卡片 | 双模型并列对比卡片（窄屏纵排）、真实 `FormulaModelSpec`、可读生命周期态 |
| `PageAndProblemViewControllers` / `NotebookLibraryStore` | 分离视图、`SFProblemMeta` 旧字段 | 顶部分段共用、双列题卡、安全幂等迁移、学生/教师讲义 PDF（学生版栅格化去答案） |

## B1 三态状态转移表

| 当前状态 | 输入事件 | 目标状态 | 约束与副作用 |
| --- | --- | --- | --- |
| `.expanded` | `dragWindow` / `resize` | `.expanded` | 临时交互不覆盖 `lastExpandedFrame`（仅结束提交时钳制落盘） |
| `.expanded` | `minimizeToTab(side?)` | `.tab` | 若 `isMaximized`，保留 `preMaximizeFrame` |
| `.expanded` | `minimizeToBubble` | `.bubble` | 在原窗口中心生成 `44×44pt` 球 |
| `.expanded` | `maximize` / `restore` | `.expanded` | `maximize` 保存 `preMaximizeFrame`；`restore` 回到原 frame |
| `.expanded` | `dragRelease` | `.tab` 或 `.expanded` | 可见边缘距左右安全边 `< 28pt` 自动贴边吸附 |
| `.bubble` | `tap` | `.expanded` | 从当前锚点恢复上次有效展开态 |
| `.bubble` | `dragRelease` | `.tab` 或 `.bubble` | 距左右安全边 `< 28pt` 转为边舌并触发轻触觉 |
| `.tab` | `tap` | `.expanded` | 展开至上次有效布局 |
| `.tab` | `flickInward(vx)` | `.expanded` | `|vx| >= 650 pt/s` 且向内水平主导 |
| `.tab` | `panUpdate(dx, dy)` | `.tab` 或 `.bubble` | 先按 `8pt` 方向锁；向内 `> 40pt` 转为 `.bubble` 并锁死本手势不再触发展开；垂直拖动调序 |
| 任意 | `close` | 已关闭 | 校验未保存草稿；成对移除子控制器、定时器、观察器 |
| 任意 | `cancelGesture` | 原稳定态 | 不写入脏坐标 |

## B1 集中阈值（`SFFloatingThresholds`）

- `bubbleSize = 44pt`、`tabProtrusion = 28pt`、`minTouchTarget = 44pt`、`tabSpacing = 8pt`
- `snapEdgeDistance = 28pt`（严格 `< 28pt` 吸附：27→贴边，28/29→自由）
- `tabPullOutDistance = 40pt`（严格 `> 40pt` 拖出变球：39/40→边舌，41→变球）
- `tabFlickVelocity = 650pt/s`、`directionLockThreshold = 8pt`
- `idleFadeDelay = 3.0s`、`idleIconAlpha = 0.55`（玻璃容器自身保持 `alpha = 1.0`）

## B1 协调器职责与迁移顺序

- 每个工作区由独立 `@MainActor FloatingWindowCoordinator` 持有注册表、z-order 层级、焦点与场景隔离的 `WindowLayoutStore` v2 记录。
- 单实例模块：`calculator`、`graph`、`scratchpad`、`ai`、`ocr`、`formulaEditor`、`formulaLibrary`、`problemBank`、`resourceCenter`、`excalidraw`、`modelManager`。
- 多实例模块：`pdf:<resourceHash>`、`video:<resourceHash>`、`web:<resourceHash>`、`geogebra:<id>`。
- 迁移顺序：**B1**（令牌+纯逻辑+外壳）→ **B2**（协调器+工具坞管理）→ **B3**（独立手写草稿+聚光灯）→ **B4/B5**（工作型工具迁移+异步任务归属校验）→ **B6/B7/B8**（元件库/模型管理/题库讲义）→ **B9**（单测/CI/合成截图/IPA/双远端交付）。
