# ADR 0006: Native line coverage parity feasibility (WP40.2)

- Status: **proposed — NO-GO for the native line-only backend; owner decision
  required before any contract, schema, dependency or production change.**
- Date: 2026-12-30
- Scope: WP40.2 bounded research spike in `experiments/line_coverage_parity/`;
  no production API, schema, SPEC, dependency or report-semantics change.
- Tested runtime pairs: Elixir 1.18.4 / Erlang OTP 27.3.4 (erts 15.2.7) and
  Elixir 1.20.5 / Erlang OTP 28.5 (erts 16.4), Linux x86_64.
- Reproducible spike: `experiments/line_coverage_parity/run.sh` and its
  `README.md`.
- Raw evidence (gitignored):
  `.hering/evidence/wp40/line-parity/elixir-1.18.4-otp-27.3.4/` and
  `.hering/evidence/wp40/line-parity/elixir-1.20.5-otp-28.5/`
  (`summary.json`, `capability_probe.json`, per-mode command logs and native
  dumps, oracle exports, fixture/Jason reports and compile-effect logs).

## Question

Can OTP's public native line-coverage facilities (`line_coverage` compilation,
`:code.set_coverage_mode/1`, `:code.reset_coverage/1`,
`:code.get_coverage/2`) provide a standalone, :cover-equivalent line backend
for the Hering standalone worker on both tested runtime pairs, including
executable zero-hit inventory, normal test execution, compile-time calls and
the known Jason compile-time disagreement, without changing the other four
metrics?

## Measured capabilities (both runtime pairs)

`capability_probe.exs` and the fixture/Jason runs produced the same structural
result on both pairs; OTP 27 was measured separately, not inferred from OTP 28.

### Native API works for Erlang-compiled code

- `:code.coverage_support() == true`; `set_coverage_mode/1`,
  `get_coverage_mode/0,1`, `reset_coverage/1`, `get_coverage/2` are exported
  and `set_coverage_mode(:line_counters)` succeeds (`global mode
  line_counters`).
- Erlang positive control compiled with `:line_coverage`: beam contains **4**
  `executable_line` instructions; module coverage mode is `line_counters`;
  after one call `get_coverage(:line, ...)` returns exact counts
  `[{4,1},{5,1},{6,0},{9,0}]` including zero-hit executable lines; reset zeros
  them all `[{4,0},{5,0},{6,0},{9,0}]`, and function coverage reports
  `f/1 -> true`, `unused/1 -> false`.
- Never-called Erlang module still yields its executable zero-hit line
  inventory (`[{4,0},{5,0}]`).
- Boundary: loading with global mode `none` and enabling `line_counters`
  afterwards leaves module mode `none` and `get_coverage(:line, ...)` raises
  `ArgumentError` (`not loaded with coverage enabled`). Native line coverage
  must be enabled **before** the module is loaded.

### Elixir compilation never emits native line-coverage instructions

Tested ordinary Elixir compilation variants on both pairs:

| Variant | Beam `compile_info` options | `executable_line` instructions | module mode after `:line_counters` load | `get_coverage(:line, Mod)` |
|---|---|---:|---|---|
| plain module | `:from_core`, `:no_core_prepare`, ... | 0 | `none` | `ArgumentError` not loaded with coverage enabled |
| `@compile :line_coverage` | same + `:line_coverage` | 0 | `none` | `ArgumentError` |
| `@compile {:line_coverage, true}` | same + `{:line_coverage, true}` | 0 | `none` | `ArgumentError` |

The public `line_coverage` compiler option is present in the beam
`compile_info`, but Elixir compiles Erlang via Core Erlang (`:from_core`,
`:no_core_prepare`); OTP's `sys_coverage` pass is only in the abstract-code
pipeline. Therefore no `executable_line` opcodes exist for the runtime to
instrument at load time, and no native line denominator, covered/uncovered
status or counts exist to compare. This is an observed compiler-pipeline
limitation on both pairs, not a speculative design conclusion.

### Fixture suite and production-like modes (all commands exit 0)

Fixture categories exercised: unused module/functions and zero-hit lines;
multiple expressions/clauses on one line; multiline `cond` and unselected
arms; `case` with guards; short-circuit and rescued exceptions; macro and
generated-function/tail-recursive code; nested module plus protocol/`defimpl`
implementations; multiple modules in one file; compile-time side effects
(`compile_effect.log`, `hook_effect.log`) and a compile-time call into
measured code (`compile_time_call.log`); selected-test invocation
(`test/line_fixture_test.exs:<selected line>`); and a concurrent joined-writer
test (4 tasks x 25 iterations, 100 results).

