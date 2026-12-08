#!/usr/bin/env bash
# Archive, cloud-sign export, verify App Sandbox entitlement, and upload a macOS
# release build (staging or production) to TestFlight.
#
# Usage: scripts/ci/archive-and-upload.sh <staging|production> [build-number]

set -euo pipefail

cd "$(dirname "$0")/../.."

if [[ -z "${CI:-}" && -z "${GITHUB_ACTIONS:-}" ]]; then
  echo "error: archive-and-upload.sh overwrites and deletes Config/AppSecrets.xcconfig; run in CI only." >&2
  exit 1
fi

FLAVOR="${1:-}"
BUILD_NUMBER_OVERRIDE="${2:-}"

case "$FLAVOR" in
  staging)
    SCHEME="whitenoise-mac (Staging)"
    CONFIGURATION="Release-Staging"
    ;;
  production)
    SCHEME="whitenoise-mac (Production)"
    CONFIGURATION="Release"
    ;;
  *)
    echo "Usage: $0 <staging|production> [build-number]" >&2
    exit 1
    ;;
esac

: "${APPLE_TEAM_ID:?APPLE_TEAM_ID must be set}"
: "${ASC_API_KEY_P8_BASE64:?ASC_API_KEY_P8_BASE64 must be set}"
: "${ASC_API_KEY_ID:?ASC_API_KEY_ID must be set}"
: "${ASC_API_ISSUER_ID:?ASC_API_ISSUER_ID must be set}"
: "${OTLP_TOKEN_WN_MAC:?OTLP_TOKEN_WN_MAC must be set}"
: "${AUDIT_LOG_TOKEN_WN_MAC:?AUDIT_LOG_TOKEN_WN_MAC must be set}"
: "${GIPHY_API_KEY_WN_MAC:?GIPHY_API_KEY_WN_MAC must be set}"

ARCHIVE_PATH="${WN_ARCHIVE_PATH:-$PWD/build/WhiteNoise-Mac-${FLAVOR}.xcarchive}"
EXPORT_PATH="${WN_EXPORT_PATH:-$PWD/build/export-${FLAVOR}}"
WORK_TMP="$(mktemp -d "${RUNNER_TEMP:-/tmp}/wn-mac-release.XXXXXX")"
KEY_DIR="${HOME}/.appstoreconnect/private_keys"
KEY_PATH="${KEY_DIR}/AuthKey_${ASC_API_KEY_ID}.p8"

cleanup() {
  rm -rf "$WORK_TMP"
  rm -f Config/AppSecrets.xcconfig "$KEY_PATH"
}
trap cleanup EXIT

# Scope umask 077 to secret files only so xcodebuild produces world-readable
# bundle/pkg files (otherwise App Store Connect rejects the pkg with error 90255).
(
  umask 077
  {
    printf 'OTLP_TOKEN_WN_MAC = %s\n' "$OTLP_TOKEN_WN_MAC"
    printf 'AUDIT_LOG_TOKEN_WN_MAC = %s\n' "$AUDIT_LOG_TOKEN_WN_MAC"
    printf 'GIPHY_API_KEY_WN_MAC = %s\n' "$GIPHY_API_KEY_WN_MAC"
  } > Config/AppSecrets.xcconfig

  mkdir -p "$KEY_DIR"
  printf '%s' "$ASC_API_KEY_P8_BASE64" | base64 --decode > "$KEY_PATH"
  chmod 600 "$KEY_PATH"
)

rm -rf "$ARCHIVE_PATH" "$EXPORT_PATH"

ARCHIVE_ARGS=(
  -project whitenoise-mac.xcodeproj
  -scheme "$SCHEME"
  -configuration "$CONFIGURATION"
  -destination "generic/platform=macOS"
  -archivePath "$ARCHIVE_PATH"
  # Ad-hoc sign during archive so whitenoise-mac.entitlements (including App
  # Sandbox) are embedded without requiring or minting an Apple Development cert.
  CODE_SIGN_STYLE=Manual
  CODE_SIGN_IDENTITY=-
  PROVISIONING_PROFILE_SPECIFIER=
  CODE_SIGNING_REQUIRED=NO
)
if [[ -n "$BUILD_NUMBER_OVERRIDE" ]]; then
  ARCHIVE_ARGS+=(CURRENT_PROJECT_VERSION="$BUILD_NUMBER_OVERRIDE")
