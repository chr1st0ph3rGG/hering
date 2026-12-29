# Hering WP13–WP14: Fail-closed gate hardening implementation plan

> For agentic workers: follow AGENTS.md and use superpowers:executing-plans if available. Implement one ready WP per PR using TDD. DeepSeek implements; owner reviews independently.

**Goal:** Prevent a successful gate result when coverage evidence is missing, malformed or insufficient for the claimed changed-code scope.

**Architecture:** WP13 establishes one canonical report validator using the existing Report.build/4 normalization and exact counts; WP14 uses that validator before applying diff scope and completeness checks. Keep coverage measurement and gate policy separate. Never manufacture sites, denominator or hits to obtain a result.

**Spec:** [Product contract](../../SPEC.md), [main backlog](2026-12-29-hering.md), [agent contract](../../../AGENTS.md). Both WPs are P0 release blockers, even if WP12 is already underway. They do not depend on WP12, MC/DC or a new report schema.

## Global constraints

- Canonical schema version stays 1; valid outputs remain accepted. Existing independent harness/check.py and harness/fixtures/ are owner-controlled and must not be changed. Do not silently downgrade errors to skips or relax threshold arithmetic.
- Explicit compatibility decision authorized by this WP: summary-only maps are no longer valid inputs to Hering.Gate.evaluate/2. Update its internal summary-only test builders to generate canonical reports; preserve threshold expectations and do not weaken actual tests. The canonical contract never promised summary-only gates.
- Existing CLI status semantics: 0 = pass, 3 = coverage gate failure, 1 = invalid report/usage/infrastructure error. Do not write a successful JSON result for invalid input. No silent fallback when validation fails.
- Existing exceptions remain ArgumentError for invalid report/diff/policy. Preserve deterministic output and all earlier gates. No production dependency on :cover.
- This is integrity and completeness validation, not cryptographic proof that a report came from an honest execution. A coherent but forged inventory (or undetected compiler expansion) cannot be proven correct by validating JSON alone. State that limitation, do not claim otherwise.

## WP13: Mandatory canonical report validation (P0)

**Dependencies:** WP10.

**Files:** modify `lib/hering/report.ex`, `lib/hering/gate.ex`, `lib/mix/tasks/hering.gate.ex` only if needed, `test/hering/report_test.exs`, `test/hering/gate_test.exs`, `test/integration/agent_test.exs`, `docs/AGENT_INTEGRATION.md`.

**Interfaces:** `Hering.Report.validate!(report :: map()) :: map()` returns a normalized, validated canonical schema-v1 report (preserve optional adapter result); raises ArgumentError for invalid input. `Hering.Gate.evaluate/2` retains existing return types. `mix hering.gate --report FILE` retains flags and exit status.

### Task 13.1: Required schema and consistent inventory

- [ ] Add failing tests in report_test.exs using a real Report.build/4 fixture with two branch sites: one covered, one uncovered (1/2, 50). Validate that the valid fixture and fixture-adapter report with optional result are accepted. Mutate independently and assert ArgumentError for:
  - missing schema_version, non-integer/unknown schema version, missing or non-list files/sites/unsupported/excluded, missing or non-map summary;
  - sites = nil, sites = %{}, sites = "not a list", missing sites, empty sites paired with claimed 100% nonzero coverage;
  - duplicate site IDs or duplicate file paths; unknown file reference in site/unsupported/excluded; malformed path/hash/coordinates/kind/outcome; nil, negative, fractional or string hit counts; invalid location reason;
  - missing any one of the five standard summary metrics (even zero-total), unknown metric, missing covered/total/percent, non-integer totals, covered > total, count or percentage inconsistent with canonical inventory, non-null percentage for 0/0;
  - missing unsupported or excluded list even if a lenient policy is later supplied. A valid empty inventory with all five metrics 0/0/null is accepted as structurally valid but not as a required-metric gate pass by default.
