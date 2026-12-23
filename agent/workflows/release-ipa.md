# 工作流：构建与发布 `.ipa`

1. 确认 `main` 上 `ci.yml` 全绿（Rust 测试 + Metal 编译 + iPad 模拟器测试）。
2. 将本地 Gitea/Forgejo `main` 同步推送至 GitHub 镜像仓库：
   ```bash
   git push github main
   ```
3. 推送 `main` 或手动触发时，`build-ipa.yml` 先调用 `ci.yml`，通过后构建未签名 IPA 并保存为 Actions Artifact。只有推送 `v*` 标签时才运行拥有 `contents: write` 的发布作业。
4. **正式版本 Tag 发布**：推送 `v0.1.0` 等语义化 Tag，自动创建对应版本的正式 GitHub Release 并附带 `SampiFolio-iPad-unsigned.ipa`。
5. 如需在 Actions 页面手动重打，选择 `Build iPadOS IPA` → `Run workflow`。
