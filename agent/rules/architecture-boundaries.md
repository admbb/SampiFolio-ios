# 规则：模块依赖边界

所有模块严格遵循单向无环依赖（DAG），由 `project.yml` 与 `scripts/check-architecture.sh` 守护：

```text
CSampiFolioCore  (Rust C-ABI + ShaderTypes.h)
       ↑
    SFModel
   ┌───┼────┬──────────┬──────────┐
   │   │    │          │          │
   │ SFMath │   SFStorage    SFNetwork   SFUIKitDesign
   │   │    │          │          │            │
   │   │  SFMetalRenderer         │            │
   │   │    │                     │            │
   │   │  SFInkCanvas             │            │
   └───┴────┴─────────────────────┴────────────┘
                     ↑
      Feature Modules (Notebook / Calculator / Collab / OCR / AI / MediaWindow)
                     ↑
               SampiFolioApp
```

- 禁止反向依赖：`SFMetalRenderer` / `SFInkCanvas` 不得依赖任何 `Feature` 模块或 `SFStorage` / `SFNetwork`。
- 禁止跨 Feature 模块直接引用；跨模块协同统一由 `SampiFolioApp/Sources/WorkspaceCoordinator.swift` 路由。
- `rust-core` 各 crate 依赖方向：`sf-protocol` → `{sf-ink, sf-scene, sf-wal}`；`sf-math` 独立；`sf-ffi` 汇总全部。
