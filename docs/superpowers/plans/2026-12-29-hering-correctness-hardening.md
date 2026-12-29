# Hering Correctness Hardening Implementation Plan (WP15-WP23)

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Status:** Registered implementation backlog. No package is accepted by this document; proposed public contract changes still require explicit owner review. Do not edit the owner-controlled `harness/work-packages.json`, `docs/SPEC.md`, `AGENTS.md` or existing oracle expectations without approval.

**Goal:** Make Hering safe to use as an independent CI coverage engine, without altering program behavior or silently accepting incomplete or stale measurements.

**Architecture:** Separate execution and measurement lifecycles; preserve the real Mix compilation lifecycle; introduce conservative, compiler-context-aware instrumentation and evidence of completeness and source identity. Improve report construction only after the correctness contracts are fixed.

**Tech Stack:** Elixir, OTP/BEAM, ETS, Mix, ExUnit, existing independent Python oracle. No new required production dependencies.

**Spec:** `docs/SPEC.md`; `docs/SUPPORT.md`; existing WP00-WP14 in `harness/work-packages.json`. Findings are based on static review of `191a08aa0caea04d313ed1895b7a72270d679838`; reproducers below must be executed before any defect is considered empirically confirmed.

## Global constraints

- Maintain the existing Elixir 1.18/OTP 27 and Elixir 1.20/OTP 28 CI pairs. Keep the product implementation in Elixir.
- No production dependency on `:cover`, no source files rewritten in place, no production build contamination, no weakening oracle or existing gates.
- Never infer unsupported coverage as covered, uncovered with invented denominator, or 100%. Preserve exact integer counts and deterministic source inventory.
- Preserve values, selected clauses, exception classes/messages, side effect order, short circuit behavior and tail calls. Unknown constructs must not be rewritten speculatively.
- Keep public signatures unless a separately approved contract change is required. Proposed schema v2 below needs explicit owner approval; legacy schema v1 must never silently become proof of completeness or freshness.
- One accepted WP at a time; dependencies must be accepted. All P0 packages block a production-ready release. WP23 is not a release blocker. WP11 product expansion remains deferred until P0 acceptance.
- One commit per WP. No unrelated refactor. Do not self-approve acceptance. Preserve evidence in `.hering/evidence/<WP>/` (ignored).

## Review focus

- Unknown imported or qualified macros, piped constructs, alias shadowing and compile-time AST must not change behavior or silently disappear from the inventory (WP19).
- A running process or live module cannot be destroyed or replaced across sessions; failed compilation and timed-out child runs cannot poison a later run (WP17-WP18).
- Duplicate explicit tokens, stale handles, late hits and snapshots during concurrent execution must not corrupt counts or throw new exceptions into application code (WP16).
- A 100% report may still be incomplete, not applicable or stale (WP15, WP21, WP22).
- Tail recursion in Boolean RHS must not grow application stack compared with baseline (WP20).

## Common red-green and acceptance sequence (every package)

- [ ] Add named regressions using independently stated expected results; run focused tests on the unmodified implementation and record actual failure. If a proposed bug cannot be reproduced, document why and stop for review before changing behavior.
- [ ] Implement the smallest correction within the stated paths and contract; run focused tests again and record actual exit code/output.
- [ ] Run `mix format --check-formatted`, `mix compile --warnings-as-errors`, `mix test`, `python3 harness/check.py --self-test`, `python3 harness/check.py --verify`, `mix hering` on both supported CI pairs. Re-run ordinary cumulative correctness gates. Do not run the external ecosystem benchmark per WP; full core benchmark evidence is required at WP22, not at each intermediate acceptance. For concrete compatibility risks, use local deterministic fixtures first; optionally run a bounded targeted upstream smoke test. Do not mark unavailable verification as passing.
- [ ] Record WP ID, commit SHA, changed files, commands and exit codes, exact fixture evidence, known limitations and blockers. Commit separately; request independent acceptance.

## WP15 / P0 - Explicit completeness and fail-closed gate contract

**Depends:** WP13, WP14. **Files:** `lib/hering/report.ex`, `lib/hering/gate.ex`, `lib/hering/diff.ex`, `lib/hering/merge.ex`, `lib/mix/tasks/hering.gate.ex`, `test/hering/{report,gate,diff,merge}_test.exs`, `docs/AGENT_INTEGRATION.md`.

**Produces (proposed owner-approved schema change):** Schema v2 report with `completeness` object keyed by standard metric, each value `complete`, `incomplete` or `unknown`. A `complete` claim must be produced only by an accepted instrumentation path with evidence; absence of unsupported entries is insufficient. V1 remains readable for diagnostics and is treated as unknown for strict gating. The existing independent `mix hering.contract` oracle explicitly checks schema v1; preserve its compatibility output from the same real engine, without modifying oracle expectations. Any oracle/schema migration requires separate owner approval. Gate result carries completeness and failure reasons; existing CLI exit contract remains 0/pass, 3/policy failure, 1/invalid input or infrastructure error.

