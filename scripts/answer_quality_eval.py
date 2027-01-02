#!/usr/bin/env python3
"""Answer Quality & Richness Eval runner: Playwright artifact inspection,
multimodal Rubric Judge, governance-checked comparator, and interactive HTML
human-calibration board.
"""

from __future__ import annotations

import argparse
import base64
from collections import Counter
from concurrent.futures import ThreadPoolExecutor, as_completed
import hashlib
import html as html_lib
import json
import math
import os
from pathlib import Path
import re
import sys
import urllib.error
import urllib.request
from typing import Any, Dict, List, Optional, Tuple


CHROME_CANDIDATES = (
    "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
    "/Applications/Chromium.app/Contents/Chromium",
    "/usr/bin/google-chrome",
    "/usr/bin/chromium",
)


class EvalError(Exception):
    """Raised when an eval input, report, or governance invariant is invalid."""


def _find_chrome() -> Optional[str]:
    for candidate in CHROME_CANDIDATES:
        if os.path.exists(candidate):
            return candidate
    return None


def _read_json(path: Path) -> Dict[str, Any]:
    if not path.is_file():
        raise EvalError(f"File not found: {path.name}")
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError) as exc:
        raise EvalError(f"Invalid JSON in {path.name}") from exc
    if not isinstance(data, dict):
        raise EvalError(f"JSON root must be an object: {path.name}")
    return data


def _sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()[:16]


def _encode_png_data_uri(png_path: Path) -> Optional[str]:
    if not png_path.is_file():
        return None
    raw = png_path.read_bytes()
    if not raw:
        return None
    return "data:image/png;base64," + base64.b64encode(raw).decode("ascii")


def inspect_artifact_with_playwright(
    *,
    html_path: Path,
    out_initial_png: Path,
    out_after_png: Path,
    probe_kind: Optional[str] = None,
) -> Dict[str, Any]:
    """Render one host-wrapped visualization HTML at 390px mobile width and
    optionally probe its primary interactive control.
    """
    try:
        from playwright.sync_api import sync_playwright
    except ImportError:
        return {
            "available": False,
            "ok": False,
            "error": "playwright_not_installed",
        }

    html_content = html_path.read_text(encoding="utf-8")
    page_errors: List[str] = []
    console_errors: List[str] = []
    chrome_exec = _find_chrome()

    with sync_playwright() as pw:
        launch_kwargs: Dict[str, Any] = {"headless": True}
        if chrome_exec:
            launch_kwargs["executable_path"] = chrome_exec
        browser = pw.chromium.launch(**launch_kwargs)
        try:
            context = browser.new_context(
                viewport={"width": 390, "height": 844},
                device_scale_factor=2,
                has_touch=True,
                is_mobile=True,
            )
            page = context.new_page()
            page.on("pageerror", lambda err: page_errors.append(str(err)))
            page.on(
                "console",
                lambda msg: console_errors.append(msg.text)
                if msg.type == "error"
                else None,
            )
            page.set_content(html_content, wait_until="load")
            page.wait_for_timeout(350)

            metrics = page.evaluate(
                """() => {
                  const root = document.getElementById('artifact-root') || document.body;
                  const rect = root.getBoundingClientRect();
                  const overflowPx = Math.max(0, root.scrollWidth - document.documentElement.clientWidth);
                  return {
                    rootWidth: Math.round(rect.width),
                    rootHeight: Math.round(rect.height),
                    overflowPx: Math.round(overflowPx),
                    textSnapshot: (root.innerText || '').trim().slice(0, 800),
                    svgCount: root.querySelectorAll('svg').length,
                    buttonCount: root.querySelectorAll('button').length,
                    rangeCount: root.querySelectorAll('input[type=range]').length
                  };
                }"""
            )
            out_initial_png.parent.mkdir(parents=True, exist_ok=True)
            root_locator = page.locator("#artifact-root")
            if root_locator.count() > 0:
                init_bytes = root_locator.first.screenshot()
            else:
                init_bytes = page.screenshot(full_page=True)
            out_initial_png.write_bytes(init_bytes)
            init_hash = _sha256_bytes(init_bytes)

            interacted = False
            visual_changed = False
            dom_changed = False
            after_file: Optional[str] = None

            if probe_kind and probe_kind.startswith("artifact_"):
                # Prefer range slider for slider probes, otherwise button first.
                range_el = page.locator("#artifact-root input[type=range]")
                btn_el = page.locator("#artifact-root button")
                if "slider" in probe_kind and range_el.count() > 0:
                    range_el.first.evaluate(
                        """(el) => {
                          const min = parseFloat(el.min || '0');
                          const max = parseFloat(el.max || '100');
                          const cur = parseFloat(el.value || String(min));
                          const target = Math.abs(cur - max) > (max - min) * 0.25 ? (min + (max - min) * 0.72) : (min + (max - min) * 0.25);
                          el.value = String(Math.round(target));
                          el.dispatchEvent(new Event('input', { bubbles: true }));
                          el.dispatchEvent(new Event('change', { bubbles: true }));
                        }"""
                    )
                    interacted = True
                elif btn_el.count() > 0:
                    # Click primary button twice when multi-step so we observe progression.
                    btn_el.first.click()
                    page.wait_for_timeout(300)
                    if btn_el.count() > 0:
                        try:
                            btn_el.first.click()
                        except Exception:
                            pass
                    interacted = True
                elif range_el.count() > 0:
                    range_el.first.evaluate(
                        """(el) => {
                          const min = parseFloat(el.min || '0');
                          const max = parseFloat(el.max || '100');
                          el.value = String(Math.round(min + (max - min) * 0.75));
                          el.dispatchEvent(new Event('input', { bubbles: true }));
                          el.dispatchEvent(new Event('change', { bubbles: true }));
                        }"""
                    )
                    interacted = True

                if interacted:
                    page.wait_for_timeout(350)
                    after_text = page.evaluate(
                        "() => ((document.getElementById('artifact-root') || document.body).innerText || '').trim().slice(0, 800)"
                    )
                    after_bytes = (
                        root_locator.first.screenshot()
                        if root_locator.count() > 0
                        else page.screenshot(full_page=True)
                    )
                    out_after_png.write_bytes(after_bytes)
                    after_file = str(out_after_png.name)
                    visual_changed = _sha256_bytes(after_bytes) != init_hash
                    dom_changed = after_text != metrics["textSnapshot"]

            non_blank = len(init_bytes) > 1500 and metrics["rootHeight"] >= 24
            ok = (
                non_blank
                and len(page_errors) == 0
                and len(console_errors) == 0
                and metrics["overflowPx"] <= 4
            )
            return {
                "available": True,
                "ok": ok,
                "nonBlank": non_blank,
                "rootWidth": metrics["rootWidth"],
                "rootHeight": metrics["rootHeight"],
                "overflowPx": metrics["overflowPx"],
                "svgCount": metrics["svgCount"],
                "buttonCount": metrics["buttonCount"],
                "rangeCount": metrics["rangeCount"],
                "pageErrors": page_errors,
                "consoleErrors": console_errors,
                "initialPng": out_initial_png.name,
                "afterPng": after_file,
                "interacted": interacted,
                "visualChanged": visual_changed,
                "domChanged": dom_changed,
            }
        finally:
            browser.close()


