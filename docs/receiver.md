# Linux 接收端（可选）

先将仓库克隆或下载到 Linux，在仓库根目录进入 `linux`。下面的 `/mnt/video-disk/lancam` 是占位示例，请换成**实际的 2TB 磁盘挂载路径下的专用目录**，不要照抄成系统盘路径。

```bash
cd linux
python3 setup.py /mnt/video-disk/lancam
```

脚本会创建配置并显示保存目录和文件系统真实容量；交互终端会显示一次手机令牌，重定向输出时隐藏令牌。核对容量，确认用的是录像硬盘。令牌保存在本目录 `.env` 中，文件权限为 600；再次运行脚本不会覆盖现有配置。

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

## 找到和保存录像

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

## 协议

Linux 接收端模式的每个请求使用 `Authorization: Bearer <CAMERA_TOKEN>`，令牌不放在 URL 中。接收端不依赖本项目提供的云服务。

| API | 用途 |
|---|---|
| `GET /api/status` | 连接测试、真实磁盘信息 |
| `PUT /api/sessions/{uuid}` | 幂等创建录像文件会话 |
| `PUT /api/sessions/{uuid}/chunks/{序号}` | 按序上传独立可解码的 H.264 MP4；从 0 开始 |
| `POST /api/sessions/{uuid}/finish` | 请求合并，JSON 为 `{"count": 分片总数}` |
| `GET /api/sessions/{uuid}` | 查询接收、合并与完成状态 |
| `GET /api/recordings` | 最近 100 个会话及文件路径 |

手机的 `AVAssetWriter` 每约 2 秒结束一个短 MP4；在完成回调前不上传该文件。接收端使用 FFprobe 检查格式，按序持久化并确认，最终用 FFmpeg 无重编码合并。此方案不把多个普通 MP4 直接按字节拼接。


日志策略见 [logging.md](logging.md)。
