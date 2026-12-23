# SampiFolio 安卓与 iPad 功能对照

Android 006508e → iPad 24c952b ｜ 36 项差异与复测任务

建议先保证笔记能安全往返，再补课堂工作流。暂时保留安卓原件，用副本试迁移。向学生发 PDF 前应重新检查遮挡和导出结果。

按固定源码快照检查，参考 Android 仓库 19 张界面的索引。iPad 协议测试在 4c92029 上执行，已核对 e57a84b 仅增加三行 UI 主线程标注，之后的 24c952b 只修改内存管理模块导入，协议与本文引用的功能代码未变。未执行双机、服务端或 Apple 真机验收。

P0 优先验证数据完整性和学生版答案保护，P1 影响核心流程，P2 影响效率或操作一致性。36 项按工作拆分，含同一底层原因的不同影响，不代表 36 个独立缺陷或完成度。

“协议复现”仅表示合成样本经过 iPad Rust 导入和导出函数后的结果。“未见对应”指未定位到同等完整入口或实现，其他项为源码判断与待验场景。源码定位保留 Forgejo 固定提交和路径。

已找到对应能力的项目包括长按规整、等号导引、笔尖与铅笔等级、整笔及分割擦除、函数数表、统计回归、矩阵、离线 GeoGebra、公式与文字 OCR、聚光灯、草稿纸、计时器、分屏、书签、整本去网格、Slidev 逐页批注。未把 S Pen、Android 安装更新和系统语音服务原样移植列为缺陷。

## 复测摘要

6 组合成样本 · sf-protocol 现有 10 项单测通过

ordinary 普通笔迹 2 → 2 点，文本 Hello 和公式 x^2 可见于输出。compact 按 Android backup 的大端浮点与 GZIP 格式构造 2 点恢复字段，不含 Jetpack 二进制输入；输出 points 为空且无恢复字段。未在设备生成真实 Ink 文件。

media 图片键变成 Base64，media_blobs 1 → 0，GGB 附件表消失，视频及几何引用仍在。GGB 内容只作占位，未测试几何引擎。

teaching 消失的 11 个页字段为 activeLayerId、solutionLayersEnabled、mathTables、tags、difficulty、isMistake、problemTitle、problemStage、noteSummary、artwork 和 paperThemeOverride。根节点 design 也未保留。

graph 范围、颜色、标记点、显隐和角度制写入 androidExtras 并能回传。size 两块各 410000 字节的合成数据触发 page overlay exceeds 1 MiB，测试的是容量边界，不涉及图片解码。

以上样本为最小协议片段，不代表完整安卓 App 导出包，也没有经过 Swift UI、WAL 重开或 Android 导入验收。建议用设备生成的匿名副本继续验证。

## SF-01 · P0 · 压缩手写笔迹（协议复现）

**Android** 启用 Jetpack Ink 时，部分钢笔、铅笔和荧光笔把 points 清空，改存压缩输入和恢复数据。

**iPad** 只读 points。含两个采样点的恢复样本被接受，再输出时为零点，恢复字段也消失。普通两点样本正常。

**验收** 优先解码恢复数据。无法还原时拒绝静默成功，测试兼容开关和三种笔具。

MainActivity.kt L133 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/app/src/main/java/com/sampifolio/nativeapp/MainActivity.kt#L133` · JetpackInkBridge.kt L68 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/engine/ink/src/main/java/com/sampifolio/nativeapp/canvas/JetpackInkBridge.kt#L68` · PagedStore.kt L47 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/core/storage/src/main/java/com/sampifolio/nativeapp/storage/PagedStore.kt#L47`  /  mathnote_v2.rs L59 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/rust-core/crates/sf-protocol/src/mathnote_v2.rs#L59` · WALNotebookStore.swift L63 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/ios-app/Modules/SFStorage/Sources/WALNotebookStore.swift#L63`

## SF-02 · P0 · 图片回传 Android（协议复现）

**Android** 图片 blobKey 应是 64 位十六进制摘要，媒体表保存原文。

**iPad** 再导出将 Base64 写入 blobKey，media_blobs 为空。按 Android 的检查会失败，未实际在安卓端运行。

**验收** 按内容去重并正式打包，双向导入后比对图片字节和位置。

PagedStore.kt L61 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/core/storage/src/main/java/com/sampifolio/nativeapp/storage/PagedStore.kt#L61` · PagedStore.kt L63 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/core/storage/src/main/java/com/sampifolio/nativeapp/storage/PagedStore.kt#L63`  /  workspace_cards.rs L249 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/rust-core/crates/sf-protocol/src/workspace_cards.rs#L249` · mathnote_v2.rs L356 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/rust-core/crates/sf-protocol/src/mathnote_v2.rs#L356`