def _select_judge_provider(
    defaults_path: Path, provider_id: Optional[str] = None
) -> Dict[str, str]:
    raw = _read_json(defaults_path)
    providers = raw.get("providers") or []
    preferred = provider_id or raw.get("default_provider_id") or ""
    chosen = None
    for item in providers:
        if not isinstance(item, dict):
            continue
        pid = str(item.get("id") or "").strip()
        key = str(item.get("api_key") or item.get("apiKey") or "").strip()
        base = str(item.get("base_url") or item.get("baseUrl") or "").strip()
        style = str(item.get("api_style") or item.get("apiStyle") or "").strip()
        models = item.get("models") or []
        model_id = ""
        for m in models:
            if isinstance(m, dict) and m.get("id") and not m.get("supports_image_generation"):
                model_id = str(m["id"])
                break
        if not (pid and key and base and model_id):
            continue
        spec = {
            "id": pid,
            "api_key": key,
            "base_url": base.rstrip("/"),
            "api_style": style,
            "model": model_id,
        }
        if preferred and pid == preferred:
            chosen = spec
            break
        if chosen is None:
            chosen = spec
    if chosen is None:
        raise EvalError("No usable Judge provider found in defaults file.")
    return chosen


def _extract_json_object(text: str) -> Dict[str, Any]:
    cleaned = text.strip()
    fence = re.search(r"```(?:json)?\s*(\{[\s\S]*?\})\s*```", cleaned)
    if fence:
        cleaned = fence.group(1)
    else:
        start = cleaned.find("{")
        end = cleaned.rfind("}")
        if start >= 0 and end > start:
            cleaned = cleaned[start : end + 1]
    parsed = json.loads(cleaned)
    if not isinstance(parsed, dict):
        raise ValueError("Judge output is not a JSON object.")
    return parsed


def _build_judge_prompt(
    case_record: Dict[str, Any], rubric: Dict[str, Any]
) -> str:
    case_meta = case_record["case"]
    l1 = case_record["l1"]
    criteria_lines = []
    for c in rubric["criteria"]:
        anchors = c["anchors"]
        criteria_lines.append(
            f"- {c['id']} ({c['label']}, weight={c['weight']}):\n"
            f"  2分: {anchors['2']}\n"
            f"  1分: {anchors['1']}\n"
            f"  0分: {anchors['0']}"
        )
    allowed_tags = ", ".join(rubric["allowedRootCauseTags"])
    artifact_summary = []
    for art in case_record.get("artifacts") or []:
        artifact_summary.append(
            {
                "id": art.get("id"),
                "title": art.get("title"),
                "type": art.get("type"),
                "sourceChars": art.get("sourceChars"),
                "browserCheck": art.get("browserCheck"),
            }
        )
    return (
        "你是 FlutterAIChat 回答体验与视觉正确性的严格评审官。"
        "你必须同时结合用户提问、必须达成目标、完整回答原文、L1 程序检查结果以及附带的手机端真实渲染截图（若有）进行客观打分。\n"
        "特别注意：\n"
        "1. 仔细检查附带截图中的图形、数值、标签、物理/几何方向（如水位高低、受光方向、齿比大小）是否与事实一致；视觉语义错了必须在 C3 给 0 分！\n"
        "2. 注意：手机端 390px 下多列 Markdown 表格右侧边缘渐隐表示「支持横向滑动查看」，并非不可读的死截断——这类表格属于可接受的次要瑕疵（C3 最多扣到 1 分，不得因此给 0 分；但若换用更适配手机的 CompareView 则可达 2 分）。\n"
        "3. 克制反例（isRestraintControl=true）严禁使用 UI 卡片或多余工具，违规必须在 C2 给 0 分。\n"
        "4. 若本轮工具轨迹里包含 `create_application`，说明模型创建了独立应用卡片（未在聊天气泡内联渲染），请按「层级错配（该用轻量原生 ui 却误开重型独立应用）」评判，不要误判为模型凭空编造。\n"
        "5. 不因单纯堆砌复杂卡片而加分，只看是否真正提升用户理解与行动效率。\n"
        "6. 每个维度必须给出 0/1/2 整数分、一句话具体证据，并在整体上标注最主要的单一扣分负责层（无扣分填 none）。\n\n"
        f"### 评分量表（Rubric v{rubric.get('rubricVersion')}）\n"
        + "\n".join(criteria_lines)
        + f"\n\n允许的根因标签: [{allowed_tags}]\n\n"
        "### 被测用例\n"
        + json.dumps(
            {
                "id": case_meta["id"],
                "archetype": case_meta["archetype"],
                "prompt": case_meta["prompt"],
                "isRestraintControl": case_meta.get("isRestraintControl", False),
                "expectRichUi": case_meta.get("expectRichUi", False),
                "expectInteractive": case_meta.get("expectInteractive", False),
                "expectVisualization": case_meta.get("expectVisualization", False),
                "mustAchieve": case_meta.get("mustAchieve", []),
                "allowedVariation": case_meta.get("allowedVariation", []),
            },
            ensure_ascii=False,
            indent=2,
        )
        + "\n\n### L1 程序检查与轨迹摘要\n"
        + json.dumps(
            {
                "turnStatus": case_record.get("turnStatus"),
                "elapsedMs": case_record.get("elapsedMs"),
                "l1": l1,
                "artifacts": artifact_summary,
            },
            ensure_ascii=False,
            indent=2,
        )
        + "\n\n### 模型完整回答原文\n"
        + (case_record.get("answer") or "(空)")[:6000]
        + "\n\n请只返回一个合法 JSON 对象，格式严格如下：\n"
        '{\n'
        '  "criteria": {\n'
        '    "C1_task_and_fact": {"score": 0|1|2, "evidence": "一句话具体证据", "rootCause": "none|prompt|..."},\n'
        '    "C2_format_fit_and_restraint": {"score": 0|1|2, "evidence": "...", "rootCause": "..."},\n'
        '    "C3_visual_and_semantic_accuracy": {"score": 0|1|2, "evidence": "...", "rootCause": "..."},\n'
        '    "C4_interactive_utility": {"score": 0|1|2, "evidence": "...", "rootCause": "..."},\n'
        '    "C5_conciseness_and_cleanliness": {"score": 0|1|2, "evidence": "...", "rootCause": "..."}\n'
        '  },\n'
        '  "primaryRootCause": "none|prompt|tool_contract|ui_catalog|renderer|visualization_guideline|model_limit",\n'
        '  "summary": "两句话以内的总体体验点评与最值得改进的点"\n'
        "}"
    )


