"""Validate a release-mode APK and stage just the APK and its checksum."""

import argparse
import base64
import hashlib
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
from zipfile import ZipFile


APP_ID = 'com.example.ai_chat'
SOURCE = Path('build/app/outputs/flutter-apk/app-release.apk')
DESTINATION = Path('build/distribution')
CONFIG = 'assets/flutter_assets/config/'


def check_assets(apk):
    """The Flutter asset directory can include ignored, machine-local settings."""
    with ZipFile(apk) as archive:
        for entry in archive.namelist():
            if entry.startswith(CONFIG) and entry != CONFIG + 'local_defaults.example.json':
                raise ValueError('Unexpected configuration in APK')
            if Path(entry).name.lower() in {'key.properties', 'local_defaults.json', '.env'} \
                    or entry.lower().endswith(('.jks', '.keystore', '.p12')):
                raise ValueError('Private configuration or signing material in APK')


def check_manifest(badging, version, code, release, tag):
    """Check the compiled Android metadata against the requested channel."""
    app_id = APP_ID if release else APP_ID + '.ci'
    expected = f"package: name='{app_id}' versionCode='{code}' versionName='{version}'"
    if not badging.startswith(expected) or 'application-debuggable' in badging.splitlines():
        raise ValueError('Unexpected Android package, version or debug flag')
    if release and tag != 'v' + version:
        raise ValueError('Release tag must match the version in pubspec.yaml')


def check_certificate(report, fingerprint):
    """Require exactly one pinned non-debug signing certificate for releases."""
    expected = fingerprint.lower().replace(':', '').strip()
    actual = re.findall(r'^Signer #\d+ certificate SHA-256 digest: ([a-f0-9]+)$', report, re.M)
    if not re.fullmatch(r'[a-f0-9]{64}', expected) or actual != [expected]:
        raise ValueError('Unexpected Android signing certificate')
    if 'cn=android debug' in report.lower():
        raise ValueError('Refusing an Android debug certificate for release')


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


def stage(apk, name):
    """Use the exact same basename in the checksum, download and job outputs."""
    DESTINATION.mkdir(parents=True, exist_ok=True)
    target = DESTINATION / (name + '.apk')
    shutil.copyfile(apk, target)
    digest = hashlib.sha256(target.read_bytes()).hexdigest()
    target.with_suffix('.apk.sha256').write_text(f'{digest}  {target.name}\n')
    if 'GITHUB_OUTPUT' in os.environ:
        with open(os.environ['GITHUB_OUTPUT'], 'a') as output:
            print(f'name={name}\napk={target}\nsha256={digest}', file=output)
    print(f'{target.name}  SHA-256 {digest}')


def package(channel):
    release = channel != 'preview'
    match = re.search(
        r'^version:\s*(\d+\.\d+\.\d+)\+(\d+)\s*$', Path('pubspec.yaml').read_text(), re.M
    )
    if not match:
        raise ValueError('Expected version X.Y.Z+build in pubspec.yaml')
    version, code = match.groups()
    sha = os.environ['GITHUB_SHA']
    if not re.fullmatch('[0-9a-f]{40}', sha):
        raise ValueError('Missing commit identity')
    sdk = Path(os.environ['ANDROID_HOME']) / 'build-tools'
    tools = max((d for d in sdk.iterdir() if re.fullmatch(r'\d+\.\d+\.\d+', d.name)),
                key=lambda d: tuple(map(int, d.name.split('.'))))
    signer = tools / 'apksigner'
    check_assets(SOURCE)
    badging = subprocess.check_output([tools / 'aapt', 'dump', 'badging', SOURCE], text=True)
    check_manifest(badging, version, code, release, os.environ.get('GITHUB_REF_NAME'))
    if channel == 'unsigned':
        return
    with tempfile.TemporaryDirectory() as temp:
        apk = SOURCE
        if release:
            apk = Path(temp) / 'signed.apk'
            sign(signer, SOURCE, apk)
        report = subprocess.check_output([signer, 'verify', '--print-certs', apk], text=True)
        if release:
            check_certificate(report, os.environ['ANDROID_CERT_SHA256'])
        stage(apk, f'FlutterAIChat-{version}+{code}-{sha[:12]}-{channel}')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('channel', choices=('preview', 'unsigned', 'release'))
    package(parser.parse_args().channel)
