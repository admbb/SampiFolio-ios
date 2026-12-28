# 交接日志

## 2026-12-29 — 应用设置中心（基于 00752f3）

- 设置中心首次访问时内嵌已有 AI 目录、阶段提示词和在线 OCR 编辑器。助教和 OCR 结果页仍可独立打开。当前笔记本纸张密度和整本 PDF 网格选项沿用原键，书架列表布局不变。
- 在线 OCR 密钥按服务商隔离。换址时先明确清除该服务商旧密钥，保存新地址后再填写新密钥。设置页留空保留原址密钥。课堂协作的画质即时生效，默认服务器地址和房间 Token 在下次连接时生效。
- 回归入口见 `Stage1UnifiedSettingsTests`、`SettingsPersistenceTests` 和 `SettingsLayoutTests`。真机需另验键盘及分屏、钥匙串锁定、跨设备观摩和整本 PDF 导出。

## 2026-12-27 — UIKit 全站审查整改（基于 83b829d，待 iOS 验证）

- P0-01 至 P0-03、P1-07 至 P1-09。网页紧凑顶栏保留地址栏和收藏菜单，Slidev 空间不足时用菜单选择五色。AI 保留至少 80pt 正文和滚动入口。计算器操作随标题宽度换行。Python 和 Slidev 保留原有窗口能力。
- P0-04 至 P0-05、P1-01 至 P1-06、P1-12。数字键、搜索和镜像输入使用动态色。图层边框通过所属视图的 trait 环境重新解析，自绘层单独更新。画布翻页提示保留就绪态。面板、内容卡和输入默认圆角分别为 20、14、12pt。
- P0-06 至 P0-07、P1-13。窄屏弹窗由外层负责材质、标题及关闭。摘要和本地指令沿用通用玻璃面板，设置、协作、回收站保留系统导航栈。
- P0-08 至 P0-09、P1-10 至 P1-11。按钮工厂统一无背板悬停。主操作浅色用墨蓝底白字，深色用品牌蓝底墨蓝字，普通深色静态对比度约 5.28∶1。危险操作使用柔红。未配置 AI 服务时提供设置入口。
- P2-01 至 P2-06。统一连续曲线、标题、图标和插入文案。回收站补全条目名和选中态。Esc 先结束编辑再处理最上层浮窗，⌘↵ 只允许显式启用的单一安全动作。调整滑杆读屏操作和手柄指针，保留 Pencil 手势。
- Windows 可运行 python scripts/check-uikit-controls.py、python scripts/check-sf-symbols.py、pwsh -File scripts/check-agent-docs.ps1 和 bash scripts/check-architecture.sh。Swift 语法检查仅与基线比较，不含类型检查。
- 待 macOS 用 XcodeGen 重新生成工程、构建及运行 UIKitConsistencyTests、SFHoverInteractionTests、WorkspaceAppearanceTests、SFSlidevRefactorTests、SFPythonFeatureTests、SettingsLayoutTests 和全套 XCTest。iPad 回归 280×220 AI（附件、键盘、流式停止）、320pt 网页与课件、停留切暗及高对比、最大辅助字号、VoiceOver、触控板和 Pencil 拖窗。检查控制台约束告警和状态保留。

## 2026-12-25 — 玻璃按钮、协作与撤销事务（待 iOS 验证）
- 工作区新增玻璃按钮工厂、协作表单与流量显示、协作书架状态，以及卡片拖动预览调整。
- Rust 导出 `sf_engine_undo_push_seq`；工作区与分屏画布接入撤销协调器，公式识别支持针对原选区的复合替换。卡片持久化失败时尝试撤销对应笔迹变更；这不是跨进程崩溃恢复的原子 WAL 事务。
- Windows 本地：Rust workspace 测试、Clippy、架构门禁和符号清单检查通过；Swift 源文件经语法解析，未做 Swift 类型检查。
- 待 macOS：重新构建 iOS XCFramework，执行 Xcode 全量构建及 XCTest；待 iPad 真机验证玻璃视觉、协作不中断与速率、原选区替换及单步撤销/重做、卡片拖动和缩放。

## 2026-12-23 — 初始架构与完整工程落地
- 基线来源：Android `sampifolio-andriod` `v7.24.28`（`sampifolio_core v3.1.0`）。
- 目标平台：iPadOS 16.0+（优先 Metal 3），主远端 `http://192.168.100.159:3000/csn/SampiFolio-ios.git`，镜像至 GitHub 运行 GitHub Actions 构建未签名 `.ipa`。
- 完成内容：
  1. 薄入口 `AGENTS.md` + 完整 `agent/` 按需查阅文档体系 + `docs/`（架构/WAL 规范/3 篇 ADR）。
  2. 纯 `std` 零外部依赖 Rust Workspace（`sf-protocol` / `sf-ink` / `sf-scene` / `sf-wal` / `sf-math` / `sf-ffi`）及 C-ABI 头文件。
  3. 20 个 KaTeX Computer Modern TTF 字体随包拷贝。
  4. 纯 UIKit + Metal 3 模块化工程（`project.yml`、6 个 MSL 3.0 着色器、14 个 Swift 模块、主舞台零 SwiftUI、Apple Pencil 2 + 120Hz ProMotion + `CGPDFPage` 瓦片化 + 公式高分合成）。
  5. `scripts/` 构建与门禁脚本 + `.github/workflows/{ci.yml, build-ipa.yml}`（带 GitHub 镜像守卫与未签名 `.ipa` 打包）。
- 待后续在 GitHub Actions `macos-15` 与真机 iPad 完成项：
  - `SampiFolioCore.xcframework` 真机/模拟器交叉编译与 XcodeGen 编译验收；
  - 6 个 `.metal` 着色器硬件编译与 Metal 像素输出回归；
  - 真机 120Hz 延迟、Apple Pencil 2 Hover/压感、10 万笔与大 PDF 内存压测。