## SF-03 · P0 · 视频封面、GGB 附件和封面图（协议复现）

**Android** 视频封面和几何预览随媒体表，构造文件与自定义背景另行打包。

**iPad** 视频和几何卡仍有引用，媒体表为空，样本的 ggb_blobs 消失。导出器也未输出 artworkData。

**验收** 附件随本迁移，离线重开后能点开原构造。素材缺失时逐项报告。

NotebookRepository.kt L153 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/core/storage/src/main/java/com/sampifolio/nativeapp/storage/NotebookRepository.kt#L153` · GgbFileStore.kt L144 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/core/storage/src/main/java/com/sampifolio/nativeapp/storage/GgbFileStore.kt#L144` · NotebookArtwork.kt L129 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/core/storage/src/main/java/com/sampifolio/nativeapp/storage/NotebookArtwork.kt#L129`  /  workspace_cards.rs L162 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/rust-core/crates/sf-protocol/src/workspace_cards.rs#L162` · mathnote_v2.rs L331 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/rust-core/crates/sf-protocol/src/mathnote_v2.rs#L331`

## SF-04 · P0 · 教学数据与笔记本设计（协议复现）

**Android** 页保存题目信息、微表格、图层、背景覆盖，本有 design。

**iPad** 样本中 11 个页字段和根节点 design 消失，影响错题标记与同题多解。

**验收** 先无损保留未知字段，再接入可编辑模型。验证原页、复制页和修改后再导出。

NotebookModels.kt L341 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/core/model/src/main/java/com/sampifolio/nativeapp/model/NotebookModels.kt#L341` · NotebookModels.kt L364 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/core/model/src/main/java/com/sampifolio/nativeapp/model/NotebookModels.kt#L364`  /  mathnote_v2.rs L188 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/rust-core/crates/sf-protocol/src/mathnote_v2.rs#L188` · workspace_cards.rs L162 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/rust-core/crates/sf-protocol/src/workspace_cards.rs#L162`

## SF-05 · P1 · 单页多图容量（协议复现）

**Android** 安卓按内容分离资源，备份包含媒体表。

**iPad** 两份各 410000 字节的合成媒体在转为内联数据后超过单页 1 MiB 限制。与整本 64 MiB 限制不同。

**验收** 保留安全上限，改为分离媒体和引用，失败时定位到哪页哪张图。

PagedStore.kt L47 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/core/storage/src/main/java/com/sampifolio/nativeapp/storage/PagedStore.kt#L47` · NotebookRepository.kt L184 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/core/storage/src/main/java/com/sampifolio/nativeapp/storage/NotebookRepository.kt#L184`  /  workspace_cards.rs L184 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/rust-core/crates/sf-protocol/src/workspace_cards.rs#L184` · WorkspaceOverlayStore.swift L121 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/ios-app/App/Sources/Coordinators/WorkspaceOverlayStore.swift#L121`

## SF-06 · P0 · 多页 PDF 持久化（待实机）

**Android** 导入本地副本，按 PDF 页数创建笔记页并绑定文件名和页码。

**iPad** 主画布导入路径只见加载文档、设 hasPDF 和刷新。翻页仍受笔记页数约束，未见等量建页及重开绑定。

**验收** 空白单页本导入 12 页，在第 8 页书写，切本、重启、导出后核对 12 页与笔迹位置。

NativePdfEngine.kt L31 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/core/storage/src/main/java/com/sampifolio/nativeapp/storage/NativePdfEngine.kt#L31` · NativePdfEngine.kt L52 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/core/storage/src/main/java/com/sampifolio/nativeapp/storage/NativePdfEngine.kt#L52`  /  WorkspaceViewController.swift L2355 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/ios-app/App/Sources/WorkspaceViewController.swift#L2355` · WorkspaceViewController.swift L2072 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/ios-app/App/Sources/WorkspaceViewController.swift#L2072` · PDFTileRasterizer.swift L34 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/ios-app/Modules/SFMetalRenderer/Sources/PDFTileRasterizer.swift#L34`

## SF-07 · P0 · 学生版隐藏答案（源码风险）

**Android** 保留胶带导出时强制全部遮住，并将遮挡页合成单张图。

**iPad** 整本导出跳过已揭开胶带，底图和胶带分开绘制，未见学生版强遮盖与不可分离处理。课堂揭晓后可能带答案发给学生。

**验收** 分学生版与教师版，学生版遮盖后合并输出，验证导出的可选文本和底图均不含答案。