- Plain baseline, plain Mix `:cover` oracle, native counters on ordinary code
  (`mix compile` then `mix test --no-compile` with `ERL_FLAGS="+JPcover
  line_counters"`) and the actual Hering worker (`mix hering` with the same
  VM-start flag, production worker scheduling) all passed tests and exited 0
  on both pairs.
- Compile-time effects were recorded as exactly one compile, hook and
  compile-time-call entry on fresh builds; selected test runs reused the build
  (delta 0) for plain/oracle/ordinary modes; Hering worker selected run
  recompiled once in its isolated worker build (deltas 1/1/1).
- Plain Mix `:cover` oracle exports validated with the WP40.1 independent
  oracle on both pairs: fixture full inventories 44 executable lines / 7
  zero-hit / 37 covered (1.20.5) and 36 / 4 / 32 (1.18.4); selected-run
  inventories 44 / 42 / 2 and 36 / 34 / 2. The oracle export path was proven
  functional (not a limitation).
- Native ordinary and Hering-instrumented paths: global mode was
  `line_counters` in both `mix test --no-compile` and the Hering worker
  (`ERL_FLAGS` inherited into the worker), yet every loaded fixture module
  reported module coverage mode `none`, `ArgumentError` for
  `get_coverage(:line, Mod)`, and **0** `executable_line` instructions (15
  loaded modules full in native Hering; 12 loaded modules in native ordinary;
  2 in selected tests; 11 of the 12 loaded native-ordinary modules carried
  `line_coverage` in their compile options yet still had 0 markers).
- Inserted Hering calls/generated AST effect: because the ordinary and
  Hering-instrumented compiled beams both contain zero `executable_line`
  instructions and no native denominator/counters materialize, the question
  whether Hering AST changes native denominator/status/counts cannot be
  answered by native counters; the backend is unavailable before any Hering
  effect. No native parity claim is possible.

### Bounded Jason smoke

Pinned sources: Jason `4ede42858eb19f80ec9e863aab52df466eab8608`, Decimal
`86e05e26827e3c7b6f5d4a1c795df08c7f527cbd` (copied into a bounded smoke
project; upstream source untouched; no dev-only Hex dependencies fetched).
The test compiles `@derive Jason.Encoder` and `@compile_time_value
Jason.encode!(...)` during test compilation and passes in all modes.

- Plain Mix `:cover` oracle exported and independently validated: 30 Jason
  modules, 650/552/98 executable/zero-hit/covered lines on 1.18.4 and
  671/572/99 on 1.20.5.
- Native ordinary and Hering-instrumented modes: all commands exited 0 (Hering
  report emitted), global mode `line_counters` in test/worker VMs, but 0
  `executable_line` instructions and `ArgumentError` for all 30 modules (30
  errors in Hering mode; 6 loaded modules in ordinary test run).
- The bounded smoke confirms the same compiler-pipeline limitation on a real
  macro/compile-time code path; it cannot close the historical Jason
  compile-time disagreement because native line counters are unavailable.

## Decision

**NO-GO for the native line-only backend on both tested pairs.**

The limitation is not missing OTP API support and not a Hering AST mapping
bug: OTP 27/28 native line counters work for Erlang-compiled modules, but
Elixir 1.18.4 and 1.20.5 compile through Core Erlang (`from_core`) and do not
emit the `executable_line` instructions required for native line coverage.
Consequently neither ordinary Elixir code nor the actual Hering worker path can
produce native line inventory, zero-hit lines, covered/uncovered status or
counts on these pairs. This does not claim other Hering metrics are defective
and does not establish line parity.

## Bounded next decision for the owner (not implemented)

Per the WP40 plan, no alternative backend or contract change is implemented
here. The owner must choose one of the following bounded next steps:

1. **Authorize a bounded `:cover`-backed line-only feasibility spike** in the
   production-like worker. This requires an explicit production-dependency
   exception to the current SPEC `:cover` exclusion and verification of
   lifecycle, side effects, performance and single-run semantics; it is not
   approved or implemented by this ADR.
2. **Authorize an explicitly separate reference run**: run unmodified baseline
   code with default Mix `:cover` in addition to Hering and report parity as
   separate evidence. This preserves no production `:cover` dependency in the
   default Hering path but rejects the single-command premise unless the owner
   accepts the separate-execution scope and release documentation.
3. **Retain the existing statement-derived line metric without a parity
   claim**; this does not satisfy the current Hex release parity condition and
   would require the owner to defer or revise that requirement.

