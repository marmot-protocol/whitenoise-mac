#!/usr/bin/env bash
# Fast targeted Swift Testing runner for local iteration (and headless/SSH sessions
# where xcodebuild cannot reach a graphical `testmanagerd` service).
#
# Runs `whitenoise-macTests.xctest` directly inside an APFS copy-on-write clone of the
# already-built `White Noise Dev.app` host, bypassing Xcode's project load, SwiftPM check,
# and testmanagerd handshake (~1s vs ~35s for `just test-only`).
#
# Safety: the runner refuses to execute unless the host bundle carries
# `WhiteNoiseBuildFlavor == "development"` and bundle ID `dev.ipf.whitenoise.mac.dev`,
# and sets `XCTestConfigurationFilePath` so `AppLaunchConfiguration.isUnitTestHost` stays
# true (no real workspace bootstrap or relay connections).
#
# Note: suites that instantiate offscreen AppKit/SwiftUI windows (`HostedViewWindow`)
# still require a graphical login session; use `just test-retest` or `just test` for those.
#
# Usage:
#   scripts/test-fast.sh [--build] [--no-build] <swift-testing-filter-regex>...
#
# Examples:
#   scripts/test-fast.sh ChatListTests
#   scripts/test-fast.sh --build AccountTests 'purgeAllAccountKeys'

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

DO_BUILD=0
EXPLICIT_NO_BUILD=0
FILTERS=()

while [[ $# -gt 0 ]]; do
    case "$1" in
        --build) DO_BUILD=1; shift ;;
        --no-build) EXPLICIT_NO_BUILD=1; shift ;;
        -h|--help)
            sed -n '2,23p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
            exit 0
            ;;
        *) FILTERS+=("$1"); shift ;;
    esac
done

