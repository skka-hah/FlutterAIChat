"""Verify a selected product's build evidence and APK or app bundle."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
from zipfile import ZipFile

from android_policy import (HERE, POLICY, TARGETS, Product, check_contents, check_manifest,
                            check_names, version, xmltree)


def digest(path):
    """Return the digest of the exact archive, independent of the GitHub artifact wrapper."""
    h = hashlib.sha256()
    with path.open('rb') as data:
        for chunk in iter(lambda: data.read(1024 * 1024), b''):
            h.update(chunk)
    return h.hexdigest()


def build_tools():
    """Use the reviewed aapt and apksigner versions for every delivery channel."""
    version = POLICY['buildTools']
    tools = Path(os.environ['ANDROID_HOME']) / 'build-tools' / version
    for name in ('aapt', 'aapt2', 'apksigner'):
        executable = tools / name
        if not executable.is_file() or not os.access(executable, os.X_OK):
            raise ValueError(f'Missing {name}. Install Android SDK build-tools;{version}')
    return tools


def check_certificate(report, fingerprint):
    """Require exactly one pinned non-debug signing certificate for releases."""
    expected = fingerprint.lower().replace(':', '').strip()
    actual = re.findall(r'^Signer #\d+ certificate SHA-256 digest: ([a-f0-9]+)$', report, re.M)
    if not re.fullmatch(r'[a-f0-9]{64}', expected) or actual != [expected]:
        raise ValueError('Unexpected Android signing certificate')
    if 'cn=android debug' in report.lower():
        raise ValueError('Refusing an Android debug certificate for release')


def check_jar_certificate(report, fingerprint):
    """Require exactly one pinned non-debug certificate from keytool -printcert -jarfile."""
    expected = fingerprint.lower().replace(':', '').strip()
    matches = re.findall(r'SHA256:\s*([0-9A-Fa-f:]+)', report)
    actual = [m.lower().replace(':', '') for m in matches]
    if not re.fullmatch(r'[a-f0-9]{64}', expected) or actual != [expected]:
        raise ValueError('Unexpected Android bundle signing certificate')
    if 'cn=android debug' in report.lower():
        raise ValueError('Refusing an Android debug certificate for release bundle')
    return actual[0]


def require_unsigned(path):
    """Reject both JAR signatures and the Android APK signing block."""
    with ZipFile(path) as archive, path.open('rb') as data:
        if any(re.match(r'META-INF/.*\.(SF|RSA|DSA|EC)$', n, re.I) for n in archive.namelist()):
            raise ValueError('Unexpected JAR signature')
        data.seek(archive.start_dir - 16)
        if data.read(16) == b'APK Sig Block 42':
            raise ValueError('Unexpected APK signing block')


def check_signature(path, product, tools):
    """A failed external signature verification is never evidence of an unsigned file."""
    signing = product.rules['signing']
    if signing == 'unsigned':
        require_unsigned(path)
        return None
    report = subprocess.check_output([tools / 'apksigner', 'verify', '--print-certs', path], text=True)
    if signing == 'pinned':
        check_certificate(report, os.environ['ANDROID_CERT_SHA256'])
    elif signing != 'debug' or 'cn=android debug' not in report.lower():
        raise ValueError('Expected a debug certificate')
    fingerprints = re.findall(r'^Signer #\d+ certificate SHA-256 digest: ([a-f0-9]{64})$', report, re.M)
    if len(fingerprints) != 1:
        raise ValueError('Expected exactly one Android signer')
    return fingerprints[0]


def check_flutter_inputs(product, depfile):
    """Verify the previous Flutter compilation, independently of the new Gradle invocation."""
    inputs = depfile.replace(r'\ ', ' ').replace('\\', '/')
    root = Path.cwd().as_posix() + '/'
    entry = TARGETS[product.product]['target']
    targets = {row['target'] for row in TARGETS.values()}
    if {name for name in targets if root + name in inputs} != {entry} or (
            (root + 'lib/labs/' in inputs) != product.labs) or root + 'integration_test/' in inputs:
        raise ValueError('Flutter build inputs do not match the selected product')


def check_dependencies(dependencies, product):
    """Check registered plugin projects and runtime module groups, including transitive ones."""
    mode = 'debug' if product.debug else 'release'
    if not dependencies or not any(name.startswith(f'io.flutter:flutter_embedding_{mode}:') for name in dependencies):
        raise ValueError('Missing Flutter runtime dependencies')
    plugins = {name.removeprefix('project :') for name in dependencies if name.startswith('project :')} - {'app'}
    expected = set(POLICY['plugins'])
    if product.debug:
        expected.update(POLICY['debugPlugins'])
    if plugins != expected:
        raise ValueError(f'Gradle plugin difference: {sorted(plugins ^ expected)}')
    work = {name for name in dependencies if name.startswith('androidx.work:')}
    expected_work = set() if product.labs else {POLICY['standardScheduling']['dependency']}
    if work != expected_work:
        raise ValueError(f'WorkManager dependency difference: {sorted(work ^ expected_work)}')
    groups = set(POLICY['runtimeGroups'])
    if product.debug:
        groups.update(POLICY['debugRuntimeGroups'])
    for name in dependencies:
        if name.startswith('project :'):
            continue
        group, module, _ = name.split(':', 2)
        if (group not in groups and not group.startswith('androidx.')) or re.search(
                r'(?i)(?:deepseek-harness|\bdsh\b|nodejs|node-mobile|termux|proot)', module):
            raise ValueError('Unexpected Android runtime dependency')


ABI_TO_TARGET_PLATFORM = {
    'arm64-v8a': 'android-arm64',
    'armeabi-v7a': 'android-arm',
    'x86_64': 'android-x64',
}


def build_evidence(product, *, expected_abis=None):
    """Read AGP's graph for this variant, with no app compilation or network resolution."""
    depfile = Path('build/app/intermediates/flutter') / product.variant / 'flutter_build.d'
    check_flutter_inputs(product, depfile.read_text())
    command = [
        'android/gradlew', '-q', '--offline', '-p', 'android',
        '-I', HERE / 'android_audit.init.gradle', ':app:productAudit',
        '-Ptarget=' + TARGETS[product.product]['target'], '-PauditVariant=' + product.variant,
    ]
    if expected_abis:
        platforms = ','.join(ABI_TO_TARGET_PLATFORM[abi] for abi in sorted(expected_abis))
        command.append('-Ptarget-platform=' + platforms)
    output = subprocess.check_output(command, text=True)
    result, = [line.removeprefix('AUDIT_JSON=') for line in output.splitlines()
               if line.startswith('AUDIT_JSON=')]
    facts = json.loads(result)
    check_dependencies(facts['dependencies'], product)
    if not product.debug:
        mapping = (Path('build/app/outputs/mapping') / product.variant / 'mapping.txt').read_text()
        if 'com.skka.ai_chat.MainActivity ->' not in mapping or (
                ('com.skka.ai_chat.AndroidDshHost' in mapping) != product.labs):
            raise ValueError('Wrong or incomplete R8 mapping')
    return facts


