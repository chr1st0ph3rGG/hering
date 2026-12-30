#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$root"

out="${1:-}"
if [ -z "$out" ]; then
  echo "usage: $0 OUT_DIR [run_spike.py args...]" >&2
  exit 1
fi
shift

log_dir="$out"
mkdir -p "$log_dir"
log="$log_dir/shell.log"
: > "$log"

# Isolate from ambient Mix/ERL coverage overrides of the outer shell.
unset MIX_BUILD_PATH MIX_ENV ERL_FLAGS ELIXIR_ERL_OPTIONS HERING_WORKER \
  HERING_WORKER_RUN_ID HERING_WORKER_STAGE_DIR \
  HERING_WORKER_CONTROLLER_PID HERING_WORKER_CONTROLLER_START || true

{
  echo "runtime=$($(command -v elixir) --version | tr '\n' ' ')"
  echo "erl=$($(command -v erl) -noshell -eval 'io:format("~s~n",[erlang:system_info(version)]),halt().')"
  echo "python=$(python3 --version)"
} > "$log_dir/runtime_header.txt"

echo "\$ python3 experiments/line_coverage_parity/run_spike.py --out $out $*" >> "$log"
set +e
python3 experiments/line_coverage_parity/run_spike.py --out "$out" "$@" >> "$log_dir/run.out" 2>> "$log_dir/run.err"
status=$?
set -e
echo "exit=$status" >> "$log"
if [ "$status" -ne 0 ]; then
  echo "line coverage parity spike failed with exit $status" >&2
  tail -40 "$log_dir/run.err" >&2 || true
  exit "$status"
fi
echo "WP40.2 spike evidence written to $out"
