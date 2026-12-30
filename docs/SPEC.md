# Hering product and measurement contract v0.1

## Purpose
A deterministic, independent Elixir coverage engine for CI and agent-driven development. It must answer which source entities were not exercised and allow strict quality gates. The canonical output is a machine-readable inventory plus observed hit counts, not a percentage-only report.

The measurement is best effort: the public Elixir compiler interfaces do not provide safe, exhaustive source-level resolution and transformation (ADR 0004). Exact hit counts are the requirement for correctly instrumented, finalized sites; exhaustive discovery, arbitrary macro fidelity and detection of every unsupported construct are not guaranteed. A `complete` evidence claim or passing strict gate is not proof of complete coverage of the original program. Detected unsupported/unknown evidence still fails strict completeness; existing fidelity, counting and release requirements remain acceptance targets, not waived by this limitation.

## Scope and compatibility
Elixir 1.18+ / OTP 27+ proposed compatibility floor; validate tested pairs (1.18/27, 1.20/29 or documented compatible patch releases). Linux first. MIT. No required third-party runtime dependency for v0.1, no dependency on :cover, and no global VM patch. Use a separate coverage build or isolated recompilation with debug information; restore original module state or terminate the isolated VM. Elixir source-level metrics first; Erlang and Gleam are future language adapters. Investigate Kabeam and any compatible upstream instrumentation before selecting an approach; no assumption that they implement this contract.

## Coverage definitions
- Function: invocation of a user-defined function identified by module/name/arity; clauses separate. Private functions included when instrumentable.
- Statement: entry of explicitly defined executable source expression in a sequential body, excluding generated nodes and pattern heads. Document denominator precisely; Elixir is expression-oriented.
- Line: source lines containing supported statement sites; covered if any executes. Never derive other metrics from line.
- Branch: a mutually distinct source decision outcome (if/unless outcome, case/cond/with selected alternative, short-circuit right operand evaluated/skipped, etc.). Inventory outcomes before test execution even if never reached. Decision outcome and condition outcome are distinct metrics.
- Condition: true/false outcome of each evaluated atomic Boolean predicate, including compound decisions. Skipped operands have no true/false hit. Truthiness-based language operators need an explicit documented true/truthy semantics; no double evaluation, and no invented outcome from an unevaluated operand.
- MC/DC: future, separate metric, no claims until independently validated.
- Unreachable sites remain in denominator by default; exclusions must be explicit, auditable and accompanied by reason. Unsupported locations are reported separately and fail strict completeness. Zero denominator is not applicable (null percentage); strict required metric cannot silently pass if no eligible sites exist unless explicitly permitted.
- Counts are nonnegative integers; exact count for execution entry/outcome; total = inventory count, covered = entries with hits > 0. Percent is derived only; compare thresholds using integer ratios, not rounded percentages.

## Canonical report (schema_version = 1)
JSON object: schema_version, files (array of {path, sha256}), sites (array of {id, file, line, column, kind, outcome, hits}), unsupported (array of {file,line,column,kind,reason}), excluded (same location/reason structure), summary (object keyed by metric with {covered,total,percent}). Source paths relative to project root, slash separators, IDs stable for identical source/config/runtime-independent source mapping. IDs unique; line/column 1-based; inventory deterministic independent of test selection; file hash from original bytes. Site kinds line/function/statement/branch/condition; outcome string ("then","else","evaluated","skipped","true","false", etc.) or null. Preserve canonical inventory while aggregating shards; reject incompatible source hashes or conflicting metadata. Sort arrays deterministically. Never hide unsupported coverage.

## CLI and integration
Public target: mix hering [ExUnit options], mix hering.report, mix hering.gate, and integration via mix test --cover configurable adapter, if lifecycle is proven sound. Independent harness adapter:
    mix hering.contract --fixture <absolute .ex path> --scenario <name> --out <absolute JSON path>
must compile the given module with real instrumentation, invoke run/1 once with scenario string, and write canonical report plus "result" (JSON value). No scenario-specific counts or hard-coded fixture mappings; adapter invokes actual production engine. Harness checks exact expected branch sites/hits and semantic result for each scenario. Normal production integration must use the same engine as contract adapter. Missing report/invalid source hash/unsupported sites in strict mode is a failure, not a skip. During WP03 only, the independent branch oracle permits explicitly reported unsupported non-branch metrics; it is not the final strict gate.

## Fidelity and safety
Original versus instrumented must match values, exception classes and messages, message order, side effects, selected clauses and tail recursion behavior (within documented resource tolerances). Use unique hygienic variables; never instrument patterns as executable bodies or inject ordinary calls inside guards. Explicitly classify unsupported macros/constructs; reject strict mode rather than overstate support. Isolate run data, support concurrent process hits, no production build contamination. Deterministic reports, no leaked absolute user paths.

## Release gates
Bootstrapping: formatting, warnings-as-errors, full tests and independent acceptance harness. Fixture-specific required counts exact, semantic differential checks for supported constructs, concurrency and reset. v0.1 only when all P0 WPs accepted; no claims for P1/P2 features until accepted. Proposed default CI policy: overall line/statement/function >= 95%, branch >= 95%, condition >= 95% when supported; changed branch/condition >= 100%, strict unsupported = fail. For Hering's own bootstrap tests use line coverage as supplementary only; fixture oracle and differential/mutation checks mandatory, never self-coverage alone. User may configure thresholds; unsupported metrics remain explicit, never substitute line. Fail gate with exit 3, usage/infrastructure errors nonzero distinct from gate failure. LCOV/Cobertura are lossy projections; canonical JSON authoritative.

## Out of scope
No hosted SaaS, dashboard, native VM fork, MC/DC guarantee, or publishing to Hex in v0.1. No claim that passing structural coverage proves correctness.

