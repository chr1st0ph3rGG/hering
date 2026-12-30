# ADR 0005: Build identity (WP33)

- Status: accepted — owner approved the recommended design (optional top-level
  `"build"` schema v1, default emission, opt-in strict build freshness gate/CLI,
  fail-closed path-dependency/mismatch policy). Implemented in `Report`,
  `MixAdapter`, `Merge`, `Gate` and `mix hering.gate`.
- Date: 2026-12-30
- Scope: bounded build-context identity; not a proof of reproducible builds.
- Depends: WP21 provenance/source verification and WP32 diff authenticity.
- Evidence (ignored): `.hering/evidence/wp33/` (`demo_result.json`,
  `demo_run.log`, `verify_cross.log`, `probe.py`) and `.hering/evidence/WP33.md`.

## Question

Current provenance identifies the source manifest, normalized scope and a
static instrumentation descriptor. It does not identify the build context.
Can we add a bounded, privacy-safe build identity that detects changed tool,
runtime, dependency lock and effective compile configuration without breaking
legacy source verification, existing snapshot IDs, deterministic merge or the
default gate behavior?

## Reproduced gap (old behavior)

A bounded probe generated real `mix hering` reports for four projects with the
same `lib/demo.ex` and `test/demo_test.exs` bytes:

| Project | Context difference | Report source manifest | Provenance / snapshot identity |
| --- | --- | --- | --- |
| A | Elixir 1.20.5 / OTP 28.5, `[debug_info: true]`, no extra dep | identical | `61732a26…1d9d086` |
| B | different `mix.lock` (git `local_dep` plus extra entry), `[debug_info: false]` | identical | identical |
| C | Elixir 1.18.4 / OTP 27.3.4 | identical | identical |
| D | path dependency on older Hering commit `2b17231` (Hering `lib` code digest differs) | identical | identical |

The Hering `lib/hering` source digest differs between the current checkout and
`2b17231` (`b103ef73…` vs `3fe7055d…`), yet both emit the same static
`instrumentation` map and therefore the same provenance/snapshot identity for
identical sources. More strongly, the report generated in A returns `:ok` from
`Report.verify_sources/2` against the roots of B, C and D.

This is not a source-freshness defect: the source bytes and scope really are
identical. It is a scope limitation that must stay explicit:

- A matching source snapshot is not a build-context match. `mix.lock`/deps,
  effective compile options, Elixir/OTP versions and the resolved Hering
  implementation are invisible to the current provenance.
- `Report.instrumentation_identity/0` is a static compatibility descriptor
  (`name`/`version`/`config`), not a resolved Hering revision or reproducible
  code digest. Its `"version": "1"` must not be read as an implementation
  digest.
- Existing docs already qualify freshness as source/scope freshness, not full
  build freshness; this ADR keeps that wording and avoids claiming build
  freshness until approved evidence is implemented.

## Proposed bounded build identity

Add an optional, versioned build metadata object separate from source
provenance. Recommended shape (top-level report key `"build"`; see approval
options for placement):

```json
{
  "build": {
    "schema_version": 1,
    "fingerprint": "<sha256 of canonical context>",
    "context": {
      "runtime": {
        "status": "available",
        "elixir": "1.20.5",
        "otp": "28",
        "erts": "16.4",
        "mix": "1.20.5",
        "architecture": "x86_64-pc-linux-gnu"
      },
      "hering": {
        "status": "available",
        "name": "hering",
        "version": "0.1.0",
        "code_sha256": "<sha256 of sorted relative lib/**/*.ex>"
      },
      "lock": {
        "status": "present",
        "sha256": "<sha256 of canonical safe dependency projection>",
        "path_dependencies_untracked": false
      },
      "compile_config": {
        "status": "available",
        "sanitizer_version": 1,
        "sha256": "<sha256 of canonical allowlisted compile options>"
      }
    }
  }
}
```

### Field rules

