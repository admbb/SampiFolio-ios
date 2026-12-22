# 工作流：构建与发布 `.ipa`

1. 确认 `main` 上 `ci.yml` 全绿（Rust 测试 + Metal 编译 + iPad 模拟器测试）。
2. 将本地 Gitea/Forgejo `main` 同步推送至 GitHub 镜像仓库：
   ```bash
   git push github main
   ```
3. **手动出未签名包**：在 GitHub Actions 选择 `Build iPadOS IPA` → `Run workflow`（默认 `signing_mode: unsigned`）。
4. **Tag 发布**：推送 `v0.1.0` 等语义化 Tag，自动编译 Release LTO `aarch64-apple-ios` XCFramework、打包 `SampiFolio-iPad-unsigned.ipa` 并挂到 GitHub Release。
5. （未来启用签名包时）在 GitHub Repo Secrets 配置 `IOS_P12_BASE64`、`IOS_P12_PASSWORD`、`IOS_PROVISION_PROFILE_BASE64`，运行 workflow 时选 `signing_mode: signed`。
