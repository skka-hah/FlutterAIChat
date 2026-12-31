#!/usr/bin/env python3
"""Summarize exported structured Flutter AI Chat diagnostics offline as JSON."""

import argparse
from collections import defaultdict
from dataclasses import dataclass
import importlib.util
import json
from pathlib import Path
import sys


MAX_INPUT_BYTES = 16 * 1024 * 1024
MAX_LINE_BYTES = 64 * 1024
MAX_LINES = 50000
MIN_SAMPLES_FOR_P95 = 20

CAVEATS = (
    "Observed values from the exported query window only; not a full user "
    "distribution, overall success rate, or release pass verdict.",
    "Query take limits, client queue drops, and opt-in diagnostic consent "
    "affect representativeness.",
    "Descriptive summary only; no automated regression verdict. Debug, dirty, "
    "or unknown-revision samples are not valid release baselines.",
    "P50 and P95 use nearest-rank; P95 is emitted only with at least 20 "
    "samples, and P99 is never emitted.",
)


class SummaryError(Exception):
    """A fixed error message safe to display without input content or paths."""


def _load_query_diagnostics():
    module = sys.modules.get("query_diagnostics")
    if module is not None:
        return module
    path = Path(__file__).resolve().with_name("query_diagnostics.py")
    spec = importlib.util.spec_from_file_location("query_diagnostics", path)
    if spec is None or spec.loader is None:
        raise SummaryError("Diagnostic allowlist module is unavailable.")
    module = importlib.util.module_from_spec(spec)
    sys.modules["query_diagnostics"] = module
    spec.loader.exec_module(module)
    return module


@dataclass(frozen=True)
class MetricSpec:
    name: str
    event: str
    field: str
    outcome: str
    stage: str | None = None
    include_llm_dims: bool = False


METRIC_SPECS = (
    MetricSpec("bootstrap.first_frame_ms", "bootstrap.first_frame", "elapsedMsSinceStart", "observed"),
    MetricSpec("bootstrap.composer_editable_ms", "bootstrap.composer_editable", "elapsedMsSinceStart", "observed"),
    MetricSpec("bootstrap.ready_ms", "bootstrap.ready", "elapsedMsSinceStart", "succeeded"),
    MetricSpec("bootstrap.failed_ms", "bootstrap.failed", "elapsedMsSinceStart", "failed"),
    MetricSpec("llm.first_chunk_ms", "llm.first_chunk", "firstChunkMs", "in_progress", include_llm_dims=True),
    MetricSpec("llm.request_total_ms", "llm.request.done", "totalMs", "succeeded", include_llm_dims=True),
    MetricSpec("llm.request_first_chunk_ms", "llm.request.done", "firstChunkMs", "succeeded", include_llm_dims=True),
    MetricSpec("llm.request_failed_ms", "llm.request.failed", "totalMs", "failed", include_llm_dims=True),
    MetricSpec("streaming.model_first_chunk_ms", "streaming.trace.stage", "elapsedMsFromStart", "in_progress", stage="modelFirstChunk"),
    MetricSpec("streaming.model_request_completed_ms", "streaming.trace.stage", "elapsedMsFromStart", "succeeded", stage="modelRequestCompleted"),
    MetricSpec("streaming.ui_first_visible_ms", "streaming.trace.stage", "elapsedMsFromStart", "observed", stage="uiFirstVisible"),
    MetricSpec("streaming.final_takeover_ms", "streaming.trace.stage", "elapsedMsFromStart", "succeeded", stage="finalTakeover"),
    MetricSpec("run.queue_wait_ms", "run.started", "elapsedMs", "in_progress"),
    MetricSpec("run.completed_ms", "run.completed", "elapsedMs", "succeeded"),
    MetricSpec("run.failed_ms", "run.failed", "elapsedMs", "failed"),
    MetricSpec("run.cancelled_ms", "run.cancelled", "elapsedMs", "cancelled"),
    MetricSpec("run.suspended_ms", "run.suspended", "elapsedMs", "suspended"),
    MetricSpec("webpage.processing_ms", "webpage.content", "processingMs", "succeeded"),
)