def call_multimodal_judge(
    *,
    provider: Dict[str, str],
    prompt_text: str,
    image_data_uris: List[Tuple[str, str]],
) -> Dict[str, Any]:
    """Call Responses or Chat Completions multimodal endpoint and parse JSON."""
    is_responses = provider["api_style"] == "responses"
    url = (
        f"{provider['base_url']}/responses"
        if is_responses
        else f"{provider['base_url']}/chat/completions"
    )
    if is_responses:
        content: List[Dict[str, Any]] = [{"type": "input_text", "text": prompt_text}]
        for label, uri in image_data_uris:
            content.append({"type": "input_text", "text": f"[附带真机渲染截图: {label}]"})
            content.append({"type": "input_image", "image_url": uri})
        payload = {
            "model": provider["model"],
            "input": [{"role": "user", "content": content}],
        }
    else:
        content = [{"type": "text", "text": prompt_text}]
        for label, uri in image_data_uris:
            content.append({"type": "text", "text": f"[附带真机渲染截图: {label}]"})
            content.append({"type": "image_url", "image_url": {"url": uri}})
        payload = {
            "model": provider["model"],
            "messages": [{"role": "user", "content": content}],
            "temperature": 0.0,
        }

    req = urllib.request.Request(
        url,
        data=json.dumps(payload).encode("utf-8"),
        headers={
            "Content-Type": "application/json",
            "Authorization": f"Bearer {provider['api_key']}",
        },
        method="POST",
    )
    try:
        with urllib.request.urlopen(req, timeout=120) as resp:
            body = json.loads(resp.read().decode("utf-8"))
    except urllib.error.HTTPError as exc:
        detail = exc.read().decode("utf-8", errors="replace")[:300]
        raise EvalError(f"Judge HTTP {exc.code}: {detail}") from exc
    except Exception as exc:
        raise EvalError(f"Judge request failed: {exc}") from exc

    text = ""
    if is_responses:
        if isinstance(body.get("output_text"), str):
            text = body["output_text"]
        else:
            parts: List[str] = []
            for item in body.get("output") or []:
                if isinstance(item, dict) and isinstance(item.get("content"), list):
                    for part in item["content"]:
                        if isinstance(part, dict) and isinstance(part.get("text"), str):
                            parts.append(part["text"])
            text = "".join(parts)
    else:
        choices = body.get("choices") or []
        if choices:
            text = str((choices[0].get("message") or {}).get("content") or "")
    return _extract_json_object(text)


def compute_case_score(
    *,
    l1_passed: bool,
    l1_failures: List[str],
    artifact_checks_ok: bool,
    judge_output: Optional[Dict[str, Any]],
    rubric: Dict[str, Any],
) -> Dict[str, Any]:
    """Deterministic score aggregation enforcing rubric weights and hard caps."""
    cap = int(rubric.get("hardCapMaxScoreOnFailure", 50))
    allowed_tags = set(rubric.get("allowedRootCauseTags") or ["none"])
    criteria_defs = rubric["criteria"]

    if judge_output is None:
        raw_score = 100.0 if (l1_passed and artifact_checks_ok) else 0.0
        return {
            "score": round(raw_score, 1),
            "rawScore": round(raw_score, 1),
            "passed": l1_passed and artifact_checks_ok,
            "hardCapped": not (l1_passed and artifact_checks_ok),
            "hardCapReasons": list(l1_failures)
            + ([] if artifact_checks_ok else ["artifact_browser_check_failed"]),
            "criteria": {},
            "primaryRootCause": "none" if (l1_passed and artifact_checks_ok) else "renderer",
            "summary": "L1-only evaluation (Judge skipped).",
        }

    judge_criteria = judge_output.get("criteria") or {}
    normalized_criteria: Dict[str, Dict[str, Any]] = {}
    weighted_sum = 0.0
    total_weight = sum(float(c["weight"]) for c in criteria_defs)
    hard_cap_reasons: List[str] = []

    if not l1_passed:
        hard_cap_reasons.extend(f"l1:{f}" for f in l1_failures)
    if not artifact_checks_ok:
        hard_cap_reasons.append("artifact_browser_check_failed")

    for cdef in criteria_defs:
        cid = cdef["id"]
        entry = judge_criteria.get(cid) if isinstance(judge_criteria, dict) else None
        raw_val = entry.get("score") if isinstance(entry, dict) else 0
        try:
            score_val = max(0, min(2, int(raw_val)))
        except (TypeError, ValueError):
            score_val = 0
        evidence = (
            str(entry.get("evidence") or "").strip() if isinstance(entry, dict) else ""
        )
        rc = (
            str(entry.get("rootCause") or "none").strip()
            if isinstance(entry, dict)
            else "none"
        )
        if rc not in allowed_tags:
            rc = "model_limit"
        if score_val == 2:
            rc = "none"
        normalized_criteria[cid] = {
            "label": cdef["label"],
            "weight": cdef["weight"],
            "score": score_val,
            "evidence": evidence,
            "rootCause": rc,
        }
        weighted_sum += (score_val / 2.0) * float(cdef["weight"])
        if cdef.get("hardFailOnZero") and score_val == 0:
            hard_cap_reasons.append(f"criterion_zero:{cid}")

    raw_score = (weighted_sum / total_weight) * 100.0 if total_weight > 0 else 0.0
    hard_capped = len(hard_cap_reasons) > 0
    final_score = min(raw_score, float(cap)) if hard_capped else raw_score
    passed = (not hard_capped) and (final_score >= 70.0)

    primary_rc = str(judge_output.get("primaryRootCause") or "none").strip()
    if primary_rc not in allowed_tags:
        primary_rc = "model_limit"
    if passed and all(v["score"] == 2 for v in normalized_criteria.values()):
        primary_rc = "none"

    return {
        "score": round(final_score, 1),
        "rawScore": round(raw_score, 1),
        "passed": passed,
        "hardCapped": hard_capped,
        "hardCapReasons": hard_cap_reasons,
        "criteria": normalized_criteria,
        "primaryRootCause": primary_rc,
        "summary": str(judge_output.get("summary") or "").strip(),
    }


