import copy
import hashlib
import json
import tempfile
import unittest
from pathlib import Path

import compare


def sha256_text(text):
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


def make_report(root: Path, source_text="defmodule Demo do\n  def run(x), do: if(x > 0, do: :a, else: :b)\nend\n", path="lib/demo.ex"):
    target = root / path
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_text(source_text, encoding="utf-8")
    file_entry = {"path": path, "sha256": sha256_text(source_text)}
    sites = [
        {"id": "line:3:1", "file": path, "line": 3, "column": 1, "kind": "line", "outcome": None, "hits": 2},
        {"id": "stmt:3:1", "file": path, "line": 3, "column": 1, "kind": "statement", "outcome": None, "hits": 2},
        {"id": "fn:2:3", "file": path, "line": 2, "column": 3, "kind": "function", "outcome": None, "hits": 1},
        {"id": "br:then", "file": path, "line": 3, "column": 26, "kind": "branch", "outcome": "then", "hits": 1},
        {"id": "br:else", "file": path, "line": 3, "column": 26, "kind": "branch", "outcome": "else", "hits": 0},
        {"id": "cond:true", "file": path, "line": 3, "column": 26, "kind": "condition", "outcome": "true", "hits": 1},
        {"id": "cond:false", "file": path, "line": 3, "column": 26, "kind": "condition", "outcome": "false", "hits": 0},
    ]
    counts = {}
    for metric in compare.METRICS:
        metric_sites = [s for s in sites if s["kind"] == metric]
        total = len(metric_sites)
        covered = sum(1 for s in metric_sites if s["hits"] > 0)
        counts[metric] = {
            "covered": covered,
            "total": total,
            "percent": None if total == 0 else covered * 100.0 / total,
        }
    return {
        "schema_version": 1,
        "files": [file_entry],
        "sites": sites,
        "unsupported": [],
        "excluded": [],
        "summary": counts,
    }


def make_native(modules, *, errors=None, unmapped=None):
    """Build a raw native :cover export from (module, file, {line: calls}) entries."""
    module_entries = []
    files = {}
    coverage = {}
    for module, path, lines in modules:
        calls = {str(line): int(hits) for line, hits in sorted(lines.items())}
        cov = {str(line): int(hits) > 0 for line, hits in sorted(lines.items())}
        module_entries.append(
            {"module": module, "file": path, "calls": calls, "coverage": cov}
        )
        file_calls = files.setdefault(path, {})
        file_cov = coverage.setdefault(path, {})
        for line, hits in sorted(lines.items()):
            key = str(line)
            file_calls[key] = file_calls.get(key, 0) + int(hits)
            file_cov[key] = file_cov.get(key, False) or int(hits) > 0
    return {
        "schema_version": 1,
        "tool": "erlang_cover",
        "files": files,
        "line_coverage": coverage,
        "modules": module_entries,
        "errors": [] if errors is None else errors,
        "unmapped_modules": [] if unmapped is None else unmapped,
    }


def make_hering_lines(entries):
    """Build a minimal canonical report line-sites payload from (file, line, hits)."""
    sites = [
        {
            "id": f"line:{path}:{line}:1",
            "file": path,
            "line": line,
            "column": 1,
            "kind": "line",
            "outcome": None,
            "hits": hits,
        }
        for path, line, hits in entries
    ]
    return {"schema_version": 1, "sites": sites}


class ValidateReportTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.report = make_report(self.root)

    def tearDown(self):
        self.tmp.cleanup()

    def assert_invalid(self, report, needle):
        result = compare.validate_hering_report(report, self.root)
        self.assertFalse(result["valid"])
        self.assertTrue(
            any(needle in error for error in result["errors"]),
            f"expected {needle!r} in {result['errors']}",
        )
        return result

    def test_valid_report_and_recomputed_metrics(self):
        result = compare.validate_hering_report(self.report, self.root)
        self.assertTrue(result["valid"], result["errors"])
        self.assertEqual(result["completeness"], "complete")
        self.assertEqual(result["completeness_reasons"], [])
        self.assertEqual(result["metrics"]["branch"]["covered"], 1)
        self.assertEqual(result["metrics"]["branch"]["total"], 2)
        self.assertAlmostEqual(result["metrics"]["branch"]["percent"], 50.0)
        self.assertEqual(result["metrics"]["condition"]["covered"], 1)
        self.assertEqual(result["metrics"]["line"]["supported_site_ratio"], 1.0)
        self.assertTrue(result["files"]["lib/demo.ex"]["matches_source"])

    def test_duplicate_site_ids(self):
        report = copy.deepcopy(self.report)
        report["sites"].append(copy.deepcopy(report["sites"][0]))
        self.assert_invalid(report, "duplicate site id")

    def test_wrong_hash_and_stale_report(self):
        report = copy.deepcopy(self.report)
        report["files"][0]["sha256"] = "0" * 64
        self.assert_invalid(report, "source hash mismatch")

        (self.root / "lib/demo.ex").write_text("changed\n", encoding="utf-8")
        self.assert_invalid(self.report, "source hash mismatch")

        missing = copy.deepcopy(self.report)
        missing["files"][0]["path"] = "lib/missing.ex"
        self.assert_invalid(missing, "missing source file")

    def test_negative_or_noninteger_hits(self):
        for bad in (-1, 1.5, "1", True):
            report = copy.deepcopy(self.report)
            report["sites"][0]["hits"] = bad
            self.assert_invalid(report, "invalid hits")

    def test_impossible_totals_and_percent(self):
        report = copy.deepcopy(self.report)
        report["summary"]["branch"] = {"covered": 2, "total": 1, "percent": 200.0}
        self.assert_invalid(report, "summary")

        report = copy.deepcopy(self.report)
        report["summary"]["branch"]["percent"] = 99.0
        self.assert_invalid(report, "percent mismatch")

        report = copy.deepcopy(self.report)
        report["summary"]["branch"]["covered"] = 2
        report["summary"]["branch"]["percent"] = 100.0
        self.assert_invalid(report, "count mismatch")

    def test_unknown_kind_and_missing_metric(self):
        report = copy.deepcopy(self.report)
        report["sites"][0]["kind"] = "mcdc"
        self.assert_invalid(report, "unknown kind")

        report = copy.deepcopy(self.report)
        del report["summary"]["condition"]
        self.assert_invalid(report, "missing metrics")

        report = copy.deepcopy(self.report)
        report["summary"]["mcdc"] = {"covered": 0, "total": 0, "percent": None}
        self.assert_invalid(report, "unknown metrics")

    def test_zero_denominator_is_null_not_percent(self):
        empty = {
            "schema_version": 1,
            "files": self.report["files"],
            "sites": [],
            "unsupported": [],
            "excluded": [],
            "summary": {
                m: {"covered": 0, "total": 0, "percent": None} for m in compare.METRICS
            },
        }
        result = compare.validate_hering_report(empty, self.root)
        self.assertTrue(result["valid"], result["errors"])
        for metric in compare.METRICS:
            self.assertIsNone(result["metrics"][metric]["percent"])
        empty["summary"]["line"]["percent"] = 100.0
        self.assert_invalid(empty, "percent must be null")

    def test_mismatched_source_inventory_and_bad_metadata(self):
        report = copy.deepcopy(self.report)
        report["sites"].append(
            {
                "id": "extra",
                "file": "lib/other.ex",
                "line": 1,
                "column": 1,
                "kind": "line",
                "outcome": None,
                "hits": 1,
            }
        )
        self.assert_invalid(report, "unknown file")

        report = copy.deepcopy(self.report)
        report["files"].append({"path": "../escape.ex", "sha256": "a" * 64})
        self.assert_invalid(report, "invalid file path")

        report = copy.deepcopy(self.report)
        report["files"].append(copy.deepcopy(report["files"][0]))
        self.assert_invalid(report, "duplicate file path")

        report = copy.deepcopy(self.report)
        report["unsupported"] = [
            {
                "file": "lib/demo.ex",
                "line": 3,
                "column": 1,
                "kind": "condition",
                "reason": "guard",
            }
        ]
        result = compare.validate_hering_report(report, self.root)
        self.assertTrue(result["valid"], result["errors"])
        self.assertEqual(result["completeness"], "partial")
        self.assertEqual(result["unsupported"][0]["kind"], "condition")

        report = copy.deepcopy(self.report)
        report["excluded"] = [
            {"file": "lib/demo.ex", "line": 3, "column": 1, "kind": "line", "reason": ""}
        ]
        self.assert_invalid(report, "invalid reason")

    def test_unsupported_excluded_and_external_macro_unknown_completeness(self):
        report = copy.deepcopy(self.report)
        report["excluded"] = [
            {
                "file": "lib/demo.ex",
                "line": 3,
                "column": 1,
                "kind": "line",
                "reason": "generated",
            }
        ]
        result = compare.validate_hering_report(report, self.root)
        self.assertTrue(result["valid"], result["errors"])
        self.assertEqual(result["completeness"], "partial")
        self.assertEqual(result["excluded"][0]["reason"], "generated")

        risky_root = self.root / "risky"
        risky_root.mkdir()
        (risky_root / "lib").mkdir()
        (risky_root / "lib/demo.ex").write_text(
            "defmodule Demo do\n  use SomeExternalMacro\nend\n", encoding="utf-8"
        )
        risky = make_report(
            risky_root,
            "defmodule Demo do\n  use SomeExternalMacro\nend\n",
        )
        result = compare.validate_hering_report(risky, risky_root)
        self.assertTrue(result["valid"], result["errors"])
        self.assertEqual(result["completeness"], "unknown")
        self.assertTrue(result["external_macro_risk"])
        # Supported-site ratio is still reported separately from completeness.
        self.assertEqual(result["metrics"]["line"]["covered"], 1)


