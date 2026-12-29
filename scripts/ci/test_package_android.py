"""Exercise Android delivery guards without a keystore or SDK."""

import hashlib
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
from zipfile import ZipFile

from android_policy import FLUTTER, Product, check_names
from audit_android import build_tools, check_certificate, require_unsigned

import package_android as android


class AndroidDeliveryTests(unittest.TestCase):
    def test_only_public_configuration_is_distributable(self):
        for name in ('local_defaults.example.json', 'local_defaults.json',
                     'other.json', 'subfolder/credentials.json'):
            entries = [FLUTTER + 'config/' + name]
            with self.subTest(name=name):
                if name == 'local_defaults.example.json':
                    check_names(entries, Product('standardRelease'))
                else:
                    with self.assertRaises(ValueError):
                        check_names(entries, Product('standardRelease'))

    def test_separate_packages_and_matching_tag(self):
        for channel, tag in [('preview', None), ('unsigned', 'v2.0.3'), ('release', 'v2.0.3')]:
            with patch.dict(os.environ, ORG_GRADLE_PROJECT_androidDelivery=channel):
                android.validate_channel(channel, '2.0.3', tag)
        for channel, tag, build in [
            ('unsigned', 'v2.0.3', 'preview'), ('preview', None, 'unsigned'),
            ('release', 'v2.0.4', ''), ('release', None, ''), ('labsRelease', 'v2.0.3', ''),
            ('labsDebug', None, ''), ('standardProfile', None, ''),
        ]:
            with self.subTest(channel=channel, tag=tag), self.assertRaises(ValueError), \
                    patch.dict(os.environ, ORG_GRADLE_PROJECT_androidDelivery=build):
                android.validate_channel(channel, '2.0.3', tag)
        self.assertEqual(android.SOURCE.name, 'app-standard-release.apk')
        self.assertEqual(Product('preview').package, 'com.skka.ai_chat.ci')
        self.assertEqual(Product('release').package, 'com.skka.ai_chat')
        for channel in ('labsDebug', 'labsRelease'):
            self.assertEqual(Product(channel).package, 'com.skka.ai_chat.labs')

    def test_wrong_or_missing_transfer_digest_cannot_reach_signer(self):
        with tempfile.TemporaryDirectory() as folder:
            source = Path(folder) / 'app-standard-release.apk'
            source.write_bytes(b'changed')
            for digest in ('', '0' * 64):
                with patch.object(android, 'SOURCE', source), \
                        patch.object(android, 'version', return_value=('1.2.3', '1')), \
                        patch.dict(os.environ, GITHUB_SHA='1' * 40, GITHUB_REF_NAME='v1.2.3',
                                   CANDIDATE_SHA256=digest), patch.object(android, 'sign') as sign:
                    with self.assertRaisesRegex(ValueError, 'candidate'):
                        android.package('release')
                    sign.assert_not_called()

    def test_unsigned_candidate_reports_exact_checked_bytes(self):
        with tempfile.TemporaryDirectory() as folder:
            output = Path(folder) / 'output'
            with patch.object(android, 'version', return_value=('1.2.3', '1')), \
                    patch.dict(os.environ, GITHUB_SHA='1' * 40, GITHUB_REF_NAME='v1.2.3',
                               ORG_GRADLE_PROJECT_androidDelivery='unsigned', GITHUB_OUTPUT=str(output)), \
                    patch.object(android, 'audit', return_value='c' * 64) as audit:
                android.package('unsigned')
            audit.assert_called_once_with(Product('standardRelease'), android.SOURCE)
            self.assertEqual(output.read_text(), f'sha256={"c" * 64}\napk={android.SOURCE}\n')

    def test_signing_worker_rechecks_download_and_signed_output_without_gradle(self):
        with tempfile.TemporaryDirectory() as folder:
            source = Path(folder) / 'app-standard-release.apk'
            source.write_bytes(b'unsigned')
            checksum = android.digest(source)
            with patch.object(android, 'SOURCE', source), \
                    patch.object(android, 'version', return_value=('1.2.3', '1')), \
                    patch.dict(os.environ, GITHUB_SHA='1' * 40, GITHUB_REF_NAME='v1.2.3',
                               CANDIDATE_SHA256=checksum), patch.object(android, 'sign') as sign, \
                    patch.object(android, 'build_tools', return_value=Path('sdk')), \
                    patch.object(android, 'audit', side_effect=[checksum, 'd' * 64]) as audit, \
                    patch.object(android, 'stage') as stage:
                android.package('release')
            apk = sign.call_args.args[2]
            self.assertEqual(audit.call_args_list[0].args, (Product('standardRelease'), source))
            self.assertEqual(audit.call_args_list[1].args, (Product('release'), apk))
            self.assertTrue(all(c.kwargs == {'source': False} for c in audit.call_args_list))
            self.assertEqual(stage.call_args.args[2], 'd' * 64)

    def test_unsigned_checks_reject_jar_and_apk_signing_blocks(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / 'app.apk'
            for name, data in [('META-INF/CERT.RSA', b'certificate'), ('asset', b'APK Sig Block 42')]:
                with ZipFile(path, 'w') as archive:
                    archive.writestr(name, data)
                with self.assertRaises(ValueError):
                    require_unsigned(path)
            with ZipFile(path, 'w') as archive:
                archive.writestr('asset', b'public')
            require_unsigned(path)

    def test_missing_release_secrets_do_not_fall_back_to_debug_signing(self):
        with patch.dict(os.environ, clear=True), self.assertRaisesRegex(ValueError, 'Missing'):
            android.sign('apksigner', 'unsigned.apk', 'output.apk')

    def test_android_audit_tools_do_not_change_when_runner_adds_an_sdk(self):
        with tempfile.TemporaryDirectory() as directory, patch.dict(os.environ, ANDROID_HOME=directory):
            root = Path(directory) / 'build-tools'
            for version in ('36.0.0', '37.0.0'):
                folder = root / version
                folder.mkdir(parents=True)
                for name in ('aapt', 'aapt2', 'apksigner'):
                    executable = folder / name
                    executable.touch(mode=0o755)
            expected = root / '36.0.0'
            self.assertEqual(build_tools(), expected)
            (expected / 'apksigner').unlink()
            with self.assertRaisesRegex(ValueError, 'Missing apksigner.*build-tools;36[.]0[.]0'):
                build_tools()

    def test_only_pinned_release_signer_is_accepted(self):
        digest = 'ab' * 32
        signer = f'Signer #1 certificate SHA-256 digest: {digest}\n'
        check_certificate(signer, ':'.join(['AB'] * 32))
        for report, expected in [
            (signer, ''), ('', digest), (signer, 'cd' * 32),
            (signer + signer.replace('#1', '#2'), digest),
            (signer + 'Signer #1 certificate DN: CN=Android Debug\n', digest),
        ]:
            with self.assertRaises(ValueError):
                check_certificate(report, expected)

    def test_checksum_matches_exact_download_name_and_bytes(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            source = root / 'input.apk'
            source.write_bytes(b'example')
            output = root / 'github-output'
            target = root / 'delivery'
            with patch.object(android, 'DESTINATION', target), \
                    patch.dict(os.environ, GITHUB_OUTPUT=str(output)):
                android.stage(source, 'sample', android.digest(source))
            apk = target / 'sample.apk'
            self.assertEqual(apk.read_bytes(), source.read_bytes())
            digest = hashlib.sha256(apk.read_bytes()).hexdigest()
            self.assertEqual((target / 'sample.apk.sha256').read_text(), f'{digest}  sample.apk\n')
            self.assertIn(f'apk={apk}\n', output.read_text())
