#!/usr/bin/env python3
"""Verify the app's privacy declaration and flag native API changes for review.

The symbol scan is a regression check, not a complete privacy or legal audit.
Objective-C/Swift call sites and actual data flows also need human review.
"""
import argparse
import json
import plistlib
import re
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
PREFIX = "NSPrivacyAccessedAPICategory"
APP_REASONS = {PREFIX + "UserDefaults": ["CA92.1"], PREFIX + "DiskSpace": ["E174.1"]}
# User-authorized cloud uploads store video linked to the user's provider account.
# No analytics/tracking. Native transfer libraries still collect no data themselves.
APP_DATA = [{"NSPrivacyCollectedDataType": "NSPrivacyCollectedDataType" + kind,
             "NSPrivacyCollectedDataTypeLinked": True, "NSPrivacyCollectedDataTypeTracking": False,
             "NSPrivacyCollectedDataTypePurposes": ["NSPrivacyCollectedDataTypePurposeAppFunctionality"]}
            for kind in ("PhotosorVideos", "UserID")]
FRAMEWORK_REASONS = {
    "SMB2Client.framework": {},
    "SSH2Client.framework": {},
    "OpenSSL.framework": {PREFIX + "FileTimestamp": ["C617.1"]},
}
SYMBOL_CATEGORIES = {
    "FileTimestamp": {"stat", "fstat", "fstatat", "lstat", "getattrlist", "getattrlistbulk", "fgetattrlist", "getattrlistat"},
    "DiskSpace": {"statfs", "statvfs", "fstatfs", "fstatvfs", "getattrlist", "fgetattrlist", "getattrlistat"},
    "SystemBootTime": {"mach_absolute_time"},
    "UserDefaults": {"OBJC_CLASS_$_NSUserDefaults"},
}


def read_manifest(path, collected_data=None):
    with Path(path).open("rb") as stream:
        value = plistlib.load(stream)
    if not isinstance(value, dict):
        raise ValueError("Privacy manifest must be a dictionary")
    if value.get("NSPrivacyTracking") is not False:
        raise ValueError("Tracking differs from the reviewed no-tracking policy")
    if value.get("NSPrivacyTrackingDomains") != []:
        raise ValueError("NSPrivacyTrackingDomains differs from the reviewed data flow")
    if value.get("NSPrivacyCollectedDataTypes") != (collected_data or []):
        raise ValueError("NSPrivacyCollectedDataTypes differs from the reviewed data flow")
    reasons = {}
    for item in value.get("NSPrivacyAccessedAPITypes", []):
        category = item["NSPrivacyAccessedAPIType"]
        codes = item["NSPrivacyAccessedAPITypeReasons"]
        if category in reasons or not codes or not all(isinstance(code, str) for code in codes):
            raise ValueError("Duplicate category or missing reason code")
        reasons[category] = codes
    return reasons


def native_categories(output):
    symbols = set()
    for line in output.splitlines():
        fields = line.split()
        if not fields:
            continue
        symbol = fields[-1]
        if symbol.startswith("_"):
            symbol = symbol[1:]
        # Darwin may attach ABI suffixes such as $INODE64.
        symbols.add(re.sub(r"\$(?:INODE64|UNIX2003|NOCANCEL)$", "", symbol))
    return {PREFIX + category: sorted(symbols & names)
            for category, names in SYMBOL_CATEGORIES.items() if symbols & names}


def verify_app(app):
    app = Path(app)
    if read_manifest(app / "PrivacyInfo.xcprivacy", APP_DATA) != APP_REASONS:
        raise ValueError("App required reasons differ from reviewed call sites")
    for name in ("PrivacySummary.txt", "ThirdPartyNotices.txt"):
        if not (app / name).is_file() or (app / name).stat().st_size < 100:
            raise ValueError("Missing bundled legal document: " + name)
    frameworks = list((app / "Frameworks").glob("*.framework"))
    if {path.name for path in frameworks} != set(FRAMEWORK_REASONS):
        raise ValueError("Embedded framework inventory changed; review its privacy behavior")
    unexpected = [p.name for p in (app / "Frameworks").glob("*.dylib") if not p.name.startswith("libswift")]
    if unexpected or (app / "PlugIns").exists():
        raise ValueError("Additional executable bundles require a privacy review")
    bundles = [app] + frameworks
    report = {"policy": "user-configured storage including authorized cloud video/account data; no tracking",
              "scope": "reviewed source call sites plus native undefined-symbol regression check",
              "binaries": []}
    for bundle in bundles:
        info = plistlib.loads((bundle / "Info.plist").read_bytes())
        binary = bundle / info["CFBundleExecutable"]
        output = subprocess.check_output(["nm", "-u", str(binary)], text=True, stderr=subprocess.PIPE)
        detected = native_categories(output)
        manifest = bundle / "PrivacyInfo.xcprivacy"
        declared = read_manifest(manifest, APP_DATA if bundle == app else None) if manifest.exists() else {}
        missing = set(detected) - set(declared)
        if missing:
            raise ValueError(bundle.name + " needs its own reviewed privacy reasons: " + ", ".join(sorted(missing)))
        if bundle != app:
            expected = FRAMEWORK_REASONS[bundle.name]
            if declared != expected or set(detected) != set(expected):
                raise ValueError(bundle.name + " native API inventory changed; review source use and update the audit")
        report["binaries"].append({"bundle": bundle.name, "detected_native_categories": detected,
                                   "manifest_present": manifest.exists()})
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, help="Inspect a built .app on macOS")
    parser.add_argument("--report", type=Path, help="Write local JSON evidence")
    args = parser.parse_args()
    if read_manifest(ROOT / "ios/LANCam/PrivacyInfo.xcprivacy", APP_DATA) != APP_REASONS:
        raise ValueError("Source privacy declaration differs from reviewed behavior")
    report = verify_app(args.app) if args.app else {"source_manifest": "verified"}
    if args.report:
        args.report.parent.mkdir(parents=True, exist_ok=True)
        args.report.write_text(json.dumps(report, indent=2) + "\n")
    print("Privacy declaration verified" + ("; built bundle and native symbols checked" if args.app else ""))


if __name__ == "__main__":
    main()
