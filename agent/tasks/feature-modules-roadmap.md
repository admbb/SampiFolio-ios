# 任务卡：扩展功能模块路线图

## 当前状态与对齐策略
首期已完成 6 大核心模块与 6 个 Feature 模块的纯 UIKit 可编译骨架与核心链路：
- `SFNotebookFeature`（书架 / 新建 / 分屏对照 / 题库标签 / 版本历史入口）
- `SFCalculatorFeature`（科学计算 / 符号求导 / 积分 / 求根，直连 `sf-math`）
- `SFCollabFeature`（mDNS 发现 / 房间码加入 / 协作控制器）
- `SFOCRFeature`（Apple `Vision` `VNRecognizeTextRequest` 本地识别 + 在线 OCR 接口）
- `SFAIFeature`（SSE 流式数学助教客户端，支持 OpenAI/Gemini/Orca LAN）
- `SFMediaWindowFeature`（`WKWebView` 浮动窗口壳，预留离线 GeoGebra 与 Slidev 课件批注层）

## 后续补齐优先级
1. **Phase 2**：套索自由手柄与 SmartShape 交互微调、像素局部拆分擦除 UI、完整 `.mathnote` v2 媒体导入导出、`CGPDFPage` 缩略图目录栏。
2. **Phase 3**：从 Android 仓 `sync-shared-assets.sh` 同步 GeoGebra 离线包与 Excalidraw 预设库，接通 `WKURLSchemeHandler` 离线加载；完善方程/矩阵/微积分交互面板与题库过滤。
3. **Phase 4**：PaddleOCR-VL / CoreML 离线公式识别、Slidev 课件逐页批注层、10 万笔与大 PDF 真机 Instruments 压测调优。

功能对齐清单见 [Android 对齐矩阵](../references/android-parity-matrix.md)。
