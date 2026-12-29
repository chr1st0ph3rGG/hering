# Agent integration

Hering is designed to be driven by coding agents without guessing. All output is
canonical JSON (schema version 1), counts are exact non-negative integers and
percentages are derived for display only. Never treat a percentage as the
source of truth for a decision: gates compare `covered / total` against the
threshold as exact rationals.

## Workflow

1. Run tests with coverage instrumentation:

   ```sh
   mix hering                 # writes cover/hering.json
   mix test --cover            # same report via test_coverage: [tool: Hering.MixAdapter]
   ```

   The report contains `files` (path, sha256), `sites` (id, file, line, column,
   kind, outcome, hits), `unsupported`, `excluded` and `summary`. Unsupported or
   excluded locations are always listed explicitly; unsupported metrics are
   never promoted to supported and never get an invented denominator.

2. Query uncovered evidence:

   ```elixir
   report = "cover/hering.json" |> File.read!() |> JSON.decode!()
   Hering.Diagnostics.uncovered(report)
   Hering.Diagnostics.uncovered_json(report)
   ```

   Each uncovered record is:

   ```json
   {
     "id": "branch:lib/demo.ex:8:5:else",
     "file": "lib/demo.ex",
     "line": 8,
     "column": 5,
     "kind": "branch",
     "decision": "branch",
     "outcome": "else",
     "hits": 0,
     "count": 0
   }
   ```

   `file`, `line`, `column` are the source span; `kind`/`decision` name the
   metric and construct kind; `outcome` identifies the branch, selected clause
   or Boolean result; `hits` and `count` are the exact zero count. Records are
   sorted by `{file, line, column, kind, outcome, id}`. `uncovered_json/1` and
   `Hering.Diagnostics.json/1` produce byte-identical JSON with a trailing
   newline across repeated runs for the same report.

3. Evaluate a gate:

   ```sh
   mix hering.gate --report cover/hering.json \
     --min-line 95 --min-statement 95 --min-function 95 \
     --min-branch 95 --min-condition 95 \
     --allow-zero --json cover/gate.json
   ```

   Exit codes are distinct:

   | Code | Meaning |
   |------|---------|
   | `0` | gate passed |
   | `3` | gate failed (threshold, incomplete required metric, unsupported coverage in a required metric, or zero denominator without permission) |
   | other non-zero | usage error, unreadable report, invalid JSON or report/site inconsistency |

   `--json PATH` writes the machine-readable result:

   ```json
   {
     "passed": false,
     "failures": [
       {"metric": "branch", "reason": "threshold_not_met",
        "covered": 94999, "total": 100000, "threshold": "95"}
     ],
     "metrics": {"branch": {"covered": 94999, "total": 100000, "percent": 94.999,
                            "threshold": "95", "checked": true, "passed": false,
                            "failures": ["threshold_not_met"]}},
     "unsupported": 0
   }
   ```

   Thresholds accept decimal strings (e.g. `94.999`, `95%`), integers and
   floats and are compared by cross-multiplying integers; `19/20` passes `95`
   and `94999/100000` fails `95` without rounding. Required metrics that are
   missing from the summary or have entries in `unsupported` fail as
   `incomplete_metric`. A required metric with `total == 0` fails as
   `zero_denominator` unless `--allow-zero` (or the policy's
   `allow_zero_denominator` boolean/list/map) permits it. `--no-strict-unsupported`
   disables failing on unsupported entries for metrics that are not required.

### Report validation (mandatory)

Every gate input is validated through `Hering.Report.validate!/1` before any
policy arithmetic:

- all schema-v1 top-level fields are required (`schema_version`, `files`,
  `sites`, `unsupported`, `excluded`, `summary`); the optional adapter
  `"result"` key is preserved but never used as coverage evidence;
- `files`/`sites`/`unsupported`/`excluded` must be lists and are validated
  through the same canonical metadata rules as `Report.build/4` (duplicate
  IDs/paths, paths, hashes, coordinates, kinds, outcomes, integer hits and
  reasons are all checked);
- the summary must contain exactly all five standard metrics with
  `covered`/`total`/`percent`; counts must be non-negative integers with
  `covered <= total`, must agree exactly with the recomputed site inventory,
  percentages must agree within `1.0e-9`, and zero denominators require
  `null` percentages;
