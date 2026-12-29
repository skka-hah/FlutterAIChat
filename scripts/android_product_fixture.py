"""Opt-in, offline Android product upgrade drill for a disposable emulator.

Use the same explicit --serial emulator-NNNN and --state build/drill.json each
time. Run begin with neither package installed. In between the commands below,
install the indicated clean debug build with scripts/android_install_debug.sh.
Never launch an initial install by hand. The drill uses the real app entrypoints.

    begin
    seed                after installing a baseline with the same Standard ID
    verify-standard     after installing Standard over the baseline
    verify-labs         after installing Labs alongside Standard
    verify-recovery     optional, after overwriting Standard with a recovery build

Only synthetic data belongs on the emulator. This script cannot install, clear
or uninstall any package. It will not adopt a pre-existing application sandbox.
"""

import argparse
from collections import Counter
from contextlib import closing
import json
from pathlib import Path
import re
import secrets
import shlex
import sqlite3
import subprocess
from tempfile import TemporaryDirectory
import time
from xml.etree import ElementTree as XML


TARGETS = json.loads(Path(__file__).with_name('android_targets.json').read_text())
STANDARD = TARGETS['standard']['package']
LABS = TARGETS['labs']['package']
MARKER = 'files/.product-fixture'


class Refused(Exception):
    """A failed prerequisite or assertion. No device content in diagnostics."""


def require(condition, message):
    if not condition:
        raise Refused(message)


class Emulator:
    """Restrict every invocation to an explicitly selected emulator and boot."""

    def __init__(self, serial):
        require(re.fullmatch(r'emulator-\d+', serial), 'Expected emulator-NNNN')
        self.serial = serial
        require(self.shell('getprop ro.kernel.qemu') == '1', 'Not an Android emulator')
        require(self.shell('am get-current-user') == '0', 'Expected the primary user')
        self.boot = self.shell('cat /proc/sys/kernel/random/boot_id')
        require(re.fullmatch('[0-9a-f-]{36}', self.boot), 'Missing boot identity')

    def run(self, command, data=None):
        result = subprocess.run(
            ['adb', '-s', self.serial, 'shell', '-T', command],
            input=data if data is not None else b'', capture_output=True, timeout=60)
        require(result.returncode == 0, 'Emulator command failed')
        return result.stdout

    def shell(self, command):
        return self.run(command).decode().strip()

    def installed(self):
        packages = self.shell('pm list packages -u --user 0 ' + STANDARD).splitlines()
        return {name for name in (STANDARD, LABS) if 'package:' + name in packages}

    def private(self, package, command, data=None):
        require(package in (STANDARD, LABS), 'Unexpected package')
        return self.run(f'run-as {package} sh -c {shlex.quote(command)}', data)


def begin(device):
    require(not device.installed(), 'Expected a fresh emulator with neither package installed')
    return {'serial': device.serial, 'boot': device.boot, 'nonce': secrets.token_hex(16)}


# Reuse IDs, titles and agent paths across packages to detect accidental sharing.
LOCAL, PENDING, EXTERNAL, UNKNOWN, MALFORMED = range(81001, 81006)
INSTANCE = 'a1' * 16
WORKSPACE = 'product-fixture'
HTML = f'/workspaces/{WORKSPACE}/artifacts/isolation.fixture.html'
ATTACHMENT = f'/workspaces/{WORKSPACE}/attachments/persisted/fixture_note.txt'
DATABASE = 'databases/chat_history.db'
PREFERENCES = 'shared_prefs/FlutterSharedPreferences.xml'


def files(product):
    """Agent files, private app state and a non-executable old host sentinel."""
    data = {
        'files/agent' + HTML: (
            '<output id="value"></output><script>artifact.storage.get("owner").then('
            'owner=>document.getElementById("value").textContent=owner)</script>'),
        f'files/application-data/{LOCAL}/{INSTANCE}.json': json.dumps({'owner': product}),
        'files/agent' + ATTACHMENT: f'{product} fixture attachment',
        'files/agent/memories/MEMORY.md': '- [Fixture](fixture.md)\n',
        'files/agent/memories/fixture.md': (
            f'---\nname: Fixture\ndescription: Test memory\ntype: project\n---\n{product}\n'),
    }
    if product == 'standard':
        data['no_backup/dsh/home/fixture-marker'] = 'old-host'
    return data


