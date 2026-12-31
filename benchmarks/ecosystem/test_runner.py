import copy
import json
import os
import sys
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from io import StringIO
from pathlib import Path
from unittest import mock

import runner
import compare

MANIFEST_PATH = Path(__file__).resolve().parent / "projects.json"


def base_manifest():
    return runner.load_manifest(MANIFEST_PATH)


class ManifestTests(unittest.TestCase):
    def test_final_manifest_has_seven_pinned_targets_and_runtime_pairs(self):
        manifest = base_manifest()
        ids = [p["id"] for p in manifest["projects"]]
        self.assertEqual(len(ids), 7)
        self.assertEqual(len(set(ids)), 7)
        for required in ("jason", "decimal", "plug", "nimble_parsec"):
            self.assertIn(required, ids)
        for extended in ("broadway", "ecto", "phoenix"):
            self.assertIn(extended, ids)
        for project in manifest["projects"]:
            self.assertRegex(project["commit"], r"^[0-9a-f]{40}$")
        self.assertEqual(len(manifest["runtimes"]), 2)

    def test_rejects_missing_or_duplicate_ids(self):
        manifest = base_manifest()
        broken = copy.deepcopy(manifest)
        del broken["projects"][0]["id"]
        with self.assertRaises(runner.ManifestError):
            runner.validate_manifest(broken)

        duplicated = copy.deepcopy(manifest)
        duplicated["projects"][1]["id"] = duplicated["projects"][0]["id"]
        with self.assertRaises(runner.ManifestError):
            runner.validate_manifest(duplicated)

        with self.assertRaises(runner.ManifestError):
            runner.validate_manifest({"schema_version": 1, "projects": []})

    def test_rejects_floating_or_invalid_sha(self):
        manifest = base_manifest()
        for bad in ("main", "v1.4.5", "4ede42858eb19f80ec9e863aab52df466eab86", "A" * 40):
            broken = copy.deepcopy(manifest)
            broken["projects"][0]["commit"] = bad
            with self.assertRaises(runner.ManifestError, msg=bad):
                runner.validate_manifest(broken)

        floating = copy.deepcopy(manifest)
        del floating["projects"][0]["commit"]
        with self.assertRaises(runner.ManifestError):
            runner.validate_manifest(floating)

    def test_rejects_unsafe_local_paths(self):
        manifest = base_manifest()
        for bad in ("../escape", "relative/path", "/", "/tmp/../etc", ""):
            broken = copy.deepcopy(manifest)
            broken["projects"][0]["local_path"] = bad
            with self.assertRaises(runner.ManifestError, msg=bad):
                runner.validate_manifest(broken)
        ok = copy.deepcopy(manifest)
        ok["projects"][0]["local_path"] = "/tmp/hering-local-checkout"
        runner.validate_manifest(ok)

    def test_rejects_missing_required_project(self):
        manifest = base_manifest()
        for required in ("jason", "decimal", "plug", "nimble_parsec"):
            broken = copy.deepcopy(manifest)
            broken["projects"] = [
                p for p in broken["projects"] if p["id"] != required
            ]
            with self.assertRaises(runner.ManifestError):
                runner.validate_manifest(broken)

    def test_rejects_duplicate_runtime_ids_and_bad_versions(self):
        manifest = base_manifest()
        broken = copy.deepcopy(manifest)
        broken["runtimes"][1]["id"] = broken["runtimes"][0]["id"]
        with self.assertRaises(runner.ManifestError):
            runner.validate_manifest(broken)

        broken = copy.deepcopy(manifest)
        broken["runtimes"][0]["elixir"] = "1.18"
        with self.assertRaises(runner.ManifestError):
            runner.validate_manifest(broken)

    def test_rejects_output_directory_inside_target_checkout(self):
        manifest = base_manifest()
        with tempfile.TemporaryDirectory() as tmp:
            target = Path(tmp) / "target"
            target.mkdir()
            manifest["projects"][0]["local_path"] = str(target)
            out = target / "out"
            with self.assertRaises(runner.ManifestError):
                runner.validate_output_location(manifest, out)
            runner.validate_output_location(manifest, Path(tmp) / "out")
            with self.assertRaises(runner.ManifestError):
                runner.build_plan(manifest, "core", 3, out)