_SPECS_BY_KEY = defaultdict(list)
for _spec in METRIC_SPECS:
    _SPECS_BY_KEY[(_spec.event, _spec.stage)].append(_spec)


def _nearest_rank(sorted_values, percentile):
    index = (percentile * len(sorted_values) + 99) // 100 - 1
    return sorted_values[index]


def _non_baseline_reasons(dimensions):
    reasons = []
    mode = dimensions["buildMode"]
    if mode == "debug":
        reasons.append("debug_build")
    elif mode == "unknown":
        reasons.append("unknown_build_mode")
    if dimensions["buildRevision"] is None:
        reasons.append("missing_build_revision")
    source = dimensions["buildSource"]
    if source == "dirty":
        reasons.append("dirty_build_source")
    elif source != "clean":
        reasons.append("unknown_build_source")
    return reasons


def _format_utc(dt):
    return dt.isoformat(timespec="milliseconds").replace("+00:00", "Z")


def summarize(rows):
    """Aggregate exported diagnostic event dicts into a safe offline summary."""
    query = _load_query_diagnostics()
    total_rows = 0
    accepted_rows = 0
    excluded_synthetic = 0
    excluded_duplicates = 0
    missing_event_id = 0
    rejected_field_values = 0
    unmatched_rows = 0
    seen_event_ids = set()
    earliest_dt = None
    latest_dt = None

    # group_key -> metric_name -> accumulator dict
    buckets = {}

    for raw_row in rows:
        total_rows += 1
        if not isinstance(raw_row, dict):
            raise SummaryError("Performance summary input lines must be JSON objects.")
        if raw_row.get("synthetic") is True:
            excluded_synthetic += 1
            continue

        clean = {}
        for field, value in raw_row.items():
            if value is None:
                continue
            if isinstance(field, str) and query.safe_value(field, value):
                clean[field] = value
            else:
                rejected_field_values += 1

        if "buildRevision" not in clean and clean.get("buildSource") in ("clean", "dirty"):
            clean["buildSource"] = "unknown"
            rejected_field_values += 1

        event_id = clean.get("eventId")
        if event_id is None:
            missing_event_id += 1
        else:
            if event_id in seen_event_ids:
                excluded_duplicates += 1
                continue
            seen_event_ids.add(event_id)

        accepted_rows += 1

        raw_time = clean.get("_time")
        if raw_time is not None:
            parsed_dt = query.timestamp(raw_time)
            if earliest_dt is None or parsed_dt < earliest_dt:
                earliest_dt = parsed_dt
            if latest_dt is None or parsed_dt > latest_dt:
                latest_dt = parsed_dt

        event_name = clean.get("event")
        stage_name = clean.get("stage") if event_name == "streaming.trace.stage" else None
        specs = _SPECS_BY_KEY.get((event_name, stage_name))
        if not specs:
            unmatched_rows += 1
            continue

        for spec in specs:
            group_key = (
                clean.get("platform", "unknown"),
                clean.get("product", "unknown"),
                clean.get("buildMode", "unknown"),
                clean.get("buildRevision"),
                clean.get("buildSource", "unknown"),
                clean.get("apiStyle") if spec.include_llm_dims else None,
                clean.get("purpose") if spec.include_llm_dims else None,
                spec.outcome,
            )
            group_metrics = buckets.setdefault(group_key, {})
            acc = group_metrics.get(spec.name)
            if acc is None:
                acc = {
                    "spec": spec,
                    "eventCount": 0,
                    "samples": [],
                    "missingValueCount": 0,
                    "invalidValueCount": 0,
                }
                group_metrics[spec.name] = acc

            acc["eventCount"] += 1
            if spec.field not in raw_row or raw_row[spec.field] is None:
                acc["missingValueCount"] += 1
            elif spec.field not in clean:
                acc["invalidValueCount"] += 1
            else:
                acc["samples"].append(clean[spec.field])

    groups = []
    for group_key in sorted(
        buckets.keys(),
        key=lambda item: tuple("" if part is None else part for part in item),
    ):
        (
            platform,
            product,
            build_mode,
            build_revision,
            build_source,
            api_style,
            purpose,
            outcome,
        ) = group_key
        dimensions = {
            "platform": platform,
            "product": product,
            "buildMode": build_mode,
            "buildRevision": build_revision,
            "buildSource": build_source,
            "apiStyle": api_style,
            "purpose": purpose,
            "outcome": outcome,
        }
        metrics_out = {}
        for metric_name in sorted(buckets[group_key].keys()):
            acc = buckets[group_key][metric_name]
            spec = acc["spec"]
            ordered = sorted(acc["samples"])
            entry = {
                "unit": "ms",
                "event": spec.event,
                "field": spec.field,
                "eventCount": acc["eventCount"],
                "sampleCount": len(ordered),
                "missingValueCount": acc["missingValueCount"],
                "invalidValueCount": acc["invalidValueCount"],
            }
            if spec.stage is not None:
                entry["stage"] = spec.stage
            if ordered:
                entry["min"] = ordered[0]
                entry["max"] = ordered[-1]
                entry["p50"] = _nearest_rank(ordered, 50)
            if len(ordered) >= MIN_SAMPLES_FOR_P95:
                entry["p95"] = _nearest_rank(ordered, 95)
            metrics_out[metric_name] = entry

        groups.append({
            "dimensions": dimensions,
            "nonBaselineReasons": _non_baseline_reasons(dimensions),
            "metrics": metrics_out,
        })

    return {
        "schemaVersion": 1,
        "reportKind": "offline_diagnostic_summary",
        "caveats": list(CAVEATS),
        "input": {
            "totalRows": total_rows,
            "acceptedRows": accepted_rows,
            "excludedSynthetic": excluded_synthetic,
            "excludedDuplicates": excluded_duplicates,
            "missingEventId": missing_event_id,
            "rejectedFieldValues": rejected_field_values,
            "unmatchedRows": unmatched_rows,
            "timeWindowUtc": {
                "earliest": None if earliest_dt is None else _format_utc(earliest_dt),
                "latest": None if latest_dt is None else _format_utc(latest_dt),
            },
        },
        "groups": groups,
    }


