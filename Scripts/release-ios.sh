#!/bin/bash
# release-ios.sh — archive RemoteDeck for iOS, export an App Store Connect .ipa, check it, upload it to
# TestFlight (T10.10, design › Signing, distribution).
#
#   ./Scripts/release-ios.sh --dry-run          archive, export and check; nothing leaves this Mac
#   ./Scripts/release-ios.sh                    the same, then upload to App Store Connect (TestFlight)
#   ./Scripts/release-ios.sh --build 7          override CURRENT_PROJECT_VERSION for this archive only
#
# Version and build come from project.yml (MARKETING_VERSION, CURRENT_PROJECT_VERSION of RemoteDeckMobile).
# App Store Connect refuses a build number it already has for that version: bump project.yml (or pass
# --build) before each upload.
#
# Credentials: the App Store Connect API key the Mac pipeline uses (NOTARY_KEY_ID, NOTARY_ISSUER_ID,
# NOTARY_KEY_PATH, from the environment or ~/.config/notarytool/api-key.env), used by altool to upload.
# The export signs manually: Scripts/asc_profile.py finds or creates the IOS_APP_STORE profile through the
# API, with the newest "Apple Distribution" certificate whose private key is in the login keychain (a
# script cannot reach the Xcode account, and the key is not given cloud-managed certificates). Needs an
# unlocked session and, for the upload, the app record in App Store Connect.
#
# Output: build/ios/RemoteDeck.xcarchive and release/ios/RemoteDeck.ipa (both git-ignored).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

PROJECT="RemoteDeck.xcodeproj"
SCHEME="RemoteDeckMobile"
BUNDLE_ID="fr.vincentlauriat.remotedeck"
ARCHIVE="build/ios/RemoteDeck.xcarchive"
EXPORT_DIR="release/ios"
DERIVED="build/DerivedDataIOSRelease"
EXPORT_OPTIONS="Scripts/ExportOptions-AppStore.plist"

DRY_RUN=0
BUILD_OVERRIDE=""
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) DRY_RUN=1 ;;
    --build) shift; BUILD_OVERRIDE="${1:?--build needs a number}" ;;
    -h|--help) sed -n 2,19p "$0"; exit 0 ;;
    *) echo "unknown argument: $1" >&2; exit 64 ;;
  esac
  shift
done
if [ -n "$BUILD_OVERRIDE" ] && ! [[ "$BUILD_OVERRIDE" =~ ^[0-9]+$ ]]; then
  echo "--build must be a whole number" >&2; exit 64
fi

step() { printf '\n==> %s\n' "$*"; }
fail() { printf '\nerror: %s\n' "$*" >&2; exit 1; }

# --- Credentials ----------------------------------------------------------------------------------
KEY_ENV="${NOTARY_ENV_FILE:-$HOME/.config/notarytool/api-key.env}"
if [ -z "${NOTARY_KEY_ID:-}" ] && [ -f "$KEY_ENV" ]; then . "$KEY_ENV"; fi
[ -n "${NOTARY_KEY_ID:-}" ] && [ -n "${NOTARY_ISSUER_ID:-}" ] && [ -n "${NOTARY_KEY_PATH:-}" ] \
  || fail "App Store Connect API key not configured (NOTARY_KEY_ID / NOTARY_ISSUER_ID / NOTARY_KEY_PATH, or $KEY_ENV)"
KEY_PATH="${NOTARY_KEY_PATH/#\~/$HOME}"
[ -f "$KEY_PATH" ] || fail "API key file not found: $KEY_PATH"
# The archive is signed for development; the key lets -allowProvisioningUpdates fetch that profile.
AUTH=(-authenticationKeyPath "$KEY_PATH" -authenticationKeyID "$NOTARY_KEY_ID" -authenticationKeyIssuerID "$NOTARY_ISSUER_ID")

# --- Xcode ------------------------------------------------------------------------------------------
XCODE_DIR="$(xcode-select -p)"
case "$XCODE_DIR" in
  *beta*|*Beta*) fail "the selected Xcode is a beta ($XCODE_DIR): App Store Connect refuses beta builds" ;;
esac
step "Xcode: $(xcodebuild -version | head -1) ($XCODE_DIR)"

step "Generate the Xcode project"
xcodegen generate --quiet

BUILD_SETTING_ARGS=()
[ -n "$BUILD_OVERRIDE" ] && BUILD_SETTING_ARGS+=("CURRENT_PROJECT_VERSION=$BUILD_OVERRIDE")

read -r VERSION BUILD < <(
  xcodebuild -project "$PROJECT" -scheme "$SCHEME" -configuration Release -destination 'generic/platform=iOS' \
    -showBuildSettings -json ${BUILD_SETTING_ARGS[@]+"${BUILD_SETTING_ARGS[@]}"} 2>/dev/null |
  python3 -I -c '
import json, sys
for target in json.load(sys.stdin):
    s = target["buildSettings"]
    if s.get("PRODUCT_MODULE_NAME") == "RemoteDeckMobile":
        print(s["MARKETING_VERSION"], s["CURRENT_PROJECT_VERSION"]); break
else:
    sys.exit("RemoteDeckMobile build settings not found")'
)
[ -n "${VERSION:-}" ] && [ -n "${BUILD:-}" ] || fail "could not read MARKETING_VERSION / CURRENT_PROJECT_VERSION"
step "RemoteDeck for iOS $VERSION ($BUILD)"

