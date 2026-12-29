#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT_DIR"

PROJECT="whitenoise-mac.xcodeproj"
APP_TARGET="whitenoise-mac"
DIRECT_TARGET="whitenoise-mac-direct"
INFO_PLIST="Config/Info.plist"
DIRECT_INFO_PLIST="Config/Info-Direct.plist"
ENTITLEMENTS="whitenoise-mac/whitenoise-mac.entitlements"
DIRECT_ENTITLEMENTS="Config/whitenoise-mac-direct.entitlements"
MARMOT_PACKAGE="Vendored/MarmotKit/Package.swift"
MARMOT_VERSION_FILE="Vendored/MarmotKit/MARMOT_VERSION"
MARMOT_SWIFT_SOURCE="Vendored/MarmotKit/Sources/MarmotKit/MarmotKit.swift"
MARMOT_SWIFT_VERSION="Vendored/MarmotKit/Sources/MarmotKit/MarmotKitVersion.swift"
MARMOT_PRIVACY_RESOURCE="Vendored/MarmotKit/Sources/MarmotKit/Resources/PrivacyInfo.xcprivacy"

fail() {
  echo "error: $*" >&2
  exit 1
}

plist_value() {
  /usr/libexec/PlistBuddy -c "Print :$2" "$1" 2>/dev/null || true
}

assert_plist_equals() {
  local file="$1"
  local key="$2"
  local expected="$3"
  local actual
  actual="$(plist_value "$file" "$key")"
  [[ "$actual" == "$expected" ]] || fail "$file:$key expected '$expected' but found '$actual'"
}

assert_plist_nonempty() {
  local file="$1"
  local key="$2"
  local actual
  actual="$(plist_value "$file" "$key")"
  [[ -n "$actual" ]] || fail "$file:$key must be present and non-empty"
}

assert_entitlement_true() {
  local key="$1"
  local actual
  actual="$(plist_value "$ENTITLEMENTS" "$key")"
  [[ "$actual" == "true" ]] || fail "$ENTITLEMENTS:$key expected true but found '$actual'"
}

USE_XCODEBUILD=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --xcodebuild) USE_XCODEBUILD=1; shift ;;
    *) fail "unknown option: $1 (expected --xcodebuild)" ;;
  esac
done

build_settings_file="$(mktemp)"
staging_build_settings_file="$(mktemp)"
debug_build_settings_file="$(mktemp)"
direct_release_settings_file="$(mktemp)"
direct_debug_settings_file="$(mktemp)"
trap 'rm -f "$build_settings_file" "$staging_build_settings_file" "$debug_build_settings_file" "$direct_release_settings_file" "$direct_debug_settings_file"' EXIT

if [[ "$USE_XCODEBUILD" -eq 1 ]]; then
  xcodebuild \
    -project "$PROJECT" \
    -target "$APP_TARGET" \
    -configuration Release \
    -showBuildSettings > "$build_settings_file" &
  p1=$!
  xcodebuild \
    -project "$PROJECT" \
    -target "$APP_TARGET" \
    -configuration Release-Staging \
    -showBuildSettings > "$staging_build_settings_file" &
  p2=$!
  xcodebuild \
    -project "$PROJECT" \
    -target "$APP_TARGET" \
    -configuration Debug \
    -showBuildSettings > "$debug_build_settings_file" &
  p3=$!
  xcodebuild \
    -project "$PROJECT" \
    -target "$DIRECT_TARGET" \
    -configuration Release \
    -showBuildSettings > "$direct_release_settings_file" &
  p4=$!
  xcodebuild \
    -project "$PROJECT" \
    -target "$DIRECT_TARGET" \
    -configuration Debug \
    -showBuildSettings > "$direct_debug_settings_file" &
  p5=$!
  wait "$p1" "$p2" "$p3" "$p4" "$p5"