def read_jsonl(path):
    """Read bounded JSON Lines of objects without leaking file paths or content."""
    rows = []
    total_bytes = 0
    line_count = 0
    try:
        with Path(path).open("rb") as handle:
            while True:
                raw_line = handle.readline(MAX_LINE_BYTES + 1)
                if not raw_line:
                    break
                if len(raw_line) > MAX_LINE_BYTES:
                    raise SummaryError("Performance summary input exceeds size limits.")
                total_bytes += len(raw_line)
                if total_bytes > MAX_INPUT_BYTES:
                    raise SummaryError("Performance summary input exceeds size limits.")
                line_count += 1
                if line_count > MAX_LINES:
                    raise SummaryError("Performance summary input exceeds size limits.")
                try:
                    text = raw_line.decode("utf-8")
                except UnicodeDecodeError:
                    raise SummaryError("Performance summary input must be valid UTF-8.") from None
                if not text.strip():
                    continue
                try:
                    parsed = json.loads(text)
                except (ValueError, RecursionError):
                    raise SummaryError("Performance summary input contains invalid JSON.") from None
                if not isinstance(parsed, dict):
                    raise SummaryError("Performance summary input lines must be JSON objects.")
                rows.append(parsed)
    except OSError:
        raise SummaryError("Cannot read the performance summary input file.") from None
    return rows


def arguments(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("input_file", help="Path to JSONL exported by query_diagnostics.py")
    return parser.parse_args(argv)


def main(argv=None):
    args = arguments(argv)
    try:
        report = summarize(read_jsonl(args.input_file))
    except SummaryError as error:
        print(error, file=sys.stderr)
        return 1
    print(json.dumps(report, indent=2, sort_keys=False))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
