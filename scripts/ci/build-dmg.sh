#!/usr/bin/env bash
# Archive, Developer ID sign, package into a compressed DMG, notarize, staple,
# and Sparkle-EdDSA-sign a Direct macOS release build.
#
# Usage: scripts/ci/build-dmg.sh [output-dir]
#
# Required environment variables (in CI):
#   APPLE_TEAM_ID                   Apple Developer Team ID (e.g. V8U75D7Q49)
#   ASC_API_KEY_P8_BASE64           Base64-encoded App Store Connect API .p8 key (for notarytool)
#   ASC_API_KEY_ID                  App Store Connect API Key ID
#   ASC_API_ISSUER_ID               App Store Connect API Issuer ID
#   DEVELOPER_ID_CERT_P12_BASE64    Base64-encoded Developer ID Application .p12 certificate
#   DEVELOPER_ID_CERT_PASSWORD      Password for the .p12 certificate
#   SPARKLE_PUBLIC_ED_KEY           Sparkle EdDSA public key (base64, embedded as SUPublicEDKey)
#   SPARKLE_PRIVATE_ED_KEY          Sparkle EdDSA private key (base64, used to sign the DMG)
#   OTLP_TOKEN_WN_MAC               Production OTLP bearer token
#   AUDIT_LOG_TOKEN_WN_MAC          Production audit log bearer token
#   GIPHY_API_KEY_WN_MAC            Production Giphy API key
#
# Outputs written to <output-dir> (default: build/dmg-release):
#   White-Noise-<version>-arm64.dmg
#   White-Noise-<version>-arm64.dmg.sha256
#   dmg-metadata.json               (version, build_number, filename, length, sha256, ed_signature, min_macos)

set -euo pipefail

cd "$(dirname "$0")/../.."

if [[ -z "${CI:-}" && -z "${GITHUB_ACTIONS:-}" ]]; then
  echo "error: build-dmg.sh overwrites and deletes Config/AppSecrets.xcconfig and imports a temporary keychain; run in CI only." >&2
  exit 1
fi

OUTPUT_DIR="${1:-$PWD/build/dmg-release}"
SCHEME="whitenoise-mac (Direct)"
CONFIGURATION="Release"

: "${APPLE_TEAM_ID:?APPLE_TEAM_ID must be set}"
: "${ASC_API_KEY_P8_BASE64:?ASC_API_KEY_P8_BASE64 must be set}"
: "${ASC_API_KEY_ID:?ASC_API_KEY_ID must be set}"
: "${ASC_API_ISSUER_ID:?ASC_API_ISSUER_ID must be set}"
: "${DEVELOPER_ID_CERT_P12_BASE64:?DEVELOPER_ID_CERT_P12_BASE64 must be set}"
: "${DEVELOPER_ID_CERT_PASSWORD:?DEVELOPER_ID_CERT_PASSWORD must be set}"
: "${SPARKLE_PUBLIC_ED_KEY:?SPARKLE_PUBLIC_ED_KEY must be set}"
: "${SPARKLE_PRIVATE_ED_KEY:?SPARKLE_PRIVATE_ED_KEY must be set}"
: "${OTLP_TOKEN_WN_MAC:?OTLP_TOKEN_WN_MAC must be set}"
: "${AUDIT_LOG_TOKEN_WN_MAC:?AUDIT_LOG_TOKEN_WN_MAC must be set}"
: "${GIPHY_API_KEY_WN_MAC:?GIPHY_API_KEY_WN_MAC must be set}"

eval "$(python3 scripts/ci/read-app-version.py --target whitenoise-mac --target whitenoise-mac-direct --configuration Release --format shell)"
: "${MARKETING_VERSION:?MARKETING_VERSION could not be read}"
: "${CURRENT_PROJECT_VERSION:?CURRENT_PROJECT_VERSION could not be read}"

