defmodule Mix.Tasks.Hering.Baseline do
  @shortdoc "Runs the original Mix :cover reference for a Hering worker"
  @moduledoc false

  use Mix.Task

  @impl Mix.Task
  def run(args) do
    Hering.Execution.Worker.baseline_watchdog!()

    # Force the original built-in Mix :cover tool even when the project
    # configures Hering.MixAdapter for in-process coverage.
    Mix.ProjectStack.merge_config(test_coverage: [])
    Mix.Task.run("test", args)
  end
end
