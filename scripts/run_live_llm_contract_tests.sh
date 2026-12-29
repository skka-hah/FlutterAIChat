#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: bash scripts/run_live_llm_contract_tests.sh [--api-style STYLE] PROVIDER_ID ...
Styles: chat-completions, anthropic, responses. Each flag applies to the next ID only.
Example: bash scripts/run_live_llm_contract_tests.sh minimax-openai minimax-anthropic --api-style responses "$RESPONSES_PROVIDER_ID"
Set LIVE_LLM_LOCAL_DEFAULTS_PATH to use a defaults file outside this checkout.
EOF
}

if [[ $# -eq 0 ]]; then
  usage >&2
  exit 1
elif [[ "$1" == --help || "$1" == -h ]]; then
  usage
  exit 0
fi

# Validate the entire request before starting any potentially billable tests.
providers=()
styles=()
while (( $# )); do
  case "$1" in
    --api-style)
      if (( $# < 3 )); then
        usage >&2
        exit 1
      fi
      style="$2"
      shift 2
      ;;
    *anthropic*) style=anthropic ;;
    *responses*) style=responses ;;
    *openai*|*chat-completions*|*chat_completions*) style=chat-completions ;;
    *)
      echo "Cannot infer the provider protocol. Use --api-style STYLE PROVIDER_ID." >&2
      exit 1
      ;;
  esac
  case "$style" in
    chat-completions|anthropic|responses) ;;
    *) usage >&2; exit 1 ;;
  esac
  if [[ -z "${1//[[:space:]]/}" || "$1" == -* ]]; then
    usage >&2
    exit 1
  fi
  providers+=("$1")
  styles+=("$style")
  shift
done

cd "$(dirname "${BASH_SOURCE[0]}")/.."
expected="$(python3 -c 'import json; print(json.load(open(".fvmrc"))["flutter"])')"
version="$(flutter --version 2>/dev/null | head -n 1 || true)"
if [[ "$version " == "Flutter $expected "* ]]; then
  flutter_cmd=(flutter)
elif command -v fvm >/dev/null 2>&1; then
  flutter_cmd=(fvm flutter)
else
  echo "Flutter $expected or fvm is required." >&2
  exit 1
fi

echo "Running local configurable_http_llm contract tests..."
"${flutter_cmd[@]}" test test/models/llm/configurable_http_llm_test.dart

for i in "${!providers[@]}"; do
  style="${styles[$i]}"
  case "$style" in
    anthropic) variable=HEADLESS_LIVE_PROVIDER_ANTHROPIC ;;
    responses) variable=HEADLESS_LIVE_PROVIDER_RESPONSES ;;
    chat-completions) variable=HEADLESS_LIVE_PROVIDER_CHAT_COMPLETIONS ;;
  esac
  echo "Running $style headless live tests..."
  env "$variable=${providers[$i]}" "${flutter_cmd[@]}" test --tags live-headless-agent \
    "test/integration/chat_send_live/chat_send_live_${style//-/_}_test.dart"
done
