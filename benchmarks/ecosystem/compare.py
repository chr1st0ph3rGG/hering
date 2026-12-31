"""Independent report validation and coverage comparison for Hering benchmarks.

Benchmark schema version 1 (separate from the canonical Hering report schema).
Python 3 standard library only.
"""

from __future__ import annotations

import hashlib
import re
import statistics
from pathlib import Path
from typing import Any, Dict, Iterable, List, Optional, Tuple

SCHEMA_VERSION = 1
METRICS = ("line", "statement", "function", "branch", "condition")
KINDS = set(METRICS)
HEX64 = re.compile(r"^[0-9a-f]{64}$")
SITE_KEYS = ("id", "file", "line", "column", "kind", "outcome", "hits")
LOCATION_KEYS = ("file", "line", "column", "kind", "reason")
FILE_KEYS = ("path", "sha256")
SUMMARY_KEYS = ("covered", "total", "percent")
OUT_OF_SCOPE_INDICATORS = re.compile(
    r"^\s*(use|require|import)\s+[A-Z(\[]|^\s*@(derive|before_compile|after_compile|on_definition)\b",
    re.MULTILINE,
)
INCOMPLETE_REASONS = {
    "missing_changed_source",
    "unsupported_in_changed_file",
    "excluded_in_changed_file",
    "ambiguous_decision_span",
    "unsupported_binary_diff",
}


def _is_int(value: Any) -> bool:
    return isinstance(value, int) and not isinstance(value, bool)


def _is_number(value: Any) -> bool:
    return isinstance(value, (int, float)) and not isinstance(value, bool)


def _safe_rel_path(path: Any) -> bool:
    if not isinstance(path, str) or not path:
        return False
    if path.startswith("/") or "\\" in path or re.match(r"^[A-Za-z]:", path):
        return False
    return all(part not in ("", ".", "..") for part in path.split("/"))


def _resolve_under(root: Path, rel: str) -> Optional[Path]:
    if not _safe_rel_path(rel):
        return None
    candidate = (root / rel).resolve()
    try:
        candidate.relative_to(root)
    except ValueError:
        return None
    return candidate


def _sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def _empty_summary() -> Dict[str, Dict[str, Any]]:
    return {metric: {"covered": 0, "total": 0, "percent": None} for metric in METRICS}


def _group_entries(entries: Iterable[Dict[str, Any]]) -> List[Dict[str, Any]]:
    grouped: Dict[Tuple[str, str], int] = {}
    for entry in entries:
        if isinstance(entry, dict):
            key = (str(entry.get("kind")), str(entry.get("reason")))
            grouped[key] = grouped.get(key, 0) + 1
    return [
        {"kind": kind, "reason": reason, "count": count}
        for (kind, reason), count in sorted(grouped.items())
    ]


