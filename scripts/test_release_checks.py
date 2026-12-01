"""Regression tests for missing privacy declarations and unsafe source bundles."""
import plistlib
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from check_privacy import APP_REASONS, native_categories, read_manifest, verify_app
from package_release_sources import verified_archives


def manifest(reasons=APP_REASONS):
    return {"NSPrivacyTracking": False, "NSPrivacyTrackingDomains": [], "NSPrivacyCollectedDataTypes": [],
            "NSPrivacyAccessedAPITypes": [{"NSPrivacyAccessedAPIType": category, "NSPrivacyAccessedAPITypeReasons": codes}
                                           for category, codes in reasons.items()]}


class ReleaseChecksTests(unittest.TestCase):
    def test_dependency_symbols_are_mapped_without_confusing_remote_protocol_operations(self):
        result = native_categories("                 U _fstat$INODE64\n U _mach_absolute_time\n U _statfs\n U _clock_gettime\n U _smb2_stat\n")
        self.assertEqual(set(result), {"NSPrivacyAccessedAPICategoryFileTimestamp", "NSPrivacyAccessedAPICategorySystemBootTime",
                                      "NSPrivacyAccessedAPICategoryDiskSpace"})

    def test_tracking_change_requires_policy_review(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "PrivacyInfo.xcprivacy"
            value = manifest(); value["NSPrivacyTracking"] = True
            path.write_bytes(plistlib.dumps(value))
            with self.assertRaisesRegex(ValueError, "Tracking differs"):
                read_manifest(path)

    def test_native_library_cannot_borrow_the_app_manifest(self):
        with tempfile.TemporaryDirectory() as directory:
            app = Path(directory) / "Test.app"; app.mkdir()
            (app / "PrivacyInfo.xcprivacy").write_bytes(plistlib.dumps(manifest()))
            (app / "Info.plist").write_bytes(plistlib.dumps({"CFBundleExecutable": "Test"}))
            for name in ("ThirdPartyNotices.txt", "PrivacySummary.txt"):
                (app / name).write_text("Synthetic bundled text. " * 10)
            for name in ("SMB2Client", "SSH2Client"):
                framework = app / "Frameworks" / (name + ".framework"); framework.mkdir(parents=True)
                (framework / "Info.plist").write_bytes(plistlib.dumps({"CFBundleExecutable": name}))
            def symbols(command, **_):
                return "U _statfs\n" if command[-1].endswith("SSH2Client") else ""
            with patch("check_privacy.subprocess.check_output", side_effect=symbols):
                with self.assertRaisesRegex(ValueError, "SSH2Client.framework needs its own"):
                    verify_app(app)

    def test_modified_upstream_archive_is_rejected(self):
        with tempfile.TemporaryDirectory() as directory:
            (Path(directory) / "source.tar.gz").write_bytes(b"changed-source")
            with patch("package_release_sources.ARCHIVES", [("source.tar.gz", "0" * 64, "https://example.invalid/source")]):
                with self.assertRaisesRegex(ValueError, "checksum mismatch"):
                    verified_archives(directory)