## 2026-12-23 — 代码审计 25 项问题全量修复（C1–C2 / H1–H4 / M1–M9 / L1–L10）
- 严重（C1/C2）：`sf-ffi` 改为按 `rec.header.page_id` 分组恢复多页并自动追踪页面切换重建空间索引；`ComputeBakeScheduler` 将 `sf_engine_mark_tile_ready` 派回主线程并增加 `invalidate()` 防 teardown UAF。
- 高（H1–H4）：`AsyncWalWriter` 改为粘性错误传播不再吞掉 `write_all` 错误；`WALNotebookStore` 增加 `isSafeIdentifier` 与前缀校验封堵路径穿越；`SFNetworkServices` 增加 `CollabSecurityPolicy`（公网强制 `wss://`、可选证书钉扎/Bearer token/AES-256-GCM/JSON 校验）与 mDNS 人工确认标记；`CanvasMetalView` 用弱引用 `DisplayLinkProxy` 打破循环引用并在 `willMove(toWindow:)` / `tearDown()` 安全启停。
- 中（M1–M9）与低（L1–L10）：Keychain 显式 `WhenUnlockedThisDeviceOnly` + 原子更新；AI SSE 多行事件组装/HTTP 检查/超时/取消；`collect_visible_tiles` 改 `HashSet`；`recover_wal` 显式上报损坏偏移与原因；`decode_stroke_payload` / `json` / `mathnote_v2` 限额防内存放大与未转义控制字符；`frameSemaphore` 严格检查超时返回值；`visibleTileScratch` 扩至 512 并动态倍增；手势路由仅允许 pan+pinch 并行；流式 SHA-256、URL-safe Base64、消除 `unreachable!()`、预分配 stroke id、上报 `truncated_cubics`、`WebDavReachability` 三态与上传下载方法、`MetalContext` 错误日志、LRU 去重防 slot 0 冲突与 NaN/极端视口坐标安全钳制。

## 2026-12-23 — 第二轮审计修复（N1/N1b、N2/N2b、N3、N4/N4b）与 CI Swift 编译修复
- **N1 / N1b（Metal Compute 幽灵线 & 分桶截断）**：`PathFlatten.metal` 跨界溢出时将 `[base_idx, max_flat_segments)` 写入零半径哨兵，`TileBinning.metal` 跳过哨兵（严格防并发残留读）；`ComputeBakeScheduler.swift` 将 `binGrid` 扩展至 `min(maxFlatSegments, max(1, cubic_count * 16))`。
- **N2 / N2b（Redo 持久化 & 跨页 Undo）**：`UndoEntry` 增加 `page_id`；抽取 `record_stroke_op` / `record_tombstone_op`，确保 `undo`（删除/复活）与 `redo`（复活/再删）全部按原始页写 CRDT-WAL（高 `OpId` 覆盖旧墓碑）。
- **N3（极值坐标防护）**：`spatial_index.rs` 拦截非有限/反向 AABB、钳制至 `±1e6` 且单轴跨度 `<= 512`；`mathnote_v2.rs` 导入校验有限性并钳制坐标。
- **N4 / N4b（空页持久化 & CRDT 键隔离）**：`encode_page_payload` 使用保留元素键 `"$page"` 避免与用户元素键冲突；导出 `sf_engine_add_page` 并于 `rebuild_pages_from_crdt` 优先回放页面元数据。
- **CI Swift 修复**：`SFMathBridge.swift` 新增符合 `Error`/`LocalizedError` 的 `SFMathError`，修复 `Result<String, String>` 编译失败；补齐 `Foundation` 与 `CryptoKit` 显式引用。

## 2026-12-23 — iOS 16.4 守卫、`checkout@v5` 与最终低优建议清零（N5 / N6 / B2 / B3）
- **Pencil CI 修复**：`PencilInteractionBridge.swift` 将 `altitudeAngle` 可用性守卫从 `#available(iOS 16.1, *)` 修正为 `#available(iOS 16.4, *)`，同步更新 `agent/` 文档。
- **CI 升级 & B2**：`ci.yml` / `build-ipa.yml` 全部升级为 `actions/checkout@v5`；`build-ipa.yml` 移除尚无实现分支的 `signing_mode` 选择项，明确现阶段固定输出未签名 `.ipa`。
- **B3**：`PDFTileRasterizer.swift` 改为串行 `DispatchQueue`，消除多线程并发访问 `CGPDFDocument` 的安全隐患。
- **N5 / N6**：抽取 `record_page_op`，使 `sf_engine_set_paper` 将纸张样式/透明度变更写入 CRDT-WAL；`sf_engine_add_page` 按 `page_id` 查重原地更新，杜绝重复页；回归测试通过。

## 2026-12-23 — 第六轮优化与 `paper_theme` 持久化（N7 + P1–P6）
- **N7**：启用 `OP_KIND_UPDATE_NOTEBOOK_META`（保留键 `"$doc"`），将文档级 `paper_theme`/`mode` 独立写入 CRDT-WAL，不在每页 payload 冗余重复。
- **P1 / P2 / P6**：`SFEngine` 维护 `O(1)` 缓存 `live_stroke_count` 与反向索引 `stroke_id_to_spatial`（擦除/撤销即时从 `spatial_index` 移除、恢复时插回）；`commit_active_stroke` 先 `encode_stroke_payload` 再移动 `push(stroke)` 消除深拷贝。
- **P3**：`SparseTilePool` 改为分层池——热区 64 槽固定在 `MTLHeap`，溢出槽位用独立 `MTLTexture` 以便内存告警时真正归还 OS 物理内存（避免对仍活跃的 `MTLHeap` 调 `setPurgeableState(.empty)` 破坏热瓦片）。
- **P4 / P5**：`FormulaAtlasBridge` 增加字节预算 + 项数双重 LRU（`128` 项 / `64 MiB`）与锁内 `inFlightKeys` 异步升档去重，缩放过渡期继续渲染旧低分纹理（零闪烁、不堵 120Hz 主线程）。

