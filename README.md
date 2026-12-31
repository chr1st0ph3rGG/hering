<p align="center">
  <img src="assets/hering-logo.png" alt="Hering logo: a red herring wrapped in a burgundy and cream carpet" width="520" />
</p>

<h1 align="center">Hering</h1>
<p align="center"><strong>Coverage with less red herrings.</strong></p>
<p align="center">Independent source-level coverage for Elixir, built for humans and autonomous coding agents.</p>

<p align="center">
  <a href="https://github.com/chr1st0ph3rGG/hering/actions/workflows/ci.yml"><img alt="CI" src="https://img.shields.io/github/actions/workflow/status/chr1st0ph3rGG/hering/ci.yml?branch=main&amp;label=CI&amp;logo=github&amp;style=flat-square" /></a>
  <a href="https://github.com/chr1st0ph3rGG/hering/actions/workflows/code-quality.yml"><img alt="Code quality" src="https://img.shields.io/github/actions/workflow/status/chr1st0ph3rGG/hering/code-quality.yml?branch=main&amp;label=Code%20quality&amp;style=flat-square" /></a>
  <a href="https://github.com/chr1st0ph3rGG/hering/actions/workflows/dialyzer.yml"><img alt="Dialyzer" src="https://img.shields.io/github/actions/workflow/status/chr1st0ph3rGG/hering/dialyzer.yml?branch=main&amp;label=Dialyzer&amp;style=flat-square" /></a>
  <a href="https://github.com/chr1st0ph3rGG/hering/actions/workflows/codeql.yml"><img alt="CodeQL" src="https://img.shields.io/github/actions/workflow/status/chr1st0ph3rGG/hering/codeql.yml?branch=main&amp;label=CodeQL&amp;style=flat-square" /></a>
  <a href="LICENSE"><img alt="License: MIT" src="https://img.shields.io/badge/license-MIT-blue?label=License&amp;style=flat-square" /></a>
</p>
<p align="center">
  <a href="https://chr1st0ph3rgg.github.io/hering/main/1.20-28/"><img alt="Line coverage of supported sites; open report for evidence status" src="https://img.shields.io/endpoint?url=https%3A%2F%2Fchr1st0ph3rgg.github.io%2Fhering%2Fmain%2F1.20-28%2Fbadges%2Fline.json&amp;style=flat-square&amp;label=Line" /></a>
  <a href="https://chr1st0ph3rgg.github.io/hering/main/1.20-28/"><img alt="Statement coverage of supported sites; open report for evidence status" src="https://img.shields.io/endpoint?url=https%3A%2F%2Fchr1st0ph3rgg.github.io%2Fhering%2Fmain%2F1.20-28%2Fbadges%2Fstatement.json&amp;style=flat-square&amp;label=Statement" /></a>
  <a href="https://chr1st0ph3rgg.github.io/hering/main/1.20-28/"><img alt="Function coverage of supported sites; open report for evidence status" src="https://img.shields.io/endpoint?url=https%3A%2F%2Fchr1st0ph3rgg.github.io%2Fhering%2Fmain%2F1.20-28%2Fbadges%2Ffunction.json&amp;style=flat-square&amp;label=Function" /></a>
  <a href="https://chr1st0ph3rgg.github.io/hering/main/1.20-28/"><img alt="Branch coverage of supported sites; open report for evidence status" src="https://img.shields.io/endpoint?url=https%3A%2F%2Fchr1st0ph3rgg.github.io%2Fhering%2Fmain%2F1.20-28%2Fbadges%2Fbranch.json&amp;style=flat-square&amp;label=Branch" /></a>
  <a href="https://chr1st0ph3rgg.github.io/hering/main/1.20-28/"><img alt="Condition coverage of supported sites; open report for evidence status" src="https://img.shields.io/endpoint?url=https%3A%2F%2Fchr1st0ph3rgg.github.io%2Fhering%2Fmain%2F1.20-28%2Fbadges%2Fcondition.json&amp;style=flat-square&amp;label=Condition" /></a>
</p>

Best-effort source-level coverage for Elixir: line, statement, function-clause,
branch and condition coverage, with observed hit counts for instrumented sites
and JSON evidence for CI and coding agents.

**Experimental.** Tested on Linux with Elixir 1.18.4/OTP 27.3.4 and
1.20.5/OTP 28.5. Not published as a stable release.

**Best effort, not a coverage guarantee.** Elixir does not expose a public
compiler transformation hook that preserves both complete source-level identity
and resolved semantics. Hering uses conservative Source-AST instrumentation;
macro expansion, lexical resolution and source mapping can leave blind spots.
Counts aim to be exact for correctly instrumented, finalized sites, but even
`complete` or a passing strict gate is not proof that every executable site was
found or that arbitrary instrumented programs are semantically identical.
Detected unsupported and unknown evidence must continue to fail strict gates;
best effort is not permission to hide missing coverage. Use coverage alongside
semantic tests and review. See the [compiler decision](docs/adr/0004-compiler-assisted-instrumentation.md).

