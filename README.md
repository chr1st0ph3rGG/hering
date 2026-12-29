<p align="center">
  <img src="assets/hering-logo.png" alt="Hering logo: a red herring wrapped in a burgundy and cream carpet" width="520" />
</p>

<h1 align="center">Hering</h1>
<p align="center"><strong>Coverage without red herrings.</strong></p>
<p align="center">Independent source-level coverage for Elixir, built for humans and autonomous coding agents.</p>

[![CI](https://github.com/chr1st0ph3rGG/hering/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/chr1st0ph3rGG/hering/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

> **Early development / experimental.** The Elixir coverage engine, Mix integration, reports, gates, shard aggregation and agent diagnostics are implemented. The original implementation and research work packages have been merged. Real-world ecosystem benchmarking and additional gate hardening are pending (WP12–WP14). This is not yet a production-ready release.

## Why Hering?

A test suite can execute a line without exercising every possible decision on that line.

```elixir
def classify(flag), do: if(flag, do: :accepted, else: :rejected)
```

If the test suite only calls `classify(true)`, the line is covered. The rejected path has never run.

| Metric at this decision | Covered | Total |
| --- | ---: | ---: |
| Line | 1 | 1 |
| Branch outcomes | 1 | 2 |
| Condition outcomes | 1 | 2 |

Illustrative counts for this single decision, assuming the shown function is called once with `true`. They are not benchmark results.

Line coverage is useful, but it does not establish branch or condition coverage. Hering records independently measured execution sites and outcomes, so a person or a coding agent can see what has not been exercised rather than infer it from a green percentage.

Hering was motivated by a practical problem in AI-assisted development: when agents generate both code and tests, reliable, machine-readable verification matters more than a reassuring summary. Structural coverage is one piece of that evidence, not proof that the tests assert the right behaviour.

## What it measures

| Metric | Measurement |
| --- | --- |
| Function | Entry into supported user-defined function clauses, including private ones |
| Statement | Execution entry of supported source expressions in sequential bodies |
| Line | Lines with at least one executed, supported statement site |
| Branch | Distinct outcomes of supported decisions, including selected alternatives and short-circuit evaluation |
| Condition | Observed Boolean or truthiness outcomes of supported predicates, without counting skipped operands |

The inventory includes zero-hit sites, not just sites observed at runtime. Unsupported constructs and exclusions are separate from the measured denominator. A metric with no eligible sites has a null percentage, not 100%.

Hering uses its own source instrumentation and concurrent counters, not Erlang's `:cover` as its coverage engine. It recompiles instrumented project modules in memory for the test run; it does not rewrite source files or compiled BEAM files on disk.

## Getting started

The project currently targets Elixir 1.18+ and Erlang/OTP 27+. Linux CI has exercised Elixir 1.18 / OTP 27 and Elixir 1.20 / OTP 28; support outside these tested pairs is not established.

The development version is available directly from Git. No released Hex version is assumed here.

Add Hering to the dependencies of your Mix project:

```elixir
defp deps do
  [
    {:hering,
     git: "https://github.com/chr1st0ph3rGG/hering.git",
     branch: "main",
     only: :test,
     runtime: false}
  ]
end
```

Keep your other dependencies. Pin a reviewed commit with `ref:` (instead of `branch:`) for reproducible CI runs.

```sh
MIX_ENV=test mix deps.get
MIX_ENV=test mix compile
MIX_ENV=test mix hering
```

The report is written to `cover/hering.json`. ExUnit options can be passed through to `mix hering`.

Alternatively, add the following entry to the existing keyword list returned by `project/0` in `mix.exs`:

```elixir
test_coverage: [tool: Hering.MixAdapter]
```

Then run:

```sh
mix test --cover
```

Both paths use the same Hering instrumentation engine. Only the current project's `.ex` files under its configured `elixirc_paths` are instrumented; dependencies are outside that measurement scope.

## Evidence for CI and coding agents

The canonical JSON report contains the original source file hashes, deterministic site inventory, exact integer hit counts, separate unsupported and excluded locations, and metric summaries.

Evaluate a coverage policy:

```sh
MIX_ENV=test mix hering.gate --report cover/hering.json \
  --min-line 95 --min-statement 95 --min-function 95 \
  --min-branch 95 --min-condition 95 \
  --json cover/gate.json
```

| Exit code | Meaning |
| --- | --- |
| 0 | Policy passed |
| 3 | Coverage policy failed |
| Other nonzero | Invalid input, usage or infrastructure error |

These are intentionally strict thresholds, not a promise that an arbitrary project will pass. Required metrics with unsupported entries or zero eligible sites fail by default. Thresholds use exact count ratios, not rounded display percentages. Always check the process exit code and use a fresh JSON result path.

Inspect the evidence directly in a test-environment Elixir session:

```elixir
report = "cover/hering.json" |> File.read!() |> JSON.decode!()

Hering.Diagnostics.uncovered(report)
Hering.Diagnostics.uncovered_json(report)
```

Other implemented library interfaces:

- `Hering.Merge.merge/1`: combine compatible shard reports by summing exact hits. Source hashes and site inventories must match.
- `Hering.Diff.evaluate/2`: inspect changed sites against a unified diff.
- `Hering.Export.Lcov.render/1` and `Hering.Export.Cobertura.render/1`: export compatibility formats. Canonical JSON remains authoritative.

See [Agent integration](docs/AGENT_INTEGRATION.md) for APIs, report evidence and the current gate semantics.

## Known limitations and roadmap

- Guard expressions, `with` match decisions, `try` and `receive` clause selection, comprehensions, macros and compound default arguments have measurement limitations. Some nested bodies can still be measured. See the [support matrix](docs/SUPPORT.md) for specifics.
- Externally defined macros cannot always be identified by the current pre-expansion instrumentation. A report with no unsupported entries is therefore not necessarily complete.
- Diff coverage currently uses a heuristic for multiline decisions. The gate can also accept missing source coverage or summary-only reports in certain cases. **WP13 and WP14 are release blockers** addressing these false-green cases. Do not rely on the current diff gate alone as a strict release check.
- [WP12: Ecosystem benchmark](docs/superpowers/plans/2026-12-29-hering-ecosystem-benchmark.md) will exercise pinned upstream projects, including Jason, Decimal, Plug and NimbleParsec, with unchanged baseline tests. No ecosystem compatibility or overhead claims are made before results exist.
- [MC/DC](docs/adr/0002-mcdc.md) and [Erlang/Gleam](docs/adr/0003-erlang-gleam.md) are feasibility studies, not implemented metrics or language support.

See the [product contract](docs/SPEC.md) and [implementation backlog](docs/superpowers/plans/2026-12-29-hering.md) for the full scope, definitions and acceptance requirements.

## Why the name and the carpet?

Hering is a deliberate homage to [Istanbul](https://istanbul.js.org/), the JavaScript coverage tool. Istanbul helped establish the familiar combination of statement, branch, function and line coverage in the JavaScript ecosystem. Its original [README explains the name](https://github.com/gotwarlost/istanbul#why-the-funky-name): it combines code coverage, the area covered by a carpet and Turkey's carpet-making tradition. For an Elixir coverage tool, a different textile city felt fitting. While looking for one, the project's creator misread **Herning** as **Hering**. The missing letter turned out to be the perfect pun, so the mistake stuck.

There are three layers to Hering's own name.

**Hering** is German for herring. In English, a [red herring](https://dictionary.cambridge.org/dictionary/english/red-herring) is a misleading clue or distraction. A high line-coverage percentage can be exactly that when it is mistaken for evidence of exercised decisions.

**Herning** (with an extra *n*) is a city in central Jutland, Denmark, with a long textile history. The surrounding region produced knitted wool goods from the late sixteenth century, initially through household production, and later developed a major textile industry. Herning's textile district is recognized as one of Denmark's national industrial heritage sites.

There is a particularly fitting carpet connection: **Ege Carpets** was founded in Herning by Mads Eg Damgaard in 1938, initially working with two looms. In 1953 the company decided to concentrate entirely on carpets. The city's textile heritage is still documented at [Tekstilmuseet](https://museummidtjylland.dk/tekstilmuseet/), housed in the former Herning Klædefabrik.

The resemblance between the place name and the fish is a wordplay, not an etymological connection. The historical place name, recorded around 1325, refers to a projecting hill.

Put those ideas together and you get the logo: a red herring wrapped in a carpet. The carpet is a nod to Herning and to coverage itself. The fish is a reminder not to sweep missing evidence under the rug.

**Coverage without red herrings.**

Historical sources: [Danish Agency for Culture and Palaces: textile industry in Herning](https://slks.dk/omraader/kulturarv/bevaringsvaerdige-bygninger-og-miljoeer/bevaringstemaer/industrikultur/industrihistoriens-danmarkskort/tekstilindustri-i-herning), [national industrial heritage: textile city Herning](https://slks.dk/omraader/kulturarv/bevaringsvaerdige-bygninger-og-miljoeer/bevaringstemaer/industrikultur/24-tekstilbyen-herning), [Ege Carpets history](https://www.egecarpets.com/en-dk/about-ege/history), [Herning Municipality: museums](https://www.herning.dk/borger/kultur-og-fritid/kultur/museer), [Trap Danmark: Herning](https://trap.lex.dk/Herning).

## Development and verification

Hering is developed through a specification-first, agent-assisted workflow. The implementation is checked against an independently authored acceptance harness and conventional tests. Passing those checks does not yet establish compatibility with every Elixir language construct or real-world project.

```sh
mix format --check-formatted
mix compile --warnings-as-errors
mix test
python3 harness/check.py --self-test
python3 harness/check.py --verify
```

The acceptance oracle is independent of the production coverage engine. CI runs both the test suite and oracle acceptance, and collects a Hering self-coverage report.

For contributions, read [AGENTS.md](AGENTS.md), the [measurement contract](docs/SPEC.md), the [work packages](docs/superpowers/plans/2026-12-29-hering.md) and the [machine-readable backlog](harness/work-packages.json). Do not weaken the acceptance checks to make an implementation pass.

## License

[MIT](LICENSE).
