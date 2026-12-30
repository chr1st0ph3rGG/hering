# Hering Targeted Regression Validation Implementation Plan

> **For agentic workers:** Follow AGENTS.md. Use superpowers:subagent-driven-development or superpowers:executing-plans for implementation if owner-approved. Execute one ready WP at a time; checkboxes track evidence, not assumed completion.

**Status:** Proposed WP36-WP39, review-only backlog based on main at `0faaf28b0e4d9cea927d2d0342457bf96896af53` (WP31 merge). None of the four findings has been reproduced on a supported Elixir runtime by the reviewer. Priorities below are investigation order, not new release blockers. This plan does not amend the owner-controlled harness or supersede WP32-WP35.

**Goal:** Validate four specific static review findings, repair only reproduced defects, and close each investigation with explicit evidence.

**Architecture:** Keep the accepted Source-AST instrumenter, best-effort contract, compiler NO-GO (ADR 0004), OTP counter runtime and standalone worker architecture. Retain the intentionally in-process Mix coverage adapter as a compatibility interface.

**Tech Stack:** Elixir, OTP, Mix, ExUnit, Linux; existing Python acceptance oracle.

**Spec:** [Product contract](../../SPEC.md), [support matrix](../../SUPPORT.md), [agent integration](../../AGENT_INTEGRATION.md), [ADR 0004](../../adr/0004-compiler-assisted-instrumentation.md), [WP29-WP35 plan](2026-12-30-hering-best-effort-hardening.md).

## Global constraints and stopping rule

- Best-effort source coverage is an accepted product property. A supported-site inventory adds information beyond line coverage; neither strict gate success nor passing tests proves exhaustive inventory or arbitrary macro fidelity.
- Preserve exact observed hits for correctly instrumented, finalized sites, independent metrics, established schema, deterministic IDs, strict rejection of detected unsupported/unknown evidence, and all existing accepted fixtures.
- Preserve user code values, exception class/message, side-effect order, raw macro argument shape, short-circuit evaluation, tail calls and build isolation. No source edits in place, private compiler mutation, compiler fork, global VM patch, speculative macro wrappers, duplicate macro execution or production dependency on :cover.
- Linux first; verify the established CI runtime pairs Elixir 1.18/OTP 27 and 1.20/OTP 28. No new dependency or public API/schema change without owner approval.
- Read AGENTS.md, SPEC and the relevant prior WPs before implementation. This is a new plan only; registration in harness/work-packages.json requires explicit owner approval. Do not edit harness expectations.
- Recheck each hypothesis against the actual implementation base before writing a patch. If an existing WP has resolved it, report the existing evidence and close the duplicate investigation.
- Write a regression using valid Elixir source and an independent expected value/inventory. Establish the baseline first on both supported pairs. A fixture that is invalid or does not show the claimed discrepancy does not confirm the hypothesis.
- If the regression does not reproduce, record the result and close as not reproduced (no production change). If blocked by runtime availability or an ambiguous contract, record blocked, not passed. If reproduced, record its concrete user impact and make only the smallest repair within that WP.
- No new release blocker, support promise, refactor mandate, or additional work package is created by a hypothetical finding. Escalate only demonstrated impact on the existing product contract to the owner. Previously accepted architecture decisions are not reopened without new evidence.
- Acceptance is finite: the four stated hypotheses are dispositioned, reproduced defects within the approved scope have focused red/green evidence, and applicable established gates pass. This does not imply absence of every conceivable defect and does not expand the review scope after each successful fix.
- One WP per implementation commit. Record the exact base SHA, changed files, runtime versions, fixture expectations, commands and exit codes, and unresolved limitations in .hering/evidence/WPxx/. Do not fabricate results; independent acceptance remains required.

## Review focus

- Qualified vs unqualified Kernel decisions at module level and inside a function (WP36).
- Known local/imported/remote macro calls in pipelines vs direct calls, including a scope-injecting macro and unchanged ordinary pipe targets (WP37).
- Correct module identity and local macro recognition for a single protocol implementation (WP38).
- Isolation between adjacent implementations and multi-type implementation inventory (WP38).
- Old report at the default or configured output path after an adapter-controlled startup/finalization failure, followed by recovery; failures before the adapter starts are a distinct boundary (WP39).

