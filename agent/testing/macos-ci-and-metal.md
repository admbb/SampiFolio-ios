# macOS CI 与 Metal 3 编译验证

由 [ci.yml](../../.github/workflows/ci.yml) 在 GitHub Actions `macos-15` runner 上执行：

1. 安装 Rust target `aarch64-apple-ios-sim` 并执行 `bash scripts/build-rust-ios.sh --sim-only`。
2. 执行 `xcodegen generate` 生成临时 `SampiFolio.xcodeproj`。
3. 独立用 `xcrun -sdk iphoneos metal -std=metal3.0 -mios-version-min=16.0 -I ios-app/Modules/CSampiFolioCore/include` 编译全部 6 个 `.metal` 文件并链接为 `test.metallib`。
4. 执行 `xcodebuild test` 在 iPad Simulator 上运行 `SampiFolioTests`（含 `SFInkEngineTests`、`SFMetalPipelineTests`、`SFCompatibilityTests`）。

注意：iOS Simulator 的 Metal 软件驱动能力有限；硬件性能、真实 `MTLHeap` 峰值与 120Hz ProMotion 必须在 [真机验收](ipad-device-acceptance.md) 中验证。