def _aggregate_report(
    *,
    manifest: Dict[str, Any],
    rubric: Dict[str, Any],
    scored_cases: List[Dict[str, Any]],
    judge_model: Optional[str],
) -> Dict[str, Any]:
    total = len(scored_cases)
    passed = sum(1 for c in scored_cases if c["scoring"]["passed"])
    avg_score = (
        round(sum(c["scoring"]["score"] for c in scored_cases) / total, 2)
        if total
        else 0.0
    )
    restraint = [c for c in scored_cases if c["case"].get("isRestraintControl")]
    restraint_passed = sum(1 for c in restraint if c["scoring"]["passed"])

    criterion_avgs: Dict[str, float] = {}
    for cdef in rubric["criteria"]:
        cid = cdef["id"]
        vals = [
            c["scoring"]["criteria"][cid]["score"]
            for c in scored_cases
            if cid in c["scoring"]["criteria"]
        ]
        criterion_avgs[cid] = round(sum(vals) / len(vals), 3) if vals else 0.0

    rc_counter: Counter[str] = Counter()
    for c in scored_cases:
        for crit in c["scoring"]["criteria"].values():
            if crit["score"] < 2 and crit["rootCause"] != "none":
                rc_counter[crit["rootCause"]] += 2 - crit["score"]
        if not c["scoring"]["criteria"] and c["scoring"]["primaryRootCause"] != "none":
            rc_counter[c["scoring"]["primaryRootCause"]] += 1

    total_tokens = sum(
        (c.get("usage") or {}).get("inputTokens", 0)
        + (c.get("usage") or {}).get("outputTokens", 0)
        for c in scored_cases
    )
    total_elapsed = sum(int(c.get("elapsedMs") or 0) for c in scored_cases)

    return {
        "schemaVersion": 1,
        "generatedAtUtc": manifest.get("generatedAtUtc"),
        "gitSha": manifest.get("gitSha"),
        "split": manifest.get("split"),
        "providerId": manifest.get("providerId"),
        "modelId": manifest.get("modelId"),
        "judgeModel": judge_model,
        "datasetHash": manifest.get("datasetHash"),
        "rubricHash": manifest.get("rubricHash"),
        "rubricVersion": rubric.get("rubricVersion"),
        "systemPromptChars": manifest.get("systemPromptChars", 0),
        "summary": {
            "totalCases": total,
            "passedCases": passed,
            "passRate": round(passed / total, 4) if total else 0.0,
            "averageScore": avg_score,
            "restraintCases": len(restraint),
            "restraintPassed": restraint_passed,
            "restraintPassRate": (
                round(restraint_passed / len(restraint), 4) if restraint else 1.0
            ),
            "criterionAverages": criterion_avgs,
            "rootCausePareto": [
                {"rootCause": k, "deductionPoints": v}
                for k, v in rc_counter.most_common()
            ],
            "totalTokens": total_tokens,
            "totalElapsedMs": total_elapsed,
        },
        "cases": scored_cases,
    }


def render_report_markdown(report: Dict[str, Any]) -> str:
    s = report["summary"]
    lines = [
        f"# Answer Quality Eval Report ({report.get('split')} · {report.get('modelId')})",
        "",
        f"- Git SHA: `{report.get('gitSha')}` | Dataset hash: `{report.get('datasetHash')}` | Rubric hash: `{report.get('rubricHash')}`",
        f"- System Prompt Chars: `{report.get('systemPromptChars')}` | Judge: `{report.get('judgeModel') or 'L1-only'}`",
        f"- Pass Rate: **{s['passedCases']}/{s['totalCases']} ({s['passRate']:.1%})** | Average Score: **{s['averageScore']:.1f} / 100**",
        f"- Restraint Controls: **{s['restraintPassed']}/{s['restraintCases']} ({s['restraintPassRate']:.1%})**",
        f"- Total Tokens: `{s['totalTokens']}` | Total Elapsed: `{s['totalElapsedMs']} ms`",
        "",
        "## Root-Cause Pareto (扣分根因排行)",
    ]
    pareto = s.get("rootCausePareto") or []
    if pareto:
        for item in pareto:
            lines.append(f"- `{item['rootCause']}`: {item['deductionPoints']} deduction pts")
    else:
        lines.append("- None")

    lines.extend(
        [
            "",
            "## Case Breakdown",
            "",
            "| Case | Archetype | Score | Pass | L1 | Primary Root Cause | Summary |",
            "| --- | --- | ---: | :---: | :---: | --- | --- |",
        ]
    )
    for c in report["cases"]:
        sc = c["scoring"]
        l1_ok = "OK" if c["l1"]["passed"] else "FAIL"
        summary_short = sc["summary"].replace("|", "/").replace("\n", " ")[:90]
        lines.append(
            f"| `{c['case']['id']}` | {c['case']['archetype']} | {sc['score']:.1f} | "
            f"{'PASS' if sc['passed'] else 'FAIL'} | {l1_ok} | `{sc['primaryRootCause']}` | {summary_short} |"
        )
    return "\n".join(lines)


