"""Build and inspect an unsigned iOS Runner using only staged public sources."""

import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile

from artifact_manifest import app_version, resolve_commit, write_manifest

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
RELEASE_ASSETS = json.loads((HERE / 'release_assets.json').read_text())
EXAMPLE = RELEASE_ASSETS['exampleDefaults']
FONT_LICENSE = RELEASE_ASSETS['fontLicense']
APPLICATION_ASSETS = tuple(RELEASE_ASSETS['mobileApplicationAssets'])
ASSISTANT_ASSETS = tuple(RELEASE_ASSETS['assistantAssets'])
INPUTS = ('pubspec.yaml', 'pubspec.lock', 'ios/Podfile.lock')
PLUGINS = {
    'flutter_tts': 'FlutterTtsPlugin',
    'image_picker_ios': 'FLTImagePickerPlugin',
    'path_provider_foundation': 'PathProviderPlugin',
    'permission_handler_apple': 'PermissionHandlerPlugin',
    'photo_manager': 'PhotoManagerPlugin',
    'record_ios': 'RecordIosPlugin',
    'share_plus': 'FPPSharePlusPlugin',
    'shared_preferences_foundation': 'SharedPreferencesPlugin',
    'sqflite_darwin': 'SqflitePlugin',
    'url_launcher_ios': 'URLLauncherPlugin',
    'webview_flutter_wkwebview': 'WebViewFlutterPlugin',
}
USAGE_KEYS = {'NSCameraUsageDescription', 'NSMicrophoneUsageDescription',
              'NSPhotoLibraryUsageDescription', 'NSPhotoLibraryAddUsageDescription',
              'NSSpeechRecognitionUsageDescription'}


def require(condition, message):
    if not condition:
        raise ValueError(message)


def stage_sources(source, stage):
    """Keep private defaults, signing files, generated plugins and caches out of reach."""
    paths = subprocess.check_output([
        'git', 'ls-files', '-z', '--cached', '--others', '--exclude-standard', '--',
        '.fvmrc', *INPUTS, EXAMPLE, 'lib/*.dart',
        'packages/answer_ui/pubspec.yaml', 'packages/answer_ui/lib/*.dart',
        'fonts/*.ttf', 'fonts/*.otf', FONT_LICENSE,
        *APPLICATION_ASSETS, *ASSISTANT_ASSETS,
        'scripts/apple_debug_assets.sh', 'ios/Podfile', 'ios/Flutter/AppFrameworkInfo.plist',
        'ios/Flutter/Debug.xcconfig', 'ios/Flutter/Release.xcconfig',
        'ios/Runner.xcodeproj/project.pbxproj',
        'ios/Runner.xcodeproj/xcshareddata/xcschemes/Runner.xcscheme',
        'ios/Runner.xcodeproj/project.xcworkspace/contents.xcworkspacedata',
        'ios/Runner.xcworkspace/contents.xcworkspacedata',
        'ios/Runner/Info.plist', 'ios/Runner/*.swift', 'ios/Runner/Runner-Bridging-Header.h',
        'ios/Runner/Assets.xcassets/*/Contents.json', 'ios/Runner/Assets.xcassets/*/*.png',
        'ios/Runner/Base.lproj/*.storyboard', 'ios/RunnerTests/RunnerTests.swift',
    ], cwd=source)
    for name in paths.split(b'\0'):
        if not name:
            continue
        relative = Path(os.fsdecode(name))
        if relative.is_relative_to('lib/labs') or relative == Path('lib/main_labs.dart'):
            continue
        item = source / relative
        require(item.resolve() == item.absolute(), 'Symlink in iOS release sources')
        if item.is_file():
            (stage / relative).parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(item, stage / relative)


def test_only_packages(graph):
    """Follow every remaining root edge, including other dev dependencies."""
    nodes = {item['name']: item for item in graph['packages']}
    require(graph['roots'] == ['ai_chat'], 'Unexpected package graph roots')
    root = nodes['ai_chat']
    require('integration_test' in root['devDependencies'], 'Expected dev-only integration_test')
    kept = {'ai_chat'}
    pending = set(root['dependencies']) | (set(root['devDependencies']) - {'integration_test'})
    while pending:
        name = pending.pop()
        kept.add(name)
        pending.update(set(nodes[name]['dependencies']) - kept)
    removed = nodes.keys() - kept
    require('integration_test' in removed and removed <= {
        'integration_test', 'flutter_driver', 'webdriver', 'process',
        'sync_http', 'fuchsia_remote_debug_protocol',
    }, 'Unexpected change to the iOS integration test dependency graph')
    return removed


def remove_once(text, pattern):
    result, count = re.subn(pattern, '', text, flags=re.MULTILINE)
    require(count == 1, 'Unexpected integration test lock or manifest format')
    return result