def validate_hering_report(report: Dict[str, Any], source_root: Path) -> Dict[str, Any]:
    """Independently validate a canonical Hering report against source files.

    Returns a result dict with `valid`, `errors`, recomputed metrics, source
    hash checks, explicit unsupported/excluded summaries and a completeness
    classification (`complete`, `partial` or `unknown`). Completeness is
    separate from supported-site coverage ratios: explicit unsupported or
    excluded entries make the report partial, and unresolved external macro
    expansion indicators (`use`/`import`/`require`/module hooks) make it
    unknown even when the report itself lists no unsupported entries.
    """
    errors: List[str] = []
    root = Path(source_root).resolve()
    result: Dict[str, Any] = {
        "valid": False,
        "errors": errors,
        "metrics": _empty_summary(),
        "files": {},
        "unsupported": [],
        "excluded": [],
        "completeness": "unknown",
        "completeness_reasons": [],
        "external_macro_risk": [],
    }

    if not isinstance(report, dict):
        errors.append("report must be a JSON object")
        return result

    if not root.is_dir():
        errors.append(f"source root is not a directory: {root}")

    if report.get("schema_version") != 1 or isinstance(report.get("schema_version"), bool):
        errors.append("schema_version must be integer 1")

    for key in ("files", "sites", "unsupported", "excluded", "summary"):
        if key not in report:
            errors.append(f"missing top-level field: {key}")

    files = report.get("files")
    if not isinstance(files, list):
        errors.append("files must be a list")
        files = []

    file_map: Dict[str, Dict[str, Any]] = {}
    seen_paths = set()
    file_hashes: Dict[str, str] = {}
    for index, entry in enumerate(files):
        if not isinstance(entry, dict):
            errors.append(f"files[{index}] must be an object")
            continue
        missing = [k for k in FILE_KEYS if k not in entry]
        if missing:
            errors.append(f"files[{index}] missing keys: {missing}")
            continue
        path = entry["path"]
        sha = entry["sha256"]
        if not _safe_rel_path(path):
            errors.append(f"invalid file path: {path!r}")
            continue
        if path in seen_paths:
            errors.append(f"duplicate file path: {path}")
            continue
        seen_paths.add(path)
        sha_ok = isinstance(sha, str) and HEX64.match(sha) is not None
        if not sha_ok:
            errors.append(f"invalid sha256 for {path}")
        actual_path = _resolve_under(root, path)
        matches_source = False
        stale = True
        if actual_path is None or not actual_path.is_file():
            errors.append(f"missing source file: {path}")
        else:
            actual_sha = _sha256(actual_path)
            matches_source = sha_ok and actual_sha == sha
            stale = not matches_source
            if sha_ok and actual_sha != sha:
                errors.append(f"source hash mismatch for {path}: report={sha} actual={actual_sha}")
        file_hashes[path] = sha if isinstance(sha, str) else ""
        file_map[path] = {
            "sha256": sha,
            "matches_source": matches_source,
            "stale": stale,
        }

    result["files"] = file_map

    sites = report.get("sites")
    if not isinstance(sites, list):
        errors.append("sites must be a list")
        sites = []

    seen_ids: set = set()
    computed = {metric: {"covered": 0, "total": 0} for metric in METRICS}
    for index, site in enumerate(sites):
        if not isinstance(site, dict):
            errors.append(f"sites[{index}] must be an object")
            continue
        missing = [k for k in SITE_KEYS if k not in site]
        if missing:
            errors.append(f"sites[{index}] missing keys: {missing}")
            continue
        site_id = site["id"]
        if not isinstance(site_id, str) or not site_id:
            errors.append(f"sites[{index}] invalid id")
            continue
        if site_id in seen_ids:
            errors.append(f"duplicate site id: {site_id}")
            continue
        seen_ids.add(site_id)

        if site["file"] not in file_map:
            errors.append(f"site {site_id} references unknown file: {site['file']!r}")
        if not _is_int(site["line"]) or site["line"] <= 0:
            errors.append(f"site {site_id} invalid line: {site['line']!r}")
        if not _is_int(site["column"]) or site["column"] <= 0:
            errors.append(f"site {site_id} invalid column: {site['column']!r}")
        kind = site["kind"]
        if kind not in KINDS:
            errors.append(f"site {site_id} unknown kind: {kind!r}")
        outcome = site["outcome"]
        if outcome is not None and (not isinstance(outcome, str) or not outcome):
            errors.append(f"site {site_id} invalid outcome: {outcome!r}")
        hits = site["hits"]
        if not _is_int(hits) or hits < 0:
            errors.append(f"site {site_id} invalid hits: {hits!r}")
            hits = None

        if kind in KINDS and hits is not None:
            computed[kind]["total"] += 1
            if hits > 0:
                computed[kind]["covered"] += 1

    for kind in METRICS:
        entry = computed[kind]
        total = entry["total"]
        covered = entry["covered"]
        result["metrics"][kind] = {
            "covered": covered,
            "total": total,
            "percent": None if total == 0 else covered * 100.0 / total,
            "supported_site_ratio": None if total == 0 else covered / total,
        }

    for list_name in ("unsupported", "excluded"):
        entries = report.get(list_name)
        if not isinstance(entries, list):
            errors.append(f"{list_name} must be a list")
            entries = []
        for index, entry in enumerate(entries):
            if not isinstance(entry, dict):
                errors.append(f"{list_name}[{index}] must be an object")
                continue
            missing = [k for k in LOCATION_KEYS if k not in entry]
            if missing:
                errors.append(f"{list_name}[{index}] missing keys: {missing}")
                continue
            if entry["file"] not in file_map:
                errors.append(
                    f"{list_name}[{index}] references unknown file: {entry['file']!r}"
                )
            if not _is_int(entry["line"]) or entry["line"] <= 0:
                errors.append(f"{list_name}[{index}] invalid line")
            if not _is_int(entry["column"]) or entry["column"] <= 0:
                errors.append(f"{list_name}[{index}] invalid column")
            if entry["kind"] not in KINDS:
                errors.append(f"{list_name}[{index}] unknown kind: {entry['kind']!r}")
            if not isinstance(entry["reason"], str) or not entry["reason"]:
                errors.append(f"{list_name}[{index}] invalid reason")
        result[list_name] = _group_entries(entries)

    summary = report.get("summary")
    if not isinstance(summary, dict):
        errors.append("summary must be an object")
        summary = {}
    else:
        missing_metrics = [m for m in METRICS if m not in summary]
        unknown_metrics = sorted(k for k in summary if k not in KINDS)
        if missing_metrics:
            errors.append(f"summary missing metrics: {missing_metrics}")
        if unknown_metrics:
            errors.append(f"summary unknown metrics: {unknown_metrics}")

        for metric in METRICS:
            entry = summary.get(metric)
            if not isinstance(entry, dict):
                if metric in summary:
                    errors.append(f"summary[{metric}] must be an object")
                continue
            missing = [k for k in SUMMARY_KEYS if k not in entry]
            if missing:
                errors.append(f"summary[{metric}] missing keys: {missing}")
                continue
            covered = entry["covered"]
            total = entry["total"]
            percent = entry["percent"]
            if not _is_int(covered) or covered < 0:
                errors.append(f"summary[{metric}] invalid covered: {covered!r}")
                continue
            if not _is_int(total) or total < 0:
                errors.append(f"summary[{metric}] invalid total: {total!r}")
                continue
            if covered > total:
                errors.append(f"summary[{metric}] covered > total")
            expected = result["metrics"][metric]
            if covered != expected["covered"] or total != expected["total"]:
                errors.append(
                    f"summary[{metric}] count mismatch: summary={covered}/{total} "
                    f"sites={expected['covered']}/{expected['total']}"
                )
            if total == 0:
                if percent is not None:
                    errors.append(f"summary[{metric}] percent must be null for 0/0")
            elif not _is_number(percent):
                errors.append(f"summary[{metric}] percent must be numeric")
            elif expected["percent"] is not None and abs(percent - expected["percent"]) >= 1e-9:
                errors.append(f"summary[{metric}] percent mismatch with sites")

    external_risk = []
    for path in sorted(file_map):
        actual = _resolve_under(root, path)
        if actual is None or not actual.is_file():
            continue
        try:
            text = actual.read_text(encoding="utf-8", errors="replace")
        except OSError:
            continue
        for match in OUT_OF_SCOPE_INDICATORS.finditer(text):
            external_risk.append(
                {
                    "file": path,
                    "indicator": match.group(0).strip(),
                    "offset": match.start(),
                }
            )
            break
    result["external_macro_risk"] = external_risk

    unsupported_count = sum(item["count"] for item in result["unsupported"])
    excluded_count = sum(item["count"] for item in result["excluded"])
    if external_risk:
        result["completeness"] = "unknown"
        reasons = [f"external macro risk: {item['indicator']} in {item['file']}" for item in external_risk[:20]]
        if unsupported_count or excluded_count:
            reasons.append(
                f"explicit unsupported={unsupported_count} excluded={excluded_count}"
            )
        result["completeness_reasons"] = reasons
    elif unsupported_count or excluded_count:
        result["completeness"] = "partial"
        result["completeness_reasons"] = [
            f"explicit unsupported={unsupported_count} excluded={excluded_count}"
        ]
    else:
        result["completeness"] = "complete"
        result["completeness_reasons"] = []

    result["valid"] = len(errors) == 0
    return result


