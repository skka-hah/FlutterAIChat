"""Validate release-mode Android artifacts and stage standardized bundles with manifests."""

import argparse
import base64
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

from android_policy import Product, version
from artifact_manifest import artifact_basename, write_checksums, write_manifest
from audit_android import audit, build_tools, check_jar_certificate, digest, require_unsigned


SOURCE = Product('standardRelease').path
BUNDLE_SOURCE = Product('standardBundle').path
DESTINATION = Path('build/distribution')
CANDIDATE_DIR = Path('build/ci/unsigned-candidates')
SUPPORTED_ARCHES = ('universal', 'arm64-v8a')


def validate_channel(channel, name, tag):
    """No Labs, profile or ad-hoc delivery paths are allowed."""
    if channel not in ('preview', 'unsigned', 'release'):
        raise ValueError('Unknown Android delivery channel')
    if channel != 'preview' and tag != 'v' + name:
        raise ValueError('Release tag must match the version in pubspec.yaml')
    if channel != 'release' and os.environ.get('ORG_GRADLE_PROJECT_androidDelivery') != channel:
        raise ValueError('Build and delivery channel do not match')


def _require_signing_env():
    for name in ('ANDROID_KEYSTORE_BASE64', 'ANDROID_KEY_ALIAS', 'ANDROID_STORE_PASSWORD',
                 'ANDROID_KEY_PASSWORD', 'ANDROID_CERT_SHA256'):
        if not os.environ.get(name):
            raise ValueError(f'Missing Android release setting {name}')


def _jdk_tool(name):
    return Path(os.environ['JAVA_HOME']) / 'bin' / name if 'JAVA_HOME' in os.environ else name


def sign(signer, source, destination):
    """Keep the keystore outside the workspace and passwords off the command line."""
    _require_signing_env()
    with tempfile.TemporaryDirectory() as temp:
        store = Path(temp) / 'release.keystore'
        store.write_bytes(base64.b64decode(os.environ['ANDROID_KEYSTORE_BASE64'], validate=True))
        subprocess.run([
            signer, 'sign', '--ks', store, '--ks-key-alias', os.environ['ANDROID_KEY_ALIAS'],
            '--ks-pass', 'env:ANDROID_STORE_PASSWORD', '--key-pass', 'env:ANDROID_KEY_PASSWORD',
            '--out', destination, source,
        ], check=True)


def sign_bundle(source, destination):
    """Sign an AAB with jarsigner and verify its signature against the pinned release certificate."""
    _require_signing_env()
    jarsigner = _jdk_tool('jarsigner')
    keytool = _jdk_tool('keytool')
    with tempfile.TemporaryDirectory() as temp:
        store = Path(temp) / 'release.keystore'
        store.write_bytes(base64.b64decode(os.environ['ANDROID_KEYSTORE_BASE64'], validate=True))
        subprocess.run([
            jarsigner, '-keystore', store,
            '-storepass:env', 'ANDROID_STORE_PASSWORD',
            '-keypass:env', 'ANDROID_KEY_PASSWORD',
            '-signedjar', destination, source, os.environ['ANDROID_KEY_ALIAS'],
        ], check=True)
    verify = subprocess.run([jarsigner, '-verify', '-strict', destination], capture_output=True, text=True)
    if verify.returncode != 0:
        raise ValueError('Signed Android bundle failed jarsigner verification')
    cert_report = subprocess.check_output([keytool, '-printcert', '-jarfile', destination], text=True)
    return check_jar_certificate(cert_report, os.environ['ANDROID_CERT_SHA256'])


def _write_github_output(entries):
    if 'GITHUB_OUTPUT' in os.environ:
        with open(os.environ['GITHUB_OUTPUT'], 'a', encoding='utf8') as output:
            for key, value in entries.items():
                print(f'{key}={value}', file=output)


def _sanitized_audit_summary(report_path):
    if not report_path.is_file():
        return None
    raw = json.loads(report_path.read_text(encoding='utf8'))
    return {
        key: raw[key]
        for key in ('variant', 'package', 'certificate', 'abis', 'plugins',
                    'permissions', 'dexCount', 'buildTools')
        if key in raw
    }


def stage(apk, name, expected, *, directory=None):
    """Use the exact same basename in the checksum, download and job outputs."""
    target_dir = Path(directory) if directory else DESTINATION
    target_dir.mkdir(parents=True, exist_ok=True)
    target = target_dir / (name + '.apk')
    shutil.copyfile(apk, target)
    checksum = digest(target)
    if checksum != expected:
        raise ValueError('Staged APK changed after inspection')
    target.with_suffix('.apk.sha256').write_text(f'{checksum}  {target.name}\n', encoding='utf8')
    _write_github_output({'name': name, 'apk': target, 'sha256': checksum})
    print(f'{target.name}  SHA-256 {checksum}')
    return target


def _prepare_clean_dir(directory):
    if directory.exists():
        shutil.rmtree(directory)
    directory.mkdir(parents=True, exist_ok=True)
    return directory


