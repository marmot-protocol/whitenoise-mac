# Local verification mirror of .github/workflows/mac-ci.yml.
# Keep the recipes below in sync with that workflow so `just precommit`
# stays a faithful predictor of the full CI lane.
#
# Pull requests into `develop` run only `Static checks` (`just checks`) on CI
# so macOS runners stay unblocked; the full single-lane pipeline runs on
# `develop` / `master` pushes and PRs targeting `master`. That makes local
# `just precommit` the real pre-merge gate:
#
#   CI job "Static checks" -> just checks        (lint, locales, sanity, channel-check)
#   CI job "Full CI"       -> just precommit     (checks, test, build-release)
#
# Daily and for pull requests into `master`, Full CI also runs `just build-direct`.
#
# While iterating, run `just checks` and `just test-only <Suite...>` for the
# changed area and its dependent suites, then run `just precommit` once reviews
# are done and right before opening or merging a PR.
#
# CI's "PR Checks" is only an aggregate gate over the active lane.

PROJECT := "whitenoise-mac.xcodeproj"
# Production's scheme also runs and tests the development app: its Debug is `White Noise Dev`.
SCHEME := "whitenoise-mac (Production)"
STAGING_SCHEME := "whitenoise-mac (Staging)"
DIRECT_SCHEME := "whitenoise-mac (Direct)"
DESTINATION := "platform=macOS"

# How local builds that run (`just run`, `just run-staging`, `just test`) are signed. macOS keys
# what it grants an ad-hoc signed app (Removable Volumes for a checkout on an external disk,
# notifications, keychain "Always Allow") to that one binary, so an unsigned build forgets every
# grant on the next rebuild and a remote or unattended run stalls on a prompt nobody answers.
# Signed with the developer's own Apple Development identity, the grant follows the team and bundle
# id instead and survives rebuilds. Everything else stays as unsigned: no entitlements, no App
# Sandbox, no hardened runtime, so the app keeps its Application Support data and the tests keep
# reading the repo. With no such identity (CI, another Mac), or with WN_UNSIGNED=1, it builds
# unsigned as before. Release builds and CI never use this.
LOCAL_SIGNING := `team=""; if [ -z "${WN_UNSIGNED:-}" ] && security find-identity -v -p codesigning 2>/dev/null | grep -q '"Apple Development'; then team="$(security find-certificate -c "Apple Development" -p 2>/dev/null | openssl x509 -noout -subject 2>/dev/null | sed -n 's/.*OU *= *\([A-Z0-9]*\).*/\1/p')"; fi; if [ -n "$team" ]; then echo "DEVELOPMENT_TEAM=$team CODE_SIGN_IDENTITY=\"Apple Development\" CODE_SIGN_STYLE=Manual PROVISIONING_PROFILE_SPECIFIER= CODE_SIGN_ENTITLEMENTS= CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO ENABLE_APP_SANDBOX=NO ENABLE_HARDENED_RUNTIME=NO ENABLE_USER_SELECTED_FILES= ENABLE_FILE_ACCESS_DOWNLOADS_FOLDER="; else echo "CODE_SIGNING_ALLOWED=NO"; fi`

# Shared local build caches so Xcode CAS caching (`COMPILATION_CACHE_ENABLE_CACHING=YES` with
# `SWIFT_ENABLE_PREFIX_MAPPING=YES` for cross-worktree hits), skipped CLI index-store writes
# (`COMPILER_INDEX_STORE_ENABLE=NO`), and a single SwiftPM `SourcePackages` directory survive
# branch switches, flag changes, and fresh git worktrees without re-cloning Sparkle, re-extracting
# the 234 MB MarmotKit binary artifact, or cold-recompiling every Swift file.
# Disabled automatically on CI; opt out locally with WN_COMPILATION_CACHE=0, WN_INDEX_STORE=1, or
# WN_SOURCE_PACKAGES_DIR="".
BUILD_CACHE_ARGS := `args=""; if [ -z "${CI:-}" ] && [ -z "${GITHUB_ACTIONS:-}" ]; then if [ "${WN_INDEX_STORE:-0}" != "1" ]; then args="$args COMPILER_INDEX_STORE_ENABLE=NO"; fi; if [ "${WN_COMPILATION_CACHE:-1}" != "0" ]; then cas_dir="${WN_COMPILATION_CACHE_DIR-$HOME/Library/Caches/whitenoise-mac/CompilationCache}"; mkdir -p "$cas_dir" 2>/dev/null || true; args="$args COMPILATION_CACHE_ENABLE_CACHING=YES COMPILATION_CACHE_CAS_PATH=\"$cas_dir\" COMPILATION_CACHE_KEEP_CAS_DIRECTORY=YES COMPILATION_CACHE_LIMIT_SIZE=${WN_COMPILATION_CACHE_LIMIT:-8000000000} SWIFT_ENABLE_COMPILE_CACHE=YES CLANG_ENABLE_COMPILE_CACHE=YES SWIFT_ENABLE_EXPLICIT_MODULES=YES CLANG_ENABLE_EXPLICIT_MODULES=YES SWIFT_ENABLE_PREFIX_MAPPING=YES SWIFT_ENABLE_PROJECT_PREFIX_MAPPING=YES CLANG_ENABLE_PREFIX_MAPPING=YES CLANG_ENABLE_PROJECT_PREFIX_MAPPING=YES"; fi; spm_dir="${WN_SOURCE_PACKAGES_DIR-$HOME/Library/Caches/whitenoise-mac/SourcePackages}"; if [ -n "$spm_dir" ]; then mkdir -p "$spm_dir" 2>/dev/null || true; args="$args -clonedSourcePackagesDirPath \"$spm_dir\""; fi; fi; echo "$args"`