def _normalize_line_map(raw: Any) -> Optional[Dict[int, int]]:
    if not isinstance(raw, dict):
        return None
    if "lines" in raw and isinstance(raw["lines"], dict):
        raw = raw["lines"]
    lines: Dict[int, int] = {}
    for key, value in raw.items():
        try:
            line = int(key)
        except (TypeError, ValueError):
            return None
        if line <= 0 or not _is_int(value) or value < 0:
            return None
        lines[line] = value
    return lines


def _lines_from_hering(hering: Dict[str, Any]) -> Optional[Dict[str, Dict[int, int]]]:
    if not isinstance(hering, dict):
        return None
    if isinstance(hering.get("sites"), list):
        lines_by_file: Dict[str, Dict[int, int]] = {}
        for site in hering["sites"]:
            if not isinstance(site, dict) or site.get("kind") != "line":
                continue
            path = site.get("file")
            line = site.get("line")
            hits = site.get("hits")
            if not isinstance(path, str) or not _is_int(line) or line <= 0:
                continue
            if not _is_int(hits) or hits < 0:
                continue
            file_lines = lines_by_file.setdefault(path, {})
            file_lines[line] = file_lines.get(line, 0) + hits
        return lines_by_file
    if isinstance(hering.get("files"), dict):
        normalized: Dict[str, Dict[int, int]] = {}
        for path, raw in hering["files"].items():
            if not isinstance(path, str):
                return None
            line_map = _normalize_line_map(raw)
            if line_map is None:
                return None
            normalized[path] = line_map
        return normalized
    return None


def _lines_from_native(native: Dict[str, Any]) -> Optional[Dict[str, Dict[int, int]]]:
    if not isinstance(native, dict):
        return None
    if native.get("available") is False or "unavailable_reason" in native:
        return None
    files = native.get("files")
    if not isinstance(files, dict):
        return None
    normalized: Dict[str, Dict[int, int]] = {}
    for path, raw in files.items():
        if not isinstance(path, str):
            return None
        line_map = _normalize_line_map(raw)
        if line_map is None:
            return None
        normalized[path] = line_map
    return normalized


def compare_lines(native: Dict[str, Any], hering: Dict[str, Any]) -> Dict[str, Any]:
    """Compare native :cover line hits with Hering line-site hits.

    Only common file/line identities form the denominator of percentage
    comparisons; exclusive identities and disagreement lines are listed
    explicitly. If raw native line identities are unavailable, the result is
    marked `available: False` rather than comparing text percentage reports.
    """
    native_lines = _lines_from_native(native)
    hering_lines = _lines_from_hering(hering)

    if native_lines is None:
        reason = "native line data unavailable"
        if isinstance(native, dict):
            reason = native.get("unavailable_reason") or native.get("reason") or reason
        return {
            "available": False,
            "reason": reason,
            "common_lines": 0,
            "native_covered_on_common": 0,
            "hering_covered_on_common": 0,
            "native_percent_on_common": None,
            "hering_percent_on_common": None,
            "disagreements": [],
            "native_only": [],
            "hering_only": [],
            "denominators": {"common": 0, "native_lines": 0, "hering_lines": 0},
        }
    if hering_lines is None:
        return {
            "available": False,
            "reason": "Hering line data unavailable",
            "common_lines": 0,
            "native_covered_on_common": 0,
            "hering_covered_on_common": 0,
            "native_percent_on_common": None,
            "hering_percent_on_common": None,
            "disagreements": [],
            "native_only": [],
            "hering_only": [],
            "denominators": {"common": 0, "native_lines": 0, "hering_lines": 0},
        }

    native_keys = {(path, line) for path, lines in native_lines.items() for line in lines}
    hering_keys = {(path, line) for path, lines in hering_lines.items() for line in lines}

    common = sorted(native_keys & hering_keys)
    native_only = sorted(native_keys - hering_keys)
    hering_only = sorted(hering_keys - native_keys)

    disagreements = []
    native_covered = 0
    hering_covered = 0
    for path, line in common:
        native_hits = native_lines[path][line]
        hering_hits = hering_lines[path][line]
        native_hit = native_hits > 0
        hering_hit = hering_hits > 0
        if native_hit:
            native_covered += 1
        if hering_hit:
            hering_covered += 1
        if native_hit != hering_hit:
            disagreements.append(
                {
                    "file": path,
                    "line": line,
                    "native_hits": native_hits,
                    "hering_hits": hering_hits,
                    "native_covered": native_hit,
                    "hering_covered": hering_hit,
                }
            )

    total = len(common)
    return {
        "available": True,
        "reason": None,
        "common_lines": total,
        "native_covered_on_common": native_covered,
        "hering_covered_on_common": hering_covered,
        "native_percent_on_common": None if total == 0 else native_covered * 100.0 / total,
        "hering_percent_on_common": None if total == 0 else hering_covered * 100.0 / total,
        "disagreements": disagreements,
        "native_only": [{"file": path, "line": line} for path, line in native_only],
        "hering_only": [{"file": path, "line": line} for path, line in hering_only],
        "denominators": {
            "common": total,
            "native_lines": len(native_keys),
            "hering_lines": len(hering_keys),
        },
    }


