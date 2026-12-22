# 工作流：常规功能改动

1. `git status -sb` 确认工作区干净或明确无关改动。
2. 查 [任务索引](../task-index.md)，只读取命中的任务卡与必读规则。
3. 最小范围修改代码，严格遵守 [模块边界](../rules/architecture-boundaries.md)。
4. 运行 [本地验证](../testing/local-rust-and-docs.md) 中的相关检查。
5. 如涉及跨平台 Swift / Metal 改动，提醒需在 GitHub Actions `macos-15` 跑完整 Xcode 构建与测试。
6. 更新必要索引或 [交接日志](../../docs/HANDOFF_LOG.md)，按实际结果汇报（区分已验证与未验证）。
