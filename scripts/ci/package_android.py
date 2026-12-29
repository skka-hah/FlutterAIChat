"""Validate a release-mode APK and stage just the APK and its checksum."""

import argparse
import base64
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

from android_policy import Product, version
from audit_android import audit, build_tools, digest


SOURCE = Product('standardRelease').path
DESTINATION = Path('build/distribution')


def validate_channel(channel, name, tag):
    """No Labs, profile or ad-hoc delivery paths are allowed."""
    if channel not in ('preview', 'unsigned', 'release'):
        raise ValueError('Unknown Android delivery channel')
    if channel != 'preview' and tag != 'v' + name:
        raise ValueError('Release tag must match the version in pubspec.yaml')
    if channel != 'release' and os.environ.get('ORG_GRADLE_PROJECT_androidDelivery') != channel:
        raise ValueError('Build and delivery channel do not match')


def sign(signer, source, destination):
    """Keep the keystore outside the workspace and passwords off the command line."""
    for name in ('ANDROID_KEYSTORE_BASE64', 'ANDROID_KEY_ALIAS', 'ANDROID_STORE_PASSWORD',
                 'ANDROID_KEY_PASSWORD', 'ANDROID_CERT_SHA256'):
        if not os.environ.get(name):
            raise ValueError(f'Missing Android release setting {name}')
    with tempfile.TemporaryDirectory() as temp:
        store = Path(temp) / 'release.keystore'
        store.write_bytes(base64.b64decode(os.environ['ANDROID_KEYSTORE_BASE64'], validate=True))
        subprocess.run([
            signer, 'sign', '--ks', store, '--ks-key-alias', os.environ['ANDROID_KEY_ALIAS'],
            '--ks-pass', 'env:ANDROID_STORE_PASSWORD', '--key-pass', 'env:ANDROID_KEY_PASSWORD',
            '--out', destination, source,
        ], check=True)


def stage(apk, name, expected):
    """Use the exact same basename in the checksum, download and job outputs."""
    DESTINATION.mkdir(parents=True, exist_ok=True)
    target = DESTINATION / (name + '.apk')
    shutil.copyfile(apk, target)
    checksum = digest(target)
    if checksum != expected:
        raise ValueError('Staged APK changed after inspection')
    target.with_suffix('.apk.sha256').write_text(f'{checksum}  {target.name}\n')
    if 'GITHUB_OUTPUT' in os.environ:
        with open(os.environ['GITHUB_OUTPUT'], 'a') as output:
            print(f'name={name}\napk={target}\nsha256={checksum}', file=output)
    print(f'{target.name}  SHA-256 {checksum}')


def package(channel):
    """Only Standard Release may cross the signing and upload boundaries."""
    name, code = version()
    validate_channel(channel, name, os.environ.get('GITHUB_REF_NAME'))
    sha = os.environ['GITHUB_SHA']
    if not re.fullmatch('[0-9a-f]{40}', sha):
        raise ValueError('Missing commit identity')
    product = Product('preview' if channel == 'preview' else 'standardRelease')
    target = f'FlutterAIChat-{name}+{code}-{sha[:12]}-{channel}'
    if channel == 'release':
        expected = os.environ.get('CANDIDATE_SHA256')
        if not expected or digest(SOURCE) != expected:
            raise ValueError('Downloaded APK differs from the checked candidate')
        if audit(product, SOURCE, source=False) != expected:
            raise ValueError('Checked APK changed before signing')
        with tempfile.TemporaryDirectory() as temp:
            apk = Path(temp) / 'signed.apk'
            sign(build_tools() / 'apksigner', SOURCE, apk)
            signed = audit(Product('release'), apk, source=False)
            stage(apk, target, signed)
        return
    checked = audit(product, SOURCE)
    if channel == 'preview':
        stage(SOURCE, target, checked)
    elif 'GITHUB_OUTPUT' in os.environ:
        with open(os.environ['GITHUB_OUTPUT'], 'a') as output:
            print(f'sha256={checked}\napk={SOURCE}', file=output)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('channel', choices=('preview', 'unsigned', 'release'))
    package(parser.parse_args().channel)