def preferences(product):
    """Synthetic model selection and editable checkpoint. No usable credential."""
    model = 'fixture-' + product
    values = {
        f'flutter.chat.recovery.{LOCAL}.draft': {
            'text': f'{product} unsent', 'base': 0, 'extent': 0, 'commands': [], 'photos': []},
        'flutter.llm.selection_json': {'selected_provider_id': 'fixture', 'selected_model_id': model},
        'flutter.llm.providers_json': [{
            'id': 'fixture', 'name': 'Fixture', 'baseUrl': 'https://offline.invalid/v1',
            'apiStyle': 'chatCompletions', 'apiKey': '', 'models': [{'id': model}]}],
    }
    if product == 'standard':
        values['flutter.dsh.api_key'] = 'fixture-not-a-key'
    return values


def rows(product, now):
    """Persist the same v19 message, event and step identities as the app."""
    local = (LOCAL, 'Local fixture', 'local_agent', None)
    pending = (PENDING, 'Pending fixture', 'local_agent', None)
    binding = json.dumps(['android-dsh:fixture', 'fixture-session'])
    groups = [local, pending]
    if product == 'standard':
        groups.extend([(EXTERNAL, 'External fixture', 'dsh', binding),
                       (UNKNOWN, 'Unknown fixture', 'fixture-unknown', 'opaque'),
                       (MALFORMED, 'Malformed fixture', '', binding)])
    for index, (gid, title, backend, ref) in enumerate(groups):
        # A newer unavailable record should not displace the newest usable local chat.
        latest = now - 100 if gid == PENDING else now + index
        yield 'chat_groups', dict(id=gid, title=title, created_at=now-200,
                                  last_message_at=latest, backend_id=backend,
                                  backend_session_id=ref, workspace_id=WORKSPACE if gid == LOCAL else None)

    yield 'session_runtime_configs', dict(
        group_id=LOCAL, provider_id='fixture', model_id='fixture-' + product,
        provider_style='openaiChatCompletions', updated_at=now)
    app = dict(artifactId='isolation', title='Stored value', type='html',
               instanceId=INSTANCE, sourcePath=HTML, uses=[])
    question = dict(questions=[dict(id='fixture', header='Fixture', question='Choose a colour',
                                    multiSelect=False, options=[dict(label='Red'), dict(label='Blue')])])
    for gid, invocation, request, result in (
        (LOCAL, 'create_application', f'{product} application', dict(
            agentTurnId=LOCAL, toolName='create_application', status='success', data=app)),
        (PENDING, 'ask_user_question', 'Ask a question', dict(
            agentTurnId=PENDING, type='prompt', stepId=PENDING, status='awaitingResponse', **question)),
    ):
        waiting = gid == PENDING
        when = now - (101 if waiting else 1)
        yield 'chat_turns', dict(
            id=gid, group_id=gid, user_input=request, created_at=when, updated_at=when+1,
            status='awaitingUserInteraction' if waiting else 'completed',
            completed_at=None if waiting else when+1)
        yield 'chat_turn_steps', dict(
            id=gid, turn_id=gid, step_index=0, tool_name=invocation,
            tool_args_json=json.dumps(question if waiting else {'title': app['title']}),
            status='planned' if waiting else 'completed', created_at=when, updated_at=when+1,
            result_json=None if waiting else json.dumps(app))
        prompt = dict(agentTurnId=gid, messageId=gid*2, userMessageKind='start')
        for sequence, role, content, kind, event, payload in (
            (0, 'user', request, 'plainText', 'userMessage', prompt),
            (1, 'assistant', 'Choose a colour' if waiting else app['title'],
             'askUserQuestionPrompt' if waiting else 'toolResult',
             'assistantQuestionPrompt' if waiting else 'toolResult', result),
        ):
            common = dict(group_id=gid, role=role, payload_json=json.dumps(payload))
            yield 'messages', dict(id=gid*2+sequence, text=content, timestamp=when+sequence,
                                   content_type=kind, status='completed', **common)
            yield 'chat_events', dict(turn_id=gid, sequence=sequence, event_type=event,
                                      content=content, created_at=when+sequence, **common)
    yield 'artifact_registry', dict(
        group_id=LOCAL, artifact_id=app['artifactId'], title=app['title'], type='html',
        source_path=HTML, origin_turn_id=LOCAL, created_at=now, last_updated_at=now)
    body = files(product)['files/agent' + ATTACHMENT]
    yield 'message_attachments', dict(
        message_id=LOCAL*2, local_attachment_id='fixture', kind='document', source='localFile',
        file_name='note.txt', mime_type='text/plain', byte_size=len(body.encode()),
        local_path=ATTACHMENT, status='ready', created_at=now, updated_at=now,
        provider_file_ref_json=json.dumps({'text': body, 'truncated': False}))


