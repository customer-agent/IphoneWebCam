# 在 iPhone 上安装

当前提供源码和 CI 的未签名构建产物，没有可直接安装的 App Store 发行版。

## 环境

- Mac、完整 Xcode 和需要的 iOS 平台组件。
- 用于自己设备测试的 Apple 账号或开发者团队。
- USB 连接、已解锁且信任 Mac 的 iPhone。
- 至少一种上传目标的可写目录和专用账号。

最低兼容目标是 iOS 13.6。新版 SDK 的安装包可能要求 iOS 15+，详见 [兼容性](compatibility.md)。不要为了设备调试支持错误就升级或恢复旧手机。

## Xcode 安装

~~~bash
python3 scripts/prepare_native_dependencies.py
open ios/LANCam.xcodeproj
~~~

1. 选择 LANCam target，启用自动签名，选择自己的 Team。
2. 将 com.example.LANCam 改为自己的唯一 Bundle Identifier。
3. 选择真实手机，点击 Run。按提示完成摄像头、局域网及开发者信任设置。
4. 在 App 设置中填写上传目标，测试连接后录一小段，并检查远端视频。

依赖下载采用固定版本和校验值，不要修改校验值来绕过下载失败。个人开发签名有有效期，须在本机管理续期；本仓库不提供签名证书或共享 Apple 账号。

## 命令行安装

需要本机安装 ios-deploy；脚本先构建、校验签名和设备信息，再安装：

~~~bash
python3 scripts/deploy_ios_device.py   --team YOUR_TEAM_ID   --bundle-id com.yourname.LANCam   --udid YOUR_PHONE_UDID
~~~

加 --build-only 只构建和校验。脚本不卸载已有 App，不更新手机系统。
调试设备支持和开发专用 USB 配置见 [开发与测试](development.md)。

## 常见问题

- 找不到 Developer Disk Image：区分“无法调试这台设备”和“App 的最低系统版本不兼容”；可使用匹配的 Apple 签名设备支持镜像，或通过 USB 工具安装已正确签名的 App。
- 签名或在线验证失败：先检查签名账号、描述文件、设备解锁状态、日期时间及网络，再查看本机诊断。
- 旧系统无法编译 LaunchScreen：检查 Mac 是否安装了 Xcode 的 iOS 平台组件；这不要求更新手机系统。
- 上传失败：先读取对应上传指南，保留待传文件；不要通过卸载 App 来清空错误。
