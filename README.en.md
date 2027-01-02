<div align="center">

<img src="assets/icons/app_launcher_icon.png" alt="Flutter AI Chat" width="76" />

# Flutter AI Chat

**Bring your favorite AI models into one private, personal space—ask once, and get interactive answers, visual explanations, and reusable mini-apps you can actually use.**

[中文](README.md) | English

[![Regression checks](https://github.com/skka-hah/FlutterAIChat/actions/workflows/regression.yml/badge.svg?branch=main)](https://github.com/skka-hah/FlutterAIChat/actions/workflows/regression.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![Flutter 3.35.7](https://img.shields.io/badge/Flutter-3.35.7-02569B?logo=flutter&logoColor=white)](.fvmrc)

[Download Android Releases](https://github.com/skka-hah/FlutterAIChat/releases) · [Preview Builds (Actions)](https://github.com/skka-hah/FlutterAIChat/actions?query=workflow%3A%22Regression+checks%22+branch%3Amain) · [Get Started](#get-started-in-3-minutes) · [Docs](docs/README.md)

</div>

---

## Built for What You Actually Want AI to Help With

### Get results you can use right away—not just walls of text to copy by hand
Plan a weekend trip and get structured cards and places ready to open in maps or save to your calendar. Explore a tricky concept with an interactive diagram right inside the chat. Need a quick reading-notes log, bill splitter, or interval timer? Ask once and turn it into an offline mini-app saved on your phone whenever you need it again.

### Drop in whatever you have on hand—no carefully crafted prompts required
Snap a photo of a printed page, drop in a 40-page PDF or slide deck, record a voice note, or attach a video, and just say what you need. It reads your materials, verifies facts on the web, exports finished documents, or iterates on images using your references.

### Hand off the slow stuff and get on with your day
Thought of a tweak mid-answer? Steer the conversation or branch a new path without starting over. For research that takes time, delegate it to the built-in personal assistant to work through in the background and ping you when results are ready or a decision needs your call.

### Your models, your data, your call—always
Plug in your own API keys and switch freely across OpenAI, Claude, Gemini, DeepSeek, and compatible providers whenever a task calls for it. Conversations, files, and opt-in long-term memory stay on your device by default; whenever Skills, MCP servers, or device capabilities touch anything meaningful, it asks clearly before acting.

---

## Get Started in 3 Minutes

1. **Install the app**: Grab a signed Android APK from [Releases](https://github.com/skka-hah/FlutterAIChat/releases) or a branch `preview` build from [Actions](https://github.com/skka-hah/FlutterAIChat/actions?query=workflow%3A%22Regression+checks%22+branch%3Amain), or run locally on iOS, macOS, or Web below.
2. **Add your API key**: Open **Settings → Models & Runtime**, pick a preset or enter a custom endpoint, and optionally let AI recommend models matched to how you work.
3. **Try asking naturally**:
   - *"Plan a relaxed two-day walking weekend in Kyoto with clear stops and timing."*
   - *"Draw an interactive moon-phase diagram where I can drag the moon and see how it looks from Earth."*
   - *"Build me a simple reading-notes mini-app where I can photograph book pages and keep excerpts."*

> **Platforms & Editions**: Runs on **Android, iOS, macOS, and Web** (mobile offers the most complete native experience). On Android, **Standard** is the daily-driver edition while **Labs** installs side by side with isolated storage and permissions for external DSH backends and experimental cross-app assistance.

---

## Local Development & Contributing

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
