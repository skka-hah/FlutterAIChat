"""Offline unit tests for score.py."""

import json
import unittest

from score import distance, latency, normalize, score


def trial(sample, run, text, error=None, engine="A", ms=10):
    return json.dumps({"engine": engine, "id": sample, "round": run, "text": text,
                       "error": error, "setupMs": ms, "firstMs": 50, "finishMs": 120})


class ScoringTest(unittest.TestCase):
    manifest = [{"id": "a", "reference": "你好"}, {"id": "b", "reference": "世界"}]

    def test_normalization(self):
        self.assertEqual(normalize("１２月２７号上午9点，IPhone。"),
                         normalize("十二月二十七号上午九点 iPhone！"))
        self.assertEqual(normalize("上午 09:00"), normalize("上午九点"))
        self.assertNotEqual(normalize("上午 9:30"), normalize("上午九点"))
        self.assertEqual(normalize("零七三五"), "0735")
        self.assertEqual(normalize("十分钟"), "10分钟")
        self.assertNotEqual(normalize("日"), normalize("号"))

    def test_edits(self):
        self.assertEqual(distance("甲乙", "乙甲"), 2)
        self.assertEqual(distance("新的事物", ""), 4)
        self.assertEqual(distance("手机", "手表机"), 1)

    def test_errors_empties_pairs_and_coverage(self):
        data = [trial("a", 1, "你好。", ms=30), trial("a", 2, "你号", ms=10),
                trial("b", 1, "…"), trial("b", 2, "世界", "failed"),
                trial("a", 1, None, "timeout", engine="B")]
        report = score(self.manifest, data)
        a, b = report["A"], report["B"]
        self.assertEqual(a["errorRate"], .25)
        self.assertEqual(a["emptyRate"], .25)
        self.assertEqual(a["successRate"], .5)
        self.assertEqual(a["exact"], 1)
        self.assertEqual(a["exactRate"], .25)
        self.assertEqual(a["completedRate"], .75)
        self.assertEqual(a["failureRate"], .5)
        self.assertEqual(a["cer"], 5 / 8)
        self.assertEqual(a["cerSuccessful"], 1 / 4)
        self.assertEqual(a["repeatPairs"], 1)
        self.assertEqual(a["mismatchRate"], 1)
        self.assertEqual(a["firstAttempt"]["setupMs"], 30)
        self.assertEqual(a["latency"]["setupMs"], {"p50": 10, "p95": 30, "n": 2})
        self.assertEqual(a["missingTrials"], 0)
        self.assertEqual(b["missingTrials"], 1)
        self.assertEqual(b["cer"], 1)
        self.assertIsNone(b["cerSuccessful"])
        self.assertIsNone(b["mismatchRate"])
        self.assertIsNone(b["latency"]["firstMs"]["p95"])

    def test_percentiles(self):
        data = [{"ms": i} for i in range(1, 21)] + [{"ms": None}, {"ms": -1}, {}]
        self.assertEqual(latency(data, "ms"), {"p50": 10, "p95": 19, "n": 20})

    def test_duplicate_and_unknown_samples(self):
        with self.assertRaises(ValueError):
            score(self.manifest, [trial("a", 1, "你好")] * 2)
        with self.assertRaises(ValueError):
            score(self.manifest, [trial("c", 1, "未知")])


if __name__ == "__main__":
    unittest.main()
