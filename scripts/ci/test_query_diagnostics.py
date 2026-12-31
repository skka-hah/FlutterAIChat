"""Check the diagnostics query without accessing the user's account."""

import argparse
import contextlib
import importlib.util
import io
import json
from datetime import datetime, timezone
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
from urllib.error import HTTPError


ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location(
    "query_diagnostics", ROOT / "scripts/query_diagnostics.py"
)
query = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(query)
NOW = datetime(2026, 12, 29, 15, 0, tzinfo=timezone.utc)


class QueryDiagnosticsTests(unittest.TestCase):
    def test_build_dimensions_are_closed_and_filterable(self):
        revision = 'a' * 40
        row = {'buildMode': 'profile', 'buildSource': 'dirty',
               'buildRevision': revision}
        self.assertEqual(list(query.safe_rows([row])), [row])
        self.assertEqual(list(query.safe_rows([{
            'buildMode': 'private', 'buildSource': 'private',
            'buildRevision': 'private',
        }])), [])
        args = query.arguments(['--build-mode', 'profile',
                                '--build-revision', revision, '--build-source', 'clean'])
        apl = query.query_payload(args, NOW)['apl']
        self.assertIn("column_ifexists('buildMode', '') == \"profile\"", apl)
        self.assertIn(revision, apl)
        self.assertIn("column_ifexists('buildSource', '') == \"clean\"", apl)

    def test_default_queries_one_hour_and_excludes_probes(self):
        args = query.arguments(["--conversation", "4001"])
        self.assertEqual(
            query.query_payload(args, NOW),
            {
                "apl": "['flutter-ai-chat'] | where conversationId == 4001"
                " | where coalesce(column_ifexists('synthetic', false), false) != true"
                " | order by _time asc | take 100",
                "startTime": "2026-12-29T14:00:00.000Z",
                "endTime": "2026-12-29T15:00:00.000Z",
            },
        )

    def test_custom_range_and_identifiers(self):
        args = query.arguments([
            "--start", "2026-12-29T15:10:00+08:00",
            "--end", "2026-12-29T15:40:00+08:00",
            "--session", "run_4001", "--request", "planner_1_2_3",
            "--turn", "2", "--run", "4", "--event", "turn.start",
            "--include-synthetic", "--limit", "9",
        ])
        payload = query.query_payload(args, NOW)
        self.assertEqual(payload["startTime"], "2026-12-29T07:10:00.000Z")
        self.assertEqual(payload["endTime"], "2026-12-29T07:40:00.000Z")
        self.assertIn('where sessionId == "run_4001"', payload["apl"])
        self.assertIn('where requestId == "planner_1_2_3"', payload["apl"])
        self.assertIn("where turnId == 2 | where runId == 4", payload["apl"])
        self.assertIn('where event == "turn.start"', payload["apl"])
        self.assertNotIn("synthetic", payload["apl"])
        self.assertTrue(payload["apl"].endswith("take 9"))

    def test_rejects_unsafe_filters_and_invalid_time_range(self):
        with self.assertRaises(argparse.ArgumentTypeError):
            query.timestamp("2026-12-29T15:00:00")
        with self.assertRaises(argparse.ArgumentTypeError):
            query.string_id("sessionId")('run_123" | take 999')
        with self.assertRaises(argparse.ArgumentTypeError):
            query.enum_filter("event")('turn.start" | take 999')
        args = query.arguments(["--start", "2026-12-29T15:01:00Z"])
        with self.assertRaisesRegex(query.QueryError, "Start time must precede"):
            query.query_payload(args, NOW)

    def test_filters_only_safe_values_and_deduplicates(self):
        rows = query.decode_table({
            "tables": [{
                "fields": [
                    {"name": "eventId"}, {"name": "event"}, {"name": "synthetic"},
                    {"name": "elapsedMs"}, {"name": "message"}, {"name": "toolName"},
                ],
                "columns": [
                    ["32-1", "32-1", "32-2", "32-3"],
                    ["turn.start", "turn.start", "turn.start", "sensitive arbitrary text"],
                    [None, None, True, None],
                    [0, 0, 0, True],
                    ["raw message", "raw message", "probe", "raw message"],
                    ["Read", "Read", "Read", "unregistered tool"],
                ],
            }],
        })
        clean = list(query.safe_rows(rows))
        self.assertEqual(
            clean,
            [
                {"eventId": "32-1", "event": "turn.start", "elapsedMs": 0, "toolName": "Read"},
                {"eventId": "32-3"},
            ],
        )
        self.assertEqual(
            len(list(query.safe_rows(rows, include_synthetic=True, include_duplicates=True))),
            4,
        )

    def test_rejects_ragged_columns(self):
        with self.assertRaisesRegex(query.QueryError, "invalid table"):
            query.decode_table({
                "tables": [{"fields": [{"name": "a"}, {"name": "b"}], "columns": [[1], []]}],
            })

    def test_agent_failure_and_retry_fields_are_closed(self):
        args = query.arguments(["--failure-reason", "tool_failure_limit_reached"])
        self.assertIn(
            "column_ifexists('failureReason', '') == \"tool_failure_limit_reached\"",
            query.query_payload(args, NOW)["apl"],
        )
        self.assertEqual(list(query.safe_rows([
            {"event": "tool.paused", "toolName": "create_personal_task",
             "failureReason": "tool_failure_limit_reached", "message": "private"},
            {"event": "planner.retry_scheduled", "attempt": 2,
             "retryDelayMs": 800, "failureReason": "private"},
        ])), [
            {"event": "tool.paused", "toolName": "create_personal_task",
             "failureReason": "tool_failure_limit_reached"},
            {"event": "planner.retry_scheduled", "attempt": 2, "retryDelayMs": 800},
        ])

    def test_reads_only_the_fixed_credentials_file(self):
        with tempfile.TemporaryDirectory() as folder:
            home = Path(folder)
            with patch.object(query.Path, "home", return_value=home):
                config = home / ".config" / "flutteraichat" / "axiom" / "query.json"
                self.assertEqual(query.credential_path(), config)
                config.parent.mkdir(parents=True)
                config.write_text('{"token":"fixture-token"}', encoding="utf-8")
                self.assertEqual(query.load_token(), "fixture-token")
                config.write_text('{"token":"fixture-token\\nheader"}', encoding="utf-8")
                with self.assertRaisesRegex(query.QueryError, "valid token"):
                    query.load_token()

    def test_posts_only_to_the_query_endpoint_and_blocks_redirects(self):
        reply = io.BytesIO(b'{"tables":[]}')
        payload = query.query_payload(query.arguments([]), NOW)
        with patch.object(query, "build_opener") as create_opener:
            opener = create_opener.return_value
            opener.open.return_value = reply
            self.assertEqual(query.fetch_rows(payload, "fixture-token"), [])
            request = opener.open.call_args.args[0]
            self.assertEqual(request.full_url,
                             "https://us-east-1.aws.edge.axiom.co/v1/query/_apl?format=tabular")
            self.assertEqual(request.get_method(), "POST")
            self.assertEqual(request.get_header("Authorization"), "Bearer fixture-token")
            self.assertEqual(json.loads(request.data), payload)
            no_redirect = create_opener.call_args.args[0]
            self.assertIsNone(
                no_redirect.redirect_request(request, None, 307, "", {}, "https://else.invalid")
            )

    def test_http_error_does_not_print_body_or_token(self):
        output = io.StringIO()
        errors = io.StringIO()
        error = HTTPError(query.QUERY_URL, 403, "fixture-token", {},
                          io.BytesIO(b"sensitive response"))
        with (
            patch.object(query, "load_token", return_value="fixture-token"),
            patch.object(query, "build_opener") as create_opener,
            contextlib.redirect_stdout(output),
            contextlib.redirect_stderr(errors),
        ):
            create_opener.return_value.open.side_effect = error
            self.assertEqual(query.main([]), 1)
        self.assertEqual(output.getvalue(), "")
        self.assertEqual(errors.getvalue(), "Axiom query failed (HTTP 403).\n")


if __name__ == "__main__":
    unittest.main()
