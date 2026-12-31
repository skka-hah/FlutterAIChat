"""Keep declared Flutter release assets aligned across pubspec and all platform audits."""

import json
from pathlib import Path
import re
import subprocess
import unittest

import android_policy
import ios_release

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]


def declared_pubspec_assets(text):
    """Extract flutter.assets entries from pubspec.yaml without external YAML deps."""
    lines = text.splitlines()
    in_flutter = False
    in_assets = False
    assets = []
    for line in lines:
        if not line.strip() or line.lstrip().startswith('#'):
            continue
        if not line.startswith(' '):
            in_flutter = line.strip() == 'flutter:'
            in_assets = False
            continue
        if not in_flutter:
            continue
        if re.match(r'^  [a-zA-Z0-9_-]+:', line):
            in_assets = line.strip() == 'assets:'
            continue
        if in_assets:
            match = re.match(r'^    -\s+(.+?)\s*$', line)
            if match:
                assets.append(match.group(1))
    return assets


class ReleaseAssetInventoryTests(unittest.TestCase):
    def test_release_assets_match_pubspec_and_tracked_files(self):
        policy = json.loads((HERE / 'release_assets.json').read_text())
        expected = [
            policy['exampleDefaults'],
            policy['fontLicense'],
            *policy['assistantAssets'],
            *policy['mobileApplicationAssets'],
        ]
        self.assertEqual(len(expected), len(set(expected)), 'Duplicate entries in release_assets.json')

        declared = declared_pubspec_assets((ROOT / 'pubspec.yaml').read_text())
        self.assertEqual(set(declared), set(expected), 'pubspec.yaml flutter.assets drifted from release_assets.json')

        tracked = {
            item.decode('utf-8')
            for item in subprocess.check_output(['git', 'ls-files', '-z'], cwd=ROOT).split(b'\0')
            if item
        }
        for asset in expected:
            with self.subTest(asset=asset):
                self.assertTrue((ROOT / asset).is_file(), f'Missing asset on disk: {asset}')
                self.assertIn(asset, tracked, f'Release asset is not tracked by git: {asset}')

    def test_android_and_ios_audits_consume_shared_release_assets(self):
        policy = json.loads((HERE / 'release_assets.json').read_text())
        expected_mobile = {
            policy['exampleDefaults'],
            policy['fontLicense'],
            *policy['assistantAssets'],
            *policy['mobileApplicationAssets'],
        }
        self.assertEqual(set(android_policy.REQUIRED_FLUTTER_ASSETS), expected_mobile)
        self.assertTrue(expected_mobile <= set(android_policy.POLICY['flutterAssets']))
        self.assertEqual(
            {ios_release.EXAMPLE, ios_release.FONT_LICENSE,
             *ios_release.ASSISTANT_ASSETS, *ios_release.APPLICATION_ASSETS},
            expected_mobile,
        )
