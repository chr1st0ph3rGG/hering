# Hering contributor contract

Use [GitHub Issues](https://github.com/chr1st0ph3rGG/hering/issues) for new
bugs, enhancements and release preparation. Read [SPEC](docs/SPEC.md) and
the relevant support/architecture decisions before changing behavior. The
numbered development work packages and dated plans are
[historical records](docs/superpowers/plans/README.md), not an active backlog.

- Keep each change focused on its issue. First reproduce a reported defect
  with a failing regression test; fix only confirmed behavior, then run the
  focused and ordinary verification gates. Link the issue in the PR and
  close it with evidence if the defect cannot be reproduced.
- Keep production code in Elixir. Python is only an independent harness.
  No unrelated refactors or speculative rewrites.
- Treat the SPEC, this contract, harness/check.py and harness/fixtures/ as
  owner-controlled acceptance contracts. Do not change expectations, disable
  checks, weaken gates, hide failures or exclude code to obtain a pass.
  Propose changes to the contract separately for owner approval.
- Never report unsupported or unknown coverage as covered, uncovered with
  invented denominator, or 100%. Never merge line counts into branch or
  condition numbers. Count unexecuted sites from inventory, not observed hits.
- Do not instrument guards with ordinary function calls, evaluate user
  expressions twice, change short-circuit behavior, leak instrumentation
  into production builds or suppress user exceptions.
- Preserve the approved backend decisions and runtime dependency policy: no
  production dependency on :cover; the separate reference run approved in
  ADR 0006 is unchanged. No in-place rewriting of project source files or
  network service required
  to measure coverage.
- PR handoff: linked issue, commit SHA, changed behavior, exact verification
  commands and exit codes, relevant fixture evidence, known limitations and
  unresolved failures. Record evidence under .hering/evidence/
  (ignored). Do not fabricate results.
- If a public API, acceptance criterion or runtime compatibility issue is
  ambiguous, document it and ask the owner before changing the contract.
- Ordinary acceptance gates remain cumulative: format, warnings-as-errors
  compilation, project tests, independent oracle self-test and verification,
  Hering self-coverage and HTML report, and existing release evidence
  controls across the established CI matrix. A passing test run is not
  equivalent to a passing coverage gate.
- External ecosystem benchmarks are not routine per-issue gates. Run the
  full pinned core benchmark on both runtime pairs with three repetitions
  only for benchmark/release evidence or explicit owner request. Use
  deterministic local regressions and, when warranted, a bounded upstream
  smoke test for intermediate changes. Never describe smoke tests as full
  benchmark evidence.
- Releases require independent acceptance of the existing release criteria.
  Do not self-approve, publish packages or merge protected branches unless
  instructed by the owner.
