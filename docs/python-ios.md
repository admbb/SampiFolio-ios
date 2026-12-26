# 离线 Python 演算

## 构建前检查

运行 `python3 scripts/prepare-python-ios.py --check` 检查版本与架构。本次验证使用 CPython 3.12。清单内的 3.13 尚缺两个 arm64 平台的 Matplotlib wheel，补齐前无法切换。禁止改名或混装不同 ABI 的扩展。

依赖齐备后，在 macOS 上运行 `python3 scripts/prepare-python-ios.py`，再执行现有的 XcodeGen 生成步骤。只构建一个平台时传入 `iphoneos` 或 `iphonesimulator`。仅支持 Apple Silicon 模拟器。下载只在构建机进行，脚本校验 SHA-256。离线应用包内的标准库、扩展和数学依赖由 Xcode 构建阶段安装。新增依赖时应一并核对许可证与隐私声明。

## 教学与安全边界

- 数学工具箱第四行右侧打开 Python。可用 sp、np、plt 和符号 x、y、z、t。源码可见，运行前可编辑。重置清除会话变量，关闭浮窗时释放会话。
- 公式 OCR 送入 Python 后选择化简、求导、积分、解方程或函数绘图，再运行。只支持 SymPy 可解析的 LaTeX 子集。遇到识别错误先改源码。
- 公式和图像保存当前编辑区源码。复算所需变量应写入源码。卡片打开时不自动执行。图像保留透明 SVG，Metal 纹理使用 1728 × 1152 PNG。更新要求页面、原卡片和结果类型匹配。
- 仅支持受限的课堂数学语法。用户不能直接导入网络、文件系统、包管理、进程和原生接口。受信任依赖仍可能在内部使用标准库。AST 检查及输出限制不提供进程级隔离。5 秒计时从用户代码执行开始，无法强制抢占长时间停留在原生扩展中的调用，也不提供独立内存上限。
- 桌面执行器测试使用 `python3 -B scripts/test-python-runner.py`，要求安装 SymPy、NumPy、Matplotlib 和 antlr4-python3-runtime 4.11.1。

## 提交前验收

1. 在 Apple Silicon 模拟器运行 SFPythonFeatureTests 和 WorkspaceAppearanceTests。核对工具箱尺寸、选中状态、窄窗、键盘、最小化恢复、浅色和深色预览。
2. 真机断网冷启动，分别计时打开浮窗和首次获得结果，验证冷启动小于 1.5 秒。用 Instruments 连续运行 20 轮方程和绘图，记录峰值与稳定内存。验证中文、透明背景和超时后继续演算。
3. 插入三种结果，重开笔记，双击公式与图像修改源码并更新，核对位置、撤销、复制、旧笔记兼容和切页后的过期更新拦截。
4. 检查 Archive 的 .fwork 指针、扩展签名、裸动态库、静态库及非公开 API。未签名 CI 包只能用于结构检查。分发签名后在 Xcode Organizer 执行 Validate App，保留校验报告。

## Notes for Review 草案

内置离线 Python 引擎仅用于课堂数学符号计算与函数绘图。所有课堂脚本均对用户可见、可编辑，由用户手动运行。引擎不联网下载代码，也不修改应用功能。请打开顶部数学工具箱，选择第四行右侧的「Python 演算」，选择示例后轻点「运行」。

审核时对照 [Apple App Review Guidelines](https://developer.apple.com/app-store/review/guidelines/) 中的 2.3.1、2.4.2、2.5.1 和 2.5.2。验收记录和审核结果以实际测试及 Apple 反馈为准。
