# Agent integration

Hering is designed to be driven by coding agents without guessing. All output is
canonical JSON (schema version 1), counts are non-negative integers intended to
be exact for correctly instrumented sites finalized within the measured run,
and percentages are derived for display only. Never treat a percentage as the
source of truth for a decision: gates compare `covered / total` against the
threshold as exact rationals.

Hering's source instrumentation is **best effort**. A passing gate proves only
that the supplied report satisfies the selected policy over its inventoried
sites and detected gaps, not that all executable code was inventoried, all
macro semantics were preserved, all unexecuted behavior was found or a test
suite proves correctness. `complete` is an evidence claim within the modeled
scope, not an assurance that no blind spots exist. Keep strict rejection of
detected unknown/unsupported evidence and use independent semantic tests.
See [ADR 0004](adr/0004-compiler-assisted-instrumentation.md) and the
[hardening backlog](superpowers/plans/2026-12-30-hering-best-effort-hardening.md).

## Workflow

1. Run tests with coverage instrumentation:

   ```sh
   mix hering                 # writes cover/hering.json
   mix test --cover            # same report via test_coverage: [tool: Hering.MixAdapter]
   ```

   The report contains `files` (path, sha256), `sites` (id, file, line, column,
   kind, outcome, hits), `unsupported`, `excluded`, `summary`,
   `completeness` (per-metric `complete` / `incomplete` / `unknown`) and
   `provenance`. Provenance binds the source manifest, accepted instrumentation
   identity (`Report.instrumentation_identity/0`), normalized scope and a
   deterministic snapshot digest/identity over all three. Freshness can be
   verified against a current root with `Report.verify_sources(report, root)`
   or an explicit immutable snapshot identity with
   `Report.verify_snapshot(report, identity)`; fresh reports pass, while
   missing provenance, modified/added/removed sources, different target trees,
   wrong instrumentation identity, symlink sources and invalid roots fail closed.
   This is source/scope freshness, not full build freshness by itself.
   `Report.instrumentation_identity/0` is a static compatibility descriptor, not
   a resolved Hering revision or code digest. Reports produced by `MixAdapter`
   and `mix hering` also include optional top-level `"build"` metadata (schema
   version 1), captured by `Report.build_identity/1`: runtime versions, Hering
   version plus source-code digest, a safe canonical dependency-lock projection
   (`present`/`absent`/`unavailable` distinguished; URLs/raw entries/paths
   excluded; path dependencies flagged untracked), and an allowlisted
   compile-config digest (no raw config/secrets/absolute paths), bound by a
   canonical fingerprint. `Report.put_build/2` attaches it and
   `Report.verify_build/2` compares it separately from source/snapshot identity
   (missing -> `missing_build_identity`; unavailable/untracked -> `build_unavailable`;
   first mismatch -> `build_mismatch`). This is a bounded fingerprint, not a
   reproducible-build proof; legacy reports without `"build"` remain valid and
   snapshot identity is unchanged. An immutable snapshot identity verifies the
   report's target snapshot only; it does not authenticate arbitrary supplied
   diff text, and snapshot-only evaluation cannot validate build context. With
   `source_root`,
   changed-line evaluation additionally compares hunk new-side content and line
   numbers against the verified target bytes; changed-line mapping is
   conservative and fails closed on unclassified executable changes (WP32).
   Detected unsupported or excluded locations are listed explicitly; unsupported
   metrics are never promoted to supported and never get an invented
   denominator. `Report.build/4` uses conservative completeness
   (`incomplete` for a metric with unsupported entries, otherwise `unknown`)
   and never claims `complete`; only an explicit evidence claim via
   `Report.build/5` can mark a metric `complete`.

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
   mix hering.gate --report cover/hering.json --source-root "$PWD" \
     --min-line 95 --min-statement 95 --min-function 95 \
     --min-branch 95 --min-condition 95 \
     --allow-zero --json cover/gate.json
   ```

   Strict freshness requires either `--source-root DIR` (verify the report
   source manifest and hashes against the current tree with
   `Report.verify_sources/2`) or `--snapshot ID` (verify the explicit immutable
   snapshot identity with `Report.verify_snapshot/2`). Both may be supplied.
   Omitting both is a usage error (exit `1`); stale, modified, extra/missing,
   symlink or unverifiable reports fail closed as a gate failure (exit `3`)
   with a `provenance` failure and no PASSED line. The API equivalents are the
   `source_root`, `snapshot` and `require_freshness` fields in the Gate policy.
   Opt-in `--require-build-freshness` (policy
   `require_build_freshness: true`) additionally requires `--source-root` with
   the current Mix project at that root and compares optional report `"build"`
   metadata against the current trusted runtime/Hering/lock/compile-config
   context; missing, unavailable, untracked path-dependency or mismatched build
   evidence fails closed as a provenance failure (`build_missing`,
   `build_unavailable`, `build_mismatch`). Snapshot-only cannot validate build
   context; default gate behavior is unchanged when the flag is absent.

   Exit codes are distinct:

   | Code | Meaning |
   |------|---------|
   | `0` | gate passed |
   | `3` | gate failed (threshold, incomplete required metric, unsupported coverage in a required metric, zero denominator without permission, or stale/unverifiable provenance) |
   | other non-zero | usage error (including missing `--source-root`/`--snapshot`), unreadable report, invalid JSON or report/site inconsistency |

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
     "unsupported": 0,
     "completeness": {
       "line": "complete", "statement": "complete", "function": "complete",
       "branch": "complete", "condition": "complete"
     }
   }
   ```

   Thresholds accept decimal strings (e.g. `94.999`, `95%`), integers and
   floats and are compared by cross-multiplying integers; `19/20` passes `95`
   and `94999/100000` fails `95` without rounding. Completeness is fail-closed:
   every required or thresholded metric must be `"complete"` in the report's
   `completeness` map; `"incomplete"` fails as `incomplete_metric` and
   `"unknown"` fails as `unknown_completeness`, even at 100% supported-site
   coverage. With `strict_unsupported: true` (default), non-required metrics
   must also be complete; `--no-strict-unsupported` relaxes only
   non-required/non-thresholded metrics. Unsupported entries in a required
   metric also fail as `incomplete_metric`. A required metric with `total == 0`
   fails as `zero_denominator` unless `--allow-zero` (or the policy's
   `allow_zero_denominator` boolean/list/map) permits it. The text and JSON
   gate results label per-metric completeness; exit code `3` covers all gate
   failures including unknown/incomplete completeness.

