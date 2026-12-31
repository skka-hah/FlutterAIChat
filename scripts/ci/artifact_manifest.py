"""Standard naming, checksums and build manifests for verified release artifacts."""

import hashlib
import json
import os
from pathlib import Path
import re
import subprocess


SCHEMA_VERSION = 1


def app_version(root=Path('.')):
    """Read X.Y.Z+build from pubspec.yaml."""
    match = re.search(
        r'^version:\s*(\d+\.\d+\.\d+)\+(\d+)\s*$',
        (Path(root) / 'pubspec.yaml').read_text(encoding='utf8'),
        re.M,
    )
    if not match:
        raise ValueError('Expected version X.Y.Z+build in pubspec.yaml')
    return match.groups()


def resolve_commit(root=Path('.')):
    """Return a validated 40-hex commit SHA from GITHUB_SHA or git HEAD."""
    sha = os.environ.get('GITHUB_SHA')
    if not sha:
        sha = subprocess.check_output(
            ['git', 'rev-parse', 'HEAD'], cwd=root, text=True
        ).strip()
    if not re.fullmatch(r'[0-9a-f]{40}', sha):
        raise ValueError('Missing or invalid 40-character commit SHA')
    return sha


def sha256_file(path):
    """Stream SHA-256 hex digest for a file."""
    h = hashlib.sha256()
    with Path(path).open('rb') as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b''):
            h.update(chunk)
    return h.hexdigest()


def artifact_basename(version_name, build_code, platform, channel, commit_sha, *, arch=None):
    """Build a standardized cross-platform artifact basename without extension."""
    parts = ['FlutterAIChat', f'{version_name}+{build_code}', platform, channel]
    if arch:
        parts.append(arch)
    parts.append(commit_sha[:12])
    return '-'.join(parts)


def write_checksums(directory, files, *, per_file_sha256=False):
    """Write SHA256SUMS.txt (and optionally sibling .sha256 files) for staged artifacts."""
    directory = Path(directory)
    entries = []
    for item in sorted((Path(f) for f in files), key=lambda p: p.name):
        digest = sha256_file(item)
        entries.append((digest, item.name))
        if per_file_sha256:
            Path(f'{item}.sha256').write_text(f'{digest}  {item.name}\n', encoding='utf8')
    sums_path = directory / 'SHA256SUMS.txt'
    sums_path.write_text(
        ''.join(f'{digest}  {name}\n' for digest, name in entries),
        encoding='utf8',
    )
    return sums_path


def write_manifest(
    directory,
    *,
    product,
    platform,
    channel,
    version_name,
    build_code,
    commit_sha,
    artifacts,
    audit=None,
):
    """Write a portable build-manifest.json with no machine-local paths or credentials."""
    directory = Path(directory)
    payload = {
        'schemaVersion': SCHEMA_VERSION,
        'product': product,
        'platform': platform,
        'channel': channel,
        'version': version_name,
        'buildNumber': build_code,
        'commit': commit_sha,
        'artifacts': artifacts,
    }
    if audit is not None:
        payload['audit'] = audit
    manifest_path = directory / 'build-manifest.json'
    manifest_path.write_text(json.dumps(payload, indent=2) + '\n', encoding='utf8')
    return manifest_path