NativePdfEngine.kt L92 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/core/storage/src/main/java/com/sampifolio/nativeapp/storage/NativePdfEngine.kt#L92` · DocumentTransfer.kt L48 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/app/src/main/java/com/sampifolio/nativeapp/DocumentTransfer.kt#L48`  /  WorkspaceExportCoordinator.swift L251 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/ios-app/App/Sources/Coordinators/WorkspaceExportCoordinator.swift#L251` · WorkspaceExportCoordinator.swift L309 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/ios-app/App/Sources/Coordinators/WorkspaceExportCoordinator.swift#L309`

## SF-08 · P1 · 单页 PDF 与整本导出（部分实现）

**Android** 逐页按纸张偏好绘制，可选择保留遮挡。

**iPad** 单页走画布快照，整本走离屏渲染并读取去网格设置。两条路径的裁切、分辨率和去网格行为需统一。

**验收** 同页在 40% 和 200% 缩放下分别导出，与整本对应页对比四角和网格。

NativePdfEngine.kt L100 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/core/storage/src/main/java/com/sampifolio/nativeapp/storage/NativePdfEngine.kt#L100`  /  WorkspaceViewController.swift L1602 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/ios-app/App/Sources/WorkspaceViewController.swift#L1602` · WorkspaceExportCoordinator.swift L212 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/ios-app/App/Sources/Coordinators/WorkspaceExportCoordinator.swift#L212`

## SF-09 · P1 · 备份快照与远端重置（源码风险）

**Android** 远端清单变化会重新检查，缓存区分地址及用户。

**iPad** 新版已按端点区分缓存，但先算摘要再从原 URL 上传，设备 WAL 又单独上传。未见在命中缓存时核对远端对象仍存在。

**验收** 用同一不可变快照上传。测试边写边备份、远端重建目录与切换账号后的恢复。

WebDavBackupManager.kt L135 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/core/storage/src/main/java/com/sampifolio/nativeapp/storage/WebDavBackupManager.kt#L135`  /  WALNotebookStore.swift L272 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/ios-app/Modules/SFStorage/Sources/WALNotebookStore.swift#L272` · WorkspaceViewController.swift L1371 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/ios-app/App/Sources/WorkspaceViewController.swift#L1371`

## SF-10 · P1 · WebDAV 跨端恢复（协议差异）

**Android** 清单引用分页 JSON、历史和附件。

**iPad** 同样使用 notebooks/<id>/manifest.json，但记录 WAL 备份，恢复按设备下载 .sfwal。两端清单语义不同。

**验收** 先隔离格式和命名空间，再提供显式迁移。验证同 ID 不覆盖以及跨端恢复副本。

WebDavBackupManager.kt L139 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/core/storage/src/main/java/com/sampifolio/nativeapp/storage/WebDavBackupManager.kt#L139` · WebDavBackupManager.kt L161 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/core/storage/src/main/java/com/sampifolio/nativeapp/storage/WebDavBackupManager.kt#L161`  /  WALNotebookStore.swift L251 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/ios-app/Modules/SFStorage/Sources/WALNotebookStore.swift#L251` · WorkspaceViewController.swift L1402 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/ios-app/App/Sources/WorkspaceViewController.swift#L1402`

## SF-11 · P1 · 版本历史与冲突恢复（未见对应）

**Android** 有本地和远端历史、冲突副本、回滚前自动存档。

**iPad** 有手动和定时备份、设备日志合并，未见供用户浏览、选版和恢复的历史列表。

**验收** 误删页面后能选昨晚版本另存为副本，当前工作不被覆盖。

VersionHistorySheet.kt L74 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/app/src/main/java/com/sampifolio/nativeapp/ui/gemini/VersionHistorySheet.kt#L74` · VersionHistorySheet.kt L105 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/app/src/main/java/com/sampifolio/nativeapp/ui/gemini/VersionHistorySheet.kt#L105`  /  PageAndProblemViewControllers.swift L488 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/ios-app/Modules/SFNotebookFeature/Sources/PageAndProblemViewControllers.swift#L488` · WALNotebookStore.swift L251 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/ios-app/Modules/SFStorage/Sources/WALNotebookStore.swift#L251`

## SF-12 · P1 · 跨端课堂增量与实时笔迹（协议差异）

**Android** 按版本向量协商，增量是元素数组，另有 live_stroke 与 presence。

**iPad** RoomSync 要求 sfWalV1 等于本机笔记 ID，增量取 packet.data。相同房间号不足以证明互通，未见对应实时帧处理。

**验收** 实测安卓主持和 iPad 主持两方向，逐项验证入会、落笔前预览、擦除、跟随和重连。

CollabSessionController.kt L159 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/feature/collab/src/main/java/com/sampifolio/nativeapp/collab/CollabSessionController.kt#L159` · CollabSessionController.kt L174 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/feature/collab/src/main/java/com/sampifolio/nativeapp/collab/CollabSessionController.kt#L174`  /  RoomSync.swift L187 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/ios-app/App/Sources/RoomSync.swift#L187` · RoomSync.swift L196 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/ios-app/App/Sources/RoomSync.swift#L196`