def render_review_html(report: Dict[str, Any], run_dir: Path) -> str:
    """Generate a single self-contained HTML board for visual inspection and
    human preference calibration (exporting calibration.json).
    """
    s = report["summary"]
    cards_html: List[str] = []

    for c in report["cases"]:
        cid = c["case"]["id"]
        sc = c["scoring"]
        badge_cls = "pass" if sc["passed"] else "fail"
        badge_txt = f"{'PASS' if sc['passed'] else 'FAIL'} · {sc['score']:.1f}"

        imgs: List[Tuple[str, str]] = []
        shots = c.get("screenshots") or {}
        if shots.get("flutterInitial"):
            uri = _encode_png_data_uri(run_dir / shots["flutterInitial"])
            if uri:
                imgs.append(("Flutter 390px 初始", uri))
        if shots.get("flutterAfter"):
            uri = _encode_png_data_uri(run_dir / shots["flutterAfter"])
            if uri:
                imgs.append(("Flutter 交互后", uri))
        for art in c.get("artifacts") or []:
            bc = art.get("browserCheck") or {}
            if bc.get("initialPng"):
                uri = _encode_png_data_uri(run_dir / "assets" / bc["initialPng"])
                if uri:
                    imgs.append((f"Artifact 初始 ({art.get('title') or art.get('id')})", uri))
            if bc.get("afterPng"):
                uri = _encode_png_data_uri(run_dir / "assets" / bc["afterPng"])
                if uri:
                    imgs.append(("Artifact 交互后", uri))

        img_html = "".join(
            f'<figure><figcaption>{html_lib.escape(label)}</figcaption>'
            f'<img src="{uri}" alt="{html_lib.escape(label)}"></figure>'
            for label, uri in imgs
        )
        crit_rows = "".join(
            f"<tr><td>{html_lib.escape(v['label'])}</td>"
            f"<td class='num s{v['score']}'>{v['score']}/2</td>"
            f"<td><code>{html_lib.escape(v['rootCause'])}</code></td>"
            f"<td>{html_lib.escape(v['evidence'])}</td></tr>"
            for v in sc["criteria"].values()
        )
        l1_fail_txt = (
            "全部通过"
            if c["l1"]["passed"]
            else ", ".join(c["l1"]["failures"])
        )
        tools_txt = ", ".join(c["l1"]["toolCalls"]) or "无"
        comps_txt = ", ".join(c["l1"]["usedComponents"]) or "无"

        cards_html.append(
            f"""
<section class="case-card" data-case-id="{html_lib.escape(cid)}">
  <div class="case-head">
    <div>
      <h2>{html_lib.escape(c['case']['title'])} <span class="cid">{html_lib.escape(cid)}</span></h2>
      <div class="sub">原型: <code>{html_lib.escape(c['case']['archetype'])}</code> · 工具: <code>{html_lib.escape(tools_txt)}</code> · 组件: <code>{html_lib.escape(comps_txt)}</code> · 耗时: {c.get('elapsedMs', 0)}ms</div>
    </div>
    <span class="badge {badge_cls}">{badge_txt}</span>
  </div>
  <div class="prompt"><strong>用户提问：</strong>{html_lib.escape(c['case']['prompt'])}</div>
  <div class="shots">{img_html or '<div class="empty">无截图</div>'}</div>
  <div class="meta-line"><strong>L1 硬门禁：</strong>{html_lib.escape(l1_fail_txt)} ｜ <strong>主根因：</strong><code>{html_lib.escape(sc['primaryRootCause'])}</code></div>
  <div class="summary-line"><strong>Judge 点评：</strong>{html_lib.escape(sc['summary'])}</div>
  <table>
    <thead><tr><th>维度</th><th>得分</th><th>归因</th><th>证据</th></tr></thead>
    <tbody>{crit_rows}</tbody>
  </table>
  <details><summary>查看回答原文（{len(c.get('answer') or '')} 字）</summary><pre>{html_lib.escape(c.get('answer') or '')}</pre></details>
  <div class="calib-bar">
    <span class="calib-label">人工校准：</span>
    <button type="button" class="cal-btn" data-val="agree">同意 Judge</button>
    <button type="button" class="cal-btn" data-val="too_high">Judge 偏高</button>
    <button type="button" class="cal-btn" data-val="too_low">Judge 偏低</button>
    <input type="text" class="cal-note" placeholder="可选：一句话批注（如哪里扣错或漏扣）">
  </div>
</section>
"""
        )

    pareto_badges = "".join(
        f"<span class='pill'>{html_lib.escape(p['rootCause'])}: {p['deductionPoints']}</span>"
        for p in (s.get("rootCausePareto") or [])
    ) or "<span class='pill'>无扣分</span>"

    return f"""<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="UTF-8">
<title>Answer Quality Eval Review · {html_lib.escape(str(report.get('split')))}</title>
<style>
  :root {{ --bg:#faf9f6; --card:#ffffff; --fg:#1f1f1d; --muted:#666560; --border:#e6e3dc; --accent:#c96442; --ok:#15803d; --bad:#b91c1c; }}
  * {{ box-sizing:border-box; }}
  body {{ margin:0; padding:24px; background:var(--bg); color:var(--fg); font-family:-apple-system,BlinkMacSystemFont,"PingFang SC",sans-serif; line-height:1.5; }}
  header {{ max-width:1180px; margin:0 auto 20px; background:var(--card); border:1px solid var(--border); border-radius:14px; padding:18px 22px; display:flex; flex-wrap:wrap; justify-content:space-between; align-items:center; gap:12px; }}
  h1 {{ margin:0 0 6px; font-size:20px; }}
  .stats {{ font-size:13px; color:var(--muted); }}
  .stats strong {{ color:var(--fg); }}
  .pill {{ display:inline-block; background:#f2efe9; border:1px solid var(--border); border-radius:999px; padding:2px 10px; font-size:12px; margin-right:6px; }}
  .export-btn {{ background:var(--accent); color:#fff; border:0; border-radius:10px; padding:10px 16px; font-size:13px; font-weight:600; cursor:pointer; }}
  main {{ max-width:1180px; margin:0 auto; display:flex; flex-direction:column; gap:18px; }}
  .case-card {{ background:var(--card); border:1px solid var(--border); border-radius:14px; padding:18px 20px; }}
  .case-head {{ display:flex; justify-content:space-between; align-items:flex-start; gap:12px; margin-bottom:10px; }}
  .case-head h2 {{ margin:0; font-size:16px; }}
  .cid {{ font-size:12px; color:var(--muted); font-weight:400; margin-left:6px; }}
  .sub {{ font-size:12px; color:var(--muted); margin-top:4px; }}
  .badge {{ padding:4px 10px; border-radius:999px; font-size:12px; font-weight:700; white-space:nowrap; }}
  .badge.pass {{ background:#dcfce7; color:var(--ok); }}
  .badge.fail {{ background:#fee2e2; color:var(--bad); }}
  .prompt {{ background:#f7f5f0; padding:10px 12px; border-radius:8px; font-size:13px; margin-bottom:12px; }}
  .shots {{ display:grid; grid-template-columns:repeat(auto-fit,minmax(240px,340px)); gap:12px; margin-bottom:12px; }}
  figure {{ margin:0; border:1px solid var(--border); border-radius:10px; overflow:hidden; background:#f5f3ee; }}
  figcaption {{ font-size:11px; color:var(--muted); padding:6px 10px; border-bottom:1px solid var(--border); background:#faf8f4; }}
  figure img {{ width:100%; height:auto; display:block; }}
  .meta-line, .summary-line {{ font-size:13px; margin:6px 0; }}
  table {{ width:100%; border-collapse:collapse; font-size:12px; margin:10px 0; }}
  th, td {{ text-align:left; padding:6px 8px; border-bottom:1px solid var(--border); vertical-align:top; }}
  th {{ color:var(--muted); font-weight:600; }}
  .num {{ font-weight:700; white-space:nowrap; }}
  .s2 {{ color:var(--ok); }} .s1 {{ color:#b45309; }} .s0 {{ color:var(--bad); }}
  details {{ margin:8px 0; font-size:12px; }}
  pre {{ white-space:pre-wrap; background:#f7f5f0; padding:10px; border-radius:8px; max-height:280px; overflow:auto; }}
  .calib-bar {{ display:flex; flex-wrap:wrap; align-items:center; gap:8px; margin-top:12px; padding-top:10px; border-top:1px dashed var(--border); }}
  .calib-label {{ font-size:12px; font-weight:600; }}
  .cal-btn {{ border:1px solid var(--border); background:#fff; border-radius:8px; padding:5px 10px; font-size:12px; cursor:pointer; }}
  .cal-btn.active {{ background:var(--fg); color:#fff; border-color:var(--fg); }}
  .cal-note {{ flex:1; min-width:220px; border:1px solid var(--border); border-radius:8px; padding:6px 10px; font-size:12px; }}
</style>
</head>
<body>
<header>
  <div>
    <h1>Answer Quality Eval 审阅与校准板 · {html_lib.escape(str(report.get('split')))} ({html_lib.escape(str(report.get('modelId')))})</h1>
    <div class="stats">
      通过率 <strong>{s['passedCases']}/{s['totalCases']} ({s['passRate']:.1%})</strong> ·
      均分 <strong>{s['averageScore']:.1f}/100</strong> ·
      反例克制 <strong>{s['restraintPassed']}/{s['restraintCases']}</strong> ·
      Prompt 字符 <strong>{report.get('systemPromptChars')}</strong> ·
      Rubric <code>{html_lib.escape(str(report.get('rubricHash')))}</code>
    </div>
    <div style="margin-top:8px;">根因排行：{pareto_badges}</div>
  </div>
  <button class="export-btn" id="exportBtn" type="button">导出 calibration.json</button>
</header>
<main>{''.join(cards_html)}</main>
<script>
const state = {{}};
document.querySelectorAll('.case-card').forEach(card => {{
  const id = card.dataset.caseId;
  state[id] = {{ verdict: '', note: '' }};
  card.querySelectorAll('.cal-btn').forEach(btn => {{
    btn.addEventListener('click', () => {{
      card.querySelectorAll('.cal-btn').forEach(b => b.classList.remove('active'));
      btn.classList.add('active');
      state[id].verdict = btn.dataset.val;
    }});
  }});
  card.querySelector('.cal-note').addEventListener('input', e => {{
    state[id].note = e.target.value.trim();
  }});
}});
document.getElementById('exportBtn').addEventListener('click', () => {{
  const entries = Object.entries(state)
    .filter(([, v]) => v.verdict)
    .map(([caseId, v]) => ({{ caseId, verdict: v.verdict, note: v.note }}));
  const payload = {{
    schemaVersion: 1,
    datasetHash: {json.dumps(report.get('datasetHash'))},
    rubricHash: {json.dumps(report.get('rubricHash'))},
    annotations: entries
  }};
  const blob = new Blob([JSON.stringify(payload, null, 2)], {{ type: 'application/json' }});
  const a = document.createElement('a');
  a.href = URL.createObjectURL(blob);
  a.download = 'calibration.json';
  a.click();
}});
</script>
</body>
</html>"""


