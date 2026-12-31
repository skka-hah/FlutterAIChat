#!/usr/bin/env bash
# Build from an allowlist so Flutter never sees this checkout's private web/ files.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/distribution
stage="$(mktemp -d build/.web-stage.XXXXXXXX)"
trap 'rm -rf -- "$stage"' EXIT

python3 - "$stage" <<'PY'
import json
from pathlib import Path
import os
import shutil
import subprocess
import sys

stage = Path(sys.argv[1])
policy = json.loads(Path('scripts/ci/release_assets.json').read_text(encoding='utf8'))
manifest_lines = Path('pubspec.yaml').read_bytes().splitlines(keepends=True)

assistant_assets = [Path(item) for item in policy['assistantAssets']]
declared_assistant = [
    Path(os.fsdecode(line.removeprefix(b'    - ').strip()))
    for line in manifest_lines
    if line.startswith(b'    - assets/images/assistant/')
]
if set(declared_assistant) != set(assistant_assets):
    raise SystemExit('Web assistant assets in pubspec.yaml do not match scripts/ci/release_assets.json')

tracked_assistant = subprocess.check_output([
    'git', 'ls-files', '-z', '--cached', '--', 'assets/images/assistant/*.webp',
]).split(b'\0')
assistant_dir = Path('assets/images/assistant')
if any(item.parent != assistant_dir or os.fsencode(item) not in tracked_assistant
       for item in assistant_assets):
    raise SystemExit('Web assistant assets must be tracked WebP files')

sources = subprocess.check_output([
    'git', 'ls-files', '-z', '--cached', '--others', '--exclude-standard', '--',
    '.fvmrc', 'pubspec.yaml', 'pubspec.lock', policy['exampleDefaults'],
    'lib/*.dart', 'packages/answer_ui/pubspec.yaml', 'packages/answer_ui/lib/*.dart',
    'fonts/*.ttf', 'fonts/*.otf', policy['fontLicense'],
    'web/index.html', 'web/manifest.json', 'web/favicon.png', 'web/icons/*.png',
])
staged_paths = [Path(os.fsdecode(raw)) for raw in sources.split(b'\0') if raw]
for item in (*staged_paths, *assistant_assets):
    if item.is_relative_to('lib/labs') or item == Path('lib/main_labs.dart'):
        continue
    if item.resolve() != item.absolute():
        raise SystemExit('Refusing a symlink in Web release sources')
    if item.is_file():
        (stage / item).parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(item, stage / item)

# Omit the mobile-only compiler, runtime and licenses from the staged manifest.
mobile_declarations = {b'    - ' + item.encode('utf8') for item in policy['mobileApplicationAssets']}
manifest = stage / 'pubspec.yaml'
manifest.write_bytes(b''.join(
    line for line in manifest_lines
    if line.rstrip(b'\r\n') not in mobile_declarations
))
PY

if [[ "$(flutter --version 2>/dev/null | head -1 || true)" == *"Flutter 3.35.7 "* ]]; then
  sdk=(flutter)
else
  sdk=(fvm flutter)
fi
(
  cd "$stage"
  "${sdk[@]}" pub get --enforce-lockfile
  "${sdk[@]}" build web --release --no-pub -t lib/main.dart
)

python3 - "$stage/build/web" <<'PY'
import json
import os
from pathlib import Path
import shutil
import sys
import tarfile

sys.path.insert(0, str(Path('scripts/ci').resolve()))
from artifact_manifest import (
    app_version,
    artifact_basename,
    resolve_commit,
    sha256_file,
    write_checksums,
    write_manifest,
)

root = Path(sys.argv[1])
policy = json.loads(Path('scripts/ci/release_assets.json').read_text(encoding='utf8'))
example = 'assets/' + policy['exampleDefaults']
font_license = Path(policy['fontLicense'])
packaged_license = root / 'assets' / font_license
if not packaged_license.is_file() or packaged_license.read_bytes() != font_license.read_bytes():
    raise SystemExit('Missing or changed Web font license')
