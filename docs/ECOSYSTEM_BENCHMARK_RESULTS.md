# Ecosystem benchmark results (WP12, refreshed WP25)

Recorded 2026-12-29 from the local evidence runs described in
`docs/ECOSYSTEM_BENCHMARK.md`, refreshed after the WP25 publication-ownership
change (base includes WP19 and WP24). Hering tree: commit
`9a22f8465d6de12d4e191a0827d60135103722f9` (clean). Raw artifacts:
`.hering/evidence/WP25/core-1.18.4-otp-27.3.4/` and
`.hering/evidence/WP25/core-1.20.5-otp-28.5/` (gitignored; earlier
WP12/WP18/WP19/WP24 artifacts remain under `.hering/evidence/`). Each summary
was generated with `--profile core --repetitions 3 --timeout 120`; both runner
commands exited 0. Manifest pins are the seven projects in
`benchmarks/ecosystem/projects.json` (table in `docs/ECOSYSTEM_BENCHMARK.md`);
only the four required (`core`) targets were measured.

Host: Linux 6.1.176 x86_64, glibc 2.41, Python 3.14.9, 2 vCPU, ~4 GB RAM
container. Runtime pins verified by `runtime.json`: Elixir 1.18.4 / OTP 27.3.4
and Elixir 1.20.5 / OTP 28.5 (`otp_pin_verified` recorded per run).

## Outcome summary

For **both** runtime pairs, all four required targets have three repetitions in
each mode (36 isolated test runs per runtime: 4 targets × 3 modes × 3 reps).
Every run is `status: ok`; baseline/native/Hering test parity is `equal`,
every Hering report validates independently (`report_valid: true`), and all four
targets are `comparable: true`. No timeout, baseline failure, native loss,
Hering failure, fidelity mismatch, invalid report or flaky classification
occurred in the final evidence runs. The excluded entry count is 0 for every
target; external-macro completeness is `unknown` for every target as explained
below.

Per-target coverage stability across the three repetitions:

| Target | coverage_stable | Note |
|---|---|---|
| decimal | false | upstream property tests draw different random inputs; native `:cover` varies identically |
| jason | false | upstream property tests draw different random inputs; native `:cover` varies identically |
| nimble_parsec | true | identical covered counts across seeds 1000–1002 |
| plug | true | identical covered counts across seeds 1000–1002 |

Decimal covered counts across seeds 1000/1001/1002: line 896/896/892 (of 923),
statement 987/988/984 (of 1020), function 406/406/406 (of 417), branch
430/431/428 (of 452), condition 482/483/481 (of 546). Jason: line 495/497/495
(of 583), statement 498/500/498 (of 587), function 245/245/245 (of 294),
branch 71/71/71 (of 92), condition 31/31/31 (of 42). Variation is identical
under both runtimes. Tables below show the seed-1000 run (the first raw
repetition, also the value stored in the summary `coverage` field); they are
not averages.

## Supported-site coverage (both runtime pairs identical)

All values are supported-site counts only; completeness is `unknown` because
external macro expansion indicators exist (`use`/`import`/`require` in source)
and explicit unsupported entries exist. They are not full-coverage claims.
Metric kinds are separate.

Relative to the WP19 refresh, WP25 on the merged base keeps the same source
inventory, supported metric counts, unsupported inventory (181/163/163/444)
and native-line comparisons. Hering duration overhead increased because every
recorded hit accounts for in-flight admission and writer quiescence (WP24),
while WP25's controller publication lock adds negligible controller-start
cost. For the Plug target, the produced report marks all metrics
`"incomplete"` because supervised Plug application processes are still alive
at finalization (the documented WP24 active-writer admission boundary); the
benchmark source-coverage `completeness` column is the runner's independent
source-completeness result (`unknown`). One earlier WP25 1.18.4 attempt was
discarded after an upstream Plug test hit a temp-file/partition-timing flake
(not a report or coverage failure); the retained evidence run has all 36 runs
`ok` on both runtime pairs.

| Target | line | statement | function | branch | condition | completeness | unsupported | excluded |
|---|---|---|---|---|---|---|---|---|
| decimal | 896/923 (97.07%) | 987/1020 (96.76%) | 406/417 (97.36%) | 430/452 (95.13%) | 482/546 (88.28%) | unknown | 181 | 0 |
| jason | 495/583 (84.91%) | 498/587 (84.84%) | 245/294 (83.33%) | 71/92 (77.17%) | 31/42 (73.81%) | unknown | 163 | 0 |
| nimble_parsec | 613/648 (94.60%) | 628/665 (94.44%) | 227/239 (94.98%) | 133/159 (83.65%) | 106/134 (79.10%) | unknown | 163 | 0 |
| plug | 1762/1987 (88.68%) | 1791/2022 (88.58%) | 763/857 (89.03%) | 573/685 (83.65%) | 413/532 (77.63%) | unknown | 444 | 0 |

