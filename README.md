# SampiFolio iPadOS

面向 iPadOS 16.0+（优先 Metal 3 / Apple Silicon M1–M4 及 A14+，向下兼容 A12/A13）的高性能原生数学教学与手写工作台，对标并兼容 Android 端 `sampifolio-andriod`（`v7.24.28` / `.mathnote` v2 / `CollabProtocol` / `WebDAV`）。

## 核心技术栈

- **外壳层**：纯 UIKit + Core Animation（主舞台零 SwiftUI，直接使用 `CAMetalLayer` + `CADisplayLink` 120Hz ProMotion，无 `MTKView` / `UIScrollView` 漂移）。
- **输入层**：64B Cache-Line 对齐无锁 SPSC 环形缓冲区（Lock-Free Ring Buffer），完整适配 Apple Pencil 2（240Hz 合并点、预测尾段、异步压感/倾角回填、双击 `UIPencilInteraction`、悬停 `UIHoverGestureRecognizer`）。
- **核心墨迹与数学引擎**：零外部依赖纯 `std` Rust Workspace（`sf-protocol`、`sf-ink`、`sf-scene`、`sf-wal`、`sf-math`、`sf-ffi`），产出 `SampiFolioCore.xcframework`，热路径无 ARC / 零拷贝直写共享 `MTLBuffer`。
- **GPU 渲染层**：Metal 3 + 统一内存零拷贝 + 双层画布（Layer A 实时一笔三角形条带直绘，抬笔异步烘焙进 Layer B）+ Vello/Lyon 思路 3-Stage GPU Compute 解析抗锯齿矢量管线 + 512×512 多级 LOD 统一稀疏瓦片池（底纸、静态笔迹、`CGPDFPage` 异步瓦片、KaTeX 公式高分矢量/纹理同一 `CameraUniform` 同帧锁死）。
- **存储与同步层**：顺序追加二进制 CRDT-WAL（`.sfwal`：`device_id + lamport_clock + op_id + CRC32C`），支持崩溃自动截断恢复、异步快照压实（`.sfsnap`）、多端无冲突合并，并双向桥接 Android `.mathnote` v2、`PagedStore v2`、`CollabProtocol`（TCP 8787 + `_sampifolio._tcp`）和 WebDAV。

## 目录概览

- `AGENTS.md` / `agent/`：薄入口 + 按需查阅的 Agent 开发规则、任务卡、测试矩阵与交接规范。
- `docs/`：总体架构、`.sfwal` 二进制规范、ADR 决策记录与交接日志。
- `rust-core/`：6 个 Rust Crate 组成的零拷贝核心引擎与 C-ABI 头文件。
- `ios-app/`：纯 UIKit + Metal 3 模块化工程源码、MSL 3.0 着色器、KaTeX 字体资源与单元测试。
- `scripts/`：Rust XCFramework 构建、FFI 校验、架构门禁与文档导航检查脚本。
- `.github/workflows/`：镜像至 GitHub 后自动运行的 CI 与未签名 `.ipa` 发布工作流。

## 本地验证（Windows / Linux / macOS 通用）

```bash
cargo fmt --manifest-path rust-core/Cargo.toml --check
cargo clippy --manifest-path rust-core/Cargo.toml --workspace --all-targets -- -D warnings
cargo test --manifest-path rust-core/Cargo.toml --workspace --locked
bash scripts/check-architecture.sh
```

Windows PowerShell 文档链接检查：

```powershell
pwsh -File ./scripts/check-agent-docs.ps1
```

## GitHub Actions 构建 iPadOS 未签名 `.ipa`

将本仓库镜像/同步至 GitHub 后：

1. 每次 push / PR 到 `main` 自动触发 [ci.yml](.github/workflows/ci.yml)（Rust 测试、架构门禁、iOS 模拟器 XCFramework、Metal 3 Shader 独立编译、iPad 模拟器单元测试）。
2. 在 Actions 手动触发 [build-ipa.yml](.github/workflows/build-ipa.yml) 或推送 `v*` Tag，自动产出 **`SampiFolio-iPad-unsigned.ipa`**（可用于 SideStore / AltStore / TrollStore / Sideloadly 本地自签装机实测）。若后续配置 `IOS_P12_BASE64` 与 `IOS_PROVISION_PROFILE_BASE64` Secrets，可切换为签名包模式。

所有工作流均带 `if: github.server_url == 'https://github.com'` 守卫，在局域网 Gitea/Forgejo 上不会误跑失败。
