# 任务索引

按任务类型读取对应行；跨模块任务合并命中项，不要通读整个 `agent/` 目录。

| 任务类型 | 任务卡 | 必读规则 | 验证与参考 |
|---|---|---|---|
| 双层画布、Metal 3 Compute、512×512 瓦片、底纸 | [墨迹与 Metal 管线](tasks/ink-and-metal-pipeline.md) | [Metal 管线](rules/metal-compute-and-tiles.md)、[Rust FFI](rules/rust-ffi-and-zero-copy.md) | [macOS CI 与 Metal](testing/macos-ci-and-metal.md)、[真机验收](testing/ipad-device-acceptance.md) |
| Ring Buffer、触摸事件、Apple Pencil 2、悬停 | [输入与 Pencil](tasks/input-and-apple-pencil.md) | [输入与 Pencil](rules/input-and-pencil.md)、[Rust FFI](rules/rust-ffi-and-zero-copy.md) | [本地 Rust](testing/local-rust-and-docs.md)、[真机验收](testing/ipad-device-acceptance.md) |
| CGPDFPage 异步瓦片、KaTeX 公式、同帧合成 | [PDF 与公式合成](tasks/pdf-and-formula-compositing.md) | [Metal 管线](rules/metal-compute-and-tiles.md)、[零 SwiftUI](rules/uikit-and-zero-swiftui.md) | [macOS CI 与 Metal](testing/macos-ci-and-metal.md) |
| `.sfwal` 日志、崩溃恢复、快照压实、CRDT 合并 | [WAL 存储与同步](tasks/wal-storage-and-sync.md) | [WAL 与兼容](rules/wal-crdt-and-compatibility.md) | [兼容性门禁](testing/compatibility-gates.md)、[WAL 规范](../docs/WAL_SPEC.md) |
| UIKit 主舞台、工具坞、笔刷轮盘、多窗/投影屏 | [UIKit 工作区外壳](tasks/uikit-workspace-chrome.md) | [零 SwiftUI](rules/uikit-and-zero-swiftui.md)、[模块边界](rules/architecture-boundaries.md) | [macOS CI 与 Metal](testing/macos-ci-and-metal.md) |
| Liquid Glass 设计交接、工作区交互与历史版本 | [会话与任务导航](references/workspace-ui/README.md) | [UIKit 外壳](tasks/uikit-workspace-chrome.md)、[输入](rules/input-and-pencil.md) | [离线原型](references/workspace-ui/index.html)、[验收清单](references/workspace-ui/foundation/acceptance.csv) |
| Rust 内核、`sf-math`、C-ABI 头文件 | [Rust 内核与数学](tasks/rust-core-and-math.md) | [Rust FFI](rules/rust-ffi-and-zero-copy.md)、[模块边界](rules/architecture-boundaries.md) | [本地 Rust](testing/local-rust-and-docs.md)、[FFI/Shader 流程](workflows/shader-and-ffi-change.md) |
| 局域网协作、mDNS、WebDAV、Android 互通 | [协作与 WebDAV](tasks/collab-and-webdav.md) | [安全与网络](rules/security-and-network.md)、[WAL 与兼容](rules/wal-crdt-and-compatibility.md) | [兼容性门禁](testing/compatibility-gates.md)、[对齐矩阵](references/android-parity-matrix.md) |
| 计算器、GeoGebra、OCR、AI 助教、题库、课件 | [功能模块路线图](tasks/feature-modules-roadmap.md) | [模块边界](rules/architecture-boundaries.md)、[安全与网络](rules/security-and-network.md) | [对齐矩阵](references/android-parity-matrix.md) |
| XcodeGen、GitHub Actions、未签名/签名 `.ipa` | [CI 与 IPA 构建](tasks/github-actions-and-ipa.md) | [CI 与发布](rules/ci-and-release.md) | [发布流程](workflows/release-ipa.md) |
| 常规功能开发 / 代码审查 / 接手交接 | [功能流程](workflows/feature-change.md)、[代码审查](workflows/code-review.md) | 命中的专项规则 | [交接模板](templates/handoff.md)、[已知陷阱](references/known-pitfalls.md) |