Concrete line-hit / uncovered-decision example (seed 1000, both runtimes;
Decimal `lib/decimal.ex:381`, `if num1.exp > num2.exp do`): the line and
statement sites have 10 hits, `branch` else has 10 hits, while `branch` then
has 0 and condition true has 0 (condition false has 10; the then-body line 382
has 0 hits). A covered line therefore does not imply covered decisions on that
line; the five metrics remain separate in every report.

Unsupported inventory across the four targets (same counts on both runtimes;
951 entries total, excluded separately 0):

| Kind | Reason category | Count |
|---|---|---:|
| condition | guard expressions are not instrumented | 456 |
| branch | macro expansion is not instrumented; call reported unsupported | 301 |
| branch | macro definitions are not instrumented | 44 |
| statement | default argument expressions are not instrumented | 34 |
| branch | with/1 decisions are not instrumented in WP05 | 18 |
| branch | for comprehensions are not instrumented | 16 |
| branch | compile-time/module-level `if` is not runtime-instrumented | 10 |
| condition | compile-time/module-level `if` is not runtime-instrumented | 10 |
| branch | try/rescue/catch clause selection is not instrumented | 10 |
| branch | compile-time/module-level `for` is not runtime-instrumented | 9 |
| condition | compile-time/module-level `for` is not runtime-instrumented | 9 |
| branch | receive clause selection is not instrumented | 8 |
| branch | compile-time/module-level pipe is not runtime-instrumented | 6 |
| condition | compile-time/module-level pipe is not runtime-instrumented | 6 |
| branch | unknown external macro call is not instrumented; arguments reported unsupported | 5 |
| condition | unknown external macro call is not instrumented; arguments reported unsupported | 5 |
| branch | compile-time/module-level `and` is not runtime-instrumented | 1 |
| condition | compile-time/module-level `and` is not runtime-instrumented | 1 |
| branch | compile-time/module-level `try` is not runtime-instrumented | 1 |
| condition | compile-time/module-level `try` is not runtime-instrumented | 1 |

External macro-risk indicators counted by validation: decimal 2 (`import
Bitwise` in `lib/decimal.ex`, `import Decimal.Context`-style import in
`lib/decimal/context.ex`), jason 4, nimble_parsec 2, plug 19.

## Native `:cover` line comparison

Only exact common `(file, line)` identities form the denominator. Percentages
are never computed by subtracting different systems' line totals.

### Elixir 1.20.5 / OTP 28.5

| Target | common lines | native covered on common | Hering covered on common | native % | Hering % | disagreements | native-only | Hering-only |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| decimal | 852 | 830 | 830 | 97.42% | 97.42% | 0 | 116 | 71 |
| jason | 534 | 416 | 457 | 77.90% | 85.58% | 41 | 137 | 49 |
| nimble_parsec | 604 | 572 | 571 | 94.70% | 94.54% | 1 | 162 | 44 |
| plug | 1801 | 1594 | 1592 | 88.51% | 88.40% | 2 | 529 | 186 |

### Elixir 1.18.4 / OTP 27.3.4

| Target | common lines | native covered on common | Hering covered on common | native % | Hering % | disagreements | native-only | Hering-only |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| decimal | 852 | 830 | 830 | 97.42% | 97.42% | 0 | 107 | 71 |
| jason | 534 | 416 | 457 | 77.90% | 85.58% | 41 | 116 | 49 |
| nimble_parsec | 604 | 572 | 571 | 94.70% | 94.54% | 1 | 117 | 44 |
| plug | 1801 | 1594 | 1592 | 88.51% | 88.40% | 2 | 473 | 186 |

Common-line counts and covered counts are identical across runtime pairs;
native-only/hering-only exclusive identity counts differ slightly because
`:cover` line attribution differs between OTP 27 and OTP 28 compiler output.

Disagreement classification (identical directions/counts on both runtimes):

- **jason: 41 lines native-uncovered / Hering-covered.** Example:
  `lib/codegen.ex:55`, `:56`, `:60`, `:64` (Hering hits 37, 37, 8, 8; native
  hits 0). These helpers run during test compilation/macro expansion
  (`@derive Jason.Encoder` in the test suite); Hering's runtime hit calls are
  active during test compilation, native `:cover` line hits do not include
  that compile-time execution. Classification: measurement-scope difference,
  not a missing site.
- **nimble_parsec: 1 line native-covered / Hering-uncovered.**
  `lib/nimble_parsec/compiler.ex:1006` (native hits 273, Hering 0): a `cond`
  condition line. OTP `:cover` attributes the condition evaluation to the
  line; Hering derives line coverage from executed statement sites while
  reporting that condition/branch separately (the report has condition sites
  on line 1006 with hits 31/242 and a statement site with 0). Classification:
  metric-definition difference.
- **plug: 2 lines native-covered / Hering-uncovered.**
  `lib/plug/ssl.ex:193` and `:194` (native hits 17 each, Hering 0): `cond`
  condition lines whose `fail/1` statements never execute in the test suite;
  the Hering report records condition evaluations on those lines (17 and 15/2)
  and branch sites, while the statement/line hit is 0. Classification:
  metric-definition difference.
