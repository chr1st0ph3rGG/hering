# Ecosystem benchmark results (WP12, refreshed WP25)

Recorded 2026-12-29 from the local evidence runs described in
`docs/ECOSYSTEM_BENCHMARK.md`, refreshed after the WP25 publication-ownership
change. Hering tree: commit `caec3b46134a175cb9b8367d4076cea8bface998`
(clean), containing WP15-WP18, WP24 and WP25 on `main`. Raw artifacts:
`.hering/evidence/WP25/core-1.18.4-otp-27.3.4/` and
`.hering/evidence/WP25/core-1.20.5-otp-28.5/` (gitignored; the earlier
WP12/WP18/WP24 artifacts remain under `.hering/evidence/`). Each summary was
generated with `--profile core --repetitions 3 --timeout 120`; both runner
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

Decimal covered counts across seeds 1000/1001/1002: line 897/897/893 (of 924),
statement 988/989/985 (of 1021), function 406/406/406 (of 417), branch
434/435/432 (of 460), condition 486/487/485 (of 554). Jason: line 520/520/518
(of 610), statement 523/523/521 (of 614), function 245/245/245 (of 294),
branch 76/76/76 (of 102), condition 36/36/36 (of 52). Variation is identical
under both runtimes. Tables below show the seed-1000 run (the first raw
repetition, also the value stored in the summary `coverage` field); they are
not averages.

## Supported-site coverage (both runtime pairs identical)

All values are supported-site counts only; completeness is `unknown` because
external macro expansion indicators exist (`use`/`import`/`require` in source)
and explicit unsupported entries exist. They are not full-coverage claims.
Metric kinds are separate. Relative to the WP18 refresh, the WP25
publication-ownership run keeps the same source inventory, supported metric
counts, unsupported inventory and native-line comparisons; Hering duration
overhead increased because every recorded hit accounts for in-flight admission
and writer quiescence (WP24, retained on this branch), while WP25's controller
publication lock adds only negligible controller-start cost. For the Plug
target, the produced report marks all metrics `"incomplete"` because supervised
Plug application processes are still alive at finalization (the documented WP24
active-writer admission boundary); the benchmark source-coverage `completeness`
column is the runner's independent source-completeness result (`unknown`).

| Target | line | statement | function | branch | condition | completeness | unsupported | excluded |
|---|---|---|---|---|---|---|---|---|
| decimal | 897/924 (97.08%) | 988/1021 (96.77%) | 406/417 (97.36%) | 434/460 (94.35%) | 486/554 (87.73%) | unknown | 107 | 0 |
| jason | 520/610 (85.25%) | 523/614 (85.18%) | 245/294 (83.33%) | 76/102 (74.51%) | 36/52 (69.23%) | unknown | 127 | 0 |
| nimble_parsec | 613/648 (94.60%) | 628/665 (94.44%) | 227/239 (94.98%) | 133/159 (83.65%) | 106/134 (79.10%) | unknown | 110 | 0 |
| plug | 1769/1995 (88.67%) | 1798/2030 (88.57%) | 763/857 (89.03%) | 575/689 (83.45%) | 415/536 (77.43%) | unknown | 272 | 0 |

Concrete line-hit / uncovered-decision example (seed 1000, both runtimes;
Decimal `lib/decimal.ex:381`, `if num1.exp > num2.exp do`): the line and
statement sites have 10 hits, `branch` else has 10 hits, while `branch` then
has 0 and condition true has 0 (condition false has 10; the then-body line 382
has 0 hits). A covered line therefore does not imply covered decisions on that
line; the five metrics remain separate in every report.

Unsupported inventory across the four targets (same counts on both runtimes;
616 entries total, excluded separately 0):

| Kind | Reason category | Count |
|---|---|---:|
| condition | guard expressions are not instrumented | 460 |
| branch | macro definitions are not instrumented | 44 |
| statement | default argument expressions are not instrumented | 34 |
| branch | for comprehensions are not instrumented | 25 |
| branch | with/1 decisions are not instrumented in WP05 | 18 |
| branch | macro expansion is not instrumented; call reported unsupported | 16 |
| branch | try/rescue/catch clause selection is not instrumented | 11 |
| branch | receive clause selection is not instrumented | 8 |

External macro-risk indicators counted by validation: decimal 2 (`import
Bitwise` in `lib/decimal.ex`, `import Decimal.Context`-style import in
`lib/decimal/context.ex`), jason 4, nimble_parsec 2, plug 19.

