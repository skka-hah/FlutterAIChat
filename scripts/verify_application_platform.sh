#!/usr/bin/env bash
set -euo pipefail

# Tiered verification harness for the standalone Application platform.
#
# Usage:
#   bash scripts/verify_application_platform.sh --offline
#   bash scripts/verify_application_platform.sh --live deepseek [case_id]
#   bash scripts/verify_application_platform.sh --ios <udid>

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

if command -v fvm >/dev/null 2>&1 && [[ -f ".fvmrc" ]]; then
  FLUTTER_CMD=(fvm flutter)
  DART_CMD=(fvm dart)
else
  FLUTTER_CMD=(flutter)
  DART_CMD=(dart)
fi

MODE="${1:---offline}"
shift || true

run_offline() {
  echo "==> [1/4] Application contract sync, compiler, runtime, tools, and UI tests"
  "${FLUTTER_CMD[@]}" test --no-pub \
    test/services/application/application_contract_sync_test.dart \
    test/services/application/application_react_compiler_test.dart \
    test/services/application/application_session_test.dart \
    test/services/application/application_inspection_test.dart \
    test/services/application/application_authoring_progress_parser_test.dart \
    test/services/application/application_lifecycle_test.dart \
    test/services/tool_result_context_projector_test.dart \
    test/tools/handlers/artifact_icon_lookup_test.dart \
    test/tools/handlers/create_application_tools_test.dart \
    test/tools/handlers/inspect_application_tool_handler_test.dart \
    test/pages/application_page_test.dart \
    test/widgets/application/draggable_immersive_capsule_test.dart \
    test/widgets/chat_blocks/artifact_block_test.dart \
    test/widgets/chat_blocks/artifact_page_loading_test.dart \
    test/widgets/chat_timeline/answer_application_link_test.dart

  echo "==> [2/4] Complex multi-file application & 120 Hz waiting UX benchmarks"
  "${FLUTTER_CMD[@]}" test --no-pub \
    test/perf/application_complex_benchmark_test.dart

  echo "==> [3/4] Static analysis on Application platform files"
  "${DART_CMD[@]}" analyze analysis_options.yaml \
    lib/models/artifact/application_display.dart \
    lib/models/artifact/application_runtime.dart \
    lib/services/application \
    lib/services/artifact/artifact_icons.dart \
    lib/services/tool_result_context_projector.dart \
    lib/tools/handlers/artifact_icon_lookup.dart \
    lib/tools/handlers/artifact_source_publisher.dart \
    lib/tools/handlers/create_application_guideline_tool_handler.dart \
    lib/tools/handlers/create_application_tool_handler.dart \
    lib/tools/handlers/inspect_application_tool_handler.dart \
    lib/pages/application_page.dart \
    lib/widgets/application/draggable_immersive_capsule.dart \
    lib/widgets/chat_blocks/artifact_authoring_loading.dart \
    test/services/application \
    test/tools/handlers/inspect_application_tool_handler_test.dart \
    test/widgets/application/draggable_immersive_capsule_test.dart \
    test/perf/application_complex_benchmark_test.dart \
    test/testing/node_react_compiler.dart

  echo "==> [4/4] Product boundary & private path lint"
  "${DART_CMD[@]}" run tool/check_product_imports.dart
  python3 scripts/lint_private_paths.py --all

  echo "PASS: Application platform offline harness completed cleanly."
}

run_live() {
  local provider="${1:-}"
  if [[ -z "$provider" ]]; then
    echo "Usage: bash scripts/verify_application_platform.sh --live <provider_id> [case_id] [chatCompletions|responses|anthropic]" >&2
    exit 2
  fi
  local case_id="${2:-}"
  local style="${3:-chatCompletions}"

  local env_var plain_name
  case "$style" in
    chatCompletions)
      env_var="HEADLESS_LIVE_PROVIDER_CHAT_COMPLETIONS"
      plain_name="openaiChatCompletions"
      ;;
    responses)
      env_var="HEADLESS_LIVE_PROVIDER_RESPONSES"
      plain_name="openaiResponses"
      ;;
    anthropic)
      env_var="HEADLESS_LIVE_PROVIDER_ANTHROPIC"
      plain_name="anthropicMessages"
      ;;
    *)
      echo "Unsupported API style: $style (expected chatCompletions|responses|anthropic)" >&2
      exit 2
      ;;
  esac

  local cases=()
  if [[ -n "$case_id" ]]; then
    cases=("$case_id")
  else
    cases=(
      "app-complex-3d-neon-orbit"
      "app-complex-2d-othello-worker"
      "app-complex-utility-expense-workbench"
    )
  fi

  local failures=0
  for cid in "${cases[@]}"; do
    echo "================ LIVE APPLICATION HARNESS: $cid ($provider / $style) ================"
    local log_file
    log_file="$(mktemp)"
    if env "$env_var=$provider" HEADLESS_APPLICATION_CASE="$cid" \
      "${FLUTTER_CMD[@]}" test --no-pub --tags live-headless-agent \
        test/integration/chat_send_live/chat_send_live_application_test.dart \
        --plain-name "$plain_name" >"$log_file" 2>&1; then
      echo "RESULT [$cid]: PASS"
    else
      echo "RESULT [$cid]: FAIL"
      failures=$((failures + 1))
    fi
    grep -E "Application probe |Application saved |tool\.start |tool execution failed|TimeoutException|react_syntax_error" "$log_file" | head -n 40 || true
    rm -f "$log_file"
  done

  if [[ "$failures" -gt 0 ]]; then
    echo "FAIL: $failures live case(s) failed." >&2
    exit 1
  fi
  echo "PASS: All live application case(s) succeeded."
}

run_ios_guide() {
  local udid="${1:-<IOS_DEVICE_UDID>}"
  cat <<EOF
Physical iOS WebView verification checklist:
1. Build and install integration runner on connected device:
   ${FLUTTER_CMD[*]} build ios --release --no-codesign -t integration_test/application_runtime_test.dart
   (or signed Release via Xcode / xcrun devicectl for wireless devices)
2. Verify all 3 runtime checks pass on device:
   - html application runtime & storage
   - react application runtime & edit persistence
   - immersive_react_three_game (WebGL2 frames, lucide-react, companion edit, live error -> assistant fix draft)
3. Restore standard app build onto device:
   bash scripts/ios_install_release.sh "$udid"
EOF
}

case "$MODE" in
  --offline)
    run_offline
    ;;
  --live)
    run_live "$@"
    ;;
  --ios)
    run_ios_guide "$@"
    ;;
  *)
    echo "Unknown mode: $MODE (expected --offline, --live, or --ios)" >&2
    exit 2
    ;;
esac
