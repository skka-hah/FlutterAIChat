# Flutter AI Chat

[![Regression checks](https://github.com/skka-hah/FlutterAIChat/actions/workflows/regression.yml/badge.svg?branch=main)](https://github.com/skka-hah/FlutterAIChat/actions/workflows/regression.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![Flutter 3.35.7](https://img.shields.io/badge/Flutter-3.35.7-02569B?logo=flutter&logoColor=white)](.fvmrc)
[![Platforms](https://img.shields.io/badge/platforms-Android%20%7C%20iOS%20%7C%20macOS%20%7C%20Web-4CAF50)](#platform-support)

[中文](README.md) | English

A cross-platform, BYOK (bring-your-own-key) AI chat and local agent workspace built with Flutter. Start conversations with voice, photos, documents, or video, connect real-world services via Skills and MCP, and turn answers into native interactive components, inline visualizations, or reusable mini-applications.

[Android Preview Builds (Actions)](https://github.com/skka-hah/FlutterAIChat/actions?query=workflow%3A%22Regression+checks%22+branch%3Amain) · [Releases](https://github.com/skka-hah/FlutterAIChat/releases) · [Changelog](CHANGELOG.md) · [Security Policy](SECURITY.md)

## Preview

| Start a conversation | Interactive lunar phases | Book excerpt mini-app |
| --- | --- | --- |
| ![Chat home with model picker, composer, and voice input](assets/readme/chat-home.png) | ![Interactive moon phase diagram with draggable orbit](assets/readme/interactive-answer.png) | ![Reading notes mini-app with page capture and draft handoff](assets/readme/reading-notes.png) |

## Key Capabilities

- **Multi-protocol BYOK model runtime**: Supports OpenAI Responses, OpenAI Chat Completions, Anthropic Messages, and Google Gemini (plus compatible endpoints) with streaming previews, per-chat reasoning effort controls, dedicated image generation and reference-image editing, and AI-assisted model recommendations.
- **Native Answer UI, interactive visualizations & mini-applications**:
  - **Answer UI**: Native interactive components (timelines, checklists, flowcharts, place cards, and maps) rendered inline inside answers with explicit one-tap host actions (copy, draft handoff, system links).
  - **Inline visualizations & reusable mini-apps**: Live HTML/SVG visualizations and offline React/Three.js mini-apps with explicit capability approvals, isolated per-app storage, and a cross-chat artifact library.
- **Multimodal files, document export & web grounding**: Attach photos, PDFs, spreadsheets, Word, and PPTX files with local extraction, pure-Dart office export, on-device scanned PDF OCR on both Android and iOS, page-level document/video inspection, web search citations, and reusable web evidence.
- **Personal assistant & concurrent workflows**: Delegate research through the built-in personal assistant (customizable name, persona, and model), queue or steer follow-ups mid-turn, branch conversations from completed turns, run read-only parallel subagents, receive cross-chat notifications, and schedule one-shot background text tasks on Android Standard.
- **Skills, remote MCP & shared host capabilities**: Install curated or GitHub-hosted Skills, author custom Skills via `/skill-creator`, invoke Skills with `/name`, connect Streamable HTTP remote MCP servers (including DeepWiki and curated map presets with per-tool toggles and risk-based approvals), use opt-in host capabilities (location, calendar, reminders, offline vision, sharing), voice transcription/TTS, and opt-in local long-term memory.

## Standard vs. Labs (Android)

- **Standard**: Daily-driver release with local agent chat, multimodal documents, Answer UI, visualizations, mini-apps, Skills, remote MCP, personal assistant, and shared host capabilities.
- **Labs**: Experimental track including everything in Standard plus remote/embedded DSH session backends and experimental Android OS Co-Pilot assistance. Both flavors use separate Android application IDs, data directories, and permissions so they can be installed side by side.

## Platform Support

| Capability | Android (Standard) | iOS | macOS | Web |
| --- | :---: | :---: | :---: | :---: |
| Multi-protocol LLM runtime (Responses / Chat Completions / Anthropic / Gemini) | Yes | Yes | Yes | Yes |
| Photos, local document/PPTX extraction & export, web research & branching | Yes (with offline OCR) | Yes (with offline OCR) | Yes | Yes (no offline OCR) |
| Native Answer UI, interactive visualizations, mini-apps & artifact library | Yes | Yes | Preview | Basic preview |
| Personal assistant delegation, parallel subagents & cross-chat notices | Yes | Yes | Yes | Yes |
| Skills, remote Streamable HTTP MCP & host capabilities | Yes | Yes | Partial host | Limited |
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
