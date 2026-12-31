# Ecosystem compatibility benchmark (WP12)

This document explains the opt-in external benchmark in `benchmarks/ecosystem/`
and how its results must be read. Exact measured numbers are in
`docs/ECOSYSTEM_BENCHMARK_RESULTS.md`; raw artifacts stay under
`.hering/evidence/WP12/` (gitignored) and are reproducible with the commands
below.

## Purpose and boundaries

The benchmark is an independent consumer of Hering's interfaces: the canonical
report schema, `mix hering`, the `test_coverage` adapter and the local Hering
path dependency. It is not a second instrumentation engine and never edits
upstream test files. Python 3 standard library is used only for orchestration,
validation, comparison and aggregation; ordinary CI does not run this
network-dependent benchmark. The opt-in workflow is
`.github/workflows/ecosystem-benchmark.yml` (`workflow_dispatch`, `core`/`full`,
explicit runtime matrix).

Corpus manifest `benchmarks/ecosystem/projects.json` (schema version 1) pins
seven real Elixir projects by tag and exact 40-hex commit SHA:

| Target | Role | Tag | Commit | Repository |
|---|---|---|---|---|
| decimal | required | v3.2.1 | `86e05e26827e3c7b6f5d4a1c795df08c7f527cbd` | https://github.com/ericmj/decimal.git |
| jason | required | v1.4.5 | `4ede42858eb19f80ec9e863aab52df466eab8608` | https://github.com/michalmuskala/jason.git |
| plug | required | v1.21.0 | `41d2f0f9b4e73d63f1186f5eebac1cd81d8e91a9` | https://github.com/elixir-plug/plug.git |
| nimble_parsec | required | v1.4.2 | `e20b0b366463695bff1040120700efdd8d31ae05` | https://github.com/dashbitco/nimble_parsec.git |
| broadway | extended | v1.3.1 | `0d09c6eceffe849a78383e6ad5ebdad205ba14cc` | https://github.com/dashbitco/broadway.git |
| ecto | extended | v3.15.0 | `3476e19df6bef78c47f9919a3d26ccae65513767` | https://github.com/elixir-ecto/ecto.git |
| phoenix | extended | v1.8.19 | `5cf7b8ec0c136204e287a5df77ca2878f9a8556b` | https://github.com/phoenixframework/phoenix.git |

Runtime pairs:

- `elixir-1.18.4-otp-27.3.4` — Elixir 1.18.4 on Erlang/OTP 27.3.4.
- `elixir-1.20.5-otp-28.5` — Elixir 1.20.5 on Erlang/OTP 28.5.

The manifest validation rejects missing required targets, duplicate IDs,
floating/branch/short SHAs, unsafe local paths (relative, traversal, root), bad
runtime pins, and output directories inside a target checkout's `local_path`.
`--dry-run` prints a plan without subprocesses, network access or target
checkouts.

## Isolation and fidelity protocol

For each target the runner:

1. Clones the pinned commit into a unique temporary directory and verifies
   `git rev-parse HEAD` equals the pinned 40-hex SHA (never a floating branch).
2. Records the original source fingerprint (SHA-256 per project-relative file,
   excluding `.git`, `_build`, `deps`, `cover`, `_gleam_artifacts` and generated
   lockfiles) plus the original lockfile presence/SHA-256.
3. Creates an external temporary Mix overlay (`MIX_EXS`, never written into the
   upstream tree) that delegates to the original `mix.exs` and adds exactly one
   local path dependency on this Hering repository for **all three modes**, so
   baseline/native/Hering see the same dependency graph. The generated overlay
   and unified diff are kept per target (`overlay.exs`, `overlay.diff`).
4. Runs `mix deps.get` and `mix deps.compile` once in a prepared template. The
   resolved dependency versions and hex checksums are parsed from `mix.lock`
   and recorded; the frozen lockfile SHA-256 is shared by all modes and
   inspections. If a target has no lockfile it is recorded explicitly as
   missing. Source files are fingerprinted again after preparation to prove
   setup changed no upstream source.
5. For every repetition and mode, copies the prepared template to a fresh case
   directory and runs in a sanitized environment (`HOME`, `MIX_HOME`,
   `HEX_HOME`, `TMPDIR` isolated; inherited tokens/secrets stripped; `MIX_ENV=test`):
   - `baseline`: `mix test` with the external formatter only;
   - `native`: `mix test --cover --export-coverage bench_native` using Erlang
     `:cover`, then an independent Elixir export script extracts exact per-line
     call counts from the exported `.coverdata`;
   - `hering`: `mix hering` with the external formatter (loads Hering's own
     R1-coverage adapter path, no second coverage engine).