## Quick start

Add to your existing `deps/0` in `mix.exs`:

```elixir
{:hering,
 git: "https://github.com/chr1st0ph3rGG/hering.git",
 ref: "65fc7368e837e70720df4fdc5fcd9e0fb8baf5e0",
 only: :test,
 runtime: false}
```

```sh
MIX_ENV=test mix deps.get
MIX_ENV=test mix compile
MIX_ENV=test mix hering
```

Runs your ExUnit suite in an isolated BEAM worker and writes
`cover/hering.json`. No source changes required. To run only selected tests:

```sh
MIX_ENV=test mix hering test/my_module_test.exs
MIX_ENV=test mix hering --only integration
```

The report still includes the whole instrumented project, including uncalled
functions. Each run replaces the previous report.

Generate an interactive offline report from the existing JSON:

```sh
MIX_ENV=test mix hering.html
```

Open `cover/hering.html` in a browser. It includes the source text; verify its
scope before sharing. All five metrics, site outcomes, unsupported/excluded
locations, source search and filters are available without rerunning tests.

## What does Hering find?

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

```sh
MIX_ENV=test mix hering test/decision_demo_test.exs
```

Expected coverage for this decision (not a whole-project summary):

| Metric | Covered / total | Missing |
| --- | ---: | --- |
| Line | 1/1 | None |
| Branch | 1/2 | Else arm |
| Condition | 1/2 | False outcome |

Add a test for `DecisionDemo.classify(false) == :rejected` and rerun.
The two missing outcomes should now have hits.

Inspect the result using optional `jq`:

```sh
jq '.summary' cover/hering.json
jq '.completeness' cover/hering.json
jq '.sites[] | select(.hits == 0) | {file,line,column,kind,outcome}' cover/hering.json
jq '.unsupported[] | {file,line,column,kind,reason}' cover/hering.json
```

## Comparison

| Feature | Mix `--cover` | ExCoveralls | Hering |
| --- | --- | --- | --- |
| Line coverage | Yes | Yes | Yes¹ |
| Separate statement coverage | No | No | Yes¹ |
| Separate function-clause entry coverage | Not in default report² | No | Yes¹ |
| Branch outcome coverage | No | No | Yes¹ |
| Condition true/false coverage | No | No | Yes¹ |
| Short-circuit evaluated/skipped outcomes | No | No | Yes¹ |
| Multiple decisions on one line | No | No | Yes¹ |
| Coverage threshold | Line | Line | All five metrics |
| Explicit incomplete/unknown metric status | No equivalent | No documented equivalent | Yes |
| Gate checks source hashes and scope | No equivalent | No documented equivalent | Yes |
| Local changed-line gate | No built-in gate | No documented equivalent | Limited, API |
| Test partition/shard aggregation | Yes | Yes | Yes, API |
| HTML report | Yes | Yes | Yes, all five metrics |
| JSON report | No built-in | Yes | Yes |
| LCOV / Cobertura | No built-in | Yes (LCOV experimental) | Yes, API |
| Coveralls.io integration | No built-in | Yes | No |
| Umbrella projects | Yes | Yes | No |
| MC/DC / path coverage | No | No | No |

¹ Supported constructs only. Hering line counts derive from statement sites
and may differ from OTP line counts. Function coverage counts individual clauses.
² OTP `:cover` provides function/clause call counts through its API; Mix's
default report is line-based.

