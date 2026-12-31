"""Check offline performance summary aggregation and CLI boundaries."""

import contextlib
import importlib.util
import io
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch


ROOT = Path(__file__).resolve().parents[2]
SCRIPT_PATH = ROOT / "scripts/summarize_performance.py"


def load_module():
    spec = importlib.util.spec_from_file_location("summarize_performance", SCRIPT_PATH)
    if spec is None or spec.loader is None:
        raise FileNotFoundError(SCRIPT_PATH)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class SummarizePerformanceTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.perf = load_module()

    def _find_group(self, report, **dims):
        matches = [
            group
            for group in report["groups"]
            if all(group["dimensions"].get(key) == value for key, value in dims.items())
        ]
        self.assertEqual(len(matches), 1, f"expected 1 group for {dims}, got {matches}")
        return matches[0]

    def test_groups_by_platform_product_build_protocol_purpose_and_outcome(self):
        rev_a = "a" * 40
        rev_b = "b" * 40
        rows = [
            {
                "_time": "2026-12-31T10:00:00.000Z",
                "eventId": "1-1",
                "platform": "android",
                "product": "standard",
                "buildMode": "release",
                "buildRevision": rev_a,
                "buildSource": "clean",
                "event": "llm.request.done",
                "apiStyle": "responses",
                "purpose": "planner",
                "totalMs": 820,
                "firstChunkMs": 210,
            },
            {
                "_time": "2026-12-31T10:01:00.000Z",
                "eventId": "1-2",
                "platform": "android",
                "product": "standard",
                "buildMode": "release",
                "buildRevision": rev_a,
                "buildSource": "clean",
                "event": "llm.request.failed",
                "apiStyle": "responses",
                "purpose": "planner",
                "errorType": "timeout",
            },
            {
                "_time": "2026-12-31T10:02:00.000Z",
                "eventId": "2-1",
                "platform": "iOS",
                "product": "labs",
                "buildMode": "profile",
                "buildRevision": rev_b,
                "buildSource": "dirty",
                "event": "llm.request.done",
                "apiStyle": "chatCompletions",
                "purpose": "summary",
                "totalMs": 450,
            },
            {
                "_time": "2026-12-31T10:03:00.000Z",
                "eventId": "3-1",
                "platform": "android",
                "product": "standard",
                "buildMode": "debug",
                "buildSource": "clean",  # Must downgrade to unknown without valid revision.
                "event": "llm.request.done",
                "apiStyle": "responses",
                "purpose": "planner",
                "totalMs": 600,
            },
        ]

        report = self.perf.summarize(rows)
        self.assertEqual(report["input"]["totalRows"], 4)
        self.assertEqual(report["input"]["acceptedRows"], 4)
        self.assertEqual(len(report["groups"]), 4)

        android_ok = self._find_group(
            report,
            platform="android",
            product="standard",
            buildMode="release",
            buildRevision=rev_a,
            buildSource="clean",
            apiStyle="responses",
            purpose="planner",
            outcome="succeeded",
        )
        self.assertEqual(android_ok["nonBaselineReasons"], [])
        self.assertEqual(
            android_ok["metrics"]["llm.request_total_ms"]["p50"], 820
        )
        self.assertEqual(
            android_ok["metrics"]["llm.request_first_chunk_ms"]["p50"], 210
        )

        android_failed = self._find_group(
            report,
            platform="android",
            product="standard",
            buildMode="release",
            buildRevision=rev_a,
            buildSource="clean",
            apiStyle="responses",
            purpose="planner",
            outcome="failed",
        )
        failed_metric = android_failed["metrics"]["llm.request_failed_ms"]
        self.assertEqual(failed_metric["eventCount"], 1)
        self.assertEqual(failed_metric["sampleCount"], 0)
        self.assertEqual(failed_metric["missingValueCount"], 1)
        self.assertNotIn("min", failed_metric)
        self.assertNotIn("p50", failed_metric)

        ios_dirty = self._find_group(
            report,
            platform="iOS",
            product="labs",
            buildMode="profile",
            buildRevision=rev_b,
            buildSource="dirty",
            apiStyle="chatCompletions",
            purpose="summary",
            outcome="succeeded",
        )
        self.assertIn("dirty_build_source", ios_dirty["nonBaselineReasons"])
        self.assertEqual(ios_dirty["metrics"]["llm.request_total_ms"]["p50"], 450)
        self.assertEqual(
            ios_dirty["metrics"]["llm.request_first_chunk_ms"]["missingValueCount"], 1
        )

        unverified_debug = self._find_group(
            report,
            platform="android",
            product="standard",
            buildMode="debug",
            buildRevision=None,
            buildSource="unknown",
            apiStyle="responses",
            purpose="planner",
            outcome="succeeded",
        )
        self.assertIn("debug_build", unverified_debug["nonBaselineReasons"])
        self.assertIn("missing_build_revision", unverified_debug["nonBaselineReasons"])
        self.assertIn("unknown_build_source", unverified_debug["nonBaselineReasons"])

    def test_deduplicates_event_ids_excludes_synthetic_and_strips_identifiers(self):
        rows = [
            {
                "_time": "2026-12-31T10:00:00.000Z",
                "eventId": "5-1",
                "sessionId": "run_5",
                "conversationId": 4001,
                "turnId": 12,
                "runId": 3,
                "requestId": "planner_1_2_3",
                "platform": "android",
                "product": "standard",
                "buildMode": "release",
                "event": "llm.first_chunk",
                "apiStyle": "anthropicMessages",
                "purpose": "planner",
                "firstChunkMs": 150,
                "message": "SECRET_FREE_TEXT",
                "path": "/private/secret/file.dart",
            },
            {
                "_time": "2026-12-31T10:00:00.000Z",
                "eventId": "5-1",
                "platform": "android",
                "product": "standard",
                "buildMode": "release",
                "event": "llm.first_chunk",
                "apiStyle": "anthropicMessages",
                "purpose": "planner",
                "firstChunkMs": 9999,
            },
            {
                "_time": "2026-12-31T10:00:01.000Z",
                "eventId": "5-2",
                "synthetic": True,
                "platform": "android",
                "product": "standard",
                "buildMode": "release",
                "event": "llm.first_chunk",
                "apiStyle": "anthropicMessages",
                "purpose": "planner",
                "firstChunkMs": 8888,
            },
            {
                "_time": "2026-12-31T10:00:02.000Z",
                "platform": "android",
                "product": "standard",
                "buildMode": "release",
                "event": "llm.first_chunk",
                "apiStyle": "anthropicMessages",
                "purpose": "planner",
                "firstChunkMs": 250,
            },
        ]

        report = self.perf.summarize(rows)
        self.assertEqual(report["input"]["totalRows"], 4)
        self.assertEqual(report["input"]["acceptedRows"], 2)
        self.assertEqual(report["input"]["excludedDuplicates"], 1)
        self.assertEqual(report["input"]["excludedSynthetic"], 1)
        self.assertEqual(report["input"]["missingEventId"], 1)
        self.assertGreaterEqual(report["input"]["rejectedFieldValues"], 2)

        group = self._find_group(
            report,
            platform="android",
            product="standard",
            buildMode="release",
            apiStyle="anthropicMessages",
            purpose="planner",
            outcome="in_progress",
        )
        metric = group["metrics"]["llm.first_chunk_ms"]
        self.assertEqual(metric["sampleCount"], 2)
        self.assertEqual(metric["min"], 150)
        self.assertEqual(metric["max"], 250)
        self.assertEqual(metric["p50"], 150)

        encoded = json.dumps(report)
        for forbidden in (
            "5-1",
            "5-2",
            "run_5",
            "4001",
            "planner_1_2_3",
            "SECRET_FREE_TEXT",
            "/private/secret/file.dart",
            "sessionId",
            "conversationId",
            "requestId",
        ):
            self.assertNotIn(forbidden, encoded)

    def test_percentiles_use_nearest_rank_and_require_twenty_samples_for_p95(self):
        def make_rows(count):
            return [
                {
                    "eventId": f"10-{index}",
                    "platform": "android",
                    "product": "standard",
                    "buildMode": "profile",
                    "event": "bootstrap.ready",
                    "elapsedMsSinceStart": index * 10,
                }
                for index in range(1, count + 1)
            ]

        report_19 = self.perf.summarize(make_rows(19))
        metric_19 = report_19["groups"][0]["metrics"]["bootstrap.ready_ms"]
        self.assertEqual(metric_19["sampleCount"], 19)
        self.assertEqual(metric_19["min"], 10)
        self.assertEqual(metric_19["max"], 190)
        self.assertEqual(metric_19["p50"], 100)
        self.assertNotIn("p95", metric_19)
        self.assertNotIn("p99", metric_19)

        report_20 = self.perf.summarize(make_rows(20))
        metric_20 = report_20["groups"][0]["metrics"]["bootstrap.ready_ms"]
        self.assertEqual(metric_20["sampleCount"], 20)
        self.assertEqual(metric_20["min"], 10)
        self.assertEqual(metric_20["max"], 200)
        self.assertEqual(metric_20["p50"], 100)
        self.assertEqual(metric_20["p95"], 190)
        self.assertNotIn("p99", metric_20)

        report_21 = self.perf.summarize(make_rows(21))
        metric_21 = report_21["groups"][0]["metrics"]["bootstrap.ready_ms"]
        self.assertEqual(metric_21["p50"], 110)
        self.assertEqual(metric_21["p95"], 200)
        self.assertNotIn("p99", metric_21)

    def test_missing_negative_and_boolean_values_are_counted_not_zero_filled(self):
        rows = [
            {"eventId": "20-1", "platform": "android", "product": "standard", "buildMode": "profile", "event": "bootstrap.ready"},
            {"eventId": "20-2", "platform": "android", "product": "standard", "buildMode": "profile", "event": "bootstrap.ready", "elapsedMsSinceStart": None},
            {"eventId": "20-3", "platform": "android", "product": "standard", "buildMode": "profile", "event": "bootstrap.ready", "elapsedMsSinceStart": -1},
            {"eventId": "20-4", "platform": "android", "product": "standard", "buildMode": "profile", "event": "bootstrap.ready", "elapsedMsSinceStart": True},
            {"eventId": "20-5", "platform": "android", "product": "standard", "buildMode": "profile", "event": "bootstrap.ready", "elapsedMsSinceStart": False},
            {"eventId": "20-6", "platform": "android", "product": "standard", "buildMode": "profile", "event": "bootstrap.ready", "elapsedMsSinceStart": "100"},
            {"eventId": "20-7", "platform": "android", "product": "standard", "buildMode": "profile", "event": "bootstrap.ready", "elapsedMsSinceStart": 12.5},
            {"eventId": "20-8", "platform": "android", "product": "standard", "buildMode": "profile", "event": "bootstrap.ready", "elapsedMsSinceStart": 2**31},
        ]

        empty_valid = self.perf.summarize(rows)
        metric = empty_valid["groups"][0]["metrics"]["bootstrap.ready_ms"]
        self.assertEqual(metric["eventCount"], 8)
        self.assertEqual(metric["sampleCount"], 0)
        self.assertEqual(metric["missingValueCount"], 2)
        self.assertEqual(metric["invalidValueCount"], 6)
        self.assertNotIn("min", metric)
        self.assertNotIn("max", metric)
        self.assertNotIn("p50", metric)

        with_zero = self.perf.summarize(
            rows
            + [
                {
                    "eventId": "20-9",
                    "platform": "android",
                    "product": "standard",
                    "buildMode": "profile",
                    "event": "bootstrap.ready",
                    "elapsedMsSinceStart": 0,
                }
            ]
        )
        metric_with_zero = with_zero["groups"][0]["metrics"]["bootstrap.ready_ms"]
        self.assertEqual(metric_with_zero["sampleCount"], 1)
        self.assertEqual(metric_with_zero["min"], 0)
        self.assertEqual(metric_with_zero["p50"], 0)

    def test_missing_ui_first_visible_is_never_imputed_from_final_takeover(self):
        rows = [
            {
                "eventId": "30-1",
                "platform": "iOS",
                "product": "standard",
                "buildMode": "release",
                "event": "streaming.trace.stage",
                "stage": "finalTakeover",
                "elapsedMsFromStart": 1450,
            },
        ]
        report = self.perf.summarize(rows)
        self.assertEqual(len(report["groups"]), 1)
        group = self._find_group(report, platform="iOS", outcome="succeeded")
        self.assertEqual(
            set(group["metrics"].keys()), {"streaming.final_takeover_ms"}
        )
        self.assertEqual(
            group["metrics"]["streaming.final_takeover_ms"]["p50"], 1450
        )
        self.assertNotIn("ui_first_visible", json.dumps(report))

    def test_bootstrap_and_run_lifecycle_keep_stages_and_outcomes_separate(self):
        rows = [
            {"eventId": "40-1", "platform": "android", "product": "standard", "buildMode": "profile", "event": "bootstrap.first_frame", "elapsedMsSinceStart": 120},
            {"eventId": "40-2", "platform": "android", "product": "standard", "buildMode": "profile", "event": "bootstrap.composer_editable", "elapsedMsSinceStart": 260},
            {"eventId": "40-3", "platform": "android", "product": "standard", "buildMode": "profile", "event": "bootstrap.ready", "elapsedMsSinceStart": 310},
            {"eventId": "40-4", "platform": "android", "product": "standard", "buildMode": "profile", "event": "bootstrap.failed", "elapsedMsSinceStart": 400},
            {"eventId": "40-5", "platform": "android", "product": "standard", "buildMode": "profile", "event": "run.started", "elapsedMs": 15},
            {"eventId": "40-6", "platform": "android", "product": "standard", "buildMode": "profile", "event": "run.completed", "elapsedMs": 900},
            {"eventId": "40-7", "platform": "android", "product": "standard", "buildMode": "profile", "event": "run.cancelled", "elapsedMs": 300},
            {"eventId": "40-8", "platform": "android", "product": "standard", "buildMode": "profile", "event": "run.suspended", "elapsedMs": 200},
            {"eventId": "40-9", "platform": "android", "product": "standard", "buildMode": "profile", "event": "run.failed", "elapsedMs": 500},
        ]
        report = self.perf.summarize(rows)
        observed = self._find_group(report, outcome="observed")
        self.assertEqual(
            set(observed["metrics"].keys()),
            {"bootstrap.first_frame_ms", "bootstrap.composer_editable_ms"},
        )
        succeeded = self._find_group(report, outcome="succeeded")
        self.assertEqual(
            set(succeeded["metrics"].keys()),
            {"bootstrap.ready_ms", "run.completed_ms"},
        )
        failed = self._find_group(report, outcome="failed")
        self.assertEqual(
            set(failed["metrics"].keys()),
            {"bootstrap.failed_ms", "run.failed_ms"},
        )
        self.assertIn(
            "run.cancelled_ms",
            self._find_group(report, outcome="cancelled")["metrics"],
        )
        self.assertIn(
            "run.suspended_ms",
            self._find_group(report, outcome="suspended")["metrics"],
        )
        self.assertIn(
            "run.queue_wait_ms",
            self._find_group(report, outcome="in_progress")["metrics"],
        )

    def test_cli_reads_jsonl_and_outputs_safe_json(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "SECRET_EXPORT_PATH.jsonl"
            path.write_text(
                "\n".join([
                    json.dumps({
                        "_time": "2026-12-31T12:00:00.000Z",
                        "eventId": "99-1",
                        "sessionId": "run_99",
                        "platform": "android",
                        "product": "standard",
                        "buildMode": "release",
                        "buildRevision": "c" * 40,
                        "buildSource": "clean",
                        "event": "llm.request.done",
                        "apiStyle": "responses",
                        "purpose": "planner",
                        "totalMs": 640,
                        "prompt": "SECRET_PROMPT_TEXT",
                    }),
                    "",
                ]),
                encoding="utf-8",
            )
            stdout = io.StringIO()
            stderr = io.StringIO()
            with contextlib.redirect_stdout(stdout), contextlib.redirect_stderr(stderr):
                code = self.perf.main([str(path)])
            self.assertEqual(code, 0)
            self.assertEqual(stderr.getvalue(), "")
            output = stdout.getvalue()
            for secret in ("SECRET_EXPORT_PATH", "SECRET_PROMPT_TEXT", "99-1", "run_99"):
                self.assertNotIn(secret, output)
            parsed = json.loads(output)
            self.assertEqual(parsed["reportKind"], "offline_diagnostic_summary")
            self.assertTrue(parsed["caveats"])
            self.assertEqual(parsed["input"]["acceptedRows"], 1)

    def test_cli_rejects_invalid_and_oversized_inputs_without_leaking_content_or_path(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            cases = [
                ("bad_json_SECRET_NAME.jsonl", b'{"SECRET_CONTENT": }\n', "invalid JSON"),
                ("non_object_SECRET_NAME.jsonl", b'["SECRET_ARRAY"]\n', "JSON objects"),
                ("scalar_SECRET_NAME.jsonl", b'"SECRET_STRING"\n', "JSON objects"),
                ("bad_utf8_SECRET_NAME.jsonl", b"\xff\xfeSECRET_BYTES\n", "UTF-8"),
            ]
            for filename, payload, expected_error in cases:
                file_path = root / filename
                file_path.write_bytes(payload)
                stdout = io.StringIO()
                stderr = io.StringIO()
                with contextlib.redirect_stdout(stdout), contextlib.redirect_stderr(stderr):
                    code = self.perf.main([str(file_path)])
                self.assertEqual(code, 1)
                self.assertEqual(stdout.getvalue(), "")
                err = stderr.getvalue()
                self.assertIn(expected_error, err)
                self.assertNotIn("SECRET", err)
                self.assertNotIn(str(root), err)

            missing = root / "missing_SECRET_PATH.jsonl"
            stdout = io.StringIO()
            stderr = io.StringIO()
            with contextlib.redirect_stdout(stdout), contextlib.redirect_stderr(stderr):
                code = self.perf.main([str(missing)])
            self.assertEqual(code, 1)
            self.assertEqual(stdout.getvalue(), "")
            self.assertNotIn("SECRET", stderr.getvalue())
            self.assertNotIn(str(root), stderr.getvalue())

            big = root / "oversized_SECRET_PATH.jsonl"
            big.write_text('{"event":"bootstrap.ready"}\n{"event":"bootstrap.ready"}\n', encoding="utf-8")
            for attr, limit in (("MAX_INPUT_BYTES", 10), ("MAX_LINE_BYTES", 10), ("MAX_LINES", 1)):
                stdout = io.StringIO()
                stderr = io.StringIO()
                with (
                    patch.object(self.perf, attr, limit),
                    contextlib.redirect_stdout(stdout),
                    contextlib.redirect_stderr(stderr),
                ):
                    code = self.perf.main([str(big)])
                self.assertEqual(code, 1, f"expected size limit failure for {attr}")
                self.assertEqual(stdout.getvalue(), "")
                self.assertIn("size limits", stderr.getvalue())
                self.assertNotIn("SECRET", stderr.getvalue())
                self.assertNotIn(str(root), stderr.getvalue())


if __name__ == "__main__":
    unittest.main()
