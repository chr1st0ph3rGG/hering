defmodule Hering.Export.Cobertura do
  @moduledoc """
  Lossy Cobertura XML projection of a canonical Hering report.

  * `line` sites become `<line>` elements and root lines-valid/lines-covered.
  * `branch` sites become per-line `condition-coverage` and `<condition>`
    entries plus root branches-valid/branches-covered.
  * `function` sites become `<method>` entries with synthetic names
    `function_<line>_<column>`.
  * `statement` and `condition` metrics have no Cobertura representation and
    are omitted (the canonical JSON report is authoritative).

  Output is deterministic (`timestamp="0"`, sorted packages/classes/lines).
  """

  @spec render(map()) :: binary()
  def render(report) when is_map(report) do
    sites_by_file = Enum.group_by(report["sites"] || [], & &1["file"])

    paths =
      (report["files"] || [])
      |> Enum.map(& &1["path"])
      |> Kernel.++(Map.keys(sites_by_file))
      |> Enum.uniq()
      |> Enum.sort()

    classes =
      paths
      |> Enum.map(fn path -> build_class(path, Map.get(sites_by_file, path, [])) end)

    packages =
      classes
      |> Enum.group_by(& &1.package)
      |> Enum.sort_by(&elem(&1, 0))
      |> Enum.map(fn {name, package_classes} -> build_package(name, package_classes) end)

    lines_valid = classes |> Enum.map(& &1.lines_valid) |> Enum.sum()
    lines_covered = classes |> Enum.map(& &1.lines_covered) |> Enum.sum()
    branches_valid = classes |> Enum.map(& &1.branches_valid) |> Enum.sum()
    branches_covered = classes |> Enum.map(& &1.branches_covered) |> Enum.sum()

    header = ~s(<?xml version="1.0" encoding="UTF-8"?>\n)

    root_open =
      "<coverage line-rate=\"#{rate(lines_covered, lines_valid)}\"" <>
        " branch-rate=\"#{rate(branches_covered, branches_valid)}\"" <>
        " lines-covered=\"#{lines_covered}\" lines-valid=\"#{lines_valid}\"" <>
        " branches-covered=\"#{branches_covered}\" branches-valid=\"#{branches_valid}\"" <>
        " complexity=\"0\" version=\"#{escape(Hering.version())}\" timestamp=\"0\">\n"

    [
      header,
      root_open,
      "  <sources>\n    <source>.</source>\n  </sources>\n",
      "  <packages>\n",
      Enum.map(packages, &render_package(&1)),
      "  </packages>\n",
      "</coverage>\n"
    ]
    |> IO.iodata_to_binary()
  end

  defp build_class(path, sites) do
    branch_sites = Enum.filter(sites, &(&1["kind"] == "branch"))
    function_sites = Enum.filter(sites, &(&1["kind"] == "function"))

    line_hits =
      sites
      |> Enum.filter(&(&1["kind"] == "line"))
      |> Enum.reduce(%{}, fn site, acc ->
        Map.update(acc, site["line"], site["hits"], &(&1 + site["hits"]))
      end)

    branches_by_line =
      Enum.group_by(branch_sites, & &1["line"])

    # Ensure lines carrying branch sites exist as line elements even if the
    # report has no explicit line site for them; derive their hit count from
    # the branch sites so XML totals stay internally consistent.
    line_hits =
      Enum.reduce(branches_by_line, line_hits, fn {line, line_branches}, acc ->
        if Map.has_key?(acc, line) do
          acc
        else
          hits = line_branches |> Enum.map(& &1["hits"]) |> Enum.max(fn -> 0 end)
          Map.put(acc, line, hits)
        end
      end)

    lines_valid = map_size(line_hits)
    lines_covered = Enum.count(line_hits, fn {_line, hits} -> hits > 0 end)
    branches_valid = length(branch_sites)
    branches_covered = Enum.count(branch_sites, &(&1["hits"] > 0))

    %{
      name: path,
      filename: path,
      package: Path.dirname(path),
      line_hits: line_hits,
      branches_by_line: branches_by_line,
      functions: function_sites,
      lines_valid: lines_valid,
      lines_covered: lines_covered,
      branches_valid: branches_valid,
      branches_covered: branches_covered
    }
  end

  defp build_package(name, classes) do
    lines_valid = classes |> Enum.map(& &1.lines_valid) |> Enum.sum()
    lines_covered = classes |> Enum.map(& &1.lines_covered) |> Enum.sum()
    branches_valid = classes |> Enum.map(& &1.branches_valid) |> Enum.sum()
    branches_covered = classes |> Enum.map(& &1.branches_covered) |> Enum.sum()

    %{
      name: name,
      classes: Enum.sort_by(classes, & &1.filename),
      lines_valid: lines_valid,
      lines_covered: lines_covered,
      branches_valid: branches_valid,
      branches_covered: branches_covered
    }
  end

  defp render_package(package) do
    [
      "    <package name=\"#{escape(package.name)}\"" <>
        " line-rate=\"#{rate(package.lines_covered, package.lines_valid)}\"" <>
        " branch-rate=\"#{rate(package.branches_covered, package.branches_valid)}\"" <>
        " complexity=\"0\">\n",
      "      <classes>\n",
      Enum.map(package.classes, &render_class/1),
      "      </classes>\n",
      "    </package>\n"
    ]
  end

  defp render_class(class) do
    [
      "        <class name=\"#{escape(class.name)}\" filename=\"#{escape(class.filename)}\"" <>
        " line-rate=\"#{rate(class.lines_covered, class.lines_valid)}\"" <>
        " branch-rate=\"#{rate(class.branches_covered, class.branches_valid)}\"" <>
        " complexity=\"0\">\n",
      "          <methods>\n",
      Enum.map(Enum.sort_by(class.functions, &{&1["line"], &1["column"]}), &render_method/1),
      "          </methods>\n",
      "          <lines>\n",
      Enum.map(
        Enum.sort_by(class.line_hits, fn {line, _hits} -> line end),
        fn {line, hits} ->
          render_line(line, hits, Map.get(class.branches_by_line, line, []))
        end
      ),
      "          </lines>\n",
      "        </class>\n"
    ]
  end

  defp render_method(site) do
    name = "function_#{site["line"]}_#{site["column"]}"
    rate = if site["hits"] > 0, do: "1.0", else: "0.0"

    [
      "            <method name=\"#{name}\" signature=\"\" line-rate=\"#{rate}\"" <>
        " branch-rate=\"0.0\" complexity=\"0\">\n",
      "              <lines>\n",
      "                <line number=\"#{site["line"]}\" hits=\"#{site["hits"]}\"/>\n",
      "              </lines>\n",
      "            </method>\n"
    ]
  end

  defp render_line(line, hits, branch_sites) do
    if branch_sites == [] do
      "            <line number=\"#{line}\" hits=\"#{hits}\" branch=\"false\"/>\n"
    else
      sorted = Enum.sort_by(branch_sites, &{&1["outcome"] || "", &1["id"]})
      total = length(sorted)
      covered = Enum.count(sorted, &(&1["hits"] > 0))
      pct = div(covered * 100, total)

      conditions =
        sorted
        |> Enum.with_index()
        |> Enum.map(fn {site, index} ->
          coverage = if site["hits"] > 0, do: "100%", else: "0%"

          "              <condition number=\"#{index}\" type=\"jump\" coverage=\"#{coverage}\"/>\n"
        end)

      [
        "            <line number=\"#{line}\" hits=\"#{hits}\" branch=\"true\"" <>
          " condition-coverage=\"#{pct}% (#{covered}/#{total})\">\n",
        "              <conditions>\n",
        conditions,
        "              </conditions>\n",
        "            </line>\n"
      ]
    end
  end

  defp rate(_covered, 0), do: "0.0"
  defp rate(covered, total), do: Float.to_string(covered / total)

  defp escape(value) do
    value
    |> to_string()
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
    |> String.replace("\"", "&quot;")
    |> String.replace("'", "&apos;")
  end
end
