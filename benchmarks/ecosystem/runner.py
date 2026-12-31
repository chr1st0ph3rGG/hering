#!/usr/bin/env python3
"""Opt-in ecosystem compatibility and coverage benchmark runner.

Drives isolated Mix processes for pinned upstream projects in baseline,
native (:cover) and Hering modes and writes raw artifacts plus a versioned
summary.json. Independent of ordinary CI and product runtime. Python 3
standard library only.
"""

from __future__ import annotations

import argparse
import copy
import difflib
import hashlib
import json
import os
import platform
import re
import shutil
import signal
import statistics
import subprocess
import sys
import tempfile
import time
import traceback
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

BENCH_DIR = Path(__file__).resolve().parent
REPO_ROOT = BENCH_DIR.parents[1]
COLLECT_EXS = BENCH_DIR / "collect.exs"
EXPORT_NATIVE = BENCH_DIR / "export_native.exs"
DEFAULT_MANIFEST = BENCH_DIR / "projects.json"
SCHEMA_VERSION = 1
MODES = ("baseline", "native", "hering")
REQUIRED_IDS = ("jason", "decimal", "plug", "nimble_parsec")
SMOKE_TARGET_ID = "jason"
SEED_BASE = 1000
PROGRESS_INTERVAL_SECONDS = 15.0
GENERATED_DIRS = {".git", "_build", "deps", "cover", "_gleam_artifacts"}
HEX64 = re.compile(r"^[0-9a-f]{40}$")
HEX64_SHA256 = re.compile(r"^[0-9a-f]{64}$")
PROJECT_ID = re.compile(r"^[a-z0-9][a-z0-9_]*$")
MODULE_RE = re.compile(r"defmodule\s+([A-Za-z0-9_.]+)\s+do")

# Allow importing sibling compare module both as package and direct script.
sys.path.insert(0, str(BENCH_DIR))
import compare as compare_mod  # noqa: E402


class ManifestError(ValueError):
    """Invalid benchmark manifest."""


class RunnerError(RuntimeError):
    """Fatal benchmark setup or execution error."""


def _is_int(value: Any) -> bool:
    return isinstance(value, int) and not isinstance(value, bool)


def _validate_local_path(raw: Any, project_id: str) -> str:
    if not isinstance(raw, str) or not raw:
        raise ManifestError(f"project {project_id}: local_path must be a non-empty string")
    if "\x00" in raw:
        raise ManifestError(f"project {project_id}: unsafe local_path")
    path = Path(raw)
    if not path.is_absolute():
        raise ManifestError(f"project {project_id}: local_path must be absolute")
    parts = path.parts
    if ".." in parts or path == path.parent:
        raise ManifestError(f"project {project_id}: unsafe local_path")
    if not str(path).startswith("/") or len(path.parts) < 2:
        raise ManifestError(f"project {project_id}: unsafe local_path")
    return str(path)


def validate_manifest(manifest: Any) -> None:
    if not isinstance(manifest, dict):
        raise ManifestError("manifest must be a JSON object")
    if manifest.get("schema_version") != SCHEMA_VERSION or isinstance(
        manifest.get("schema_version"), bool
    ):
        raise ManifestError("manifest schema_version must be integer 1")
    projects = manifest.get("projects")
    if not isinstance(projects, list) or not projects:
        raise ManifestError("manifest projects must be a non-empty list")

    ids = []
    for index, project in enumerate(projects):
        if not isinstance(project, dict):
            raise ManifestError(f"projects[{index}] must be an object")
        project_id = project.get("id")
        if not isinstance(project_id, str) or not PROJECT_ID.match(project_id):
            raise ManifestError(f"projects[{index}] invalid or missing id")
        ids.append(project_id)
        if project.get("role") not in ("required", "extended"):
            raise ManifestError(f"project {project_id}: role must be required or extended")
        for field in ("name", "repository", "tag", "commit", "rationale"):
            if not isinstance(project.get(field), str) or not project[field].strip():
                raise ManifestError(f"project {project_id}: missing or invalid {field}")
        commit = project["commit"]
        if not isinstance(commit, str) or not HEX64.match(commit):
            raise ManifestError(
                f"project {project_id}: commit must be an exact 40-hex lowercase commit SHA"
            )
        if not project["repository"].startswith("https://"):
            raise ManifestError(
                f"project {project_id}: repository must be an https Git URL"
            )
        if "local_path" in project:
            project["local_path"] = _validate_local_path(project["local_path"], project_id)

    if len(set(ids)) != len(ids):
        duplicates = sorted({pid for pid in ids if ids.count(pid) > 1})
        raise ManifestError(f"duplicate project IDs: {duplicates}")
    for required in REQUIRED_IDS:
        if required not in ids:
            raise ManifestError(f"missing required project: {required}")

    profiles = manifest.get("profiles", {"core": ["required"], "full": ["required", "extended"]})
    if not isinstance(profiles, dict):
        raise ManifestError("profiles must be an object")
    for name in ("core", "full"):
        roles = profiles.get(name)
        if not isinstance(roles, list) or not roles:
            raise ManifestError(f"profile {name} must list roles")

    runtimes = manifest.get("runtimes")
    if runtimes is not None:
        if not isinstance(runtimes, list) or not runtimes:
            raise ManifestError("runtimes must be a non-empty list when present")
        seen = set()
        for runtime in runtimes:
            if not isinstance(runtime, dict):
                raise ManifestError("runtime entries must be objects")
            rid = runtime.get("id")
            if not isinstance(rid, str) or not rid or rid in seen:
                raise ManifestError("runtime ids must be unique non-empty strings")
            seen.add(rid)
            if not isinstance(runtime.get("elixir"), str) or not re.match(
                r"^\d+\.\d+\.\d+$", runtime["elixir"]
            ):
                raise ManifestError(f"runtime {rid}: invalid elixir version")
            if not isinstance(runtime.get("otp"), str) or not runtime["otp"]:
                raise ManifestError(f"runtime {rid}: invalid otp version")


def load_manifest(path: Path) -> Dict[str, Any]:
    try:
        data = json.loads(Path(path).read_text(encoding="utf-8"))
    except FileNotFoundError as exc:
        raise ManifestError(f"manifest not found: {path}") from exc
    except json.JSONDecodeError as exc:
        raise ManifestError(f"invalid manifest JSON: {exc}") from exc
    validate_manifest(data)
    return data


