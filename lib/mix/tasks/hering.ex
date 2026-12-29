defmodule Mix.Tasks.Hering do
  @shortdoc "Runs the test suite with Hering source coverage"
  @moduledoc """
  Runs the project's test suite against in-memory instrumented project sources
  and writes the canonical Hering report to `cover/hering.json`.

      mix hering [ExUnit options]

  The task runs in the `test` environment (when `MIX_ENV` is not set it
  re-executes itself once with `MIX_ENV=test`). Only the current project's
  `elixirc_paths` are instrumented; dependencies under `deps/` are excluded.
  Compiled beams in `_build` and project source files are not modified.

  A failing test suite exits non-zero; the report is still written. ExUnit
  options such as file paths or `--only` are passed through to `mix test`.
  Do not pass `--cover` here; use `mix test --cover` with
  `test_coverage: [tool: Hering.MixAdapter]` instead.
  """

  use Mix.Task

  @impl Mix.Task
  def run(args) do
    if System.get_env("MIX_ENV") == nil and Mix.env() != :test do
      reexec_in_test(args)
    else
      run_in_test(args)
    end
  end

  defp reexec_in_test(args) do
    env =
      System.get_env()
      |> Enum.reject(fn {key, _value} -> key == "MIX_ENV" end)
      |> Kernel.++([{"MIX_ENV", "test"}])

    {_output, status} =
      System.cmd("mix", ["hering" | args], env: env, into: IO.stream(:stdio, :line))

    if status != 0 do
      exit({:shutdown, status})
    end

    :ok
  end

  defp run_in_test(args) do
    Mix.Task.run("compile")

    case Hering.MixAdapter.instrument_project([]) do
      {:ok, state} ->
        try do
          Mix.Task.run("test", ["--no-compile" | args])
        after
          Hering.MixAdapter.finish_project(state, [])
        end

      {:error, reason} ->
        Mix.raise("mix hering failed: #{inspect(reason)}")
    end
  end
end
