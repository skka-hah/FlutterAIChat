#!/usr/bin/env python3
"""Manifest, build-metadata defines, and per-run validator for P1 benchmarks."""

import argparse
from datetime import datetime, timezone
import json
import math
from pathlib import Path
import re
import subprocess
import sys


MANIFEST_PATH = Path(__file__).resolve().with_name("perf_scenarios.json")
MAX_REPORT_BYTES = 16 * 1024 * 1024
SHA_RE = re.compile(r"^[0-9a-f]{40}$")
ISO_UTC_RE = re.compile(
    r"^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}"
    r"(?:\.[0-9]{1,9})?(?:Z|[+-][0-9]{2}:[0-9]{2})$"
)
ALLOWED_PRODUCTS = frozenset(("standard", "labs"))
ALLOWED_BUILD_MODES = frozenset(("debug", "profile", "release"))
ALLOWED_BUILD_SOURCES = frozenset(("clean", "dirty"))
ALLOWED_PLATFORMS = frozenset(("android", "iOS", "macOS", "linux", "windows"))
REQUIRED_REPORT_FIELDS = (
    "schemaVersion",
    "scenario",
    "fixtureVersion",
    "buildRevision",
    "buildSource",
    "flutterVersion",
    "product",
    "buildMode",
    "platform",
    "deviceModel",
    "osVersion",
    "refreshRateHz",
    "collectedAtUtc",
    "warmupRuns",
    "thermalCondition",
    "powerCondition",
    "failureCount",
    "runs",
)


class BenchmarkError(Exception):
    """Safe validation or configuration error without private paths."""