6. A warm compile precedes the timed test command in every mode and is recorded
   separately (`setup_seconds` / `warm_compile.json`). Duration is the full
   isolated process wall time of the mode test command; peak RSS is per-child
   `os.wait4` `ru_maxrss` (process and waited children). No RSS value is
   fabricated: unavailable measurements stay `null` with a reason.
7. Upstream test events are collected by an external ExUnit formatter loaded via
   `elixir -r collect.exs`; no upstream test or source file is modified. Every
   run's test identities, states and reason strings are compared across modes.
8. Before and after each timed run the runner re-verifies source fidelity and
   the frozen lockfile SHA-256. A changed source, changed lockfile, missing or
   malformed events/report/native export, timeout or non-zero exit is a failure
   classification, never an `ok` run.

Repeated runs use seeds 1000, 1001, 1002 and rotate mode execution order per
target/repetition. All intermediate logs, event lists, raw Hering reports,
native line exports and metadata are retained under the output directory.

### Fail-closed classifications

Only `status: "ok"` runs enter compatible comparisons. The classifier keeps
these non-green outcomes explicit:

| Classification | Condition |
|---|---|
| `timeout` | command exceeded the timeout; `timeout_stage` records setup, warm compile, test or native export |
| `baseline_failed` | baseline `mix test` non-zero; propagated to other modes in the same repetition |
| `native_unavailable` | native command non-zero or raw `:cover` line export unavailable |
| `hering_failed` | Hering command non-zero (baseline passed) |
| `fidelity_mismatch` | equal exit but test identities/outcomes differ from baseline (e.g. discovery difference) |
| `invalid` | missing/malformed test events, invalid canonical report or changed source/lockfile |
| `flaky` | repetitions of a mode disagree on test outcomes or classification |
| `setup_failed` | clone/prepare/warm-compile failure before measurement |

A target is `comparable` only when baseline, native and Hering all have an `ok`
run, test parity is `equal`, and every Hering report is valid. Failed targets
are retained in raw runs and summary entries. No classification is reported as
covered or compatible by convenience.

## Report validation and comparison semantics

`compare.py` independently validates canonical Hering reports against the real
source tree: schema version, required fields, exact SHA-256 of every referenced
source file, unique site IDs, valid file/line/column/kind/outcome/hit values,
summary counts equal the recomputed site inventory, percentages consistent with
counts (and `null` for 0/0), and unsupported/excluded location metadata. A
stale report (source changed without hash change) is invalid.

Coverage completeness is reported separately from supported-site ratios:

- `partial` when explicit `unsupported` or `excluded` entries exist;
- `unknown` when explicit entries exist and/or source contains conservative
  external macro expansion indicators (`use`, `import`, `require`, module hooks
  such as `@derive`/`@before_compile`) that Hering cannot inventory before
  expansion;
- `complete` only when neither applies.

All four measured required targets have explicit unsupported entries and
external macro indicators, so their completeness is **`unknown`**. Their
coverage percentages below are supported-site ratios only, never presented as
100% or as coverage of unsupported constructs. Metric kinds are kept separate;
line, statement, function, branch and condition counts are never merged.
Unsupported site counts are reported by kind/reason. For Decimal and Jason,
three repetitions have slightly different coverage counts because upstream
property-based tests draw different random inputs per repetition; native
`:cover` shows the same variation. `coverage_stable` is therefore `false` for
those two targets, the raw runs retain every repetition, and the summary values
in this report are the seed-1000 run (not an average). NimbleParsec and Plug
have `coverage_stable: true`.

Native line comparison uses exact `(file, line)` line-hit identities from
`:cover` data. Percentages are computed only on **common** line identities
(same denominator for both systems); exclusive lines and disagreements are
listed separately. Native-only lines are not folded into Hering's denominator
and Hering-only lines are not folded into native's.

## Line-coverage parity oracle contract (WP40.1)

The WP22/WP12 measurements above and in
`docs/ECOSYSTEM_BENCHMARK_RESULTS.md` are **historical common-line
diagnostics, not current line-parity evidence**. In that historical pass the
common-line denominators were Decimal 852, Jason 534, NimbleParsec 604 and
Plug 1801, there were 44 documented covered/uncovered disagreements
(41 Jason compile-time lines, 1 NimbleParsec `cond` line, 2 Plug `cond`
lines), and the native and Hering denominators differed. Those numbers must
not be reused as a current parity proof or silently compared as if inventories
were equal.