## SF-13 · P1 · 协作附件（部分实现）

**Android** 上传与下载图片、网格及 GGB 内容，重建本地资源。

**iPad** 有 room_asset 和校验代码，但应用源码未找到 broadcastAsset 的调用或 onReceiveAsset 的赋值。WAL 内联图片另计。

**验收** 异机首次加入、晚加入和重连均恢复图片与 GGB，测试大附件与去重。

RoomAssets.kt L45 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/feature/collab/src/main/java/com/sampifolio/nativeapp/collab/RoomAssets.kt#L45` · RoomAssets.kt L53 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/feature/collab/src/main/java/com/sampifolio/nativeapp/collab/RoomAssets.kt#L53`  /  RoomSync.swift L205 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/ios-app/App/Sources/RoomSync.swift#L205` · RoomSync.swift L219 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/ios-app/App/Sources/RoomSync.swift#L219`

## SF-14 · P1 · 桌面端与 Homelab 双向同步（未见对应）

**Android** 独立局域网服务地址，可上传当前本和拉取版本。

**iPad** 有协作房间和 WebDAV，未见同一套独立上传与拉取客户端。

**验收** 以已有桌面服务实测上传、拉取和冲突保护。

WorkspaceLanSyncSheet.kt L39 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/feature/collab/src/main/java/com/sampifolio/nativeapp/ui/gemini/WorkspaceLanSyncSheet.kt#L39` · OrcaAndSyncClients.kt L218 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/app/src/main/java/com/sampifolio/nativeapp/network/OrcaAndSyncClients.kt#L218`  /  WorkspaceViewController.swift L1361 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/ios-app/App/Sources/WorkspaceViewController.swift#L1361` · RoomSync.swift L187 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/ios-app/App/Sources/RoomSync.swift#L187`

## SF-15 · P1 · 同题多解图层（未见对应）

**Android** 公共层、解法一、解法二、反例，显示与橡皮按层工作。

**iPad** 协议保留单笔 layerId，未见页级开关、切层入口和编辑隔离。

**验收** 切换解法只保留公共题干，擦除和撤销不影响其他解法。

ClassroomTools.kt L163 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/app/src/main/java/com/sampifolio/nativeapp/ui/gemini/ClassroomTools.kt#L163` · MathFormulaTablePresets.kt L30 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/core/model/src/main/java/com/sampifolio/nativeapp/model/MathFormulaTablePresets.kt#L30` · InkEraser.kt L192 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/engine/ink/src/main/java/com/sampifolio/nativeapp/canvas/InkEraser.kt#L192`  /  mathnote_v2.rs L39 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/rust-core/crates/sf-protocol/src/mathnote_v2.rs#L39` · WorkspacePanels.swift L618 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/ios-app/App/Sources/Chrome/WorkspacePanels.swift#L618`

## SF-16 · P1 · 可编辑数学微表格（未见对应）

**Android** 单调性表、分布列、函数取值表、常用公式表可插入与增减列。

**iPad** 计算器有数表，画布卡片没有表格类型与单元格交互。

**验收** 插入单调表，增列、填符号、手写、移动、撤销和导出。

InsertHubSheet.kt L74 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/app/src/main/java/com/sampifolio/nativeapp/ui/gemini/InsertHubSheet.kt#L74` · MathTableInteraction.kt L125 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/engine/ink/src/main/java/com/sampifolio/nativeapp/canvas/MathTableInteraction.kt#L125` · MathFormulaTablePresets.kt L8 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/core/model/src/main/java/com/sampifolio/nativeapp/model/MathFormulaTablePresets.kt#L8`  /  PageOverlay.swift L25 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/ios-app/App/Sources/Chrome/PageOverlay.swift#L25` · CalculatorAdvancedPanels.swift L277 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/ios-app/Modules/SFCalculatorFeature/Sources/CalculatorAdvancedPanels.swift#L277`

## SF-17 · P1 · 动态几何四个课堂演示（部分实现）

**Android** 二次函数、三角函数、圆周角定理、抛物线焦准可调参并插入画面。

**iPad** 有 GeoGebra 抛物线、三角、单位圆等模板，未见独立四主题面板，尤其缺圆周角和焦准两套同等引导。

**验收** 拖点和调参同步更新量值、公式、图像，保留参数回插笔记。

DynamicGeometryDialog.kt L38 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/app/src/main/java/com/sampifolio/nativeapp/ui/DynamicGeometryDialog.kt#L38` · DynamicGeometryDialog.kt L115 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/app/src/main/java/com/sampifolio/nativeapp/ui/DynamicGeometryDialog.kt#L115`  /  FloatingGeoGebraWindow.swift L394 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/ios-app/Modules/SFMediaWindowFeature/Sources/FloatingGeoGebraWindow.swift#L394`