# Source roots checked by swift-format (matches the "Swift format lint" CI step).
SWIFT_PATHS := "whitenoise-mac whitenoise-macTests whitenoise-macUITests"

default: precommit

# List available recipes
help:
    @just --list

# Run the full verification gate locally (mirrors CI's Full CI lane, cheapest-first)
precommit: checks test build-release
    @echo ""
    @echo "✅ precommit passed — ready for PR / merge."

# CI job: Static checks — the checks that need no compile of their own (run in parallel)
checks:
    #!/usr/bin/env bash
    set -euo pipefail
    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' EXIT
    just lint >"$tmp/lint.log" 2>&1 & p_lint=$!
    just locales >"$tmp/locales.log" 2>&1 & p_locales=$!
    just sanity >"$tmp/sanity.log" 2>&1 & p_sanity=$!
    just channel-check >"$tmp/channel.log" 2>&1 & p_channel=$!
    rc=0
    for item in "lint:$p_lint" "locales:$p_locales" "sanity:$p_sanity" "channel-check:$p_channel"; do
        name="${item%%:*}"
        pid="${item##*:}"
        log="$tmp/${name%-check}.log"
        if wait "$pid"; then
            cat "$log"
        else
            echo "=== $name FAILED ===" >&2
            cat "$log" >&2
            rc=1
        fi
    done
    exit "$rc"

# Fast iteration checks: lint only changed Swift files plus locales, sanity, and channel-check in parallel
checks-fast BASE="origin/develop":
    #!/usr/bin/env bash
    set -euo pipefail
    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' EXIT
    just lint-changed "{{BASE}}" >"$tmp/lint.log" 2>&1 & p_lint=$!
    just locales >"$tmp/locales.log" 2>&1 & p_locales=$!
    just sanity >"$tmp/sanity.log" 2>&1 & p_sanity=$!
    just channel-check >"$tmp/channel.log" 2>&1 & p_channel=$!
    rc=0
    for item in "lint-changed:$p_lint" "locales:$p_locales" "sanity:$p_sanity" "channel-check:$p_channel"; do
        name="${item%%:*}"
        pid="${item##*:}"
        log="$tmp/${name%%-*}.log"
        if wait "$pid"; then
            cat "$log"
        else
            echo "=== $name FAILED ===" >&2
            cat "$log" >&2
            rc=1
        fi
    done
    exit "$rc"

# CI step: Swift format lint (strict — warnings fail the build)
lint:
    xcrun swift-format lint \
        --configuration .swift-format \
        --recursive \
        --parallel \
        --strict \
        {{SWIFT_PATHS}}

