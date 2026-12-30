# WP40: Native Line Coverage Parity Implementation Plan

> **For agentic workers:** Follow AGENTS.md. Use superpowers:subagent-driven-development or superpowers:executing-plans for owner-approved implementation. Execute each step in order and record evidence before proceeding.

**Status:** Proposed WP40 / P0 for the intended Hex release, at the owner's explicit request for line coverage equivalent to OTP :cover. Based on main at `aea3c011360367a1a316154a20ab4f1679cdd67d`. No implementation, acceptance, production dependency change, or package publication is authorized by this plan alone.

**Goal:** A user migrating from Mix's default :cover-backed line coverage to Hering receives the same line-coverage inventory and covered/uncovered results, plus Hering's independent statement, function-clause, branch and condition coverage. Demonstrate parity on both supported runtime pairs and the existing pinned core ecosystem corpus.

**Architecture:** Keep the accepted Source-AST architecture for the four additional metrics and the standalone worker's isolation. Investigate an independent native line measurement backend for the line metric only. The existing statement-derived line metric is not :cover-equivalent by definition; do not make a parity claim without measured evidence. Prefer OTP's public native line counters if a bounded feasibility spike proves equivalence; :cover remains an independent test oracle unless the owner explicitly approves a production dependency exception.

**Tech stack:** Elixir, OTP 27/28, Mix, ExUnit, Linux, existing independent Python ecosystem harness.

**Spec:** [Product contract](../../SPEC.md), [ADR 0001](../../adr/0001-instrumentation.md), [ADR 0004](../../adr/0004-compiler-assisted-instrumentation.md), [support matrix](../../SUPPORT.md), [ecosystem benchmark](../../ECOSYSTEM_BENCHMARK.md), [previous results](../../ECOSYSTEM_BENCHMARK_RESULTS.md).

**Depends:** WP12/WP22 benchmark infrastructure, WP17/WP18 worker lifecycle, WP21/WP33 evidence identity, and WP36-WP39 disposition before final release evidence (run the investigation independently when appropriate).

## Global constraints

- The owner requires :cover line parity before the Hex release. This is a new bounded product requirement, not evidence that the previous statement-derived line metric was defective under its existing contract.
- SPEC.md currently defines line coverage from supported statement sites and excludes production dependency on :cover. Changes to that contract, report semantics/schema, metric identity, merge policy, or public APIs require an explicit owner decision. This plan is not a silent amendment to accepted criteria. Do not edit the owner-controlled harness expectations or register WP40 in harness/work-packages.json without approval.
- Keep existing statement, function, branch and condition inventory, IDs, exact finalized hits, unsupported/unknown evidence, and semantic fidelity intact. Do not derive those four metrics from line coverage.
- No compiler fork, private compiler mutation, global VM patch, speculative macro expansion, duplicate target compilation or invisible extra test-suite execution. The intended normal command remains one observable run of `mix hering` in the worker. If a separate baseline/native run would be required in production, stop for owner approval; report separate execution evidence honestly.
- Use Elixir 1.18.4/OTP 27.3.4 and Elixir 1.20.5/OTP 28.5 (or separately approved equivalent tested pairs). Preserve Linux-first compatibility and ordinary CI.
- Preserve user code values, exceptions, side effects, test selection, short-circuiting, tail behavior, build isolation and atomic report publication. No source modifications in place, no network dependency to measure coverage.
- Compare independent oracle outputs, not percentages alone. Unknown, unsupported, unmapped, missing, or incompatible evidence must not be presented as parity. Do not mask differences by excluding lines or changing the benchmark corpus.
- Work on the actual implementation base at execution; check WP36-WP39 for overlapping changes. No broad refactors.
- Completion is finite: the explicit parity gate below passes on the bounded corpus and fixtures, existing ordinary gates pass, and the owner accepts the documented limits. No claim of universal equivalence for arbitrary Elixir, other OTP versions or unsupported lifecycle combinations.

## WP40.1: Freeze the line parity contract and independent oracle

