"""Independent black-box acceptance oracle; standard library only."""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
FIXTURES = ROOT / "harness" / "fixtures"
SPEC = json.loads((FIXTURES / "decisions.json").read_text())
SOURCE = FIXTURES / SPEC["fixture"]
REL = SOURCE.relative_to(ROOT).as_posix()
HASH = hashlib.sha256(SOURCE.read_bytes()).hexdigest()

def require(condition, message):
    if not condition:
        raise AssertionError(message)

def validate(report, case):
    require(report.get("schema_version") == 1, "wrong schema")
    require("result" in report and type(report["result"]) is type(case["result"])
            and report["result"] == case["result"], "semantic result mismatch")
    require({"path": REL, "sha256": HASH} in report["files"], "source hash mismatch")
    require(all(u["kind"] in {"line","statement","function","condition"} and u["reason"] for u in report["unsupported"]), "unsupported branch in fixture")
    require(report["excluded"] == [], "excluded fixture locations")
    sites = report["sites"]
    ids = [s["id"] for s in sites]
    require(all(isinstance(i, str) and i for i in ids) and len(ids) == len(set(ids)),
            "invalid or duplicate site IDs")
    for s in sites:
        require(type(s["hits"]) is int and s["hits"] >= 0, "invalid hit counter")
        require(type(s["line"]) is int and s["line"] > 0 and
                type(s["column"]) is int and s["column"] > 0, "invalid source span")
        require(s["kind"] in {"line","statement","function","branch","condition"}, "invalid kind")
        require(s["file"] == REL, "report includes an unexpected file")
    def key(s):
        return (s["line"], s["column"], s["outcome"])
    branch = [s for s in sites if s["kind"] == "branch"]
    target = [s for s in branch if s["line"] in {8, 12}]
    actual = {key(s): s["hits"] for s in target}
    wanted = {key(s): s["hits"] for s in case["branches"]}
    require(len(target) == len(actual) and actual == wanted,
            f"branch mismatch: expected {wanted}, got {actual}")
    for kind in {"line","statement","function","branch","condition"}:
        items = [s for s in sites if s["kind"] == kind]
        metric = report["summary"][kind]
        covered = sum(s["hits"] > 0 for s in items)
        total = len(items)
        require(metric["covered"] == covered and metric["total"] == total, f"{kind} denominator mismatch")
        if total:
            require(abs(metric["percent"] - 100 * covered / total) < 0.0001, f"{kind} percent mismatch")
        else:
            require(metric["percent"] is None, f"{kind} zero denominator")
    return sorted((s["id"],s["file"],s["line"],s["column"],s["kind"],s["outcome"] or "") for s in sites)

def sample(case):
    sites = [dict(b, id=f"b{i}", file=REL, kind="branch") for i,b in enumerate(case["branches"])]
    summary = {}
    for kind in ["line","statement","function","branch","condition"]:
        items = [s for s in sites if s["kind"] == kind]
        c = sum(s["hits"] > 0 for s in items)
        summary[kind] = {"covered":c,"total":len(items),"percent":100*c/len(items) if items else None}
    return dict(schema_version=1, result=case["result"], files=[{"path":REL,"sha256":HASH}],
                sites=sites, unsupported=[], excluded=[], summary=summary)

class HarnessTests(unittest.TestCase):
    def test_correct(self):
        for case in SPEC["cases"]:
            validate(sample(case),case)
    def test_false_green(self):
        case = SPEC["cases"][0]
        report = sample(case)
        report["sites"][1]["hits"] = 1
        with self.assertRaises(AssertionError):
            validate(report,case)
    def test_missing_site(self):
        case = SPEC["cases"][0]
        report = sample(case)
        report["sites"].pop()
        with self.assertRaises(AssertionError):
            validate(report,case)
    def test_fake_denominator(self):
        case = SPEC["cases"][0]
        report = sample(case)
        report["summary"]["branch"]["total"] = 1
        with self.assertRaises(AssertionError):
            validate(report,case)

def verify():
    inventory = None
    with tempfile.TemporaryDirectory() as tmp:
        for index, case in enumerate(SPEC["cases"] + SPEC["cases"][:1]):
            out = Path(tmp) / f"{index}.json"
            subprocess.run(["mix","hering.contract","--fixture",str(SOURCE),
                            "--scenario",case["name"],"--out",str(out)],
                           cwd=ROOT,check=True,timeout=120)
            observed = validate(json.loads(out.read_text()),case)
            if inventory is None:
                inventory = observed
            require(inventory == observed, "inventory changed across runs")
            print("PASS",case["name"])
    print("PASS independent branch acceptance")

if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--self-test", action="store_true")
    mode.add_argument("--verify", action="store_true")
    args = parser.parse_args()
    if args.self_test:
        unittest.main(argv=[__file__])
    else:
        verify()

