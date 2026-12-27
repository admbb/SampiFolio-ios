# 任务卡：纯 UIKit 工作区外壳与多屏

## 范围
`AppDelegate`、`SceneDelegate`（支持 Stage Manager 多窗）、`PresentationSceneDelegate`（外接投影屏独立视口）、`WorkspaceViewController`、可拖拽停靠工具坞、笔刷轮盘、快捷轮盘与纯 UIKit 弹出面板。

## 设计交接
[工作区设计档案](../references/workspace-ui/README.md) 按控件索引最终要求、变更记录、交互和截图。只读取本轮相关章节，历史任务书不代表当前工程状态。

## 源码入口
- `ios-app/Modules/SFUIKitDesign/Sources/`
- `ios-app/App/Sources/{AppDelegate.swift, SceneDelegate.swift, PresentationSceneDelegate.swift, WorkspaceViewController.swift, WorkspaceCoordinator.swift}`
- `ios-app/App/Sources/Chrome/`

## 新手指引

- [工作区接入](../../ios-app/App/Sources/WorkspaceViewController.swift) 将各功能的事件和视图交给 [协调器](../../ios-app/App/Sources/Chrome/Onboarding/SFOnboardingCoordinator.swift)。浮窗按实例移除遮罩，通用教学和专属教学分次展示。功能模块只暴露锚点和回调。
- [内容与路由](../../ios-app/App/Sources/Chrome/Onboarding/SFOnboardingCatalog.swift) 对应 [状态与节流](../../ios-app/App/Sources/Chrome/Onboarding/SFOnboardingStore.swift)。新增窗口时核对映射、真实控件、帮助入口、课堂静默和已掌握条件。
- [动手练习](../../ios-app/App/Sources/Chrome/Onboarding/SFOnboardingPracticeController.swift) 使用独立引擎。只记录关卡和掌握状态，禁止接入正式笔记的 WAL、协作或同步。
- [回归测试](../../ios-app/App/Tests/SFOnboardingTests.swift) 在 SampiFolioApp scheme 运行。自动指引在 XCTest 下关闭，首次安装和手势体验另见 [真机清单](../testing/ipad-device-acceptance.md)。

## 关键约束
- 必读 [零 SwiftUI 规则](../rules/uikit-and-zero-swiftui.md) 与 [模块边界规则](../rules/architecture-boundaries.md)。
- 主舞台浮层控件避免大面积无缓存实时模糊造成 120Hz 掉帧；仅对局部胶囊使用轻量 `UIVisualEffectView`。
- 外接投影屏共享 `SparseTilePool`，独立维护视口变换矩阵。

## 验证
- `bash scripts/check-architecture.sh`（确认零 `import SwiftUI`）。
- iPad 横竖屏旋转、分屏（Split View / Slide Over）、Stage Manager 与外接显示器热插拔。