## Native `:cover` line comparison

Only exact common `(file, line)` identities form the denominator. Percentages
are never computed by subtracting different systems' line totals.

### Elixir 1.20.5 / OTP 28.5

| Target | common lines | native covered on common | Hering covered on common | native % | Hering % | disagreements | native-only | Hering-only |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| decimal | 852 | 830 | 830 | 97.42% | 97.42% | 0 | 116 | 72 |
| jason | 556 | 436 | 477 | 78.42% | 85.79% | 41 | 115 | 54 |
| nimble_parsec | 604 | 572 | 571 | 94.70% | 94.54% | 1 | 162 | 44 |
| plug | 1805 | 1598 | 1596 | 88.53% | 88.42% | 2 | 525 | 190 |

### Elixir 1.18.4 / OTP 27.3.4

| Target | common lines | native covered on common | Hering covered on common | native % | Hering % | disagreements | native-only | Hering-only |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| decimal | 852 | 830 | 830 | 97.42% | 97.42% | 0 | 107 | 72 |
| jason | 556 | 436 | 477 | 78.42% | 85.79% | 41 | 94 | 54 |
| nimble_parsec | 604 | 572 | 571 | 94.70% | 94.54% | 1 | 117 | 44 |
| plug | 1805 | 1598 | 1596 | 88.53% | 88.42% | 2 | 469 | 190 |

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
| decimal | 5.26 (5.17–5.36) | 318.6 (312.2–345.2) | 6.22 (6.06–6.23) | 343.9 (312.0–349.9) | 17.34 (17.19–18.05) | 93.7 (93.2–93.9) | 1.18 | 3.29 | 1.08 | 0.29 |
| jason | 1.36 (1.35–1.45) | 158.7 (145.9–165.0) | 3.31 (3.21–3.56) | 205.7 (204.8–213.7) | 5.26 (5.21–5.41) | 93.9 (93.1–94.7) | 2.44 | 3.88 | 1.30 | 0.59 |
| nimble_parsec | 2.91 (2.91–3.01) | 308.7 (308.6–311.9) | 3.26 (3.21–3.31) | 311.9 (303.2–314.6) | 4.21 (4.21–4.21) | 87.1 (86.6–89.3) | 1.12 | 1.45 | 1.01 | 0.28 |
| plug | 4.16 (4.06–4.31) | 202.7 (194.4–215.5) | 6.04 (5.92–6.39) | 204.4 (196.6–210.5) | 14.14 (14.08–14.39) | 110.0 (104.9–110.0) | 1.45 | 3.40 | 1.01 | 0.54 |

### Elixir 1.18.4 / OTP 27.3.4

| Target | baseline dur s | baseline RSS MiB | native dur s | native RSS MiB | Hering dur s | Hering RSS MiB | native dur ratio | Hering dur ratio | native RSS ratio | Hering RSS ratio |
|---|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|
| decimal | 5.01 (4.81–5.16) | 310.5 (303.6–311.6) | 5.46 (5.41–5.61) | 307.7 (299.9–312.4) | 17.04 (17.00–17.35) | 99.5 (99.3–99.8) | 1.09 | 3.40 | 0.99 | 0.32 |
| jason | 1.40 (1.25–1.69) | 133.5 (132.8–135.5) | 3.71 (3.51–4.11) | 248.3 (232.0–248.7) | 5.16 (4.96–5.21) | 88.8 (87.7–89.6) | 2.64 | 3.68 | 1.86 | 0.67 |
| nimble_parsec | 2.91 (2.86–3.06) | 334.6 (326.0–363.6) | 3.21 (3.16–3.26) | 332.8 (329.1–334.1) | 4.21 (4.21–4.21) | 91.1 (87.2–91.1) | 1.10 | 1.45 | 0.99 | 0.27 |
| plug | 4.11 (4.11–4.16) | 193.2 (190.1–198.5) | 5.71 (5.61–5.81) | 199.0 (196.3–203.8) | 13.94 (13.88–14.63) | 117.1 (116.6–117.2) | 1.39 | 3.39 | 1.03 | 0.61 |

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
  `completeness: unknown` in the runner's source-completeness classification
  due to explicit unsupported sites and external macro expansion indicators.
  Guards/macros/`with`/`for`/`try`/`receive`/default arguments are counted as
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
