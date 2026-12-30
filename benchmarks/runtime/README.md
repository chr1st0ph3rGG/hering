# Local runtime benchmark (WP34)

Bounded local measurement of `Hering.Runtime` / `Hering.Runtime.Registry`
overhead. It calls the runtime API directly; it does **not** invoke Mix
instrumentation, worker compilation, or any ecosystem project. Use it to
observe runtime behavior before/after a runtime change; it is not a substitute
for the pinned ecosystem benchmark and enforces no performance threshold.

## Run

Compile once for the runtime pair, then run (timed sections only surround
runtime operations):

```sh
mix compile
mix run benchmarks/runtime/measure.exs -- \
  --trials 5 --out .hering/evidence/wp34/baseline-elixir-1.20.5.json
```

For the other runtime pair use that pair's `mix`/`elixir` on `PATH` and a
runtime-specific output path (separate `_build`). A single scenario can be
selected with `--scenario one_writer`. Without `--out`, JSON is printed to
stdout. Raw per-trial values and noise-aware summaries
(`min`/`median`/`p95`/`max`/`spread`; timings include median and spread) are
kept in the JSON.

## Scenarios

- `one_writer`: 100,000 strict `hit/2` calls on one run; throughput, elapsed
  time, exact count, close latency, memory, PD entries, retained ETS tables.
- `twenty_writers`: 20 tasks × 1,000 hits (exact total 20,000); throughput,
  close latency, max writer PD entries, exact count.
- `long_lived_writer_1000_runs`: one process sequentially starts/records/closes
  1,000 unique runs; elapsed, runs/sec, PD entry growth, retained ETS tables,
  memory.
- `registry_single_lifecycle`: 100 sequential start+hit+close lifecycles;
  start/close latency percentiles and env metrics.
- `registry_contention`: 20 concurrent start+100 hits+close lifecycles;
  wall time, start/close latency percentiles, exact closes.
- `suspended_writer_finalization`: suspends a writer inside an admitted-hit
  critical section, waits for finalization to claim the run, then measures
  finalization latency and an unrelated `Runtime.start/2` latency (global
  registry blocking observation).
- `killed_writer_finalization`: kills a writer suspended inside the critical
  section and measures finalization latency/result (stuck writer count
  observation; after cleanup the registry remains usable).

The suspended/killed helpers inspect the runtime ETS writer-count key to stop
the process deterministically inside the hit window; they are benchmark
instrumentation only and make no production API promise.

## Noise / limits

Trials are isolated in fresh processes per measurement; garbage collection and
registry warmup happen before baseline snapshots. VM/OS noise still affects
wall-clock/memory deltas, so raw trials and spread are preserved alongside
medians. Do not turn these numbers into hard pass/fail thresholds without
owner-approved baseline evidence. Bytecode/CPU architecture and runtime pair
must be recorded with any comparison.
