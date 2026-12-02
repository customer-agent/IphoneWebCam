#!/usr/bin/env python3
"""Restore OpenSSL's own manifest in the embedded framework, then re-sign it.

The pinned wrapper 3.6.5000 ships an empty manifest. This copies the canonical
OpenSSL 3.6.5 os-dep/Apple declaration; the upstream binary/cache is untouched.
Run after Embed Frameworks, before Xcode signs the containing app.
"""
import hashlib
import os
import shutil
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def install_manifest(framework, source, identity=None):
    framework, source = Path(framework), Path(source)
    binary = framework / "OpenSSL"
    if not binary.is_file():
        raise RuntimeError("Expected embedded OpenSSL framework is missing")
    before = hashlib.sha256(binary.read_bytes()).digest()
    shutil.copyfile(source, framework / "PrivacyInfo.xcprivacy")
    if identity is not None:
        if not identity:
            raise RuntimeError("Code signing is enabled but Xcode did not supply a signing identity")
        subprocess.run(["/usr/bin/codesign", "--force", "--sign", identity, "--timestamp=none",
                        "--preserve-metadata=identifier,entitlements", str(framework)], check=True)
        subprocess.run(["/usr/bin/codesign", "--verify", "--strict", str(framework)], check=True)
    # Signing can change the Mach-O's signature area; compare executable bytes
    # only for the unsigned preparation path.
    if identity is None and hashlib.sha256(binary.read_bytes()).digest() != before:
        raise RuntimeError("Unexpected binary change while installing privacy metadata")


def main():
    destination = Path(os.environ["TARGET_BUILD_DIR"]) / os.environ["FRAMEWORKS_FOLDER_PATH"] / "OpenSSL.framework"
    source = ROOT / "ios/NativeTransfer/Privacy/OpenSSL/PrivacyInfo.xcprivacy"
    identity = None if os.environ.get("CODE_SIGNING_ALLOWED") == "NO" else os.environ.get("EXPANDED_CODE_SIGN_IDENTITY", "")
    install_manifest(destination, source, identity)
    print("Installed the upstream OpenSSL privacy declaration in its own framework")


if __name__ == "__main__":
    main()
