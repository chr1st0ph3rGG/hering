defmodule Mix.Tasks.Hering do
  @shortdoc "Runs the test suite with Hering source coverage in two isolated BEAMs"
  @moduledoc """
  Runs the project's test suite twice in separate disposable BEAM processes and
  writes the canonical Hering report atomically to `cover/hering.json`: once as
  an unmodified Mix `test --cover` reference for the line metric, and once in a
  Hering instrumented worker for statement, function, branch and condition
  metrics.

      mix hering [ExUnit options]

  Both runs receive the same test selection, explicit ExUnit seed and
  formatter flags. The report is published only when the complete test result
  sets (identities and outcomes) of both runs match and the canonical source
  manifest is unchanged across both runs; differing results or a persistent
  source modification fail without a report. This is a two-execution
  measurement, not single-command single-execution parity; measurement origin
  is recorded in report provenance (`line_backend = "otp_cover_separate_run"`).
  Source manifest equality binds the two runs' source scope and does not claim
  build freshness or reproducible builds.

  The caller VM is only a controller: it removes stale reports, runs the
  isolated reference and worker with staging directories, reads the exported
  `:cover` line data directly, and promotes the staged report with an atomic
  rename only after worker completion and independent report validation.
  Failing but identical test suites keep the worker's nonzero exit status while
  publishing the report. Timeouts (`HERING_WORKER_TIMEOUT_MS`, default 900000
  ms), crashes and compilation failures publish no report and never leave a
  stale previous report.

  Only the current project's `elixirc_paths` are instrumented; dependencies
  under `deps/` are excluded. Compiled beams in `_build` and project source
  files are not modified. ExUnit options such as file paths or `--only` are
  passed through to both `mix test` runs. Do not pass `--cover` here; use
  `mix test --cover` with `test_coverage: [tool: Hering.MixAdapter]` for the
  in-process compatibility adapter (legacy statement-derived line semantics,
  separate provenance identity).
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
