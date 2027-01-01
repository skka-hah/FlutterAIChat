"""Inspect the contents of Android archives independently of their Gradle labels."""

from dataclasses import dataclass
from fnmatch import fnmatchcase
import hashlib
from io import BytesIO
import json
import os
from pathlib import Path, PurePosixPath
import re
import struct
from zipfile import ZipFile

HERE = Path(__file__).resolve().parent
RELEASE_ASSETS = json.loads((HERE / 'release_assets.json').read_text())
REQUIRED_FLUTTER_ASSETS = (
    RELEASE_ASSETS['exampleDefaults'],
    RELEASE_ASSETS['fontLicense'],
    *RELEASE_ASSETS['assistantAssets'],
    *RELEASE_ASSETS['mobileApplicationAssets'],
)
POLICY = json.loads((HERE / 'android_policy.json').read_text())
POLICY['flutterAssets'] = [*POLICY['flutterAssets'], *REQUIRED_FLUTTER_ASSETS]
TARGETS = json.loads((HERE.parent / 'android_targets.json').read_text())
FLUTTER = 'assets/flutter_assets/'


@dataclass(frozen=True)
class Product:
    """Only explicitly registered combinations are valid audit inputs."""
    channel: str
    payload: bool = False

    def __post_init__(self):
        if self.channel not in POLICY['channels']:
            raise ValueError('Unknown Android channel')
        if self.payload and not self.rules.get('optionalPayload'):
            raise ValueError('Payload not allowed for this channel')

    @property
    def rules(self):
        return POLICY['channels'][self.channel]

    @property
    def variant(self):
        return self.rules['variant']

    @property
    def labs(self):
        return self.variant.startswith('labs')

    @property
    def debug(self):
        return self.variant.endswith('Debug')

    @property
    def product(self):
        return 'labs' if self.labs else 'standard'

    @property
    def package(self):
        return TARGETS[self.product]['package'] + self.rules.get('suffix', '')

    @property
    def manifest_permissions(self):
        if self.labs:
            extra = [
                *POLICY['labsPhoneControl']['permissions'],
                *POLICY['labsScheduling']['permissions'],
            ]
        else:
            extra = POLICY['standardScheduling']['permissions']
        return list(dict.fromkeys([*POLICY['permissions'], *extra]))

    @property
    def manifest_components(self):
        extras = ([POLICY['labsPhoneControl']['components'], POLICY['labsScheduling']['components']]
                  if self.labs else [POLICY['standardScheduling']['components']])
        merged = {tag: dict(specs) for tag, specs in POLICY['components'].items()}
        for extra in extras:
            for tag, specs in extra.items():
                merged.setdefault(tag, {}).update(specs)
        return merged

    @property
    def path(self):
        outputs = Path('build/app/outputs')
        if self.rules.get('bundle'):
            return outputs / 'bundle/standardRelease/app-standard-release.aab'
        mode = 'debug' if self.debug else 'release'
        return outputs / 'flutter-apk' / f'app-{self.product}-{mode}.apk'


def version():
    """Read the public Android version from the tracked project manifest."""
    match = re.search(r'^version:\s*(\d+\.\d+\.\d+)\+(\d+)\s*$',
                      Path('pubspec.yaml').read_text(), re.M)
    if not match:
        raise ValueError('Expected version X.Y.Z+build in pubspec.yaml')
    return match.groups()


def xmltree(text):
    """Read typed SDK aapt xmltree attributes, never the source AndroidManifest."""
    elements = []
    for line in text.splitlines():
        if line.strip().startswith('E:'):
            elements.append((line.split()[1], {}))
        if not line.strip().startswith('A:'):
            continue
        match = re.fullmatch(r'\s*A: (?:android:)?([\w.:-]+)(?:\(0x[0-9a-f]+\))?=(.*)', line)
        if not elements or not match:
            raise ValueError('Unreadable compiled Android manifest')
        key, value = match.groups()
        if value.startswith('"'):
            value = value.split('"', 2)[1]
        elif value.startswith('(type '):
            value = str(int(value.split(')', 1)[1], 16))
        elements[-1][1][key] = value
    return elements


