"""Exercise the upgrade drill against disposable folders and the v19 schema."""

import importlib.util
from pathlib import Path
import re
import sqlite3
import subprocess
import tempfile
import unittest
from unittest.mock import patch


ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location('fixture', ROOT / 'scripts/android_product_fixture.py')
fixture = importlib.util.module_from_spec(spec)
spec.loader.exec_module(fixture)


class OfflineSandbox:
    """Use local sh for private file operations only. No ADB or Android SDK."""

    serial = 'emulator-5554'
    boot = 'a' * 36

    def __init__(self, root):
        self.root = root
        self.packages = {}
        self.started = []

    def installed(self):
        return set(self.packages)

    def install(self, package, digest):
        self.packages[package] = digest
        (self.root / package).mkdir(exist_ok=True)

    def shell(self, command):
        if command == 'date +%s':
            return '1800000000'
        if command.startswith('pm path '):
            return 'package:/data/app/' + command.split()[-1] + '/base.apk'
        if command.startswith('sha256sum '):
            return self.packages[command.split('/')[-2]]
        raise AssertionError(command)

    def private(self, package, command, data=None):
        if command == 'id -u':
            return b'10123' if package == fixture.STANDARD else b'10124'
        result = subprocess.run(['sh', '-c', command], cwd=self.root / package,
                                input=data or b'', capture_output=True)
        fixture.require(result.returncode == 0, 'private operation refused')
        return result.stdout

    def bootstrap(self, package):
        self.started.append(package)
        db_file = self.root / package / fixture.DATABASE
        if db_file.exists():
            return
        db_file.parent.mkdir()
        # Execute the app's actual create statements, including FK constraints.
        source = (ROOT / 'lib/database/database_helper.dart').read_text()
        db = sqlite3.connect(db_file)
        try:
            statements = re.findall(r'CREATE TABLE .*?\(.*?\n +\)', source, re.S)
            for statement in dict.fromkeys(s.replace('CREATE TABLE ', 'CREATE TABLE IF NOT EXISTS ')
                                            if 'IF NOT EXISTS' not in s else s for s in statements):
                db.execute(statement)
            db.execute('PRAGMA user_version=19')
        finally:
            db.close()


class UpgradeDrillTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.device = OfflineSandbox(Path(folder.name))
        self.state = fixture.begin(self.device)
        self.device.install(fixture.STANDARD, 'b' * 64)
        fake = patch.object(fixture, 'bootstrap', lambda dev, name: dev.bootstrap(name))
        fake.start()
        self.addCleanup(fake.stop)

    def run_phase(self, step):
        fixture.exercise(self.device, self.state, step)

    def test_existing_sandbox_and_wrong_device_are_never_adopted(self):
        with patch.object(fixture.subprocess, 'run') as adb:
            with self.assertRaises(fixture.Refused):
                fixture.Emulator('physical')
            adb.assert_not_called()
        with self.assertRaises(fixture.Refused):
            fixture.begin(self.device)
        old_data = self.device.root / fixture.STANDARD / fixture.DATABASE
        old_data.parent.mkdir()
        old_data.write_bytes(b'occupied')
        with self.assertRaises(fixture.Refused):
            self.run_phase('seed')
        self.assertEqual(old_data.read_bytes(), b'occupied')
        self.assertFalse((self.device.root / fixture.STANDARD / fixture.MARKER).exists())
        self.device.boot = 'different'
        with self.assertRaisesRegex(fixture.Refused, 'boot'):
            self.run_phase('seed')
        self.assertFalse(self.device.started)

    def test_same_ids_different_private_content_and_reentrant_checks(self):
        self.run_phase('seed')
        self.run_phase('seed')
        self.assertEqual(self.device.started, [fixture.STANDARD])
        with self.assertRaisesRegex(fixture.Refused, 'Original build'):
            self.run_phase('verify-standard')
        self.device.install(fixture.STANDARD, 'c' * 64)
        self.run_phase('verify-standard')
        self.device.install(fixture.LABS, 'd' * 64)
        self.run_phase('verify-labs')
        self.run_phase('verify-labs')
        self.device.install(fixture.STANDARD, 'b' * 64)
        self.run_phase('verify-recovery')
        app = f'files/application-data/{fixture.LOCAL}/{fixture.INSTANCE}.json'
        left = self.device.root / fixture.STANDARD / app
        right = self.device.root / fixture.LABS / app
        self.assertNotEqual(left.read_bytes(), right.read_bytes())
        right.write_bytes(left.read_bytes())
        with self.assertRaisesRegex(fixture.Refused, 'Changed labs'):
            fixture.verify(self.device, fixture.LABS, 'labs', self.state['labs_time'])

    def test_external_rebinding_and_missing_marker_block_verification(self):
        self.run_phase('seed')
        self.device.install(fixture.STANDARD, 'c' * 64)
        root = self.device.root / fixture.STANDARD
        db = sqlite3.connect(root / fixture.DATABASE)
        with db:
            db.execute("UPDATE chat_groups SET backend_id='local_agent' WHERE id=?", (fixture.EXTERNAL,))
        db.close()
        with self.assertRaisesRegex(fixture.Refused, 'chat_groups'):
            self.run_phase('verify-standard')
        (root / fixture.MARKER).write_text('different')
        self.device.started.clear()
        with self.assertRaisesRegex(fixture.Refused, 'ownership'):
            self.run_phase('verify-standard')
        self.assertFalse(self.device.started)
