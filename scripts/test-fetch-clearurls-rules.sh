#!/bin/sh
# Tests the ClearURLs rules fetch script's local overrides against a
# small upstream-shaped fixture. The script fetches from the network,
# so the tests copy the script into a throwaway tree and stub curl to
# serve the fixture instead.
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
TEST_ROOT=$(mktemp -d "${TMPDIR:-/tmp}/clearurls-fetch-test.XXXXXX")
trap 'rm -rf "$TEST_ROOT"' EXIT HUP INT TERM

fail() {
    printf 'FAIL: %s\n' "$1" >&2
    exit 1
}

mkdir -p "$TEST_ROOT/scripts" "$TEST_ROOT/bin"
cp "$ROOT/scripts/fetch-clearurls-rules.sh" "$TEST_ROOT/scripts/"

cat > "$TEST_ROOT/bin/curl" <<'EOF'
#!/bin/sh
# Stub: write the fixture to the --output path, ignoring the URL.
while [ "$#" -gt 0 ]; do
    case "$1" in
        --output) output=$2; shift 2 ;;
        *) shift ;;
    esac
done
cp "$FIXTURE" "$output"
EOF
chmod +x "$TEST_ROOT/bin/curl"

# Upstream-shaped fixture: the instagram provider without `cnvx`, plus
# a second provider so validation covers more than one entry.
cat > "$TEST_ROOT/fixture.json" <<'EOF'
{"providers":{"instagram":{"urlPattern":"^https?:\\/\\/(?:[a-z0-9-]+\\.)*?instagram\\.com","completeProvider":false,"rules":["igshid","igsh"],"referralMarketing":[],"rawRules":[],"exceptions":[],"redirections":[".*u=([^&]*)"],"forceRedirection":false},"example":{"urlPattern":"^https?:\\/\\/example\\.com","completeProvider":false,"rules":[],"referralMarketing":[],"rawRules":[],"exceptions":[],"redirections":[],"forceRedirection":false}}}
EOF

check_rules() {
    python3 - "$1" <<'PY'
import json
import sys

document = json.load(open(sys.argv[1], encoding="utf-8"))
instagram = document["providers"]["instagram"]
if instagram["rules"] != ["igshid", "igsh", "^cnvx$"]:
    raise SystemExit(f"unexpected instagram rules: {instagram['rules']}")
if document["providers"]["example"]["rules"] != []:
    raise SystemExit("non-instagram providers must be left untouched")
PY
}

fetch() {
    FIXTURE=$TEST_ROOT/fixture.json PATH="$TEST_ROOT/bin:$PATH" \
        sh "$TEST_ROOT/scripts/fetch-clearurls-rules.sh" --force \
        >/dev/null
}

# Fresh download: the overlay is applied exactly once.
fetch
check_rules "$TEST_ROOT/build/generated/Resources/data.min.json"
sha_before=$(shasum -a 256 "$TEST_ROOT/build/generated/Resources/data.min.json" | cut -d' ' -f1)
fetch
check_rules "$TEST_ROOT/build/generated/Resources/data.min.json"
sha_after=$(shasum -a 256 "$TEST_ROOT/build/generated/Resources/data.min.json" | cut -d' ' -f1)
[ "$sha_before" = "$sha_after" ] || fail "re-fetch of an already-overridden file changed it"

# Cache hit: an already-prepared cache is reused unchanged.
sha_before=$(shasum -a 256 "$TEST_ROOT/build/generated/Resources/data.min.json" | cut -d' ' -f1)
FIXTURE=$TEST_ROOT/fixture.json PATH="$TEST_ROOT/bin:$PATH" \
    sh "$TEST_ROOT/scripts/fetch-clearurls-rules.sh" --if-missing >/dev/null
check_rules "$TEST_ROOT/build/generated/Resources/data.min.json"
sha_after=$(shasum -a 256 "$TEST_ROOT/build/generated/Resources/data.min.json" | cut -d' ' -f1)
[ "$sha_before" = "$sha_after" ] || fail "cache hit rewrote an already-prepared cache"

# A cache that fails validation falls through to a fetch.
printf 'not json' > "$TEST_ROOT/build/generated/Resources/data.min.json"
FIXTURE=$TEST_ROOT/fixture.json PATH="$TEST_ROOT/bin:$PATH" \
    sh "$TEST_ROOT/scripts/fetch-clearurls-rules.sh" --if-missing >/dev/null
check_rules "$TEST_ROOT/build/generated/Resources/data.min.json"

# A structurally valid cache without an instagram provider is not
# usable: it must fall through to a fetch, not abort the script.
python3 -c '
import json
document = json.load(open("'"$TEST_ROOT"'/fixture.json"))
del document["providers"]["instagram"]
json.dump(document, open("'"$TEST_ROOT"'/no-instagram.json", "w"))
'
cp "$TEST_ROOT/no-instagram.json" "$TEST_ROOT/build/generated/Resources/data.min.json"
FIXTURE=$TEST_ROOT/fixture.json PATH="$TEST_ROOT/bin:$PATH" \
    sh "$TEST_ROOT/scripts/fetch-clearurls-rules.sh" --if-missing >/dev/null
check_rules "$TEST_ROOT/build/generated/Resources/data.min.json"

# A cache prepared by the previous bare-`cnvx` version is migrated:
# the unanchored rule is replaced, not duplicated.
python3 -c '
import json
document = json.load(open("'"$TEST_ROOT"'/fixture.json"))
document["providers"]["instagram"]["rules"].append("cnvx")
json.dump(document, open("'"$TEST_ROOT"'/legacy-cnvx.json", "w"))
'
cp "$TEST_ROOT/legacy-cnvx.json" "$TEST_ROOT/build/generated/Resources/data.min.json"
FIXTURE=$TEST_ROOT/fixture.json PATH="$TEST_ROOT/bin:$PATH" \
    sh "$TEST_ROOT/scripts/fetch-clearurls-rules.sh" --if-missing >/dev/null
check_rules "$TEST_ROOT/build/generated/Resources/data.min.json"

# A cache holding both forms (bare and anchored) collapses to the
# anchored rule only, without duplicating it.
python3 -c '
import json
document = json.load(open("'"$TEST_ROOT"'/fixture.json"))
document["providers"]["instagram"]["rules"] = ["igshid", "igsh", "cnvx", "^cnvx$"]
json.dump(document, open("'"$TEST_ROOT"'/both-cnvx.json", "w"))
'
cp "$TEST_ROOT/both-cnvx.json" "$TEST_ROOT/build/generated/Resources/data.min.json"
FIXTURE=$TEST_ROOT/fixture.json PATH="$TEST_ROOT/bin:$PATH" \
    sh "$TEST_ROOT/scripts/fetch-clearurls-rules.sh" --if-missing >/dev/null
check_rules "$TEST_ROOT/build/generated/Resources/data.min.json"

printf 'fetch-clearurls-rules.sh tests passed\n'
