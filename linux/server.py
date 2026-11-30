#!/usr/bin/env python3
"""LAN Camera receiver. Python 3.10+ and ffmpeg/ffprobe; no pip dependencies."""
from __future__ import annotations

import argparse
import hashlib
import hmac
import json
import logging
import os
import re
import shutil
import sqlite3
import subprocess
import threading
import time
import uuid
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlsplit

MAX_CHUNK = 16 * 1024 * 1024
MAX_CHUNKS = 4000
ID = r"[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}"
LOGGER = logging.getLogger("lancam.receiver")


class APIError(Exception):
    def __init__(self, status, message):
        self.status, self.message = status, message


def iso_now():
    return datetime.now(timezone.utc).isoformat()


def sync_dir(path):
    descriptor = os.open(path, os.O_RDONLY)
    try:
        os.fsync(descriptor)
    finally:
        os.close(descriptor)


def atomic_json(path, value):
    tmp = path.with_suffix(".tmp")
    with tmp.open("w") as f:
        json.dump(value, f)
        f.flush()
        os.fsync(f.fileno())
    os.replace(tmp, path)


def probe(path):
    command = ["ffprobe", "-v", "error", "-show_entries",
               "stream=codec_name,width,height:format=duration", "-of", "json", str(path)]
    p = subprocess.run(command, capture_output=True, timeout=20, check=False)
    if p.returncode:
        raise APIError(422, "Invalid or unfinished MP4 chunk")
    try:
        value = json.loads(p.stdout)
        video = next(s for s in value["streams"] if s.get("width"))
        duration = float(value["format"]["duration"])
        if video["codec_name"] != "h264" or not 0 < duration <= 15:
            raise ValueError()
        return video, duration
    except (KeyError, ValueError, StopIteration):
        raise APIError(422, "Expected an H.264 video chunk of at most 15 seconds")


