# Hering Best-Effort Coverage Hardening Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking. Follow AGENTS.md; keep existing harness expectations intact.

**Status:** Proposed WP29-WP35 backlog, based on main at `9abd3d035c6c1bc7999d41acdc39090ad6b6754d`. The review findings are static hypotheses until reproduced in the actual production path. Registration is not implementation or acceptance.

**Goal:** Reduce false confidence in coverage evidence, fix confirmed semantic and publication defects, and measure runtime costs without claiming exhaustive coverage of Elixir.

**Architecture:** Keep the accepted Source-AST architecture and WP26/WP27 NO-GO decision (ADR 0004). Bound lexical and quote fixes, make unknown evidence explicit, and improve publication and diff integrity independently. Build identity and performance changes require evidence and, where specified, an owner decision.

**Tech Stack:** Elixir, OTP, Mix, ExUnit, Linux; existing standard-library Python oracle.

**Spec:** [Product contract](../../SPEC.md), [support matrix](../../SUPPORT.md), [agent integration](../../AGENT_INTEGRATION.md), [ADR 0004](../../adr/0004-compiler-assisted-instrumentation.md).

## Global constraints

- Source coverage is best effort. Exact observed hit counts apply to correctly instrumented, finalized sites; no guarantee of exhaustive inventory, semantic equivalence for arbitrary Elixir, or detection of all unknown constructs. `complete` describes available evidence, not a proof.
- Preserve strict fail-closed behavior for detected unsupported/unknown evidence, independent metrics, established oracle, deterministic IDs, schema and public API unless separately owner-approved. No silent omissions, fabricated denominators or downgrading already proven supported constructs simply to pass.
- Preserve the accepted WP26 NO-GO: no compiler fork, private compiler mutation, global VM patch, speculative arbitrary macro-argument wrappers, repeated target compilation or macro execution, or production dependency on :cover.
- Preserve user code values, exception class/message, side-effect order, raw macro argument shape, short-circuit evaluation, tail calls and build isolation. No source changes in place.
- Linux first; test Elixir 1.18/OTP 27 and 1.20/OTP 28 as in ordinary CI. No required third-party runtime dependency without separate owner approval.
- Keep the existing harness and previous WP acceptance criteria unchanged. One accepted dependency chain, one WP per implementation commit; no self-approval or release before all applicable P0 WPs are independently accepted.
- Each WP first records a failing differential/integration regression (or records that the suspected fault does not reproduce). Run focused tests before/after, then cumulative ordinary gates on both supported pairs: mix format --check-formatted; mix compile --warnings-as-errors; mix test; python3 harness/check.py --self-test; python3 harness/check.py --verify; mix hering; mix hering.html; mix test test/integration/release_evidence_test.exs test/hering/fidelity_test.exs test/hering/gate_test.exs. Document exact commands, exit codes, versions, commit, evidence and unresolved limitations in ignored .hering/evidence/WPxx/.
- Full pinned external ecosystem benchmark is not an ordinary per-WP gate. Do not start it unless WP12/WP22/release verification or explicitly requested.
- If a public API, schema, policy or compatibility tradeoff is needed, stop for owner approval; do not silently change the contract.

## Review focus

- Nested lexical scope and imports with atom filters can change whether an identically spelled call is a macro or function (WP29).
- Quote options and nested quotes can cause AST data to be mutated rather than a runtime expression measured (WP30).
- Two stale-lock reclaimers can race with a new owner; controller death and surviving descendants can also compromise publication (WP31).
- A valid zero-context diff can hide a changed operand on a line without a coverage site; source identity alone does not bind diff contents (WP32).
- Unchanged source with a changed build context can defeat source-only freshness; long-lived writer processes can accumulate state (WP33/WP34).

## WP29 / P0: Bound lexical resolution and generated AST hygiene

**Depends:** WP27.  
**Files:** lib/hering/instrumentation/context.ex; lib/hering/instrumenter.ex; test/hering/scope_operator_regression_test.exs; test/hering/protocol_nested_module_test.exs; docs/SUPPORT.md.  
**Interfaces:** Preserve Instrumenter.instrument/3, instrument/4, inventory/2, inventory/3, to_compilable/1 and existing report shape.

