#!/usr/bin/env python3
"""Compare two P1 device benchmark reports with strict environment checks."""

import argparse
import importlib.util
import json
import math
from pathlib import Path
import sys


MAX_JSON_BYTES = 16 * 1024 * 1024
COMPARABLE_ENV_FIELDS = (
    "platform",
    "product",
    "buildMode",
    "deviceModel",
    "osVersion",
    "flutterVersion",
    "refreshRateHz",
)


class CompareError(Exception):
    """Safe error message without exposing private paths or input content."""


def _load_perf_benchmark():
    module = sys.modules.get("perf_benchmark")
    if module is not None:
        return module
    path = Path(__file__).resolve().with_name("perf_benchmark.py")
    spec = importlib.util.spec_from_file_location("perf_benchmark", path)
    if spec is None or spec.loader is None:
        raise CompareError("Benchmark validator module is unavailable.")
    module = importlib.util.module_from_spec(spec)
    sys.modules["perf_benchmark"] = module
    spec.loader.exec_module(module)
    return module


def _is_non_negative_number(value):
    return type(value) in (int, float) and math.isfinite(value) and value >= 0


def _validate_thresholds(thresholds):
    if not isinstance(thresholds, dict):
        raise CompareError("Thresholds config must be a JSON object.")
    version = thresholds.get("thresholdVersion")
    metrics = thresholds.get("metrics")
    if not isinstance(version, str) or not version.strip():
        raise CompareError("Thresholds config requires a non-empty thresholdVersion.")
    if not isinstance(metrics, dict) or not metrics:
        raise CompareError("Thresholds config requires a non-empty metrics map.")
    validated = {}
    for name, rule in metrics.items():
        if not isinstance(name, str) or not isinstance(rule, dict):
            raise CompareError("Invalid threshold rule.")
        max_abs = rule.get("maxAbsoluteDelta")
        max_rel = rule.get("maxRelativeDeltaPct")
        if not _is_non_negative_number(max_abs) or not _is_non_negative_number(max_rel):
            raise CompareError(f"Invalid threshold values for {name}.")
        validated[name] = {
            "maxAbsoluteDelta": max_abs,
            "maxRelativeDeltaPct": max_rel,
        }
    return version.strip(), validated


def _trace_files(report):
    runs = report.get("runs") if isinstance(report, dict) else None
    if not isinstance(runs, list):
        return []
    return [
        run.get("traceFile")
        for run in runs
        if isinstance(run, dict) and isinstance(run.get("traceFile"), str)
    ]