for required in ('index.html', 'main.dart.js', example):
    if not (root / required).is_file():
        raise SystemExit(f'Missing Web release output {required}')

assistant_assets = policy['assistantAssets']
for asset in assistant_assets:
    source_asset = Path(asset)
    packaged_asset = root / 'assets' / source_asset
    if not packaged_asset.is_file() or packaged_asset.read_bytes() != source_asset.read_bytes():
        raise SystemExit(f'Missing or changed Web assistant asset {asset}')

assistant_root = root / 'assets/assets/images/assistant'
if assistant_root.is_dir():
    found = {
        item.relative_to(root / 'assets').as_posix()
        for item in assistant_root.rglob('*')
        if item.is_file()
    }
    if found != set(assistant_assets):
        raise SystemExit('Unexpected Web assistant assets')

for item in root.rglob('*'):
    relative = item.relative_to(root)
    name = relative.as_posix()
    if (item.is_symlink() or item.name in {'local_defaults.json', 'test_cases.json',
                                          '.env', 'key.properties', 'dsh-android.zip'}
            or item.suffix.lower() in {'.jks', '.keystore', '.p12', '.apk', '.aab'}
            or name.startswith(('debug/', 'config/', 'assets/assets/debug/'))
            or relative.is_relative_to('assets/assets/application')
            or name.startswith('assets/config/') and name != example):
        raise SystemExit('Unexpected Web release resource')

code = (root / 'main.dart.js').read_bytes()
if any(value in code for value in (b'config/local_defaults.json', b'assets/debug/test_cases.json',
                                   b'ai_chat/dsh_android_host')):
    raise SystemExit('Debug code path present in compiled Web release')

ver_name, ver_code = app_version()
commit_sha = resolve_commit()
basename = artifact_basename(ver_name, ver_code, 'web', 'release', commit_sha)
destination = Path('build/distribution') / f'web-release-{ver_name}+{ver_code}-{commit_sha[:12]}'
if destination.exists():
    shutil.rmtree(destination)
destination.mkdir(parents=True, exist_ok=True)
site_dir = destination / 'site'
shutil.move(str(root), str(site_dir))

archive_path = destination / f'{basename}.tar.gz'
with tarfile.open(archive_path, 'w:gz') as tar:
    for item in sorted(site_dir.rglob('*')):
        rel = item.relative_to(site_dir)
        info = tar.gettarinfo(item, arcname=rel.as_posix())
        info.uid = 0
        info.gid = 0
        info.uname = ''
        info.gname = ''
        info.mtime = 0
        if item.is_file():
            with item.open('rb') as data:
                tar.addfile(info, data)
        elif item.is_dir():
            tar.addfile(info)

archive_sha = sha256_file(archive_path)
checksums = write_checksums(destination, [archive_path], per_file_sha256=True)
manifest = write_manifest(
    destination,
    product='standard',
    platform='web',
    channel='release',
    version_name=ver_name,
    build_code=ver_code,
    commit_sha=commit_sha,
    artifacts=[{
        'name': archive_path.name,
        'kind': 'web-archive',
        'sizeBytes': archive_path.stat().st_size,
        'sha256': archive_sha,
    }],
    audit={
        'entry': 'lib/main.dart',
        'assistantAssetCount': len(assistant_assets),
        'siteFileCount': sum(1 for p in site_dir.rglob('*') if p.is_file()),
    },
)

if 'GITHUB_OUTPUT' in os.environ:
    with open(os.environ['GITHUB_OUTPUT'], 'a', encoding='utf8') as output:
        print(f'name={basename}', file=output)
        print(f'dir={destination}', file=output)
        print(f'site={site_dir}', file=output)
        print(f'archive={archive_path}', file=output)
        print(f'sha256={archive_sha}', file=output)
        print(f'checksums={checksums}', file=output)
        print(f'manifest={manifest}', file=output)

print(f'Verified Web release: {site_dir}')
print(f'Standardized Web archive: {archive_path}  SHA-256 {archive_sha}')
PY
