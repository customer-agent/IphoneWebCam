#!/usr/bin/env python3
"""Compile on macOS/Xcode; use a fresh, disposable iOS Simulator for tests."""
import argparse
import json
import os
import platform
import subprocess
import sys
import time
import uuid
from pathlib import Path
from verify_native_runtime import verify_native_runtime
from check_privacy import verify_app

ROOT = Path(__file__).resolve().parents[1]
REPORTS = ROOT / "build" / "reports"
PROJECT = ROOT / "ios" / "LANCam.xcodeproj"


def run(command, log_name, timeout=900):
    print("Running:", " ".join(str(v) for v in command), flush=True)
    log = REPORTS / log_name
    try:
        with log.open("w") as stream:
            result = subprocess.run(command, cwd=ROOT, stdout=stream, stderr=subprocess.STDOUT, timeout=timeout)
    except subprocess.TimeoutExpired as error:
        raise RuntimeError(f"Timed out after {timeout}s; see {log_name}") from error
    finally:
        # Timeouts must retain their partial output too.
        print(log.read_text(errors="replace")[-20000:], flush=True)
    if result.returncode:
        raise RuntimeError(f"Exit {result.returncode}; see {log_name}")


def best_effort(command, log_name, timeout=30):
    """Diagnostics/cleanup never replace the original build or test failure."""
    try:
        run(command, log_name, timeout)
    except (OSError, RuntimeError) as error:
        warning = f"{log_name}: {error}"
        print("Cleanup/report warning:", warning, flush=True)
        with (REPORTS / "cleanup-warnings.log").open("a") as stream:
            stream.write(warning + "\n")


def query(*command):
    return subprocess.check_output(command, cwd=ROOT, text=True, timeout=60)


def create_simulator():
    runtimes = json.loads(query("xcrun", "simctl", "list", "runtimes", "--json"))["runtimes"]
    requested = os.environ.get("IOS_SIMULATOR_VERSION") or query(
        "xcrun", "--sdk", "iphonesimulator", "--show-sdk-version").strip()
    matches = [r for r in runtimes if r.get("isAvailable") and
               ".iOS-" in r["identifier"] and r.get("version") == requested]
    if not matches:
        installed = [r.get("version") for r in runtimes if r.get("isAvailable") and ".iOS-" in r["identifier"]]
        raise RuntimeError(f"iOS {requested} Simulator runtime is unavailable; installed iOS runtimes: {installed}")
    types = json.loads(query("xcrun", "simctl", "list", "devicetypes", "--json"))["devicetypes"]
    device_name = os.environ.get("IOS_SIMULATOR_DEVICE", "iPhone SE (3rd generation)")
    device = next((d for d in types if d["name"] == device_name), None)
    if device is None:
        raise RuntimeError(f"The requested simulator type is unavailable: {device_name}")
    # A version can have both a general runtime and a device-specific runtime
    # (for example iPhone Duo). Probe only matching installed runtimes instead
    # of assuming the first runtime with this version supports every device.
    failures = []
    name = "LANCam-CI-" + uuid.uuid4().hex[:8]
    for runtime in matches:
        command = ["xcrun", "simctl", "create", name, device["identifier"], runtime["identifier"]]
        result = subprocess.run(command, cwd=ROOT, text=True, capture_output=True, timeout=60)
        if result.returncode == 0:
            return result.stdout.strip(), requested
        failures.append(runtime["identifier"] + ": " + result.stderr.strip())
    raise RuntimeError("No compatible installed runtime for " + device_name + ": " + "; ".join(failures))


def deployment_settings():
    # SDK 27 rejects iOS 13 deployment targets. CI explicitly builds a modern
    # artifact without changing the legacy target in the project itself.
    target = os.environ.get("LANCAM_DEPLOYMENT_TARGET")
    return ["IPHONEOS_DEPLOYMENT_TARGET=" + target] if target else []