## SF-18 · P1 · 题库来源及筛选（部分实现）

**Android** 整页和局部摘题、原页预览、多标签同时满足、跨本来源。

**iPad** 按本存储，可按错题和学段筛选，支持难度、知识点、提示。未见跨本多条件及局部题图工作流。

**验收** 套索截一题归档，跨两本按两个标签筛选并预览。

WorkspaceProblemBank.kt L42 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/app/src/main/java/com/sampifolio/nativeapp/WorkspaceProblemBank.kt#L42` · ProblemBankSheet.kt L102 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/feature/notebook/src/main/java/com/sampifolio/nativeapp/ui/gemini/ProblemBankSheet.kt#L102`  /  NotebookLibraryStore.swift L108 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/ios-app/Modules/SFStorage/Sources/NotebookLibraryStore.swift#L108` · PageAndProblemViewControllers.swift L356 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/ios-app/Modules/SFNotebookFeature/Sources/PageAndProblemViewControllers.swift#L356`

## SF-19 · P1 · 错题跳回原页（源码风险）

**Android** 按 docId 与 pageId 查源页，移除后报错。

**iPad** 回跳直接使用 item.pageIndex。未找到页面重排后重映射题库记录的逻辑。

**验收** 给第 5 页打标，删除第 2 页再跳回应到原题；删源页显示失效。

WorkspaceProblemBank.kt L60 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/app/src/main/java/com/sampifolio/nativeapp/WorkspaceProblemBank.kt#L60`  /  PageAndProblemViewControllers.swift L389 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/ios-app/Modules/SFNotebookFeature/Sources/PageAndProblemViewControllers.swift#L389` · WorkspaceViewController.swift L2072 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/ios-app/App/Sources/WorkspaceViewController.swift#L2072`

## SF-20 · P1 · 专题讲义生成（未见对应）

**Android** 选题后一页一题或两题，支持保留原页或按预览生成题图、难度、来源。

**iPad** 已有错题本和整本 PDF，未见从题库批量选题生成新讲义。

**验收** 跨本选三题，两题一页生成两页，核对排序、出处和打印版。

TopicHandoutBuilder.kt L12 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/core/storage/src/main/java/com/sampifolio/nativeapp/storage/TopicHandoutBuilder.kt#L12` · WorkspaceProblemBank.kt L111 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/app/src/main/java/com/sampifolio/nativeapp/WorkspaceProblemBank.kt#L111`  /  PageAndProblemViewControllers.swift L354 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/ios-app/Modules/SFNotebookFeature/Sources/PageAndProblemViewControllers.swift#L354` · WorkspaceExportCoordinator.swift L124 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/ios-app/App/Sources/Coordinators/WorkspaceExportCoordinator.swift#L124`

## SF-21 · P1 · 离线整题与表格 OCR（部分实现）

**Android** 任务路由区分单公式、整题、表格，后两者使用 PaddleOCR-VL。

**iPad** 已接文字、公式和在线识别。VL 相关代码主要是模型说明、量化偏好和复制镜像，未找到对应本地整题与表格推理路径。

**验收** 断网识别一张含中文、公式和表格的题图，逐块校对并插入可编辑内容。

OfflineOcrRouter.kt L320 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/feature/ocr/src/main/java/com/sampifolio/nativeapp/network/OfflineOcrRouter.kt#L320` · PaddleVlOcrEngine.kt L169 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/feature/ocr/src/main/java/com/sampifolio/nativeapp/network/PaddleVlOcrEngine.kt#L169`  /  PaddleVlModelSpec.swift L36 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/ios-app/Modules/SFOCRFeature/Sources/PaddleVlModelSpec.swift#L36` · FormulaModelManagerViewController.swift L258 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/ios-app/Modules/SFOCRFeature/Sources/FormulaModelManagerViewController.swift#L258`

## SF-22 · P1 · 离线课件包与课件库（部分实现）

**Android** 可导入 dist.zip，查找 index.html，管理已存课件和链接。

**iPad** 有 HTTPS Slidev 和按页保存批注，资源中心主要提供启动入口。未见本地课件包解压、离线索引和收藏管理。

**验收** 导入完整课件，断网重开，跳页、批注和本地媒体可用。

CourseDeck.kt L49 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/feature/media-window/src/main/java/com/sampifolio/nativeapp/ui/gemini/CourseDeck.kt#L49` · WebBrowserWindowHost.kt L128 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/feature/media-window/src/main/java/com/sampifolio/nativeapp/ui/gemini/WebBrowserWindowHost.kt#L128` · ResourceCenter.kt L138 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/feature/notebook/src/main/java/com/sampifolio/nativeapp/ui/gemini/ResourceCenter.kt#L138`  /  SlidevCoursewareViewController.swift L243 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/ios-app/App/Sources/Chrome/SlidevCoursewareViewController.swift#L243` · ResourceCenterViewController.swift L170 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/ios-app/App/Sources/Chrome/ResourceCenterViewController.swift#L170`

