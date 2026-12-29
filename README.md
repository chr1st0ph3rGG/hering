<p align="center">
  <img src="assets/hering-logo.png" alt="Hering logo: a red herring wrapped in a burgundy and cream carpet" width="520" />
</p>

# Hering

**Coverage without red herrings.**

Independent source-level coverage for Elixir, designed for automated software factories.

Hering aims to measure what executed, what did not, and what cannot yet be measured. It must not infer branch coverage from line coverage or silently drop unsupported constructs.

**Status:** specification and independent acceptance harness only. No coverage engine implemented yet.

## Start here (implementers)

1. Read [AGENTS.md](AGENTS.md).
2. Read [product and measurement contract](docs/SPEC.md).
3. Read [work packages](docs/superpowers/plans/2026-12-29-hering.md) and [machine-readable backlog](harness/work-packages.json).
4. Run `python3 harness/check.py --self-test`.
5. Implement WP00 first, then follow dependencies. Do not mark work complete without evidence.

The initial black-box acceptance suite runs with `python3 harness/check.py --verify` after WP03. It is intentionally red until the engine and its contract adapter are implemented.

MIT licensed. The project is not yet a published Hex package.