def select_targets(manifest: Dict[str, Any], profile: str) -> List[Dict[str, Any]]:
    if profile == "smoke":
        targets = [
            copy.deepcopy(p) for p in manifest["projects"] if p["id"] == SMOKE_TARGET_ID
        ]
        if len(targets) != 1:
            raise ManifestError(f"smoke profile requires exactly one {SMOKE_TARGET_ID} project")
        return targets
    profiles = manifest.get("profiles", {"core": ["required"], "full": ["required", "extended"]})
    if profile not in profiles:
        raise ManifestError(f"unknown profile: {profile}")
    roles = set(profiles[profile])
    targets = [copy.deepcopy(p) for p in manifest["projects"] if p["role"] in roles]
    present = {p["id"] for p in targets}
    for required in REQUIRED_IDS:
        if required not in present and profile in ("core", "full"):
            raise ManifestError(f"profile {profile} is missing required project: {required}")
    return targets


def validate_output_location(manifest: Dict[str, Any], out_dir: Path) -> Path:
    out_resolved = Path(out_dir).resolve()
    for project in manifest["projects"]:
        local_path = project.get("local_path")
        if not local_path:
            continue
        target_resolved = Path(local_path).resolve()
        if out_resolved == target_resolved or target_resolved in out_resolved.parents:
            raise ManifestError(
                f"output directory {out_resolved} must not be inside target checkout {target_resolved}"
            )
    return out_resolved


def build_plan(
    manifest: Dict[str, Any],
    profile: str,
    repetitions: int,
    out_dir: Path,
) -> Dict[str, Any]:
    if not _is_int(repetitions) or repetitions < 1:
        raise ManifestError("repetitions must be a positive integer")
    out_resolved = validate_output_location(manifest, out_dir)
    targets = select_targets(manifest, profile)
    seeds = [SEED_BASE + i for i in range(repetitions)]
    return {
        "schema_version": SCHEMA_VERSION,
        "dry_run": True,
        "profile": profile,
        "repetitions": repetitions,
        "seeds": seeds,
        "out_dir": str(out_resolved),
        "herring_repo": str(REPO_ROOT),
        "targets": [
            {
                "id": target["id"],
                "name": target["name"],
                "role": target["role"],
                "repository": target["repository"],
                "tag": target["tag"],
                "commit": target["commit"],
                "local_path": target.get("local_path"),
                "modes": list(MODES),
                "repetitions": repetitions,
                "seeds": seeds,
                "limitations": [],
            }
            for target in targets
        ],
    }


def sanitized_env(work_root: Path, base_env: Optional[Dict[str, str]] = None) -> Dict[str, str]:
    base = base_env if base_env is not None else os.environ
    path = base.get("PATH", os.defpath)
    home = work_root / "home"
    mix_home = work_root / "mix_home"
    hex_home = work_root / "hex_home"
    tmp = work_root / "tmp"
    for directory in (home, mix_home, hex_home, tmp):
        directory.mkdir(parents=True, exist_ok=True)
    return {
        "PATH": path,
        "HOME": str(home),
        "MIX_HOME": str(mix_home),
        "HEX_HOME": str(hex_home),
        "TMPDIR": str(tmp),
        "LANG": "C.UTF-8",
        "LC_ALL": "C.UTF-8",
        "MIX_ENV": "test",
        "GIT_TERMINAL_PROMPT": "0",
        "GIT_CONFIG_NOSYSTEM": "1",
    }


def _simple_capture(cmd: List[str], env: Dict[str, str], cwd: Optional[Path] = None, timeout: float = 60.0) -> Tuple[int, str, str]:
    proc = subprocess.run(
        cmd,
        cwd=str(cwd) if cwd else None,
        env=env,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        errors="replace",
        timeout=timeout,
    )
    return proc.returncode, proc.stdout, proc.stderr


def detect_runtime(env: Dict[str, str], manifest: Optional[Dict[str, Any]] = None) -> Dict[str, Any]:
    code, out, err = _simple_capture(["elixir", "--version"], env)
    if code != 0:
        raise RunnerError(f"elixir --version failed: {err.strip()}")
    elixir = re.search(r"Elixir\s+(\d+\.\d+\.\d+)", out)
    otp_release = re.search(r"Erlang/OTP\s+(\d+)", out)
    erts = re.search(r"erts-([0-9.]+)", out)
    code2, out2, err2 = _simple_capture(
        ["erl", "-noshell", "-eval", 'io:format("~s~n", [code:root_dir()]), halt().'], env
    )
    if code2 != 0:
        raise RunnerError(f"erl root detection failed: {err2.strip()}")
    otp_root = out2.strip().splitlines()[-1] if out2.strip() else ""
    detected = {
        "elixir": elixir.group(1) if elixir else None,
        "otp_release": otp_release.group(1) if otp_release else None,
        "erts": erts.group(1) if erts else None,
        "otp_root": otp_root,
        "elixir_path": shutil.which("elixir", path=env.get("PATH")),
        "erl_path": shutil.which("erl", path=env.get("PATH")),
        "platform": platform.platform(),
        "machine": platform.machine(),
        "python": platform.python_version(),
    }
    if not detected["elixir"] or not detected["otp_release"]:
        raise RunnerError(f"could not parse runtime versions from: {out!r}")

    runtimes = manifest.get("runtimes") if manifest else None
    if runtimes:
        matches = [
            item
            for item in runtimes
            if item.get("elixir") == detected["elixir"]
            and str(item.get("otp_release", str(item.get("otp", "")).split(".")[0]))
            == detected["otp_release"]
        ]
        if not matches:
            raise RunnerError(
                f"runtime mismatch: detected Elixir {detected['elixir']} OTP {detected['otp_release']} "
                f"is not pinned in manifest"
            )
        pin = matches[0]
        detected["manifest_runtime_id"] = pin["id"]
        otp_pin = str(pin.get("otp"))
        root = Path(otp_root)
        if not root.is_absolute():
            raise RunnerError(f"invalid erl root for OTP_VERSION: {otp_root!r}")
        version_file = root / "releases" / detected["otp_release"] / "OTP_VERSION"
        try:
            otp_version = version_file.read_text(encoding="ascii").strip()
        except (OSError, UnicodeError) as exc:
            raise RunnerError(f"could not read installed OTP_VERSION at {version_file}: {exc}") from exc
        if otp_version != otp_pin:
            raise RunnerError(
                f"OTP patch mismatch: manifest pins {otp_pin} but installed OTP_VERSION is {otp_version!r}"
            )
        detected["otp_version"] = otp_version
        detected["otp_pin_verified"] = otp_pin
    return detected


def _progress(message: str) -> None:
    print(f"[hering-bench] {message}", file=sys.stderr, flush=True)


