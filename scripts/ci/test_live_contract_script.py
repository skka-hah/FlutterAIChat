"""Exercise live contract selection offline, with no access to a real SDK or credentials."""

import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]
MOCK = 'test/models/llm/configurable_http_llm_test.dart'
STUB = '''#!/usr/bin/env python3
import json, os, sys
if sys.argv[1:] == ['--version']:
    print('Flutter ' + os.environ['VERSION'] + ' • channel stable')
    sys.exit()
with open(os.environ['CALLS'], 'a') as log:
    print(json.dumps([os.path.basename(sys.argv[0]), sys.argv[1:],
                      {k: v for k, v in os.environ.items() if k.startswith('HEADLESS_LIVE_PROVIDER_')},
                      os.environ.get('LIVE_LLM_LOCAL_DEFAULTS_PATH')]), file=log)
if os.environ.get('FAIL', 'none') in sys.argv[-1]:
    sys.exit(7)
'''


class LiveContractScriptTests(unittest.TestCase):
    """Run the same wrapper from outside its checkout on macOS and Linux."""

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name).resolve()
        self.script = self.root / 'scripts/run_live_llm_contract_tests.sh'
        self.script.parent.mkdir()
        shutil.copy(ROOT / 'scripts' / self.script.name, self.script)
        shutil.copy(ROOT / '.fvmrc', self.root)
        self.version = json.loads((self.root / '.fvmrc').read_text())['flutter']
        self.calls = self.root / 'calls'
        for name in ('cat', 'head', 'dirname', 'env', 'python3'):
            (self.root / name).symlink_to(shutil.which(name))
        for name in ('flutter', 'fvm'):
            tool = self.root / name
            tool.write_text(STUB)
            tool.chmod(0o755)

    def invoke(self, *args, status=0, **overrides):
        self.calls.unlink(missing_ok=True)
        env = {'PATH': str(self.root), 'CALLS': str(self.calls), 'VERSION': self.version, **overrides}
        result = subprocess.run(['/bin/bash', self.script, *args], env=env, cwd=self.script.parent,
                                text=True, capture_output=True)
        self.assertEqual(result.returncode, status, result.stderr)
        self.assertNotIn(str(self.root), result.stdout + result.stderr)
        return [json.loads(row) for row in self.calls.read_text().splitlines()] if self.calls.exists() else []

    def test_native_sdk_runs_mock_once_then_selects_a_suite_for_each_id(self):
        defaults = str(self.root / 'private defaults.json')
        custom = 'my-openai $(echo sentinel)'
        calls = self.invoke('minimax-openai', '--api-style', 'responses', custom,
                            'minimax-anthropic', LIVE_LLM_LOCAL_DEFAULTS_PATH=defaults)
        self.assertEqual(calls[0], ['flutter', ['test', MOCK], {}, defaults])
        self.assertEqual(len(calls), 4)
        for call, suite, provider in zip(calls[1:], ['chat_completions', 'responses', 'anthropic'],
                                         ['minimax-openai', custom, 'minimax-anthropic']):
            target = f'test/integration/chat_send_live/chat_send_live_{suite}_test.dart'
            self.assertTrue((ROOT / target).is_file())
            self.assertEqual(call, ['flutter', ['test', '--tags', 'live-headless-agent', target],
                                    {'HEADLESS_LIVE_PROVIDER_' + suite.upper(): provider}, defaults])

    def test_wrong_sdk_uses_fvm_or_stops_before_tests(self):
        calls = self.invoke('--api-style', 'chat-completions', 'custom', 'my-responses',
                            '--api-style', 'anthropic', 'other', VERSION=self.version + '0')
        self.assertEqual(len(calls), 4)
        for command, args, _, _ in calls:
            self.assertEqual((command, args[:2]), ('fvm', ['flutter', 'test']))
        (self.root / 'fvm').unlink()
        self.assertEqual(self.invoke('deepseek-openai', VERSION='0.0.0', status=1), [])

    def test_invalid_arguments_never_start_a_partial_live_run(self):
        for args in [(), ('minimax-openai', 'unknown'), ('--api-style', 'bogus', 'my-openai'),
                     ('--api-style', 'responses'), ('--api-style', 'anthropic', '  ')]:
            with self.subTest(args=args):
                self.assertEqual(self.invoke(*args, status=1), [])

    def test_mock_or_live_failure_stops_the_sequence(self):
        for failure, count in [('configurable_http_llm', 1), ('chat_send_live_responses', 2)]:
            calls = self.invoke('my-responses', 'deepseek-openai', FAIL=failure, status=7)
            self.assertEqual(len(calls), count)
