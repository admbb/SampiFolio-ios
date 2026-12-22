# iPad 真机验收清单

安装 GitHub Actions 产出的 `SampiFolio-iPad-unsigned.ipa`（SideStore / AltStore / TrollStore / Sideloadly）后逐项核验：

- [ ] **120Hz ProMotion 书写延迟**：快写钢笔/铅笔/书法笔，观察 Layer A 实时条带与预测尾段是否紧贴 Apple Pencil 笔尖、抬笔切换至 Layer B 瓦片无闪烁或跳粗细。
- [ ] **二代笔完整能力**：压感粗细、倾角侧锋、异步回填无突兀跳变、双击切换橡皮/上一工具、M2/M4 悬停 Hover 笔尖圈与橡皮范围圈对齐。
- [ ] **手掌防误触与手势**：手掌压屏书写不产生误点；双指捏合缩放 50%–800% 与惯性抛滑时，底纸网格、PDF、公式、笔迹**严丝合缝锁死在同一帧**。
- [ ] **10 万笔压力测试**：大量笔迹页面滚动、擦除、套索仍保持流畅（Instruments Metal System Trace GPU 帧时间 < 8.33ms）。
- [ ] **大 PDF 瓦片化**：导入 100+ 页高分数学讲义 PDF，快速翻页与缩放 400%+ 清晰无 OOM、无白块闪烁。
- [ ] **CRDT-WAL 断电恢复**：连续书写 50 笔后立即强杀进程重启，核验零丢笔。
- [ ] **跨端互通**：导出 `.mathnote` 到 Android 端打开检查；局域网协作同房互写同步。
