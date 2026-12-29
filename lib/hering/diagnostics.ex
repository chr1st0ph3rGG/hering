defmodule Hering.Diagnostics do
  @moduledoc """
  Agent-facing uncovered evidence derived from a canonical Hering report.

  `uncovered/1` returns one record per zero-hit site, sorted deterministically.
  Each record carries the source location span (`file`, `line`, `column`),
  the metric `kind`, the `decision` (the metric kind that produced the
  decision/expression) and `outcome`, plus exact integer counts (`hits` and
  its alias `count`, always `0` for uncovered records).

  `uncovered_json/1` and `json/1` produce stable JSON (one trailing newline)
  for tool-to-tool exchange; repeated calls on the same input are byte
  identical.
  """

  @spec uncovered(map()) :: [map()]
  def uncovered(report) when is_map(report) do
    sites =
      case Map.get(report, "sites") do
        sites when is_list(sites) -> sites
        other -> raise ArgumentError, "report sites must be a list, got: #{inspect(other)}"
      end

    sites
    |> Enum.filter(fn site ->
      case site do
        %{"hits" => hits} when is_integer(hits) and hits >= 0 ->
          hits == 0

        %{"hits" => hits} ->
          raise ArgumentError, "invalid site hits: #{inspect(hits)}"

        other ->
          raise ArgumentError, "invalid site entry: #{inspect(other)}"
      end
    end)
    |> Enum.map(fn site ->
      %{
        "id" => site["id"],
        "file" => site["file"],
        "line" => site["line"],
        "column" => site["column"],
        "kind" => site["kind"],
        "decision" => site["kind"],
        "outcome" => site["outcome"],
        "hits" => 0,
        "count" => 0
      }
    end)
    |> Enum.sort_by(fn record ->
      {record["file"], record["line"], record["column"], record["kind"], record["outcome"] || "",
       record["id"]}
    end)
  end

  @doc """
  Stable JSON encoding of `uncovered/1` records with a trailing newline.
  """
  @spec uncovered_json(map()) :: binary()
  def uncovered_json(report), do: json(uncovered(report))

  @doc """
  Stable JSON encoding (map keys sorted by the JSON encoder, trailing newline).
  """
  @spec json(term()) :: binary()
  def json(value), do: JSON.encode!(value) <> "\n"
end