if [[ ${#FILTERS[@]} -eq 0 ]]; then
    echo "usage: scripts/test-fast.sh [--build] [--no-build] <filter-regex>..." >&2
    exit 2
fi

if [[ $DO_BUILD -eq 1 ]]; then
    just build-tests
fi

# Locate BUILT_PRODUCTS_DIR for this checkout's DerivedData without triggering SwiftPM.
resolve_products_dir() {
    local dd_root="$HOME/Library/Developer/Xcode/DerivedData"
    local abs_proj="$ROOT_DIR/whitenoise-mac.xcodeproj"
    local info_plist workspace_path candidate
    if [[ -d "$dd_root" ]]; then
        for info_plist in "$dd_root"/whitenoise-mac-*/info.plist; do
            [[ -f "$info_plist" ]] || continue
            workspace_path="$(/usr/libexec/PlistBuddy -c 'Print :WorkspacePath' "$info_plist" 2>/dev/null || true)"
            if [[ "$workspace_path" == "$abs_proj" ]]; then
                candidate="$(dirname "$info_plist")/Build/Products/Debug"
                if [[ -d "$candidate/White Noise Dev.app" ]]; then
                    printf '%s\n' "$candidate"
                    return 0
                fi
            fi
        done
    fi
    # Fallback to xcodebuild if DerivedData hasn't been discovered yet.
    xcodebuild -project whitenoise-mac.xcodeproj \
        -scheme "whitenoise-mac (Production)" \
        -configuration Debug \
        -showBuildSettings 2>/dev/null |
        awk -F' = ' '/ BUILT_PRODUCTS_DIR /{print $2; exit}'
}

PRODUCTS_DIR="$(resolve_products_dir)"
APP_BUNDLE="$PRODUCTS_DIR/White Noise Dev.app"
TEST_BINARY="$APP_BUNDLE/Contents/PlugIns/whitenoise-macTests.xctest/Contents/MacOS/whitenoise-macTests"

if [[ ! -d "$APP_BUNDLE" || ! -f "$TEST_BINARY" ]]; then
    if [[ $EXPLICIT_NO_BUILD -eq 1 ]]; then
        echo "error: built test host not found under '$PRODUCTS_DIR'; run 'just build-tests' first." >&2
        exit 1
    fi
    echo "==> No built test host found for this worktree; running 'just build-tests' once..." >&2
    just build-tests
    PRODUCTS_DIR="$(resolve_products_dir)"
    APP_BUNDLE="$PRODUCTS_DIR/White Noise Dev.app"
    TEST_BINARY="$APP_BUNDLE/Contents/PlugIns/whitenoise-macTests.xctest/Contents/MacOS/whitenoise-macTests"
fi

DEV_DIR="$(xcode-select -p)"
PLAT_DEV="$DEV_DIR/Platforms/MacOSX.platform/Developer"
SDK_TAG="$(xcrun --show-sdk-version 2>/dev/null || echo unknown)"
CACHE_DIR="${TMPDIR:-/tmp}/wn-test-fast-cache"
mkdir -p "$CACHE_DIR"

read -r -d '' RUNNER_SOURCE <<'SWIFT' || true
import Foundation
import Testing

@main
struct Runner {
    static func main() async {
        guard Bundle.main.infoDictionary?["WhiteNoiseBuildFlavor"] as? String == "development",
            Bundle.main.bundleIdentifier == "dev.ipf.whitenoise.mac.dev"
        else {
            fputs("error: refusing to run outside White Noise Dev test host\n", stderr)
            exit(70)
        }
        setenv("XCTestConfigurationFilePath", "/dev/null", 1)
        let bundle =
            Bundle.main.bundlePath
            + "/Contents/PlugIns/whitenoise-macTests.xctest/Contents/MacOS/whitenoise-macTests"
        guard dlopen(bundle, RTLD_NOW | RTLD_GLOBAL) != nil else {
            fputs("error: cannot load test bundle: \(String(cString: dlerror()))\n", stderr)
            exit(71)
        }
        let code: CInt = await Testing.__swiftPMEntryPoint()
        exit(code)
    }
}
SWIFT

RUNNER_KEY="$(printf '%s\n%s\n%s\n' "$DEV_DIR" "$SDK_TAG" "$RUNNER_SOURCE" | shasum -a 256 | awk '{print substr($1,1,12)}')"
RUNNER_BIN="$CACHE_DIR/wn-tests-$SDK_TAG-$RUNNER_KEY"

if [[ ! -x "$RUNNER_BIN" ]]; then
    SRC_FILE="$(mktemp "$CACHE_DIR/runner.XXXXXX.swift")"
    TMP_BIN="$(mktemp "$CACHE_DIR/wn-tests.XXXXXX")"
    trap 'rm -f "$SRC_FILE" "$TMP_BIN"' EXIT
    printf '%s\n' "$RUNNER_SOURCE" > "$SRC_FILE"
    xcrun swiftc -parse-as-library \
        -target arm64-apple-macos15.6 \
        -F "$PLAT_DEV/Library/Frameworks" \
        -I "$PLAT_DEV/usr/lib" \
        -L "$PLAT_DEV/usr/lib" \
        "$SRC_FILE" \
        -o "$TMP_BIN" \
        -Xlinker -rpath -Xlinker @executable_path \
        -Xlinker -rpath -Xlinker "$PLAT_DEV/Library/Frameworks" \
        -Xlinker -rpath -Xlinker "$PLAT_DEV/usr/lib" \
        -Xlinker -rpath -Xlinker "$PLAT_DEV/Library/PrivateFrameworks"
    mv "$TMP_BIN" "$RUNNER_BIN"
    rm -f "$SRC_FILE"
    trap - EXIT
fi

HOST_DIR="$(mktemp -d "$CACHE_DIR/host.XXXXXX")"
LOG_FILE="$(mktemp "$CACHE_DIR/run.XXXXXX.log")"
trap 'rm -rf "$HOST_DIR" "$LOG_FILE"' EXIT

cp -Rc "$APP_BUNDLE" "$HOST_DIR/"
cp "$RUNNER_BIN" "$HOST_DIR/White Noise Dev.app/Contents/MacOS/wn-tests"

FILTER_ARGS=()
for f in "${FILTERS[@]}"; do
    FILTER_ARGS+=(--filter "$f")
done

# Guard against a hung test stalling the direct runner (mirrors PR.xctestplan's 120s allowance).
TIMEOUT_SECS="${WN_TEST_FAST_TIMEOUT:-120}"
rc=0
python3 -B - "$TIMEOUT_SECS" "$LOG_FILE" "$HOST_DIR/White Noise Dev.app/Contents/MacOS/wn-tests" "${FILTER_ARGS[@]}" <<'PYRUN' || rc=$?
import subprocess, sys
timeout = float(sys.argv[1])
log_path = sys.argv[2]
cmd = sys.argv[3:]
with open(log_path, "wb") as log:
    proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    assert proc.stdout is not None
    try:
        out, _ = proc.communicate(timeout=timeout if timeout > 0 else None)
        sys.stdout.buffer.write(out)
        sys.stdout.buffer.flush()
        log.write(out)
        sys.exit(proc.returncode if proc.returncode >= 0 else 128 - proc.returncode)
    except subprocess.TimeoutExpired:
        proc.kill()
        out, _ = proc.communicate()
        if out:
            sys.stdout.buffer.write(out)
            sys.stdout.buffer.flush()
            log.write(out)
        sys.stderr.write(f"error: test-fast timed out after {int(timeout)}s (set WN_TEST_FAST_TIMEOUT to override)\n")
        sys.exit(124)
PYRUN

if [[ "$rc" -ne 0 ]]; then
    exit "$rc"
fi

if ! grep -Eq 'Test run with [1-9][0-9]* tests?' "$LOG_FILE"; then
    echo "error: filter matched 0 tests — check Swift Testing suite/function regex." >&2
    exit 1
fi

exit 0