## 2026-12-23 — App 图标 / 离线 GeoGebra / 真机流畅度重构 / Android 全功能对齐
- **随包资产**：
  1. 依据 Android `ic_launcher_*.xml` 高质量渲染生成 1024×1024 不透明 `AppIcon-1024.png` 并写入 `Contents.json`（修复 GDI+ 渐变回卷边角）。
  2. 随包内置 100% 离线 GeoGebra（26.27 MB / 122 文件，`geogebra_host.html` + `runtime/`）及 `excalidraw_libs/math.excalidrawlib`，同步更新 `project.yml`（`type: folder`）与 `build-ipa.yml` 校验门槛。
- **真机卡顿根治**：
  1. `GpuCameraUniform` / `SFGpuCameraUniform` 从 96 扩至 **112 字节**，`Compositor.metal` (`paper_backdrop_fs`) 实现全部 **11 种底纸 + 无限画布**的 `fwidth` 解析抗锯齿（0ms 切换，空白区零瓦片分配与烘焙）。
  2. `sf-scene/src/encoder.rs` 移除静态瓦片内底纸线段；`sf_engine_step_frame` 改为真稀疏瓦片（仅 ≥1 条存活笔画才分配/烘焙），A4 模式裁剪至页边界。
  3. 增加 `pending_bake_stroke_ids` 与 `write_multi_stroke_ribbon`（退化三角形连接），抬笔后在瓦片就绪前保留 Layer A 显示（零闪烁）。
  4. `UnifiedBufferPool` + `ComputeBakeScheduler` 支持 `maxBatchTiles = 4` 环缓冲批量 Compute 烘焙。
  5. `CanvasMetalView` 启用 `presentsWithTransaction = false` / `allowsNextDrawableTimeout = false`，保持 `60..120Hz` 并在空闲 `0.6s` 后直接暂停 `CADisplayLink`（消除 15–30Hz 升频抖动）；`CanvasGestureRouter` 约束 `pinch` 仅响应 `.direct` 且关闭 `cancelsTouchesInView` / `delaysTouchesBegan`；1-Euro 滤波调优至 `(4.5, 0.08, 1.0)`；`zoomLabel` 仅在整数百分比变化时刷新。
- **15 工具完整内核 + 全模块 Android 对齐**：
  - `sf-ink` 新增 `geometry.rs`（6 几何图形 + 双箭头）、`eraser.rs`（整笔擦 + 像素分割擦）、`lasso.rs`（自由套索选区/平移/删除）、激光笔 1.2s 衰减轨迹；`sf-ffi` / `sampifolio_core.h` 同步新增 9 个导出函数，Rust 单元测试升至 **35/35 全通过**。
  - 纯 UIKit（零 SwiftUI）补齐全部业务模块：`MovableToolDockView`（15 工具 + 笔尖/硬度/橡皮/几何/笔宽菜单）、`CanvasOverlayLayerView`（文本/图像/函数图卡/遮挡胶带/套索操作条）、`ScratchpadDrawerView` / `ClassroomTimerPillView` / `SpotlightOverlayView`、`OfflineGeoGebraSchemeHandler` + `FloatingWindowContainerView` + `GeoGebraWindowView`（桥接 Android `SampiFolioGeoBridge`）、`FormulaEditorViewController`、`CalculatorPanelViewController` + `GraphViewportView`、`NotebookLibraryStore` + `NotebookShelfViewController` + `PageManagerSheetViewController` + `ProblemBankViewController` + `WebDavSettingsViewController`、`CollabRoomViewController`、`OCRResultViewController`、`AITutorViewController`。

## 2026-12-23 — 零白闪瓦片解耦、多瓦片无缝交接与工具坞选中态加固
- **瓦片白闪根治**：`TileSlot`（`tile_manager.rs`）拆分 `has_baked_content` 与 `dirty`，`invalidate_world_rect` 仅置 `dirty = true` 并去重入队，绝不清除旧纹理可见性。
- **多瓦片抬笔零闪烁**：`sf-ffi` 将 `pending_bake_stroke_ids` 升级为 `PendingBakeStroke`（含 `page_index`、`aabb`、`created_ns`，安全 TTL 1.5s）；`sf_engine_mark_tile_ready` 仅当笔划 AABB 覆盖的**全部**同级瓦片均完成烘焙且非脏时才移除 Layer A 叠加。
- **烘焙链式调度**：导出 `sf_engine_has_pending_bake`（同步更新 `sampifolio_core.h`），`ComputeBakeScheduler` 完成回调若仍有脏瓦片立即链式派发下一批，无需等待下一帧 VSync。
- **工具坞高亮 & 空闲冷却**：`MovableToolDockView` 补齐几何按钮（动态图标+高亮边框）与颜色色点（2.5pt 蓝环 + 1.22× 放大）选中态，Apple Pencil 双击通过 `dock.syncBrush` 自动同步；`CanvasMetalView` 空闲暂停阈值由 `0.6s` 提升至 `1.8s`。
- **橡皮擦复核**：确认 `ToolType::Eraser`（整笔擦 + 像素分割擦）与 `pinch.allowedTouchTypes = [.direct]` 在基线已就绪，并补充端到端 `ffi_eraser_stroke_and_precision_wal_undo_redo` 回归测试。

## 2026-12-23 — Android 截图全量布局对齐、选区进阶 FFI 与 `v0.1.0` 发布
- **已提交并验证通过（GitHub Actions `macos-15` 全绿）**：
  - `359a0cb`：修复 `sf-wal/src/format.rs` `clippy::chunks_exact_to_as_chunks`。
  - `70adb88`：移除 `ci.yml` 在 `main` 的重复 `push` 触发；`.gitattributes` 补充 `*.woff` / `*.woff2` / `*.gif` 二进制标记；发布正式版 **`v0.1.0`** Release（run `51219570599`，未签名 IPA 约 11.0 MiB）。
  - `5f55b89`（含 `7e0880b` 双指缩放跳动 4 项根因修复）：重构顶部双浮岛、右下分页缩放胶囊、精简工具坞、二次轻点工具气泡、Excalidraw 数学元件库、卡片操作条、导出 PNG/PDF、PDF 缩略图 API、题库筛选、OCR/计算器多图/AI 助教/公式编辑器/浮窗最大化；run `51224889052` 全绿（`ios-sim-and-metal` 一次编过并通过测试）。
