# 开发与测试

## 源码布局

| 目录 | 用途 |
|---|---|
| ios/LANCam | 原生 App、上传器、缓存和资源 |
| ios/LANCamTests、ios/LANCamUITests | 单元测试和模拟器 UI 测试 |
| ios/NativeTransfer | SMB / SSH 动态库的 Swift Package 和本项目桥接代码 |
| linux | 可选的接收服务及协议测试 |
| tests/integration | 隔离服务器及真实客户端集成夹具 |
| scripts | 依赖准备、构建、部署和仓库检查 |
| docs、design | 用户/开发文档及图标源文件 |
| build | 本机生成内容；不提交 Git |

## 本机检查

Python 3.10+，接收端测试还需要 FFmpeg 和 FFprobe：

~~~bash
python3 -m unittest discover -s scripts -p 'test_*.py' -v
python3 -m unittest discover -s linux -v
python3 scripts/check_repository.py
python3 scripts/check_privacy.py
~~~

在 Mac 上执行 iOS 构建和测试：

~~~bash
python3 scripts/run_ios_sandbox.py --stage build
python3 scripts/run_ios_sandbox.py --stage test
~~~

脚本准备固定版本依赖，并使用新建的临时模拟器；只清理本次创建的设备。
不自动下载 Xcode/runtime。缺少环境或测试失败会以失败退出，日志位于 build/reports/。

可通过 DEVELOPER_DIR、IOS_SIMULATOR_VERSION、IOS_SIMULATOR_DEVICE、IOS_TEST_APPEARANCE 指定工具链和模拟器。例如：

~~~bash
DEVELOPER_DIR=/Applications/Xcode_16.4.app/Contents/Developer IOS_SIMULATOR_VERSION=18.5 python3 scripts/run_ios_sandbox.py
~~~

现代构建可设置 LANCAM_DEPLOYMENT_TARGET=15.0；该覆盖不修改工程默认的 iOS 13.6，也不修改手机系统。

## CI

工作流见 [.github/workflows](../.github/workflows)：

- 基础 iOS 构建、模拟器测试、Python 脚本和 Linux 真实视频测试。
- 新版 SDK 的浅色/深色和不同布局测试，工具链配置见工作流本身。
- 仓库文档/文件检查，以及经过校验的 Gitleaks 对 Git 历史的扫描。

CI 使用只读仓库权限，不使用 Apple 签名密钥、真实服务器凭据或私人录像。
构建/模拟器报告保留 7 天，下载后可用 Xcode 打开 xcresult。
未签名 App 不能直接安装；对应项目源码及固定原生依赖源码一并保存为构建产物。
正式发行需要另外长期保留对应源代码，不能依赖会过期的 CI 附件。
源码包由 `scripts/package_release_sources.py` 生成，包含对应提交和校验清单；构建后会自动检查 App 隐私清单及原生库 API 变化。

## 验证范围

| 类型 | 验证内容 | 不能代替 |
|---|---|---|
| 单元测试 | 地址/凭据边界、缓存恢复、上传确认、故障后保留、成片合成 | 所有 NAS 实现和真实网络 |
| UI 测试 | 原生设置、导航、旋转、系统深浅色和控件可用性 | 真机镜头、发热、硬件折叠连续性 |
| Linux 测试 | 合成 H.264 上传、幂等、乱序拒绝、真实合并、满盘和日志隐私 | 实际存储硬件及长期运行 |
| 集成测试 | 隔离测试服务上的真实协议与故障注入 | 用户生产服务器 |
| 真机验收 | 录制、完整解码、上传队列、前后台及实际网络恢复 | 未执行的长时间稳定性场景 |

已有 iPhone 7 / iOS 13.6 的基础录像与 Linux、WebDAV、加密 SMB、SFTP 上传验收。保留通过/未验证范围即可，不把视频哈希、精确录制时间、大小、私人签名到期日或原始报告提交仓库。

SFTP 夹具使用 Paramiko 4.0.0，默认仅监听回环地址。先运行其 --help，按测试目标选择临时目录；不要将故障注入夹具作为生产服务器。其它真实服务需单独搭建隔离目录和测试账号。

## USB 测试配置

Debug 构建包含一次性导入 LANCamTestConnection.json 的路径，Release 没有这段代码。
配置仅通过已配对 USB 连接传入；读取后删除导入文件，凭据存入钥匙串。
文件放在本机忽略的 .private/ 或 build/ 下，不要提交或粘贴到 Issue。

deploy_ios_device.py 的 --receiver-config 接受 Linux 接收端的 server_url 和 token；它不是通用的 NAS 配置工具。
WebDAV / SMB / SFTP 优先使用 App 设置页。阿里云盘使用 [官方授权及目录选择](uploads/cloud-drives.md)，不通过 USB 导入云盘令牌。切换目的地前须清空队列。

## 版本与贡献

从 main 创建分支，通过 PR 评审。与某次构建关联的结果以该提交的 CI 为准。
发布步骤见 [releasing.md](releasing.md)，代码约束见 [CONTRIBUTING.md](../CONTRIBUTING.md)。