## SF-23 · P2 · 课件批注和框选回插（部分实现）

**Android** 课件内有钢笔、荧光、激光、橡皮和框选截图。

**iPad** 支持逐页笔写、手指模式、撤销、清空和截图，未见同级工具切换与区域回插。

**验收** 在交互课件框选一道题，选择是否带批注，回插后比例正确。

CourseAnnotationOverlayView.kt L24 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/feature/media-window/src/main/java/com/sampifolio/nativeapp/ui/gemini/CourseAnnotationOverlayView.kt#L24` · WebBrowserWindowHost.kt L287 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/feature/media-window/src/main/java/com/sampifolio/nativeapp/ui/gemini/WebBrowserWindowHost.kt#L287`  /  SlidevCoursewareViewController.swift L104 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/ios-app/App/Sources/Chrome/SlidevCoursewareViewController.swift#L104` · SlidevCoursewareViewController.swift L133 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/ios-app/App/Sources/Chrome/SlidevCoursewareViewController.swift#L133`

## SF-24 · P1 · GeoGebra 可回编卡片（部分实现）

**Android** 可区分插入构造卡与截图，卡片带 GGB 文件、标题和模式。

**iPad** 离线浮窗、导入 GGB、自存模板和回插截图均有。画布无对应可回编卡片，原卡主要作为兼容数据保留。

**验收** 双击卡片编辑动点，保存更新原卡并离线重开。

GeoGebraWindowHost.kt L150 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/feature/media-window/src/main/java/com/sampifolio/nativeapp/ui/gemini/GeoGebraWindowHost.kt#L150` · NotebookModels.kt L296 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/core/model/src/main/java/com/sampifolio/nativeapp/model/NotebookModels.kt#L296`  /  FloatingGeoGebraWindow.swift L406 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/ios-app/Modules/SFMediaWindowFeature/Sources/FloatingGeoGebraWindow.swift#L406` · WorkspaceViewController.swift L1895 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/ios-app/App/Sources/WorkspaceViewController.swift#L1895` · PageOverlay.swift L25 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/ios-app/App/Sources/Chrome/PageOverlay.swift#L25`

## SF-25 · P1 · 带时间戳的视频笔记（部分实现）

**Android** 视频卡含来源、作者、封面、时间戳，可从资源中心按笔记页查找。

**iPad** 有本地播放、分享链接解析、网页浮窗及历史，未见绑定页面及播放位置的原生视频卡。

**验收** 插入 05:20 备注，重开笔记从卡片定位并跳回来源页。

WorkspaceVideoInsertSheet.kt L68 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/app/src/main/java/com/sampifolio/nativeapp/ui/gemini/WorkspaceVideoInsertSheet.kt#L68` · ResourceCenter.kt L65 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/feature/notebook/src/main/java/com/sampifolio/nativeapp/ui/gemini/ResourceCenter.kt#L65`  /  VideoLauncherViewController.swift L80 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/ios-app/App/Sources/Chrome/VideoLauncherViewController.swift#L80` · ResourceCenterViewController.swift L197 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/ios-app/App/Sources/Chrome/ResourceCenterViewController.swift#L197` · PageOverlay.swift L25 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/ios-app/App/Sources/Chrome/PageOverlay.swift#L25`

## SF-26 · P2 · 函数图像状态（部分实现）

**Android** 卡片记录坐标范围、颜色、标记点、隐藏项、角度制等。

**iPad** 往返样本中扩展值能保留，但当前 SFGraphCard 只接标题、表达式及位置，图像可能与原图不同。

**验收** 导入有隐藏曲线和标记点的图，核对显示、修改与重开。

NotebookModels.kt L212 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/core/model/src/main/java/com/sampifolio/nativeapp/model/NotebookModels.kt#L212`  /  SFModelTypes.swift L277 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/ios-app/Modules/SFModel/Sources/SFModelTypes.swift#L277` · workspace_cards.rs L106 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/rust-core/crates/sf-protocol/src/workspace_cards.rs#L106`

## SF-27 · P2 · 资料图库与原图裁切（部分实现）

**Android** 资料窗分笔记、PDF、图库，可以从源图解码选区。

**iPad** 有资料侧栏、图片导入和 PDF 预览，未见同样的文件夹图库与源分辨率选区导出流程。

**验收** 连续从同一资料目录框选两题插入，核对清晰度与比例。

