# Native line-coverage feasibility spike (WP40.2)

Bounded research spike for
`docs/superpowers/plans/2026-12-30-hering-native-line-coverage-parity.md`.
It does not change production instrumentation, SPEC, report schema, metric
IDs, public APIs, or the independent acceptance harness.

## Layout

- `capability_probe.exs` — public `:code` native coverage API probe on the
  selected Elixir/OTP pair: plain and `@compile :line_coverage` /
  `@compile {:line_coverage, true}` Elixir modules, Erlang positive control,
  zero-hit inventory, reset and enable-before-load boundaries.
- `fixtures/` — deterministic fixture Mix project source covering unused
  modules/functions and zero-hit lines, multiple expressions/clauses on one
  line, multiline conditions and unselected arms, case/guards, short-circuit
  and exceptions, macros/generated/tail-recursive functions, nested/protocol
  implementations, multiple modules in one file, compile-time side effects and
  a compile-time call into measured code, plus selected-test and concurrent
  joined-writer tests. `test_helper.exs` dumps per-module native coverage state,
  `executable_line` instruction counts, beam compile options and test results.
- `jason_smoke/` — bounded smoke comparison built from pinned upstream Jason
  (`4ede42858eb19f80ec9e863aab52df466eab8608`) and pinned Decimal
  (`86e05e26827e3c7b6f5d4a1c795df08c7f527cbd`) source copies. It exercises the
  known compile-time `@derive`/`Jason.encode!` path without modifying upstream
  source or fetching dev-only Hex dependencies.
- `run_spike.py` — orchestrates per-mode isolated subprocesses:
  `baseline_plain`, `oracle_cover` (plain Mix `:cover`), `native_ordinary`
  (public native counters without `:cover`), `native_hering` (actual Hering
  worker path with native counters enabled at VM startup via
  `ERL_FLAGS="+JPcover line_counters"`). Raw command logs, native dumps,
  `:cover` exports (validated with WP40.1 oracle), Hering reports, compile-time
  effect logs and capability results are written under `--out`.
- `run.sh` — wrapper selecting the current PATH runtime and recording a
  shell/runtime header.

## Running

From the repository root with the desired pair first on `PATH`:

```sh
# Example: Elixir 1.20.5 / OTP 28.5
PATH=/path/to/elixir-1.20.5/bin:/path/to/otp-28.5/bin:$PATH \
  experiments/line_coverage_parity/run.sh \
  .hering/evidence/wp40/line-parity/elixir-1.20.5-otp-28.5 \
  --jason-source /path/to/pinned/jason \
  --decimal-source /path/to/pinned/decimal
```

`--jason-source`/`--decimal-source` are optional; without them the runner
clones the pinned commits. The result is `summary.json` plus raw mode
directories. The decision record is
`docs/adr/0006-line-coverage-parity.md`.
