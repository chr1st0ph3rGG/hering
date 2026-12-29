# Ecosystem benchmark results (WP12, refreshed WP18)

Recorded 2026-12-29 from the local evidence runs described in
`docs/ECOSYSTEM_BENCHMARK.md`, refreshed after the WP18 compiler-lifecycle
change. Hering tree: commit `ac46277fb195a9492492b00e6c6edcb7a8f329c4`
(clean), containing WP15-WP18. Raw artifacts:
`.hering/evidence/WP18/core-1.18.4-otp-27.3.4/` and
`.hering/evidence/WP18/core-1.20.5-otp-28.5/` (gitignored; the earlier WP12
artifacts remain under `.hering/evidence/WP12/`). Each summary was generated
with `--profile core --repetitions 3 --timeout 120`; both runner commands
exited 0. Manifest pins are the seven projects in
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
Metric kinds are separate. Relative to the WP12 refresh, the WP18
compiler-lifecycle run keeps the same source inventory and unsupported counts;
plug's first-repetition supported hits moved by one function/line/statement
(1769/1798/763 instead of 1768/1797/762) while totals are unchanged, and
Hering duration overhead dropped because the project is compiled once through
the Mix compiler instead of normal-compile plus sequential recompile.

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
| decimal | 5.01 (4.92–5.17) | 315.3 (308.0–341.7) | 5.62 (5.56–5.76) | 353.2 (309.4–353.4) | 11.63 (10.93–11.78) | 93.4 (90.1–94.1) | 1.12 | 2.32 | 1.12 | 0.30 |
| jason | 1.40 (1.35–1.45) | 146.6 (143.7–167.1) | 3.21 (3.16–3.41) | 200.6 (193.5–203.4) | 4.51 (4.41–4.56) | 90.0 (86.3–91.6) | 2.29 | 3.21 | 1.37 | 0.61 |
| nimble_parsec | 2.81 (2.81–2.86) | 306.4 (303.7–308.9) | 3.06 (3.01–3.11) | 308.6 (305.8–310.5) | 3.96 (3.86–4.06) | 88.0 (87.4–90.4) | 1.09 | 1.41 | 1.01 | 0.29 |
| plug | 4.16 (4.12–4.16) | 206.3 (186.7–210.2) | 5.97 (5.91–6.07) | 210.8 (200.2–223.9) | 10.73 (10.48–10.98) | 108.1 (106.6–108.1) | 1.43 | 2.58 | 1.02 | 0.52 |

### Elixir 1.18.4 / OTP 27.3.4

| Target | baseline dur s | baseline RSS MiB | native dur s | native RSS MiB | Hering dur s | Hering RSS MiB | native dur ratio | Hering dur ratio | native RSS ratio | Hering RSS ratio |
|---|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|
| decimal | 4.71 (4.62–4.81) | 309.6 (291.4–311.5) | 5.31 (5.31–5.46) | 312.1 (307.0–320.0) | 11.42 (10.82–11.58) | 98.3 (98.1–99.5) | 1.13 | 2.42 | 1.01 | 0.32 |
| jason | 1.30 (1.26–1.30) | 134.6 (131.1–136.5) | 3.46 (3.36–3.51) | 249.2 (249.1–249.6) | 4.52 (4.36–4.56) | 90.3 (89.3–91.1) | 2.65 | 3.46 | 1.85 | 0.67 |
| nimble_parsec | 2.96 (2.81–3.01) | 333.5 (330.0–333.7) | 3.11 (3.06–3.41) | 332.7 (331.8–337.0) | 4.11 (3.96–4.16) | 88.6 (88.1–90.9) | 1.05 | 1.39 | 1.00 | 0.27 |
| plug | 4.06 (3.96–4.26) | 189.1 (188.9–191.3) | 5.66 (5.56–5.77) | 198.4 (192.5–206.3) | 10.63 (10.23–11.41) | 114.6 (112.8–115.3) | 1.39 | 2.62 | 1.05 | 0.61 |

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
  arguments are counted as unsupported entries by kind/reason, never as
  covered.
- Decimal and Jason have `coverage_stable: false` because upstream
  property-based tests randomize exercised paths per repetition (native
  `:cover` agrees). Their table values are the first repetition; raw runs
  retain all three.
- Native line comparisons are limited to line metrics; no native oracle exists
  here for statement/function/branch/condition. The 44 observed disagreements
  (41 Jason compile-time scope, 1 NimbleParsec + 2 Plug condition-line metric
  definition) are documented above and retained in the raw comparison JSON.