def compare_reports(
    baseline: Dict[str, Any],
    candidate: Dict[str, Any],
    *,
    max_prompt_increase_pct: float = 5.0,
    max_score_drop: float = 0.0,
    max_pass_rate_drop: float = 0.0,
    max_token_increase_pct: float = 25.0,
) -> Dict[str, Any]:
    """Compare two Answer Quality Eval reports with strict governance gates."""
    regressions: List[str] = []
    if baseline.get("datasetHash") != candidate.get("datasetHash"):
        regressions.append(
            f"dataset_hash_mismatch:{baseline.get('datasetHash')}!={candidate.get('datasetHash')}"
        )
    if baseline.get("rubricHash") != candidate.get("rubricHash"):
        regressions.append(
            f"rubric_hash_mismatch:{baseline.get('rubricHash')}!={candidate.get('rubricHash')}"
        )

    b_prompt = int(baseline.get("systemPromptChars") or 0)
    c_prompt = int(candidate.get("systemPromptChars") or 0)
    prompt_delta_pct = (
        ((c_prompt - b_prompt) / b_prompt) * 100.0 if b_prompt > 0 else 0.0
    )
    if prompt_delta_pct > max_prompt_increase_pct + 1e-9:
        regressions.append(f"prompt_budget_exceeded:{prompt_delta_pct:+.2f}%")

    b_idx = {c["case"]["id"]: c for c in baseline.get("cases") or []}
    c_idx = {c["case"]["id"]: c for c in candidate.get("cases") or []}
    matched = sorted(set(b_idx) & set(c_idx))
    if not matched:
        regressions.append("no_matched_cases")

    case_diffs = []
    regressed_cases = []
    improved_cases = []
    for cid in matched:
        b = b_idx[cid]
        c = c_idx[cid]
        b_sc = b["scoring"]
        c_sc = c["scoring"]
        delta = round(c_sc["score"] - b_sc["score"], 1)
        status = "unchanged"
        if (b_sc["passed"] and not c_sc["passed"]) or delta < -5.0:
            status = "regressed"
            regressed_cases.append(cid)
        elif (not b_sc["passed"] and c_sc["passed"]) or delta > 5.0:
            status = "improved"
            improved_cases.append(cid)
        if b["case"].get("isRestraintControl") and b_sc["passed"] and not c_sc["passed"]:
            regressions.append(f"restraint_regressed:{cid}")
        case_diffs.append(
            {
                "caseId": cid,
                "archetype": b["case"]["archetype"],
                "baselineScore": b_sc["score"],
                "candidateScore": c_sc["score"],
                "scoreDelta": delta,
                "status": status,
                "baselineRootCause": b_sc["primaryRootCause"],
                "candidateRootCause": c_sc["primaryRootCause"],
            }
        )

    b_sum = baseline["summary"]
    c_sum = candidate["summary"]
    score_drop = b_sum["averageScore"] - c_sum["averageScore"]
    if score_drop > max_score_drop + 1e-9:
        regressions.append(
            f"avg_score_dropped:{b_sum['averageScore']:.1f}->{c_sum['averageScore']:.1f}"
        )
    pass_drop = b_sum["passRate"] - c_sum["passRate"]
    if pass_drop > max_pass_rate_drop + 1e-9:
        regressions.append(
            f"pass_rate_dropped:{b_sum['passRate']:.3f}->{c_sum['passRate']:.3f}"
        )
    b_tok = int(b_sum.get("totalTokens") or 0)
    c_tok = int(c_sum.get("totalTokens") or 0)
    tok_delta_pct = ((c_tok - b_tok) / b_tok) * 100.0 if b_tok > 0 else 0.0
    if tok_delta_pct > max_token_increase_pct + 1e-9:
        regressions.append(f"token_increase_exceeded:{tok_delta_pct:+.2f}%")

    return {
        "verdict": "fail" if regressions else "pass",
        "matchedCases": len(matched),
        "regressions": regressions,
        "improvedCases": improved_cases,
        "regressedCases": regressed_cases,
        "deltas": {
            "averageScoreDelta": round(c_sum["averageScore"] - b_sum["averageScore"], 2),
            "passRateDelta": round(c_sum["passRate"] - b_sum["passRate"], 4),
            "promptCharsDelta": c_prompt - b_prompt,
            "promptCharsDeltaPct": round(prompt_delta_pct, 2),
            "totalTokensDeltaPct": round(tok_delta_pct, 2),
        },
        "cases": case_diffs,
    }


