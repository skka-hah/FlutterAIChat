<div align="center">

<img src="assets/icons/app_launcher_icon.png" alt="Flutter AI Chat" width="76" />

# Flutter AI Chat

**Cross-Platform Personal AI Assistant & Personal Agent Client**

Combines multimodal understanding, interactive answers, on-demand mini-apps, and background task collaboration—helping you turn questions into real outcomes with local-first security and privacy.

[中文](README.md) | English

[![Regression checks](https://github.com/skka-hah/FlutterAIChat/actions/workflows/regression.yml/badge.svg?branch=main)](https://github.com/skka-hah/FlutterAIChat/actions/workflows/regression.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![Flutter 3.35.7](https://img.shields.io/badge/Flutter-3.35.7-02569B?logo=flutter&logoColor=white)](.fvmrc)

[Download Android Releases](https://github.com/skka-hah/FlutterAIChat/releases) · [Preview Builds (Actions)](https://github.com/skka-hah/FlutterAIChat/actions?query=workflow%3A%22Regression+checks%22+branch%3Amain) · [Quick Start](#quick-start) · [Docs](docs/README.md)

</div>

---

## Key Capabilities

### 1. Interactive Answers & Personal Mini-Apps
Present answers in interfaces suited to the task rather than static plain text alone:
- **Native Rich Components**: Render structured cards, place/map views, timelines, and checklists directly inside answers with one-tap copy or system handoff actions.
- **Inline Interactive Visualizations**: Embed live, manipulable HTML/SVG diagrams right inside the chat to explore complex concepts and data.
- **On-Demand Mini-Apps**: Generate offline personal mini-apps with isolated local storage (reading notes, bill splitters, timers, 3D demos) that you can reopen anytime from chat or the artifact library.

### 2. Multimodal Input & Document Workflows
- **Broad Input Support**: Directly accepts **camera/photos, PDFs (including on-device scanned OCR on Android & iOS), Word / PPTX / spreadsheets, voice transcription, and video**.
- **Grounding & Export**: Supports web research with source citations, exporting structured results to local documents, and image generation/editing from reference images.

### 3. Personal Agent ("Xiaoban") & Multi-Task Collaboration
- **Personal Agent**: A built-in assistant with customizable name, persona, and model that works through research and multi-step tasks in the background, accepts follow-ups anytime, and notifies you when results arrive or approval is needed.
- **Flexible Workflows**: Queue or steer follow-ups mid-turn, branch conversations from completed turns, and run parallel research within a turn; Android Standard also supports scheduling one-shot background text tasks.

### 4. Skills, MCP & Device Extensions
- **Reusable Skills**: Install curated or GitHub-hosted Skills, author custom workflows in chat via `/skill-creator`, and invoke them with `/name`.
- **Remote MCP & Host Capabilities**: Connect custom remote MCP servers as well as curated presets (maps, DeepWiki), and opt into native capabilities including location, calendar, reminders, offline vision, and system sharing.

### 5. Security & Privacy Controls
- **Local-First Storage**: Chat history, attachments, mini-app data, and opt-in long-term memory stay on your device by default.
- **Direct BYOK Connections**: Connect directly to OpenAI, Claude, Gemini, DeepSeek, and compatible providers with your own API keys—no third-party relay server in between.
- **Explicit Approval for Sensitive Actions**: File deletion, external service calls, device permissions, and mini-app capabilities always prompt for clear confirmation; browsing and generation never trigger side effects silently.

---

## Quick Start

Available on **Android, iOS, macOS, and Web** (mobile provides the most complete experience).

1. **Install**: Download signed Android packages from [Releases](https://github.com/skka-hah/FlutterAIChat/releases) or branch `preview` builds from [Actions](https://github.com/skka-hah/FlutterAIChat/actions?query=workflow%3A%22Regression+checks%22+branch%3Amain), or build locally for other platforms below.
2. **Configure Models**: Open **Settings → Models & Runtime**, choose a provider preset or custom endpoint with your API key, and optionally use AI model recommendations tailored to your use case.
3. **Android Editions**: **Standard** and **Labs** install side by side with separate data and permissions—**Standard** targets everyday use, while **Labs** isolates external DSH backends and experimental cross-app assistance.

---

## Local Development & Verification

Requires Flutter `3.35.7` (pinned in [`.fvmrc`](.fvmrc); [FVM](https://fvm.app/) recommended).

```bash
git clone https://github.com/skka-hah/FlutterAIChat.git
cd FlutterAIChat
fvm flutter pub get --enforce-lockfile
fvm flutter run -t lib/main.dart
```

Run the offline verification suite locally:

```bash
python3 scripts/lint_private_paths.py --all
python3 -B -m unittest discover -s scripts/ci -p 'test_*.py'
python3 -B scripts/ci/test_health_report.py --check-baseline scripts/ci/test_health_baseline.json
fvm dart analyze analysis_options.yaml lib test integration_test scripts tool
fvm dart run tool/check_product_imports.dart
unset RUN_LIVE_SKILL_TEST
fvm flutter test --no-pub --exclude-tags live-headless-agent
```

Learn more: [Documentation Index](docs/README.md) · [Changelog](CHANGELOG.md) · [Testing Standards](docs/testing/README.md) · [CI & Delivery](docs/ci/README.md) · [Agent Rules](AGENTS.md) · [Contributing](CONTRIBUTING.md) · [Security](SECURITY.md) · [MIT License](LICENSE)
