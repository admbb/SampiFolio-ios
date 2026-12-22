# 任务卡：GitHub Actions 构建与未签名 `.ipa`

## 范围
维护 `project.yml`（XcodeGen）、`scripts/build-rust-ios.sh`、`.github/workflows/ci.yml` 与 `.github/workflows/build-ipa.yml`。

## 源码入口
- `project.yml`
- `scripts/build-rust-ios.sh`
- `scripts/gen-ffi-headers.sh`
- `.github/workflows/ci.yml`
- `.github/workflows/build-ipa.yml`

## 关键约束
- 必读 [CI 与发布规则](../rules/ci-and-release.md)。
- 所有 GitHub Actions job 必须保留 `if: github.server_url == 'https://github.com'`。
- 默认出未签名 `.ipa`（`CODE_SIGNING_ALLOWED=NO`），产物路径 `dist/SampiFolio-iPad-unsigned.ipa`。
- 新增 Swift 源文件目录时检查 `project.yml` 的 `sources` 是否自动包含；新增 Metal 文件确认被 `SampiFolioApp` target 收录进 `default.metallib`。

## 排错检查表
1. `xcframework` 缺失头文件 → 核对 `scripts/build-rust-ios.sh` `-headers` 参数与 `module.modulemap`。
2. Metal 编译失败 → 检查是否误用 `double`、`#include "ShaderTypes.h"` 路径以及 `MTL_HEADER_SEARCH_PATHS`。
3. 模拟器 `xcodebuild test` 找不到机型 → 在 `ci.yml` 中动态探测已安装的 iPad Simulator UDID/名称。
