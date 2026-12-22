# 工作流：代码审查要点

审查 PR / Commit 时重点检查：

- [ ] 主舞台与渲染模块是否有任何 `import SwiftUI` 或 `UIHostingController` 混入？
- [ ] `touches*` 与 `CADisplayLink` 热路径是否引入了锁、堆分配、JSON 编解码、文件 IO 或 ARC 频繁 retain/release？
- [ ] `Compositor.metal` 是否让底纸、PDF 瓦片、静态笔迹瓦片、公式、实时笔共用同一份 `GpuCameraUniform`？
- [ ] 新增/修改的 `.metal` 是否误用 FP64 (`double`)、非法 threadgroup 内存超限或未处理边界越界？
- [ ] 新增 WAL 操作是否严格追加且带完整 `OpHeader`？
- [ ] iPadOS 16.0 最低版本下，iOS 16.1+/17.5+ API 是否都加了 `#available` 守卫？
- [ ] 是否意外提交了 `*.xcodeproj/`、证书、私钥、`.ipa` 或 `target/`？