ReferenceWindow.kt L106 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/app/src/main/java/com/sampifolio/nativeapp/ui/gemini/ReferenceWindow.kt#L106` · ReferenceExporter.kt L19 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/app/src/main/java/com/sampifolio/nativeapp/feature/reference/ReferenceExporter.kt#L19`  /  ReferenceShelfPanel.swift L38 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/ios-app/App/Sources/Chrome/ReferenceShelfPanel.swift#L38` · ReferenceShelfPanel.swift L67 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/ios-app/App/Sources/Chrome/ReferenceShelfPanel.swift#L67`

## SF-28 · P2 · 混合套索跨页复制（部分实现）

**Android** 笔迹、公式、文本、图像、视频和几何卡等可装入同一 SelectionPayload。

**iPad** 套索复制调用笔迹原地偏移复制，卡片有独立复制操作。未见混合选区跨页保留相对位置的粘贴。

**验收** 圈住图、公式和批注，换页粘贴后整体撤销。

SelectionPayload.kt L8 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/engine/ink/src/main/java/com/sampifolio/nativeapp/canvas/SelectionPayload.kt#L8` · SelectionActions.kt L14 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/app/src/main/java/com/sampifolio/nativeapp/SelectionActions.kt#L14`  /  WorkspaceViewController.swift L351 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/ios-app/App/Sources/WorkspaceViewController.swift#L351` · PageOverlay.swift L25 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/ios-app/App/Sources/Chrome/PageOverlay.swift#L25`

## SF-29 · P2 · 转盘形态与左右手（部分实现）

**Android** 两种控件可分设圆盘、条形、隐藏，快捷工具可左侧展开并重置位置。

**iPad** 有可移动工具坞、转盘固定与文字开关。未见两套转盘的独立三态及镜像选项。

**验收** 左手模式在竖屏、横屏、分屏重启后保持，且不挡页码。

WorkspaceSettingsWheel.kt L14 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/app/src/main/java/com/sampifolio/nativeapp/ui/gemini/WorkspaceSettingsWheel.kt#L14` · WorkspaceSettingsWheel.kt L65 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/app/src/main/java/com/sampifolio/nativeapp/ui/gemini/WorkspaceSettingsWheel.kt#L65`  /  AppSettingsViewController.swift L95 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/ios-app/App/Sources/Chrome/AppSettingsViewController.swift#L95` · WorkspaceChromeBars.swift L1023 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/ios-app/App/Sources/Chrome/WorkspaceChromeBars.swift#L1023`

## SF-30 · P2 · 转盘双方案槽位（部分实现）

**Android** 普通书写与套索选中各有一组内外圈，可替换、排序、恢复默认。

**iPad** 快捷动作由固定数组构建，套索另有操作条。自定义笔色不等于自定义快捷槽。

**验收** 分别配置两组槽位，选中与取消时自动切换且可恢复。

WorkspaceSettingsWheel.kt L71 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/app/src/main/java/com/sampifolio/nativeapp/ui/gemini/WorkspaceSettingsWheel.kt#L71` · WorkspaceSettingsWheel.kt L100 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/app/src/main/java/com/sampifolio/nativeapp/ui/gemini/WorkspaceSettingsWheel.kt#L100`  /  WorkspaceChromeBars.swift L1023 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/ios-app/App/Sources/Chrome/WorkspaceChromeBars.swift#L1023` · ClassroomOverlays.swift L88 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/ios-app/App/Sources/Chrome/ClassroomOverlays.swift#L88`

## SF-31 · P2 · 等号轻微对齐校正（部分实现）

**Android** 导引线与抬笔微居中可分开设置，对小偏差主动校正。

**iPad** 已实现虚线、悬停和提交笔画观察。未见对应微移开关与笔迹坐标校正，区别于长按规整形状。

**验收** 开关前后测试连续三行等式，明显错开的等号保持原位。

EqualsAlignGuide.kt L60 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/engine/ink/src/main/java/com/sampifolio/nativeapp/canvas/EqualsAlignGuide.kt#L60` · ClassroomTools.kt L67 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/app/src/main/java/com/sampifolio/nativeapp/ui/gemini/ClassroomTools.kt#L67`  /  CanvasMetalView.swift L510 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/ios-app/Modules/SFInkCanvas/Sources/CanvasMetalView.swift#L510` · EqualsAlignGuide.swift L62 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/ios-app/Modules/SFInkCanvas/Sources/EqualsAlignGuide.swift#L62`

## SF-32 · P2 · 自定义封面与默认页模板（部分实现）

**Android** 可导入图片或单页 PDF 作为封面与模板，可设为首页和后续新页默认。

**iPad** 预设封面、纸张主题、密度和范围已有。未见同等附件模板库、封面首页和末页上拉新增选项。

