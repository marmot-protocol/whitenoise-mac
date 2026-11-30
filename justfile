# Local mirror of .github/workflows/mac-ci.yml.
# Keep the recipes below in sync with that workflow so `just precommit`
# stays a faithful predictor of the GitHub Actions result.
#
# CI runs these as four independent jobs in parallel; `just precommit` runs the
# same work serially, cheapest-first, so a formatting slip fails in seconds
# instead of after a Release build. The recipes map one-to-one:
#
#   CI job "Static checks"   -> just checks   (lint, locales, sanity, channel-check)
#   CI job "Unit tests"      -> just test
#   CI job "Release build"   -> just build-release
#   CI job "Static analysis" -> just analyze
#   CI job "Coverage"        -> just coverage
#
# `just coverage` mirrors only the measuring half of that job. CI additionally
# compares the number against master's, which needs a baseline that lives in a
# GitHub Actions artifact -- so a green `just precommit` predicts the coverage
# figure CI will print, not the verdict it will reach on the delta.
#
# CI's "PR Checks" is only an aggregate gate over the five; it has no local
# counterpart beyond `just precommit` itself.

PROJECT := "whitenoise-mac.xcodeproj"
# Production's scheme also runs and tests the development app: its Debug is `White Noise Dev`.
SCHEME := "whitenoise-mac (Production)"
STAGING_SCHEME := "whitenoise-mac (Staging)"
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

# Source roots checked by swift-format (matches the "Swift format lint" CI step).
SWIFT_PATHS := "whitenoise-mac whitenoise-macTests whitenoise-macUITests"

default: precommit

# List available recipes
help:
    @just --list

# Run everything CI runs on a PR — all five jobs, serially
precommit: checks test build-release analyze coverage
    @echo ""
    @echo "✅ precommit passed — mac-ci.yml should be green."

# CI job: Static checks — the checks that need no compile of their own
checks: lint locales sanity channel-check

# CI step: Swift format lint (strict — warnings fail the build)
lint:
    xcrun swift-format lint \
        --configuration .swift-format \
        --recursive \
        --parallel \
        --strict \
        {{SWIFT_PATHS}}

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

# CI step: Unit tests (PR test plan, with code coverage)
test:
    rm -rf TestResults.xcresult
    xcodebuild test \
        -project "{{PROJECT}}" \
        -scheme "{{SCHEME}}" \
        -testPlan PR \
        -destination "{{DESTINATION}}" \
        -resultBundlePath TestResults.xcresult \
        -enableCodeCoverage YES \
        {{LOCAL_SIGNING}}

# CI step: Release build smoke (arm64)
build-release:
    xcodebuild build \
        -project "{{PROJECT}}" \
        -scheme "{{SCHEME}}" \
        -configuration Release \
        -destination "{{DESTINATION}}" \
        ARCHS=arm64 \
        ONLY_ACTIVE_ARCH=NO \
        CODE_SIGNING_ALLOWED=NO

# CI job: Static analysis — analyze the Debug build
analyze:
    xcodebuild analyze \
        -project "{{PROJECT}}" \
        -scheme "{{SCHEME}}" \
        -configuration Debug \
        -destination "{{DESTINATION}}" \
        CODE_SIGNING_ALLOWED=NO

# Reads the TestResults.xcresult bundle `just test` leaves behind, so run that
# first. Pass --min N to gate on an absolute floor locally; CI gates on the
# delta against master instead.
# CI job: Coverage — line coverage of the app target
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
        {{LOCAL_SIGNING}} \
        {{ARGS}}
    if pgrep -x "White Noise Dev" >/dev/null; then
        osascript -e 'tell application id "dev.ipf.whitenoise.mac.dev" to quit'
        while pgrep -x "White Noise Dev" >/dev/null; do sleep 0.2; done
    fi
    open "build/Build/Products/Debug/White Noise Dev.app"

# Same as `run`, but launches on the DEBUG-only `-uiFixture showcase` demo: three signed-in
# profiles (Mara Vale, Theo Alder, June Calder) with chats, attachments, a poll and the chat-list
# states, on an in-memory fake runtime. Offline and identical on every launch; its data lives in a
# fresh temporary directory, so it never reads or writes White Noise Dev's accounts (only its
# preferences, as any Debug launch does). Replaces any running White Noise Dev, so exactly one
# instance is up. Extra args go to xcodebuild. Not part of precommit.
# Build Debug and launch the development app on the showcase demo data
demo *ARGS:
    #!/usr/bin/env bash
    set -euo pipefail
    xcodebuild build \
        -project "{{PROJECT}}" \
        -scheme "{{SCHEME}}" \
        -configuration Debug \
        -destination "{{DESTINATION}}" \
        -derivedDataPath build \
        CODE_SIGNING_ALLOWED=NO \
        {{ARGS}}
    if pgrep -x "White Noise Dev" >/dev/null; then
        osascript -e 'tell application id "dev.ipf.whitenoise.mac.dev" to quit'
        while pgrep -x "White Noise Dev" >/dev/null; do sleep 0.2; done
    fi
    open "build/Build/Products/Debug/White Noise Dev.app" --args -uiFixture showcase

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