- **本轮本地新增（待用户确认提交后由 `macos-15` 验证）**：
  - 精确按 Android `WheelLayout.kt` 极坐标实现 **左下双层四分之一圆画笔盘**（外弧 6 色/橡皮模式 + `📌`/`⚙` 自定义色板，内弧拖动调节笔粗 + 正弦笔触预览）与 **右边缘双层半圆弧形快捷转盘**（外弧 5 项 / 内弧 4 项 + `📌`/`⚙` + 右缘收起耳朵）。
  - 工具坞默认停靠**顶部居中**与左右胶囊齐平；A4 横屏完整居中适配；外接投屏支持实时/冻结/黑屏。
  - Rust FFI 新增 `sf_engine_can_undo` / `sf_engine_can_redo`（工具坞实时启用/置灰）、`sf_engine_scale_selection` / `sf_engine_duplicate_selection`（含 `UndoEntry::Scale` 与回归单测 `ffi_can_undo_redo_and_scale_duplicate_selection`，本地 **54/54** Rust 单测通过）。
  - 套索浮条新增 **加胶带 / 复制 / 放大 / 缩小** + 右下角拖拽缩放手柄；套索触发 OCR/AI 自动按选区裁剪截图；新增 **剪贴板智能粘贴**、**外部 `.ggb` 导入**、**宽屏右侧非模态停靠面板**、**资料预览侧栏（`ReferenceShelfViewController`）**、**在线视频/课件 HTTPS 链接浮窗**。
  - **iPad 端自建 TCP 8787 协作 Host + 二维码**：新增 `EmbeddedCollabHostServer.swift`（`Network.framework` + Bonjour `_sampifolio._tcp` + 6 位房号 + `CoreImage` 二维码），`CollabRoomViewController.swift` 升级为「加入房间 / 本机开房 (8787)」双页签并支持房主 loopback 自动入会。
  - **单窗口左右双引擎分屏对照（Split Compare）**：新增 `SplitCompareViews.swift`（可拖拽分隔条 + 右侧分页/复制卡片/关闭顶栏），接入 `WorkspaceTopRightPill`、`MoreHubViewController` 与 `WorkspaceViewController`（独立 `compareEngine` / `compareCanvasView`、`isOpen(_:)` 防双开、`deinit` 安全先停 `CADisplayLink` 再销毁引擎）。
  - **多页整本离屏 Metal PDF 导出**：`FrameCompositor.swift` 新增 `renderOffscreenPageImageAsync`（全程主线程回调避开 `ComputeBakeScheduler` 死锁与竞态，渲染至独立 `bgra8Unorm` `.shared` `MTLTexture`），`CanvasMetalView` 新增 `isSuspendedForExport`；`WorkspaceViewController.exportAllPagesPDF()` 按页流式写入 `CGContext` PDF（逐页绘制离屏底纸/PDF/笔迹/公式 + 叠加文本/图片/函数图/胶带卡，内存按单页封顶）。
  - **Slidev 课件逐页独立批注层**：新增 `SlidevCoursewareViewController.swift`（`WKWebView` + 透明矢量批注层，按 Slidev 页码隔离并持久化至 `Application Support/SampiFolioSlidev/<sha256>.json`，支持翻页/批注与交互切换/撤销/清空/4 色笔迹），接入 `InsertHubViewController` 与视频浮窗入口。
- **仍待后续迭代项**：摄像头扫码入房权限、真机 10 万笔 Instruments 压测。

## 2026-12-23 — SF Symbols 清单与控件统一
- 参照用户指定的 SF Symbols skill，建立 86 个源码符号的静态清单、源码覆盖检查及逐项 `UIImage(systemName:)` XCTest；详见 `agent/testing/sf-symbols-audit.md`。
- 修复不存在的符号名，为 iOS 17 起的激光笔符号提供 iOS 16 备选，并统一主要按钮与图标的文本样式和符号配置。
- 静态名称表和语法检查不代表运行时已验证；iPadOS 16 与用户使用的 iPadOS 27 的 XCTest 和视觉验收仍待在 Apple 平台执行。

## 2026-12-23 — 工作区与书架信息架构
- 书架突出搜索、创建和笔记本列表，纸张、题库、WebDAV 入口收至书架菜单；删除笔记增加确认并在确认时重查多窗口占用。纸张页面只保留当前笔记的画布与纸张设置。
- 工作区顶部提供资料、书签、分组工具菜单及更多操作，窄窗口将资料和书签收进菜单；更多面板按导出与备份、当前笔记、工作区、课堂及输入偏好组织。首次使用时收起两个轮盘，保留已保存的固定偏好。
- Windows 本地仅能运行架构/文档及 Swift 语法检查；Xcode 编译、iPad 外观、多窗口和交互验收仍待执行。

## 2026-12-23 — UIKit 界面统一与自适应布局
- 覆盖插入/更多、资料预览、课件、题库、AI、数学工作台、公式编辑、协作和 OCR 页面；统一系统语义色、动态字体、触控尺寸及窄窗口操作布局。
- AI 服务设置默认折叠；公式编辑及 OCR 页面支持键盘出现时滚动；课件工具栏可横向滚动。业务回调与现有数据路径保留。
- Windows 本地执行架构和文档检查，修改的 Swift 源码使用独立语法解析器检查；未进行 Xcode 编译、模拟器或 iPad 真机验收。验收项目见 `agent/testing/ipad-device-acceptance.md`。

