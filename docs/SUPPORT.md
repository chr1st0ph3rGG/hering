# Support matrix (WP06)

Tested runtimes: **Elixir 1.20.5 on Erlang/OTP 28 (erts 16.4)** and
**Elixir 1.18.4 on Erlang/OTP 27.3.4**, Linux. The Elixir 1.18/OTP 27 floor is
now exercised by the WP12 ecosystem benchmark core targets
(`docs/ECOSYSTEM_BENCHMARK_RESULTS.md`) as well as the local gate commands.

The matrix records the tested best-effort instrumentation scope, detected
unsupported constructs (fail-closed) and strict mode behavior. Detected
unsupported constructs are listed in the report's `unsupported` array with
file, line, column, kind and reason. A complete inventory of all unsupported
constructs is a goal, not a guarantee: unrecognized macro expansion, lexical
resolution or source mapping may leave undetected gaps. Exact hit counts refer
to correctly instrumented sites finalized within the measured run; a
`complete` metric does not prove exhaustive coverage or semantic equivalence. Strict mode
(`Hering.Session.run_fixture(path, scenario, strict: true)`,
`Hering.Session.start_source(source, file, strict: true)` or
`mix hering.contract --strict ...`) refuses to compile or run the module when
any unsupported entry exists and returns `{:error, {:unsupported, entries}}`.

## Supported and verified

| Construct | Metrics | Fidelity verified |
|---|---|---|
| `def` / `defp` clauses (multi-clause, private) | function (per clause, on entry), statement, line | clause selection, never-entered functions stay zero |
| Sequential bodies: function clauses, `if`/`unless` branches, `->` bodies (`case`, `cond`, `fn`, `try` rescue/catch/else, `receive`, `with` else) | statement, line | entry counted before a later statement raises; same-line statements distinct |
| `if`, `unless` | branch (`then` = do-branch, `else` = else-branch), condition when the test is atomic | truthiness (`false`/`nil` falsy), missing `else` returns `nil` |
| `case` | branch (`selected` per clause at the arrow) | unselected clauses stay zero; `CaseClauseError` preserved |
| `cond` | branch (`selected` per clause), condition for atomic clause tests | evaluation order; `CondClauseError` preserved |
| strict `and` / `or` | branch (`evaluated`/`skipped`), condition per operand | single evaluation, right side only when reached, truthy RHS value returned, `BadBooleanError` class and message preserved, RHS exceptions propagate |
| truthy `&&` / `||` | branch (`evaluated`/`skipped`), condition per operand | truthy left value preserved (`0 && 5 == 5`, `0 || 5 == 0`), skipped side effects absent |
| `receive` (bodies) | statement, line, nested supported decisions | timeout and message selection match baseline |
| `try/rescue/after` (bodies) | statement, line, nested supported decisions | values, rescued message, `after` side effects, thrown values match baseline |
| piped/qualified `if`/`unless` (`flag |> if(...)`, `Kernel.if(...)`, `flag |> Kernel.if(...)`) | branch, condition, statements and lines in branches | baseline result and branch/condition hits | resolved before pipe expansion; alias-shadowed `Kernel` is treated as the aliased module's function/macro instead of the builtin |
| tail recursion (direct, mutual, `and`/`or`/`&&`/`||`, nested `if`/`case`/`cond`, exceptions) | function entry, statement, line, branch, left/available conditions | 100000 calls with constant measured stack and bounded heap growth relative to baseline; returns, messages and raised/thrown/exited values match |
| guard failures | bodies of clauses remain instrumented | guard fall-through and guard errors match baseline |
| `defprotocol` / `defimpl` (including batch `for: [TypeA, TypeB]` implementations) | function, statement, line, branch, condition in implementation bodies | protocol declaration accepted without `:no_module_defined`; implementation modules named `Protocol.Type`; quoted `defimpl` templates are not collected as modules; each implementation body is analyzed under its concrete implementation module scope with local macros/imports not leaking between sibling implementations; multi-type shared bodies keep one source inventory without per-type duplicated site IDs (WP38); regression tests in `test/hering/protocol_nested_module_test.exs` |
| relative nested `defmodule` inside a module (e.g. `Plug.Conn.NotSentError`) | function, statement, line, branch, condition | module names resolve relative to the enclosing module instead of failing with `:module_missing_after_compile`; regression tests in `test/hering/protocol_nested_module_test.exs` |

