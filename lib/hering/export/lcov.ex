defmodule Hering.Export.Lcov do
  @moduledoc """
  Lossy LCOV projection of a canonical Hering report.

  Mapping:

    * `SF` - one record per report file, sorted by path
    * `FN`/`FNDA`/`FNF`/`FNH` - from `function` sites; synthetic names
      `function_<line>_<column>` since the canonical report carries spans, not
      function names
    * `DA`/`LF`/`LH` - from `line` sites
    * `BRDA`/`BRF`/`BRH` - from `branch` sites; block number is the site column,
      branch number is the per-block ordinal, taken is the hit count
    * `condition` and `statement` sites have no LCOV representation and are
      omitted (the canonical JSON report is authoritative)
  """

  @spec render(map()) :: binary()
  def render(report) when is_map(report) do
    sites_by_file = Enum.group_by(report["sites"] || [], & &1["file"])
    files = report["files"] || []

    paths =
      files
      |> Enum.map(& &1["path"])
      |> Kernel.++(Map.keys(sites_by_file))
      |> Enum.uniq()
      |> Enum.sort()

    paths
    |> Enum.map(fn path ->
      render_file(path, Map.get(sites_by_file, path, []))
    end)
    |> IO.iodata_to_binary()
  end

  defp render_file(path, sites) do
    lines = line_hits(sites)
    functions = Enum.filter(sites, &(&1["kind"] == "function"))
    branches = Enum.filter(sites, &(&1["kind"] == "branch"))

    fn_lines = Enum.map(functions, fn site -> "FN:#{site["line"]},#{function_name(site)}\n" end)

    fnda_lines =
      Enum.map(functions, fn site -> "FNDA:#{site["hits"]},#{function_name(site)}\n" end)

    fnf = length(functions)
    fnh = Enum.count(functions, &(&1["hits"] > 0))

    brda_lines = branch_lines(branches)
    brf = length(brda_lines)
    brh = Enum.count(branches, &(&1["hits"] > 0))

    da_lines =
      lines
      |> Enum.sort_by(fn {line, _hits} -> line end)
      |> Enum.map(fn {line, hits} -> "DA:#{line},#{hits}\n" end)

    lf = map_size(lines)
    lh = Enum.count(lines, fn {_line, hits} -> hits > 0 end)

    [
      "TN:\n",
      "SF:#{path}\n",
      fn_lines,
      fnda_lines,
      "FNF:#{fnf}\n",
      "FNH:#{fnh}\n",
      brda_lines,
      "BRF:#{brf}\n",
      "BRH:#{brh}\n",
      da_lines,
      "LF:#{lf}\n",
      "LH:#{lh}\n",
      "end_of_record\n"
    ]
  end

  defp line_hits(sites) do
    sites
    |> Enum.filter(&(&1["kind"] == "line"))
    |> Enum.group_by(& &1["line"])
    |> Map.new(fn {line, entries} -> {line, Enum.sum(Enum.map(entries, & &1["hits"]))} end)
  end

  defp function_name(site), do: "function_#{site["line"]}_#{site["column"]}"

  defp branch_lines(branches) do
    branches
    |> Enum.group_by(fn site -> {site["line"], site["column"]} end)
    |> Enum.sort_by(fn {{line, column}, _sites} -> {line, column} end)
    |> Enum.flat_map(fn {{line, column}, sites} ->
      sites
      |> Enum.sort_by(&{&1["outcome"] || "", &1["id"]})
      |> Enum.with_index()
      |> Enum.map(fn {site, branch_index} ->
        "BRDA:#{line},#{column},#{branch_index},#{site["hits"]}\n"
      end)
    end)
  end
end