## 2026-12-23 — `SFOCRFeature` 接入 `PP-FormulaNet_plus-M`（ONNX）本地数学公式识别
- **核实官方仓库与张量契约**（`OpenDataLab/MinerU-4_models_onnx/manifest.json`）：
  - 模型：`MFR/pp_formulanet_plus_m/PP-FormulaNet_plus-M.onnx`（`591,263,297` 字节，SHA-256 `20a32595c2b30282dcd069e6295e9fad96115697beb66acb9b681b814006d193`，`ir_version: 8`, `opset: 17`, `minimum_onnxruntime: 1.20.1`）。
  - 词表与配置：`MFR/pp_formulanet_plus_m/PP-FormulaNet_plus-M_inference.yml`（`2,244,564` 字节，SHA-256 `87b5f3d7f2b2fe553627d77b37f496608ca150ebd0ef62d362591edca47b5538`，50,000 词表 + 23 special `added_tokens`）。
  - 单图端到端推理（自回归循环已 bake 进图）：输入 `"encoder/image"` `FLOAT [batch, 1, 384, 384]`（灰度，`crop_margin` + 等比缩放黑底居中 + `(x/255 - 0.7931)/0.1738`），输出 `"token_ids"` `INT64 [batch, length]`（EOS `2`）。
- **零内置权重 + 门禁**：模型存放在 `Application Support/SampiFolioModels/PP-FormulaNet_plus-M/` 并设置 `isExcludedFromBackup = true`；`.github/workflows/build-ipa.yml` 新增断言确保 `.ipa` 内 `.onnx` 数量为 `0`。
- **ONNX Runtime SPM 依赖说明**：实施时（2026-12-23）官方 `microsoft/onnxruntime-swift-package-manager` 返回 HTTP 404（自 11 月下线后仍未恢复），且 `download.onnxruntime.ai` 在本地网络触发 TLS 主机名校验失败。经用户确认，`project.yml` 暂固定引用保留微软原提交历史的镜像 `Ixznixh/onnxruntime-swift-package-manager`（`revision: 92eb129e6dda3c89a6194acceb42ce84d0ae52a8`，`1.24.2`，二进制 zip SHA-256 `f7100a992d2a8135168c8afd831e6a58b465349101982aa58b3e11d36e600b54` 与微软原包一致）；待官方仓库恢复后切回。
- **新增 / 更新模块（纯 UIKit，零 SwiftUI）**：
  - `FormulaModelSpec.swift`：双源 URL（ModelScope 主源 + HF 备源）、自定义镜像/局域网 URL 校验（公网强制 HTTPS，LAN 允许 HTTP，`Info.plist` 仅开启 `NSAllowsLocalNetworking`）、张量/哈希常量、错误与降级原因模型。
  - `FormulaModelStore.swift`：`URLSessionDataDelegate` 流式 `Range` 断点续传（含 `Content-Range` 偏移校验、416 恢复与旧 task 竞态守卫）、流式 1 MiB SHA-256 校验、暂存区原子安装与回滚、本地文件夹导入（支持 `.yml` 与 `tokenizer.json`）、一键删除（先同步释放会话）。
  - `UniMERNetProcessor.swift`：对齐 MinerU `processors.py` / `post_process.py` / `utils.py` 的预处理（暗色底自动反色、紧裁边、384 黑底居中、灰度归一化）、纯 Swift YAML/JSON 分词加载器（本地实测 50,000/50,000 词表行通过）、GPT-2 ByteLevel 解码与 LaTeX 后处理。
  - `PPFormulaNetEngine.swift`：串行队列懒加载 `ORTSession`、`unloadSessionSync()` 原子替换防竞态、`UIApplication.didReceiveMemoryWarningNotification` 自动卸载会话、统一 `FormulaRecognitionService` 分流 `.text`（Vision）与 `.formula`（PP-FormulaNet 优先，缺失/损坏/异常自动降级 Vision）。
  - `FormulaModelManagerViewController.swift` & `OCRResultViewController.swift`：下载/暂停/继续/取消、自定义镜像输入、文件夹导入、完整性校验、释放内存、删除模型 UI，以及识别页模式切换与降级提示横幅；`WorkspaceViewController.swift` 区分 `.ocrFormula`/`.ocrText` 入口并转发内存告警。