def _strict_line_int_map(raw: Any, label: str) -> Tuple[Optional[Dict[int, int]], List[str]]:
    errors: List[str] = []
    if not isinstance(raw, dict):
        return None, [f"{label} must be an object"]
    result: Dict[int, int] = {}
    for key, value in raw.items():
        try:
            if isinstance(key, bool):
                raise ValueError
            line = int(key)
        except (TypeError, ValueError):
            errors.append(f"{label} has invalid line key {key!r}")
            continue
        if line <= 0:
            errors.append(f"{label} has non-positive line {key!r}")
            continue
        if line in result:
            errors.append(f"{label} has duplicate line {line}")
            continue
        if not _is_int(value) or value < 0:
            errors.append(f"{label} line {line} has invalid calls {value!r}")
            continue
        result[line] = value
    return (result if not errors else None), errors


def _strict_line_bool_map(raw: Any, label: str) -> Tuple[Optional[Dict[int, bool]], List[str]]:
    errors: List[str] = []
    if not isinstance(raw, dict):
        return None, [f"{label} must be an object"]
    result: Dict[int, bool] = {}
    for key, value in raw.items():
        try:
            if isinstance(key, bool):
                raise ValueError
            line = int(key)
        except (TypeError, ValueError):
            errors.append(f"{label} has invalid line key {key!r}")
            continue
        if line <= 0:
            errors.append(f"{label} has non-positive line {key!r}")
            continue
        if line in result:
            errors.append(f"{label} has duplicate line {line}")
            continue
        if not isinstance(value, bool):
            errors.append(f"{label} line {line} has invalid coverage {value!r}")
            continue
        result[line] = value
    return (result if not errors else None), errors


