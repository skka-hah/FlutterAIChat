"""Exercise Android delivery guards without a keystore or SDK."""

import hashlib
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
from zipfile import ZipFile

from android_policy import FLUTTER, Product, check_names
from audit_android import build_tools, check_certificate, check_jar_certificate, require_unsigned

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
            root = Path(folder)
            source = root / 'app-standard-release.apk'
            source.write_bytes(b'unsigned')
            checksum = android.digest(source)
            dist = root / 'distribution'
            def fake_sign(_signer, _src, dest):
                Path(dest).write_bytes(b'signed')
            signed_digest = hashlib.sha256(b'signed').hexdigest()
            with patch.object(android, 'SOURCE', source), \
                    patch.object(android, 'DESTINATION', dist), \
                    patch.object(android, 'version', return_value=('1.2.3', '1')), \
                    patch.dict(os.environ, GITHUB_SHA='1' * 40, GITHUB_REF_NAME='v1.2.3',
                               CANDIDATE_SHA256=checksum), \
                    patch.object(android, 'sign', side_effect=fake_sign) as sign, \
                    patch.object(android, 'build_tools', return_value=Path('sdk')), \
                    patch.object(android, 'audit', side_effect=[checksum, signed_digest]) as audit:
                android.package('release')
            apk = sign.call_args.args[2]
            self.assertEqual(audit.call_args_list[0].args, (Product('standardRelease'), source))
            self.assertEqual(audit.call_args_list[1].args, (Product('release'), apk))
            self.assertTrue(all(c.kwargs.get('source') is False for c in audit.call_args_list))
            out_dir = dist / f'FlutterAIChat-1.2.3+1-standard-release-{"1" * 12}'
            expected_apk = out_dir / f'FlutterAIChat-1.2.3+1-android-release-universal-{"1" * 12}.apk'
            self.assertTrue(expected_apk.is_file())
            self.assertEqual((out_dir / 'SHA256SUMS.txt').read_text(),
                             f'{signed_digest}  {expected_apk.name}\n')
            self.assertTrue((out_dir / 'build-manifest.json').is_file())

    def test_release_can_bundle_signed_arm64_aab_and_verified_web_archive(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            uni = root / 'universal.apk'
            arm64 = root / 'arm64.apk'
            aab = root / 'app.aab'
            web = root / 'web.tar.gz'
            uni.write_bytes(b'uni-unsigned')
            arm64.write_bytes(b'arm64-unsigned')
            with ZipFile(aab, 'w') as archive:
                archive.writestr('base/manifest/AndroidManifest.xml', b'manifest')
            web.write_bytes(b'web-archive')
            uni_sha = android.digest(uni)
            arm64_sha = android.digest(arm64)
            aab_sha = android.digest(aab)
            web_sha = android.digest(web)
            dist = root / 'distribution'

            def fake_sign(_signer, src, dest):
                Path(dest).write_bytes(Path(src).read_bytes() + b'-signed')

            def fake_sign_bundle(src, dest):
                Path(dest).write_bytes(Path(src).read_bytes() + b'-signed')
                return 'ab' * 32

            signed_uni_sha = hashlib.sha256(b'uni-unsigned-signed').hexdigest()
            signed_arm64_sha = hashlib.sha256(b'arm64-unsigned-signed').hexdigest()
            with patch.object(android, 'DESTINATION', dist), \
                    patch.object(android, 'version', return_value=('1.2.3', '4')), \
                    patch.dict(os.environ, GITHUB_SHA='a' * 40, GITHUB_REF_NAME='v1.2.3',
                               CANDIDATE_SHA256=uni_sha, CANDIDATE_ARM64_SHA256=arm64_sha,
                               CANDIDATE_AAB_SHA256=aab_sha, CANDIDATE_WEB_SHA256=web_sha), \
                    patch.object(android, 'sign', side_effect=fake_sign), \
                    patch.object(android, 'sign_bundle', side_effect=fake_sign_bundle), \
                    patch.object(android, 'build_tools', return_value=Path('sdk')), \
                    patch.object(android, 'audit', side_effect=[
                        uni_sha, signed_uni_sha, arm64_sha, signed_arm64_sha,
                    ]):
                android.package(
                    'release',
                    apk_path=uni,
                    arm64_apk_path=arm64,
                    aab_path=aab,
                    web_archive_path=web,
                )
            out_dir = dist / f'FlutterAIChat-1.2.3+4-standard-release-{"a" * 12}'
            sums = (out_dir / 'SHA256SUMS.txt').read_text().splitlines()
            self.assertEqual(len(sums), 4)
            import json
            manifest = json.loads((out_dir / 'build-manifest.json').read_text())
            self.assertEqual(manifest['platform'], 'multi')
            self.assertEqual([a['kind'] for a in manifest['artifacts']],
                             ['apk', 'apk', 'aab', 'web-archive'])

    def test_preview_packages_arm64_with_checksums_and_manifest(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            source = root / 'app-standard-release.apk'
            source.write_bytes(b'preview-arm64')
            digest = android.digest(source)
            dist = root / 'distribution'
            output = root / 'github-output'
            with patch.object(android, 'SOURCE', source), \
                    patch.object(android, 'DESTINATION', dist), \
                    patch.object(android, 'version', return_value=('1.2.3', '7')), \
                    patch.dict(os.environ, GITHUB_SHA='c' * 40,
                               ORG_GRADLE_PROJECT_androidDelivery='preview',
                               GITHUB_OUTPUT=str(output)), \
                    patch.object(android, 'audit', return_value=digest) as audit:
                android.package('preview', arch='arm64-v8a')
            self.assertEqual(audit.call_args.kwargs['expected_abis'], {'arm64-v8a'})
            expected_name = f'FlutterAIChat-1.2.3+7-android-preview-arm64-v8a-{"c" * 12}'
            out_dir = dist / expected_name
            self.assertTrue((out_dir / f'{expected_name}.apk').is_file())
            self.assertTrue((out_dir / 'SHA256SUMS.txt').is_file())
            self.assertTrue((out_dir / 'build-manifest.json').is_file())
            self.assertIn(f'name={expected_name}\n', output.read_text())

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

        colon_digest = ':'.join(['AB'] * 32)
        jar_report = f'Owner: CN=Release\nCertificate fingerprints:\n\t SHA256: {colon_digest}\n'
        self.assertEqual(check_jar_certificate(jar_report, digest), digest)
        for report, expected in [
            (jar_report, 'cd' * 32),
            (jar_report + f'\t SHA256: {colon_digest}\n', digest),
            (jar_report.replace('CN=Release', 'CN=Android Debug'), digest),
        ]:
            with self.assertRaises(ValueError):
                check_jar_certificate(report, expected)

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
