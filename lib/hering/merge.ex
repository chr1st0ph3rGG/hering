defmodule Hering.Merge do
  @moduledoc """
  Shard aggregation for canonical Hering reports.

  Reports are merged by summing raw hit counts per site ID and rebuilding the
  canonical report with explicit aggregated completeness; percentages from the
  input summaries are ignored and recomputed from the summed integer counts.
  Completeness aggregation is conservative per metric: any `"incomplete"`
  shard yields `"incomplete"`, otherwise any `"unknown"` yields `"unknown"`,
  and only all-`"complete"` shards yield `"complete"`. The result is independent
  of the order in which reports are passed.

  Reports must describe the same source: file sets and SHA256 hashes,
  site inventories (site IDs, spans, kinds, outcomes), and
  `unsupported`/`excluded` metadata must match. Reports without a `"result"`
  key remain without one; a `"result"` key on shards (as produced by the
  contract adapter) is dropped. Optional build metadata is preserved when all
  shards agree; legacy all-absent shards stay compatible; mixed or mismatched
  build context fails closed with `{:build_mismatch, field}`.
  """

  alias Hering.Report

  @spec merge([map()]) :: {:ok, map()} | {:error, term()}
  def merge(reports) when is_list(reports) do
    cond do
      reports == [] ->
        {:error, :no_reports}

      true ->
        with :ok <- validate_reports(reports),
             {:ok, files} <- merge_files(reports),
             {:ok, sites} <- merge_sites(reports),
             {:ok, unsupported} <- merge_locations(reports, "unsupported"),
             {:ok, excluded} <- merge_locations(reports, "excluded"),
             {:ok, completeness} <- merge_completeness(reports),
             {:ok, provenance} <- merge_provenance(reports),
             {:ok, build} <- merge_build(reports) do
          try do
            report = Report.build(files, sites, unsupported, excluded, completeness)

            report =
              case provenance do
                nil ->
                  report

                prov ->
                  Report.put_provenance(report, prov["scope"],
                    instrumentation: prov["instrumentation"]
                  )
              end

            report =
              case build do
                nil -> report
                build_identity -> Report.put_build(report, build_identity)
              end

            {:ok, report}
          rescue
            exception in ArgumentError ->
              {:error, {:invalid_report, Exception.message(exception)}}
          end
        end
    end
  end

  def merge(other), do: {:error, {:invalid_report, other}}

  defp validate_reports(reports) do
    Enum.reduce_while(reports, :ok, fn report, :ok ->
      case validate_report(report) do
        :ok -> {:cont, :ok}
        {:error, _reason} = error -> {:halt, error}
      end
    end)
  end

  defp validate_report(report) when not is_map(report), do: {:error, {:invalid_report, report}}

  defp validate_report(report) do
    schema = Map.get(report, "schema_version")

    cond do
      schema != 1 ->
        {:error, {:unsupported_schema_version, schema}}

      not is_list(Map.get(report, "files")) ->
        {:error, {:invalid_report, :files}}

      not is_list(Map.get(report, "sites")) ->
        {:error, {:invalid_report, :sites}}

      not is_list(Map.get(report, "unsupported", [])) ->
        {:error, {:invalid_report, :unsupported}}

      not is_list(Map.get(report, "excluded", [])) ->
        {:error, {:invalid_report, :excluded}}

      true ->
        with :ok <- validate_completeness(report),
             :ok <- validate_inventory(report) do
          validate_canonical_metadata(report)
        end
    end
  end

  # Reuse the canonical Report validator for metadata (files, sites,
  # unsupported/excluded locations, completeness consistency and provenance)
  # without letting a shard's derived summary block aggregation: merge ignores
  # shard summaries and recomputes them from summed sites.
  defp validate_canonical_metadata(report) do
    try do
      synthetic =
        Report.build(
          report["files"],
          report["sites"],
          Map.get(report, "unsupported", []),
          Map.get(report, "excluded", []),
          report["completeness"]
        )

      canonical =
        case Map.fetch(report, "provenance") do
          {:ok, provenance} -> Map.put(synthetic, "provenance", provenance)
          :error -> synthetic
        end

      canonical =
        case Map.fetch(report, "build") do
          {:ok, build} -> Map.put(canonical, "build", build)
          :error -> canonical
        end

      _validated = Report.validate!(canonical)
      :ok
    rescue
      exception in ArgumentError ->
        {:error, {:invalid_report, Exception.message(exception)}}
    end
  end

  @metrics ~w(line statement function branch condition)
  @completeness_values ~w(complete incomplete unknown)

  defp validate_completeness(report) do
    completeness = Map.get(report, "completeness")

    if not is_map(completeness) do
      {:error, {:invalid_report, {:completeness, completeness}}}
    else
      keys = Map.keys(completeness)
      missing = @metrics -- keys
      unknown = keys -- @metrics

      invalid_value =
        Enum.find(@metrics, fn metric ->
          not (is_binary(completeness[metric]) and completeness[metric] in @completeness_values)
        end)

      unsupported = Map.get(report, "unsupported", [])

      contradicted =
        if is_list(unsupported) do
          Enum.find(@metrics, fn metric ->
            completeness[metric] == "complete" and
              Enum.any?(unsupported, fn
                %{"kind" => kind} -> kind == metric
                _other -> false
              end)
          end)
        end

      cond do
        missing != [] or unknown != [] ->
          {:error, {:invalid_report, {:completeness_keys, missing, unknown}}}

        invalid_value != nil ->
          {:error, {:invalid_report, {:completeness_value, invalid_value}}}

        contradicted != nil ->
          {:error, {:invalid_report, {:completeness_contradiction, contradicted}}}

        true ->
          :ok
      end
    end
  end

  defp validate_inventory(report) do
    report
    |> Map.get("sites")
    |> Enum.reduce_while({:ok, MapSet.new()}, fn site, {:ok, seen} ->
      case validate_site(site) do
        {:ok, id} ->
          if MapSet.member?(seen, id) do
            {:halt, {:error, {:duplicate_site_id, id}}}
          else
            {:cont, {:ok, MapSet.put(seen, id)}}
          end

        {:error, _reason} = error ->
          {:halt, error}
      end
    end)
    |> case do
      {:ok, _seen} -> :ok
      error -> error
    end
  end

  defp validate_site(%{"id" => id, "hits" => hits}) when is_binary(id) and id != "" do
    cond do
      not is_integer(hits) or hits < 0 -> {:error, {:invalid_hits, id, hits}}
      true -> {:ok, id}
    end
  end

  defp validate_site(site), do: {:error, {:invalid_report, {:invalid_site, site}}}

  defp merge_provenance(reports) do
    provenances = Enum.map(reports, &Map.get(&1, "provenance"))

    cond do
      Enum.all?(provenances, &is_nil/1) ->
        {:ok, nil}

      Enum.any?(provenances, &is_nil/1) ->
        {:error, {:provenance_mismatch, "provenance"}}

      true ->
        [first | rest] = provenances

        mismatch =
          Enum.find_value(rest, fn other ->
            keys =
              (Map.keys(first) ++ Map.keys(other))
              |> Enum.uniq()
              |> Enum.sort()

            Enum.find(keys, fn key -> Map.get(first, key) != Map.get(other, key) end)
          end)

        case mismatch do
          nil -> {:ok, first}
          key -> {:error, {:provenance_mismatch, key}}
        end
    end
  end

  defp merge_build(reports) do
    builds = Enum.map(reports, &Map.get(&1, "build"))

    cond do
      Enum.all?(builds, &is_nil/1) ->
        {:ok, nil}

      Enum.any?(builds, &is_nil/1) ->
        {:error, {:build_mismatch, "build"}}

      true ->
        normalized =
          try do
            Enum.map(builds, &Report.normalize_build_identity!/1)
          rescue
            exception in ArgumentError ->
              {:error, {:invalid_report, Exception.message(exception)}}
          end

        case normalized do
          {:error, _reason} = error ->
            error

          [first | rest] ->
            fields = ["runtime", "hering", "lock", "compile_config"]

            mismatch =
              Enum.find(fields, fn field ->
                Enum.any?(rest, fn other -> other["context"][field] != first["context"][field] end)
              end)

            cond do
              mismatch != nil ->
                {:error, {:build_mismatch, mismatch}}

              Enum.any?(rest, &(&1["fingerprint"] != first["fingerprint"])) ->
                {:error, {:build_mismatch, "fingerprint"}}

              true ->
                {:ok, first}
            end
        end
    end
  end

  defp merge_completeness(reports) do
    completeness =
      Map.new(@metrics, fn metric ->
        states = Enum.map(reports, &Map.fetch!(&1["completeness"], metric))

        state =
          cond do
            "incomplete" in states -> "incomplete"
            "unknown" in states -> "unknown"
            true -> "complete"
          end

        {metric, state}
      end)

    {:ok, completeness}
  end

  defp merge_files(reports) do
    reports
    |> Enum.reduce_while({:ok, []}, fn report, {:ok, acc} ->
      case file_map(report) do
        {:ok, map} -> {:cont, {:ok, [map | acc]}}
        {:error, _reason} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, maps} ->
        [first | rest] = Enum.reverse(maps)

        case compare_file_maps(first, rest) do
          :ok ->
            files =
              first
              |> Enum.map(fn {path, sha} -> %{"path" => path, "sha256" => sha} end)
              |> Enum.sort_by(& &1["path"])

            {:ok, files}

          {:error, _reason} = error ->
            error
        end

      error ->
        error
    end
  end

  defp file_map(report) do
    report
    |> Map.get("files")
    |> Enum.reduce_while({:ok, %{}}, fn
      %{"path" => path, "sha256" => sha} = file, {:ok, acc}
      when is_binary(path) and is_binary(sha) ->
        if Map.has_key?(acc, path) do
          {:halt, {:error, {:invalid_report, {:duplicate_file, path}}}}
        else
          _ = file
          {:cont, {:ok, Map.put(acc, path, sha)}}
        end

      file, _acc ->
        {:halt, {:error, {:invalid_report, {:invalid_file, file}}}}
    end)
  end

  defp compare_file_maps(_first, []), do: :ok

  defp compare_file_maps(first, [other | rest]) do
    paths = Enum.uniq(Map.keys(first) ++ Map.keys(other)) |> Enum.sort()

    mismatch =
      Enum.find_value(paths, fn path ->
        cond do
          not Map.has_key?(first, path) or not Map.has_key?(other, path) ->
            {:file_set_mismatch, path}

          Map.fetch!(first, path) != Map.fetch!(other, path) ->
            hashes = Enum.uniq([Map.fetch!(first, path), Map.fetch!(other, path)]) |> Enum.sort()
            {:source_hash_mismatch, path, hashes}

          true ->
            nil
        end
      end)

    case mismatch do
      nil -> compare_file_maps(first, rest)
      error -> {:error, error}
    end
  end

  defp merge_sites(reports) do
    reports
    |> Enum.map(&inventory_map/1)
    |> case do
      [first | rest] ->
        with :ok <- compare_inventories(first, rest) do
          totals = sum_hits(reports)
          sites = Enum.map(first.sites, &Map.put(&1, "hits", Map.fetch!(totals, &1["id"])))
          {:ok, sites}
        end
    end
  end

  defp inventory_map(report) do
    sites = Map.get(report, "sites", [])

    metadata =
      Map.new(sites, fn %{"id" => id} = site -> {id, Map.delete(site, "hits")} end)

    %{metadata: metadata, sites: sites}
  end

  defp compare_inventories(_first, []), do: :ok

  defp compare_inventories(first, [other | rest]) do
    ids = Enum.uniq(Map.keys(first.metadata) ++ Map.keys(other.metadata)) |> Enum.sort()

    mismatch =
      Enum.find_value(ids, fn id ->
        cond do
          not Map.has_key?(first.metadata, id) or not Map.has_key?(other.metadata, id) ->
            id

          Map.fetch!(first.metadata, id) != Map.fetch!(other.metadata, id) ->
            id

          true ->
            nil
        end
      end)

    case mismatch do
      nil -> compare_inventories(first, rest)
      id -> {:error, {:inventory_mismatch, id}}
    end
  end

  defp sum_hits(reports) do
    Enum.reduce(reports, %{}, fn report, acc ->
      Enum.reduce(Map.get(report, "sites", []), acc, fn site, acc ->
        Map.update(acc, site["id"], site["hits"], &(&1 + site["hits"]))
      end)
    end)
  end

  defp merge_locations(reports, key) do
    lists =
      Enum.map(reports, fn report ->
        report
        |> Map.get(key, [])
        |> Enum.map(&normalize_location/1)
        |> Enum.sort_by(fn
          %{
            "file" => file,
            "line" => line,
            "column" => column,
            "kind" => kind,
            "reason" => reason
          }
          when is_binary(file) and is_integer(line) and is_integer(column) and is_binary(kind) and
                 is_binary(reason) ->
            {file, line, column, kind, reason}

          other ->
            throw({:invalid_location, other})
        end)
      end)

    first = hd(lists)

    if Enum.all?(lists, &(&1 == first)) do
      {:ok, first}
    else
      {:error, {:metadata_conflict, key}}
    end
  catch
    {:invalid_location, other} -> {:error, {:invalid_report, {:invalid_location, key, other}}}
  end

  defp normalize_location(location) when is_map(location), do: location
  defp normalize_location(other), do: other
end
