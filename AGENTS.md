# AGENTS.md

Flutter AI Chat has two Android products. Start with the [documentation index](docs/README.md) for current implementation boundaries, tests and historical context. Follow the [architecture writing rules](docs/architecture/AGENTS.md) when editing architecture docs.

## Development commands

Use the version in [.fvmrc](.fvmrc) (Flutter 3.35.7). When the active SDK differs, use `fvm flutter` and `fvm dart` for the commands below.

```bash
flutter pub get --enforce-lockfile
dart analyze analysis_options.yaml lib test integration_test scripts tool
dart run tool/check_product_imports.dart
python3 -B scripts/ci/test_health_report.py --check-baseline scripts/ci/test_health_baseline.json
unset RUN_LIVE_SKILL_TEST
flutter test --no-pub --exclude-tags live-headless-agent
```

Keep [historical regression checks](docs/ci/README.md) linked to their actual assertions. When moving or renaming a mapped test, verify the behavior, update the path and full test name in `docs/ci/history/` and make any coverage loss explicit. Follow [testing architecture and standards](docs/testing/README.md) when adding or refactoring tests: assert observable behavior rather than literal style tokens or static types, reuse shared fakes under `test/testing/`, keep test suites focused (`<= 800` lines), prefer deterministic barriers over `Future.delayed`, and tag visual baselines under `test/golden/` with `@Tags(['golden'])`.

### Product boundaries

- Standard starts at `lib/main.dart` and uses Android application ID `com.skka.ai_chat`. Keep its transitive import graph free of Labs, including conditional exports and parts. Run `dart run tool/check_product_imports.dart` after changing entry points or shared providers.
- Only `lib/main_labs.dart` installs Labs overrides. DSH settings, credentials and adapters belong under `lib/labs/`, Android host code under `android/app/src/labs/`. Do not add a runtime switch that enables Labs in Standard.
- Enable shared features on every supported host that meets their storage, runtime, and authorization requirements. Gate platform-specific operations by the capabilities they require and document concrete host limitations.
- Both Android products support opt-in recent photos in the composer. Check permission state on open and request image access only on explicit action. Keep system picking available after denial. Device-control services and permissions stay out of Standard.
- Resolve the current session owner before dispatching, paginating, restoring or confirming. Preserve unsupported external records and refuse invalid bindings. Never fall back to local Agent execution. Connection changes invalidate old callbacks and approvals.
- Share model eligibility across local chat, default and text side-model selection. Keep dedicated image models in image settings and the full provider catalog, and preserve text conversation models with image input.
- Use `com.skka` for first-party application identifiers. Changing an Android application ID creates a new install with separate data. Only run upgrade drills with a matching application ID and signing certificate.
- Keep `scripts/android_targets.json`, Android flavors, `scripts/ci/android_policy.json`, installation scripts and CI checks aligned. Do not sign or publish Labs through Standard channels. Debug-only configuration and test cases stay out of common assets. The signed local iOS install script may copy `config/local_defaults.json` into the installed app's private Application Support directory for Release testing; never bundle that file into Release resources or distribute it. Only distribute the Web output checked by `bash scripts/build_web_release.sh`.

### Run and debug

- Default to signed Release builds for iOS. Install on a connected iPhone or iPad with `bash scripts/ios_install_release.sh`, which rebuilds, installs, verifies, and copies local defaults into private app storage. Use iOS debug builds only when explicitly requested or required by a specific debugging or integration test workflow. Default to debug builds on other platforms unless the user requests otherwise. Prefer a physical Android device for end-to-end checks when connected. For send-flow regressions combine manual device checks with Flutter, integration and relevant opt-in live suites. Only run release or profile on Android devices when explicitly requested.
- Always use the script below for Android debug installation. It rebuilds, verifies the product and package, then runs `adb install -r -t`. Never use `flutter install`, uninstall, wipe data, use an unflavored or stale APK, or retry a failed overwrite with a clean install. Inspect the error while preserving the original installation.
- Standard is the default. Only use registered `ANDROID_DEBUG_TARGET` entry points. Supply `DSH_ANDROID_BUNDLE_DIR` only for embedded Labs testing. iOS uses the signed Release installation script by default. Other platforms use Standard via `flutter run -d` with a specific device.