else
  # Resolve build settings directly from project.pbxproj + Config/*.xcconfig so static sanity checks
  # do not trigger SwiftPM resolution or DerivedData setup in fresh worktrees or PR CI.
  python3 -B scripts/ci/read-build-settings.py \
    --pbxproj "$PROJECT/project.pbxproj" \
    --write "$APP_TARGET:Release=$build_settings_file" \
    --write "$APP_TARGET:Release-Staging=$staging_build_settings_file" \
    --write "$APP_TARGET:Debug=$debug_build_settings_file" \
    --write "$DIRECT_TARGET:Release=$direct_release_settings_file" \
    --write "$DIRECT_TARGET:Debug=$direct_debug_settings_file"
fi

build_setting() {
  local key="$1"
  local file="${2:-$build_settings_file}"
  awk -v key="$key" '
    $1 == key && $2 == "=" {
      $1 = ""
      $2 = ""
      sub(/^[[:space:]]+/, "")
      value = $0
    }
    END { print value }
  ' "$file"
}

assert_build_setting_equals() {
  local key="$1"
  local expected="$2"
  local actual
  actual="$(build_setting "$key")"
  [[ "$actual" == "$expected" ]] || fail "Release build setting $key expected '$expected' but found '$actual'"
}

assert_staging_build_setting_equals() {
  local key="$1"
  local expected="$2"
  local actual
  actual="$(build_setting "$key" "$staging_build_settings_file")"
  [[ "$actual" == "$expected" ]] || fail "Release-Staging build setting $key expected '$expected' but found '$actual'"
}

assert_debug_build_setting_equals() {
  local key="$1"
  local expected="$2"
  local actual
  actual="$(build_setting "$key" "$debug_build_settings_file")"
  [[ "$actual" == "$expected" ]] || fail "Debug build setting $key expected '$expected' but found '$actual'"
}

assert_direct_release_setting_equals() {
  local key="$1"
  local expected="$2"
  local actual
  actual="$(build_setting "$key" "$direct_release_settings_file")"
  [[ "$actual" == "$expected" ]] || fail "Direct Release build setting $key expected '$expected' but found '$actual'"
}

assert_direct_debug_setting_equals() {
  local key="$1"
  local expected="$2"
  local actual
  actual="$(build_setting "$key" "$direct_debug_settings_file")"
  [[ "$actual" == "$expected" ]] || fail "Direct Debug build setting $key expected '$expected' but found '$actual'"
}

plutil -lint "$INFO_PLIST" >/dev/null
plutil -lint "$DIRECT_INFO_PLIST" >/dev/null
plutil -lint "$ENTITLEMENTS" >/dev/null
plutil -lint "$DIRECT_ENTITLEMENTS" >/dev/null

# The display name, URL scheme and flavor come from the build flavor (Config/AppBuild.xcconfig for
# production, Config/Staging.xcconfig for staging, Config/Development.xcconfig for Debug); their
# production values are asserted below.
assert_plist_equals "$INFO_PLIST" "CFBundleDisplayName" "\$(WN_DISPLAY_NAME)"
assert_plist_equals "$INFO_PLIST" "CFBundleURLTypes:0:CFBundleURLSchemes:0" "\$(WN_URL_SCHEME)"
assert_plist_equals "$INFO_PLIST" "WhiteNoiseBuildFlavor" "\$(WN_FLAVOR)"
assert_plist_equals "$INFO_PLIST" "CFBundlePackageType" "APPL"
assert_plist_equals "$INFO_PLIST" "LSApplicationCategoryType" "public.app-category.social-networking"
assert_plist_equals "$INFO_PLIST" "LSMinimumSystemVersion" "\$(MACOSX_DEPLOYMENT_TARGET)"
assert_plist_nonempty "$INFO_PLIST" "NSMicrophoneUsageDescription"
# A proxy on the local network (Tor on another computer) needs Local Network access.
assert_plist_nonempty "$INFO_PLIST" "NSLocalNetworkUsageDescription"
assert_plist_nonempty "$DIRECT_INFO_PLIST" "NSLocalNetworkUsageDescription"
assert_plist_nonempty "$INFO_PLIST" "WhiteNoiseTelemetryOTLPEndpoint"

