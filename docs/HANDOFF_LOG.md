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
