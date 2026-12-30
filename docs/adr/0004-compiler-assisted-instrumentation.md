# ADR 0004: Compiler-assisted instrumentation feasibility (WP26)

- Status: accepted NO-GO for the compiler-assisted replacement (owner accepted
  WP26); the conservative WP27 fallback is approved and implemented.
- Date: 2026-12-30
- Scope: WP26 bounded research spike, independent of production compilation;
  WP27 follow-up applies only the owner-approved conservative repair.
- Tested runtimes: Elixir 1.20.5 / Erlang/OTP 28 (erts 16.4) and
  Elixir 1.18.4 / Erlang/OTP 27.3.4 (erts 15.2.7), Linux.
- Reproducible spike: `experiments/compiler_integration/` and the command
  log produced by `experiments/compiler_integration/run.sh`.
- Raw evidence (ignored): `.hering/evidence/wp26/<runtime-label>/`.

## Question

Can the existing Source-AST instrumenter delegate meaning and lexical
resolution to the real Elixir compiler (public `Macro.Env` expansion APIs,
compiler tracers, deferred `__CALLER__` macro wrappers) while preserving
Hering's source-level inventory, deterministic IDs/spans and strict
completeness contract? WP26 compares the current baseline with one bounded
compiler-assisted candidate; it does not authorize a production rewrite.

## Baseline observations

The standalone differential suite has 11 fixtures and 6 audited pass fixtures
(`kernel_decisions`, `macro_args`, `guards_patterns`,
`shadowed_if_function`, `shadowed_qualified_if`, `tail_position`). All six
match independent branch/condition/statement/function inventories and hits in
fresh baseline and instrumented BEAMs on both runtimes, including same-line
decisions, pipes/remote qualification, AST-inspecting macros with untouched
arguments, default-arity macros/functions, guard/pattern contexts, tail calls,
exceptions, side-effect ordering and operand evaluation counts. The separate
compile-lifecycle fixture also matches clean baseline `mix test` vs
`mix hering`: reverse-alphabetical macro/struct/hook/protocol dependencies
compile with one `side_effect.log` and one `hook_effect.log` line per build
and the report is published with the expected source file set.

The same differential suite reproduces four concrete baseline defects in the
current Source-AST instrumenter (on both runtime pairs):

1. **Branch-scope alias contamination (semantic mismatch).**
   `scope_leak_alias`: an `alias ... as: Target` inside the `then` arm leaks
   into the `else` arm of the after-`if` walker state. The else call resolves
   an outer imported macro (`:raw_andand`) in the baseline but is treated as a
   function by the instrumenter, instrumenting the macro argument and
   returning `:rewritten` (`scope_leak_alias.alias_else`,
   `semantic_mismatch` + extra branch/condition sites at line 12).
2. **Branch-scope import contamination (inventory and strict-gate mismatch).**
   `scope_leak_import`: `import Kernel, except: [if: 2]` plus a custom `if/2`
   macro inside one `if`/nested arm leaks into the `else` arm and following
   sibling statement. Baseline compiles ordinary `Kernel.if` there; the
   instrumenter reports the clean `Kernel.if` as an unsupported macro call,
   loses its branch/condition/branch-body statement sites, and would reject
   clean code under strict mode (`scope_leak_import.import_else` and
   `nested_after`). Import scope in the real compiler is arm/block-local; the
   suspected contamination reproduces.
3. **Shadowed/imported/local Boolean operator macros (semantic mismatch).**
   `shadowed_imported_ops` and `shadowed_local_ops`: `and/2`, `or/2`, `&&/2`,
   `||/2` are unconditionally rewritten as Kernel operators without lexical
   resolution. Imported and local macros with `Kernel` excluded are rewritten
   and return `false`/`true`/`2`/`3` instead of their macro results
   (`{:custom_and, true, false}` etc.; `{:local_oror, false, 3}` etc.).
   Local `if/2`/`unless/2` definitions using `defmacro unquote(:if)` are not
   indexed as macros at all, so their calls are not reported unsupported and
   their arguments are walked as ordinary function arguments. Qualified and
   imported-function `if`/`unless` scenarios retain parity, and default-arity
   macro/function fixtures retain parity.
