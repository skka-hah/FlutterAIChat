import importlib.util
from pathlib import Path
import unittest


def _load_module():
    path = Path(__file__).resolve().parents[1] / "compare_agent_eval.py"
    spec = importlib.util.spec_from_file_location("compare_agent_eval", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def _report(cases, *, suite="local_agent_eval", mode="offline_replay"):
    return {
        "schemaVersion": 1,
        "suiteName": suite,
        "mode": mode,
        "generatedAtUtc": "2027-01-01T00:00:00Z",
        "cases": cases,
    }


def _case(
    case_id,
    *,
    route="delegated",
    passed=True,
    grounded=True,
    misdelegated=False,
    parent_reqs=2,
    child_reqs=2,
    input_tokens=1000,
    output_tokens=200,
    elapsed_ms=100,
):
    return {
        "caseId": case_id,
        "category": "web_research",
        "route": route,
        "model": "test-model",
        "passed": passed,
        "elapsedMs": elapsed_ms,
        "usage": {
            "parentRequests": parent_reqs,
            "childRequests": child_reqs,
            "inputTokens": input_tokens,
            "outputTokens": output_tokens,
        },
        "checks": {
            "passed": passed,
            "answerCorrect": passed,
            "sourceGroundingPassed": grounded,
            "misdelegated": misdelegated,
            "toolSelectionValid": True,
        },
    }


class CompareAgentEvalTest(unittest.TestCase):
    def setUp(self):
        self.mod = _load_module()

    def test_passes_when_candidate_improves_quality_and_tokens(self):
        baseline = _report(
            [
                _case("research", passed=False, input_tokens=2000, elapsed_ms=200),
                _case("direct", route="direct", passed=True, input_tokens=400, elapsed_ms=50),
            ]
        )
        candidate = _report(
            [
                _case("research", passed=True, input_tokens=1500, elapsed_ms=160),
                _case("direct", route="direct", passed=True, input_tokens=400, elapsed_ms=50),
            ]
        )
        result = self.mod.compare_eval_reports(baseline, candidate)
        self.assertEqual(result["verdict"], "pass")
        self.assertEqual(result["improvedCases"], ["research::delegated"])
        self.assertEqual(result["regressedCases"], [])
        self.assertGreater(result["deltas"]["passRateDelta"], 0)
        self.assertLess(result["deltas"]["totalTokensDelta"], 0)

    def test_flags_grounding_misdelegation_and_token_regressions(self):
        baseline = _report(
            [
                _case("research", passed=True, grounded=True, input_tokens=1000),
                _case("simple", route="direct", passed=True, misdelegated=False, input_tokens=300),
            ]
        )
        candidate = _report(
            [
                _case("research", passed=False, grounded=False, input_tokens=1900),
                _case("simple", route="direct", passed=False, misdelegated=True, input_tokens=600),
            ]
        )
        result = self.mod.compare_eval_reports(
            baseline,
            candidate,
            max_token_increase_pct=20.0,
        )
        self.assertEqual(result["verdict"], "fail")
        self.assertTrue(
            any(item.startswith("pass_rate_dropped:") for item in result["regressions"])
        )
        self.assertTrue(
            any(item.startswith("grounding_rate_dropped:") for item in result["regressions"])
        )
        self.assertTrue(
            any(
                item.startswith("misdelegation_rate_increased:")
                for item in result["regressions"]
            )
        )
        self.assertTrue(
            any(
                item.startswith("token_increase_exceeded:")
                for item in result["regressions"]
            )
        )

    def test_rejects_mismatched_suites(self):
        baseline = _report([_case("a")], suite="suite_a")
        candidate = _report([_case("a")], suite="suite_b")
        result = self.mod.compare_eval_reports(baseline, candidate)
        self.assertEqual(result["verdict"], "fail")
        self.assertIn("suite_mismatch:suite_a!=suite_b", result["regressions"])

    def test_renders_markdown_summary(self):
        report = _report([_case("a")])
        result = self.mod.compare_eval_reports(report, report)
        md = self.mod.render_markdown(result)
        self.assertIn("# Agent Eval Comparison", md)
        self.assertIn("Verdict: **PASS**", md)
        self.assertIn("| a | delegated | unchanged |", md)


if __name__ == "__main__":
    unittest.main()
