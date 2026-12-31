# Ecosystem benchmark results (WP12, WP22 release-evidence refresh)

Recorded 2026-12-29 from the local evidence runs described in
`docs/ECOSYSTEM_BENCHMARK.md`, refreshed for WP22 release evidence on the
merged base through WP21/WP24/WP25. Hering tree: commit
`05699dffce93c58060daa4da6adeff88e56f0b52` (clean). Raw artifacts:
`.hering/evidence/WP22/core-1.18.4-otp-27.3.4/` and
`.hering/evidence/WP22/core-1.20.5-otp-28.5/` (gitignored; earlier
WP12/WP18/WP19/WP24/WP25 artifacts remain under `.hering/evidence/`). Each
summary was generated with `--profile core --repetitions 3 --timeout 120`;
both runner commands exited 0. Manifest pins are the seven projects in
`benchmarks/ecosystem/projects.json`; only the four required (`core`) targets
were measured.

Host: Linux 6.1.176 x86_64, glibc 2.41, Python 3.14.9, 2 vCPU, ~4 GB RAM
container. Runtime pins verified by `runtime.json`: Elixir 1.18.4 / OTP 27.3.4
and Elixir 1.20.5 / OTP 28.5 (`otp_pin_verified` recorded per run).

## Outcome summary

For both runtime pairs all four required targets have three repetitions in
each mode (36 isolated test runs per runtime: 4 targets × 3 modes × 3 reps).
Every run is `status: ok`; baseline/native/Hering test parity is `equal`, every
Hering report validates independently (`report_valid: true`), and all four
targets are `comparable: true`. No timeout, baseline failure, native loss,
Hering failure, fidelity mismatch, invalid report or flaky classification
occurred. Excluded entries are 0 for every target; source completeness is
`unknown` for every target because external macro-expansion indicators exist
and explicit unsupported entries are present.

Coverage stability: nimble_parsec and plug are stable across seeds 1000–1002;
decimal and jason are `coverage_stable: false` because upstream property tests
draw different random inputs (native `:cover` varies identically). Tables use
the seed-1000 repetition (the summary `coverage` field), not averages.

## Supported-site coverage (both runtime pairs identical)

All values are supported-site counts only; they are not full-coverage claims.

| Target | line | statement | function | branch | condition | completeness | unsupported | excluded |
|---|---|---|---|---|---|---|---|---|
| decimal | 896/923 (97.07%) | 987/1020 (96.76%) | 406/417 (97.36%) | 430/452 (95.13%) | 468/532 (87.97%) | unknown | 188 | 0 |
| jason | 495/583 (84.91%) | 498/587 (84.84%) | 245/294 (83.33%) | 71/92 (77.17%) | 31/42 (73.81%) | unknown | 163 | 0 |
| nimble_parsec | 613/648 (94.60%) | 628/665 (94.44%) | 227/239 (94.98%) | 133/159 (83.65%) | 105/130 (80.77%) | unknown | 165 | 0 |
| plug | 1762/1987 (88.68%) | 1791/2022 (88.58%) | 763/857 (89.03%) | 573/685 (83.65%) | 394/504 (78.17%) | unknown | 458 | 0 |

Relative to WP25, source inventory and line/statement/function/branch counts
are unchanged; condition totals decrease by 23 because WP20 explicitly reports
tail-position Boolean right operands as unsupported (`condition`/`tail-position`
reason) instead of counting unsafe condition sites. Unsupported total is now
974 entries across the four targets (181/163/163/444 → 188/163/165/458):
456 guard conditions, 301 macro-expansion branches, 44 macro-definition
branches, 34 default-argument statements, 23 tail-position condition entries,
18 `with/1` branches, 16 `for` branches, and the remaining compile-time /
`try`/`receive`/pipe/unknown-macro categories. No unsupported entry is ever
counted as covered.

Concrete line-hit example (seed 1000, both runtimes; Decimal
`lib/decimal.ex:381`): the line/statement sites have 10 hits and `branch` else
has 10, while `branch` then and condition true have 0; covered lines do not
imply covered decisions.

## Native `:cover` line comparison

Only exact common `(file, line)` identities form the denominator; percentages
are never computed by subtracting different systems' line totals. Common-line
covered counts are identical across runtime pairs:

| Target | common lines | native covered | Hering covered | native % | Hering % | disagreements |
|---|---:|---:|---:|---:|---:|---:|
| decimal | 852 | 830 | 830 | 97.42% | 97.42% | 0 |
| jason | 534 | 416 | 457 | 77.90% | 85.58% | 41 |
| nimble_parsec | 604 | 572 | 571 | 94.70% | 94.54% | 1 |
| plug | 1801 | 1594 | 1592 | 88.51% | 88.40% | 2 |