## Unsupported (reported fail-closed)

| Construct | Reported kind | Reason (substring) | Notes |
|---|---|---|---|
| Guard expressions (`when` in `def`, `case`, `fn`, `receive`, `with` patterns) | `condition` | guard expressions | guards are not touched; decisions inside guards are not counted |
| `with` match decisions | `branch` | `with/1 decisions` | body/else statements and nested decisions are still instrumented; `else` behaviour preserved |
| `try`/`rescue`/`catch` clause selection | `branch` | `try/rescue/catch` | bodies are instrumented; `else`/`rescue`/`catch` selection is not counted |
| `receive` clause selection | `branch` | `receive clause selection` | bodies are instrumented |
| `for` comprehensions | `branch` | `for comprehensions` | filters/body decisions are not counted |
| Macro definitions (`defmacro`/`defmacrop`) | `branch` | `macro definitions` | macro bodies run at compile time and are not instrumented |
| Calls to local/remote/imported macros whose definition is known from source or a loaded module | `branch` | `macro expansion` | call arguments are left untouched; branch completeness is incomplete and condition completeness remains unknown because expansion output is not visible pre-expansion; a known macro reached through a pipe is left untouched and marks following lexical scope opaque like a direct macro call (WP37) |
| Calls to unknown external macros (a `require`d/`import`ed module that is neither source-indexed nor loadable) | `branch` and `condition` | `unknown` | the entire call is left untouched, both entries carry the call position and reason, and branch/condition completeness is `unknown`; strict mode rejects it |
| `use` macro directives | `branch` | `macro expansion` | option arguments are compile-time macro input and are not traversed or rewritten |
| Compile-time/module-level decisions (`if`/`unless`/`case`/`cond`/`with`/`try`/`receive`/`for`/boolean operators in module bodies, including qualified `Kernel.*` calls) | `branch` and `condition` | `compile-time/module-level` | runtime decision sites are not invented for module-level branches; nested `def` bodies are still instrumented normally; qualified `Kernel.if`/`Kernel.and` in module scope follow the same fail-closed boundary (WP36) |
| Compound default argument expressions | `statement` | `default argument` | literal defaults are accepted silently; behaviour matches baseline |
| Tail-position right operand condition of `and`/`or`/`&&`/`||` | `condition` | `tail-position` | left condition, branch `evaluated`/`skipped` and pre-call hits remain measured; evaluation and tail calls are left unchanged; condition completeness is `incomplete` and strict mode rejects it |

Context resolution before instrumentation replaces the earlier global macro-name
heuristic: local/public/private definitions (including default macro arities and
`unquote`-defined local macro/function heads), aliases, imports, `require`s,
loaded modules and same-source modules are classified lexically and in
declaration order. A same-name function and macro in separate modules are
distinguished by their defining module; a local or imported macro is opaque
before expansion. Lexical directives inside branches and clause bodies
(`if`/`unless` arms, `case`/`cond`/`fn` clauses, `with`/`try`/`receive` bodies)
are scoped to that branch/clause and do not leak into sibling or subsequent
code, matching the compiler. Every Boolean/decision operator (`if`, `unless`,
`and`, `or`, `&&`, `||`, including qualified `Kernel.*` and
alias-shadowed/non-Kernel targets) goes through the same resolution
boundary before any Kernel rewrite: local/imported macros leave their
arguments untouched and report unsupported/unknown evidence, local/imported
functions remain ordinary calls, and unresolved operators after excluding
Kernel fail closed as unknown. Generated hit calls and the strict Boolean
exception are emitted with direct module atoms so user aliases cannot capture
them.