**Files:** benchmarks/ecosystem/export_native.exs, benchmarks/ecosystem/compare.py, benchmarks/ecosystem/test_compare.py, benchmarks/ecosystem/test_runner.py, benchmarks/ecosystem/report.schema.json only if approved, docs/ECOSYSTEM_BENCHMARK.md.

**Interfaces:** Reuse the current independent native export and canonical report consumer. Preserve existing common-line diagnostics and old benchmark result interpretation; add an explicit full-parity verdict separate from the existing comparability classification.

- [ ] Record the existing results as historical evidence: WP22 uses common file/line identities, with 44 documented covered/uncovered disagreements and different denominators. Do not reuse historical data as current parity evidence.
- [ ] Define the reference as the default Mix :cover-backed run with identical source bytes, module scope, ExUnit options, frozen dependency/build inputs and runtime. Use real `:cover.analyse(module, :coverage, :line)` and `:cover.analyse(module, :calls, :line)` results from the unmodified baseline application. Check the actual reference inventory and summary, including zero-hit executable lines, rather than deriving or synthesizing it from Hering's inventory.
- [ ] Define the primary comparison key as project-relative source file plus 1-based line, retaining module identity in raw evidence. The existing exporter sums calls from modules mapped to the same file/line; validate the aggregation against the oracle. Add a fixture with multiple modules or clauses sharing a source line. If Mix's module-based summary and Hering's file/line summary diverge by design, record both and seek a narrow contract decision before changing schema or IDs; never compare unlike denominators or silently drop a module.
- [ ] Add independent comparator tests for identical complete inventories including zero-hit lines; equal percentages with different covered lines; equal common-line results with a native-only or Hering-only line; equal covered/uncovered but unequal call counts; and missing/malformed/unmapped native evidence. The first case passes. The other cases fail the applicable parity checks or are explicitly inconclusive. Reject an empty intersection as proof of parity. A verified truly empty inventory is separately not applicable.
- [ ] Implement the independent full-parity verdict only after the comparator tests fail as expected: preserve native-only and Hering-only line sets, covered/uncovered mismatches, exact count mismatches, native and Hering covered/total counts, and strict equality of the integer numerator and denominator. Percent is derived, not compared with tolerance to hide different counts. Oracle errors, incomplete native module mapping or unequal test events cannot yield a passing verdict.
- [ ] Run `python3 -m unittest discover -s benchmarks/ecosystem -p 'test_*.py'` and record results. Use the existing runner dry-run to demonstrate both pinned profiles remain unchanged. Preserve existing benchmark classification and independent acceptance harness.

**Acceptance:** The oracle distinguishes inventory parity, covered/uncovered parity and hit-count parity independently. All negative controls are rejected; a common-line comparison alone can never satisfy WP40.

## WP40.2: Bounded native line backend feasibility spike (decision gate)

**Files:** experiments/line_coverage_parity/ (new bounded research spike), existing independent oracle, docs/adr/0006-line-coverage-parity.md (proposed decision record).

**Interfaces:** No production API or schema changes during the spike. Use publicly documented OTP native coverage facilities available on each tested runtime, such as `line_coverage`, `code:set_coverage_mode/1` and `code:get_coverage/2` after confirming the supported options and counter semantics on the two actual pairs.

