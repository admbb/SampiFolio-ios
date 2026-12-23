# 任务卡：纯 UIKit 工作区外壳与多屏

## 范围
`AppDelegate`、`SceneDelegate`（支持 Stage Manager 多窗）、`PresentationSceneDelegate`（外接投影屏独立视口）、`WorkspaceViewController`、可拖拽停靠工具坞、笔刷轮盘、快捷轮盘与纯 UIKit 弹出面板。

## 设计交接
[工作区设计档案](../references/workspace-ui/README.md) 按控件索引最终要求、变更记录、交互和截图。只读取本轮相关章节，历史任务书不代表当前工程状态。

## 源码入口
- `ios-app/Modules/SFUIKitDesign/Sources/`
- `ios-app/App/Sources/{AppDelegate.swift, SceneDelegate.swift, PresentationSceneDelegate.swift, WorkspaceViewController.swift, WorkspaceCoordinator.swift}`
- `ios-app/App/Sources/Chrome/`

## 关键约束
- 必读 [零 SwiftUI 规则](../rules/uikit-and-zero-swiftui.md) 与 [模块边界规则](../rules/architecture-boundaries.md)。
- 主舞台浮层控件避免大面积无缓存实时模糊造成 120Hz 掉帧；仅对局部胶囊使用轻量 `UIVisualEffectView`。
- 外接投影屏共享 `SparseTilePool`，独立维护视口变换矩阵。

## 验证
- `bash scripts/check-architecture.sh`（确认零 `import SwiftUI`）。
- iPad 横竖屏旋转、分屏（Split View / Slide Over）、Stage Manager 与外接显示器热插拔。
