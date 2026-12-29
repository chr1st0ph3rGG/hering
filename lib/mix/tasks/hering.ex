defmodule Mix.Tasks.Hering do
  @shortdoc "Runs the test suite with Hering source coverage in a disposable BEAM"
  @moduledoc """
  Runs the project's test suite against in-memory instrumented project sources
  in one disposable BEAM worker and writes the canonical Hering report
  atomically to `cover/hering.json`.

      mix hering [ExUnit options]

  The caller VM is only a controller: it removes stale reports, starts the
  worker with `MIX_ENV=test` and a staging directory, and promotes the staged
  report with an atomic rename only after normal worker completion and
  independent report validation. Failing tests keep the worker's nonzero exit
  status while still publishing the report. Timeouts
  (`HERING_WORKER_TIMEOUT_MS`, default 900000 ms), crashes and compilation
  failures publish no report and never leave a stale previous report.

  Only the current project's `elixirc_paths` are instrumented; dependencies
  under `deps/` are excluded. Compiled beams in `_build` and project source
  files are not modified. ExUnit options such as file paths or `--only` are
  passed through to `mix test`. Do not pass `--cover` here; use
  `mix test --cover` with `test_coverage: [tool: Hering.MixAdapter]` for the
  in-process compatibility adapter.
  """

  use Mix.Task

  @impl Mix.Task
  def run(args) do
    if System.get_env("HERING_WORKER") == "1" do
      Hering.Execution.Worker.run_worker(args)
    else
      status = Hering.Execution.Worker.run_controller(args)

      if status != 0 do
        exit({:shutdown, status})
      end

      :ok
    end
  end
end
