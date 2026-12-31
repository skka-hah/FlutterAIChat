"""Offline tests for standardized artifact naming, checksums and manifests."""

import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import artifact_manifest as am


class ArtifactManifestTests(unittest.TestCase):
    def test_standardized_basenames_include_platform_channel_arch_and_short_sha(self):
        sha = 'a1b2c3d4e5f6' + '0' * 28
        self.assertEqual(
            am.artifact_basename('1.2.3', '45', 'android', 'preview', sha, arch='arm64-v8a'),
            'FlutterAIChat-1.2.3+45-android-preview-arm64-v8a-a1b2c3d4e5f6',
        )
        self.assertEqual(
            am.artifact_basename('1.2.3', '45', 'web', 'release', sha),
            'FlutterAIChat-1.2.3+45-web-release-a1b2c3d4e5f6',
        )

    def test_checksums_and_manifest_use_basenames_only(self):
        sha = 'b' * 40
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            apk = root / 'FlutterAIChat-1.0.0+1-android-preview-arm64-v8a-bbbbbbbbbbbb.apk'
            apk.write_bytes(b'fake-apk-bytes')
            digest = am.sha256_file(apk)

            sums = am.write_checksums(root, [apk], per_file_sha256=True)
            self.assertEqual(sums.read_text(), f'{digest}  {apk.name}\n')
            self.assertEqual(Path(f'{apk}.sha256').read_text(), f'{digest}  {apk.name}\n')

            manifest_path = am.write_manifest(
                root,
                product='standard',
                platform='android',
                channel='preview',
                version_name='1.0.0',
                build_code='1',
                commit_sha=sha,
                artifacts=[{
                    'name': apk.name,
                    'kind': 'apk',
                    'arch': 'arm64-v8a',
                    'sizeBytes': apk.stat().st_size,
                    'sha256': digest,
                }],
                audit={'package': 'com.skka.ai_chat.ci'},
            )
            data = json.loads(manifest_path.read_text())
            self.assertEqual(data['schemaVersion'], 1)
            self.assertEqual(data['platform'], 'android')
            self.assertEqual(data['artifacts'][0]['name'], apk.name)
            self.assertEqual(data['artifacts'][0]['sha256'], digest)
            self.assertNotIn(str(root), manifest_path.read_text())

    def test_resolve_commit_rejects_invalid_github_sha(self):
        with patch.dict(os.environ, GITHUB_SHA='not-a-sha'):
            with self.assertRaises(ValueError):
                am.resolve_commit()
