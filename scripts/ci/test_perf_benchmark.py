"""Verify benchmark manifest, Git build-define injection, and P1 report rules."""

import contextlib
import importlib.util
import io
import json
from pathlib import Path
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]
SCRIPT_PATH = ROOT / "scripts/perf_benchmark.py"


def load_module():
    spec = importlib.util.spec_from_file_location("perf_benchmark", SCRIPT_PATH)
    if spec is None or spec.loader is None:
        raise FileNotFoundError(SCRIPT_PATH)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def sample_report(**overrides):
    base = {
        "schemaVersion": 1,
        "scenario": "cold_start",
        "fixtureVersion": "perf-fixture-v1",
        "buildRevision": "a" * 40,
        "buildSource": "clean",
        "flutterVersion": "3.35.7",
        "product": "standard",
        "buildMode": "profile",
        "platform": "android",
        "deviceModel": "TestPhone-Midrange",
        "osVersion": "Android 15",
        "refreshRateHz": 120,
        "collectedAtUtc": "2026-12-31T14:00:00.000Z",
        "warmupRuns": 1,
        "thermalCondition": "nominal",
        "powerCondition": "battery_80pct",
        "failureCount": 0,
        "runs": [
            {
                "runIndex": 1,
                "status": "passed",
                "traceFile": "cold_start_run1.timeline.json",
                "metrics": {
                    "bootstrapFirstFrameMs": 110,
                    "bootstrapComposerEditableMs": 220,
                    "bootstrapReadyMs": 280,
                },
            },
            {
                "runIndex": 2,
                "status": "passed",
                "traceFile": "cold_start_run2.timeline.json",
                "metrics": {
                    "bootstrapFirstFrameMs": 100,
                    "bootstrapComposerEditableMs": 210,
                    "bootstrapReadyMs": 260,
                },
            },
            {
                "runIndex": 3,
                "status": "passed",
                "traceFile": "cold_start_run3.timeline.json",
                "metrics": {
                    "bootstrapFirstFrameMs": 130,
                    "bootstrapComposerEditableMs": 250,
                    "bootstrapReadyMs": 310,
                },
            },
        ],
    }
    base.update(overrides)
    return base


class PerfBenchmarkTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.bench = load_module()

    def test_manifest_lists_all_five_fixed_scenarios(self):
        manifest = self.bench.load_manifest()
        self.assertEqual(
            set(manifest["scenarios"].keys()),
            {
                "cold_start",
                "long_streaming",
                "long_history_scroll",
                "webview_toggle",
                "concurrent_switch",
            },
        )
        for scenario in manifest["scenarios"].values():
            self.assertGreaterEqual(scenario["warmupRuns"], 1)
            self.assertGreaterEqual(scenario["minMeasuredRuns"], 3)

    def test_resolve_build_metadata_detects_clean_and_dirty_git_repos(self):
        with tempfile.TemporaryDirectory() as folder:
            repo = Path(folder)
            subprocess.run(["git", "init", "-q"], cwd=repo, check=True)
            subprocess.run(["git", "config", "user.email", "test@example.com"], cwd=repo, check=True)
            subprocess.run(["git", "config", "user.name", "Test"], cwd=repo, check=True)
            (repo / "a.txt").write_text("hello\n", encoding="utf-8")
            subprocess.run(["git", "add", "a.txt"], cwd=repo, check=True)
            subprocess.run(["git", "commit", "-q", "-m", "init"], cwd=repo, check=True)

            clean = self.bench.resolve_build_metadata(repo)
            self.assertEqual(len(clean["buildRevision"]), 40)
            self.assertEqual(clean["buildSource"], "clean")

            defines = self.bench.build_dart_defines(clean, scenario="long_streaming")
            self.assertEqual(
                defines,
                [
                    f"--dart-define=APP_BUILD_REVISION={clean['buildRevision']}",
                    "--dart-define=APP_BUILD_SOURCE=clean",
                    "--dart-define=PERF_SCENARIO=long_streaming",
                ],
            )

            (repo / "a.txt").write_text("dirty\n", encoding="utf-8")
            dirty = self.bench.resolve_build_metadata(repo)
            self.assertEqual(dirty["buildRevision"], clean["buildRevision"])
            self.assertEqual(dirty["buildSource"], "dirty")

    def test_android_profile_and_release_require_explicit_authorization(self):
        meta = {"buildRevision": "a" * 40, "buildSource": "clean"}
        with self.assertRaisesRegex(self.bench.BenchmarkError, "allow-android-profile"):
            self.bench.build_device_command(
                platform="android",
                product="standard",
                build_mode="profile",
                scenario="long_streaming",
                metadata=meta,
                allow_android_profile=False,
            )

        cmd = self.bench.build_device_command(
            platform="android",
            product="standard",
            build_mode="profile",
            scenario="long_streaming",
            metadata=meta,
            allow_android_profile=True,
        )
        self.assertIn("--profile", cmd)
        self.assertIn("--flavor", cmd)
        self.assertIn("standard", cmd)
        self.assertIn(f"--dart-define=APP_BUILD_REVISION={'a' * 40}", cmd)
        self.assertIn("--dart-define=APP_BUILD_SOURCE=clean", cmd)
        self.assertIn("--dart-define=PERF_SCENARIO=long_streaming", cmd)

    def test_three_runs_report_per_run_values_and_median_without_p95(self):
        summary = self.bench.summarize_benchmark_report(sample_report())
        self.assertTrue(summary["baselineEligibility"]["eligible"])
        self.assertEqual(summary["baselineEligibility"]["reasons"], [])
        ready = summary["runMetrics"]["bootstrapReadyMs"]
        self.assertEqual(ready["perRunValues"], [280, 260, 310])
        self.assertEqual(ready["runCount"], 3)
        self.assertEqual(ready["min"], 260)
        self.assertEqual(ready["median"], 280)
        self.assertEqual(ready["max"], 310)
        self.assertNotIn("p95", ready)
        self.assertNotIn("p99", ready)

    def test_rejects_missing_metadata_and_flags_dirty_debug_or_failed_runs(self):
        incomplete = sample_report()
        del incomplete["refreshRateHz"]
        with self.assertRaisesRegex(self.bench.BenchmarkError, "refreshRateHz"):
            self.bench.summarize_benchmark_report(incomplete)

        dirty_debug = sample_report(
            buildMode="debug",
            buildSource="dirty",
            failureCount=1,
            warmupRuns=0,
            runs=[
                {
                    "runIndex": 1,
                    "status": "passed",
                    "traceFile": "r1.json",
                    "metrics": {"bootstrapReadyMs": 280},
                },
                {
                    "runIndex": 2,
                    "status": "failed",
                    "traceFile": "r2.json",
                    "metrics": {},
                },
            ],
        )
        summary = self.bench.summarize_benchmark_report(dirty_debug)
        self.assertFalse(summary["baselineEligibility"]["eligible"])
        reasons = set(summary["baselineEligibility"]["reasons"])
        self.assertTrue(
            {
                "debug_build",
                "dirty_build_source",
                "insufficient_warmup_runs",
                "insufficient_measured_runs",
                "failed_runs_present",
            }.issubset(reasons)
        )

    def test_frame_scenario_keeps_per_run_frame_distributions_separate(self):
        report = sample_report(
            scenario="long_streaming",
            runs=[
                {
                    "runIndex": idx,
                    "status": "passed",
                    "traceFile": f"long_streaming_run{idx}.timeline.json",
                    "metrics": {
                        "projectionP95Ms": 0.2 + idx * 0.05,
                        "uiBuildP95Ms": 9.0 + idx,
                        "rasterP95Ms": 1.0 + idx * 0.1,
                        "overBudgetBuildFrames": 0,
                        "totalFrames": 360,
                        "historyRebuilds": 0,
                    },
                    "frameSummary": {
                        "budgetMs": 8.33,
                        "buildMedianMs": 4.0 + idx * 0.2,
                        "buildP95Ms": 9.0 + idx,
                        "rasterP95Ms": 1.0 + idx * 0.1,
                        "overBudgetBuildFrames": 0,
                        "totalFrames": 360,
                    },
                }
                for idx in (1, 2, 3)
            ],
        )
        summary = self.bench.summarize_benchmark_report(report)
        self.assertTrue(summary["baselineEligibility"]["eligible"])
        self.assertEqual(len(summary["perRunFrames"]), 3)
        self.assertEqual(
            [item["runIndex"] for item in summary["perRunFrames"]], [1, 2, 3]
        )

    def test_cli_validate_outputs_json_and_handles_errors_safely(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "report_SECRET.json"
            path.write_text(json.dumps(sample_report()), encoding="utf-8")
            stdout = io.StringIO()
            stderr = io.StringIO()
            with contextlib.redirect_stdout(stdout), contextlib.redirect_stderr(stderr):
                code = self.bench.main(["validate", str(path)])
            self.assertEqual(code, 0)
            self.assertEqual(stderr.getvalue(), "")
            parsed = json.loads(stdout.getvalue())
            self.assertEqual(parsed["scenario"], "cold_start")
            self.assertNotIn("SECRET", stdout.getvalue())

            bad = Path(folder) / "bad_SECRET.json"
            bad.write_text("{invalid SECRET", encoding="utf-8")
            stdout = io.StringIO()
            stderr = io.StringIO()
            with contextlib.redirect_stdout(stdout), contextlib.redirect_stderr(stderr):
                code = self.bench.main(["validate", str(bad)])
            self.assertEqual(code, 1)
            self.assertNotIn("SECRET", stderr.getvalue())
            self.assertNotIn(str(folder), stderr.getvalue())


if __name__ == "__main__":
    unittest.main()
