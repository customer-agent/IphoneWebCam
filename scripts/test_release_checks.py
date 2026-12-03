"""Regression tests for missing privacy declarations and unsafe source bundles."""
import plistlib
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from check_privacy import APP_DATA, APP_REASONS, FRAMEWORK_REASONS, native_categories, read_manifest, verify_app
from finalize_framework_privacy import install_manifest
from package_release_sources import verified_archives


def manifest(reasons=APP_REASONS, data=None):
    return {"NSPrivacyTracking": False, "NSPrivacyTrackingDomains": [], "NSPrivacyCollectedDataTypes": data or [],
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

    def test_cloud_data_declaration_cannot_silently_disappear(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "PrivacyInfo.xcprivacy"
            path.write_bytes(plistlib.dumps(manifest()))
            with self.assertRaisesRegex(ValueError, "NSPrivacyCollectedDataTypes differs"):
                read_manifest(path, APP_DATA)
            path.write_bytes(plistlib.dumps(manifest(data=APP_DATA)))
            self.assertEqual(read_manifest(path, APP_DATA), APP_REASONS)

    def test_native_library_cannot_borrow_the_app_manifest(self):
        with tempfile.TemporaryDirectory() as directory:
            app = Path(directory) / "Test.app"; app.mkdir()
            (app / "PrivacyInfo.xcprivacy").write_bytes(plistlib.dumps(manifest(data=APP_DATA)))
            (app / "Info.plist").write_bytes(plistlib.dumps({"CFBundleExecutable": "Test"}))
            for name in ("ThirdPartyNotices.txt", "PrivacySummary.txt"):
                (app / name).write_text("Synthetic bundled text. " * 10)
            for name in ("SMB2Client", "SSH2Client", "OpenSSL"):
                framework = app / "Frameworks" / (name + ".framework"); framework.mkdir(parents=True)
                (framework / "Info.plist").write_bytes(plistlib.dumps({"CFBundleExecutable": name}))
                if name == "OpenSSL":
                    (framework / "PrivacyInfo.xcprivacy").write_bytes(plistlib.dumps(manifest(FRAMEWORK_REASONS["OpenSSL.framework"])))
            def symbols(command, **_):
                if command[-1].endswith("OpenSSL"):
                    return "U _stat\n"
                return "U _statfs\n" if command[-1].endswith("SSH2Client") else ""
            with patch("check_privacy.subprocess.check_output", side_effect=symbols):
                with self.assertRaisesRegex(ValueError, "SSH2Client.framework needs its own"):
                    verify_app(app)

    def test_restoring_the_manifest_keeps_unsigned_crypto_binary_unchanged(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory); framework = root / "OpenSSL.framework"; framework.mkdir()
            binary = b"synthetic-Mach-O-content"
            (framework / "OpenSSL").write_bytes(binary)
            source = root / "PrivacyInfo.xcprivacy"
            source.write_bytes(plistlib.dumps(manifest(FRAMEWORK_REASONS["OpenSSL.framework"])))
            install_manifest(framework, source)
            self.assertEqual((framework / "OpenSSL").read_bytes(), binary)
            self.assertEqual(read_manifest(framework / source.name), FRAMEWORK_REASONS["OpenSSL.framework"])

    def test_modified_upstream_archive_is_rejected(self):
        with tempfile.TemporaryDirectory() as directory:
            (Path(directory) / "source.tar.gz").write_bytes(b"changed-source")
            with patch("package_release_sources.ARCHIVES", [("source.tar.gz", "0" * 64, "https://example.invalid/source")]):
                with self.assertRaisesRegex(ValueError, "checksum mismatch"):
                    verified_archives(directory)