## 2026-12-23 — LaTeX/悬停修复、协调器拆分、内存红线与原生 iPadOS 交互
- **已推送基线**：`3148aba` 在 GitHub Actions `macos-15`（run `51240024309`）全绿通过（含 `OnnxRuntimeBindings.o` 去重与 0 个 `.onnx` 打包校验）。
- **本轮本地完成（未提交，待用户确认后由 `macos-15` CI 与 M1 iPad 真机验收）**：
  1. **LaTeX 渲染 5 项修复**：`SFLatexSanitizer.swift` 清洗分隔符与全角符号；`FormulaAtlasBridge.swift` 移除错误 Y 轴翻转并改返回 `(texture, naturalSize)`；`KaTeXRenderTask.swift` / `katex/index.html` 修复 `displayMode`、字体就绪双 `rAF` 截图缩放与超时；`FrameCompositor.swift` 在实时与离屏 PDF 合成中按原始宽高比等比适配；`FormulaEditorViewController.swift` 接入真实离线 KaTeX `WKWebView` 实时预览（`project.yml` 补充 `WebKit.framework`）；`OCRResultViewController.swift` 与剪贴板/拖放公式插入前统一清洗。
  2. **Apple Notes 风格悬停微点**：`OverlayEffects.metal` + `FrameCompositor.swift` + `CanvasMetalView.swift` 改为跟随笔色的半透明微点，橡皮为细空心环，`.lasso`/`.text`/`.pointer`/`.hand` 隐藏悬停预览。
  3. **薄协调器拆分**：在 `ios-app/App/Sources/Coordinators/` 新增 `WorkspaceExportCoordinator.swift`、`WorkspaceSplitCompareController.swift`、`WorkspaceOverlayStore.swift`、`WorkspacePresentationRouter.swift`，并接入 `WorkspaceViewController.swift`（保留 C2/H4 先 `tearDown()` 再销毁引擎的顺序）。
  4. **未签名侧载内存红线**：`PPFormulaNetEngine.swift` 增加 `105s` 空闲自动卸载计时器与无锁/轻量驻留计数；新增 `MemoryBudgetCoordinator.swift` 读取 Mach `phys_footprint`，在开启分屏对照与整本离屏 PDF 导出前主动释放空闲 ONNX 会话并裁剪非当前页 PDF 瓦片（高水位同步清空公式图集缓存）。
  5. **3 项 iPadOS 原生交互**：`SlidevCoursewareViewController.swift` 区分 Apple Pencil（自动落笔批注）与手指（默认透传 `WKWebView` 翻页/点击动画）；`WorkspaceViewController.swift` 新增 `UIDropInteraction` 全局拖放导入（图片/PDF/LaTeX 或文本）与 `UIKeyCommand` 外接键盘/翻页笔快捷键（`⌘Z`/`⇧⌘Z`/`←`/`→`/`PageUp`/`PageDown`/`1–5`/`⌘F`）。
  6. **性能与内存 HUD**：新增 `PerformanceHUDView.swift` 并在「更多」面板（`WorkspacePanels.swift`）添加开发者调试开关，隐藏时零 Timer 开销，显示时悬浮展示 FPS、活跃 Metal 瓦片数/容量、PDF 瓦片缓存、`phys_footprint`、ONNX 会话驻留与 WAL 体积。
  7. **OCR 截图污染根治（去蓝框 + 去网格底纸）**：`CanvasOverlayLayerView.withChromeHidden` 在 `captureCanvas()` 时临时隐藏 `lassoBox` / `lassoResizeHandle` / `lassoBar` / `cardBar`（并将 `captureSelectionOrCanvas` 外扩由 `16pt` 收紧到 `4pt`）；`CanvasMetalView` 新增 `querySelectionWorldRect()`；`FrameCompositor` 新增 `renderOffscreenCleanRegionAsync(...)`（`paper_style=0`, `paper_opacity=0`, `canvas_mode=1` 无阴影无边框，浅色主题纯白底、暗黑粉笔主题纯黑底交由预处理器自动反色）；`presentOCR` 切换为 `captureCleanForOCR`。
  8. **接入第二本地公式识别模型 `strangelab/pix2text-mfr-1.5-onnx-cache`**（约 **114 MiB**，MIT，Hugging Face 源，零内置权重，排除 iCloud 备份）：
     - 实测核验文件与 SHA-256：`encoder_model.onnx`（`87,510,770` B，`080a3f66…`）、`decoder_model_merged.onnx`（`32,196,694` B，`bdaca28c…`）、`tokenizer.json`（`113,168` B，`4ffbeb21…`）；核验张量契约 `pixel_values [1,3,384,384]` -> `last_hidden_state` -> 6 层 KV-Cache 解码（`use_cache_branch BOOL [1]`, `heads=8`, `head_dim=32`, `bos=1`, `eos=2`, `pad=0`）。
     - 扩展 `FormulaModelSpec.swift`（`FormulaModelID` + `Pix2TextModelSpec`）与 `FormulaModelStore.swift`（按模型 ID 隔离存储、支持 3 文件断点续传/校验/原子安装/本地文件夹导入）。
     - 新增 `Pix2TextMFR15Engine.swift`（RGB `[0.5,0.5,0.5]` 归一化白底裁剪预处理 + KV-Cache 自回归推理 + `105s` 空闲卸载 + 内存告警卸载），并更新 `FormulaRecognitionService`、`FormulaModelManagerViewController`（顶部模型切换器）与 `OCRResultViewController`。

## 2026-12-23 — Android 对齐剩余 7 项功能补齐（本地完成，未提交）
- 已推送基线 `d42fb12`（run `51252091064` `macos-15` 全绿，未签名 IPA `19,075,512` 字节）。
- 排除项（按用户确认不做）：笔记本版本历史与一键回滚、App 内更新检查卡片、安卓系统级语音助手 / 桌面小组件 / SAF 文件夹。
- 本轮本地补齐（待用户指令「提交 / 推送」后由 `macos-15` CI 与 M1 iPad 真机验收）：
  1. **一笔成型（Hold-to-Snap 智能图形吸附）**：`sf-ffi` 导出 `sf_engine_snap_active_stroke`（`0` 无 / `1` 直线 / `2` 矩形 / `3` 椭圆，复用 `sf_ink::smart_shape::recognize_shape` + `synthesize_geometry`），`CanvasMetalView` 接入 0.48s 悬停检测与触觉反馈，`WorkspaceViewController` 接通提示。
  2. **科学计算器 4 合 1 面板**：`ScientificCalculatorView.swift` + `CalculatorAdvancedPanels.swift`（计算 / 方程 / 取值表 / 矩阵，含分步判别式、2×2 克莱姆法则、2×2 & 3×3 矩阵运算、插入公式与绘图工作台跳转）。
  3. **局域网协作摄像头扫码入房**：新增 `CollabQRScannerViewController.swift`（`AVCaptureSession` + 模拟器/无权限降级），`Info.plist` 增加 `NSCameraUsageDescription`，`project.yml` `SFCollabFeature` 增加 `AVFoundation.framework`。
  4. **GeoGebra 自定义模板管理**：`FloatingGeoGebraWindow.swift` 增加 `Application Support/SampiFolioGeoTemplates/` 保存/加载/删除菜单，`WorkspaceViewController` 接通 `gv.onRequestPresenter`。
  5. **AI 助教 Markdown 分块渲染 + 离线公式预览**：新增 `MarkdownBlockRenderer.swift`（纯 UIKit 原生分块排版 + 单实例复用离线 `katex/index.html` 预览，支持 `$$`/`\[`/`$`/`\(` 与一键复制/插入公式），`project.yml` `SFAIFeature` 增加 `WebKit.framework`，流式阶段保留纯文本防抖动、完成后自动切换排版预览。
  6. **独立「视频 / 网页 / Slidev 链接导入」面板**：新增 `VideoLauncherViewController.swift`（剪贴板 HTTPS 提取、自动判断/网页浮窗/Slidev 三模式、本地视频选择、15 条持久化历史与长按填入/删除），替换 `WorkspaceViewController.presentVideoLauncher()` 的简易弹窗并移除冗余 `promptOnlineVideoURL()`。
  7. **浮动窗口布局记忆**：新增 `WindowLayoutStore.swift`（`UserDefaults` 持久化并按 `safeArea` 钳制），为 GeoGebra、科学计算器、参考 PDF 与视频浮窗统一接通 `onFrameCommitted`。
  8. **WebDAV 自动备份策略与多设备列表**：`WebDavSyncClient` 新增 `listDirectory`（`PROPFIND Depth: 1`）与 `listRemoteDeviceIDs`；`WebDavSettingsViewController` 新增退后台/每 15 分钟自动备份开关、最近备份时间与状态、远端设备列表点选合并；`WorkspaceViewController` 与 `SceneDelegate` 接通后台与定时非阻塞自动备份。