class CompareLinesTests(unittest.TestCase):
    def test_common_lines_example(self):
        native = {"files": {"A.ex": {"1": 1, "2": 0, "3": 0}}}
        hering = {
            "sites": [
                {"id": "l1", "file": "A.ex", "line": 1, "column": 1, "kind": "line", "outcome": None, "hits": 1},
                {"id": "l2", "file": "A.ex", "line": 2, "column": 1, "kind": "line", "outcome": None, "hits": 1},
                {"id": "l4", "file": "A.ex", "line": 4, "column": 1, "kind": "line", "outcome": None, "hits": 1},
            ]
        }
        result = compare.compare_lines(native, hering)
        self.assertTrue(result["available"])
        self.assertEqual(result["common_lines"], 2)
        self.assertEqual(result["native_covered_on_common"], 1)
        self.assertEqual(result["hering_covered_on_common"], 2)
        self.assertAlmostEqual(result["native_percent_on_common"], 50.0)
        self.assertAlmostEqual(result["hering_percent_on_common"], 100.0)
        self.assertEqual(
            [(d["file"], d["line"], d["native_hits"], d["hering_hits"]) for d in result["disagreements"]],
            [("A.ex", 2, 0, 1)],
        )
        self.assertEqual(result["native_only"], [{"file": "A.ex", "line": 3}])
        self.assertEqual(result["hering_only"], [{"file": "A.ex", "line": 4}])
        self.assertEqual(
            result["denominators"],
            {"common": 2, "native_lines": 3, "hering_lines": 3},
        )

    def test_percentages_use_common_denominator_not_subtraction(self):
        native = {"files": {"A.ex": {"1": 1, "2": 0}}}
        hering = {
            "sites": [
                {"id": "l1", "file": "A.ex", "line": 1, "column": 1, "kind": "line", "outcome": None, "hits": 1},
                {"id": "l2", "file": "A.ex", "line": 2, "column": 1, "kind": "line", "outcome": None, "hits": 0},
                {"id": "l3", "file": "A.ex", "line": 3, "column": 1, "kind": "line", "outcome": None, "hits": 1},
            ]
        }
        result = compare.compare_lines(native, hering)
        self.assertEqual(result["common_lines"], 2)
        self.assertAlmostEqual(result["native_percent_on_common"], 50.0)
        self.assertAlmostEqual(result["hering_percent_on_common"], 50.0)
        self.assertEqual(result["disagreements"], [])
        self.assertEqual(result["hering_only"], [{"file": "A.ex", "line": 3}])

    def test_zero_common_lines_gives_null_percentages(self):
        result = compare.compare_lines(
            {"files": {"A.ex": {"1": 1}}},
            {"sites": [{"id": "l2", "file": "A.ex", "line": 2, "column": 1, "kind": "line", "outcome": None, "hits": 0}]},
        )
        self.assertTrue(result["available"])
        self.assertEqual(result["common_lines"], 0)
        self.assertIsNone(result["native_percent_on_common"])
        self.assertIsNone(result["hering_percent_on_common"])
        self.assertEqual(result["native_only"], [{"file": "A.ex", "line": 1}])
        self.assertEqual(result["hering_only"], [{"file": "A.ex", "line": 2}])

    def test_unavailable_native_does_not_fabricate_comparison(self):
        result = compare.compare_lines({"available": False, "reason": "no native"}, {"sites": []})
        self.assertFalse(result["available"])
        self.assertEqual(result["reason"], "no native")
        self.assertEqual(result["common_lines"], 0)
        self.assertIsNone(result["native_percent_on_common"])
        result2 = compare.compare_lines({"files": None, "unavailable_reason": "raw missing"}, {"sites": []})
        self.assertFalse(result2["available"])
        self.assertEqual(result2["reason"], "raw missing")


