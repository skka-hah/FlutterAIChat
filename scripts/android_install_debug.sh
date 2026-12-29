#!/usr/bin/env bash

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
EXPECTED_FLUTTER_VERSION="3.35.7"
PRODUCT="${ANDROID_PRODUCT:-standard}"

usage() {
  cat <<'EOF'
Usage: bash scripts/android_install_debug.sh [device_id]

Builds the latest debug APK and installs it to an Android device using
adb overwrite install (-r -t) only. It does not fall back to uninstall.

Arguments:
  device_id    Optional Android device serial. If omitted and exactly one
               physical device is connected, that device is used.

Environment:
  ANDROID_PRODUCT         standard (default) or labs
  ANDROID_DEBUG_TARGET    Registered smoke-test entry for this product
  DSH_ANDROID_BUNDLE_DIR  Optional staged Android payload for Labs
EOF
}

resolve_flutter_cmd() {
  local flutter_version
  flutter_version="$(flutter --version 2>/dev/null | head -n 1 || true)"
  if [[ "$flutter_version" == *"$EXPECTED_FLUTTER_VERSION"* ]]; then
    echo "flutter"
    return
  fi

  if command -v fvm >/dev/null 2>&1; then
    echo "fvm flutter"
    return
  fi

  echo "Flutter $EXPECTED_FLUTTER_VERSION or fvm is required." >&2
  return 1
}

resolve_device_id() {
  local requested_device="${1:-}"
  if [[ -n "$requested_device" ]]; then
    echo "$requested_device"
    return
  fi

  if [[ -n "${ANDROID_SERIAL:-}" ]]; then
    echo "$ANDROID_SERIAL"
    return
  fi

  local devices=()
  while IFS= read -r device; do
    if [[ -n "$device" ]]; then
      devices+=("$device")
    fi
  done < <(adb devices | awk 'NR>1 && $2=="device" {print $1}')

  if [[ "${#devices[@]}" -eq 1 ]]; then
    echo "${devices[0]}"
    return
  fi

  if [[ "${#devices[@]}" -eq 0 ]]; then
    echo "No connected Android devices found." >&2
  else
    echo "Multiple Android devices detected. Please pass a device id." >&2
    adb devices >&2
  fi
  exit 1
}

main() {
  if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    usage
    exit 0
  fi

  local device_id flutter_cmd target apk_path
  target="$(python3 "$ROOT_DIR/scripts/android_product.py" target)"
  device_id="$(resolve_device_id "${1:-}")"
  flutter_cmd="$(resolve_flutter_cmd)"

  echo "Using Flutter command: $flutter_cmd"
  echo "Target Android device: $device_id"
  echo "Building latest debug APK..."
  # Flutter copies a fresh APK to this exact name after a successful assemble.
  # Never accept an older output if the copy step was skipped.
  rm -f "$ROOT_DIR/build/app/outputs/flutter-apk/app-$PRODUCT-debug.apk"
  (cd "$ROOT_DIR" && $flutter_cmd build apk --debug --flavor "$PRODUCT" --target "$target")
  apk_path="$(python3 "$ROOT_DIR/scripts/android_product.py" verify)"

  echo "Installing debug APK with adb overwrite install (-r -t)..."
  adb -s "$device_id" install -r -t "$apk_path"
  echo "Installation completed at: $(date '+%Y-%m-%d %H:%M:%S')"
}

main "$@"