The line-parity reference is the default Mix `:cover`-backed baseline run of
the same project with identical source bytes, module scope, ExUnit options,
frozen dependency/build inputs and runtime. Native evidence is obtained from
the unmodified baseline application using real
`:cover.analyse(module, :coverage, :line)` and
`:cover.analyse(module, :calls, :line)` results for every cover-compiled
module; the executable line inventory (including zero-hit executable lines)
and covered/uncovered status come from `:cover`, never from deriving or
synthesizing them from Hering's report. `:cover`'s synthetic line 0 entries
are excluded from the 1-based source-line key and retained/explicitly marked
as excluded non-positive lines in raw export metadata.

The primary comparison key is **project-relative source file + 1-based line**.
Raw native export (`export_native.exs`) retains per-module records
(`module`, `file`, `calls`, `coverage`) alongside the file/line aggregates
`files` (sum of calls) and `line_coverage` (covered boolean, OR of module
coverage). `compare.validate_native_export` verifies that the file aggregates
equal the exact per-module aggregation and rejects errors, unmapped modules,
malformed maps or calls/coverage inconsistencies; multiple modules or clauses
sharing one source line are summed per file/line and retained per module in
raw evidence. If Mix's module-based summary and Hering's file/line summary
diverge by design, both must be recorded and a narrow contract decision is
required before changing the schema or site IDs; unlike denominators are never
compared and no module is silently dropped.

`compare.full_line_parity(native, hering, ...)` is a separate verdict
(`pass`, `fail`, `inconclusive` or `not_applicable`) distinct from the legacy
common-line diagnostics and benchmark comparability classification. A `pass`
requires valid complete oracle evidence, explicitly equal test events, exact
equality of the non-empty executable line inventory, equal covered/uncovered
status for every identity, strictly equal integer covered/total counts (percent
is derived only), and exact call-count equality. Native-only/Hering-only sets,
covered/uncovered disagreements and call-count disagreements are all retained
in the result. An empty intersection is never parity; a verified truly empty
inventory is `not_applicable`. Missing/malformed/unmapped oracle evidence or
unequal/unknown test events cannot yield a passing verdict.

Each repetition's native/Hering pair is evaluated by
`compare.full_line_parity` (not runner exit code or the legacy common-line
`compare_lines` summary) and the verdict is persisted raw as
`full_line_parity.json` in both the native and Hering run directories and in
`runs[].full_line_parity`. `summary.json` target entries carry `line_parity`
with the overall verdict, `all_passed`, verdict counts, and one full verdict
entry per repetition (`repetition`, `seed`, native/Hering covered/total/percent,
native-only/Hering-only lines, covered/uncovered disagreements, exact
hit-count disagreements, mapping/oracle errors and reasons). An unevaluated or
inconclusive repetition remains `inconclusive` and can never be counted as
passing.

### Native discrepancy classification

Disagreements are not dismissed as noise. In the measured corpus every
disagreement falls into one of two explicitly defined semantic differences:

1. **Native line covered / Hering line uncovered** (NimbleParsec line 1006,
   Plug `ssl.ex` lines 193–194):
   these are decision-condition lines in `cond` clauses. OTP `:cover` counts the
   condition expression evaluation as a line hit, while Hering defines `line`
   from executed statements and reports conditions/branches as separate site
   kinds. Concrete evidence from the Plug report: line 193 condition sites were
   evaluated 17 times while the `fail/1` statement on that line was never
   executed (`statement` hits 0), so Hering line coverage is 0 and native line
   hits are 17. The difference is metric definition, not hidden instrumentation
   outside supported sites; conditions and branches remain visible as separate
   Hering sites.
2. **Hering line covered / native line uncovered** (Jason `lib/codegen.ex`
   lines 55, 56, 60, 64 and 37 more): these helper functions execute during
   test compilation/macro expansion (`@derive Jason.Encoder` in test modules),
   while the native `:cover` run's line hits do not include that compile-time
   execution. Hering records runtime hits whenever instrumented module code
   executes, including during test compilation. Again this is measurement-scope
   difference, documented rather than dropped.

Exclusive (`native_only`/`hering_only`) line identities also differ by metric
definition (function heads/macro declarations/decision-only lines versus
statement-derived lines); their counts are reported per runtime pair and never
used as a shared denominator.

## WP12 harness findings fixed separately

Running the benchmark exposed two real compatibility blockers in production
Hering instrumentation, reproduced on pinned upstream sources and fixed in a
separate PR (#15, regression tests in
`test/hering/protocol_nested_module_test.exs`):