def package(channel, *, arch='universal', apk_path=None, arm64_apk_path=None,
            aab_path=None, web_archive_path=None):
    """Only Standard Release may cross the signing and upload boundaries."""
    if arch not in SUPPORTED_ARCHES:
        raise ValueError(f'Unsupported Android arch: {arch}')
    name, code = version()
    validate_channel(channel, name, os.environ.get('GITHUB_REF_NAME'))
    sha = os.environ['GITHUB_SHA']
    if not re.fullmatch('[0-9a-f]{40}', sha):
        raise ValueError('Missing commit identity')

    apk_source = Path(apk_path) if apk_path else SOURCE
    expected_abis = {'arm64-v8a'} if arch == 'arm64-v8a' else None

    if channel == 'preview':
        product = Product('preview')
        report_path = Path('build/ci') / f'android-preview-{arch}.json'
        checked = audit(product, apk_source, expected_abis=expected_abis, report_out=report_path)
        basename = artifact_basename(name, code, 'android', 'preview', sha, arch=arch)
        out_dir = _prepare_clean_dir(DESTINATION / basename)
        staged = stage(apk_source, basename, checked, directory=out_dir)
        checksums = write_checksums(out_dir, [staged], per_file_sha256=True)
        manifest = write_manifest(
            out_dir,
            product='standard',
            platform='android',
            channel='preview',
            version_name=name,
            build_code=code,
            commit_sha=sha,
            artifacts=[{
                'name': staged.name,
                'kind': 'apk',
                'arch': arch,
                'sizeBytes': staged.stat().st_size,
                'sha256': checked,
            }],
            audit=_sanitized_audit_summary(report_path),
        )
        _write_github_output({
            'dir': out_dir,
            'checksums': checksums,
            'manifest': manifest,
        })
        return

    if channel == 'unsigned':
        product = Product('standardRelease')
        checked = audit(product, apk_source)
        outputs = {'sha256': checked, 'apk': apk_source}
        if arm64_apk_path or aab_path:
            out_dir = _prepare_clean_dir(CANDIDATE_DIR)
            uni_dest = out_dir / 'app-standard-release-universal.apk'
            shutil.copyfile(apk_source, uni_dest)
            if digest(uni_dest) != checked:
                raise ValueError('Universal candidate changed while staging')
            outputs['apk'] = uni_dest
            outputs['dir'] = out_dir
            if arm64_apk_path:
                arm64_source = Path(arm64_apk_path)
                arm64_checked = audit(
                    product, arm64_source, expected_abis={'arm64-v8a'},
                    report_out=Path('build/ci/android-standardRelease-arm64.json'),
                )
                arm64_dest = out_dir / 'app-standard-release-arm64-v8a.apk'
                shutil.copyfile(arm64_source, arm64_dest)
                if digest(arm64_dest) != arm64_checked:
                    raise ValueError('arm64-v8a candidate changed while staging')
                outputs['arm64_sha256'] = arm64_checked
                outputs['arm64_apk'] = arm64_dest
            if aab_path:
                aab_source = Path(aab_path)
                aab_checked = audit(Product('standardBundle'), aab_source)
                aab_dest = out_dir / 'app-standard-release.aab'
                shutil.copyfile(aab_source, aab_dest)
                if digest(aab_dest) != aab_checked:
                    raise ValueError('AAB candidate changed while staging')
                outputs['aab_sha256'] = aab_checked
                outputs['aab'] = aab_dest
        _write_github_output(outputs)
        return

    # channel == 'release'
    expected = os.environ.get('CANDIDATE_SHA256')
    if not expected or digest(apk_source) != expected:
        raise ValueError('Downloaded APK differs from the checked candidate')
    product = Product('standardRelease')
    if audit(product, apk_source, source=False) != expected:
        raise ValueError('Checked APK changed before signing')

    release_dir_name = artifact_basename(name, code, 'standard', 'release', sha)
    out_dir = _prepare_clean_dir(DESTINATION / release_dir_name)
    staged_files = []
    manifest_artifacts = []
    outputs = {'dir': out_dir}
    signer_tool = build_tools() / 'apksigner'

    with tempfile.TemporaryDirectory() as temp:
        signed_uni = Path(temp) / 'signed-universal.apk'
        sign(signer_tool, apk_source, signed_uni)
        uni_report = Path('build/ci/android-release-universal.json')
        signed_uni_sha = audit(Product('release'), signed_uni, source=False, report_out=uni_report)
        uni_name = artifact_basename(name, code, 'android', 'release', sha, arch='universal')
        staged_uni = stage(signed_uni, uni_name, signed_uni_sha, directory=out_dir)
        staged_files.append(staged_uni)
        manifest_artifacts.append({
            'name': staged_uni.name,
            'kind': 'apk',
            'arch': 'universal',
            'sizeBytes': staged_uni.stat().st_size,
            'sha256': signed_uni_sha,
        })
        outputs['apk'] = staged_uni
        outputs['sha256'] = signed_uni_sha

        if arm64_apk_path:
            arm64_source = Path(arm64_apk_path)
            expected_arm64 = os.environ.get('CANDIDATE_ARM64_SHA256')
            if not expected_arm64 or digest(arm64_source) != expected_arm64:
                raise ValueError('Downloaded arm64-v8a APK differs from the checked candidate')
            if audit(product, arm64_source, source=False, expected_abis={'arm64-v8a'}) != expected_arm64:
                raise ValueError('Checked arm64-v8a APK changed before signing')
            signed_arm64 = Path(temp) / 'signed-arm64.apk'
            sign(signer_tool, arm64_source, signed_arm64)
            signed_arm64_sha = audit(
                Product('release'), signed_arm64, source=False, expected_abis={'arm64-v8a'},
                report_out=Path('build/ci/android-release-arm64.json'),
            )
            arm64_name = artifact_basename(name, code, 'android', 'release', sha, arch='arm64-v8a')
            staged_arm64 = out_dir / (arm64_name + '.apk')
            shutil.copyfile(signed_arm64, staged_arm64)
            if digest(staged_arm64) != signed_arm64_sha:
                raise ValueError('Staged arm64-v8a APK changed after inspection')
            staged_files.append(staged_arm64)
            manifest_artifacts.append({
                'name': staged_arm64.name,
                'kind': 'apk',
                'arch': 'arm64-v8a',
                'sizeBytes': staged_arm64.stat().st_size,
                'sha256': signed_arm64_sha,
            })
            outputs['arm64_apk'] = staged_arm64
            outputs['arm64_sha256'] = signed_arm64_sha

        if aab_path:
            aab_source = Path(aab_path)
            expected_aab = os.environ.get('CANDIDATE_AAB_SHA256')
            if not expected_aab or digest(aab_source) != expected_aab:
                raise ValueError('Downloaded AAB differs from the checked candidate')
            require_unsigned(aab_source)
            signed_aab = Path(temp) / 'signed.aab'
            bundle_cert = sign_bundle(aab_source, signed_aab)
            signed_aab_sha = digest(signed_aab)
            aab_name = artifact_basename(name, code, 'android', 'release', sha) + '.aab'
            staged_aab = out_dir / aab_name
            shutil.copyfile(signed_aab, staged_aab)
            if digest(staged_aab) != signed_aab_sha:
                raise ValueError('Staged AAB changed after signing')
            staged_files.append(staged_aab)
            manifest_artifacts.append({
                'name': staged_aab.name,
                'kind': 'aab',
                'arch': 'universal',
                'sizeBytes': staged_aab.stat().st_size,
                'sha256': signed_aab_sha,
                'certificate': bundle_cert,
            })
            outputs['aab'] = staged_aab
            outputs['aab_sha256'] = signed_aab_sha

        if web_archive_path:
            web_source = Path(web_archive_path)
            expected_web = os.environ.get('CANDIDATE_WEB_SHA256')
            if not expected_web or digest(web_source) != expected_web:
                raise ValueError('Downloaded Web archive differs from the checked candidate')
            web_name = artifact_basename(name, code, 'web', 'release', sha) + '.tar.gz'
            staged_web = out_dir / web_name
            shutil.copyfile(web_source, staged_web)
            if digest(staged_web) != expected_web:
                raise ValueError('Staged Web archive changed after verification')
            staged_files.append(staged_web)
            manifest_artifacts.append({
                'name': staged_web.name,
                'kind': 'web-archive',
                'platform': 'web',
                'sizeBytes': staged_web.stat().st_size,
                'sha256': expected_web,
            })
            outputs['web_archive'] = staged_web
            outputs['web_sha256'] = expected_web

    checksums = write_checksums(out_dir, staged_files, per_file_sha256=False)
    manifest = write_manifest(
        out_dir,
        product='standard',
        platform='multi' if web_archive_path else 'android',
        channel='release',
        version_name=name,
        build_code=code,
        commit_sha=sha,
        artifacts=manifest_artifacts,
        audit=_sanitized_audit_summary(uni_report),
    )
    outputs['checksums'] = checksums
    outputs['manifest'] = manifest
    _write_github_output(outputs)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('channel', choices=('preview', 'unsigned', 'release'))
    parser.add_argument('--arch', choices=SUPPORTED_ARCHES, default='universal',
                        help='Preview APK ABI layout')
    parser.add_argument('--apk', dest='apk_path', default=None,
                        help='Override source universal/preview APK path')
    parser.add_argument('--arm64-apk', dest='arm64_apk_path', default=None,
                        help='Optional arm64-v8a APK candidate path')
    parser.add_argument('--aab', dest='aab_path', default=None,
                        help='Optional Standard AAB candidate path')
    parser.add_argument('--web-archive', dest='web_archive_path', default=None,
                        help='Optional verified Web release tar.gz to bundle into release')
    args = parser.parse_args()
    package(
        args.channel,
        arch=args.arch,
        apk_path=args.apk_path,
        arm64_apk_path=args.arm64_apk_path,
        aab_path=args.aab_path,
        web_archive_path=args.web_archive_path,
    )