- [ ] Write independent baseline vs instrumented fixtures for nested module inherited alias/import/require (including a shadowed Kernel alias and a sibling with restored scope), grouped directives where supported, import SomeModule, only: :macros and only: :functions (including exclusion of the relevant Kernel operator), and repeated/restrictive imports. Assert the raw AST given to AST-inspecting macros and returned value are identical, ordinary Kernel cases retain independent expected branch/condition sites/hits, and unknown cases stay untouched and fail strict completeness.
- [ ] Add a fixture whose normal Kernel.if or truthy operator compiles under import Kernel, except: [in: 2], and one with a user macro named in/2. Assert generated guards do not accidentally resolve through user imports; compare baseline output and exception behavior. Add a use/__using__ fixture that injects imports or definitions and exposes any speculative call rewrite. Do not expand use a second time.
- [ ] Run mix test test/hering/scope_operator_regression_test.exs test/hering/protocol_nested_module_test.exs on both CI pairs. Record which proposed cases actually fail; do not invent a defect if a case passes.
- [ ] Repair only reproduced failures: inherit and restore compiler-equivalent lexical context where proven; represent atom import filters explicitly; eliminate generated unqualified helpers (for example test false and nil using literal patterns rather than an import-dependent guard); propagate uncertainty at affected opaque expansion boundaries. Keep unresolved macro arguments intact and mark affected evidence incomplete/unknown. Do not replace the resolver or widen arbitrary macro support. If conservative handling would downgrade existing verified fixtures, stop and ask for an owner decision.
- [ ] Re-run focused tests and ordinary gates, document supported/unknown boundary and exact parity evidence in SUPPORT.md; commit WP29.

**Acceptance:** No reproduced semantic delta, wrong guard resolution or speculative rewrite in the named cases; no lost previously verified inventory; strict rejects detected unknowns. No generalized compiler simulation and no second compilation.

## WP30 / P0: Preserve quote options and executable unquote semantics

**Depends:** WP27.  
**Files:** lib/hering/instrumenter.ex; test/hering/scope_operator_regression_test.exs; test/hering/fidelity_test.exs; docs/SUPPORT.md.  
**Interfaces:** Existing Instrumenter APIs and schema; preserve source IDs for unchanged supported cases.

- [ ] Add differential tests: quote with unquote: false containing unquote(if true, do: :a, else: :b) returns identical AST and allocates no runtime decision sites for the quoted data; quote with bind_quoted default disabling unquote; explicit unquote: true where valid; executable binding values with side effects; active unquote_splicing; nested quote levels and escapes. Assert values/AST shape, side effects exactly once in order, and independent expected hits including zero-hit outcomes. Include a clean ordinary runtime unquote regression and a compile-time quote case.
- [ ] Run mix test test/hering/scope_operator_regression_test.exs test/hering/fidelity_test.exs on both pairs and identify any actual failure.
- [ ] Separate option/binding evaluation from quote body traversal. Account for effective unquote mode at the relevant quote level, never traverse disabled unquotes as runtime expressions, and preserve nesting/metadata. When evaluation context cannot be established, leave the affected AST untouched and classify only the affected evidence as unsupported/unknown; do not execute user macros to inspect quotes.
- [ ] Re-run focused tests and ordinary gates; document verified quote option behavior and remaining unknowns; commit WP30.

**Acceptance:** Original quoted data identical; executable unquotes/bindings execute once and supported hits are exact; unknown contexts fail strict gates; no broad quote rewrite.

## WP31 / P0: Race-safe publication ownership and stale-lock recovery

**Depends:** WP25.  
**Files:** lib/hering/execution/publication_lock.ex; lib/hering/execution/worker.ex; lib/mix/tasks/hering.ex if required; test/integration/isolation_test.exs; docs/SUPPORT.md; docs/AGENT_INTEGRATION.md.  
**Interfaces:** Preserve mix hering and cover/hering.json; conflict exit 75, timeout 124, existing failing-test publication/error semantics.

- [ ] Build a deterministic separate-OS-process regression (barriers, not timing alone): start with a dead owner, pause contender B after it observes stale ownership, let A reclaim/acquire, then resume B. Assert B cannot remove A's live lock, stage or report, exactly one owner can publish, and a later run can acquire. If the replacement design has no stale-read hook, use a test-only orchestrator for simultaneous acquisition and owner death; retain the old interleaving as a negative control.
- [ ] Add real controller crash, timeout, malformed/stale metadata, repeated release, same/different project and surviving worker/descendant controls. Assert no overlapping publication, no orphan publisher mutating a new run, and no removal of a new owner's report. Include a live contention test returning 75 without modifying files.
- [ ] Run mix test test/integration/isolation_test.exs test/integration/mix_test.exs and record the interleaving and results.
- [ ] Prefer a kernel-managed exclusive advisory lock (Linux flock) if a bounded probe proves descriptor ownership across full controller publication/cleanup, crash release and supported deployment availability. Keep a stable lock inode outside deletion/reclamation, avoid unlinking a held lock, disallow unsafe fallback; never depend on an external wrapper silently executing tests twice. Alternatively use a proven serialized reclaim design if the flock process/descriptor lifecycle cannot meet the contract. Choose based on evidence; owner approval needed for any new required system dependency or compatibility change.
- [ ] Re-run focused tests and ordinary gates; document platform and filesystem assumptions (including unsupported shared filesystems if not proven), conflict and cleanup behavior; commit WP31.

