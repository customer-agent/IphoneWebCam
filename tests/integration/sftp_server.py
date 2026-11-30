"""Isolated SFTP acceptance fixture; no shell, OS accounts, or system SSH changes.

Requires paramiko==4.0.0. Creates private credentials and a host key below --root.
Default bind is loopback; use a LAN address only for an explicitly paired phone.
"""
import argparse
import base64
import errno
import hashlib
import hmac
import json
import os
from pathlib import Path
import secrets
import socket
import threading
import time
import paramiko

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--root", type=Path, required=True)
parser.add_argument("--bind", default="127.0.0.1")
parser.add_argument("--port", type=int, default=2222)
args = parser.parse_args()
base = args.root.resolve()
base.mkdir(parents=True, exist_ok=True, mode=0o700)
base.chmod(0o700)
root = base / "files"
(root / "video" / "录像").mkdir(parents=True, exist_ok=True)
key_path = base / "host-key.pem"
if not key_path.exists():
    paramiko.RSAKey.generate(3072).write_private_key_file(str(key_path))
key_path.chmod(0o600)
key = paramiko.RSAKey.from_private_key_file(str(key_path))
fingerprint = "SHA256:" + base64.b64encode(hashlib.sha256(key.asbytes()).digest()).decode().rstrip("=")
config_path = base / "connection.json"
if config_path.exists():
    config = json.loads(config_path.read_text())
else:
    config = {"destination": "sftp", "server_url": f"sftp://{args.bind}:{args.port}/video/录像/",
              "username": "lancam-test", "password": secrets.token_urlsafe(32), "host_key_sha256": fingerprint}
    config_path.write_text(json.dumps(config, ensure_ascii=True))
config_path.chmod(0o600)
assert config["host_key_sha256"] == fingerprint
lock = threading.Lock()


def event(kind):
    with lock, (base / "events.jsonl").open("a") as stream:
        stream.write(json.dumps({"event": kind, "time": time.time()}) + "\n")


def fault(name, consume=False):
    with lock:
        path = base / "fault.json"
        value = json.loads(path.read_text()) if path.exists() else {}
        enabled = value.get(name, False)
        if enabled and consume:
            value[name] = False
            path.write_text(json.dumps(value))
        return enabled


class Account(paramiko.ServerInterface):
    def get_allowed_auths(self, username):
        return "password"

    def check_auth_password(self, username, password):
        accepted = hmac.compare_digest(username, config["username"]) and hmac.compare_digest(password, config["password"])
        event("auth_success" if accepted else "auth_failure")
        return paramiko.AUTH_SUCCESSFUL if accepted else paramiko.AUTH_FAILED

    def check_channel_request(self, kind, chanid):
        return paramiko.OPEN_SUCCEEDED if kind == "session" else paramiko.OPEN_FAILED_ADMINISTRATIVELY_PROHIBITED


class Handle(paramiko.SFTPHandle):
    def __init__(self, flags, transport):
        super().__init__(flags)
        self.transport = transport

    def stat(self):
        try:
            return paramiko.SFTPAttributes.from_stat(os.fstat((getattr(self, "readfile", None) or self.writefile).fileno()))
        except OSError as error:
            return paramiko.SFTPServer.convert_errno(error.errno)

    def write(self, offset, data):
        if fault("drop_next_write", consume=True):
            event("injected_connection_loss")
            self.transport.close()
            return paramiko.SFTP_FAILURE
        if fault("storage_full"):
            return 14  # SSH_FX_NO_SPACE_ON_FILESYSTEM
        return super().write(offset, data)


class Files(paramiko.SFTPServerInterface):
    def __init__(self, server, *values, **kwargs):
        super().__init__(server, *values, **kwargs)
        self.account = server

    def local(self, path):
        value = (root / path.lstrip("/")).resolve()
        try:
            value.relative_to(root)
        except ValueError:
            raise OSError(errno.EACCES, "Outside fixture root")
        return value

    def stat(self, path):
        try:
            return paramiko.SFTPAttributes.from_stat(self.local(path).stat())
        except OSError as error:
            return paramiko.SFTPServer.convert_errno(error.errno)

    lstat = stat

    def open(self, path, flags, attr):
        try:
            descriptor = os.open(self.local(path), flags, 0o600)
            handle = Handle(flags, self.account.transport)
            if flags & os.O_RDWR:
                handle.readfile = handle.writefile = os.fdopen(descriptor, "r+b", buffering=0)
            elif flags & os.O_WRONLY:
                handle.writefile = os.fdopen(descriptor, "wb", buffering=0)
            else:
                handle.readfile = os.fdopen(descriptor, "rb", buffering=0)
            return handle
        except OSError as error:
            return paramiko.SFTPServer.convert_errno(error.errno)

    def remove(self, path):
        try:
            self.local(path).unlink()
            return paramiko.SFTP_OK
        except OSError as error:
            return paramiko.SFTPServer.convert_errno(error.errno)

    def rename(self, oldpath, newpath):
        try:
            source, destination = self.local(oldpath), self.local(newpath)
            # Atomic no-replace publication for this single-filesystem fixture.
            os.link(source, destination)
            source.unlink()
            return paramiko.SFTP_OK
        except FileExistsError:
            return 11  # SSH_FX_FILE_ALREADY_EXISTS
        except OSError as error:
            return paramiko.SFTPServer.convert_errno(error.errno)


def serve(client):
    transport = paramiko.Transport(client)
    account = Account()
    account.transport = transport
    transport.add_server_key(key)
    transport.set_subsystem_handler("sftp", paramiko.SFTPServer, Files)
    try:
        transport.start_server(server=account)
        while transport.is_active():
            time.sleep(0.1)
    except (EOFError, OSError, paramiko.SSHException):
        pass
    finally:
        transport.close()


listener = socket.socket()
listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
listener.bind((args.bind, args.port))
listener.listen(8)
event("server_ready")
print("SFTP fixture ready; credentials saved privately", flush=True)
while True:
    client, _ = listener.accept()
    threading.Thread(target=serve, args=(client,), daemon=True).start()
