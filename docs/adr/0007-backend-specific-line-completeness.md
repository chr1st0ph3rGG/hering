# ADR 0007: Backend-specific line completeness

- Status: **accepted — Option 1 selected by owner.** Implemented in this
  change without report-schema change; legacy adapter/session behavior and
  strict gate policy remain unchanged.
- Date: 2026-12-31
- Scope: issue #54 evaluation and implementation at commit `9896b6c`;
  prerequisites #52 (same source manifest) and #53 (normal run completion) are
  merged.
- Decisions: reference evidence is validated against the complete report
  manifest; missing/unverifiable reference accounting fails closed with no
  report; the separate-reference `line` metric is not downgraded by Hering AST
  `unsupported`/`excluded` metadata or live Hering writers; legacy
  adapter/session path still marks all five metrics incomplete on active
  writers and keeps statement-derived line completeness.
- Evidence (ignored): `.hering/evidence/issue54.md` and the reproduced fixture
  projects/reports under `.hering/evidence/issue54/` (commands and observed
  values are recorded in the evidence note).

## Question

Since WP40 the standalone `mix hering` line metric is measured by an isolated
unmodified Mix `mix test --cover` reference run, while statement, function,
branch and condition still come from Hering's source-AST instrumentation. Can
per-metric completeness distinguish validity of the independent reference line
measurement from the four Hering AST metrics without schema or policy changes,
while preserving legacy adapter/session behavior and strict gate guarantees?

## Reproduced unnecessary incomplete line claims

Two standalone `mix hering --seed 1` runs on Elixir 1.20.5 / OTP 28.5
reproduce the current conservatism. Both published a report with the
separate-reference provenance identity
(`line_backend = "otp_cover_separate_run"`), valid reference line sites, and
differing unnecessary `line = "incomplete"` causes.

| Reproduction | Source / test | Report completeness | Observed reason |
| --- | --- | --- | --- |
| Default argument expression | `def greet(name \\ String.upcase("issue54"))` plus one test | `line=incomplete`, `statement=incomplete`, `function/branch/condition=complete` | Hering AST emits one `unsupported` entry `kind=statement` (`default argument expressions...`); `MixAdapter.finish_project/2` maps that entry onto the reference line metric. Reference line site count is 3 lines (2 covered). |
| Active Hering writer | Clean module with one `if`; test spawns an unlinked process that calls the module, signals, and sleeps forever | all five metrics `incomplete`; stderr reports 1 active writer | `Report.mark_active_writers/2` overwrites all five metrics, although the reference line run already finished in a separate isolated BEAM and no `unsupported` entries exist. Reference line site count is 1/1 (100%). |

In both runs a line-only gate at 50% (required `line` only) fails with
`incomplete_metric` solely because of the unnecessary `line = "incomplete"`;
with `strict_unsupported: true` the default-argument run still fails separately
on the statement `unsupported_coverage` failure and the active-writer run still
fails on the four AST metrics. Thus the strict gate guarantee is already
independent of the line-completeness claim.

## Current metadata-to-backend mapping

