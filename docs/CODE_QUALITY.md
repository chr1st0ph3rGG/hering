# Static analysis

The repository has three supplementary workflows, separate from the existing
CI and release acceptance gates. They run on pull requests and pushes to main
and can be started manually. No analysis tool is a Hering package dependency.

| Workflow | Scope | Initial policy |
| --- | --- | --- |
| Code quality / Credo | Production Elixir (`lib/**/*.ex` and `mix.exs`) | Strict findings are reviewed individually; new or changed findings fail the check. |
| Code quality / Sobelow | Elixir library, Mix tasks and scripts | New or changed findings at any confidence and partial scans fail the check. Reviewed individual occurrences are recorded in the v2 baseline. No Phoenix router is assumed. |
| Dialyzer | Compiled production Hering BEAMs | New or changed type discrepancies fail the check; library PLT is built separately. |
| CodeQL | Python and GitHub Actions | Findings appear in GitHub Code scanning; workflow status indicates analysis execution, not absence of findings. |

The initial checks are **not added to the required branch or release gates**.
Review each new or changed finding before accepting it or deciding which
checks should become mandatory. Sobelow's owner-approved v2 review baseline
records each accepted occurrence, its evidence, owner and contextual reason;
no whole rule, file or confidence level is ignored. Never regenerate or
apply the baseline automatically. Do not rewrite AST code just to satisfy a
complexity metric. Credo's `.credo-review.json` records individual reviewed style, design and
refactoring diagnostics, including the check, message, scope and nearby source
hash. Its independent `harness/check_credo.py` consumes each match only once;
new diagnostics, altered message/severity/context, malformed analyzer output and
analysis failures fail CI. Warning-category findings cannot use this baseline.
Test fixtures are excluded by analysis scope and remain covered by ordinary CI.
The baseline is not regenerated automatically; review changes explicitly.
Dialyzer's `.dialyzer-review.json` records five identical compiler-generated
line-1 matching diagnostics localized to five functions via diagnostic tracing
in [CI](https://github.com/chr1st0ph3rGG/hering/actions/runs/52974775793/job/164019220287).
The public API does not expose function IDs, so the review requires exact
warning term, file bytes (SHA-256), multiplicity and analysis runtime. A new
warning or a change to any of these inputs remains a failure. No Dialyzer
warning category or function is disabled. The conservative source checks
remain unchanged. OTP 28's raw CLI printer was observed crashing; the public
API is used instead. The library PLT permits only the known exact Hex 2.8.0
upstream missing-type diagnostic during construction, not during Hering analysis. The tools do not replace the oracle or semantic differential
tests, and a passing run does not prove correctness or security.

Credo and Sobelow are installed as version-pinned standalone escripts on an
ephemeral runner. Dialyzer comes with the pinned OTP version. The analysis
runtime is Elixir 1.20.5 / OTP 28.5; the ordinary two-runtime CI matrix remains
unchanged. Hex may resolve transitive tooling dependencies during installation.

CodeQL uses advanced workflow setup. If GitHub Code scanning default setup was
already enabled, disable default setup before using this workflow to avoid
duplicate/conflicting analysis. CodeQL does not analyze Elixir.

The workflows use ordinary `pull_request` events, do not access release secrets,
and do not deploy PR artifacts.

For findings that may disclose a vulnerability, follow the repository's private
vulnerability reporting procedure rather than opening a public issue.
