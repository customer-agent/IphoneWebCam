# LAN Camera：旧款 iPhone → NAS / Linux 录像

这是一个 **iOS 原生 Swift 录像 App 的开发版本**。手机采集后置摄像头视频，可选择直接上传完整 MP4 到 WebDAV / NAS、SMB 共享或 SFTP 目录，或使用配套 Linux 接收端合并视频片段。可以控制实际曝光补偿、镜头对焦、帧率和定时录停。

**SFTP / SSH：** 填写 SFTP 目录、账号和密码，首次连接核对服务器指纹。密码在主机身份验证后发送，设置和验证范围见 [SFTP.md](SFTP.md)。

**SMB / 电脑共享：** 选择“SMB / 电脑共享”，填写共享地址、账号和密码；支持 SMB 2/3 签名和可选的 SMB 3 加密。无需专用 Linux 接收端，设置及验证范围见 [SMB.md](SMB.md)。

**直接连接 NAS：** 在“设置 → 上传位置”选择“WebDAV / NAS”，填写已有目录地址、用户名和密码，测试通过后即可录像。WebDAV 模式无需部署本项目的 Linux 接收端。每约 1 分钟生成一个完整 MP4；停止时也会上传最后的短视频。设置方法和兼容范围见 [WEBDAV.md](WEBDAV.md)。