| Metadata / condition | Producer and current effect | Applies to Hering four AST metrics? | Applies to separate `:cover` reference line? |
| --- | --- | --- | --- |
| `unsupported` `kind=statement` (default argument expressions; no current `line` entries are emitted by `Instrumenter`) | `Instrumenter.build_completeness/2` maps legacy `line` completeness to `line`/`statement` entries because legacy line sites are derived from statements; `MixAdapter.finish_project/2` lines 170–180 repeats that check when `line_sites` is supplied | Yes (statement metric; legacy derived line counts depend on statements). No current `line`-kind `unsupported` producer exists. | **No.** The `:cover` reference measures executable lines from compiled unmodified beams; a Hering AST default-argument limitation does not remove reference line inventory or counts. |
| `unsupported` `kind=branch` and `kind=condition` (macro definitions/expansion, guards, `with`, `try`, `receive`, `for`, compile-time/module-level decisions, opaque boundaries, quote options/evaluation, tail-position condition) | `Instrumenter` source-AST traversal; `build_completeness/2` sets branch/condition incomplete/unknown | Yes, branch/condition (plus global `strict_unsupported` gate failure when any entry exists) | **No.** Already ignored by standalone line computation; must remain ignored for line completeness (the entries still fail strict gate globally). |
| `unsupported` `kind=line` or `kind=function` | Schema allows them; `Instrumenter` currently emits neither | If present, an entry of that kind still fails strict unsupported gate; function completeness only depends on `function` kind in `Instrumenter` | No Hering AST `unsupported` entry should reduce reference line completeness; reference-side missing/unverifiable line evidence must be represented by its own evidence/status instead. |
| `excluded` entry (current sole producer: `lib/hering/runtime.ex` with `kind=line`, reason `Hering.Runtime is the hit counter runtime; instrumenting it would recurse`) | `MixAdapter.instrument_sources/3` skips the file from Hering instrumentation; `aggregate_completeness/2` makes **all** metrics `unknown` when `excluded != []`; standalone reference path currently overwrites `line` afterwards | Yes for legacy adapter/session all-metric unknown and for Hering's four metrics (the AST inventory lacks that file) | **No.** Baseline Mix `:cover` runs unmodified code and measures `lib/hering/runtime.ex`; current self-coverage report contains 93 reference line sites for that file. The metadata `kind=line` describes an AST instrumentation exclusion, not an exclusion from reference line scope. |
| Active Hering runtime writer PIDs (`Report.mark_active_writers/2`) | `Runtime.finalize/1` reports known writer processes still alive; `Report.finalize/2` sets all five completeness entries to `incomplete` and prints a stderr notice | Yes: late Hering AST hits could still change statement/function/branch/condition counts (and legacy statement-derived line counts) | **No.** The isolated reference BEAM has exited and its exported coverdata was analyzed before report finalization; live Hering writers cannot change reference line sites or counts. |
| Reference measurement validity (`LineCoverage.Reference.sites/3`, isolated baseline artifacts, equal test result sets) | Import/mapping/calls-coverage validation currently fails closed with no report; baseline/worker result sets must match before worker report finalization | No (line backend only) | **Yes**, this is the only source of reference line validity. Missing/malformed/unmapped reference data already fails closed. |

The current code has only two line-completeness overrides for the standalone
run: `MixAdapter.finish_project/2` derives `line` from AST `state.unsupported`
(`line`/`statement` kinds), and `Report.mark_active_writers/2` overwrites all
five metrics. Excluded metadata does not currently reduce standalone reference
line completeness, only legacy/aggregate completeness.

## Why "the reference produced a result" is not enough for `complete`

The current `finish_project/2` branch claims `line = "complete"` whenever
`line_sites` is a list and no AST `line`/`statement` unsupported entry exists.
That does not yet prove the reference measured the whole report manifest:

- `LineCoverage.Reference.sites/3` returns only flat line sites. It maps every
  imported `:cover` module to a source file and fails closed on unmapped or
  malformed modules, but it discards the per-module inventory. A module that
  exists in coverdata with only synthetic line 0 (for example an empty module)
  is indistinguishable in `line_sites` from a module that was never reported.
  The worker filters sites to the report manifest but does not verify that
  every manifest module/file is accounted for by the reference result.
- Source-identity binding between the reference and worker runs is tracked
  separately in issue #52; normal baseline exit validation is tracked in issue
  #53. Until those are enforced, matching line data cannot be assumed to
  correspond to the report's source bytes and a normally completed reference
  run.
- `:cover` modules outside the Elixir manifest (for example `src/*.erl`) are
  outside the declared report scope per SPEC and are intentionally excluded
  from canonical line sites; that declared scope exclusion is not a
  completeness failure, but it also cannot be used to infer coverage of
  manifest files.

## Recommended option: backend-aware internal completeness with explicit reference evidence

No report schema change and no new report keys: compute the existing
`completeness["line"]` from explicit reference evidence instead of AST
metadata.

1. **Reference evidence object (internal controller/worker staging):** have
   `LineCoverage.Reference` return (or expose alongside) the line sites plus
   the mapped module→project-relative-file inventory and validation status.
   Keep existing fail-closed failures (missing/unimportable coverdata, unmapped
   modules, calls/coverage mismatch, malformed records) publishing no report.
   In the worker, require the reference inventory to account for every manifest
   file/module expected from `state` (including `Hering.Runtime`), matching the
   report manifest. An explicitly reported module with only line 0 is
   accounted for; a manifest module absent from reference coverage is missing
   line evidence and must not yield `line = "complete"` (recommended: fail
   closed with no report, or at minimum `unknown`; owner decision below).
