#!/usr/bin/env bash

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
STUB_DIR="$(mktemp -d)"
trap 'rm -rf "$STUB_DIR"' EXIT

cat > "$STUB_DIR/xcrun" <<'STUB'
#!/usr/bin/env bash
if [[ "$*" != *"connected"* || "${DEVICE_STATE:-}" != "connected" ]]; then
  echo "No matching devices found."
else
  echo "test-device"
fi
STUB
cat > "$STUB_DIR/flutter" <<'STUB'
#!/usr/bin/env bash
if [[ "${1:-}" == "--version" ]]; then
  echo "Flutter 3.35.7"
  exit 0
fi
echo "build-started"
exit 42
STUB
chmod +x "$STUB_DIR/xcrun" "$STUB_DIR/flutter"

output="$(env -u IOS_DEVICE_ID PATH="$STUB_DIR:$PATH" DEVICE_STATE=connected \
  bash "$ROOT_DIR/scripts/ios_install_release.sh" 2>&1 || true)"
if [[ "$output" != *"build-started"* ]]; then
  echo "A connected device should be selected."
  exit 1
fi

output="$(env -u IOS_DEVICE_ID PATH="$STUB_DIR:$PATH" DEVICE_STATE=missing \
  bash "$ROOT_DIR/scripts/ios_install_release.sh" 2>&1 || true)"
if [[ "$output" != *"No available paired iOS devices found."* || "$output" == *"build-started"* ]]; then
  echo "An empty device list should stop before building."
  exit 1
fi
