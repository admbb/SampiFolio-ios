# 规则：Rust FFI 与统一内存零拷贝

- `rust-core` 保持纯 `std` 零外部依赖，确保离线构建、`cargo test --workspace --locked` 以及 iOS 真机/模拟器静态库交叉编译快速且确定。
- 热路径禁止跨越 FFI 边界传递 Swift String、JSON 或复制顶点数组。统一流程：
  1. Swift 用 `device.makeBuffer(length:options:[.storageModeShared])` 分配 16KB 页对齐共享 `MTLBuffer`（三缓冲）。
  2. 调用 `sf_engine_bind_shared_buffers` 将 `buffer.contents()` 裸指针与容量注册给 Rust。
  3. Rust 直接原地写入 `LiveStrokeVertex`、`GpuCubicSegment`、`GpuStyleRecord`、`GpuTileDescriptor`。
  4. Swift 仅凭 Rust 返回的计数与偏移提交 Metal Render/Compute Pass。
- 共享缓冲区容量不足时由 Swift 在安全帧同步点（非编码中）扩容并重新绑定，严禁越界写或悬空指针。
- 所有 `#[repr(C)]` 结构体必须具备 `const _: () = assert!(core::mem::size_of::<T>() == N);` 编译期断言，并与 `sampifolio_core.h` 和 `ShaderTypes.h` 逐字段对齐。
- Rust 返回的堆分配字节/字符串必须由对应的 `sf_bytes_free` / `sf_string_free` 释放，禁止在 Swift 侧调用 `free()`。