**编译与测试：** 仓库包含 macOS/Xcode 自动构建、34 个 iOS 单元测试、6 个模拟器 UI 测试及 9 个 Linux 接收端测试。实际运行结果见 [VALIDATION.json](VALIDATION.json) 和 [Actions](https://github.com/customer-agent/IphoneWebCam/actions)。执行方式与测试范围见 [IOS-TESTING.md](IOS-TESTING.md)。

**2026-11-28 实测结果：** [GitHub Actions 运行 #7](https://github.com/customer-agent/IphoneWebCam/actions/runs/46101672238) 全部通过：11 个 iOS 单元测试、2 个 UI 测试、9 个 Linux 接收端测试、5 个部署/沙盒脚本测试，共 27 项。验证提交为 `afdc6fef00dee8b40354f8288f5abc5d2bcde4ac`。

**安装与真机状态：** 已在 iPhone 7 / iOS 13.6 上完成签名安装、启动和实际录像上传，没有升级手机系统。接收端短暂离线时，手机保留片段，恢复后自动补传、合并并清空缓存。测试接收端运行在 Mac；正式 Linux 主机和长时间运行尚未验收。

[主干 `main`](https://github.com/customer-agent/IphoneWebCam/tree/main) 保存已合入的代码；后续变更通过独立开发分支和 PR 管理。本轮真机验证记录见 [PR #1](https://github.com/customer-agent/IphoneWebCam/pull/1)。获取主干源码：

```bash
git clone --branch main https://github.com/customer-agent/IphoneWebCam.git
cd IphoneWebCam
```

本工程支持 **iPhone 7 / 7 Plus、iOS 13.6 及以上** 的兼容实现，已完成 iPhone 7 / iOS 13.6 的基础真机验收。其他型号仍需按实际相机能力验证。

## Base44 项目

已创建 **[SentinelStream（Base44 编辑器）](https://app.base44.com/apps/6a9fac3c53416a95dda8d088/editor/preview)**，原始需求已提交给 Base44 构建器。

Base44 项目尚未验证页面、录像或上传实现，也未接入本仓库的原生工程。其后续调整可在编辑器中进行。

**本仓库中的原生手机端和 Linux 服务是一套独立配套实现，不依赖 Base44 后端，录像数据不会上传到 Base44。** Base44 的手机使用/应用商店封装能力参见[官方说明](https://docs.base44.com/Building-your-app/Mobile-experience)；网页或网页封装本身不能保证提供这里需要的硬件控制能力。

## 已实现的功能与边界

| 项目 | 本工程的行为 |
|---|---|
| 摄像头权限 | 首次使用请求后置摄像头权限，不请求麦克风权限 |
| 实时性 | Linux 模式约每 2 秒上传片段；WebDAV / SMB / SFTP 模式在约 1 分钟的文件完成后上传；不是 RTSP/WebRTC 直播 |
| 画面明暗 | −2～+2 EV 曝光补偿，实际值按设备范围限制，作用于保存的画面 |
| 对焦 | 连续自动对焦，或 0～1 手动镜头位置；不是以米为单位的焦距 |
| 帧率 | 10 / 15 / 24 / 30 fps，启动时检查硬件是否支持 |
| 分辨率 | 720p / 1080p，固定竖屏、后置广角摄像头 |
| 码率 | 目标 1～8 Mbps，实际码率由编码器和画面决定 |
| 录制/休息 | 录制 1～120 分钟，休息 0～120 分钟；休息为 0 时持续录像 |
| 文件时长 | Linux：约 1 / 5 / 10 / 30 / 60 分钟；WebDAV / SMB / SFTP 固定约 1 分钟；停止时保存最后的短文件 |
| 断网 | 保留待传片段，1～30 秒退避重试；已确认的分片不重复保存 |
| 手机缓存 | 达到约 250 MiB 或剩余空间不足 256 MiB 时停录；WebDAV / SMB / SFTP 合成期间会额外占用一个成片大小的空间，已完成片段保留至远端确认 |
| 接收端满盘 | WebDAV 返回 507、SMB / SFTP 返回空间或配额不足时停录并保留缓存，不删除 NAS 旧录像；Linux 可在服务器显式启用循环覆盖 |
| 音频 | 当前版本无音频 |
| 参数生效 | 先停录、修改参数、再启动；录制期间不能修改 |
| 后台/锁屏 | 会停止录像，回到前台后手动重新开始；不承诺后台录像 |

手机在录像和定时休息期间保持常亮，休息时相机会关闭但补传继续。系统中断、来电等可能导致停录。系统温度到达 critical 时停止录像。应用被强杀/断电时，最后一个尚未封装完成的小片段可能丢失；再次打开会恢复已完成的本地片段。**不能据此保证全天候无丢帧或无人值守长期运行，需先做真机长时间验证。**

**原生界面改造：** 已换为 UIKit 控件；iPhone 7 / iOS 13.6 上新增的 37.1 秒录像完整上传、解码无错误，手机缓存与接收端队列清空，用户确认深色文字和导航栏清楚。新界面验收见 [NATIVE-UI-VALIDATION.json](NATIVE-UI-VALIDATION.json)，深浅色、系统材质及宽窄屏边界见 [NATIVE-UI.md](NATIVE-UI.md)。Xcode 27.2 的现代安装包最低为 iOS 15；保留 iOS 13.6 需要独立构建。下述旧真机记录对应 `VALIDATION.json` 的原验证提交。

## iOS 13.6 兼容适配（2026-11-28）

- 采用 UIKit 应用生命周期，由 App delegate 持有相机、上传对象，由 scene 创建 UIKit 系统控件界面，避免调整布局时重复创建相机对象。
- iOS 13.6 使用原生标签页；iOS 14+ 在宽屏使用系统分栏。界面支持系统深浅色、横竖屏和窗口缩放；使用启动 Storyboard。
- 上传使用 URLSession completion 接口桥接 async，保留取消、确认后删除和断网重试语义。
- Swift 并发兼容运行库随应用打包；最低部署版本为 13.6。
- 已完成 iOS 13.6 真机签名安装、H.264 编码、局域网上传和接收端离线补传验证；详细范围与限制见 `IOS-TESTING.md`。
- CI 额外保留 `LANCam-unsigned.zip`，它必须在本机签名后才可安装，不能直接当作 IPA 使用。

## 1. 在 Linux 启动接收服务

先将仓库克隆或下载到 Linux，在仓库根目录进入 `linux`。下面的 `/mnt/video-disk/lancam` 是占位示例，请换成**实际的 2TB 磁盘挂载路径下的专用目录**，不要照抄成系统盘路径。

```bash
cd linux
python3 setup.py /mnt/video-disk/lancam
```

脚本会创建配置并打印：保存目录、所在文件系统的真实容量、手机连接令牌。核对容量，确认用的是录像硬盘。令牌保存在本目录 `.env` 中，文件权限为 600；再次运行脚本不会覆盖现有配置。

已安装 Docker Engine 和 Compose 的主机：

```bash
docker compose up -d --build
docker compose logs --tail=50
```

服务监听 8080 端口，容器默认随主机重启恢复，录像通过目录挂载保存在硬盘上。**需要确保该硬盘在主机启动时先正常挂载，再启动容器。**

不用 Docker 的 Debian/Ubuntu 示例：

```bash
sudo apt-get update
sudo apt-get install -y python3 ffmpeg
python3 run.py
```

直接运行需要 Python 3.10+、`ffmpeg`、`ffprobe`，无 pip 依赖。`run.py` 在前台运行，终端退出后服务可能停止；长期运行可使用 Docker 的重启策略，或自行配置 systemd。

手机和 Linux 连同一个局域网。用 `hostname -I` 查看 Linux 的局域网 IP，例如 `192.168.1.10`，手机端填写 `http://192.168.1.10:8080`。防火墙需允许手机所在网段访问 TCP 8080；不要将该端口做公网映射。HTTP 在局域网明文传输，需要加密时可在接收端前配置带可信证书的 HTTPS 反向代理，App 不会忽略无效证书。

## 2. 在 iPhone 安装原生 App

1. 准备一台 Mac，安装 Xcode，并在 Xcode 中添加你的 Apple 账号。iOS 13.6 真机的设备支持与应用最低系统版本是两件事；新版 Xcode 可能缺少旧系统设备支持，详见 `IOS-TESTING.md`。
2. 在 Mac 克隆或下载本仓库，在仓库根目录运行 `python3 scripts/prepare_native_dependencies.py` 准备固定版本依赖，再双击 `ios/LANCam.xcodeproj`。
3. 选择 `LANCam` target → `Signing & Capabilities`，勾选自动签名，在 `Team` 中选择你的账号。
4. 把 Bundle Identifier 从 `com.example.LANCam` 改成你的唯一标识，例如 `com.yourname.LANCam`。
5. 用 USB 连接 iPhone，在手机上信任此 Mac，在 Xcode 顶部选择这台手机，点击 Run。
6. 根据 Xcode 和手机提示完成设备信任/签名设置。个人开发签名有有效期限制；长期使用需要管理签名续期。这里不包含你的签名证书、描述文件或已签名安装包。
7. 打开 App，在设置中选择 SFTP / SSH 并按 [SFTP.md](SFTP.md) 填写目录、账号并核对主机指纹；或选择 SMB / 电脑共享并按 [SMB.md](SMB.md) 配置；或选择 WebDAV / NAS 并按 [WEBDAV.md](WEBDAV.md) 填写目录和账号；或选择 Linux 接收端，填写地址与 `setup.py` 打印的令牌。点“保存设置并测试连接”，允许局域网访问。
8. 设好画面参数和录停计划，点“开始录像并上传”，允许摄像头访问。

在 Mac 上也可先做不签名的编译检查：

```bash
python3 scripts/prepare_native_dependencies.py
xcodebuild -project ios/LANCam.xcodeproj -scheme LANCam \
  -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
```

命令只检查构建，不能替代签名安装或真机摄像头测试。

## 3. 推荐先用的参数

| 参数 | 初始值 |
|---|---|
| 分辨率 / 帧率 | 720p / 15 fps |
| 目标码率 | 2 Mbps |
| 曝光补偿 | 0 EV，画面太暗时试 +0.5 EV |
| 对焦 | 连续自动对焦；固定机位可停录后改手动 |
| 录制 / 休息 | 默认 25 分钟 / 5 分钟；需要连续录制时把休息设为 0 |
| 单个文件 | 5 分钟 |

按 2 Mbps 恒定码率估算：连续录像约 21.6 GB/天；25 分钟录、5 分钟休息约 18 GB/天。实际占用取决于编码器、画面和额外开销。按 1600 GB 录像额度粗略估算，分别约 74 天和 89 天，不能把这个估算当作实际保留时长承诺。

旧手机建议接可靠电源、保持散热、降低屏幕亮度，并关注 App 显示的未编码帧数。这里的屏幕亮度与录像画面的曝光补偿是两个独立参数。

## 4. 找到和保存录像

实际保存目录如下：

```text
你的专用录像目录/
  recordings/2026-09-08/会话UUID.mp4
  incoming/会话UUID/000000.mp4
  index.sqlite3
```

- `recordings`：已完成合并的 MP4，按**服务器 UTC 日期**分目录。
- `incoming`：尚在录制/上传/合并的完整小片段；最终文件尚未生成时，已收到的数据在这里。
- `index.sqlite3`：上传确认、文件索引等元数据，不要在服务运行时删除。

用 Linux 文件管理器或 SFTP 取走完成的录像。当前版本没有网页回放界面、远程云控制或推送告警。

在 `linux/.env` 修改存储策略后，运行 `docker compose up -d` 重新创建配置已变化的容器：

```dotenv
MAX_STORAGE_GB=1600
MIN_FREE_GB=50
DELETE_OLDEST=false
```

数值按十进制 GB 计算，额度包含正在接收、合并和已完成的视频。默认达到任一空间限制时拒绝新上传；临时合并还需要一个输出文件大小的额外空间。**只有将 `DELETE_OLDEST` 显式改为 `true`，接收端才会删除最旧的已完成录像以腾空间；该删除不可撤销。**

未完成的录像不会被自动删除。若手机已丢失或应用已卸载，遗留 `incoming` 需要人工检查与整理；不应在手机仍在补传时修改它。

## 5. 真机验收步骤

1. 先设“录制 1 分钟、休息 1 分钟、文件 1 分钟”，运行 3～4 分钟，确认预览、录停倒计时与实际相机开关一致。
2. 在 Linux 的 `recordings` 中播放 MP4，确认尺寸、画面和文件时长；停止后等待手机“待完成文件”归零。
3. 停录，分别修改曝光、对焦、帧率，再启动，确认**保存的文件**有实际变化。
4. 暂时断开手机 Wi-Fi 十几秒，确认缓存增加；恢复 Wi-Fi 后确认补传并最终清空。
5. 锁屏再解锁，确认应用提示停录；手动重新开始。
6. 再用正式设置运行数小时，观察发热、掉帧、磁盘增长和 Wi-Fi 稳定性。连接其他录制软件、系统中断或硬件编码器限制可能影响连续性。

## 测试记录

GitHub Actions 的 Linux 任务执行 `python3 -m unittest discover -s linux -v`，9 项通过：

- HTTP 鉴权与请求路由、越界路径拒绝。
- 真实 H.264 上传、两个 1 秒片段合并后为 2 秒、20 帧的 MP4。
- 重复上传幂等、同一分片序号不同内容拒绝。
- 乱序分片、缺片结束请求、元数据变更拒绝。
- 截断上传与无效媒体不确认、不推进序号。
- 服务重启后保留上传确认并继续完成合并。
- 默认满盘策略保留旧录像。
- 显式开启覆盖后才回收最旧完成文件。
- 合并失败保留源分片。

构建、模拟器与真机测试记录见 [VALIDATION.json](VALIDATION.json)。本次最终保存 30 个 MP4，共 224,135,269 字节，全部通过完整解码检查，手机缓存和接收端队列清零。**尚未验证正式 Linux 主机、2 TB 容量和长时间运行可靠性。**

## 协议与实现文件

Linux 接收端模式的每个请求使用 `Authorization: Bearer <CAMERA_TOKEN>`，令牌不放在 URL 中。Linux 只需要信任手机，接收端没有依赖 Base44 的云函数。

| API | 用途 |
|---|---|
| `GET /api/status` | 连接测试、真实磁盘信息 |
| `PUT /api/sessions/{uuid}` | 幂等创建录像文件会话 |
| `PUT /api/sessions/{uuid}/chunks/{序号}` | 按序上传独立可解码的 H.264 MP4；从 0 开始 |
| `POST /api/sessions/{uuid}/finish` | 请求合并，JSON 为 `{"count": 分片总数}` |
| `GET /api/sessions/{uuid}` | 查询接收、合并与完成状态 |
| `GET /api/recordings` | 最近 100 个会话及文件路径 |

手机的 `AVAssetWriter` 每约 2 秒结束一个短 MP4；在完成回调前不上传该文件。接收端使用 FFprobe 检查格式，按序持久化并确认，最终用 FFmpeg 无重编码合并。此方案不把多个普通 MP4 直接按字节拼接。

WebDAV 模式使用 `MovieAssembler.swift` 在手机上用 AVFoundation 无重编码合成为 MP4；`WebDAV.swift` 负责临时文件上传、大小核对和不覆盖重命名。密码仅保存在钥匙串，未确认的视频不会从手机删除。

主要源文件：`CameraEngine.swift` 负责采集、相机参数与录停；`Uploader.swift` 负责确认、重试和合并状态；`Models.swift` 负责参数、钥匙串和本地缓存；`linux/server.py` 负责接收、容量保护和合并。

参考：[Apple AVCaptureDevice](https://developer.apple.com/documentation/avfoundation/avcapturedevice)、[Apple AVAssetWriter](https://developer.apple.com/documentation/avfoundation/avassetwriter)、[iOS 后台相机不可用错误](https://developer.apple.com/documentation/avfoundation/averror-swift.struct/code/deviceisnotavailableinbackground)。
