defmodule Hering.Diff do
  @moduledoc """
  Changed-line coverage evaluation against a unified diff (fail-closed scope).

  `evaluate/2` and `evaluate/3` validate the report through
  `Hering.Report.validate!/1` before parsing the diff, then map added (`+`)
  lines to report sites with a fixed 100% threshold for eligible changed
  sites. Removed (`-`) lines are never counted.

  Scope policy (default `out_of_scope_paths: []`):

    * a file section with added lines is in scope when its path is in the
      report inventory or ends in `.ex`/`.exs`, unless the exact normalized
      path is listed in `out_of_scope_paths`;
    * an in-scope path missing from the report fails closed with
      `"missing_changed_source"` (never a fabricated zero-hit site);
    * an in-scope file that has any `unsupported` or `excluded` report entry
      is conservatively incomplete (file-level rule; the schema has no end
      spans), with the original location/kind/reason preserved;
    * non-source/absent files outside default scope are classified
      `"not_in_report"` and not applicable, explicit exclusions are
      classified `"out_of_scope"`, deleted files `"removed_file"`, diffs
      without added lines `"no_changed_lines"`, and mapped files without
      executable sites on added lines `"no_changed_executable_sites"`;
    * a section without assessable content (binary) that is in scope fails
      closed as incomplete.

  Conservative changed-line mapping and diff authenticity (WP32): with
  `source_root`, verified report source bytes are re-analysed with AST/token
  metadata and every hunk's new-side lines are checked against those bytes
  (wrong payloads or shifted line numbers fail closed with
  `source_verification_failed`). An added/modified line is ignored only when
  the verified source proves it non-executable (a real comment or blank line
  outside multiline literal tokens); otherwise an executable line must map to
  all relevant assessed evidence or it yields an `ambiguous_decision_span`
  incomplete failure. Hunk context size, a `#` prefix or `end` text alone is
  never proof: without verified source bytes non-direct lines remain
  incomplete. The multiline decision heuristic is diagnostic only and cannot
  prove completeness; exact end spans are not promised.

  Diff completeness cannot exceed report evidence: the report's per-metric
  `"completeness"` map must have `"complete"` for every standard metric;
  otherwise the diff fails closed as `"incomplete"` with
  `"report_completeness_unknown"` / `"report_completeness_incomplete"`
  failures, even when changed-site mapping itself succeeds.

  Result keys: existing `"passed"`, `"threshold"` (100), `"summary"`,
  `"changed_sites"`, `"uncovered"`, `"files"`, `"classifications"` plus
  `"status"` (`"passed" | "failed" | "incomplete" | "not_applicable"`),
  `"complete"` (boolean), `"completeness"` (report per-metric map),
  `"failures"` (sorted maps with `"path"`, `"reason"` and optional `"line"`,
  `"kind"`, `"site_id"`, `"column"`, `"original_reason"`,
  `"completeness"`), and `"out_of_scope_paths"`. `"status"` is derived
  from failures, incompleteness and applicable measured sites: `"passed"`
  only with covered measured sites, `"incomplete"` whenever incomplete
  evidence exists (including incomplete/unknown report completeness, even with
  coverage misses), `"failed"` for complete coverage misses, and
  `"not_applicable"` for no-op/removal/non-source/out-of-scope-only diffs with
  a complete report. `passed` is true only for `"passed"` and `"not_applicable"`;
  `complete` is false whenever identified incompleteness or non-complete report
  evidence exists. Malformed, ambiguous or unsafe diff input raises
  `ArgumentError`.
  """

  alias Hering.Report

  @kinds ~w(line statement function branch condition)
  @decision_kinds ["branch", "condition"]
  @default_source_extensions [".ex", ".exs"]
  @incomplete_reasons ~w(missing_changed_source unsupported_in_changed_file excluded_in_changed_file ambiguous_decision_span unsupported_binary_diff report_completeness_incomplete report_completeness_unknown missing_provenance instrumentation_mismatch snapshot_mismatch source_hash_mismatch missing_source extra_source symlink_source invalid_root invalid_report read_failed not_a_directory missing_scope_root source_verification_failed)

  @type result :: map()

  @spec evaluate(map(), binary()) :: result()
  def evaluate(report, unified_diff), do: evaluate(report, unified_diff, [])

  @spec evaluate(map(), binary(), keyword()) :: result()
  def evaluate(report, unified_diff, opts) do
    report = Report.validate!(report)

    unless is_binary(unified_diff) do
      raise ArgumentError, "unified diff must be a binary, got: #{inspect(unified_diff)}"
    end

    {out_of_scope, out_of_scope_paths, source_root, snapshot} = normalize_opts!(opts)

    freshness_failures =
      verify_target_snapshot(report, source_root, snapshot)

    sections = parse_diff(unified_diff)

    touched_paths =
      sections
      |> Enum.map(& &1.path)
      |> MapSet.new()
      |> MapSet.difference(out_of_scope)

    {source_analyses, source_failures} =
      load_source_analyses(report, source_root, freshness_failures, touched_paths)

    freshness_failures = freshness_failures ++ source_failures

    report_paths = MapSet.new(report["files"], & &1["path"])
    sites_by_file = Enum.group_by(report["sites"], & &1["file"])
    unsupported_by_file = Enum.group_by(report["unsupported"], & &1["file"])
    excluded_by_file = Enum.group_by(report["excluded"], & &1["file"])

    diff_source_failures =
      verify_diff_sources(sections, source_analyses, out_of_scope)

    file_results =
      sections
      |> Enum.map(fn section ->
        evaluate_section(
          section,
          report_paths,
          sites_by_file,
          unsupported_by_file,
          excluded_by_file,
          out_of_scope,
          Map.get(source_analyses, section.path)
        )
      end)
      |> Enum.sort_by(fn result ->
        {result.path, result.entry["status"], result.entry["old_path"] || ""}
      end)

    changed_sites =
      file_results
      |> Enum.flat_map(& &1.changed_sites)
      |> Enum.uniq_by(& &1["id"])
      |> Enum.sort_by(&site_sort_key/1)

    uncovered = Enum.filter(changed_sites, &(&1["hits"] == 0))
    summary = summarize(changed_sites)

    completeness = report["completeness"]

    report_completeness_failures =
      completeness
      |> Enum.sort_by(&elem(&1, 0))
      |> Enum.flat_map(fn {metric, state} ->
        case state do
          "complete" ->
            []

          "incomplete" ->
            [
              %{
                "path" => "<report>",
                "reason" => "report_completeness_incomplete",
                "kind" => metric,
                "completeness" => state
              }
            ]

          "unknown" ->
            [
              %{
                "path" => "<report>",
                "reason" => "report_completeness_unknown",
                "kind" => metric,
                "completeness" => state
              }
            ]
        end
      end)

    failures =
      file_results
      |> Enum.flat_map(& &1.failures)
      |> Kernel.++(diff_source_failures)
      |> Kernel.++(report_completeness_failures)
      |> Kernel.++(freshness_failures)
      |> Enum.uniq()
      |> Enum.sort_by(&failure_sort_key/1)

    incomplete? = Enum.any?(failures, &(&1["reason"] in @incomplete_reasons))
    coverage_failed? = Enum.any?(failures, &(&1["reason"] == "uncovered_changed_site"))

    status =
      cond do
        incomplete? -> "incomplete"
        coverage_failed? -> "failed"
        changed_sites != [] -> "passed"
        true -> "not_applicable"
      end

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
      "status" => status,
      "complete" => not incomplete?,
      "passed" => status in ["passed", "not_applicable"],
      "threshold" => 100,
      "summary" => summary,
      "changed_sites" => changed_sites,
      "uncovered" => uncovered,
      "files" => Enum.map(file_results, & &1.entry),
      "classifications" => classifications,
      "completeness" => completeness,
      "failures" => failures,
      "out_of_scope_paths" => out_of_scope_paths,
      "target_snapshot" => %{
        "source_root" => source_root,
        "identity" => snapshot || Report.snapshot_identity(report),
        "verified" => freshness_failures == []
      }
    }
  end

  defp verify_target_snapshot(report, source_root, snapshot) do
    results =
      []
      |> maybe_verify_source_root(report, source_root)
      |> maybe_verify_snapshot(report, snapshot)

    Enum.map(results, fn error ->
      %{
        "path" => "<report>",
        "reason" => snapshot_failure_reason(error),
        "detail" => inspect(error)
      }
    end)
  end

  defp maybe_verify_source_root(results, _report, nil), do: results

  defp maybe_verify_source_root(results, report, source_root) do
    case Report.verify_sources(report, source_root) do
      :ok -> results
      {:error, reason} -> [reason | results]
    end
  end

  defp maybe_verify_snapshot(results, _report, nil), do: results

  defp maybe_verify_snapshot(results, report, snapshot) do
    case Report.verify_snapshot(report, snapshot) do
      :ok -> results
      {:error, reason} -> [reason | results]
    end
  end

  defp snapshot_failure_reason(error) do
    case error do
      :missing_provenance -> "missing_provenance"
      {:instrumentation_mismatch, _} -> "instrumentation_mismatch"
      {:snapshot_mismatch, _, _} -> "snapshot_mismatch"
      {:source_hash_mismatch, _, _, _} -> "source_hash_mismatch"
      {:missing_source, _} -> "missing_source"
      {:extra_source, _} -> "extra_source"
      {:symlink_source, _} -> "symlink_source"
      {:invalid_root, _} -> "invalid_root"
      {:invalid_report, _} -> "invalid_report"
      {:read_failed, _, _} -> "read_failed"
      {:not_a_directory, _} -> "not_a_directory"
      {:missing_scope_root, _} -> "missing_scope_root"
      _ -> "source_verification_failed"
    end
  end

  defp normalize_opts!(opts) do
    unless Keyword.keyword?(opts) do
      raise ArgumentError, "evaluate options must be a keyword list, got: #{inspect(opts)}"
    end

    unknown = Keyword.keys(opts) -- [:out_of_scope_paths, :source_root, :snapshot]

    if unknown != [] do
      raise ArgumentError, "unknown evaluate/3 options: #{inspect(unknown)}"
    end

    paths = Keyword.get(opts, :out_of_scope_paths, [])

    unless is_list(paths) do
      raise ArgumentError, "out_of_scope_paths must be a list, got: #{inspect(paths)}"
    end

    normalized =
      Enum.map(paths, fn path ->
        validate_repo_path!(path, "out_of_scope_paths")
      end)

    source_root = Keyword.get(opts, :source_root)
    snapshot = Keyword.get(opts, :snapshot)

    unless is_nil(source_root) or (is_binary(source_root) and source_root != "") do
      raise ArgumentError, "source_root must be a non-empty path, got: #{inspect(source_root)}"
    end

    unless is_nil(snapshot) or (is_binary(snapshot) and snapshot != "") do
      raise ArgumentError, "snapshot must be a non-empty identity, got: #{inspect(snapshot)}"
    end

    if is_nil(source_root) and is_nil(snapshot) do
      raise ArgumentError,
            "evaluate requires :source_root or :snapshot identifying the target snapshot; a bare unified diff is insufficient"
    end

    {MapSet.new(normalized), Enum.uniq(normalized) |> Enum.sort(), source_root, snapshot}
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

  defp failure_sort_key(failure) do
    {failure["path"], failure["reason"], failure["line"] || 0, failure["kind"] || "",
     failure["site_id"] || "", failure["column"] || 0, failure["original_reason"] || "",
     failure["completeness"] || "", failure["detail"] || ""}
  end

  # --- Evaluation per file ----------------------------------------------

  defp evaluate_section(
         section,
         report_paths,
         sites_by_file,
         unsupported_by_file,
         excluded_by_file,
         out_of_scope,
         source_analysis
       ) do
    changed_lines = section.added_lines
    path = section.path

    cond do
      section.binary ->
        evaluate_binary_section(section, report_paths, out_of_scope)

      section.status == "deleted" ->
        entry = base_entry(section, [], [], ["removed_file"])
        %{path: path, entry: entry, changed_sites: [], failures: []}

      changed_lines == [] ->
        labels = sort_labels(status_labels(section.status) ++ ["no_changed_lines"])
        entry = base_entry(section, [], [], labels)
        %{path: path, entry: entry, changed_sites: [], failures: []}

      MapSet.member?(out_of_scope, path) ->
        labels = sort_labels(status_labels(section.status) ++ ["out_of_scope"])
        entry = base_entry(section, changed_lines, [], labels)
        %{path: path, entry: entry, changed_sites: [], failures: []}

      MapSet.member?(report_paths, path) ->
        evaluate_touched_section(
          section,
          Map.get(sites_by_file, path, []),
          Map.get(unsupported_by_file, path, []),
          Map.get(excluded_by_file, path, []),
          source_analysis
        )

      default_scoped?(path) ->
        labels = sort_labels(status_labels(section.status) ++ ["missing_changed_source"])
        entry = base_entry(section, changed_lines, [], labels)
        failures = [%{"path" => path, "reason" => "missing_changed_source"}]
        %{path: path, entry: entry, changed_sites: [], failures: failures}

      true ->
        labels = sort_labels(status_labels(section.status) ++ ["not_in_report"])
        entry = base_entry(section, changed_lines, [], labels)
        %{path: path, entry: entry, changed_sites: [], failures: []}
    end
  end

  defp evaluate_binary_section(section, report_paths, out_of_scope) do
    path = section.path

    cond do
      MapSet.member?(out_of_scope, path) ->
        labels = sort_labels(status_labels(section.status) ++ ["out_of_scope"])
        entry = base_entry(section, [], [], labels)
        %{path: path, entry: entry, changed_sites: [], failures: []}

      MapSet.member?(report_paths, path) or default_scoped?(path) ->
        labels = sort_labels(status_labels(section.status) ++ ["unsupported_binary_diff"])
        entry = base_entry(section, [], [], labels)
        failures = [%{"path" => path, "reason" => "unsupported_binary_diff"}]
        %{path: path, entry: entry, changed_sites: [], failures: failures}

      true ->
        labels = sort_labels(status_labels(section.status) ++ ["not_in_report"])
        entry = base_entry(section, [], [], labels)
        %{path: path, entry: entry, changed_sites: [], failures: []}
    end
  end

  defp evaluate_touched_section(
         section,
         sites,
         unsupported_entries,
         excluded_entries,
         source_analysis
       ) do
    path = section.path
    changed_lines = section.added_lines
    changed_set = MapSet.new(changed_lines)

    direct = Enum.filter(sites, &MapSet.member?(changed_set, &1["line"]))
    direct_lines = MapSet.new(direct, & &1["line"])

    multiline_sites =
      detect_multiline(section, sites, direct_lines, changed_lines, source_analysis)

    changed_sites =
      (direct ++ multiline_sites)
      |> Enum.uniq_by(& &1["id"])
      |> Enum.sort_by(&site_sort_key/1)

    uncovered = Enum.filter(changed_sites, &(&1["hits"] == 0))

    uncovered_failures =
      Enum.map(uncovered, fn site ->
        %{
          "path" => path,
          "reason" => "uncovered_changed_site",
          "line" => site["line"],
          "kind" => site["kind"],
          "site_id" => site["id"]
        }
      end)

    unsupported_failures =
      Enum.map(unsupported_entries, &location_failure(path, "unsupported_in_changed_file", &1))

    excluded_failures =
      Enum.map(excluded_entries, &location_failure(path, "excluded_in_changed_file", &1))

    ambiguous_lines =
      Enum.filter(changed_lines, fn line ->
        cond do
          MapSet.member?(direct_lines, line) ->
            unaccounted_direct_evidence?(source_analysis, sites, line)

          proven_non_executable?(source_analysis, line) ->
            false

          true ->
            true
        end
      end)

    ambiguous_failures =
      Enum.map(ambiguous_lines, fn line ->
        %{"path" => path, "reason" => "ambiguous_decision_span", "line" => line}
      end)

    labels =
      sort_labels(
        status_labels(section.status) ++
          change_labels(changed_lines, changed_sites) ++
          if(ambiguous_lines != [], do: ["multiline_decision_span"], else: []) ++
          if(unsupported_entries != [], do: ["unsupported_in_changed_file"], else: []) ++
          if(excluded_entries != [], do: ["excluded_in_changed_file"], else: [])
      )

    entry = base_entry(section, changed_lines, changed_sites, labels)

    failures =
      unsupported_failures ++ excluded_failures ++ uncovered_failures ++ ambiguous_failures

    %{path: path, entry: entry, changed_sites: changed_sites, failures: failures}
  end

  defp location_failure(path, reason, entry) do
    %{
      "path" => path,
      "reason" => reason,
      "line" => entry["line"],
      "column" => entry["column"],
      "kind" => entry["kind"],
      "original_reason" => entry["reason"]
    }
  end

  defp base_entry(section, changed_lines, changed_sites, labels) do
    %{
      "path" => section.path,
      "old_path" => old_path(section),
      "status" => section.status,
      "changed_lines" => changed_lines,
      "changed_site_ids" => Enum.map(changed_sites, & &1["id"]),
      "classifications" => sort_labels(labels)
    }
  end

  defp sort_labels(labels), do: labels |> Enum.uniq() |> Enum.sort()

  defp old_path(%{status: status, old_path: old}),
    do: if(status in ["modified", "renamed"], do: old, else: nil)

  defp status_labels("renamed"), do: ["renamed_file"]
  defp status_labels("added"), do: ["added_file"]
  defp status_labels(_), do: []

  defp change_labels([], _sites), do: ["no_changed_lines"]

  defp change_labels(_lines, []), do: ["no_changed_executable_sites"]
  defp change_labels(_lines, _sites), do: ["changed_executable_sites"]

  defp default_scoped?(path) do
    Enum.any?(@default_source_extensions, &String.ends_with?(path, &1))
  end

  defp detect_multiline(section, sites, direct_lines, changed_lines, source_analysis) do
    Enum.reduce(changed_lines, [], fn line, acc ->
      cond do
        MapSet.member?(direct_lines, line) ->
          acc

        proven_non_executable?(source_analysis, line) ->
          acc

        true ->
          case find_enclosing_hunk(section.hunks, line) do
            nil ->
              acc

            hunk ->
              candidates =
                Enum.filter(sites, fn site ->
                  site["kind"] in @decision_kinds and site["line"] < line and
                    site["line"] >= hunk.new_start and site["line"] <= hunk_end(hunk)
                end)

              case candidates do
                [] ->
                  acc

                _ ->
                  nearest = candidates |> Enum.map(& &1["line"]) |> Enum.max()
                  nearest_sites = Enum.filter(candidates, &(&1["line"] == nearest))
                  acc ++ nearest_sites
              end
          end
      end
    end)
  end

  defp unaccounted_direct_evidence?(nil, _sites, _line), do: false

  defp unaccounted_direct_evidence?(%{spans: []}, _sites, _line), do: false

  defp unaccounted_direct_evidence?(%{spans: spans}, sites, line) do
    line_ids = MapSet.new(Enum.filter(sites, &(&1["line"] == line)), & &1["id"])

    Enum.any?(spans, fn {start_line, end_line} ->
      start_line <= line and line <= end_line and
        Enum.any?(sites, fn site ->
          site_line = site["line"]

          site_line >= start_line and site_line <= end_line and site_line != line and
            not MapSet.member?(line_ids, site["id"])
        end)
    end)
  end

  defp find_enclosing_hunk(hunks, line) do
    Enum.find(hunks, fn hunk -> line >= hunk.new_start and line <= hunk_end(hunk) end)
  end

  defp hunk_end(%{new_start: start, new_count: count}) do
    start + max(count, 0) - 1
  end

  # --- Verified source analysis and diff authenticity --------------------

  defp load_source_analyses(_report, nil, _freshness_failures, _touched_paths), do: {%{}, []}

  defp load_source_analyses(_report, _source_root, [_ | _], _touched_paths), do: {%{}, []}

  defp load_source_analyses(report, source_root, [], touched_paths) do
    report["files"]
    |> Enum.filter(&MapSet.member?(touched_paths, &1["path"]))
    |> Enum.reduce({%{}, []}, fn file, {analyses, failures} ->
      path = file["path"]
      absolute_path = Path.join(source_root, path)

      case File.read(absolute_path) do
        {:ok, content} ->
          if sha256(content) == file["sha256"] do
            case analyze_source(content) do
              {:ok, analysis} ->
                {Map.put(analyses, path, analysis), failures}

              {:error, reason} ->
                failure = %{
                  "path" => path,
                  "reason" => "source_verification_failed",
                  "detail" => "source analysis failed: #{inspect(reason)}"
                }

                {analyses, failures ++ [failure]}
            end
          else
            failure = %{
              "path" => path,
              "reason" => "source_verification_failed",
              "detail" => "source changed after provenance verification"
            }

            {analyses, failures ++ [failure]}
          end

        {:error, reason} ->
          failure = %{
            "path" => path,
            "reason" => "source_verification_failed",
            "detail" => "source read failed: #{inspect(reason)}"
          }

          {analyses, failures ++ [failure]}
      end
    end)
  end

  defp verify_diff_sources(_sections, analyses, _out_of_scope) when map_size(analyses) == 0,
    do: []

  defp verify_diff_sources(sections, analyses, out_of_scope) do
    Enum.flat_map(sections, fn section ->
      path = section.path

      cond do
        MapSet.member?(out_of_scope, path) ->
          []

        section.binary or section.status == "deleted" ->
          []

        not Map.has_key?(analyses, path) ->
          []

        true ->
          analysis = Map.fetch!(analyses, path)
          Enum.flat_map(section.hunks, &verify_hunk_new_side(path, &1, analysis))
      end
    end)
  end

  defp verify_hunk_new_side(path, hunk, analysis) do
    actual_lines = hunk.new_texts |> Map.keys() |> Enum.sort()

    expected_lines =
      if hunk.new_count == 0 do
        []
      else
        Enum.to_list(hunk.new_start..(hunk.new_start + hunk.new_count - 1))
      end

    range_failures =
      if actual_lines == expected_lines do
        []
      else
        [
          diff_source_failure(
            path,
            hunk.new_start,
            "hunk new-side line range does not match verified target source"
          )
        ]
      end

    content_failures =
      Enum.flat_map(Enum.sort(hunk.new_texts), fn {line, text} ->
        target = Enum.at(analysis.lines, line - 1)

        cond do
          is_nil(target) ->
            [diff_source_failure(path, line, "new-side line is outside verified target source")]

          String.trim_trailing(target, "\r") != text ->
            [
              diff_source_failure(
                path,
                line,
                "new-side diff content does not match verified target source"
              )
            ]

          true ->
            []
        end
      end)

    range_failures ++ content_failures
  end

  defp diff_source_failure(path, line, detail) do
    %{
      "path" => path,
      "reason" => "source_verification_failed",
      "line" => line,
      "detail" => detail
    }
  end

  defp analyze_source(source) do
    parsed =
      try do
        Code.string_to_quoted_with_comments(source, columns: true, token_metadata: true)
      rescue
        exception -> {:error, {:parse_exception, Exception.message(exception)}}
      catch
        kind, reason -> {:error, {kind, reason}}
      end

    case parsed do
      {:ok, ast, comments} ->
        lines = String.split(source, "\n", trim: false)
        comments_by_line = Enum.group_by(comments, & &1.line, &{&1.column, &1.text})
        literal_lines = literal_token_lines(source)
        spans = collect_expression_spans(ast)

        {:ok,
         %{
           lines: lines,
           comments: comments_by_line,
           literal_lines: literal_lines,
           spans: spans
         }}

      {:error, reason} ->
        {:error, reason}

      other ->
        {:error, {:unexpected_parse_result, other}}
    end
  end

  defp proven_non_executable?(nil, _line), do: false

  defp proven_non_executable?(
         %{lines: lines, comments: comments, literal_lines: literal_lines},
         line
       ) do
    case Enum.at(lines, line - 1) do
      text when is_binary(text) ->
        trimmed = String.trim(text)

        comment_only? =
          comments
          |> Map.get(line, [])
          |> Enum.any?(fn {_column, comment_text} ->
            trimmed == String.trim(comment_text)
          end)

        blank_code? =
          trimmed == "" and not is_nil(literal_lines) and
            not MapSet.member?(literal_lines, line)

        comment_only? or blank_code?

      _other ->
        false
    end
  end

  defp literal_token_lines(source) do
    try do
      case :elixir_tokenizer.tokenize(String.to_charlist(source), 1, []) do
        tuple when is_tuple(tuple) and tuple_size(tuple) > 4 and elem(tuple, 0) == :ok ->
          tokens = elem(tuple, 4)

          if is_list(tokens) do
            Enum.reduce(tokens, MapSet.new(), fn token, acc ->
              case token_span(token) do
                {start_line, end_line}
                when is_integer(start_line) and is_integer(end_line) and
                       end_line > start_line ->
                  Enum.reduce(start_line..end_line, acc, &MapSet.put(&2, &1))

                _other ->
                  acc
              end
            end)
          end

        _other ->
          nil
      end
    rescue
      _exception -> nil
    catch
      _kind, _reason -> nil
    end
  end

  defp token_span(token) when is_tuple(token) and tuple_size(token) >= 2 do
    type = elem(token, 0)
    location = elem(token, 1)

    case {type, location} do
      {:sigil, {line, _column, {end_line, _end_column}}}
      when is_integer(line) and is_integer(end_line) ->
        {line, end_line}

      {type, {line, _column, _extra}}
      when type in [:bin_heredoc, :list_heredoc] and is_integer(line) ->
        parts = if tuple_size(token) > 3, do: elem(token, 3), else: []
        {line, end_line_from_parts(line, parts)}

      {type, {line, _column, _extra}}
      when type in [:bin_string, :list_string] and is_integer(line) ->
        parts = if tuple_size(token) > 2, do: elem(token, 2), else: []
        {line, end_line_from_parts(line, parts)}

      {:atom, {line, _column, _extra}} when is_integer(line) ->
        value = if tuple_size(token) > 2, do: elem(token, 2), else: nil
        {line, line + newline_count_value(value)}

      _other ->
        nil
    end
  end

  defp token_span(_token), do: nil

  defp end_line_from_parts(line, parts) do
    parts
    |> List.wrap()
    |> Enum.reduce(line, fn part, current_line ->
      cond do
        is_binary(part) ->
          current_line + newline_count_value(part)

        is_tuple(part) and tuple_size(part) == 3 ->
          case elem(part, 1) do
            {end_line, _column, _extra} when is_integer(end_line) ->
              max(current_line, end_line)

            {end_line, _column} when is_integer(end_line) ->
              max(current_line, end_line)

            _other ->
              current_line
          end

        true ->
          current_line
      end
    end)
  end

  defp newline_count_value(value) when is_binary(value) do
    value |> :binary.matches("\n") |> length()
  end

  defp newline_count_value(value) when is_atom(value) do
    value |> Atom.to_string() |> newline_count_value()
  end

  defp newline_count_value(value) when is_list(value) do
    value |> to_string() |> newline_count_value()
  end

  defp newline_count_value(_value), do: 0

  @non_expression_forms [
    :__block__,
    :__aliases__,
    :def,
    :defp,
    :defmacro,
    :defmacrop,
    :defmodule,
    :defprotocol,
    :defimpl,
    :alias,
    :import,
    :require,
    :use,
    :@,
    :quote,
    :unquote,
    :unquote_splicing
  ]

  @span_metadata_keys [
    :do,
    :else,
    :end,
    :closing,
    :end_of_expression,
    :last,
    :parens,
    :opener
  ]

  defp collect_expression_spans(ast) do
    {_lines, spans} = collect_ast_span(ast, [])
    spans |> Enum.uniq() |> Enum.sort()
  end

  defp collect_ast_span({form, meta, args}, spans) do
    meta_lines = metadata_lines(meta)
    {form_lines, spans} = collect_ast_span(form, spans)
    {arg_lines, spans} = collect_ast_span(args, spans)
    all_lines = meta_lines ++ form_lines ++ arg_lines
    min_line = min_line(all_lines)
    max_line = max_line(all_lines)

    spans =
      if is_list(args) and form not in @non_expression_forms and is_integer(min_line) and
           is_integer(max_line) and max_line > min_line do
        [{min_line, max_line} | spans]
      else
        spans
      end

    {all_lines, spans}
  end

  defp collect_ast_span({left, right}, spans) do
    {left_lines, spans} = collect_ast_span(left, spans)
    {right_lines, spans} = collect_ast_span(right, spans)
    {left_lines ++ right_lines, spans}
  end

  defp collect_ast_span(list, spans) when is_list(list) do
    Enum.reduce(list, {[], spans}, fn item, {lines, spans} ->
      {item_lines, spans} = collect_ast_span(item, spans)
      {lines ++ item_lines, spans}
    end)
  end

  defp collect_ast_span(_other, spans), do: {[], spans}

  defp metadata_lines(meta) do
    Enum.flat_map(meta, fn
      {:line, line} when is_integer(line) ->
        [line]

      {key, value} when key in @span_metadata_keys ->
        metadata_value_lines(value)

      _other ->
        []
    end)
  end

  defp metadata_value_lines(value) when is_list(value) do
    Enum.flat_map(value, fn
      {:line, line} when is_integer(line) -> [line]
      {_key, nested} when is_list(nested) -> metadata_value_lines(nested)
      _other -> []
    end)
  end

  defp metadata_value_lines(value) when is_integer(value), do: [value]
  defp metadata_value_lines(_value), do: []

  defp min_line([]), do: nil
  defp min_line(lines), do: Enum.min(lines)

  defp max_line([]), do: nil
  defp max_line(lines), do: Enum.max(lines)

  defp sha256(content) do
    :crypto.hash(:sha256, content) |> Base.encode16(case: :lower)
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

    sections
  end

  defp parse_lines([], sections, current), do: {sections, current}

  defp parse_lines([line | rest], sections, current) do
    cond do
      line == "" ->
        parse_lines(rest, sections, current)

      String.starts_with?(line, "@@ ") ->
        current = current || raise(ArgumentError, "malformed diff: hunk without file header")

        unless current.old_marker and current.new_marker do
          raise ArgumentError, "malformed diff: missing file markers for hunk"
        end

        {rest, hunk} = parse_hunk_header(line, rest)
        parse_lines(rest, sections, %{current | hunks: [hunk | current.hunks]})

      String.starts_with?(line, "diff --git ") ->
        sections = finalize_if_needed(current, sections)
        parse_lines(rest, sections, section_from_git_header(line))

      String.starts_with?(line, "--- ") ->
        path = parse_header_path(String.replace_prefix(line, "--- ", ""), :old)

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
        path = parse_header_path(String.replace_prefix(line, "+++ ", ""), :new)

        parse_lines(rest, sections, %{
          current
          | new_path: path,
            new_marker: true,
            deleted: current.deleted or path == nil
        })

      String.starts_with?(line, "rename from ") ->
        path = rename_path!(String.replace_prefix(line, "rename from ", ""))
        current = current || new_section()
        parse_lines(rest, sections, %{current | old_path: path, renamed: true})

      String.starts_with?(line, "rename to ") ->
        path = rename_path!(String.replace_prefix(line, "rename to ", ""))
        current = current || new_section()
        parse_lines(rest, sections, %{current | new_path: path, renamed: true})

      String.starts_with?(line, "new file mode ") ->
        current = current || new_section()
        parse_lines(rest, sections, %{current | added: true})

      String.starts_with?(line, "deleted file mode ") ->
        current = current || new_section()
        parse_lines(rest, sections, %{current | deleted: true})

      String.starts_with?(line, "Binary files ") ->
        parse_lines(rest, sections, apply_binary_files_header(current, line))

      String.starts_with?(line, "GIT binary patch") ->
        raise ArgumentError, "malformed diff: unsupported binary patch"

      String.starts_with?(line, "index ") or String.starts_with?(line, "old mode ") or
        String.starts_with?(line, "new mode ") or
        String.starts_with?(line, "similarity index ") or
          String.starts_with?(line, "dissimilarity index ") ->
        parse_lines(rest, sections, current)

      true ->
        raise ArgumentError, "malformed diff: unrecognized line #{inspect(line)}"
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
      binary: false,
      from_git: false,
      old_marker: false,
      new_marker: false
    }
  end

  defp section_from_git_header(line) do
    rest = String.replace_prefix(line, "diff --git ", "")

    if String.contains?(rest, "\"") or String.contains?(rest, "\\") do
      raise ArgumentError, "malformed diff: ambiguous quoted or escaped header #{inspect(line)}"
    end

    case Regex.run(~r/\Aa\/(\S+) b\/(\S+)\z/, rest) do
      [_, old_path, new_path] ->
        old_path = validate_repo_path!(old_path, "diff")
        new_path = validate_repo_path!(new_path, "diff")

        %{
          new_section()
          | old_path: old_path,
            new_path: new_path,
            from_git: true
        }

      _ ->
        raise ArgumentError, "malformed diff: invalid git header #{inspect(line)}"
    end
  end

  defp parse_header_path(raw, side) do
    path = raw |> String.split("\t") |> hd() |> String.trim()

    cond do
      path == "/dev/null" ->
        nil

      path == "" ->
        raise ArgumentError, "malformed diff: empty path in file header"

      String.contains?(path, "\"") or String.contains?(path, "\\") ->
        raise ArgumentError,
              "malformed diff: ambiguous quoted or escaped path #{inspect(path)}"

      true ->
        path = strip_side_prefix(path, side)
        validate_repo_path!(path, "source")
    end
  end

  defp strip_side_prefix(path, :old), do: String.replace_prefix(path, "a/", "")
  defp strip_side_prefix(path, :new), do: String.replace_prefix(path, "b/", "")

  defp rename_path!(raw) do
    path = raw |> String.trim()

    if String.contains?(path, "\"") or String.contains?(path, "\\") do
      raise ArgumentError,
            "malformed diff: ambiguous quoted or escaped rename path #{inspect(path)}"
    end

    validate_repo_path!(path, "rename")
  end

  defp apply_binary_files_header(current, line) do
    captures = Regex.run(~r/\ABinary files (.+) and (.+) differ\z/, line)

    case captures do
      [_, old_raw, new_raw] ->
        old_path =
          binary_header_path!(old_raw, :old)

        new_path =
          binary_header_path!(new_raw, :new)

        section = current || new_section()
        %{section | old_path: old_path, new_path: new_path, binary: true}

      _ ->
        raise ArgumentError, "malformed diff: invalid binary marker #{inspect(line)}"
    end
  end

  defp binary_header_path!(raw, side) do
    path = raw |> String.trim()

    cond do
      path == "/dev/null" ->
        nil

      String.contains?(path, "\"") or String.contains?(path, "\\") ->
        raise ArgumentError,
              "malformed diff: ambiguous quoted or escaped path #{inspect(path)}"

      true ->
        path = strip_side_prefix(path, side)
        validate_repo_path!(path, "binary")
    end
  end

  defp validate_repo_path!(path, label) do
    valid? =
      is_binary(path) and path != "" and not String.starts_with?(path, "/") and
        not String.contains?(path, "\\") and not Regex.match?(~r/\A[A-Za-z]:/, path) and
        Enum.all?(String.split(path, "/"), fn segment ->
          segment not in ["", ".", ".."]
        end)

    unless valid? do
      raise ArgumentError,
            "malformed diff: unsafe or invalid #{label} path #{inspect(path)}"
    end

    path
  end

  defp finalize_if_needed(nil, sections), do: sections

  defp finalize_if_needed(section, sections) do
    [finalize_section(section) | sections]
  end

  defp finalize_section(section) do
    if section.old_marker != section.new_marker do
      raise ArgumentError, "malformed diff: missing file markers"
    end

    if section.renamed and (is_nil(section.old_path) or is_nil(section.new_path)) do
      raise ArgumentError, "malformed diff: incomplete rename headers"
    end

    if not section.renamed and not is_nil(section.old_path) and not is_nil(section.new_path) and
         section.old_path != section.new_path do
      raise ArgumentError,
            "malformed diff: inconsistent paths #{inspect(section.old_path)} -> #{inspect(section.new_path)}"
    end

    status = derive_status(section)

    path =
      case status do
        "deleted" -> section.old_path
        _ -> section.new_path || section.old_path
      end

    if is_nil(path) do
      raise ArgumentError, "malformed diff: section without file paths"
    end

    if status == "added" and is_nil(section.new_path) do
      raise ArgumentError, "malformed diff: added file without target path"
    end

    if status == "deleted" and is_nil(section.old_path) do
      raise ArgumentError, "malformed diff: deleted file without source path"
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
      binary: section.binary,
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

    {rest, added_entries, new_entries} =
      consume_hunk(rest, old_count, new_count, new_start, [], [])

    added_texts =
      Map.new(added_entries, fn {line, text} -> {line, text} end)

    new_texts =
      Map.new(new_entries, fn {line, text} -> {line, text} end)

    added_lines =
      added_entries
      |> Enum.map(&elem(&1, 0))
      |> Enum.uniq()
      |> Enum.sort()

    {rest,
     %{
       new_start: new_start,
       new_count: new_count,
       added_lines: added_lines,
       added_texts: added_texts,
       new_texts: new_texts
     }}
  end

  defp parse_count(""), do: 1
  defp parse_count(value), do: String.to_integer(value)

  defp consume_hunk(rest, 0, 0, _new_line, added, new_entries) do
    {rest, Enum.reverse(added), Enum.reverse(new_entries)}
  end

  defp consume_hunk([], _old_remaining, _new_remaining, _new_line, _added, _new_entries) do
    raise ArgumentError, "malformed diff: truncated hunk body"
  end

  defp consume_hunk(
         [line | rest],
         old_remaining,
         new_remaining,
         new_line,
         added,
         new_entries
       ) do
    cond do
      String.starts_with?(line, "\\") ->
        consume_hunk(rest, old_remaining, new_remaining, new_line, added, new_entries)

      String.starts_with?(line, "+") ->
        if new_remaining <= 0 do
          raise ArgumentError, "malformed diff: unexpected added line in hunk"
        end

        text = binary_part(line, 1, byte_size(line) - 1)

        consume_hunk(
          rest,
          old_remaining,
          new_remaining - 1,
          new_line + 1,
          [
            {new_line, text} | added
          ],
          [{new_line, text} | new_entries]
        )

      String.starts_with?(line, "-") ->
        if old_remaining <= 0 do
          raise ArgumentError, "malformed diff: unexpected removed line in hunk"
        end

        consume_hunk(
          rest,
          old_remaining - 1,
          new_remaining,
          new_line,
          added,
          new_entries
        )

      line == "" or String.starts_with?(line, " ") ->
        if old_remaining <= 0 or new_remaining <= 0 do
          raise ArgumentError, "malformed diff: unexpected context line in hunk"
        end

        text =
          case line do
            "" -> ""
            _ -> binary_part(line, 1, byte_size(line) - 1)
          end

        consume_hunk(
          rest,
          old_remaining - 1,
          new_remaining - 1,
          new_line + 1,
          added,
          [{new_line, text} | new_entries]
        )

      true ->
        raise ArgumentError, "malformed diff: unexpected line in hunk"
    end
  end
end
