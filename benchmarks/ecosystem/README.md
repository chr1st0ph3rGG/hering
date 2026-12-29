# Ecosystem benchmark

Opt-in external compatibility and coverage benchmark for Hering (WP12). It is
a consumer of Hering's published interfaces, not a second instrumentation
engine. Python 3 standard library only; no product runtime dependency.

## Layout

- `projects.json` — frozen corpus manifest (seven upstream projects pinned to
  exact 40-hex commits) and runtime pairs.
- `runner.py` — CLI driver: `python3 runner.py --manifest PATH --profile core|full --out DIR --repetitions N`.
  Extra options: `--dry-run`, `--timeout SECONDS`, `--keep-workdir`.
- `compare.py` — independent canonical report validator, native/common-line
  comparator and summary aggregator (benchmark schema version 1).
- `report.schema.json` — JSON schema for the generated `summary.json`.
- `collect.exs` — external ExUnit formatter loaded via `elixir -r` (no
  upstream test/source edits; writes deterministic test-event JSON).
- `export_native.exs` — exports Erlang `:cover` per-line call counts from
  `mix test --cover --export-coverage` data into canonical JSON.
- `test_runner.py`, `test_compare.py` — standard-library `unittest` suites.

## Usage

```sh
python3 -m unittest discover -s benchmarks/ecosystem -p 'test_*.py'
python3 benchmarks/ecosystem/runner.py \
  --manifest benchmarks/ecosystem/projects.json \
  --profile core --out .hering/evidence/WP12/out-runtime --repetitions 3 --dry-run
```

Run the real benchmark under the exact pinned runtime pair (CI uses
`erlef/setup-beam` for Elixir 1.18.4/OTP 27.3.4 and 1.20.5/OTP 28.5):

```sh
PATH=/path/to/runtime/bin:$PATH python3 benchmarks/ecosystem/runner.py \
  --manifest benchmarks/ecosystem/projects.json \
  --profile core --out .hering/evidence/WP12/core --repetitions 3
```

Unless `--dry-run` is given, the runner clones pinned upstream sources into a
unique temporary directory, creates a harmless temporary Mix overlay adding
the local Hering path dependency for every mode (logged per target as
`overlay.exs`/`overlay.diff`; upstream files are never edited), fetches and
freezes dependencies/lockfile once, runs fresh isolated mode copies for
baseline (`mix test`), native (`mix test --cover` with Erlang `:cover`) and
Hering (`mix hering`), verifies source/lockfile fidelity before and after each
test run, and writes raw artifacts plus `summary.json` under the output
directory. Execution uses a sanitized environment without inherited secret
credentials. Exit code 2 means manifest/setup usage error; benchmark results
(including failed targets, timeouts and invalid reports) are recorded as
results, never as silent successes.

## Result semantics

- Each target/runtime emits every mode/repetition. Only `status: ok` runs are
  comparable; classifications such as `baseline_failed`, `native_unavailable`,
  `hering_failed`, `timeout`, `fidelity_mismatch`, `flaky`, `invalid` and
  `setup_failed` are preserved in raw runs and summary.
- Coverage percentages are never averaged across targets; completeness
  (`complete`/`partial`/`unknown`) is reported separately from supported-site
  ratios. External macro-risk indicators make completeness `unknown`.
- Overhead ratios require comparable successful runs on the same host/runtime
  with a positive baseline measurement; otherwise ratios are `null` with
  reasons.
- No production code depends on this harness; ordinary CI does not run the
  network-dependent benchmark.

See `docs/ECOSYSTEM_BENCHMARK.md` for the recorded results and limitations.
