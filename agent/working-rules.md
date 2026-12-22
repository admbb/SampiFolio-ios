# 工作规则

1. **先查现场**：动手前执行 `git status -sb` 与 `git log -3 --oneline`，保留无关本地修改。
2. **窄范围搜索**：不要无目标全库扫描 `Bundled/Fonts`、`target/` 或 `.xcodeproj`；先从 [任务索引](task-index.md) 和 [项目结构](project-map.md) 定位目标 crate 或模块。
3. **跨层字节对齐纪律**：只要改动了 `sf-scene/src/gpu_types.rs`、`sf-ink/src/ring_buffer.rs`、`sf-ffi/src/lib.rs` 中任一 `#[repr(C)]` 结构或函数签名，必须在同一次改动内同步更新：
   - `rust-core/crates/sf-ffi/include/sampifolio_core.h`
   - `ios-app/Modules/CSampiFolioCore/include/ShaderTypes.h`
   - 对应的 Swift 调用方与 `SFCompatibilityTests.swift` 尺寸断言。
4. **验证陈述诚实**：
   - 在 Windows / Linux 环境下，明确标注已通过的 `cargo fmt`/`clippy`/`test` 与文档/架构门禁命令及退出码；
   - **不得**声称已经通过 macOS Xcode 编译、Metal 硬件渲染或 iPad 120Hz 真机延迟测试，除非确实在对应环境运行并给出输出。
5. **最小提交面**：不提交 `target/`、`SampiFolioCore.xcframework/`、`*.xcodeproj/`、`*.ipa`、证书、真实笔记数据或临时调试文件。
6. **文档同步**：修复架构级陷阱后沉淀到 [已知陷阱](references/known-pitfalls.md)；阶段性大改动追加到 [交接日志](../docs/HANDOFF_LOG.md)。
