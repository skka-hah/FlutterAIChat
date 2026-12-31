"""Unit tests for scripts/ci/test_health_report.py."""

from contextlib import redirect_stdout
import io
import json
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
import test_health_report as thr


def _ndjson(events):
    return [json.dumps(event) for event in events]


class SanitizePathTests(unittest.TestCase):
    def test_relative_and_repo_root_paths_normalize_to_posix(self):
        root = Path('/workspace/FlutterAIChat')
        self.assertEqual(
            thr.sanitize_path('./test/services/turn_harness_test.dart', repo_root=root),
            'test/services/turn_harness_test.dart',
        )
        self.assertEqual(
            thr.sanitize_path(
                '/workspace/FlutterAIChat/test/widgets/chat_test.dart',
                repo_root=root,
            ),
            'test/widgets/chat_test.dart',
        )

    def test_foreign_runner_paths_and_file_uris_strip_machine_prefixes(self):
        root = Path('/workspace/FlutterAIChat')
        # Construct synthetic runner/local paths dynamically so this test file
        # never embeds literal machine-local path patterns.
        unix_runner = '/' + 'home' + '/runner/work/FlutterAIChat/FlutterAIChat/test/docs/a_test.dart'
        mac_local = '/' + 'Users' + '/dev/repo/integration_test/smoke_test.dart'
        win_local = 'C:\\' + 'Users' + '\\dev\\repo\\test\\models\\llm_test.dart'
        file_uri = 'file://' + unix_runner
        foreign_unknown = '/' + 'private' + '/var/folders/xx/isolated_test.dart'

        self.assertEqual(
            thr.sanitize_path(unix_runner, repo_root=root),
            'test/docs/a_test.dart',
        )
        self.assertEqual(
            thr.sanitize_path(mac_local, repo_root=root),
            'integration_test/smoke_test.dart',
        )
        self.assertEqual(
            thr.sanitize_path(win_local, repo_root=root),
            'test/models/llm_test.dart',
        )
        self.assertEqual(
            thr.sanitize_path(file_uri, repo_root=root),
            'test/docs/a_test.dart',
        )
        self.assertEqual(
            thr.sanitize_path(foreign_unknown, repo_root=root),
            'isolated_test.dart',
        )


class ParseFlutterReportTests(unittest.TestCase):
    def test_parses_suites_timings_counts_and_ignores_hidden_loaders(self):
        root = Path('/workspace/FlutterAIChat')
        events = [
            {'type': 'start', 'time': 0},
            {
                'type': 'suite',
                'suite': {'id': 0, 'path': '/workspace/FlutterAIChat/test/fast_test.dart'},
                'time': 0,
            },
            {
                'type': 'suite',
                'suite': {'id': 1, 'path': '/workspace/FlutterAIChat/test/slow_test.dart'},
                'time': 5,
            },
            # Hidden suite loader should not be counted as a test case.
            {
                'type': 'testStart',
                'test': {'id': 1, 'suiteID': 0, 'name': 'loading fast_test.dart'},
                'time': 0,
            },
            {
                'type': 'testDone',
                'testID': 1,
                'result': 'success',
                'hidden': True,
                'skipped': False,
                'time': 400,
            },
            # Lifecycle hook should not be counted as a test case.
            {
                'type': 'testStart',
                'test': {'id': 2, 'suiteID': 0, 'name': '(setUpAll)'},
                'time': 400,
            },
            {
                'type': 'testDone',
                'testID': 2,
                'result': 'success',
                'hidden': False,
                'skipped': False,
                'time': 410,
            },
            # Fast passing case (50ms).
            {
                'type': 'testStart',
                'test': {'id': 3, 'suiteID': 0, 'name': 'fast case'},
                'time': 410,
            },
            {
                'type': 'testDone',
                'testID': 3,
                'result': 'success',
                'hidden': False,
                'skipped': False,
                'time': 460,
            },
            # Skipped case via metadata.
            {
                'type': 'testStart',
                'test': {
                    'id': 4,
                    'suiteID': 0,
                    'name': 'skipped case',
                    'metadata': {'skip': True},
                },
                'time': 460,
            },
            {
                'type': 'testDone',
                'testID': 4,
                'result': 'success',
                'hidden': False,
                'skipped': False,
                'time': 465,
            },
            # Slow suite: two cases (300ms + 900ms failure = 1200ms).
            {
                'type': 'testStart',
                'test': {'id': 5, 'suiteID': 1, 'name': 'slow pass'},
                'time': 100,
            },
            {
                'type': 'testDone',
                'testID': 5,
                'result': 'success',
                'hidden': False,
                'skipped': False,
                'time': 400,
            },
            {
                'type': 'testStart',
                'test': {'id': 6, 'suiteID': 1, 'name': 'slow fail'},
                'time': 400,
            },
            {
                'type': 'testDone',
                'testID': 6,
                'result': 'failure',
                'hidden': False,
                'skipped': False,
                'time': 1300,
            },
            {'type': 'done', 'success': False, 'time': 1350},
        ]

        result = thr.parse_flutter_report(_ndjson(events), repo_root=root, top_slow=2)

        self.assertFalse(result['success'])
        self.assertEqual(result['suite_count'], 2)
        self.assertEqual(result['case_count'], 4)
        self.assertEqual(result['passed'], 2)
        self.assertEqual(result['skipped'], 1)
        self.assertEqual(result['failed'], 1)
        self.assertEqual(result['total_duration_ms'], 1350)

        self.assertEqual(
            [s['suite'] for s in result['slowest_suites']],
            ['test/slow_test.dart', 'test/fast_test.dart'],
        )
        self.assertEqual(result['slowest_suites'][0]['duration_ms'], 1200)
        self.assertEqual(result['slowest_suites'][1]['duration_ms'], 55)

        self.assertEqual(
            [(c['name'], c['duration_ms']) for c in result['slowest_cases']],
            [('slow fail', 900), ('slow pass', 300)],
        )

    def test_malformed_json_raises_value_error(self):
        with self.assertRaises(ValueError):
            thr.parse_flutter_report(['not-json'])


class StaticScanTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.test_dir = self.root / 'test'
        self.test_dir.mkdir()

    def _write(self, rel_path: str, content: str):
        path = self.test_dir / rel_path
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content, encoding='utf-8')

    def test_detects_oversized_files_duplicates_and_future_delayed(self):
        self._write(
            'services/big_test.dart',
            '\n'.join([
                'class _FakeLlmA extends BaseLLM {}',
                'class _FakeLlmB implements BaseLLM {}',
                'class _FakeWebStorage extends WebChatStorage {}',
                'class _FakeHttp extends http.BaseClient {}',
                'class _FakeEventRepo extends Fake implements ChatEventRepository {}',
                '// class _CommentedOut extends BaseLLM {}',
                '/* class _BlockCommented extends ChatStorage {} */',
                'Future<void> run() async {',
                '  await Future.delayed(Duration.zero);',
                '  await Future<void>.delayed(const Duration(milliseconds: 5));',
                '  // await Future.delayed(Duration.zero);',
                '  const note = "https://example.com // not a comment";',
                '}',
            ] + ['// filler'] * 12),
        )
        self._write(
            'services/small_test.dart',
            '\n'.join([
                'class _FakeStorage',
                '    extends ChatStorage {}',
                'class _FakeSend extends ChatSendCoordinator {}',
                'class _FakeSession extends ChatSessionCoordinator {}',
                'class _FakeSummary extends ChatSummaryController {}',
                'class _FakeTurn extends ChatTurnRepository {}',
            ]),
        )
        self._write(
            'support/helper.dart',
            'class SharedLlm extends BaseLLM {}\n',
        )

        stats = thr.scan_test_dir(self.test_dir, max_lines=10, repo_root=self.root)

        self.assertEqual(stats['test_dir'], 'test')
        self.assertEqual(stats['test_file_count'], 2)
        self.assertEqual(stats['support_file_count'], 1)
        self.assertEqual(stats['oversized_total_count'], 1)
        self.assertEqual(
            stats['oversized_files'],
            [{'path': 'test/services/big_test.dart', 'lines': 25}],
        )

        doubles = stats['duplicate_test_doubles']
        self.assertEqual(doubles['BaseLLM'], {'count': 3, 'files': 2})
        self.assertEqual(doubles['ChatStorage'], {'count': 1, 'files': 1})
        self.assertEqual(doubles['WebChatStorage'], {'count': 1, 'files': 1})
        self.assertEqual(doubles['http.BaseClient'], {'count': 1, 'files': 1})
        self.assertEqual(doubles['ChatSendCoordinator'], {'count': 1, 'files': 1})
        self.assertEqual(doubles['ChatSessionCoordinator'], {'count': 1, 'files': 1})
        self.assertEqual(doubles['ChatSummaryController'], {'count': 1, 'files': 1})
        self.assertEqual(doubles['ChatEventRepository'], {'count': 1, 'files': 1})
        self.assertEqual(doubles['ChatTurnRepository'], {'count': 1, 'files': 1})

        self.assertEqual(stats['future_delayed']['total_occurrences'], 2)
        self.assertEqual(stats['future_delayed']['file_count'], 1)
        self.assertEqual(
            stats['future_delayed']['top_files'],
            [{'path': 'test/services/big_test.dart', 'count': 2}],
        )

    def test_oversized_files_capped_at_top_15(self):
        for idx in range(18):
            self._write(f'suite_{idx:02d}_test.dart', '\n'.join(['void main() {}'] * (20 + idx)))

        stats = thr.scan_test_dir(self.test_dir, max_lines=10, repo_root=self.root)
        self.assertEqual(stats['oversized_total_count'], 18)
        self.assertEqual(len(stats['oversized_files']), 15)
        self.assertEqual(stats['oversized_files'][0]['path'], 'test/suite_17_test.dart')
        self.assertEqual(stats['oversized_files'][-1]['path'], 'test/suite_03_test.dart')


class CliAndOutputTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.test_dir = self.root / 'test'
        self.test_dir.mkdir()
        (self.test_dir / 'sample_test.dart').write_text(
            'class _MyLlm extends BaseLLM {}\nvoid main() {}\n',
            encoding='utf-8',
        )
        self.report_path = self.root / 'tests.json'
        self.report_path.write_text(
            '\n'.join(_ndjson([
                {'type': 'suite', 'suite': {'id': 0, 'path': str(self.test_dir / 'sample_test.dart')}, 'time': 0},
                {'type': 'testStart', 'test': {'id': 1, 'suiteID': 0, 'name': 'works'}, 'time': 10},
                {'type': 'testDone', 'testID': 1, 'result': 'success', 'hidden': False, 'skipped': False, 'time': 135},
                {'type': 'done', 'success': True, 'time': 150},
            ])) + '\n',
            encoding='utf-8',
        )

    def test_cli_positional_report_markdown_append_and_json_out(self):
        md_out = self.root / 'summary.md'
        md_out.write_text('### Prior CI Step\n', encoding='utf-8')
        json_out = self.root / 'out' / 'health.json'

        stdout = io.StringIO()
        with redirect_stdout(stdout):
            code = thr.main([
                str(self.report_path),
                '--test-dir', str(self.test_dir),
                '--max-lines', '1',
                '--top-slow', '5',
                '--markdown-out', str(md_out),
                '--json-out', str(json_out),
            ])

        self.assertEqual(code, 0)
        md_text = md_out.read_text(encoding='utf-8')
        self.assertTrue(md_text.startswith('### Prior CI Step\n\n## Test Health Report\n'))
        self.assertIn('test/sample_test.dart', md_text)
        self.assertIn('125 ms', md_text)
        self.assertNotIn(str(self.root), md_text)

        payload = json.loads(json_out.read_text(encoding='utf-8'))
        self.assertEqual(payload['static']['test_file_count'], 1)
        self.assertEqual(payload['static']['oversized_total_count'], 1)
        self.assertEqual(payload['runtime']['passed'], 1)
        self.assertEqual(payload['runtime']['slowest_suites'][0]['suite'], 'test/sample_test.dart')
        self.assertNotIn(str(self.root), json.dumps(payload))

    def test_cli_works_without_report_and_with_report_flag(self):
        stdout = io.StringIO()
        with redirect_stdout(stdout):
            code = thr.main(['--test-dir', str(self.test_dir)])
        self.assertEqual(code, 0)
        self.assertIn('## Test Health Report', stdout.getvalue())
        self.assertNotIn('Runtime Execution Summary', stdout.getvalue())

        stdout2 = io.StringIO()
        with redirect_stdout(stdout2):
            code2 = thr.main([
                '--report', str(self.report_path),
                '--test-dir', str(self.test_dir),
            ])
        self.assertEqual(code2, 0)
        self.assertIn('Runtime Execution Summary', stdout2.getvalue())


class RatchetBaselineTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.test_dir = self.root / 'test'
        self.test_dir.mkdir()
        self.baseline_path = self.root / 'test_health_baseline.json'

    def _write(self, rel_path: str, content: str) -> Path:
        path = self.test_dir / rel_path
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content, encoding='utf-8')
        return path

    def test_update_and_check_baseline_passes_and_exempts_shared_fakes_and_annotated_delays(self):
        self._write(
            'testing/fakes/fake_base_llm.dart',
            'class FakeBaseLLM extends BaseLLM {}\n',
        )
        self._write(
            'services/legacy_test.dart',
            '\n'.join([
                'class _LegacyLlm extends BaseLLM {}',
                'void main() {',
                '  Future<void>.delayed(Duration.zero);',
                '  // allow-real-delay: verifies real retry backoff timer',
                '  Future<void>.delayed(const Duration(milliseconds: 5));',
                '  Future.delayed(const Duration(milliseconds: 5)); // allow-real-delay: debounce',
                '}',
            ] + ['// filler'] * 10) + '\n',
        )
        self._write(
            'golden/core_golden_test.dart',
            "@Tags(['golden'])\nlibrary;\nvoid main() {}\n",
        )

        stdout = io.StringIO()
        with redirect_stdout(stdout):
            code = thr.main([
                '--test-dir', str(self.test_dir),
                '--max-lines', '10',
                '--update-baseline', str(self.baseline_path),
            ])
        self.assertEqual(code, 0)

        baseline = json.loads(self.baseline_path.read_text(encoding='utf-8'))
        self.assertEqual(baseline['max_lines'], 10)
        self.assertEqual(baseline['oversized_files'], {'test/services/legacy_test.dart': 17})
        # test/testing/ fakes are canonical and excluded from duplicate test-double tracking.
        self.assertEqual(baseline['test_doubles'], {'test/services/legacy_test.dart': {'BaseLLM': 1}})
        # Only the 1 unexempted Future.delayed call is counted.
        self.assertEqual(baseline['future_delayed'], {'test/services/legacy_test.dart': 1})

        check_out = io.StringIO()
        with redirect_stdout(check_out):
            check_code = thr.main([
                '--test-dir', str(self.test_dir),
                '--check-baseline', str(self.baseline_path),
            ])
        self.assertEqual(check_code, 0)
        self.assertIn('Test health guardrail passed', check_out.getvalue())

    def test_check_baseline_blocks_new_debt_and_untagged_golden(self):
        self._write('services/clean_test.dart', 'void main() {}\n')
        stdout = io.StringIO()
        with redirect_stdout(stdout):
            self.assertEqual(
                thr.main([
                    '--test-dir', str(self.test_dir),
                    '--max-lines', '10',
                    '--update-baseline', str(self.baseline_path),
                ]),
                0,
            )

        # Introduce all 4 violation categories.
        self._write(
            'services/new_big_test.dart',
            '\n'.join([
                'class _DupStorage implements ChatStorage {}',
                'void main() {',
                '  // allow-real-delay:',
                '  Future.delayed(Duration.zero);',
                '}',
            ] + ['// line'] * 8) + '\n',
        )
        self._write('golden/untagged_test.dart', 'void main() {}\n')

        stats = thr.scan_test_dir(self.test_dir, max_lines=10, repo_root=self.root)
        baseline = thr.load_baseline(self.baseline_path)
        violations, _ = thr.check_baseline(stats, baseline)

        self.assertEqual(len(violations), 4)
        joined = '\n'.join(violations)
        self.assertIn('[oversized] test/services/new_big_test.dart', joined)
        self.assertIn('[test-double] test/services/new_big_test.dart', joined)
        self.assertIn('[future-delayed] test/services/new_big_test.dart', joined)
        self.assertIn('[golden-tag] test/golden/untagged_test.dart', joined)

    def test_check_baseline_reports_ratchet_opportunities_when_legacy_debt_shrinks(self):
        self._write(
            'services/legacy_test.dart',
            '\n'.join(['class _OldLlm extends BaseLLM {}'] + ['// line'] * 12) + '\n',
        )
        with redirect_stdout(io.StringIO()):
            thr.main([
                '--test-dir', str(self.test_dir),
                '--max-lines', '10',
                '--update-baseline', str(self.baseline_path),
            ])

        # Clean up the legacy file completely.
        self._write('services/legacy_test.dart', 'void main() {}\n')
        check_out = io.StringIO()
        with redirect_stdout(check_out):
            code = thr.main([
                '--test-dir', str(self.test_dir),
                '--check-baseline', str(self.baseline_path),
            ])
        self.assertEqual(code, 0)
        self.assertIn('can be tightened via --update-baseline', check_out.getvalue())


if __name__ == '__main__':
    unittest.main()
