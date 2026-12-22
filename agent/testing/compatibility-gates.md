# 兼容性门禁

每次改动跨端协议、WAL 或 GPU/FFI 结构体时必查：

1. **内存布局一致性**：
   - Rust 编译期 `const _: () = assert!(size_of::<T>() == ...)` 全部通过。
   - `ios-app/App/Tests/SFCompatibilityTests.swift` 中 `MemoryLayout<T>.size` 与 Rust 断言一致。
2. **`.sfwal` 可靠性**：
   - CRC32C 校验向量 `"123456789"` == `0xE3069283`。
   - 尾部截断 / 单比特翻转均能无损恢复之前的全部合法帧。
   - 两设备离线并发写 + 乱序/重复合并，最终状态完全一致（幂等/交换/结合）。
3. **Android 端互通**：
   - `.mathnote` v2 包含 `sampifolioVersion: 2`、`media_blobs`、全部 15 种工具 / 11 种底纸 / 5 种主题枚举名严格匹配 Android Kotlin enum 序列化名称。
   - `CollabProtocol` 的 `Stamp` 满足 `0 <= version <= 9007199254740990` 且 `versionNonce >= 0`。