def analyze_calibration(
    report: Dict[str, Any], calibration: Dict[str, Any]
) -> Dict[str, Any]:
    """Measure Judge-vs-Human agreement from exported calibration.json."""
    if report.get("rubricHash") != calibration.get("rubricHash"):
        raise EvalError("Calibration rubricHash does not match report rubricHash.")
    idx = {c["case"]["id"]: c for c in report.get("cases") or []}
    annotations = calibration.get("annotations") or []
    agree = 0
    too_high = 0
    too_low = 0
    disagreements = []

    for ann in annotations:
        cid = ann.get("caseId")
        verdict = ann.get("verdict")
        note = str(ann.get("note") or "").strip()
        if cid not in idx or verdict not in ("agree", "too_high", "too_low"):
            continue
        if verdict == "agree":
            agree += 1
        elif verdict == "too_high":
            too_high += 1
            disagreements.append(
                {
                    "caseId": cid,
                    "verdict": verdict,
                    "judgeScore": idx[cid]["scoring"]["score"],
                    "judgeSummary": idx[cid]["scoring"]["summary"],
                    "humanNote": note,
                }
            )
        else:
            too_low += 1
            disagreements.append(
                {
                    "caseId": cid,
                    "verdict": verdict,
                    "judgeScore": idx[cid]["scoring"]["score"],
                    "judgeSummary": idx[cid]["scoring"]["summary"],
                    "humanNote": note,
                }
            )

    total = agree + too_high + too_low
    return {
        "annotatedCases": total,
        "agreeCount": agree,
        "judgeTooHighCount": too_high,
        "judgeTooLowCount": too_low,
        "agreementRate": round(agree / total, 4) if total else 0.0,
        "readyForOptimization": total >= 6 and (agree / total >= 0.85 if total else False),
        "disagreements": disagreements,
    }


