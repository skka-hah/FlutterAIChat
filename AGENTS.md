# AGENTS.md

Flutter AI Chat has two Android products (`Standard` and `Labs`). Start with the [documentation index](docs/README.md) for current boundaries, tests, and historical context. Follow [architecture writing rules](docs/architecture/AGENTS.md) when editing architecture docs.

## Development & Verification Commands

Use the SDK in [.fvmrc](.fvmrc) (Flutter 3.35.7). Prefix commands with `fvm` when the active SDK differs.

```bash
flutter pub get --enforce-lockfile
dart analyze analysis_options.yaml lib test integration_test scripts tool
dart run tool/check_product_imports.dart
python3 -B scripts/ci/test_health_report.py --check-baseline scripts/ci/test_health_baseline.json
unset RUN_LIVE_SKILL_TEST
flutter test --no-pub --exclude-tags live-headless-agent
```

- Keep [historical regression checks](docs/ci/README.md) linked to real assertions in `docs/ci/history/`. Update paths and test names when moving or renaming mapped tests, and make any coverage loss explicit.
- Follow [testing standards](docs/testing/README.md): assert observable behavior over literal style tokens or static types, reuse `test/testing/` fakes, keep test files focused (`<= 800` lines), prefer deterministic barriers over `Future.delayed`, and tag visual baselines under `test/golden/` with `@Tags(['golden'])`.
- For agent-loop regressions, prefer simulated integration tests (fake planner/tools + real `TurnHarness`, `AgentEventProcessor`, and projection providers) before heavier e2e flows.

## Run, Debug, Live Checks & Builds

- **iOS**: Default to signed Release via `bash scripts/ios_install_release.sh "$IOS_DEVICE_ID"` (rebuilds, installs, verifies, and copies local defaults into private Application Support; never bundle `config/local_defaults.json` into Release resources). Use Debug only when requested or required for debugging/integration tests. Unsigned inspection: `bash scripts/build_ios_release.sh`.
- **Android**: Always install debug builds with `bash scripts/android_install_debug.sh "$ANDROID_SERIAL"` (add `ANDROID_PRODUCT=labs` for Labs; supply `DSH_ANDROID_BUNDLE_DIR` only for embedded Labs testing). Never use `flutter install`, uninstall, wipe data, use stale/unflavored APKs, or retry a failed overwrite with a clean install. Only build release/profile on Android when explicitly requested; keep APKs, AABs, and signing material out of Git.
  - Debug logs: clear `files/logs/app.log` before reproducing, then inspect with `bash scripts/android_capture_app_log.sh clear|show|export`. Use `logcat` only as supplemental evidence. See [logging](docs/architecture/logging.md).
