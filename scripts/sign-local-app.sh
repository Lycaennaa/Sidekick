#!/bin/sh
set -eu
app_path=${1:?Usage: scripts/sign-local-app.sh /path/to/Sidekick.app}
codesign --force --deep --sign - --preserve-metadata=entitlements,flags,runtime "$app_path"
codesign --force --sign - --identifier com.lycaennaa.sidekick -r "=designated => identifier \"com.lycaennaa.sidekick\"" --preserve-metadata=entitlements,flags,runtime "$app_path"
codesign --verify --deep --strict "$app_path"
codesign --verify --strict -R "=identifier \"com.lycaennaa.sidekick\"" "$app_path"