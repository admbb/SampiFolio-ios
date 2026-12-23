# SF Symbols 清单与验收

- 清单：`scripts/sf-symbols-inventory.json`，包含源码静态扫描识别的系统符号与 SF Symbols 首次出现版本。名称参考第三方整理的 [SF Symbols 名称表](https://github.com/pat-in-a-hat/sf-symbols-reference/tree/e795b3100d7a5cb5aa44a5d24dddef2b3aaf0ff2)，该表注明来源为 SF Symbols App；它不是设备运行结果。
- 本地运行 `python3 scripts/check-sf-symbols.py` 检查源码中可识别的字面量、工具枚举、清单和 XCTest 覆盖的一致性。脚本匹配已知代码模式；新增动态拼接、配置文件或不同包装函数时须人工审查并扩展扫描规则。
- `ios-app/App/Tests/SFSymbolInventoryTests.swift` 在 iPad 模拟器或真机上使用 `UIImage(systemName:)` 验证清单及每个 `SFToolType` 当前系统实际使用的符号。需在 iPadOS 16 和使用者的 iPadOS 27 分别运行，不能用静态名称表代替运行结果。
- `laser.burst` 在 iOS 17 及以上使用，iOS 16 使用 `scope`。静态清单列出两个分支；运行时测试分别验证对应系统行为。
- 设备验收还需确认图标的含义、深浅色、动态字体、选中与禁用状态，以及 VoiceOver 标签，而不仅是符号能否解析。