- [ ] Run `mix test test/hering/report_test.exs` and capture failures before implementation.
- [ ] Implement validate!/1, requiring schema-v1 top-level fields, all standard summaries and complete site metadata. Reuse Report.build/4 to validate metadata and recompute summary; compare integers exactly, nil exactly, percentage within the existing 1e-9 tolerance. Do not merely replace an inconsistent input summary with a correct one and then pass. Normalize deterministic arrays. Optional adapter result is not coverage evidence and must not influence the gate. Reject non-map/invalid JSON shape via ArgumentError, rather than FunctionClauseError.
- [ ] Re-run targeted tests; preserve Report.build/4 and adapter behaviour.

### Task 13.2: Gate and CLI fail closed

- [ ] Add failing tests in gate_test.exs and agent_test.exs: given an otherwise valid fully covered canonical report and a policy requiring branch >= 95, deletion of sites or replacing it with nil/map/string must raise ArgumentError; removal of summary metric/unsupported/excluded must do the same, even with no_strict_unsupported or allow_zero_denominator. A valid branch-1/2 report returns gate failure, not invalid input. A valid fully covered report passes. Verify the same contract with duplicate site IDs and invented denominator.
- [ ] Replace legacy synthetic summary-only arithmetic fixtures with actual canonical fixtures (including 19/20, 94999/100000 and 2/3). Preserve existing boundary assertions, including 95% vs 94.999%. The old missing-required-summary test now asserts invalid report; separately assert a valid required metric with zero denominator fails unless explicitly allowed. Existing malformed policy and unsupported-metric tests must still cover intended behaviour. Do not exempt test fixtures from validation.
- [ ] Add CLI tests with a valid full report and a series of malformed report files: valid pass exit 0, valid threshold fail exit 3, missing or non-list inventory/summary mismatch exit 1, no PASSED line and no successful machine-readable result. If JSON output is not written on failure, document that consumers must check the process exit code and use a fresh output path; never accept stale JSON.
- [ ] Run targeted tests red. Route Gate.evaluate/2 through validate!/1 before any policy threshold evaluation, remove the conditional skip logic, preserve existing threshold and unsupported policy handling. CLI must distinguish malformed JSON/report from genuine gate failure. Avoid duplicating schema validation.
- [ ] Re-run tests including original WP10 mutants. Document breaking rejection of summary-only reports and remaining trust boundary.
- [ ] Run all cumulative verification commands below and submit WP13 PR with pre-fix reproducer and post-fix evidence.

## WP14: Fail-closed diff coverage scope (P0)

**Dependencies:** WP09, WP13.

**Files:** modify `lib/hering/diff.ex`, `test/hering/diff_test.exs`, `docs/AGENT_INTEGRATION.md`; add `test/integration/diff_integrity_test.exs` if useful.

**Interfaces:** retain `Hering.Diff.evaluate(report, unified_diff) :: map()`; add optional `evaluate(report, unified_diff, opts :: keyword()) :: map()` with `out_of_scope_paths: [binary()]` (exact normalized project-relative paths; default []). Report validator from WP13 is mandatory. Existing result keys remain; add `"status"` enum `"passed" | "failed" | "incomplete" | "not_applicable"`, `"complete"` boolean and sorted `"failures"` list of maps with `"path"`, `"reason"` and optional `"line"`, `"kind"`, `"site_id"`. Optional policy exclusions remain visible in file classifications and do not imply measured coverage.

### Task 14.1: Missing/unsupported changed coverage regression tests

