"""Offline checks for isolated iOS publication. No Flutter, Xcode, or device required."""

import json
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import ios_release as ios


class IosReleaseTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve()
        self.source = self.root / 'source'
        self.stage = self.root / 'stage'
        self.stage.mkdir()
        self.original = {name: (ios.ROOT / name).read_text() for name in ios.INPUTS}

    def write(self, base, name, data='fixture'):
        target = base / name
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(data)
        return target

    def test_stage_excludes_private_and_previous_products_and_rejects_symlinks(self):
        public = ('lib/main.dart', 'packages/answer_ui/pubspec.yaml',
                  'packages/answer_ui/lib/answer_ui.dart',
                  ios.EXAMPLE, ios.FONT_LICENSE, 'ios/Runner/Info.plist',
                  'ios/Runner/Assets.xcassets/AppIcon.appiconset/Contents.json',
                  *ios.APPLICATION_ASSETS, *ios.ASSISTANT_ASSETS)
        private = ('fonts/unlisted.txt', 'config/local_defaults.json', 'web/config/local_defaults.json',
                   'assets/debug/test_cases.json', 'assets/application/react/unlisted.js',
                   'assets/application/three/unlisted.js', 'assets/images/assistant/unlisted.webp',
                   'packages/answer_ui/test/parser_test.dart',
                   'packages/answer_ui/build/test_cache/cache.dill',
                   'ios/Runner/key.p12', 'ios/Flutter/Generated.xcconfig',
                   'ios/Runner/GeneratedPluginRegistrant.m', 'lib/labs/test.dart',
                   'lib/main_labs.dart', 'build/ios/iphoneos/Runner.app/Runner')
        for item in public + private:
            self.write(self.source, item)
        subprocess.run(['git', 'init', '-q'], cwd=self.source, check=True)
        ios.stage_sources(self.source, self.stage)
        self.assertEqual({str(p.relative_to(self.stage)) for p in self.stage.rglob('*') if p.is_file()},
                         set(public))
        (self.source / ios.EXAMPLE).unlink()
        (self.source / ios.EXAMPLE).symlink_to('local_defaults.json')
        with self.assertRaisesRegex(ValueError, 'Symlink'):
            ios.stage_sources(self.source, self.stage)

    def test_assistant_asset_list_matches_flutter_manifest(self):
        prefix = '    - assets/images/assistant/'
        declared = {line.removeprefix('    - ') for line in self.original['pubspec.yaml'].splitlines()
                    if line.startswith(prefix)}
        self.assertIn('assets/images/assistant/avatar.webp', declared)
        self.assertEqual(set(ios.ASSISTANT_ASSETS), declared)

    def test_remove_only_test_exclusive_packages_and_preserve_every_other_lock_byte(self):
        graph = {'roots': ['ai_chat'], 'packages': [
            {'name': 'ai_chat', 'dependencies': ['flutter'],
             'devDependencies': ['integration_test', 'flutter_test']},
            {'name': 'flutter', 'dependencies': []},
            {'name': 'flutter_test', 'dependencies': ['process']},
            {'name': 'integration_test', 'dependencies': ['flutter_driver', 'flutter_test']},
            {'name': 'flutter_driver', 'dependencies': ['process']},
            {'name': 'process', 'dependencies': []},
        ]}
        removed = ios.test_only_packages(graph)
        self.assertEqual(removed, {'integration_test', 'flutter_driver'})
        expected = ios.projected_inputs(self.original, removed)
        self.assertEqual(expected['pubspec.yaml'], self.original['pubspec.yaml'].replace(
            '  integration_test:\n    sdk: flutter\n', ''))
        self.assertIn('\n  process:', expected['pubspec.lock'])
        self.assertNotIn('\n  flutter_driver:', expected['pubspec.lock'])
        self.assertIn('PODFILE CHECKSUM:', expected['ios/Podfile.lock'])
        for name, content in expected.items():
            self.assertNotIn('integration_test', content)
            self.write(self.stage, name, content)
        ios.verify_inputs(self.stage, expected)
        for name in ios.INPUTS:
            with self.subTest(changed=name):
                self.write(self.stage, name, expected[name] + '\n')
                with self.assertRaisesRegex(ValueError, 'Unexpected change'):
                    ios.verify_inputs(self.stage, expected)
                self.write(self.stage, name, expected[name])
        graph['packages'][1]['dependencies'].append('integration_test')
        with self.assertRaisesRegex(ValueError, 'dependency graph'):
            ios.test_only_packages(graph)

    def test_info_rejects_extra_privacy_uses_and_background_modes(self):
        source = {name: 'purpose' for name in ios.USAGE_KEYS}
        source['CFBundleDocumentTypes'] = []
        info = dict(source, CFBundleExecutable='Runner', CFBundleSupportedPlatforms=['iPhoneOS'],
                    CFBundleIdentifier='com.skka.aichat.personaldebug')
        ios.verify_info(source, info)
        for change in ({'CFBundleIdentifier': 'com.other.aichat.personaldebug'},
                       {'NSContactsUsageDescription': 'unexpected'}, {'UIBackgroundModes': ['audio']},
                       {'NSSpeechRecognitionUsageDescription': ''}, {'CFBundleURLTypes': []}):
            with self.subTest(change=change), self.assertRaises(ValueError):
                ios.verify_info(source, dict(info, **change))

    def test_artifact_rejects_debug_credentials_plugins_and_embedded_entry_points(self):
        app = self.stage / 'Runner.app'
        assets = app / 'Frameworks/App.framework/flutter_assets'
        self.write(self.stage, ios.FONT_LICENSE)
        self.write(assets, ios.FONT_LICENSE)
        self.write(self.stage, ios.EXAMPLE)
        self.write(assets, ios.EXAMPLE)
        assets_to_verify = (*ios.APPLICATION_ASSETS, *ios.ASSISTANT_ASSETS)
        manifest = {name: [name] for name in (ios.EXAMPLE, *assets_to_verify)}
        self.write(assets, 'AssetManifest.json', json.dumps(manifest))
        for name in assets_to_verify:
            self.write(self.stage, name, name)
            self.write(assets, name, name)
        runner = self.write(app, 'Runner', ' '.join(ios.PLUGINS.values()))
        self.write(app, 'Frameworks/App.framework/App')
        ios.verify_resources(self.stage, app)
        for name in ('assets/application/react/react.production.min.js',
                     'assets/application/react/LICENSE.react.txt',
                     'assets/application/three/three.production.min.js',
                     'assets/application/three/LICENSE.three.txt',
                     'assets/images/assistant/avatar.webp',
                     'assets/images/assistant/greeting-animation-compact.webp'):
            packaged = assets / name
            label = 'assistant' if name in ios.ASSISTANT_ASSETS else 'application'
            packaged.unlink()
            with self.subTest(missing=name), self.assertRaisesRegex(ValueError, f'{label} asset'):
                ios.verify_resources(self.stage, app)
            self.write(assets, name, 'changed')
            with self.subTest(changed=name), self.assertRaisesRegex(ValueError, f'{label} asset'):
                ios.verify_resources(self.stage, app)
            self.write(assets, name, name)
            incomplete = {key: value for key, value in manifest.items() if key != name}
            self.write(assets, 'AssetManifest.json', json.dumps(incomplete))
            with self.subTest(manifest_missing=name), self.assertRaisesRegex(ValueError, 'Unexpected Flutter assets'):
                ios.verify_resources(self.stage, app)
            self.write(assets, 'AssetManifest.json', json.dumps(manifest))
        for label, name in (('application', 'assets/application/react/unlisted.js'),
                            ('application', 'assets/application/three/unlisted.js'),
                            ('assistant', 'assets/images/assistant/unlisted.webp')):
            unseen = self.write(assets, name)
            with self.subTest(unexpected=name), self.assertRaisesRegex(ValueError, f'Unexpected iOS {label} assets'):
                ios.verify_resources(self.stage, app)
            unseen.unlink()
        for name in ('DebugAssets/test_cases.json', 'local_defaults.json', 'embedded.mobileprovision'):
            path = self.write(app, name)
            with self.subTest(path=name), self.assertRaisesRegex(ValueError, 'resource'):
                ios.verify_resources(self.stage, app)
            path.unlink()
            if path.parent != app:
                path.parent.rmdir()
        self.write(assets, ios.FONT_LICENSE, 'changed')
        with self.assertRaisesRegex(ValueError, 'font license'):
            ios.verify_resources(self.stage, app)
        self.write(assets, ios.FONT_LICENSE)
        original = runner.read_text()
        for token in ('IntegrationTestPlugin', 'ai_chat/dsh_android_host', '/debugHubPage'):
            runner.write_text(original + token)
            with self.subTest(token=token), self.assertRaisesRegex(ValueError, 'code'):
                ios.verify_resources(self.stage, app)
        runner.write_text(original)
        plugins = [{'name': name, 'native_build': True, 'dev_dependency': False} for name in ios.PLUGINS]
        self.write(self.stage, '.flutter-plugins-dependencies', json.dumps({'plugins': {'ios': plugins}}))
        self.write(self.stage, 'ios/Runner/GeneratedPluginRegistrant.m', '\n'.join(
            f'[{name} registerWithRegistrar:[registry registrarForPlugin:@"{name}"]];'
            for name in ios.PLUGINS.values()))
        dynamic = (ios.PLUGINS.keys() - {'flutter_tts', 'permission_handler_apple'}) | {'Flutter'}
        links = '\n'.join(f'@rpath/{name}.framework/{name}' for name in dynamic)
        for name in dynamic:
            self.write(app, f'Frameworks/{name}.framework/{name}')
        with patch.object(subprocess, 'check_output', return_value=links):
            ios.verify_plugins(self.stage, app)
            self.write(app, 'Frameworks/integration_test.framework/integration_test')
            with self.assertRaisesRegex(ValueError, 'frameworks'):
                ios.verify_plugins(self.stage, app)
