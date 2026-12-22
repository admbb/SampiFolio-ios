# 任务卡：Rust 核心引擎与数学库 (`sf-math`)

## 范围
`rust-core` 6 个 crate 的架构演进、`sf-math` 数值/符号计算（移植自 Android `sampifolio_core v3.1.0`）、`sf-ffi` C-ABI 导出接口与头文件同步。

## 源码入口
- `rust-core/Cargo.toml`
- `rust-core/crates/sf-math/src/{lib.rs, calculus.rs}`
- `rust-core/crates/sf-ffi/src/lib.rs`
- `rust-core/crates/sf-ffi/include/sampifolio_core.h`

## 关键约束
- 必读 [Rust FFI 规则](../rules/rust-ffi-and-zero-copy.md)。
- 禁止随意引入需要复杂 C 工具链的外部 crate，保持纯 `std` 零外部依赖优先。
- 修改导出符号或结构体必须同步执行 [Shader/FFI 流程](../workflows/shader-and-ffi-change.md)。

## 验证
- 本地：`cargo fmt --check`、`cargo clippy --workspace --all-targets -- -D warnings`、`cargo test --workspace --locked`。