```bash
bash scripts/android_install_debug.sh "$ANDROID_SERIAL"
ANDROID_PRODUCT=labs bash scripts/android_install_debug.sh "$ANDROID_SERIAL"
```

For a new Android repro clear the app-private `files/logs/app.log` first, reproduce, then read that run. Use `logcat` only as supplemental evidence. Select the same product and device for all three commands. For Labs set `ANDROID_PRODUCT=labs`. See [logging](docs/architecture/logging.md) for capture and cleanup rules.

Personal cloud diagnostics require a privately provisioned ingest-only credential and explicit in-app consent. Keep credentials out of builds, local defaults and logs. Extend the closed event schema and the query allowlist together. Never forward local log lines, free text, paths, credentials or device IDs. Use synthetic events when verifying cloud ingestion.

```bash
bash scripts/android_capture_app_log.sh clear "$ANDROID_SERIAL"
bash scripts/android_capture_app_log.sh show "$ANDROID_SERIAL"
bash scripts/android_capture_app_log.sh export repro "$ANDROID_SERIAL"
```

### Live provider checks

Keep the default test suite independent of credentials and network access. For changes to `ConfigurableHttpLLM`, provider adapters, request payloads or API-style compatibility, run the mocked contract suite first, then opt-in live contracts for every affected API style. Prefer configured MiniMax or DeepSeek IDs and their configured base URLs. The wrapper runs the mock once before provider calls.

```bash
bash scripts/run_live_llm_contract_tests.sh minimax-openai minimax-anthropic
bash scripts/run_live_llm_contract_tests.sh --api-style responses "$RESPONSES_PROVIDER_ID"
```