def validate_native_export(native: Dict[str, Any]) -> Dict[str, Any]:
    """Validate full native :cover evidence and module-to-file aggregation.

    Requires the raw module entries produced by `export_native.exs`:
    - `files`: project-relative file -> line -> call count
    - `line_coverage`: project-relative file -> line -> covered boolean from
      `:cover.analyse(module, :coverage, :line)`
    - `modules`: per-module `{module, file, calls, coverage}` entries
    - `errors` and `unmapped_modules` (must both be empty for a complete oracle)

    The file aggregates must equal the exact per-module aggregation (sum of
    calls and OR of coverage on the same file/line); any mismatch, missing
    mapping or legacy partial payload is rejected for full parity.
    """
    errors: List[str] = []
    result: Dict[str, Any] = {
        "valid": False,
        "errors": errors,
        "files": None,
        "coverage": None,
        "module_count": 0,
    }
    if not isinstance(native, dict):
        errors.append("native export must be an object")
        return result

    raw_errors = native.get("errors")
    if not isinstance(raw_errors, list):
        errors.append("native export missing errors list")
    elif raw_errors:
        errors.append(f"native oracle reported errors: {raw_errors!r}")

    raw_unmapped = native.get("unmapped_modules")
    if not isinstance(raw_unmapped, list):
        errors.append("native export missing unmapped_modules list")
    elif raw_unmapped:
        errors.append(f"native module mapping incomplete; unmapped: {raw_unmapped!r}")

    raw_files = native.get("files")
    raw_coverage = native.get("line_coverage")
    raw_modules = native.get("modules")
    if not isinstance(raw_files, dict):
        errors.append("native files must be an object of line maps")
    if not isinstance(raw_coverage, dict):
        errors.append("native line_coverage must be an object of line maps")
    if not isinstance(raw_modules, list):
        errors.append("native modules must be a list of module records")

    files: Dict[str, Dict[int, int]] = {}
    coverage: Dict[str, Dict[int, bool]] = {}
    if isinstance(raw_files, dict):
        for path, line_map in raw_files.items():
            if not isinstance(path, str) or not _safe_rel_path(path):
                errors.append(f"native files has invalid source path {path!r}")
                continue
            parsed, line_errors = _strict_line_int_map(line_map, f"native files[{path}]")
            if parsed is None:
                errors.extend(line_errors)
            else:
                files[path] = parsed
    if isinstance(raw_coverage, dict):
        for path, line_map in raw_coverage.items():
            if not isinstance(path, str) or not _safe_rel_path(path):
                errors.append(f"native line_coverage has invalid source path {path!r}")
                continue
            parsed, line_errors = _strict_line_bool_map(line_map, f"native line_coverage[{path}]")
            if parsed is None:
                errors.extend(line_errors)
            else:
                coverage[path] = parsed

    if isinstance(raw_files, dict) and isinstance(raw_coverage, dict):
        if set(files) != set(coverage):
            errors.append(
                f"native files/line_coverage file sets differ: {sorted(set(files) ^ set(coverage))}"
            )
        for path in sorted(set(files) & set(coverage)):
            if set(files[path]) != set(coverage[path]):
                errors.append(
                    f"native files/line_coverage line sets differ for {path}: "
                    f"{sorted(set(files[path]) ^ set(coverage[path]))}"
                )
                continue
            for line in sorted(files[path]):
                expected = files[path][line] > 0
                if coverage[path][line] != expected:
                    errors.append(
                        f"native coverage mismatch for {path}:{line}: "
                        f"calls={files[path][line]} covered={coverage[path][line]}"
                    )

    aggregate_calls: Dict[str, Dict[int, int]] = {}
    aggregate_cov: Dict[str, Dict[int, bool]] = {}
    seen_modules: set = set()
    if isinstance(raw_modules, list):
        for index, entry in enumerate(raw_modules):
            if not isinstance(entry, dict):
                errors.append(f"native modules[{index}] must be an object")
                continue
            module = entry.get("module")
            path = entry.get("file")
            if not isinstance(module, str) or not module:
                errors.append(f"native modules[{index}] has invalid module {module!r}")
                continue
            if module in seen_modules:
                errors.append(f"native modules has duplicate module {module}")
                continue
            seen_modules.add(module)
            if not isinstance(path, str) or not _safe_rel_path(path):
                errors.append(f"native modules[{index}] has invalid file {path!r}")
                continue
            calls, call_errors = _strict_line_int_map(
                entry.get("calls"), f"native modules[{module}].calls"
            )
            cov, cov_errors = _strict_line_bool_map(
                entry.get("coverage"), f"native modules[{module}].coverage"
            )
            if calls is None:
                errors.extend(call_errors)
                continue
            if cov is None:
                errors.extend(cov_errors)
                continue
            if set(calls) != set(cov):
                errors.append(f"native module {module} calls/coverage line sets differ")
                continue
            module_ok = True
            for line in sorted(calls):
                if cov[line] != (calls[line] > 0):
                    errors.append(
                        f"native module {module} coverage mismatch at {path}:{line}: "
                        f"calls={calls[line]} covered={cov[line]}"
                    )
                    module_ok = False
            if not module_ok:
                continue
            file_calls = aggregate_calls.setdefault(path, {})
            file_cov = aggregate_cov.setdefault(path, {})
            for line, count in calls.items():
                file_calls[line] = file_calls.get(line, 0) + count
                file_cov[line] = file_cov.get(line, False) or cov[line]

    if isinstance(raw_modules, list) and not errors:
        for path in sorted(set(aggregate_calls) | set(files)):
            if aggregate_calls.get(path) != files.get(path):
                errors.append(
                    f"native module aggregation mismatch for {path} calls: "
                    f"aggregate={aggregate_calls.get(path)} files={files.get(path)}"
                )
            if aggregate_cov.get(path) != coverage.get(path):
                errors.append(
                    f"native module aggregation mismatch for {path} coverage: "
                    f"aggregate={aggregate_cov.get(path)} line_coverage={coverage.get(path)}"
                )

    result["valid"] = len(errors) == 0
    result["files"] = files if not errors else None
    result["coverage"] = coverage if not errors else None
    result["module_count"] = len(raw_modules) if isinstance(raw_modules, list) else 0
    return result


def _strict_hering_line_inventory(hering: Dict[str, Any]) -> Tuple[Optional[Dict[str, Dict[int, int]]], List[str]]:
    errors: List[str] = []
    if not isinstance(hering, dict):
        return None, ["Hering report must be an object"]
    if isinstance(hering.get("sites"), list):
        lines_by_file: Dict[str, Dict[int, int]] = {}
        for index, site in enumerate(hering["sites"]):
            if not isinstance(site, dict):
                errors.append(f"Hering sites[{index}] must be an object")
                continue
            if site.get("kind") != "line":
                continue
            path = site.get("file")
            line = site.get("line")
            hits = site.get("hits")
            if not isinstance(path, str) or not _safe_rel_path(path):
                errors.append(f"Hering line site {index} has invalid file {path!r}")
                continue
            if not _is_int(line) or line <= 0:
                errors.append(f"Hering line site {index} has invalid line {line!r}")
                continue
            if not _is_int(hits) or hits < 0:
                errors.append(f"Hering line site {index} has invalid hits {hits!r}")
                continue
            file_lines = lines_by_file.setdefault(path, {})
            file_lines[line] = file_lines.get(line, 0) + hits
        return (lines_by_file if not errors else None), errors
    if isinstance(hering.get("files"), dict):
        lines_by_file = {}
        for path, raw in hering["files"].items():
            if not isinstance(path, str) or not _safe_rel_path(path):
                errors.append(f"Hering files has invalid path {path!r}")
                continue
            parsed, line_errors = _strict_line_int_map(raw, f"Hering files[{path}]")
            if parsed is None:
                errors.extend(line_errors)
            else:
                lines_by_file[path] = parsed
        return (lines_by_file if not errors else None), errors
    return None, ["Hering report has neither sites nor files line inventory"]