- 本地校验：Rust `fmt`/`clippy`/`test`（**54/54** 通过，本轮 Rust 无新增改动）、SF Symbols（61/61 命中清单与 XCTest）、零 SwiftUI（0 命中）、括号配平全通过、`check-agent-docs.ps1` 通过（`AGENTS.md=17` 行、45 文件、96 链接）。未执行 `xcodebuild` / Metal / 真机验收，待用户确认提交后由 GitHub Actions `macos-15` 构建验收。

## 2026-12-23 — 对照远端安卓 V1.0.0（`006508e`）全量补齐（本地完成，未提交）
- 对照仓库：`http://192.168.100.159:3000/csn/sampifolio-andriod.git`（`006508e`, `V1.0.0`）。
- 本轮新增与升级（纯 UIKit + Metal + Rust，零 SwiftUI，零内置模型权重）：
  1. **一笔成型升级**：`sf-ink/src/smart_shape.rs` + `sf-ffi` 补齐 6° 水平/垂直角吸附、三角形（4）、正圆（5）、正方形（6），新增 3 项 Rust 单测。
  2. **等号对齐参考线**：新增 `EqualsAlignGuide.swift` 并在 `CanvasMetalView` 挂载，检测 850ms 内两短横 `=` 后显示 6s 垂直青色虚线与悬停十字准星。
  3. **独立公式速查库 + 20 张高中/大学公式表**：新增 `FormulaLibraryData.swift`（小学/初中/高中/大学内置公式 + 2 基础/11 高中/7 大学公式表 + `CFStringTransform` 拼音首字母检索 + JSON 公式包导入）与 `FormulaLibraryViewController.swift`（单条或整表 `\begin{array}{ll}` 插入画布）。
  4. **科学计算器进阶对齐**：新增 `ExactMathEngines.swift`（`SFRational`、`SFExactMatrixEngine` 2–4×2–4 精确分数矩阵 `det/rank/RREF/A⁻¹/Aᵀ/伴随/kA/A^k/A+B/A−B/A×B`、`SFHighSchoolCalcEngine` 复数/向量/`∑`/`∏`/二项概率/`Φ(z)`/泰勒/回归/统计/三元一次方程组），升级 `ScientificCalculatorView`（5 页签 + `#id` 历史引用）与 `CalculatorAdvancedPanels`。
  5. **AI 多轮对话 + 提示词模板 + 跨窗口保活**：新增 `AIPromptSettings.swift`（`AssistantConversation.shared` 保留最近 3 轮上下文、`SFAIPromptSettingsStore` 全局/学段提示词、快捷模板、自定义 OCR 提示词、插入背景色、`AIPromptSettingsViewController`），升级 `AITutorViewController`。
  6. **在线 OCR 多源回退 + `PaddleOCR-VL-0.9B` 规格卡片**：新增 `OnlineOcrClient.swift`（DeepSeek / Gemini / 豆包 / 自定义 HTTPS OpenAI 兼容端点，Keychain 存储）与 `PaddleVlModelSpec.swift`（实验级 Q8 档开关与模型页说明），接入 `OCRResultViewController` 与 `FormulaModelManagerViewController`。
  7. **Excalidraw 官方元件市场**：新增 `ExcalidrawMarketStore.swift`，将 `ExcalidrawLibraryViewController` 升级为「本地内置 / 我的元件 / 官方市场」3 Tab，支持搜索、jsDelivr 镜像切换、离线缓存目录、预览大图、安装与卸载。
  8. **抖音分享解析 + 封面抓取 + Slidev 增强**：新增 `DouyinAndCoverServices.swift` 接入 `VideoLauncherViewController`；`SlidevCoursewareViewController` 注入 Netlify 角标屏蔽脚本并新增「截图插入画布」。
  9. **聚光灯 / 纸张设置 / 外接投屏**：`SpotlightOverlayView` 支持圆形聚光灯 / 矩形幕布切换与双指缩放；`NotebookShelfViewController` 增加「仅当前页 / 整本笔记」与 `hideGridInPdf`（`WorkspaceExportCoordinator` 生效）；`PresentationSceneDelegate` 支持完整适配 / 铺满裁切切换。
  10. **资源中心 + 协作视口跟随/资产同步 + WebDAV 内容寻址归档**：新增 `ResourceCenterViewController.swift`（9 分类 + 笔记收藏夹 + 最近视频）；`RoomSync.swift` 新增 `viewport_sync`（60ms 节流广播/接收）与 `room_asset`（哈希去重）；`WALNotebookStore.swift` 新增 `uploadContentAddressedBackup`（`blobs/<sha256>` + `manifest.json`）与 `downloadVerifiedBlob`（`project.yml` 为 `SFStorage` 补充 `CryptoKit.framework`）。
