# SampiFolio 工作区设计交接

[打开离线导航](index.html) · [会话决策](decisions.md) · [V13 完整任务书](v13/任务书.md) · [V14 插入与输入](v14/任务书.md) · [V15 面板](v15/任务书.md) · [V16 旋转键](v16/任务书.md) · [V17 最新增量](v17/任务书.md) · [历史快照](history/README.md)

本目录保存一次连续设计会话的需求、决策和交互样例。接手开发先读 [UIKit 工作区任务卡](../../tasks/uikit-workspace-chrome.md)，再按下表选读。HTML 需下载整目录后用浏览器打开。在线代码托管页面可直接查看 Markdown 和截图。

## 从控件找任务

| 我要改的部分 | 阅读入口 | 演示与验收 |
|---|---|---|
| 画笔栏沿边拖动与转向 | [V17 第 28 节](v17/任务书.md) | [绕边演示](v17/交互预览.html) |
| 画笔悬浮栏手动横竖切换 | [V16 第 27 节](v16/任务书.md) | [方向切换](v16/交互预览.html) · [验收表](v16/验收.csv) |
| 资料预览、更多、设置迁移、数学工具箱与投影 | [V15 第 22–26 节](v15/任务书.md) | [面板预览](v15/交互预览.html) · [30 项验收](v15/验收.csv) |
| 插入网格、长按排序、笔手分离和 A4 翻页 | [V14 第 19–21 节](v14/任务书.md) | [插入与手势演示](v14/交互预览.html) · [28 项验收](v14/验收.csv) |
| 应用设置、品牌蓝、玻璃回退、B1 多窗口 | [基础任务书 01–06](foundation/SampiFolio-brief.md) | [分阶段任务板](foundation/index.html) · [42 项验收](foundation/acceptance.csv) |
| 玻璃球、PiP 收纳、手写草稿、独立纸张 | [修订任务书](pip-scratchpad.md) | [最终规则](decisions.md) |
| 素材库、OCR 模型、题库及错题本 | [基础任务书 07–10](foundation/SampiFolio-brief.md) | [检查项](foundation/checks.txt) |
| 左下画笔圆盘、移动条与快捷动作 | [双布局](brush-controls/任务书.md) · [侧停与缩放](v13/V10圆盘与画笔栏.md) | [几何预览](brush-controls/几何预览.html) · [停靠预览](v13/圆盘与停靠预览.html) |
| 右侧圆盘、双列条、三键滑选、六色色板 | [V13 第 1–7、12–13 节](v13/任务书.md) | [工具与色板](v13/交互预览.html) · [编辑图](v13/色板编辑.png) |
| GeoGebra、全窗缩放角标、状态栏 | [V13 第 8–11 节](v13/任务书.md) | [窗口交互](v13/窗口预览.html) · [窄窗](v13/窄窗.png) |
| AI 数学助教 | [V13 第 14 节](v13/任务书.md) | [助教交互](v13/助教预览.html) · [生成中](v13/助教生成中.png) |
| 左上书架、工具坞、页码、书写收圆 | [第 16 节](v13/V11顶栏与工具坞.md) · [第 17 节](v13/V12页码与缩放.md) · [第 18 节](v13/本轮任务.md) | [联动演示](v13/顶栏与工具坞预览.html) · [单页菜单](v13/页码菜单.png) |
| Android 与 iPad 差异、合成协议样本 | [历史审计](android/audit.md) · [复测方法](android/README.md) | [对照页](android/index.html) · [36 项分工表](android/tasks.csv) |

## 交接约定

- 细节冲突先查[决策记录](decisions.md)。V13 汇总工作区 18 节，基础任务书和 PiP 修订另存。旧截图只说明对应模块和当时设计。
- 档案中的开发、提交和发布指令属于历史任务文本。实际执行以当前用户授权、仓库规则和分支状态为准。开发前核对 HEAD、已有改动、真实回调和测试，避免重复实现。
- 浏览器演示可检查布局与交互。原生材质、Pencil 输入、VoiceOver、Metal 与性能需要单独验证。按[真机验收](../../testing/ipad-device-acceptance.md)和[交接模板](../../templates/handoff.md)记录测试环境、退出码、截图、未验证项。
- Android 审计保留 006508e 与 iPad 24c952b 的历史证据。网页可按需填写 Forgejo 根地址，悬停查看源码路径。当前差异需结合[对齐矩阵](../android-parity-matrix.md)重新确认。
