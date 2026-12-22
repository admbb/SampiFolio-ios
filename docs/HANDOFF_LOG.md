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