- **decimal: 0 disagreements** on common lines.

## Performance and resource measurements

Median values with min–max across the three repetitions. Duration is the timed
mode process wall time; memory is per-child `os.wait4` `ru_maxrss` in MiB
(process and waited children). Ratios are computed only because all runs are
comparable and baseline values are positive; they are per-target ratios with
raw min/median/max retained, not a global overhead percentage.

### Elixir 1.20.5 / OTP 28.5

| Target | baseline dur s | baseline RSS MiB | native dur s | native RSS MiB | Hering dur s | Hering RSS MiB | native dur ratio | Hering dur ratio | native RSS ratio | Hering RSS ratio |
|---|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|
| decimal | 3.46 (2.91–3.46) | 316.0 (298.4–349.3) | 3.51 (3.46–3.96) | 349.5 (309.8–350.6) | 12.83 (11.92–13.28) | 94.1 (93.9–95.1) | 1.01 | 3.71 | 1.11 | 0.30 |
| jason | 0.90 (0.85–1.00) | 143.0 (142.3–160.5) | 2.00 (2.00–2.51) | 203.1 (201.5–205.1) | 3.46 (3.41–3.46) | 89.0 (88.8–89.4) | 2.22 | 3.83 | 1.42 | 0.62 |
| nimble_parsec | 1.96 (1.85–2.01) | 299.4 (284.6–305.4) | 2.21 (2.16–2.26) | 303.8 (301.7–305.2) | 2.71 (2.51–3.11) | 89.3 (84.7–91.7) | 1.13 | 1.38 | 1.01 | 0.30 |
| plug | 2.66 (2.61–2.66) | 197.0 (185.9–217.5) | 3.86 (3.76–3.96) | 207.7 (198.5–212.8) | 10.52 (10.07–10.88) | 110.2 (110.1–110.4) | 1.45 | 3.96 | 1.05 | 0.56 |

### Elixir 1.18.4 / OTP 27.3.4

| Target | baseline dur s | baseline RSS MiB | native dur s | native RSS MiB | Hering dur s | Hering RSS MiB | native dur ratio | Hering dur ratio | native RSS ratio | Hering RSS ratio |
|---|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|
| decimal | 2.91 (2.91–3.11) | 299.9 (262.8–311.6) | 3.56 (3.16–3.71) | 303.3 (292.4–310.8) | 13.58 (12.03–14.08) | 99.0 (98.9–101.2) | 1.22 | 4.67 | 1.01 | 0.33 |
| jason | 0.85 (0.85–0.95) | 130.3 (127.5–133.7) | 2.41 (2.31–2.71) | 251.8 (225.2–253.2) | 3.71 (3.66–4.11) | 89.0 (88.9–92.3) | 2.82 | 4.35 | 1.93 | 0.68 |
| nimble_parsec | 1.96 (1.80–2.06) | 328.3 (321.2–334.5) | 2.21 (1.95–2.26) | 332.9 (330.8–333.7) | 2.91 (2.66–2.91) | 87.5 (87.3–87.8) | 1.13 | 1.49 | 1.01 | 0.27 |
| plug | 2.61 (2.61–2.71) | 198.6 (189.5–199.4) | 3.71 (3.66–3.76) | 195.2 (194.1–195.7) | 10.52 (9.97–11.22) | 112.3 (111.8–115.5) | 1.42 | 4.04 | 0.98 | 0.57 |

All measurements are from the single local container host; they indicate
relative behavior on this corpus only, with no cross-host or production
generalization. Raw per-run timings, setup timings, logs, events, reports and
failure-free metadata for every mode/repetition are preserved in the evidence
directories.

## Partial evidence statement and known limitations

- `core` is measured on both pinned runtime pairs with 3 repetitions per
  target/mode. `full` (extended Broadway/Ecto/Phoenix) was not run; those pins
  exist in the manifest but have no measured results in this pass. No full
  coverage or pass claim is made for them.
- Coverage percentages are supported-site ratios only; every target is
  `completeness: unknown` due to explicit unsupported sites and external macro
  expansion indicators. Guards/macros/`with`/`for`/`try`/`receive`/default
  arguments/compile-time constructs/unknown external macros are counted as
  unsupported entries by kind/reason, never as covered. For Plug, the WP25
  report itself marks all metrics `"incomplete"` because supervised application
  processes remain alive at finalization (WP24 active-writer evidence); no
  complete claim is made.
- Decimal and Jason have `coverage_stable: false` because upstream
  property-based tests randomize exercised paths per repetition (native
  `:cover` agrees). Their table values are the first repetition; raw runs
  retain all three.
- Native line comparisons are limited to line metrics; no native oracle exists
  here for statement/function/branch/condition. The 44 observed disagreements
  (41 Jason compile-time scope, 1 NimbleParsec + 2 Plug condition-line metric
  definition) are documented above and retained in the raw comparison JSON.
