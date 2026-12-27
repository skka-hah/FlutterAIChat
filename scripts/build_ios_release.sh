#!/usr/bin/env bash
# Internal inspection only. Never sign, install, archive, or reuse a previous .app.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "$(flutter --version 2>/dev/null | head -1 || true)" == *"Flutter 3.35.7 "* ]]; then
  sdk=(flutter)
else
  sdk=(fvm flutter)
fi
exec python3 -B scripts/ci/ios_release.py "${sdk[@]}"
