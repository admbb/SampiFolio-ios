# 规则：纯 UIKit 与主舞台零 SwiftUI

- `SFInkCanvas`、`SFMetalRenderer`、`SFUIKitDesign`、`SampiFolioApp` 四个核心层**严禁**出现 `import SwiftUI` 或 `UIHostingController`。架构门禁 `scripts/check-architecture.sh` 会阻断 CI。
- 主画布必须直接继承 `UIView` 并覆写 `override class var layerClass: AnyClass { CAMetalLayer.self }`，不使用 `MTKView` 或 `UIScrollView` 包裹主画布（避免 1 帧 CA 事务不同步和黑盒帧率调度）。
- 帧驱动使用 `CADisplayLink`，在 iPadOS 16.0+ 上配置 `CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)`，无交互且无动画/预测/烘焙时自动降频至 30Hz 或暂停。
- 浮动工具栏、笔刷轮盘、快捷轮盘、窗口壳、分屏对照容器均采用纯 UIKit + `CALayer` 构建，支持 `Stage Manager` 多窗口与外接投影屏 `PresentationSceneDelegate`。
- 禁止在主线程执行磁盘 IO、JSON 编解码、`CGPDFPage` 光栅化或大数组拷贝。