- Protocol-only files (`defprotocol`/`defimpl`, e.g. Jason `lib/encoder.ex`)
  previously failed with `{:instrument_failed, file, :no_module_defined}`.
  `defimpl` bodies were not instrumented and quoted `defimpl` templates could
  crash module collection.
- Nested modules inside a module (e.g. `Plug.Conn.NotSentError` in
  `lib/plug/conn.ex`) were expected under an unqualified module name and failed
  with `{:module_missing_after_compile, file, NotSentError}`.

PR #15 adds protocol/implementation recognition, relative nested module naming,
annotation-aware impl type lists and ignoring quoted implementations. The
benchmark runs recorded below use the tree containing that fix (commit
`4ce7240be7de068572c6c689e7bda7efc4ef8d1c` at measurement time, clean tree).

## Commands and recorded evidence

The refreshed WP22 release-evidence runs were executed locally on 2026-12-29
under Linux x86_64 (2 vCPU, ~4 GB RAM container), Python 3.14.9, with the
Hering tree at commit `05699dffce93c58060daa4da6adeff88e56f0b52` (clean); the
earlier WP12/WP18/WP19/WP24/WP25 runs remain in their evidence directories:

```sh
# Elixir 1.18.4 / OTP 27.3.4
python3 benchmarks/ecosystem/runner.py \
  --manifest benchmarks/ecosystem/projects.json --profile core \
  --out .hering/evidence/WP22/core-1.18.4-otp-27.3.4 \
  --repetitions 3 --timeout 120

# Elixir 1.20.5 / OTP 28.5
python3 benchmarks/ecosystem/runner.py \
  --manifest benchmarks/ecosystem/projects.json --profile core \
  --out .hering/evidence/WP22/core-1.20.5-otp-28.5 \
  --repetitions 3 --timeout 120
```

Both commands exited 0. Each output contains `summary.json`, `pins.json`,
`runtime.json`, per-target overlay/pin/log files and full per-run raw artifacts
(`stdout.log`, `stderr.log`, `events.json`, `hering_report.json`,
`native_line_hits.json`, `native_comparison.json`, `meta.json`). The `full`
profile (extended Broadway/Ecto/Phoenix targets) was **not run** in this local
evidence pass; those targets are manifest-pinned only and no results or
coverage claims are made for them. This is a partial evidence scope (core
complete on both runtime pairs, extended unmeasured) stated explicitly.

Relative to WP25, WP20 adds explicit unsupported entries for 23 tail-position
Boolean right-operand conditions (condition totals and unsupported inventory
updated in `docs/ECOSYSTEM_BENCHMARK_RESULTS.md`); source inventory and
line/statement/function/branch counts and native-line comparisons are
unchanged, while WP21 provenance/freshness changes add no measured hit-path
overhead. All 36 runs per runtime pair are `ok`.

Local cumulative gates on the measured tree: `mix format --check-formatted`,
`mix compile --warnings-as-errors`, `mix test` (188 tests), `mix hering`,
`python3 harness/check.py --self-test` and `python3 harness/check.py --verify`
exited 0 under both runtime pairs;
`python3 -m unittest discover -s benchmarks/ecosystem -p 'test_*.py'` ran 42
tests successfully. The benchmark is not part of `harness/check.py` or ordinary
CI.

## Known limitations

- Local timing/RSS numbers are indicative only (shared 2 vCPU container, one
  host, 3 repetitions, warm `_build` copies, external formatter loaded in both
  modes). Ratios are reported per target with raw min/median/max and are never
  overlaid as a global percentage; no claim is made about other hardware.
- The native comparison covers line metrics only; statement, branch, condition
  and function metrics have no independent `:cover` counterpart and are reported
  as Hering supported-site metrics with completeness flags, not validated
  against a second engine.
- All targets fall into `unknown` completeness because Hering cannot inventory
  external macro expansions before expansion; explicit unsupported site counts
  are preserved and excluded from covered counts.
- Decimal and Jason property-based tests make coverage counts vary slightly
  between repetitions (identical variation in native `:cover`); the summary
  records `coverage_stable: false` and retains each raw run.
- The opt-in workflow requires network access to clone pinned upstreams and
  fetch Hex packages; the exact OTP patch check relies on the toolchain root
  path containing the pinned OTP version (true for the local portable toolchains
  and `erlef/setup-beam` layouts that include the version).
- Benchmark outputs are evidence artifacts under `.hering/evidence/`, not an
  owner-controlled acceptance contract; `harness/check.py`, fixtures, SPEC and
  AGENTS.md are untouched.
