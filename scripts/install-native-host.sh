#!/usr/bin/env bash
# Installs the BodyDouble native messaging host for Vivaldi.
#
#   scripts/install-native-host.sh                      # build, copy and register with the default extension ID
#   scripts/install-native-host.sh EXTENSION_ID HOST    # register an existing host binary for another ID
#
# The extension's manifest.json carries a fixed "key", so an unpacked load of extension/
# always gets the default ID below.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

DEFAULT_EXTENSION_ID="hgfinjkihkbkeeajdnjcakhbmbcfcjme"
extension_id="${1:-$DEFAULT_EXTENSION_ID}"
host_path="${2:-}"

if [[ ! "$extension_id" =~ ^[a-p]{32}$ ]]; then
  echo "extension ID must be the 32-character ID shown by Vivaldi" >&2
  exit 2
fi

if [[ -z "$host_path" ]]; then
  mkdir -p .build/cache .build/module-cache
  SWIFTPM_CACHE_PATH="$PWD/.build/cache" CLANG_MODULE_CACHE_PATH="$PWD/.build/module-cache" \
    swift build --disable-sandbox -c release --product bodydouble-native-host
  bin_dir="$HOME/Library/Application Support/BodyDouble/bin"
  mkdir -p "$bin_dir"
  cp "$(swift build -c release --show-bin-path)/bodydouble-native-host" "$bin_dir/bodydouble-native-host"
  chmod 755 "$bin_dir/bodydouble-native-host"
  host_path="$bin_dir/bodydouble-native-host"
fi

if [[ ! -x "$host_path" ]]; then
  echo "native host is not executable: $host_path" >&2
  exit 2
fi
host_path="$(cd "$(dirname "$host_path")" && pwd)/$(basename "$host_path")"
target_dir="$HOME/Library/Application Support/Vivaldi/NativeMessagingHosts"
target_file="$target_dir/com.bodydouble.native_host.json"

mkdir -p "$target_dir"
sed \
  -e "s#__EXTENSION_ID__#$extension_id#g" \
  -e "s#__BODYDOUBLE_NATIVE_HOST_PATH__#$host_path#g" \
  "native-host/host-manifest-template.json" > "$target_file"
chmod 600 "$target_file"

if ! python3 -c 'import json, sys; json.load(open(sys.argv[1]))' "$target_file"; then
  echo "manifest verification failed: not valid JSON" >&2
  exit 1
fi
if ! grep -Fq "chrome-extension://$extension_id/" "$target_file"; then
  echo "manifest verification failed: allowed origin missing" >&2
  exit 1
fi
if ! grep -Fq "\"path\" : \"$host_path\"" "$target_file" && ! grep -Fq "\"path\": \"$host_path\"" "$target_file"; then
  echo "manifest verification failed: host path missing" >&2
  exit 1
fi

echo "Installed and verified $target_file"
echo "Extension ID: $extension_id"
echo "Next: in Vivaldi open vivaldi://extensions, enable Developer mode, Load unpacked → $ROOT_DIR/extension"
echo "      and turn on \"Allow in Private\" for the extension so private windows are covered too."