Known limitation: macro expansion itself is not executed or inspected; code
generated by a macro is not inventoried. Detected unknown external macro calls
are reported explicitly instead of being speculatively rewritten. ADR 0004
explains why public compiler interfaces cannot safely replace the source-level
resolver. Nested lexical scope, atom import filters, generated AST guards,
opaque `use`/macro boundaries, quote options and executable unquote semantics
were verified and repaired in WP29/WP30 (see below). Other best-effort
hardening hypotheses remain tracked in the plan; unsupported or unknown
constructs stay fail-closed.

## Not runtime sites

`quote` bodies, module attributes (`@attr`), aliases, imports and `require`
are compile-time constructs and are intentionally not counted as executable
statements or decisions. Active `unquote`/`unquote_splicing` arguments inside a
runtime `quote` expression are the exception: they execute when the quoted AST
is built and supported cases are instrumented as executable source expressions.
Disabled unquotes are AST data; options such as `unquote: false` and
`bind_quoted` require further fidelity verification (WP30). Nested `quote`
bodies and compile-time/module-level quoted data are not runtime sites.
Generated instrumentation AST is never classified as a source site.

## Conservative resolution and scope fixes (WP27)

Following the accepted NO-GO decision in ADR 0004, the source-AST architecture
keeps its conservative resolution boundary with these verified fixes:

- branch/clause-local imports, aliases and requires no longer leak between
  `if`/`unless` arms, `case`/`cond`/`fn` clauses, `with`/`try`/`receive`
  bodies, or subsequent statements;
- local/imported/qualified shadowed Boolean operators and `if`/`unless` macros
  are resolved before any Kernel rewrite; unverifiable operator/macro calls
  stay untouched with explicit unsupported/unknown evidence and strict
  rejection, while supported local/imported function calls retain parity;
- `unquote`-defined local macro/function heads are indexed and classified
  like ordinary heads;
- runtime `unquote`/`unquote_splicing` expressions inside `quote` are
  instrumented without changing returned AST values or side-effect order;
- the regression suite is `test/hering/scope_operator_regression_test.exs`,
  which asserts baseline/instrumented semantic parity, exact supported
  inventory/hits, fail-closed unsupported evidence and strict-gate outcomes on
  both CI runtime pairs. The WP26 compiler-integration spike under
  `experiments/compiler_integration/` remains historical baseline evidence of
  the pre-WP27 counterexamples.

## Lexical scope, imports and opaque boundaries (WP29)

The lexical resolver and generated AST were hardened after reproduced
baseline-vs-instrumented differential failures:

- nested `defmodule`s inherit enclosing aliases, `require`s and imports, and
  leaving a nested module restores the enclosing scope so siblings retain
  their inherited directives;
- grouped `alias P.{A, B}`, `require P.{A, B}` and `import P.{A, B}`
  directives resolve each module; `only: :macros` / `only: :functions` are
  represented explicitly, and a later import of the same module replaces its
  earlier import specification (including `Kernel`), matching the compiler;
- generated instrumentation AST no longer relies on an import-dependent
  unqualified `in/2` guard: truthiness decisions match literal `false`/`nil`
  patterns and generated Boolean rewrites preserve returned values, evaluation
  order and single branch expansion under `import Kernel, except: [in: 2]` or
  a user macro named `in/2`;
- `use` directives and opaque macro calls mark the remaining lexical scope as
  uncertain. Subsequent calls are left untouched and reported as unsupported
  branch and condition evidence with reason substring `opaque expansion`;
  completeness becomes `unknown` and strict mode rejects the source. `use` is
  never expanded by the instrumenter;
- evidence: `test/hering/scope_operator_regression_test.exs` and
  `test/hering/protocol_nested_module_test.exs` assert baseline/instrumented
  parity, exact sites/hits, unsupported evidence and strict outcomes; focused
  tests and ordinary gates passed on Elixir 1.20.5/OTP 28.5 and Elixir
  1.18.4/OTP 27.3.4. Generic macro expansion and arbitrary compiler scope
  changes remain unmodeled; the ADR 0004 NO-GO stands.

## Quote options and executable unquotes (WP30)

Quote option and binding evaluation are handled separately from quoted body
traversal, with the effective unquote mode determined per quote level:

- `quote unquote: false` leaves quoted `unquote`/`unquote_splicing` calls as
  data with identical AST and no runtime decision sites; explicit
  `unquote: true` keeps active unquotes instrumented with exact hits;
