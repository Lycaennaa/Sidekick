#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
URL=https://gitlab.com/ClearURLs/rules/-/raw/master/data.min.json
OUTPUT=$ROOT/build/generated/Resources/data.min.json
MODE=${1:---if-missing}

case "$MODE" in
    --if-missing|--force) ;;
    *)
        printf 'usage: %s [--if-missing|--force]\n' "$0" >&2
        exit 2
        ;;
esac

# Validates a ClearURLs rules file and applies the local additions on top
# of the upstream rules, writing the file back only when an addition
# changed it. Upstream has no instagram rule for the `cnvx` tracking
# parameter, so it is added here rather than editing a generated copy
# that the next fetch overwrites. The rule is anchored: parameter
# matching is unanchored and case-insensitive, so a bare `cnvx` would
# also strip `xcnvx`, `cnvx2`, and similar names. The rules file is
# rewritten compactly to keep the bundled resource minified.
prepare_rules() {
    python3 - "$1" <<'PY'
import json
import sys
from pathlib import Path


def fail(message):
    raise SystemExit(message)


try:
    document = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
except (OSError, UnicodeError, json.JSONDecodeError) as error:
    fail(f"invalid ClearURLs rules JSON: {error}")

providers = document.get("providers") if isinstance(document, dict) else None
if not isinstance(providers, dict) or not providers:
    fail("ClearURLs rules must contain a non-empty providers object")
for name, provider in providers.items():
    if not isinstance(name, str) or not isinstance(provider, dict):
        fail("ClearURLs provider entries must be named objects")
    if not isinstance(provider.get("urlPattern"), str):
        fail(f"ClearURLs provider {name!r} has no string urlPattern")

instagram = providers.get("instagram")
rules = instagram.get("rules") if isinstance(instagram, dict) else None
if not isinstance(rules, list) or not all(isinstance(rule, str) for rule in rules):
    fail("ClearURLs instagram provider has no string rules list")
if "^cnvx$" not in rules or "cnvx" in rules:
    # Drop the bare `cnvx` form added by earlier versions: matching is
    # unanchored, so it also stripped names merely containing `cnvx`.
    rules[:] = [rule for rule in rules if rule != "cnvx"]
    if "^cnvx$" not in rules:
        rules.append("^cnvx$")
    # Stage beside the destination and rename, so a killed write can
    # never leave a truncated rules file behind.
    temporary = Path(sys.argv[1]).with_name(Path(sys.argv[1]).name + ".tmp")
    temporary.write_text(
        json.dumps(document, separators=(",", ":"), ensure_ascii=True) + "\n",
        encoding="utf-8",
    )
    temporary.replace(sys.argv[1])
PY
}

if [ "$MODE" = --if-missing ] && [ -s "$OUTPUT" ]; then
    if prepare_rules "$OUTPUT"; then
        printf 'Using cached ClearURLs rules: '
        shasum -a 256 "$OUTPUT"
        exit 0
    fi
fi

mkdir -p "$(dirname -- "$OUTPUT")"
temporary=$(mktemp "$OUTPUT.tmp.XXXXXX")
cleanup() {
    if [ -n "$temporary" ]; then
        rm -f "$temporary"
    fi
}
trap cleanup EXIT HUP INT TERM

printf 'Fetching ClearURLs rules from %s\n' "$URL"
curl --fail --location --silent --show-error \
    --connect-timeout 15 --max-time 120 --max-filesize 33554432 \
    --proto '=https' --proto-redir '=https' \
    --retry 2 --retry-delay 1 \
    "$URL" --output "$temporary"
prepare_rules "$temporary"
mv "$temporary" "$OUTPUT"
temporary=
printf 'Fetched ClearURLs rules SHA-256: '
shasum -a 256 "$OUTPUT"
