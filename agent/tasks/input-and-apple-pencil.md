# 任务卡：输入层与 Apple Pencil 2

## 范围
64B 对齐 Lock-Free SPSC Ring Buffer、240Hz `coalescedTouches`、预测点 `predictedTouches`、异步精度回填 `touchesEstimatedPropertiesUpdated`、Pencil 2 双击与悬停 Hover、手掌防误触与手势路由。

## 源码入口
- Rust 输入与滤波：`rust-core/crates/sf-ink/src/{ring_buffer.rs, filter.rs, nib.rs, curve_fit.rs}`
- UIKit 输入宿主：`ios-app/Modules/SFInkCanvas/Sources/{CanvasMetalView.swift, PencilInteractionBridge.swift, ViewportPhysicsController.swift, CanvasGestureRouter.swift}`

## 关键约束
- 必读 [输入与 Pencil 规则](../rules/input-and-pencil.md)。
- `touchesMoved` 内禁止堆分配、锁或 `NSArray` 扩容拷贝；直接以值类型调用 `sf_input_push_sample`。
- `UIHoverGestureRecognizer` 的 `zOffset` 须用 `#available(iOS 16.1, *)`、`altitudeAngle` / `azimuthUnitVector` 须用 `#available(iOS 16.4, *)` 守卫；Pencil Pro 轻捏须用 `#available(iOS 17.5, *)` 守卫。

## 验证
- 本地：`cargo test -p sf-ink --locked`（含多线程 SPSC 100k 压测与预测尾替换单测）
- 真机：二代笔快写不丢点、双击切工具、M2/M4 Hover 预览、手掌压屏不误触。