def run_process(
    cmd: List[str],
    cwd: Path,
    env: Dict[str, str],
    timeout: float,
    stdout_path: Path,
    stderr_path: Path,
) -> Dict[str, Any]:
    """Run a command in its own session, capture logs and per-child rusage."""
    _progress(f"START {stdout_path} (timeout={timeout:g}s)")
    stdout_path.parent.mkdir(parents=True, exist_ok=True)
    stderr_path.parent.mkdir(parents=True, exist_ok=True)
    started = time.monotonic()
    with stdout_path.open("wb") as out_handle, stderr_path.open("wb") as err_handle:
        pid = os.fork()
        if pid == 0:  # pragma: no cover - child branch
            try:
                os.chdir(cwd)
                os.setsid()
                os.dup2(out_handle.fileno(), 1)
                os.dup2(err_handle.fileno(), 2)
                devnull = os.open(os.devnull, os.O_RDONLY)
                os.dup2(devnull, 0)
                os.execvpe(cmd[0], cmd, env)
            except BaseException:
                os._exit(127)
        deadline = time.monotonic() + timeout
        next_progress = started + PROGRESS_INTERVAL_SECONDS
        timed_out = False
        while True:
            try:
                waited_pid, status, rusage = os.wait4(pid, os.WNOHANG)
            except ChildProcessError:
                waited_pid, status, rusage = pid, 1 << 8, None
                break
            if waited_pid == pid:
                break
            now = time.monotonic()
            if now > deadline:
                timed_out = True
                _progress(f"TIMEOUT {stdout_path} after {now - started:.1f}s; terminating process group")
                try:
                    os.killpg(pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
                try:
                    waited_pid, status, rusage = os.wait4(pid, 0)
                except ChildProcessError:
                    status = 9
                    rusage = None
                break
            if now >= next_progress:
                _progress(f"RUNNING {stdout_path} elapsed={now - started:.1f}s")
                next_progress = now + PROGRESS_INTERVAL_SECONDS
            time.sleep(0.05)
    duration = time.monotonic() - started
    if os.WIFEXITED(status):
        exit_code = os.WEXITSTATUS(status)
    elif os.WIFSIGNALED(status):
        exit_code = -os.WTERMSIG(status)
    else:
        exit_code = -1
    _progress(f"DONE {stdout_path} elapsed={duration:.1f}s exit={exit_code} timed_out={timed_out}")
    rss_bytes = None
    if rusage is not None:
        # Linux ru_maxrss is in KiB.
        rss_bytes = int(rusage.ru_maxrss) * 1024
    return {
        "command": cmd,
        "cwd": str(cwd),
        "exit_code": exit_code,
        "timed_out": timed_out,
        "duration_seconds": duration,
        "peak_rss_bytes": rss_bytes,
        "peak_rss_method": "os.wait4 ru_maxrss (process and waited children)",
        "stdout_path": str(stdout_path),
        "stderr_path": str(stderr_path),
    }


def fingerprint_tree(root: Path, include_lock: bool = True) -> Dict[str, str]:
    result: Dict[str, str] = {}
    for current, dirs, files in os.walk(root):
        dirs[:] = sorted(d for d in dirs if d not in GENERATED_DIRS)
        for name in sorted(files):
            if not include_lock and name == "mix.lock":
                continue
            path = Path(current) / name
            if not path.is_file() or path.is_symlink():
                continue
            rel = path.relative_to(root).as_posix()
            result[rel] = _sha256_file(path)
    return result


def _sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def fingerprint_digest(fingerprint: Dict[str, str]) -> str:
    payload = json.dumps(fingerprint, sort_keys=True, separators=(",", ":")).encode()
    return hashlib.sha256(payload).hexdigest()


def _copy_tree(src: Path, dst: Path) -> None:
    shutil.copytree(src, dst, ignore=shutil.ignore_patterns(".git"), symlinks=True)


def make_overlay(project_dir: Path, hering_path: Path) -> Tuple[str, str]:
    source_path = project_dir / "mix.exs"
    source = source_path.read_text(encoding="utf-8")
    match = MODULE_RE.search(source)
    if not match:
        raise RunnerError(f"cannot find mix.exs module in {source_path}")
    transformed = MODULE_RE.sub("defmodule HeringBench.ConfigSource do", source, count=1)
    transformed = re.sub(
        r"^[ \t]*use\s+Mix\.Project[ \t]*(#.*)?\n",
        "",
        transformed,
        count=1,
        flags=re.MULTILINE,
    )
    overlay = transformed + (
        "\n\ndefmodule HeringBenchOverlay.MixProject do\n"
        "  use Mix.Project\n"
        "  def project do\n"
        "    config = HeringBench.ConfigSource.project()\n"
        "    deps = Keyword.get(config, :deps, [])\n"
        "    deps =\n"
        "      if Enum.any?(deps, fn dep -> match?({:hering, _}, dep) end) do\n"
        "        deps\n"
        "      else\n"
        "        deps ++ [{:hering, path: \"HERING_PATH\", runtime: false}]\n"
        "      end\n"
        "    Keyword.put(config, :deps, deps)\n"
        "  end\n"
        "  def application do\n"
        "    if function_exported?(HeringBench.ConfigSource, :application, 0),\n"
        "      do: HeringBench.ConfigSource.application(),\n"
        "      else: []\n"
        "  end\n"
        "end\n"
    ).replace("HERING_PATH", str(hering_path).replace("\\", "/"))
    unified = "".join(
        difflib.unified_diff(
            source.splitlines(keepends=True),
            overlay.splitlines(keepends=True),
            fromfile=f"{project_dir.name}/mix.exs",
            tofile="overlay_mix.exs",
        )
    )
    return overlay, unified


def parse_mix_lock(text: str) -> List[Dict[str, Any]]:
    deps = []
    pattern = re.compile(
        r'^\s*"([^"]+)"\s*:\s*\{:hex,\s*:([^,]+),\s*"([^"]+)",\s*"([0-9a-fA-F]+)"'
    )
    for line in text.splitlines():
        match = pattern.match(line)
        if match:
            deps.append(
                {
                    "name": match.group(1),
                    "package": match.group(2),
                    "version": match.group(3),
                    "checksum": match.group(4),
                }
            )
    return deps


def classify_execution(
    mode: str,
    *,
    exit_code: Optional[int],
    timed_out: bool = False,
    events: Optional[Dict[str, Any]] = None,
    report_validation: Optional[Dict[str, Any]] = None,
    native_export: Optional[Dict[str, Any]] = None,
    source_unchanged: bool = True,
    lock_unchanged: bool = True,
    timeout_stage: Optional[str] = None,
) -> str:
    """Classify a single mode execution. Only 'ok' is ever green."""
    if timed_out:
        return "timeout"
    if not source_unchanged or not lock_unchanged:
        return "invalid"
    if not isinstance(events, dict) or not isinstance(events.get("tests"), list):
        return "invalid"
    if mode == "baseline":
        return "baseline_failed" if exit_code != 0 else "ok"
    if mode == "native":
        if exit_code != 0:
            return "native_unavailable"
        if not isinstance(native_export, dict) or native_export.get("files") is None:
            return "native_unavailable"
        if native_export.get("errors"):
            return "invalid"
        return "ok"
    if mode == "hering":
        if exit_code != 0:
            return "hering_failed"
        if not isinstance(report_validation, dict) or not report_validation.get("valid"):
            return "invalid"
        return "ok"
    raise ValueError(f"unknown mode: {mode}")


def apply_parity(
    records: List[Dict[str, Any]],
) -> None:
    """Set test parity between modes of one repetition and flag mismatch."""
    by_mode = {record.get("mode"): record for record in records}
    events_by_mode = {}
    for mode in MODES:
        record = by_mode.get(mode)
        events = record.get("_events") if record else None
        if isinstance(events, dict) and isinstance(events.get("tests"), list):
            events_by_mode[mode] = {
                str(test["id"]): (test.get("state"), test.get("reason"))
                for test in events["tests"]
                if isinstance(test, dict) and "id" in test
            }
    baseline_record = by_mode.get("baseline")
    baseline_failed = bool(
        baseline_record and baseline_record.get("classification") == "baseline_failed"
    )
    baseline_events = events_by_mode.get("baseline")
    if baseline_events is None:
        for record in records:
            record["test_parity"] = "unknown"
            if baseline_failed and record.get("mode") != "baseline" and record.get("classification") in ("ok",):
                record["classification"] = "baseline_failed"
                record["status"] = "baseline_failed"
                record["classification_detail"] = "baseline failed in the same repetition"
        return
    for record in records:
        mode = record.get("mode")
        mode_events = events_by_mode.get(mode)
        if mode_events is None:
            record["test_parity"] = "unknown"
            continue
        equal = mode_events == baseline_events and (
            record.get("events_counts") == by_mode["baseline"].get("events_counts")
        )
        record["test_parity"] = "equal" if equal else "mismatch"
        if baseline_failed and record.get("mode") != "baseline" and record.get("classification") in ("ok",):
            record["classification"] = "baseline_failed"
            record["status"] = "baseline_failed"
            record["classification_detail"] = "baseline failed in the same repetition"
        elif not equal and record.get("classification") in ("ok",):
            record["classification"] = "fidelity_mismatch"
            record["status"] = "fidelity_mismatch"
            record["classification_detail"] = "test identities/outcomes differ from baseline"


def mark_repeated_disagreement(records: List[Dict[str, Any]]) -> None:
    """Mark modes whose repetitions disagree on test outcomes or classification."""
    by_mode: Dict[str, List[Dict[str, Any]]] = {}
    for record in records:
        by_mode.setdefault(str(record.get("mode")), []).append(record)
    for mode, mode_records in by_mode.items():
        if len(mode_records) < 2:
            continue
        signatures = set()
        classifications = set()
        for record in mode_records:
            events = record.get("_events")
            if isinstance(events, dict) and isinstance(events.get("tests"), list):
                signature = tuple(
                    sorted(
                        (str(t.get("id")), str(t.get("state")))
                        for t in events["tests"]
                        if isinstance(t, dict)
                    )
                )
                signatures.add(signature)
            classifications.add(str(record.get("classification")))
        if len(signatures) > 1 or len(classifications) > 1:
            for record in mode_records:
                record["initial_classification"] = record.get("classification")
                record["classification"] = "flaky"
                record["status"] = "flaky"
                record["classification_detail"] = (
                    "repeated runs disagreed on test outcomes or classification"
                )
                record["repetition_disagreement"] = True


def _raw_dir(out_dir: Path, target_id: str, runtime_id: str, mode: str, repetition: int, suffix: str = "") -> Path:
    return out_dir / "runs" / target_id / runtime_id / mode / f"rep-{repetition}{suffix}"


def _write_json(path: Path, data: Any) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(data, indent=2, sort_keys=True) + "\n", encoding="utf-8")


