defmodule Hering.Diff do
  @moduledoc """
  Changed-line coverage evaluation against a unified diff.

  `evaluate/2` parses a unified diff (git or plain), selects changed
  executable sites from the canonical report and applies a fixed 100%
  threshold: any changed executable site without hits fails the diff gate.
  Removed (`-`) lines are never counted; added (`+`) lines are mapped by their
  new-file line numbers. Deleted files, renames, added files, files outside
  the report, changes without executable sites and multiline decision spans
  are classified explicitly in the result.

  A multiline decision span is reported when an added line has no site
  starting on it but lies in a hunk that contains a preceding
  `branch`/`condition` site; the nearest such decision site is then included
  in the changed sites (conservative) and the file is classified with
  `"multiline_decision_span"`.

  The result map contains `"passed"`, `"threshold"` (100), `"summary"` (per
  metric, same shape as the canonical report summary), `"changed_sites"`,
  `"uncovered"`, `"files"` and `"classifications"`. Malformed diffs raise
  `ArgumentError`.
  """

  @kinds ~w(line statement function branch condition)
  @decision_kinds ["branch", "condition"]

  @type result :: map()

  @spec evaluate(map(), binary()) :: result()
  def evaluate(report, unified_diff) when is_map(report) and is_binary(unified_diff) do
    files = fetch_list!(report, "files")
    sites = fetch_list!(report, "sites")
    report_paths = MapSet.new(files, & &1["path"])
    sites_by_file = Enum.group_by(sites, & &1["file"])

    sections = parse_diff(unified_diff)

    file_results =
      sections
      |> Enum.map(fn section ->
        evaluate_section(section, report_paths, Map.get(sites_by_file, section.path, []))
      end)
      |> Enum.sort_by(& &1.path)

    changed_sites =
      file_results
      |> Enum.flat_map(& &1.changed_sites)
      |> Enum.uniq_by(& &1["id"])
      |> Enum.sort_by(&site_sort_key/1)

    uncovered = Enum.filter(changed_sites, &(&1["hits"] == 0))
    summary = summarize(changed_sites)

    classifications =
      case file_results do
        [] ->
          ["no_changed_files"]

        results ->
          results
          |> Enum.flat_map(& &1.entry["classifications"])
          |> Enum.uniq()
          |> Enum.sort()
      end

    %{
      "passed" => uncovered == [],
      "threshold" => 100,
      "summary" => summary,
      "changed_sites" => changed_sites,
      "uncovered" => uncovered,
      "files" => Enum.map(file_results, & &1.entry),
      "classifications" => classifications
    }
  end

  defp fetch_list!(report, key) do
    case Map.get(report, key) do
      list when is_list(list) -> list
      other -> raise ArgumentError, "report #{key} must be a list, got: #{inspect(other)}"
    end
  end

  defp summarize(changed_sites) do
    Map.new(@kinds, fn kind ->
      items = Enum.filter(changed_sites, &(&1["kind"] == kind))
      total = length(items)
      covered = Enum.count(items, &(&1["hits"] > 0))
      percent = if total == 0, do: nil, else: covered * 100 / total
      {kind, %{"covered" => covered, "total" => total, "percent" => percent}}
    end)
  end

  defp site_sort_key(site) do
    {site["file"], site["line"], site["column"], site["kind"], site["outcome"] || "", site["id"]}
  end

  # --- Evaluation per file ----------------------------------------------

  defp evaluate_section(section, report_paths, sites) do
    changed_lines = section.added_lines

    cond do
      section.status == "deleted" ->
        entry = %{
          "path" => section.path,
          "old_path" => nil,
          "status" => "deleted",
          "changed_lines" => [],
          "changed_site_ids" => [],
          "classifications" => ["removed_file"]
        }

        %{path: section.path, entry: entry, changed_sites: []}

      not MapSet.member?(report_paths, section.path) ->
        classifications =
          (status_labels(section.status) ++ ["not_in_report"]) |> Enum.uniq() |> Enum.sort()

        entry = %{
          "path" => section.path,
          "old_path" => old_path(section),
          "status" => section.status,
          "changed_lines" => changed_lines,
          "changed_site_ids" => [],
          "classifications" => classifications
        }

        %{path: section.path, entry: entry, changed_sites: []}

      true ->
        changed_set = MapSet.new(changed_lines)
        direct = Enum.filter(sites, &MapSet.member?(changed_set, &1["line"]))

        {multiline_sites, multiline?} =
          detect_multiline(section, sites, direct, changed_lines)

        changed_sites =
          (direct ++ multiline_sites)
          |> Enum.uniq_by(& &1["id"])
          |> Enum.sort_by(&site_sort_key/1)

        classifications =
          (status_labels(section.status) ++
             change_labels(changed_lines, changed_sites) ++
             if(multiline?, do: ["multiline_decision_span"], else: []))
          |> Enum.uniq()
          |> Enum.sort()

        entry = %{
          "path" => section.path,
          "old_path" => old_path(section),
          "status" => section.status,
          "changed_lines" => changed_lines,
          "changed_site_ids" => Enum.map(changed_sites, & &1["id"]),
          "classifications" => classifications
        }

        %{path: section.path, entry: entry, changed_sites: changed_sites}
    end
  end

  defp old_path(%{status: status, old_path: old}),
    do: if(status in ["modified", "renamed"], do: old, else: nil)

  defp status_labels("renamed"), do: ["renamed_file"]
  defp status_labels("added"), do: ["added_file"]
  defp status_labels(_), do: []

  defp change_labels([], _sites), do: ["no_changed_lines"]

  defp change_labels(_lines, []), do: ["no_changed_executable_sites"]
  defp change_labels(_lines, _sites), do: ["changed_executable_sites"]

  defp detect_multiline(section, sites, direct, changed_lines) do
    direct_lines = MapSet.new(direct, & &1["line"])

    Enum.reduce(changed_lines, {[], false}, fn line, {acc, found?} ->
      if MapSet.member?(direct_lines, line) do
        {acc, found?}
      else
        case find_enclosing_hunk(section.hunks, line) do
          nil ->
            {acc, found?}

          hunk ->
            candidates =
              sites
              |> Enum.filter(fn site ->
                site["kind"] in @decision_kinds and site["line"] < line and
                  site["line"] >= hunk.new_start and site["line"] <= hunk_end(hunk)
              end)

            case candidates do
              [] ->
                {acc, found?}

              _ ->
                nearest = candidates |> Enum.map(& &1["line"]) |> Enum.max()
                nearest_sites = Enum.filter(candidates, &(&1["line"] == nearest))
                {acc ++ nearest_sites, true}
            end
        end
      end
    end)
  end

  defp find_enclosing_hunk(hunks, line) do
    Enum.find(hunks, fn hunk -> line >= hunk.new_start and line <= hunk_end(hunk) end)
  end

  defp hunk_end(%{new_start: start, new_count: count}) do
    start + max(count, 0) - 1
  end

  # --- Unified diff parser ----------------------------------------------

  defp parse_diff(diff) do
    lines = diff |> String.split("\n") |> Enum.map(&String.trim_trailing(&1, "\r"))

    {sections_rev, current} = parse_lines(lines, [], nil)

    sections =
      case current do
        nil -> Enum.reverse(sections_rev)
        section -> Enum.reverse([finalize_section(section) | sections_rev])
      end

    Enum.reject(sections, &(&1.path == nil))
  end

  defp parse_lines([], sections, current), do: {sections, current}

  defp parse_lines([line | rest], sections, current) do
    cond do
      String.starts_with?(line, "@@ ") ->
        current = current || raise(ArgumentError, "malformed diff: hunk without file header")
        {rest, hunk} = parse_hunk_header(line, rest)
        parse_lines(rest, sections, %{current | hunks: [hunk | current.hunks]})

      String.starts_with?(line, "diff --git ") ->
        sections = finalize_if_needed(current, sections)
        parse_lines(rest, sections, section_from_git_header(line))

      String.starts_with?(line, "--- ") ->
        path = parse_header_path(String.replace_prefix(line, "--- ", ""))

        cond do
          current == nil ->
            parse_lines(rest, sections, %{
              new_section()
              | old_path: path,
                old_marker: true,
                from_git: false,
                added: path == nil
            })

          current.from_git and not current.old_marker ->
            parse_lines(rest, sections, %{
              current
              | old_path: path,
                old_marker: true,
                added: current.added or path == nil
            })

          true ->
            sections = finalize_if_needed(current, sections)

            parse_lines(rest, sections, %{
              new_section()
              | old_path: path,
                old_marker: true,
                from_git: false,
                added: path == nil
            })
        end

      String.starts_with?(line, "+++ ") ->
        current = current || raise(ArgumentError, "malformed diff: +++ without --- header")
        path = parse_header_path(String.replace_prefix(line, "+++ ", ""))

        parse_lines(rest, sections, %{
          current
          | new_path: path,
            new_marker: true,
            deleted: current.deleted or path == nil
        })

      String.starts_with?(line, "rename from ") ->
        current = current || new_section()
        path = normalize_path(String.replace_prefix(line, "rename from ", ""))
        parse_lines(rest, sections, %{current | old_path: path, renamed: true})

      String.starts_with?(line, "rename to ") ->
        current = current || new_section()
        path = normalize_path(String.replace_prefix(line, "rename to ", ""))
        parse_lines(rest, sections, %{current | new_path: path, renamed: true})

      String.starts_with?(line, "new file mode ") ->
        current = current || new_section()
        parse_lines(rest, sections, %{current | added: true})

      String.starts_with?(line, "deleted file mode ") ->
        current = current || new_section()
        parse_lines(rest, sections, %{current | deleted: true})

      true ->
        parse_lines(rest, sections, current)
    end
  end

  defp new_section do
    %{
      old_path: nil,
      new_path: nil,
      hunks: [],
      renamed: false,
      added: false,
      deleted: false,
      from_git: false,
      old_marker: false,
      new_marker: false
    }
  end

  defp section_from_git_header(line) do
    rest = String.replace_prefix(line, "diff --git ", "")

    case Regex.run(~r/^"?a\/(.+?)"? "?b\/(.+?)"?$/, rest) do
      [_, old_path, new_path] ->
        %{new_section() | old_path: old_path, new_path: new_path, from_git: true}

      _ ->
        case String.split(rest, " ", parts: 2) do
          [old_path, new_path] ->
            %{
              new_section()
              | old_path: normalize_path(old_path),
                new_path: normalize_path(new_path),
                from_git: true
            }

          _ ->
            %{new_section() | from_git: true}
        end
    end
  end

  defp parse_header_path(raw) do
    path = raw |> String.split("\t") |> hd() |> String.trim()

    cond do
      path in ["/dev/null", ""] -> nil
      true -> normalize_path(path)
    end
  end

  defp normalize_path(path) do
    path = path |> String.trim() |> String.trim("\"")

    cond do
      String.starts_with?(path, "a/") -> String.replace_prefix(path, "a/", "")
      String.starts_with?(path, "b/") -> String.replace_prefix(path, "b/", "")
      true -> path
    end
  end

  defp finalize_if_needed(nil, sections), do: sections

  defp finalize_if_needed(section, sections) do
    case finalize_section(section) do
      %{path: nil} -> sections
      finalized -> [finalized | sections]
    end
  end

  defp finalize_section(section) do
    status = derive_status(section)

    path =
      case status do
        "deleted" -> section.old_path
        _ -> section.new_path || section.old_path
      end

    added_lines =
      section.hunks
      |> Enum.flat_map(& &1.added_lines)
      |> Enum.uniq()
      |> Enum.sort()

    %{
      old_path: section.old_path,
      new_path: section.new_path,
      path: path,
      status: status,
      hunks: Enum.reverse(section.hunks),
      added_lines: added_lines
    }
  end

  defp derive_status(section) do
    cond do
      section.deleted -> "deleted"
      section.added -> "added"
      section.renamed -> "renamed"
      is_nil(section.old_path) -> "added"
      is_nil(section.new_path) -> "deleted"
      section.old_path != section.new_path -> "renamed"
      true -> "modified"
    end
  end

  defp parse_hunk_header(line, rest) do
    captures = Regex.run(~r/^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@/, line)

    case captures do
      [_, _old_start, old_count, new_start] ->
        build_hunk(rest, old_count, new_start, "", line)

      [_, _old_start, old_count, new_start, new_count] ->
        build_hunk(rest, old_count, new_start, new_count, line)

      _ ->
        raise ArgumentError, "malformed diff: invalid hunk header #{inspect(line)}"
    end
  end

  defp build_hunk(rest, old_count, new_start, new_count, line) do
    old_count = parse_count(old_count)
    new_count = parse_count(new_count)

    new_start =
      case Integer.parse(new_start) do
        {value, ""} -> value
        _ -> raise ArgumentError, "malformed diff: invalid hunk header #{inspect(line)}"
      end

    {rest, added_lines} = consume_hunk(rest, old_count, new_count, new_start, [])
    {rest, %{new_start: new_start, new_count: new_count, added_lines: added_lines}}
  end

  defp parse_count(""), do: 1
  defp parse_count(value), do: String.to_integer(value)

  defp consume_hunk(rest, 0, 0, _new_line, added), do: {rest, Enum.reverse(added)}

  defp consume_hunk([], _old_remaining, _new_remaining, _new_line, _added) do
    raise ArgumentError, "malformed diff: truncated hunk body"
  end

  defp consume_hunk([line | rest], old_remaining, new_remaining, new_line, added) do
    cond do
      String.starts_with?(line, "\\") ->
        consume_hunk(rest, old_remaining, new_remaining, new_line, added)

      String.starts_with?(line, "+") ->
        if new_remaining <= 0 do
          raise ArgumentError, "malformed diff: unexpected added line in hunk"
        end

        consume_hunk(rest, old_remaining, new_remaining - 1, new_line + 1, [new_line | added])

      String.starts_with?(line, "-") ->
        if old_remaining <= 0 do
          raise ArgumentError, "malformed diff: unexpected removed line in hunk"
        end

        consume_hunk(rest, old_remaining - 1, new_remaining, new_line, added)

      line == "" or String.starts_with?(line, " ") ->
        if old_remaining <= 0 or new_remaining <= 0 do
          raise ArgumentError, "malformed diff: unexpected context line in hunk"
        end

        consume_hunk(rest, old_remaining - 1, new_remaining - 1, new_line + 1, added)

      true ->
        raise ArgumentError, "malformed diff: unexpected line in hunk"
    end
  end
end
