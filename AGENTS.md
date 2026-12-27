# AGENTS.md

This file provides guidance to Codex (Codex.ai/code) when working with code in this repository.

## Project Overview

This is a Flutter-based AI chat application with multi-group conversations, local storage, and intelligent context management. The app supports streaming AI responses and deep thinking mode.

## Development Commands

### Flutter Version
- Prefer Flutter `3.35.7` in this repository
- If the locally active `flutter` is not `3.35.7`, use `fvm flutter` for all Flutter commands
- Recommended command forms:
  - `fvm flutter pub get`
  - `fvm flutter test`
  - `fvm flutter analyze`
  - `fvm flutter run`

### Running the App
```bash
# If active flutter == 3.35.7
flutter run

# Otherwise
fvm flutter run
```

- Unless explicitly requested otherwise, prefer debug builds/runs for local development and device installation
- On Android real devices, default to debug package install/run; only use `--release` or `--profile` when the user specifically asks for it
- Prefer Android real devices for end-to-end verification when available, unless the task explicitly requires another platform
- **CRITICAL: For Android debug installation, ALWAYS use `bash scripts/android_install_debug.sh [device_id]`**
  - **NEVER use `flutter install` or any uninstall/reinstall approach**
  - The script ensures debug APK is built and installed correctly with proper flags
  - This prevents issues like installing release builds which lack debug logging
  - Example: `bash scripts/android_install_debug.sh AUUNW22B08000071`
- Before installing a debug package to a real device, rebuild it first so the installed APK matches the latest workspace code
  - Prefer `bash scripts/android_install_debug.sh`
  - The script builds the latest debug APK, then installs with `adb install -r -t` only
  - It must not fall back to uninstall/reinstall automatically; if overwrite install fails, preserve the failure and inspect it
  - If you need to run the steps manually, prefer `flutter build apk --debug` then `adb install -r -t build/app/outputs/flutter-apk/app-debug.apk`
  - If the active flutter is not `3.35.7`, prefer the same build step with `fvm flutter`
- When reinstalling on an Android real device, prefer overwrite install over uninstall/reinstall so app state is preserved unless a clean install is explicitly needed

### Installing Dependencies
```bash
# If active flutter == 3.35.7
flutter pub get

# Otherwise
fvm flutter pub get
```

### Linting
```bash
# If active flutter == 3.35.7
flutter analyze

# Otherwise
fvm flutter analyze
```

### Testing

- Keep [historical regression checks](docs/ci/README.md) linked to the actual assertion. When moving or renaming a mapped test, verify the behavior is still asserted and update its suite path and full test name in `docs/ci/history/`. Mark any loss of coverage explicitly.

```bash
# If active flutter == 3.35.7
flutter test

# Otherwise
fvm flutter test
```

- For `ConfigurableHttpLLM`, provider-adapter, request-payload, or API-style compatibility changes, do not stop at mocked unit tests
- First run the fast local contract suite:
  - `fvm flutter test test/models/llm/configurable_http_llm_test.dart`
- Then run opt-in live provider contract tests against real upstream APIs:
  - `bash scripts/run_live_llm_contract_tests.sh minimax-openai`
  - `bash scripts/run_live_llm_contract_tests.sh minimax-openai minimax-anthropic`
  - `HEADLESS_LIVE_PROVIDER_CHAT_COMPLETIONS=minimax-openai flutter test --tags live-headless-agent test/integration/chat_send_live/chat_send_live_chat_completions_test.dart`
  - `HEADLESS_LIVE_PROVIDER_ANTHROPIC=minimax-anthropic flutter test --tags live-headless-agent test/integration/chat_send_live/chat_send_live_anthropic_test.dart`
  - `HEADLESS_LIVE_PROVIDER_RESPONSES=<provider-id> flutter test --tags live-headless-agent test/integration/chat_send_live/chat_send_live_responses_test.dart`
  - if the current workspace does not contain your local defaults file, inject it explicitly:
    `LIVE_LLM_LOCAL_DEFAULTS_PATH=/abs/path/config/local_defaults.json ...`