def _read_events(path: Path) -> Optional[Dict[str, Any]]:
    if not path.is_file():
        return None
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        return None


def _event_signature(events: Optional[Dict[str, Any]]) -> Optional[Dict[str, Any]]:
    if not isinstance(events, dict):
        return None
    tests = events.get("tests")
    if not isinstance(tests, list):
        return None
    return {
        "counts": events.get("counts", {}),
        "tests": sorted(
            (str(t.get("id")), str(t.get("state")))
            for t in tests
            if isinstance(t, dict)
        ),
    }


class TargetContext:
    def __init__(
        self,
        target: Dict[str, Any],
        work_root: Path,
        out_dir: Path,
        env: Dict[str, str],
        timeout: float,
        runtime_id: str,
    ):
        self.target = target
        self.work_root = work_root
        self.out_dir = out_dir
        self.env = env
        self.timeout = timeout
        self.runtime_id = runtime_id
        self.template: Optional[Path] = None
        self.overlay: Optional[Path] = None
        self.original_fingerprint: Dict[str, str] = {}
        self.frozen_lock_sha256: Optional[str] = None
        self.lock_original_present = False
        self.lock_original_sha256: Optional[str] = None
        self.resolved_dependencies: List[Dict[str, Any]] = []
        self.setup_logs: List[Dict[str, Any]] = []
        self.target_out: Path = out_dir / "targets" / target["id"]


def _log_setup(
    ctx: TargetContext,
    stage: str,
    cmd: List[str],
    cwd: Path,
    result: Dict[str, Any],
) -> None:
    ctx.setup_logs.append(
        {
            "stage": stage,
            "command": cmd,
            "cwd": str(cwd),
            "exit_code": result["exit_code"],
            "timed_out": result["timed_out"],
            "duration_seconds": result["duration_seconds"],
            "stdout": result["stdout_path"],
            "stderr": result["stderr_path"],
        }
    )


def _run_logged(
    ctx: TargetContext,
    stage: str,
    cmd: List[str],
    cwd: Path,
    env: Optional[Dict[str, str]] = None,
    timeout: Optional[float] = None,
) -> Dict[str, Any]:
    log_dir = ctx.target_out / "setup_logs"
    result = run_process(
        cmd,
        cwd,
        env or ctx.env,
        timeout or ctx.timeout,
        log_dir / f"{stage}.stdout.log",
        log_dir / f"{stage}.stderr.log",
    )
    _log_setup(ctx, stage, cmd, cwd, result)
    return result


