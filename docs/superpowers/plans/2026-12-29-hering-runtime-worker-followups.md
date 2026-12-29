# Hering Runtime and Worker Follow-up Work Packages (WP24-WP25)

> **For agentic workers:** Follow the repository's AGENTS.md contract. Implement one ready work package at a time, with failing regression tests first, cumulative verification, a separate commit and independent acceptance.

**Status:** Registered implementation backlog. Findings from static review of `980dd09789b0d4ae48d5070b0ee7658567050706`; reproduce before implementation. This is a targeted follow-up to merged WP16 and WP17, not a rewrite or a new report schema.

**Goal:** Integrate the runtime's finalization contract into actual report generation and prevent simultaneous standalone runs in the same project from interfering with the published report.

**Spec:** `docs/SPEC.md`, `docs/superpowers/plans/2026-12-29-hering-correctness-hardening.md`, WP16 and WP17. Existing schema-v1 report format, oracle expectations and supported runtime pairs remain unchanged.

## Common verification

- [ ] Record the baseline failure for each regression, then implement the smallest correction and record the passing test.
- [ ] Run `mix format --check-formatted`, `mix compile --warnings-as-errors`, `mix test`, `python3 harness/check.py --self-test`, `python3 harness/check.py --verify`, and `mix hering` on both supported CI runtime pairs. Re-run prior ordinary correctness gates. Full external ecosystem benchmarking is deferred to WP22; use local deterministic fixtures, with a bounded targeted upstream smoke test only if needed for a concrete compatibility question. Missing required verification is not a pass.
- [ ] Use independent expected counts and observable outcomes. Do not modify owner-controlled oracle expectations, silently exclude code, change schema, or weaken gates to obtain a pass.
- [ ] Record WP ID, commit SHA, changed files, commands and exit codes, exact fixture evidence, limitations and blockers under `.hering/evidence/<WP>/`. Commit separately and request independent acceptance.

## WP24 / P0: Integrate runtime close and evidence finalization

**Depends:** WP16, WP17.

**Finding:** `Hering.Session.finish/2` and `Hering.MixAdapter.finish_project/2` currently consume `Runtime.snapshot/1` and eventually call `Runtime.stop/1` separately. The WP16 close protocol is not used by the report paths. A snapshot followed by later cleanup is not an explicit finalization boundary. In particular, an unexpected hit/counter failure or continuing writer can race report construction. Runtime.close itself only promises exact joined counts after writers have joined; merely replacing one function call is not a proof of quiescence.

**Files:** `lib/hering/runtime.ex`, `lib/hering/runtime/registry.ex` (if needed), `lib/hering/session.ex`, `lib/hering/mix_adapter.ex`, `lib/hering/execution/worker.ex` (if needed), `test/hering/runtime_test.exs`, `test/hering/fidelity_test.exs`, `test/integration/mix_test.exs`, `docs/AGENT_INTEGRATION.md`.

**Interfaces:** Preserve existing Session and MixAdapter public signatures and report shape. `Runtime.close(run) -> {:ok, counts} | {:error, reason}` is the authoritative one-time finalization operation. `snapshot/1` remains diagnostic only. Failure must be visible to the caller/worker; no valid-looking report may be published from failed finalization.

- [ ] Add failing regressions for both real report paths: `session_finalizes_once` and `mix_adapter_finalizes_once`. Join 20 writers with 1000 hits each, assert exact independently expected counts (20000 for the target site), and assert the generation is closed and cannot be finalized twice. Preserve the supported fixture's canonical inventory and derived line counts.
- [ ] Add deterministic barrier-based cases for `counter_invalidation_during_finalization`, `registry_loss_during_finalization`, and `late_writer_after_finalization`. Assert an active invalidated run cannot yield successful evidence; a closed-run hit never raises in user code; no lost admitted hits are reported as exact final evidence. A valid next run remains unaffected. No sleep-based race test.
- [ ] Define a quiescence and admission boundary at actual fixture/test completion. Account for all known writers, including linked/monitored child tasks that are part of the measured run. If writer completion cannot be demonstrated, either fail the evidence finalization or mark affected metric evidence incomplete/unknown and reject strict use, with a precise reason. Do not claim that Mix test completion alone guarantees all application processes stopped. Define and document the scope of admitted hits.
- [ ] Make both report construction paths consume finalized counts once. Ensure malformed/invalidated/closed/registry-lost runs return visible errors; no fallback to zero or earlier snapshot. Ensure self-instrumented finalizer and cleanup cannot crash user code after close; preserve original test result/exit status and module cleanup. Repeated stop remains harmless.
- [ ] Verify worker failure does not promote a staged report and all existing fixture, standalone and supported in-process diagnostic modes retain their documented semantics.