class RuntimeDetectionTests(unittest.TestCase):
    def detect(self, root, elixir, release):
        version_output = f"Erlang/OTP {release} [erts-15.2.7]\nElixir {elixir}\n"
        with mock.patch.object(
            runner, "_simple_capture", side_effect=[(0, version_output, ""), (0, str(root), "")]
        ):
            return runner.detect_runtime(os.environ.copy(), base_manifest())

    def test_exact_installed_otp_version_is_accepted_in_generic_installation_path(self):
        for elixir, release, otp in (("1.18.4", "27", "27.3.4"), ("1.20.5", "28", "28.5")):
            with self.subTest(otp=otp), tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp) / "otp"
                version_file = root / "releases" / release / "OTP_VERSION"
                version_file.parent.mkdir(parents=True)
                version_file.write_text(otp + "\n", encoding="utf-8")
                detected = self.detect(root, elixir, release)
                self.assertEqual(detected["otp_pin_verified"], otp)
                self.assertEqual(detected["otp_version"], otp)

    def test_newer_patch_is_rejected_even_when_installation_path_contains_pin(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / "27.3.4"
            version_file = root / "releases" / "27" / "OTP_VERSION"
            version_file.parent.mkdir(parents=True)
            version_file.write_text("27.3.4.21\n", encoding="utf-8")
            with self.assertRaisesRegex(runner.RunnerError, "OTP patch mismatch"):
                self.detect(root, "1.18.4", "27")

    def test_missing_otp_version_is_rejected_even_when_path_contains_pin(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / "28.5"
            root.mkdir()
            with self.assertRaisesRegex(runner.RunnerError, "OTP_VERSION"):
                self.detect(root, "1.20.5", "28")


class DryRunTests(unittest.TestCase):
    def test_dry_run_does_not_execute_subprocesses(self):
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "out"
            with mock.patch.object(
                runner.subprocess, "run", side_effect=AssertionError("subprocess called")
            ), mock.patch.object(
                runner, "run_process", side_effect=AssertionError("run_process called")
            ), mock.patch.object(
                runner.os, "fork", side_effect=AssertionError("fork called")
            ):
                buffer = StringIO()
                with redirect_stdout(buffer):
                    code = runner.cli(
                        [
                            "--manifest",
                            str(MANIFEST_PATH),
                            "--profile",
                            "core",
                            "--out",
                            str(out),
                            "--repetitions",
                            "3",
                            "--dry-run",
                        ]
                    )
        self.assertEqual(code, 0)
        plan = json.loads(buffer.getvalue())
        self.assertTrue(plan["dry_run"])
        self.assertEqual(plan["profile"], "core")
        self.assertEqual(plan["repetitions"], 3)
        self.assertEqual(plan["seeds"], [1000, 1001, 1002])
        self.assertEqual(len(plan["targets"]), 4)
        self.assertEqual(
            [t["id"] for t in plan["targets"]],
            ["jason", "decimal", "plug", "nimble_parsec"],
        )
        for target in plan["targets"]:
            self.assertEqual(target["modes"], ["baseline", "native", "hering"])
            self.assertRegex(target["commit"], r"^[0-9a-f]{40}$")

    def test_smoke_profile_defaults_to_pinned_jason_single_repetition(self):
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "smoke"
            with mock.patch.object(
                runner.subprocess, "run", side_effect=AssertionError("subprocess called")
            ):
                buffer = StringIO()
                with redirect_stdout(buffer):
                    code = runner.cli([
                        "--manifest", str(MANIFEST_PATH),
                        "--profile", "smoke", "--out", str(out), "--dry-run",
                    ])
        self.assertEqual(code, 0)
        plan = json.loads(buffer.getvalue())
        self.assertEqual(plan["profile"], "smoke")
        self.assertEqual(plan["repetitions"], 1)
        self.assertEqual(plan["seeds"], [1000])
        self.assertEqual([t["id"] for t in plan["targets"]], ["jason"])
        self.assertEqual(plan["targets"][0]["commit"], "4ede42858eb19f80ec9e863aab52df466eab8608")
        self.assertEqual(plan["targets"][0]["modes"], ["baseline", "native", "hering"])

    def test_smoke_timeout_and_repetition_defaults_do_not_change_core(self):
        for profile, repetitions, timeout in (
            ("smoke", 1, 120.0),
            ("core", 3, 900.0),
            ("full", 3, 900.0),
        ):
            with mock.patch.object(runner, "run_benchmark", return_value=0) as run:
                self.assertEqual(runner.cli([
                    "--manifest", str(MANIFEST_PATH),
                    "--profile", profile, "--out", "/tmp/hering-smoke",
                ]), 0)
            self.assertEqual(run.call_args.args[3], repetitions)
            self.assertEqual(run.call_args.kwargs["timeout"], timeout)
        with mock.patch.object(runner, "run_benchmark", return_value=0) as run:
            self.assertEqual(runner.cli([
                "--manifest", str(MANIFEST_PATH),
                "--profile", "smoke", "--out", "/tmp/hering-smoke",
                "--repetitions", "2", "--timeout", "60",
            ]), 0)
        self.assertEqual(run.call_args.args[3], 2)
        self.assertEqual(run.call_args.kwargs["timeout"], 60.0)

    def test_full_profile_lists_all_seven_targets_and_invalid_repetitions_rejected(self):
        manifest = base_manifest()
        plan = runner.build_plan(manifest, "full", 3, Path("/tmp/hering-bench-plan"))
        self.assertEqual(len(plan["targets"]), 7)
        with self.assertRaises(runner.ManifestError):
            runner.build_plan(manifest, "core", 0, Path("/tmp/hering-bench-plan"))
        with self.assertRaises(runner.ManifestError):
            runner.build_plan(manifest, "bogus", 3, Path("/tmp/hering-bench-plan"))


    def test_attach_native_comparisons_records_full_line_parity_per_pair(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            native = {
                "mode": "native",
                "test_parity": "equal",
                "raw_dir": str(root / "native"),
                "_native_export": {
                    "schema_version": 1,
                    "tool": "erlang_cover",
                    "files": {"lib/a.ex": {"3": 1}},
                    "line_coverage": {"lib/a.ex": {"3": True}},
                    "modules": [
                        {
                            "module": "Elixir.A",
                            "file": "lib/a.ex",
                            "calls": {"3": 1},
                            "coverage": {"3": True},
                        }
                    ],
                    "errors": [],
                    "unmapped_modules": [],
                },
            }
            hering = {
                "mode": "hering",
                "test_parity": "equal",
                "raw_dir": str(root / "hering"),
                "_hering_report": {
                    "sites": [
                        {
                            "id": "line:lib/a.ex:3:1",
                            "file": "lib/a.ex",
                            "line": 3,
                            "column": 1,
                            "kind": "line",
                            "outcome": None,
                            "hits": 1,
                        }
                    ]
                },
            }
            runner._attach_native_comparisons([native, hering], None)
            verdict = native["full_line_parity"]
            self.assertEqual(verdict["verdict"], "pass", verdict["reasons"])
            self.assertEqual(verdict["native"], {"covered": 1, "total": 1, "percent": 100.0})
            self.assertEqual(verdict["hering"], {"covered": 1, "total": 1, "percent": 100.0})
            self.assertTrue((root / "native" / "full_line_parity.json").is_file())
            self.assertTrue((root / "native" / "native_comparison.json").is_file())

            hering["_hering_report"]["sites"][0]["hits"] = 2
            native.pop("full_line_parity", None)
            runner._attach_native_comparisons([native, hering], None)
            self.assertEqual(native["full_line_parity"]["verdict"], "fail")
            self.assertEqual(
                native["full_line_parity"]["hit_count_disagreements"],
                [{"file": "lib/a.ex", "line": 3, "native_hits": 1, "hering_hits": 2}],
            )

            native["test_parity"] = "mismatch"
            hering["test_parity"] = "mismatch"
            native.pop("full_line_parity", None)
            runner._attach_native_comparisons([native, hering], None)
            self.assertEqual(native["full_line_parity"]["verdict"], "inconclusive")


class ClassificationTests(unittest.TestCase):
    def events(self, state="passed"):
        return {
            "schema_version": 1,
            "tests": [{"id": "M:test a", "state": state}],
            "counts": {state: 1},
        }

    def record(self, mode, classification="ok", events=None, **extra):
        base = {
            "target": "t",
            "runtime": "r",
            "mode": mode,
            "repetition": 0,
            "seed": 1000,
            "status": classification,
            "classification": classification,
            "test_parity": "unknown",
            "events_counts": {"passed": 1} if events is None else None,
            "_events": self.events() if events is None else events,
        }
        base.update(extra)
        return base

    def test_classifications_fail_closed(self):
        ev = self.events()
        self.assertEqual(
            runner.classify_execution(
                "baseline", exit_code=1, events=ev
            ),
            "baseline_failed",
        )
        self.assertEqual(
            runner.classify_execution(
                "baseline", exit_code=0, events=ev
            ),
            "ok",
        )
        self.assertEqual(
            runner.classify_execution(
                "native", exit_code=0, events=ev, native_export={"files": None}
            ),
            "native_unavailable",
        )
        self.assertEqual(
            runner.classify_execution(
                "native", exit_code=7, events=ev, native_export={"files": {"a": {"1": 1}}}
            ),
            "native_unavailable",
        )
        self.assertEqual(
            runner.classify_execution(
                "hering",
                exit_code=2,
                events=ev,
                report_validation={"valid": True},
            ),
            "hering_failed",
        )
        self.assertEqual(
            runner.classify_execution(
                "hering",
                exit_code=0,
                events=ev,
                report_validation={"valid": False, "errors": ["bad"]},
            ),
            "invalid",
        )
        self.assertEqual(
            runner.classify_execution(
                "baseline", exit_code=None, timed_out=True, events=ev
            ),
            "timeout",
        )
        self.assertEqual(
            runner.classify_execution(
                "baseline", exit_code=0, events=None
            ),
            "invalid",
        )
        self.assertEqual(
            runner.classify_execution(
                "baseline", exit_code=0, events=ev, source_unchanged=False
            ),
            "invalid",
        )
        self.assertEqual(
            runner.classify_execution(
                "baseline", exit_code=0, events=ev, lock_unchanged=False
            ),
            "invalid",
        )

    def test_native_export_with_module_evidence_keeps_legacy_classification(self):
        ev = self.events()
        native_export = {
            "schema_version": 1,
            "tool": "erlang_cover",
            "files": {"lib/a.ex": {"3": 1}},
            "line_coverage": {"lib/a.ex": {"3": True}},
            "modules": [
                {
                    "module": "Elixir.A",
                    "file": "lib/a.ex",
                    "calls": {"3": 1},
                    "coverage": {"3": True},
                }
            ],
            "errors": [],
            "unmapped_modules": [],
        }
        self.assertEqual(
            runner.classify_execution(
                "native", exit_code=0, events=ev, native_export=native_export
            ),
            "ok",
        )
        broken = dict(native_export, errors=["aggregation failed"])
        self.assertEqual(
            runner.classify_execution(
                "native", exit_code=0, events=ev, native_export=broken
            ),
            "invalid",
        )

    def test_test_identity_or_outcome_mismatch_is_fidelity_mismatch(self):
        base_events = self.events("passed")
        different_events = {
            "schema_version": 1,
            "tests": [{"id": "M:test a", "state": "failed"}],
            "counts": {"failed": 1},
        }
        records = [
            self.record("baseline", events=base_events),
            self.record("native", events=base_events),
            self.record("hering", events=different_events),
        ]
        runner.apply_parity(records)
        self.assertEqual(records[0]["classification"], "ok")
        self.assertEqual(records[2]["classification"], "fidelity_mismatch")
        self.assertEqual(records[2]["test_parity"], "mismatch")
        for record in records:
            self.assertNotEqual(record["status"], "ok") if record["mode"] == "hering" else None

    def test_discovery_mismatch_is_fidelity_mismatch_and_blocks_comparability(self):
        baseline = self.events()
        different = {
            "schema_version": 1,
            "tests": [{"id": "M:test a", "state": "passed"}, {"id": "M:test b", "state": "passed"}],
            "counts": {"passed": 2},
        }
        records = [
            self.record("baseline", events=baseline, duration_seconds=1.0),
            self.record("native", events=baseline, duration_seconds=1.0),
            self.record("hering", events=different, duration_seconds=1.0),
        ]
        runner.apply_parity(records)
        summary = compare.summarize([{k: v for k, v in r.items() if not k.startswith("_")} for r in records])
        target = summary["targets"][0]
        self.assertFalse(target["comparable"])
        self.assertEqual(target["test_parity"], "mismatch")
        hering_statuses = target["modes"]["hering"]["statuses"]
        self.assertEqual(hering_statuses, ["fidelity_mismatch"])
        self.assertNotIn("ok", hering_statuses)

    def test_baseline_failure_propagates_and_never_comparable(self):
        ev = self.events()
        records = [
            self.record("baseline", classification="baseline_failed", events=None),
            self.record("native", events=ev),
            self.record("hering", events=ev, report_valid=True),
        ]
        runner.apply_parity(records)
        self.assertEqual(records[1]["classification"], "baseline_failed")
        self.assertEqual(records[2]["classification"], "baseline_failed")
        summary = compare.summarize(
            [{k: v for k, v in r.items() if not k.startswith("_")} for r in records]
        )
        self.assertFalse(summary["targets"][0]["comparable"])

    def test_repeated_disagreement_marks_flaky(self):
        ev1 = self.events("passed")
        ev2 = self.events("failed")
        records = [
            self.record("baseline", events=ev1, repetition=0),
            self.record("baseline", events=ev2, repetition=1),
        ]
        runner.mark_repeated_disagreement(records)
        for record in records:
            self.assertEqual(record["classification"], "flaky")
            self.assertEqual(record["status"], "flaky")
            self.assertTrue(record["repetition_disagreement"])
        self.assertNotIn("ok", {r["status"] for r in records})

    def test_same_repetitions_stay_ok(self):
        ev = self.events()
        records = [
            self.record("baseline", events=ev, repetition=0),
            self.record("baseline", events=ev, repetition=1),
        ]
        runner.mark_repeated_disagreement(records)
        self.assertEqual([r["classification"] for r in records], ["ok", "ok"])


class ProcessProgressTests(unittest.TestCase):
    def test_silent_command_emits_periodic_progress_and_keeps_raw_logs(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            progress = StringIO()
            with redirect_stderr(progress), mock.patch.object(
                runner, "PROGRESS_INTERVAL_SECONDS", 0.05, create=True
            ):
                result = runner.run_process(
                    [sys.executable, "-c", "import time; time.sleep(0.35); print('child output')"],
                    root, dict(os.environ), 5, root / "phase.stdout.log", root / "phase.stderr.log",
                )
            self.assertEqual(result["exit_code"], 0)
            self.assertIn("START", progress.getvalue())
            self.assertIn("RUNNING", progress.getvalue())
            self.assertIn("DONE", progress.getvalue())
            self.assertIn("phase.stdout.log", progress.getvalue())
            self.assertEqual((root / "phase.stdout.log").read_text().strip(), "child output")
            self.assertEqual((root / "phase.stderr.log").read_text(), "")

    def test_timeout_emits_visible_phase_and_nonzero_result(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            progress = StringIO()
            with redirect_stderr(progress):
                result = runner.run_process(
                    [sys.executable, "-c", "import time; time.sleep(10)"],
                    root, dict(os.environ), 0.3,
                    root / "hang.stdout.log", root / "hang.stderr.log",
                )
            self.assertTrue(result["timed_out"])
            self.assertNotEqual(result["exit_code"], 0)
            self.assertIn("TIMEOUT", progress.getvalue())
            self.assertIn("hang.stdout.log", progress.getvalue())


class UtilityTests(unittest.TestCase):
    def test_parse_mix_lock_extracts_hex_versions_and_checksums(self):
        text = (
            '%{\n'
            '  "plug_crypto": {:hex, :plug_crypto, "2.1.1", "0123abcd", [:mix], [], "hexpm", "ffff"},\n'
            '  "local": {:path, "/tmp/x"}\n'
            '}\n'
        )
        parsed = runner.parse_mix_lock(text)
        self.assertEqual(
            parsed,
            [
                {
                    "name": "plug_crypto",
                    "package": "plug_crypto",
                    "version": "2.1.1",
                    "checksum": "0123abcd",
                }
            ],
        )

    def test_sanitized_env_drops_secret_variables(self):
        with tempfile.TemporaryDirectory() as tmp:
            env = runner.sanitized_env(
                Path(tmp), {"PATH": "/bin", "GITHUB_TOKEN": "secret", "AWS_SECRET_ACCESS_KEY": "x"}
            )
        self.assertEqual(env["PATH"], "/bin")
        self.assertNotIn("GITHUB_TOKEN", env)
        self.assertNotIn("AWS_SECRET_ACCESS_KEY", env)

    def test_fingerprint_ignores_generated_dirs_and_handles_lock(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "lib").mkdir()
            (root / "lib" / "a.ex").write_text("defmodule A do end\n")
            (root / "_build").mkdir()
            (root / "_build" / "x").write_text("generated")
            (root / "mix.lock").write_text("%{}\n")
            fp = runner.fingerprint_tree(root)
            self.assertEqual(set(fp), {"lib/a.ex", "mix.lock"})
            fp_no_lock = runner.fingerprint_tree(root, include_lock=False)
            self.assertEqual(set(fp_no_lock), {"lib/a.ex"})


if __name__ == "__main__":
    unittest.main()