def full_line_parity(
    native: Dict[str, Any],
    hering: Dict[str, Any],
    *,
    test_parity: Optional[str] = None,
    test_events_equal: Optional[bool] = None,
) -> Dict[str, Any]:
    """Independent full line-coverage parity verdict (WP40.1 oracle).

    This is deliberately separate from the existing common-line diagnostics
    (`compare_lines`) and benchmark comparability classification. A `pass`
    requires valid complete native oracle evidence, equal test events, exactly
    equal non-empty executable inventories, equal covered/uncovered status for
    every identity, equal integer covered/total numerators and denominators,
    and exact call-count equality. Percentages are derived only. A fully
    verified empty inventory is `not_applicable`; missing/invalid evidence or
    unequal/unknown test events are `inconclusive`.
    """
    reasons: List[str] = []
    native_validation = validate_native_export(native)
    oracle_valid = bool(native_validation["valid"])
    if not oracle_valid:
        reasons.extend(f"oracle evidence invalid: {error}" for error in native_validation["errors"])

    hering_lines, hering_errors = _strict_hering_line_inventory(hering)
    hering_valid = hering_lines is not None
    if not hering_valid:
        reasons.extend(f"Hering inventory invalid: {error}" for error in hering_errors)

    if test_parity is not None:
        test_equal: Optional[bool] = test_parity == "equal"
    elif test_events_equal is not None:
        test_equal = bool(test_events_equal)
    else:
        test_equal = None
    if test_equal is False:
        reasons.append("test events are unequal; parity cannot be claimed")
    elif test_equal is None:
        reasons.append("test event equality was not established")

    checks: Dict[str, Any] = {
        "oracle_evidence_valid": oracle_valid,
        "hering_inventory_valid": hering_valid,
        "test_events_equal": test_equal,
        "inventory_equal": None,
        "covered_uncovered_equal": None,
        "covered_total_equal": None,
        "hit_counts_equal": None,
        "non_empty_inventory": None,
    }
    result: Dict[str, Any] = {
        "verdict": "inconclusive",
        "checks": checks,
        "reasons": reasons,
        "errors": list(native_validation["errors"]) + list(hering_errors),
        "native": {"covered": None, "total": None, "percent": None},
        "hering": {"covered": None, "total": None, "percent": None},
        "common_lines": 0,
        "native_only": [],
        "hering_only": [],
        "covered_uncovered_disagreements": [],
        "hit_count_disagreements": [],
        "denominators": {"native_lines": None, "hering_lines": None, "common": None},
    }

    if not oracle_valid or hering_lines is None:
        return result

    native_lines = native_validation["files"]
    native_coverage = native_validation["coverage"]
    assert isinstance(native_lines, dict) and isinstance(native_coverage, dict)
    assert isinstance(hering_lines, dict)

    native_keys = {(path, line) for path, lines in native_lines.items() for line in lines}
    hering_keys = {(path, line) for path, lines in hering_lines.items() for line in lines}
    common = sorted(native_keys & hering_keys)
    native_only = sorted(native_keys - hering_keys)
    hering_only = sorted(hering_keys - native_keys)

    native_covered = 0
    for path, lines in native_lines.items():
        for line in lines:
            if native_coverage[path][line]:
                native_covered += 1
    hering_covered = sum(
        1 for path, lines in hering_lines.items() for hits in lines.values() if hits > 0
    )
    native_total = len(native_keys)
    hering_total = len(hering_keys)

    disagreements = []
    hit_count_disagreements = []
    for path, line in common:
        native_calls = native_lines[path][line]
        hering_hits = hering_lines[path][line]
        native_hit = native_coverage[path][line]
        hering_hit = hering_hits > 0
        if native_hit != hering_hit:
            disagreements.append(
                {
                    "file": path,
                    "line": line,
                    "native_hits": native_calls,
                    "native_covered": native_hit,
                    "hering_hits": hering_hits,
                    "hering_covered": hering_hit,
                }
            )
        if native_calls != hering_hits:
            hit_count_disagreements.append(
                {
                    "file": path,
                    "line": line,
                    "native_hits": native_calls,
                    "hering_hits": hering_hits,
                }
            )

    inventory_equal = native_keys == hering_keys
    covered_uncovered_equal = len(disagreements) == 0
    covered_total_equal = (
        native_covered == hering_covered and native_total == hering_total
    )
    hit_counts_equal = inventory_equal and len(hit_count_disagreements) == 0

    checks.update(
        {
            "inventory_equal": inventory_equal,
            "covered_uncovered_equal": covered_uncovered_equal,
            "covered_total_equal": covered_total_equal,
            "hit_counts_equal": hit_counts_equal,
            "non_empty_inventory": native_total > 0 or hering_total > 0,
        }
    )
    result.update(
        {
            "native": {
                "covered": native_covered,
                "total": native_total,
                "percent": None if native_total == 0 else native_covered * 100.0 / native_total,
            },
            "hering": {
                "covered": hering_covered,
                "total": hering_total,
                "percent": None if hering_total == 0 else hering_covered * 100.0 / hering_total,
            },
            "common_lines": len(common),
            "native_only": [{"file": path, "line": line} for path, line in native_only],
            "hering_only": [{"file": path, "line": line} for path, line in hering_only],
            "covered_uncovered_disagreements": disagreements,
            "hit_count_disagreements": hit_count_disagreements,
            "denominators": {
                "native_lines": native_total,
                "hering_lines": hering_total,
                "common": len(common),
            },
        }
    )

    if not inventory_equal:
        reasons.append(
            f"inventory mismatch: native_only={len(native_only)} hering_only={len(hering_only)}"
        )
    if not covered_uncovered_equal:
        reasons.append(
            f"covered/uncovered disagreements: {len(disagreements)}"
        )
    if not covered_total_equal:
        reasons.append(
            "covered/total mismatch: "
            f"native={native_covered}/{native_total} hering={hering_covered}/{hering_total}"
        )
    if not hit_counts_equal:
        reasons.append(f"hit-count disagreements: {len(hit_count_disagreements)}")

    if test_equal is not True:
        result["verdict"] = "inconclusive"
    elif native_total == 0 and hering_total == 0:
        if inventory_equal and covered_total_equal:
            result["verdict"] = "not_applicable"
            reasons.append("verified empty line inventories; parity not applicable")
        else:
            result["verdict"] = "fail"
    elif (
        not inventory_equal
        or not covered_uncovered_equal
        or not covered_total_equal
        or not hit_counts_equal
    ):
        result["verdict"] = "fail"
    else:
        result["verdict"] = "pass"

    return result


