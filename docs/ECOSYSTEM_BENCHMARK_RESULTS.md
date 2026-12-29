# Ecosystem benchmark results (WP12)

Recorded 2026-12-29 from the local evidence runs described in
`docs/ECOSYSTEM_BENCHMARK.md`. Hering tree: commit
`4ce7240be7de068572c6c689e7bda7efc4ef8d1c` (clean), containing the protocol and
nested-module instrumentation fix from PR #15. Raw artifacts:
`.hering/evidence/WP12/core-1.18.4-otp-27.3.4/` and
`.hering/evidence/WP12/core-1.20.5-otp-28.5/` (gitignored). Each summary was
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
Metric kinds are separate.

| Target | line | statement | function | branch | condition | completeness | unsupported | excluded |
|---|---|---|---|---|---|---|---|---|
| decimal | 897/924 (97.08%) | 988/1021 (96.77%) | 406/417 (97.36%) | 434/460 (94.35%) | 486/554 (87.73%) | unknown | 107 | 0 |
| jason | 520/610 (85.25%) | 523/614 (85.18%) | 245/294 (83.33%) | 76/102 (74.51%) | 36/52 (69.23%) | unknown | 127 | 0 |
| nimble_parsec | 613/648 (94.60%) | 628/665 (94.44%) | 227/239 (94.98%) | 133/159 (83.65%) | 106/134 (79.10%) | unknown | 110 | 0 |
| plug | 1768/1995 (88.62%) | 1797/2030 (88.52%) | 762/857 (88.91%) | 575/689 (83.45%) | 415/536 (77.43%) | unknown | 272 | 0 |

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
| decimal | 4.91 (4.81–5.01) | 342.9 (312.4–354.6) | 5.87 (5.72–5.94) | 313.5 (306.4–315.2) | 17.74 (17.59–19.49) | 297.3 (275.3–300.5) | 1.19 | 3.61 | 0.91 | 0.87 |
| jason | 1.46 (1.35–1.69) | 143.0 (143.0–148.9) | 3.36 (3.16–3.56) | 191.7 (189.2–193.4) | 5.63 (5.51–5.67) | 281.0 (279.9–284.9) | 2.31 | 3.87 | 1.34 | 1.96 |
| nimble_parsec | 2.86 (2.76–2.87) | 306.3 (299.5–309.5) | 3.16 (3.11–3.31) | 311.2 (303.2–316.4) | 3.87 (3.76–4.93) | 313.1 (304.1–313.6) | 1.11 | 1.35 | 1.02 | 1.02 |
| plug | 4.21 (4.06–4.27) | 199.7 (190.5–201.6) | 5.92 (5.91–6.12) | 204.1 (190.9–230.3) | 17.75 (17.65–18.30) | 199.3 (196.7–201.0) | 1.41 | 4.21 | 1.02 | 1.00 |

### Elixir 1.18.4 / OTP 27.3.4

| Target | baseline dur s | baseline RSS MiB | native dur s | native RSS MiB | Hering dur s | Hering RSS MiB | native dur ratio | Hering dur ratio | native RSS ratio | Hering RSS ratio |
|---|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|
| decimal | 4.92 (4.82–5.01) | 308.8 (298.8–312.0) | 5.76 (5.51–5.77) | 314.1 (284.3–315.7) | 17.69 (16.99–17.80) | 266.5 (263.5–292.1) | 1.17 | 3.59 | 1.02 | 0.86 |
| jason | 1.35 (1.35–1.41) | 128.7 (127.5–136.0) | 3.66 (3.61–3.71) | 249.7 (244.1–250.0) | 5.76 (5.76–5.96) | 319.4 (309.6–325.0) | 2.70 | 4.26 | 1.94 | 2.48 |
| nimble_parsec | 2.81 (2.76–2.96) | 338.2 (330.5–360.6) | 3.16 (3.16–3.31) | 372.9 (330.0–376.7) | 3.81 (3.71–3.86) | 341.8 (332.2–342.4) | 1.13 | 1.36 | 1.10 | 1.01 |
| plug | 4.11 (4.01–4.16) | 200.7 (188.6–200.9) | 5.77 (5.66–5.82) | 194.6 (189.4–203.3) | 17.24 (17.09–17.39) | 210.5 (200.9–211.1) | 1.40 | 4.19 | 0.97 | 1.05 |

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