2. **Explicit complete conditions:** `line = "complete"` only when the reference
   evidence is structurally valid, every manifest module/file is accounted for,
   source identity is bound to the report manifest (#52), and the reference run
   completed normally (#53, while preserving equal completed failing suites).
   Until #52/#53 are in place, do not introduce a complete line claim based on
   the current incomplete reference guarantee. Missing/unverifiable evidence
   stays non-complete and continues to fail required/thresholded gates.
3. **Backend-scoped completeness computation:** `MixAdapter.finish_project/2`
   accepts explicit reference line completeness/evidence from the worker and
   does not inspect AST `unsupported` `line`/`statement` entries or AST
   `excluded` entries for it. If `line_sites` is supplied without explicit
   reference evidence, default line to `unknown` (never `complete` merely
   because a site list exists). Legacy calls without `line_sites` keep the
   existing `state.completeness` calculation unchanged, including excluded
   `unknown`.
4. **Backend-scoped active-writer downgrade:** `Report.finalize/2` /
   `mark_active_writers/2` mark only metrics that can still change due to late
   Hering hits: statement/function/branch/condition when a separate reference
   line is present, and all five metrics in legacy/no-reference mode. The line
   entry supplied by a completed isolated reference run stays unchanged; the
   stderr active-writer notice remains.
5. **No strict-gate weakening:** `Report.validate!/1`, gate policy, schema and
   provenance identities remain unchanged. AST `unsupported` entries still
   fail `strict_unsupported` gates and still make their own metrics
   incomplete/unknown; `line` can pass a line threshold only when the reference
   line evidence itself is verified complete. Merge/diff behavior for
   mixed-identity or incomplete reports is unchanged. Legacy adapter/session
   reports keep their prior completeness and active-writer behavior.

### Trade-offs

- Pros: no schema or provenance change; reuses the existing per-metric
  completeness map; removes the two reproduced false negatives; keeps legacy
  semantics isolated; adds positive evidence accounting instead of trusting a
  non-empty result list.
- Cons: the shared `unsupported`/`excluded` arrays remain unlabeled by backend,
  so documentation and code must maintain the mapping (the `excluded` entry
  with `kind=line` is semantically an AST exclusion, not a reference-line
  exclusion); implementation must wait for #52/#53 prerequisites to make a
  truthful `complete` claim; internal `Reference`, worker staging and
  `Report.finalize` options need focused tests.

## Alternative options

### Option 2: add explicit backend tags/evidence to the report schema

Add a backend/evidence field to `unsupported`/`excluded` entries or a new
per-metric evidence object (schema version change or validated optional field).
Pros: machine-readable backend attribution for every entry; no consumer
inference from provenance. Cons: changes canonical schema/merge/diff/gate/HTML/
export and benchmark projections, requires versioning/compatibility policy and
owner approval of a much larger contract change; unnecessary for the
completeness computation itself.

### Option 3: keep current conservative behavior

Leave line completeness coupled to AST `statement` unsupported and active
writers, and document the mapping only. Pros: zero behavior/risk change;
current behavior is conservative (not a dangerous false positive); no decision
needed now. Cons: retains the reproduced unnecessary `line = "incomplete"`
claims and line-only gate failures even when the independent reference line
measurement is valid; the misleading `excluded kind=line` and strict coupling
remain.

## Implementation (Option 1, accepted)

- `Hering.LineCoverage.Reference.evidence/3` returns the canonical line sites
  plus the reference module→project-relative-file mapping;
  `Reference.validate_manifest/3` requires every manifest file and expected
  module to be accounted for by that reference mapping and rejects missing or
  mismatched modules. The controller stages this evidence and the worker fails
  closed with no report when it is unavailable or does not account for the
  manifest.
- `Worker.reference_line_data/2` now derives `line = "complete"` only from
  validated reference accounting (with the source-manifest and completion
  guarantees from #52/#53 already enforced before report finalization).
- `MixAdapter.finish_project/2` accepts explicit `:line_completeness` for
  reference line sites and defaults to `"unknown"` when omitted, so a
  non-empty site list never implies `"complete"`. Legacy calls without
  `:line_sites` keep the previous statement-derived completeness calculation.
- `Report.finalize/2` / `mark_active_writers/2` preserve the explicit
  reference `line` completeness while downgrading
  statement/function/branch/condition on active writers; legacy finalization
  still marks all five metrics `incomplete`.
- Regression coverage: `test/hering/line_coverage_reference_test.exs`,
  `test/hering/report_test.exs` (legacy and reference active writers),
  `test/integration/mix_test.exs` (AST default-argument unsupported and active
  writer standalone runs, explicit line-completeness finalization).

## Owner decision requested (recorded before implementation)

1. Choose Option 1 (recommended), Option 2 or Option 3. **Selected: Option 1.**
2. If Option 1: confirm that implementation should wait for #52 (same source
   manifest) and #53 (normal baseline/worker completion) before claiming
   `line = "complete"`. **#52/#53 merged before implementation.**
3. If Option 1: choose fail-closed no-report versus `line = "unknown"` when a
   valid reference result does not account for a manifest module/file.
   **Selected: fail closed with no report** (the `MixAdapter` fallback for
   unaccompanied site lists remains `"unknown"`).