def check_manifest(elements, product, expected_version, *, config_split=False):
    """Pin identities, permission grants, entry points and provider authorities."""
    if not elements or elements[0][0] != 'manifest':
        raise ValueError('Missing manifest')
    root = elements[0][1]
    name, code = expected_version
    if (root.get('package') != product.package or root.get('versionCode') != code
            or root.get('versionName', name if config_split else None) != name
            or 'sharedUserId' in root):
        raise ValueError('Unexpected Android package, version or shared user')
    permissions = set()
    components = set()
    component_specs = product.manifest_components
    apps = []
    work_initializer = False
    dynamic = product.package + '.DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION'
    for tag, attrs in elements[1:]:
        if tag == 'application':
            apps.append(attrs)
        if tag.startswith('uses-permission'):
            permission = attrs['name']
            if permission == 'android.permission.READ_EXTERNAL_STORAGE' and attrs.get('maxSdkVersion') != '32':
                raise ValueError('Legacy media access must stop at API 32')
            if permission in {'android.permission.READ_MEDIA_IMAGES',
                              'android.permission.READ_MEDIA_VISUAL_USER_SELECTED'} and 'maxSdkVersion' in attrs:
                raise ValueError('Unexpected SDK limit on photo access')
            permissions.add(permission)
        if tag == 'permission' and (attrs['name'] != dynamic or attrs.get('protectionLevel') != '2'):
            raise ValueError('Unexpected custom permission')
        if tag == 'meta-data' and attrs.get('name') == 'androidx.work.WorkManagerInitializer':
            if work_initializer or attrs.get('value') != 'androidx.startup':
                raise ValueError('Unexpected WorkManager initialization')
            work_initializer = True
        if tag in {'activity-alias', 'instrumentation', 'permission-tree', 'permission-group'}:
            raise ValueError(f'Unexpected Android component {tag}')
        if tag not in component_specs:
            continue
        component = attrs['name']
        spec = component_specs[tag].get(component)
        if spec is None or (tag, component) in components:
            raise ValueError(f'Unexpected or duplicate {tag} {component}')
        components.add((tag, component))
        authority = product.package + spec['authority'] if 'authority' in spec else None
        if (attrs.get('exported') != ('4294967295' if spec.get('exported') else '0')
                or attrs.get('authorities') != authority
                or attrs.get('permission') != spec.get('permission')):
            raise ValueError(f'Unexpected access to {component}')
    if len(apps) != 1 or apps[0].get('debuggable', '0') != ('4294967295' if product.debug else '0'):
        raise ValueError('Unexpected application or debug flag')
    if config_split:
        if (not root.get('split') or components or permissions or work_initializer
                or apps[0].get('hasCode') != '0'):
            raise ValueError('Unexpected executable configuration split')
        return
    if 'split' in root:
        raise ValueError('Unexpected split identifier on base APK')
    if apps[0].get('label') != product.rules['label']:
        raise ValueError('Wrong product label')
    if work_initializer == product.labs:
        raise ValueError('Unexpected WorkManager initialization for product')
    expected = {
        permission if '.' in permission else 'android.permission.' + permission
        for permission in product.manifest_permissions
    } | {dynamic}
    if permissions != expected:
        raise ValueError(f'Permission difference: {sorted(permissions ^ expected)}')
    expected = {(tag, key) for tag, values in component_specs.items() for key in values}
    if components != expected:
        raise ValueError(f'Component difference: {sorted(components ^ expected)}')
    return sorted(permissions)