def check_database(db, product, now, *, seed=False):
    """Seed only the empty schema created by this build; reject unexpected rows."""
    require(db.execute('PRAGMA user_version').fetchone() == (19,), 'Unexpected database version')
    expected = list(rows(product, now))
    counts = Counter(table for table, _ in expected)
    if seed:
        for table in counts:
            require(not db.execute(f'SELECT 1 FROM {table} LIMIT 1').fetchone(),
                    f'Expected empty {table}')
        for table, row in expected:
            db.execute(f"INSERT INTO {table} ({','.join(row)}) VALUES ({','.join('?' * len(row))})",
                       tuple(row.values()))
    for table, count in counts.items():
        require(db.execute(f'SELECT count(*) FROM {table}').fetchone() == (count,),
                f'Unexpected {table} count')
    for table, row in expected:
        conditions = ' AND '.join(f'{key} IS ?' for key in row)
        require(db.execute(f'SELECT 1 FROM {table} WHERE {conditions}', tuple(row.values())).fetchone(),
                f'Changed {product} {table} row')
    require(not db.execute('PRAGMA foreign_key_check').fetchone(), 'Broken fixture reference')


def bootstrap(device, package):
    """Wait for a new real bootstrap without exporting or printing the app log."""
    log = 'files/logs/app.log'
    def count():
        raw = device.private(package, f'if test -f {log}; then grep -Fc bootstrap.ready {log} || :; fi')
        return int(raw.strip() or '0')

    device.shell('am force-stop ' + package)
    initial = count()
    try:
        # am start -W can time out before the first frame on a busy emulator.
        # Require a new bootstrap.ready from this sandbox and a running PID.
        result = device.shell(f'am start -n {package}/{STANDARD}.MainActivity')
        require('Starting: Intent' in result and 'Error:' not in result, 'Activity launch failed')
        for _ in range(120):
            time.sleep(.5)
            if count() > initial:
                # Give the chat controller time to restore the selected session.
                time.sleep(1)
                require(device.shell(f'pidof {package}'), 'App exited during bootstrap')
                return
        raise Refused('Timed out waiting for bootstrap.ready')
    finally:
        device.shell('am force-stop ' + package)


def create(device, package, path, content):
    """Create a known relative test path once, never clobber a pre-existing file."""
    device.private(package, f'set -eC; mkdir -p {Path(path).parent}; cat > {path}', content)


def database(device, package, product, now, *, seed=False):
    # A force-stopped process can leave a WAL. Read its committed changes before
    # making the one-time synthetic copy; don't depend on sqlite3 on the device.
    with TemporaryDirectory() as temp:
        target = Path(temp) / 'fixture.db'
        for suffix in ('', '-wal', '-journal'):
            path = DATABASE + suffix
            data = device.private(package, f'if test -f {path}; then cat {path}; fi')
            if data:
                Path(str(target) + suffix).write_bytes(data)
        require(target.is_file(), 'App did not create the history database')
        with closing(sqlite3.connect(target)) as db, db:
            check_database(db, product, now, seed=seed)
        if seed:
            create(device, package, DATABASE + '.fixture', target.read_bytes())
            # Retain the empty original and any sidecars in the test sandbox.
            device.private(package, f'set -e; for f in {DATABASE} {DATABASE}-wal {DATABASE}-shm '
                           f'{DATABASE}-journal; do if test -f "$f"; then mv "$f" "$f.empty"; fi; '
                           f'done; mv {DATABASE}.fixture {DATABASE}')


def verify(device, package, product, now):
    database(device, package, product, now)
    for path, value in files(product).items():
        require(device.private(package, 'cat ' + path) == value.encode(), f'Changed {product} fixture file')
    prefs = XML.fromstring(device.private(package, 'cat ' + PREFERENCES))
    for key, value in preferences(product).items():
        text = prefs.findtext(f"string[@name='{key}']")
        require(text is not None and (text if isinstance(value, str) else json.loads(text)) == value,
                f'Changed {product} preference')
    if package == LABS:
        require(prefs.find("string[@name='flutter.dsh.api_key']") is None,
                'Labs inherited baseline setup')
        device.private(package, 'test ! -e no_backup/dsh/home/fixture-marker')


