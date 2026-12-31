## Summary

<!-- Briefly explain what changed and why. -->

## Scope & Product Boundary

- [ ] Standard (`lib/main.dart`)
- [ ] Labs (`lib/main_labs.dart` / `lib/labs/`)
- [ ] CI / Tooling / Docs

## Verification

<!-- List the commands run and their outcomes. -->

- [ ] `python3 scripts/lint_private_paths.py --all`
- [ ] `python3 -B -m unittest discover -s scripts/ci -p 'test_*.py'`
- [ ] `dart analyze analysis_options.yaml lib test integration_test scripts tool`
- [ ] `dart run tool/check_product_imports.dart`
- [ ] `flutter test --no-pub --exclude-tags live-headless-agent`
- [ ] UI / Golden or device verification (if applicable)

## Safety & Hygiene Checklist

- [ ] No API keys, local defaults (`config/local_defaults.json`), keystores, or machine-local paths added
- [ ] Any `pubspec.yaml` asset changes are synced with `scripts/ci/release_assets.json`
- [ ] Docs or historical regression mappings (`docs/ci/history/`) updated if behavior or test names changed
