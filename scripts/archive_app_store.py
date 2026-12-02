#!/usr/bin/env python3
"""Build a local Release archive; never upload or submit to App Store Connect."""
import argparse
import json
import os
import plistlib
import re
import subprocess
import sys
from pathlib import Path
from check_privacy import verify_app
from verify_native_runtime import verify_native_runtime

ROOT = Path(__file__).resolve().parents[1]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--signed", action="store_true", help="Use the selected paid team and Xcode automatic signing")
    parser.add_argument("--team-id", default=os.environ.get("LANCAM_TEAM_ID"))
    parser.add_argument("--bundle-id", default=os.environ.get("LANCAM_BUNDLE_ID", "com.example.LANCam"))
    parser.add_argument("--build-number", type=int, required=True)
    args = parser.parse_args()
    if sys.platform != "darwin":
        parser.error("An installed macOS/Xcode toolchain is required")
    if args.build_number < 1 or not re.fullmatch(r"[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+", args.bundle_id):
        parser.error("Use a positive build number and a valid bundle identifier")
    if args.signed and (not args.team_id or not re.fullmatch(r"[A-Z0-9]{10}", args.team_id)
                        or args.bundle_id.startswith("com.example.")):
        parser.error("Signed archives require your paid Team ID and registered unique Bundle ID")
    sdk = subprocess.check_output(["xcrun", "--sdk", "iphoneos", "--show-sdk-version"], text=True).strip()
    if int(sdk.split(".")[0]) < 26:
        parser.error("Use iOS SDK 26 or later; recheck Apple's requirements before submission")
    subprocess.run([sys.executable, str(ROOT / "scripts/prepare_native_dependencies.py")], check=True)
    output = ROOT / "build/store"
    output.mkdir(parents=True, exist_ok=True)
    archive = output / ("LANCam-" + str(args.build_number) + ("-signed" if args.signed else "-unsigned") + ".xcarchive")
    if archive.exists():
        parser.error("Archive already exists; choose a new build number or inspect it before removing")
    command = ["xcodebuild", "-project", str(ROOT / "ios/LANCam.xcodeproj"),
               "-scheme", "LANCam", "-configuration", "Release", "-sdk", "iphoneos",
               "-destination", "generic/platform=iOS", "-derivedDataPath", str(ROOT / "build/store-derived"),
               "-archivePath", str(archive), "IPHONEOS_DEPLOYMENT_TARGET=15.0",
               "LANCAM_BUNDLE_ID=" + args.bundle_id, "CURRENT_PROJECT_VERSION=" + str(args.build_number)]
    if args.signed:
        command += ["CODE_SIGN_STYLE=Automatic", "DEVELOPMENT_TEAM=" + args.team_id, "-allowProvisioningUpdates"]
    else:
        command += ["CODE_SIGNING_ALLOWED=NO"]
    with (output / "archive.log").open("w") as log:
        result = subprocess.run(command + ["archive"], cwd=ROOT, stdout=log, stderr=subprocess.STDOUT, timeout=1800)
    if result.returncode:
        raise RuntimeError("Archive failed; inspect the local build/store/archive.log")
    app = archive / "Products/Applications/LANCam.app"
    verify_native_runtime(app)
    report = verify_app(app)
    report.update({"sdk": sdk, "signed_archive": args.signed, "build_number": args.build_number,
                   "distribution_export_verified": False, "uploaded": False})
    (output / "archive-checks.json").write_text(json.dumps(report, indent=2) + "\n")
    if args.signed:
        options = {"method": "app-store-connect", "destination": "export", "teamID": args.team_id,
                   "signingStyle": "automatic", "manageAppVersionAndBuildNumber": False,
                   "uploadSymbols": True, "stripSwiftSymbols": True}
        (output / "ExportOptions.plist").write_bytes(plistlib.dumps(options))
    print("Created " + str(archive))
    print("Archive checks passed. Distribution export, legal review and App Store validation remain separate steps.")


if __name__ == "__main__":
    main()
