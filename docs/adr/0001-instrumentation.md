# ADR 0001: Source-AST instrumentation for Hering

- Status: accepted (WP00)
- Date: 2026-12-29
- Runtime tested: Elixir 1.20.5 on Erlang/OTP 28 (erts 16.4)
- Spike: `.hering/evidence/wp00/spike.exs`, output `.hering/evidence/wp00/spike.out`

## Context

Hering must produce a deterministic, source-level site inventory before any
test runs, count each site independently, and preserve the exact behaviour of
uninstrumented code: values, exception classes, exception messages, side
effects, short-circuiting and single evaluation of operands. The inventory
needs source spans for decisions and conditions (the independent acceptance
fixture expects the `if` at line 8, column 5 and the `and` operator at line 12,
column 10 of `harness/fixtures/decisions.ex`). Unsupported constructs must be
classified fail-closed, not silently dropped or approximated.

The spec forbids a production dependency on `:cover`, a global VM patch and
editing project sources in place, and asks for a comparison of source AST,
debug-info abstract forms, native coverage IDs and Kabeam before choosing.

## Candidates

### 1. Source-AST rewrite (chosen)

`Code.string_to_quoted/2` with `columns: true`, a deterministic AST transform
that inserts counter calls, then compilation of the transformed quoted forms
with `Code.compile_quoted/2` (or `Code.compile_string/2` for the baseline).

Measured on the fixture (Elixir 1.20.5):

- `{:if, [line: 8, column: 5], [...]}` keeps the operator location.
- `{:and, [line: 12, column: 10], [...]}` keeps the operator location.
- Decisions are visible as source constructs before macro expansion, so
  `if`, `unless`, `and`, `or`, `&&`, `||`, `case`, `cond` and `with` can be
  classified individually; transcriptions can be marked unsupported with the
  exact source span.
- No BEAM file is needed and nothing is written to the project. The original
  source bytes are hashed for the report; the compiled module is loaded from
  memory only for the isolated run.

Cost: the transform has to be syntax-aware for every supported construct and
must prove semantic fidelity differentially (WP03-WP06). Generated AST must
not introduce compiler warnings that fail `warnings-as-errors`; in Elixir
1.20 the strict-boolean error branch of `and`/`or` must be emitted as
`:erlang.error(BadBooleanError.exception(term: value, operator: :and))`
rather than a residual `value and right`, because the gradual type checker
warns `dynamic(not boolean())` on the latter (observed during this spike).

### 2. Debug-info abstract forms

The BEAM `:abstract_code` chunk stores the Erlang abstract forms of the
compiled module. Probe on the fixture (OTP 28, Elixir 1.20 debug info):

- `if flag, do: "yes", else: "no"` is already macro-expanded to
  `{:case, 8, ...}` whose clauses are marked `generated: true`; the `if`
  column 5 is gone.
- `flag and rhs()` is expanded to a generated `case` on line 12 with three
  clauses, including an `:erlang.error({:badbool, :and, value})` clause; the
  `and` operator column 10 is gone.
- Columns that do survive are attached to lowered nodes, not to source
  operators.

Decision/condition spans cannot be reconstructed reliably from lowered forms,
and user macros plus `Kernel` macros are indistinguishable after expansion.
Fragile and not source-faithful.

### 3. Native coverage IDs (OTP 27+ `line_coverage` / `:code.get_coverage/2`)

Load-time, JIT-based counters on functions or lines. `line_coverage` counts
executed lines; `get_coverage(Level, Module)` returns function or line
counters. There are no branch, condition or operator IDs and no way to
inventory unexecuted branch outcomes before a run. Useful as an optional
cross-check later; cannot express the contract.

### 4. `:cover` / Kabeam

`:cover` is line-oriented, excluded as a production dependency by the spec and
rewrites modules through its own compile server.

Kabeam 0.5.0 (hex.pm) is a coverage-guided fuzzer. Its README states it reads
the Erlang abstract code from debug info, inserts a counter at the start of
every clause and replaces the module in memory. Its documented limitations
include: `and`, `or` and conditions inside guards do not count as branches of
their own; guards and patterns are not fully instrumented. That is exactly the
decision/condition territory Hering needs, and Kabeam is a fuzzer, not a
canonical report/gate engine. Not a fit.

## Decision

Implement source-AST rewrite instrumentation.

- Inventory and instrumentation share one AST walk, so every site the
  instrumenter can count is in the inventory and every inventory entry has
  an injection point; a mismatch becomes an internal error rather than a
  silent drop.
- Site IDs derive from path-independent source facts (kind, span, outcome or
  ordinal) so they are stable for identical source.
- Counter calls go through `Hering.Runtime`, never through a global process
  variable or `:persistent_term`.
- The fixture spike rewrites `if` to a `case` with a hygiene-safe unique
  variable, and `and`/`or` to a `case` over the left operand with explicit
  `evaluated`/`skipped` counters. Left operands are evaluated once; right
  operands are evaluated only on the paths where the original operator
  evaluates them. The non-boolean left path raises
  `BadBooleanError.exception/1` via `:erlang.error/1`, which reproduces the
  original exception class and message exactly (asserted in the spike output).

Spike result: all four scenarios in `harness/fixtures/decisions.json` match
the independently authored branch hits exactly (line 8 column 5 `then`/`else`,
line 12 column 10 `evaluated`/`skipped`), results match, and `both(1)`
raises `BadBooleanError` with the same message as uninstrumented code.

## Unsupported guard and macro path (recorded for strict mode)

- Guard expressions (`when` clauses of `def`, `case`, `fn`, `receive`, ...)
  are not instrumented: inserting an ordinary function call into a guard is
  illegal and changes guard semantics. In WP00 they are recorded as
  unsupported locations and will fail strict mode until a later work package
  classifies them explicitly.
- Instrumentation runs before macro expansion. Any decision produced inside a
  macro body (user macros, and constructs that desugar into calls such as
  `with` or `for`, until WP05 handles them directly) has no reliable source
  span in the original file. Such constructs are reported as unsupported
  with their source location and reason, never counted silently.
- Compile-time constructs (`quote`, `unquote`, module attributes, function
  heads/patterns) are traversed only where safe; they are not executable
  statement bodies and must not receive statement counters.

## Compatibility

The spec proposes Elixir 1.18+ / OTP 27+. This spike only ran on Elixir 1.20.5
/ OTP 28. The 1.18/27 pair remains unverified; it needs an actual CI run
before any compatibility claim. `Code.string_to_quoted/2` with `columns: true`
exists since Elixir 1.6, `Macro.unique_var/2` since 1.13, and
`BadBooleanError` since 1.10, so no API obstacle is known, but "known" is not
"tested".
