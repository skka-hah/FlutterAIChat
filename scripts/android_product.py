"""Resolve debug product identities and verify the exact APK before installation."""

import argparse
import json
import os
from pathlib import Path
import re
import shutil
import subprocess


ROOT = Path(__file__).resolve().parents[1]
TARGETS = json.loads((ROOT / 'scripts/android_targets.json').read_text())


def identify(product, package=None):
    """APP_PACKAGE alone can still select the Labs log, never a different app."""
    if not product and package:
        product = next((name for name, info in TARGETS.items() if info['package'] == package), None)
    product = product or 'standard'
    if product not in TARGETS:
        raise ValueError('Unknown ANDROID_PRODUCT')
    identity = TARGETS[product]['package']
    if package and package != identity:
        raise ValueError('APP_PACKAGE does not match ANDROID_PRODUCT')
    return product, identity


def entry_point(product, requested):
    """Select only registered Android smoke tests for the chosen debug application."""
    info = TARGETS[product]
    target = requested or info['target']
    if target != info['target'] and target not in info['tests']:
        raise ValueError('ANDROID_DEBUG_TARGET is not registered for this product')
    return target


def find_aapt():
    """Use aapt on PATH or the newest stable Android SDK build tools."""
    executable = shutil.which('aapt')
    if executable:
        return executable
    sdk = os.environ.get('ANDROID_HOME') or os.environ.get('ANDROID_SDK_ROOT')
    properties = ROOT / 'android/local.properties'
    if not sdk and properties.is_file():
        sdk = next((line[8:] for line in properties.read_text().splitlines()
                    if line.startswith('sdk.dir=')), None)
    if sdk:
        tools = [p for p in Path(sdk, 'build-tools').glob('*/aapt')
                 if re.fullmatch(r'\d+\.\d+\.\d+', p.parent.name) and os.access(p, os.X_OK)]
        if tools:
            return max(tools, key=lambda p: tuple(map(int, p.parent.name.split('.'))))
    raise ValueError('Set ANDROID_HOME to an SDK containing aapt')


def verify_debug_apk(product, package):
    """Reject a stale filename, a different application ID, or a release APK."""
    apk = ROOT / f'build/app/outputs/flutter-apk/app-{product}-debug.apk'
    if not apk.is_file() or apk.is_symlink():
        raise ValueError(f'Missing app-{product}-debug.apk')
    badging = subprocess.check_output([find_aapt(), 'dump', 'badging', apk], text=True)
    if not badging.startswith(f"package: name='{package}' ") or \
            'application-debuggable' not in badging.splitlines():
        raise ValueError('Unexpected application ID or non-debuggable APK')
    return apk


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('operation', choices=('log-package', 'target', 'verify'))
    operation = parser.parse_args().operation
    try:
        product, package = identify(os.environ.get('ANDROID_PRODUCT'),
                                    os.environ.get('APP_PACKAGE') if operation == 'log-package' else None)
        if operation == 'log-package':
            print(package)
        elif operation == 'target':
            print(entry_point(product, os.environ.get('ANDROID_DEBUG_TARGET')))
        else:
            print(verify_debug_apk(product, package))
    except ValueError as error:
        parser.error(str(error))


if __name__ == '__main__':
    main()
