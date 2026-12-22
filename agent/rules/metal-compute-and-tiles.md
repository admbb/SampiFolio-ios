# 规则：Metal 3 Compute 管线与 512×512 稀疏瓦片池

- **双层画布硬隔离**：正在写的一笔（含预测点）只走 Layer A（`LiveStroke.metal` 三角形条带直绘），抬笔后才入队 Layer B 异步 Compute 烘焙。只有当脏瓦片完成 GPU 烘焙并提交可见后，才能原子隐藏对应的 Layer A 笔段（零闪烁）。
- **Vello 思路 3-Stage GPU Compute 管线**：
  1. `path_flatten_cs`：按当前目标瓦片 LOD 缩放倍率（Wang's formula，容差 <= 0.25px）并行细分三次 Bézier、展开变宽笔锋（钢笔/圆珠笔/书法/铅笔/荧光笔）、生成虚线几何与 11 种底纸矢量线段。
  2. `tile_binning_cs`：将细分线段分桶到 512×512 瓦片及内部 `16×16` 像素子块。
  3. `fine_raster_aa_cs`：`threadgroup(16, 16)` 在共享内存内完成解析有向面积覆盖率抗锯齿并输出 `RGBA8Unorm` 512×512 瓦片纹理。
- **MSL 3.0 兼容红线**：
  - 禁止在 `.metal` 中使用 `double` / `float64`（Apple GPU Metal 不支持 FP64）。
  - 编译目标统一 `-std=metal3.0 -mios-version-min=16.0`。
  - `ShaderTypes.h` 必须同时被 C99/Swift 和 Metal 3.0 正确包含（`#ifdef __METAL_VERSION__`）。
- **512×512 统一稀疏瓦片池**：
  - `STATIC_INK` 与 `PDF_BG` 共享同一套 `TileKey(page_id, layer_kind, lod_level, tile_x, tile_y)` 与世界坐标映射，LOD 范围 `-1..=3`（0.5× ~ 8×）。
  - 高 LOD 瓦片尚未烘焙完成时必须自动回退至已驻留的低 LOD 粗瓦片拉伸显示，严禁出现白块或黑块闪烁。
  - 真机优先用 `MTLHeap` 预分配物理纹理槽位；模拟器若受限需优雅回退至独立 `MTLTexture` 池，并监听 `didReceiveMemoryWarning` 触发 LRU 淘汰。
- **同帧锁死**：底纸、PDF 瓦片、静态笔迹瓦片、公式高分纹理/矢量、实时一笔必须使用同一帧 `GpuCameraUniform` 在同一个 `MTLRenderCommandEncoder` 内绘制。
