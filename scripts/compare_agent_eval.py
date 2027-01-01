#!/usr/bin/env python3
"""Compare two local Agent Eval reports and flag quality or cost regressions."""

import argparse
import json
import math
from pathlib import Path
import sys

MAX_JSON_BYTES = 16 * 1024 * 1024


class EvalCompareError(Exception):
    """Raised when an eval report or threshold configuration is invalid."""


def _is_finite_number(value):
    return type(value) in (int, float) and math.isfinite(value)


def _load_json(path_str):
    path = Path(path_str)
    if not path.is_file():
        raise EvalCompareError(f"File not found: {path.name}")
    raw = path.read_bytes()
    if len(raw) > MAX_JSON_BYTES:
        raise EvalCompareError("Eval report exceeds maximum supported size.")
    try:
        data = json.loads(raw.decode("utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError) as exc:
        raise EvalCompareError(f"Invalid JSON in {path.name}.") from exc
    if not isinstance(data, dict):
        raise EvalCompareError("Eval report root must be a JSON object.")
    return data


def _validate_report(report, label):
    if report.get("schemaVersion") != 1:
        raise EvalCompareError(f"{label} requires schemaVersion == 1.")
    suite = report.get("suiteName")
    mode = report.get("mode")
    cases = report.get("cases")
    if not isinstance(suite, str) or not suite.strip():
        raise EvalCompareError(f"{label} requires non-empty suiteName.")
    if not isinstance(mode, str) or not mode.strip():
        raise EvalCompareError(f"{label} requires non-empty mode.")
    if not isinstance(cases, list) or not cases:
        raise EvalCompareError(f"{label} requires a non-empty cases list.")

    indexed = {}
    for entry in cases:
        if not isinstance(entry, dict):
            raise EvalCompareError(f"{label} contains a non-object case.")
        case_id = entry.get("caseId")
        route = entry.get("route")
        if not isinstance(case_id, str) or not case_id.strip():
            raise EvalCompareError(f"{label} case missing caseId.")
        if not isinstance(route, str) or not route.strip():
            raise EvalCompareError(f"{label} case missing route.")
        key = f"{case_id}::{route}"
        if key in indexed:
            raise EvalCompareError(f"{label} has duplicate case key {key}.")
        usage = entry.get("usage")
        checks = entry.get("checks")
        if not isinstance(usage, dict) or not isinstance(checks, dict):
            raise EvalCompareError(f"{label} case {key} missing usage or checks.")
        for field in ("parentRequests", "childRequests", "inputTokens", "outputTokens"):
            if not _is_finite_number(usage.get(field)) or usage[field] < 0:
                raise EvalCompareError(f"{label} case {key} has invalid usage.{field}.")
        if not _is_finite_number(entry.get("elapsedMs")) or entry["elapsedMs"] < 0:
            raise EvalCompareError(f"{label} case {key} has invalid elapsedMs.")
        indexed[key] = entry
    return suite.strip(), mode.strip(), indexed


def _aggregate(cases):
    total = len(cases)
    passed = sum(1 for c in cases if c.get("passed") is True)
    grounded = sum(1 for c in cases if c["checks"].get("sourceGroundingPassed") is True)
    misdelegated = sum(1 for c in cases if c["checks"].get("misdelegated") is True)
    total_requests = sum(
        c["usage"]["parentRequests"] + c["usage"]["childRequests"] for c in cases
    )
    total_input = sum(c["usage"]["inputTokens"] for c in cases)
    total_output = sum(c["usage"]["outputTokens"] for c in cases)
    total_elapsed = sum(c["elapsedMs"] for c in cases)
    return {
        "totalCases": total,
        "passedCases": passed,
        "passRate": passed / total if total else 0.0,
        "groundingRate": grounded / total if total else 0.0,
        "misdelegationRate": misdelegated / total if total else 0.0,
        "totalRequests": total_requests,
        "totalInputTokens": total_input,
        "totalOutputTokens": total_output,
        "totalTokens": total_input + total_output,
        "totalElapsedMs": total_elapsed,
    }


def _pct_delta(base_value, cand_value):
    if base_value == 0:
        return 0.0 if cand_value == 0 else 100.0
    return ((cand_value - base_value) / base_value) * 100.0


def compare_eval_reports(
    baseline_report,
    candidate_report,
    *,
    max_pass_rate_drop=0.0,
    max_grounding_rate_drop=0.0,
    max_misdelegation_rate_increase=0.0,
    max_token_increase_pct=25.0,
    max_latency_increase_pct=35.0,
):
    """Compare baseline and candidate Agent Eval reports on matched cases."""
    base_suite, base_mode, base_cases = _validate_report(baseline_report, "baseline")
    cand_suite, cand_mode, cand_cases = _validate_report(candidate_report, "candidate")

    incomparable = []
    if base_suite != cand_suite:
        incomparable.append(f"suite_mismatch:{base_suite}!={cand_suite}")
    if base_mode != cand_mode:
        incomparable.append(f"mode_mismatch:{base_mode}!={cand_mode}")

    matched_keys = sorted(set(base_cases) & set(cand_cases))
    baseline_only = sorted(set(base_cases) - set(cand_cases))
    candidate_only = sorted(set(cand_cases) - set(base_cases))
    if not matched_keys:
        incomparable.append("no_matched_cases")

    base_matched = [base_cases[k] for k in matched_keys]
    cand_matched = [cand_cases[k] for k in matched_keys]
    base_agg = _aggregate(base_matched)
    cand_agg = _aggregate(cand_matched)

    case_diffs = []
    regressed_cases = []
    improved_cases = []
    for key in matched_keys:
        b = base_cases[key]
        c = cand_cases[key]
        b_tokens = b["usage"]["inputTokens"] + b["usage"]["outputTokens"]
        c_tokens = c["usage"]["inputTokens"] + c["usage"]["outputTokens"]
        b_reqs = b["usage"]["parentRequests"] + b["usage"]["childRequests"]
        c_reqs = c["usage"]["parentRequests"] + c["usage"]["childRequests"]
        status = "unchanged"
        if b.get("passed") is True and c.get("passed") is not True:
            status = "regressed"
            regressed_cases.append(key)
        elif b.get("passed") is not True and c.get("passed") is True:
            status = "improved"
            improved_cases.append(key)
        case_diffs.append(
            {
                "key": key,
                "caseId": b["caseId"],
                "route": b["route"],
                "status": status,
                "baselinePassed": b.get("passed") is True,
                "candidatePassed": c.get("passed") is True,
                "requestDelta": c_reqs - b_reqs,
                "tokenDelta": c_tokens - b_tokens,
                "tokenDeltaPct": round(_pct_delta(b_tokens, c_tokens), 2),
                "elapsedMsDelta": c["elapsedMs"] - b["elapsedMs"],
                "parentContextCharsDelta": (
                    c.get("parentContextChars", 0) - b.get("parentContextChars", 0)
                ),
            }
        )

    regressions = list(incomparable)
    pass_drop = base_agg["passRate"] - cand_agg["passRate"]
    if pass_drop > max_pass_rate_drop + 1e-9:
        regressions.append(
            f"pass_rate_dropped:{base_agg['passRate']:.3f}->{cand_agg['passRate']:.3f}"
        )

    grounding_drop = base_agg["groundingRate"] - cand_agg["groundingRate"]
    if grounding_drop > max_grounding_rate_drop + 1e-9:
        regressions.append(
            f"grounding_rate_dropped:{base_agg['groundingRate']:.3f}->{cand_agg['groundingRate']:.3f}"
        )

    misdelegation_increase = (
        cand_agg["misdelegationRate"] - base_agg["misdelegationRate"]
    )
    if misdelegation_increase > max_misdelegation_rate_increase + 1e-9:
        regressions.append(
            f"misdelegation_rate_increased:{base_agg['misdelegationRate']:.3f}->{cand_agg['misdelegationRate']:.3f}"
        )

    token_increase_pct = _pct_delta(base_agg["totalTokens"], cand_agg["totalTokens"])
    if (
        max_token_increase_pct is not None
        and token_increase_pct > max_token_increase_pct + 1e-9
    ):
        regressions.append(f"token_increase_exceeded:{token_increase_pct:.2f}%")

    latency_increase_pct = _pct_delta(
        base_agg["totalElapsedMs"], cand_agg["totalElapsedMs"]
    )
    if (
        max_latency_increase_pct is not None
        and base_agg["totalElapsedMs"] > 0
        and latency_increase_pct > max_latency_increase_pct + 1e-9
    ):
        regressions.append(f"latency_increase_exceeded:{latency_increase_pct:.2f}%")

    return {
        "verdict": "fail" if regressions else "pass",
        "suiteName": base_suite,
        "mode": base_mode,
        "matchedCases": len(matched_keys),
        "baselineOnlyCases": baseline_only,
        "candidateOnlyCases": candidate_only,
        "regressedCases": regressed_cases,
        "improvedCases": improved_cases,
        "regressions": regressions,
        "baseline": base_agg,
        "candidate": cand_agg,
        "deltas": {
            "passRateDelta": round(cand_agg["passRate"] - base_agg["passRate"], 4),
            "groundingRateDelta": round(
                cand_agg["groundingRate"] - base_agg["groundingRate"], 4
            ),
            "misdelegationRateDelta": round(
                cand_agg["misdelegationRate"] - base_agg["misdelegationRate"], 4
            ),
            "totalRequestsDelta": (
                cand_agg["totalRequests"] - base_agg["totalRequests"]
            ),
            "totalTokensDelta": cand_agg["totalTokens"] - base_agg["totalTokens"],
            "totalTokensDeltaPct": round(token_increase_pct, 2),
            "totalElapsedMsDelta": (
                cand_agg["totalElapsedMs"] - base_agg["totalElapsedMs"]
            ),
            "totalElapsedMsDeltaPct": round(latency_increase_pct, 2),
        },
        "cases": case_diffs,
    }


def render_markdown(result):
    b = result["baseline"]
    c = result["candidate"]
    d = result["deltas"]
    lines = [
        f"# Agent Eval Comparison ({result['suiteName']} · {result['mode']})",
        "",
        f"- Verdict: **{result['verdict'].upper()}**",
        f"- Matched cases: {result['matchedCases']}",
        f"- Pass rate: {b['passRate']:.1%} -> {c['passRate']:.1%} ({d['passRateDelta']:+.1%})",
        f"- Grounding rate: {b['groundingRate']:.1%} -> {c['groundingRate']:.1%} ({d['groundingRateDelta']:+.1%})",
        f"- Misdelegation rate: {b['misdelegationRate']:.1%} -> {c['misdelegationRate']:.1%} ({d['misdelegationRateDelta']:+.1%})",
        f"- Total requests: {b['totalRequests']} -> {c['totalRequests']} ({d['totalRequestsDelta']:+d})",
        f"- Total tokens: {b['totalTokens']} -> {c['totalTokens']} ({d['totalTokensDeltaPct']:+.2f}%)",
        f"- Total elapsed ms: {b['totalElapsedMs']} -> {c['totalElapsedMs']} ({d['totalElapsedMsDeltaPct']:+.2f}%)",
    ]
    if result["regressions"]:
        lines.append("")
        lines.append("## Regressions")
        for item in result["regressions"]:
            lines.append(f"- `{item}`")
    lines.extend(
        [
            "",
            "| Case | Route | Status | Req Delta | Token Delta | Latency Delta (ms) |",
            "| --- | --- | --- | ---: | ---: | ---: |",
        ]
    )
    for case in result["cases"]:
        lines.append(
            f"| {case['caseId']} | {case['route']} | {case['status']} "
            f"| {case['requestDelta']:+d} | {case['tokenDelta']:+d} ({case['tokenDeltaPct']:+.1f}%) "
            f"| {case['elapsedMsDelta']:+d} |"
        )
    return "\n".join(lines)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("baseline", help="Path to baseline eval JSON report.")
    parser.add_argument("candidate", help="Path to candidate eval JSON report.")
    parser.add_argument(
        "--format",
        choices=("markdown", "json"),
        default="markdown",
        help="Output format (default: markdown).",
    )
    parser.add_argument("--max-pass-rate-drop", type=float, default=0.0)
    parser.add_argument("--max-grounding-rate-drop", type=float, default=0.0)
    parser.add_argument("--max-misdelegation-rate-increase", type=float, default=0.0)
    parser.add_argument("--max-token-increase-pct", type=float, default=25.0)
    parser.add_argument("--max-latency-increase-pct", type=float, default=35.0)
    args = parser.parse_args(argv)

    try:
        baseline = _load_json(args.baseline)
        candidate = _load_json(args.candidate)
        result = compare_eval_reports(
            baseline,
            candidate,
            max_pass_rate_drop=args.max_pass_rate_drop,
            max_grounding_rate_drop=args.max_grounding_rate_drop,
            max_misdelegation_rate_increase=args.max_misdelegation_rate_increase,
            max_token_increase_pct=args.max_token_increase_pct,
            max_latency_increase_pct=args.max_latency_increase_pct,
        )
    except EvalCompareError as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 2

    if args.format == "json":
        print(json.dumps(result, indent=2, ensure_ascii=False))
    else:
        print(render_markdown(result))
    return 0 if result["verdict"] == "pass" else 1


if __name__ == "__main__":
    raise SystemExit(main())
