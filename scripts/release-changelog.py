#!/usr/bin/env python3
"""Load Unreleased notes from CHANGELOG.md, or record a release in it.

The `load` subcommand prints the notes and their SHA-256 digest so the
release workflow can publish them. The `record` subcommand inserts a
versioned section from the Unreleased notes, verifying the notes have
not changed since they were loaded (via the digest from `load`).
"""

import argparse
import hashlib
import re
import sys
from pathlib import Path

UNRELEASED_PATTERN = re.compile(r"(?ms)^## Unreleased[ \t]*\r?\n(.*?)(?=^## |\Z)")


def notes_digest(notes: str) -> str:
    return hashlib.sha256(notes.encode("utf-8")).hexdigest()


def load_notes(changelog: str) -> str:
    match = UNRELEASED_PATTERN.search(changelog)
    if match is None:
        raise SystemExit("CHANGELOG.md is missing a level-two Unreleased section")
    notes = match.group(1).strip()
    if not notes:
        raise SystemExit("CHANGELOG.md Unreleased section is empty")
    return notes


def load_command(args) -> int:
    notes = load_notes(Path(args.changelog).read_text())
    Path(args.notes_file).write_text(notes + "\n")
    if args.output_file:
        with open(args.output_file, "a", encoding="utf-8") as output:
            output.write(f"notes_sha={notes_digest(notes)}\n")
    return 0


def record_command(args) -> int:
    if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", args.version):
        raise SystemExit(f"Invalid release version: {args.version!r}")
    if not re.fullmatch(r"[0-9a-f]{64}", args.expected_sha):
        raise SystemExit("Missing or invalid changelog notes digest")

    path = Path(args.changelog)
    changelog = path.read_text()
    version_pattern = re.compile(
        rf"(?ms)^## {re.escape(args.version)}[ \t]*\r?\n(.*?)(?=^## |\Z)"
    )
    unreleased_matches = list(UNRELEASED_PATTERN.finditer(changelog))
    version_matches = list(version_pattern.finditer(changelog))
    if len(unreleased_matches) > 1 or len(version_matches) > 1:
        raise SystemExit("CHANGELOG.md has duplicate release headings")

    if version_matches:
        if notes_digest(version_matches[0].group(1).strip()) != args.expected_sha:
            raise SystemExit(f"CHANGELOG.md already has a different {args.version} section")
        print(f"CHANGELOG.md already records {args.version}; skipping update")
        return 0

    if len(unreleased_matches) != 1:
        raise SystemExit("CHANGELOG.md must contain exactly one Unreleased section")
    section = unreleased_matches[0]
    notes = section.group(1).strip()
    if not notes or notes_digest(notes) != args.expected_sha:
        raise SystemExit(
            "CHANGELOG.md Unreleased notes changed since release notes were generated"
        )

    suffix = changelog[section.end():]
    separator = "\n\n" if suffix else "\n"
    replacement = f"## Unreleased\n\n## {args.version}\n\n{notes}{separator}"
    updated = changelog[: section.start()] + replacement + suffix
    updated = re.sub(
        r"(?m)^User-visible changes are listed here\. "
        r"No public release tag exists yet\.$",
        "User-visible changes are listed here.",
        updated,
        count=1,
    )
    temporary_path = path.with_name(f".{path.name}.tmp")
    temporary_path.write_text(updated)
    temporary_path.replace(path)
    return 0


def main() -> int:
    parser = argparse.ArgumentParser()
    subparsers = parser.add_subparsers(dest="command", required=True)

    load = subparsers.add_parser("load")
    load.add_argument("--changelog", default="CHANGELOG.md")
    load.add_argument("--notes-file", required=True)
    load.add_argument("--output-file", default=None)
    load.set_defaults(run=load_command)

    record = subparsers.add_parser("record")
    record.add_argument("--changelog", default="CHANGELOG.md")
    record.add_argument("--version", required=True)
    record.add_argument("--expected-sha", required=True)
    record.set_defaults(run=record_command)

    args = parser.parse_args()
    return args.run(args)


if __name__ == "__main__":
    sys.exit(main())
