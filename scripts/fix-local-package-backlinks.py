#!/usr/bin/env python3
"""Attach XcodeGen's missing local-package references for BEN3Kit."""
from __future__ import annotations

import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
PROJECT_FILE = ROOT / "Sidekick.xcodeproj" / "project.pbxproj"
LOCAL_PRODUCT_PACKAGES = {
    "BEN3Kit": "BEN3Swift",
    "TiktokenSwiftPort": "TiktokenSwiftPort",
}

LOCAL_REFERENCE_PATTERN = re.compile(
    r'(?m)^[ \t]*(?P<identifier>[A-F0-9]{24}) /\* XCLocalSwiftPackageReference "[^"]+" \*/ = \{\n'
    r'[ \t]*isa = XCLocalSwiftPackageReference;\n'
    r'[ \t]*relativePath = (?P<path>[^;]+);'
)
PRODUCT_BLOCK_PATTERN = re.compile(
    r"(?ms)^(?P<indent>[ \t]*)(?P<identifier>[A-F0-9]{24}) "
    r"/\* (?P<comment>[^*]+) \*/ = \{\n(?P<body>.*?)^(?P=indent)\};"
)
PRODUCT_LINE_PATTERN = re.compile(
    r"(?m)^(?P<indent>[ \t]*)productName = (?P<product>[^;]+);$"
)


def local_package_references(project: str) -> dict[str, str]:
    expected_packages = set(LOCAL_PRODUCT_PACKAGES.values())
    references = {
        Path(match.group("path").strip().strip('"')).name: match.group("identifier")
        for match in LOCAL_REFERENCE_PATTERN.finditer(project)
        if Path(match.group("path").strip().strip('"')).name in expected_packages
    }
    missing = expected_packages - references.keys()
    if missing:
        raise SystemExit(
            f"Missing local Swift package reference(s): {', '.join(sorted(missing))}."
        )
    return references


def link_product_blocks(project: str, references: dict[str, str]) -> tuple[str, int]:
    replacements: list[tuple[int, int, str]] = []
    for match in PRODUCT_BLOCK_PATTERN.finditer(project):
        product_name = match.group("comment").strip()
        package_name = LOCAL_PRODUCT_PACKAGES.get(product_name)
        if package_name is None:
            continue
        body = match.group("body")
        if re.search(r"(?m)^[ \t]*package =", body):
            continue
        product_line = PRODUCT_LINE_PATTERN.search(body)
        if product_line is None or product_line.group("product") != product_name:
            continue
        indent = product_line.group("indent")
        insertion = product_line.start()
        body = body[:insertion] + f"{indent}package = {references[package_name]};\n" + body[insertion:]
        block = match.group(0)
        body_start = match.start("body") - match.start()
        body_end = match.end("body") - match.start()
        replacements.append((match.start(), match.end(), block[:body_start] + body + block[body_end:]))

    for start, end, replacement in reversed(replacements):
        project = project[:start] + replacement + project[end:]
    return project, len(replacements)


def main() -> None:
    project = PROJECT_FILE.read_text(encoding="utf-8")
    references = local_package_references(project)
    updated_project, linked_count = link_product_blocks(project, references)

    for product_name, package_name in LOCAL_PRODUCT_PACKAGES.items():
        blocks = [
            match
            for match in PRODUCT_BLOCK_PATTERN.finditer(updated_project)
            if match.group("comment").strip() == product_name
            and PRODUCT_LINE_PATTERN.search(match.group("body")) is not None
        ]
        if not blocks:
            raise SystemExit(f"No product dependency found for {product_name}.")
        expected_reference = references[package_name]
        if any(
            re.search(r"(?m)^[ \t]*package = " + re.escape(expected_reference) + r";?$", match.group("body")) is None
            for match in blocks
        ):
            raise SystemExit(f"Could not link {product_name} to local package {package_name}.")

    if linked_count:
        temporary_file = PROJECT_FILE.with_name(PROJECT_FILE.name + ".tmp")
        temporary_file.write_text(updated_project, encoding="utf-8")
        temporary_file.replace(PROJECT_FILE)
        print(f"Linked {linked_count} local Swift package product dependencies.")


if __name__ == "__main__":
    main()
