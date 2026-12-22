# 规则：GitHub Actions 与发布规范

- 本仓库主远端在局域网 Gitea/Forgejo，CI/CD 在同步镜像到 GitHub 后运行；因此 `.github/workflows/*.yml` 中每个 Job 必须保留守卫：
  ```yaml
  if: github.server_url == 'https://github.com'
  ```
- 最低系统版本固定为 `iPadOS 16.0`，设备族 `TARGETED_DEVICE_FAMILY: "2"`（仅 iPad），Metal 标准 `Metal 3.0`。
- **现阶段默认构建未签名 `.ipa`**：`CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO`，打包 `Payload/SampiFolioApp.app` 为 `SampiFolio-iPad-unsigned.ipa`。
- 签名分支（未来启用）仅通过 GitHub Secrets（`IOS_P12_BASE64`、`IOS_P12_PASSWORD`、`IOS_PROVISION_PROFILE_BASE64`）临时导入 runner Keychain，并在 job 结束清理。
- 所有 workflow 必须验证产物非空且包含 `aarch64` 主二进制、`default.metallib` 与 KaTeX `.ttf` 字体资源。
- `*.xcodeproj` 始终由 `xcodegen generate` 在 CI 现场生成，禁止手改或提交二进制 `.pbxproj`。
