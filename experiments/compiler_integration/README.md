# Compiler-integration feasibility spike (WP26)

Standalone research artifacts for `docs/superpowers/plans/2026-12-30-hering-compiler-integration.md`.
No production code under `lib/` is changed or required; the scripts compile
the Hering application only to exercise the real `Hering.Instrumenter`/
`Hering.Session` path for differential evidence.

## Layout

- `fixtures/`: independently authored source fixtures (single target module
  per file; helper modules live in `support.exs`).
- `expectations.exs`: independent expected inventories/hits, unsupported
  evidence, strict expectations and normative defect findings.
- `support.exs`: helper macros/functions/recorder used by fixtures.
- `case_runner.exs` / `runner_lib.exs`: run one fixture in a fresh child
  BEAM, either uninstrumented baseline or instrumented through Hering.
- `differential.exs`: runs every fixture in separate fresh baseline and
  instrumented BEAMs, compares semantic results, ordered side effects, operand
  counts, inventories/hits, completeness and strict gates; exits nonzero on
  unexpected failures or unreproduced declared defects.
- `repro_scope_and_operators.exs`: focused reproduction of branch-scope
  leakage and shadowed/qualified/default-arity resolution with baseline
  compiler tracer events and original/instrumented results.
- `candidate_macro_env.exs`: public `Macro.Env` API probes, compiler tracer
  probes, deferred wrapper hazards and duplicate-expansion probe.
- `compile_lifecycle.exs`: temporary Mix project baseline `mix test` vs
  `mix hering` for reverse-order dependencies and exactly-once compile-time
  effects.
- `run.sh`: runs the four scripts for the currently selected Elixir/OTP pair.

## Running

From the repository root, with the desired pair's actual `elixir`/`mix`/`erl`
directories first on `PATH`:

```sh
# Example: Elixir 1.20.5 / OTP 28.5
PATH=/path/to/elixir-1.20.5/bin:/path/to/otp-28.5/bin:$PATH \
  experiments/compiler_integration/run.sh \
  .hering/evidence/wp26/elixir-1.20.5-otp-28.5
```

`run.sh` compiles Hering into `<out>/_build` with
`MIX_BUILD_PATH=... MIX_ENV=dev mix compile --warnings-as-errors`, emits
`shell.log` with commands/exit codes, and writes `differential.json`,
`repro_scope_and_operators.json`, `candidate_macro_env.json`,
`compile_lifecycle.json` plus stdout/stderr logs under `<out>`.

The spike is bounded: it records a NO-GO for the compiler-assisted candidate
and passes differential fixtures against the current instrumenter. It does
not change production instrumentation or approve WP27; see
`docs/adr/0004-compiler-assisted-instrumentation.md`.