- **runtime**: public VM versions from `System.version/0`,
  `System.otp_release/0`, `:erlang.system_info(:version)` and
  `:erlang.system_info(:system_architecture)` plus Mix version when available.
  No paths or environment values. Always available inside the BEAM.
- **hering**: `Application.spec(:hering, :vsn)` plus SHA-256 over sorted relative
  paths/content of resolved Hering `lib/**/*.ex` source files. If the resolved
  package source is absent or unreadable, emit
  `{"status": "unavailable", "reason": "source_tree_missing" | "read_failed"}`
  rather than omitting the field or pretending equality. No absolute path is
  stored. This is a source-code digest, not git metadata.
- **lock**: read `mix.lock` at the project root and parse it as data (no
  evaluation). Store only a canonical safe projection: dependency name/kind,
  hex version+checksum or git commit SHA, and allowlisted lock options;
  git URLs (which can embed credentials), raw entries and absolute paths are
  excluded. Unreadable/parse-error => `status: "unavailable"` with a stable
  reason. No file => explicit `{"status": "absent"}` (distinct from unavailable
  and from an empty hash). Path dependencies are not represented by Mix.lock;
  detect them from the project dependency spec and set
  `path_dependencies_untracked: true` (names optional, never paths). Under
  strict verification this condition must fail closed unless the owner
  explicitly approves an allow-untracked-path-deps policy.
- **compile_config**: from the Mix project config captured in the worker /
  adapter, hash only an allowlisted normalized subset: `compilers`, safe
  `elixirc_options` keys/values (booleans, atoms, small atom lists such as
  `debug_info`, `docs`, `warnings_as_errors`, `no_warnings`,
  `ignore_module_conflict`, `verbose`, `relative_paths`), explicit
  `consolidate_protocols`, and safe `erlc_options` scalars. Unknown option keys,
  non-scalar values or values containing paths => `status: "unavailable"` with
  `reason: "unsupported_compile_options"`; never store raw options or config
  files. Runtime config (`config/*.exs`) is not a compile input and is excluded.
  If the project/config cannot be resolved => unavailable.
- **fingerprint**: canonical JSON SHA-256 over the full `context` map including
  status tags/reasons, using the repository's existing canonical-term/sorted-key
  hashing style. Unavailable is never encoded as an empty value or equality.
- No raw `mix.lock`, raw config, environment variables, absolute paths, tokens
  or secret values are stored in reports.

### Verification semantics (to implement only after approval)

- `Report.verify_sources/2` and `Report.verify_snapshot/2` remain source/scope/
  instrumentation checks only. Snapshot identity computation is unchanged
  (report source files + instrumentation + scope), so existing accepted IDs
  remain stable and legacy reports without `"build"` keep validating.
- New `Report.verify_build/2` (exact name to be approved) compares a report's
  build context to an expected context computed from the trusted current
  runtime/project:
  - missing build metadata -> legacy error (fail closed only when strict check
    is requested);
  - either side unavailable in a required field -> fail closed with
    `build_unavailable` and field/reason;
  - first mismatch in deterministic field order (runtime, hering, lock,
    compile_config, fingerprint) -> fail closed with `build_mismatch`;
  - all present/equal -> `:ok`.
- New gate policy is opt-in (`require_build_freshness: true`, default `false`).
  It requires a verified `source_root` and a resolvable current Mix project at
  that root (for compile config); snapshot-only cannot validate build context
  and fails closed/usage error. Failure uses a `provenance` failure with
  `build_missing` / `build_unavailable` / `build_mismatch` reason (new reason
  strings require owner approval). Default gate output remains unchanged unless
  opted in.
- Merge policy recommendation: all legacy shards without build continue to
  merge as today; if any shard has build metadata, all shards must have equal
  canonical build metadata, otherwise fail closed (`build_mismatch` or an
  approved `provenance_mismatch` field). Never silently drop build metadata
  from mixed shards.

## Compatibility design options for approval

The narrow choices for the owner:

