# Changelog

All notable changes to **Flutter AI Chat** are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added
- Parallelized GitHub Actions verification (`verify-dart`, `verify-android`, `verify-web`, `verify-ios`, `verify-history`) with standardized multi-platform release artifacts (`SHA256SUMS.txt` and `build-manifest.json`).
- Shared cross-platform Flutter release asset policy (`scripts/ci/release_assets.json`) verified against `pubspec.yaml`.
- Android `arm64-v8a` single-ABI preview builds and signed multi-artifact tag releases (universal APK, `arm64-v8a` APK, Google Play AAB, and Web release `.tar.gz`).
- Repository governance and contributor documentation (`LICENSE`, `SECURITY.md`, `CONTRIBUTING.md`, `CODE_OF_CONDUCT.md`, issue/PR templates, `CODEOWNERS`, Dependabot).
- Personal assistant ("Xiaoban") delegation, cross-chat notifications, conversation branching, subagent research, local document/PDF extraction, interactive visualizations, mini-applications, Skill catalog, and DeepWiki MCP support.

### Fixed
- Tolerate negligible subpixel antialiasing differences (`<= 0.2%`) in macOS Golden visual regression tests.
- Prevent Gradle from falsely caching `prepareLabsDebugPayload` as `UP-TO-DATE` when `DSH_ANDROID_BUNDLE_DIR` switches from unset to an empty directory.
- Ignore nested package `build/` and `.dart_tool/` directories in `.gitignore`.

### Removed
- Removed 4 unused debug-only CJK font families (`HarmonyOSSansSC`, `OPPOSans`, `MiSans`, `AlibabaPuHuiTi`, 13 files / ~116 MB) from production bundles.
