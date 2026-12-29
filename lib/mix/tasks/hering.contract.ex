defmodule Mix.Tasks.Hering.Contract do
  @shortdoc "Runs the Hering contract adapter for one fixture scenario"
  @moduledoc """
  Compiles a fixture module with real Hering instrumentation, invokes its
  `run/1` once with the scenario string and writes the canonical report
  including the semantic `result`:

      mix hering.contract --fixture PATH --scenario NAME --out PATH
  """

  use Mix.Task

  @impl Mix.Task
  def run(args) do
    Mix.Task.run("compile")

    {opts, rest, invalid} =
      OptionParser.parse(args,
        strict: [fixture: :string, scenario: :string, out: :string, strict: :boolean]
      )

    fixture = opts[:fixture]
    scenario = opts[:scenario]
    out = opts[:out]

    cond do
      invalid != [] ->
        Mix.raise("invalid options: #{inspect(invalid)}")

      rest != [] ->
        Mix.raise("unexpected arguments: #{inspect(rest)}")

      not (is_binary(fixture) and is_binary(scenario) and is_binary(out)) ->
        Mix.raise("usage: mix hering.contract --fixture PATH --scenario NAME --out PATH")

      true ->
        run_contract(fixture, scenario, out, Keyword.get(opts, :strict, false))
    end
  end

  defp run_contract(fixture, scenario, out, strict?) do
    case Hering.Session.run_fixture(fixture, scenario, strict: strict?) do
      {:ok, report} ->
        case Hering.Report.write(report, out) do
          :ok ->
            :ok

          {:error, reason} ->
            Mix.raise("could not write report to #{out}: #{inspect(reason)}")
        end

      {:error, reason} ->
        Mix.raise("hering.contract failed: #{inspect(reason)}")
    end
  end
end
