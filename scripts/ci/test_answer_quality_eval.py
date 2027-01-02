#!/usr/bin/env python3
"""Unit tests for scripts/answer_quality_eval.py scoring, governance, and calibration."""

import json
from pathlib import Path
import sys
import unittest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))

import answer_quality_eval as aqe  # noqa: E402


def _load_rubric():
    return json.loads(
        (ROOT / "test/testing/answer_quality_eval/rubric.json").read_text(
            encoding="utf-8"
        )
    )


def _sample_report(*, rubric_hash="r1", dataset_hash="d1", prompt_chars=5000, score=85.0, restraint_pass=True, tokens=10000):
    return {
        "schemaVersion": 1,
        "datasetHash": dataset_hash,
        "rubricHash": rubric_hash,
        "systemPromptChars": prompt_chars,
        "summary": {
            "totalCases": 2,
            "passedCases": 2 if restraint_pass else 1,
            "passRate": 1.0 if restraint_pass else 0.5,
            "averageScore": score,
            "restraintCases": 1,
            "restraintPassed": 1 if restraint_pass else 0,
            "restraintPassRate": 1.0 if restraint_pass else 0.0,
            "totalTokens": tokens,
            "totalElapsedMs": 8000,
        },
        "cases": [
            {
                "case": {"id": "dev-viz-ship-lock", "archetype": "mechanism_visualization", "isRestraintControl": False},
                "scoring": {"score": score, "passed": True, "primaryRootCause": "none", "summary": "ok"},
            },
            {
                "case": {"id": "dev-restraint-caption", "archetype": "restraint_control", "isRestraintControl": True},
                "scoring": {
                    "score": 100.0 if restraint_pass else 40.0,
                    "passed": restraint_pass,
                    "primaryRootCause": "none" if restraint_pass else "prompt",
                    "summary": "restraint",
                },
            },
        ],
    }


class AnswerQualityEvalTests(unittest.TestCase):
    def test_visual_physics_zero_hard_caps_total_score(self):
        rubric = _load_rubric()
        judge_out = {
            "criteria": {
                "C1_task_and_fact": {"score": 2, "evidence": "ok", "rootCause": "none"},
                "C2_format_fit_and_restraint": {"score": 2, "evidence": "ok", "rootCause": "none"},
                "C3_visual_and_semantic_accuracy": {
                    "score": 0,
                    "evidence": "Both rivers are drawn at high water level.",
                    "rootCause": "visualization_guideline",
                },
                "C4_interactive_utility": {"score": 2, "evidence": "ok", "rootCause": "none"},
                "C5_conciseness_and_cleanliness": {"score": 2, "evidence": "ok", "rootCause": "none"},
            },
            "primaryRootCause": "visualization_guideline",
            "summary": "Visual physics mismatch.",
        }
        result = aqe.compute_case_score(
            l1_passed=True,
            l1_failures=[],
            artifact_checks_ok=True,
            judge_output=judge_out,
            rubric=rubric,
        )
        self.assertFalse(result["passed"])
        self.assertTrue(result["hardCapped"])
        self.assertEqual(result["rawScore"], 80.0)
        self.assertEqual(result["score"], 50.0)
        self.assertIn("criterion_zero:C3_visual_and_semantic_accuracy", result["hardCapReasons"])

    def test_compare_rejects_rubric_drift_and_prompt_bloat(self):
        base = _sample_report(prompt_chars=5000, score=82.0)
        cand_drift = _sample_report(rubric_hash="r2", prompt_chars=5000, score=90.0)
        diff_drift = aqe.compare_reports(base, cand_drift)
        self.assertEqual(diff_drift["verdict"], "fail")
        self.assertTrue(any("rubric_hash_mismatch" in r for r in diff_drift["regressions"]))

        cand_bloat = _sample_report(prompt_chars=5600, score=90.0)
        diff_bloat = aqe.compare_reports(base, cand_bloat, max_prompt_increase_pct=5.0)
        self.assertEqual(diff_bloat["verdict"], "fail")
        self.assertTrue(any("prompt_budget_exceeded" in r for r in diff_bloat["regressions"]))

        cand_restraint_bad = _sample_report(prompt_chars=5050, score=84.0, restraint_pass=False)
        diff_res = aqe.compare_reports(base, cand_restraint_bad)
        self.assertEqual(diff_res["verdict"], "fail")
        self.assertIn("restraint_regressed:dev-restraint-caption", diff_res["regressions"])

        cand_clean = _sample_report(prompt_chars=5100, score=88.0)
        diff_ok = aqe.compare_reports(base, cand_clean)
        self.assertEqual(diff_ok["verdict"], "pass")

    def test_calibration_summary_tracks_agreement_and_disagreements(self):
        report = _sample_report(rubric_hash="r1")
        calib = {
            "schemaVersion": 1,
            "rubricHash": "r1",
            "annotations": [
                {"caseId": "dev-viz-ship-lock", "verdict": "too_high", "note": "Visual water level is wrong."},
                {"caseId": "dev-restraint-caption", "verdict": "agree", "note": ""},
            ],
        }
        summary = aqe.analyze_calibration(report, calib)
        self.assertEqual(summary["annotatedCases"], 2)
        self.assertEqual(summary["agreeCount"], 1)
        self.assertEqual(summary["judgeTooHighCount"], 1)
        self.assertEqual(summary["agreementRate"], 0.5)
        self.assertFalse(summary["readyForOptimization"])
        self.assertEqual(len(summary["disagreements"]), 1)


if __name__ == "__main__":
    unittest.main()