**Acceptance:** Final reports derive all sites from the same authoritative finalized count set; exact counts for joined writers, deterministic one-time closure, visible failures and no false complete evidence with unbounded writers; original oracle and report format preserved.

## WP25 / P0: Same-project report publication ownership

**Depends:** WP17.

**Finding:** `Hering.Execution.Worker.run_controller/1` always selects `cover/hering.json`, removes it before execution, and renames a staged report to that shared path. Distinct worker staging directories and separate BEAMs do not isolate the final publication target. Two concurrent controllers running in the same repository can delete or replace each other's report. The existing parallel same-module test uses two different project directories.

**Files:** `lib/hering/execution/worker.ex`, `lib/mix/tasks/hering.ex` (if needed), `test/integration/isolation_test.exs`, `test/integration/mix_test.exs` (if needed), `docs/AGENT_INTEGRATION.md`.

**Interfaces:** Preserve `mix hering [ExUnit options]` and its default `cover/hering.json` path. Use exclusive ownership of the publication target for the entire controller lifecycle as the default policy; a concurrent same-target invocation must fail promptly with an explicit busy/conflict error and nonzero exit, without touching the owner's report or staged artifacts. Supporting explicit independent output paths is optional and not necessary for this package.

- [ ] Add `parallel_same_project_controller_cannot_touch_active_report`: start two separate OS BEAM invocations in the same temporary Mix project with test barriers, not two project copies. Ensure invocation A holds the publication ownership while B attempts to run. Assert B exits nonzero with busy/conflict; A succeeds and its report contains exactly its expected hits. Exercise collision both before publication and during finalization using deterministic synchronization.
- [ ] Add `failed_concurrent_controller_cannot_delete_or_replace_owner_report`: stale output exists initially; A owns the target and B is rejected. Verify B does not delete A's stage or published report, and A's normal success, failing tests, and aborted worker semantics remain correct.
- [ ] Implement cross-process exclusive ownership for the canonical target path before stale-file deletion, build preparation, or staging mutations. Ownership must cover worker execution, report validation, promotion and cleanup. An in-VM Registry alone is insufficient across separate BEAMs. Check errors removing or publishing output; never announce a report the controller does not own.
- [ ] Add `controller_crash_releases_publication_ownership`, `timeout_releases_publication_ownership` and `next_run_after_failure_can_publish`. Kill the owning controller/worker at a deterministic barrier, prove another invocation can safely recover ownership, and prove a leftover stage or stale lock cannot publish or masquerade as fresh evidence. Never remove an active owner's lock. Ensure no permanent lock or orphan worker that can subsequently publish to the shared target.
- [ ] Confirm the already-supported separate-project parallel case still succeeds, and document same-target concurrency policy, resource cleanup and nonzero conflict result.

**Acceptance:** No two controllers simultaneously own the default report path, rejected contenders do not mutate the active owner's published or staged artifacts, normal and failing-test exit behavior remains intact, and timeout/crash recovery does not strand ownership. Tests must use real distinct OS processes against the same project directory.

## Scheduling

Both are P0 follow-ups. WP24 requires WP16/WP17; WP25 requires WP17. Prefer implementing these before further runtime/compiler lifecycle changes, but existing WP18-WP21 dependencies are not rewritten. WP22 must include independent acceptance of WP24 and WP25 before its release evidence can be accepted; do not mark WP16 or WP17 as unmerged.
