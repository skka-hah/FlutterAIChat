"""Verify asset staging without Xcode, live credentials or a Flutter toolchain."""

import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


SCRIPTS = Path(__file__).resolve().parents[1]


class DevelopmentAssetTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.build = self.root / 'build'
        for name in ('ios', 'scripts', 'assets/debug', 'config', 'web/config', 'lib', 'fonts'):
            (self.root / name).mkdir(parents=True)
        (self.root / 'config/local_defaults.json').write_text('test-only')
        (self.root / 'assets/debug/test_cases.json').write_text('public cases')

    def test_apple_debug_ci_and_release_rebuild_only_touch_phase_outputs(self):
        for resources in ('Runner.app', 'My App.app/Contents/Resources'):
            dest = self.build / resources / 'DebugAssets'
            for configuration, ci in [('Debug', ''), ('Debug', '1'), ('Debug', ''),
                                      ('Release', ''), ('Debug', ''), ('Profile', '')]:
                with self.subTest(resources=resources, configuration=configuration, ci=ci):
                    env = dict(os.environ, TARGET_BUILD_DIR=str(self.build), SRCROOT=str(self.root / 'ios'),
                               UNLOCALIZED_RESOURCES_FOLDER_PATH=resources, CONFIGURATION=configuration,
                               CI=ci, FLUTTER_BUILD_MODE=configuration.lower())
                    subprocess.run(['sh', SCRIPTS / 'apple_debug_assets.sh'], env=env, check=True)
                    self.assertEqual((dest / 'assets/debug/test_cases.json').exists(),
                                     configuration == 'Debug')
                    self.assertEqual((dest / 'config/local_defaults.json').exists(),
                                     configuration == 'Debug' and not ci)
            self.assertEqual((self.root / 'config/local_defaults.json').read_text(), 'test-only')

    def test_web_release_uses_only_selected_sources_and_rejects_contamination(self):
        # Run an offline stand-in for Flutter in an unrelated, temporary Git repository.
        script = self.root / 'scripts/build_web_release.sh'
        shutil.copyfile(SCRIPTS / script.name, script)
        ci_dir = self.root / 'scripts/ci'
        ci_dir.mkdir(parents=True, exist_ok=True)
        for helper in ('release_assets.json', 'artifact_manifest.py'):
            shutil.copyfile(SCRIPTS / 'ci' / helper, ci_dir / helper)
        for item in ('fonts/AIChatWelcomeSerif-OFL.txt', 'fonts/unlisted.txt',
                     'pubspec.lock', 'config/local_defaults.example.json',
                     'web/config/local_defaults.json', 'web/index.html', 'lib/main.dart',
                     'packages/answer_ui/pubspec.yaml', 'packages/answer_ui/lib/answer_ui.dart',
                     'packages/answer_ui/test/parser_test.dart',
                     'lib/main_labs.dart', 'web/private.jks'):
            target = self.root / item
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_text('fixture')
        original_manifest = (SCRIPTS.parent / 'pubspec.yaml').read_text()
        (self.root / 'pubspec.yaml').write_text(original_manifest)
        assistant_assets = [line.removeprefix('    - ') for line in original_manifest.splitlines()
                            if line.startswith('    - assets/images/assistant/')]
        self.assertIn('assets/images/assistant/avatar.webp', assistant_assets)
        unlisted_assistant = 'assets/images/assistant/unlisted.webp'
        for name in (*assistant_assets, unlisted_assistant,
                     'assets/images/assistant/untracked.webp'):
            item = self.root / name
            item.parent.mkdir(parents=True, exist_ok=True)
            item.write_text('assistant asset')
        mobile_assets = [line.removeprefix('    - ') for line in original_manifest.splitlines()
                         if line.startswith('    - assets/application/')]
        for name in ('assets/application/react/react.production.min.js',
                     'assets/application/three/three.production.min.js',
                     'assets/application/three/LICENSE.three.txt'):
            self.assertIn(name, mobile_assets)
        for name in mobile_assets:
            item = self.root / name
            item.parent.mkdir(parents=True, exist_ok=True)
            item.write_text('mobile runtime')
        subprocess.run(['git', 'init', '-q'], cwd=self.root, check=True)
        subprocess.run(['git', 'add', '--', *assistant_assets, unlisted_assistant],
                       cwd=self.root, check=True)
        flutter = self.root / 'flutter'
        flutter.write_text("""#!/bin/sh
set -eu
case "$1" in
  --version) echo 'Flutter 3.35.7 stable' ;;
  pub) test "$*" = 'pub get --enforce-lockfile' ;;
  build)
    test "$*" = 'build web --release --no-pub -t lib/main.dart'
    for private in web/config config/local_defaults.json web/private.jks assets/debug assets/application lib/main_labs.dart fonts/unlisted.txt; do
      test ! -e "$private"
    done
    test -f lib/main.dart
    test ! -e assets/images/assistant/unlisted.webp
    test ! -e assets/images/assistant/untracked.webp
    mkdir -p build/web/assets/config build/web/assets/fonts build/web/assets/assets/images/assistant
    for asset in $(awk '$2 ~ "^assets/images/assistant/" { print $2 }' pubspec.yaml); do
      test -f "$asset"
      cp "$asset" "build/web/assets/$asset"
    done
    if test "$WEB_MARKER" = 'changed-assistant'; then
      echo changed > build/web/assets/assets/images/assistant/avatar.webp
    fi
    if grep -q '^    - assets/application/' pubspec.yaml; then
      exit 1
    fi
    grep -q '^    - fonts/AIChatWelcomeSerif-OFL.txt$' pubspec.yaml
    cp fonts/AIChatWelcomeSerif-OFL.txt build/web/assets/fonts/
    if test "$WEB_MARKER" = 'changed-license'; then
      echo changed > build/web/assets/fonts/AIChatWelcomeSerif-OFL.txt
    fi
    if test "$WEB_MARKER" = 'mobile-runtime'; then
      mkdir -p build/web/assets/assets/application/react
      echo unexpected > build/web/assets/assets/application/react/react.production.min.js
    fi
    if test "$WEB_MARKER" = 'three-runtime' || test "$WEB_MARKER" = 'three-license'; then
      mkdir -p build/web/assets/assets/application/three
      asset=three.production.min.js
      if test "$WEB_MARKER" = 'three-license'; then asset=LICENSE.three.txt; fi
      echo unexpected > "build/web/assets/assets/application/three/$asset"
    fi
    cp config/local_defaults.example.json build/web/assets/config/
    cp web/index.html build/web/
    echo "$WEB_MARKER" > build/web/main.dart.js
    ;;
  *) exit 1 ;;
esac
""")
        flutter.chmod(0o755)
        for marker in ('public', 'changed-license', 'changed-assistant', 'mobile-runtime',
                       'three-runtime', 'three-license',
                       'config/local_defaults.json', 'assets/debug/test_cases.json'):
            env = dict(os.environ, PATH=str(self.root) + os.pathsep + os.environ['PATH'],
                       WEB_MARKER=marker, GITHUB_SHA='d' * 40)
            result = subprocess.run(['bash', script], env=env, cwd=self.root, capture_output=True)
            self.assertEqual(result.returncode == 0, marker == 'public',
                             msg=f'marker={marker} stderr={result.stderr.decode()}')
        releases = list((self.build / 'distribution').glob('web-release-*'))
        self.assertEqual(len(releases), 1)
        out_dir = releases[0]
        self.assertTrue((out_dir / 'site/index.html').is_file())
        self.assertTrue((out_dir / 'SHA256SUMS.txt').is_file())
        self.assertTrue((out_dir / 'build-manifest.json').is_file())
        archives = list(out_dir.glob('FlutterAIChat-*-web-release-dddddddddddd.tar.gz'))
        self.assertEqual(len(archives), 1)
        self.assertFalse(list(self.build.glob('.web-stage.*')))
        self.assertEqual((self.root / 'web/config/local_defaults.json').read_text(), 'fixture')
        self.assertEqual((self.root / 'pubspec.yaml').read_text(), original_manifest)
