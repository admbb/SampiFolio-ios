# 任务卡：墨迹与 Metal 3 GPU 渲染管线

## 范围
双层画布分离（Layer A 实时一笔直绘 + Layer B 异步烘焙）、Vello 思路 3-Stage GPU Compute 解析抗锯齿管线、512×512 多级 LOD 统一稀疏瓦片池、11 种底纸矢量生成。

## 源码入口
- Rust 场景编码与瓦片调度：`rust-core/crates/sf-scene/src/{gpu_types.rs, encoder.rs, paper_gen.rs, tile_manager.rs}`
- Rust 实时条带：`rust-core/crates/sf-ink/src/live_ribbon.rs`
- Metal 3 着色器：`ios-app/Modules/SFMetalRenderer/Shaders/{LiveStroke.metal, PathFlatten.metal, TileBinning.metal, FineRasterAA.metal, Compositor.metal, OverlayEffects.metal}`
- Swift 渲染器：`ios-app/Modules/SFMetalRenderer/Sources/{MetalContext.swift, UnifiedBufferPool.swift, SparseTilePool.swift, ComputeBakeScheduler.swift, FrameCompositor.swift}`

## 关键约束
- 必读 [Metal 管线规则](../rules/metal-compute-and-tiles.md) 与 [Rust FFI 规则](../rules/rust-ffi-and-zero-copy.md)。
- 更改任何 GPU 结构体字段前先走 [Shader/FFI 流程](../workflows/shader-and-ffi-change.md)。
- 荧光笔自交不加深；铅笔保留颗粒纹理；抬笔烘焙完成前不得提前清掉 Layer A 正在过渡的笔段。

## 验证
- 本地：`cargo test -p sf-scene -p sf-ink --locked`
- CI：`macos-15` 独立编译 6 个 `.metal` 着色器 + `SFMetalPipelineTests`
- 真机：[iPad 真机验收](../testing/ipad-device-acceptance.md)（10 万笔、缩放 50%–800%、120Hz 掉帧率）
