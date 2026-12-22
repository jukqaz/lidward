"""Only current, documented observations can earn manual points."""
import json
import tempfile
import unittest
from pathlib import Path

import design


class DesignScoreTests(unittest.TestCase):
    def test_incomplete_run(self):
        metrics = dict.fromkeys(design.AUTO, (True, "sample"))
        metrics.pop("appearance")
        metrics["contrast"] = (False, "failed")
        title, _ = design.report(metrics, [], "current")
        self.assertIn("70/100점 · 미확인 25점", title)

    def test_manual_review(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "review.json"
            checks = {"visibility": {"passed": True, "evidence": "measured"}, "usability": {"passed": None}}
            path.write_text(json.dumps({"revision": "current", "checks": checks}))
            self.assertEqual(design.review(path, "current"), {"visibility": (True, "measured")})
            with self.assertRaises(ValueError):
                design.review(path, "changed")
            checks["visibility"]["evidence"] = ""
            path.write_text(json.dumps({"revision": "current", "checks": checks}))
            with self.assertRaises(ValueError):
                design.review(path, "current")


if __name__ == "__main__":
    unittest.main()