def prepare_target(ctx: TargetContext) -> None:
    target = ctx.target
    source_dir = ctx.work_root / "sources" / target["id"]
    if target.get("local_path"):
        if not Path(target["local_path"]).is_dir():
            raise RunnerError(f"local_path does not exist: {target['local_path']}")
        source_dir.parent.mkdir(parents=True, exist_ok=True)
        res = _run_logged(
            ctx,
            "clone_local",
            ["git", "clone", "--no-hardlinks", target["local_path"], str(source_dir)],
            ctx.work_root,
        )
        if res["exit_code"] != 0 or res["timed_out"]:
            raise RunnerError("local clone failed")
        res = _run_logged(
            ctx,
            "checkout",
            ["git", "-C", str(source_dir), "checkout", "--detach", target["commit"]],
            ctx.work_root,
        )
        if res["exit_code"] != 0:
            raise RunnerError("local checkout of pinned commit failed")
    else:
        source_dir.mkdir(parents=True, exist_ok=True)
        commands = [
            ("git_init", ["git", "init", "-q"]),
            ("git_remote", ["git", "remote", "add", "origin", target["repository"]]),
            ("git_fetch", ["git", "fetch", "-q", "--depth", "1", "origin", target["commit"]]),
            ("git_checkout", ["git", "checkout", "-q", "--detach", "FETCH_HEAD"]),
        ]
        for stage, cmd in commands:
            res = _run_logged(ctx, stage, cmd, source_dir)
            if res["exit_code"] != 0 or res["timed_out"]:
                raise RunnerError(
                    f"{stage} failed with exit {res['exit_code']} (see {res['stderr_path']})"
                )
    rev = _run_logged(ctx, "rev_parse", ["git", "rev-parse", "HEAD"], source_dir)
    head = Path(rev["stdout_path"]).read_text(encoding="utf-8", errors="replace").strip()
    if head != target["commit"]:
        raise RunnerError(
            f"head mismatch for {target['id']}: expected {target['commit']} got {head!r}"
        )

    ctx.original_fingerprint = fingerprint_tree(source_dir, include_lock=True)
    lock_path_original = source_dir / "mix.lock"
    ctx.lock_original_present = lock_path_original.is_file()
    ctx.lock_original_sha256 = (
        _sha256_file(lock_path_original) if ctx.lock_original_present else None
    )

    template = ctx.work_root / "templates" / target["id"]
    _copy_tree(source_dir, template)
    ctx.template = template

    overlay_text, overlay_diff = make_overlay(template, REPO_ROOT)
    overlay_dir = ctx.work_root / "overlays"
    overlay_dir.mkdir(parents=True, exist_ok=True)
    overlay_path = overlay_dir / f"{target['id']}.exs"
    overlay_path.write_text(overlay_text, encoding="utf-8")
    ctx.overlay = overlay_path
    ctx.target_out.mkdir(parents=True, exist_ok=True)
    (ctx.target_out / "overlay.exs").write_text(overlay_text, encoding="utf-8")
    (ctx.target_out / "overlay.diff").write_text(overlay_diff, encoding="utf-8")

    env = dict(ctx.env)
    env["MIX_EXS"] = str(overlay_path)
    env["MIX_ENV"] = "test"

    res = _run_logged(ctx, "mix_deps_get", ["mix", "deps.get"], template, env=env)
    if res["exit_code"] != 0 or res["timed_out"]:
        raise RunnerError(f"mix deps.get failed with exit {res['exit_code']}")

    lock_path = template / "mix.lock"
    if lock_path.is_file():
        ctx.frozen_lock_sha256 = _sha256_file(lock_path)
        ctx.resolved_dependencies = parse_mix_lock(lock_path.read_text(encoding="utf-8"))
        shutil.copyfile(lock_path, ctx.target_out / "mix.lock")
    else:
        ctx.frozen_lock_sha256 = None

    res = _run_logged(ctx, "mix_deps_compile", ["mix", "deps.compile"], template, env=env)
    if res["exit_code"] != 0 or res["timed_out"]:
        raise RunnerError(f"mix deps.compile failed with exit {res['exit_code']}")

    after_fp = fingerprint_tree(template, include_lock=False)
    before_fp_no_lock = _without_lockfiles(ctx.original_fingerprint)
    if after_fp != before_fp_no_lock:
        changed = sorted(
            key
            for key in set(after_fp) | set(before_fp_no_lock)
            if after_fp.get(key) != before_fp_no_lock.get(key)
        )
        raise RunnerError(
            f"source files changed during target preparation: {changed[:20]}"
        )
    if ctx.frozen_lock_sha256 and ctx.lock_original_present and ctx.frozen_lock_sha256 != ctx.lock_original_sha256:
        ctx.setup_logs.append(
            {
                "stage": "lockfile_resolution",
                "note": "mix.lock changed during deps.get; frozen lock is shared across all modes",
                "original_sha256": ctx.lock_original_sha256,
                "frozen_sha256": ctx.frozen_lock_sha256,
            }
        )


def _without_lockfiles(fingerprint: Dict[str, str]) -> Dict[str, str]:
    return {
        key: value
        for key, value in fingerprint.items()
        if Path(key).name != "mix.lock"
    }


def _mode_tree_check(ctx: TargetContext, case_dir: Path) -> Dict[str, Any]:
    current = fingerprint_tree(case_dir, include_lock=False)
    expected = _without_lockfiles(ctx.original_fingerprint)
    sources_ok = current == expected
    lock_file = case_dir / "mix.lock"
    if ctx.frozen_lock_sha256 is None:
        lock_ok = not lock_file.exists()
    else:
        lock_ok = lock_file.is_file() and _sha256_file(lock_file) == ctx.frozen_lock_sha256
    return {"source_unchanged": sources_ok, "lock_unchanged": lock_ok}


def _mode_command(ctx: TargetContext, mode: str, seed: int) -> List[str]:
    base = [
        "elixir",
        "-r",
        str(COLLECT_EXS),
        "-S",
        "mix",
    ]
    formatter = ["--formatter", "HeringBench.Collector", "--seed", str(seed)]
    if mode == "baseline":
        return base + ["test", *formatter]
    if mode == "native":
        return base + ["test", "--cover", "--export-coverage", "bench_native", *formatter]
    if mode == "hering":
        return base + ["hering", *formatter]
    raise ValueError(mode)


def run_case(target: Dict[str, Any], mode: str, seed: int, workdir: Path) -> Dict[str, Any]:
    """Public interface wrapper.

    `target` must carry the prepared benchmark context in `_context`; the
    runner's internal path calls `execute_case` directly.
    """
    ctx = target.get("_context") if isinstance(target, dict) else None
    if not isinstance(ctx, TargetContext):
        raise RunnerError("run_case requires a prepared target context")
    return execute_case(ctx, mode, seed, workdir)


