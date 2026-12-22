# 参考：事实来源

当文档与代码冲突时，以以下优先级为准：

1. **当前代码与构建配置**：`rust-core/`、`ios-app/`、`project.yml`、`.github/workflows/`
2. **字节与架构规范**：[ARCHITECTURE.md](../../docs/ARCHITECTURE.md)、[WAL_SPEC.md](../../docs/WAL_SPEC.md) 与 `docs/ADR/`
3. **跨端兼容基线**：Android 仓库 `http://192.168.100.159:3000/csn/sampifolio-andriod.git`（基线 `v7.24.28` / `sampifolio_core v3.1.0`）
4. **`agent/` 索引与任务卡**：提供定位入口与约束，若发现路径漂移请随手修正。