# Fast iteration lint: check only Swift files changed vs BASE (or all files if .swift-format changed)
lint-changed BASE="origin/develop":
    #!/usr/bin/env bash
    set -euo pipefail
    base_ref="{{BASE}}"
    if ! git rev-parse --verify --quiet "$base_ref" >/dev/null; then
        base_ref="HEAD"
    fi
    if git diff --name-only "$base_ref" -- .swift-format | grep -q . \
        || git diff --name-only -- .swift-format | grep -q .; then
        exec just lint
    fi
    files=()
    while IFS= read -r f; do
        [[ -n "$f" && -f "$f" ]] && files+=("$f")
    done < <(
        {
            git diff --name-only --diff-filter=ACMRT "$base_ref" -- {{SWIFT_PATHS}}
            git ls-files --others --exclude-standard -- {{SWIFT_PATHS}}
        } | grep '\.swift$' | sort -u
    )
    if [[ ${#files[@]} -eq 0 ]]; then
        echo "No changed Swift files to lint."
        exit 0
    fi
    xcrun swift-format lint \
        --configuration .swift-format \
        --parallel \
        --strict \
        "${files[@]}"

# Rewrite sources in place to satisfy `just lint`
autofix:
    xcrun swift-format format \
        --configuration .swift-format \
        --recursive \
        --parallel \
        --in-place \
        {{SWIFT_PATHS}}
    @echo ""
    @echo "Formatting applied. Re-run 'just lint' to confirm nothing is left."

# CI step: String Catalog translation coverage
locales *ARGS:
    scripts/ci/check-localizations.sh {{ARGS}}

# CI step: macOS project sanity checks
sanity:
    scripts/ci/macos-sanity-checks.sh

# Build the Debug app and unit-test bundle once (use before `just test-retest` or `just test-fast`)
build-tests:
    xcodebuild build-for-testing \
        -project "{{PROJECT}}" \
        -scheme "{{SCHEME}}" \
        -testPlan PR \
        -destination "{{DESTINATION}}" \
        -enableCodeCoverage NO \
        {{BUILD_CACHE_ARGS}} \
        {{LOCAL_SIGNING}}

# Fails loudly if all filters together match 0 tests (functions need trailing '()').
# Example: just test-only TimelineTests TranscriptTableViewTests
#          just test-only 'TimelineTests/someTestName()'
# Run targeted test suite(s) or function(s) during local iteration
[positional-arguments]
test-only +TARGETS:
    #!/usr/bin/env bash
    set -euo pipefail
    args=()
    for target in "$@"; do
        if [[ "$target" == whitenoise-macTests/* ]]; then
            args+=("-only-testing:$target")
        else
            args+=("-only-testing:whitenoise-macTests/$target")
        fi
    done
    log="$(mktemp)"
    trap 'rm -f "$log"' EXIT
    xcodebuild test \
        -project "{{PROJECT}}" \
        -scheme "{{SCHEME}}" \
        -testPlan PR \
        -destination "{{DESTINATION}}" \
        -enableCodeCoverage NO \
        {{BUILD_CACHE_ARGS}} \
        {{LOCAL_SIGNING}} \
        "${args[@]}" 2>&1 | tee "$log"
    if ! grep -Eq 'Executed [1-9][0-9]* tests?|Test run with [1-9][0-9]* tests?' "$log"; then
        echo "error: filter matched 0 tests — check suite/function names (functions need trailing '()')." >&2
        exit 1
    fi

# Re-run targeted unit tests without rebuilding (~4s vs ~35s for `just test-only`).
# Run `just build-tests` once after editing Swift code, then call `just test-retest` across suites.
[positional-arguments]
test-retest +TARGETS:
    #!/usr/bin/env bash
    set -euo pipefail
    args=()
    for target in "$@"; do
        if [[ "$target" == whitenoise-macTests/* ]]; then
            args+=("-only-testing:$target")
        else
            args+=("-only-testing:whitenoise-macTests/$target")
        fi
    done
    log="$(mktemp)"
    trap 'rm -f "$log"' EXIT
    xcodebuild test-without-building \
        -project "{{PROJECT}}" \
        -scheme "{{SCHEME}}" \
        -testPlan PR \
        -destination "{{DESTINATION}}" \
        -enableCodeCoverage NO \
        {{BUILD_CACHE_ARGS}} \
        {{LOCAL_SIGNING}} \
        "${args[@]}" 2>&1 | tee "$log"
    if ! grep -Eq 'Executed [1-9][0-9]* tests?|Test run with [1-9][0-9]* tests?' "$log"; then
        echo "error: filter matched 0 tests — check suite/function names (functions need trailing '()')." >&2
        exit 1
    fi

# Direct Swift Testing runner (~1s per suite, works even in headless SSH sessions without
# testmanagerd). Pass `--build` to rebuild first; uses Swift Testing `--filter` regexes.
# Note: HostedViewWindow / AppKit UI suites still require a graphical session (`just test-retest`).
[positional-arguments]
test-fast +ARGS:
    scripts/test-fast.sh "$@"

# CI step: Unit tests (PR test plan, full suite; matches CI's -enableCodeCoverage NO)
test:
    rm -rf TestResults.xcresult
    xcodebuild test \
        -project "{{PROJECT}}" \
        -scheme "{{SCHEME}}" \
        -testPlan PR \
        -destination "{{DESTINATION}}" \
        -resultBundlePath TestResults.xcresult \
        -enableCodeCoverage NO \
        {{BUILD_CACHE_ARGS}} \
        {{LOCAL_SIGNING}}

# Optional local diagnostic: run full unit tests with coverage instrumentation for `just coverage`
test-coverage:
    rm -rf TestResults.xcresult
    xcodebuild test \
        -project "{{PROJECT}}" \
        -scheme "{{SCHEME}}" \
        -testPlan PR \
        -destination "{{DESTINATION}}" \
        -resultBundlePath TestResults.xcresult \
        -enableCodeCoverage YES \
        {{BUILD_CACHE_ARGS}} \
        {{LOCAL_SIGNING}}

# CI step: Release build smoke (arm64; skips unused dSYM & coverage mapping)
build-release:
    xcodebuild build \
        -project "{{PROJECT}}" \
        -scheme "{{SCHEME}}" \
        -configuration Release \
        -destination "{{DESTINATION}}" \
        ARCHS=arm64 \
        ONLY_ACTIVE_ARCH=NO \
        DEBUG_INFORMATION_FORMAT=dwarf \
        ENABLE_CODE_COVERAGE=NO \
        CLANG_COVERAGE_MAPPING=NO \
        {{BUILD_CACHE_ARGS}} \
        CODE_SIGNING_ALLOWED=NO

# CI step: Direct DMG (Sparkle 2) Release build smoke (arm64, unsigned; daily and PRs into master)
build-direct:
    xcodebuild build \
        -project "{{PROJECT}}" \
        -scheme "{{DIRECT_SCHEME}}" \
        -configuration Release \
        -destination "{{DESTINATION}}" \
        ARCHS=arm64 \
        ONLY_ACTIVE_ARCH=NO \
        DEBUG_INFORMATION_FORMAT=dwarf \
        ENABLE_CODE_COVERAGE=NO \
        CLANG_COVERAGE_MAPPING=NO \
        {{BUILD_CACHE_ARGS}} \
        CODE_SIGNING_ALLOWED=NO

# Optional local diagnostic (not part of precommit or CI): reads the
# TestResults.xcresult bundle `just test-coverage` leaves behind.
# Report line coverage of the app target
coverage *ARGS:
    scripts/ci/coverage.sh {{ARGS}}

# Debug is the development flavor (`White Noise Dev`, bundle id dev.ipf.whitenoise.mac.dev), so it
# never touches an installed White Noise's data. Replaces any running White Noise Dev so exactly one
# instance is up (AGENTS.md). Built unsigned, so no entitlements apply and the app runs unsandboxed:
# its data lives in ~/Library/Application Support/White Noise Dev, not the sandbox container a
# team-signed Xcode ⌘R build uses. The two hold different accounts. `just reset-dev` wipes both.
# Extra args go to xcodebuild. Not part of precommit.
# Build Debug and launch the development app
run *ARGS:
    #!/usr/bin/env bash
    set -euo pipefail
    xcodebuild build \
        -project "{{PROJECT}}" \
        -scheme "{{SCHEME}}" \
        -configuration Debug \
        -destination "{{DESTINATION}}" \
        -derivedDataPath build \
        ENABLE_CODE_COVERAGE=NO \
        CLANG_COVERAGE_MAPPING=NO \
        {{BUILD_CACHE_ARGS}} \
        {{LOCAL_SIGNING}} \
        {{ARGS}}
    if pgrep -x "White Noise Dev" >/dev/null; then
        osascript -e 'tell application id "dev.ipf.whitenoise.mac.dev" to quit'
        while pgrep -x "White Noise Dev" >/dev/null; do sleep 0.2; done
    fi
    open "build/Build/Products/Debug/White Noise Dev.app"

# Same as `reset-staging`, for the development app `just run` and Xcode's Debug build make.
# Production's and staging's data use different names and are never touched.
# Wipe all development app data
reset-dev:
    #!/usr/bin/env bash
    set -euo pipefail
    if pgrep -x "White Noise Dev" >/dev/null; then
        osascript -e 'tell application id "dev.ipf.whitenoise.mac.dev" to quit'
        while pgrep -x "White Noise Dev" >/dev/null; do sleep 0.2; done
    fi
    container="$HOME/Library/Containers/dev.ipf.whitenoise.mac.dev"
    if [ -e "$container" ] && ! rm -rf "$container" 2>/dev/null; then
        echo "warning: macOS refused to delete $container; grant your terminal App Management /" >&2
        echo "Full Disk Access, or delete it in Finder." >&2
    fi
    rm -rf "$HOME/Library/Application Support/White Noise Dev"
    defaults delete dev.ipf.whitenoise.mac.dev >/dev/null 2>&1 || true
    for service in com.marmot.whitenoise.dev dev.ipf.whitenoise.media-cache.dev; do
        while security delete-generic-password -s "$service" >/dev/null 2>&1; do :; done
    done
    echo "Development data removed. Production (dev.ipf.whitenoise.mac) was not touched."

# Same as `run`, for the side-by-side staging app (`White Noise Staging`, bundle id
# dev.ipf.whitenoise.mac.staging). It has its own data directory and keychain services, so
# `just reset-staging` wipes it without touching production. Extra args go to xcodebuild.
# Build Debug-Staging and launch the staging app
run-staging *ARGS:
    #!/usr/bin/env bash
    set -euo pipefail
    xcodebuild build \
        -project "{{PROJECT}}" \
        -scheme "{{STAGING_SCHEME}}" \
        -configuration Debug-Staging \
        -destination "{{DESTINATION}}" \
        -derivedDataPath build \
        ENABLE_CODE_COVERAGE=NO \
        CLANG_COVERAGE_MAPPING=NO \
        {{BUILD_CACHE_ARGS}} \
        {{LOCAL_SIGNING}} \
        {{ARGS}}
    if pgrep -x "White Noise Staging" >/dev/null; then
        osascript -e 'tell application id "dev.ipf.whitenoise.mac.staging" to quit'
        while pgrep -x "White Noise Staging" >/dev/null; do sleep 0.2; done
    fi
    open "build/Build/Products/Debug-Staging/White Noise Staging.app"

# Deletes every byte the staging app keeps -- its sandbox container (signed builds), its
# unsandboxed Application Support directory (`just run-staging`) and its keychain items -- so the
# next launch starts from scratch. Production's data uses different names and is never touched.
# Keys a team-signed build put in the data-protection keychain are out of `security`'s reach; they
# are staging-only and orphaned once the container is gone.
# Wipe all staging app data
reset-staging:
    #!/usr/bin/env bash
    set -euo pipefail
    if pgrep -x "White Noise Staging" >/dev/null; then
        osascript -e 'tell application id "dev.ipf.whitenoise.mac.staging" to quit'
        while pgrep -x "White Noise Staging" >/dev/null; do sleep 0.2; done
    fi
    container="$HOME/Library/Containers/dev.ipf.whitenoise.mac.staging"
    if [ -e "$container" ] && ! rm -rf "$container" 2>/dev/null; then
        echo "warning: macOS refused to delete $container; grant your terminal App Management /" >&2
        echo "Full Disk Access, or delete it in Finder." >&2
    fi
    rm -rf "$HOME/Library/Application Support/White Noise Staging"
    defaults delete dev.ipf.whitenoise.mac.staging >/dev/null 2>&1 || true
    for service in com.marmot.whitenoise.staging dev.ipf.whitenoise.media-cache.staging; do
        while security delete-generic-password -s "$service" >/dev/null 2>&1; do :; done
    done
    echo "Staging data removed. Production (dev.ipf.whitenoise.mac) was not touched."

# Repin MarmotKit to a published mdk release (version or full master SHA).
# Not part of precommit — run it deliberately when moving the core.
sync-bindings REF:
    scripts/sync-bindings.sh {{REF}}

# A no-op when it is already pinned. The daily "MarmotKit RC bump" workflow runs this.
# develop / staging: pin the latest verified MarmotKit RC from mdk's rc-meta branch
sync-rc *ARGS:
    scripts/sync-rc.sh {{ARGS}}

# master / production: swap the pinned RC for the Stable release mdk promoted from it
promote-stable *VERSION:
    scripts/promote-stable.sh {{VERSION}}

# master / production: create an immutable annotated v<version> tag on origin/master
tag-release *ARGS:
    scripts/tag-release.sh {{ARGS}}

# CI step: the branch may pin this MarmotKit channel (master: Stable only)
channel-check *BRANCH:
    scripts/ci/check-marmotkit-channel.sh {{BRANCH}}

# CI step: Show Xcode environment (informational; not part of precommit)
env:
    sw_vers
    xcodebuild -version
    xcodebuild -showsdks
    xcodebuild -list -project "{{PROJECT}}"
    xcodebuild -showTestPlans -project "{{PROJECT}}" -scheme "{{SCHEME}}"