## WP36 / investigation priority P1: Qualified compile-time Kernel decisions

**Depends:** WP19, WP27, WP29 (accepted behavior; recheck current base).

**Files:** lib/hering/instrumenter.ex; test/hering/fidelity_test.exs; test/hering/decision_test.exs; docs/SUPPORT.md only if needed.

**Interfaces:** Preserve existing Instrumenter.inventory/2, Instrumenter.instrument/3, Session APIs, report schema and site identities for already supported runtime sites.

**Hypothesis:** walk_remote_call/7 dispatches qualified Kernel decisions to runtime instrumentation without the module-vs-runtime check performed for unqualified decisions. A module-level Kernel.if or Boolean operator could produce runtime sites or hits during compilation instead of detected unsupported evidence.

- [ ] Add a test named "qualified module-level Kernel decisions do not invent runtime sites" in fidelity_test.exs. Use the existing module-level baseline fixture pattern, with a qualified decision such as `Kernel.if true do ... end` defining a callable function and a separate ordinary runtime decision. Validate the source with the plain compiler first; assert the selected function returns the expected value in both versions. Add a compiler-accepted qualified Boolean operator fixture in module scope. Assert that the compile-time decision anchors contribute zero runtime branch/condition sites, that branch and condition unsupported entries identify the compile-time location, and that strict completeness rejects the detected evidence. Do not require runtime function bodies in the selected branch to be excluded.
- [ ] Add a positive control for the same qualified constructs inside a runtime function. Reuse existing qualified and piped if tests; assert distinct then/else sites, one hit in each outcome across two calls, original values and no new unsupported entries for the supported control.
- [ ] Run `mix test test/hering/fidelity_test.exs test/hering/decision_test.exs` on both CI runtime pairs. Capture actual failures and plain-compiler parity before changing production code. If not reproduced, close this WP without a patch.
- [ ] Only if reproduced, align the mode boundary at the qualified decision dispatch with the existing unqualified path. Avoid speculative expansion; preserve traversal of valid nested runtime definitions and raw macro arguments. Do not redesign the general resolver or alter the metric definitions.
- [ ] Rerun the focused tests on both pairs, then the ordinary gates below. Check the original site counts and IDs for the runtime positive controls. Update SUPPORT.md only if verified behavior or scope needs clarification. Commit and record evidence.

**Acceptance:** Qualified and unqualified variants of the tested compile-time constructs are not misreported as runtime branch/condition evidence; baseline behavior and supported runtime sites are unchanged. Alternatively, the proposed discrepancy is documented as not reproduced with the two runtime results.

## WP37 / investigation priority P1: Opaque scope handling for macro pipes

**Depends:** WP27, WP29.

**Files:** lib/hering/instrumenter.ex; test/hering/scope_operator_regression_test.exs; docs/SUPPORT.md only if needed.

**Interfaces:** Preserve Instrumenter/Session APIs, existing unsupported/unknown semantics and supported ordinary pipelines.

**Hypothesis:** The known-macro branch of walk_pipe/5 records unsupported branch and unknown condition evidence but does not mark the remaining scope opaque, unlike direct calls. Later decisions may be rewritten under stale lexical assumptions.

- [ ] Extend the existing WP29 scope-injection macro fixture with a single-argument macro variant that emits the existing imports (excludes Kernel.if and imports CustomIf.if). Add "known macro pipeline preserves opaque scope and raw arguments". Inside a runtime function, compare a direct call with the equivalent pipe, then invoke the imported custom if. Establish with uninstrumented compilation that both forms return the same custom-if result for true and false, without extra argument evaluation. If the proposed import fixture is not valid in that lexical context, record that and use a compiler-valid equivalent of the same single scope-injection hypothesis, not a new unrelated construct.
- [ ] Assert instrumented results match baseline for both forms, no sites are invented for the later custom-if occurrence, the macro call has unsupported evidence, the following unresolved decision has opaque/unknown evidence and strict completion is rejected. Include a known opaque AST-inspecting macro pipe and ordinary function pipe positive control; the macro sees raw AST, the ordinary function retains its supported inventory and value.
- [ ] Run `mix test test/hering/scope_operator_regression_test.exs test/hering/decision_test.exs` on both CI runtime pairs. Establish an actual failure or close as not reproduced. A gate that already rejects unsupported does not by itself prove a semantic mismatch.
- [ ] Only if reproduced, share the existing conservative opaque-context transition for the affected direct/pipe call forms (e.g. mark_scope_opaque/1 on the known macro path). Preserve the macro call AST untouched. Do not broaden unknown classification to ordinary functions or alter pipeline semantics.
- [ ] Rerun focused tests and ordinary gates on both pairs; compare supported-site IDs/hits and baseline results, update support notes if needed, commit and record evidence.

