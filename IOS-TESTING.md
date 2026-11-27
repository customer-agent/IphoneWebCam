# iOS 编译与测试沙盒

工程包含 macOS/Xcode 构建脚本、11 个 iOS 单元测试、2 个 UI 测试及 GitHub Actions 配置。测试仓库为 [customer-agent/IphoneWebCam](https://github.com/customer-agent/IphoneWebCam)，测试分支为 `codex/ios-sandbox`。实际执行状态以 PR 的 Actions 检查及 `VALIDATION.json` 为准。

## 已完成的云端验证

2026-09-11 的 [运行 #3](https://github.com/customer-agent/IphoneWebCam/actions/runs/34559653858) 已通过，验证提交为 `fe1c2222abe9433d37d999b2fbac000ba37ce7df`。

| 检查 | 结果 |
|---|---|
| iPhone arm64 编译，最低 iOS 15，无签名 | 通过 |
| iOS 单元测试 | 11 / 11 通过 |
| iPhone SE 小屏 UI 测试 | 2 / 2 通过，截图已保存到 XCTest 结果 |
| Linux 真实视频与协议测试 | 9 / 9 通过 |
| 沙盒脚本失败处理回归测试 | 2 / 2 通过 |

XCTest 汇总为 13 项通过、0 项失败、0 项跳过。运行页面提供 `ios-build-and-tests` 和 `linux-tests` 两份 artifacts，保留 7 天。测试使用 iOS 18.5 模拟器，没有进行手机签名安装或真实摄像头测试。

首次运行在 Intel 构建机的模拟器启动阶段超时，尚未执行 XCTest。随后改用 Apple Silicon，并修复超时输出遗漏、清理错误覆盖原始错误的问题。第二轮 11 项单元测试全部通过，手动对焦 UI 测试未找到滑块；测试现改为点击开关实际控件、等待关闭状态、再小幅滚动定位滑块，第三轮已全部通过。

结果记录提交仅修改文档和 `VALIDATION.json`，不会重复启动构建；后续代码更新仍由 PR 工作流自动验证。

## 能验证什么

| 阶段 | 环境 | 验证内容 |
|---|---|---|
| iPhone 构建 | macOS + Xcode，iOS SDK | 编译、类型、SDK/API 可用性、链接；最低部署版本为 iOS 15 |
| 单元测试 | iOS Simulator | 地址限制、缓存恢复、失败后保留片段、确认后清理、满盘回调、合并状态 |
| UI 测试 | 小屏 iPhone SE 模拟器 | 启动、空令牌提示、手动对焦控件的可操作性、保存截图 |
| 接收端测试 | Linux + Python + FFmpeg | 已有 9 项测试，包含真实 H.264 合并与上传重试 |
| 真机测试 | 你的 iPhone | 相机权限、真实对焦/曝光、硬件编码、局域网传输、帧率、发热和长期运行 |

**模拟器不代表 iPhone 7 硬件，也不验证真实镜头控制。** 默认云端使用 iOS 18.5 模拟器；这能检查当前 SDK 编译和部分运行行为，不能替代 iOS 15 真机兼容性测试。iPhone 版本的编译不需要上传你的证书；安装到真实手机仍需签名。

## 方案 A：GitHub Actions 云端执行

当前配置使用 GitHub 官方 `macos-15` Apple Silicon 构建机、预装的 Xcode 16.4 和 iOS 18.5 模拟器。每次测试创建新的模拟器，结束时只清理本次创建的设备。[GitHub 构建机说明](https://docs.github.com/en/actions/reference/runners/github-hosted-runners)、[镜像软件清单](https://github.com/actions/runner-images/blob/main/images/macos/macos-15-arm64-Readme.md)。

1. 打开仓库的开发 PR，进入 **Checks** 查看自动启动的 `iOS sandbox`。
2. PR 新建、重新打开或更新代码时，会启动编译和测试。
3. 工作流合并进入默认分支后，也可在 Actions 中选择 **iOS sandbox → Run workflow** 手动运行。
4. 查看两个任务：`Xcode build and Simulator tests`、`Linux receiver tests`。
5. 从本次运行的 Artifacts 下载 `ios-build-and-tests` 和 `linux-tests`。`*.xcresult` 可在 Mac 的 Xcode 中打开，查看失败用例和 UI 截图。

工作流支持 PR 自动测试和手动启动，没有定时执行或发布步骤；macOS 任务最多 30 分钟，报告保留 7 天。不需要提供 Apple 密码、签名证书或录像主机令牌。

## 方案 B：在你自己的 Mac 上执行

安装完整 Xcode 和 iOS Simulator runtime 后，进入本仓库根目录：

```bash
python3 scripts/run_ios_sandbox.py
```

可单独执行：

```bash
python3 scripts/run_ios_sandbox.py --stage build
python3 scripts/run_ios_sandbox.py --stage test
```

默认使用当前选中的 Xcode，并选择与其 Simulator SDK 版本相同的已安装 iOS runtime。如需指定：

```bash
DEVELOPER_DIR=/Applications/Xcode_16.4.app/Contents/Developer \
IOS_SIMULATOR_VERSION=18.5 \
python3 scripts/run_ios_sandbox.py
```

不会自动下载庞大的 Xcode/runtime；缺少环境时会明确失败。全部日志和结果在 `build/reports/`。

首次模拟器启动默认等待最多 420 秒，可用 `IOS_SIMULATOR_BOOT_TIMEOUT` 调整。启动超时会打印并保留已有输出；报告导出和清理失败写入 `cleanup-warnings.log`，不会覆盖原始失败原因，也不会跳过后续删除尝试。状态 JSON 中的 `phase` 区分模拟器启动与 `xcodebuild test` 阶段。

## 自动化测试的隔离方式

- 缓存测试使用每个用例独立的临时目录，不操作真实录像缓存。
- 上传测试使用注入的 `URLSession` 和 `URLProtocol` 模拟成功、断网、无效确认和满盘响应，不访问你的 Linux 主机。
- UI 测试在全新模拟器上启动真实 App，检查页面与无令牌时的拦截；不会用假摄像头画面冒充录像测试。
- iPhone 构建禁用签名；模拟器使用本地临时签名，不需要 Apple 账号或证书，也不生成可直接安装到手机的 IPA。
- 两个 Python 回归测试验证超时日志保留，以及清理超时不会遮蔽原始错误；它们在 Linux 任务中执行。

本次还修正了 HTTP 地址检查：带多余分段或非数字分段的主机名不再因数字提取而被误识别为私网 IPv4，并增加端口范围检查。新增用例覆盖这类输入。

## 结果如何判定

`build/reports/*-status.json` 的 `passed` 只表示该阶段命令成功结束。`environment_unavailable` 表示根本没有执行 iOS 编译/测试；`failed` 表示环境准备、编译或测试失败。最终应查看实际的 Xcode 日志和 `.xcresult`，而不能仅凭工作流配置文件的存在认定 App 已测试通过。


## iOS 13.6 真机与新版 Xcode

应用最低部署版本已设为 iOS 13.6。不要因 Xcode 的设备支持错误而要求用户升级手机。

需要分别验证：

1. `xcodebuild` 对 arm64 / iOS 13.6 的编译与链接。
2. 签名包含目标手机 UDID，且 Apple Development 证书在本机有效。
3. 手机接受签名、启动应用，真实录像上传、补传、前后台行为。

新版 Xcode 的 `Could not locate Developer Disk Image` 是设备调试支持问题，与源码最低版本不同。`ios-deploy` / `ideviceinstaller` 可以通过 USB 安装已签名的旧系统 App；安装工具不会免除 Apple 签名和设备注册。

`UILaunchScreen` 字典在旧系统不可用，因此使用 `LaunchScreen.storyboard`。在没有 iOS 平台组件的 Xcode 中，编译 storyboard 也可能提示 `iOS Platform Not Installed`，需安装 Mac 上的开发组件；这不会更新 iPhone 系统。

CI 的 `LANCam-unsigned.zip` 包含完整未签名 arm64 App，可用于本机签名，不包含个人证书、描述文件或接收端令牌。模拟器测试仍不能替代 iOS 13.6 真机验收。


在账号、设备支持及 Mac 开发组件准备好后，可用统一脚本签名、校验描述文件中的 UDID/有效期、再安装：

```bash
export PATH="/opt/homebrew/bin:$PATH"
python3 scripts/deploy_ios_device.py --team YOUR_TEAM_ID --bundle-id com.yourname.LANCam --udid YOUR_PHONE_UDID
```

加 `--build-only` 只生成并校验签名包。对旧系统，可用 `--developer-image /绝对路径/DeveloperDiskImage.dmg` 指定匹配的 Apple 签名设备支持镜像；手机必须已解锁。脚本不会更新或恢复手机系统，不卸载已有 App，不保存 Apple 账号密码。安装后根据手机提示信任开发者，再验证相机与上传。
