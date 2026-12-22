# 工作流：构建与发布 `.ipa`

1. 确认 `main` 上 `ci.yml` 全绿（Rust 测试 + Metal 编译 + iPad 模拟器测试）。
2. 将本地 Gitea/Forgejo `main` 同步推送至 GitHub 镜像仓库：
   ```bash
   git push github main
   ```
3. **自动滚动 Release（`main` push / 手动触发）**：`build-ipa.yml` 会自动编译 Release LTO `aarch64-apple-ios` XCFramework，产出 `SampiFolio-iPad-unsigned.ipa`，并更新 GitHub 预发布 Release **`ipad-latest`**。
4. **正式版本 Tag 发布**：推送 `v0.1.0` 等语义化 Tag，自动创建对应版本的正式 GitHub Release 并附带 `SampiFolio-iPad-unsigned.ipa`。
5. 如需在 Actions 页面手动重打，选择 `Build iPadOS IPA` → `Run workflow`。