def build():
    run(["xcodebuild", "-project", str(PROJECT), "-scheme", "LANCam", "-configuration", "Release",
         "-sdk", "iphoneos", "-destination", "generic/platform=iOS",
         "-derivedDataPath", str(ROOT / "build" / "device"),
         "CODE_SIGNING_ALLOWED=NO"] + deployment_settings() + ["build"], "device-build.log")
    app = ROOT / "build/device/Build/Products/Release-iphoneos/LANCam.app"
    verify_native_runtime(app)
    (REPORTS / "privacy-audit.json").write_text(json.dumps(verify_app(app), indent=2) + "\n")


def test(status):
    status["phase"] = "simulator_creation"
    identity, version = create_simulator()
    print(f"Created disposable Simulator {identity}, iOS {version}", flush=True)
    (REPORTS / "simulator.json").write_text(json.dumps({"udid": identity, "runtime": version,
                                                       "device": os.environ.get("IOS_SIMULATOR_DEVICE", "iPhone SE (3rd generation)")}, indent=2))
    results = REPORTS / ("ios-tests-" + time.strftime("%Y%m%d-%H%M%S") + ".xcresult")
    try:
        status["phase"] = "simulator_boot"
        run(["xcrun", "simctl", "boot", identity], "simulator-boot.log", timeout=60)
        run(["xcrun", "simctl", "bootstatus", identity, "-b"], "simulator-ready.log",
            timeout=int(os.environ.get("IOS_SIMULATOR_BOOT_TIMEOUT", "420")))
        run(["xcrun", "simctl", "ui", identity, "appearance",
             os.environ.get("IOS_TEST_APPEARANCE", "light")], "simulator-appearance.log")
        status["phase"] = "xcodebuild_test"
        run(["xcodebuild", "-project", str(PROJECT), "-scheme", "LANCam", "-configuration", "Debug",
             "-destination", "platform=iOS Simulator,id=" + identity,
             "-derivedDataPath", str(ROOT / "build" / "simulator"),
             "-resultBundlePath", str(results), "-parallel-testing-enabled", "NO",
             "-maximum-concurrent-test-simulator-destinations", "1",
             ] + deployment_settings() + ["test"], "ios-tests.log")
        status["phase"] = "tests_complete"
    finally:
        if results.exists():
            best_effort(["xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(results)],
                        "xctest-summary.json", timeout=60)
        # Cleanup is scoped to the one simulator created above.
        for action in ("shutdown", "delete"):
            best_effort(["xcrun", "simctl", action, identity], "simulator-" + action + ".log")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--stage", choices=["all", "build", "test"], default="all")
    args = parser.parse_args()
    REPORTS.mkdir(parents=True, exist_ok=True)
    status = {"stage": args.stage, "host": platform.platform(), "status": "not_started",
              "timestamp_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())}
    status_file = REPORTS / f"{args.stage}-status.json"
    code = 0
    try:
        if sys.platform != "darwin":
            status["status"] = "environment_unavailable"
            raise RuntimeError("This host is not macOS. Xcode compilation and iOS tests were NOT executed.")
        subprocess.run([sys.executable, str(ROOT / "scripts" / "prepare_native_dependencies.py")], check=True)
        xcode = query("xcodebuild", "-version")
        status["xcode"] = xcode.strip()
        status["deployment_target_override"] = os.environ.get("LANCAM_DEPLOYMENT_TARGET")
        (REPORTS / "xcode-version.txt").write_text(xcode)
        if args.stage in ("all", "build"):
            build()
        if args.stage in ("all", "test"):
            test(status)
        status["status"] = "passed"
    except Exception as error:
        if status["status"] != "environment_unavailable":
            status["status"] = "failed"
        status["error"] = str(error)
        print(str(error), file=sys.stderr)
        code = 1
    finally:
        status_file.write_text(json.dumps(status, ensure_ascii=False, indent=2) + "\n")
    return code


if __name__ == "__main__":
    sys.exit(main())
