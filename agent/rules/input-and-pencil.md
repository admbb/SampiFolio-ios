# 规则：输入层与 Apple Pencil 2 适配

- 所有 `UITouch` 采样（含 `coalescedTouches(for:)`、`predictedTouches(for:)`、`touchesEstimatedPropertiesUpdated(_:)`）必须通过 C-ABI 直接写入 64B Cache-Line 对齐的 Lock-Free SPSC Ring Buffer，禁止在 `touchesMoved` 中创建 Swift 数组/闭包/字典或加锁。
- `RawInputSample` 固定为 48 字节 `#[repr(C)]` POD；`head` 与 `tail` 原子游标独占不同 64B Cache Line（避免伪共享），使用 `Ordering::Acquire` / `Ordering::Release`。
- 预测点（`IS_PREDICTED = 1<<1`）只在 Layer A 实时笔划中显示，下一帧真实点到达时必须 O(1) 截断旧预测尾段；预测点**绝不**写入 `.sfwal` 或进入 512×512 静态瓦片池。
- 异步回填点（`ESTIMATED_PATCH = 1<<3`）通过 `estimationUpdateIndex` 匹配并修正压感/倾角；抬笔时先应用已有回填，再提交至异步烘焙与 WAL。
- Apple Pencil 2 API 兼容性（最低 iPadOS 16.0）：
  - `UIPencilInteraction` 双击事件在 iPadOS 16.0+ 可用；
  - `UIHoverGestureRecognizer` 的 `zOffset` 须使用 `#available(iOS 16.1, *)` 守卫，`altitudeAngle` / `azimuthUnitVector` 须使用 `#available(iOS 16.4, *)` 守卫；
  - `UIPencilInteractionSqueeze`（Pencil Pro 轻捏）须使用 `#available(iOS 17.5, *)` 守卫。
- 防误触与手势分离：当存在活跃 Pencil 笔触时锁定拒绝手掌单指触摸；双指缩放/平移/轻点撤回、三指轻点重做与 Pencil 绘制严格解耦。