1. **Metadata placement/schema**
   - **A (recommended)**: optional top-level report key `"build"` with its own
     `schema_version: 1`; report/provenance `schema_version` stay 1; legacy
     reports without `"build"` remain valid; snapshot identity unchanged. Older
     strict readers reject the unknown key/version fail closed (upgrade needed
     to consume new reports). Add `"build"` to allowed optional report keys.
   - **B**: bump report `schema_version` to 2 for new reports (validator accepts
     v1 legacy + v2 with build). More explicit versioning, larger schema
     touch.
   - **C**: sidecar `cover/hering.build.json`; zero report schema change, but
     adds multi-artifact pairing and merge/CLI path complexity.
2. **Default emission**: new `mix hering` / `MixAdapter` reports emit `"build"`
   by default (recommended, so opt-in strict gates can consume fresh reports)
   vs opt-in generation flag/env (keeps report bytes identical until enabled).
3. **Strict gate**: opt-in `require_build_freshness` + CLI
   `--require-build-freshness`; require `--source-root`; fail closed on missing,
   unavailable or mismatched fields; choose whether untracked path deps fail
   closed (recommended) or are explicitly allowed with a documented warning.
4. **Merge mismatch**: fail closed on mixed/mismatched build metadata; choose
   error term (`{:build_mismatch, field}` vs
   `{:provenance_mismatch, "build"}`).

No option is implemented in this WP33 commit. Schema validator changes, gate/CLI
policy changes, merge policy and tests remain blocked on owner approval.

## Explicit limits (bounded fingerprint, not reproducible-build proof)

The proposed build identity is intentionally bounded. It does not prove
reproducible builds and does not cover:

- environment variables (except as they change resolved values), compiler flag
  environment, OS/native toolchain or native dependency binaries;
- runtime `config/*.exs` or secrets;
- path-dependency content (flagged as untracked), git dependency URL/options
  omitted from the safe lock projection, registry/network effects;
- compile-time external effects: macros reading clocks/env/files/network,
  generated sources outside the declared scope, custom compilers or hooks;
- absolute paths/build directories; these are excluded rather than hashed.

When a required field is unavailable or an untracked input is present, strict
verification must report unknown/unavailable and fail closed instead of
claiming freshness or equality.

## Tests planned after approval

- same inputs produce stable build identity/fingerprint independent of map/list
  insertion order and unrelated absolute build paths;
- changed Elixir/OTP, Hering code digest, lock projection (including explicit
  absent vs present vs unavailable) and effective compile config each cause a
  reported mismatch;
- unavailable/legacy/malformed build evidence fails strict verification closed;
- no raw lock/config/secret/absolute path appears in serialized report;
- merge: identical build metadata preserved, mixed/mismatched fails closed,
  legacy shards without build still merge;
- gate default behavior and legacy source/snapshot verification unchanged;
- focused tests in `report_test.exs`, `merge_test.exs`, `gate_test.exs`, then
  full ordinary gates on both runtime pairs.

## Approval and implementation outcome

The owner approved the recommended design ("passt! do it"). Implemented:

- optional top-level report `"build"` schema v1 (report/provenance
  `schema_version` remain 1; snapshot identity and legacy reports unchanged);
- `Report.build_identity/1` capture, `Report.put_build/2`,
  `Report.normalize_build_identity!/1`, and `Report.verify_build/2` (missing/
  unavailable/mismatch fail closed; path dependencies untracked fail closed);
- `MixAdapter`/`mix hering` reports emit build metadata by default (manual
  legacy state without captured build remains legacy/no build);
- `Merge.merge/1` preserves identical build metadata, accepts legacy no-build
  shards, and rejects mixed/mismatched build metadata with
  `{:build_mismatch, field}`;
- opt-in Gate policy `require_build_freshness: true` and CLI
  `--require-build-freshness` (requires `--source-root` and the current Mix
  project at that root); provenance failures `build_missing`,
  `build_unavailable`, `build_mismatch`; default Gate behavior unchanged.

These are implemented and covered by focused tests; independent review and the
ordinary gates remain required. No reproducible-build proof is claimed.
