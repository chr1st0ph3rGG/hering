<p align="center">
  <img src="assets/hering-logo.png" alt="Hering logo: a red herring wrapped in a burgundy and cream carpet" width="520" />
</p>

<h1 align="center">Hering</h1>
<p align="center"><strong>Coverage without red herrings.</strong></p>
<p align="center">Independent source-level coverage for Elixir, built for humans and autonomous coding agents.</p>

[![CI](https://github.com/chr1st0ph3rGG/hering/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/chr1st0ph3rGG/hering/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

Hering runs your existing ExUnit tests and measures **which supported source
statements, function clauses, decision outcomes and Boolean predicates were
actually exercised**. It records exact hit counts and zero-hit sites in a
machine-readable report, rather than deriving everything from line coverage.

**Status:** experimental, pre-release Elixir coverage engine. Useful today for
local coverage analysis and test improvement on supported code. Strict CI gates
are implemented, but many real Elixir projects contain constructs for which
Hering cannot establish complete coverage. It is not a drop-in replacement for
every Mix or ExCoveralls setup.

[Comparison](#hering-vs-existing-elixir-coverage-tools) · [Quick start](#quick-start) · [Example](#example-find-a-decision-that-your-tests-missed) · [Language support](#actual-language-support-and-boundaries) · [CI gates](#coverage-gates-and-ci) · [Performance](#real-world-compatibility-and-performance)

## Hering vs. existing Elixir coverage tools

The comparison is for the default Mix coverage tool (Elixir 1.20), ExCoveralls
0.18.5 and Hering's current development implementation. It compares built-in
capabilities, not what could be built around a tool with custom scripts.

| Capability | Mix `test --cover` (OTP `:cover`) | ExCoveralls | Hering |
| --- | --- | --- | --- |
| Line coverage | Yes | Yes | Yes, derived from supported statements |
| Independent statement coverage | No | No | Yes, supported expressions |
| Independent function-clause entry coverage | Not in default Mix report¹ | Not a separate metric | Yes, including private clauses |
| Branch outcome coverage | No separate metric | No separate metric | Yes, supported decisions |
| Evaluated condition true/false coverage | No | No | Yes, supported predicates |
| Distinguish multiple decisions on the same line | No | No | Yes, source line and column |
| Short-circuit evaluated/skipped outcomes | No separate metric | No separate metric | Yes, supported Boolean operators |
| MC/DC or path coverage | No | No | No |
| Report per-line hits | Yes | Yes | Yes |
| Zero-hit inventory with separate source-site IDs | Line-oriented | Line-oriented | Yes, all five supported metrics |
| Built-in threshold checks | Line coverage | Line coverage | Five separate metrics, with completeness and freshness checks |
| Explicit per-metric incomplete/unknown evidence | No equivalent in default report | No documented equivalent | Yes |
| Gate verifies original source hashes and recorded scope | No equivalent built in | No documented equivalent | Yes |
| Changed-line gate | No built-in gate | No documented local gate equivalent | Library API; conservative and limited for multiline decisions |
| Combine test partitions/shards | Yes, `mix test.coverage` | Supported workflows | Yes, library API; identical source/inventory required |
| HTML report | Yes | Yes | No |
| JSON report | Not built in | Yes | Yes, canonical report |
| LCOV / Cobertura | Not built in | Yes, LCOV experimental | Yes, via library APIs² |
| Coveralls.io upload | No built-in integration | Yes | No |
| Umbrella projects | Yes, documented | Yes, documented | No, standalone lifecycle rejects them |
| General macro/DSL expansion coverage | Limited to executable lines | Same underlying limitation | Not supported; may make metrics incomplete/unknown |
| Measurement mechanism | OTP `:cover` | OTP `:cover` | Independent source AST instrumentation |

¹ OTP's underlying `:cover` API also exposes function and clause call counts
and line-based analysis grouped by function/clause. The default Mix report
does not expose Hering's separate source-level function-clause entry metric.
² Hering's LCOV and Cobertura exports are lossy projections: independent
statement/condition metrics and completeness evidence are not preserved.

Upstream references: [Mix test coverage](https://mix.hexdocs.pm/1.20.5/Mix.Tasks.Test.html#module-coverage),
[Mix coverage and partitions](https://mix.hexdocs.pm/Mix.Tasks.Test.Coverage.html),
[OTP cover](https://www.erlang.org/doc/apps/tools/cover.html),
[ExCoveralls 0.18.5](https://excoveralls.hexdocs.pm/readme.html).
Hering details: [support matrix](docs/SUPPORT.md) and
[agent integration](docs/AGENT_INTEGRATION.md).

**Choose the tool for the job:** Mix is the simplest option for ordinary line
coverage. ExCoveralls adds polished line-coverage reporting and service
integrations. Hering adds finer source-level evidence for decisions and
predicates, but has more language/lifecycle limitations, additional runtime
cost and no built-in HTML viewer. You can use Hering alongside native coverage
or ExCoveralls in separate test runs.

## Quick start

Requirements: a standard, non-umbrella Mix project on Linux, Elixir 1.18 or
newer and OTP 27 or newer. Tested pairs: Elixir 1.18.4 / OTP 27.3.4 and Elixir
1.20.5 / OTP 28.5. Other combinations and operating systems are not established
as supported.

Hering is currently available from Git; do not assume there is a released Hex
package. Add the dependency to your existing `deps/0` in `mix.exs`:

```elixir
{:hering,
 git: "https://github.com/chr1st0ph3rGG/hering.git",
 ref: "65fc7368e837e70720df4fdc5fcd9e0fb8baf5e0",
 only: :test,
 runtime: false}
```

This example pins the development revision containing the conservative
instrumentation fixes. You can use `branch: "main"` instead of `ref:` to follow
development. Keep your other dependencies.

From the root of your project:

```sh
MIX_ENV=test mix deps.get
MIX_ENV=test mix compile
MIX_ENV=test mix hering
```

That's it. The standalone command runs the existing ExUnit suite in an
isolated BEAM worker and writes **`cover/hering.json`**. You do not need to
change your application source code or configure ExUnit.

To focus on a failing or under-tested part of the project:

```sh
MIX_ENV=test mix hering test/my_module_test.exs
MIX_ENV=test mix hering test/my_module_test.exs:42
MIX_ENV=test mix hering --only integration
```

ExUnit filters limit the tests that execute, not the source inventory:
unexercised project source sites remain in the report with zero hits.
Run the whole suite for a whole-project coverage baseline. Each run replaces
the default report, not appends to it.

Optionally inspect the report with [jq](https://jqlang.org/) (not a Hering
dependency):

```sh
jq '{summary, completeness, unsupported: (.unsupported | length), excluded: (.excluded | length)}' cover/hering.json
jq '.sites[] | select(.hits == 0) | {file,line,column,kind,outcome}' cover/hering.json
```

You can also open the JSON directly or use the Elixir APIs below. Hering does
not currently generate an HTML coverage page.

## Example: find a decision that your tests missed

Add a small function to a Mix project:

```elixir
# lib/decision_demo.ex
defmodule DecisionDemo do
  def classify(flag), do: if(flag, do: :accepted, else: :rejected)
end
```

```elixir
# test/decision_demo_test.exs
defmodule DecisionDemoTest do
  use ExUnit.Case, async: true

  test "accepts true" do
    assert DecisionDemo.classify(true) == :accepted
  end
end
```

This assumes the usual `test/test_helper.exs` with `ExUnit.start()`.

```sh
MIX_ENV=test mix hering test/decision_demo_test.exs
jq '.sites[] | select(.file == "lib/decision_demo.ex" and (.kind == "branch" or .kind == "condition")) | {kind,outcome,hits}' cover/hering.json
```

Expected decision-specific evidence (illustrative, not a captured CLI
transcript or the entire project summary):

| Metric | Outcome | Hits |
| --- | --- | ---: |
| Branch | then | 1 |
| Branch | else | 0 |
| Condition | true | 1 |
| Condition | false | 0 |

The decision's source line can be covered while half of its branch and
condition outcomes remain untested. Both zero-hit sites already exist in the
inventory. Add the missing test:

```elixir
test "rejects false" do
  assert DecisionDemo.classify(false) == :rejected
end
```

Rerun the same coverage command. Both outcomes of this decision should
now be exercised. Other files and decisions in your project may still have
uncovered or unsupported sites.

## What the five metrics mean

| Metric | What is counted |
| --- | --- |
| Line | A source line containing supported statements; covered when any of those statements executes. Not necessarily identical to OTP line coverage. |
| Statement | Entry into a supported executable expression in a sequential body, including entry before a later exception. |
| Function | Entry into a supported function clause (`def` or `defp`), not merely one count per function name. |
| Branch | Distinct outcomes of supported decisions: `if`/`unless` arms, selected `case`/`cond` clauses, evaluated/skipped right operand of Boolean operators. |
| Condition | True/false or truthy/falsy outcome of a supported evaluated predicate. A skipped operand records neither outcome. |

For a decision such as `a and b`, Hering can distinguish whether the right
operand was reached from which truth values actually occurred. Counting an
evaluated right operand as false just because the left operand prevented
evaluation would be incorrect.

Each measured site has a deterministic ID, original source file, line, column,
metric, optional outcome and integer hits. Zero-hit sites are included even
when a function or module is never exercised. The percentage is
`covered sites / eligible supported sites`; if no eligible sites exist, the
percentage is `null`, not 100%.

## Read the report before trusting the percentage

The canonical JSON report contains:

| Field | Meaning |
| --- | --- |
| `files` | Original project source paths and SHA-256 hashes |
| `sites` | Source-site inventory and exact hit counts (including zeros) |
| `summary` | Covered/total counts and percentages for each metric |
| `unsupported` | Identified constructs Hering cannot measure safely, including source position and reason |
| `excluded` | Explicitly excluded locations and reasons |
| `completeness` | Evidence status for each of the five metrics |
| `provenance` | Source manifest, instrumentation identity, scope and snapshot identity for freshness checks |

For each metric, `complete` means the current instrumenter has accounted for
the declared scope; `incomplete` means a known measurement gap;
`unknown` means completeness cannot be established. A percentage is still
useful as a supported-site diagnostic when evidence is incomplete or unknown,
but **100% of supported sites is not necessarily 100% of your code**.

`mix hering` can succeed and produce diagnostic coverage even if some metrics
are incomplete. Test success, coverage measurement success and a strict
coverage policy pass are three different things.

Print measurement gaps separately from zero-hit sites:

```sh
jq '.completeness' cover/hering.json
jq '.unsupported[] | {file,line,column,kind,reason}' cover/hering.json
jq '.excluded[]' cover/hering.json
```

An unsupported predicate is not an untested predicate. Adding more tests does
not by itself make an unsupported construct measurable.

## Actual language support and boundaries

| Elixir construct | What Hering measures | What is missing or limited |
| --- | --- | --- |
| `def`, `defp`, multi-clause functions | Clause entry, statements, lines | Guard condition evaluation is not measured |
| `if`, `unless` (including supported pipes/qualified Kernel calls) | Both arms, atomic conditions, supported body sites | Shadowed/unknown macros are left untouched |
| `case` | Selected clause per arrow and body sites | Guard conditions and individual pattern failures are not measured |
| `cond` | Selected clause and supported atomic tests | Arbitrary macro-expanded predicates are not guaranteed |
| `and`, `or`, `&&`, `\|\|` | Evaluated/skipped RHS, supported operand outcomes | Tail-position RHS condition may be unsupported to preserve tail calls |
| `with` | Body/else statements and nested supported decisions | Match success/failure paths |
| `try` / `rescue` / `catch` / `after` | Supported bodies and nested decisions | Exception/clause-selection branches |
| `receive` | Supported bodies and nested decisions | Clause-selection coverage |
| `for` comprehensions | Not reliably measured inside comprehension | Generators, filters and body decisions |
| `defmacro`, `defmacrop`, `use`, arbitrary macro calls/DSLs | Conservative recognition of opaque calls; reported limitations | Macro expansion and generated source inventory |
| `quote` / `unquote` | Runtime unquote/unquote_splicing expressions within a runtime quote | Quoted code itself is data, not a runtime test site |
| Module-level/compile-time code | Nested supported function bodies | Compile-time decision coverage |
| Default arguments | Supported literal defaults/function bodies | Compound default expressions |
| Protocol implementations and nested modules | Supported function bodies and contained decisions | Macro-generated code still subject to the same boundaries |

See the [detailed support matrix](docs/SUPPORT.md) for precise cases, metric
completeness behavior and regression evidence. Hering resolves supported
operators conservatively before rewriting. The compiler-assisted alternative
was investigated and rejected for now; see [ADR 0004](docs/adr/0004-compiler-assisted-instrumentation.md).
Dynamic and generated macro semantics are a fundamental boundary of the
current pre-expansion source instrumentation approach. A detected unknown
context should fail closed; an undetected construct can still be a defect.

**Project and execution limits:**

- Scope is the current project's `.ex` files in configured
  `elixirc_paths` (normally `lib/`), not dependencies under `deps/` or
  arbitrary runtime scripts and test files.
- Umbrellas, non-standard compiler lists and custom compiler parser options
  are rejected by the isolated lifecycle rather than silently approximated.
- Standalone mode compiles instrumented sources in a temporary build with the
  normal Mix dependency scheduling. Original project sources and the normal
  build artifacts are not rewritten by the coverage worker.
- Each project has one default publication target. Avoid overlapping runs in
  the same checkout; the controller rejects a detected busy target with exit
  75. Separate project directories can run independently.
- Worker timeout defaults to 900000 ms (15 minutes). Set
  `HERING_WORKER_TIMEOUT_MS=1200000` for a 20-minute limit, for example.
  Timeout exits 124. Worker crash or compilation/instrumentation failure does
  not publish a new report. Normal failing tests can still publish a report,
  but preserve their nonzero exit status.
- Join tasks/processes participating in the measured run before finalization.
  Known live writers can make all metrics incomplete even when tests pass;
  hits after the finalization boundary are not admitted.
- No MC/DC, independent path coverage, mutation testing, automatic test
  generation, Erlang/Gleam instrumenter, built-in HTML dashboard or hosted
  coverage service integration today.
- Reports and gates are structural test evidence, not proof of correct
  assertions or test adequacy. Validation and source provenance do not prove
  an honest execution or guarantee that arbitrary macro expansion was measured.

## Coverage gates and CI

After running `mix hering` successfully, evaluate a fresh report:

```sh
MIX_ENV=test mix hering.gate \
  --report cover/hering.json --source-root "$PWD" \
  --min-line 90 --min-statement 90 --min-function 90 \
  --min-branch 85 --min-condition 85 \
  --json cover/gate.json
```

These are example project policies, not guaranteed achievable targets.
The CLI checks **all five metrics**, each defaulting to 95 if omitted.
`--source-root DIR` (or `--snapshot ID`) is required. The source manifest and
hashes must match the measured tree. Threshold comparisons use exact count
ratios, not rounded percentages.

| Gate exit code | Meaning |
| --- | --- |
| 0 | All required coverage, completeness and freshness checks passed |
| 3 | Policy failed: below threshold, unsupported/incomplete/unknown metric, zero denominator without permission, or stale/unverifiable source |
| 1 | Usage, invalid report/JSON or infrastructure error |

`--allow-zero` permits zero denominators but does not permit incomplete
coverage. `--no-strict-unsupported` only relaxes non-required metrics; because
the current CLI requires all five, it is not a bypass for unsupported
constructs. See the library policy below for a more targeted gate.

For CI, run test coverage and the gate as separate steps, or join commands with
`&&`. Check their exit codes, archive the fresh JSON artifacts, and do not
treat an existing file as proof that the latest run succeeded.

**Practical adoption:** start by collecting the report and examining
`completeness`. Many macro-heavy projects cannot pass the full strict gate
today. Use native line coverage if you need a conventional line gate; use Hering
to improve tests at the supported decision sites. A targeted Hering library
gate is appropriate only where the chosen metrics have complete evidence.

## Additional capabilities (Elixir library APIs)

The public library APIs below are implemented; they are not extra Mix
commands. Start a test-environment shell from the project root after a
coverage run:

```sh
MIX_ENV=test iex -S mix
```

```elixir
report = "cover/hering.json" |> File.read!() |> JSON.decode!()
report = Hering.Report.validate!(report)

# Exact uncovered sites, including outcome identity
Hering.Diagnostics.uncovered(report)
Hering.Diagnostics.uncovered_json(report)

# Verify the current source tree
Hering.Report.verify_sources(report, File.cwd!())

# Require only specific metrics, rather than all five
Hering.Gate.evaluate(report, %{
  thresholds: %{"branch" => 85},
  required: ["branch"],
  strict_unsupported: false,
  source_root: File.cwd!(),
  require_freshness: true
})
```

The targeted gate still rejects incomplete/unknown branch coverage.
Unrequired metrics are not a claim of measured completeness.

### Changed-line coverage

Save a unified diff whose target matches the report's source tree (here,
tracked working-tree changes relative to HEAD):

```sh
git diff HEAD -- > cover/changes.diff
```

```elixir
diff = File.read!("cover/changes.diff")
result = Hering.Diff.evaluate(report, diff, source_root: File.cwd!())
result["status"]
result["uncovered"]
result["failures"]
```

Untracked files are not included by that Git command. Include the relevant
changes in the diff and use a report from the same target tree. The API
requires 100% of eligible changed sites, not a configurable patch percentage.
It returns `passed`, `failed`, `incomplete` or `not_applicable`. Only measured
`passed` (or explicitly accepted `not_applicable`) should permit a change.
It conservatively rejects missing source files, unsupported locations in
touched files, incomplete/unknown report evidence and ambiguous multiline
mappings. Test/script `.exs` changes also count as in-scope by default even if
not instrumented; use `out_of_scope_paths:` only to declare intentional exact
path exclusions. Full source end spans are not available; multiline mapping
uses a hunk-relative heuristic and can miss the association if the hunk lacks
the decision start. Do not treat this as guaranteed diff-context-independent
coverage.

### Merge test shards

Run test subsets in separate invocations and preserve each report before the
next run overwrites it (or use separate project checkouts):

```elixir
reports =
  Enum.map(["cover/shard-a.json", "cover/shard-b.json"], fn path ->
    path |> File.read!() |> JSON.decode!()
  end)

{:ok, merged} = Hering.Merge.merge(reports)
File.write!("cover/merged.json", JSON.encode!(merged) <> "\n")
```

Merging adds raw hits by stable site ID and recomputes percentages; it does not
average coverage percentages or promote incomplete evidence to complete.
Shards must agree on source files, hashes, inventories, unsupported/excluded
metadata and provenance. Do not merge unrelated builds.

### Export for existing CI viewers

```elixir
File.write!("cover/lcov.info", Hering.Export.Lcov.render(report))
File.write!("cover/cobertura.xml", Hering.Export.Cobertura.render(report))
```

These compatibility formats omit independent statement and condition coverage
and do not carry the full completeness contract. Function names are synthetic
source-location labels. Keep the canonical JSON for strict gates and agent
diagnostics.

### Alternative Mix adapter

Add the following to the keyword list in `project/0` in `mix.exs`:

```elixir
test_coverage: [tool: Hering.MixAdapter]
```

Then run:

```sh
mix test --cover
```

This uses the same instrumenter and JSON report, but runs inside the existing
VM. Prefer standalone `MIX_ENV=test mix hering` for isolated execution.
Do not pass `--cover` to `mix hering` itself. You must still invoke
`mix hering.gate` separately to enforce a Hering coverage policy.

## Real-world compatibility and performance

The pinned core benchmark completed on both tested runtime pairs with equal
baseline/native/Hering upstream test outcomes for four projects, using three
repetitions per mode. Historical measurements on Elixir 1.20.5 / OTP 28.5
(median wall time, single 2-vCPU Linux container):

| Project | Normal tests | Mix native coverage | Hering | Hering / normal |
| --- | ---: | ---: | ---: | ---: |
| Decimal | 3.11 s | 3.46 s | 13.53 s | 4.35x |
| Jason | 1.00 s | 2.36 s | 3.66 s | 3.65x |
| NimbleParsec | 2.06 s | 1.96 s | 2.61 s | 1.27x |
| Plug | 2.86 s | 4.16 s | 11.48 s | 4.02x |

All four projects had unsupported/unknown coverage evidence, not complete
strict-gate evidence. Plug additionally had known active writers at
finalization. Timings include worker and compilation overhead, not just
counter operations. They are historical observations from commit
[`05699df`](https://github.com/chr1st0ph3rGG/hering/commit/05699dffce93c58060daa4da6adeff88e56f0b52),
not timings of the current commit or performance guarantees.
The extended Phoenix/Ecto/Broadway corpus has not been measured in that
benchmark. See [full benchmark results](docs/ECOSYSTEM_BENCHMARK_RESULTS.md)
for both runtime pairs, native/Hering line differences and limitations.

## Documentation and development

- [Support matrix](docs/SUPPORT.md): language constructs and runtime boundaries.
- [Agent integration](docs/AGENT_INTEGRATION.md): report schema, library APIs,
  CI policy, exit codes and lifecycle details.
- [Measurement contract](docs/SPEC.md): exact metric definitions and scope.
- [Architecture decision](docs/adr/0001-instrumentation.md) and
  [compiler-integration decision](docs/adr/0004-compiler-assisted-instrumentation.md).
- [MC/DC feasibility](docs/adr/0002-mcdc.md) and
  [Erlang/Gleam feasibility](docs/adr/0003-erlang-gleam.md): research only.

For contributors, follow [AGENTS.md](AGENTS.md) and the
[work-package register](harness/work-packages.json). Ordinary verification:

```sh
mix format --check-formatted
mix compile --warnings-as-errors
mix test
python3 harness/check.py --self-test
python3 harness/check.py --verify
mix hering
```

The independent acceptance oracle and CI run on both supported runtime pairs.
External ecosystem benchmarks are opt-in, not ordinary per-change gates.

## Why the name and the carpet?

<details>
<summary>The story behind the name and logo</summary>

Hering is a deliberate homage to [Istanbul](https://istanbul.js.org/), the JavaScript coverage tool. Istanbul helped establish the familiar combination of statement, branch, function and line coverage in the JavaScript ecosystem. Its original [README explains the name](https://github.com/gotwarlost/istanbul#why-the-funky-name): it combines code coverage, the area covered by a carpet and Turkey's carpet-making tradition. For an Elixir coverage tool, a different textile city felt fitting. While looking for one, the project's creator misread **Herning** as **Hering**. The missing letter turned out to be the perfect pun, so the mistake stuck.

There are three layers to Hering's own name.

**Hering** is German for herring. In English, a [red herring](https://dictionary.cambridge.org/dictionary/english/red-herring) is a misleading clue or distraction. A high line-coverage percentage can be exactly that when it is mistaken for evidence of exercised decisions.

**Herning** (with an extra *n*) is a city in central Jutland, Denmark, with a long textile history. The surrounding region produced knitted wool goods from the late sixteenth century, initially through household production, and later developed a major textile industry. Herning's textile district is recognized as one of Denmark's national industrial heritage sites.

There is a particularly fitting carpet connection: **Ege Carpets** was founded in Herning by Mads Eg Damgaard in 1938, initially working with two looms. In 1953 the company decided to concentrate entirely on carpets. The city's textile heritage is still documented at [Tekstilmuseet](https://museummidtjylland.dk/tekstilmuseet/), housed in the former Herning Klædefabrik.

The resemblance between the place name and the fish is a wordplay, not an etymological connection. The historical place name, recorded around 1325, refers to a projecting hill.

Put those ideas together and you get the logo: a red herring wrapped in a carpet. The carpet is a nod to Herning and to coverage itself. The fish is a reminder not to sweep missing evidence under the rug.

**Coverage without red herrings.**

Historical sources: [Danish Agency for Culture and Palaces: textile industry in Herning](https://slks.dk/omraader/kulturarv/bevaringsvaerdige-bygninger-og-miljoeer/bevaringstemaer/industrikultur/industrihistoriens-danmarkskort/tekstilindustri-i-herning), [national industrial heritage: textile city Herning](https://slks.dk/omraader/kulturarv/bevaringsvaerdige-bygninger-og-miljoeer/bevaringstemaer/industrikultur/24-tekstilbyen-herning), [Ege Carpets history](https://www.egecarpets.com/en-dk/about-ege/history), [Herning Municipality: museums](https://www.herning.dk/borger/kultur-og-fritid/kultur/museer), [Trap Danmark: Herning](https://trap.lex.dk/Herning).

</details>

## License

[MIT](LICENSE).
