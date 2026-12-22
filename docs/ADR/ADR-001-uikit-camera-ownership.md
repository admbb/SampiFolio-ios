# ADR-001：主舞台由纯 UIKit 与自有相机物理控制器接管

## 状态
已采纳（2026-12-23）

## 背景
将 `CAMetalLayer` 嵌套于 `UIScrollView` 或 SwiftUI `UIViewRepresentable` 内时，UIKit/CA 的独立提交线程与 Metal 的 `nextDrawable()` 节拍经常相差 1 帧，造成双指缩放与惯性滚动时底纸、PDF、公式和手写笔迹出现相对滑移与锯齿抖动。

## 决策
- 主舞台（`SFInkCanvas`、`SFMetalRenderer`、`SFUIKitDesign`、`SampiFolioApp`）完全禁用 SwiftUI。
- 不使用 `MTKView` 和 `UIScrollView` 托管主画布；直接使用 `UIView` + `CAMetalLayer` + `CADisplayLink`（120Hz ProMotion）。
- `ViewportPhysicsController` 在 `CADisplayLink` 回调头部计算阻尼惯性与缩放锚点，并生成唯一一份 `GpuCameraUniform`，驱动该帧内所有图层。

## 后果
- 底纸、PDF 瓦片、静态笔迹、公式与实时笔划像素级锁死在同一帧。
- 手势状态机由我们自主维护，但彻底消除了跨线程 CA 漂移与 SwiftUI 布局 diff 抖动。