### Report validation (mandatory)

Every gate input is validated through `Hering.Report.validate!/1` before any
policy arithmetic:

- all schema-v1 top-level fields are required (`schema_version`, `files`,
  `sites`, `unsupported`, `excluded`, `summary`, `completeness`); optional
  adapter `"result"` and optional `"provenance"`/`"build"` keys are validated
  and preserved (`"result"` is never used as coverage evidence; malformed
  build fingerprints/shapes are rejected).
  `schema_version` remains `1`; this in-development schema adaptation adds the
  mandatory `completeness` field rather than introducing a new version, so
  older reports missing it are rejected as malformed metadata;
- `completeness` must contain exactly all five standard metrics with values
  `complete`, `incomplete` or `unknown`; a `complete` claim contradicted by an
  `unsupported` entry of the same metric is rejected (explicit `excluded`
  locations are declared scope and may coexist with `complete`);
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
     by site ID and rebuilds the report with explicit aggregated completeness;
     percentages are recomputed from summed counts, never averaged. Per metric
     any `incomplete` shard yields `incomplete`, otherwise any `unknown` yields
     `unknown`, and only all-`complete` shards yield `complete`. Mismatched
     file sets, source hashes, site inventories or `unsupported`/`excluded`
     metadata are rejected with explicit error terms; malformed, missing or
     contradicted completeness metadata is rejected too. Provenance is
     preserved when all shards agree and mismatched provenance/config/scope or
     mixed presence (`{:provenance_mismatch, field}`) is rejected even when
     site IDs match. Optional build metadata is preserved when all shards agree
     and identical, legacy all-absent shards still merge, and mixed/mismatched
     build context fails closed with `{:build_mismatch, field}`. Merge output is
     independent of shard order and drops the adapter-only `result` key.
   - `Hering.Diff.evaluate/2` and `evaluate/3` (options:
     `out_of_scope_paths: [binary()]`, `source_root: path`, `snapshot: id`)
     require a target snapshot identity: pass `source_root: DIR` to verify the
     report against the target tree or `snapshot: identity` to match the
     explicit immutable snapshot identity; a bare unified diff without either
     is rejected (`ArgumentError`), and stale/unverifiable provenance yields
     `incomplete` with a `<report>` failure. They validate the report with
     `Report.validate!/1` before parsing the
     diff, parse git or plain unified diffs with strict hunk-count and path
     validation, and apply a fixed 100% threshold to eligible changed sites on
     added (`+`) lines. Removed (`-`) lines are never counted. Malformed,
     truncated, garbage, unsafe/traversal, ambiguous quoted/escaped, missing
     marker or inconsistent-path input raises `ArgumentError` (no silent
     recovery); unsupported binary sections in scope are
     `unsupported_binary_diff` incomplete failures. With `source_root`, every
     in-scope hunk's new-side content and line numbers are compared against the
     verified target bytes; a wrong payload or shifted line number yields
     `source_verification_failed` incomplete (report snapshot identity remains
     verified separately and never authenticates supplied diff text alone).
     `snapshot`-only evaluation verifies the report identity but has no target
     bytes to authenticate diff text.
   - Scope rule: a section with added lines is in scope if its path is in the
     report inventory or ends in `.ex`/`.exs` (including tests/scripts),
     unless the exact normalized path is listed in `out_of_scope_paths`.
     In-scope paths absent from the report fail closed as
     `missing_changed_source` (no fabricated zero-hit site). Non-source/
     absent files outside scope are `not_in_report` and not applicable;
     explicit exclusions are `out_of_scope` and listed in
     `out_of_scope_paths` (no evidence, coverage or diff-payload authenticity
     assessment); deletions are `removed_file` (no added lines assessed);
     pure renames / diffs without added lines are `no_changed_lines`;
     mapped files without executable sites on added lines are
     `no_changed_executable_sites` (not 100% coverage). That label is only used
     when every added line is proven non-executable from verified source bytes
     (real comment or blank line outside multiline literal tokens); without
     verified source bytes, `#`/`end`/blank text alone is never proof and
     non-direct lines yield `ambiguous_decision_span` incomplete.
   - Any `unsupported` or `excluded` report entry in a touched in-scope file
     conservatively makes the result incomplete (file-level rule because the
     schema has no end spans), preserving the original line/column/kind/reason
     in `failures` (`unsupported_in_changed_file`,
     `excluded_in_changed_file`, with `original_reason`). Exact-path
     `out_of_scope_paths` opt-out overrides this and is visible as
     `out_of_scope` in file classifications; it never implies measured
     coverage.
   - Conservative changed-line mapping: any added/modified line in a touched
     in-scope file that is not proven non-executable from verified source bytes
     and not mapped to all relevant assessed evidence yields
     `ambiguous_decision_span` incomplete. With verified source bytes, a line
     proven non-executable requires token/AST evidence of a real comment or
     blank line outside multiline literal tokens (a `#` line inside a
     heredoc/string is executable data, not a comment). A direct site on a
     line is insufficient when an enclosing multiline expression/decision spans
     other report sites on other lines that are not mapped (e.g. a direct
     statement site with unaccounted branch/condition evidence). Without
     reliable source bytes/spans, non-direct lines remain incomplete; hunk
     context size (`--unified=0`, `3`, `20`) and textual `#`/`end` prefixes
     cannot turn them green. The multiline decision heuristic (nearest
     preceding branch/condition within a hunk) is diagnostic only and always
     accompanies `ambiguous_decision_span` when relevant; classifies
     `multiline_decision_span`. Exact end spans for every construct are not
     promised; schema-v2 span migration is separate follow-up work.
   - Diff completeness cannot exceed report evidence: if any metric in the
     report `completeness` map is `incomplete` or `unknown`, the diff result is
     `incomplete` even when changed-site mapping finds all queried sites
     covered, with `report_completeness_incomplete` /
     `report_completeness_unknown` failures (`path: "<report>"`, `kind` metric,
     `completeness` value).
   - Result keys: existing `passed`, `threshold`, `summary`, `changed_sites`,
     `uncovered`, `files`, `classifications` plus `status`
     (`passed`/`failed`/`incomplete`/`not_applicable`), `complete`, report
     `completeness`, sorted `failures` (`path`, `reason`, optional `line`,
     `kind`, `site_id`, `column`, `original_reason`, `completeness`) and
     `out_of_scope_paths`. `passed` is true only for `status` `passed` or
     `not_applicable`; `complete` is true iff no incomplete evidence and all
     report completeness values are `complete`. Failure reasons:
     `uncovered_changed_site`, `missing_changed_source`,
     `unsupported_in_changed_file`, `excluded_in_changed_file`,
     `ambiguous_decision_span`, `unsupported_binary_diff`,
     `report_completeness_incomplete`, `report_completeness_unknown`, plus
     provenance/source verification failures including
     `source_verification_failed` for diff new-side payload or line-number
     mismatches against verified target bytes.
     Incomplete evidence dominates coverage misses (`incomplete` status, both
     failure types preserved); `failed` has complete evidence with misses.
     `not_applicable` has zero/null denominators and is never reported as
     100%. Result is deterministic and independent of diff section order.
   - Agent rule: only `status == "passed"` (measured complete success) or
     explicitly accepted `"not_applicable"` permits a CI gate;
     `"incomplete"` is always a blocker and `"failed"` is a coverage failure.
     `complete: true` only means no identified incompleteness under this
     declared report-relative policy; it is not proof of all source semantics.
     Source freshness is proven by report provenance verified against the
     target source root or explicit snapshot identity; a bare unified diff
     alone never proves freshness. Snapshot identity alone does not
     authenticate the supplied diff text; with `source_root`, hunk new-side
     content/line numbers are verified against target bytes, while wrong
     payloads/line numbers fail `source_verification_failed`.