def execute_case(ctx: TargetContext, mode: str, seed: int, workdir: Path) -> Dict[str, Any]:
    """Run one mode case in a fresh copy of the prepared target template."""
    target_id = ctx.target["id"]
    target = ctx.target
    raw_dir = ctx.out_dir / "runs" / target_id / ctx.runtime_id / mode / f"seed-{seed}"
    raw_dir.mkdir(parents=True, exist_ok=True)
    record: Dict[str, Any] = {
        "target": target_id,
        "runtime": ctx.runtime_id,
        "mode": mode,
        "repetition": seed - SEED_BASE,
        "seed": seed,
        "status": "invalid",
        "classification": "invalid",
        "raw_dir": str(raw_dir),
        "command": None,
        "exit_code": None,
        "timed_out": False,
        "timeout_stage": None,
        "duration_seconds": None,
        "setup_seconds": 0.0,
        "peak_rss_bytes": None,
        "peak_rss_method": "os.wait4 ru_maxrss (process and waited children)",
        "rss_missing_reason": None,
        "report_valid": None,
        "test_parity": "unknown",
        "events_counts": None,
        "events_summary": None,
        "coverage": None,
        "native_comparison": None,
        "full_line_parity": None,
        "_events": None,
    }
    case_dir = workdir
    if case_dir.exists():
        shutil.rmtree(case_dir)
    try:
        _copy_tree(ctx.template, case_dir)
    except Exception as exc:  # pragma: no cover - defensive
        record["classification"] = "setup_failed"
        record["status"] = "setup_failed"
        record["detail"] = repr(exc)
        return record

    env = dict(ctx.env)
    env["MIX_EXS"] = str(ctx.overlay)
    env["MIX_ENV"] = "test"
    env["HERING_BENCH_EVENTS"] = str(raw_dir / "events.json")

    # Consistent warm compile before the timed run; setup/compile recorded separately.
    setup_start = time.monotonic()
    compile_log = run_process(
        ["mix", "compile"],
        case_dir,
        env,
        ctx.timeout,
        raw_dir / "warm_compile.stdout.log",
        raw_dir / "warm_compile.stderr.log",
    )
    record["setup_seconds"] = time.monotonic() - setup_start
    _write_json(raw_dir / "warm_compile.json", compile_log)
    if compile_log["timed_out"]:
        record["classification"] = "timeout"
        record["status"] = "timeout"
        record["timed_out"] = True
        record["timeout_stage"] = "warm_compile"
        record["command"] = compile_log["command"]
        record["exit_code"] = compile_log["exit_code"]
        record["duration_seconds"] = compile_log["duration_seconds"]
        return record
    if compile_log["exit_code"] != 0:
        record["classification"] = "setup_failed"
        record["status"] = "setup_failed"
        record["command"] = compile_log["command"]
        record["exit_code"] = compile_log["exit_code"]
        record["detail"] = "warm compile failed"
        return record

    cmd = _mode_command(ctx, mode, seed)
    record["command"] = cmd
    result = run_process(
        cmd,
        case_dir,
        env,
        ctx.timeout,
        raw_dir / "stdout.log",
        raw_dir / "stderr.log",
    )
    record["exit_code"] = result["exit_code"]
    record["timed_out"] = result["timed_out"]
    record["duration_seconds"] = result["duration_seconds"]
    record["peak_rss_bytes"] = result["peak_rss_bytes"]
    record["peak_rss_method"] = result["peak_rss_method"]
    record["timeout_stage"] = "test" if result["timed_out"] else None
    if result["peak_rss_bytes"] is None:
        record["rss_missing_reason"] = "rusage unavailable"

    check = _mode_tree_check(ctx, case_dir)
    if not check["source_unchanged"]:
        record["source_unchanged"] = False
    if not check["lock_unchanged"]:
        record["lock_unchanged"] = False

    events = _read_events(raw_dir / "events.json")
    record["_events"] = events
    if isinstance(events, dict):
        record["events_counts"] = events.get("counts")
        record["events_summary"] = {
            "tests": len(events.get("tests", [])) if isinstance(events.get("tests"), list) else None,
            "counts": events.get("counts"),
            "suite_finished": events.get("suite_finished"),
        }
        (raw_dir / "events_summary.json").write_text(
            json.dumps(record["events_summary"], sort_keys=True) + "\n", encoding="utf-8"
        )

    native_export = None
    report_validation = None
    if mode == "native" and not result["timed_out"] and result["exit_code"] == 0:
        coverdata = case_dir / "cover" / "bench_native.coverdata"
        native_json = raw_dir / "native_line_hits.json"
        if coverdata.is_file():
            native_export_log = run_process(
                ["elixir", str(EXPORT_NATIVE), str(coverdata), str(native_json), str(case_dir)],
                case_dir,
                env,
                min(ctx.timeout, 120),
                raw_dir / "native_export.stdout.log",
                raw_dir / "native_export.stderr.log",
            )
            _write_json(raw_dir / "native_export.json", native_export_log)
            record["native_export_seconds"] = native_export_log["duration_seconds"]
            if native_export_log["timed_out"]:
                record["timed_out"] = True
                record["timeout_stage"] = "native_export"
            elif native_export_log["exit_code"] == 0 and native_json.is_file():
                try:
                    native_export = json.loads(native_json.read_text(encoding="utf-8"))
                except json.JSONDecodeError:
                    native_export = None
        if native_export is None:
            native_export = {"files": None, "unavailable_reason": "native raw line identities unavailable"}
    if native_export is not None and mode == "native":
        record["native_line_files"] = len(native_export.get("files") or {})
        record["native_export_available"] = native_export.get("files") is not None

    hering_report = None
    if mode == "hering" and not result["timed_out"]:
        report_path = case_dir / "cover" / "hering.json"
        if report_path.is_file():
            try:
                hering_report = json.loads(report_path.read_text(encoding="utf-8"))
                _write_json(raw_dir / "hering_report.json", hering_report)
            except (OSError, json.JSONDecodeError):
                hering_report = None
        if hering_report is None:
            report_validation = {
                "valid": False,
                "errors": ["hering report missing or invalid JSON"],
            }
        else:
            report_validation = compare_mod.validate_hering_report(hering_report, case_dir)
        _write_json(raw_dir / "report_validation.json", report_validation)
        record["report_valid"] = bool(report_validation.get("valid"))
        if report_validation.get("valid"):
            record["coverage"] = {
                "metrics": report_validation["metrics"],
                "summary": hering_report.get("summary"),
                "completeness": report_validation["completeness"],
                "completeness_reasons": report_validation["completeness_reasons"],
                "unsupported": report_validation["unsupported"],
                "excluded": report_validation["excluded"],
                "files": [
                    {
                        "path": path,
                        "sha256": info["sha256"],
                        "matches_source": info["matches_source"],
                    }
                    for path, info in sorted(report_validation["files"].items())
                ],
                "external_macro_risk": report_validation["external_macro_risk"],
            }
    if mode == "native" and native_export is not None:
        record["native_export_tool"] = native_export.get("tool")
        record["native_export_errors"] = native_export.get("errors")

    classification = classify_execution(
        mode,
        exit_code=result["exit_code"],
        timed_out=record["timed_out"],
        events=events,
        report_validation=report_validation,
        native_export=native_export,
        source_unchanged=check["source_unchanged"],
        lock_unchanged=check["lock_unchanged"],
        timeout_stage=record.get("timeout_stage"),
    )
    record["classification"] = classification
    record["status"] = classification

    # Attach native line comparison against this repetition's Hering report if
    # available; otherwise leave unavoidable absence explicit on the run.
    record["_native_export"] = native_export
    record["_hering_report"] = hering_report

    _write_json(raw_dir / "meta.json", {k: v for k, v in record.items() if not k.startswith("_")})
    return record