def _stats(values: List[float]) -> Optional[Dict[str, Any]]:
    if not values:
        return None
    ordered = sorted(values)
    return {
        "count": len(ordered),
        "median": statistics.median(ordered),
        "min": ordered[0],
        "max": ordered[-1],
    }


def _numeric_or_none(value: Any) -> bool:
    return _is_number(value)


def _line_parity_summary(group: List[Dict[str, Any]]) -> Dict[str, Any]:
    repetitions = sorted(
        {run.get("repetition") for run in group if _is_int(run.get("repetition"))}
    )
    entries: List[Dict[str, Any]] = []
    for repetition in repetitions:
        rep_runs = [run for run in group if run.get("repetition") == repetition]
        candidates = [
            run.get("full_line_parity")
            for run in rep_runs
            if isinstance(run.get("full_line_parity"), dict)
        ]
        seed = next((run.get("seed") for run in rep_runs if _is_int(run.get("seed"))), None)
        if not candidates:
            entry = {
                "verdict": "inconclusive",
                "checks": {},
                "reasons": ["full line parity was not evaluated for this repetition"],
                "errors": [],
                "native": {"covered": None, "total": None, "percent": None},
                "hering": {"covered": None, "total": None, "percent": None},
                "native_only": [],
                "hering_only": [],
                "covered_uncovered_disagreements": [],
                "hit_count_disagreements": [],
                "denominators": {"native_lines": None, "hering_lines": None, "common": None},
            }
        else:
            rank = {"pass": 0, "not_applicable": 1, "inconclusive": 2, "fail": 3}
            worst = max(
                candidates,
                key=lambda item: rank.get(str(item.get("verdict")), 2),
            )
            entry = dict(worst)
        entry["repetition"] = repetition
        entry["seed"] = seed
        entries.append(entry)

    verdicts = [str(entry.get("verdict", "inconclusive")) for entry in entries]
    counts: Dict[str, int] = {}
    for verdict in sorted(set(verdicts)):
        counts[verdict] = verdicts.count(verdict)
    if not entries:
        overall = "inconclusive"
    elif all(verdict == "pass" for verdict in verdicts):
        overall = "pass"
    elif any(verdict == "fail" for verdict in verdicts):
        overall = "fail"
    elif any(verdict == "inconclusive" for verdict in verdicts):
        overall = "inconclusive"
    elif all(verdict == "not_applicable" for verdict in verdicts):
        overall = "not_applicable"
    else:
        overall = "inconclusive"
    return {
        "verdict": overall,
        "all_passed": bool(verdicts) and all(verdict == "pass" for verdict in verdicts),
        "counts": counts,
        "repetitions": entries,
    }


