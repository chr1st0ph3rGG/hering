#!/usr/bin/env python3
"""Check Credo's strict JSON output against individually reviewed findings."""
import argparse
from collections import Counter
import hashlib
import json
from pathlib import Path
import sys

CATEGORY_STATUS = {"consistency": 1, "design": 2, "readability": 4,
                   "refactor": 8, "warning": 16}


def identity(root, issue):
    """Match diagnostic content and nearby source, not a mutable line number."""
    path = Path(issue["filename"])
    if path.is_absolute() or ".." in path.parts or path.suffix not in (".ex", ".exs"):
        raise ValueError(f"Unexpected Credo source path: {path}")
    if not (path.parts[0] == "lib" or path == Path("mix.exs")):
        raise ValueError(f"Unexpected Credo source scope: {path}")
    lines = (root / path).read_text(encoding="utf-8").splitlines()
    line = issue["line_no"]
    if type(line) is not int or not 1 <= line <= len(lines):
        raise ValueError(f"Invalid source line: {path}:{line}")
    context = lines[max(0, line - 5):line + 4]
    key = {k: v for k, v in issue.items() if k != "line_no"}
    key["context_sha256"] = hashlib.sha256("\n".join(context).encode()).hexdigest()
    return key


def key_string(key):
    return json.dumps(key, sort_keys=True, separators=(",", ":"), ensure_ascii=False)


def evaluate(root, document, baseline, status):
    if not 0 <= status < 128:
        raise ValueError(f"Credo analysis failed with exit status {status}")
    if set(document) != {"issues"} or not isinstance(document["issues"], list):
        raise ValueError("Unexpected Credo JSON format")
    if baseline.get("schema_version") != 1 or not isinstance(baseline.get("reviews"), list):
        raise ValueError("Invalid Credo review baseline")

    accepted = Counter()
    for review in baseline["reviews"]:
        if not isinstance(review.get("reason"), str) or not review["reason"].strip():
            raise ValueError("Every baseline entry needs a review reason")
        key = review["identity"]
        if key["category"] not in ("design", "readability", "refactor"):
            raise ValueError("Baseline may not accept warning/consistency findings")
        accepted[key_string(key)] += 1

    actual_status = 0
    unreviewed = []
    matched = 0
    for issue in document["issues"]:
        actual_status |= CATEGORY_STATUS[issue["category"]]
        key = key_string(identity(root, issue))
        if accepted[key]:
            accepted[key] -= 1
            matched += 1
        else:
            unreviewed.append(issue)
    if actual_status != status:
        raise ValueError(f"Credo exit status {status} disagrees with findings ({actual_status})")
    return matched, unreviewed, sum(accepted.values())


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("json_output", type=Path)
    parser.add_argument("baseline", type=Path)
    parser.add_argument("exit_status", type=int)
    args = parser.parse_args()
    try:
        matched, issues, stale = evaluate(
            Path.cwd(), json.loads(args.json_output.read_text()),
            json.loads(args.baseline.read_text()), args.exit_status
        )
    except (OSError, ValueError, KeyError, TypeError) as exc:
        print(f"Credo review failed: {exc}", file=sys.stderr)
        return 2
    for issue in issues:
        print(f"{issue['filename']}:{issue['line_no']}: {issue['check']}: {issue['message']}")
    print(f"Credo: {matched} reviewed, {len(issues)} new/changed, {stale} no longer reported.")
    return 1 if issues else 0


if __name__ == "__main__":
    sys.exit(main())
