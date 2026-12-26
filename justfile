# Distill wraps xcodebuild, Swift, SwiftLint, and Cargo, showing useful diagnostics.
# https://github.com/lycaennaa/distill

worktree_root := justfile_directory()
worktree_build_dir := worktree_root + "/build"
derived_data := worktree_build_dir + "/DerivedData"
source_packages := worktree_build_dir + "/SourcePackages"
release_products := derived_data + "/Build/Products/Release"

@setup:
    set -eu; command -v brew >/dev/null 2>&1 || { printf '%s\n' 'Install Homebrew first.' >&2; exit 1; }; if ! command -v xcodegen >/dev/null 2>&1; then HOMEBREW_NO_AUTO_UPDATE=1 brew install xcodegen; fi; if ! command -v swiftlint >/dev/null 2>&1; then HOMEBREW_NO_AUTO_UPDATE=1 brew install swiftlint; fi

@fetch-clearurls:
    sh scripts/fetch-clearurls-rules.sh --if-missing

@generate-project: fetch-clearurls
    xcodegen generate --spec "{{worktree_root}}/project.yml"

@refresh-clearurls:
    sh scripts/fetch-clearurls-rules.sh --force
    xcodegen generate --spec "{{worktree_root}}/project.yml"

@check-project: generate-project

@_app-path dir:
    python3 -c 'import sys; from pathlib import Path; apps = list(Path(sys.argv[1]).glob("*.app")); assert len(apps) == 1, "Expected one app"; print(apps[0])' "{{dir}}"

# Run an xcodebuild action via distill when available, else xcodebuild directly.
# action: build|test; extra: trailing xcodebuild args (e.g. -parallel-testing-enabled NO).
@_xcode action scheme configuration extra='':
    if command -v distill >/dev/null 2>&1; then distill xcode {{action}} -- -project Sidekick.xcodeproj -scheme {{scheme}} -configuration {{configuration}} -derivedDataPath "{{derived_data}}" -clonedSourcePackagesDirPath "{{source_packages}}" {{extra}}; else xcodebuild -project Sidekick.xcodeproj -scheme {{scheme}} -configuration {{configuration}} -derivedDataPath "{{derived_data}}" -clonedSourcePackagesDirPath "{{source_packages}}" {{extra}} {{action}}; fi

@build: generate-project
    just _xcode build sidekick Debug 'CODE_SIGNING_ALLOWED=YES CODE_SIGNING_REQUIRED=YES CODE_SIGN_IDENTITY=-'
    sh scripts/sign-local-app.sh "{{derived_data}}/Build/Products/Debug/Sidekick.app"

@run: build
    open "$(just _app-path "{{derived_data}}/Build/Products/Debug")"

@build-release: generate-project
    just _xcode build sidekick Release 'CODE_SIGNING_ALLOWED=YES CODE_SIGNING_REQUIRED=YES CODE_SIGN_IDENTITY=-'
    sh scripts/sign-local-app.sh "{{release_products}}/Sidekick.app"

@build-release-open: build-release
    open "{{release_products}}/Sidekick.app"

@build-release-move: build-release
    app_path="$(just _app-path "{{release_products}}")" && destination="/Applications/$(basename "$app_path")" && sh scripts/replace-release-app.sh "$app_path" "$destination"

@build-release-omv: build-release
    app_path="$(just _app-path "{{release_products}}")" && destination="/Applications/$(basename "$app_path")" && sh scripts/replace-release-app.sh "$app_path" "$destination" && open "$destination"

@test-release-app-replacement:
    sh scripts/test-release-app-replacement.sh

@test-fetch-clearurls-rules:
    sh scripts/test-fetch-clearurls-rules.sh

@test-release-workflow-helpers:
    bash scripts/test-release-workflow-helpers.sh

@test-release-changelog:
    bash scripts/test-release-changelog.sh

@test-equicord-release-network: generate-project
    just _xcode test sidekick-network Debug '-parallel-testing-enabled NO CODE_SIGNING_ALLOWED=NO -only-testing:sidekickTests/EquicordReleaseDownloaderTests'

@test: test-justfile generate-project
    just _xcode test sidekick Debug '-parallel-testing-enabled NO CODE_SIGNING_ALLOWED=YES CODE_SIGNING_REQUIRED=YES CODE_SIGN_IDENTITY=-'

@test-permissions: test-justfile generate-project
    just _xcode test permissionSettingsIntegration Debug '-parallel-testing-enabled NO CODE_SIGNING_ALLOWED=YES CODE_SIGNING_REQUIRED=YES CODE_SIGN_IDENTITY=-'

@test-justfile:
    sh justfile_recipe_syntax_test.sh


@lint:
    if command -v distill >/dev/null 2>&1; then distill swift lint -- --config .swiftlint.yml; else swiftlint lint --config .swiftlint.yml; fi

@lint-fix:
    if command -v distill >/dev/null 2>&1; then distill swift lint -- --fix --config .swiftlint.yml; else swiftlint lint --fix --config .swiftlint.yml; fi

@check-package-locks:
    python3 -B scripts/check-package-locks.py

@check-client-id: generate-project
    python3 -B scripts/check-client-id.py

@check: check-project check-package-locks check-client-id lint test test-release-app-replacement test-release-workflow-helpers test-release-changelog test-fetch-clearurls-rules

@ci: check build-release

@package:
    sh scripts/package-release.sh


@clean:
    rm -rf "{{worktree_build_dir}}" "{{worktree_root}}/dist" "{{worktree_root}}/.build/package-derived-data"
