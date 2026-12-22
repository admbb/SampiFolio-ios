# 参考：Android v7.24.28 → iPadOS 模块对齐矩阵

| Android (`native-app/`) | iPadOS (`SampiFolio-ios`) | 当前状态 |
|---|---|---|
| `rust-core` (`sampifolio_core v3.1.0`) | `rust-core/crates/sf-math` + 5 新 crate | ✅ 已完整移植并扩展 |
| `:core:model` (15 工具 / 11 底纸 / 5 主题 / 全部 Card) | `sf-protocol/src/model.rs` + `SFModel` | ✅ 完整对齐枚举与字段 |
| `:core:storage` (`PagedStore v2` / `.mathnote` / WebDAV) | `sf-wal` + `sf-protocol/mathnote_v2.rs` + `SFStorage` | ✅ WAL 核心 + `.mathnote` v2 互通就绪 |
| `:engine:ink` (Jetpack Ink + `StaticPageCache`) | `sf-ink` + `sf-scene` + `SFMetalRenderer` + `SFInkCanvas` | ✅ 双层画布 + Vello 3-Stage Compute + 512×512 瓦片池 |
| `:core:math` (`NativeMathRenderer` KaTeX TTF) | `SFMath` + 20 个 KaTeX TTF + `FormulaAtlasBridge` | ✅ 字体与排版桥接就绪 |
| `:core:network` (mDNS + Keychain + Orca) | `SFNetwork` | 🟡 基础客户端与 Bonjour 发现骨架就绪 |
| `:core:ui-kit` (Design Tokens / 窗壳) | `SFUIKitDesign` | ✅ 纯 UIKit Tokens 与浮动窗壳就绪 |
| `:feature:notebook` | `SFNotebookFeature` | 🟡 基础控制器骨架就绪 |
| `:feature:calculator` | `SFCalculatorFeature` | 🟡 接入 `sf-math` 求值/求导/积分骨架就绪 |
| `:feature:collab` | `SFCollabFeature` + `sf-protocol/collab_bridge.rs` | 🟡 协议桥接完成，待双端实机联调 |
| `:feature:ocr` | `SFOCRFeature` (Apple Vision) | 🟡 系统 Vision 本地 OCR 接口就绪 |
| `:feature:ai` | `SFAIFeature` (SSE 流式) | 🟡 SSE 客户端骨架就绪 |
| `:feature:media-window` (GeoGebra/Slidev/Video) | `SFMediaWindowFeature` (`WKWebView`) | 🟡 浮动窗壳就绪，离线包待按需同步 |
| `:app` (`MainActivity` + 外接屏) | `SampiFolioApp` (`WorkspaceViewController` + `PresentationSceneDelegate`) | ✅ 纯 UIKit 主舞台与多屏 Scene 就绪 |