4. **Runtime decision inside `quote`/`unquote` silently omitted.**
   `quotes_unquote.runtime_unquote`: the `if` inside the runtime `unquote`
   expression executes and affects the fixture result but is absent from the
   branch/condition inventory, has no unsupported entry, and the report claims
   complete coverage and passes strict mode (`unaccounted_runtime_decision`).
   Static quoted AST data is correctly not a runtime site; runtime unquote
   expressions need either supported instrumentation or explicit fail-closed
   evidence.

## Compiler-assisted candidate experiments

All probes use public APIs (`Macro.Env.expand_import/5`,
`Macro.Env.expand_alias/4`, `Macro.Env.expand_require/6`,
`Macro.Env.in_guard?/1`, `Macro.Env.in_match?/1`) and real compiler macro
expansion environments in the spike process; no private compiler mutation,
no disabled dependency tracking, no second source compilation.

- **What works.** A macro invoked at a real source position receives the
  compiler environment for that position: imported macros/functions resolve
  with module/name/arity, ambiguity returns
  `{:error, {:ambiguous, [HSAmbB, HSAmbA]}}`, aliases expand (including
  `:Elixir`-prefixed non-expansion), required remote macros resolve with
  their expander, local public and private macros resolve via
  `expand_import(allow_locals: true)`, and `in_guard?/1`/`in_match?/1`
  correctly distinguish guard and match contexts. In
  `ApiBranchScope`/`WrappedBranchScope`, a macro placed in each arm sees the
  arm-local alias/require (then arm `HSAliasB`, else arm `HSAliasA`; required
  arm sees its own target and `expand_require` error where not required).
- **What fails or is insufficient.**
  1. **No public API for local functions.** `expand_import` returns
     `{:error, :not_found}` for ordinary local functions both before and after
     their definition. `Module.defines?/3` is false for a forward local
     function at expansion position (`ApiLocal`: `helper_before` defines=true
     but `helper_after` defines=false, while `expand_import` returns
     `:not_found` for both). A macro-expansion resolver cannot distinguish a
     forward local function from an unknown/missing call without retaining
     Hering's existing source pre-scan/model or using private compiler state.
  2. **Wrapper macro changes macro argument shape.** In
     `WrappedArg`, an identity deferred wrapper inserted inside an argument
     gives the AST-inspecting macro `:other` instead of `:raw_andand`
     (`wrapped_inside_arg`), whereas wrapping outside the macro call preserves
     `:raw_andand` (`wrapped_outside_arg`). This is the hazard named in the
     WP26 brief: selective candidate transformation inside arbitrary macro
     arguments changes the AST the user macro receives. Avoiding it requires
     knowing resolution before wrapping, which is what the static pass cannot
     do for branch-local changes without compiler expansion.
  3. **Duplicate compile-time effects.** If a wrapper calls the expander
     returned by `expand_import`/`expand_require` to inspect or inventory an
     expansion and then returns the original call, the user macro body runs
     twice: baseline `1` expansion vs inspected `2` expansions on both
     runtimes (`duplicate_on_inspect_then_return: true`). This violates the
     exactly-once compile-time effect contract.
  4. **Tracer is observation only, noisy and version-dependent.** On the
     trace fixture (59 events 1.20 / 66 events 1.18), 32 events are compiler
     internals (`Module`, `:elixir_def`, `:erlang` generated calls); 32
     (1.20) / 39 (1.18) events lack column metadata; duplicate metadata keys
     occur (7 groups 1.20 / 9 groups 1.18); 1.18 emits extra
     `remote_macro Kernel.in` events for `if` lowering (10 vs 3
     `remote_macro` events). Branch/condition outcomes are not traced
     (`branch_or_condition_events: 0`), and a tracer cannot undo a rewrite
     after expansion. Calling `Macro.Env.expand_import` with default
     `trace: true` emits an extra `imported_macro` resolution event for a
     call that is never compiled (`api_expand_import_trace_pollution: 1`),
     so resolution checks pollute an independent trace unless carefully
     disabled.
  5. **Original source spans and inventory timing.** Generated macro
     expansions lose original operator columns: `HSGen.gen_if` emits
     `remote_macro Kernel.if` with `[line: 3, context: HSGen, imports: ...]`
     (no column) and generated `:erlang` calls with `[line: 3, generated:
     true]`; quoted code emits `imported_quoted` at quote location, not a
     runtime site. A compile-time trace/wrapper can observe only expanded
     calls and generated nodes; it cannot by itself produce a deterministic
     complete pre-test source-site inventory with original byte spans,
     unexecuted outcomes and fail-closed unsupported locations. Any hybrid
     retaining the Source-AST inventory still needs the source-level resolver
     and still faces the macro-argument wrapper hazard.
  6. **Compile/run contexts.** Guard/match expansion works for probes, but
     `quote` bodies and runtime `unquote` expressions remain outside expanded
     call observation, leaving the quote/unquote gap above.

