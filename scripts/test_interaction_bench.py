import unittest

from interaction_bench import distribution, summarize


class ReportTests(unittest.TestCase):
    def test_nearest_rank(self):
        self.assertEqual(distribution(range(1, 101)), {"n": 100, "p50": 50, "p95": 95})

    def test_missing_evidence_and_cancelled_work_stay_visible(self):
        command = dict(version=1, source="voice", end="local", elapsedMs=400, stagesMs={"ax": 20},
                       stagesRun={"ax": 2}, counts={"attempted": 1}, firstAttemptMs=120,
                       commitToReadyMs=50)
        result = summarize([
            dict(command, endpointToCommitMs=200, lastVerifiedEditMs=180, reportedUSD=0),
            dict(command, end="uncertain"),
            dict(command, source="draft", counts={"modelRequest": 1}, end="cancelled")
        ])
        self.assertEqual(result["voice"]["ms"]["fromSpeechEnd.firstAttemptMs"],
                         {"n": 1, "p50": 370, "p95": 370})
        self.assertEqual(result["voice"]["ms"]["lastVerifiedEditMs"]["n"], 1)
        self.assertEqual(result["voice"]["end"], {"local": 1, "uncertain": 1})
        self.assertEqual(result["voice"]["stagesRun"]["ax"], 4)
        self.assertEqual(result["voice"]["costSamples"], 1)
        self.assertIsNone(result["draft"]["reportedUSD"])
        self.assertNotIn("reportedPlannerMs", result["draft"]["ms"])


if __name__ == "__main__":
    unittest.main()