- `bind_quoted` disables `unquote` by default and keeps the quoted body
  untouched, while binding value expressions are instrumented as runtime
  expressions, execute once in source order, and retain side effects and
  quoted AST parity; active `unquote_splicing` expressions are instrumented;
- nested quote data is left untouched; escaped nested quotes evaluated through
  an outer `unquote` use their own quote level options (including inner or
  outer `unquote: false`);
- unresolved quote options (for example options supplied through module
  attributes) leave the quote AST untouched and report unsupported
  branch/condition evidence with reason `quote options cannot be resolved` and
  `unknown` completeness; strict mode rejects them. Compile-time quotes with
  active unquotes or `bind_quoted` values (including module attributes) are
  likewise left untouched and reported unsupported with reason
  `compile-time quote evaluation`; static compile-time quote data stays clean;
- the instrumenter never executes user macros or expands quote options to
  inspect quotes, and no second compilation or broad quote rewrite occurs;
- evidence: `test/hering/scope_operator_regression_test.exs` and
  `test/hering/fidelity_test.exs` cover AST parity, side-effect ordering, exact
  hits/zero-hit outcomes, nested levels/escapes, unknown options and
  compile-time quotes. Focused tests and ordinary gates passed on both CI
  runtime pairs. Dynamic runtime quote options remain a compiler error and are
  not reinterpreted by the instrumenter.

## Publication ownership and crash-safe stale recovery (WP31)

Publication ownership uses a kernel-managed exclusive bind of a Linux abstract
Unix domain socket derived from the expanded project root path, held for the full
controller publication/cleanup lifetime by a dedicated lock-holder process. The
kernel bind is atomic and released automatically when the owner OS process
dies; no filesystem path is unlinked or renamed to claim ownership, so no
read-then-rename reclaim path can steal a newly acquired lock. The
`cover/.hering-publish.lock` directory is diagnostics only and is written or
removed only while the socket binding is held; stale or malformed metadata is
replaced after the next owner acquires the binding.

- Bounded probes on both CI runtime pairs verify exclusive bind, release, and
  cross-process release after owner kill. `mix test` regression coverage adds
  simultaneous separate-OS-process acquisition from stale metadata (exactly one
  owner, busy contenders touch nothing), owner OS death, malformed metadata and
  repeated release (a stale handle using the same run id cannot remove a later
  owner), independent project roots, and an old read-then-rename interleaving as
  a negative control.
- Orphan workers and surviving descendant processes cannot publish into a later
  run: only the controller validates and promotes its staged report for the
  matching run id; the watchdog and pre-finalization guard check controller PID
  and `/proc` start time, and stale stage cleanup runs at controller start and
  completion. Timeout/controller-crash tests assert no stale report and clean
  stage/lock state.
- Platform and filesystem assumptions: Linux abstract Unix domain sockets,
  same host and same network namespace; shared filesystems across hosts and
  symlinked project-path aliases are not coordinated. Unsupported platforms or
  socket failures fail visibly with no filesystem fallback. No external `flock`
  helper dependency is introduced.

## Context-aware instrumentation and explicit completeness (WP19)

`Instrumenter.instrument/3` and `inventory/2` now attach explicit per-metric
completeness evidence (`line`, `statement`, `function`, `branch`, `condition`)
derived from the traversal, not from a default guess. Instrumented local,
remote and imported macros leave their argument AST untouched and report the
call as unsupported; unknown external macro calls report both affected metrics
as `unknown` with position and reason. Piped and qualified `if`/`unless`
decisions (including alias-shadowed `Kernel`) are resolved in lexical context.
Module-level/compile-time branches and `quote` bodies are not runtime sites;
nested function definitions remain instrumented. `Session` and `MixAdapter`
pass this evidence into `Report.build/5`, so clean supported sources can be
reported `complete` per metric, while unsupported or unknown contexts remain
`incomplete`/`unknown` and fail the strict gate. Excluded/uninstrumented files
keep the affected metrics `unknown` rather than claiming complete coverage.

## Ecosystem benchmark observations (WP12)