def manifest(path, tools, product, *, config_split=False):
    """Inspect the binary manifest including plugin-merged components."""
    tree = subprocess.check_output([tools / 'aapt', 'dump', 'xmltree', path, 'AndroidManifest.xml'], text=True)
    return check_manifest(xmltree(tree), product, version(), config_split=config_split)


def check_bundle(path, product, tools, classpath):
    """Materialize both split and universal APKs from the one approved base module."""
    java = Path(os.environ['JAVA_HOME']) / 'bin/java' if 'JAVA_HOME' in os.environ else 'java'
    counts = {}
    with tempfile.TemporaryDirectory() as tmp:
        for mode in ('universal', 'default'):
            output = Path(tmp) / (mode + '.apks')
            result = subprocess.run([
                java, '-cp', classpath, 'com.android.tools.build.bundletool.BundleToolMain',
                'build-apks', f'--bundle={path}', f'--output={output}', f'--mode={mode}',
                f'--aapt2={tools / "aapt2"}',
            ], capture_output=True, text=True)
            if result.returncode:
                # Avoid printing the local Gradle classpath or debug signing paths.
                details = (result.stderr + result.stdout).splitlines()
                reason = next((line for line in details if 'Error' in line or 'Exception' in line), '')
                reason = re.sub(r'/[^\s]+', '<path>', reason)
                raise ValueError(f'bundletool failed to generate {mode} APKs. {reason}')
            with ZipFile(output) as apks:
                names = [n for n in apks.namelist() if n.endswith('.apk')]
                required = 'universal.apk' if mode == 'universal' else 'splits/base-master.apk'
                if required not in names or (mode == 'default' and len(names) < 2):
                    raise ValueError('Missing generated Android splits')
                counts[mode] = len(names)
                base_dex = None
                for name in names:
                    apk = Path(tmp) / 'inspection.apk'
                    with apks.open(name) as source, apk.open('wb') as target:
                        shutil.copyfileobj(source, target)
                    # Bundletool can emit a numbered base APK for a second SDK
                    # variant. Each master needs the full manifest and same DEX.
                    master = re.fullmatch(r'splits/base-master(?:_[1-9]\d*)?\.apk', name)
                    config = name.startswith('splits/') and not master
                    permissions = manifest(apk, tools, product, config_split=config)
                    with ZipFile(apk) as split:
                        if mode == 'universal':
                            check_contents(split, product)
                        else:
                            entries = [e.filename for e in split.infolist() if not e.is_dir()]
                            check_names(entries, product)
                            if config and any(s.endswith('.dex') for s in entries):
                                raise ValueError('Unexpected executable code in configuration split')
                            if master:
                                dex = {s: hashlib.sha256(split.read(s)).digest()
                                       for s in entries if s.endswith('.dex')}
                                if not dex or (base_dex is not None and dex != base_dex):
                                    raise ValueError('Missing or inconsistent DEX in base split')
                                base_dex = dex
                    if mode == 'universal':
                        counts['permissions'] = permissions
    return counts