5. Strict execution: `Hering.Session.start_fixture/2` and `start_source/3`
   accept `strict: true`, which returns `{:error, {:unsupported, entries}}`
   instead of silently measuring a report with unsupported constructs.

6. Execution isolation: standalone `mix hering` runs the instrumented test
   suite in one disposable BEAM worker (explicit `MIX_ENV=test`, isolated copy
   of the test build, staged report published atomically only after normal
   worker completion and independent report validation; stale reports are
   removed before the run). Worker timeout is bounded by
   `HERING_WORKER_TIMEOUT_MS` (default 900000 ms; exit `124` on timeout).
   Same-project publication ownership: a controller holds an exclusive
   kernel binding of a Linux abstract Unix domain socket derived from the
   expanded project root path (`:socket.bind/2` on the local domain), from before
   stale report/stage cleanup through worker execution, report validation,
   promotion and cleanup. The bind is atomic and the kernel releases ownership
   immediately when the controller OS process exits; a metadata directory at
   `cover/.hering-publish.lock` carries diagnostics and is written or removed
   only while the binding is held, so a stale or malformed directory is never
   reclaimed by a read-then-rename path. A concurrent `mix hering` for the same
   project exits `75` with a busy/conflict error and does not delete or replace
   the owner's report, stage, metadata, or ownership. Ownership is released on
   normal completion, failing tests, worker timeout and cleanup; stale stage
   directories are removed, the worker watchdog validates the controller PID
   and `/proc` start time, and an orphan worker or surviving descendant cannot
   publish into a later run because only the controller promotes a staged
   report whose status and run id validate. Runs in different project
   directories use independent locks. Ownership is same-host and
   same-network-namespace only; shared filesystems across hosts and symlinked
   project-path aliases are not coordinated, and unsupported platforms or
   socket failures fail visibly with no unsafe filesystem fallback.
   `mix test --cover` with `Hering.MixAdapter` and the in-process
   `Hering.Session` fixture APIs are compatibility/single-fixture interfaces:
   they do not provide VM-level isolation for concurrent same-module runs and
   are not equivalent to standalone worker mode.

   In-process adapter freshness: `MixAdapter.start/2` and
   `instrument_project/1` invalidate the selected final report
   (`Keyword.get(opts, :output, "cover") <> "/hering.json"`) before
   instrumentation. An adapter-entry failure or failed finalization therefore
   cannot leave a previous report at that destination; reports at other
   destinations are untouched, and an unremovable stale path fails visibly
   (`stale_report_removal_failed`). This boundary does not claim the adapter
   controls Mix compilation failures that happen before adapter entry.

   Runtime finalization: `Hering.Runtime.close/1` is the authoritative one-time
   finalization operation; `snapshot/1` is diagnostic only. `Session.finish/2`
   (`{:error, {:finalization_failed, reason}}`) and
   `MixAdapter.finish_project/2` (`Mix.Error`) consume finalized counts exactly
   once and never build or write a report from a failed close (invalidated,
   stopped, closed or registry-lost run). The admission boundary is finalized
   when close marks the run closing: records already in flight are waited for
   and included, records arriving after the boundary are ignored and never
   raise in user code. A known writer process that is still alive at close
   (other than the finalizing caller and the registry owner) makes strict
   `Runtime.close/1` fail closed with `{:error, {:incomplete, {:active_writers,
   pids}}}`; the two report paths call `Runtime.finalize/1` instead so counts
   remain available but every metric is marked `"incomplete"` with a stderr
   reason (`active writer process(es) may still record hits after
   finalization`) and strict gates reject the report. Spawned/linked/monitored
   child tasks that are part of the measured run should be joined before
   finalization. Mix test or fixture completion alone does not prove arbitrary
   application processes (for example supervised application servers) have
   stopped, and hits from processes that outlive the boundary are not admitted.
   Finalization waits for admitted in-flight writers and collects counts in the
   claiming caller after an atomic registry claim, not inside the shared
   GenServer; a suspended/killed writer that left the in-flight count nonzero
   makes finalization fail closed without blocking unrelated registry
   starts/releases. `active_writers` lists only known writer processes that
   registered admitted hits and are still alive (excluding the finalizer and
   registry owner); a live process that has not yet written is not listed and
   is not proof of quiescence. Explicit token reuse is supported: after a run
   closes and a newer run reserves the same token string, an old embedded token
   string (or a late record from a process that never wrote before) can count
   into the newer run. Token-generation/auth changes require a separate
   contract decision.

