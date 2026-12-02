#!/usr/bin/env python3
"""Package the exact Git revision and verified upstream sources, never local logs."""
import argparse
import hashlib
import json
import subprocess
import tarfile
from pathlib import Path
from prepare_native_dependencies import SMB_VERSION, SMB_SHA256, SMB_URL, SSH_REVISION, SSH_SHA256, SSH_URL

ROOT = Path(__file__).resolve().parents[1]
ARCHIVES = [
    ("libsmb2-" + SMB_VERSION + ".tar.gz", SMB_SHA256, SMB_URL),
    ("libssh2-" + SSH_REVISION + ".tar.gz", SSH_SHA256, SSH_URL),
]


def verified_archives(cache):
    files = []
    for name, digest, url in ARCHIVES:
        file = Path(cache) / name
        if hashlib.sha256(file.read_bytes()).hexdigest() != digest:
            raise ValueError("Upstream source checksum mismatch: " + name)
        files.append((file, {"file": name, "sha256": digest, "url": url}))
    return files


def package(output):
    output = Path(output).resolve()
    output.relative_to((ROOT / "build").resolve())
    for options in ([], ["--cached"]):
        subprocess.run(["git", "diff", *options, "--quiet", "HEAD"], cwd=ROOT, check=True)
    files = verified_archives(ROOT / "build/dependencies")
    commit = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip()
    tree = subprocess.check_output(["git", "rev-parse", "HEAD^{tree}"], cwd=ROOT, text=True).strip()
    output.mkdir(parents=True, exist_ok=True)
    project = output / "LANCam-project-source.zip"
    native = output / "LANCam-native-sources.tar.gz"
    subprocess.run(["git", "archive", "--format=zip", "--output=" + str(project), "HEAD"], cwd=ROOT, check=True)
    # Explicit allowlist: build/dependencies can also hold private build logs.
    with tarfile.open(native, "w:gz") as archive:
        for file, _ in files:
            archive.add(file, arcname=file.name, recursive=False)
    report = {"commit": commit, "tree": tree, "upstream_archives": [item for _, item in files],
              "rebuild_instructions": "docs/licensing.md and docs/releasing.md inside the project archive",
              "openssl": {"version": "3.6.5", "wrapper_version": "3.6.5000",
                          "license": "Apache-2.0", "binary_checksum": "f50188506490c643715489217d32e458d06cee5579399ff616f0ce2038169fea",
                          "wrapper_source": "https://github.com/krzyzanowskim/OpenSSL/tree/3.6.5000",
                          "upstream_source": "https://github.com/openssl/openssl/tree/openssl-3.6.5",
                          "privacy_manifest_source": "https://github.com/openssl/openssl/blob/openssl-3.6.5/os-dep/Apple/PrivacyInfo.xcprivacy",
                          "packaging_adjustment": "Restore upstream privacy manifest in embedded framework; re-sign with app identity"},
              "artifacts": {file.name: hashlib.sha256(file.read_bytes()).hexdigest() for file in (project, native)}}
    (output / "release-sources.json").write_text(json.dumps(report, indent=2) + "\n")
    print("Packaged source materials for " + commit)
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, default=ROOT / "build/reports")
    args = parser.parse_args()
    package(args.output)


if __name__ == "__main__":
    main()
