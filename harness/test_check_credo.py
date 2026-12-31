from pathlib import Path
import tempfile
import unittest

from check_credo import evaluate, identity


class CredoReviewTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.path = self.root / "lib/sample.ex"
        self.path.parent.mkdir()
        self.path.write_text("defmodule Sample do\n  def run, do: :ok\nend\n")
        self.issue = {
            "category": "refactor", "check": "Credo.Check.Refactor.Nesting",
            "filename": "lib/sample.ex", "line_no": 2, "column": 3,
            "message": "Test diagnostic", "scope": "Sample.run", "trigger": "def"
        }
        self.baseline = {"schema_version": 1, "reviews": [
            {"identity": identity(self.root, self.issue), "reason": "Reviewed test only"}
        ]}

    def evaluate(self, issues, status=8):
        return evaluate(self.root, {"issues": issues}, self.baseline, status)

    def test_exact_review(self):
        self.assertEqual(self.evaluate([self.issue]), (1, [], 0))

    def test_new_and_duplicate_findings(self):
        changed = dict(self.issue, message="Different diagnostic")
        self.assertEqual(self.evaluate([self.issue, changed, self.issue]),
                         (1, [changed, self.issue], 0))

    def test_source_change_requires_review(self):
        self.path.write_text("defmodule Sample do\n  def run, do: :error\nend\n")
        self.assertEqual(self.evaluate([self.issue]), (0, [self.issue], 1))

    def test_crash_and_mismatched_status_fail_closed(self):
        for status in (0, 130):
            with self.assertRaises(ValueError):
                self.evaluate([self.issue], status)

    def test_warning_cannot_be_baselined(self):
        warning = dict(self.issue, category="warning")
        self.assertEqual(self.evaluate([warning], 16), (0, [warning], 1))
        self.baseline["reviews"][0]["identity"] = identity(self.root, warning)
        with self.assertRaises(ValueError):
            self.evaluate([warning], 16)

    def test_removed_issue_does_not_fail(self):
        self.assertEqual(self.evaluate([], 0), (0, [], 1))


if __name__ == "__main__":
    unittest.main()