- To run only the local mock use `flutter test test/models/llm/configurable_http_llm_test.dart`.
- Select the matching `HEADLESS_LIVE_PROVIDER_CHAT_COMPLETIONS`, `HEADLESS_LIVE_PROVIDER_ANTHROPIC` or `HEADLESS_LIVE_PROVIDER_RESPONSES` for individual live suites. Use `LIVE_LLM_LOCAL_DEFAULTS_PATH` for a private defaults file outside this checkout. See [commands and prerequisites](docs/ci/README.md#真实请求的测试入口).
- Verify first-round planner parsing and append-only transcript tool round trips. Investigate handshake, timeout, validation and response-shape failures. Plain text and summary smoke paths alone do not establish compatibility.

### Web automation

Prefer `flutter run -d web-server --release --web-hostname 127.0.0.1 --web-port 7357`. Reuse `http://127.0.0.1:7357` and the same normal Chrome profile. Changes of scheme, host, port or profile may hide stored history and preferences. Check the API key, model and base URL before testing real chat requests.

### Incremental Local Commits

- When a feature or fix is complete and its required checks pass, create a local commit for that unit before moving on or handing off. Split multi-part tasks into independently reviewable commits as each part is verified. Include relevant tests and docs in the same commit.
- Check the working tree and index before starting and again before committing. Stage only the files or hunks owned by the task. Review the staged diff and preserve changes staged by the user or another task. If ownership is unclear, leave the affected changes pending and explain why.
- If required checks are failing or pending, or the user asks to review changes before committing, leave that unit uncommitted and report what remains. Unrelated failures do not block a unit whose own checks passed.
- Review the staged diff with `git diff --cached --check` and run `python3 scripts/lint_private_paths.py` before committing. In the handoff, list the local commits, verification performed, and any pending validation or uncommitted work. Push only when the user authorizes it.

### Building

- Keep APKs, app bundles and signing material out of Git. Use the [Android delivery workflow](docs/ci/README.md#android-交付) for isolated previews and signed release drafts.
```bash
# Android. Prefix Flutter commands with fvm when using another active SDK.
flutter build apk --debug --flavor standard -t lib/main.dart
flutter build apk --debug --flavor labs -t lib/main_labs.dart

# Install the signed iOS Standard Release on the connected device.
bash scripts/ios_install_release.sh "$IOS_DEVICE_ID"

# Inspect the unsigned iOS Standard build without integration_test or local defaults.
bash scripts/build_ios_release.sh

# Distribute only the isolated Web directory printed by this command.
bash scripts/build_web_release.sh
```

## Documentation map

- [Architecture and implementation entry points](docs/architecture/project-architecture-overview.md)
- [Session backends](docs/architecture/chat-session-backend-boundary.md), [local Agent loop](docs/architecture/agent-loop-boundaries-and-decoupling.md), [transcript](docs/architecture/append-only-transcript.md) and [session context](docs/architecture/session-context-management.md)
- [Provider contracts](docs/architecture/provider-adapter-runtime-and-live-matrix.md), [streaming](docs/architecture/streaming-message-preview-and-projection-pipeline.md), [tool presentation](docs/architecture/tool-presentation-event-boundary.md), [file sandbox](docs/architecture/file-sandbox-architecture.md) and [host capability reuse](docs/architecture/host-capabilities-and-ai-native-reuse.md)
- [Testing architecture and standards](docs/testing/README.md) and [historical regression checks](docs/ci/README.md)
- [Pending validation and proposals](docs/feature_todo.md). Check current docs and source before following older plans.

## Architecture Overview

### Core Structure

- The app uses `flutter_riverpod` with split provider/controller boundaries.
- `lib/providers/chat_providers.dart` is the composition entry; UI should consume providers and controller facades instead of embedding orchestration logic in widgets.
- Keep `ChatController` thin. Prefer adding narrow coordinators/services instead of growing a god object.
- Core layering is:
  1. UI (`lib/pages/`, `lib/widgets/`)
  2. Providers / Controllers (`lib/providers/`, `lib/controllers/`)
  3. Agent loop / session context / tool runtime (`lib/services/`, `lib/models/`)
  4. Persistence (`lib/database/`, repositories, storage)

### Controller and Prompt Boundaries

- `ChatSendCoordinator` owns send transaction lifecycle and streaming terminal handling.
- `ChatInteractionCoordinator` owns ask-user-question draft handoff and answer submission.
- `ChatSessionCoordinator` owns group load/select/delete and pagination.
- `ChatSummaryController` owns auto-summary scheduling and title updates.
- `ChatPreferencesController` owns system prompt persistence.
- Prompt management lives under `lib/services/prompt/`.
- User-authored system prompts are additive runtime sections, not overrides of core rules.
- Default prompt locale is English; Chinese copies must stay structurally aligned with English.

### Agent / Planner Guardrails

- `TurnHarness` is the entry point for every local Agent task, including model recommendation and any task where the model chooses tools or drives further model calls. This rule covers UI, headless, and background execution, including feature-level integration tests. DSH owns execution for external sessions.
- `AgentRunManager` owns app-wide execution slots and per-group main-turn reservations. Bind send, resume, preview callbacks and stop actions to the owning group and execution. Reserve the group before asynchronous work and release the slot when an interaction suspends the turn.
- Build a fresh `TurnHarness` and planner/tool execution graph for each execution attempt. Keep follow-up inputs, file-read history, and automatic summary timers scoped to their conversation. Coordinate writes at the shared storage or file resource.
- `TurnHarness` calls `AgentPlannerService.planNextDecision()` and coordinates tool execution, transcript replay, cancellation checks, and completion. A feature may supply task instructions, tool definitions, budgets, and result validation.
- Apply the local chat budget before dispatch. Carry planner and tool counts across active compaction. Stop at the attempt deadline, preserve completed results, and settle undispatched calls against their original IDs.
- Check cancellation after asynchronous preparation and at the mutation boundary. Startup recovery may project an authoritative terminal event or an editable recovery draft. It must never replay a provider or host action.
- Do not bypass the harness with direct `BaseLLM.planTurnDecision()` calls from a feature or with a feature-managed sequence of planning, execution, and resubmission. This includes fixed-stage flows and tasks that return only JSON.
- The [model execution boundary test](test/scripts/model_execution_boundary_test.dart) checks production references to both planner methods as part of the offline suite. Verify a new Agent feature through its normal `TurnHarness` entry point.
- `ToolDefinition.descriptionForModel` is the only planner-facing tool description source; new tools must provide `descriptionForModel` and structured `argumentSchema`.
- Do not reintroduce hard-coded planner routing, keyword-trigger tool rules, prompt-only safety patches, or legacy JSON planner compatibility.
- Prefer execution-time safeguards such as confirmation, policy checks, verifier rules, and availability filtering over decision-time heuristics.
- Preserve transcript semantics in model-visible context: keep tool calls, tool results, interaction results, and final answers distinguishable.
- Persist pre-tool assistant text as `assistantPlannerMessage`; do not flatten it into generic summaries.
- `AskUserQuestion` is an interaction-style tool: persist structured results in `ChatTurnStep.resultJson` and replay them through transcript/context, but do not route it through generic tool execution.

- Keep accepted follow-ups distinct from pending, cancelled and recovered drafts. Recover interrupted work into an editable draft and never replay an external action on startup.
- Keep the Standard personal assistant's source steps and local execution turns separately bound. Scope continuations to its saved tasks and tool policy. Opening the assistant, a receipt or a task must never submit input. Never replay an abandoned handoff on startup.
- Treat the personal assistant's personality file as additive preferences for its home conversation. Keep it out of delegated execution and generic agent file access. Use the same permission policy as other file edits. Bind each write to the file revision and preserve the bound target if approval is required.
- Record in-app task notices from durable local records. Keep a covered chat unread and route a tapped notice to its exact owning conversation and saved result or interaction. Merely viewing a notice never grants approval.
- Pair each provider call with its own outcome. An unexecuted call closes the transcript without claiming execution. Only a verified, explicitly requested output-only delivery may finish without an extra text round.

### Session Context and Prompt Assembly

- Planner-visible context is composed from:
  - runtime user context
  - latest snapshot summary
  - recent completed turns and bounded, read-only interrupted history after the snapshot boundary
  - current turn transcript
- Keep `history summary`, `recent history`, and `current turn transcript` mutually exclusive. In both planning and compaction, mark stopped requests as unfinished. Never replay their native tool chains, assume unconfirmed outcomes, or carry forward prior authorization.
- Do not treat UI `messages` as the direct model input source.
- Do not persist compression summaries into UI timeline messages.
- Compression boundaries should prefer completed turns / interactions, not arbitrary event slices.
- Date reminders belong to runtime user-context messages, not persisted timeline facts.
- Keep prompt composition limited to:
  - `base prompt`
  - `stage delta`
  - `runtime sections`
  - `user context messages`
  - `session context messages`
- Workspace V1 follows the same rule: current workspace belongs in runtime user context and per-turn runtime reminders, not in persisted summaries or snapshots
- Keep workspace assignment and IDs internal. Use conversation files for user-facing access, scoped to the owning conversation's persisted attachments and successful file operations. Do not list a shared directory as conversation history. Display relative file labels without changing tool targets, authorization, message bodies or exported contents.
- Reclaim only registered, unchanged native image copies at cold start before editors and turns are active. Check all conversations, saved drafts, queues, artifacts and replay records. Never infer ownership from a workspace path or delete files inline during message removal.

- Keep memory recall and automatic formation independently opt-in. Scope auxiliary requests to the bound side model, omit attachments and tool output, and keep recalled topics out of persisted summaries. Respect memory opt-out and file access settings.
- Extract document text locally. Present the same bounded excerpt and truncation status in the draft, history and model context. Keep document bytes and paths out of image adapters and never submit shared input automatically.

### LLM Integration

- New production features must use a shared model service entry point. Extend that entry point when needed. Do not add direct provider SDK or HTTP calls in widgets, controllers, providers, or feature orchestration services.
- Provider catalog and connectivity probes, image generation, and bounded tool-free auxiliary tasks such as summarization and memory use their dedicated entry points. These entry points must not orchestrate an Agent task. Unit and contract tests may exercise the lower-level component they verify.
- `ConfigurableHttpLLM` remains a high-level orchestrator only.
- Protocol semantic mapping belongs in `lib/models/llm/adapters/`.
- Transport / SDK execution belongs in `lib/models/llm/runtime/`.
- Provider-specific streaming adaptation must stay inside the runtime boundary.
- Prefer extending the unified protocol runtime architecture instead of adding provider-specific branches to planner/controller/UI layers.

To add or extend provider support:
1. Add or update an `ApiStyleAdapter` in `lib/models/llm/adapters/` if protocol-level request/response mapping changes.
2. Add or update a `ProtocolExecutionRuntime` in `lib/models/llm/runtime/` if transport or SDK execution changes.
3. Register the runtime in `ProtocolRuntimeRegistry` and wire the adapter/runtime pairing through `ConfigurableHttpLLM`.
4. Keep provider capability differences in tests and runtime metadata, not in `TurnHarness` or UI heuristics.
5. Run mocked contract tests first, then real-provider live tests for every touched API style before considering the work complete.

## Implementation Notes

- Do not expose machine-specific absolute filesystem paths in responses, Markdown link targets, artifacts, repository files, or shared logs. Use repository-relative paths for this project, commit-pinned links for external repositories, and placeholders or environment variables in command examples.
- Run `python3 scripts/lint_private_paths.py` before committing to check staged additions for common private path formats. Use `python3 scripts/lint_private_paths.py --all` to scan tracked and non-ignored untracked text files. The GitHub pull request check checks added lines against the merge base. Review response text separately because the repository check cannot inspect chat replies.
- The app is still internal-only. Unless a task explicitly requires it, do not add backward-compatibility layers, migration shims, fallback parsing for retired schemas, or legacy-preservation code.
- `assets/debug/test_cases.json` is the single source of truth for debug/e2e manual test cases.
- `config/local_defaults.json` is a runtime-facing local defaults file; schema changes must consider app boot config, settings fallback behavior, and automation scripts that read it directly. Debug loads it from debug-only resources. A signed local iOS Release install receives a private copy through `scripts/ios_install_release.sh`; Release builds must not embed it in app resources.
- `ChatGroup.workspaceId` may be `NULL` in storage, but runtime must always resolve `NULL` to `.default`.
- Workspace-scoped files live under `/workspaces/<workspaceId>/...`; file tools should default to the resolved workspace root.
- `Delete` may delete files and directories under the current resolved workspace. The only other supported scope is the protected memory area described below. Require approval for each permanent deletion in every execution mode. Bind the approved path to the original step and validate the workspace again before deleting.
- `Delete` must never delete the current workspace root directory itself.
- Long-term memory uses `/memories/MEMORY.md` plus topic Markdown files; runtime memory usage belongs in `runtime user context`, with `side`-based recall for a small number of clearly relevant topics.
- `/memories` is the global long-term memory directory, not part of the current workspace; `Write /memories/...` must not trigger workspace auto-promotion.
- `Delete` may target concrete memory topics or subdirectories. Protect `/memories` and `/memories/MEMORY.md`.
- If a user asks to ignore memory, runtime must proceed as if `/memories/MEMORY.md` were empty for that turn.
- Recalled memory records are context clues, not current truth; if a memory names a file path, function, flag, or repo state, verify the current state before acting on it.
- Workspace is a file container only; do not make it a new session context, transcript, or summary ownership boundary.
- Agent-visible file paths use a file-native `/` root and may include `/workspaces`, `/skills`, `/memories`; host filesystem paths must remain internal-only.
- Keep installed Skill packages read-only to agent file tools. Keep preinstalled Skills enabled on supported hosts and manage their content through app provisioning. Model discovery, file reads and explicit invocation must enforce the package's invocation policy. Keep Skill activation and instructions through compaction of the same task without inheriting operation approvals. Only the host registers operations, and execution always follows its access and approval policy.
- Use a Skill for workflows, instructions and output conventions that the model can complete with existing capabilities. Add a tool only for a missing host operation that requires application, system or service access. Keep that tool focused on the operation, with its schema, validation and approval. Expose host actions specific to a preinstalled Skill only after that Skill is activated in the owning turn. Follow the [Skill and host action boundary](docs/architecture/skill-and-host-actions.md).
- Build reusable device, OS, and real-world service integrations as surface-agnostic shared host capabilities first, then project them by default across all eligible surfaces (Agent tools, Answer UI explicit actions, standalone application SDK, and user/system entry points) without lowering permission, ownership, or sandbox safeguards. Restrict a capability to a single surface only for an explicit security, privacy, sandbox, or platform boundary—never because the first feature only needed one entry point. Keep Android and iOS contracts aligned and gate unavailable capabilities out of tool registration. Follow [host capability reuse](docs/architecture/host-capabilities-and-ai-native-reuse.md).
- Creating a local Skill from chat requires per-call approval. Record the normalized proposal, reject stale owners on resume, and publish through the installer. When the user explicitly requests a one-time Personal Task, schedule it directly through the activated first-party Skill action. Validate the active local owner and save each task by turn and step. The read-only chat card opens an editor for an unclaimed task. Recheck conversation ownership and revision before writing edits. Execute chat tasks with the original conversation’s current model. Append the saved input and its answer to that conversation atomically. Reserve the original group before executing and defer while it owns an active turn. Keep MCP connection changes inside settings.
- On each platform, the physical app-private storage root may differ, but it is always mapped behind the same agent path semantics.
- When generating or modifying code, add concise comments for public interfaces, payload models, schema fields, DTO fields, and externally consumed tool/message payloads.
- Keep `README.md` focused on the product, setup, and user-visible behaviors. Document implementation and verification under `docs/`. Update the product description when capabilities change. Reuse current screenshots or frames from development recordings, and check them for private data before committing.
- When project requirements, implementation rules, or team conventions change, update `AGENTS.md`.
- Once spec/design/plan documentation is written, implementation may begin immediately unless the user explicitly asks for a pause.
- Until the current feature set is ready and merged into `main`, use `codex/concurrent-agent-runtime` as the shared integration branch. Keep working in the current workspace unless the user requests a different branch or worktree. After integration, resume using `main` by default.
- New or updated spec/design/plan docs under `docs/superpowers/` must be written in Chinese.
- When adding a new feature, explicitly consider whether logging coverage, automated tests, `README.md`, `AGENTS.md`, and backlog/todo docs also need updates.
- Automatically use the project [flutter-ui-design](.agents/skills/flutter-ui-design/SKILL.md) skill before planning, implementing, fixing or reviewing any user-visible Flutter feature or interaction. Apply it even when the request describes only a business feature, including changes to state, focus, gestures, loading or accessibility. No explicit UI keyword or skill mention is required. Skip purely internal changes with no visible impact. Maintain UI rules and their review criteria in that skill and its references.
- Every enabled button must provide visible press feedback. Follow the Flutter UI design skill for interaction and review criteria.
- For agent-loop regression coverage, prefer simulated integration tests built around fake planner/tool services plus real `TurnHarness`, `AgentEventProcessor`, and projection providers before reaching for heavier e2e flows.
- Base streaming stall detection on nonempty content deltas, not total generation time or transport heartbeats. Keep task budgets independent. Show received progress without implying completion, and bound WebView bridge waits with stale-result protection.
- Keep turn status, event payload, message payload and step ledger aligned. Collapsing or browsing never grants consent. Only run authorized independent work while an answer is pending.
- For general chatbot improvements, follow [improve-ai-chat](.agents/skills/improve-ai-chat/SKILL.md). Derive the requirement from the user’s task, fix the responsible layer, and check transfer to unrelated topics and cases that should not trigger the behavior. Keep natural first attempts separate from prompted follow-ups and replays.
- Keep photo discovery separate from text search and image generation. Reuse the same bounded, described photo references from successful current-turn tools in the streaming and saved views. Avoid downloading candidates during discovery.
- Keep artifact authoring rules and WebView behavior aligned through shared defaults, explicit HTML semantics and measured layout. Use parsed markup for source edits and the JavaScript engine for script diagnostics. Do not infer intent from subject matter, element names, shapes, colors, sibling counts or position. Keep scenario-specific examples in tests. Keep general authoring guidance independent of widget types. Review the initial composition and whether each interaction serves a user need.
- Keep inline visualization and standalone application tools and guidelines separate. Choose by the intended deliverable, without topic-based routing. Share the HTML publisher and theme. Load application code only after an explicit open, with the saved conversation, instance, path and declared modules. Keep application data outside the agent workspace. Enforce capability policy, foreground ownership and user confirmation in the host. Never send a draft, resume a turn or run a device action on creation or replay.
- When extending the application SDK, keep signatures, host dispatch, native implementations and cancellation behavior aligned. Check a real WebView, denied and stale calls, reopening, a natural first request and an unrelated control.
- Keep native inline components scoped to assistant answers. Extend the shared `InlineKind` catalog, validator, readable export and renderer together. Inputs and arithmetic stay local to one block. Use the natural prompts in `assets/debug/test_cases.json` for live checks.
