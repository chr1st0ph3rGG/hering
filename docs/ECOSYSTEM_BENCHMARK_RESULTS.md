# Ecosystem benchmark results (WP12, refreshed WP19)

Recorded 2026-12-29 from the local evidence runs described in
`docs/ECOSYSTEM_BENCHMARK.md`, refreshed after the WP19 context-aware
instrumentation change. Hering tree: commit
`dbc07f9efb03475bd4df5b97269d78fc4667e271` (clean), containing WP15-WP19.
Raw artifacts: `.hering/evidence/WP19/core-1.18.4-otp-27.3.4/` and
`.hering/evidence/WP19/core-1.20.5-otp-28.5/` (gitignored; the earlier
WP12/WP18 artifacts remain under `.hering/evidence/WP12/` and
`.hering/evidence/WP18/`). Each summary was generated with
`--profile core --repetitions 3 --timeout 120`; both runner commands exited 0.
Manifest pins are the seven projects in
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

Relative to the WP18 refresh, WP19 context-aware resolution removes sites that
were previously counted as supported runtime sites but are compile-time or
unknown constructs: module-level/compile-time branches, piped decisions and
opaque macro-call arguments now produce explicit unsupported/unknown entries
rather than speculative runtime sites. Supported denominators therefore
changed: decimal branch 460→452, condition 554→546, line 924→923, statement
1021→1020; jason branch 102→92, condition 52→42, line 610→583, statement
614→587; plug branch 689→685, condition 536→532, line 1995→1987, statement
2030→2022. Function denominators and nimble_parsec totals are unchanged.
Unsupported entries increased accordingly (107→181, 127→163, 110→163,
272→444) because macro expansion, module-level constructs and unknown external
macro calls are now reported explicitly per call. Source hashes and
native-line disagreement sets are unchanged.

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
| decimal | 4.81 (4.76–5.07) | 347.3 (299.6–356.2) | 5.41 (5.41–5.46) | 321.5 (308.6–340.9) | 11.68 (10.63–12.06) | 94.6 (94.3–99.0) | 1.13 | 2.43 | 0.93 | 0.27 |
| jason | 1.40 (1.31–1.40) | 146.7 (145.9–152.4) | 3.06 (3.06–3.16) | 198.0 (194.9–201.2) | 4.21 (4.21–4.23) | 88.3 (88.0–88.9) | 2.18 | 3.00 | 1.35 | 0.60 |
| nimble_parsec | 2.71 (2.66–2.71) | 308.6 (302.5–310.9) | 2.91 (2.91–2.91) | 307.4 (305.5–312.0) | 3.81 (3.81–3.86) | 83.7 (83.5–84.6) | 1.07 | 1.41 | 1.00 | 0.27 |
| plug | 3.91 (3.91–3.96) | 206.2 (193.7–211.3) | 5.66 (5.66–5.66) | 203.6 (190.3–237.9) | 9.97 (9.92–10.66) | 109.1 (105.0–109.5) | 1.45 | 2.55 | 0.99 | 0.53 |

### Elixir 1.18.4 / OTP 27.3.4

| Target | baseline dur s | baseline RSS MiB | native dur s | native RSS MiB | Hering dur s | Hering RSS MiB | native dur ratio | Hering dur ratio | native RSS ratio | Hering RSS ratio |
|---|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|
| decimal | 4.76 (4.36–4.96) | 309.1 (302.8–312.3) | 5.46 (5.17–5.61) | 297.3 (287.5–320.5) | 11.48 (10.58–11.63) | 100.5 (98.5–101.6) | 1.15 | 2.41 | 0.96 | 0.32 |
| jason | 1.30 (1.25–1.41) | 133.4 (131.1–134.1) | 3.46 (3.46–3.56) | 229.6 (218.9–251.4) | 4.41 (4.36–4.56) | 93.8 (91.2–95.3) | 2.65 | 3.38 | 1.72 | 0.70 |
| nimble_parsec | 2.81 (2.76–2.86) | 332.4 (328.1–374.1) | 3.16 (3.11–3.20) | 333.9 (333.4–334.3) | 4.01 (3.96–4.06) | 90.7 (88.3–94.6) | 1.12 | 1.43 | 1.00 | 0.27 |
| plug | 4.16 (3.91–4.26) | 189.9 (182.7–198.2) | 5.72 (5.66–5.87) | 199.8 (187.0–207.8) | 10.62 (10.38–10.72) | 114.2 (113.8–115.6) | 1.37 | 2.55 | 1.05 | 0.60 |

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
  unsupported or unknown entries by kind/reason, never as covered. Successful
  benchmark parity is not proof of completeness.
- Decimal and Jason have `coverage_stable: false` because upstream
  property-based tests randomize exercised paths per repetition (native
  `:cover` agrees). Their table values are the first repetition; raw runs
  retain all three.
- Native line comparisons are limited to line metrics; no native oracle exists
  here for statement/function/branch/condition. The 44 observed disagreements
  (41 Jason compile-time scope, 1 NimbleParsec + 2 Plug condition-line metric
  definition) are documented above and retained in the raw comparison JSON.
