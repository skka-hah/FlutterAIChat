# Flutter AI Chat

[![Regression checks](https://github.com/skka-hah/FlutterAIChat/actions/workflows/regression.yml/badge.svg?branch=main)](https://github.com/skka-hah/FlutterAIChat/actions/workflows/regression.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![Flutter 3.35.7](https://img.shields.io/badge/Flutter-3.35.7-02569B?logo=flutter&logoColor=white)](.fvmrc)
[![Platforms](https://img.shields.io/badge/platforms-Android%20%7C%20iOS%20%7C%20macOS%20%7C%20Web-4CAF50)](#platform-support)

[中文](README.md) | English

**Beyond text replies—turning AI conversations into usable deliverables and real-world actions.**

Flutter AI Chat is a local-first, BYOK (bring-your-own-key) personal AI workspace across mobile and desktop. Most chat apps stop at streaming plain text inside a single vendor's ecosystem, leaving the user to copy, verify, and act on everything manually. This project is designed around a single goal: **helping you finish real tasks with the models you choose, while keeping your data, tools, and approvals under your control.**

[Android Preview Builds (Actions)](https://github.com/skka-hah/FlutterAIChat/actions?query=workflow%3A%22Regression+checks%22+branch%3Amain) · [Releases](https://github.com/skka-hah/FlutterAIChat/releases) · [Changelog](CHANGELOG.md) · [Security Policy](SECURITY.md)

## Preview

From a natural conversation, to an interactive explanation inline, to a reusable mini-app on your phone:

| Start a conversation | Interactive lunar phases | Book excerpt mini-app |
| --- | --- | --- |
| ![Chat home with model picker, composer, and voice input](assets/readme/chat-home.png) | ![Interactive moon phase diagram with draggable orbit](assets/readme/interactive-answer.png) | ![Reading notes mini-app with page capture and draft handoff](assets/readme/reading-notes.png) |

## Core Philosophy

Rather than assembling a grab-bag of features, Flutter AI Chat is organized around four core principles:

### 1. Deliver Usable Artifacts, Not Just Walls of Text
Different problems call for different outputs. The assistant chooses the right surface for the deliverable instead of flattening everything into prose:
- **Act directly inside an answer**: Native interactive components (timelines, checklists, flowcharts, place cards, and maps) pair structured answers with one-tap host actions.
- **Explore visually inline**: Interactive visualizations let you manipulate parameters directly in the chat stream alongside grounded photos.
- **Keep tools that outlive a chat**: For recurring workflows (reading notes, bill splitters, timers, 3D demos), generate offline mini-apps with isolated local storage that you can reopen anytime from chat or the artifact library.

### 2. Grounded in Your Files and the Real World—With Explicit Boundaries
A personal assistant should understand your real context without acting behind your back:
- **Work with real materials**: Bring voice, photos, PDFs (including on-device scanned OCR on Android and iOS), office documents, and video into a task; verify facts on the web; export finished documents or edit with reference images.
- **Open extensibility**: Capture repeatable workflows as **Skills**, connect open **remote MCP** servers, and bridge into shared device capabilities (location, calendar, reminders, offline vision, sharing).
- **Explicit consent first**: Browsing or generating never triggers side effects; writes, deletions, device access, and external actions require clear user approval.

### 3. Asynchronous, Multi-Threaded Collaboration Instead of Waiting
Real tasks rarely finish in one linear exchange:
- **Steer without starting over**: Queue follow-ups or redirect mid-turn, branch new topics from completed turns, and delegate parallel read-only research within a turn.
- **Delegate and move on**: Hand ongoing research to the built-in personal assistant (with customizable name, persona, and model), while cross-chat notifications and pending views surface results and approvals whenever you're ready.

### 4. Model Freedom, Local Ownership, and Clear Separation
- **BYOK across protocols**: Bring OpenAI, Anthropic, Gemini, or compatible endpoints, and adjust models or reasoning effort per conversation without vendor lock-in.
- **Local-first by default**: Conversations, attachments, mini-app data, and opt-in long-term memory stay on your device; requests only go to the providers and MCP servers you explicitly configure.
- **Disciplined product tracks**: Android splits **Standard** (daily-driver in-app workspace) and **Labs** (isolated experimental track for remote/embedded DSH backends and experimental Android OS Co-Pilot), with separate application IDs, storage, and permissions so both can live side by side.

## Platform Support

| Capability Area | Android (Standard) | iOS | macOS | Web |
| --- | :---: | :---: | :---: | :---: |
| Multi-protocol BYOK models (OpenAI / Anthropic / Gemini & compatible) | Yes | Yes | Yes | Yes |
| Multimodal files (photos, document/PPTX extraction & export, web grounding) | Yes (on-device OCR) | Yes (on-device OCR) | Yes | Yes (no offline OCR) |
| Native interactive answers, inline visualizations, mini-apps & library | Yes | Yes | Preview | Basic preview |
| Personal assistant delegation, parallel research, branching & notices | Yes | Yes | Yes | Yes |
| Skills, remote MCP & shared host capabilities | Yes | Yes | Partial host | Sandbox-limited |
| Scheduled one-shot background text tasks | Yes | — | — | — |

## Quick Start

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

## Documentation & Community

- [Contributing Guide](CONTRIBUTING.md) · [Code of Conduct](CODE_OF_CONDUCT.md) · [Security Policy](SECURITY.md)
- [Documentation Index](docs/README.md) · [Testing Standards](docs/testing/README.md) · [CI & Delivery Guide](docs/ci/README.md) · [Agent Rules](AGENTS.md) · [License (MIT)](LICENSE)