ARCHIVE_PATH="${WN_ARCHIVE_PATH:-$PWD/build/WhiteNoise-Mac-direct.xcarchive}"
EXPORT_PATH="${WN_EXPORT_PATH:-$PWD/build/export-direct}"
WORK_TMP="$(mktemp -d "${RUNNER_TEMP:-/tmp}/wn-mac-dmg.XXXXXX")"
KEY_PATH="$WORK_TMP/AuthKey_${ASC_API_KEY_ID}.p8"
P12_PATH="$WORK_TMP/developer-id.p12"
KEYCHAIN_PATH="$WORK_TMP/build-signing.keychain-db"
KEYCHAIN_PASSWORD="$(openssl rand -hex 24)"
SPARKLE_TOOLS_DIR="$WORK_TMP/sparkle-tools"

cleanup() {
  security delete-keychain "$KEYCHAIN_PATH" >/dev/null 2>&1 || true
  rm -rf "$WORK_TMP"
  rm -f Config/AppSecrets.xcconfig
}
trap cleanup EXIT

(
  umask 077
  {
    printf 'OTLP_TOKEN_WN_MAC = %s\n' "$OTLP_TOKEN_WN_MAC"
    printf 'AUDIT_LOG_TOKEN_WN_MAC = %s\n' "$AUDIT_LOG_TOKEN_WN_MAC"
    printf 'GIPHY_API_KEY_WN_MAC = %s\n' "$GIPHY_API_KEY_WN_MAC"
    printf 'SPARKLE_PUBLIC_ED_KEY = %s\n' "$SPARKLE_PUBLIC_ED_KEY"
  } > Config/AppSecrets.xcconfig

  printf '%s' "$ASC_API_KEY_P8_BASE64" | base64 --decode > "$KEY_PATH"
  chmod 600 "$KEY_PATH"

  printf '%s' "$DEVELOPER_ID_CERT_P12_BASE64" | base64 --decode > "$P12_PATH"
  chmod 600 "$P12_PATH"
)

echo "==> Importing Developer ID Application certificate into temporary keychain"
security create-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN_PATH"
security set-keychain-settings -lut 21600 "$KEYCHAIN_PATH"
security unlock-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN_PATH"
security import "$P12_PATH" \
  -k "$KEYCHAIN_PATH" \
  -P "$DEVELOPER_ID_CERT_PASSWORD" \
  -T /usr/bin/codesign \
  -T /usr/bin/security \
  -T /usr/bin/productbuild
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$KEYCHAIN_PASSWORD" "$KEYCHAIN_PATH" >/dev/null

# Add temporary keychain to the user search list while preserving existing keychains.
EXISTING_KEYCHAINS=()
while IFS= read -r line; do
  kc="$(printf '%s' "$line" | sed -nE 's/^[[:space:]]*"(.*)"$/\1/p')"
  [[ -n "$kc" ]] && EXISTING_KEYCHAINS+=("$kc")
done < <(security list-keychains -d user)
security list-keychains -d user -s "$KEYCHAIN_PATH" "${EXISTING_KEYCHAINS[@]}"

