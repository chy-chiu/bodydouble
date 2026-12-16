#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

DEVELOPMENT_TEAM="${BODYDOUBLE_DEVELOPMENT_TEAM:-}"
NOTARY_PROFILE="${BODYDOUBLE_NOTARY_PROFILE:-}"
RELEASE_DIR="$ROOT_DIR/.build/release"
ARCHIVE_PATH="$RELEASE_DIR/BodyDouble.xcarchive"
EXPORT_DIR="$RELEASE_DIR/export"
APP_PATH="$EXPORT_DIR/BodyDouble.app"
SUBMISSION_PATH="$RELEASE_DIR/BodyDouble.zip"

if [[ -z "$DEVELOPMENT_TEAM" ]]; then
  echo "BODYDOUBLE_DEVELOPMENT_TEAM is required." >&2
  exit 2
fi
if [[ -z "$NOTARY_PROFILE" ]]; then
  echo "BODYDOUBLE_NOTARY_PROFILE is required (created with xcrun notarytool store-credentials)." >&2
  exit 2
fi
if [[ -e "$RELEASE_DIR" ]]; then
  echo "$RELEASE_DIR already exists; move it aside or remove that specific build directory before retrying." >&2
  exit 2
fi
if ! security find-identity -v -p codesigning | rg -q 'Developer ID Application'; then
  echo "No Developer ID Application identity is available in the active keychain." >&2
  exit 1
fi

xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null
mkdir -p "$RELEASE_DIR"

xcodebuild \
  -project macos/BodyDouble.xcodeproj \
  -scheme BodyDouble \
  -configuration Release \
  -archivePath "$ARCHIVE_PATH" \
  DEVELOPMENT_TEAM="$DEVELOPMENT_TEAM" \
  CODE_SIGN_IDENTITY="Developer ID Application" \
  archive

xcodebuild \
  -exportArchive \
  -archivePath "$ARCHIVE_PATH" \
  -exportPath "$EXPORT_DIR" \
  -exportOptionsPlist macos/ExportOptions.plist

codesign --verify --deep --strict --verbose=2 "$APP_PATH"
ditto -c -k --keepParent "$APP_PATH" "$SUBMISSION_PATH"
xcrun notarytool submit "$SUBMISSION_PATH" --keychain-profile "$NOTARY_PROFILE" --wait
xcrun stapler staple "$APP_PATH"
xcrun stapler validate "$APP_PATH"
spctl --assess --type execute --verbose=2 "$APP_PATH"

echo "$APP_PATH"