def load_manifest(path=None):
    target = Path(path) if path is not None else MANIFEST_PATH
    try:
        data = json.loads(target.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        raise BenchmarkError("Cannot load performance benchmark manifest.") from None
    if not isinstance(data, dict) or not isinstance(data.get("scenarios"), dict):
        raise BenchmarkError("Invalid performance benchmark manifest.")
    return data


def resolve_build_metadata(repo_root=None):
    root = Path(repo_root) if repo_root is not None else Path(__file__).resolve().parents[1]
    try:
        sha = subprocess.check_output(
            ["git", "rev-parse", "HEAD"],
            cwd=root,
            stderr=subprocess.DEVNULL,
            text=True,
        ).strip()
        status = subprocess.check_output(
            ["git", "status", "--porcelain"],
            cwd=root,
            stderr=subprocess.DEVNULL,
            text=True,
        )
    except (OSError, subprocess.CalledProcessError):
        raise BenchmarkError("Cannot resolve Git build metadata.") from None
    if not SHA_RE.fullmatch(sha):
        raise BenchmarkError("Resolved Git HEAD is not a 40-character lowercase SHA.")
    source = "clean" if not status.strip() else "dirty"
    return {"buildRevision": sha, "buildSource": source}


def build_dart_defines(metadata, *, scenario=None, manifest=None):
    if not isinstance(metadata, dict):
        raise BenchmarkError("Build metadata must be a mapping.")
    revision = metadata.get("buildRevision")
    source = metadata.get("buildSource")
    if not isinstance(revision, str) or not SHA_RE.fullmatch(revision):
        raise BenchmarkError("buildRevision must be a 40-character lowercase Git SHA.")
    if source not in ALLOWED_BUILD_SOURCES:
        raise BenchmarkError("buildSource must be 'clean' or 'dirty'.")
    defines = [
        f"--dart-define=APP_BUILD_REVISION={revision}",
        f"--dart-define=APP_BUILD_SOURCE={source}",
    ]
    if scenario is not None:
        loaded = manifest if manifest is not None else load_manifest()
        if scenario not in loaded["scenarios"]:
            raise BenchmarkError(f"Unknown benchmark scenario: {scenario}")
        defines.append(f"--dart-define=PERF_SCENARIO={scenario}")
    return defines


def build_device_command(
    *,
    platform,
    product,
    build_mode,
    scenario,
    metadata,
    device_id=None,
    allow_android_profile=False,
    manifest=None,
):
    if platform not in ("android", "iOS"):
        raise BenchmarkError("Device benchmark command supports only android or iOS.")
    if product not in ALLOWED_PRODUCTS:
        raise BenchmarkError("Unsupported product.")
    if build_mode not in ALLOWED_BUILD_MODES:
        raise BenchmarkError("Unsupported build mode.")
    if platform == "android" and build_mode in ("profile", "release") and not allow_android_profile:
        raise BenchmarkError(
            "Android profile/release benchmark builds require explicit "
            "--allow-android-profile authorization."
        )
    loaded = manifest if manifest is not None else load_manifest()
    spec = loaded["scenarios"].get(scenario)
    if not isinstance(spec, dict):
        raise BenchmarkError(f"Unknown benchmark scenario: {scenario}")
    target = spec.get("integrationTarget")
    if not isinstance(target, str) or not target:
        raise BenchmarkError("Benchmark scenario is missing integrationTarget.")

    cmd = ["flutter", "drive", f"--{build_mode}"]
    if platform == "android":
        cmd.extend(["--flavor", product])
    cmd.extend(["--target", target])
    if device_id:
        cmd.extend(["-d", device_id])
    cmd.extend(build_dart_defines(metadata, scenario=scenario, manifest=loaded))
    return cmd


def _is_non_negative_number(value):
    return (
        type(value) in (int, float)
        and math.isfinite(value)
        and value >= 0
    )


def _is_positive_number(value):
    return (
        type(value) in (int, float)
        and math.isfinite(value)
        and value > 0
    )


def _is_safe_relative_trace(value):
    if not isinstance(value, str) or not value.strip():
        return False
    p = Path(value)
    if p.is_absolute() or ".." in p.parts:
        return False
    return True


def _median(sorted_values):
    n = len(sorted_values)
    mid = n // 2
    if n % 2 == 1:
        return sorted_values[mid]
    return (sorted_values[mid - 1] + sorted_values[mid]) / 2


def summarize_benchmark_report(report, *, manifest=None):
    """Validate P1 benchmark metadata and aggregate per-run results honestly."""
    if not isinstance(report, dict):
        raise BenchmarkError("Benchmark report must be a JSON object.")
    for field in REQUIRED_REPORT_FIELDS:
        if field not in report:
            raise BenchmarkError(f"Benchmark report is missing required field: {field}")

    if report["schemaVersion"] != 1:
        raise BenchmarkError("Unsupported benchmark report schemaVersion.")

    loaded = manifest if manifest is not None else load_manifest()
    scenario_name = report["scenario"]
    scenario = loaded["scenarios"].get(scenario_name)
    if not isinstance(scenario, dict):
        raise BenchmarkError(f"Unknown benchmark scenario: {scenario_name}")
    if report["fixtureVersion"] != scenario["fixtureVersion"]:
        raise BenchmarkError("Report fixtureVersion does not match manifest.")

    revision = report["buildRevision"]
    if not isinstance(revision, str) or not SHA_RE.fullmatch(revision):
        raise BenchmarkError("Invalid buildRevision.")
    if report["buildSource"] not in ALLOWED_BUILD_SOURCES:
        raise BenchmarkError("Invalid buildSource.")
    if report["product"] not in ALLOWED_PRODUCTS:
        raise BenchmarkError("Invalid product.")
    if report["buildMode"] not in ALLOWED_BUILD_MODES:
        raise BenchmarkError("Invalid buildMode.")
    if report["platform"] not in ALLOWED_PLATFORMS:
        raise BenchmarkError("Invalid platform.")

    for text_field in (
        "flutterVersion",
        "deviceModel",
        "osVersion",
        "thermalCondition",
        "powerCondition",
    ):
        value = report[text_field]
        if not isinstance(value, str) or not value.strip():
            raise BenchmarkError(f"Invalid {text_field}.")

    if not _is_positive_number(report["refreshRateHz"]):
        raise BenchmarkError("refreshRateHz must be a positive finite number.")

    collected = report["collectedAtUtc"]
    if not isinstance(collected, str) or not ISO_UTC_RE.fullmatch(collected):
        raise BenchmarkError("collectedAtUtc must be an ISO 8601 UTC timestamp.")
    try:
        datetime.fromisoformat(collected.replace("Z", "+00:00")).astimezone(timezone.utc)
    except ValueError:
        raise BenchmarkError("collectedAtUtc is not a valid timestamp.") from None

    warmup_runs = report["warmupRuns"]
    failure_count = report["failureCount"]
    if type(warmup_runs) is not int or warmup_runs < 0:
        raise BenchmarkError("warmupRuns must be a non-negative integer.")
    if type(failure_count) is not int or failure_count < 0:
        raise BenchmarkError("failureCount must be a non-negative integer.")

    runs = report["runs"]
    if not isinstance(runs, list):
        raise BenchmarkError("runs must be a list.")

    passed_runs = []
    failed_runs = 0
    missing_traces = 0
    per_run_frames = []
    metric_values = {}

    for run in runs:
        if not isinstance(run, dict):
            raise BenchmarkError("Each run entry must be a JSON object.")
        run_index = run.get("runIndex")
        status = run.get("status")
        if type(run_index) is not int or run_index <= 0:
            raise BenchmarkError("Each run requires a positive integer runIndex.")
        if status not in ("passed", "failed"):
            raise BenchmarkError("Run status must be 'passed' or 'failed'.")
        trace_file = run.get("traceFile")
        if not _is_safe_relative_trace(trace_file):
            missing_traces += 1

        if status == "failed":
            failed_runs += 1
            continue

        passed_runs.append(run)
        metrics = run.get("metrics")
        if not isinstance(metrics, dict):
            raise BenchmarkError("Passed run metrics must be a JSON object.")
        for key, value in metrics.items():
            if not isinstance(key, str) or not _is_non_negative_number(value):
                raise BenchmarkError(f"Invalid metric value for {key}.")
            metric_values.setdefault(key, []).append(value)

        if scenario.get("frameMetrics"):
            frame_summary = run.get("frameSummary")
            if isinstance(frame_summary, dict):
                per_run_frames.append({
                    "runIndex": run_index,
                    "traceFile": trace_file if _is_safe_relative_trace(trace_file) else None,
                    "frameSummary": dict(frame_summary),
                })

    run_metrics = {}
    for key in sorted(metric_values.keys()):
        values = metric_values[key]
        ordered = sorted(values)
        run_metrics[key] = {
            "runCount": len(values),
            "perRunValues": list(values),
            "min": ordered[0],
            "median": _median(ordered),
            "max": ordered[-1],
        }

    reasons = []
    if report["buildMode"] == "debug":
        reasons.append("debug_build")
    if report["buildSource"] != "clean":
        reasons.append("dirty_build_source")
    if warmup_runs < scenario["warmupRuns"]:
        reasons.append("insufficient_warmup_runs")
    if len(passed_runs) < scenario["minMeasuredRuns"]:
        reasons.append("insufficient_measured_runs")
    if failure_count > 0 or failed_runs > 0:
        reasons.append("failed_runs_present")
    if missing_traces > 0:
        reasons.append("missing_trace_files")
    if scenario.get("frameMetrics") and len(per_run_frames) < len(passed_runs):
        reasons.append("missing_per_run_frame_summary")

    return {
        "schemaVersion": 1,
        "reportKind": "device_benchmark_summary",
        "scenario": scenario_name,
        "fixtureVersion": report["fixtureVersion"],
        "environment": {
            "platform": report["platform"],
            "product": report["product"],
            "buildMode": report["buildMode"],
            "buildRevision": revision,
            "buildSource": report["buildSource"],
            "flutterVersion": report["flutterVersion"],
            "deviceModel": report["deviceModel"],
            "osVersion": report["osVersion"],
            "refreshRateHz": report["refreshRateHz"],
            "thermalCondition": report["thermalCondition"],
            "powerCondition": report["powerCondition"],
            "collectedAtUtc": collected,
        },
        "execution": {
            "warmupRuns": warmup_runs,
            "totalRuns": len(runs),
            "passedRuns": len(passed_runs),
            "failedRuns": failed_runs,
            "reportedFailureCount": failure_count,
        },
        "baselineEligibility": {
            "eligible": len(reasons) == 0,
            "reasons": reasons,
        },
        "runMetrics": run_metrics,
        "perRunFrames": per_run_frames,
    }


def _read_report_json(path):
    try:
        with Path(path).open("rb") as handle:
            raw = handle.read(MAX_REPORT_BYTES + 1)
    except OSError:
        raise BenchmarkError("Cannot read benchmark report file.") from None
    if len(raw) > MAX_REPORT_BYTES:
        raise BenchmarkError("Benchmark report exceeds size limits.")
    try:
        return json.loads(raw.decode("utf-8"))
    except (UnicodeDecodeError, ValueError):
        raise BenchmarkError("Benchmark report contains invalid JSON.") from None


def _read_text_bounded(path):
    try:
        with Path(path).open("rb") as handle:
            raw = handle.read(MAX_REPORT_BYTES + 1)
    except OSError:
        raise BenchmarkError("Cannot read benchmark log file.") from None
    if len(raw) > MAX_REPORT_BYTES:
        raise BenchmarkError("Benchmark log exceeds size limits.")
    return raw.decode("utf-8", errors="replace")


_CHUNK_RE = re.compile(r"PERF_REPORT_CHUNK:([a-z0-9_]+):([0-9]+)/([0-9]+):(.*)")


def extract_reports_from_text(
    log_text,
    *,
    flutter_version,
    product,
    device_model,
    os_version,
    refresh_rate_hz,
    thermal_condition,
    power_condition,
    build_revision=None,
    build_source=None,
    manifest=None,
):
    """Extract PERF_REPORT_JSON or framed PERF_REPORT_CHUNK records from logs."""
    marker = "PERF_REPORT_JSON:"
    raw_payloads = []
    chunk_groups = {}

    for line in log_text.splitlines():
        pos = line.find(marker)
        if pos >= 0:
            raw_payloads.append(line[pos + len(marker):].strip())
            continue
        chunk_match = _CHUNK_RE.search(line)
        if chunk_match:
            scenario_key = chunk_match.group(1)
            index = int(chunk_match.group(2))
            total = int(chunk_match.group(3))
            body = chunk_match.group(4)
            if total <= 0 or not 1 <= index <= total:
                raise BenchmarkError("Extracted PERF_REPORT_CHUNK header is invalid.")
            entry = chunk_groups.setdefault(scenario_key, {"total": total, "parts": {}})
            if entry["total"] != total:
                raise BenchmarkError("Extracted PERF_REPORT_CHUNK total mismatch.")
            entry["parts"][index] = body

    for scenario_key, entry in chunk_groups.items():
        total = entry["total"]
        parts = entry["parts"]
        if len(parts) != total:
            raise BenchmarkError(f"Incomplete PERF_REPORT_CHUNK sequence for {scenario_key}.")
        raw_payloads.append("".join(parts[i] for i in range(1, total + 1)))

    reports = {}
    for payload_text in raw_payloads:
        try:
            raw = json.loads(payload_text)
        except ValueError:
            raise BenchmarkError("Extracted PERF_REPORT_JSON line contains invalid JSON.") from None
        if not isinstance(raw, dict):
            raise BenchmarkError("Extracted PERF_REPORT_JSON payload must be a JSON object.")

        merged = dict(raw)
        if not isinstance(merged.get("buildRevision"), str) or not SHA_RE.fullmatch(
            merged["buildRevision"]
        ):
            if build_revision is not None:
                merged["buildRevision"] = build_revision
        if merged.get("buildSource") not in ALLOWED_BUILD_SOURCES:
            if build_source is not None:
                merged["buildSource"] = build_source
        merged.setdefault("flutterVersion", flutter_version)
        merged.setdefault("product", product)
        merged.setdefault("deviceModel", device_model)
        merged.setdefault("osVersion", os_version)
        merged.setdefault("refreshRateHz", refresh_rate_hz)
        merged.setdefault("thermalCondition", thermal_condition)
        merged.setdefault("powerCondition", power_condition)
        if "failureCount" not in merged:
            runs = merged.get("runs")
            failed = (
                sum(1 for r in runs if isinstance(r, dict) and r.get("status") == "failed")
                if isinstance(runs, list)
                else 0
            )
            merged["failureCount"] = failed

        summary = summarize_benchmark_report(merged, manifest=manifest)
        reports[summary["scenario"]] = (merged, summary)

    if not reports:
        raise BenchmarkError("No PERF_REPORT_JSON records found in benchmark log.")
    return reports


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    subparsers = parser.add_subparsers(dest="command", required=True)

    defines_parser = subparsers.add_parser("dart-defines", help="Print Git build dart-defines")
    defines_parser.add_argument("--scenario", help="Optional scenario from perf_scenarios.json")

    validate_parser = subparsers.add_parser("validate", help="Validate and summarize a benchmark report JSON")
    validate_parser.add_argument("report_file", help="Path to local benchmark report JSON")

    extract_parser = subparsers.add_parser(
        "extract",
        help="Extract PERF_REPORT_JSON lines from log output and write validated reports",
    )
    extract_parser.add_argument("log_file", help="Path to captured Flutter/logcat output")
    extract_parser.add_argument("--out-dir", required=True, help="Directory to write per-scenario report JSONs")
    extract_parser.add_argument("--flutter-version", required=True)
    extract_parser.add_argument("--product", required=True, choices=sorted(ALLOWED_PRODUCTS))
    extract_parser.add_argument("--device-model", required=True)
    extract_parser.add_argument("--os-version", required=True)
    extract_parser.add_argument("--refresh-rate-hz", required=True, type=float)
    extract_parser.add_argument("--thermal-condition", required=True)
    extract_parser.add_argument("--power-condition", required=True)
    extract_parser.add_argument("--build-revision")
    extract_parser.add_argument("--build-source", choices=sorted(ALLOWED_BUILD_SOURCES))

    args = parser.parse_args(argv)
    try:
        if args.command == "dart-defines":
            meta = resolve_build_metadata()
            out = {
                **meta,
                "dartDefines": build_dart_defines(meta, scenario=args.scenario),
            }
        elif args.command == "validate":
            out = summarize_benchmark_report(_read_report_json(args.report_file))
        else:
            extracted = extract_reports_from_text(
                _read_text_bounded(args.log_file),
                flutter_version=args.flutter_version,
                product=args.product,
                device_model=args.device_model,
                os_version=args.os_version,
                refresh_rate_hz=args.refresh_rate_hz,
                thermal_condition=args.thermal_condition,
                power_condition=args.power_condition,
                build_revision=args.build_revision,
                build_source=args.build_source,
            )
            out_dir = Path(args.out_dir)
            out_dir.mkdir(parents=True, exist_ok=True)
            summaries = {}
            for scenario in sorted(extracted.keys()):
                report_data, summary = extracted[scenario]
                (out_dir / f"{scenario}.json").write_text(
                    json.dumps(report_data, indent=2) + "\n",
                    encoding="utf-8",
                )
                summaries[scenario] = summary
            out = {
                "extractedScenarios": sorted(extracted.keys()),
                "summaries": summaries,
            }
    except BenchmarkError as error:
        print(error, file=sys.stderr)
        return 1
    print(json.dumps(out, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