**Acceptance:** Atomic ownership or fail visibly; no read-then-rename path can steal a newly acquired lock. Controller death frees ownership safely, old workers cannot publish into a later run, and unrelated projects still run independently.

## WP32 / P0: Context-independent conservative changed-line coverage

**Depends:** WP21.  
**Files:** lib/hering/diff.ex; test/hering/diff_test.exs; test/integration/diff_integrity_test.exs; docs/AGENT_INTEGRATION.md; docs/SUPPORT.md.  
**Interfaces:** Preserve Diff.evaluate(report, unified_diff, opts) -> map, mandatory source_root or snapshot, existing site IDs and report schema. Any new status/reason/schema contract requires owner approval.

- [ ] Construct a complete report from a real multiline source expression, change only an operand/argument on a non-site line and generate diffs using git diff --unified=0, --unified=3 and --unified=20. Assert no version can produce passed/not_applicable solely because the original decision anchor falls outside the hunk. Include a multiline condition with a direct statement site but unaccounted branch/condition evidence, mixed covered and unclassified changes, comments inside literals, and pure comments/blank lines; distinguish proven non-executable changes from unknown ones.
- [ ] Add wrong new-side diff payload or shifted line-number fixtures with otherwise matching source provenance. With source_root, verify hunk new-side content/line numbers against verified target bytes or reject incomplete; never claim an immutable snapshot identity alone authenticates arbitrary supplied diff text. Preserve pure rename, delete-only and explicit out-of-scope policy; document what these do and do not assess.
- [ ] Run mix test test/hering/diff_test.exs test/integration/diff_integrity_test.exs and record negative controls and any existing valid scenario that must remain supported.
- [ ] Implement conservative first: an in-scope added/modified line not proven non-executable or mapped to all relevant assessed evidence must report incomplete (reuse ambiguous_decision_span or seek owner approval for a more specific reason). Do not use hunk distance or a '#'/ 'end' textual prefix alone as proof that a line cannot change execution. With verified source bytes, use original AST/token metadata when available; without reliable spans or source bytes, remain incomplete. Exact end spans for every construct are not promised; any schema-v2 span migration is a separately approved follow-up.
- [ ] Re-run focused tests and ordinary gates. Confirm unchanged supported complete mappings still pass, missing/unknown evidence fails, no forced full-project rewrite; document limitations and commit WP32.

**Acceptance:** Diff context size cannot turn ambiguous executable changes green. Verified source identity is not conflated with diff authenticity; known no-op/non-executable cases remain not applicable only when supportable within policy.

## WP33 / P1: Distinguish source identity from build identity

**Depends:** WP21.  
**Files:** lib/hering/report.ex; lib/hering/mix_adapter.ex; lib/hering/merge.ex; lib/hering/gate.ex; lib/mix/tasks/hering.gate.ex; test/hering/report_test.exs; test/hering/merge_test.exs; test/hering/gate_test.exs; docs/AGENT_INTEGRATION.md.  
**Interfaces:** Existing Report.verify_sources/2 and verify_snapshot/2 verify source/scope/instrumentation identity, not a complete build. No automatic schema, merge policy or CLI contract change.

- [ ] Demonstrate source-identical projects where mix.lock/dependency inputs, effective compile config, Elixir/OTP or Hering implementation identity differ. Assert the existing manifest can be identical and record the resulting old-report behavior. A matching source digest is not itself a defect; document any misleading claim.
- [ ] Propose a versioned build identity derived from actual resolved Hering revision or reproducible code digest, Elixir/OTP versions, dependency lock digest (explicit absence), relevant compiler inputs and safely canonicalized effective compile configuration. Distinguish unavailable fields from equality, exclude secrets/raw config/absolute paths, and document untracked compile-time external effects. Do not imply this is a proof of reproducible builds.
- [ ] Present a narrow compatibility design to the owner: opt-in strict build freshness, legacy report behavior, merge policy and whether additive metadata or schema evolution is required. Stop before altering schema/gate policy without approval. If full build identity is infeasible without leaking data or unstable inputs, document a bounded fingerprint and its limits rather than claim full freshness.
- [ ] After approval only, write tests for stable same-input fingerprints, changed tool/runtime/lock/config mismatch, unavailable or legacy evidence, deterministic ordering, no raw secret leakage, and compatible shard merge. Run mix test test/hering/report_test.exs test/hering/merge_test.exs test/hering/gate_test.exs; implement smallest approved design; re-run tests and ordinary gates. Keep source-only verification explicit and previously accepted IDs stable.
- [ ] Record design/decision and evidence; commit WP33 (documentation/decision only if blocked, no false implementation acceptance).