def projected_inputs(original, removed):
    """Keep original bytes outside the specific dev SDK declaration and lock records."""
    manifest, lock, pods = (original[name] for name in INPUTS)
    before, marker, after = manifest.partition('\ndev_dependencies:\n')
    require(marker, 'Missing dev_dependencies')
    dev = re.match(r'(?:[ \t].*\n|\n)*', after).group()
    dev_only = remove_once(dev, r'^  integration_test:\n    sdk: flutter\n')
    manifest = before + marker + dev_only + after[len(dev):]
    for package in removed:
        kind = '"direct dev"' if package == 'integration_test' else 'transitive'
        lock = remove_once(lock, rf'^  {package}:\n    dependency: {kind}\n(?:    .+\n)+')
    for pattern in (
        r'^  - integration_test \([\d.]+\):\n    - Flutter\n',
        r'^  - integration_test \(from `\.symlinks/plugins/integration_test/ios`\)\n',
        r'^  integration_test:\n    :path: "\.symlinks/plugins/integration_test/ios"\n',
        r'^  integration_test: [a-f0-9]{40}\n',
    ):
        pods = remove_once(pods, pattern)
    require('integration_test' not in manifest + lock + pods, 'Test dependency remains')
    return dict(zip(INPUTS, (manifest, lock, pods)))


def verify_inputs(stage, expected):
    for name, content in expected.items():
        require((stage / name).read_bytes() == content.encode(), f'Unexpected change to {name}')


def verify_info(source, info):
    require(info['CFBundleExecutable'] == 'Runner'
            and info['CFBundleIdentifier'] == 'com.skka.aichat.personaldebug'
            and info['CFBundleSupportedPlatforms'] == ['iPhoneOS'], 'Unexpected iOS product')
    keys = {k for k in info if 'UsageDescription' in k}
    require(keys == USAGE_KEYS and all(info[k].strip() and info[k] == source[k] for k in keys),
            'Unexpected iOS privacy declarations')
    require(info['CFBundleDocumentTypes'] == source['CFBundleDocumentTypes']
            and not {'CFBundleURLTypes', 'UIBackgroundModes', 'NSBonjourServices',
                     'NSExtension', 'NSAppTransportSecurity'}.intersection(info),
            'Unexpected iOS entry points or background services')


def verify_plugins(stage, app):
    metadata = json.loads((stage / '.flutter-plugins-dependencies').read_text())['plugins']['ios']
    require({p['name'] for p in metadata if p['native_build']} == PLUGINS.keys()
            and not any(p['dev_dependency'] for p in metadata), 'Unexpected iOS native plugins')
    registrant = (stage / 'ios/Runner/GeneratedPluginRegistrant.m').read_text()
    classes = re.findall(r'\[(\w+) registerWithRegistrar:\[registry registrarForPlugin:@"\1"\]\]',
                         registrant)
    runner = (app / 'Runner').read_bytes()
    require(sorted(classes) == sorted(PLUGINS.values())
            and all(name.encode() in runner for name in classes), 'Unexpected Runner registration')
    # Two plugins are statically linked. Check both embedded and linked dynamic frameworks.
    dynamic = (PLUGINS.keys() - {'flutter_tts', 'permission_handler_apple'}) | {'Flutter'}
    embedded = {p.stem for p in app.rglob('*.framework')}
    linked = subprocess.check_output(['otool', '-L', app / 'Runner'], text=True)
    require(embedded == dynamic | {'App'}
            and set(re.findall(r'@rpath/(\w+)\.framework/', linked)) == dynamic,
            'Unexpected Runner frameworks')