assert_entitlement_true "com.apple.security.app-sandbox"
assert_entitlement_true "com.apple.security.network.client"
assert_entitlement_true "com.apple.security.files.user-selected.read-write"
# Attachment downloads write into the folder the user picks in a panel — that pick *is* the sandbox
# grant. This entitlement grants no folder by itself; it only lets the app remember the pick across
# launches, and without it every download would reopen the panel.
assert_entitlement_true "com.apple.security.files.bookmarks.app-scope"
# Downloads is the default download folder before the user picks another, so it needs a grant of
# its own — no panel has run yet to give one.
assert_entitlement_true "com.apple.security.files.downloads.read-write"
assert_entitlement_true "com.apple.security.device.audio-input"

assert_build_setting_equals "PRODUCT_BUNDLE_IDENTIFIER" "dev.ipf.whitenoise.mac"
assert_build_setting_equals "PRODUCT_NAME" "White Noise"
assert_build_setting_equals "INFOPLIST_FILE" "Config/Info.plist"
assert_build_setting_equals "CODE_SIGN_ENTITLEMENTS" "whitenoise-mac/whitenoise-mac.entitlements"
assert_build_setting_equals "ENABLE_HARDENED_RUNTIME" "YES"
assert_build_setting_equals "ENABLE_APP_SANDBOX" "YES"
assert_build_setting_equals "ENABLE_USER_SELECTED_FILES" "readwrite"
assert_build_setting_equals "MACOSX_DEPLOYMENT_TARGET" "15.6"
assert_build_setting_equals "WN_FLAVOR" "production"
assert_build_setting_equals "WN_DISPLAY_NAME" "White Noise"
assert_build_setting_equals "WN_URL_SCHEME" "marmot"
assert_build_setting_equals "ASSETCATALOG_COMPILER_APPICON_NAME" "AppIcon"
assert_build_setting_equals "EXCLUDED_SOURCE_FILE_NAMES" "AppIcon-Staging.icon AppIcon-Dev.icon"

# The staging flavor installs side by side with production, so it must never share the bundle id
# (sandbox container), product name, URL scheme or icon. AppFlavor.swift moves the storage roots and
# keychain services that the bundle id alone does not separate.
assert_staging_build_setting_equals "PRODUCT_BUNDLE_IDENTIFIER" "dev.ipf.whitenoise.mac.staging"
assert_staging_build_setting_equals "PRODUCT_NAME" "White Noise Staging"
assert_staging_build_setting_equals "PRODUCT_MODULE_NAME" "$(build_setting "PRODUCT_MODULE_NAME")"
assert_staging_build_setting_equals "WN_FLAVOR" "staging"
assert_staging_build_setting_equals "WN_URL_SCHEME" "marmot-staging"
assert_staging_build_setting_equals "WN_TELEMETRY_ENVIRONMENT" "staging"
assert_staging_build_setting_equals "ASSETCATALOG_COMPILER_APPICON_NAME" "AppIcon-Staging"
assert_staging_build_setting_equals "EXCLUDED_SOURCE_FILE_NAMES" "AppIcon.icon AppIcon-Dev.icon"
assert_staging_build_setting_equals "CODE_SIGN_ENTITLEMENTS" "whitenoise-mac/whitenoise-mac.entitlements"
assert_staging_build_setting_equals "ENABLE_APP_SANDBOX" "YES"

# Debug is the development flavor, and the unit-test host. As production it would share a real
# install's preferences domain, Application Support directory, keychain items and URL scheme.
assert_debug_build_setting_equals "PRODUCT_BUNDLE_IDENTIFIER" "dev.ipf.whitenoise.mac.dev"
assert_debug_build_setting_equals "PRODUCT_NAME" "White Noise Dev"
assert_debug_build_setting_equals "PRODUCT_MODULE_NAME" "$(build_setting "PRODUCT_MODULE_NAME")"
assert_debug_build_setting_equals "WN_FLAVOR" "development"
assert_debug_build_setting_equals "WN_URL_SCHEME" "marmot-dev"
assert_debug_build_setting_equals "WN_TELEMETRY_ENVIRONMENT" "development"
assert_debug_build_setting_equals "ASSETCATALOG_COMPILER_APPICON_NAME" "AppIcon-Dev"
assert_debug_build_setting_equals "EXCLUDED_SOURCE_FILE_NAMES" "AppIcon.icon AppIcon-Staging.icon"
assert_debug_build_setting_equals "CODE_SIGN_ENTITLEMENTS" "whitenoise-mac/whitenoise-mac.entitlements"
assert_debug_build_setting_equals "ENABLE_APP_SANDBOX" "YES"