Sources: [Mix 1.20 coverage](https://mix.hexdocs.pm/1.20.5/Mix.Tasks.Test.html#module-coverage),
[Mix partitions](https://mix.hexdocs.pm/Mix.Tasks.Test.Coverage.html),
[OTP cover](https://www.erlang.org/doc/apps/tools/cover.html),
[ExCoveralls 0.18.5](https://excoveralls.hexdocs.pm/readme.html).

## What is actually supported?

| Construct | Measured | Not measured |
| --- | --- | --- |
| `def`, `defp`, multi-clause functions | Clause entries, statements, lines | Guards |
| `if`, `unless` | Arms, atomic conditions, bodies | Unresolved/shadowed macros |
| `case`, `cond` | Selected clauses, atomic cond tests, bodies | Pattern failures and guards |
| `and`, `or`, `&&`, `\|\|` | Evaluated/skipped RHS, evaluated operands | Tail-position RHS condition when unsafe |
| `with` | Body/else, nested decisions | Match outcomes |
| `try`, `rescue`, `catch`, `after`, `receive` | Bodies, nested decisions | Clause/exception selection |
| `for` | Not reliably instrumented | Generators, filters, body decisions |
| Macros, `use`, DSLs | Recognized opaque calls reported | Expanded/generated code |
| `quote` | Runtime unquote arguments | Quoted AST as data |
| Protocol implementations, nested modules | Supported function bodies | Same macro limitations |

Other limitations:

- Only current project `.ex` files in `elixirc_paths`; no dependency coverage.
- No umbrellas, custom compiler lists or custom parser options in standalone mode.
- No compile-time decision coverage or compound default argument coverage.
- No Erlang/Gleam instrumenter, mutation testing or automatic test generation.
- Join measured tasks before finalization; known live writers make evidence incomplete.
- Avoid simultaneous runs in the same checkout (busy exit 75); stale-lock recovery
  has a pending concurrency regression investigation (WP31). Default worker
  timeout is 15 minutes; override with `HERING_WORKER_TIMEOUT_MS` (milliseconds).
- Failing tests can still publish a report; worker/compile failure or timeout does not.
- Diff mapping lacks full source spans and may miss a decision depending on hunk context (WP32).
- Source freshness does not establish full build freshness: tool/runtime,
  dependencies and compile-time inputs are not all bound into the snapshot (WP33).

Full details: [Support matrix](docs/SUPPORT.md) and
[compiler decision](docs/adr/0004-compiler-assisted-instrumentation.md).

## CI gate

```sh
MIX_ENV=test mix hering &&
MIX_ENV=test mix hering.gate \
  --report cover/hering.json --source-root "$PWD" \
  --min-line 90 --min-statement 90 --min-function 90 \
  --min-branch 85 --min-condition 85 --json cover/gate.json
```

- Exit 0: pass; 3: policy failure; 1: invalid input/infrastructure.
- CLI requires all five metrics (default threshold 95% each).
- `--source-root DIR` or `--snapshot ID` is mandatory.
- `--allow-zero` permits zero eligible sites, not incomplete evidence.

**100% of inventoried sites is not proof of exhaustive coverage.**
Inspect `completeness`: `complete`, `incomplete` or `unknown`.
An incomplete/unknown required metric fails the gate even at 100%.
A successful `mix hering` run alone is not a gate pass. Unsupported sites
are separate from untested sites; more tests cannot fix missing instrumentation.

## Other interfaces

| Interface | Purpose |
| --- | --- |
| `mix test --cover` with `test_coverage: [tool: Hering.MixAdapter]` | In-process alternative (not isolated) |
| `Hering.Diagnostics.uncovered(report)` | Zero-hit sites with positions and outcomes |
| `Hering.Gate.evaluate(report, policy)` | Custom policy, including selected metrics |
| `Hering.Diff.evaluate(report, diff, source_root: root)` | 100% changed-site gate; incomplete evidence fails, multiline mapping is heuristic |
| `Hering.Merge.merge(reports)` | Sum compatible shard hit counts, not percentages |
| `Hering.Export.Html.render(report, root)` | Standalone HTML with verified original sources |
| `Hering.Export.Lcov.render(report)` | LCOV export |
| `Hering.Export.Cobertura.render(report)` | Cobertura XML export |

Start with `MIX_ENV=test iex -S mix`:

```elixir
report = "cover/hering.json" |> File.read!() |> JSON.decode!()
Hering.Diagnostics.uncovered(report)
File.write!("cover/lcov.info", Hering.Export.Lcov.render(report))
```

Exports omit independent statement/condition and completeness evidence. Keep
the canonical JSON for strict gates. See [API and CI examples](docs/AGENT_INTEGRATION.md).

## Measured performance

Historical benchmark, Elixir 1.20.5 / OTP 28.5, median wall-clock seconds:

| Project | Normal tests | Mix coverage | Hering | Hering / normal |
| --- | ---: | ---: | ---: | ---: |
| Decimal | 3.11 | 3.46 | 13.53 | 4.35x |
| Jason | 1.00 | 2.36 | 3.66 | 3.65x |
| NimbleParsec | 2.06 | 1.96 | 2.61 | 1.27x |
| Plug | 2.86 | 4.16 | 11.48 | 4.02x |

All four had equal test outcomes across modes on both tested runtime pairs,
but none had complete coverage evidence. Timings include compilation and
worker overhead, from commit `05699df`, not the current revision.
[Full benchmark results](docs/ECOSYSTEM_BENCHMARK_RESULTS.md).

## Documentation

[Support](docs/SUPPORT.md) · [Agent integration](docs/AGENT_INTEGRATION.md) ·
[Specification](docs/SPEC.md) · [Architecture](docs/adr/0001-instrumentation.md) ·
[Contributing](AGENTS.md) · [Issues](https://github.com/chr1st0ph3rGG/hering/issues) ·
[Code quality and security](docs/CODE_QUALITY.md) ·
[Historical development plans](docs/superpowers/plans/README.md)

The name is a nod to [Istanbul](https://istanbul.js.org/), Denmark's textile
city Herning (misread as Hering), and the red herring of mistaking line
coverage for thorough testing. The fish wrapped in a carpet combines the three.

[MIT license](LICENSE).