fi

xcodebuild archive "${ARCHIVE_ARGS[@]}"

write_export_options_plist() {
  local plist_path="$1"
  local destination="$2"
  cat > "$plist_path" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>destination</key>
  <string>${destination}</string>
  <key>manageAppVersionAndBuildNumber</key>
  <false/>
  <key>method</key>
  <string>app-store-connect</string>
  <key>signingStyle</key>
  <string>automatic</string>
  <key>teamID</key>
  <string>${APPLE_TEAM_ID}</string>
  <key>uploadSymbols</key>
  <true/>
</dict>
</plist>
EOF
}

EXPORT_PLIST="$WORK_TMP/ExportOptions.plist"
write_export_options_plist "$EXPORT_PLIST" "export"

xcodebuild -exportArchive \
  -archivePath "$ARCHIVE_PATH" \
  -exportPath "$EXPORT_PATH" \
  -exportOptionsPlist "$EXPORT_PLIST" \
  -allowProvisioningUpdates \
  -authenticationKeyPath "$KEY_PATH" \
  -authenticationKeyID "$ASC_API_KEY_ID" \
  -authenticationKeyIssuerID "$ASC_API_ISSUER_ID"

PKG_PATH="$(find "$EXPORT_PATH" -maxdepth 1 -name '*.pkg' -print -quit)"
if [[ -z "$PKG_PATH" ]]; then
  echo "error: exported .pkg not found under $EXPORT_PATH" >&2
  exit 1
fi

echo "==> Verifying signed App Sandbox entitlement in exported PKG"
PKG_EXPANDED="$WORK_TMP/pkg"
pkgutil --expand-full "$PKG_PATH" "$PKG_EXPANDED"
EXPORTED_APP="$(find "$PKG_EXPANDED" -name '*.app' -print -quit)"
if [[ -z "$EXPORTED_APP" ]]; then
  echo "error: .app bundle not found inside $PKG_PATH" >&2
  exit 1
fi

APP_ENTITLEMENTS="$(codesign -d --entitlements :- "$EXPORTED_APP" 2>/dev/null)"
if ! grep -Fq "com.apple.security.app-sandbox" <<<"$APP_ENTITLEMENTS"; then
  echo "error: exported macOS app is missing com.apple.security.app-sandbox entitlement." >&2
  exit 1
fi
echo "✓ Verified com.apple.security.app-sandbox entitlement on $(basename "$EXPORTED_APP")"

echo "==> Uploading verified PKG to TestFlight"
ALTOOL_ARGS=(
  --upload-app
  -f "$PKG_PATH"
  -t macos
  --apiKey "$ASC_API_KEY_ID"
  --apiIssuer "$ASC_API_ISSUER_ID"
)
# Passing --apple-id skips altool's list-apps lookup, which intermittently fails with HTTP 500 on macOS.
if [[ -n "${ASC_APP_ID:-}" ]]; then
  ALTOOL_ARGS+=(--apple-id "$ASC_APP_ID")
fi

if ! xcrun altool "${ALTOOL_ARGS[@]}"; then
  echo "warning: altool upload failed; falling back to xcodebuild -exportArchive upload for verified archive" >&2
  UPLOAD_PLIST="$WORK_TMP/UploadOptions.plist"
  write_export_options_plist "$UPLOAD_PLIST" "upload"
  xcodebuild -exportArchive \
    -archivePath "$ARCHIVE_PATH" \
    -exportPath "$WORK_TMP/upload" \
    -exportOptionsPlist "$UPLOAD_PLIST" \
    -allowProvisioningUpdates \
    -authenticationKeyPath "$KEY_PATH" \
    -authenticationKeyID "$ASC_API_KEY_ID" \
    -authenticationKeyIssuerID "$ASC_API_ISSUER_ID"
fi