# Mac App Store / TestFlight Info.plist must never carry Sparkle keys.
[[ -z "$(plist_value "$INFO_PLIST" "SUFeedURL")" ]] \
  || fail "$INFO_PLIST must not declare SUFeedURL (App Store target must exclude Sparkle)"
[[ -z "$(plist_value "$INFO_PLIST" "SUPublicEDKey")" ]] \
  || fail "$INFO_PLIST must not declare SUPublicEDKey (App Store target must exclude Sparkle)"

# Direct DMG target (whitenoise-mac-direct): shares production identity and container in Release,
# uses Sparkle 2 with sandbox installer launcher service, and stays on dev flavor in Debug.
assert_plist_equals "$DIRECT_INFO_PLIST" "SUFeedURL" "\$(WN_SPARKLE_FEED_URL)"
assert_plist_equals "$DIRECT_INFO_PLIST" "SUPublicEDKey" "\$(WN_SPARKLE_PUBLIC_ED_KEY)"
assert_plist_equals "$DIRECT_INFO_PLIST" "SUEnableInstallerLauncherService" "true"

assert_direct_release_setting_equals "PRODUCT_BUNDLE_IDENTIFIER" "dev.ipf.whitenoise.mac"
assert_direct_release_setting_equals "PRODUCT_NAME" "White Noise"
assert_direct_release_setting_equals "INFOPLIST_FILE" "Config/Info-Direct.plist"
assert_direct_release_setting_equals "CODE_SIGN_ENTITLEMENTS" "Config/whitenoise-mac-direct.entitlements"
assert_direct_release_setting_equals "ENABLE_HARDENED_RUNTIME" "YES"
assert_direct_release_setting_equals "ENABLE_APP_SANDBOX" "YES"
assert_direct_release_setting_equals "WN_FLAVOR" "production"
assert_direct_release_setting_equals "WN_SPARKLE_FEED_URL" "https://marmot-protocol.github.io/whitenoise-mac/appcast.xml"

assert_direct_debug_setting_equals "PRODUCT_BUNDLE_IDENTIFIER" "dev.ipf.whitenoise.mac.dev"
assert_direct_debug_setting_equals "PRODUCT_NAME" "White Noise Dev"
assert_direct_debug_setting_equals "WN_FLAVOR" "development"

# Production and Direct targets must always carry the exact same version and build number.
python3 -B scripts/ci/read-app-version.py --target "$APP_TARGET" --target "$DIRECT_TARGET" --configuration Release >/dev/null
python3 -B - <<'PYTEST' >/dev/null
import importlib.util, pathlib, sys, unittest
suite = unittest.TestSuite()
loader = unittest.TestLoader()
for path in sorted(pathlib.Path("scripts/ci").glob("test-*.py")):
    spec = importlib.util.spec_from_file_location(path.stem.replace("-", "_"), path)
    assert spec and spec.loader
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    suite.addTests(loader.loadTestsFromModule(mod))
result = unittest.TextTestRunner(verbosity=0).run(suite)
if not result.wasSuccessful():
    sys.exit(1)
PYTEST

# MarmotKit is a pinned remote binary target, so there is no XCFramework in the
# repo to inspect. What can drift instead is the pin itself: the three `let`s in
# Package.swift and the provenance stamped into MARMOT_VERSION are written
# together by scripts/sync-bindings.sh, and editing one by hand without the
# other is the failure this guards against.
marmot_release_id="$(sed -nE 's/^let marmotKitReleaseID = "(.*)"$/\1/p' "$MARMOT_PACKAGE")"
marmot_release_tag="$(sed -nE 's/^let marmotKitReleaseTag = "(.*)"$/\1/p' "$MARMOT_PACKAGE")"
marmot_checksum="$(sed -nE 's/^let marmotKitChecksum = "(.*)"$/\1/p' "$MARMOT_PACKAGE")"

