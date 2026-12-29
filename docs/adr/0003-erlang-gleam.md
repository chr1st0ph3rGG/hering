# ADR 0003: Additional BEAM languages — Erlang and Gleam source mapping

- Status: proposed (research only; no implementation in WP11)
- Date: 2026-12-29
- Scope: Erlang/OTP 28 and Gleam 1.19.2 observed locally in this environment;
  no capability is claimed for other versions
- Related: ADR 0001 (Elixir source-AST instrumentation), ADR 0002 (MC/DC)

## Context

`docs/SPEC.md` lists Erlang and Gleam as candidate second BEAM languages.
Hering's contract requires source-level inventory, exact source spans,
counters isolated per run, no source/beam mutation, no `:cover` dependency
and explicit fail-closed handling of unsupported constructs. This ADR records
whether the same source-AST route is feasible, what source mapping exists and
which oracle checks an implementation would need. No code is implemented or
accepted here.

## Erlang

### Observed facts (Erlang/OTP 28, probe `.hering/evidence` scratch)

- `erl_scan:string/2` with `{1, 1}` returns tokens annotated with
  `{Line, Column}`. `erl_parse:parse_form/1` preserves those `{Line, Column}`
  annotations on expression forms.
- `epp:parse_file(File, [])` loses columns on parsed forms (only `Line`).
  `epp:parse_file(File, [{location, {1, 1}}])` preserves `{Line, Column}` on
  form annotations. Both behaviours were verified locally on `-module` and
  function/case/`if`/`andalso`/`orelse` forms.
- Erlang Boolean operators differ from Elixir:
  - `andalso`/`orelse` short-circuit; the right operand is skipped (masked)
    when the left is controlling (`false` for `andalso`, `true` for `orelse`).
  - `and`/`or` evaluate both operands (strict), raising `badarg` if an operand
    is not Boolean; they are not short-circuit operators and have no masked
    rows.
  - `not`, `xor` are strict; guards use the same operators.
- Source constructs with decisions: `case`, `if` (guards only), `receive`
  clauses, `try`/`catch` clauses, function clause matching/guards, and Boolean
  expressions in module attributes? Module attributes are compile-time and
  out of scope. Guards are guard-safe expressions: runtime hit calls are not
  permitted in guards, so guard tests and guard operators cannot be
  instrumented with runtime counters without changing semantics or hitting
  the "no guard instrumentation" contract rule. They must remain explicit
  unsupported locations.

### Feasible instrumentation route

1. Parse sources with `epp:parse_file/2` using `{location, {1, 1}}` so the
   preprocessor expands includes/macros and parser forms retain `{Line,
   Column}` annotations. Macro-expanded forms' annotations may point to the
   macro definition or call site; this must be verified with fixtures before
   relying on them (open question).
2. Rewrite non-guard body expressions (`case`/`if`/`receive`/`try` branches,
   Boolean operators in bodies) into annotated forms that call a Hering
   runtime module in an isolated node. This mirrors ADR 0001's semantics:
   preserve exact result values, `badarg` classes/messages, evaluation order,
   short-circuiting and single evaluation.
3. Compile rewritten forms in memory with `compile:forms/2` (binary/no output
   file) and load via `:code.load_binary/3` in an isolated BEAM node so the
   project's normal `_build` or `ebin` artefacts are untouched. There is no
   per-process code isolation in BEAM; running instrumented code in the same
   node as a production build is not acceptable. The coverage run should use
   a dedicated node (or equivalent fully isolated VM) and restore/terminate
   it afterwards.
4. Project integration has no Mix equivalent: candidates are a rebar3 plugin
   or an escript invoked between compile and EUnit/CT, reading the source
   paths and test configuration. Build-system adapters must not rewrite
   project sources or compiled artifacts in place. Unit serialization and
   test result mapping (EUnit/CT failures, exit codes) are new work not
   covered by the Elixir Mix adapter.

### Erlang source mapping and unsupported cases

- Site spans use `{Line, Column}` from the `epp` forms; exact expectations for
  clauses, `case` arrows, `andalso`/`orelse` operators and `if` clause tests
  must be derived from a fixture with independent handwritten expectations.
- Guards (`when` on function clauses, `case`/`receive`/`if` clause guards)
  remain unsupported and must be listed with file/span/reason; strict mode
  fails. Parse transforms and macro-generated code are open questions: a
  parse transform can inject forms whose annotations do not map to user
  source; such forms must either be classified unsupported or proven
  mappable by fixtures.

## Gleam

### Observed facts (Gleam 1.19.2, probe scratch project)