def _attach_native_comparisons(records: List[Dict[str, Any]], ctx: TargetContext) -> None:
    hering = next((r for r in records if r.get("mode") == "hering"), None)
    native = next((r for r in records if r.get("mode") == "native"), None)
    if native is None:
        return
    native_export = native.get("_native_export")
    hering_report = hering.get("_hering_report") if hering else None
    if isinstance(native_export, dict) and isinstance(hering_report, dict):
        comparison = compare_mod.compare_lines(native_export, hering_report)
    else:
        native_lookup = native_export if isinstance(native_export, dict) else {
            "files": None,
            "unavailable_reason": "native export unavailable",
        }
        comparison = compare_mod.compare_lines(native_lookup, hering_report or {})
    native["native_comparison"] = comparison
    raw_dir = Path(native["raw_dir"])
    _write_json(raw_dir / "native_comparison.json", comparison)

    if hering is not None:
        pair_parities = {native.get("test_parity"), hering.get("test_parity")}
        if "mismatch" in pair_parities:
            test_parity = "mismatch"
        elif pair_parities == {"equal"}:
            test_parity = "equal"
        else:
            test_parity = "unknown"
        oracle_lookup = (
            native_export
            if isinstance(native_export, dict)
            else {"files": None, "unavailable_reason": "native export unavailable"}
        )
        full_parity = compare_mod.full_line_parity(
            oracle_lookup,
            hering_report if isinstance(hering_report, dict) else {},
            test_parity=test_parity,
        )
        native["full_line_parity"] = full_parity
        hering["full_line_parity"] = full_parity
        _write_json(raw_dir / "full_line_parity.json", full_parity)
        _write_json(Path(hering["raw_dir"]) / "full_line_parity.json", full_parity)


def _strip_internal(record: Dict[str, Any]) -> Dict[str, Any]:
    return {k: v for k, v in record.items() if not k.startswith("_")}


def _target_failed_records(
    ctx: TargetContext, repetitions: int, stage: str, detail: str
) -> List[Dict[str, Any]]:
    records = []
    for rep in range(repetitions):
        seed = SEED_BASE + rep
        for mode in MODES:
            record = {
                "target": ctx.target["id"],
                "runtime": ctx.runtime_id,
                "mode": mode,
                "repetition": rep,
                "seed": seed,
                "status": "setup_failed",
                "classification": "setup_failed",
                "raw_dir": str(_raw_dir(ctx.out_dir, ctx.target["id"], ctx.runtime_id, mode, rep)),
                "command": None,
                "exit_code": None,
                "timed_out": False,
                "timeout_stage": None,
                "duration_seconds": None,
                "setup_seconds": None,
                "peak_rss_bytes": None,
                "peak_rss_method": "os.wait4 ru_maxrss (process and waited children)",
                "rss_missing_reason": "setup failed before measurement",
                "report_valid": None,
                "test_parity": "unknown",
                "events_counts": None,
                "events_summary": None,
                "coverage": None,
                "native_comparison": None,
                "full_line_parity": None,
                "detail": detail,
                "setup_stage": stage,
            }
            records.append(record)
    return records


def _hering_pins() -> Dict[str, Any]:
    info: Dict[str, Any] = {"path": str(REPO_ROOT)}
    try:
        code, out, _ = _simple_capture(["git", "-C", str(REPO_ROOT), "rev-parse", "HEAD"], os.environ)
        info["sha"] = out.strip() if code == 0 else None
        code2, out2, _ = _simple_capture(
            ["git", "-C", str(REPO_ROOT), "status", "--porcelain"], os.environ
        )
        info["dirty"] = bool(out2.strip()) if code2 == 0 else None
    except Exception:
        info["sha"] = None
        info["dirty"] = None
    return info


def _install_hex(ctx_env: Dict[str, str], out_dir: Path, timeout: float) -> None:
    for stage, cmd in (
        ("hex", ["mix", "local.hex", "--force"]),
        ("rebar", ["mix", "local.rebar", "--force"]),
    ):
        result = run_process(
            cmd,
            Path(ctx_env.get("HOME", tempfile.gettempdir())),
            ctx_env,
            timeout,
            out_dir / "setup_logs" / f"{stage}.stdout.log",
            out_dir / "setup_logs" / f"{stage}.stderr.log",
        )
        if result["exit_code"] != 0 or result["timed_out"]:
            raise RunnerError(f"mix local.{stage} failed: see {result['stderr_path']}")


