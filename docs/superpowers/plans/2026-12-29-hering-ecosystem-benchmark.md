# Hering WP12: Ecosystem Compatibility & Coverage Benchmark Implementation Plan

> **For agentic workers:** Use superpowers:executing-plans if available. Follow AGENTS.md; DeepSeek implements, owner independently accepts. Steps use checkbox syntax.

**Goal:** Independently exercise the published Hering interfaces against unchanged upstream Elixir tests, measure practical coverage and overhead, and expose compatibility failures without cherry-picking.

**Priority:** P1. **Dependencies:** WP08 accepted. WP09-WP11 are not required; no new coverage metric is introduced.

**Architecture:** An opt-in external Python 3 standard-library harness drives isolated Mix processes and validates canonical reports. Target repositories are pinned before measurement; baseline, native coverage and Hering use separate copies with the same upstream sources, dependencies, runtime and test selection. The benchmark is a consumer of Hering, not a second instrumentation engine.

**Tech stack:** Linux, Git, Python 3, Mix/ExUnit, Elixir 1.18/OTP 27 and 1.20/OTP 28 (exact patch versions recorded), GNU time or equivalent process-tree measurement, GitHub Actions.

**Spec:** [Product contract](../../SPEC.md), [support matrix](../../SUPPORT.md), [agent contract](../../../AGENTS.md). Benchmark acceptance is independent of the product release thresholds.

## Global constraints

- No changes to existing owner-controlled fixtures, oracle, manifest or spec by implementers. New benchmark test expectations must not be weakened to obtain a pass.
- No edits to upstream application or test sources, no added exclusions, no new flaky-test suppression and no selective test filtering to improve results. A minimal, reproducible temporary Mix configuration overlay may add the local Hering dependency or configure native coverage; log its diff and apply equivalent harmless dependency setup to all modes. If existing coverage configuration conflicts, record the exact overlay and compare only explicitly common scope.
- Pin exact upstream commit SHA, lockfile SHA256 (or explicitly missing), resolved dependency versions/checksums, Hering SHA, OS/architecture, runtime patch versions and commands before collecting results. For projects without a lockfile, resolve once and share the frozen dependency set across all modes, recording its lock/hash. No floating branches, tags alone or silent dependency upgrades. Run untrusted upstream code in disposable isolated environments without credentials or repository write tokens; allow network for controlled dependency fetch only where feasible, and record access needs.
- Measure original project sources only. Preserve unsupported/excluded entries; unrecognized external macro expansion makes completeness unknown even if the report says zero unsupported. No claim of full branch or condition coverage under that uncertainty. Never treat unsupported metrics as 0% or 100%.
- No performance promise, no ranking of upstream test quality, no MC/DC claim, no automatic publication. Coverage numbers do not prove semantic correctness.
- Benchmark is opt-in and separate from ordinary CI and product runtime. External package failures must not weaken existing P0 gates. Timeouts and setup failures are results, not successes.

## Corpus (freeze before first Hering run)

| Project | Repository | Role |
|---|---|---|
| Jason | https://github.com/michalmuskala/jason | required: parser, guards and pattern matching |
| Decimal | https://github.com/ericmj/decimal | required: numeric decisions |
| Plug | https://github.com/elixir-plug/plug | required: library control flow |
| NimbleParsec | https://github.com/dashbitco/nimble_parsec | required attempt: macro-heavy stress |
| Broadway | https://github.com/dashbitco/broadway | extended: concurrency |
| Ecto | https://github.com/elixir-ecto/ecto | extended: macros and DSL |
| Phoenix | https://github.com/phoenixframework/phoenix | extended: framework stress |

Resolve a documented upstream release compatible with the intended runtime for each target, then freeze full 40-hex commit SHAs in the lock/manifest before any Hering measurements. Record exact tag and selection rationale. Do not select or replace a target revision on the basis of its Hering result. Extended targets must be listed even if not attempted; full profile attempts all seven.

If a target cannot run on one runtime, record why from the baseline logs rather than invent a comparable result. The core acceptance requires at least three distinct required projects with comparable baseline/native/Hering runs on at least one runtime each, attempting all four on both runtime pairs; a shortfall remains an open blocker, not a pass. Extended compatibility failures are useful evidence.

