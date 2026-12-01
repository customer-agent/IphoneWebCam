#!/usr/bin/env python3
import os
import sys
from pathlib import Path

base = Path(__file__).resolve().parent
config = base / ".env"
if not config.exists():
    sys.exit("请先运行 python3 setup.py /实际录像目录")
env = dict(os.environ)
for line in config.read_text().splitlines():
    if line and not line.startswith("#"):
        key, value = line.split("=", 1)
        env[key] = value
os.execve(sys.executable, [sys.executable, str(base / "server.py"),
                          "--storage", env["RECORDING_DIR"]] + sys.argv[1:], env)
