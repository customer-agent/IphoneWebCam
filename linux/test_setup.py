"""Do not leak a generated receiver credential into redirected setup output."""
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


class SetupPrivacyTests(unittest.TestCase):
    def run_setup(self, *options):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        root = Path(directory.name)
        script = root / "setup.py"
        shutil.copy2(Path(__file__).with_name("setup.py"), script)
        result = subprocess.run([sys.executable, str(script), str(root / "videos"), *options],
                                capture_output=True, text=True, check=True)
        config = root / ".env"
        token = dict(line.split("=", 1) for line in config.read_text().splitlines())["CAMERA_TOKEN"]
        return result, config, token

    def test_redirected_output_does_not_include_generated_token(self):
        result, config, token = self.run_setup()
        self.assertNotIn(token, result.stdout + result.stderr)
        self.assertGreaterEqual(len(token), 24)
        self.assertEqual(config.stat().st_mode & 0o777, 0o600)

    def test_explicit_show_token_keeps_local_setup_available(self):
        result, _, token = self.run_setup("--show-token")
        self.assertIn(token, result.stdout)

    def test_run_wrapper_accepts_documented_receiver_options(self):
        _, config, token = self.run_setup()
        root = config.parent
        for name in ("run.py", "server.py"):
            shutil.copy2(Path(__file__).with_name(name), root / name)
        result = subprocess.run([sys.executable, str(root / "run.py"), "--help"],
                                capture_output=True, text=True, check=True, timeout=5)
        self.assertIn("--log-level", result.stdout)
        self.assertNotIn(token, result.stdout + result.stderr)
