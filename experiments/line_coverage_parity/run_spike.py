#!/usr/bin/env python3
"""Bounded WP40.2 native line coverage feasibility spike.

Runs deterministic fixtures and a bounded pinned Jason smoke comparison in
three isolated modes per runtime:
  - oracle_cover: plain Mix :cover-backed baseline
  - native_ordinary: public native line counters on ordinary Elixir-compiled code
  - native_hering: public native line counters on the actual Hering worker path

No production source or contract changes. Raw evidence is written under --out.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path
from typing import Any, Dict, List, Optional

EXP = Path(__file__).resolve().parent
ROOT = EXP.parent.parent
FIXTURES = EXP / "fixtures"
JASON_SMOKE = EXP / "jason_smoke"
EXPORT_NATIVE = ROOT / "benchmarks" / "ecosystem" / "export_native.exs"
JASON_PIN = "4ede42858eb19f80ec9e863aab52df466eab8608"
JASON_REPO = "https://github.com/michalmuskala/jason.git"
DECIMAL_PIN = "86e05e26827e3c7b6f5d4a1c795df08c7f527cbd"
DECIMAL_REPO = "https://github.com/ericmj/decimal.git"
JASON_FLAGS = "+JPcover line_counters"


def base_env() -> Dict[str, str]:
    env = os.environ.copy()
    for key in (
        "MIX_BUILD_PATH",
        "MIX_ENV",
        "ERL_FLAGS",
        "ELIXIR_ERL_OPTIONS",
        "HERING_WORKER",
        "HERING_WORKER_RUN_ID",
        "HERING_WORKER_STAGE_DIR",
        "HERING_WORKER_CONTROLLER_PID",
        "HERING_WORKER_CONTROLLER_START",
    ):
        env.pop(key, None)
    return env


def run_cmd(
    cmd: List[str],
    cwd: Path,
    extra_env: Optional[Dict[str, str]] = None,
    timeout: int = 240,
) -> Dict[str, Any]:
    env = base_env()
    if extra_env:
        env.update(extra_env)
    start = time.monotonic()
    timed_out = False
    try:
        completed = subprocess.run(
            cmd,
            cwd=str(cwd),
            env=env,
            text=True,
            capture_output=True,
            timeout=timeout,
        )
        exit_code = completed.returncode
        stdout = completed.stdout
        stderr = completed.stderr
    except subprocess.TimeoutExpired as exc:
        timed_out = True
        exit_code = None
        stdout = exc.stdout.decode("utf-8", errors="replace") if isinstance(exc.stdout, bytes) else (exc.stdout or "")
        stderr = exc.stderr.decode("utf-8", errors="replace") if isinstance(exc.stderr, bytes) else (exc.stderr or "")
    return {
        "command": cmd,
        "cwd": str(cwd),
        "env_overrides": extra_env or {},
        "exit_code": exit_code,
        "timed_out": timed_out,
        "duration_seconds": round(time.monotonic() - start, 3),
        "stdout": stdout,
        "stderr": stderr,
    }


def write_json(path: Path, payload: Any) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(payload, indent=2, sort_keys=True) + "\n", encoding="utf-8")


def mix_exs(app: str, extra_config: str = "", deps: Optional[List[str]] = None) -> str:
    deps_list = deps or []
    module = "".join(part.capitalize() for part in app.split("_")) + "Project"
    return f"""
defmodule {module}.MixProject do
  use Mix.Project

  def project do
    [
      app: :{app},
      version: "0.1.0",
      elixir: "~> 1.18",
      start_permanent: false,
      deps: [{", ".join(deps_list)}]{extra_config}
    ]
  end

  def application do
    [extra_applications: [:logger]]
  end
