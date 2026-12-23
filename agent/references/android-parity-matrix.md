# 参考：Android v7.24.28 → iPadOS 模块对齐矩阵

| Android (`native-app/`) | iPadOS (`SampiFolio-ios`) | 当前状态 |
|---|---|---|
| App 图标 (`ic_launcher_*`) | `AppIcon-1024.png`（1024×1024 不透明 PNG） | ✅ 已按 Android 矢量源码高分辨率渲染 |
| 离线 GeoGebra + `excalidraw_libs` | `Bundled/geogebra` (26.27 MB / 122 文件) + `Bundled/excalidraw_libs/math.excalidrawlib` | ✅ 已随包内置，`WKURLSchemeHandler` 100% 离线加载 |
| `rust-core` (`sampifolio_core v3.1.0`) | `rust-core/crates/sf-math` + 5 新 crate | ✅ 已完整移植并扩展（35 项测试全通过） |
| `:core:model` (15 工具 / 11 底纸 / 5 主题 / 全部 Card) | `sf-protocol/src/model.rs` + `SFModel` | ✅ 完整对齐枚举、参数与全部卡片模型 |
| `:core:storage` (`PagedStore v2` / `.mathnote` / WebDAV) | `sf-wal` + `sf-protocol/mathnote_v2.rs` + `SFStorage` (`WALNotebookStore` + `NotebookLibraryStore` + `WebDavSyncClient`) | ✅ WAL 核心 + 多本目录 + `.mathnote` v2 I/O + WebDAV 齐备 |
| `:engine:ink` (Jetpack Ink + `StaticPageCache`) | `sf-ink` (15 工具 / 几何 / 整笔+分割橡皮 / 套索 / 激光 / 零闪烁抬笔) + `sf-scene` + `SFMetalRenderer` (`Compositor.metal` 11 种解析抗锯齿底纸 + 4 瓦片批量 Compute) + `SFInkCanvas` | ✅ 真机卡顿根因已消除，真稀疏瓦片池就绪 |
| `:core:math` (`NativeMathRenderer` KaTeX TTF) | `SFMath` + 20 个 KaTeX TTF + `FormulaPresets` + `FormulaAtlasBridge` | ✅ 字体、预设与异步高分 LRU 纹理齐备 |
| `:core:network` (mDNS + Keychain + Orca) | `SFNetwork` | ✅ Bonjour 发现 + 安全策略 + Keychain 齐备 |
| `:core:ui-kit` (Design Tokens / 窗壳) | `SFUIKitDesign` | ✅ 纯 UIKit Tokens 与浮动窗壳就绪 |
| `:feature:notebook` | `SFNotebookFeature` (书架 / 11 底纸 / 5 主题 / 页面管理 / 题库错题本 / WebDAV) | ✅ 完整纯 UIKit 界面就绪 |
| `:feature:calculator` | `SFCalculatorFeature` (`CalculatorPanelViewController` + `GraphViewportView` + `FormulaEditorViewController`) | ✅ 全 11 项符号运算、绘图、公式编辑与发送 GeoGebra |
| `:feature:collab` | `SFCollabFeature` (`CollabRoomViewController`) + `sf-protocol/collab_bridge.rs` | ✅ mDNS + 手动 URL + 6 位房间码 + Token + 加密 WS（待双端联调） |
| `:feature:ocr` | `SFOCRFeature` (`LocalVisionOCREngine` + `OCRResultViewController`) | ✅ Apple Vision 本地识别 + 插入公式/文本/发 GeoGebra |
| `:feature:ai` | `SFAIFeature` (`AITutorSSEClient` + `AITutorViewController`) | ✅ OpenAI/Gemini/Orca SSE 流式问答 + Keychain + 画布截图上下文 |
| `:feature:media-window` (GeoGebra/PDF/Slidev/Video) | `SFMediaWindowFeature` (`OfflineGeoGebraSchemeHandler` + `FloatingWindowContainerView` + `GeoGebraWindowView` + `ReferencePDFWindowView` + `VideoPlayerWindowView`) | ✅ 100% 离线 GeoGebra + 拖拽缩放浮动窗 + 视频/PDF |
| `:app` (`MainActivity` + 外接屏) | `SampiFolioApp` (`WorkspaceViewController` + `MovableToolDockView` + `ClassroomOverlays` + `PresentationSceneDelegate`) | ✅ 15 工具浮动栏 / 套索操作条 / 遮挡胶带 / 聚光灯 / 草稿纸 / 计时器 |
