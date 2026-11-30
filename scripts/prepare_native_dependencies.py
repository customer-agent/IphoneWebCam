#!/usr/bin/env python3
"""Fetch pinned, checksum-verified C sources before opening/building the Xcode project.

Only source files are extracted; no downloaded scripts are executed. A complete
copy of each upstream source archive and license is kept under build/dependencies.
"""
import hashlib
import json
import shutil
import tarfile
import tempfile
import urllib.request
from pathlib import Path, PurePosixPath

ROOT = Path(__file__).resolve().parents[1]
PACKAGE = ROOT / "ios" / "NativeTransfer"
SSH_REVISION = "dd1546700d0ed8ff7138bc1ccc288286fb3ab2b4"
SSH_SHA256 = "67d20d434055faef76439c6829ab253c892fcdd68d9a9c86cf5824bd8366e6eb"
SSH_URL = "https://codeload.github.com/libssh2/libssh2/tar.gz/" + SSH_REVISION
SMB_VERSION = "7.0.0"
SMB_SHA256 = "494c238c7b067781d5ceaa89bb588add88d3e6ad3733fb1f65d296ac23fc5590"
SMB_URL = "https://codeload.github.com/sahlberg/libsmb2/tar.gz/refs/tags/libsmb2-7.0.0"


def extract_source(archive, destination):
    with tarfile.open(archive) as source:
        for member in source.getmembers():
            path = PurePosixPath(member.name)
            if path.is_absolute() or ".." in path.parts or member.issym() or member.islnk():
                raise ValueError("Unsafe path in dependency archive")
            if not member.isfile() and not member.isdir():
                raise ValueError("Unexpected archive entry")
        source.extractall(destination)


def prepare_ssh(cache):
    archive = cache / ("libssh2-" + SSH_REVISION + ".tar.gz")
    if not archive.exists():
        with urllib.request.urlopen(SSH_URL, timeout=60) as response:
            data = response.read(16 * 1024 * 1024 + 1)
        if hashlib.sha256(data).hexdigest() != SSH_SHA256:
            raise ValueError("libssh2 source checksum mismatch")
        archive.write_bytes(data)
    if hashlib.sha256(archive.read_bytes()).hexdigest() != SSH_SHA256:
        raise ValueError("Cached libssh2 source checksum mismatch")
    target = PACKAGE / "Vendor" / "libssh2"
    marker = target / ".source-sha256"
    if not marker.exists() or marker.read_text().strip() != SSH_SHA256:
        if target.exists():
            raise RuntimeError("Existing libssh2 sources differ; inspect/remove Vendor/libssh2 before updating")
        with tempfile.TemporaryDirectory(dir=cache) as temp:
            extract_source(archive, temp)
            upstream = Path(temp) / ("libssh2-" + SSH_REVISION)
            target.parent.mkdir(parents=True, exist_ok=True)
            staging = Path(temp) / "prepared"
            staging.mkdir()
            for name in ("include", "src"):
                shutil.copytree(upstream / name, staging / name)
            shutil.copy2(upstream / "COPYING", staging / "COPYING")
            # Use the XCFramework's canonical module name, including on a
            # case-sensitive macOS volume. No cryptography code is changed.
            for source in (staging / "src").iterdir():
                if source.suffix in (".h", ".c"):
                    source.write_text(source.read_text().replace("<openssl/", "<OpenSSL/"))
            (staging / ".source-sha256").write_text(SSH_SHA256 + "\n")
            staging.rename(target)
    for name in ("module.modulemap", "LANCamSSH.h"):
        shutil.copy2(PACKAGE / "Sources" / "CSSH2" / name, target / "include" / name)
    shutil.copy2(PACKAGE / "Sources" / "CSSH2" / "LANCamSocket.c", target / "src" / "LANCamSocket.c")
    print("Prepared libssh2 pinned revision " + SSH_REVISION[:12])


def prepare():
    cache = ROOT / "build" / "dependencies"
    cache.mkdir(parents=True, exist_ok=True)
    archive = cache / ("libsmb2-" + SMB_VERSION + ".tar.gz")
    if not archive.exists():
        with urllib.request.urlopen(SMB_URL, timeout=60) as response:
            data = response.read(16 * 1024 * 1024 + 1)
        if hashlib.sha256(data).hexdigest() != SMB_SHA256:
            raise ValueError("libsmb2 source checksum mismatch")
        archive.write_bytes(data)
    if hashlib.sha256(archive.read_bytes()).hexdigest() != SMB_SHA256:
        raise ValueError("Cached libsmb2 source checksum mismatch")
    target = PACKAGE / "Vendor" / "libsmb2"
    marker = target / ".source-sha256"
    if not marker.exists() or marker.read_text().strip() != SMB_SHA256:
        if target.exists():
            raise RuntimeError("Existing libsmb2 sources differ; inspect/remove Vendor/libsmb2 before updating")
        with tempfile.TemporaryDirectory(dir=cache) as temp:
            extract_source(archive, temp)
            upstream = Path(temp) / "libsmb2-libsmb2-7.0.0"
            target.parent.mkdir(parents=True, exist_ok=True)
            staging = Path(temp) / "prepared"
            staging.mkdir()
            for name in ("include", "lib"):
                shutil.copytree(upstream / name, staging / name)
            for name in ("COPYING", "LICENCE-LGPL-2.1.txt"):
                shutil.copy2(upstream / name, staging / name)
            (staging / ".source-sha256").write_text(SMB_SHA256 + "\n")
            staging.rename(target)
    for name in ("module.modulemap", "LANCamSMB.h"):
        shutil.copy2(PACKAGE / "Sources" / "CSMB2" / name, target / "include" / name)
    prepare_ssh(cache)
    (cache / "sources.json").write_text(json.dumps({"libsmb2": {
        "version": SMB_VERSION, "url": SMB_URL, "sha256": SMB_SHA256,
        "license": "LGPL-2.1-or-later", "linkage": "dynamic"
    }, "libssh2": {"revision": SSH_REVISION, "url": SSH_URL, "sha256": SSH_SHA256,
                    "license": "BSD-3-Clause", "patch": "OpenSSL framework header capitalization only"}}, indent=2) + "\n")
    print("Prepared libsmb2 " + SMB_VERSION + " (verified source archive)")


if __name__ == "__main__":
    prepare()
