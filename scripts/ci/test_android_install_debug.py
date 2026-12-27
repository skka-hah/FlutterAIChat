"""Run debug install and log helpers against fake Flutter, Android SDK and adb."""

import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


class AndroidInstallTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve()
        self.scripts = self.root / 'scripts'
        self.scripts.mkdir()
        for name in ('android_install_debug.sh', 'android_capture_app_log.sh',
                     'android_product.py', 'android_targets.json'):
            shutil.copy(Path(__file__).resolve().parents[1] / name, self.scripts)
        self.env = {'PATH': str(self.root) + os.pathsep + os.environ['PATH'],
                    'CALLS': str(self.root / 'calls')}
        self.stub('flutter', '''
if [ "$1" = --version ]; then echo "Flutter 3.35.7"; exit; fi
echo "flutter $*" >> "$CALLS"
mkdir -p build/app/outputs/flutter-apk
touch "build/app/outputs/flutter-apk/${OUTPUT:-app-$5-debug.apk}"
''')
        self.stub('aapt', '''
echo "package: name='${BADGE:-com.example.ai_chat}' versionCode='1'"
if [ -z "${RELEASE:-}" ]; then echo application-debuggable; fi
''')
        self.stub('adb', '''
echo "adb $*" >> "$CALLS"
exit "${ADB_STATUS:-0}"
''')

    def stub(self, name, code):
        path = self.root / name
        path.write_text('#!/bin/bash\nset -eu\n' + code)
        path.chmod(0o755)

    def invoke(self, script='android_install_debug.sh', *args, **env):
        result = subprocess.run(
            ['bash', self.scripts / script, *args, 'fixture'], cwd=self.root,
            env={**self.env, **env}, capture_output=True, text=True,
        )
        trace = self.root / 'calls'
        calls = trace.read_text().splitlines() if trace.exists() else []
        trace.unlink(missing_ok=True)
        return result.returncode, calls

    def test_builds_exact_debug_variant_before_overwrite(self):
        for product, target in (('standard', 'lib/main.dart'), ('labs', 'lib/main_labs.dart')):
            options = {} if product == 'standard' else {
                'ANDROID_PRODUCT': product, 'BADGE': 'com.example.ai_chat.labs',
            }
            status, calls = self.invoke(**options)
            self.assertEqual(status, 0)
            self.assertEqual(calls, [
                f'flutter build apk --debug --flavor {product} --target {target}',
                f'adb -s fixture install -r -t {self.root}/build/app/outputs/flutter-apk/app-{product}-debug.apk',
            ])

    def test_uses_only_registered_smoke_entries(self):
        target = 'integration_test/dsh_android_test.dart'
        for options in ({'ANDROID_PRODUCT': 'experimental'}, {'ANDROID_DEBUG_TARGET': target},
                        {'ANDROID_PRODUCT': 'labs', 'ANDROID_DEBUG_TARGET': 'lib/main.dart'},
                        {'ANDROID_DEBUG_TARGET': 'integration_test/unknown_test.dart'}):
            status, calls = self.invoke(**options)
            self.assertNotEqual(status, 0)
            self.assertEqual(calls, [])
        status, calls = self.invoke(ANDROID_PRODUCT='labs', BADGE='com.example.ai_chat.labs',
                                    ANDROID_DEBUG_TARGET=target)
        self.assertEqual(status, 0)
        self.assertTrue(calls[0].endswith('--target ' + target))

    def test_wrong_package_release_and_missing_target_never_install(self):
        for options in ({'BADGE': 'com.example.ai_chat.ci'}, {'RELEASE': 'yes'},
                        {'OUTPUT': 'app-debug.apk'}):
            status, calls = self.invoke(**options)
            self.assertNotEqual(status, 0)
            self.assertEqual(len(calls), 1)
            self.assertTrue(calls[0].startswith('flutter build'))

    def test_overwrite_failure_is_final(self):
        status, calls = self.invoke(ADB_STATUS='2')
        self.assertEqual(status, 2)
        self.assertEqual(len(calls), 2)
        self.assertIn('install -r -t', calls[-1])

    def test_log_package_and_product_must_agree_before_any_device_access(self):
        script = 'android_capture_app_log.sh'
        labs = 'com.example.ai_chat.labs'
        status, calls = self.invoke(script, 'clear', ANDROID_PRODUCT='standard', APP_PACKAGE=labs)
        self.assertNotEqual(status, 0)
        self.assertEqual(calls, [])
        for options in ({'ANDROID_PRODUCT': 'labs'}, {'APP_PACKAGE': labs}):
            status, calls = self.invoke(script, 'show', **options)
            self.assertEqual(status, 0)
            self.assertIn(f'run-as {labs} cat /data/user/0/{labs}/files/logs/app.log', calls[0])
