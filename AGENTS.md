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
- Verification commands are cumulative. Run earlier accepted gates on every WP. A passing test run is not equivalent to a passing coverage gate.
- No self-approval of release; release evidence needs independent review. Do not publish packages or merge protected branches unless instructed.

DeepSeek may implement the production code. This repository starts with the harness and planning artifacts, not implementation.