def seed_package(device, package, product, state):
    """Claim only a never-launched debug app, then initialize and inspect it."""
    owner = f"{state['nonce']}:{product}".encode()
    # Reject prior launches, OS-restored data, and a previous owner's marker
    # before starting the app or copying anything out of its private storage.
    device.private(package, 'for x in databases/* shared_prefs/* files/* no_backup/* '
                   f'{MARKER}; do test ! -e "$x" || exit 1; done')
    create(device, package, MARKER, owner)
    prefs = XML.Element('map')
    XML.SubElement(prefs, 'boolean', name='flutter.llm.providers_seeded', value='true')
    for key, value in preferences(product).items():
        node = XML.SubElement(prefs, 'string', name=key)
        node.text = value if isinstance(value, str) else json.dumps(value)
    create(device, package, PREFERENCES, XML.tostring(prefs))
    bootstrap(device, package)
    now = int(device.shell('date +%s')) * 1000
    database(device, package, product, now, seed=True)
    for path, value in files(product).items():
        create(device, package, path, value.encode())
    verify(device, package, product, now)
    print(f'{product}: empty initial database, seeded synthetic history and private files')
    return now


def identity(device, package):
    uid = int(device.private(package, 'id -u'))
    require(uid >= 10000, 'Unexpected UID')
    apk = device.shell('pm path ' + package)
    require(re.fullmatch(r'package:/[a-zA-Z0-9_/.=~+-]+/base\.apk', apk), 'Expected a single APK')
    digest = device.shell('sha256sum ' + shlex.quote(apk[8:])).split()[0]
    require(re.fullmatch('[a-f0-9]{64}', digest), 'Invalid APK digest')
    print(f'{package}: UID={uid} SHA256={digest}')
    return uid, digest


def exercise(device, state, step):
    require((state['serial'], state['boot']) == (device.serial, device.boot)
            and re.fullmatch('[0-9a-f]{32}', state['nonce']), 'Wrong emulator or boot')
    installed = device.installed()
    require(STANDARD in installed, 'Expected baseline package')
    uid, digest = identity(device, STANDARD)
    if step == 'seed' and 'baseline' not in state:
        require(LABS not in installed, 'Install Labs only after Standard verification')
        timestamp = seed_package(device, STANDARD, 'standard', state)
        state.update(uid=uid, baseline=digest, standard_time=timestamp)
        return
    require(uid == state.get('uid'), 'Baseline identity lost')
    require(device.private(STANDARD, 'cat ' + MARKER) == (state['nonce'] + ':standard').encode(),
            'Missing baseline ownership marker')
    if step == 'seed':
        require(digest == state['baseline'], 'Baseline already replaced')
    elif step == 'verify-recovery':
        require('standard' in state and digest != state['standard'], 'Recovery build not installed')
    else:
        require(digest != state['baseline'], 'Original build still installed')
    if step != 'seed':
        bootstrap(device, STANDARD)
    verify(device, STANDARD, 'standard', state['standard_time'])
    if step == 'verify-standard':
        state['standard'] = digest
    if step != 'verify-labs':
        return
    require(LABS in installed and digest == state.get('standard'), 'Verify Standard before Labs')
    labs_uid, _ = identity(device, LABS)
    require(labs_uid != uid, 'Unexpected shared UID')
    if 'labs_uid' not in state:
        timestamp = seed_package(device, LABS, 'labs', state)
        state.update(labs_uid=labs_uid, labs_time=timestamp)
    require(labs_uid == state['labs_uid']
            and device.private(LABS, 'cat ' + MARKER) == (state['nonce'] + ':labs').encode(),
            'Missing Labs ownership marker')
    bootstrap(device, LABS)
    verify(device, LABS, 'labs', state['labs_time'])
    bootstrap(device, STANDARD)
    verify(device, STANDARD, 'standard', state['standard_time'])
    print('Distinct UIDs, matching group IDs, independent content after cold starts')


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('step', choices=['begin', 'seed', 'verify-standard', 'verify-labs', 'verify-recovery'])
    parser.add_argument('--serial', required=True)
    parser.add_argument('--state', required=True, type=Path)
    args = parser.parse_args()
    path = args.state
    require(path.resolve().is_relative_to(Path('build').resolve()) and path.suffix == '.json'
            and not path.is_symlink(), 'Use a dedicated build/*.json state file')
    device = Emulator(args.serial)
    if args.step == 'begin':
        state = begin(device)
        path.parent.mkdir(parents=True, exist_ok=True)
        with path.open('x') as output:
            json.dump(state, output)
    else:
        state = json.loads(path.read_text())
        exercise(device, state, args.step)
        path.write_text(json.dumps(state))
    print(f'{args.step} passed')


if __name__ == '__main__':
    try:
        main()
    except Refused as error:
        raise SystemExit(str(error)) from None
    except (OSError, ValueError, KeyError, subprocess.SubprocessError, sqlite3.Error,
            XML.ParseError) as error:
        raise SystemExit(f'Fixture stopped ({type(error).__name__})') from None