- Prefer validating at least one real provider for each still-supported API style you touched
  - current examples in local defaults include `responses`, `chat completions`, and `anthropic messages`
- The live suite should cover both first-round planner parsing and append-only transcript tool round-trip compatibility
  - do not treat a provider as verified if it only passes plain text / summary smoke paths
- Keep live tests opt-in
  - do not make default `flutter test` depend on external network access or provider credentials
  - use `HEADLESS_LIVE_PROVIDER_CHAT_COMPLETIONS` / `HEADLESS_LIVE_PROVIDER_RESPONSES` / `HEADLESS_LIVE_PROVIDER_ANTHROPIC` to explicitly select provider ids from `config/local_defaults.json`
  - when an AI agent is running tests, default preference is to use `minimax` / `deepseek` provider entries and their configured base URLs when available
  - for headless live integration tests, prefer environment-variable injection over editing test source:
    `HEADLESS_LIVE_PROVIDER_CHAT_COMPLETIONS`
    `HEADLESS_LIVE_PROVIDER_ANTHROPIC`
    `HEADLESS_LIVE_PROVIDER_RESPONSES`
    `LIVE_LLM_LOCAL_DEFAULTS_PATH`
- Treat live-test failures as first-class signal
  - mocked tests passing does not prove real provider compatibility
  - handshake, timeout, undocumented validation, and real response-shape issues must be investigated rather than waived away

### Web Automation
- For Flutter Web automation, prefer `fvm flutter run -d web-server` over ad-hoc local servers
- Keep the host and port stable so browser storage stays reusable:
  - `fvm flutter run -d web-server --release --web-hostname 127.0.0.1 --web-port 7357`
- Reuse the same origin for repeated tests:
  - `http://127.0.0.1:7357`
  - Do not switch freely between `localhost` and `127.0.0.1`
  - Do not change ports unless necessary
- Web persistence depends on browser profile plus origin (`scheme + host + port`)
  - If the origin changes, `localStorage` / `IndexedDB` / `shared_preferences` may appear empty
  - If the browser profile changes, saved settings and chat history may also appear empty
- Chrome standalone app mode can help manual regression testing, but it does not replace fixed origin/profile rules
  - It does not guarantee a fixed port
  - It does not by itself preserve data if host/port/profile changes
  - For browser automation, a normal Chrome page is usually easier to control than a standalone app window
- When testing real chat flows in Chrome/web, verify whether API settings already exist before assuming network features will work
  - Required runtime fields are typically `API Key`, `Model`, and `Base URL`

### Android Real-Device Automation
- Prefer Android real-device end-to-end validation over Web/Desktop substitutes when the required scenario can be exercised on the connected device
- Prefer rebuilding and installing the latest debug APK with `bash scripts/android_install_debug.sh [device_id]` before manual validation on a connected device
- For Android send-flow regressions, default to manual real-device verification plus existing Flutter / integration / live-provider tests instead of external mobile-control automation

### Android Repro Logging Workflow
- For Android/native repro debugging, default to the app-private file log instead of `logcat`
- The stable log source is `app.log` created by `Logger` under the native application support directory
- On Android, `getApplicationSupportDirectory()` maps to the app-private app-data root, and the expected log path is `/data/user/0/<package>/files/logs/app.log`
- Before each new repro, clear the existing `app.log` so the file contains only the current run's logs
- After the repro completes, read `app.log` directly for analysis; treat `logcat` as supplemental only when file-log evidence is insufficient
- When accessing the file from a connected Android device, prefer `adb shell run-as <package> ...` against the app-private `files/logs/app.log` path rather than long-running `logcat` capture
- Current Android debug package is `com.example.ai_chat`, so the default commands are:
  - clear: `adb -s <device_id> shell run-as com.example.ai_chat sh -c ': > /data/user/0/com.example.ai_chat/files/logs/app.log'`
  - inspect: `adb -s <device_id> shell run-as com.example.ai_chat sh -c 'cat /data/user/0/com.example.ai_chat/files/logs/app.log'`
  - export: `adb -s <device_id> shell run-as com.example.ai_chat sh -c 'cat /data/user/0/com.example.ai_chat/files/logs/app.log' > build/artifact-debug/<name>.log`
