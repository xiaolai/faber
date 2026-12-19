import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import check


class ComparisonTests(unittest.TestCase):
    def test_bad_process_results(self):
        for output in ("", "1 1", "1 0 1 0 0\n1 0 1 0 0", "1 0 2 9 1", "0 -1 0 0 2"):
            with self.subTest(output=output), self.assertRaises(ValueError):
                check.run_binary([sys.executable, "-c", f"print({output!r})"], [[0] * 8])

    def test_counterexample_replays_prefix(self):
        traces = check.read_traces(check.REGRESSIONS)
        baseline = [step["expected"] for trace in traces for step in trace["rows"]]
        broken = list(baseline)
        broken[2] = [1, 1, 1, 180, 0]
        with tempfile.TemporaryDirectory() as tmp:
            runner = check.Comparison([], [], Path(tmp))
            with patch.object(check, "run_binary", side_effect=[baseline, broken]), self.assertRaises(ValueError):
                runner.replay(traces)
            saved = check.read_traces(next(Path(tmp).glob("counterexample-*.json")))
            self.assertEqual(len(saved[0]["rows"]), 3)
            self.assertEqual(saved[0]["rows"][-1]["rust"], broken[2])
            with patch.object(check, "run_binary", return_value=baseline[:3]):
                runner.replay(saved)

    def test_shared_bug_rejected(self):
        traces = check.read_traces(check.REGRESSIONS)
        with patch.object(check, "run_binary", return_value=[[0] * 5]), tempfile.TemporaryDirectory() as tmp:
            with self.assertRaises(ValueError):
                check.Comparison([], [], Path(tmp)).replay(traces)

    def test_no_disconnected_steps(self):
        traces = check.read_traces(check.REGRESSIONS)
        traces[0]["rows"][1]["input"][0] = 42
        with self.assertRaisesRegex(ValueError, "disconnected"):
            check.Comparison([], [], None).replay(traces)

    def test_bad_row_width_and_types(self):
        for row in ([0] * 7, [True] * 8, [check.MAX + 1] * 8, [-1] * 8):
            with self.assertRaises(ValueError):
                check.validate(row, 8)
