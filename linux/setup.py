#!/usr/bin/env python3
"""Create local configuration without modifying any existing recording."""
import argparse
import os
import re
import secrets
import shutil
import sys
from pathlib import Path

base = Path(__file__).resolve().parent
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("storage", help="Dedicated recording directory on your mounted disk")
parser.add_argument("--show-token", action="store_true",
                    help="Explicitly print the token, including when output is redirected")
args = parser.parse_args()
storage = Path(args.storage).expanduser().resolve()
if not re.fullmatch(r"/[A-Za-z0-9_./-]+", str(storage)):
    sys.exit("请使用只含英文字母、数字、下划线、横线的绝对路径，不要带空格")
if storage == Path("/"):
    sys.exit("请指定一个专用子目录")
storage.mkdir(parents=True, exist_ok=True)
if not os.access(storage, os.W_OK):
    sys.exit("当前用户不能写入此目录，请先设置目录权限")
config = base / ".env"
if config.exists():
    sys.exit(".env 已存在，未覆盖。请直接修改现有配置，或运行 docker compose up -d --build")
token = secrets.token_hex(24)
values = {"CAMERA_TOKEN": token, "RECORDING_DIR": str(storage),
          "MAX_STORAGE_GB": "1600", "MIN_FREE_GB": "50", "DELETE_OLDEST": "false",
          "RUN_UID": str(os.getuid()), "RUN_GID": str(os.getgid())}
fd = os.open(config, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
with os.fdopen(fd, "w") as f:
    f.write("\n".join(f"{k}={v}" for k, v in values.items()) + "\n")
disk = shutil.disk_usage(storage)
print(f"录像目录：{storage}\n所在文件系统总空间：{disk.total / 1e9:.1f} GB，可用：{disk.free / 1e9:.1f} GB")
print("请核对以上容量，确认该路径位于你的录像硬盘。")
if sys.stdout.isatty() or args.show_token:
    print(f"手机连接令牌（请勿分享）：{token}")
else:
    print("手机连接令牌已保存到本机 .env；重定向输出不显示令牌。请私下查看配置文件。")
print("Docker 启动：docker compose up -d --build")
print("不用 Docker：安装 ffmpeg 后，运行 python3 run.py")
