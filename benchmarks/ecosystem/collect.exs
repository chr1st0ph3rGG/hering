defmodule HeringBench.Collector do
  @moduledoc """
  External ExUnit formatter for the ecosystem benchmark.

  Loaded from `benchmarks/ecosystem/collect.exs` via `elixir -r`; it never
  modifies upstream test sources. Writes deterministic JSON to the path in
  `HERING_BENCH_EVENTS` when the suite finishes (or the formatter terminates).
  """

  use GenServer

  @impl true
  def init(opts) do
    path = System.get_env("HERING_BENCH_EVENTS") || "bench_events.json"
    {:ok, %{path: path, seed: opts[:seed], tests: [], suite_finished: false, times_us: nil}}
  end

  @impl true
  def handle_cast({:test_finished, test}, state) do
    {:noreply, %{state | tests: [format_test(test) | state.tests]}}
  end

  @impl true
  def handle_cast({:suite_finished, times_us}, state) do
    state = %{state | suite_finished: true, times_us: times_us}
    write_events(state)
    {:noreply, state}
  end

  def handle_cast(_event, state), do: {:noreply, state}

  @impl true
  def handle_call(_request, _from, state), do: {:reply, :ok, state}

  @impl true
  def handle_info(_message, state), do: {:noreply, state}

  @impl true
  def terminate(_reason, state) do
    write_events(state)
    :ok
  end

  defp write_events(state) do
    tests = Enum.sort_by(state.tests, & &1["id"])
    counts = Enum.frequencies_by(tests, & &1["state"])

    payload = %{
      "schema_version" => 1,
      "seed" => state.seed,
      "suite_finished" => state.suite_finished,
      "times_us" => state.times_us,
      "tests" => tests,
      "counts" => counts
    }

    path = state.path
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, JSON.encode!(payload) <> "\n")
  end

  defp format_test(test) do
    name = if is_atom(test.name), do: Atom.to_string(test.name), else: to_string(test.name)
    module = inspect(test.module)

    {state, reason} =
      case test.state do
        nil -> {"passed", nil}
        {:failed, failures} -> {"failed", failure_summary(failures)}
        {:skipped, reason} -> {"skipped", inspect(reason)}
        {:excluded, reason} -> {"excluded", inspect(reason)}
        {:invalid, %ExUnit.TestModule{state: {:failed, _reason}}} -> {"invalid", "module_failed"}
        {:invalid, _} -> {"invalid", "invalid"}
        other -> {"unknown:" <> inspect(other), nil}
      end

    %{
      "id" => module <> ":" <> name,
      "module" => module,
      "name" => name,
      "state" => state,
      "reason" => reason,
      "line" => get_in(test.tags, [:line]),
      "async" => test.tags[:async] == true,
      "time_us" => test.time
    }
  end

  defp failure_summary(failures) when is_list(failures) do
    Enum.map_join(failures, ";", fn
      {kind, reason, _stacktrace} -> "#{kind}:#{inspect(reason, limit: 5)}"
      other -> inspect(other, limit: 5)
    end)
  end

  defp failure_summary(other), do: inspect(other, limit: 5)
end
