#!/usr/bin/env bash
set -euo pipefail

repository_root="$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)"
test_root="$repository_root/.test-tmp"
mkdir -p "$test_root"
test_dir="$(mktemp -d "$test_root/release-changelog.XXXXXX")"
trap 'rm -rf "$test_dir"' EXIT

fail() {
    printf '%s\n' "$1" >&2
    exit 1
}

write_changelog() {
    printf '%s\n' \
        '# Changelog' \
        'User-visible changes are listed here. No public release tag exists yet.' \
        '' \
        '## Unreleased' \
        '' \
        '- First feature.' \
        '- Second feature.' \
        '' \
        '## 1.0.0' \
        '' \
        '- Older release.' > "$test_dir/CHANGELOG.md"
}

write_changelog
output_file="$test_dir/github-output.txt"
: > "$output_file"
python3 -B "$repository_root/scripts/release-changelog.py" load \
    --changelog "$test_dir/CHANGELOG.md" \
    --notes-file "$test_dir/release-notes.md" \
    --output-file "$output_file"

expected_notes=$'- First feature.\n- Second feature.'
if [[ "$(cat "$test_dir/release-notes.md")" != "$expected_notes" ]]; then
    fail 'load did not extract the Unreleased notes'
fi

notes_sha="$(sed -n 's/^notes_sha=//p' "$output_file")"
[[ -n "$notes_sha" ]] || fail 'load did not write notes_sha to the output file'

python3 -B "$repository_root/scripts/release-changelog.py" record \
    --changelog "$test_dir/CHANGELOG.md" \
    --version 1.0.1 \
    --expected-sha "$notes_sha"

if ! grep -q '^## 1.0.1$' "$test_dir/CHANGELOG.md"; then
    fail 'record did not insert a versioned section'
fi
if ! grep -q '^- First feature\.$' "$test_dir/CHANGELOG.md"; then
    fail 'record dropped the Unreleased notes'
fi
if ! grep -q '^- Older release\.$' "$test_dir/CHANGELOG.md"; then
    fail 'record dropped the previous release section'
fi
if grep -q 'No public release tag exists yet' "$test_dir/CHANGELOG.md"; then
    fail 'record did not remove the stale "no release tag" claim'
fi
if grep -q '^## Unreleased$' "$test_dir/CHANGELOG.md" && grep -A 2 '^## Unreleased$' "$test_dir/CHANGELOG.md" | grep -q '^- First feature'; then
    fail 'record left the notes under Unreleased'
fi

# Re-recording the same version with the same digest is a no-op.
python3 -B "$repository_root/scripts/release-changelog.py" record \
    --changelog "$test_dir/CHANGELOG.md" \
    --version 1.0.1 \
    --expected-sha "$notes_sha"

# A stale digest (notes changed since load) must fail.
if python3 -B "$repository_root/scripts/release-changelog.py" record \
    --changelog "$test_dir/CHANGELOG.md" \
    --version 1.0.2 \
    --expected-sha 0000000000000000000000000000000000000000000000000000000000000000 2>/dev/null; then
    fail 'record accepted a stale notes digest'
fi

# An empty Unreleased section must fail to load.
printf '%s\n' '# Changelog' '' '## Unreleased' '' '## 1.0.0' '' '- Older.' > "$test_dir/empty.md"
if python3 -B "$repository_root/scripts/release-changelog.py" load \
    --changelog "$test_dir/empty.md" \
    --notes-file "$test_dir/empty-notes.md" 2>/dev/null; then
    fail 'load accepted an empty Unreleased section'
fi

printf '%s\n' 'release-changelog tests passed'