def verify_resources(stage, app):
    assets = app / 'Frameworks/App.framework/flutter_assets'
    for item in app.rglob('*'):
        require(not item.is_symlink() and item.name not in {
            'local_defaults.json', 'test_cases.json', 'DebugAssets', '.env', 'kernel_blob.bin',
            'dsh-android.zip', 'embedded.mobileprovision', 'PlugIns',
        } and item.suffix.lower() not in {'.p12', '.jks', '.keystore', '.appex', '.xctest'},
            'Unexpected iOS release resource')
    require((assets / EXAMPLE).read_bytes() == (stage / EXAMPLE).read_bytes()
            and list((assets / 'config').iterdir()) == [assets / EXAMPLE],
            'Unexpected iOS defaults')
    require((assets / FONT_LICENSE).is_file()
            and (assets / FONT_LICENSE).read_bytes() == (stage / FONT_LICENSE).read_bytes(),
            'Missing or changed iOS font license')
    for label, directory, expected_files in (
        ('application', 'assets/application', APPLICATION_ASSETS),
        ('assistant', 'assets/images/assistant', ASSISTANT_ASSETS),
    ):
        for name in expected_files:
            packaged = assets / name
            original = stage / name
            require(packaged.is_file() and original.is_file()
                    and packaged.read_bytes() == original.read_bytes(),
                    f'Missing or changed iOS {label} asset {name}')
        require({item.relative_to(assets).as_posix()
                 for item in (assets / directory).rglob('*') if item.is_file()}
                == set(expected_files), f'Unexpected iOS {label} assets')
    manifest = json.loads((assets / 'AssetManifest.json').read_text())
    expected_assets = {EXAMPLE, *APPLICATION_ASSETS, *ASSISTANT_ASSETS}
    require(all(manifest.get(key) == [key] for key in expected_assets) and all(
        key in expected_assets or key.startswith(('fonts/', 'packages/')) for key in manifest
    ), 'Unexpected Flutter assets')
    for binary in ('Runner', 'Frameworks/App.framework/App'):
        data = (app / binary).read_bytes()
        require(not any(token in data for token in (
            b'integration_test', b'IntegrationTestPlugin', b'config/local_defaults.json',
            b'assets/debug/test_cases.json', b'ai_chat/dsh_android_host', b'/debugHubPage',
            b'/componentMotionDebugPage', b'/layoutDebugPage', b'/webviewDebugPage',
        )), 'Debug, test or Labs code in iOS product')


def verify_build(stage, app, expected):
    verify_inputs(stage, expected)
    require((stage / 'ios/Pods/Manifest.lock').read_bytes() == expected['ios/Podfile.lock'].encode(),
            'Installed Pods differ from projected Podfile.lock')
    config = (stage / 'ios/Flutter/Generated.xcconfig').read_text().splitlines()
    require([s for s in config if s.startswith('FLUTTER_TARGET=')] == ['FLUTTER_TARGET=lib/main.dart'],
            'Unexpected Dart entry')
    require(not (app / '_CodeSignature').exists(), 'Expected unsigned internal Runner')
    verify_info(plistlib.loads((stage / 'ios/Runner/Info.plist').read_bytes()),
                plistlib.loads((app / 'Info.plist').read_bytes()))
    verify_plugins(stage, app)
    verify_resources(stage, app)


def build(sdk):
    """Run both locked dependency resolutions in a fresh disposable workspace."""
    distribution = ROOT / 'build/distribution'
    distribution.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='.ios-stage-', dir=ROOT / 'build') as folder:
        stage = Path(folder)
        stage_sources(ROOT, stage)
        original = {name: (stage / name).read_bytes().decode() for name in INPUTS}
        pub = [*sdk, 'pub', 'get', '--enforce-lockfile']
        subprocess.run(pub, cwd=stage, check=True)
        verify_inputs(stage, original)
        removed = test_only_packages(json.loads((stage / '.dart_tool/package_graph.json').read_text()))
        expected = projected_inputs(original, removed)
        for name, content in expected.items():
            (stage / name).write_text(content)
        subprocess.run(pub, cwd=stage, check=True)
        verify_inputs(stage, expected)
        print('Omitted test dependencies:', ', '.join(sorted(removed)), flush=True)
        subprocess.run([*sdk, 'build', 'ios', '--release', '--no-pub', '--no-codesign',
                        '-t', 'lib/main.dart'], cwd=stage, check=True)
        app = stage / 'build/ios/iphoneos/Runner.app'
        verify_build(stage, app, expected)
        ver_name, ver_code = app_version(ROOT)
        commit_sha = resolve_commit(ROOT)
        destination = distribution / f'ios-unsigned-{ver_name}+{ver_code}-{commit_sha[:12]}'
        if destination.exists():
            shutil.rmtree(destination)
        destination.mkdir(parents=True)
        app.rename(destination / 'Runner.app')
        write_manifest(
            destination,
            product='standard',
            platform='ios',
            channel='unsigned',
            version_name=ver_name,
            build_code=ver_code,
            commit_sha=commit_sha,
            artifacts=[{
                'name': 'Runner.app',
                'kind': 'app-bundle',
                'signed': False,
            }],
            audit={
                'bundleId': 'com.skka.aichat.personaldebug',
                'entry': 'lib/main.dart',
                'plugins': sorted(PLUGINS.keys()),
                'assistantAssetCount': len(ASSISTANT_ASSETS),
                'applicationAssetCount': len(APPLICATION_ASSETS),
            },
        )
        print('Verified unsigned iOS Runner:', (destination / 'Runner.app').relative_to(ROOT))


if __name__ == '__main__':
    try:
        build(sys.argv[1:])
    except (ValueError, subprocess.CalledProcessError) as error:
        raise SystemExit(str(error)) from error