## Decision

**NO-GO for replacing the source-level semantic resolver with this
compiler-assisted public-API candidate under the current contract.** Public
`Macro.Env` APIs and compiler tracers are useful as observation/diagnostics,
but they do not provide a safe transformation hook, cannot resolve forward
local functions, cannot safely insert wrappers inside user macro arguments,
can duplicate compile-time macro execution if used to inspect expansions, and
cannot supply exact original source spans/complete inventory for generated or
quoted nodes. Blocking on any one of these would be enough to fail the GO
condition that every positive fixture match and every unprovable construct
remain unmodified and fail strict completeness.

No GO claim is made for any production migration, and no production code is
changed in WP26. The recommended WP27 path is the plan's conservative NO-GO
fallback, subject to explicit owner approval of the concrete approach:

- repair the confirmed lexical arm/block scope leakage in the current
  source-level resolver (imports and aliases must be arm/block local, matching
  the real compiler);
- route every Boolean/decision operator (`and`, `or`, `&&`, `||`, `if`,
  `unless`, qualified/remote and imported/local forms) through the same
  conservative resolution boundary, recognizing source-defined macros
  including `unquote`-defined macro heads, and leave unverifiable macro
  arguments untouched with explicit incomplete/unknown evidence;
- account for runtime `unquote` expressions in `quote` either by supported
  instrumentation or explicit fail-closed unsupported/incomplete entries;
  do not silently claim complete coverage;
- add the fixtures above as red-green regression tests in the real
  instrumentation path and keep strict rejection for all unsupported/unknown
  evidence.

This recommendation is not itself a WP27 authorization; the owner must
approve the concrete WP27 fallback scope before implementation.

## WP27 outcome (owner-approved conservative fallback)

The owner accepted the NO-GO and approved the conservative source-AST repair
rather than a compiler-assisted production rewrite. Implemented and verified
in `test/hering/scope_operator_regression_test.exs`:

- branch/clause lexical scopes are restored after `if`/`unless` arms,
  `->`/`case`/`cond` clauses, `with`/`try`/`receive` bodies, `for` and runtime
  `quote` traversal; branch-local imports/aliases no longer contaminate
  sibling or subsequent calls;
- `if`, `unless`, `and`, `or`, `&&` and `||` all go through
  `Context.classify_unqualified`/`classify_remote` before Kernel rewriting;
  local/imported/qualified shadowed macros fail closed untouched,
  local/imported functions remain ordinary calls, and unresolved operators
  with Kernel excluded are unknown/fail-closed;
- `unquote`-defined local macro/function heads are indexed by the source
  context;
- runtime `unquote`/`unquote_splicing` arguments inside `quote` are
  instrumented as executable expressions while preserving returned AST values,
  side-effect order and static quoted-data behavior;
- strict gate outcomes, supported completeness and exact inventory/hits are
  asserted with baseline parity and no downgrade of previously supported
  ordinary kernels.

No `Macro.Env`/tracer transformation path was added to production; the WP26
spike under `experiments/compiler_integration/` remains historical evidence
of the pre-WP27 counterexamples (its defect expectations intentionally
describe the old baseline). Tested runtime pairs and gate results are
recorded in the WP27 handoff evidence.

## Unproven / wider integration questions

- Whether a transparent all-expression wrapper plus compile-time inventory
  could preserve every lexical/grammar context (operators, patterns, guards,
  typespecs, module attributes, directive forms, `quote`/`unquote`, captures)
  was not proven and is not assumed; the bounded candidate tested here does
  not justify that larger redesign.
- Wider Mix lifecycle integration with compiler-backed wrappers (dependency
  tracking, incremental recompilation, compile-time side effects on repeated
  builds, multi-module files) was not attempted because the candidate failed
  the smaller positive fixtures first; local parity evidence for the current
  compile mirror is recorded separately in `compile_lifecycle`.
- Whether public `Macro.Env` APIs can be called safely from every user macro
  expansion context (including macros expanding other macros and generated
  code) without changing diagnostics or compiler dependency edges remains
  unproven.