[[ -n "$marmot_release_id" ]] || fail "$MARMOT_PACKAGE is missing marmotKitReleaseID"
[[ "$marmot_release_tag" == "marmotkit-"* ]] || fail "$MARMOT_PACKAGE has an unexpected release tag '$marmot_release_tag'"
[[ "$marmot_checksum" =~ ^[0-9a-f]{64}$ ]] || fail "$MARMOT_PACKAGE checksum is not a 64-character hex digest"
grep -q 'url: marmotKitBinaryURL' "$MARMOT_PACKAGE" \
  || fail "$MARMOT_PACKAGE must declare MarmotKitFFI as a remote binaryTarget, not a local path"
grep -q 'MarmotKitFFI-macos-' "$MARMOT_PACKAGE" \
  || fail "$MARMOT_PACKAGE must pin the macOS asset; an unprefixed MarmotKitFFI asset is the iOS build"

stamped_tag="$(sed -nE 's/^mdk-tag: (.*)$/\1/p' "$MARMOT_VERSION_FILE")"
stamped_checksum="$(sed -nE 's/^swiftpm-checksum: (.*)$/\1/p' "$MARMOT_VERSION_FILE")"
stamped_targets="$(sed -nE 's/^macos-targets: (.*)$/\1/p' "$MARMOT_VERSION_FILE")"
stamped_floor="$(sed -nE 's/^macos-deployment-target: (.*)$/\1/p' "$MARMOT_VERSION_FILE")"
stamped_distribution="$(sed -nE 's/^distribution: (.*)$/\1/p' "$MARMOT_VERSION_FILE")"
stamped_privacy_sha="$(sed -nE 's/^privacy-sha256: (.*)$/\1/p' "$MARMOT_VERSION_FILE")"

[[ "$stamped_tag" == "$marmot_release_tag" ]] \
  || fail "$MARMOT_VERSION_FILE tag '$stamped_tag' does not match $MARMOT_PACKAGE tag '$marmot_release_tag'"
[[ "$stamped_checksum" == "$marmot_checksum" ]] \
  || fail "$MARMOT_VERSION_FILE checksum does not match the checksum pinned in $MARMOT_PACKAGE"

generated_version_value() {
  local name="$1"
  sed -nE "s/^[[:space:]]*public static let $name = \"(.*)\"$/\\1/p" "$MARMOT_SWIFT_VERSION"
}

[[ "$(generated_version_value mdkTag)" == "$stamped_tag" ]] \
  || fail "$MARMOT_SWIFT_VERSION mdkTag does not match $MARMOT_VERSION_FILE"
[[ "$(generated_version_value swiftPMChecksum)" == "$stamped_checksum" ]] \
  || fail "$MARMOT_SWIFT_VERSION swiftPMChecksum does not match $MARMOT_VERSION_FILE"
# The channel decides where a pin may go (check-marmotkit-channel.sh), so it must
# be the one the tag names.
stamped_channel="$(sed -nE 's/^channel: (.*)$/\1/p' "$MARMOT_VERSION_FILE")"
case "$stamped_tag" in
  marmotkit-v*-rc.*) expected_channel="rc" ;;
  marmotkit-v*-nightly.*) expected_channel="nightly" ;;
  marmotkit-snapshot-*) expected_channel="snapshot" ;;
  *) expected_channel="stable" ;;
esac
[[ "$stamped_channel" == "$expected_channel" ]] \
  || fail "$MARMOT_VERSION_FILE channel '$stamped_channel' does not match its tag $stamped_tag ($expected_channel)"
[[ "$(generated_version_value channel)" == "$stamped_channel" ]] \
  || fail "$MARMOT_SWIFT_VERSION channel does not match $MARMOT_VERSION_FILE"