Disagreement classification is unchanged from WP25: 41 Jason compile-time
scope lines (tests run during compilation under Hering instrumentation), 1
NimbleParsec `cond` condition line and 2 Plug `cond` condition lines
(statement-derived line vs condition attribution). Raw
`native_comparison.json` retains the exact line sets.

## Performance and resource measurements (WP22, median with min–max)

Duration is timed mode wall time; RSS is per-child `os.wait4` `ru_maxrss` in
MiB. Ratios are per-target with raw min/median/max retained, not a global
overhead percentage.

### Elixir 1.20.5 / OTP 28.5

| Target | baseline dur s | baseline RSS | native dur s | native RSS | Hering dur s | Hering RSS | native dur ratio | Hering dur ratio | native RSS ratio | Hering RSS ratio |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| decimal | 3.11 (3.06–3.41) | 314.0 (298.3–351.4) | 3.46 (3.31–3.76) | 350.8 (325.9–351.6) | 13.53 (12.23–14.23) | 97.9 (97.9–98.4) | 1.11 | 4.35 | 1.12 | 0.31 |
| jason | 1.00 (0.85–1.10) | 144.6 (142.8–159.9) | 2.36 (2.26–2.61) | 204.5 (192.4–205.6) | 3.66 (3.56–3.81) | 94.7 (90.5–94.9) | 2.35 | 3.65 | 1.41 | 0.66 |
| nimble_parsec | 2.06 (1.85–2.06) | 311.3 (286.9–313.0) | 1.96 (1.95–2.16) | 303.4 (301.5–307.3) | 2.61 (2.61–3.01) | 85.9 (85.6–92.1) | 0.95 | 1.27 | 0.97 | 0.28 |
| plug | 2.86 (2.76–2.96) | 201.5 (183.4–205.3) | 4.16 (4.06–4.21) | 202.3 (193.0–212.5) | 11.48 (11.28–11.73) | 105.6 (105.1–107.3) | 1.46 | 4.02 | 1.00 | 0.52 |

### Elixir 1.18.4 / OTP 27.3.4

| Target | baseline dur s | baseline RSS | native dur s | native RSS | Hering dur s | Hering RSS | native dur ratio | Hering dur ratio | native RSS ratio | Hering RSS ratio |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| decimal | 3.06 (3.06–3.26) | 304.1 (291.1–311.0) | 3.61 (3.46–3.86) | 301.3 (300.8–316.5) | 13.23 (12.43–14.13) | 98.4 (97.8–99.8) | 1.18 | 4.33 | 0.99 | 0.32 |
| jason | 0.95 (0.90–1.00) | 133.1 (131.6–133.7) | 2.46 (2.41–2.71) | 251.8 (249.3–253.0) | 3.76 (3.71–4.21) | 90.7 (89.5–91.1) | 2.58 | 3.95 | 1.89 | 0.68 |
| nimble_parsec | 1.90 (1.80–1.91) | 334.2 (327.7–362.7) | 2.16 (2.01–2.36) | 332.1 (329.4–333.0) | 2.66 (2.61–2.76) | 87.6 (86.7–90.5) | 1.13 | 1.39 | 0.99 | 0.26 |
| plug | 2.76 (2.61–2.86) | 189.3 (188.6–196.1) | 3.71 (3.71–3.91) | 194.2 (192.9–200.3) | 10.88 (10.17–11.63) | 113.3 (112.0–114.9) | 1.35 | 3.95 | 1.03 | 0.60 |

All measurements are from the single local container host; they indicate
relative behavior on this corpus only. Raw per-run timings, setup timings,
logs, events, reports and metadata are preserved in the WP22 evidence
directories. Summary `hering` metadata records commit `05699df…`, `dirty:
false`, profile `core`, repetitions 3 and seeds 1000–1002.

## Partial evidence statement and known limitations

- `core` is measured on both pinned runtime pairs with 3 repetitions per
  target/mode. `full` (extended Broadway/Ecto/Phoenix) was not run; those pins
  exist in the manifest but have no measured results in this pass.
- Coverage percentages are supported-site ratios only; every target is
  `completeness: unknown` due to explicit unsupported sites and external macro
  expansion indicators. For Plug the produced report itself marks all metrics
  `"incomplete"` because supervised application processes remain alive at
  finalization (WP24 active-writer evidence).
- Native comparisons cover line metrics only; no native oracle exists for
  statement/function/branch/condition. The 44 disagreements are documented and
  retained in raw comparison JSON.
- The opt-in benchmark is not part of `harness/check.py` or ordinary CI;
  WP22 release evidence uses this frozen commit/runtime trace and independent
  reviewer acceptance remains required (no self-approval/publish).

