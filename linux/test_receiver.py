"""Meaningful protocol and real H.264 remux tests; python3 -m unittest -v."""
import io
import json
import subprocess
import tempfile
import threading
import time
import unittest
import urllib.error
import urllib.request
import uuid
from pathlib import Path
from server import Receiver, APIError, make_server

TOKEN = "test-only-token-01234567890123456789"
INFO = {"width": 128, "height": 96, "fps": 10, "audio": False}


class ReceiverTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.samples = tempfile.TemporaryDirectory()
        cls.videos = []
        for color in ("blue", "red"):
            file = Path(cls.samples.name) / (color + ".mp4")
            subprocess.run(["ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error",
                            "-f", "lavfi", "-i", f"color=c={color}:s=128x96:r=10:d=1",
                            "-c:v", "libx264", "-pix_fmt", "yuv420p", str(file)], check=True)
            cls.videos.append(file.read_bytes())

    @classmethod
    def tearDownClass(cls):
        cls.samples.cleanup()

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.app = Receiver(self.temp.name, TOKEN, quota=100_000_000, min_free=0)
        self.sid = str(uuid.uuid4())

    def tearDown(self):
        deadline = time.monotonic() + 10
        while self.app.jobs and time.monotonic() < deadline:
            time.sleep(.02)
        self.app.db.close()
        self.temp.cleanup()

    def put(self, index=0, video=0):
        data = self.videos[video]
        return self.app.upload(self.sid, index, io.BytesIO(data), len(data))

    def expect_status(self, status, fn):
        with self.assertRaises(APIError) as error:
            fn()
        self.assertEqual(error.exception.status, status)

    def finalize(self, count):
        self.app.finish(self.sid, count)
        deadline = time.monotonic() + 10
        while self.app.session(self.sid)["state"] == "finalizing" and time.monotonic() < deadline:
            time.sleep(.02)
        result = self.app.session(self.sid)
        self.assertEqual(result["state"], "complete", result)
        return result

    def test_idempotent_ack_and_conflicting_retry(self):
        self.app.create(self.sid, INFO)
        self.assertEqual(self.put()["next_index"], 1)
        self.assertTrue(self.put()["duplicate"])
        self.expect_status(409, lambda: self.put(video=1))
        self.assertEqual(self.app.session(self.sid)["next_index"], 1)

    def test_reject_gaps_missing_chunks_and_metadata_changes(self):
        self.app.create(self.sid, INFO)
        self.expect_status(409, lambda: self.put(index=1))
        self.expect_status(409, lambda: self.app.finish(self.sid, 1))
        self.expect_status(409, lambda: self.app.create(self.sid, dict(INFO, fps=15)))

    def test_truncated_and_invalid_media_not_acknowledged(self):
        self.app.create(self.sid, INFO)
        self.expect_status(400, lambda: self.app.upload(self.sid, 0, io.BytesIO(b"x"), 100))
        self.expect_status(422, lambda: self.app.upload(self.sid, 0, io.BytesIO(b"not video"), 9))
        self.assertEqual(self.app.session(self.sid)["next_index"], 0)
        self.assertEqual(list((self.app.incoming / self.sid).iterdir()), [])

    def test_real_mp4_join_frame_count_and_source_cleanup(self):
        self.app.create(self.sid, INFO)
        self.put(0, 0)
        self.put(1, 1)
        result = self.finalize(2)
        output = self.app.root / result["filename"]
        probe = subprocess.run(["ffprobe", "-v", "error", "-count_frames", "-select_streams", "v:0",
                                "-show_entries", "stream=nb_read_frames", "-of", "json", str(output)],
                               check=True, capture_output=True)
        self.assertEqual(json.loads(probe.stdout)["streams"][0]["nb_read_frames"], "20")
        self.assertAlmostEqual(result["duration"], 2.0, places=2)
        self.assertFalse((self.app.incoming / self.sid).exists())
        self.assertEqual(self.app.finish(self.sid, 2)["state"], "complete")

    def test_restart_preserves_ack_and_allows_finalize(self):
        self.app.create(self.sid, INFO)
        self.put()
        self.app.db.close()
        self.app = Receiver(self.temp.name, TOKEN, quota=100_000_000, min_free=0)
        self.assertTrue(self.put()["duplicate"])
        self.finalize(1)

    def test_default_full_disk_preserves_existing_recording(self):
        self.app.create(self.sid, INFO)
        self.put()
        result = self.finalize(1)
        self.app.quota = self.app.media_bytes()
        self.expect_status(507, lambda: self.app.create(str(uuid.uuid4()), INFO))
        self.assertTrue((self.app.root / result["filename"]).exists())
        self.assertEqual(self.app.session(self.sid)["state"], "complete")

    def test_recycling_requires_explicit_configuration(self):
        self.app.create(self.sid, INFO)
        self.put()
        result = self.finalize(1)
        self.app.delete_oldest = True
        self.app.quota = 1_000_000
        self.app.create(str(uuid.uuid4()), INFO)
        self.assertFalse((self.app.root / result["filename"]).exists())
        self.assertEqual(self.app.session(self.sid)["state"], "deleted")

    def test_remux_failure_preserves_source(self):
        self.app.create(self.sid, INFO)
        self.put()
        (self.app.incoming / self.sid / "000000.mp4").write_bytes(b"damaged after upload")
        self.app.finish(self.sid, 1)
        deadline = time.monotonic() + 10
        while self.app.jobs and time.monotonic() < deadline:
            time.sleep(.02)
        self.assertEqual(self.app.session(self.sid)["state"], "error")
        self.assertTrue((self.app.incoming / self.sid / "000000.mp4").exists())
        self.assertEqual(self.app.reserved, 0)

    def test_http_auth_routes_and_upload(self):
        httpd = make_server(self.app, "127.0.0.1", 0)
        thread = threading.Thread(target=httpd.serve_forever, daemon=True)
        thread.start()
        base = f"http://127.0.0.1:{httpd.server_port}"
        def call(path, method="GET", data=None, auth=True):
            headers = {"Authorization": "Bearer " + TOKEN} if auth else {}
            req = urllib.request.Request(base + path, data=data, method=method, headers=headers)
            with urllib.request.urlopen(req, timeout=5) as response:
                return json.load(response)
        try:
            with self.assertRaises(urllib.error.HTTPError) as err:
                call("/api/status", auth=False)
            self.assertEqual(err.exception.code, 401)
            self.assertEqual(call("/api/status")["protocol"], 1)
            call(f"/api/sessions/{self.sid}", "PUT", json.dumps(INFO).encode())
            result = call(f"/api/sessions/{self.sid}/chunks/0", "PUT", self.videos[0])
            self.assertEqual(result["next_index"], 1)
            with self.assertRaises(urllib.error.HTTPError) as err:
                call("/api/sessions/../../etc/passwd")
            self.assertEqual(err.exception.code, 404)
        finally:
            httpd.shutdown()
            httpd.server_close()
            thread.join()


if __name__ == "__main__":
    unittest.main()