**Acceptance:** Source identity and build-context evidence are not interchangeable. Any accepted stricter verification detects the tested differences, fails closed on required unknown inputs, and preserves approved legacy compatibility.

## WP34 / P2: Profile runtime before counter redesign

**Depends:** WP24.  
**Files:** test/hering/runtime_test.exs; test/integration/; lib/hering/runtime.ex and lib/hering/runtime/registry.ex only if evidence justifies changes; benchmarks/runtime/ (new bounded local benchmark); docs/SUPPORT.md.  
**Interfaces:** Preserve Runtime.start/2, hit/2, record/2, snapshot/1, close/1, finalize/1, stop/1 and existing atomic finalization semantics.

- [ ] Add a repeatable local measurement for one writer, 20 writers (1000 hits each, exact total 20000), long-lived writer across 1000 unique runs, registry contention/finalization latency and killed/suspended writer. Record throughput, elapsed time, memory, process dictionary entry count and retained ETS objects. Separate runtime overhead from compiler/worker overhead; do not substitute ecosystem benchmarks.
- [ ] Test explicit token reuse with an old embedded token if supported by the public API; demonstrate whether old code can count into a newer run. Preserve existing stale-handle and known-live-writer tests; document the difference between admitted hits and proof of no future writes. Never silently claim a process that has not yet written is known quiescent.
- [ ] Run the local benchmark and mix test test/hering/runtime_test.exs on both pairs. Preserve raw numbers and a noise-aware baseline. Record the presence/absence of repeat-run process dictionary growth and global finalization blocking; no performance regression threshold until baseline evidence and owner approval.
- [ ] Only if a fault is confirmed, propose minimal change (e.g. remove or bound per-run Process Dictionary cache, use existing ETS writer registration directly, or move wait out of the global GenServer); retain exact counters, late-record tolerance, no evidence from invalidated runs, and one finalization winner. If a counter backend change or token API contract change is needed, seek separate approval. No speculative atomics rewrite.
- [ ] Re-run focused tests, benchmark and ordinary gates; report before/after numbers and caveats; commit WP34 with either verified small repair or evidence-only no-change decision.

**Acceptance:** Reproducible measurements, independent exact hit/close controls, no new concurrency or fidelity failure, no unbounded per-run tracking growth if confirmed and repaired. Speed claims require measured evidence.

## WP35 / P2: Bounded maintainability follow-up

**Depends:** WP23, WP29, WP30, WP31, WP32, WP33, WP34.  
**Files:** Only the specific production module and tests identified in an owner-reviewed follow-up; start with lib/hering/instrumenter.ex and lib/hering/instrumentation/.  
**Interfaces:** Existing public APIs, canonical schema, deterministic site identity and behavior unchanged.

- [ ] Review the new regression-tested boundaries and WP23 consolidation. Identify a specific duplicate or mixed responsibility that caused a reproduced bug; no line-count target, generic map-to-struct migration or wholesale rewrite.
- [ ] Propose one extraction (for example quote traversal or AST construction helpers) with file/API boundaries, existing regression coverage and expected maintenance benefit. If no evidence-backed extraction is warranted, close with no change. Owner decides before implementation; do not reopen ADR 0004.
- [ ] On approval, run the focused existing tests, extract only the chosen unit, compare original/changed report inventory/hits and semantic fixtures, run focused tests and ordinary gates, commit WP35.

**Acceptance:** Identical evidence and baseline behavior with a clear reduction in coupling, or documented no-change decision. No unrelated refactors.

## Release / handoff

The best-effort wording is not a test waiver. WP29-WP32 are additional P0 blockers for a stable release; WP22's earlier evidence is historical and does not approve these new changes. Independent acceptance and release verification remain mandatory. No claimed repro, benchmark result or implementation status is created by this backlog.