class Receiver:
    def __init__(self, root, token, quota=1_600_000_000_000,
                 min_free=50_000_000_000, delete_oldest=False):
        if len(token) < 24:
            raise ValueError("CAMERA_TOKEN must contain at least 24 characters")
        self.root = Path(root).resolve()
        self.token = token
        self.quota = int(quota)
        self.min_free = int(min_free)
        self.delete_oldest = delete_oldest
        self.lock = threading.RLock()
        self.jobs = set()
        self.reserved = 0
        self.incoming = self.root / "incoming"
        self.recordings = self.root / "recordings"
        self.incoming.mkdir(parents=True, exist_ok=True)
        self.recordings.mkdir(parents=True, exist_ok=True)
        self.db = sqlite3.connect(self.root / "index.sqlite3", check_same_thread=False)
        self.db.row_factory = sqlite3.Row
        self.db.execute("PRAGMA journal_mode=WAL")
        self.db.execute("PRAGMA synchronous=FULL")
        self.db.executescript("""
          CREATE TABLE IF NOT EXISTS sessions (
            id TEXT PRIMARY KEY, info TEXT NOT NULL, created TEXT NOT NULL,
            state TEXT NOT NULL DEFAULT 'receiving', next_index INTEGER NOT NULL DEFAULT 0,
            expected INTEGER, filename TEXT, size INTEGER, duration REAL,
            error TEXT, updated REAL NOT NULL);
          CREATE TABLE IF NOT EXISTS chunks (
            session_id TEXT, seq INTEGER, sha TEXT, size INTEGER, duration REAL,
            PRIMARY KEY(session_id, seq));
        """)
        self.db.commit()
        # Interrupted remuxes are retried; committed sources are retained until success.
        with self.lock:
            ids = [r[0] for r in self.db.execute(
                "SELECT id FROM sessions WHERE state='finalizing'")]
            self.db.execute("UPDATE sessions SET state='receiving' WHERE state='finalizing'")
            self.db.commit()
        for sid in ids:
            row = self.session(sid)
            self.finish(sid, row["expected"])

    def session(self, sid):
        with self.lock:
            row = self.db.execute("SELECT * FROM sessions WHERE id=?", (sid,)).fetchone()
            if row is None:
                raise APIError(404, "Unknown session")
            return dict(row)

    def media_bytes(self):
        total = 0
        for base in (self.incoming, self.recordings):
            for path in base.rglob("*"):
                if path.is_file():
                    total += path.stat().st_size
        return total

    def ensure_capacity(self, additional):
        # Caller holds lock. Includes remux and concurrent-write reservations.
        while True:
            used = self.media_bytes()
            free = shutil.disk_usage(self.root).free
            if (used + self.reserved + additional <= self.quota and
                    free - self.reserved - additional >= self.min_free):
                return
            if not self.delete_oldest:
                raise APIError(507, "Storage limit reached; existing recordings are preserved")
            oldest = self.db.execute(
                "SELECT id,filename FROM sessions WHERE state='complete' ORDER BY created LIMIT 1"
            ).fetchone()
            if oldest is None:
                raise APIError(507, "No completed recording can be recycled")
            (self.root / oldest["filename"]).unlink(missing_ok=True)
            self.db.execute("UPDATE sessions SET state='deleted' WHERE id=?", (oldest["id"],))
            self.db.commit()

    def create(self, sid, info):
        if not isinstance(info, dict):
            raise APIError(400, "JSON object required")
        for key in ("width", "height", "fps"):
            v = info.get(key)
            if type(v) is not int or v < 1:
                raise APIError(400, "Positive integer width, height and fps required")
        if max(info["width"], info["height"]) > 1920 or info["fps"] > 30:
            raise APIError(400, "Maximum format is 1080p / 30 fps")
        with self.lock:
            exists = self.db.execute("SELECT id FROM sessions WHERE id=?", (sid,)).fetchone()
            if exists:
                row = self.session(sid)
                if json.loads(row["info"]) != info:
                    raise APIError(409, "Session metadata does not match")
                return row
            self.ensure_capacity(1_000_000)
            (self.incoming / sid).mkdir(exist_ok=True)
            self.db.execute("INSERT INTO sessions(id,info,created,updated) VALUES(?,?,?,?)",
                            (sid, json.dumps(info), iso_now(), time.time()))
            self.db.commit()
            return self.session(sid)

    def upload(self, sid, seq, source, size):
        if not 0 <= seq < MAX_CHUNKS or not 0 < size <= MAX_CHUNK:
            raise APIError(413, "Chunk index or size exceeds limit")
        # Serialize ingestion: bounds disk pressure and makes acknowledged order durable.
        with self.lock:
            row = self.session(sid)
            if row["state"] not in ("receiving", "error"):
                raise APIError(409, "Session is already closed")
            if seq > row["next_index"]:
                raise APIError(409, "Out-of-order chunk")
            directory = self.incoming / sid
            tmp = directory / ("upload-" + uuid.uuid4().hex + ".tmp")
            self.ensure_capacity(size)
            digest = hashlib.sha256()
            try:
                with tmp.open("xb") as f:
                    remaining = size
                    while remaining:
                        data = source.read(min(256 * 1024, remaining))
                        if not data:
                            raise APIError(400, "Incomplete upload; retry the same index")
                        digest.update(data)
                        f.write(data)
                        remaining -= len(data)
                    f.flush()
                    os.fsync(f.fileno())
                sha = digest.hexdigest()
                previous = self.db.execute(
                    "SELECT sha FROM chunks WHERE session_id=? AND seq=?", (sid, seq)
                ).fetchone()
                if previous:
                    if previous["sha"] != sha:
                        raise APIError(409, "Different bytes at an acknowledged index")
                    return {"next_index": row["next_index"], "duplicate": True}
                video, duration = probe(tmp)
                info = json.loads(row["info"])
                if (video["width"], video["height"]) != (info["width"], info["height"]):
                    raise APIError(422, "Chunk dimensions do not match session")
                dest = directory / f"{seq:06d}.mp4"
                os.replace(tmp, dest)
                sync_dir(directory)
                self.db.execute("INSERT INTO chunks VALUES(?,?,?,?,?)",
                                (sid, seq, sha, size, duration))
                self.db.execute("UPDATE sessions SET next_index=?,state='receiving',error=NULL,updated=? WHERE id=?",
                                (seq + 1, time.time(), sid))
                self.db.commit()
                return {"next_index": seq + 1, "duplicate": False}
            finally:
                tmp.unlink(missing_ok=True)

    def finish(self, sid, count):
        if type(count) is not int or not 1 <= count <= MAX_CHUNKS:
            raise APIError(400, "Invalid chunk count")
        with self.lock:
            row = self.session(sid)
            if row["state"] in ("complete", "deleted"):
                return row
            if row["expected"] is not None and row["expected"] != count:
                raise APIError(409, "Finish count does not match previous request")
            if row["next_index"] != count:
                raise APIError(409, "Some chunks have not been acknowledged")
            if sid not in self.jobs:
                self.jobs.add(sid)
                self.db.execute("UPDATE sessions SET state='finalizing',expected=?,error=NULL WHERE id=?", (count, sid))
                self.db.commit()
                threading.Thread(target=self.finalize, args=(sid,), daemon=True).start()
            return self.session(sid)

    def finalize(self, sid):
        reservation = 0
        reserved_ok = False
        tmp = None
        try:
            with self.lock:
                row = self.session(sid)
                directory = self.incoming / sid
                chunks = list(self.db.execute(
                    "SELECT * FROM chunks WHERE session_id=? ORDER BY seq", (sid,)))
                reservation = sum(c["size"] for c in chunks) + 1024 * 1024
                self.ensure_capacity(reservation)
                self.reserved += reservation
                reserved_ok = True
                target = self.recordings / row["created"][:10]
                target.mkdir(parents=True, exist_ok=True)
                output = target / f"{sid}.mp4"
                tmp = target / f"{sid}.partial.mp4"
                playlist = directory / "concat.txt"
                playlist.write_text("".join(f"file '{c['seq']:06d}.mp4'\n" for c in chunks))
            command = ["ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error", "-y",
                       "-f", "concat", "-safe", "1", "-i", str(playlist),
                       "-map", "0:v:0", "-c", "copy", "-movflags", "+faststart", str(tmp)]
            result = subprocess.run(command, capture_output=True, timeout=300)
            if result.returncode != 0:
                raise RuntimeError("FFmpeg could not join chunks; original chunks are retained")
            result = subprocess.run(["ffprobe", "-v", "error", "-show_entries", "format=duration",
                                     "-of", "json", str(tmp)], capture_output=True, timeout=20, check=True)
            duration = float(json.loads(result.stdout)["format"]["duration"])
            expected_duration = sum(c["duration"] for c in chunks)
            if abs(duration - expected_duration) > max(1.0, expected_duration * .02):
                raise RuntimeError("Joined video duration check failed; sources are retained")
            with tmp.open("rb") as f:
                os.fsync(f.fileno())
            with self.lock:
                os.replace(tmp, output)
                sync_dir(target)
                self.db.execute("UPDATE sessions SET state='complete',filename=?,size=?,duration=?,updated=? WHERE id=?",
                                (str(output.relative_to(self.root)), output.stat().st_size,
                                 duration, time.time(), sid))
                self.db.commit()
                shutil.rmtree(directory, ignore_errors=True)
        except Exception as e:
            # Exception messages can contain local paths or subprocess arguments.
            # Keep a useful error category without persisting private details.
            category = type(e).__name__
            LOGGER.error("finalize_failed error_type=%s", category)
            with self.lock:
                self.db.execute("UPDATE sessions SET state='error',error=? WHERE id=?",
                                (f"Finalization failed ({category}); original chunks are retained", sid))
                self.db.commit()
        finally:
            if tmp:
                tmp.unlink(missing_ok=True)
            with self.lock:
                # No reservation was added if the capacity check failed.
                if reserved_ok:
                    self.reserved -= reservation
                self.jobs.discard(sid)

    def status(self):
        with self.lock:
            disk = shutil.disk_usage(self.root)
            return {"service": "LANCam", "protocol": 1, "time": iso_now(),
                    "disk_total_bytes": disk.total, "disk_free_bytes": disk.free,
                    "recording_bytes": self.media_bytes(), "quota_bytes": self.quota,
                    "min_free_bytes": self.min_free, "delete_oldest": self.delete_oldest,
                    "pending_sessions": self.db.execute(
                        "SELECT COUNT(*) FROM sessions WHERE state IN ('receiving','finalizing','error')"
                    ).fetchone()[0]}