The core ecosystem benchmark (`decimal`, `jason`, `plug`, `nimble_parsec`) on
Elixir 1.18.4/OTP 27.3.4 and 1.20.5/OTP 28.5 confirms these unsupported
categories empirically (guards, macro definitions, macro calls, `with`, `for`,
`try`, `receive`, default-argument expressions), each reported as an individual
`unsupported` entry with file/line/column/kind/reason. All four targets are
reported with completeness `unknown` because external macro-expansion
indicators (`use`/`import`/`require`, module hooks) remain un-inventoriable
before expansion. The benchmark also classifies the difference between OTP
`:cover` line hits and Hering line sites (decision-condition lines and
compile-time macro expansion) explicitly in
`docs/ECOSYSTEM_BENCHMARK.md`; those differences are not silently dropped or
reported as fully covered.

## Conservative changed-line coverage and diff authenticity (WP32)

Changed-line evaluation (`Hering.Diff.evaluate/2,3`) now fails closed on
unclassified executable changes instead of relying on hunk context or textual
prefixes:

- With `source_root`, report files are verified against target bytes and
  re-analysed with the Elixir parser/tokenizer. Every hunk's new-side lines are
  compared by line number and content against verified target bytes; wrong
  payloads or shifted line numbers produce `source_verification_failed`
  incomplete failures. The verified report snapshot identity is kept separate
  from diff authenticity: snapshot-only evaluation verifies the report identity
  but has no bytes to authenticate arbitrary supplied diff text.
- An added/modified line is treated as non-executable only when verified source
  metadata proves a real comment or blank line outside multiline literal tokens
  (a `#` line or blank line inside a heredoc/string is data, not a comment).
  Otherwise a non-direct line always yields `ambiguous_decision_span`
  incomplete; direct sites on a line also fail incomplete when an enclosing
  multiline expression/decision spans other report sites on other lines that
  are not mapped (e.g. direct statement site with unaccounted
  branch/condition evidence). Hunk context size (`--unified=0`, `3`, `20`) and
  `#`/`end` text alone cannot turn ambiguous changes green.
- Verified comment/blank-only additions remain `not_applicable`; direct
  complete mappings still pass; missing/unknown evidence fails. Pure renames
  and delete-only diffs remain `no_changed_lines`/`removed_file`, and explicit
  `out_of_scope_paths` skip coverage and diff-payload assessment.
- Exact end spans for every construct are not promised; a schema-v2 span
  migration is separate follow-up work.

## Build identity and build freshness (WP33)

`mix hering` and the Mix adapter now emit optional top-level `"build"` metadata
(schema version 1) alongside the unchanged source provenance/snapshot identity:
runtime versions, Hering version plus source-code digest, a safe canonical
`mix.lock` projection (`present`/`absent`/`unavailable` distinct; URLs/raw
entries/absolute paths excluded; path dependencies flagged untracked), and an
allowlisted compile-config digest (safe scalar/atom options only; unknown/path
values -> unavailable; no raw config/secrets). A canonical fingerprint binds
the context. `Report.build_identity/1` captures it, `Report.put_build/2`
attaches it, and `Report.verify_build/2` verifies it separately from source
freshness: legacy/missing -> `missing_build_identity`, unavailable/untracked
path deps -> `build_unavailable`, first deterministic field mismatch ->
`build_mismatch` (all fail closed; unavailable never equals equality).

Opt-in Gate policy `require_build_freshness: true` / CLI
`--require-build-freshness` requires verified `--source-root` with the current
Mix project at that root and reports provenance failures `build_missing`,
`build_unavailable`, `build_mismatch`; default Gate behavior and legacy reports
without `"build"` remain unchanged. `Merge.merge/1` preserves identical build
metadata, keeps legacy all-absent shards compatible, and rejects mixed or
mismatched build metadata with `{:build_mismatch, field}`. This is a bounded
fingerprint, not a reproducible-build proof: env vars, native toolchain,
runtime config, omitted git URL/options, path-dependency contents and other
compile-time external effects are untracked/excluded. Evidence:
`.hering/evidence/WP33.md`, `.hering/evidence/wp33/`; design:
[ADR 0005](adr/0005-build-identity-proposal.md).

