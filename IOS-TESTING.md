# iOS 编译与测试沙盒

工程包含 macOS/Xcode 构建脚本、11 个 iOS 单元测试、2 个 UI 测试及 GitHub Actions 配置。测试仓库为 [customer-agent/IphoneWebCam](https://github.com/customer-agent/IphoneWebCam)，测试分支为 `codex/ios-sandbox`。实际执行状态以 PR 的 Actions 检查及 `VALIDATION.json` 为准。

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