**Acceptance:** For the verified fixtures, a known macro reached through a pipe can no longer cause speculative rewriting of subsequent opaque-scope calls. The strict gate still rejects detected unsupported/unknown evidence; ordinary supported pipes keep their exact inventories. Alternatively, close as not reproduced.

## WP38 / investigation priority P1: Protocol implementation identity and scope

**Depends:** WP27, WP29; preserve existing protocol support.

**Files:** lib/hering/instrumenter.ex; lib/hering/instrumentation/context.ex; test/hering/protocol_nested_module_test.exs; docs/SUPPORT.md only if needed.

**Interfaces:** Preserve Instrumenter.instrument/3 and inventory APIs, modules result, stable source site IDs and schema. An implementation body shared by multiple concrete types must not fabricate extra per-type source-site IDs or alter the documented aggregation contract.

**WP35 overlap (do not duplicate):** WP35 consolidated shared module-path resolution/ordered module collection into internal `Hering.Instrumentation.ModulePath` (`lib/hering/instrumentation/module_path.ex`) and fixed nested `defmodule __MODULE__.Child`. Reuse `ModulePath` for module/implementation name resolution; WP38 remains responsible for defimpl lexical traversal/scope isolation, aligning concrete implementation identity with compiler names, local macro classification and sibling scope hypotheses below. Do not re-extract or rewrite `ModulePath` for WP38 unless a new reproduced case requires a focused addition.

**Hypothesis:** The defimpl traversal lacks its own lexical module scope while Context.scan and Instrumenter.collect_modules derive different module identities. Local macro classification and sibling implementation scope isolation could disagree with the actual protocol implementation module.

- [ ] Add "defimpl local macro retains raw arguments" to protocol_nested_module_test.exs. Define a fixture protocol with one function and an Integer implementation. In its implementation define a private macro that returns :raw_andand if its argument AST matches {:&&, _, _}, otherwise :rewritten. Implement the protocol function by passing `value && :rhs` to that macro. First prove with baseline compilation and direct implementation invocation that the result is :raw_andand. Assert the instrumented result equals it, the actual Protocol.Integer module is present, and no fabricated Boolean sites occur inside the opaque macro argument. Assert detected unsupported/unknown evidence is explicit.
- [ ] Add "defimpl scope is independent of sibling implementations": one implementation has a local import or alias that changes resolution of a same-named call, another implementation has no such directive and uses a normal Kernel decision. Compile and invoke both concrete implementation modules in the baseline first. Assert unchanged results, exact supported branch/condition hits in the unaffected implementation, and no leaked lexical context. Include the existing `for: [Float, Atom]` positive control and compare the reported module set against compiler-produced names. Use direct concrete implementation calls or disable protocol consolidation in the isolated fixture; do not mistake dispatch/consolidation behavior for instrumentation failure.
- [ ] Run `mix test test/hering/protocol_nested_module_test.exs test/hering/scope_operator_regression_test.exs` on both CI runtime pairs. Record failing cases individually, including whether the consequence is semantic mismatch, unsupported evidence, wrong inventory, or only an internal naming discrepancy. Close unconfirmed cases with evidence; do not infer a production defect from differing internal implementation alone.
- [ ] Only for reproduced cases, align indexed and traversed implementation identity with the actual concrete compiler module names and restore the enclosing lexical scope when leaving each implementation. Reuse existing context helpers where possible. If multi-type bodies require different unverifiable contexts, stop and propose a narrow fail-closed approach with the owner rather than inventing semantics or duplicating source IDs.
- [ ] Rerun focused and ordinary gates on both pairs, check existing protocol/multi-type inventories and exact supported hit counts, document verified scope and commit. No generic module resolver rewrite.