- Prefer the project helper script for this workflow:
  - `bash scripts/android_capture_app_log.sh clear [device_id]`
  - `bash scripts/android_capture_app_log.sh show [device_id]`
  - `bash scripts/android_capture_app_log.sh export <name> [device_id]`
- Keep detailed logging architecture, log taxonomy, and cleanup policy in `docs/architecture/logging.md`; use this section only as the default repro workflow

### Incremental Local Commits

- When a feature or fix is complete and its required checks pass, create a local commit for that unit before moving on or handing off. Split multi-part tasks into independently reviewable commits as each part is verified. Include relevant tests and docs in the same commit.
- Check the working tree and index before starting and again before committing. Stage only the files or hunks owned by the task. Review the staged diff and preserve changes staged by the user or another task. If ownership is unclear, leave the affected changes pending and explain why.
- If required checks are failing or pending, or the user asks to review changes before committing, leave that unit uncommitted and report what remains. Unrelated failures do not block a unit whose own checks passed.
- Review the staged diff with `git diff --cached --check` and run `python3 scripts/lint_private_paths.py` before committing. In the handoff, list the local commits, verification performed, and any pending validation or uncommitted work. Push only when the user authorizes it.

### Building

- Keep APKs, app bundles and signing material out of Git. Use the [Android delivery workflow](docs/ci/README.md#android-交付) for isolated previews and signed release drafts.
```bash
# Android
# If active flutter == 3.35.7
flutter build apk

# Otherwise
fvm flutter build apk

# iOS
# If active flutter == 3.35.7
flutter build ios

# Otherwise
fvm flutter build ios
```

## Documentation Map

- Global architecture overview: `docs/architecture/project-architecture-overview.md`
- Agent loop boundaries: `docs/architecture/agent-loop-boundaries-and-decoupling.md`
- Append-only transcript rules: `docs/architecture/append-only-transcript.md`
- Session context architecture: `docs/architecture/session-context-management.md`
- Provider adapter/runtime boundaries: `docs/architecture/provider-adapter-runtime-and-live-matrix.md`
- Streaming preview pipeline: `docs/architecture/streaming-message-preview-and-projection-pipeline.md`
- Tool presentation boundary: `docs/architecture/tool-presentation-event-boundary.md`
- Logging and trace rules: `docs/architecture/logging.md`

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

- `TurnHarness` is the only main entry for turn-loop execution.
- `AgentRunManager` owns app-wide execution slots and per-group main-turn reservations. Bind send, resume, preview callbacks and stop actions to the owning group and execution. Reserve the group before asynchronous work and release the slot when an interaction suspends the turn.
- Build a fresh `TurnHarness` and planner/tool execution graph for each execution attempt. Keep follow-up inputs, file-read history, and automatic summary timers scoped to their conversation. Coordinate writes at the shared storage or file resource.
- `planNextDecision()` remains the only execution entry for planner/tool loops.
- `ToolDefinition.descriptionForModel` is the only planner-facing tool description source; new tools must provide `descriptionForModel` and structured `argumentSchema`.
- Do not reintroduce hard-coded planner routing, keyword-trigger tool rules, prompt-only safety patches, or legacy JSON planner compatibility.
- Prefer execution-time safeguards such as confirmation, policy checks, verifier rules, and availability filtering over decision-time heuristics.
- Preserve transcript semantics in model-visible context: keep tool calls, tool results, interaction results, and final answers distinguishable.
- Persist pre-tool assistant text as `assistantPlannerMessage`; do not flatten it into generic summaries.
- `AskUserQuestion` is an interaction-style tool: persist structured results in `ChatTurnStep.resultJson` and replay them through transcript/context, but do not route it through generic tool execution.

- Keep accepted follow-ups distinct from pending, cancelled and recovered drafts. Recover interrupted work into an editable draft and never replay an external action on startup.
- Pair each provider call with its own outcome. An unexecuted call closes the transcript without claiming execution. Only a verified, explicitly requested output-only delivery may finish without an extra text round.

### Session Context and Prompt Assembly

- Planner-visible context is composed from:
  - runtime user context
  - latest snapshot summary
  - recent completed turns after the snapshot boundary
  - current turn transcript
- Keep `history summary`, `recent completed turns`, and `current turn transcript` mutually exclusive.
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

- Keep memory recall and automatic formation independently opt-in. Scope auxiliary requests to the bound side model, omit attachments and tool output, and keep recalled topics out of persisted summaries. Respect memory opt-out and file access settings.
- Extract document text locally. Present the same bounded excerpt and truncation status in the draft, history and model context. Keep document bytes and paths out of image adapters and never submit shared input automatically.

### LLM Integration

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
- `config/local_defaults.json` is a runtime-facing local defaults file; schema changes must consider app boot config, settings fallback behavior, and automation scripts that read it directly.
- `ChatGroup.workspaceId` may be `NULL` in storage, but runtime must always resolve `NULL` to `.default`.
- Workspace-scoped files live under `/workspaces/<workspaceId>/...`; file tools should default to the resolved workspace root.
- `Delete` may remove a single file or recursively delete a directory, but it must only operate inside the current resolved workspace.
- `Delete` must never delete the current workspace root directory itself.
- Long-term memory uses `/memories/MEMORY.md` plus topic Markdown files; runtime memory usage belongs in `runtime user context`, with `side`-based recall for a small number of clearly relevant topics.
- `/memories` is the global long-term memory directory, not part of the current workspace; `Write /memories/...` must not trigger workspace auto-promotion.
- `Delete` may delete a concrete memory topic file, but must never delete `/memories` itself or `/memories/MEMORY.md`.
- If a user asks to ignore memory, runtime must proceed as if `/memories/MEMORY.md` were empty for that turn.
- Recalled memory records are context clues, not current truth; if a memory names a file path, function, flag, or repo state, verify the current state before acting on it.
- Workspace is a file container only; do not make it a new session context, transcript, or summary ownership boundary.
- Agent-visible file paths use a file-native `/` root and may include `/workspaces`, `/skills`, `/memories`; host filesystem paths must remain internal-only.
- On each platform, the physical app-private storage root may differ, but it is always mapped behind the same agent path semantics.
- When generating or modifying code, add concise comments for public interfaces, payload models, schema fields, DTO fields, and externally consumed tool/message payloads.
- When architecture changes, update `README.md` to reflect the current structure rather than the historical structure.
- When project requirements, implementation rules, or team conventions change, update `AGENTS.md`.
- Once spec/design/plan documentation is written, implementation may begin immediately unless the user explicitly asks for a pause.
- Until the current feature set is ready and merged into `main`, use `codex/concurrent-agent-runtime` as the shared integration branch. Keep working in the current workspace unless the user requests a different branch or worktree. After integration, resume using `main` by default.
- New or updated spec/design/plan docs under `docs/superpowers/` must be written in Chinese.
- When adding a new feature, explicitly consider whether logging coverage, automated tests, `README.md`, `AGENTS.md`, and backlog/todo docs also need updates.
- Use `AppThemeSpec` and `AppComponentTheme` for palette and Material defaults. Reuse the app controls in `lib/widgets/shared/` across features. Keep model, routing, and provider decisions outside shared controls.
- Follow the [chat UI and interaction standard](docs/design/chat-interaction-standard.md) for design, implementation and review. Keep Claude-style reading surfaces, shadcn/ui component roles and extensible theme previews. Use `AppChatIcon` for shared actions. Limit system Liquid Glass to floating navigation on supported iOS versions. Keep touch targets at least 44 × 44 logical pixels.
- Do not build menus or sheets from equally weighted text rows separated only by lines or whitespace. Group related actions, distinguish choices and consequences, and provide visible selection and press feedback. Reuse `AppActionTile`, `AppChoiceTile` and the shared sheet shell as appropriate.
- Keep the model picker in the top bar and one microphone in the composer. Editing gets the full width above its controls. Use a single arrow for a valid draft or a stop square for a cancellable answer with an empty draft. Display the newest three queued messages above the composer, one line each, with earlier items expandable in place.
- Follow the [compact action guidelines](docs/design/flutter-chat-ui-prompts.md#compact-actions). In limited space prefer one recognizable icon with a tooltip and accessible name. Avoid a redundant side-by-side label. Use both only when necessary for comprehension or safety.
- Use `AppMotion` and `context.motionDuration` for custom UI transitions. Check both built-in palettes and reduced motion when changing shared controls.
- Follow [the loading motion standard](docs/design/motion-design-system.md) for every visible loading state. Provide sustained local motion tied to the operation, including pauses between updates. Static art, labels, elapsed time and entrance transitions alone are insufficient. Stop on completion, cancellation, failure or user handoff. Honor reduced motion with a readable static status. Verify actual frames across multiple phases.
- New modal bottom sheet UI should default to the shared `showAppBottomSheet` entry and shared outer shell unless the task explicitly requires a different presentation primitive.
- Settings-domain pages must preserve the approved layering rules:
  - Level-1 settings page is overview-first and should show as much current state as is practical.
  - Level-2 pages are for management and change operations, not decorative overview duplication.
  - Level-3 pages are only for genuinely complex object editing.
- For settings-domain changes, prefer lightweight interactions in the current page (`bottom sheet`, dropdown, segmented control, dialog) before introducing a new page.
- Settings-domain UI should avoid heavy outlined-card / wireframe boundaries; prefer tone, whitespace, typography, and light elevation for grouping.
- Settings-domain motion and lightweight interaction feedback should use shared `AppMotion` tokens and shared shells rather than page-local raw durations or bespoke sheet styling.
- For agent-loop regression coverage, prefer simulated integration tests built around fake planner/tool services plus real `TurnHarness`, `AgentEventProcessor`, and projection providers before reaching for heavier e2e flows.
- Keep actionable questions and authorizations in the collapsible nonmodal decision panel, with one current item, its position and the total count. Preserve drafts across navigation. Collapsing or browsing never grants consent. Keep turn status, event payload, message payload and step ledger aligned. Only run authorized independent work while an answer is pending.
- Keep the chat timeline under a single vertical scroll owner; avoid nested vertical scroll containers in timeline cards by default.
- For general chatbot improvements, follow [improve-ai-chat](.agents/skills/improve-ai-chat/SKILL.md). Derive the requirement from the user’s task, fix the responsible layer, and check transfer to unrelated topics and cases that should not trigger the behavior. Keep natural first attempts separate from prompted follow-ups and replays.
- Keep photo discovery separate from text search and image generation. Reuse the same bounded, described photo references from successful current-turn tools in the streaming and saved views. Avoid downloading candidates during discovery.
- Keep artifact authoring rules and WebView behavior aligned through shared defaults, explicit HTML semantics and measured layout. Use parsed markup for source edits and the JavaScript engine for script diagnostics. Do not infer intent from subject matter, element names, shapes, colors, sibling counts or position. Keep scenario-specific examples in tests. Keep general authoring guidance independent of widget types. Review the initial composition and whether each interaction serves a user need.
- Keep inline visualization and standalone application tools and guidelines separate. Choose by the intended deliverable, without topic-based routing. Share the HTML publisher and theme. Load application code only after an explicit open, with the saved conversation, instance, path and declared modules. Keep application data outside the agent workspace. Enforce capability policy, foreground ownership and user confirmation in the host. Never send a draft, resume a turn or run a device action on creation or replay.
- When extending the application SDK, keep signatures, host dispatch, native implementations and cancellation behavior aligned. Check a real WebView, denied and stale calls, reopening, a natural first request and an unrelated control.
- Keep native inline components scoped to assistant answers. Extend the shared `InlineKind` catalog, validator, readable export and renderer together. Inputs and arithmetic stay local to one block. Use the natural prompts in `assets/debug/test_cases.json` for live checks.