def compare_benchmarks(
    baseline_report,
    candidate_report,
    *,
    thresholds=None,
    manifest=None,
):
    """Compare baseline vs candidate benchmark reports without mutating either."""
    bench = _load_perf_benchmark()
    threshold_version = None
    threshold_rules = None
    if thresholds is not None:
        threshold_version, threshold_rules = _validate_thresholds(thresholds)

    reasons = []
    base_summary = None
    cand_summary = None

    try:
        base_summary = bench.summarize_benchmark_report(
            baseline_report, manifest=manifest
        )
    except bench.BenchmarkError:
        reasons.append("baseline_invalid_report")

    try:
        cand_summary = bench.summarize_benchmark_report(
            candidate_report, manifest=manifest
        )
    except bench.BenchmarkError:
        reasons.append("candidate_invalid_report")

    if base_summary is not None and not base_summary["baselineEligibility"]["eligible"]:
        for reason in base_summary["baselineEligibility"]["reasons"]:
            reasons.append(f"baseline_{reason}")

    if cand_summary is not None and not cand_summary["baselineEligibility"]["eligible"]:
        for reason in cand_summary["baselineEligibility"]["reasons"]:
            reasons.append(f"candidate_{reason}")

    if base_summary is not None and cand_summary is not None:
        if base_summary["scenario"] != cand_summary["scenario"]:
            reasons.append("mismatch_scenario")
        if base_summary["fixtureVersion"] != cand_summary["fixtureVersion"]:
            reasons.append("mismatch_fixtureVersion")
        for field in COMPARABLE_ENV_FIELDS:
            if base_summary["environment"][field] != cand_summary["environment"][field]:
                reasons.append(f"mismatch_{field}")

    def _side_meta(summary, raw_report):
        if summary is None:
            return {"valid": False}
        env = summary["environment"]
        return {
            "valid": True,
            "scenario": summary["scenario"],
            "fixtureVersion": summary["fixtureVersion"],
            "buildRevision": env["buildRevision"],
            "buildSource": env["buildSource"],
            "buildMode": env["buildMode"],
            "platform": env["platform"],
            "product": env["product"],
            "deviceModel": env["deviceModel"],
            "osVersion": env["osVersion"],
            "flutterVersion": env["flutterVersion"],
            "refreshRateHz": env["refreshRateHz"],
            "collectedAtUtc": env["collectedAtUtc"],
            "passedRuns": summary["execution"]["passedRuns"],
            "traceFiles": _trace_files(raw_report),
        }

    if reasons:
        return {
            "schemaVersion": 1,
            "reportKind": "benchmark_comparison",
            "status": "incomparable",
            "incomparableReasons": reasons,
            "thresholdVersion": threshold_version,
            "baseline": _side_meta(base_summary, baseline_report),
            "candidate": _side_meta(cand_summary, candidate_report),
            "regressedMetrics": [],
            "metrics": {},
        }

    base_metrics = base_summary["runMetrics"]
    cand_metrics = cand_summary["runMetrics"]
    shared_keys = sorted(set(base_metrics.keys()) & set(cand_metrics.keys()))

    if threshold_rules is not None:
        missing_required = [
            key for key in sorted(threshold_rules.keys()) if key not in shared_keys
        ]
        if missing_required:
            return {
                "schemaVersion": 1,
                "reportKind": "benchmark_comparison",
                "status": "incomparable",
                "incomparableReasons": [
                    f"missing_threshold_metric:{key}" for key in missing_required
                ],
                "thresholdVersion": threshold_version,
                "baseline": _side_meta(base_summary, baseline_report),
                "candidate": _side_meta(cand_summary, candidate_report),
                "regressedMetrics": [],
                "metrics": {},
            }

    metrics_out = {}
    regressed = []
    for key in shared_keys:
        b = base_metrics[key]
        c = cand_metrics[key]
        base_med = b["median"]
        cand_med = c["median"]
        abs_delta = cand_med - base_med
        rel_delta_pct = None if base_med == 0 else round((abs_delta / base_med) * 100.0, 3)
        entry = {
            "baselineMedian": base_med,
            "candidateMedian": cand_med,
            "absoluteDelta": abs_delta,
            "relativeDeltaPct": rel_delta_pct,
            "baselinePerRunValues": b["perRunValues"],
            "candidatePerRunValues": c["perRunValues"],
        }
        if threshold_rules is not None and key in threshold_rules:
            rule = threshold_rules[key]
            exceeds_abs = abs_delta > rule["maxAbsoluteDelta"]
            exceeds_rel = (
                True
                if rel_delta_pct is None
                else rel_delta_pct > rule["maxRelativeDeltaPct"]
            )
            metric_regressed = exceeds_abs and exceeds_rel
            entry["threshold"] = rule
            entry["regressed"] = metric_regressed
            if metric_regressed:
                regressed.append(key)
        metrics_out[key] = entry

    if threshold_rules is None:
        status = "observed"
    elif regressed:
        status = "regressed"
    else:
        status = "passed"

    return {
        "schemaVersion": 1,
        "reportKind": "benchmark_comparison",
        "status": status,
        "incomparableReasons": [],
        "thresholdVersion": threshold_version,
        "baseline": _side_meta(base_summary, baseline_report),
        "candidate": _side_meta(cand_summary, candidate_report),
        "regressedMetrics": regressed,
        "metrics": metrics_out,
    }


def _read_json(path):
    try:
        with Path(path).open("rb") as handle:
            raw = handle.read(MAX_JSON_BYTES + 1)
    except OSError:
        raise CompareError("Cannot read benchmark input file.") from None
    if len(raw) > MAX_JSON_BYTES:
        raise CompareError("Benchmark input file exceeds size limits.")
    try:
        return json.loads(raw.decode("utf-8"))
    except (UnicodeDecodeError, ValueError):
        raise CompareError("Benchmark input file contains invalid JSON.") from None


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("baseline", help="Baseline P1 benchmark report JSON")
    parser.add_argument("candidate", help="Candidate P1 benchmark report JSON")
    parser.add_argument("--thresholds", help="Optional calibrated thresholds JSON")
    args = parser.parse_args(argv)

    try:
        base = _read_json(args.baseline)
        cand = _read_json(args.candidate)
        thresh = _read_json(args.thresholds) if args.thresholds else None
        result = compare_benchmarks(base, cand, thresholds=thresh)
    except CompareError as error:
        print(error, file=sys.stderr)
        return 2

    print(json.dumps(result, indent=2))
    status = result["status"]
    if status in ("passed", "observed"):
        return 0
    if status == "regressed":
        return 1
    return 2


if __name__ == "__main__":
    raise SystemExit(main())