**Acceptance:** The confirmed fixture discrepancies are resolved with baseline parity, no speculative macro argument transformation, correct concrete module identities and independent implementation scopes. Existing supported multi-type cases retain their inventory and counts. Alternatively, close unconfirmed cases without production changes.

## WP39 / investigation priority P2: In-process adapter report freshness

**Depends:** WP25, WP31 (preserve standalone publication behavior).

**Files:** lib/hering/mix_adapter.ex; test/integration/mix_test.exs; docs/AGENT_INTEGRATION.md and docs/SUPPORT.md if clarification is required.

**Interfaces:** Preserve MixAdapter.start/2 coverage-tool callback and finish_project/2, :output option, default cover/hering.json, successful report format, and the standalone worker's existing conflict/timeout/atomic-promotion contract.

**Hypothesis:** A previous report can survive adapter-controlled failures because the in-process adapter does not invalidate its existing output before instrumenting. This is separate from standalone `mix hering` and from Mix failures before the adapter runs.

- [ ] Add a temporary project integration test named "in-process adapter failure does not leave a previous report". First run a successful `MIX_ENV=test mix test --cover` and verify a valid report against unchanged source. For an adapter-entry failure, use a fresh subprocess with the existing project already built and MixAdapter.start/2 invoked explicitly with an invalid source fixture (skip the ordinary compilation before invoking the adapter). Verify the failure happened inside the adapter, exit was nonzero, and check if the old report survives. Do not use a failing normal compilation before the adapter starts as evidence of this hypothesis.
- [ ] Add a separate finalize-failure control: in a fresh subprocess, obtain the callback from MixAdapter.start/2, invalidate the active runtime registry using an existing supported test technique, then invoke the callback and assert nonzero failure. Check the old report at the actual destination. Run at both the default output and a configured :output directory. Add a succeeding adapter run after the failure, assert a fresh valid report with expected source hashes and counts; do not remove or alter reports at unrelated destinations.
- [ ] Run `mix test test/integration/mix_test.exs test/integration/isolation_test.exs` on both CI runtime pairs. Record the concrete stale-file behavior and contrast it with the standalone worker. If not reproduced at the adapter-owned boundary, close without a patch. Document any residual limitation before the adapter entry point without claiming the adapter can control Mix's earlier compilation.
- [ ] Only if reproduced, invalidate the selected final report at adapter-entry time, before instrumentation, and fail visibly if it cannot be invalidated. Ensure adapter-owned finalization failure cannot expose the previous report. Use the same path resolution as finish_project/2 and preserve the existing return/exception convention. Do not add a competing publication lock, change the worker staging path, or promise isolated concurrent in-process coverage.
- [ ] Rerun focused tests plus ordinary gates on both pairs; verify failed standalone worker/timeout and normal publication controls remain unchanged. Document the in-process boundary and commit.

**Acceptance:** The tested startup/finalization failures owned by MixAdapter leave no previous report at the selected output path; recovery produces valid fresh evidence. Standalone behavior and unrelated output destinations are unchanged. Alternatively, close as not reproduced. Earlier Mix failure and unsupported concurrent in-process runs remain distinct, documented boundaries.

## Ordinary verification and handoff

For each reproduced repair, run the focused commands above first (red, then green) and then on both established CI runtime pairs:

```sh
mix format --check-formatted
mix compile --warnings-as-errors
mix test
python3 harness/check.py --self-test
python3 harness/check.py --verify
mix hering
mix hering.html
mix test test/integration/release_evidence_test.exs test/hering/fidelity_test.exs test/hering/gate_test.exs
```

Record exact commands and exit codes, commit SHA, tested runtimes, independent expected results, and what was not established. Ordinary gates are not the full external ecosystem benchmark; do not run it as a cumulative per-WP gate or reinterpret self-coverage as a strict gate pass. Evidence-only closure is acceptable if the finding does not reproduce; it is not permission to hide a demonstrated defect. Keep existing accepted gates and release requirements untouched.

**Completion:** Each WP has an explicit independent review outcome: reproduced and repaired, not reproduced, already resolved, or blocked with a concrete reason. No additional investigation is implied merely because the instrumenter is best effort. No release or merge is authorized by this document.
