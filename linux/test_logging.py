"""Privacy regressions use synthetic data and an isolated local receiver."""
import io
import logging
import tempfile
import threading
import unittest
import urllib.error
import urllib.request
import uuid
from unittest.mock import patch

from server import Receiver, make_server


class LoggingPrivacyTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.token = "test-only-not-a-real-token-" + uuid.uuid4().hex
        self.app = Receiver(self.temp.name, self.token, quota=100_000_000, min_free=0)
        self.httpd = make_server(self.app, "127.0.0.1", 0)
        self.thread = threading.Thread(target=self.httpd.serve_forever, daemon=True)
        self.thread.start()
        self.base = f"http://127.0.0.1:{self.httpd.server_port}"

    def tearDown(self):
        self.httpd.shutdown()
        self.httpd.server_close()
        self.thread.join()
        self.app.db.close()
        self.temp.cleanup()

    def test_http_diagnostics_exclude_credentials_paths_and_bodies(self):
        secret = "synthetic-password-in-query"
        body = b'{"password":"synthetic-password-in-body"}'
        request = urllib.request.Request(self.base + "/private-recording?token=" + secret,
                                         data=body, method="PUT",
                                         headers={"Authorization": "Bearer " + self.token})
        with self.assertLogs("lancam.receiver", level=logging.DEBUG) as captured:
            with self.assertRaises(urllib.error.HTTPError) as raised:
                urllib.request.urlopen(request, timeout=5)
        self.assertEqual(raised.exception.code, 404)
        output = "\n".join(captured.output)
        self.assertIn("request_failed status=404", output)
        for private in (self.token, secret, "synthetic-password-in-body",
                        "private-recording", self.temp.name, "127.0.0.1"):
            self.assertNotIn(private, output)

    def test_internal_exception_is_not_exposed_in_log_or_response(self):
        private = "synthetic-secret /private/video/path"
        request = urllib.request.Request(self.base + "/api/status",
                                         headers={"Authorization": "Bearer " + self.token})
        with patch.object(self.app, "status", side_effect=RuntimeError(private)):
            with self.assertLogs("lancam.receiver", level=logging.ERROR) as captured:
                with self.assertRaises(urllib.error.HTTPError) as raised:
                    urllib.request.urlopen(request, timeout=5)
        response = raised.exception.read().decode()
        self.assertEqual(raised.exception.code, 500)
        self.assertIn("request_internal_error", "\n".join(captured.output))
        self.assertNotIn(private, response + "\n".join(captured.output))

    def test_finalize_error_keeps_sources_without_persisting_exception_text(self):
        sid = str(uuid.uuid4())
        self.app.create(sid, {"width": 128, "height": 96, "fps": 10, "audio": False})
        source = self.app.incoming / sid / "000000.mp4"
        source.write_bytes(b"synthetic-source")
        with patch.object(self.app, "ensure_capacity",
                          side_effect=OSError("synthetic-secret /private/video/path")):
            with self.assertLogs("lancam.receiver", level=logging.ERROR) as captured:
                self.app.finalize(sid)
        row = self.app.session(sid)
        self.assertEqual(row["state"], "error")
        self.assertTrue(source.exists())
        self.assertIn("OSError", row["error"])
        self.assertNotIn("synthetic-secret", row["error"] + "\n".join(captured.output))
        self.assertNotIn("/private/video/path", row["error"] + "\n".join(captured.output))

    def test_uncaught_server_error_does_not_print_client_or_traceback(self):
        output = io.StringIO()
        with patch("sys.stderr", output):
            with self.assertLogs("lancam.receiver", level=logging.ERROR) as captured:
                self.httpd.handle_error(None, ("198.51.100.20", 12345))
        self.assertEqual(output.getvalue(), "")
        self.assertIn("request_connection_error", "\n".join(captured.output))
        self.assertNotIn("198.51.100.20", "\n".join(captured.output))
