import contextlib
import io
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import run_ios_sandbox as sandbox


class SandboxFailureTests(unittest.TestCase):
    def test_timeout_preserves_partial_console_and_file_log(self):
        def timeout(command, **kwargs):
            kwargs["stdout"].write("Simulator is still booting\n")
            raise subprocess.TimeoutExpired(command, kwargs["timeout"])

        with tempfile.TemporaryDirectory() as directory:
            report = Path(directory)
            output = io.StringIO()
            with patch.object(sandbox, "REPORTS", report), patch.object(sandbox.subprocess, "run", timeout):
                with contextlib.redirect_stdout(output):
                    with self.assertRaisesRegex(RuntimeError, "Timed out after 180s; see boot.log"):
                        sandbox.run(["xcrun", "simctl", "bootstatus", "owned-device"], "boot.log", timeout=180)
            self.assertIn("Simulator is still booting", output.getvalue())
            self.assertIn("Simulator is still booting", (report / "boot.log").read_text())

    def test_shutdown_timeout_does_not_mask_boot_failure_or_skip_delete(self):
        calls = []

        def command(command, **kwargs):
            action = command[2]
            calls.append(action)
            if action == "bootstatus":
                kwargs["stdout"].write("Original boot failure\n")
                return subprocess.CompletedProcess(command, 9)
            if action == "shutdown":
                raise subprocess.TimeoutExpired(command, kwargs["timeout"])
            return subprocess.CompletedProcess(command, 0)

        with tempfile.TemporaryDirectory() as directory:
            report = Path(directory)
            status = {}
            with patch.object(sandbox, "REPORTS", report), \
                 patch.object(sandbox, "create_simulator", return_value=("owned-device", "18.5")), \
                 patch.object(sandbox.subprocess, "run", command), contextlib.redirect_stdout(io.StringIO()):
                with self.assertRaisesRegex(RuntimeError, "Exit 9; see simulator-ready.log"):
                    sandbox.test(status)
            self.assertEqual(calls, ["boot", "bootstatus", "shutdown", "delete"])
            self.assertEqual(status["phase"], "simulator_boot")
            self.assertIn("simulator-shutdown.log", (report / "cleanup-warnings.log").read_text())


if __name__ == "__main__":
    unittest.main()