Stop at this decision gate until the owner approves a bounded next step.
Independent review/acceptance is required; no Hex publication or protected
branch merge is authorized by this ADR.

## Addendum: Owner selected option 1; WP40.3 parity trial failed

The owner approved option 1 for WP40.3 (`:cover` exclusively as the line
backend in the isolated BEAM worker, one test execution, preserve existing
Hering instrumentation and measurements, prove actual parity). A bounded
implementation attempt integrated `:cover.compile_beam/1` over already
Hering-instrumented worker beams in a single suite run and added report
identity `instrumentation.config.line_backend = "otp_cover"`.

Result: **exact parity failed on the WP40.2 deterministic rich fixture on
Elixir 1.20.5 / OTP 28.5** (all mode commands exited 0, so this is not a test
or oracle failure). Unmodified Mix `:cover` baseline: 44 executable lines /
37 covered. `:cover` over Hering-instrumented worker beams: 39 lines / 32
covered. Seven native-only executable lines, two Hering-only lines, and one
call-count mismatch (`lib/line_fixtures.ex:30`: native 4, Hering 2). Details
and raw evidence are recorded in `.hering/evidence/WP40.3.md` and
`.hering/evidence/wp403/`.

A minimal line-metadata experiment repaired simple literal-body fixture
differences but not multiline boolean conditions, case/rescue literal arms,
compile-time attribute bodies, or extra generated definition lines. Closing
these differences would require broader changes to Hering's source-AST
rewriting/line metadata or a second baseline execution, both outside the
approved single-execution preservation scope. The partial production
integration was reverted; no `:cover` dependency, SPEC/schema change, or
report identity change remains on this branch. Exact parity and therefore
the WP40.3 acceptance gate remain unmet. A new explicit owner decision is
required before further implementation.


## Owner decision after the failed option 1 parity trial: option 2

The owner selected option 2 with these constraints: two separate isolated
measurement runs with identical test selection and execution conditions as
close as practical; line coverage taken directly from the original `:cover`
run; the four other metrics unchanged; measurement origin and separate test
executions documented transparently; runtime cost measured with the existing
benchmark; differing test results must not be treated as equivalent runs.

Implementation summary:
- Controller `mix hering` prepares one isolated Hering worker build and runs a
  separate reference BEAM using the original built-in Mix `:cover` tool
  (`Mix.Tasks.Hering.Baseline` only forces `test_coverage: []` so the
  project's adapter configuration cannot replace the built-in tool, then runs
  `Mix.Task.run("test", ["--cover", "--export-coverage", ...])`). The baseline
  runs in the original warm build tree; the worker runs in a separate build
  copy with its existing app-dir remapping. Both receive the same explicit
  ExUnit seed, formatter flags and test arguments.
- `Hering.LineCoverage.Reference` imports the exported coverdata in the
  controller, reads exact `:cover` calls/coverage line data, maps every module
  to its project-relative source via compile-info beam indexes, validates
  calls/coverage consistency and fails closed on any unmapped module or
  malformed data. The resulting canonical line sites replace only Hering's
  line sites during report finalization; statement/function/branch/condition
  sites and hits are untouched.
- Both runs load `Hering.Execution.SuiteResultFormatter`, which writes sorted
  test identifiers/outcomes to JSON. The reference and worker also record a
  canonical source manifest (`files` path/SHA-256 over the supported Elixir
  scope); the reference compares its manifest around its run, the worker checks
  its manifest against the reference manifest, and the controller rechecks the
  staged report against the reference manifest and current sources before
  publication. Any mismatch fails without a report; equal failing test suites
  remain publishable with the non-zero test exit status, preserving existing
  behavior. Source identity only binds the two runs and does not claim build
  freshness or reproducible builds.
- Report provenance uses a distinct instrumentation identity
  (`line_backend = "otp_cover_separate_run"`,
  `line_origin = "isolated_mix_test_cover_reference"`,
  `test_execution = "separate_isolated_runs_require_equal_results"`), accepted
  by provenance verification and intentionally rejected when merging with
  legacy statement-derived reports.
- Controller crash cleanup is preserved for both runs (baseline and worker
  watchdogs remove staging); stale baseline coverdata files are removed after
  analysis. Missing/stale baseline data fails without publishing a report.

This is not a single-command single-execution parity claim: users pay for two
isolated test executions, and the measured runtime overhead must be reported
from the existing benchmark separately from coverage correctness. Full
ecosystem parity/release evidence remains WP40.4.
