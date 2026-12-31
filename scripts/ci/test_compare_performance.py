"""Verify P2-A environment comparability checks and threshold evaluation."""

import contextlib
import importlib.util
import io
import json
from pathlib import Path
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]
COMPARE_PATH = ROOT / "scripts/compare_performance.py"
BENCH_TEST_SPEC = importlib.util.spec_from_file_location(
    "test_perf_benchmark_helper", ROOT / "scripts/ci/test_perf_benchmark.py"
)
bench_test = importlib.util.module_from_spec(BENCH_TEST_SPEC)
BENCH_TEST_SPEC.loader.exec_module(bench_test)


def load_module():
    spec = importlib.util.spec_from_file_location("compare_performance", COMPARE_PATH)
    if spec is None or spec.loader is None:
        raise FileNotFoundError(COMPARE_PATH)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class ComparePerformanceTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.cmp = load_module()

    def test_rejects_dirty_debug_failed_missing_dimension_and_mismatched_env_as_incomparable(self):
        base = bench_test.sample_report(buildRevision="a" * 40)

        # Dirty candidate -> incomparable
        dirty_cand = bench_test.sample_report(buildRevision="b" * 40, buildSource="dirty")
        res_dirty = self.cmp.compare_benchmarks(base, dirty_cand)
        self.assertEqual(res_dirty["status"], "incomparable")
        self.assertIn("candidate_dirty_build_source", res_dirty["incomparableReasons"])

        # Debug candidate -> incomparable
        debug_cand = bench_test.sample_report(buildRevision="b" * 40, buildMode="debug")
        res_debug = self.cmp.compare_benchmarks(base, debug_cand)
        self.assertEqual(res_debug["status"], "incomparable")
        self.assertIn("candidate_debug_build", res_debug["incomparableReasons"])
        self.assertIn("mismatch_buildMode", res_debug["incomparableReasons"])

        # Failed run -> incomparable
        failed_cand = bench_test.sample_report(buildRevision="b" * 40, failureCount=1)
        res_failed = self.cmp.compare_benchmarks(base, failed_cand)
        self.assertEqual(res_failed["status"], "incomparable")
        self.assertIn("candidate_failed_runs_present", res_failed["incomparableReasons"])

        # Missing required metadata dimension -> incomparable
        missing_dim = bench_test.sample_report(buildRevision="b" * 40)
        del missing_dim["deviceModel"]
        res_missing = self.cmp.compare_benchmarks(base, missing_dim)
        self.assertEqual(res_missing["status"], "incomparable")
        self.assertTrue(
            any("candidate_invalid_report" in r for r in res_missing["incomparableReasons"])
        )

        # Different device / OS / SDK / refreshRate / scenario -> incomparable
        other_device = bench_test.sample_report(
            buildRevision="b" * 40,
            deviceModel="DifferentPhone",
            osVersion="Android 14",
            flutterVersion="3.35.0",
            refreshRateHz=60,
        )
        res_env = self.cmp.compare_benchmarks(base, other_device)
        self.assertEqual(res_env["status"], "incomparable")
        self.assertTrue(
            {
                "mismatch_deviceModel",
                "mismatch_osVersion",
                "mismatch_flutterVersion",
                "mismatch_refreshRateHz",
            }.issubset(set(res_env["incomparableReasons"]))
        )

        # Different fixture version -> incomparable
        other_fixture = bench_test.sample_report(
            buildRevision="b" * 40, fixtureVersion="perf-fixture-v2"
        )
        res_fix = self.cmp.compare_benchmarks(base, other_fixture)
        self.assertEqual(res_fix["status"], "incomparable")

    def test_comparable_clean_reports_without_thresholds_return_observed_only(self):
        base = bench_test.sample_report(buildRevision="a" * 40)
        cand = bench_test.sample_report(
            buildRevision="b" * 40,
            runs=[
                {
                    "runIndex": idx,
                    "status": "passed",
                    "traceFile": f"cold_start_cand_run{idx}.timeline.json",
                    "metrics": {
                        "bootstrapFirstFrameMs": 115,
                        "bootstrapComposerEditableMs": 225,
                        "bootstrapReadyMs": 295,
                    },
                }
                for idx in (1, 2, 3)
            ],
        )
        res = self.cmp.compare_benchmarks(base, cand)
        self.assertEqual(res["status"], "observed")
        self.assertEqual(res["baseline"]["buildRevision"], "a" * 40)
        self.assertEqual(res["candidate"]["buildRevision"], "b" * 40)
        self.assertIsNone(res["thresholdVersion"])
        ready = res["metrics"]["bootstrapReadyMs"]
        self.assertEqual(ready["baselineMedian"], 280)
        self.assertEqual(ready["candidateMedian"], 295)
        self.assertEqual(ready["absoluteDelta"], 15)
        self.assertEqual(ready["baselinePerRunValues"], [280, 260, 310])
        self.assertEqual(ready["candidatePerRunValues"], [295, 295, 295])

    def test_threshold_evaluation_requires_both_absolute_and_relative_breach(self):
        base = bench_test.sample_report(buildRevision="a" * 40)
        thresholds = {
            "thresholdVersion": "thresholds-v1",
            "metrics": {
                "bootstrapReadyMs": {
                    "maxAbsoluteDelta": 30,
                    "maxRelativeDeltaPct": 10.0,
                }
            },
        }

        # +15ms (+5.36%): within both thresholds -> passed
        ok_cand = bench_test.sample_report(
            buildRevision="b" * 40,
            runs=[
                {
                    "runIndex": idx,
                    "status": "passed",
                    "traceFile": f"ok_{idx}.timeline.json",
                    "metrics": {"bootstrapReadyMs": 295},
                }
                for idx in (1, 2, 3)
            ],
        )
        ok_res = self.cmp.compare_benchmarks(base, ok_cand, thresholds=thresholds)
        self.assertEqual(ok_res["status"], "passed")
        self.assertEqual(ok_res["thresholdVersion"], "thresholds-v1")
        self.assertEqual(ok_res["regressedMetrics"], [])

        # +45ms (+16.07%): exceeds both absolute (>30) and relative (>10%) -> regressed
        bad_cand = bench_test.sample_report(
            buildRevision="c" * 40,
            runs=[
                {
                    "runIndex": idx,
                    "status": "passed",
                    "traceFile": f"bad_{idx}.timeline.json",
                    "metrics": {"bootstrapReadyMs": 325},
                }
                for idx in (1, 2, 3)
            ],
        )
        bad_res = self.cmp.compare_benchmarks(base, bad_cand, thresholds=thresholds)
        self.assertEqual(bad_res["status"], "regressed")
        self.assertEqual(bad_res["regressedMetrics"], ["bootstrapReadyMs"])

    def test_cli_exit_codes_distinguish_passed_regressed_and_incomparable(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            base_path = root / "base.json"
            ok_path = root / "ok.json"
            bad_path = root / "bad.json"
            dirty_path = root / "dirty.json"
            thresh_path = root / "thresholds.json"

            base_path.write_text(json.dumps(bench_test.sample_report(buildRevision="a" * 40)), encoding="utf-8")
            ok_path.write_text(json.dumps(bench_test.sample_report(buildRevision="b" * 40)), encoding="utf-8")
            bad_path.write_text(
                json.dumps(
                    bench_test.sample_report(
                        buildRevision="c" * 40,
                        runs=[
                            {
                                "runIndex": idx,
                                "status": "passed",
                                "traceFile": f"r{idx}.json",
                                "metrics": {"bootstrapReadyMs": 400},
                            }
                            for idx in (1, 2, 3)
                        ],
                    )
                ),
                encoding="utf-8",
            )
            dirty_path.write_text(
                json.dumps(bench_test.sample_report(buildRevision="d" * 40, buildSource="dirty")),
                encoding="utf-8",
            )
            thresh_path.write_text(
                json.dumps({
                    "thresholdVersion": "v1",
                    "metrics": {
                        "bootstrapReadyMs": {
                            "maxAbsoluteDelta": 30,
                            "maxRelativeDeltaPct": 10.0,
                        }
                    },
                }),
                encoding="utf-8",
            )

            def run_cli(args):
                out, err = io.StringIO(), io.StringIO()
                with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
                    code = self.cmp.main(args)
                return code, out.getvalue(), err.getvalue()

            code, out, err = run_cli([str(base_path), str(ok_path), "--thresholds", str(thresh_path)])
            self.assertEqual(code, 0)
            self.assertEqual(json.loads(out)["status"], "passed")
            self.assertEqual(err, "")

            code, out, _ = run_cli([str(base_path), str(bad_path), "--thresholds", str(thresh_path)])
            self.assertEqual(code, 1)
            self.assertEqual(json.loads(out)["status"], "regressed")

            code, out, _ = run_cli([str(base_path), str(dirty_path), "--thresholds", str(thresh_path)])
            self.assertEqual(code, 2)
            self.assertEqual(json.loads(out)["status"], "incomparable")

    def test_committed_clean_iphone15pm_baselines_and_v1_thresholds_are_valid(self):
        baseline_dir = ROOT / "docs/perf/baselines/iphone15pm-ios27-release"
        threshold_dir = ROOT / "scripts/perf_thresholds/iphone15pm-ios27-release-v1"
        scenarios = (
            "cold_start",
            "long_streaming",
            "long_history_scroll",
            "webview_toggle",
            "concurrent_switch",
        )
        for scenario in scenarios:
            baseline = json.loads((baseline_dir / f"{scenario}.json").read_text(encoding="utf-8"))
            thresholds = json.loads((threshold_dir / f"{scenario}.json").read_text(encoding="utf-8"))
            result = self.cmp.compare_benchmarks(baseline, baseline, thresholds=thresholds)
            self.assertEqual(
                result["status"],
                "passed",
                f"committed baseline failed validation for {scenario}: {result}",
            )
            self.assertEqual(result["thresholdVersion"], "iphone15pm-ios27-release-v1")
            self.assertEqual(result["baseline"]["buildSource"], "clean")


if __name__ == "__main__":
    unittest.main()
