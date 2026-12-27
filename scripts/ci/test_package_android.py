"""Exercise Android delivery guards without a keystore or SDK."""

import hashlib
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
from zipfile import ZipFile

import package_android as android


class AndroidDeliveryTests(unittest.TestCase):
    def test_only_public_configuration_is_distributable(self):
        with tempfile.TemporaryDirectory() as directory:
            apk = Path(directory) / 'app.apk'
            for name in ('local_defaults.example.json', 'local_defaults.json',
                         'other.json', 'subfolder/credentials.json'):
                with self.subTest(name=name), ZipFile(apk, 'w') as archive:
                    archive.writestr(android.CONFIG + name, '{}')
                if name == 'local_defaults.example.json':
                    android.check_assets(apk)
                else:
                    with self.assertRaises(ValueError):
                        android.check_assets(apk)

    def test_separate_packages_and_matching_tag(self):
        manifest = "package: name='com.example.ai_chat' versionCode='17' versionName='2.0.3'"
        preview = manifest.replace('ai_chat', 'ai_chat.ci')
        android.check_manifest(preview, '2.0.3', '17', False, None)
        android.check_manifest(manifest, '2.0.3', '17', True, 'v2.0.3')
        for badging, release, tag in [
            (manifest, False, None), (preview, True, 'v2.0.3'),
            (manifest, True, 'v2.0.4'), (manifest, True, None),
            (manifest.replace('17', '16'), True, 'v2.0.3'),
            (preview + '\napplication-debuggable\n', False, None),
        ]:
            with self.subTest(badging=badging, tag=tag), self.assertRaises(ValueError):
                android.check_manifest(badging, '2.0.3', '17', release, tag)

    def test_missing_release_secrets_do_not_fall_back_to_debug_signing(self):
        with patch.dict(os.environ, clear=True), self.assertRaisesRegex(ValueError, 'Missing'):
            android.sign('apksigner', 'unsigned.apk', 'output.apk')

    def test_only_pinned_release_signer_is_accepted(self):
        digest = 'ab' * 32
        signer = f'Signer #1 certificate SHA-256 digest: {digest}\n'
        android.check_certificate(signer, ':'.join(['AB'] * 32))
        for report, expected in [
            (signer, ''), ('', digest), (signer, 'cd' * 32),
            (signer + signer.replace('#1', '#2'), digest),
            (signer + 'Signer #1 certificate DN: CN=Android Debug\n', digest),
        ]:
            with self.assertRaises(ValueError):
                android.check_certificate(report, expected)

    def test_checksum_matches_exact_download_name_and_bytes(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            source = root / 'input.apk'
            source.write_bytes(b'example')
            output = root / 'github-output'
            target = root / 'delivery'
            with patch.object(android, 'DESTINATION', target), \
                    patch.dict(os.environ, GITHUB_OUTPUT=str(output)):
                android.stage(source, 'sample')
            apk = target / 'sample.apk'
            self.assertEqual(apk.read_bytes(), source.read_bytes())
            digest = hashlib.sha256(apk.read_bytes()).hexdigest()
            self.assertEqual((target / 'sample.apk.sha256').read_text(), f'{digest}  sample.apk\n')
            self.assertIn(f'apk={apk}\n', output.read_text())