**验收** 导入学校讲义模板，创建三页、切本重开，封面和后续页面分别正确。

NotebookSettings.kt L75 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/app/src/main/java/com/sampifolio/nativeapp/ui/gemini/NotebookSettings.kt#L75` · NotebookSettings.kt L114 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/app/src/main/java/com/sampifolio/nativeapp/ui/gemini/NotebookSettings.kt#L114` · NotebookSettings.kt L125 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/app/src/main/java/com/sampifolio/nativeapp/ui/gemini/NotebookSettings.kt#L125`  /  NotebookShelfViewController.swift L139 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/ios-app/Modules/SFNotebookFeature/Sources/NotebookShelfViewController.swift#L139` · NotebookLibraryStore.swift L70 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/ios-app/Modules/SFStorage/Sources/NotebookLibraryStore.swift#L70`

## SF-33 · P2 · 多行文本输入（部分实现）

**Android** 专用文本面板支持多行输入和保存。

**iPad** 轻点画布和通用编辑框使用单行输入控件。已有粘贴和文本渲染，不等于能直接多段编辑。

**验收** 直接输入三行，换行、选区编辑、重开和 PDF 均保持。

WorkspaceTextInsertSheet.kt L32 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/app/src/main/java/com/sampifolio/nativeapp/ui/gemini/WorkspaceTextInsertSheet.kt#L32`  /  WorkspaceViewController.swift L2127 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/ios-app/App/Sources/WorkspaceViewController.swift#L2127` · SFGlassPanelController.swift L270 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/ios-app/Modules/SFUIKitDesign/Sources/SFGlassPanelController.swift#L270`

## SF-34 · P1 · Orca 局域网接入（部分实现）

**Android** 有配对码解析、连接测试、专用局域网客户端和会话。

**iPad** 可选 Orca，但默认指向 HTTPS 兼容聊天端点，未见原有配对及 RPC 客户端链路。

**验收** 用已有服务配对，验证服务发现、模型选择、会话恢复和取消。

WorkspaceSettings.kt L289 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/app/src/main/java/com/sampifolio/nativeapp/ui/gemini/WorkspaceSettings.kt#L289` · OrcaAndSyncClients.kt L100 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/app/src/main/java/com/sampifolio/nativeapp/network/OrcaAndSyncClients.kt#L100`  /  AITutorViewController.swift L297 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/ios-app/Modules/SFAIFeature/Sources/AITutorViewController.swift#L297` · AITutorSSEClient.swift L34 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/ios-app/Modules/SFAIFeature/Sources/AITutorSSEClient.swift#L34`

## SF-35 · P2 · 应用内语音提问及多附件（未见对应）

**Android** 有语音识别面板、语音提交、待发送图片附件。

**iPad** 现有文本提问与选区或画布截图。未见同等语音波形、确认发送和多图队列。系统听写可作替代。

**验收** 语音转写后编辑，附两张图，取消时不发送，拒绝麦克风权限仍可打字。

GeminiVoiceWaveform.kt L52 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/feature/ai/src/main/java/com/sampifolio/nativeapp/ui/gemini/GeminiVoiceWaveform.kt#L52` · GeminiAssistantSheet.kt L201 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/feature/ai/src/main/java/com/sampifolio/nativeapp/ui/gemini/GeminiAssistantSheet.kt#L201` · GeminiAssistantSheet.kt L330 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/feature/ai/src/main/java/com/sampifolio/nativeapp/ui/gemini/GeminiAssistantSheet.kt#L330`  /  AITutorViewController.swift L332 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/ios-app/Modules/SFAIFeature/Sources/AITutorViewController.swift#L332`

## SF-36 · P2 · 资源中心内容索引（部分实现）

**Android** 课件、视频等能按真实资源及所属笔记页进入。

**iPad** 九类导航已具备，部分分类仍是快捷入口，视频主要来自近期链接。

**验收** 在两本笔记插入同一视频，按来源页分别检索、打开和清理失效链接。

ResourceCenter.kt L65 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/feature/notebook/src/main/java/com/sampifolio/nativeapp/ui/gemini/ResourceCenter.kt#L65` · ResourceCenter.kt L138 `sampifolio-andriod/src/commit/006508e043f51775ec269095f57c2ef5ef7598df/native-app/feature/notebook/src/main/java/com/sampifolio/nativeapp/ui/gemini/ResourceCenter.kt#L138`  /  ResourceCenterViewController.swift L170 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/ios-app/App/Sources/Chrome/ResourceCenterViewController.swift#L170` · ResourceCenterViewController.swift L197 `SampiFolio-ios/src/commit/24c952bc2747bf152bacddf195e505581e04af11/ios-app/App/Sources/Chrome/ResourceCenterViewController.swift#L197`
