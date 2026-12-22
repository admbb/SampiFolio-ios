# 任务卡：PDF 瓦片化与公式同帧合成

## 范围
`CGPDFPage` 异步光栅化到同一套 512×512 稀疏瓦片池（`PDF_BG` 层）、KaTeX Computer Modern TTF + CoreText 原生排版高分纹理/矢量与 `Compositor.metal` 同帧锁死合成。

## 源码入口
- `ios-app/Modules/SFMetalRenderer/Sources/{PDFTileRasterizer.swift, FormulaAtlasBridge.swift, FrameCompositor.swift}`
- `ios-app/Modules/SFMath/Sources/{KaTeXFontLoader.swift, NativeLatexTypesetter.swift}`
- `ios-app/App/Resources/Bundled/Fonts/KaTeX_*.ttf`（20 个字重，已随 `Info.plist` 注册）

## 关键约束
- 必读 [Metal 管线规则](../rules/metal-compute-and-tiles.md)。
- PDF 光栅化必须在独立后台队列执行，禁止阻塞主线程或 120Hz 渲染队列。
- `FormulaCard` 与 PDF 瓦片必须共享当前帧 `GpuCameraUniform` 绘制；缩放超过当前纹理分辨率 1.5× 时触发异步升档重栅格化，过渡期保留旧纹理不闪烁。

## 验证
- 核对 20 个 KaTeX 字体在打包后 `.app` 内完整存在。
- 真机快速双指捏合与惯性抛滑时检查底纸网格、PDF、公式、手写笔迹零相对滑移。