class Handler(BaseHTTPRequestHandler):
    server_version = "LANCam/1"
    protocol_version = "HTTP/1.1"

    def log_message(self, format, *args):
        # Never log headers, URLs with credentials, or request bodies.
        pass

    @property
    def app(self):
        return self.server.app

    def respond(self, status, value):
        # Do not log client IPs, paths, IDs, headers, bodies or raw exceptions.
        if status >= 400:
            LOGGER.warning("request_failed status=%d", status)
        else:
            LOGGER.debug("request_completed status=%d", status)
        data = json.dumps(value, ensure_ascii=False).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("Connection", "close")
        self.end_headers()
        self.wfile.write(data)
        self.close_connection = True

    def body_length(self, maximum):
        if self.headers.get("Transfer-Encoding"):
            raise APIError(400, "Send a Content-Length, not HTTP chunked encoding")
        try:
            value = int(self.headers.get("Content-Length", "0"))
        except ValueError:
            raise APIError(400, "Invalid Content-Length")
        if not 0 < value <= maximum:
            raise APIError(413, "Request size exceeds limit")
        return value

    def read_json(self):
        count = self.body_length(8192)
        try:
            value = json.loads(self.rfile.read(count))
            if not isinstance(value, dict):
                raise ValueError()
            return value
        except (ValueError, UnicodeDecodeError):
            raise APIError(400, "Invalid JSON object")

    def route(self):
        self.connection.settimeout(30)
        token = self.headers.get("Authorization", "")
        if not hmac.compare_digest(token, "Bearer " + self.app.token):
            raise APIError(401, "Token missing or invalid")
        path = urlsplit(self.path).path
        if path == "/api/status" and self.command == "GET":
            return 200, self.app.status()
        if path == "/api/recordings" and self.command == "GET":
            with self.app.lock:
                rows = self.app.db.execute(
                    "SELECT id,created,state,filename,size,duration,error FROM sessions ORDER BY created DESC LIMIT 100"
                ).fetchall()
                return 200, {"recordings": [dict(r) for r in rows]}
        match = re.fullmatch(rf"/api/sessions/({ID})(?:/(chunks/(\d+)|finish))?", path)
        if not match:
            raise APIError(404, "Unknown endpoint")
        sid, action, index = match.groups()
        if action is None and self.command == "PUT":
            return 200, self.app.create(sid, self.read_json())
        if action is None and self.command == "GET":
            return 200, self.app.session(sid)
        if index is not None and self.command == "PUT":
            return 200, self.app.upload(sid, int(index), self.rfile, self.body_length(MAX_CHUNK))
        if action == "finish" and self.command == "POST":
            return 202, self.app.finish(sid, self.read_json().get("count"))
        raise APIError(405, "Method not allowed")

    def handle_request(self):
        try:
            status, value = self.route()
            self.respond(status, value)
        except APIError as e:
            self.respond(e.status, {"error": e.message})
        except (BrokenPipeError, ConnectionResetError, TimeoutError):
            self.close_connection = True
        except Exception:
            LOGGER.error("request_internal_error")
            self.respond(500, {"error": "Receiver error; uploaded source files are retained"})

    do_GET = handle_request
    do_PUT = handle_request
    do_POST = handle_request