- [ ] Build a small deterministic fixture suite with independent expected behavior: unused modules/functions and zero-hit lines; multiple expressions on one line; multiline if/cond conditions and unselected arms; case and guards; short circuit and exceptions; macros/generated functions; multiple modules and nested/protocol implementation source mappings; compile-time side effects (including a compile-time call into measured code); selected tests and concurrent joined writers. Use valid source and record plain baseline results before instrumentation.
- [ ] For each fixture compare three isolated modes: plain Mix :cover oracle; public native line counters on ordinary compiled code (without :cover instrumenting that run); public native line counters on the actual Hering-instrumented compilation path. Record exact original file/module/line mappings, executable zero-hit line sets, counts, test results, compile-time side effects and reset/start/end boundaries.
- [ ] Establish how native line coverage is enabled before code loading, how the executable inventory is obtained for modules not called, and how counters are reset at the same measurement boundary as Mix :cover. Use the worker's existing compiler scheduling. Explicitly test whether inserted Hering calls or generated AST change the native denominator, coverage status, or counts; parity of native counters on ordinary code alone is not sufficient.
- [ ] Run the fixture spike on both pinned runtime pairs, plus a bounded existing Jason smoke comparison to cover the known compile-time disagreement. Capture actual native capabilities and raw evidence; do not infer OTP 27 behavior from OTP 28 or vice versa.
- [ ] Write ADR 0006 with one of two outcomes:
  - **GO:** A native line-only path demonstrates parity on both pairs in the production-like worker, including zero-hit inventory and normal single test execution. Propose the minimal integration and schema/metric-version plan; document the exact measured count semantics and mapping.
  - **NO-GO:** Explain the specific observed limitations (e.g. generated AST changes native lines, unavailable counter API, mapping ambiguity), with reproduction. Propose only a bounded next decision: permit a :cover-backed line-only reference path if feasible, an explicitly separate reference run with its own evidence if required, or retain the existing metric without a parity claim. Do not implement any alternative or weaken the release gate without owner approval.
- [ ] Present the ADR and evidence to the owner before changing SPEC.md, canonical metric semantics, production dependency policy, or public interfaces. Stop at this decision gate until approved.

**Acceptance:** A reproducible GO/NO-GO result on both runtime pairs, not a speculative design. A NO-GO is a valid research result but does not satisfy the owner's Hex release parity condition.

## WP40.3: Integrate the approved line-only backend (conditional on GO/owner approval)

**Files:** lib/hering/mix_adapter.ex, lib/hering/execution/worker.ex, lib/hering/report.ex, lib/hering/instrumenter.ex only where needed for the line inventory boundary, lib/hering/session.ex for fixture agreement, lib/hering/merge.ex, lib/hering/export/ and lib/hering/diff.ex only where line semantics demonstrably require changes; focused tests in test/hering/ and test/integration/. Exact module/API changes are pinned in the approved ADR.

**Interfaces:** Keep the public `mix hering` report's four non-line metrics and supported values/hits unchanged. The default `summary.line` for the supported release path must describe genuine measured :cover-compatible line evidence, not a renamed statement sum. If legacy statement-derived and native line semantics coexist, make their identities explicit; never silently merge incompatible measurements.

- [ ] Write production-path integration regressions using the fixtures from WP40.2 and independent :cover baseline artifacts. Assert exact executable line identity sets (including zero-hit lines), identical covered/uncovered status and covered/total counts; assert call-count equality wherever line hits are promised :cover-compatible. Include LCOV/Cobertura/HTML and gate consumers for the approved line semantics, plus shard merge and source/build identity compatibility.
- [ ] Assert identical canonical inventories, site IDs, supported hits and completeness for the four non-line metrics before/after integration on deterministic fixtures. For the worker and any supported adapter path, verify one suite invocation, matching test results, compile-time side effects and no changes to original build artifacts. Preserve or explicitly document the separate in-process adapter lifecycle boundary; do not claim parity there unless tested.
- [ ] Implement the smallest approved independent line collector and report-finalization path; read actual measured counters. Do not use statement hit sums as a silent substitute for missing native evidence, fabricate coverage of unexecuted lines, or rewrite the other metric backends.
- [ ] Preserve the canonical report invariants for source paths/hash, nonnegative counts, deterministic IDs, zero denominators and strict completeness. Missing native data must yield explicit unavailable/incomplete evidence or a failed run according to the approved ADR. It must not pass a strict line gate. Preserve publication ownership and stale artifact behavior.
- [ ] Update SPEC.md and report/measurement identity only as explicitly approved. Document legacy report behavior and how incompatible line measurement semantics are rejected or migrated on merge. Verify exports, gate thresholds, diagnostics and changed-line evaluation do not silently interpret one line methodology as another. No unrelated schema or CLI rewrite.
- [ ] Run focused red/green tests and ordinary CI gates on both pairs. Record the exact commit, fixtures, raw oracle outputs, and independent expected counts in .hering/evidence/WP40.md and .hering/evidence/wp40/.