## Seeded mutant checks

Two failure classes are seeded as mutants of otherwise valid reports and must
be killed by the evidence layer:

- **Wrong denominator**: a report whose `summary` total/percent disagrees with
  its `sites` inventory is rejected by `Hering.Gate.evaluate/2` and
  `mix hering.gate` (argument error, non-gate exit code), and
  `Hering.Diagnostics.uncovered/1` still derives evidence from the site
  inventory. See `test/integration/agent_test.exs`.
- **Unknown/incomplete completeness**: a 100% report marked `unknown` or
  `incomplete` fails the strict gate (exit 3) rather than passing; diagnostics
  and LCOV/Cobertura exports remain usable projections of partial reports but
  are not evidence of completeness.
- **Swapped branch outcome**: swapping `hits` between `then` and `else` branch
  sites leaves counts and percentages identical (summary-only gates cannot see
  it). Outcome-level uncovered evidence differs (`outcome: "else"` vs
  `"then"`), which is what the independent fixture expectations in
  `harness/fixtures/decisions.json` check.

## Independent regression and release evidence (WP22)

`test/integration/release_evidence_test.exs` adds independent regression
fixtures and negative controls without changing `harness/check.py` or
`harness/fixtures/decisions.json`:

- hand-authored branch/condition expectations catch a report with a missing
  branch site even when its summary is re-derived; a fresh complete fixture
  passes strict gate checks with verified provenance;
- an `unknown` completeness report fails with `unknown_completeness`;
- a tail-call degradation detector separates baseline tail recursion from a
  deliberately post-call-wrapped non-tail control;
- a barrier-started 20-way same-token race accepts exactly one winner and a
  simulated two-winner non-atomic control fails the same check;
- a failed worker compilation with a pre-existing stale report publishes no
  report and removes the stale artifact;
- a stale source edit fails `Report.verify_sources/2` and the strict gate.

CI on both runtime matrix pairs records `commit`, Elixir/OTP/ERTS and Python
versions in `release-trace.txt` and uploads it with the validated Hering
report. Full pinned core benchmark evidence for WP12/WP22/release verification
is stored under `.hering/evidence/WP22/` with exact commit/runtime metadata in
`docs/ECOSYSTEM_BENCHMARK.md`; ordinary per-WP acceptance uses local
deterministic fixtures instead. Independent reviewer acceptance is required;
the implementer does not self-approve, publish or merge protected branches.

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