# --- Archive ----------------------------------------------------------------------------------------
step "Archive (Release, generic iOS)"
rm -rf "$ARCHIVE"
mkdir -p "$(dirname "$ARCHIVE")"
xcodebuild -project "$PROJECT" -scheme "$SCHEME" -configuration Release \
  -destination 'generic/platform=iOS' -derivedDataPath "$DERIVED" -archivePath "$ARCHIVE" \
  -allowProvisioningUpdates "${AUTH[@]}" ${BUILD_SETTING_ARGS[@]+"${BUILD_SETTING_ARGS[@]}"} \
  archive -quiet

# --- Export -----------------------------------------------------------------------------------------
step "App Store provisioning profile"
read -r PROFILE_UUID SIGNING_SHA1 < <(
  NOTARY_KEY_ID="$NOTARY_KEY_ID" NOTARY_ISSUER_ID="$NOTARY_ISSUER_ID" NOTARY_KEY_PATH="$KEY_PATH" \
    python3 -I Scripts/asc_profile.py "$BUNDLE_ID" "RemoteDeck iOS App Store"
)
[ -n "${PROFILE_UUID:-}" ] && [ -n "${SIGNING_SHA1:-}" ] || fail "no App Store profile"
echo "  profile $PROFILE_UUID, certificate $SIGNING_SHA1"

step "Export for App Store Connect"
rm -rf "$EXPORT_DIR"
mkdir -p "$EXPORT_DIR"
OPTIONS="$(mktemp -t remotedeck-export).plist"
cp "$EXPORT_OPTIONS" "$OPTIONS"
plutil -replace signingCertificate -string "$SIGNING_SHA1" "$OPTIONS"
plutil -replace provisioningProfiles -json "{\"$BUNDLE_ID\": \"$PROFILE_UUID\"}" "$OPTIONS"
xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportPath "$EXPORT_DIR" \
  -exportOptionsPlist "$OPTIONS" -quiet
rm -f "$OPTIONS"
IPA="$(find "$EXPORT_DIR" -maxdepth 1 -name '*.ipa' | head -1)"
[ -n "$IPA" ] && [ -s "$IPA" ] || fail "no .ipa in $EXPORT_DIR"
mv "$IPA" "$EXPORT_DIR/RemoteDeck.ipa"
IPA="$EXPORT_DIR/RemoteDeck.ipa"

# --- Check what will be uploaded --------------------------------------------------------------------
step "Check the .ipa"
CHECK_DIR="$(mktemp -d)"
trap 'rm -rf "$CHECK_DIR"' EXIT
ditto -x -k "$IPA" "$CHECK_DIR"
APP="$(find "$CHECK_DIR/Payload" -maxdepth 1 -name '*.app' | head -1)"
[ -n "$APP" ] || fail "no .app in the .ipa"
codesign --verify --strict --deep "$APP" || fail "codesign --verify failed"
codesign -d --entitlements :- "$APP" 2>/dev/null > "$CHECK_DIR/entitlements.plist"
security cms -D -i "$APP/embedded.mobileprovision" > "$CHECK_DIR/profile.plist" 2>/dev/null \
  || fail "cannot read embedded.mobileprovision"
codesign -dvv "$APP" 2>&1 | grep -q '^Authority=Apple Distribution' \
  || fail "the app is not signed with an Apple Distribution identity"

python3 -I - "$APP/Info.plist" "$CHECK_DIR/entitlements.plist" "$CHECK_DIR/profile.plist" \
  "$BUNDLE_ID" "$VERSION" "$BUILD" <<'PY'
import plistlib, sys
info_path, ent_path, prof_path, bundle_id, version, build = sys.argv[1:]
info = plistlib.load(open(info_path, "rb"))
ent = plistlib.load(open(ent_path, "rb"))
prof = plistlib.load(open(prof_path, "rb"))
problems = []
def expect(label, actual, wanted):
    ok = actual == wanted
    print(f"  {'ok ' if ok else 'BAD'} {label}: {actual!r}" + ("" if ok else f" (expected {wanted!r})"))
    if not ok: problems.append(label)
expect("CFBundleIdentifier", info.get("CFBundleIdentifier"), bundle_id)
expect("CFBundleShortVersionString", info.get("CFBundleShortVersionString"), version)
expect("CFBundleVersion", info.get("CFBundleVersion"), build)
expect("ITSAppUsesNonExemptEncryption", info.get("ITSAppUsesNonExemptEncryption"), False)
expect("aps-environment", ent.get("aps-environment"), "production")
# Absent means Production for a distribution-signed app; Development would point at the dev database.
env = ent.get("com.apple.developer.icloud-container-environment", "Production")
expect("iCloud container environment", env, "Production")
expect("iCloud containers", ent.get("com.apple.developer.icloud-container-identifiers"),
       ["iCloud.fr.vincentlauriat.remotedeck"])
expect("get-task-allow", ent.get("get-task-allow", False), False)
expect("profile lists no devices (App Store)", "ProvisionedDevices" in prof, False)
groups = ent.get("keychain-access-groups") or []
ok = any(g.endswith(".fr.vincentlauriat.remotedeck") for g in groups)
print(f"  {'ok ' if ok else 'BAD'} keychain group: {groups!r}")
if not ok: problems.append("keychain group")
if problems:
    sys.exit("refusing to upload: " + ", ".join(problems))
PY
ls -l "$IPA"

if [ "$DRY_RUN" = 1 ]; then
  step "Dry run: $IPA checked, nothing uploaded"
  exit 0
fi

# --- Upload -----------------------------------------------------------------------------------------
step "Upload to App Store Connect"
xcrun altool --upload-package "$IPA" --api-key "$NOTARY_KEY_ID" --api-issuer "$NOTARY_ISSUER_ID" \
  --p8-file-path "$KEY_PATH"
step "Uploaded $VERSION ($BUILD). Processing takes a few minutes; then App Store Connect › TestFlight › Internal Testing, and install from the TestFlight app on the device."