- [ ] Add `strict_gate_rejects_unknown_even_at_100_percent`: all existing required metrics have nonzero denominators and 100% hits; no unsupported entries; completeness unknown => exit 3, not PASSED. Add tests for incomplete, complete, v1, malformed/missing v2 completeness, contradictory unsupported entries and unknown merge input. Assert no missing fields silently default to complete.
- [ ] Obtain explicit approval of schema and migration design before implementation. Define conservative aggregation: any incomplete shard => incomplete, otherwise any unknown => unknown, only all complete => complete. Diff completeness cannot exceed report evidence even when its changed-site mapping succeeds.
- [ ] Implement validation and gate behavior; no unsupported feature receives a complete claim until WP19 provides evidence. Keep diagnostics and exports usable for partial reports, explicitly label them as such.

**Acceptance:** All tests above pass. Exact 95% threshold behavior remains unchanged for complete reports. Distinguish invalid metadata from valid but unknown/incomplete evidence. No fabricated 100% or automatic complete value.

## WP16 / P0 - OTP-owned counter lifecycle and token atomicity

**Depends:** WP02. **Files:** `lib/hering/runtime.ex`, optional new `lib/hering/runtime/registry.ex`, `test/hering/runtime_test.exs`.

**Interfaces:** Preserve `start/2`, `hit/2`, `snapshot/1`, `stop/1`; propose a separate internal `record/2` for injected code (never raises solely because a run has closed) and `close/1 -> {:ok, counts} | {:error, reason}` for finalization, with lifecycle semantics documented. Keep explicit invalid public hit calls rejectable.

- [ ] Add `duplicate_explicit_token_is_atomic`: barrier-start 20 tasks with identical token, keep winning owner alive, exactly one active run and 19 duplicate failures. Add `stale_stop_does_not_remove_reused_token`, `registry_owner_failure_is_visible`, `late_injected_hit_does_not_raise` and concurrent finalization test. Assert 20 tasks x 1000 concurrent recorded hits still yield exactly 20000 when joined before close.
- [ ] Use atomic registry reservation (`:ets.insert_new` or serialized owner operation), ownership-aware deletion and rollback. Replace anonymous infinite sleep and polling with an OTP-managed owner and explicit readiness. Clean only the intended generation of a run; distinguish stopped, unknown and invalid states. Late-injected hits must not corrupt another run; unexpected counter errors invalidate evidence instead of being silently dropped.
- [ ] Define a quiescence/close protocol: after all known writers join, final counts include every admitted hit; if remaining execution cannot be bounded, report incomplete instead of claiming exact final snapshot. Measure hot-path overhead before removing redundant `:ets.info` calls.

**Acceptance:** Race tests repeated at least 100 times with no failures; no orphan registry/table after failure, no stale handle invalidation of a new run; exact joined counts. No user-code exception caused solely by closed instrumentation.

## WP17 / P0 - Separate BEAM worker and deterministic execution lifecycle

**Depends:** WP16, WP07. **Files:** `lib/hering/session.ex`, `lib/hering/mix_adapter.ex`, `lib/mix/tasks/hering.ex`, new `lib/hering/execution/worker.ex` (if needed), `test/integration/mix_test.exs`, new `test/integration/isolation_test.exs`.

**Interfaces:** Retain `mix hering [ExUnit options]`, result report and exit-status semantics; use one disposable BEAM per coverage run. Controller receives artifacts and exit status; worker owns instrumentation state. In-process fixture APIs with module handles may be restricted to a documented isolated worker rather than claiming VM isolation; any breaking change needs owner approval.

- [ ] Add `parallel_same_module_runs_are_isolated`: two workers compile the same named module with different results/counters; both get their own expected inventory and result. Add tests for host module unaffected, thrown fixture, partial compilation, failing tests, timeout and worker crash. Assert a later run works and old output is not presented as fresh.
- [ ] Start worker with explicit Mix environment and build isolation; prohibit recursive worker spawn. Use normal exit/status and timeout/cleanup protocol; do not hard-purge caller VM modules. Make output publication atomic on successful report construction and prevent stale result reuse after abnormal termination.
- [ ] Verify `mix test --cover` adapter independently. If it cannot meet isolation guarantees, report it as unsupported for strict use rather than pretending it is equivalent to standalone worker mode.

**Acceptance:** Same-module parallel runs cannot affect each other or the caller. Timeout/crash/failing tests return correct nonzero status, preserve diagnostic evidence where available, and leave no mutated production source/BEAM or orphan worker. Public supported entry points share real instrumentation, not a fixture-only substitute.

