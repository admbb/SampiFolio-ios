# ADR-002：双层画布分离与 3-Stage Metal 3 GPU Compute 矢量管线

## 状态
已采纳（2026-12-23）

## 背景
历史页面达到数万乃至十万笔时，每帧重绘全部矢量路径会导致 GPU 过载；而传统 CPU 栅格化瓦片在高倍率缩放（400%–800%）时会产生模糊和 CPU 发热，且难以满足 Apple Pencil 2 的极致跟手延迟。

## 决策
1. **双层画布**：正在书写的那一笔（真实段 + 预测尾段）走 Layer A，Rust 零拷贝直写三角条带进共享 `MTLBuffer` 并直绘屏幕；抬笔瞬间入队 Layer B 异步烘焙，烘焙完成当帧才原子切换隐藏 Layer A。
2. **GPU Compute 矢量管线（Vello / Lyon 思路）**：所有 Bézier 笔迹、几何辅助线与 11 种数学底纸统一进入 `PathFlatten` → `TileBinning` → `FineRasterAA` 三个 Metal 3 Compute Stage，按当前 LOD 缩放倍率计算解析有向面积覆盖率抗锯齿。
3. **512×512 统一稀疏瓦片池**：`STATIC_INK` 与 `PDF_BG`（`CGPDFPage` 异步光栅化）共享同一坐标空间与多级 LOD 回退策略，避免白块闪烁和巨型位图 OOM。

## 后果
- 写字延迟与页面历史笔迹数量解耦。
- 任意倍率缩放矢量笔迹与底纸保持锐利。
- Metal 3 着色器必须严禁 FP64 (`double`) 并通过 CI 独立编译门禁。