def run_benchmark(
    manifest_path: Path,
    profile: str,
    out_dir: Path,
    repetitions: int,
    timeout: float = 900.0,
    dry_run: bool = False,
    keep_workdir: bool = False,
) -> int:
    manifest = load_manifest(manifest_path)
    plan = build_plan(manifest, profile, repetitions, out_dir)
    if dry_run:
        print(json.dumps(plan, indent=2, sort_keys=True))
        return 0

    started = time.monotonic()
    out_dir = Path(plan["out_dir"])
    total_cases = len(plan["targets"]) * repetitions * len(MODES)
    _progress(f"profile={profile} targets={len(plan['targets'])} repetitions={repetitions} cases={total_cases} out={out_dir}")
    out_dir.mkdir(parents=True, exist_ok=True)
    _write_json(out_dir / "manifest.copy.json", manifest)

    work_root = Path(tempfile.mkdtemp(prefix="hering-bench-"))
    env = sanitized_env(work_root)
    try:
        _progress("Detecting Elixir/OTP runtime")
        runtime = detect_runtime(env, manifest)
        _progress(f"Runtime: Elixir {runtime['elixir']} / OTP {runtime['otp_release']}")
        _write_json(out_dir / "runtime.json", runtime)
        _install_hex(env, out_dir, timeout)
        hering_pins = _hering_pins()
        if hering_pins.get("sha") is None:
            raise RunnerError("cannot determine Hering repository SHA")
        if hering_pins.get("dirty"):
            raise RunnerError("Hering repository working tree is dirty; commit before measuring")
        _write_json(out_dir / "pins.json", hering_pins)

        runtime_id = runtime.get("manifest_runtime_id") or (
            f"elixir-{runtime['elixir']}-otp-{runtime['otp_release']}"
        )
        targets = select_targets(manifest, profile)
        all_records: List[Dict[str, Any]] = []

        for target_index, target in enumerate(targets):
            _progress(f"Target {target_index + 1}/{len(targets)}: {target['id']} (preparing)")
            ctx = TargetContext(
                target=target,
                work_root=work_root,
                out_dir=out_dir,
                env=env,
                timeout=timeout,
                runtime_id=runtime_id,
            )
            try:
                prepare_target(ctx)
            except Exception as exc:
                detail = f"{type(exc).__name__}: {exc}"
                _progress(f"Target setup failed: {target['id']}: {detail}")
                _write_json(
                    ctx.target_out / "setup_failure.json",
                    {"error": detail, "traceback": traceback.format_exc(), "logs": ctx.setup_logs},
                )
                all_records.extend(
                    _target_failed_records(ctx, repetitions, "prepare_target", detail)
                )
                continue

            pinfo = {
                "target": target["id"],
                "commit": target["commit"],
                "tag": target["tag"],
                "repository": target["repository"],
                "source_fingerprint_sha256": fingerprint_digest(ctx.original_fingerprint),
                "source_files": len(ctx.original_fingerprint),
                "lockfile_original_present": ctx.lock_original_present,
                "lockfile_original_sha256": ctx.lock_original_sha256,
                "lockfile_frozen_sha256": ctx.frozen_lock_sha256,
                "resolved_dependencies": ctx.resolved_dependencies,
                "overlay_sha256": _sha256_file(ctx.target_out / "overlay.exs"),
                "setup_logs": ctx.setup_logs,
            }
            _write_json(ctx.target_out / "pins.json", pinfo)

            target_records: List[Dict[str, Any]] = []
            for rep in range(repetitions):
                seed = SEED_BASE + rep
                modes = list(MODES)
                rotation = (rep + target_index) % len(modes)
                modes = modes[rotation:] + modes[:rotation]
                rep_records = []
                for mode_index, mode in enumerate(modes):
                    case_number = (target_index * repetitions + rep) * len(MODES) + mode_index + 1
                    case_label = f"[{case_number}/{total_cases}] {target['id']} | {mode} | seed={seed}"
                    case_started = time.monotonic()
                    _progress(f"{case_label} preparing isolated copy")
                    case_dir = work_root / "runs" / target["id"] / f"rep-{rep}" / mode
                    try:
                        record = execute_case(ctx, mode, seed, case_dir)
                    except Exception as exc:  # pragma: no cover - defensive
                        record = {
                            "target": target["id"],
                            "runtime": runtime_id,
                            "mode": mode,
                            "repetition": rep,
                            "seed": seed,
                            "status": "invalid",
                            "classification": "invalid",
                            "detail": f"{type(exc).__name__}: {exc}",
                            "traceback": traceback.format_exc(),
                            "report_valid": None,
                            "test_parity": "unknown",
                            "raw_dir": str(
                                _raw_dir(out_dir, target["id"], runtime_id, mode, rep)
                            ),
                        }
                    finally:
                        if case_dir.exists():
                            shutil.rmtree(case_dir, ignore_errors=True)
                    _progress(f"{case_label} result={record['status']} elapsed={time.monotonic() - case_started:.1f}s")
                    rep_records.append(record)

                apply_parity(rep_records)
                _attach_native_comparisons(rep_records, ctx)
                target_records.extend(rep_records)

            mark_repeated_disagreement(target_records)
            for record in target_records:
                raw_dir = Path(record["raw_dir"])
                _write_json(raw_dir / "meta.json", _strip_internal(record))
                all_records.append(_strip_internal(record))

            # Free target template/source once all repetitions/modes are done.
            if ctx.template and ctx.template.exists():
                shutil.rmtree(ctx.template, ignore_errors=True)
            source_dir = work_root / "sources" / target["id"]
            if source_dir.exists():
                shutil.rmtree(source_dir, ignore_errors=True)

        summary = compare_mod.summarize(
            all_records, min_stability_repetitions=2 if profile == "smoke" else 1
        )
        summary.update(
            {
                "profile": profile,
                "repetitions": repetitions,
                "seeds": plan["seeds"],
                "runtime": runtime,
                "hering": hering_pins,
                "manifest": str(manifest_path),
                "runtimes_pinned": manifest.get("runtimes"),
                "host": {
                    "platform": platform.platform(),
                    "machine": platform.machine(),
                    "python": platform.python_version(),
                },
                "generated_at": datetime.now(timezone.utc).isoformat(),
                "timeout_seconds": timeout,
                "reproducibility": {
                    "command": " ".join(sys.argv),
                    "herring_repo": str(REPO_ROOT),
                    "out_dir": str(out_dir),
                    "manifest": str(manifest_path),
                },
            }
        )
        _write_json(out_dir / "summary.json", summary)
        print(f"benchmark summary written: {out_dir / 'summary.json'}", flush=True)
        return 0
    finally:
        if keep_workdir:
            print(f"work directory kept: {work_root}", file=sys.stderr, flush=True)
        else:
            shutil.rmtree(work_root, ignore_errors=True)
        _progress(f"Benchmark finished (wall time including cleanup: {time.monotonic() - started:.1f}s)")


def cli(argv: Optional[List[str]] = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--manifest", required=True, type=Path)
    parser.add_argument("--profile", choices=("smoke", "core", "full"), default="core")
    parser.add_argument("--out", required=True, type=Path)
    parser.add_argument("--repetitions", type=int, help="default: 1 for smoke, 3 otherwise")
    parser.add_argument("--timeout", type=float, help="per-command timeout; default: 120s for smoke, 900s otherwise")
    parser.add_argument("--dry-run", action="store_true")
    parser.add_argument("--keep-workdir", action="store_true")
    args = parser.parse_args(argv)
    repetitions = args.repetitions if args.repetitions is not None else (1 if args.profile == "smoke" else 3)
    timeout = args.timeout if args.timeout is not None else (120.0 if args.profile == "smoke" else 900.0)
    try:
        return run_benchmark(
            args.manifest,
            args.profile,
            args.out,
            repetitions,
            timeout=timeout,
            dry_run=args.dry_run,
            keep_workdir=args.keep_workdir,
        )
    except (ManifestError, RunnerError) as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(cli())
