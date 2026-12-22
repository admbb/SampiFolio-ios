# 参考：已知陷阱

1. **UIScrollView + Metal 1 帧漂移**：把 `CAMetalLayer` 放进 `UIScrollView` 会导致 UIKit CA 动画线程和 Metal 渲染线程差 1 帧，双指缩放时底纸和笔迹肉眼可见抖动。**解法**：全部手势与惯性物理在 `ViewportPhysicsController` 中运算，于 `CADisplayLink` 回调头部生成单一 `GpuCameraUniform`。
2. **MTLHeap 在 iOS Simulator 上的限制**：部分模拟器 Metal 驱动不支持全部 `MTLHeap` sparse/hazard 组合。**解法**：`SparseTilePool` 优先使用 `MTLHeap`（真机），分配失败时无缝回退独立 `MTLTexture` 池。
3. **Metal FP64 编译报错**：Metal Shading Language 不支持 `double` / `f64`。所有 GPU 结构体和着色器必须使用 `float` / `half` / `uint32_t` / `int32_t`。
4. **SPSC 伪共享（False Sharing）**：`head` 和 `tail` 原子变量放在同一条 64B 缓存行上会导致 M 系列多核 L1 缓存乒乓，吞吐暴跌。**解法**：各自 `#[repr(align(64))]` 独立对齐。
5. **predictedTouches 误入持久化**：预测点必须带 `IS_PREDICTED` 标志并在下次真实点到来时截断，绝不可写进 `.sfwal` 或烘焙进瓦片。
6. **iPadOS 16.0 API 可用性**：`UIHoverGestureRecognizer.zOffset` 是 **iOS 16.1+**，`altitudeAngle` / `azimuthUnitVector` 是 **iOS 16.4+**，`UIPencilInteraction` Squeeze 是 **iOS 17.5+**，必须写 `#available` 守卫，否则最低版本 16.0 编译失败或真机崩溃。
7. **Gitea/Forgejo 误触发 GitHub Actions**：所有 `.github/workflows/*.yml` 的 job 必须带 `if: github.server_url == 'https://github.com'`。
8. **荧光笔自交变深**：普通 Alpha 混合在笔迹折返自交处会叠加变暗。Layer A 和 Layer B 都需使用 max/clamp 覆盖率或独立离屏笔划层合成。
9. **WAL 恢复必须按 `page_id` 分组**：严禁把 CRDT 记录全部塞进 `current_page_mut()`，否则多页笔记崩溃恢复或合并后会塌缩成一页（见 `sf-ffi` `rebuild_pages_from_crdt`）。
10. **Metal 完成回调跨线程竞态与 `CADisplayLink` 循环引用**：`sf_engine_mark_tile_ready` 必须派回主线程并在 `tearDown()` 中先 `invalidate()` 调度器与 DisplayLink；`CADisplayLink` 必须经弱引用 Proxy 持有视图，禁止直接强引用 `self`。
11. **XcodeGen `framework.static` 默认误 embed**：`project.yml` 中引用 `type: framework.static` 目标若不显式加 `embed: false`，XcodeGen 会将其拷贝进 `App.app/Frameworks/`，若缺少 `Info.plist` 会导致安装失败（`"Info.plist missing"`）。静态库依赖必须统一设 `embed: false` 并开启 `GENERATE_INFOPLIST_FILE: YES`。
