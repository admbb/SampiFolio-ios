# 交接日志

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