## Review focus

- Baseline failure, timeout or test discovery mismatch: no compatibility pass.
- Missing, stale, invalid or inconsistent report: no metric result.
- Different line inventories: compare only common file/line identities and show both exclusive sets.
- Instrumentation changes source or lockfile: fail fidelity even with tests passing.
- Flaky or partially supported runs: retain all repetitions and mark uncertainty; never publish misleading green summaries.

## Task 1: Frozen corpus and isolation

**Files:** create `benchmarks/ecosystem/projects.json`, `benchmarks/ecosystem/runner.py`, `benchmarks/ecosystem/test_runner.py`.

**Interfaces:** `load_manifest(path: Path) -> dict`; `python3 benchmarks/ecosystem/runner.py --manifest PATH --profile core|full --out DIR --repetitions N`; defaults core, N=3 (minimum 3 for evidence). Add `--dry-run` (validate/print plan without clone or execution), and a bounded per-command timeout option.

- [ ] Write failing unittest cases: reject missing/duplicate IDs, floating or invalid SHA, unsafe local paths, missing required project; dry-run does not execute subprocesses; reject output directory inside target checkout; retain all targets regardless of status.
- [ ] Run `python3 -m unittest discover -s benchmarks/ecosystem -p 'test_*.py'` and record red.
- [ ] Implement manifest validation, exact pins, unique temp directories, preparation, immutable source/lockfile fingerprints, logged overlay, frozen dependency setup and command timeout. Run subprocesses without a shell or inherited secret credentials.
- [ ] Re-run tests and dry-run; manifest lists all seven targets, each selected revision and profile, no dependency on network for dry-run.

## Task 2: Differential execution and resource measurement

**Files:** modify `runner.py`, `test_runner.py`; create `benchmarks/ecosystem/collect.exs` if needed for a shared ExUnit event collector outside upstream source.

**Interfaces:** `run_case(target: dict, mode: str, seed: int, workdir: Path) -> dict`; modes baseline (`mix test`), native (`mix test --cover` with actual Erlang :cover), hering (`mix hering` or verified adapter). Record command, exit code, test IDs/outcomes/counts including skipped/excluded, timing, peak RSS (bytes and measurement method), logs, and source fingerprints. Same full upstream suite, seed, env, deps, build state and formatter/collector for each mode.

- [ ] Test classification: baseline fail => baseline_failed; native unavailable => native_unavailable; baseline pass/Hering fail => hering_failed; timeout => timeout with stage; equal exit but different test identities/outcomes => fidelity_mismatch; changed source/lockfile or missing event evidence => invalid/inconclusive; repeated disagreement => flaky. No green outcome for any of these.
- [ ] Run focused tests red. Implement fresh isolated mode copies, consistent warm build for run-time measurement (record setup/compile separately), fixed shared seed list and deterministic rotating mode order, process-tree timeouts, stdout/stderr and outcome collection. Disable inherited coverage thresholds only by transparently equivalent temporary config if needed to measure, not by modifying test logic; record this, preserve native coverage output. Compare source bytes before/after for each mode. Native comparator is allowed ONLY in external benchmark, never in Hering production code.
- [ ] Repeat at least three times per target/runtime/mode; retain all raw results, median duration and peak RSS and min/max; calculate overhead ratios only for comparable successful runs on same host/runtime. No overhead percentage when baseline zero/missing. Report missing RSS as null with reason, not zero.
- [ ] Run unittest suite green; prove synthetic mismatched-discovery and nonzero exit cases cannot be reported as compatible.

## Task 3: Independent report validation and coverage comparison

**Files:** create `benchmarks/ecosystem/compare.py`, `benchmarks/ecosystem/test_compare.py`, `benchmarks/ecosystem/report.schema.json`.

**Interfaces:** `validate_hering_report(report: dict, source_root: Path) -> dict`; `compare_lines(native: dict, hering: dict) -> dict`; `summarize(runs: list[dict]) -> dict`. Benchmark schema version 1 (separate from canonical Hering report schema).