## Runtime profiling and bounded repairs (WP34)

A repeatable local benchmark under `benchmarks/runtime/` measures
`Hering.Runtime`/`Registry` directly (no Mix/worker/ecosystem overhead):
one writer (100k hits), 20 writers × 1000 hits (exact 20,000), a long-lived
writer across 1000 unique runs, registry single-lifecycle/contention latency,
and suspended/killed in-flight writer finalization, recording throughput,
elapsed time, memory, process-dictionary entry counts, retained ETS tables and
raw/noise-aware summary measurements (5 trials, both runtime pairs; JSON under
`.hering/evidence/wp34/`).

Confirmed faults and minimal repairs:

- **Unbounded per-run PD growth:** a long-lived writer accumulated 1000
  `{Runtime, :tracked_writer, table}` process-dictionary entries across 1000
  unique runs (median delta 1000; process memory ~436–443 KB after). The cache
  is now a single bounded per-process entry holding only the latest run table;
  measured delta 1000 -> 1 on both runtime pairs, process memory ~48 KB, no
  retained ETS tables, exact counts preserved.
- **Global finalization blocking:** with a writer suspended/killed inside an
  admitted hit (in-flight writer count 1), old finalization waited ~24–26 ms
  inside the shared Registry GenServer; an unrelated `Runtime.start/2` during
  that wait was blocked for ~24–26 ms. Finalization now atomically claims
  (sets closing marker, monitors the claimant) in the GenServer, then waits
  and collects counts in the claiming caller, finishing/cleaning via a short
  GenServer call or monitor DOWN cleanup. Unrelated start latency during the
  same stuck wait dropped to ~16–19 µs; finalization still fails closed with
  `writers_not_quiesced`, preserves one winner/token reservation/invalidation/
  late-record rejection, and removes its claim/table if the claimant crashes.
- **Token reuse visibility:** explicit token reuse remains supported; a test
  demonstrates an old embedded token string can count into a newer run after
  the same token is reserved again, and a live process that never wrote is not
  listed as a known writer/quiescent. This is documented as admitted-hit
  evidence only; no token-generation/API change was made.

Baseline/after medians (5 trials, raw JSON retained; local noise caveat):
one-writer throughput ~1.49M -> ~1.52M hits/s (1.20.5) and ~1.49M -> ~1.52M
(1.18.4); 20-writer exact 20,000 counts and closed exact on all trials
(~2.36M -> ~2.48M hits/s on 1.20.5; ~1.31M -> ~1.54M on 1.18.4); retained ETS
tables 0 after cleanup; registry contention exact closes 20/20 with noisy
latencies (1.20.5 wall ~1.75M -> ~1.26M ns; 1.18.4 ~1.88M -> ~2.05M ns; no
regression claim beyond no failures). No performance threshold is enforced;
full ecosystem benchmarks remain separate. Focused runtime tests (23 passing)
include non-blocking finalization, crashed-waiter cleanup, PD bound, token
reuse and existing concurrency/late-record controls. Runner:
`benchmarks/runtime/README.md`; evidence: `.hering/evidence/WP34.md`.

## Module-path consolidation and nested __MODULE__ fix (WP35)

`Hering.Instrumentation.ModulePath` is now the single internal resolver for
annotated source module paths/definitions shared by
`Hering.Instrumentation.Context` (scope/index) and `Hering.Instrumenter`
(report module list/ordered collection). It owns:
`definition/2` (relative nested modules, absolute `Elixir.` aliases,
`__MODULE__` segments, annotated literal/block wrappers, plain atoms),
`resolve/3` (alias-aware reference resolution), `module_names/1` (ordered
defmodule/defprotocol/defimpl collection, quoted AST skipped), `impl_types/1`
and the shared wrapper-unwrap helpers. The duplicated private
`collect_modules/alias_to_module` and `definition_name/relative_definition`
implementations were removed.