## WP18 / P0 - Compiler lifecycle and dependency-correct instrumentation

**Depends:** WP17. **Files:** `lib/hering/mix_adapter.ex`, `lib/hering/instrumenter.ex`, `lib/mix/tasks/hering.ex`, `test/integration/mix_test.exs`, `docs/SUPPORT.md`, new `test/integration/compiler_lifecycle_test.exs`.

**Interfaces:** Standalone worker builds in dedicated coverage environment; ordinary project compilation and dependency semantics are preserved. No new user-visible APIs required.

- [ ] Create temporary real Mix projects where an alphabetically earlier file depends on a later file's macro, struct, compile hook or protocol implementation. Baseline and instrumented return values, callbacks and side effects must match. Also test multiple modules in one file, compile failure, custom `elixirc_paths`, and dependency exclusion.
- [ ] Spike and document compiler-supported instrumentation options against both CI pairs. Prefer preserving Mix dependency scheduling over sequential `Code.compile_quoted` on sorted paths. Get approval for any required compiler integration contract; reject unsupported lifecycle combinations conservatively.
- [ ] Implement the selected approach inside the isolated worker. Do not simply reorder names or blindly retry compilation; do not execute compile-time effects twice relative to equivalent baseline build semantics.

**Acceptance:** All temporary projects exhibit baseline parity; dependencies excluded, source hashes taken from original source, clean repeated builds yield the same inventory, no accidental macro version mismatch. Local lifecycle regression evidence on both supported runtime pairs is required; external benchmark refresh is deferred to WP22. Unresolved fidelity differences block acceptance.

## WP19 / P0 - Context-aware instrumentation and hygienic injected code

**Depends:** WP15, WP18. **Files:** `lib/hering/instrumenter.ex`, optional `lib/hering/instrumentation/context.ex`, `test/hering/{instrumenter,decision,fidelity}_test.exs`, `docs/SUPPORT.md`.

**Interfaces:** Preserve `Instrumenter.instrument/3`, `inventory/2`, `to_compilable/1`; produce per-metric completeness evidence for the accepted context subset. Unknown resolution => leave AST untouched and report relevant metric(s) unknown/unsupported with position and reason.

- [ ] Add `piped_if_has_branch_inventory`: `flag |> if(do: :yes, else: :no)` must yield the correct result and both branch outcomes in inventory; otherwise explicitly unsupported, never silently absent. Add differential tests using `Kernel.if`, imported and remote macros that inspect their unexpanded AST, same-name function versus macro in separate modules, macro default arity, quote/unquote, module-level `if`, guard/pattern contexts and alias shadowing (`alias Other, as: Hering`). Use a local test DSL; optional Ecto fixture is not a new production dependency.
- [ ] Resolve syntax in lexical/compiler context (module, imports, aliases, requires, macro/function distinction, pipe expansion, runtime vs compile-time, patterns/guards, quoted data). Document verified context classification on both pairs. Unknown external macro arguments must not be blindly traversed or rewritten. Fully qualify generated calls and exceptions independent of user aliases; hygiene tests must preserve behavior.
- [ ] Connect measured completeness to the report/gate contract. Claim complete only for the explicitly verified subset and metric, without changing the product denominator by silent exclusions.

**Acceptance:** Exact independent counts for recognized forms; baseline/instrumented equality for values, messages and errors; unsupported/unknown contexts explicitly visible and strict gate fails. No regression in original oracle; successful benchmark alone is not proof of completeness.

## WP20 / P0 - Tail-position semantic fidelity

**Depends:** WP19. **Files:** `lib/hering/instrumenter.ex`, `test/hering/fidelity_test.exs`, `test/hering/decision_test.exs`, `docs/SUPPORT.md`.

**Interfaces:** Same instrumenter and report contracts. Tail-sensitive predicates must preserve tail position or be explicitly classified unsupported for the affected metric.

- [ ] Add fixture `def loop(n), do: n > 0 && loop(n-1)` and corresponding `and`, `or`, `||`, nested if/case/cond, mutual recursion and exception cases. Run baseline and instrumented with 100000 calls; assert equal return and exact supported counts. Compare stack/heap behavior at equivalent recursion depths using process measurements, not merely successful return. Verify stack usage does not grow linearly for baseline-tail-recursive code.
- [ ] Carry tail-position information through traversal. Place only pre-call counters where possible; if condition result requires post-call work that cannot be measured safely, leave evaluation unchanged and mark condition measurement unavailable rather than breaking tail calls. Do not omit branch evidence that remains safely measurable.