- **Web**: For automation, prefer `flutter run -d web-server --release --web-hostname 127.0.0.1 --web-port 7357` reusing the same URL and Chrome profile. Distribute only the isolated directory printed by `bash scripts/build_web_release.sh`.
- **Live provider contracts**: Keep the default suite offline and credential-free. When changing `ConfigurableHttpLLM`, adapters, runtimes, or request payloads, run `flutter test test/models/llm/configurable_http_llm_test.dart` first, then `bash scripts/run_live_llm_contract_tests.sh` for every affected API style. Verify first-round planner parsing and append-only transcript tool round trips. See [provider contracts](docs/architecture/provider-adapter-runtime-and-live-matrix.md) and [live test entry points](docs/ci/README.md#真实请求的测试入口).

## Project Skills (On-Demand Playbooks)

Load the matching skill before planning, implementing, debugging, or reviewing work in its scope:

| Scope | Skill | Trigger Rule |
| --- | --- | --- |
| Any user-visible Flutter UI, interaction, state, focus, gesture, loading, motion, theme, or layout change | [flutter-ui-design](.agents/skills/flutter-ui-design/SKILL.md) | **Automatic**—apply even when the request only describes a business feature. Every enabled button must have visible press feedback. Skip purely internal changes. |
| General chat quality, planning, context, tool interaction, answer presentation, and eval regressions | [improve-ai-chat](.agents/skills/improve-ai-chat/SKILL.md) | Use when evaluating or improving chat behavior; verify natural prompts, transfer, and counterexamples. |
| Standalone `create_application` runtime (HTML/React/Three.js), compiler, SDK, sandbox, or authoring flow | [application-platform](.agents/skills/application-platform/SKILL.md) | Use for all standalone app platform changes and tiered verification (`scripts/verify_application_platform.sh`). |
| Inline `create_visualization` streaming render bugs (remounts, white screen, height jumps) | [create-artifact-render-analysis](.agents/skills/create-artifact-render-analysis/SKILL.md) | Use for log-backed diagnosis of inline visualization preview issues. |

## Documentation Map

- [Documentation index](docs/README.md) · [Architecture overview](docs/architecture/project-architecture-overview.md) · [Pending validation & proposals](docs/feature_todo.md)
- Runtime & Agent: [session backends](docs/architecture/chat-session-backend-boundary.md) · [local Agent loop](docs/architecture/agent-loop-boundaries-and-decoupling.md) · [append-only transcript](docs/architecture/append-only-transcript.md) · [session context](docs/architecture/session-context-management.md) · [tool batching](docs/architecture/tool-batching.md)
- Protocol, UI & Capabilities: [provider contracts](docs/architecture/provider-adapter-runtime-and-live-matrix.md) · [streaming & projection](docs/architecture/streaming-message-preview-and-projection-pipeline.md) · [tool presentation](docs/architecture/tool-presentation-event-boundary.md) · [Answer UI framework](docs/architecture/answer-ui-framework.md) · [file sandbox](docs/architecture/file-sandbox-architecture.md) · [Skill & host actions](docs/architecture/skill-and-host-actions.md) · [host capability reuse](docs/architecture/host-capabilities-and-ai-native-reuse.md) · [remote MCP](docs/architecture/remote-mcp-boundary.md) · [logging](docs/architecture/logging.md)
- Quality & Delivery: [testing standards](docs/testing/README.md) · [historical checks & delivery](docs/ci/README.md)

## Global Non-Negotiable Guardrails

### Product & Host Boundaries

- `Standard` starts at `lib/main.dart` (`com.skka.ai_chat`) and must keep its transitive import graph free of Labs (verified by `tool/check_product_imports.dart`). Only `lib/main_labs.dart` installs Labs overrides (`lib/labs/`, `android/app/src/labs/`). Never add a runtime switch enabling Labs in Standard.
- Keep `scripts/android_targets.json`, `scripts/ci/android_policy.json`, flavors, installation scripts, and CI checks aligned. Never sign or publish Labs through Standard channels, and keep debug assets/test cases out of common Release assets.
- Use `com.skka` for first-party application IDs; upgrade drills require matching application ID and signing certificate.
- Enable shared features on every host meeting their storage, runtime, and permission requirements; gate platform operations by capability. Keep device-control services out of Standard; both Android products support opt-in recent photos while preserving system picking after denial.
- Always resolve the current session owner before dispatching, paginating, restoring, or confirming. Preserve unsupported external records, refuse invalid bindings, never fall back to local Agent execution, and invalidate old callbacks/approvals on connection change.

### Architecture & Execution Layering

- Layering: UI (`lib/pages/`, `lib/widgets/`) → Providers/Controllers (`lib/providers/`, `lib/controllers/`, composition at `lib/providers/chat_providers.dart`) → Services/Models (`lib/services/`, `lib/models/`) → Persistence (`lib/database/`, repositories, storage). Keep `ChatController` thin via narrow coordinators (`ChatSendCoordinator`, `ChatInteractionCoordinator`, `ChatSessionCoordinator`, `ChatSummaryController`, `ChatPreferencesController`).
- `TurnHarness` (`lib/services/turn_harness.dart`) is the sole entry point for every local Agent task where the model selects tools or drives further model calls (enforced by `test/scripts/model_execution_boundary_test.dart`). Never bypass it with direct `BaseLLM.planTurnDecision()` or `AgentPlannerService.planNextDecision()` loops.
- `AgentRunManager` owns app-wide slots and per-group main-turn reservations; build a fresh `TurnHarness` and execution graph per attempt. Release slots on interaction suspension, check cancellation at async and mutation boundaries, and never replay external actions on startup recovery.
- `ToolDefinition.descriptionForModel` and structured `argumentSchema` are the only planner-facing tool specs. Prefer execution-time policy, confirmation, verifiers, and availability filtering over decision-time heuristics or keyword routing.
- Prompts live under `lib/services/prompt/` (English default; Chinese structurally aligned). User-authored system prompts are additive runtime sections only.
- All production LLM calls must go through shared model service entry points (`ConfigurableHttpLLM` orchestrator + `lib/models/llm/adapters/` protocol mapping + `lib/models/llm/runtime/` transport/SDK). Keep provider differences out of `TurnHarness`, controllers, and UI.

### Context, Sandbox, Capabilities & Surfaces

- Planner-visible context is strictly composed from mutually exclusive layers: runtime user context, latest snapshot summary, recent history after the snapshot boundary, and current turn transcript. Never pass UI `messages` directly as model input or persist compaction summaries into UI timeline messages. Keep tool calls, tool results, interaction results, and final answers distinguishable. See [session context](docs/architecture/session-context-management.md) and [transcript](docs/architecture/append-only-transcript.md).
- Agent-visible file paths use a file-native `/` root (`/workspaces`, `/skills`, `/memories`); host filesystem paths remain internal-only. Workspace is a file container only (`NULL` resolves to `.default`). Keep installed Skills read-only and protect `/memories` and `/memories/MEMORY.md`. See [file sandbox](docs/architecture/file-sandbox-architecture.md).
- Build reusable device, OS, and external integrations as surface-agnostic shared host capabilities first, then project across eligible surfaces without weakening permission, ownership, or sandbox checks. Use a Skill for workflows and a tool only for missing host operations. See [host capability reuse](docs/architecture/host-capabilities-and-ai-native-reuse.md) and [Skill & host actions](docs/architecture/skill-and-host-actions.md).
- Keep inline visualization (`create_visualization`), standalone applications (`create_application`), and native Answer UI (`packages/answer_ui`) separated by intended deliverable. Collapsing, browsing, viewing notices, or replaying history never grants consent or submits input. See [tool presentation](docs/architecture/tool-presentation-event-boundary.md) and [Answer UI](docs/architecture/answer-ui-framework.md).

### Privacy, Hygiene & Incremental Commits

- **No private paths**: Never expose machine-specific absolute filesystem paths in responses, Markdown links, artifacts, repo files, or shared logs. Use repo-relative paths here, commit-pinned links externally, and placeholders/env vars in commands. Run `python3 scripts/lint_private_paths.py` before committing (`--all` for full scan).
- **Internal-only policy**: Do not add backward-compatibility layers, migration shims, or retired-schema fallbacks unless explicitly requested.
- **Diagnostics & test fixtures**: `assets/debug/test_cases.json` is the single source of truth for manual/e2e cases. Personal cloud diagnostics require privately provisioned ingest-only credentials, explicit consent, and closed-schema + allowlist alignment (`docs/architecture/logging.md`); never forward logs, free text, paths, credentials, or device IDs.
- **Docs & workflow**: Add concise comments on public interfaces, DTOs, schemas, and external payloads. Keep `README.md` focused on product/setup/user-visible behavior; write specs/plans under `docs/superpowers/` in Chinese. Once specs/plans are written, implementation may start immediately unless paused. Update relevant tests, logging, `README.md`, and docs with feature changes.
- **Incremental local commits**: When a verified unit passes required checks, commit only task-owned files/hunks (preserve unrelated staged/unstaged work). Run `git diff --cached --check` and `python3 scripts/lint_private_paths.py` before committing. Report local commits, verification, and any pending work in handoff; push only when authorized.

## Harness Governance (Meta-Constraints)

These rules govern both the project harness and this section itself:

1. **Sensors Over Prose**: Whenever a rule can be enforced deterministically (`test/scripts/`, `tool/`, `scripts/ci/`, or analyzer lints), encode it in code and trim or remove the redundant prose.
2. **Map-Only Root & Single Source of Truth**: `AGENTS.md` holds only high-frequency commands, global cross-cutting guardrails, skill routing, and doc pointers. Put module-specific runtime semantics in `docs/architecture/*.md` and domain workflows in `.agents/skills/*/SKILL.md`. Do not leave temporary branch or migration notices here.
3. **Budget Conservation**: `AGENTS.md` and project skills are subject to automated size and hygiene checks in [harness_health_test.dart](test/scripts/harness_health_test.dart). Before adding a new global rule (or editing this section), verify it cannot be sunk into code, placed in an owning doc/skill, or merged to retire an older rule.
4. **Separate Rules from Evals**: When optimizing runtime prompts, tool descriptions, or authoring guidelines, evaluate changes against unchanged natural prompts and counterexamples (`assets/debug/test_cases.json`, offline contracts, and live suites). Never weaken assertions, drop hard cases, or encode case-specific heuristics to make a change pass.
