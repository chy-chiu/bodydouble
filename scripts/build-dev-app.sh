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
CLANG_MODULE_CACHE_PATH="$ROOT_DIR/.build/module-cache" swift build --disable-sandbox --configuration "$CONFIGURATION" --product bodydouble-mcp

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
# Read-only MCP server for other agents (see docs/setup.md); lives next to the app binary.
MCP_EXECUTABLE="$(dirname "$EXECUTABLE")/bodydouble-mcp"
if [[ -x "$MCP_EXECUTABLE" ]]; then
  cp "$MCP_EXECUTABLE" "$MACOS_DIR/bodydouble-mcp"
fi
chmod +x "$MACOS_DIR/$EXECUTABLE_NAME"
cp "$ROOT_DIR/macos/BodyDouble/AppIcon.icns" "$RESOURCES_DIR/AppIcon.icns"

cat > "$CONTENTS_DIR/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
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
  <key>NSCalendarsFullAccessUsageDescription</key>
  <string>BodyDouble reads today's events to plan work units around them and writes the unit events it creates.</string>
  <key>NSCameraUsageDescription</key>
  <string>BodyDouble can add a small camera picture-in-picture to your work-unit timelapse when you turn it on.</string>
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

# Let the app start the local vision model on its own (no environment variables needed) when the
# inference virtualenv exists. Override with BODYDOUBLE_SIDECAR_PYTHON at launch.
SIDECAR_PYTHON="${BODYDOUBLE_SIDECAR_PYTHON:-$ROOT_DIR/inference/.venv/bin/python}"
if [[ -x "$SIDECAR_PYTHON" ]]; then
  /usr/libexec/PlistBuddy -c "Add :BDSidecarPython string $SIDECAR_PYTHON" "$CONTENTS_DIR/Info.plist"
  /usr/libexec/PlistBuddy -c "Add :BDSidecarModuleRoot string $ROOT_DIR/inference" "$CONTENTS_DIR/Info.plist"
  echo "Local vision model: will start with $SIDECAR_PYTHON"
else
  echo "Local vision model: no inference virtualenv at $SIDECAR_PYTHON; samples no rule covers stay uncertain."
fi

printf 'APPL????' > "$CONTENTS_DIR/PkgInfo"

if command -v xattr >/dev/null 2>&1; then
  xattr -cr "$APP_DIR" 2>/dev/null || true
fi

if [[ "${BODYDOUBLE_DEV_CODESIGN:-1}" == "1" ]] && command -v codesign >/dev/null 2>&1; then
  # A stable identity keeps macOS privacy grants across rebuilds; ad-hoc signing loses them.
  IDENTITY="${BODYDOUBLE_DEV_SIGN_IDENTITY:-BodyDouble Dev}"
  if security find-identity -p codesigning 2>/dev/null | grep -q "\"$IDENTITY\""; then
    codesign --force --sign "$IDENTITY" "$APP_DIR" >/dev/null
  else
    codesign --force --sign - "$APP_DIR" >/dev/null
    echo "warning: ad-hoc signed. Screen Recording/Accessibility grants reset on every rebuild." >&2
    echo "         Run scripts/create-dev-signing-identity.sh once to fix that." >&2
  fi
fi

echo "$APP_DIR"