- [ ] Add failing tests: duplicate site IDs, wrong hashes, negative/noninteger hits, impossible totals/percent, unknown site kind, missing required metric, stale report, zero denominator, mismatched source inventory, unsupported or excluded sites and unidentified macro completeness. Example common lines A:1 and A:2, native hits [1,0], Hering [1,1], native-only A:3 and Hering-only A:4 => common 2, native 1/2, Hering 2/2, disagreement A:2, exclusive sets A:3 and A:4. Never subtract percentages with different denominators. A valid 0/0 metric is null, not 100.
- [ ] Run unit tests red. Independently validate canonical report from original files and exact hit counts; recompute covered/total/percent, verify path scope and hashes, unsupported/excluded reason/location, and compare inventory stability across repeats. Distinguish metric supported-site ratio from completeness: partial/unknown/complete, with unknown for unresolved external macros. Do not fabricate a denominator for unsupported constructs.
- [ ] Export native per-file/line hits from the native coverage run (e.g. OTP :cover analysis in that VM before teardown); canonicalize against original project files. If raw common identities are unavailable, label native comparison unavailable rather than comparing text report percentages. Use per-mode denominators for individual metrics, common-line sets for comparisons. Include native-only/Hering-only/disagreement lists and reasons when known.
- [ ] Emit versioned `summary.json` plus per-run raw logs, canonical reports and machine-readable native line counts. Include test parity state, report validation state, support completeness, baseline/native/Hering outcomes, raw counts and percentages for all five Hering metrics, unsupported grouped by kind/reason, exclusions, performance, pins and reproducibility instructions. No averaging coverage percentages across targets. Unit tests green.

## Task 4: Execute on the actual ecosystem and publish evidence locally

**Files:** create `benchmarks/ecosystem/README.md`, `docs/ECOSYSTEM_BENCHMARK.md`, `.github/workflows/ecosystem-benchmark.yml`; modify `.gitignore` only if needed for generated benchmark artifacts.

- [ ] Add opt-in workflow_dispatch with core/full profiles and the two runtime pairs, bounded timeouts, read-only permissions, clean isolated workspace, always-upload evidence (including failed/timeout runs), no publish/deploy credentials. Artifacts under `.hering/evidence/WP12/` locally. Keep network-dependent runs out of ordinary PR tests.
- [ ] Run unit tests, then real core profile on both runtime pairs. Record all target results, including incompatible environments; execute extended profile or explicitly mark unattempted targets with reasons. Require at least three comparable required projects as described above, not necessarily full coverage support. Every baseline-pass/Hering-fail, mismatch, invalid report or flaky run must be conspicuous in summary. If any discovered Hering correctness/fidelity regressions remain, WP12 is not accepted; record minimal reproducible issue and propose separately scoped fix. Unsupported coverage honestly reported is not by itself a fidelity failure.
- [ ] Document findings per target/runtime: test parity, five raw metric counts and percentages (with completeness), native common-line disagreement, unsupported/excluded entries, observed timing/RSS, reproducible exact commands, limitations. Include at least one concrete source location with a line hit but uncovered decision or condition when observed; if none, say none observed. Never invent results.
- [ ] Verify owner-controlled original files unchanged, rerun `mix format --check-formatted`, `mix compile --warnings-as-errors`, `mix test`, `python3 harness/check.py --self-test`, `python3 harness/check.py --verify`, benchmark unit tests and dry-run. Capture exact exit codes. A complete benchmark can document incompatibility; do not mark WP accepted until evidence, minimum comparable corpus, and fidelity qualification reviewed by owner.
- [ ] Submit a single WP12 PR with manifest, runner, tests, documentation and evidence links. No upstream repository changes, no release, no claims beyond evidence. If production fixes are required, propose separate work packages/PRs preserving the failing reproducer.

## Exit criteria

The reviewer can reproduce the corpus from pinned revisions and inspect every run (including failures). At least three required projects have comparable test parity, valid reports, and native line comparisons on at least one tested runtime each. Repeated measurements and uncertainties are reported. External macro visibility gaps are explicit; no unsupported metric is converted to a passing gate. Existing acceptance harness remains intact and green.