end
"""


def prepare_fixture_project(dest: Path) -> Path:
    shutil.copytree(FIXTURES, dest)
    deps = [f"{{:hering, path: {json.dumps(str(ROOT))}}}"]
    (dest / "mix.exs").write_text(mix_exs("line_fixture_project", deps=deps), encoding="utf-8")
    return dest


def effect_counts(project: Path) -> Dict[str, int]:
    counts = {}
    for name in ("compile_effect.log", "hook_effect.log", "compile_time_call.log"):
        path = project / name
        counts[name] = (
            len(path.read_text(encoding="utf-8").splitlines()) if path.is_file() else 0
        )
    return counts


def clear_effects(project: Path) -> None:
    for name in (
        "compile_effect.log",
        "hook_effect.log",
        "compile_time_call.log",
        "cover",
        "native_dump",
    ):
        target = project / name
        if target.is_dir():
            shutil.rmtree(target)
        elif target.exists():
            target.unlink()


def summarize_dump_files(files: List[Path]) -> Dict[str, Any]:
    docs = []
    for path in files:
        try:
            docs.append(json.loads(path.read_text(encoding="utf-8")))
        except Exception as exc:  # pragma: no cover - evidence only
            docs.append({"parse_error": str(exc), "file": str(path)})
    global_modes = sorted(
        {
            str(doc.get("global_coverage_mode"))
            for doc in docs
            if "global_coverage_mode" in doc
        }
    )
    test_results = [doc.get("test_result") for doc in docs]
    module_count = 0
    line_ok: List[str] = []
    coverage_modes: set = set()
    executable_total = 0
    executable_nonzero: Dict[str, int] = {}
    options_with_line_coverage = 0
    compile_options_samples: Dict[str, List[str]] = {}
    coverage_errors: Dict[str, str] = {}
    for doc in docs:
        for module in doc.get("modules", []):
            if module.get("loaded") is False:
                continue
            module_count += 1
            name = module.get("module", "?")
            mode = module.get("coverage_mode")
            if isinstance(mode, dict) and "value" in mode:
                coverage_modes.add(str(mode["value"]))
            elif isinstance(mode, dict) and "error" in mode:
                coverage_modes.add("error:" + str(mode["error"]))
            line_cov = module.get("line_coverage", {})
            if isinstance(line_cov, dict) and "ok" in line_cov:
                line_ok.append(name)
            elif isinstance(line_cov, dict) and "error" in line_cov:
                coverage_errors[name] = str(line_cov["error"])
            markers = module.get("executable_line_instructions", 0)
            if isinstance(markers, int):
                executable_total += markers
                if markers:
                    executable_nonzero[name] = markers
            options = module.get("compile_options", [])
            if any("line_coverage" in str(option) for option in options):
                options_with_line_coverage += 1
                compile_options_samples.setdefault(name, [str(o) for o in options])
    return {
        "dump_files": [path.name for path in files],
        "global_coverage_modes": global_modes,
        "test_results": test_results,
        "module_count": module_count,
        "coverage_modes": sorted(coverage_modes),
        "line_coverage_ok_modules": sorted(line_ok),
        "line_coverage_error_count": len(coverage_errors),
        "line_coverage_error_sample": dict(list(sorted(coverage_errors.items()))[:3]),
        "executable_line_instruction_total": executable_total,
        "nonzero_executable_line_modules": executable_nonzero,
        "modules_with_line_coverage_compile_option": options_with_line_coverage,
        "compile_option_samples": dict(list(sorted(compile_options_samples.items()))[:3]),
    }


def collect_dumps(project: Path, run_dir: Path) -> Dict[str, Any]:
    dump_dir = project / "native_dump"
    dest = run_dir / "native_dump"
    files: List[Path] = []
    if dump_dir.is_dir():
        dest.mkdir(parents=True, exist_ok=True)
        for path in sorted(dump_dir.glob("*.json")):
            shutil.copy2(path, dest / path.name)
            files.append(dest / path.name)
        shutil.rmtree(dump_dir)
    return summarize_dump_files(files)


def oracle_export_payload(project: Path, coverdata: Path, out_json: Path) -> Dict[str, Any]:
    if not coverdata.is_file():
        return {"available": False, "reason": "coverdata missing", "path": str(coverdata)}
    result = run_cmd(
        ["elixir", str(EXPORT_NATIVE), str(coverdata), str(out_json), str(project)],
        project,
        timeout=120,
    )
    entry: Dict[str, Any] = {
        "available": result["exit_code"] == 0 and out_json.is_file(),
        "command": result,
        "export_path": str(out_json),
    }
    if not entry["available"]:
        return entry
    payload = json.loads(out_json.read_text(encoding="utf-8"))
    files = payload.get("files") or {}
    line_coverage = payload.get("line_coverage") or {}
    executable = sum(len(lines) for lines in files.values() if isinstance(lines, dict))
    zero_hit = sum(
        1
        for lines in files.values()
        if isinstance(lines, dict)
        for calls in lines.values()
        if calls == 0
    )
    covered = sum(
        1
        for lines in line_coverage.values()
        if isinstance(lines, dict)
        for status in lines.values()
        if status is True
    )
    sys.path.insert(0, str(ROOT / "benchmarks" / "ecosystem"))
    import compare  # pylint: disable=import-outside-toplevel

    validation = compare.validate_native_export(payload)
    entry.update(
        {
            "tool": payload.get("tool"),
            "modules_count": payload.get("modules_count"),
            "module_records": len(payload.get("modules") or []),
            "files_count": len(files),
            "executable_lines": executable,
            "zero_hit_lines": zero_hit,
            "line_coverage_true": covered,
            "errors": payload.get("errors"),
            "unmapped_modules": payload.get("unmapped_modules"),
            "validation": {
                "valid": validation["valid"],
                "errors": validation["errors"],
            },
        }
    )
    return entry


def run_step(
    project: Path,
    run_dir: Path,
    name: str,
    cmd: List[str],
    env_extra: Dict[str, str],
) -> Dict[str, Any]:
    run_dir.mkdir(parents=True, exist_ok=True)
    before = effect_counts(project)
    result = run_cmd(cmd, project, env_extra)
    after = effect_counts(project)
    result["effects_before"] = before
    result["effects_after"] = after
    result["effects_delta"] = {key: after[key] - before[key] for key in after}
    write_json(run_dir / "command.json", {k: v for k, v in result.items() if k not in ("stdout", "stderr")})
    (run_dir / "stdout.log").write_text(result["stdout"], encoding="utf-8")
    (run_dir / "stderr.log").write_text(result["stderr"], encoding="utf-8")
    result["native_dump_summary"] = collect_dumps(project, run_dir)
    result["test_output_summary"] = {
        "passed_regex": bool(re.search(r"\b0 failures?\b|\b0 tests?, 0 failures?\b", result["stdout"])),
        "tests_line": [
            line
            for line in result["stdout"].splitlines()
            if "test" in line and ("failure" in line or "passed" in line or "Excluding" in line)
        ][:6],
    }
    return result


def run_fixture_modes(tmp_root: Path, out_dir: Path) -> Dict[str, Any]:
    test_file = "test/line_fixture_test.exs"
    selected_line = None
    for index, line in enumerate((FIXTURES / test_file).read_text(encoding="utf-8").splitlines(), 1):
        if 'test "selected test executes' in line:
            selected_line = index
            break
    if selected_line is None:
        raise RuntimeError("selected fixture test line not found")

    results: Dict[str, Any] = {}
    for mode_index, mode in enumerate(
        ("baseline_plain", "oracle_cover", "native_ordinary", "native_hering")
    ):
        project = tmp_root / f"fixture_{mode}"
        prepare_fixture_project(project)
        mode_dir = out_dir / "fixture" / mode
        mode_dir.mkdir(parents=True, exist_ok=True)
        mode_result: Dict[str, Any] = {"mode": mode}
        clear_effects(project)
        if mode == "baseline_plain":
            full = run_step(
                project,
                mode_dir / "full",
                "full",
                ["mix", "test"],
                {"MIX_ENV": "test", "HERING_SPIKE_RUN": "full"},
            )
            selected = run_step(
                project,
                mode_dir / "selected",
                "selected",
                ["mix", "test", f"{test_file}:{selected_line}"],
                {"MIX_ENV": "test", "HERING_SPIKE_RUN": "selected"},
            )
            mode_result["runs"] = {"full": full, "selected": selected}
        elif mode == "oracle_cover":
            full = run_step(
                project,
                mode_dir / "full",
                "full",
                ["mix", "test", "--cover", "--export-coverage", "bench_native"],
                {"MIX_ENV": "test", "HERING_SPIKE_RUN": "full"},
            )
            full["oracle_export"] = oracle_export_payload(
                project,
                project / "cover" / "bench_native.coverdata",
                mode_dir / "full" / "native_oracle_export.json",
            )
            selected = run_step(
                project,
                mode_dir / "selected",
                "selected",
                [
                    "mix",
                    "test",
                    "--cover",
                    "--export-coverage",
                    "bench_native_selected",
                    f"{test_file}:{selected_line}",
                ],
                {"MIX_ENV": "test", "HERING_SPIKE_RUN": "selected"},
            )
            selected["oracle_export"] = oracle_export_payload(
                project,
                project / "cover" / "bench_native_selected.coverdata",
                mode_dir / "selected" / "native_oracle_export.json",
            )
            mode_result["runs"] = {"full": full, "selected": selected}
        elif mode == "native_ordinary":
            compile_step = run_step(
                project,
                mode_dir / "compile",
                "compile",
                ["mix", "compile"],
                {"MIX_ENV": "test", "HERING_SPIKE_RUN": "compile"},
            )
            full = run_step(
                project,
                mode_dir / "full",
                "full",
                ["mix", "test", "--no-compile"],
                {"MIX_ENV": "test", "ERL_FLAGS": JASON_FLAGS, "HERING_SPIKE_RUN": "full"},
            )
            selected = run_step(
                project,
                mode_dir / "selected",
                "selected",
                ["mix", "test", "--no-compile", f"{test_file}:{selected_line}"],
                {"MIX_ENV": "test", "ERL_FLAGS": JASON_FLAGS, "HERING_SPIKE_RUN": "selected"},
            )
            mode_result["runs"] = {
                "compile": compile_step,
                "full": full,
                "selected": selected,
            }
        elif mode == "native_hering":
            full = run_step(
                project,
                mode_dir / "full",
                "full",
                ["mix", "hering"],
                {"MIX_ENV": "test", "ERL_FLAGS": JASON_FLAGS, "HERING_SPIKE_RUN": "full"},
            )
            report_backup = mode_dir / "full" / "hering_report.json"
            if (project / "cover" / "hering.json").is_file():
                shutil.copy2(project / "cover" / "hering.json", report_backup)
            selected = run_step(
                project,
                mode_dir / "selected",
                "selected",
                ["mix", "hering", f"{test_file}:{selected_line}"],
                {"MIX_ENV": "test", "ERL_FLAGS": JASON_FLAGS, "HERING_SPIKE_RUN": "selected"},
            )
            if (project / "cover" / "hering.json").is_file():
                shutil.copy2(
                    project / "cover" / "hering.json",
                    mode_dir / "selected" / "hering_report.json",
                )
            mode_result["runs"] = {"full": full, "selected": selected}
        write_json(mode_dir / "mode_summary.json", mode_result)
        results[mode] = mode_result
    return results


def prepare_jason_project(dest: Path, jason_source: Path, decimal_source: Path) -> Path:
    shutil.copytree(JASON_SMOKE, dest)
    shutil.copytree(jason_source / "lib", dest / "lib", dirs_exist_ok=True)
    # Compile pinned Decimal as a minimal local path dependency (no upstream
    # dev deps) so Decimal is guaranteed compiled/loaded before Jason's
    # conditional Decimal protocol implementation.
    decimal_home = dest.parent / (dest.name + "_decimal")
    shutil.copytree(decimal_source / "lib", decimal_home / "lib")
    (decimal_home / "mix.exs").write_text(mix_exs("decimal"), encoding="utf-8")
    deps = [
        f"{{:hering, path: {json.dumps(str(ROOT))}}}",
        f"{{:decimal, path: {json.dumps(str(decimal_home))}}}",
    ]
    (dest / "mix.exs").write_text(
        mix_exs(
            "jason",
            extra_config=',\n      consolidate_protocols: Mix.env() != :test',
            deps=deps,
        ),
        encoding="utf-8",
    )
    return dest


def run_jason_smoke(tmp_root: Path, out_dir: Path, jason_source: Path, decimal_source: Path) -> Dict[str, Any]:
    results: Dict[str, Any] = {
        "source_commit": JASON_PIN,
        "decimal_commit": DECIMAL_PIN,
        "source_path": str(jason_source),
        "modes": {},
    }
    for mode in ("oracle_cover", "native_ordinary", "native_hering"):
        project = tmp_root / f"jason_{mode}"
        prepare_jason_project(project, jason_source, decimal_source)
        mode_dir = out_dir / "jason_smoke" / mode
        mode_result: Dict[str, Any] = {"mode": mode}
        clear_effects(project)
        if mode == "oracle_cover":
            full = run_step(
                project,
                mode_dir / "full",
                "full",
                ["mix", "test", "--cover", "--export-coverage", "bench_native"],
                {"MIX_ENV": "test", "HERING_SPIKE_RUN": "full"},
            )
            full["oracle_export"] = oracle_export_payload(
                project,
                project / "cover" / "bench_native.coverdata",
                mode_dir / "full" / "native_oracle_export.json",
            )
            mode_result["runs"] = {"full": full}
        elif mode == "native_ordinary":
            compile_step = run_step(
                project,
                mode_dir / "compile",
                "compile",
                ["mix", "compile"],
                {"MIX_ENV": "test", "HERING_SPIKE_RUN": "compile"},
            )
            full = run_step(
                project,
                mode_dir / "full",
                "full",
                ["mix", "test", "--no-compile"],
                {"MIX_ENV": "test", "ERL_FLAGS": JASON_FLAGS, "HERING_SPIKE_RUN": "full"},
            )
            mode_result["runs"] = {"compile": compile_step, "full": full}
        elif mode == "native_hering":
            full = run_step(
                project,
                mode_dir / "full",
                "full",
                ["mix", "hering"],
                {"MIX_ENV": "test", "ERL_FLAGS": JASON_FLAGS, "HERING_SPIKE_RUN": "full"},
            )
            if (project / "cover" / "hering.json").is_file():
                shutil.copy2(
                    project / "cover" / "hering.json",
                    mode_dir / "full" / "hering_report.json",
                )
            mode_result["runs"] = {"full": full}
        write_json(mode_dir / "mode_summary.json", mode_result)
        results["modes"][mode] = mode_result
    return results


def ensure_pinned_source(
    arg: Optional[str], tmp_root: Path, name: str, repo: str, pin: str
) -> Path:
    if arg:
        source = Path(arg).resolve()
        rev = run_cmd(["git", "rev-parse", "HEAD"], source)
        if rev["exit_code"] != 0 or rev["stdout"].strip() != pin:
            raise RuntimeError(f"{name} source must be pinned at {pin}: {source} ({rev['stdout']!r})")
        return source
    source = tmp_root / f"{name}_pinned"
    clone = run_cmd(["git", "clone", "--quiet", repo, str(source)], tmp_root, timeout=180)
    if clone["exit_code"] != 0:
        raise RuntimeError(f"git clone {name} failed: {clone['stderr']}")
    checkout = run_cmd(["git", "checkout", "--quiet", pin], source, timeout=120)
    if checkout["exit_code"] != 0:
        raise RuntimeError(f"git checkout {name} failed: {checkout['stderr']}")
    rev = run_cmd(["git", "rev-parse", "HEAD"], source)
    if rev["stdout"].strip() != pin:
        raise RuntimeError(f"unexpected {name} commit: {rev['stdout']!r}")
    return source


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--out", required=True)
    parser.add_argument("--jason-source")
    parser.add_argument("--decimal-source")
    parser.add_argument("--keep-temp", action="store_true")
    args = parser.parse_args()
    out_dir = Path(args.out).resolve()
    out_dir.mkdir(parents=True, exist_ok=True)
    tmp_parent = os.environ.get("TMPDIR") or None
    tmp_root = Path(tempfile.mkdtemp(prefix="wp40_line_spike_", dir=tmp_parent))
    try:
        capability = run_cmd(
            ["elixir", str(EXP / "capability_probe.exs"), str(out_dir / "capability_probe.json")],
            ROOT,
            timeout=180,
        )
        write_json(out_dir / "capability_command.json", capability)

        jason_source = ensure_pinned_source(
            args.jason_source, tmp_root, "jason", JASON_REPO, JASON_PIN
        )
        decimal_source = ensure_pinned_source(
            args.decimal_source, tmp_root, "decimal", DECIMAL_REPO, DECIMAL_PIN
        )
        fixtures = run_fixture_modes(tmp_root, out_dir)
        jason = run_jason_smoke(tmp_root, out_dir, jason_source, decimal_source)

        runtime = run_cmd(["elixir", "-e", 'IO.puts(JSON.encode!(%{elixir: System.version(), otp: System.otp_release(), erts: :erlang.system_info(:version) |> to_string()}))'], ROOT)
        write_json(out_dir / "runtime.json", {"runtime": runtime, "jason_pin": JASON_PIN, "decimal_pin": DECIMAL_PIN})
        summary = {
            "schema_version": 1,
            "capability_probe": {
                "exit_code": capability["exit_code"],
                "timed_out": capability["timed_out"],
                "path": str(out_dir / "capability_probe.json"),
            },
            "fixtures": {
                mode: {
                    "runs": {
                        run_name: {
                            "exit_code": run.get("exit_code"),
                            "timed_out": run.get("timed_out"),
                            "effects_delta": run.get("effects_delta"),
                            "native_dump_summary": run.get("native_dump_summary"),
                            "oracle_export": {
                                key: value
                                for key, value in (run.get("oracle_export") or {}).items()
                                if key != "command"
                            }
                            if run.get("oracle_export")
                            else None,
                        }
                        for run_name, run in mode_result.get("runs", {}).items()
                    }
                }
                for mode, mode_result in fixtures.items()
            },
            "jason_smoke": {
                "source_commit": jason["source_commit"],
                "decimal_commit": jason["decimal_commit"],
                "modes": {
                    mode: {
                        "runs": {
                            run_name: {
                                "exit_code": run.get("exit_code"),
                                "timed_out": run.get("timed_out"),
                                "effects_delta": run.get("effects_delta"),
                                "native_dump_summary": run.get("native_dump_summary"),
                                "oracle_export": {
                                    key: value
                                    for key, value in (run.get("oracle_export") or {}).items()
                                    if key != "command"
                                }
                                if run.get("oracle_export")
                                else None,
                            }
                            for run_name, run in mode_result.get("runs", {}).items()
                        }
                    }
                    for mode, mode_result in jason["modes"].items()
                },
            },
        }
        write_json(out_dir / "summary.json", summary)
        print(f"WP40.2 spike evidence written to {out_dir}")
        return 0
    finally:
        if not args.keep_temp:
            shutil.rmtree(tmp_root, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