This fixes a reproduced crash on nested definitions such as
`defmodule __MODULE__.Child` inside an enclosing module: previously
`Context.initial/2` omitted the child and `Instrumenter.instrument/3` raised
`FunctionClauseError` in `:elixir_aliases.do_concat/2`; now the child resolves
to `Enclosing.Child`, indexes in context and instruments with baseline parity
and exact branch/condition hits. Existing public APIs, canonical schema,
deterministic site IDs, inventories and hit counts remain unchanged (same
working forms produce identical fixture inventories; verified across existing
source/regression suites and an inventory-hash comparison on 32 unchanged
repository sources). Design/evidence: `.hering/evidence/wp35/proposal.md`,
`.hering/evidence/WP35.md`.

WP38 overlap: `defimpl` lexical traversal scope, concrete implementation
identity alignment with compiler names, local macro classification and
sibling implementation isolation remain WP38 investigation/repair work; WP35
only centralizes existing module-name resolution/collection. WP38 must reuse
`ModulePath` instead of adding a second resolver.

## In-process adapter stale-report boundary (WP39)

`MixAdapter.instrument_project/1` (and therefore `MixAdapter.start/2`) removes
the selected final report at `output/hering.json` (`:output` defaults to
`"cover"`) before instrumentation, using the same path resolution as
`finish_project/2`. Adapter-entry failures and failed finalization cannot leave
a previous report at that destination; unrelated destinations are untouched.
If removal fails the adapter fails visibly instead of proceeding. This is an
in-process adapter boundary only: Mix compilation failures before adapter entry
and standalone worker behavior are unchanged; the adapter does not claim
control over pre-entry compilation or concurrent same-module runs.

## Independent regression and release evidence (WP22)

Release evidence is independently auditable from the exact commit and runtime:
ordinary gates run on both CI matrix pairs (`1.18.4/OTP 27.3.4` and
`1.20.5/OTP 28.5`), and CI records the commit, Elixir/OTP/ERTS and Python
versions in `release-trace.txt` alongside the validated Hering report artifact.
`test/integration/release_evidence_test.exs` contains independent regression
fixtures and negative controls:

- a hand-authored branch/condition expectation catches a report whose
  inventory silently drops a branch site even after its summary is re-derived;
- a fresh complete supported fixture passes strict completeness/gate checks,
  while an `unknown` completeness report is rejected as `unknown_completeness`;
- a tail-call degradation detector separates a baseline tail-recursive loop
  from a deliberately post-call-wrapped non-tail-control implementation;
- a barrier-started 20-way same-token race accepts exactly one winner, and a
  non-atomic control with two winners fails the same gate;
- a failed worker compilation with a pre-existing stale report publishes
  nothing and removes the stale artifact;
- a stale source edit fails `Report.verify_sources/2` and the strict gate with
  `source_hash_mismatch`.

The owner-controlled oracle (`harness/check.py`,
`harness/fixtures/decisions.json`) is unchanged; additions only extend local
independent controls. Full pinned core benchmark evidence, when run for
WP12/WP22/release verification, lives under `.hering/evidence/WP22/` and is
traceable to the exact commit/runtime in `docs/ECOSYSTEM_BENCHMARK.md`;
ordinary per-WP acceptance does not run the external benchmark. No release or
publish action is self-approved by the implementer: independent review remains
required.

## Open best-effort hardening work

[WP29-WP35](superpowers/plans/2026-12-30-hering-best-effort-hardening.md)
register additional regression hypotheses and bounded remedies; WP29–WP35 are
implemented above (lexical scope/imports, quote options, race-safe publication
ownership, conservative diff mapping, bounded build identity, runtime profiling
and bounded PD/finalization repairs, shared module-path resolution), while
later targeted validation items (WP36–WP39) remain open. Build freshness remains opt-in and is a bounded fingerprint, not a
reproducible-build proof. These items do not supersede the compiler NO-GO or
weaken existing strict gates. New findings require reproduction before being
treated as confirmed.

## Compilation lifecycle and worker isolation (WP17/WP18)