[[ "$(generated_version_value distribution)" == "$stamped_distribution" ]] \
  || fail "$MARMOT_SWIFT_VERSION distribution does not match $MARMOT_VERSION_FILE"
[[ "$(generated_version_value privacySHA256)" == "$stamped_privacy_sha" ]] \
  || fail "$MARMOT_SWIFT_VERSION privacySHA256 does not match $MARMOT_VERSION_FILE"

if [[ "$stamped_distribution" == "static-library-and-privacy-v1" ]]; then
  [[ "$stamped_privacy_sha" =~ ^[0-9a-f]{64}$ ]] \
    || fail "$MARMOT_VERSION_FILE is missing a valid privacy-sha256 stamp"
  [[ -f "$MARMOT_PRIVACY_RESOURCE" ]] \
    || fail "$MARMOT_PRIVACY_RESOURCE is required for static-library MarmotKit releases"
  plutil -lint "$MARMOT_PRIVACY_RESOURCE" >/dev/null
  computed_privacy_sha="$(shasum -a 256 "$MARMOT_PRIVACY_RESOURCE" | awk '{ print $1 }')"
  [[ "$computed_privacy_sha" == "$stamped_privacy_sha" ]] \
    || fail "$MARMOT_PRIVACY_RESOURCE digest does not match the $MARMOT_VERSION_FILE stamp"
  grep -Fq 'resources: [.copy("Resources/PrivacyInfo.xcprivacy")]' "$MARMOT_PACKAGE" \
    || fail "$MARMOT_PACKAGE must copy the MarmotKit privacy resource"
elif [[ "$stamped_distribution" == "legacy-framework" ]]; then
  [[ "$stamped_privacy_sha" == "embedded-in-framework" ]] \
    || fail "$MARMOT_VERSION_FILE legacy framework must stamp embedded-in-framework privacy"
else
  fail "$MARMOT_VERSION_FILE has unsupported distribution '$stamped_distribution'"
fi

# The generated Swift source is the one part of the package that is tracked as
# text and so can be edited by hand. Nothing else notices if it is: the checks
# above only compare the pin against the stamp. Note this is the digest of the
# *installed* file, taken after sync-bindings.sh strips trailing whitespace, not
# the published digest in the release's checksums.txt.
stamped_swift_sha="$(sed -nE 's/^swift-vendored-sha256: (.*)$/\1/p' "$MARMOT_VERSION_FILE")"
[[ "$stamped_swift_sha" =~ ^[0-9a-f]{64}$ ]] \
  || fail "$MARMOT_VERSION_FILE is missing a valid swift-vendored-sha256 stamp"
computed_swift_sha="$(shasum -a 256 "$MARMOT_SWIFT_SOURCE" | awk '{ print $1 }')"
[[ "$computed_swift_sha" == "$stamped_swift_sha" ]] \
  || fail "$MARMOT_SWIFT_SOURCE digest $computed_swift_sha does not match the $MARMOT_VERSION_FILE stamp $stamped_swift_sha"
[[ "$(generated_version_value vendoredSwiftSHA256)" == "$stamped_swift_sha" ]] \
  || fail "$MARMOT_SWIFT_VERSION vendoredSwiftSHA256 does not match $MARMOT_VERSION_FILE"

# The published macOS artifact is Apple Silicon only. If that ever changes
# upstream this fires, rather than the app silently staying arm64-only.
[[ "$stamped_targets" == "aarch64-apple-darwin" ]] \
  || fail "MarmotKit macOS targets expected 'aarch64-apple-darwin' but found '$stamped_targets'"

# The app may require a newer macOS than the library was built for, never older.
app_floor="$(build_setting "MACOSX_DEPLOYMENT_TARGET")"
lowest_floor="$(printf '%s\n%s\n' "$app_floor" "$stamped_floor" | sort -t. -k1,1n -k2,2n | head -1)"
[[ "$lowest_floor" == "$stamped_floor" ]] \
  || fail "app deployment target $app_floor is older than the MarmotKit artifact floor $stamped_floor"

echo "macOS project sanity checks passed"
