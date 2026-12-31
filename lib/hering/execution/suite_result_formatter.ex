defmodule Hering.Execution.SuiteResultFormatter do
  @moduledoc """
  Silent ExUnit formatter that records deterministic test identities and
  outcomes to the JSON file named by `HERING_SUITE_RESULT_PATH`.

  Used in both isolated runs (`mix test --cover` reference and the Hering
  worker). The controller/worker refuse to combine line and Hering metrics
  when the two test-result sets differ.
  """

  use GenServer

  @impl GenServer
  def init(_opts) do
    {:ok, %{}}
  end

  @impl GenServer
  def handle_cast({:test_finished, test}, results) do
    outcome = outcome(test.state)
    id = "#{inspect(test.module)}::#{test.name}"
    {:noreply, Map.put(results, id, outcome)}
  end

  def handle_cast({:suite_finished, _times_us}, results) do
    write_result(results)
    {:noreply, results}
  end

  def handle_cast(_event, results), do: {:noreply, results}

  @impl GenServer
  def handle_call(_request, _from, results), do: {:reply, :ok, results}

  @impl GenServer
  def handle_info(_message, results), do: {:noreply, results}

  defp outcome(nil), do: "passed"
  defp outcome({:failed, _failures}), do: "failed"
  defp outcome({:skipped, _reason}), do: "skipped"
  defp outcome({:excluded, _reason}), do: "excluded"
  defp outcome({:invalid, _reason}), do: "invalid"
  defp outcome(other), do: "other:#{inspect(other)}"

  defp write_result(results) do
    case System.get_env("HERING_SUITE_RESULT_PATH") do
      path when is_binary(path) and path != "" ->
        tests =
          results |> Enum.sort() |> Enum.map(fn {id, outcome} -> %{id: id, outcome: outcome} end)

        payload = %{
          "schema_version" => 1,
          "seed" => System.get_env("HERING_TEST_SEED"),
          "tests" => tests,
          "counts" => counts(tests)
        }

        tmp = path <> ".tmp.#{System.pid()}"

        try do
          File.write!(tmp, JSON.encode!(payload) <> "\n")
          File.rename!(tmp, path)
        rescue
          _ -> :ok
        end

      _ ->
        :ok
    end
  end

  defp counts(tests) do
    Enum.reduce(
      tests,
      %{"tests" => length(tests), "failed" => 0, "skipped" => 0, "excluded" => 0, "invalid" => 0},
      fn test, acc ->
        key =
          case test.outcome do
            "failed" -> "failed"
            "skipped" -> "skipped"
            "excluded" -> "excluded"
            "invalid" -> "invalid"
            _ -> nil
          end

        if key, do: Map.update!(acc, key, &(&1 + 1)), else: acc
      end
    )
  end
end
