"""Check that linked third-party frameworks are embedded in an app bundle.

Simulator tests can load frameworks from the build directory, hiding a missing
copy phase that prevents a standalone device app from launching.
"""
import plistlib
import subprocess
from pathlib import Path


def verify_native_runtime(app):
    app = Path(app)
    info = plistlib.loads((app / "Info.plist").read_bytes())
    identifiers = {info["CFBundleIdentifier"]}
    for framework in (app / "Frameworks").glob("*.framework"):
        metadata = plistlib.loads((framework / "Info.plist").read_bytes())
        identifier = metadata["CFBundleIdentifier"]
        if identifier in identifiers:
            raise RuntimeError("Duplicate embedded bundle identifier: " + identifier)
        identifiers.add(identifier)
    pending = [app / info["CFBundleExecutable"]]
    checked = set()
    while pending:
        binary = pending.pop()
        if binary in checked:
            continue
        checked.add(binary)
        dependencies = subprocess.check_output(["otool", "-L", str(binary)], text=True)
        for line in dependencies.splitlines()[1:]:
            name = line.strip().split(" (", 1)[0]
            if not name.startswith("@rpath/"):
                continue
            relative = name[len("@rpath/"):]
            # Apple Swift runtime may be supplied by the OS. Every other local
            # runtime dependency must be shipped with this standalone bundle.
            if relative.startswith("libswift"):
                continue
            embedded = next((p for p in (app / relative, app / "Frameworks" / relative) if p.is_file()), None)
            if embedded is None:
                raise RuntimeError("Missing embedded runtime dependency: " + relative)
            pending.append(embedded)
    print("Embedded native runtime dependencies verified")


if __name__ == "__main__":
    import sys
    verify_native_runtime(sys.argv[1])