- [ ] Add failing tests with concrete cases:
  - valid report for lib/demo.ex, diff adds lib/new.ex at line 1 with no report entry: passed=false, complete=false, status=incomplete, reason=missing_changed_source. Same for modification of absent .ex/.exs and rename with added lines into absent destination. No fake zero-hit site.
  - report includes lib/demo.ex but the changed file contains an unsupported branch or condition entry (even if supported changed sites are all covered): fail closed as incomplete with original kind/location/reason available. Include unsupported entry on a neighboring line of the same touched file (conservative file-level rule due to missing spans). Excluded coverage sites in a changed file likewise incomplete unless the entire exact path is explicitly declared outside intended scope. Do not treat recognized unsupported/excluded metadata as a measured site.
  - absent README.md change: not_applicable, no changed sites, no coverage percentage, existing explicit not_in_report classification preserved or more specific documented classification. Default .ex/.exs policy includes test .exs and scripts; show exact-path opt-out for test/example files (clearly marked out_of_scope, not coverage success). A known report path is in default scope regardless of extension.
  - empty diff, pure deletion/removal-only, unchanged pure rename: not_applicable and zero denominators null; preserve successful no-op boolean for compatibility. Changes in a mapped file with no executable sites in a valid report (e.g. original comment-only fixture) are classified not_applicable, not 100%; this is relative to supplied inventory, not proof source is non-executable.
  - direct covered changed sites only: passed=true, complete=true, status=passed. Direct branch 1/2: passed=false, coverage failure with uncovered site ID, status=failed. Multiple files (one covered, one missing): incomplete and false, regardless of iteration order.
  - corrupted report (including missing sites) raises ArgumentError before parsing; no green status. Malformed diff or unsafe path raises ArgumentError rather than classifying an empty diff.
- [ ] Run `mix test test/hering/diff_test.exs`; capture pre-fix false-green results.

### Task 14.2: Scope and incomplete evidence

- [ ] Implement strict default scope: for each section with added lines, path is in scope if in report inventory or ends in .ex/.exs, unless that exact path appears in explicit out_of_scope_paths. Fail closed if scoped path absent; do not silently infer that missing sites mean no changed executable code. Out-of-scope paths must be listed in evidence. Non-source changes and removals are classified not_applicable rather than assigned 100%.
- [ ] For touched in-scope file, conservatively mark any unsupported/excluded entry incomplete; include original reason/location. The current schema lacks end spans; do not use a line-only comparison to silently miss affected guards, macro sites or multiline expressions.
- [ ] Keep existing multiline heuristic and its classification for diagnostic purposes. A heuristic-only mapping with all hits cannot establish completeness; return incomplete (reason=ambiguous_decision_span), not passed. If both coverage misses and incomplete evidence exist, return incomplete, include both failure types; preserve uncovered records and exact supported-site counts. Document that exact span mapping and post-image hash verification require future work: evaluate/2 only has the report and diff, cannot prove source freshness or detect unreported macros. Do not represent "complete" as proof of all actual source semantics; it means no identified incompleteness under the declared report-relative policy.
- [ ] Derive top-level status from failures, incompleteness and applicable measured sites. passed iff status=passed or not_applicable; complete true iff no identified incomplete evidence. Never report not_applicable as 100%. Sort paths/reasons deterministically. Keep fixed 100% threshold for eligible changed sites.
- [ ] Reject unrecognized nonblank diff input, missing file markers for hunks, malformed/truncated hunk/body, inconsistent/unsafe paths and ambiguous quoted paths rather than ignore; support normal Git rename headers and plain unified diff. If binary/unsupported sections cannot be assessed and are in scope, return incomplete or raise ArgumentError. Add tests for malformed header, truncated hunk, garbage, path traversal and ambiguous quoted/escaped source header; allow existing valid diffs, no silent parser recovery. Do not infer changed code from source file name alone beyond declared scope.
- [ ] Re-run targeted tests; update prior expectations only where semantics are explicitly strengthened by this WP (notably heuristic-only multiline and not_applicable status). Add actual git diff from a temporary fixture tree introducing an unreported .ex file and verify false; add it to report with a zero-hit branch and verify failure; valid fully covered report passes. No changes to owner-controlled oracle.
- [ ] Document exact scope, exclusions, statuses and example agent rule: only measured passed (or explicitly accepted not_applicable) permits the CI gate; incomplete is always a blocker. Run all cumulative verification and submit WP14 PR with reproductions.

## Cumulative verification for each WP

- `mix format --check-formatted`
- `mix compile --warnings-as-errors`
- `mix test`
- `python3 harness/check.py --self-test`
- `python3 harness/check.py --verify`
- CI matrix Elixir 1.18/OTP 27 and 1.20/OTP 28 including self-coverage artifacts.
- Record exact commands, exit codes, failing-before/passing-after tests, known limitations and commit SHA. Never report independent acceptance until owner reviews. New regression tests are implementation tests, not modifications to existing oracle. No release without both WPs accepted.
