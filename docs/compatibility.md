# 系统和界面兼容性

## 两条构建路径

| 路径 | 工程/构建设置 | 验证边界 |
|---|---|---|
| 旧系统兼容 | 工程默认最低 iOS 13.6 | iPhone 7 / iOS 13.6 已完成基础真机验证；不是 iOS 13.0 |
| 现代 SDK | CI 显式覆盖最低版本为 iOS 15.0 | 不能安装在 iOS 13.6；以对应 CI 提交和实际设备验收为准 |

当前仓库的基础 CI 配置使用 Xcode 16.4；现代 CI 配置使用 Xcode 27.2。
这些是工作流的配置和已运行的验证路径，不代表 Apple 对所有工具链/旧系统组合的官方支持承诺。
Xcode 和 Simulator 的具体要求可能变化，安装前检查 [Apple 工具链要求](https://developer.apple.com/xcode/system-requirements)。

## 原生布局

- UIKit 系统导航栏、标签页、列表、按钮、开关、滑块和弹窗。
- 使用系统颜色、Dynamic Type、布局边距和 Auto Layout，不强制全局深浅色。
- iOS 13 使用系统标签页；iOS 14+ 在可用宽度足够时使用系统分栏。
- 新系统的系统材质由系统版本、链接 SDK 和辅助功能设置共同决定。
- 窗口由 scene 管理；布局不假定固定屏幕尺寸。视频仍保持竖屏。

现代 CI 覆盖浅色、深色、导航、旋转及已配置设备的默认布局。默认模拟器形态测试不等同于折叠过程、铰链角度或真机相机连续性验收。物理折叠设备和多任务相机行为仍需单独验证。

参考：[UIKit 深色模式](https://developer.apple.com/documentation/uikit/supporting-dark-mode-in-your-interface)、[Adopting Liquid Glass](https://developer.apple.com/documentation/technologyoverviews/adopting-liquid-glass)。