**Acceptance:** The approved production path measures the reference line semantics, not an approximation; the independent fixture regressions and existing four-metric acceptance controls pass. A documented unsupported fallback is not line parity and cannot satisfy the release condition.

## WP40.4: Full core ecosystem release parity verification

**Files:** benchmarks/ecosystem/ existing runner, pinned projects.json, raw evidence, docs/ECOSYSTEM_BENCHMARK_RESULTS.md and README.md (verified claims only).

- [ ] Run the full pinned core benchmark on Elixir 1.18.4/OTP 27.3.4 and 1.20.5/OTP 28.5 (Decimal, Jason, Plug, NimbleParsec; three repetitions each; unchanged pins and same frozen dependency setup). Run using a clean exact candidate commit. Commands per runtime:

```sh
python3 -m unittest discover -s benchmarks/ecosystem -p 'test_*.py'
python3 benchmarks/ecosystem/runner.py \
  --manifest benchmarks/ecosystem/projects.json \
  --profile core --repetitions 3 --timeout 120 \
  --out .hering/evidence/WP40/core-<runtime-label>
```

- [ ] Evaluate every comparable native/Hering repetition pair using the full-parity verdict, not just runner exit 0 or the intersection metric. Retain the baseline mode, test-event validation, source/lockfile fingerprints and raw files. Property-test input variability or flaky results must be handled transparently: record inconclusive pairs and use reproducible equivalent inputs/seed controls where supported, without changing upstream source/tests or deleting inconvenient runs. An inconclusive required comparison is not a pass.
- [ ] Publish per-project, per-runtime, per-repetition counts: native executable/covered/uncovered and Hering executable/covered/uncovered; native-only lines, Hering-only lines, status disagreements and exact call-count disagreements; report any module-to-source mapping error. Compare original and new non-line evidence using deterministic fixtures and appropriate matched benchmark runs, preserving existing metric semantics. No strict all-metrics completeness claim is required for these known best-effort corpus projects.
- [ ] Run established ordinary release gates on the final candidate on both pairs: `mix format --check-formatted`, `mix compile --warnings-as-errors`, `mix test`, `python3 harness/check.py --self-test`, `python3 harness/check.py --verify`, `mix hering`, `mix hering.html`, and `mix test test/integration/release_evidence_test.exs test/hering/fidelity_test.exs test/hering/gate_test.exs`. If benchmark code changes, retain the independent comparator negative controls.
- [ ] Obtain independent review of the final evidence; update README and the support/benchmark documentation to describe the actual line reference, tested scope and limits, without claiming complete arbitrary-Elixir coverage. Do not publish a Hex package or self-approve release.

## WP40 acceptance and stopping rule

For the supported standalone Hering path, every required valid deterministic fixture and all required paired core runs on both runtime pairs must have:

1. Zero native-only or Hering-only executable line identities, under the explicitly approved same-scope aggregation.
2. Zero covered/uncovered disagreements and equal covered/total integers, hence equal line coverage percentages.
3. Zero hit-count disagreements if the release presents line hit counts as :cover-equivalent; distinguish call-count semantics explicitly in the ADR and release docs rather than silently relaxing the requirement. If exact counts cannot be demonstrated, an owner decision is required before claiming parity.
4. No mapping failures, invalid reports, inconclusive required comparisons, or semantic/test-result divergences that prevent validation.
5. The existing four non-line metrics, independent acceptance requirements and ordinary gates remain intact; no new dependencies or architectural changes outside the approved ADR.

This is the owner's explicit additional criterion for Hex publication. A failing or inconclusive result means line parity has not been demonstrated, not that every other aspect of Hering is defective. Stop after the agreed bounded proof or report the concrete unresolved choice to the owner. Do not expand WP40 into general compiler completeness, MC/DC, unsupported language adapters or unrelated refactors.