def audit(product, path=None, *, source=True, expected_abis=None, report_out=None):
    """Signing workers recheck bytes and product policy without running Gradle."""
    path = path or product.path
    tools = build_tools()
    sha = digest(path)
    signer = check_signature(path, product, tools)
    with ZipFile(path) as archive:
        report = check_contents(
            archive,
            product,
            bundle=bool(product.rules.get('bundle')),
            expected_abis=expected_abis,
        )
    if source:
        facts = build_evidence(product, expected_abis=expected_abis)
        report['dependencies'] = facts['dependencies']
    if product.rules.get('bundle'):
        report.update(check_bundle(path, product, tools, facts['classpath']))
    else:
        report['permissions'] = manifest(path, tools, product)
    if digest(path) != sha:
        raise ValueError('Android artifact changed during inspection')
    report.update(variant=product.variant, package=product.package, version=version(),
                  entry=TARGETS[product.product]['target'],
                  sha256=sha, certificate=signer, payload=product.payload, buildTools=tools.name,
                  commit=os.environ.get('GITHUB_SHA') or subprocess.check_output(
                      ['git', 'rev-parse', 'HEAD'], text=True).strip())
    target = Path(report_out) if report_out else (
        Path('build/ci') / f'android-{product.channel}{"-payload" if product.payload else ""}.json'
    )
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_text(json.dumps(report, indent=2) + '\n')
    print(f'Checked {product.channel} {product.package} {sha} ({target})')
    return sha


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('channel', choices=sorted(set(POLICY['channels']) - {'release'}))
    parser.add_argument('--payload', action='store_true', help='Require the complete Labs debug runtime')
    parser.add_argument('--arch', choices=('universal', 'arm64-v8a'), default=None,
                        help='Optional ABI expectation for APK inspection')
    args = parser.parse_args()
    expected_abis = {'arm64-v8a'} if args.arch == 'arm64-v8a' else None
    audit(Product(args.channel, args.payload), expected_abis=expected_abis)