SIGNING_IDENTITY="$(security find-identity -v -p codesigning "$KEYCHAIN_PATH" | sed -nE 's/^[[:space:]]*[0-9]+\) [0-9A-F]+ "(Developer ID Application: [^"]*\('"${APPLE_TEAM_ID}"'\))"$/\1/p' | head -n 1)"
if [[ -z "$SIGNING_IDENTITY" ]]; then
  echo "error: no 'Developer ID Application' identity for team ${APPLE_TEAM_ID} found in imported .p12" >&2
  security find-identity -v -p codesigning "$KEYCHAIN_PATH" >&2 || true
  exit 1
fi
echo "✓ Found signing identity: ${SIGNING_IDENTITY}"

rm -rf "$ARCHIVE_PATH" "$EXPORT_PATH" "$OUTPUT_DIR"
mkdir -p "$OUTPUT_DIR"

echo "==> Archiving ${SCHEME} (${CONFIGURATION}) v${MARKETING_VERSION} (build ${CURRENT_PROJECT_VERSION})"
xcodebuild archive \
  -project whitenoise-mac.xcodeproj \
  -scheme "$SCHEME" \
  -configuration "$CONFIGURATION" \
  -destination "generic/platform=macOS" \
  -archivePath "$ARCHIVE_PATH" \
  ARCHS=arm64 \
  ONLY_ACTIVE_ARCH=NO \
  CODE_SIGN_STYLE=Manual \
  CODE_SIGN_IDENTITY="$SIGNING_IDENTITY" \
  DEVELOPMENT_TEAM="$APPLE_TEAM_ID" \
  PROVISIONING_PROFILE_SPECIFIER= \
  OTHER_CODE_SIGN_FLAGS="--timestamp --options=runtime --keychain $KEYCHAIN_PATH"

EXPORT_PLIST="$WORK_TMP/ExportOptions-Direct.plist"
cat > "$EXPORT_PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>destination</key>
  <string>export</string>
  <key>method</key>
  <string>developer-id</string>
  <key>signingCertificate</key>
  <string>Developer ID Application</string>
  <key>signingStyle</key>
  <string>manual</string>
  <key>teamID</key>
  <string>${APPLE_TEAM_ID}</string>
</dict>
</plist>
EOF

echo "==> Exporting Developer ID app bundle"
xcodebuild -exportArchive \
  -archivePath "$ARCHIVE_PATH" \
  -exportPath "$EXPORT_PATH" \
  -exportOptionsPlist "$EXPORT_PLIST"

EXPORTED_APP="$EXPORT_PATH/White Noise.app"
if [[ ! -d "$EXPORTED_APP" ]]; then
  echo "error: exported White Noise.app not found at $EXPORTED_APP" >&2
  exit 1
fi

echo "==> Verifying exported app signature, entitlements, and Sparkle configuration"
codesign --verify --deep --strict --verbose=2 "$EXPORTED_APP"

APP_ENTITLEMENTS="$(codesign -d --entitlements :- "$EXPORTED_APP" 2>/dev/null)"
grep -Fq "com.apple.security.app-sandbox" <<<"$APP_ENTITLEMENTS" \
  || { echo "error: exported Direct app is missing com.apple.security.app-sandbox" >&2; exit 1; }
grep -Fq "com.apple.security.temporary-exception.mach-lookup.global-name" <<<"$APP_ENTITLEMENTS" \
  || { echo "error: exported Direct app is missing Sparkle sandbox mach-lookup entitlement" >&2; exit 1; }

[[ -d "$EXPORTED_APP/Contents/Frameworks/Sparkle.framework" ]] \
  || { echo "error: exported Direct app is missing Sparkle.framework" >&2; exit 1; }

INFO_PLIST="$EXPORTED_APP/Contents/Info.plist"
SU_FEED_URL="$(/usr/libexec/PlistBuddy -c 'Print :SUFeedURL' "$INFO_PLIST" 2>/dev/null || true)"
SU_PUBLIC_KEY="$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' "$INFO_PLIST" 2>/dev/null || true)"
MIN_MACOS="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$INFO_PLIST" 2>/dev/null || echo "15.6")"
[[ -n "$SU_FEED_URL" ]] || { echo "error: SUFeedURL missing from Direct app Info.plist" >&2; exit 1; }
[[ -n "$SU_PUBLIC_KEY" && "$SU_PUBLIC_KEY" != "\$("* ]] \
  || { echo "error: SUPublicEDKey missing or unexpanded in Direct app Info.plist" >&2; exit 1; }
echo "✓ Verified Direct app: Sparkle.framework present, SUFeedURL=${SU_FEED_URL}, min macOS=${MIN_MACOS}"

DMG_FILENAME="White-Noise-${MARKETING_VERSION}-arm64.dmg"
DMG_PATH="$OUTPUT_DIR/$DMG_FILENAME"
DMG_BACKGROUND="$PWD/Config/dmg/background.png"
DMGBUILD_VERSION="2.0.0"

echo "==> Creating styled compressed DMG: ${DMG_FILENAME}"
if command -v uvx >/dev/null 2>&1; then
  DMGBUILD_CMD=(uvx --from "dmgbuild==${DMGBUILD_VERSION}" dmgbuild)
else
  DMGBUILD_VENV="$WORK_TMP/dmgbuild-venv"
  python3 -m venv "$DMGBUILD_VENV"
  "$DMGBUILD_VENV/bin/pip" install --quiet "dmgbuild==${DMGBUILD_VERSION}"
  DMGBUILD_CMD=("$DMGBUILD_VENV/bin/dmgbuild")
fi

"${DMGBUILD_CMD[@]}" \
  -s "$PWD/scripts/ci/dmgbuild-settings.py" \
  -D "app=${EXPORTED_APP}" \
  -D "background=${DMG_BACKGROUND}" \
  "White Noise" \
  "$DMG_PATH"

echo "==> Signing DMG with Developer ID Application"
codesign \
  --force \
  --sign "$SIGNING_IDENTITY" \
  --keychain "$KEYCHAIN_PATH" \
  --timestamp \
  "$DMG_PATH"
codesign --verify --verbose=2 "$DMG_PATH"

echo "==> Submitting DMG for Apple notarization"
xcrun notarytool submit "$DMG_PATH" \
  --key "$KEY_PATH" \
  --key-id "$ASC_API_KEY_ID" \
  --issuer "$ASC_API_ISSUER_ID" \
  --wait

echo "==> Stapling and validating notarization ticket"
xcrun stapler staple "$DMG_PATH"
xcrun stapler validate "$DMG_PATH"
spctl -a -t open --context context:primary-signature -v "$DMG_PATH"

echo "==> Computing SHA-256 checksum"
(
  cd "$OUTPUT_DIR"
  shasum -a 256 "$DMG_FILENAME" > "${DMG_FILENAME}.sha256"
)
DMG_SHA256="$(awk '{ print $1 }' "${DMG_PATH}.sha256")"
DMG_LENGTH="$(stat -f%z "$DMG_PATH")"

echo "==> Signing DMG with Sparkle EdDSA (sign_update)"
# Locate Sparkle's sign_update from the resolved Sparkle SwiftPM package or download the pinned release tools.
SPARKLE_VERSION="2.11.0"
SIGN_UPDATE_BIN="$(find "${HOME}/Library/Developer/Xcode/DerivedData" -path '*/SourcePackages/artifacts/*/Sparkle/bin/sign_update' -print -quit 2>/dev/null || true)"
if [[ -z "$SIGN_UPDATE_BIN" || ! -x "$SIGN_UPDATE_BIN" ]]; then
  mkdir -p "$SPARKLE_TOOLS_DIR"
  SPARKLE_ARCHIVE="$SPARKLE_TOOLS_DIR/Sparkle-${SPARKLE_VERSION}.tar.xz"
  curl -fsSL "https://github.com/sparkle-project/Sparkle/releases/download/${SPARKLE_VERSION}/Sparkle-${SPARKLE_VERSION}.tar.xz" -o "$SPARKLE_ARCHIVE"
  tar -xf "$SPARKLE_ARCHIVE" -C "$SPARKLE_TOOLS_DIR" bin/sign_update
  SIGN_UPDATE_BIN="$SPARKLE_TOOLS_DIR/bin/sign_update"
fi

# Pass the private key over stdin (--ed-key-file -) so it never appears on disk or in process args.
ED_SIGNATURE="$(printf '%s' "$SPARKLE_PRIVATE_ED_KEY" | "$SIGN_UPDATE_BIN" --ed-key-file - -p "$DMG_PATH")"
if [[ -z "$ED_SIGNATURE" ]]; then
  echo "error: Sparkle sign_update returned an empty EdDSA signature" >&2
  exit 1
fi

python3 - "$OUTPUT_DIR/dmg-metadata.json" \
  "$MARKETING_VERSION" \
  "$CURRENT_PROJECT_VERSION" \
  "$DMG_FILENAME" \
  "$DMG_LENGTH" \
  "$DMG_SHA256" \
  "$ED_SIGNATURE" \
  "$MIN_MACOS" <<'PY'
import json, pathlib, sys
out, version, build, filename, length, sha256, ed_sig, min_macos = sys.argv[1:]
payload = {
    "version": version,
    "build_number": build,
    "filename": filename,
    "length": int(length),
    "sha256": sha256,
    "ed_signature": ed_sig,
    "min_macos": min_macos,
}
pathlib.Path(out).write_text(json.dumps(payload, indent=2) + "\n", encoding="utf-8")
PY

echo "✓ Built, notarized, and Sparkle-signed ${DMG_FILENAME} (${DMG_LENGTH} bytes, sha256 ${DMG_SHA256})"