def check_names(names, product):
    """Reject secrets, unknown Flutter assets and payload files outside Labs."""
    if len(set(names)) != len(names):
        raise ValueError('Duplicate archive entry')
    allowed = POLICY['flutterAssets'] + (POLICY['debugAssets'] if product.debug else [])
    for name in names:
        path = PurePosixPath(name)
        if path.is_absolute() or '..' in path.parts or '\\' in name or path.as_posix() != name:
            raise ValueError('Invalid archive entry')
        if name in POLICY['payload']:
            if not product.payload:
                raise ValueError('Unexpected DSH payload')
            continue
        if path.name.lower() in {'.env', 'key.properties', 'local_defaults.json', 'test_cases.json'} or (
                name.lower().endswith(('.keystore', '.jks', '.p12', '.pfx', '.pem', '.key'))):
            if not (product.debug and name in {FLUTTER + 'config/local_defaults.json',
                                               FLUTTER + 'assets/debug/test_cases.json'}):
                raise ValueError('Private or debug material in Android archive')
        if name.startswith(FLUTTER):
            if not any(fnmatchcase(name[len(FLUTTER):], pattern) for pattern in allowed):
                raise ValueError(f'Unexpected Flutter asset {name}')
        elif name.startswith('assets/'):
            if not any(fnmatchcase(name[7:], pattern) for pattern in POLICY['androidAssets']):
                raise ValueError(f'Unexpected Android asset {name}')
        elif name.endswith('.so') or name.startswith('lib/'):
            libraries = POLICY['libraries'] + (['libVkLayer_khronos_validation.so']
                                                if product.debug else ['libapp.so'])
            if len(path.parts) != 3 or path.parts[0] != 'lib' or (
                    path.parts[1] not in POLICY['abis'] or path.name not in libraries):
                raise ValueError(f'Unexpected native library {name}')


def check_payload(read, hashes):
    """Check the bundled archive digest and the separately pinned Node runtime."""
    data = read('assets/dsh-android.zip')
    if hashlib.sha256(data).hexdigest() != read('assets/dsh-android.sha256').decode().strip():
        raise ValueError('Invalid DSH archive digest')
    with ZipFile(BytesIO(data)) as runtime:
        for name in ('dsh/lib/bin.js', 'node-addon-system/lib/system-android-arm64.node',
                     'dsh-session-persistence-jsonl/lib/publish-android.node'):
            if not runtime.getinfo('node_modules/@deepseek-ai/' + name).file_size:
                raise ValueError('Empty DSH component')
        for line in hashes.splitlines():
            digest, name = line.split()
            contents = (read('lib/arm64-v8a/libdsh_node.so') if name == 'lib/arm64-v8a/libnode.so'
                        else runtime.read(name.removeprefix('assets/')))
            if hashlib.sha256(contents).hexdigest() != digest:
                raise ValueError(f'Invalid Node dependency {name}')


def dex_evidence(data):
    """Read every DEX string pool and type table, including obfuscated classes."""
    if not re.match(rb'dex\n\d{3}\x00', data) or len(data) < 112 or struct.unpack_from('<I', data, 32)[0] != len(data):
        raise ValueError('Malformed DEX')
    count, offset, types, table = struct.unpack_from('<4I', data, 56)
    if not count or not types or offset + count * 4 > len(data) or table + types * 4 > len(data):
        raise ValueError('Invalid DEX tables')
    strings = []
    for index in range(count):
        position = struct.unpack_from('<I', data, offset + index * 4)[0]
        while data[position] & 128:
            position += 1
        strings.append(data[position + 1:data.index(0, position + 1)])
    refs = {strings[struct.unpack_from('<I', data, table + index * 4)[0]] for index in range(types)}
    return set(strings), refs


def check_dex(dexes, product):
    """Reject the native host even after renaming and check actual plugin registration."""
    strings, refs = set(), set()
    for dex in dexes:
        pool, types = dex_evidence(dex)
        strings.update(pool)
        refs.update(types)
    if b'Lcom/skka/ai_chat/MainActivity;' not in refs:
        raise ValueError('Missing main activity in DEX')
    markers = {b'ai_chat/dsh_android_host', b'libdsh_node.so', b'dsh-android.zip', b'DSH_HOME'}
    launcher = b'Ljava/lang/ProcessBuilder;' in refs
    if product.labs:
        if not markers <= strings or not launcher:
            raise ValueError('Incomplete Labs host')
    elif launcher or markers & strings or any(b'AndroidDshHost' in ref for ref in refs):
        raise ValueError('Unexpected host implementation in Standard DEX')
    worker = b'Lcom/skka/ai_chat/PersonalTaskWorker;' in refs
    labs_scheduler_refs = {
        b'Lcom/skka/ai_chat/LabsPersonalTaskAlarmReceiver;',
        b'Lcom/skka/ai_chat/LabsPersonalTaskExecutionService;',
    }
    labs_power_markers = {b'ai_chat/labs_power_settings'}
    scheduler = {b'com.skka.ai_chat/personal_tasks', b'com.skka.ai_chat/personal_task_worker',
                 b'personalTaskWorkerMain'}
    if product.labs:
        if worker:
            raise ValueError('Unexpected Personal Agent scheduler in Labs DEX')
        if (not labs_scheduler_refs <= refs or not labs_power_markers <= strings
                or not scheduler <= strings):
            raise ValueError('Incomplete Labs aggressive scheduler in Labs DEX')
    else:
        if labs_scheduler_refs & refs or labs_power_markers & strings or any(
                b'LabsPersonalTask' in ref or b'LabsPowerSettings' in ref for ref in refs):
            raise ValueError('Unexpected Labs aggressive scheduler in Standard DEX')
        if not worker or not scheduler <= strings:
            raise ValueError('Incomplete Personal Agent scheduler in Standard DEX')
    plugins = {s.split(b',', 1)[0][len(b'Error registering plugin '):].decode()
               for s in strings if s.startswith(b'Error registering plugin ')}
    expected = set(POLICY['plugins'])
    if product.debug:
        expected.update(POLICY['debugPlugins'])
    if plugins != expected:
        raise ValueError(f'Plugin difference: {sorted(plugins ^ expected)}')
    return sorted(plugins)


