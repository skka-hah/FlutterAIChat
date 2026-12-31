# Flutter AI Chat

[![Regression checks](https://github.com/skka-hah/FlutterAIChat/actions/workflows/regression.yml/badge.svg?branch=main)](https://github.com/skka-hah/FlutterAIChat/actions/workflows/regression.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![Flutter 3.35.7](https://img.shields.io/badge/Flutter-3.35.7-02569B?logo=flutter&logoColor=white)](.fvmrc)
[![Platforms](https://img.shields.io/badge/platforms-Android%20%7C%20iOS%20%7C%20macOS%20%7C%20Web-4CAF50)](#platform-support)

[中文](README.md) | English

A cross-platform, BYOK (bring-your-own-key) AI chat and agent workspace built with Flutter. Start conversations with voice, photos, or local documents, delegate research tasks, and turn answers into interactive visualizations and reusable mini-applications.

[Android Preview Builds (Actions)](https://github.com/skka-hah/FlutterAIChat/actions?query=workflow%3A%22Regression+checks%22+branch%3Amain) · [Releases](https://github.com/skka-hah/FlutterAIChat/releases) · [Changelog](CHANGELOG.md) · [Security Policy](SECURITY.md)

## Preview

| Start a conversation | Interactive lunar phases | Book excerpt mini-app |
| --- | --- | --- |
| ![Chat home with model picker, composer, and voice input](assets/readme/chat-home.png) | ![Interactive moon phase diagram with draggable orbit](assets/readme/interactive-answer.png) | ![Reading notes mini-app with page capture and draft handoff](assets/readme/reading-notes.png) |

## Key Capabilities

- **Multi-protocol BYOK model runtime**: Supports OpenAI Responses, OpenAI Chat Completions, and Anthropic Messages with streaming previews, reasoning effort controls, dedicated image generation providers, and AI-assisted model discovery.
- **Grounded with local files & web evidence**: Attach photos, PDFs, spreadsheets, and documents with on-device text extraction (plus offline scanned PDF OCR on Android), web search/fetch citations, and cross-chat evidence reuse.
- **Interactive visualizations & mini-applications**: Generate live HTML/SVG/React/Three.js visualizations inline or reusable mobile mini-apps with explicit device capability approvals and per-app isolated storage.
- **Personal assistant & concurrent workflows**: Delegate research via the built-in personal assistant, queue or steer follow-ups mid-turn, branch conversations from completed turns, run read-only parallel subagents, and receive cross-chat notifications.
- **Skills, MCP, and local memory**: Install curated or GitHub-hosted Skills, create custom Skills via `/skill-creator`, connect read-only DeepWiki MCP for public GitHub repos, and opt into local long-term memory recall/formation.

## Platform Support

| Capability | Android (Standard) | iOS | macOS | Web |
| --- | :---: | :---: | :---: | :---: |
| Multi-protocol LLM runtime (OpenAI / Anthropic / compatible) | Yes | Yes | Yes | Yes |
| Photos, local document extraction, web research & branching | Yes | Yes | Yes | Yes (no offline OCR) |
| Interactive visualizations, mini-apps & cross-chat library | Yes | Yes | Preview | Basic preview |
| Personal assistant delegation & cross-chat notices | Yes | Yes | Yes | Yes |
| Curated Skills & DeepWiki MCP | Yes | Yes | Yes | Limited |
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
fvm dart analyze analysis_options.yaml lib test integration_test scripts tool
fvm dart run tool/check_product_imports.dart
fvm flutter test --no-pub --exclude-tags live-headless-agent
```

## Documentation & Community

- [Contributing Guide](CONTRIBUTING.md) · [Code of Conduct](CODE_OF_CONDUCT.md) · [Security Policy](SECURITY.md)
- [Documentation Index](docs/README.md) · [CI & Delivery Guide](docs/ci/README.md) · [License (MIT)](LICENSE)
