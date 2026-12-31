#!/usr/bin/env python3
import getpass
import re
import sys
import os
from pathlib import Path


FLAGGED_DATA = {
    # Known Apple Cryptex mount prefixes are intentional system paths.
    "machine path": re.compile(
        rb"/Users/|/private/var/(?!run/com\.apple\.security\.cryptexd/mnt/)|(?<!/System)/Volumes/"
    ),
    "private key": re.compile(rb"-----BEGIN (?:RSA|EC|OPENSSH|PRIVATE) KEY-----"),
    "GitHub token": re.compile(rb"(?:ghp_|github_pat_)[A-Za-z0-9_]+"),
    "AWS access key": re.compile(rb"\b(?:AKIA|ASIA)[0-9A-Z]{16}\b"),
}
SOURCE_FLAGGED_DATA = {
    "user path": re.compile(rb"/Users/(?!example/)[A-Za-z0-9._-]+/"),
    "private var path": re.compile(
        rb"/private/var/(?!run/com\.apple\.security\.cryptexd/mnt/)[^\s\"']+"
    ),
    "private key": FLAGGED_DATA["private key"],
    "GitHub token": FLAGGED_DATA["GitHub token"],
    "AWS access key": FLAGGED_DATA["AWS access key"],
}


def scan(app, repository_root):
    patterns = dict(FLAGGED_DATA)
    patterns["repository path"] = re.compile(
        re.escape(repository_root.resolve().as_posix().encode())
    )
    home = Path.home().as_posix().encode()
    if len(home) > len("/Users/"):
        patterns["home path"] = re.compile(re.escape(home))
    username = getpass.getuser().encode()
    if len(username) >= 3 and username.lower() != b"runner":
        patterns["user name"] = re.compile(rb"\b" + re.escape(username) + rb"\b")

    failures = []
    for path in sorted(item for item in app.rglob("*") if item.is_file()):
        data = path.read_bytes()
        for name, pattern in patterns.items():
            if pattern.search(data):
                failures.append((path.relative_to(app), name))
    return failures

def scan_source(repository_root):
    repository_root = Path(repository_root).resolve()
    scanner_path = Path(__file__).resolve()
    excluded_dirs = {".git", ".build", "DerivedData", "node_modules", "build", ".kilo"}
    credential_extensions = {".p12", ".pfx", ".p8", ".key"}
    failures = []

    for current, directories, filenames in os.walk(repository_root):
        directories[:] = [name for name in directories if name not in excluded_dirs]
        for filename in sorted(filenames):
            path = Path(current) / filename
            if path.is_symlink() or path.resolve() == scanner_path:
                continue
            relative_path = path.relative_to(repository_root)
            if path.suffix.lower() in credential_extensions:
                failures.append((relative_path, "credential file"))
            data = path.read_bytes()
            for name, pattern in SOURCE_FLAGGED_DATA.items():
                if pattern.search(data):
                    failures.append((relative_path, name))

    return failures


def main():
    if len(sys.argv) == 3 and sys.argv[1] == "--source":
        repository_root = Path(sys.argv[2])
        if not repository_root.is_dir():
            print("source directory not found", file=sys.stderr)
            return 2
        failures = scan_source(repository_root)
        if not failures:
            return 0
        print("source privacy check failed:", file=sys.stderr)
        for _, name in failures:
            print(f"  {name} (matched data withheld)", file=sys.stderr)
        return 1

    if len(sys.argv) != 3:
        print(
            "usage: check-release-privacy.py --source REPOSITORY_ROOT "
            "| APP_PATH REPOSITORY_ROOT",
            file=sys.stderr,
        )
        return 2

    app = Path(sys.argv[1])
    repository_root = Path(sys.argv[2])
    if not app.is_dir():
        print(f"app bundle not found: {app}", file=sys.stderr)
        return 2

    failures = scan(app, repository_root)
    if not failures:
        return 0

    print("release privacy check failed:", file=sys.stderr)
    for relative_path, name in failures:
        print(f"  {relative_path}: {name}", file=sys.stderr)
    return 1


if __name__ == "__main__":
    sys.exit(main())