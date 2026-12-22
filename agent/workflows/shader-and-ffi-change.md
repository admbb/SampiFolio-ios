# 工作流：Shader 与 FFI 结构体变更

只要修改 `gpu_types.rs`、`ring_buffer.rs`、`sf-ffi/src/lib.rs`、`ShaderTypes.h` 或 `sampifolio_core.h` 任一处，按此顺序执行：

1. 先修改 Rust 端 `#[repr(C)]` 结构体并更新 `const _: () = assert!(size_of::<...>() == ...)` 编译期断言。
2. 同步修改 `rust-core/crates/sf-ffi/include/sampifolio_core.h` 与 `ios-app/Modules/CSampiFolioCore/include/ShaderTypes.h`。
3. 同步修改所有读取该结构的 `.metal` 着色器（注意 MSL 3.0 禁止 `double`，16B 对齐使用 `simd_float4` / `float4`）与 Swift 调用代码。
4. 更新 `ios-app/App/Tests/SFCompatibilityTests.swift` 的尺寸与字段偏移断言。
5. 执行 `cargo test --workspace --locked` 并检查 `bash scripts/gen-ffi-headers.sh --check`（若本机已安装 `cbindgen`）。
6. 推送到 GitHub 后确认 `ios-sim-and-metal` job 中 6 个 `.metal` 独立编译通过。
