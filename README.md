# LANCam / 局域网录像

[![Build and tests](https://github.com/customer-agent/IphoneWebCam/actions/workflows/ios-sandbox.yml/badge.svg)](https://github.com/customer-agent/IphoneWebCam/actions/workflows/ios-sandbox.yml)
[![MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

Turn an older iPhone into a foreground video recorder that uploads to your NAS or server.
Native Swift/UIKit; WebDAV, SMB, SFTP, and an optional Linux receiver.

把闲置 iPhone 作为录像设备，直接将 H.264 视频上传到自己的 NAS、电脑共享或服务器。手机端使用原生 UIKit，不需要本项目提供云账号。

**当前是可自行编译的开发版本，尚未发布 App Store 版本。** 已在 iPhone 7 / iOS 13.6 完成短时录像和四种上传方式的基础真机验证；这不代表所有 NAS、机型或长期无人值守场景均已通过验收。

## 能做什么

- 后置摄像头、720p / 1080p 竖屏录像，当前不录音。
- 调节曝光补偿、自动/手动对焦、10 / 15 / 24 / 30 fps、目标码率与录制/休息周期。
- 原生深浅色界面；紧凑屏幕使用标签页，支持的系统在宽屏使用分栏。
- 本地队列保留已完成片段，失败后重试，远端确认后再清理。
- 手机缓存或远端空间不足时保护待传文件。

## 选择上传方式

| 方式 | 适合谁 | 需要准备 | 指南 |
|---|---|---|---|
| 阿里云盘（待联调） | 希望登录后自动上传 | 开发者先配置自有开放平台应用，用户再登录授权 | [云盘接入](docs/uploads/cloud-drives.md) |
| WebDAV | 已有 NAS / WebDAV 服务 | 目录、账号和密码；优先 HTTPS | [WebDAV](docs/uploads/webdav.md) |
| SMB 2/3 | Windows、Samba 或 NAS 共享 | 共享目录、账号；支持签名，可选加密 | [SMB](docs/uploads/smb.md) |
| SFTP | 已有 SSH / SFTP 服务器 | 目录、账号密码、可信主机指纹 | [SFTP](docs/uploads/sftp.md) |
| Linux 接收端 | 希望按短片段接收并在服务端合并 | Python + FFmpeg，或 Docker | [Linux 接收端](docs/receiver.md) |

WebDAV、SMB、SFTP 无需部署本项目的 Linux 服务，约每分钟上传一个完整 MP4。
Linux 模式约每两秒上传一个片段，再由接收端合并。它们都不是 RTSP/WebRTC 实时直播。阿里云盘采用完整 MP4 分片续传，当前接入条件与未验收范围见 [云盘指南](docs/uploads/cloud-drives.md)。

## 快速开始

需要 Mac、完整 Xcode、Apple 签名账号、USB 连接的 iPhone，以及一种可写入的目标服务。

~~~bash
git clone https://github.com/customer-agent/IphoneWebCam.git
cd IphoneWebCam
python3 scripts/prepare_native_dependencies.py
open ios/LANCam.xcodeproj
~~~

1. 在 LANCam target 的 Signing & Capabilities 中选择自己的 Team 和唯一 Bundle Identifier。
2. 选择已解锁并信任 Mac 的手机，编译运行。
3. 在 App 设置中选择上传方式，填写目标目录和凭据，保存并测试连接。
4. 开始录一小段视频；停止后保持前台，等待待完成文件归零，再去目标目录播放验证。

iOS 13.6 兼容构建与新版 SDK 构建使用不同最低系统版本，不能混用安装包。详细安装、旧系统设备支持和签名说明见 [安装指南](docs/installation.md)。

## 使用边界

| 项目 | 当前行为 |
|---|---|
| 前后台 | 需要前台运行；锁屏、切换 App 或系统中断会停录，返回后手动开始 |
| 视频方向 / 音频 | 固定竖屏、后置广角、无音频；界面旋转不改变视频方向 |
| 重试 | 保留已完成片段；NAS 模式重传整个文件，不是字节级断点续传 |
| 缓存保护 | 待传片段约 250 MiB 或可用空间不足 256 MiB 时停录；合成还需要额外成片空间 |
| 删除策略 | 默认保留旧录像；只有 Linux 接收端显式启用循环覆盖后才会删除最旧完成文件 |
| 异常退出 | 已完成片段可恢复；最后尚未封装的小片段可能丢失 |
| 云盘 / FTP | 阿里云盘客户端已实现，待自有应用授权和真机联调；百度/夸克/移动云盘及 FTP/FTPS 未实现 |
| 长期运行 | 发热、断网、磁盘容量和签名续期需要在实际环境验证；不承诺全天候无丢帧 |

建议先使用 720p、15 fps、2 Mbps 和自动对焦，确认上传后再调整。请在合法授权的场所使用摄像头。

## 开发、测试与文档

想参与开发，请先阅读 [贡献指南](CONTRIBUTING.md)：小修复可直接提交 PR，新功能先用 Issue 讨论；按修改范围执行检查并说明验证结果。

- [文档目录](docs/README.md)
- [开发与测试](docs/development.md)
- [架构与数据安全](docs/architecture.md)
- [日志与隐私](docs/logging.md)
- [系统和界面兼容性](docs/compatibility.md)
- [贡献指南](CONTRIBUTING.md) · [安全问题](SECURITY.md)
- [变更记录](CHANGELOG.md) · [App Store 发行准备](docs/releasing.md)

自动测试使用合成视频和隔离环境。结果以对应提交的 [GitHub Actions](https://github.com/customer-agent/IphoneWebCam/actions) 为准；个人录像、凭据和原始真机调试报告不属于仓库内容。

## 许可证与商业使用

项目自有源码按 [MIT](LICENSE) 分发，允许商用、修改和再分发。官方 App 可以收费，其他人也可以按许可开发商业衍生版本。

第三方组件保持各自许可证，特别是 SMB 使用的 LGPL-2.1-or-later 组件。MIT 不替代这些义务，也不等于已经取得 App Store 审核或分发确认。见 [许可证说明](docs/licensing.md)。