def check_contents(archive, product, *, bundle=False, expected_abis=None):
    """Compare all modules, DEX files, ABIs and Dart snapshots with the product policy."""
    entries = [info.filename for info in archive.infolist() if not info.is_dir()]
    names = entries
    if bundle:
        if 'base/manifest/AndroidManifest.xml' not in entries or any(
                not name.startswith(('base/', 'BUNDLE-METADATA/', 'META-INF/'))
                and name != 'BundleConfig.pb' for name in entries):
            raise ValueError('Unexpected AAB module or missing base')
        check_names([name for name in entries if not name.startswith('base/')], product)
        names = [name[5:] for name in entries if name.startswith('base/')]
    check_names(names, product)

    def read(name):
        return archive.read(('base/' if bundle else '') + name)

    if product.payload:
        check_payload(read, (HERE.parent / 'dsh_android/node.sha256').read_text())
    if FLUTTER + 'AssetManifest.bin' not in names:
        raise ValueError('Missing Flutter assets')
    for asset in REQUIRED_FLUTTER_ASSETS:
        if FLUTTER + asset not in names or read(FLUTTER + asset) != Path(asset).read_bytes():
            raise ValueError(f'Missing or changed Flutter asset {asset}')
    if 'CI' in os.environ and FLUTTER + 'config/local_defaults.json' in names:
        raise ValueError('Local defaults must not enter CI builds')
    if product.debug and read(FLUTTER + 'assets/debug/test_cases.json') != Path('assets/debug/test_cases.json').read_bytes():
        raise ValueError('Wrong debug cases')
    dexes = [name for name in names if name.endswith('.dex')]
    if not dexes or any(not re.fullmatch(('dex/' if bundle else '') + r'classes\d*\.dex', name) for name in dexes):
        raise ValueError('Unexpected DEX layout')
    plugins = check_dex((read(name) for name in dexes), product)
    libraries = sorted(name for name in names if name.startswith('lib/'))
    abis = {name.split('/')[1] for name in libraries}
    if 'arm64-v8a' not in abis:
        raise ValueError('Missing arm64 libraries')
    if expected_abis is not None and abis != set(expected_abis):
        raise ValueError(f'Unexpected ABI set: expected {sorted(expected_abis)}, got {sorted(abis)}')
    for abi in abis:
        required = {f'lib/{abi}/{name}' for name in POLICY['libraries']}
        if not required <= set(libraries):
            raise ValueError(f'Missing native library for {abi}')
    snapshots = ([FLUTTER + 'kernel_blob.bin'] if product.debug
                 else [f'lib/{abi}/libapp.so' for abi in abis])
    for name in snapshots:
        data = read(name)
        if not data or (b'dsh_session_backend' in data) != product.labs or (
                not product.labs and any(s in data for s in (b'dsh_android_host', b'dsh_connection_providers', b'/labs/dsh/'))):
            raise ValueError('Dart implementation does not match Android product')
    return {'plugins': plugins, 'libraries': libraries, 'abis': sorted(abis), 'dexCount': len(dexes)}