## WP40.4 full core ecosystem line-parity verification (measured 2026-12-31)

Measured on clean commit `31eabae2f9d2d5ec43c00b221f2a4422471c688b`
(`profile=core`, `repetitions=3`, seeds 1000/1001/1002, timeout 120s, unchanged
pins from `benchmarks/ecosystem/projects.json`), with two independent runner
invocations:

```sh
python3 benchmarks/ecosystem/runner.py --manifest benchmarks/ecosystem/projects.json \
  --profile core --repetitions 3 --timeout 120 \
  --out .hering/evidence/WP40/core-elixir-1.18.4-otp-27.3.4
python3 benchmarks/ecosystem/runner.py --manifest benchmarks/ecosystem/projects.json \
  --profile core --repetitions 3 --timeout 120 \
  --out .hering/evidence/WP40/core-elixir-1.20.5-otp-28.5
```

Each native/Hering repetition pair was evaluated by `compare.full_line_parity`
(raw verdicts in each run's `full_line_parity.json`, aggregated in
`summary.json` `line_parity`). Results below are actual measured outputs, not a
parity claim:

### Elixir 1.20.5 / OTP 28.5

| Target | Rep | Seed | Verdict | Native covered/total | Hering covered/total | Native-only | Hering-only | Covered/uncovered disagreements | Exact call-count disagreements |
|---|---:|---:|---|---|---|---:|---:|---:|---:|
| decimal | 0 | 1000 | pass | 941/968 | 941/968 | 0 | 0 | 0 | 0 |
| decimal | 1 | 1001 | pass | 941/968 | 941/968 | 0 | 0 | 0 | 0 |
| decimal | 2 | 1002 | pass | 937/968 | 937/968 | 0 | 0 | 0 | 0 |
| jason | 0 | 1000 | pass | 518/671 | 518/671 | 0 | 0 | 0 | 0 |
| jason | 1 | 1001 | pass | 518/671 | 518/671 | 0 | 0 | 0 | 0 |
| jason | 2 | 1002 | pass | 516/671 | 516/671 | 0 | 0 | 0 | 0 |
| nimble_parsec | 0 | 1000 | pass | 721/766 | 721/766 | 0 | 0 | 0 | 0 |
| nimble_parsec | 1 | 1001 | pass | 721/766 | 721/766 | 0 | 0 | 0 | 0 |
| nimble_parsec | 2 | 1002 | pass | 721/766 | 721/766 | 0 | 0 | 0 | 0 |
| plug | 0 | 1000 | inconclusive | n/a | n/a | 0 | 0 | 0 | 0 |
| plug | 1 | 1001 | fail | 2010/2330 | 1948/2193 | 137 | 0 | 0 | 1 |
| plug | 2 | 1002 | fail | 2010/2330 | 1948/2193 | 137 | 0 | 0 | 3 |

### Elixir 1.18.4 / OTP 27.3.4

| Target | Rep | Seed | Verdict | Native covered/total | Hering covered/total | Native-only | Hering-only | Covered/uncovered disagreements | Exact call-count disagreements |
|---|---:|---:|---|---|---|---:|---:|---:|---:|
| decimal | 0 | 1000 | pass | 934/959 | 934/959 | 0 | 0 | 0 | 0 |
| decimal | 1 | 1001 | pass | 934/959 | 934/959 | 0 | 0 | 0 | 0 |
| decimal | 2 | 1002 | pass | 930/959 | 930/959 | 0 | 0 | 0 | 0 |
| jason | 0 | 1000 | pass | 503/650 | 503/650 | 0 | 0 | 0 | 0 |
| jason | 1 | 1001 | pass | 503/650 | 503/650 | 0 | 0 | 0 | 0 |
| jason | 2 | 1002 | pass | 501/650 | 501/650 | 0 | 0 | 0 | 0 |
| nimble_parsec | 0 | 1000 | pass | 683/721 | 683/721 | 0 | 0 | 0 | 0 |
| nimble_parsec | 1 | 1001 | pass | 683/721 | 683/721 | 0 | 0 | 0 | 0 |
| nimble_parsec | 2 | 1002 | pass | 683/721 | 683/721 | 0 | 0 | 0 | 0 |
| plug | 0 | 1000 | fail | 1960/2274 | 1898/2137 | 137 | 0 | 0 | 0 |
| plug | 1 | 1001 | fail | 1960/2274 | 1898/2137 | 137 | 0 | 0 | 2 |
| plug | 2 | 1002 | fail | 1960/2274 | 1898/2137 | 137 | 0 | 0 | 4 |


### Measured wall-clock (same WP40.4 runs)

