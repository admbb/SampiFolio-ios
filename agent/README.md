# Agent 文档地图

本目录采用**「薄入口 + 按需查阅」**组织方式，避免每次对话无意义加载数千 token 的背景文档。

## 启动顺序

1. 先读根目录 [AGENTS.md](../AGENTS.md)（严格控制在 25 行内，仅红线与入口）。
2. 查 [任务索引](task-index.md) 命中当前任务对应的行，**只读取该行指定的任务卡和必读规则**。
3. 需要定位文件或确认模块边界时再读 [项目结构](project-map.md)；涉及跨端数据兼容或字节布局时再读 `docs/` 对应规范。

## 子目录职责

| 目录 | 内容 | 何时读取 |
|---|---|---|
| [rules/](rules/uikit-and-zero-swiftui.md) | 架构硬约束与红线细则（共 8 份） | 任务索引命中时必读 |
| [tasks/](tasks/ink-and-metal-pipeline.md) | 各业务域源码入口、变更边界、风险与验证（共 9 份） | 修改对应子系统时读 |
| [testing/](testing/README.md) | 分级验证矩阵（本地 Rust / macOS CI / 真机验收 / 兼容门禁） | 提交前或编写测试时读 |
| [workflows/](workflows/feature-change.md) | 标准作业流程（功能改动 / Shader & FFI / 审查 / 发布 IPA） | 执行对应流程时读 |
| [references/](references/source-of-truth.md) | 事实来源、已知陷阱、Android v7.24.28 对齐矩阵 | 排查疑难或核对跨端对齐时读 |
| [工作区设计档案](references/workspace-ui/README.md) | 会话决策、分模块任务书、交互原型与历版截图 | 核对工作区 UI、浮窗或跨端差异时按模块选读 |
| [templates/](templates/task-card.md) | 任务卡、交接单、验证报告模板 | 编写新文档或阶段交接时读 |

## 维护要求

- 新增/移动文件后，若入口路径变化，同步更新 [项目结构](project-map.md) 与对应任务卡。
- 禁止把临时日志、个人笔记、签名密钥或长篇一次性计划塞进 `AGENTS.md`。
- 任何文档修改后执行 `pwsh -File ./scripts/check-agent-docs.ps1` 或 `bash scripts/check-architecture.sh` 校验本地链接完整性与 `AGENTS.md` 行数预算。
