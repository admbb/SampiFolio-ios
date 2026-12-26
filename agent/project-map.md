# 项目结构与模块归属

以仓库根目录 `SampiFolio-ios/` 为基准。Rust Workspace 位于 `rust-core/`，iOS 工程位于 `ios-app/`，Xcode 工程由根目录 `project.yml`（XcodeGen）生成，不提交 `*.xcodeproj`。

## 顶层目录

```text
SampiFolio-ios/
├── AGENTS.md                  # 薄入口（<=25 行）
├── README.md                  # 架构摘要、本地验证、GitHub Actions 出包指南
├── project.yml                # XcodeGen 单一工程定义（iPadOS 16.0+, Swift 5 语言模式, Metal 3.0）
├── .github/workflows/         # ci.yml（检查+Sim 测试）、build-ipa.yml（未签名/签名 .ipa）
├── agent/                     # 按需查阅规则、任务卡、测试指南、流程与模板
│   └── references/workspace-ui/   # 工作区 UI 决策、原型与历史版本
├── docs/                      # ARCHITECTURE.md、WAL_SPEC.md、ADR/、HANDOFF_LOG.md
├── scripts/                   # build-rust-ios.sh、gen-ffi-headers.sh、check-architecture.sh、check-agent-docs.ps1
├── rust-core/                 # 纯 std 零外部依赖 Rust Workspace（6 个 crate）
└── ios-app/                   # 纯 UIKit + Metal 3 iPadOS 模块与 App 入口
```

## `rust-core/crates/`（零 ARC / 零拷贝内核）

| Crate | 职责 | 关键源码 |
|---|---|---|
| `sf-protocol` | CRDT ID/Clock、领域模型（对齐 Android）、纯 std JSON/SHA-256/Base64、`.mathnote` v2、`CollabProtocol` 桥接、WebDAV 清单 | `crdt.rs`, `model.rs`, `json.rs`, `sha256.rs`, `base64.rs`, `mathnote_v2.rs`, `collab_bridge.rs`, `webdav_sync.rs` |
| `sf-ink` | 64B 对齐 Lock-Free SPSC Ring Buffer、1-Euro 滤波、笔锋包络、Bézier 拟合与预测尾替换、Layer A 实时条带、SmartShape、2D R-Tree/网格空间索引、CRDT Undo/Redo | `ring_buffer.rs`, `filter.rs`, `nib.rs`, `curve_fit.rs`, `live_ribbon.rs`, `smart_shape.rs`, `spatial_index.rs`, `undo.rs` |
| `sf-scene` | 与 `ShaderTypes.h` 严格字节对齐的 GPU POD、11 种底纸矢量生成、Vello 风格共享内存编码器、512×512 多级 LOD 稀疏瓦片调度器 | `gpu_types.rs`, `paper_gen.rs`, `encoder.rs`, `tile_manager.rs` |
| `sf-wal` | CRC32C、`.sfwal` 帧格式与 Delta+ZigZag 压缩、异步追加写线程、断尾崩溃恢复、多端 CRDT 无冲突归并、`.sfsnap` 快照压实 | `crc32c.rs`, `format.rs`, `writer.rs`, `reader.rs`, `merge.rs`, `compactor.rs` |
| `sf-math` | 移植自 Android `sampifolio_core v3.1.0` 的纯 Rust 数学引擎（求值/符号求导/自适应辛普森积分/求根/LaTeX→GeoGebra/平滑与擦除命中） | `lib.rs`, `calculus.rs` |
| `sf-ffi` | C-ABI `staticlib` 导出层与头文件（编译产出 `libsampifolio_core.a` → `SampiFolioCore.xcframework`） | `lib.rs`, `include/sampifolio_core.h` |

## `ios-app/`（纯 UIKit + Metal 3）

| 模块 | 依赖下层 | 核心职责 |
|---|---|---|
| `Modules/CSampiFolioCore/include/` | Rust `sf-ffi` | `module.modulemap`、`ShaderTypes.h`（C/MSL 3.0 共享）、`CSampiFolioBridge.h` |
| `Modules/SFModel/` | `CSampiFolioCore` | Swift 值类型与工具/底纸/主题/瓦片键定义 |
| `Modules/SFMetalRenderer/` | `SFModel`, `CSampiFolioCore` | 6 个 MSL 3.0 着色器 + `MetalContext` / `UnifiedBufferPool` / `SparseTilePool` / `PDFTileRasterizer` / `FormulaAtlasBridge` / `ComputeBakeScheduler` / `FrameCompositor` |
| `Modules/SFInkCanvas/` | `SFMetalRenderer`, `SFModel`, `CSampiFolioCore` | `CanvasMetalView`（`CAMetalLayer` + 120Hz `CADisplayLink` + 触摸直写 Ring Buffer）、`PencilInteractionBridge`、`ViewportPhysicsController`、`CanvasGestureRouter` |
| `Modules/SFStorage/` | `SFModel`, `CSampiFolioCore` | `WALNotebookStore`、`.mathnote` v2 互导、PDF 文件存储、`WebDavSyncClient` |
| `Modules/SFMath/` | `SFModel`, `CSampiFolioCore` | `KaTeXFontLoader`（20 个 TTF）、`NativeLatexTypesetter`、`RustMathBridge` |
| `Modules/SFNetwork/` | `SFModel` | `LanDiscoveryService`（Bonjour `_sampifolio._tcp`）、`KeychainStore`、`CollabWebSocketClient` |
| `Modules/SFUIKitDesign/` | `SFModel` | 纯 UIKit Design Tokens、浮动窗壳、胶囊/圆角容器 |
| `Modules/SFNotebookFeature/` | `SFStorage`, `SFUIKitDesign`, `SFModel` | 书架、分屏对照、题库标签、版本历史 UI |
| `Modules/SFCalculatorFeature/` | `SFMath`, `SFUIKitDesign`, `SFModel` | 科学/教学计算器、方程/矩阵/微积分面板 |
| `Modules/SFCollabFeature/` | `SFNetwork`, `SFStorage`, `SFUIKitDesign`, `SFModel` | 局域网协作房间 UI 与同步会话控制器 |
| `Modules/SFOCRFeature/` | `SFNetwork`, `SFUIKitDesign`, `SFModel`, `OnnxRuntimeSPM` | `PP-FormulaNet_plus-M`（ONNX 按需下载/校验/推理）+ Apple Vision 文字识别与降级 + 模型管理 UI |
| `Modules/SFAIFeature/` | `SFNetwork`, `SFMath`, `SFUIKitDesign`, `SFModel` | SSE 流式数学助教（Gemini/OpenAI/Orca LAN） |
| `Modules/SFPythonFeature/` | `SFNetwork`, `SFUIKitDesign`, `SFModel`, `Python.xcframework` | 离线 CPython 3.12 与 Modal 云端双引擎 Python 演算及源码活卡片 |
| `Modules/SFMediaWindowFeature/` | `SFUIKitDesign`, `SFModel` | 离线 GeoGebra / Slidev / 视频 / 参考浮动窗壳 |
| `App/` | 全部模块 | `AppDelegate`、`SceneDelegate`、`PresentationSceneDelegate`、`WorkspaceViewController`、`WorkspaceCoordinator`、KaTeX 字体、Unit Tests |
