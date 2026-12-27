"""Adversarial cases for the history check, using the Flutter JSON event format."""

import json
from pathlib import Path
import tempfile
import unittest

from check_history import audit, check_prerequisites, completed_tests


SUITE = 'test/example_test.dart'
TITLE = 'chat handles a delayed response'


def report():
    """Model a successful Flutter run with one visible test."""
    return [
        {'type': 'suite', 'suite': {'id': 0, 'path': SUITE}},
        {'type': 'testStart', 'test': {'id': 1, 'suiteID': 0, 'name': TITLE}},
        {'type': 'testDone', 'testID': 1, 'result': 'success'},
        {'type': 'done', 'success': True},
    ]


class ReportTests(unittest.TestCase):
    def test_only_executed_cases_count(self):
        events = report()
        for i, flag in enumerate(('hidden', 'skipped', 'metadata'), 2):
            case = {'id': i, 'suiteID': 0, 'name': flag}
            done = {'type': 'testDone', 'testID': i, 'result': 'success'}
            if flag == 'metadata':
                case['metadata'] = {'skip': True}
            else:
                done[flag] = True
            events[-1:-1] = [{'type': 'testStart', 'test': case}, done]
        self.assertEqual(completed_tests(map(json.dumps, events)), {SUITE: {TITLE}})

    def test_incomplete_failed_and_concatenated_reports_fail(self):
        events = report()
        for invalid in [
            events[:-1],
            events + events,
            events[:2] + events[-1:],
            events[:-1] + [{'type': 'done', 'success': False}],
            events[:2] + [dict(events[2], result='failure'), events[-1]],
        ]:
            with self.subTest(events=invalid), self.assertRaises(ValueError):
                completed_tests(map(json.dumps, invalid))

    def test_every_prerequisite_must_actually_succeed(self):
        passed = ['analyze=success', 'android=success', 'paths=success', 'lockfile=success']
        check_prerequisites(passed)
        for invalid in ([], passed[:-1], passed[1:] + ['analyze=skipped'], passed + passed):
            with self.subTest(results=invalid), self.assertRaises(ValueError):
                check_prerequisites(invalid)


def row(number, target=SUITE, title=TITLE):
    return f'abc1234\tdefect {number}\t{target}\t{title}\tassertion {number}\n'


class InventoryTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.passed = completed_tests(map(json.dumps, report()))

    def verify(self, rows, minimum=1):
        (self.root / 'examples.tsv').write_text(''.join(rows), encoding='utf8')
        return audit(self.root, self.passed, {'examples': minimum})

    def test_threshold_without_rounding(self):
        valid = [row(i) for i in range(9)]
        self.assertEqual(self.verify(valid + [row(9, '-', '-')]), (9, 10))
        with self.assertRaisesRegex(ValueError, '90%'):
            self.verify(valid + [row(9, '-', '-'), row(10, '-', '-')])

    def test_missing_exact_mapping_is_fatal_even_above_threshold(self):
        valid = [row(i) for i in range(20)]
        for invalid in (row(20, title='delayed response'), row(20, 'test/other_test.dart'),
                        row(20, '@unregistered', '-'), row(20, '-', TITLE)):
            with self.subTest(row=invalid), self.assertRaisesRegex(ValueError, 'no passing test'):
                self.verify(valid + [invalid])

    def test_valid_static_check_and_mirrored_revisions(self):
        static = row(1, '@analyze', '-').replace('abc1234', 'abc1234,af00123')
        self.assertEqual(self.verify([static]), (1, 1))

    def test_empty_shrunk_duplicate_or_malformed_inventories_fail(self):
        for rows in ([], [row(0)], [row(0), row(0)], [row(0), 'invalid\n'],
                     [row(0), row(1).replace('abc1234', 'invalid')]):
            with self.subTest(rows=rows), self.assertRaises(ValueError):
                self.verify(rows, minimum=2)
