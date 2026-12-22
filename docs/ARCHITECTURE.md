# SampiFolio iPadOS 总体架构

目标平台：**iPadOS 16.0+**（优先 Metal 3 / M1–M4 及 A14+，向下兼容 A12/A13），对标并互通 Android `sampifolio-andriod v7.24.28`。

## 五层架构

1. **外壳层（纯 UIKit + Core Animation）**：主舞台零 SwiftUI；`CanvasMetalView`（`CAMetalLayer` + `CADisplayLink` 120Hz ProMotion）直接接收触摸并由 `ViewportPhysicsController` 在每帧头部锁死相机矩阵，避免 `UIScrollView` CA 事务漂移。
2. **输入层（Lock-Free SPSC Ring Buffer + Apple Pencil 2）**：64B Cache-Line 对齐无锁环形缓冲区（4096 槽位 × 48B = 192KB），承载 240Hz `coalescedTouches`、预测尾段 `predictedTouches`、异步精度回填 `touchesEstimatedPropertiesUpdated`、Pencil 2 双击及 Hover 悬停。
3. **核心墨迹与数学引擎（纯 `std` Rust Workspace，零 ARC / 零拷贝）**：
   - `sf-protocol`：CRDT ID/Clock、领域模型、JSON/SHA-256/Base64、`.mathnote` v2、`CollabProtocol`、`WebDAV`。
   - `sf-ink`：无锁 Ring Buffer、1-Euro 滤波、笔锋包络、Bézier 拟合、预测点截断、Layer A 实时三角形条带直写、SmartShape、2D R-Tree/网格空间索引、CRDT Undo/Redo。
   - `sf-scene`：Vello 风格 GPU Compute 场景编码器、11 种数学底纸矢量生成、512×512 多级 LOD 稀疏瓦片调度器。
   - `sf-wal`：CRC32C、二进制顺序追加 `.sfwal`、断尾恢复、`.sfsnap` 快照压实、多端无冲突归并。
   - `sf-math`：移植自 Android `sampifolio_core v3.1.0`（符号求导、自适应辛普森积分、求根、LaTeX→GeoGebra）。
   - `sf-ffi`：C-ABI 导出层与 `sampifolio_core.h`。
4. **GPU 渲染层（Metal 3 统一内存 + 双层画布 + 512×512 稀疏瓦片池）**：
   - **Layer A（Live Stroke）**：正在写的一笔（含预测点）不进瓦片池，Rust 零拷贝写入共享 `MTLBuffer` 顶点，由 `LiveStroke.metal` 三角形条带解析 AA 直绘屏幕。
   - **Layer B（3-Stage GPU Compute 矢量管线）**：`PathFlatten.metal` → `TileBinning.metal` → `FineRasterAA.metal`（`threadgroup(16,16)` 解析面积覆盖率抗锯齿），把 Bézier 笔迹、几何辅助线、11 种底纸全部按目标 LOD 直接光栅化至 512×512 瓦片池。
   - **统一同帧合成（`Compositor.metal`）**：`CGPDFPage` 异步瓦片（`PDF_BG` 层）、静态笔迹与底纸瓦片（`STATIC_INK` 层）、KaTeX 公式高分纹理/矢量、Layer A 实时一笔、叠层特效在单一 `MTLRenderCommandEncoder` 内共享同一份 `GpuCameraUniform` 绘制。
5. **存储与同步层（二进制 CRDT-WAL）**：每条笔划与删改事件带 `device_id + lamport_clock + op_id + CRC32C` 顺序追加至 `.sfwal`，兼顾防丢本地 WAL 与未来 Android/LAN/WebDAV 多端无冲突合并。

## 四线程模型（120Hz = 8.33ms 预算）

| 线程 / 队列 | 职责 | 约束 |
|---|---|---|
| Main Thread (UIKit) | 采集 `UITouch` 直写 Ring Buffer、驱动 UIKit 浮层 | 严禁 IO/JSON/PDF 光栅化/大拷贝 |
| Render Thread (`CADisplayLink`) | 消费 Ring Buffer → 推进 `ViewportPhysicsController` → 单一 `CameraUniform` 提交主 `MTLCommandQueue`（三缓冲） | 目标 < 2.5ms；静止自动降频 |
| Compute / PDF Bake Queue | 低优先级 `MTLCommandQueue` 跑 3-Stage Compute + `CGPDFPage` 异步瓦片化 + 公式高分纹理生成 | 异步不阻塞主帧；未就绪回退粗 LOD |
| WAL Writer Thread (Rust) | 批量顺序追加 `.sfwal` + CRC32C + `sync_data` + 异步快照压实 | 与渲染线程完全解耦 |