Standalone `mix hering` never instruments in the caller VM. The Mix task is a
controller that starts one disposable BEAM worker with `MIX_ENV=test` and an
isolated copy of the test build; the worker owns instrumentation and test
execution, and the report is published atomically (`cover/hering.json`) only
after normal worker completion and independent report validation. Stale
reports are removed before each run; timeout (`HERING_WORKER_TIMEOUT_MS`,
default 900000 ms, exit 124), worker crash and compile/instrumentation failure
publish nothing.

Inside the worker, project sources are instrumented in memory and compiled
once through the Mix compiler's normal dependency scheduling. A temporary
compile mirror contains one wrapper per project source; each wrapper calls
`Code.compile_quoted/2` on the original instrumented AST with the original
absolute source path, and the worker project's `elixirc_paths` point to that
mirror for the single `mix compile` pass. This preserves baseline semantics for
reverse-alphabetical macro/struct/`@before_compile` hook/protocol
dependencies, multiple modules per file, custom `elixirc_paths`, compile-time
side-effect counts (compiled once per build, not twice), source paths
(`__ENV__.file`/`__DIR__`) and protocol implementations. Report source hashes
and paths always come from the original source bytes; dependency sources under
`deps/` are excluded. `Hering.Runtime` is excluded from instrumentation and
compiled uninstrumented so injected calls are valid. Clean repeated builds
yield the same source inventory.

Backend-specific line completeness: the isolated reference line metric is
`complete` only when reference evidence validates and every report manifest
file/module is accounted for by the reference module mapping (plus matching
source manifest and normal isolated run completion). Missing/unverifiable
accounting fails closed with no report. Hering AST `unsupported`/`excluded`
entries and live Hering writers affect only statement/function/branch/
condition (and legacy statement-derived line); they do not downgrade the
already finalized reference line metric. The in-process adapter/session keep
legacy all-metric active-writer downgrade and statement-derived line
completeness.

Lifecycle combinations without a supported compiler integration are rejected
conservatively (no approximation): umbrella projects, non-standard
`:compilers`, and custom `:parser_options` in `elixirc_options` fail
instrumentation with an `unsupported_lifecycle` error and no report is
published. `mix test --cover` with `Hering.MixAdapter` and the in-process
`Hering.Session` fixture APIs remain compatibility/single-fixture interfaces;
they do not provide VM-level isolation for concurrent same-module runs.


## Separate isolated :cover line reference (WP40.3, owner-approved)

For the zero-argument standalone worker path (`mix hering`, including passed
ExUnit options), the line metric is measured by a second isolated BEAM run of
the unmodified project using the original built-in Mix `:cover` tool
(`mix test --cover --export-coverage ...`). The Hering worker executes the same
test selection/options with the same explicit seed in its own isolated build,
and its statement/function/branch/condition inventories and hits are unchanged.
A combined report is published only if the baseline and worker test result sets
(test identities and outcomes) are identical and the canonical source manifest
is unchanged across both runs; differing results or a persistent source
modification fail the run with no report. Each isolated process's actual
completion exit status must also match its completed suite result (0 for an
all-pass suite, the configured ExUnit failure status for failed/invalid tests,
or the warnings-as-errors adjustment when requested); abnormal termination after
artifact creation publishes no report. The reference run records its source
manifest before and after its test execution, the worker compares its own
manifest with that reference manifest, and the controller rechecks the staged
worker report against the reference manifest and current project sources before
publication. This binds the two measurements to the same behavior; it keeps the
existing supported Elixir source scope and build-freshness limitations and is
not a reproducible-build or atomic-build claim. Exported coverdata is analyzed through OTP `:cover` line
counts and mapped to project-relative files; mapping errors or malformed cover
data fail closed. Line sites are scoped to the report's Elixir source manifest;
`:cover`-measured Erlang (`src/*.erl`) or external modules outside that
manifest are not added to the canonical report. Provenance records `line_backend = "otp_cover_separate_run"`
and `line_origin = "isolated_mix_test_cover_reference"`. The in-process
`Hering.MixAdapter`/fixture session keep legacy statement-derived line
semantics and the original identity; they are not claimed to have separate-run
line parity and cannot merge with separate-run reports. Runtime cost includes
both isolated test runs; measure it with the existing ecosystem benchmark
(`duration_seconds` for the `hering` mode versus `baseline`/`native`).
