# 测试与验证总览

验证分为四个严格隔离的证据等级，**低等级通过不等价于高等级通过**：

1. **[本地 Rust 与文档门禁](local-rust-and-docs.md)** — Windows/Linux/macOS 均可跑：`cargo fmt`、`clippy`、`test --workspace --locked`、零 SwiftUI 检查、文档链接检查。
2. **[macOS CI 与 Metal 编译](macos-ci-and-metal.md)** — GitHub Actions `macos-15` 跑：`aarch64-apple-ios-sim` XCFramework、`xcodegen`、6 个 `.metal` 独立编译、iPad Simulator 单元测试。
3. **[兼容性门禁](compatibility-gates.md)** — 字节布局断言（Rust ↔ `sampifolio_core.h` ↔ `ShaderTypes.h`）、`.mathnote` v2 往返、`CollabProtocol` 映射、CRDT 合并律验证。
4. **[iPad 真机验收](ipad-device-acceptance.md)** — 未签名 `.ipa` 自签安装到真机 iPad（推荐 M1–M4 ProMotion 120Hz + Apple Pencil 2）后的延迟、帧率、内存与手感验收。
