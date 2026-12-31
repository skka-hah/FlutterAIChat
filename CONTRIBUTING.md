# Contributing to Flutter AI Chat

Thank you for your interest in contributing to **Flutter AI Chat**!

## Prerequisites

- **Flutter SDK**: Pinned in [`.fvmrc`](.fvmrc) (`3.35.7`). Use [FVM](https://fvm.app/) (`fvm flutter` / `fvm dart`) if your global Flutter SDK differs.
- **Android builds** (optional unless touching Android/CI): JDK 17 and Android SDK with Build Tools `36.0.0`.
- **iOS / macOS builds** (optional): macOS with Xcode and CocoaPods.
- **Python 3**: Used for repository lint and CI audit tests under `scripts/ci/`.

## Quick Start

```bash
git clone https://github.com/skka-hah/FlutterAIChat.git
cd FlutterAIChat

# 1. Install dependencies (enforce lockfile parity)
fvm flutter pub get --enforce-lockfile

# 2. Run on a connected device, simulator, or Chrome
fvm flutter run -t lib/main.dart
```

Do not commit local provider credentials. Copy `config/local_defaults.example.json` to `config/local_defaults.json` (git-ignored) if you want local debug defaults.

## Product & Architecture Boundaries

- **Standard vs. Labs**: Standard (`lib/main.dart`, `com.skka.ai_chat`) must never transitively import Labs (`lib/labs/`, `lib/main_labs.dart`). Verify with `fvm dart run tool/check_product_imports.dart`.
- **Shared assets**: Any change to `flutter.assets` in `pubspec.yaml` must stay aligned with `scripts/ci/release_assets.json` (verified automatically by `scripts/ci/test_release_assets.py`).
- **No machine-local paths**: Never include absolute home/workspace paths in code, docs, tests, or logs (`python3 scripts/lint_private_paths.py --all`).
- For deep architecture boundaries, testing conventions, and historical regression rules, see [`docs/README.md`](docs/README.md), [`docs/testing/README.md`](docs/testing/README.md), and [`AGENTS.md`](AGENTS.md).

## Before Opening a Pull Request

Run the offline checks locally:

```bash
python3 scripts/lint_private_paths.py --all
python3 -B -m unittest discover -s scripts/ci -p 'test_*.py'
fvm dart analyze analysis_options.yaml lib test integration_test scripts tool
fvm dart run tool/check_product_imports.dart
unset RUN_LIVE_SKILL_TEST
fvm flutter test --no-pub --exclude-tags live-headless-agent
```

If you modify UI components covered by visual baselines, also run:

```bash
fvm flutter test --no-pub --tags golden test/golden
```

## Pull Request Guidelines

- Keep PRs focused on a single coherent change with corresponding unit/widget tests.
- Use clear, Conventional Commit style titles (e.g., `feat(chat): ...`, `fix(android): ...`, `ci(delivery): ...`, `docs: ...`).
- Never commit APKs, AABs, keystores, `.env`, or `config/local_defaults.json`.
- Fill out the PR template checklist so reviewers can verify scope and test coverage quickly.
