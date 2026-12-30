#!/usr/bin/env bash
# Build from an allowlist so Flutter never sees this checkout's private web/ files.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/distribution
stage="$(mktemp -d build/.web-stage.XXXXXXXX)"
trap 'rm -rf -- "$stage"' EXIT

python3 - "$stage" <<'PY'
from pathlib import Path
import os
import shutil
import subprocess
import sys

stage = Path(sys.argv[1])
assistant_dir = Path('assets/images/assistant')
manifest_lines = Path('pubspec.yaml').read_bytes().splitlines(keepends=True)
assistant_assets = [
    Path(os.fsdecode(line.removeprefix(b'    - ').strip()))
    for line in manifest_lines
    if line.startswith(b'    - assets/images/assistant/')
]
tracked_assistant = subprocess.check_output([
    'git', 'ls-files', '-z', '--cached', '--', 'assets/images/assistant/*.webp',
]).split(b'\0')
if any(item.parent != assistant_dir or os.fsencode(item) not in tracked_assistant
       for item in assistant_assets):
    raise SystemExit('Web assistant assets must be tracked WebP files')

sources = subprocess.check_output([
    'git', 'ls-files', '-z', '--cached', '--others', '--exclude-standard', '--',
    '.fvmrc', 'pubspec.yaml', 'pubspec.lock', 'config/local_defaults.example.json',
    'lib/*.dart', 'fonts/*.ttf', 'fonts/*.otf', 'fonts/AIChatWelcomeSerif-OFL.txt',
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
mobile_declarations = {b'    - assets/application/' + name for name in (
    b'react/compiler.html', b'react/compiler.js', b'react/babel.min.js',
    b'react/react.production.min.js', b'react/react-dom.production.min.js',
    b'react/LICENSE.babel.txt', b'react/LICENSE.react.txt', b'react/LICENSE.react-dom.txt',
    b'three/three.production.min.js', b'three/LICENSE.three.txt',
)}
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
from pathlib import Path
import sys

root = Path(sys.argv[1])
example = 'assets/config/local_defaults.example.json'
font_license = Path('fonts/AIChatWelcomeSerif-OFL.txt')
packaged_license = root / 'assets' / font_license
if not packaged_license.is_file() or packaged_license.read_bytes() != font_license.read_bytes():
    raise SystemExit('Missing or changed Web font license')
for required in ('index.html', 'main.dart.js', example):
    if not (root / required).is_file():
        raise SystemExit(f'Missing Web release output {required}')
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
PY

# Use a fresh output each time; prior builds and build/web may contain unrelated data.
destination="build/distribution/web-release-${stage##*.}"
mv "$stage/build/web" "$destination"
printf 'Verified Web release: %s\n' "$destination"
