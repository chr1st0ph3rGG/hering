# Changelog

All notable changes to Hering are documented in this file.

## 0.1.0 — 2026-12-31

First public preview release. Experimental: APIs, report schema and measured
sites may change.

### Added

- Standalone `mix hering` runner: executes the ExUnit suite in an isolated BEAM
  worker without source changes and writes the canonical JSON report to
  `cover/hering.json`.
- Five coverage metrics with exact observed hit counts: line, statement,
  function (per clause), branch and condition, plus explicit per-metric
  completeness (`complete`, `incomplete`, `unknown`) and separate
  `unsupported`/`excluded` location evidence.
- Separate-reference line coverage for standalone `mix hering`: line data is
  read from an unmodified built-in `mix test --cover` (OTP `:cover`) run in a
  second isolated BEAM with the same test selection, ExUnit options and seed.
  A combined report is published only when the complete test result sets and
  source manifest match; otherwise the run fails without a report.
- `mix hering.gate` threshold gate over all five metrics with strict
  unsupported/completeness policy (exit 0 pass, 3 gate failure, 1 invalid
  input), optional `--source-root`/`--snapshot` binding and opt-in
  `--require-build-freshness`.
- `mix hering.html` offline HTML report with source text, all metric statuses,
  unsupported/excluded locations, search and filters.
- Public APIs: `Hering.Diagnostics`, `Hering.Gate`, `Hering.Diff` (conservative
  changed-line gate), `Hering.Merge` (shard aggregation by hit counts),
  `Hering.Export.Html`, `Hering.Export.Lcov` and `Hering.Export.Cobertura`.
- Legacy in-process compatibility interfaces: `Hering.MixAdapter` for
  `mix test --cover` and `Hering.Session` fixture/contract APIs. Their line
  metric remains statement-derived and uses a distinct provenance identity
  that is rejected when merged with separate-reference reports.
- Context-aware Elixir source-AST instrumentation with fail-closed unsupported
  classification, fidelity regression coverage and deterministic report
  identities.
- Hex package metadata, ExDoc documentation and a manually dispatched Git
  release workflow (Hex package, HexDocs and GitHub release) documented in
  `docs/RELEASING.md`.

### Verification and evidence

- Ordinary acceptance gates run on both tested runtime pairs: Elixir 1.18.4 /
  OTP 27.3.4 and Elixir 1.20.5 / OTP 28.5 (Linux).
- Exact line parity against the unmodified `:cover` reference was verified in
  WP40.4 for Decimal, Jason and NimbleParsec across all 18 repetition pairs.
  Plug is not fully verified: 137 native-only `src/plug_multipart.erl` lines
  are outside the canonical Elixir source manifest, 0–4 Elixir lines per valid
  repetition differ only in exact call counts between the separate
  nondeterministic test runs (covered/uncovered status agrees), and one
  Elixir 1.20.5 repetition was inconclusive because an upstream flaky test
  produced differing results and no report. No complete cross-project line
  parity is claimed.
- Known limitations and the full support matrix are documented in
  [docs/SUPPORT.md](docs/SUPPORT.md), [docs/SPEC.md](docs/SPEC.md) and the
  README. Coverage is best effort: exact counts apply to correctly
  instrumented, finalized sites, and `complete` or a passing strict gate is
  not proof of exhaustive coverage.
