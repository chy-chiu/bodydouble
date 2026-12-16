#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

APP_NAME="BodyDouble"
BUNDLE_ID="${BODYDOUBLE_DEV_BUNDLE_ID:-dev.bodydouble.debug}"
PRODUCT="bodydouble-menu-app"
EXECUTABLE_NAME="${BODYDOUBLE_DEV_EXECUTABLE_NAME:-$PRODUCT}"
CONFIGURATION="${BODYDOUBLE_SWIFT_CONFIGURATION:-debug}"
APP_DIR="$ROOT_DIR/.build/dev-app/$APP_NAME.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

mkdir -p "$ROOT_DIR/.build/cache" "$ROOT_DIR/.build/module-cache"

SWIFTPM_CACHE_PATH="$ROOT_DIR/.build/cache" \
CLANG_MODULE_CACHE_PATH="$ROOT_DIR/.build/module-cache" \
swift build --disable-sandbox --configuration "$CONFIGURATION" --product "$PRODUCT"

EXECUTABLE="$ROOT_DIR/.build/arm64-apple-macosx/$CONFIGURATION/$PRODUCT"
if [[ ! -x "$EXECUTABLE" ]]; then
  EXECUTABLE="$ROOT_DIR/.build/$CONFIGURATION/$PRODUCT"
fi
if [[ ! -x "$EXECUTABLE" ]]; then
  echo "Could not find built executable for $PRODUCT" >&2
  exit 1
fi

rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"
cp "$EXECUTABLE" "$MACOS_DIR/$EXECUTABLE_NAME"
chmod +x "$MACOS_DIR/$EXECUTABLE_NAME"

cat > "$CONTENTS_DIR/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleExecutable</key>
  <string>$EXECUTABLE_NAME</string>
  <key>CFBundleIdentifier</key>
  <string>$BUNDLE_ID</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>$APP_NAME</string>
  <key>CFBundleDisplayName</key>
  <string>$APP_NAME</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleSignature</key>
  <string>????</string>
  <key>CFBundleShortVersionString</key>
  <string>0.1.0</string>
  <key>CFBundleVersion</key>
  <string>1</string>
  <key>CFBundleSupportedPlatforms</key>
  <array>
    <string>MacOSX</string>
  </array>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>NSHumanReadableCopyright</key>
  <string>Local development build.</string>
  <key>NSAppleEventsUsageDescription</key>
  <string>BodyDouble may need to communicate with local browser automation during development.</string>
  <key>NSScreenCaptureUsageDescription</key>
  <string>BodyDouble captures the screen in memory to classify current activity locally.</string>
  <key>NSAppTransportSecurity</key>
  <dict>
  <key>NSAllowsArbitraryLoads</key>
  <false/>
    <key>NSAllowsLocalNetworking</key>
    <true/>
    <key>NSExceptionDomains</key>
    <dict>
      <key>localhost</key>
      <dict>
        <key>NSExceptionAllowsInsecureHTTPLoads</key>
        <true/>
        <key>NSIncludesSubdomains</key>
        <false/>
      </dict>
      <key>127.0.0.1</key>
      <dict>
        <key>NSExceptionAllowsInsecureHTTPLoads</key>
        <true/>
      </dict>
    </dict>
  </dict>
  <key>NSUserNotificationAlertStyle</key>
  <string>alert</string>
</dict>
</plist>
PLIST

printf 'APPL????' > "$CONTENTS_DIR/PkgInfo"

if command -v xattr >/dev/null 2>&1; then
  xattr -cr "$APP_DIR" 2>/dev/null || true
fi

if [[ "${BODYDOUBLE_DEV_CODESIGN:-1}" == "1" ]] && command -v codesign >/dev/null 2>&1; then
  codesign --force --sign - "$APP_DIR" >/dev/null
fi

echo "$APP_DIR"
