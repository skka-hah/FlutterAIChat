#!/bin/sh
# Runner build phase: stage resources before app signing, outside App.framework.
set -eu

root="${SRCROOT:?}/.."
destination="${TARGET_BUILD_DIR:?}/${UNLOCALIZED_RESOURCES_FOLDER_PATH:?}/DebugAssets"
cases=assets/debug/test_cases.json
defaults=config/local_defaults.json

# Clean only this phase's own outputs on incremental builds.
rm -f "$destination/$cases" "$destination/$defaults"
[ "${CONFIGURATION:?}" = Debug ] && [ "${FLUTTER_BUILD_MODE:-debug}" = debug ] || exit 0

mkdir -p "$destination/assets/debug"
cp "$root/$cases" "$destination/$cases"
if [ -z "${CI:-}" ] && [ -f "$root/$defaults" ]; then
  mkdir -p "$destination/config"
  cp "$root/$defaults" "$destination/$defaults"
fi