- 本地校验：Rust `fmt`/`clippy`/`test`（**57/57** 通过）、SF Symbols（63/63 命中清单与 XCTest）、零 SwiftUI（0 命中）、28 个改动 Swift 文件括号配平全通过、`check-agent-docs.ps1` 通过（`AGENTS.md=17` 行、45 文件、96 链接）。未执行 `xcodebuild` / Metal / 真机验收，待用户指令「提交 / 推送」后交由 GitHub Actions `macos-15` 构建验收。

## 2026-12-23 — 全项目多 Agent 深度审计、Liquid Glass 统一与 P0/P1/P2 全量修复
- **基线**：`63d779e`（`51363985657` `macos-26` 全绿，已下载并逐张检查真实 iPad Pro 13-inch M5 模拟器合成截图与 18 张预览）。
- **设计系统与 UI 统一（以 `AppSettingsViewController` 为基准）**：
  - 新增 `SFGlassComponents.swift`（`SFGlassMaterialView` 全链路响应「降低透明度」、`SFGlassComponents.{card,row,toggle,navigation,section,separator,action,escapeKeyCommand}`）及 `SFDesignTokens.makeGlassContainer(spacing:)`；修复 `SFGlassPanelView` 在 `Reduce Transparency` 下改设 `contentView.backgroundColor`。
  - `SFGlassDialog` 动作列表升级为分组分割卡片，优化取消/默认/破坏性按钮对比度。
  - `InsertHubViewController` 升级为分组卡片与图标化标题（`文本注释` 改用 `doc.text` 替代中文块 `textformat`）；`MoreHubViewController` 补齐分组标题图标、收敛柔和配色并合并卡片以改善右侧底部裁切。
  - 修复 `BookshelfDrawerView` 深色模式白字浅青按钮对比度、`MovableToolDockView` 工具气泡关闭回调与直达几何子菜单、`ClassroomOverlays` 可滚动套索操作条与 44pt 缩放手柄、`WorkspaceChromeBars` 原生玻璃触发钮与 44pt 热区、`WorkspaceViewController` `timerPill`/`sidePanel` 避让与键盘避让、分屏笔刷与仅 Pencil 同步、快捷菜单持久化、矮窗口自动收起轮盘、Escape 关闭叠加层、`beginBackgroundTask` 同步注册与 Keychain 回退。
  - 扩充 `ci.yml` 与 `WorkspaceAppearanceTests.testVisibleGlassPanels()` 同步采集 `Delete-light`、`Insert-light`、`More-dark`、`Settings-dark` 4 张合成截图。
- **Rust 内核（67/67 单测 + `clippy -D warnings`）**：重复截断 WAL 恢复唯一备份、启动/刷盘清理残留 `.compact-tmp`、`sf_wal_merge_bytes` 原子提交、`sf_engine_prepare_next_bake` 接入 `spatial_index`、Hold-to-Snap 保留荧光笔宽度与三角形尖角、Layer A 断开处消除幽灵三角、NaN/Inf 压感防护、迭代 RDP、`undo_stack` 512 上限、虚线手绘按世界弧长切分、pending bake TTL 放宽至 10s。
- **Metal 3 / InkCanvas / OCR**：修复 `FineRasterAA.metal` 密集溢出 O(N²) 卡死、`renderOffscreenPageImageAsync` 底纸缩放错位、离屏公式渲染 `onReady: nil` 空白、`FormulaAtlasBridge.clear()` 取消在途 `WKWebView`、`ComputeBakeScheduler` 失效后不再回调、`PDFTileRasterizer` 复用 1 MiB 缓冲；Apple Pencil 抢占手指笔画、切工具取消在途笔画、真实悬停方位角；修复 `Pix2TextMFR15Engine.deinit` C 会话泄漏、`Pix2TextORTBridge.c` 空指针与 `use_cache_branch` 分支、`FormulaModelStore` 下载/删除竞态与 `.part` 校验保留、`UniMERNetProcessor` BOM/JSON/`.part`/YAML 解析与 LaTeX 清洗边界、`OnlineOcrSettingsViewController` 滚动/键盘/HTTPS 校验。
- **业务模块与存储/网络/生命周期**：修复科学计算器 `1e-08` 词法、计算器全页签滚动与矩阵/取值表插入、协作 Bonjour 主机解析与开房房号/防劫持/`allowEdits` 竞态、扫码 `deinit` 与旋转、AI 多阶段草稿保护/模型持久化/KaTeX 失败与深浅色重绘、GeoGebra `ready` 命令队列、视频浮窗玻璃与播放结束/错误态、网页导航限制、WebDAV 按 endpoint+notebook 去重与流式 SHA-256/`fromFile:` 上传与 `XMLParser`、`NotebookLibraryStore` 损坏 `catalog.json` 保护、`Info.plist` `NSPhotoLibraryAddUsageDescription`、`PresentationSceneDelegate` 尊重导出挂起与定时器清理、`MemoryBudgetCoordinator` 结合 `os_proc_available_memory()`、`RoomSync` 状态清理与资产 SHA-256 校验、`CollabTrustDelegate` 自签名钉扎、`SFLatexSanitizer` 静态正则与外层定界符保护、`KaTeXFontLoader` 线程安全。
- **本地门禁**：零 SwiftUI、`check-agent-docs.ps1` 通过、SF Symbols 68/68 对齐清单与测试、Rust `fmt`/`clippy`/`test`（67/67）通过；待推送双仓库并在 GitHub Actions `macos-26` 上完成编译、XCTest、合成截图复审与 `.ipa` 下载（真机 M1 iPad 验收项另行标注）。