class ReceiverHTTPServer(ThreadingHTTPServer):
    def handle_error(self, request, client_address):
        # The standard server prints a traceback and the client's address.
        LOGGER.error("request_connection_error")


def make_server(app, host="0.0.0.0", port=8080):
    httpd = ReceiverHTTPServer((host, port), Handler)
    httpd.app = app
    httpd.daemon_threads = True
    return httpd


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--storage", default=os.environ.get("STORAGE_ROOT", "/data"))
    parser.add_argument("--host", default="0.0.0.0")
    parser.add_argument("--port", type=int, default=8080)
    parser.add_argument("--log-level", choices=("DEBUG", "INFO", "WARNING", "ERROR"),
                        default="INFO", help="Local diagnostics; never includes request contents")
    args = parser.parse_args()
    logging.basicConfig(level=args.log_level,
                        format="%(asctime)s %(levelname)s %(name)s %(message)s")
    for binary in ("ffmpeg", "ffprobe"):
        if not shutil.which(binary):
            parser.error(f"Install {binary} before starting the receiver")
    app = Receiver(args.storage, os.environ.get("CAMERA_TOKEN", ""),
                   quota=float(os.environ.get("MAX_STORAGE_GB", "1600")) * 1e9,
                   min_free=float(os.environ.get("MIN_FREE_GB", "50")) * 1e9,
                   delete_oldest=os.environ.get("DELETE_OLDEST", "false").lower() == "true")
    LOGGER.info("receiver_started port=%d", args.port)
    make_server(app, args.host, args.port).serve_forever()


if __name__ == "__main__":
    main()
