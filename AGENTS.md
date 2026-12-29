# Hering agent contract

Read docs/SPEC.md, docs/superpowers/plans/2026-12-29-hering.md and harness/work-packages.json before writing code.

- Implement one ready work package at a time; dependencies must be accepted before starting. Keep the product implementation in Elixir. Python is only an independent harness.
- Write failing regression tests first; run them, implement the smallest correct change, run them again, then run all established gates. Commit separately per WP. No unrelated refactors.
- Treat harness/check.py, harness/fixtures/, harness/work-packages.json, docs/SPEC.md and this file as owner-controlled acceptance contracts. Never change expectations, disable checks, weaken gates, hide failures, or exclude code to obtain a pass. Propose contract changes separately for owner approval.
- Never report unsupported or unknown coverage as covered, uncovered with invented denominator, or 100%. Never merge line counts into branch or condition numbers. Count unexecuted sites from inventory, not from observed hits.
- Do not instrument guards with ordinary function calls, evaluate user expressions twice, change short-circuit behavior, leak instrumentation into production builds, or suppress user exceptions.
- No production dependency on :cover. No rewriting project source files in place. No network services needed to measure coverage.
- Each WP handoff: WP ID, commit SHA, changed files, exact commands and exit codes, test fixture evidence, known limitations, unresolved blockers. Write evidence under .hering/evidence/ (ignored); do not fabricate results.
- If a public API, acceptance criterion or runtime compatibility issue is ambiguous, stop and document the question. Do not silently relax the contract.
- Verification commands are cumulative for the ordinary correctness gates: formatting, warnings-as-errors compilation, project tests, independent oracle self-test and verification, and Hering self-coverage report. Run the relevant focused regression tests first; run ordinary gates at WP acceptance, with the established CI matrix. A passing test run is not equivalent to a passing coverage gate.
- External ecosystem benchmarks are explicitly NOT cumulative per-WP gates. Run the full pinned core benchmark (both runtime pairs, three repetitions per WP12) only for WP12/WP22 benchmark or release evidence, or when the owner explicitly requests it. For intermediate runtime, compiler, instrumentation or report changes, use local deterministic regression fixtures; a bounded targeted upstream smoke test is optional if it addresses a concrete compatibility question. If benchmark tooling changes, test the affected harness and use a dry-run where useful. Do not start a full benchmark as part of routine WP acceptance; record deferred benchmark evidence honestly, and never describe smoke tests as full benchmark evidence.
- No self-approval of release; release evidence needs independent review. Do not publish packages or merge protected branches unless instructed.

DeepSeek may implement the production code. This repository starts with the harness and planning artifacts, not implementation.