class FullLineParityTests(unittest.TestCase):
    def parity(self, native, hering, **kwargs):
        kwargs.setdefault("test_parity", "equal")
        return compare.full_line_parity(native, hering, **kwargs)

    def test_identical_complete_inventory_including_zero_hit_lines_passes(self):
        native = make_native([("Elixir.Demo", "lib/demo.ex", {3: 2, 4: 0})])
        hering = make_hering_lines([("lib/demo.ex", 3, 2), ("lib/demo.ex", 4, 0)])
        validation = compare.validate_native_export(native)
        self.assertTrue(validation["valid"], validation["errors"])
        result = self.parity(native, hering)
        self.assertEqual(result["verdict"], "pass", result["reasons"])
        self.assertTrue(result["checks"]["oracle_evidence_valid"])
        self.assertTrue(result["checks"]["inventory_equal"])
        self.assertTrue(result["checks"]["covered_uncovered_equal"])
        self.assertTrue(result["checks"]["covered_total_equal"])
        self.assertTrue(result["checks"]["hit_counts_equal"])
        self.assertEqual(result["native"], {"covered": 1, "total": 2, "percent": 50.0})
        self.assertEqual(result["hering"], {"covered": 1, "total": 2, "percent": 50.0})
        self.assertEqual(result["common_lines"], 2)
        self.assertEqual(result["native_only"], [])
        self.assertEqual(result["hering_only"], [])
        self.assertEqual(result["covered_uncovered_disagreements"], [])
        self.assertEqual(result["hit_count_disagreements"], [])

    def test_equal_percentages_with_different_covered_lines_fails(self):
        native = make_native([("Elixir.Demo", "lib/demo.ex", {1: 1, 2: 0})])
        hering = make_hering_lines([("lib/demo.ex", 1, 0), ("lib/demo.ex", 2, 1)])
        result = self.parity(native, hering)
        self.assertEqual(result["verdict"], "fail")
        self.assertTrue(result["checks"]["inventory_equal"])
        self.assertTrue(result["checks"]["covered_total_equal"])
        self.assertFalse(result["checks"]["covered_uncovered_equal"])
        self.assertEqual(
            [(d["line"], d["native_covered"], d["hering_covered"])
             for d in result["covered_uncovered_disagreements"]],
            [(1, True, False), (2, False, True)],
        )

        native = make_native([("Elixir.Demo", "lib/demo.ex", {1: 1, 2: 0})])
        hering = make_hering_lines(
            [
                ("lib/demo.ex", 1, 1),
                ("lib/demo.ex", 2, 0),
                ("lib/demo.ex", 3, 1),
                ("lib/demo.ex", 4, 0),
            ]
        )
        result = self.parity(native, hering)
        self.assertEqual(result["native"]["percent"], 50.0)
        self.assertEqual(result["hering"]["percent"], 50.0)
        self.assertEqual(result["verdict"], "fail")
        self.assertTrue(result["checks"]["inventory_equal"] is False)
        self.assertFalse(result["checks"]["covered_total_equal"])
        self.assertEqual(result["hering_only"], [{"file": "lib/demo.ex", "line": 3}, {"file": "lib/demo.ex", "line": 4}])

    def test_equal_common_lines_with_exclusive_line_still_fail(self):
        native = make_native([("Elixir.Demo", "lib/demo.ex", {1: 1, 2: 0})])
        hering = make_hering_lines([("lib/demo.ex", 1, 1)])
        result = self.parity(native, hering)
        self.assertEqual(result["verdict"], "fail")
        self.assertEqual(result["common_lines"], 1)
        self.assertEqual(result["native_only"], [{"file": "lib/demo.ex", "line": 2}])
        self.assertEqual(result["hering_only"], [])
        self.assertFalse(result["checks"]["inventory_equal"])
        self.assertTrue(result["checks"]["covered_uncovered_equal"])

        native = make_native([("Elixir.Demo", "lib/demo.ex", {1: 1})])
        hering = make_hering_lines([("lib/demo.ex", 1, 1), ("lib/demo.ex", 3, 0)])
        result = self.parity(native, hering)
        self.assertEqual(result["verdict"], "fail")
        self.assertEqual(result["common_lines"], 1)
        self.assertEqual(result["native_only"], [])
        self.assertEqual(result["hering_only"], [{"file": "lib/demo.ex", "line": 3}])
        self.assertFalse(result["checks"]["inventory_equal"])

    def test_equal_covered_status_but_unequal_call_counts_fails(self):
        native = make_native([("Elixir.Demo", "lib/demo.ex", {3: 2})])
        hering = make_hering_lines([("lib/demo.ex", 3, 1)])
        result = self.parity(native, hering)
        self.assertEqual(result["verdict"], "fail")
        self.assertTrue(result["checks"]["inventory_equal"])
        self.assertTrue(result["checks"]["covered_uncovered_equal"])
        self.assertTrue(result["checks"]["covered_total_equal"])
        self.assertFalse(result["checks"]["hit_counts_equal"])
        self.assertEqual(
            result["hit_count_disagreements"],
            [{"file": "lib/demo.ex", "line": 3, "native_hits": 2, "hering_hits": 1}],
        )

    def test_missing_malformed_or_unmapped_native_evidence_is_inconclusive(self):
        hering = make_hering_lines([("lib/demo.ex", 3, 2)])
        valid = make_native([("Elixir.Demo", "lib/demo.ex", {3: 2})])
        variants = [
            {"files": None, "unavailable_reason": "missing"},
            {"files": {"lib/demo.ex": {"3": 2}}},
            {"files": {"lib/demo.ex": {"3": 2}}, "line_coverage": {"lib/demo.ex": {"3": True}}, "modules": valid["modules"], "errors": ["boom"], "unmapped_modules": []},
            {"files": {"lib/demo.ex": {"3": 2}}, "line_coverage": {"lib/demo.ex": {"3": True}}, "modules": valid["modules"], "errors": [], "unmapped_modules": ["Elixir.Unmapped"]},
            {"files": {"lib/demo.ex": {"3": -1}}, "line_coverage": {"lib/demo.ex": {"3": False}}, "modules": valid["modules"], "errors": [], "unmapped_modules": []},
            {"files": {"lib/demo.ex": {"3": 2}}, "line_coverage": {"lib/demo.ex": {"3": 1}}, "modules": valid["modules"], "errors": [], "unmapped_modules": []},
        ]
        tampered_modules = copy.deepcopy(valid)
        tampered_modules["modules"][0]["file"] = "lib/other.ex"
        variants.append(tampered_modules)
        tampered_aggregate = copy.deepcopy(valid)
        tampered_aggregate["files"]["lib/demo.ex"]["3"] = 1
        tampered_aggregate["line_coverage"]["lib/demo.ex"]["3"] = True
        variants.append(tampered_aggregate)

        for native in variants:
            validation = compare.validate_native_export(native)
            self.assertFalse(validation["valid"], native)
            result = self.parity(native, hering)
            self.assertEqual(result["verdict"], "inconclusive", native)
            self.assertFalse(result["checks"]["oracle_evidence_valid"])
            self.assertTrue(result["reasons"])
            self.assertTrue(result["errors"])

        malformed_hering = {"schema_version": 1, "sites": [{"kind": "line", "file": "lib/demo.ex", "line": 3, "hits": -1}]}
        result = self.parity(valid, malformed_hering)
        self.assertEqual(result["verdict"], "inconclusive")
        self.assertFalse(result["checks"]["hering_inventory_valid"])

    def test_empty_intersection_is_not_parity_and_verified_empty_is_not_applicable(self):
        native = make_native([("Elixir.Demo", "lib/a.ex", {1: 1})])
        hering = make_hering_lines([("lib/b.ex", 2, 0)])
        result = self.parity(native, hering)
        self.assertEqual(result["verdict"], "fail")
        self.assertEqual(result["common_lines"], 0)
        self.assertFalse(result["checks"]["inventory_equal"])
        self.assertEqual(result["native_only"], [{"file": "lib/a.ex", "line": 1}])
        self.assertEqual(result["hering_only"], [{"file": "lib/b.ex", "line": 2}])

        empty = make_native([])
        empty_hering = {"schema_version": 1, "sites": []}
        result = self.parity(empty, empty_hering)
        self.assertEqual(result["verdict"], "not_applicable")
        self.assertFalse(result["checks"]["non_empty_inventory"])
        self.assertIsNone(result["native"]["percent"])
        self.assertIsNone(result["hering"]["percent"])

        result = self.parity(empty, make_hering_lines([("lib/a.ex", 1, 0)]))
        self.assertEqual(result["verdict"], "fail")
        result = self.parity(native, empty_hering)
        self.assertEqual(result["verdict"], "fail")

    def test_unequal_or_unknown_test_events_cannot_pass(self):
        native = make_native([("Elixir.Demo", "lib/demo.ex", {3: 2})])
        hering = make_hering_lines([("lib/demo.ex", 3, 2)])
        mismatch = compare.full_line_parity(native, hering, test_parity="mismatch")
        self.assertEqual(mismatch["verdict"], "inconclusive")
        self.assertFalse(mismatch["checks"]["test_events_equal"])
        unknown = compare.full_line_parity(native, hering)
        self.assertEqual(unknown["verdict"], "inconclusive")
        self.assertIsNone(unknown["checks"]["test_events_equal"])
        self.assertEqual(
            compare.full_line_parity(native, hering, test_events_equal=False)["verdict"],
            "inconclusive",
        )
        self.assertEqual(
            compare.full_line_parity(native, hering, test_events_equal=True)["verdict"],
            "pass",
        )

    def test_multiple_modules_sharing_source_line_aggregation_is_validated(self):
        native = make_native(
            [
                ("Elixir.First", "lib/shared.ex", {7: 2, 8: 0}),
                ("Elixir.Second", "lib/shared.ex", {7: 1, 8: 0}),
            ]
        )
        validation = compare.validate_native_export(native)
        self.assertTrue(validation["valid"], validation["errors"])
        self.assertEqual(validation["module_count"], 2)
        self.assertEqual(native["files"]["lib/shared.ex"], {"7": 3, "8": 0})
        self.assertEqual(
            native["line_coverage"]["lib/shared.ex"], {"7": True, "8": False}
        )
        hering = make_hering_lines([("lib/shared.ex", 7, 3), ("lib/shared.ex", 8, 0)])
        result = self.parity(native, hering)
        self.assertEqual(result["verdict"], "pass", result["reasons"])

        tampered = copy.deepcopy(native)
        tampered["files"]["lib/shared.ex"]["7"] = 2
        validation = compare.validate_native_export(tampered)
        self.assertFalse(validation["valid"])
        self.assertTrue(any("aggregation mismatch" in e for e in validation["errors"]))
        self.assertEqual(self.parity(tampered, hering)["verdict"], "inconclusive")

        tampered_module = copy.deepcopy(native)
        tampered_module["modules"][0]["coverage"]["7"] = False
        validation = compare.validate_native_export(tampered_module)
        self.assertFalse(validation["valid"])
        self.assertTrue(any("coverage mismatch" in e for e in validation["errors"]))


