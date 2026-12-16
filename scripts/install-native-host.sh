#!/usr/bin/env bash
set -euo pipefail

if [[ $# -lt 2 ]]; then
  echo "usage: $0 EXTENSION_ID NATIVE_HOST_PATH" >&2
  exit 2
fi

extension_id="$1"
host_path="$2"
if [[ ! "$extension_id" =~ ^[a-p]{32}$ ]]; then
  echo "extension ID must be the 32-character ID shown by Vivaldi" >&2
  exit 2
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

if command -v plutil >/dev/null 2>&1; then
  plutil -lint "$target_file" >/dev/null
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
