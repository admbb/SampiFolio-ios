# SampiFolio iPadOS Agent 入口

iPadOS 16.0+ 原生数学教学与手写白板；Rust 无 ARC 零拷贝内核位于 `rust-core/`，纯 UIKit + Metal 3 客户端位于 `ios-app/`，工程由 `project.yml`（XcodeGen）生成，GitHub Actions 构建未签名 `.ipa`。

## 红线

- **主舞台零 SwiftUI**：`SFInkCanvas`、`SFMetalRenderer`、`SFUIKitDesign`、`SampiFolioApp` 禁止 `import SwiftUI`；统一用 UIKit + Core Animation + `CAMetalLayer`。
- **热路径零 ARC / 零分配 / 零锁**：`touches*` → Lock-Free SPSC Ring Buffer → `CADisplayLink` → 共享 `MTLBuffer` 严禁堆分配、锁、磁盘 IO 或 JSON 编解码。
- **单一相机锁帧**：底纸、PDF 瓦片、静态笔迹瓦片、公式高分纹理/矢量、实时一笔必须共享同一帧 `GpuCameraUniform` 在单一 Render Pass 合成。
- **CRDT-WAL 与跨端兼容**：`.sfwal` 严格顺序追加（`device_id + lamport_clock + op_id` + CRC32C），保持与 Android `.mathnote` v2、`PagedStore v2`、`CollabProtocol`、`WebDAV` 互通。
- **安全边界**：禁止提交签名证书、`.mobileprovision`、密钥、真实用户笔记；构建成功不等于 iPad 真机验收通过。

## 按需查阅

- 先查 [任务索引](agent/task-index.md) 命中行，只读对应的任务卡与必读规则；全貌见 [文档地图](agent/README.md) 与 [项目结构](agent/project-map.md)。
- 详细设计与字节规范：[总体架构](docs/ARCHITECTURE.md)、[WAL 规范](docs/WAL_SPEC.md)、[交接日志](docs/HANDOFF_LOG.md)。
- 改完文档或结构运行 `scripts/check-agent-docs.ps1` 或 `bash scripts/check-architecture.sh`；验证结果必须区分本地实测与待 macOS/真机验证项。
