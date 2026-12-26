#!/usr/bin/env python3
import json
import sys
from pathlib import Path


LOCKFILES = (
    Path("Sidekick.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"),
)


def validate_lockfile(path):
    try:
        document = json.loads(path.read_text())
    except (OSError, json.JSONDecodeError) as error:
        raise ValueError(f"cannot read {path}: {error}") from error
    pins = document.get("pins")
    if not isinstance(pins, list) or not pins:
        raise ValueError(f"{path}: no Swift package pins")
    for pin in pins:
        if not isinstance(pin, dict) or not pin.get("identity") or not pin.get("location"):
            raise ValueError(f"{path}: pin missing identity or location: {pin!r}")
        state = pin.get("state")
        if not isinstance(state, dict) or not state.get("revision"):
            raise ValueError(f"{path}: pin {pin.get('identity')!r} missing revision")


def main():
    missing = [str(path) for path in LOCKFILES if not path.is_file()]
    if missing:
        print("missing Swift package lockfile(s):", ", ".join(missing), file=sys.stderr)
        return 1
    try:
        for path in LOCKFILES:
            validate_lockfile(path)
    except ValueError as error:
        print(error, file=sys.stderr)
        return 1
    print(f"Swift package lockfile is valid ({LOCKFILES[0]})")
    return 0


if __name__ == "__main__":
    sys.exit(main())