- missing, malformed or inconsistent reports raise `ArgumentError`. This is a
  breaking change: summary-only maps are no longer accepted by
  `Hering.Gate.evaluate/2` or `mix hering.gate`. For the CLI, invalid input
  exits `1` (distinct from gate failure `3` and pass `0`), prints no PASSED
  line and writes no result JSON; an existing file passed via `--json PATH` is
  removed before processing. Consumers must check the exit status and use a
  fresh output path rather than trusting an old file.

Trust boundary: this validates integrity and completeness of the supplied
JSON. It is not a cryptographic proof that a report came from an honest
execution: a coherent forged inventory or an undetected compiler expansion
cannot be disproved by validating JSON alone.

4. Shards and changed-line gates:

   - `Hering.Merge.merge/1` sums raw hit counts from compatible shard reports
     by site ID and rebuilds the report with `Hering.Report.build/4`;
     percentages are recomputed from summed counts, never averaged. Mismatched
     file sets, source hashes, site inventories or `unsupported`/`excluded`
     metadata are rejected with explicit error terms. Merge output is
     independent of shard order and drops the adapter-only `result` key.
   - `Hering.Diff.evaluate/2` parses unified diffs (git or plain) with
     hunk-count validation, evaluates added (`+`) lines against report sites at
     a fixed 100% threshold and ignores removed (`-`) lines. Deleted files,
     renames (with `old_path`), added files, files outside the report, diffs
     without changed lines, changes without executable sites and multiline
     decision spans are classified explicitly in `files[].classifications`
     (`removed_file`, `renamed_file`, `added_file`, `not_in_report`,
     `no_changed_lines`, `no_changed_executable_sites`,
     `changed_executable_sites`, `multiline_decision_span`,
     `no_changed_files`). A multiline decision span is reported when an added
     line in a hunk has no site starting on it but has a preceding
     `branch`/`condition` site in the same hunk; the nearest such decision
     site is conservatively included in `changed_sites`. Malformed hunks raise
     `ArgumentError`. Quoted git paths containing spaces are not decoded
     (known parser limitation).

5. Strict execution: `Hering.Session.start_fixture/2` and `start_source/3`
   accept `strict: true`, which returns `{:error, {:unsupported, entries}}`
   instead of silently measuring a report with unsupported constructs.

## Seeded mutant checks

Two failure classes are seeded as mutants of otherwise valid reports and must
be killed by the evidence layer:

- **Wrong denominator**: a report whose `summary` total/percent disagrees with
  its `sites` inventory is rejected by `Hering.Gate.evaluate/2` and
  `mix hering.gate` (argument error, non-gate exit code), and
  `Hering.Diagnostics.uncovered/1` still derives evidence from the site
  inventory. See `test/integration/agent_test.exs`.
- **Swapped branch outcome**: swapping `hits` between `then` and `else` branch
  sites leaves counts and percentages identical (summary-only gates cannot see
  it). Outcome-level uncovered evidence differs (`outcome: "else"` vs
  `"then"`), which is what the independent fixture expectations in
  `harness/fixtures/decisions.json` check.

## Benchmarks

Measurements taken 2026-12-29 on the development container: Elixir 1.20.5
(compiled with Erlang/OTP 28), Erlang/OTP 28 [erts-16.4], 2 vCPU, 4 GB RAM.
Synthetic canonical report: 50 files, 20,000 sites (5 metric kinds, 4,000
uncovered), built with `Hering.Report.build/4` (build took 154.94 ms).

| Operation (avg over 20 runs after 3 warmups) | Result |
|----------------------------------------------|--------|
| `Hering.Diagnostics.uncovered/1` | 4.136 ms (4,000 records, ~746 KB Erlang term size) |
| `Hering.Diagnostics.uncovered_json/1` | 19.106 ms (616,452 byte JSON) |
| `Hering.Gate.evaluate/2` (branch+condition 95% policy) | 3.564 ms |
| `Hering.Report.build/4` (single build) | 154.94 ms |
| Report Erlang term size (deep) | 4,695,888 bytes |

These are observed numbers on this hardware, not service-level targets; no
latency or memory threshold is asserted by the test suite. Memory figures use
`:erts_debug.size/1` × word size (Erlang term size, not OS RSS).
