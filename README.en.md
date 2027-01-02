# Flutter AI Chat

[![Regression checks](https://github.com/skka-hah/FlutterAIChat/actions/workflows/regression.yml/badge.svg?branch=main)](https://github.com/skka-hah/FlutterAIChat/actions/workflows/regression.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![Flutter 3.35.7](https://img.shields.io/badge/Flutter-3.35.7-02569B?logo=flutter&logoColor=white)](.fvmrc)
[![Platforms](https://img.shields.io/badge/platforms-Android%20%7C%20iOS%20%7C%20macOS%20%7C%20Web-4CAF50)](#getting-started)

[中文](README.md) | English

**Flutter AI Chat** is a local-first, bring-your-own-key (BYOK) personal AI workspace across mobile and desktop.

Our goal is straightforward: to build a **personal AI space that truly belongs to you and fits naturally into everyday work and life**—a place where conversations do more than exchange ideas, evolving naturally into interactive answers, reusable personal tools, and actions you can delegate and follow through on.

[Android Preview Builds (Actions)](https://github.com/skka-hah/FlutterAIChat/actions?query=workflow%3A%22Regression+checks%22+branch%3Amain) · [Releases](https://github.com/skka-hah/FlutterAIChat/releases) · [Changelog](CHANGELOG.md) · [Security Policy](SECURITY.md)

## Product Direction

### Let the Output Match the Task
Sometimes a concise paragraph is all you need; other times the right answer is an interactive native view, a manipulable visual explanation, or an offline mini-app you can keep on your phone and reuse later. We want the medium to serve the task, so results are immediately usable.

### Grounded in Everyday Context, With You in Control
Voice, photos, local documents, and external information enter the same conversation naturally, while open Skills, MCP servers, and shared device capabilities extend what the workspace can do on demand. Your history and assets stay local by default, your models and keys are yours to choose, and meaningful actions always require your explicit confirmation.

### Built Around How People Actually Think and Work
Complex work rarely unfolds in a single straight line. You can steer mid-turn, branch from earlier points, run parallel research, or hand ongoing tasks to the built-in personal assistant and return whenever results are ready or a decision needs your input.

### Separate Tracks for Daily Reliability and Exploration
On Android, **Standard** and **Labs** ship as independently installed editions. **Standard** focuses on a calm, dependable, in-app experience; **Labs** provides an isolated proving ground for external backends and deeper OS-level collaboration. Both keep separate application IDs, storage, and permissions so they can run side by side.

## Getting Started

Available across **Android**, **iOS**, **macOS**, and **Web** (mobile delivers the full local and native experience; desktop and Web focus on cross-device access and preview).

1. **Install or build**: Download signed Android packages from [Releases](https://github.com/skka-hah/FlutterAIChat/releases) or branch `preview` builds from [Actions](https://github.com/skka-hah/FlutterAIChat/actions?query=workflow%3A%22Regression+checks%22+branch%3Amain), or build locally for other platforms below.
2. **Connect your models**: Open **Settings → Models & Runtime**, choose a provider preset or custom endpoint, add your API key (supporting major multi-protocol providers), and pick your models.
3. **Start working**: Send a message, attach local files or voice input, invoke Skills as needed, or connect MCP servers from Settings.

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

## Learn More

Architecture boundaries, detailed capabilities, testing standards, and release workflows live in the documentation:

[Documentation Index](docs/README.md) · [Changelog](CHANGELOG.md) · [Testing Standards](docs/testing/README.md) · [CI & Delivery Guide](docs/ci/README.md) · [Agent Rules](AGENTS.md) · [Contributing Guide](CONTRIBUTING.md) · [Code of Conduct](CODE_OF_CONDUCT.md) · [Security Policy](SECURITY.md) · [License (MIT)](LICENSE)
