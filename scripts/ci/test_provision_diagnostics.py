"""Verify mobile credential scope and private transfer without a device."""

import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import provision_diagnostics as provision  # noqa: E402


class ProvisionDiagnosticsTests(unittest.TestCase):
    def test_rejects_read_access_extra_datasets_and_nonprivate_files(self):
        with tempfile.TemporaryDirectory() as folder, patch.object(
                Path, "home", return_value=Path(folder)):
            file = Path(folder) / ".config/flutteraichat/axiom/ingest.json"
            file.parent.mkdir(parents=True)
            token = "xaat-" + "a" * 36
            record = {"token": token, "datasetCapabilities": {
                "flutter-ai-chat": {"ingest": ["create"]}}}
            file.write_text(json.dumps(record))
            file.chmod(0o600)
            self.assertEqual(provision.read_credential(), token.encode())
            for extra in [
                {"datasetCapabilities": {"flutter-ai-chat": {"query": ["read"]}}},
                {"datasetCapabilities": {"*": {"ingest": ["create"]}}},
                {"orgCapabilities": {"apiTokens": ["create"]}},
                {"viewCapabilities": {"*": {"query": ["read"]}}},
                {"token": token + "\ninjected"},
            ]:
                file.write_text(json.dumps({**record, **extra}))
                with self.assertRaises(ValueError):
                    provision.read_credential()
            file.write_text(json.dumps(record))
            file.chmod(0o644)
            with self.assertRaises(ValueError):
                provision.read_credential()

    def test_android_transfers_only_via_stdin(self):
        with patch.dict(provision.os.environ, {"ANDROID_PRODUCT": "standard"}), \
                patch.object(provision.subprocess, "run") as run:
            provision.android(b"test-only-secret", "test-phone")
        command = run.call_args.args[0]
        self.assertNotIn("test-only-secret", repr(command))
        self.assertIn("run-as com.skka.ai_chat ", command[-1])
        self.assertIn("no_backup/diagnostics.token", command[-1])
        self.assertEqual(run.call_args.kwargs["input"], b"test-only-secret")

    def test_ios_transfer_file_is_temporary_and_outside_backups(self):
        def copy(command, check):
            self.assertTrue(check)
            self.assertNotIn("test-only-secret", repr(command))
            self.assertEqual(command[-1], "Library/Caches/diagnostics.token")
            self.source = Path(command[command.index("--source") + 1])
            self.assertEqual(self.source.read_bytes(), b"test-only-secret")

        with patch.object(provision.subprocess, "run", side_effect=copy):
            provision.ios(b"test-only-secret", "test-phone")
        self.assertFalse(self.source.exists())


if __name__ == "__main__":
    unittest.main()