class SummarizeTests(unittest.TestCase):
    def run_record(self, mode, status="ok", duration=1.0, rss=1000, **extra):
        record = {
            "target": "t1",
            "runtime": "rt",
            "mode": mode,
            "repetition": 0,
            "seed": 1000,
            "status": status,
            "classification": status,
            "duration_seconds": duration,
            "peak_rss_bytes": rss,
            "peak_rss_method": "os.wait4 ru_maxrss",
            "test_parity": "equal",
            "report_valid": True if mode == "hering" else None,
            "coverage": {
                "metrics": {
                    m: {"covered": 1, "total": 2, "percent": 50.0} for m in compare.METRICS
                },
                "completeness": "partial",
            }
            if mode == "hering"
            else None,
            "native_comparison": {"available": True, "common_lines": 1}
            if mode == "native"
            else None,
        }
        record.update(extra)
        return record

    def ok_runs(self):
        return [
            self.run_record("baseline", duration=2.0, rss=1000),
            self.run_record("native", duration=3.0, rss=1500),
            self.run_record("hering", duration=4.0, rss=2000),
        ]

    def test_line_parity_summary_tracks_every_repetition_and_never_hides_failure(self):
        runs = self.ok_runs()
        second = [dict(r, repetition=1, duration_seconds=r["duration_seconds"] + 1.0) for r in runs]
        passing = {
            "verdict": "pass",
            "native": {"covered": 1, "total": 2, "percent": 50.0},
            "hering": {"covered": 1, "total": 2, "percent": 50.0},
            "native_only": [],
            "hering_only": [],
            "covered_uncovered_disagreements": [],
            "hit_count_disagreements": [],
            "errors": [],
            "reasons": [],
            "checks": {"test_events_equal": True},
        }
        for record in runs + second:
            if record["mode"] == "native":
                record["full_line_parity"] = dict(passing)
        summary = compare.summarize(runs + second)
        target = summary["targets"][0]
        line_parity = target["line_parity"]
        self.assertTrue(line_parity["all_passed"])
        self.assertEqual(line_parity["verdict"], "pass")
        self.assertEqual([r["repetition"] for r in line_parity["repetitions"]], [0, 1])
        self.assertEqual(line_parity["counts"], {"pass": 2})

        failing = [
            dict(record, full_line_parity=dict(passing, verdict="fail", hit_count_disagreements=[{"file": "lib/a.ex", "line": 3, "native_hits": 1, "hering_hits": 2}]))
            if record["mode"] == "native" else dict(record)
            for record in runs + second
        ]
        for record in failing:
            if record["mode"] == "native" and record["repetition"] == 1:
                record["full_line_parity"] = dict(passing, verdict="inconclusive")
        summary_fail = compare.summarize(failing)
        lp = summary_fail["targets"][0]["line_parity"]
        self.assertFalse(lp["all_passed"])
        self.assertEqual(lp["verdict"], "fail")
        self.assertEqual(lp["counts"], {"fail": 1, "inconclusive": 1})
        self.assertEqual(
            lp["repetitions"][0]["hit_count_disagreements"][0]["hering_hits"], 2
        )

    def test_comparable_runs_compute_ratios_and_retain_raw_runs(self):
        summary = compare.summarize(self.ok_runs())
        self.assertEqual(summary["schema_version"], 1)
        self.assertEqual(len(summary["runs"]), 3)
        target = summary["targets"][0]
        self.assertTrue(target["comparable"])
        self.assertEqual(target["test_parity"], "equal")
        self.assertTrue(target["report_valid"])
        self.assertAlmostEqual(target["overhead"]["native_duration_ratio"], 1.5)
        self.assertAlmostEqual(target["overhead"]["hering_duration_ratio"], 2.0)
        self.assertAlmostEqual(target["overhead"]["native_peak_rss_ratio"], 1.5)
        self.assertAlmostEqual(target["overhead"]["hering_peak_rss_ratio"], 2.0)
        self.assertEqual(target["modes"]["baseline"]["duration_seconds"]["median"], 2.0)
        self.assertEqual(target["modes"]["baseline"]["duration_seconds"]["min"], 2.0)
        self.assertEqual(target["modes"]["baseline"]["duration_seconds"]["max"], 2.0)
        self.assertTrue(target["coverage_stable"])
        self.assertIsNotNone(target["coverage"])

    def test_smoke_single_repetition_does_not_claim_coverage_stability(self):
        target = compare.summarize(
            self.ok_runs(), min_stability_repetitions=2
        )["targets"][0]
        self.assertIsNone(target["coverage_stable"])
        self.assertTrue(target["comparable"])
        self.assertIsNotNone(target["coverage"])
        second = [dict(r, repetition=1) for r in self.ok_runs()]
        target = compare.summarize(
            self.ok_runs() + second, min_stability_repetitions=2
        )["targets"][0]
        self.assertTrue(target["coverage_stable"])

    def test_no_overhead_ratio_when_baseline_zero_or_missing(self):
        runs = self.ok_runs()
        runs[0]["duration_seconds"] = 0.0
        summary = compare.summarize(runs)
        overhead = summary["targets"][0]["overhead"]
        self.assertIsNone(overhead["native_duration_ratio"])
        self.assertIsNone(overhead["hering_duration_ratio"])
        self.assertTrue(overhead["reasons"])

        runs = self.ok_runs()
        runs[0]["duration_seconds"] = None
        summary = compare.summarize(runs)
        self.assertIsNone(summary["targets"][0]["overhead"]["hering_duration_ratio"])
        self.assertIsNone(summary["targets"][0]["overhead"]["native_duration_ratio"])

    def test_zero_baseline_rss_gives_missing_reasons_not_zero(self):
        runs = self.ok_runs()
        runs[0]["peak_rss_bytes"] = None
        runs[0]["rss_missing_reason"] = "rusage unavailable"
        summary = compare.summarize(runs)
        target = summary["targets"][0]
        self.assertIsNone(target["overhead"]["native_peak_rss_ratio"])
        self.assertIsNone(target["overhead"]["hering_peak_rss_ratio"])
        self.assertEqual(target["modes"]["baseline"]["peak_rss_bytes"], None)
        self.assertIn("rusage unavailable", target["modes"]["baseline"]["rss_missing_reasons"])
        # duration ratios still computed
        self.assertAlmostEqual(target["overhead"]["native_duration_ratio"], 1.5)

    def test_noncomparable_runs_have_no_ratios_and_keep_failures(self):
        for mutate in (
            lambda runs: runs[0].update(status="baseline_failed", classification="baseline_failed"),
            lambda runs: runs[2].update(status="herring_failed", classification="herring_failed"),
            lambda runs: runs[2].update(test_parity="mismatch"),
            lambda runs: runs[2].update(report_valid=False),
        ):
            runs = self.ok_runs()
            mutate(runs)
            summary = compare.summarize(runs)
            target = summary["targets"][0]
            self.assertFalse(target["comparable"])
            self.assertIsNone(target["overhead"]["native_duration_ratio"])
            self.assertIsNone(target["overhead"]["hering_duration_ratio"])
            self.assertTrue(target["overhead"]["reasons"])
            self.assertEqual(len(summary["runs"]), 3)

    def test_coverage_not_averaged_across_targets_and_retains_failed_targets(self):
        runs = self.ok_runs()
        target2 = [
            self.run_record("baseline", status="setup_failed", duration=None, rss=None, rss_missing_reason="setup failed"),
            self.run_record("native", status="setup_failed", duration=None, rss=None, rss_missing_reason="setup failed"),
            self.run_record("hering", status="setup_failed", duration=None, rss=None, rss_missing_reason="setup failed"),
        ]
        for record in target2:
            record["target"] = "t2"
            record["coverage"] = None
            record["native_comparison"] = None
        summary = compare.summarize(runs + target2)
        self.assertEqual(len(summary["targets"]), 2)
        t1 = next(t for t in summary["targets"] if t["target"] == "t1")
        t2 = next(t for t in summary["targets"] if t["target"] == "t2")
        self.assertAlmostEqual(t1["coverage"]["metrics"]["branch"]["percent"], 50.0)
        self.assertIsNone(t2["coverage"])
        self.assertFalse(t2["comparable"])
        self.assertEqual(set(t2["classifications"]), {"setup_failed"})
        self.assertNotIn("coverage", summary)  # no cross-target averaged metric

    def test_coverage_stability_and_repetition_stats(self):
        runs = self.ok_runs()
        second = [dict(r, repetition=1, duration_seconds=r["duration_seconds"] + 1.0) for r in runs]
        summary = compare.summarize(runs + second)
        target = summary["targets"][0]
        self.assertTrue(target["coverage_stable"])
        self.assertEqual(target["modes"]["baseline"]["duration_seconds"]["min"], 2.0)
        self.assertEqual(target["modes"]["baseline"]["duration_seconds"]["max"], 3.0)
        self.assertEqual(target["modes"]["baseline"]["duration_seconds"]["median"], 2.5)

        changed = [dict(r, repetition=1) for r in runs]
        for r in changed:
            if r["mode"] == "hering":
                r["coverage"] = copy.deepcopy(r["coverage"])
                r["coverage"]["metrics"]["branch"]["covered"] = 2
        summary2 = compare.summarize(runs + changed)
        self.assertFalse(summary2["targets"][0]["coverage_stable"])


if __name__ == "__main__":
    unittest.main()
