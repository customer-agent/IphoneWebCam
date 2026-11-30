#!/usr/bin/env python3
"""Check tracked-file hygiene and relative Markdown links without network access."""
import re
import subprocess
import sys
from pathlib import Path, PurePosixPath
from urllib.parse import unquote, urlsplit

ROOT = Path(__file__).resolve().parents[1]


def check(root, paths):
    problems = []
    required = {"README.md", "LICENSE", "CONTRIBUTING.md", "SECURITY.md",
                "CHANGELOG.md", "docs/README.md", "docs/licensing.md"}
    tracked = set(paths)
    for path in sorted(required - tracked):
        problems.append(f"{path}: required project file is missing")
    forbidden_suffixes = {".p12", ".p8", ".pem", ".key", ".mobileprovision",
                          ".ipa", ".log", ".xcuserstate"}
    for name in sorted(tracked):
        path = PurePosixPath(name)
        forbidden = (
            path.suffix.lower() in forbidden_suffixes
            or any(part in {"build", "DerivedData", "xcuserdata", ".private", "__pycache__"}
                   for part in path.parts)
            or (path.name.startswith(".env") and path.name not in {".env.example", ".env.template"})
            or path.name in {"connection.json", "LANCamTestConnection.json"}
            or (path.suffix.lower() in {".mp4", ".mov"} and not name.startswith("tests/fixtures/"))
        )
        if forbidden:
            problems.append(f"{name}: local/generated/sensitive file must not be tracked")
        if path.suffix.lower() != ".md":
            continue
        file = root / name
        if not file.is_file():
            problems.append(f"{name}: tracked document is missing")
            continue
        for match in re.finditer(r"\[[^\]]*\]\(([^)]+)\)", file.read_text()):
            link = match.group(1).split(' "')[0].strip("<>")
            parsed = urlsplit(link)
            if parsed.scheme or parsed.netloc or not parsed.path:
                continue
            target = (file.parent / unquote(parsed.path)).resolve()
            try:
                target.relative_to(root.resolve())
            except ValueError:
                problems.append(f"{name}: relative link leaves the repository")
                continue
            if not target.exists():
                problems.append(f"{name}: missing relative-link target {parsed.path}")
    return problems


def main():
    paths = subprocess.check_output(["git", "ls-files", "-z"], cwd=ROOT).decode().split("\0")
    problems = check(ROOT, [path for path in paths if path])
    if problems:
        print("\n".join(problems), file=sys.stderr)
        return 1
    print("Tracked files and relative documentation links verified")
    return 0


if __name__ == "__main__":
    sys.exit(main())