Median wall-clock seconds (min–max) over the three repetitions, derived from
the same `summary.json` runs. Hering mode now includes both isolated test
executions (the unmodified `:cover` reference and the instrumented worker) in
addition to compilation/warmup:

| Runtime | Target | baseline | native | hering |
| --- | --- | ---: | ---: | ---: |
| 1.20.5 / OTP 28.5 | decimal | 3.06 (3.01–3.36) | 3.56 (3.31–3.61) | 15.88 (15.04–16.39) |
| 1.20.5 / OTP 28.5 | jason | 0.90 (0.90–0.95) | 2.26 (2.05–2.31) | 5.81 (5.41–6.01) |
| 1.20.5 / OTP 28.5 | nimble_parsec | 1.85 (1.85–2.01) | 2.06 (1.90–2.06) | 4.66 (4.51–4.76) |
| 1.20.5 / OTP 28.5 | plug | 2.71 (2.66–2.81) | 4.01 (3.91–4.21) | n/a (see below) |
| 1.18.4 / OTP 27.3.4 | decimal | 3.21 (2.61–3.26) | 3.46 (3.36–3.61) | 16.48 (16.34–16.68) |
| 1.18.4 / OTP 27.3.4 | jason | 0.85 (0.85–0.90) | 2.26 (2.21–2.41) | 5.81 (5.81–6.27) |
| 1.18.4 / OTP 27.3.4 | nimble_parsec | 2.06 (1.81–2.06) | 2.00 (1.96–2.21) | 4.76 (4.66–5.11) |
| 1.18.4 / OTP 27.3.4 | plug | 2.86 (2.56–2.86) | 4.11 (3.71–4.21) | 14.63 (14.33–14.78) |

Plug Hering on 1.20.5 is excluded from the median: repetition 0 was
inconclusive and repetitions 1–2 failed full line parity (all three were
classified flaky); the recorded wall times were 14.88, 15.79 and 15.08
seconds. These are a single local-container measurement pass, not a
multi-run stability claim.

### Outcome and unresolved evidence

- **Decimal, Jason, NimbleParsec: all 18 native/Hering pairs pass** across both
  runtime pairs and all three seeds: exact executable line inventories,
  covered/uncovered status, covered/total counts and integer call counts are
  identical, with no mapping errors. This includes Jason compile-time lines
  because both runs execute the same test suite separately under equal test
  outcomes.
- **Plug fails full parity on both runtime pairs (5 fail, 1 inconclusive):**
  - Every valid Plug pair reports **137 native-only executable lines, all in
    `src/plug_multipart.erl`**. These Erlang lines are measured by original Mix
    `:cover` but are outside the canonical report's Elixir source manifest
    (`docs/SUPPORT.md` / `docs/SPEC.md`); the Hering line metric retains the
    original `:cover` counters for every manifest file and does not add
    out-of-manifest files.
  - Some valid Plug pairs also report exact call-count disagreements in Elixir
    files (`lib/plug/conn.ex` lines 2073/2084/2085/2127 and
    `lib/plug/conn/cookies.ex` lines 182/183; 0–4 lines per repetition). These
    are separate test-suite executions with deterministic outcome equality but
    nondeterministic internal call counts in the Plug tests; covered/uncovered
    status still agrees.
  - On Elixir 1.20.5 repetition 0, the Hering worker run failed upstream
    `Plug.UploadTest::"test routes uploads to correct partition based on
    process"` while the baseline passed; fail-closed test-result comparison
    published no Hering report (`inconclusive`, 3 Plug Hering run records marked
    `flaky` by repeated-classification detection). Elixir 1.18.4 repeated all
    Plug tests equally with 0–4 call-count-only differences; all 36 runs were
    `ok`.
- Mapping/oracle validation errors: **0** on every pair; no covered/uncovered
  disagreement on any valid pair; no native-only lines outside
  `src/plug_multipart.erl`.
- Because required Plug comparisons fail or are inconclusive, no complete
  cross-project line-parity claim is made. Owner decision (recorded
  2026-12-31):
  - The Elixir source-manifest scope is retained; Erlang support is not part
    of v0.1.0.
  - Exact call-count parity is documented for the successfully verified
    deterministic test suites (Decimal, Jason, NimbleParsec).
  - Matching covered/uncovered status on nondeterministic runs is recorded as
    observed evidence, not a general guarantee.
  - The flaky run without a report is accepted as correct fail-closed
    behavior.
- Existing four non-line metrics remain unchanged; ordinary release gates on
  this candidate pass on both runtime pairs (format, warnings-as-errors
  compile, `mix test`, harness self/verify, `mix hering`, `mix hering.html`,
  release/fidelity/gate and Python benchmark tests 53 OK).