**Acceptance:** Differential case matrix passes, no double evaluation, same short-circuit semantics, no asymptotic loss of tail-call behavior; strict gate rejects the affected metric when safe condition measurement is unavailable.

## WP21 / P0 - Report provenance and freshness verification

**Depends:** WP15, WP17, WP18. **Files:** `lib/hering/report.ex`, `lib/hering/gate.ex`, `lib/hering/diff.ex`, `lib/hering/merge.ex`, `lib/mix/tasks/hering.gate.ex`, `test/hering/{gate,diff,merge}_test.exs`, `test/integration/diff_integrity_test.exs`, `docs/AGENT_INTEGRATION.md`.

**Interfaces (proposed):** Require verified current source root, or explicit immutable snapshot identity, in strict mode; new `Report.verify_sources(report, root)` returns `:ok | {:error, reason}`; source manifest and instrumentation configuration identity form part of report provenance. Diff input must identify its target snapshot; a bare unified diff is insufficient to prove freshness by itself.

- [ ] Generate a valid report, then edit an existing measured source without changing the path, add an unreported in-scope source, remove a reported source, and evaluate against a different target tree. Assert strict gate/diff refuse each stale or unverifiable case. Add identical-source pass, wrong config mismatch, old artifact after failed run, invalid root and out-of-root/symlink tests.
- [ ] Bind report to a complete current in-scope source manifest (paths, original byte SHA256), accepted instrumentation version/config and snapshot identity. Match report and diff target, validate missing/extra source paths, do not trust a stale cached report just because its JSON validates. Preserve intentional scope exclusions with explicit reasons.
- [ ] Make merge reject provenance/config mismatch, even if site IDs happen to match; require freshness evidence at acceptance time rather than infer it from timestamp alone.

**Acceptance:** Fresh complete report can pass, stale/unverifiable report fails closed, no silent fallback to report-relative coverage as current-source proof. CLI exit policy vs infrastructure errors documented and tested.

## WP22 / P0 - Independent regression and release evidence gate

**Depends:** WP15-WP21 (all). **Files:** `test/integration/`, `test/hering/`, `benchmarks/ecosystem/`, `.github/workflows/ci.yml`, `docs/SUPPORT.md`, `docs/AGENT_INTEGRATION.md`. Owner-reviewed additions to independent oracle only, never modify prior expected values.

- [ ] Add independent regression fixtures and negative controls for missing branch inventory, unknown completeness, tail-call degradation, same-token race, failed worker and stale report. For each, demonstrate a deliberately incorrect implementation fails its corresponding gate without modifying oracle expectations. Add fresh complete fixture positive control.
- [ ] Execute all cumulative gates on both supported CI pairs, run core ecosystem benchmark with unchanged pinned upstream suites and raw artifacts per WP12. Report supported scope and unknown cases separately; reconcile stale README claims with actual evidence.
- [ ] Require independent reviewer to examine results, regressions, limitations and the actual commit range. A failed/incomplete benchmark is not an accepted compatibility claim; no release approval or publish action by implementer.

**Acceptance:** Every P0 WP accepted independently, negative controls detected, no unresolved fidelity regression, gate claims supported by verified current evidence. Build/test/oracle/benchmark artifacts traceable to exact commits and runtimes. Release remains blocked if any mandatory evidence is missing.

## WP23 / P2 - Consolidate shared measurement/report code

**Depends:** WP22. **Files:** `lib/hering/instrumenter.ex`, `lib/hering/session.ex`, `lib/hering/mix_adapter.ex`, `lib/hering/report.ex`, `lib/hering/merge.ex`, `test/hering/{report,merge,instrumenter}_test.exs`.

**Interfaces:** No public signature or output change; internal shared finalizer for sites, line counts and snapshots; one canonical report validator.

- [ ] Add parity test comparing fixture/worker finalization at same source and counts; assert identical canonical sites, line sums and summary. Add malformed merge cases where canonical validation rejects metadata; valid shard aggregation stays order-independent.
- [ ] Extract `derive_line_hits` and report finalization once, reuse canonical validation in merge without weakening existing checks; split instrumenter by proven responsibilities only where it reduces coupling. Use typed internal structs for core state if useful; preserve external JSON shape.

**Acceptance:** Existing API, IDs, canonical byte output for unchanged valid inputs, metrics and errors preserved where defined. No unrelated architecture rewrite. Full gates remain green.

## Suggested execution order

`WP15 -> WP16 -> WP17 -> WP18 -> WP19 -> WP20 -> WP21 -> WP22 -> WP23`.

WP16 has no new dependency on WP15 and can be selected independently once its existing dependencies are accepted. WP21 depends on WP15/17/18 and may follow WP18 if deliberately scheduled earlier, but this plan defaults to one package at a time. Never interpret this order as proof prior packages have passed acceptance.