def _cmd_score(args: argparse.Namespace) -> int:
    run_dir = Path(args.run_dir)
    manifest = _read_json(run_dir / "manifest.json")
    rubric_path = Path(args.rubric or manifest.get("rubricPath") or "test/testing/answer_quality_eval/rubric.json")
    rubric = _read_json(rubric_path)
    manifest["rubricHash"] = _sha256_bytes(rubric_path.read_bytes())
    judge_provider = (
        None
        if args.skip_judge
        else _select_judge_provider(Path(args.defaults), args.judge_provider)
    )

    case_records: List[Dict[str, Any]] = []
    for entry in manifest.get("cases") or []:
        rec = _read_json(run_dir / entry["caseFile"])
        probe = rec["case"].get("interactionProbe")
        probe_kind = probe.get("kind") if isinstance(probe, dict) else None

        # Step 1: Render any visualization artifacts with Playwright.
        for art in rec.get("artifacts") or []:
            host_html = run_dir / art["hostHtmlFile"]
            idx = art["index"]
            cid = rec["case"]["id"]
            init_png = run_dir / "assets" / f"{cid}_artifact_{idx}_initial.png"
            after_png = run_dir / "assets" / f"{cid}_artifact_{idx}_after.png"
            art["browserCheck"] = inspect_artifact_with_playwright(
                html_path=host_html,
                out_initial_png=init_png,
                out_after_png=after_png,
                probe_kind=probe_kind,
            )
        case_records.append(rec)

    # Step 2: Score cases with multimodal Rubric Judge (bounded concurrency).
    def score_one(rec: Dict[str, Any]) -> Dict[str, Any]:
        cid = rec["case"]["id"]
        artifacts = rec.get("artifacts") or []
        art_ok = all((a.get("browserCheck") or {}).get("ok", True) for a in artifacts)
        l1_ok = (
            rec["l1"]["passed"]
            and rec.get("runtimeError") is None
            and rec.get("renderException") is None
        )
        l1_failures = list(rec["l1"]["failures"])
        if rec.get("runtimeError"):
            l1_failures.append("runtime_error")
        if rec.get("renderException"):
            l1_failures.append("flutter_render_exception")

        judge_out = None
        if judge_provider is not None:
            images: List[Tuple[str, str]] = []
            shots = rec.get("screenshots") or {}
            if shots.get("flutterInitial"):
                uri = _encode_png_data_uri(run_dir / shots["flutterInitial"])
                if uri:
                    images.append(("Flutter 390px 初始渲染", uri))
            if shots.get("flutterAfter"):
                uri = _encode_png_data_uri(run_dir / shots["flutterAfter"])
                if uri:
                    images.append(("Flutter 交互后", uri))
            for art in artifacts:
                bc = art.get("browserCheck") or {}
                if bc.get("initialPng"):
                    uri = _encode_png_data_uri(run_dir / "assets" / bc["initialPng"])
                    if uri:
                        images.append((f"Artifact {art.get('id')} 初始", uri))
                if bc.get("afterPng"):
                    uri = _encode_png_data_uri(run_dir / "assets" / bc["afterPng"])
                    if uri:
                        images.append((f"Artifact {art.get('id')} 交互后", uri))
            prompt_text = _build_judge_prompt(rec, rubric)
            judge_out = call_multimodal_judge(
                provider=judge_provider,
                prompt_text=prompt_text,
                image_data_uris=images,
            )

        rec["scoring"] = compute_case_score(
            l1_passed=l1_ok,
            l1_failures=l1_failures,
            artifact_checks_ok=art_ok,
            judge_output=judge_out,
            rubric=rubric,
        )
        sc = rec["scoring"]
        print(
            f"[EVAL-SCORE] {cid:28} score={sc['score']:5.1f} "
            f"pass={sc['passed']} rc={sc['primaryRootCause']}"
        )
        return rec

    scored_by_id: Dict[str, Dict[str, Any]] = {}
    with ThreadPoolExecutor(max_workers=max(1, args.concurrency)) as pool:
        futs = {pool.submit(score_one, rec): rec["case"]["id"] for rec in case_records}
        for fut in as_completed(futs):
            rec = fut.result()
            scored_by_id[rec["case"]["id"]] = rec

    ordered = [scored_by_id[r["case"]["id"]] for r in case_records]
    report = _aggregate_report(
        manifest=manifest,
        rubric=rubric,
        scored_cases=ordered,
        judge_model=judge_provider["model"] if judge_provider else None,
    )
    (run_dir / "report.json").write_text(
        json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8"
    )
    md_text = render_report_markdown(report)
    (run_dir / "report.md").write_text(md_text, encoding="utf-8")
    (run_dir / "review.html").write_text(
        render_review_html(report, run_dir), encoding="utf-8"
    )
    print("\n" + md_text)
    return 0


def _cmd_compare(args: argparse.Namespace) -> int:
    baseline = _read_json(Path(args.baseline))
    candidate = _read_json(Path(args.candidate))
    result = compare_reports(
        baseline,
        candidate,
        max_prompt_increase_pct=args.max_prompt_increase_pct,
        max_score_drop=args.max_score_drop,
        max_pass_rate_drop=args.max_pass_rate_drop,
        max_token_increase_pct=args.max_token_increase_pct,
    )
    if args.format == "json":
        print(json.dumps(result, ensure_ascii=False, indent=2))
    else:
        d = result["deltas"]
        print(f"# Answer Quality Eval Comparison — {result['verdict'].upper()}\n")
        print(f"- Avg Score Delta: {d['averageScoreDelta']:+.2f}")
        print(f"- Pass Rate Delta: {d['passRateDelta']:+.1%}")
        print(
            f"- Prompt Chars Delta: {d['promptCharsDelta']:+d} ({d['promptCharsDeltaPct']:+.2f}%)"
        )
        print(f"- Tokens Delta: {d['totalTokensDeltaPct']:+.2f}%")
        if result["regressions"]:
            print("\n## Governance / Regression Failures")
            for r in result["regressions"]:
                print(f"- `{r}`")
    return 0 if result["verdict"] == "pass" else 1


def _cmd_calibrate(args: argparse.Namespace) -> int:
    report = _read_json(Path(args.report))
    calibration = _read_json(Path(args.calibration))
    summary = analyze_calibration(report, calibration)
    print(json.dumps(summary, ensure_ascii=False, indent=2))
    return 0


def main(argv: Optional[List[str]] = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="cmd", required=True)

    p_score = sub.add_parser("score", help="Inspect artifacts, judge, and build review.html.")
    p_score.add_argument("--run-dir", required=True)
    p_score.add_argument("--defaults", default="config/local_defaults.json")
    p_score.add_argument("--rubric", default=None)
    p_score.add_argument("--judge-provider", default=None)
    p_score.add_argument("--skip-judge", action="store_true")
    p_score.add_argument("--concurrency", type=int, default=3)

    p_cmp = sub.add_parser("compare", help="Compare baseline vs candidate reports.")
    p_cmp.add_argument("baseline")
    p_cmp.add_argument("candidate")
    p_cmp.add_argument("--format", choices=("markdown", "json"), default="markdown")
    p_cmp.add_argument("--max-prompt-increase-pct", type=float, default=5.0)
    p_cmp.add_argument("--max-score-drop", type=float, default=0.0)
    p_cmp.add_argument("--max-pass-rate-drop", type=float, default=0.0)
    p_cmp.add_argument("--max-token-increase-pct", type=float, default=25.0)

    p_cal = sub.add_parser("calibrate", help="Summarize human-vs-Judge calibration.")
    p_cal.add_argument("--report", required=True)
    p_cal.add_argument("--calibration", required=True)

    args = parser.parse_args(argv)
    try:
        if args.cmd == "score":
            return _cmd_score(args)
        if args.cmd == "compare":
            return _cmd_compare(args)
        if args.cmd == "calibrate":
            return _cmd_calibrate(args)
    except EvalError as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
