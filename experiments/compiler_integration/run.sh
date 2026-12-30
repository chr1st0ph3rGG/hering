#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$root"

label="${1:-$(elixir -e 'IO.write(System.version() <> "-otp-" <> System.otp_release())' | tr -c 'A-Za-z0-9._-' '_')}"
out="${2:-.hering/evidence/wp26/$label}"
mkdir -p "$out"

log="$out/shell.log"
: > "$log"

run_step() {
  local name="$1"
  shift
  echo "\$ $*" >> "$log"
  set +e
  "$@" > "$out/$name.out" 2> "$out/$name.err"
  local status=$?
  set -e
  echo "exit=$status" >> "$log"
  if [ "$status" -ne 0 ]; then
    echo "step $name failed with exit $status" >&2
    tail -20 "$out/$name.err" >&2 || true
    exit "$status"
  fi
}

{
  echo "runtime_label=$label"
  echo "elixir=$($(command -v elixir) --version | tr '\n' ' ')"
  echo "erl=$($(command -v erl) -noshell -eval 'io:format("~s~n",[erlang:system_info(version)]),halt().')"
} > "$out/runtime.txt"

build="$out/_build"
rm -rf "$build"
run_step build env MIX_BUILD_PATH="$build" MIX_ENV=dev mix compile --warnings-as-errors

export HERING_SPIKE_EBIN="$build/lib/hering/ebin"

run_step differential elixir experiments/compiler_integration/differential.exs "$out/differential.json"
run_step repro elixir experiments/compiler_integration/repro_scope_and_operators.exs "$out/repro_scope_and_operators.json"
run_step candidate elixir experiments/compiler_integration/candidate_macro_env.exs "$out/candidate_macro_env.json"
run_step compile_lifecycle elixir experiments/compiler_integration/compile_lifecycle.exs "$out/compile_lifecycle.json"

echo "spike evidence written under $out"