def summarize(
    runs: List[Dict[str, Any]], *, min_stability_repetitions: int = 1
) -> Dict[str, Any]:
    """Aggregate benchmark run records into benchmark schema version 1.

    Raw runs are retained; per-target/runtime and per-mode statistics are
    computed without averaging coverage percentages across targets. Overhead
    ratios are only produced for comparable successful runs on the same
    host/runtime with a positive baseline measurement.
    """
    runs = [run for run in runs if isinstance(run, dict)]
    ordered_runs = sorted(
        runs,
        key=lambda r: (
            str(r.get("target", "")),
            str(r.get("runtime", "")),
            int(r.get("repetition", 0)) if _is_int(r.get("repetition")) else 0,
            str(r.get("mode", "")),
        ),
    )

    groups: Dict[Tuple[str, str], List[Dict[str, Any]]] = {}
    for run in ordered_runs:
        key = (str(run.get("target", "")), str(run.get("runtime", "")))
        groups.setdefault(key, []).append(run)

    targets: List[Dict[str, Any]] = []
    for (target, runtime), group in sorted(groups.items()):
        modes: Dict[str, List[Dict[str, Any]]] = {}
        for run in group:
            modes.setdefault(str(run.get("mode", "unknown")), []).append(run)

        mode_summaries: Dict[str, Any] = {}
        for mode in ("baseline", "native", "hering"):
            mode_runs = modes.get(mode, [])
            if not mode_runs:
                mode_summaries[mode] = {
                    "runs": 0,
                    "statuses": [],
                    "duration_seconds": None,
                    "peak_rss_bytes": None,
                    "rss_missing_reasons": [],
                }
                continue

            statuses = sorted(str(r.get("status")) for r in mode_runs)
            durations = [
                float(r["duration_seconds"])
                for r in mode_runs
                if _numeric_or_none(r.get("duration_seconds"))
            ]
            rss_values = [
                int(r["peak_rss_bytes"])
                for r in mode_runs
                if _is_int(r.get("peak_rss_bytes")) and r["peak_rss_bytes"] >= 0
            ]
            rss_missing = [
                str(r.get("rss_missing_reason") or "not measured")
                for r in mode_runs
                if not (_is_int(r.get("peak_rss_bytes")) and r["peak_rss_bytes"] >= 0)
            ]
            rss_methods = sorted(
                {str(r.get("peak_rss_method")) for r in mode_runs if r.get("peak_rss_method")}
            )
            mode_summaries[mode] = {
                "runs": len(mode_runs),
                "statuses": statuses,
                "duration_seconds": _stats(durations),
                "peak_rss_bytes": _stats(rss_values),
                "peak_rss_methods": rss_methods,
                "rss_missing_reasons": sorted(set(rss_missing)),
            }

        modes_ok = all(
            mode_summaries[m]["runs"] > 0
            and any(status == "ok" for status in mode_summaries[m]["statuses"])
            for m in ("baseline", "native", "hering")
        )

        parity_values = [
            r.get("test_parity")
            for r in group
            if r.get("test_parity") in ("equal", "mismatch")
        ]
        if not parity_values:
            test_parity = "unknown"
        elif all(value == "equal" for value in parity_values):
            test_parity = "equal"
        else:
            test_parity = "mismatch"

        report_valid_flags = [
            r.get("report_valid")
            for r in group
            if r.get("mode") == "hering" and r.get("report_valid") is not None
        ]
        report_valid = bool(report_valid_flags) and all(bool(v) for v in report_valid_flags)

        comparable = bool(modes_ok and test_parity == "equal" and report_valid)
        comparison_reasons = []
        if not modes_ok:
            comparison_reasons.append("not all three modes have an ok run")
        if test_parity != "equal":
            comparison_reasons.append(f"test parity is {test_parity}")
        if not report_valid:
            comparison_reasons.append("Hering report not valid for all measured runs")

        overhead: Dict[str, Any] = {
            "native_duration_ratio": None,
            "hering_duration_ratio": None,
            "native_peak_rss_ratio": None,
            "hering_peak_rss_ratio": None,
            "comparable": comparable,
            "reasons": [],
        }
        if not comparable:
            overhead["reasons"] = comparison_reasons
        else:
            baseline_dur = mode_summaries["baseline"]["duration_seconds"]
            native_dur = mode_summaries["native"]["duration_seconds"]
            hering_dur = mode_summaries["hering"]["duration_seconds"]
            if not baseline_dur or baseline_dur["median"] is None or baseline_dur["median"] <= 0:
                overhead["reasons"].append("baseline duration missing or zero")
            else:
                if native_dur and native_dur["median"] is not None:
                    overhead["native_duration_ratio"] = (
                        native_dur["median"] / baseline_dur["median"]
                    )
                if hering_dur and hering_dur["median"] is not None:
                    overhead["hering_duration_ratio"] = (
                        hering_dur["median"] / baseline_dur["median"]
                    )
            baseline_rss = mode_summaries["baseline"]["peak_rss_bytes"]
            if not baseline_rss or baseline_rss["median"] is None or baseline_rss["median"] <= 0:
                overhead["reasons"].append("baseline peak RSS missing or zero")
            else:
                for mode_name in ("native", "hering"):
                    rss = mode_summaries[mode_name]["peak_rss_bytes"]
                    if rss and rss["median"] is not None:
                        overhead[f"{mode_name}_peak_rss_ratio"] = (
                            rss["median"] / baseline_rss["median"]
                        )

        hering_ok = [
            r
            for r in modes.get("hering", [])
            if r.get("status") == "ok" and isinstance(r.get("coverage"), dict)
        ]
        coverage = hering_ok[0]["coverage"] if hering_ok else None
        coverage_stable = None
        if len({r.get("repetition") for r in hering_ok}) >= min_stability_repetitions:
            coverage_stable = all(r["coverage"] == coverage for r in hering_ok[1:])

        native_comparisons = [
            r.get("native_comparison")
            for r in modes.get("native", [])
            if r.get("status") == "ok" and isinstance(r.get("native_comparison"), dict)
        ]
        native_comparison = native_comparisons[0] if native_comparisons else None

        targets.append(
            {
                "target": target,
                "runtime": runtime,
                "comparable": comparable,
                "comparison_reasons": comparison_reasons,
                "test_parity": test_parity,
                "report_valid": report_valid,
                "modes": mode_summaries,
                "overhead": overhead,
                "coverage": coverage,
                "coverage_stable": coverage_stable,
                "native_comparison": native_comparison,
                "line_parity": _line_parity_summary(group),
                "classifications": sorted(
                    {
                        str(r.get("classification"))
                        for r in group
                        if r.get("classification")
                    }
                ),
            }
        )

    return {
        "schema_version": SCHEMA_VERSION,
        "benchmark": "hering-ecosystem",
        "runs": ordered_runs,
        "targets": targets,
    }