- `gleam build` produced `.beam` files and internal artefacts under
  `build/dev/erlang/<project>/_gleam_artefacts/` (`*.abstr`, `*.cache`,
  generated `@@main.erl`); user module Erlang source `.erl` was not emitted
  next to the module (only the compiler-generated entrypoint source existed).
- Inspecting `probe.beam` with `beam_lib:chunks(..., [abstract_code])`:
  abstract forms carry `{attribute, 0, file, {"src/probe.gleam", 0}}` and all
  form line annotations observed were `0` (column absent). The BEAM debug
  information therefore names the Gleam source file but provides no usable
  line/column mapping or Gleam construct distinction. Deriving source spans
  from BEAM abstract forms is not viable.
- Gleam has no user macros; decisions exist as `case` expressions (patterns
  plus guards) and Boolean operators in expressions. The compiler owns the
  lowering into BEAM; any short-circuit/masking semantics used by `&&`/`||`
  must be confirmed against the compiler version before defining MC/DC-like
  evidence (open question, not assumed here).

### Source mapping options

1. **Gleam compiler integration (only potentially viable route)**: Gleam's
   compiler and its typed AST carry Gleam source spans, but there is no
   stable public instrumentation hook or macro system analogous to Elixir's
   `Code.string_to_quoted`. A viable source-level engine would require an
   upstream compiler feature or vendored compiler patch that emits
   instrumented abstract/BEAM code together with a source map from every
   decision/condition site to Gleam file/line/column. This implies
   maintaining a Gleam compiler fork/version coupling and is an owner
   architecture decision, not a local adapter.
2. **Post-processing `.abstr`/`.cache` or `.beam`**: internal formats are
   unstable and the observed BEAM debug info has no spans/lines (all line 0).
   Synthesizing Gleam spans from Erlang/generated code would misattribute
   locations and violate the source-level contract; rejected.
3. **Instrumentation of Erlang output only**: no Gleam user Erlang source is
   emitted and generated code lacks Gleam spans; even if generated code were
   available, reporting Erlang line numbers as Gleam locations would be wrong.
   Rejected unless the compiler emits a verified source map.
4. **Coverage only for hand-written Erlang modules inside a Gleam project**
   (Erlang sources in the project's `src` or `include` path) is possible via
   the Erlang route above, but it is Erlang coverage, not Gleam source
   coverage, and must be labelled accordingly with explicit exclusions.

### Gleam unsupported/scope questions

- Which Gleam constructs are decisions: `case` clause selection, guards
  (`if` style guards in clauses), Boolean operators `&&`/`||`, `case` with
  multiple patterns; pattern matching is not a Boolean condition.
- Guards in Gleam compile to Erlang guards and suffer the same
  non-instrumentability as Erlang guards; they must be explicit unsupported
  locations unless the compiler provides guard-safe counters.
- Gleam/BEAM compiler version compatibility matrix and JavaScript target
  exclusion (JS target has no BEAM VM and is out of scope) must be documented
  before any implementation.

## Independent oracle requirements (before any implementation)

1. Erlang fixtures with independent hand-written site spans derived from
   `epp` `{Line, Column}` output: function clauses, `case`/`if`/`receive`/
   `try` clause selection, `andalso`/`orelse` short-circuit masking and
   `and`/`or` strict evaluation (both operands evaluated, `badarg` paths),
   plus unsupported guard/parse-transform cases listed explicitly.
2. Differential semantics: uninstrumented vs instrumented module return
   values, exception classes/messages, side-effect call counts and evaluation
   order; no double evaluation of operands; no instrumentation in production
   builds; isolated node termination leaves no loaded instrumented modules.
3. Independent oracle harness that does not share the rewriter/runtime, has
   handwritten expected hit counts per site/outcome, includes mutation seeds
   (wrong denominator, swapped outcomes, missing masked marker, dropped
   unsupported guard) that must fail, and verifies report determinism across
   repeated runs.
4. For Gleam: fixtures only after a compiler-level source map exists; the
   oracle must verify every reported site against Gleam source spans supplied
   by the compiler integration and reject any line `0` or generated-code span.
   Until then the only acceptable report is an explicit unsupported result
   for Gleam source files, never approximated Erlang spans.

## Decision

- Research only. Erlang source-level instrumentation is feasible in
  principle with `epp` `{location, {1, 1}}` + in-memory `compile:forms` and an
  isolated BEAM node, pending fixture validation and an owner-approved plan
  (build integration, guards/parse-transform policy, EUnit/CT integration).
- Gleam source-level coverage is not feasible without a Gleam compiler
  source-map/instrumentation hook; no approximation is accepted. Any Gleam
  support requires an owner-approved architecture decision and separate
  implementation plan.
- No public capability claim is added by this ADR.
