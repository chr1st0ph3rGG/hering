defmodule Hering.Report do
  @moduledoc """
  Canonical coverage report (schema version 1).

  The report is a plain map with string keys, matching the JSON schema in
  `docs/SPEC.md`: `schema_version` (development schema version 1),
  `files`, `sites`, `unsupported`, `excluded`, `summary` and the mandatory
  per-metric `completeness` map (`complete` / `incomplete` / `unknown`).
  Counts are exact integers; percentages are derived only and are `nil` for a
  zero denominator. `build/4` produces conservative completeness claims
  (`incomplete` for metrics with unsupported entries, otherwise `unknown`) and
  never returns `complete`; explicit complete evidence must be supplied with
  `build/5`.
  """

  alias Hering.Site

  @schema_version 1
  @report_keys ~w(schema_version files sites unsupported excluded summary completeness)
  @summary_keys ~w(covered total percent)
  @completeness_values ~w(complete incomplete unknown)
  @site_keys ~w(id file line column kind outcome hits)
  @location_keys ~w(file line column kind reason)
  @file_keys ~w(path sha256)
  @hex64 ~r/\A[0-9a-f]{64}\z/

  @type report :: map()

  @doc """
  Builds a canonical report from file entries, sites and location lists.

  Raises `ArgumentError` for invalid metadata, including duplicate site IDs,
  non-integer counters and paths that are not relative POSIX paths. Output
  arrays are sorted deterministically.
  """
  @spec build([map()], [map() | Site.t()], [map()], [map()]) :: report()
  def build(files, sites, unsupported, excluded)
      when is_list(files) and is_list(sites) and is_list(unsupported) and is_list(excluded) do
    files = normalize_files(files)
    file_paths = MapSet.new(files, & &1["path"])
    sites = normalize_sites(sites, file_paths)
    unsupported = normalize_locations(unsupported, "unsupported", file_paths)
    excluded = normalize_locations(excluded, "excluded", file_paths)
    build_normalized(files, sites, unsupported, excluded, default_completeness(unsupported))
  end

  @doc """
  Builds a canonical schema-v1 report with explicit per-metric completeness.

  `completeness` must contain exactly the five standard metrics with values
  `"complete"`, `"incomplete"` or `"unknown"`. A metric marked `"complete"`
  contradicted by an `unsupported` entry of the same kind is rejected; explicit
  `excluded` locations are declared scope and do not by themselves forbid a
  complete claim for the measured scope.
  """
  @spec build([map()], [map() | Site.t()], [map()], [map()], map()) :: report()
  def build(files, sites, unsupported, excluded, completeness)
      when is_list(files) and is_list(sites) and is_list(unsupported) and is_list(excluded) and
             is_map(completeness) do
    files = normalize_files(files)
    file_paths = MapSet.new(files, & &1["path"])
    sites = normalize_sites(sites, file_paths)
    unsupported = normalize_locations(unsupported, "unsupported", file_paths)
    excluded = normalize_locations(excluded, "excluded", file_paths)
    completeness = normalize_completeness!(completeness, unsupported)
    build_normalized(files, sites, unsupported, excluded, completeness)
  end

  def build(_files, _sites, _unsupported, _excluded, completeness) do
    raise ArgumentError, "invalid completeness: expected a map, got: #{inspect(completeness)}"
  end

  defp build_normalized(files, sites, unsupported, excluded, completeness) do
    %{
      "schema_version" => @schema_version,
      "files" => Enum.sort_by(files, & &1["path"]),
      "sites" =>
        Enum.sort_by(sites, fn s ->
          {s["file"], s["line"], s["column"], s["kind"], s["outcome"] || "", s["id"]}
        end),
      "unsupported" =>
        Enum.sort_by(unsupported, fn l ->
          {l["file"], l["line"], l["column"], l["kind"], l["reason"]}
        end),
      "excluded" =>
        Enum.sort_by(excluded, fn l ->
          {l["file"], l["line"], l["column"], l["kind"], l["reason"]}
        end),
      "summary" => summarize(sites),
      "completeness" => completeness
    }
  end

  @doc """
  Validates and normalizes a canonical schema-v1 report.

  Requires `schema_version` (1), `files`, `sites`, `unsupported`, `excluded`,
  `summary` and `completeness` (the adapter-only optional `"result"` key is
  preserved). Metadata is validated and arrays are normalized through the same
  canonical rules as `build/4`; completeness must contain exactly the five
  standard metrics with valid values, and a `complete` claim contradicted by
  an `unsupported` entry of the same metric is rejected. The supplied summary
  must already agree with the site inventory (counts exactly, percentages
  within `1.0e-9`) and contain all five standard metrics with `nil`
  percentages for zero denominators. Raises `ArgumentError` for any invalid,
  missing, duplicated or inconsistent input. The optional `"result"` value is
  never used as coverage evidence.
  """
  @spec validate!(map()) :: report()
  def validate!(report) when is_map(report) do
    report = stringify_top_keys(report)
    require_report_fields!(report)
    validate_schema_version!(report["schema_version"])

    files = fetch_report_list!(report, "files")
    sites = fetch_report_list!(report, "sites")
    unsupported = fetch_report_list!(report, "unsupported")
    excluded = fetch_report_list!(report, "excluded")
    summary = fetch_report_summary!(report)
    completeness = fetch_report_completeness!(report)

    canonical = build(files, sites, unsupported, excluded, completeness)
    validate_summary!(summary, canonical["summary"])

    if Map.has_key?(report, "result") do
      Map.put(canonical, "result", report["result"])
    else
      canonical
    end
  end

  def validate!(other) do
    raise ArgumentError, "invalid report: expected a map, got: #{inspect(other)}"
  end

  @doc """
  Builds a canonical file entry with a relative path and SHA256 of the
  original source bytes.
  """
  @spec file(String.t(), binary()) :: map()
  def file(path, content) when is_binary(path) and is_binary(content) do
    validate_path!(path, "file")
    digest = :crypto.hash(:sha256, content) |> Base.encode16(case: :lower)
    %{"path" => path, "sha256" => digest}
  end

  @doc """
  Writes the canonical report as deterministic JSON with a trailing newline.

  Returns `:ok` or `{:error, term}`.
  """
  @spec write(report(), Path.t()) :: :ok | {:error, term()}
  def write(report, path) when is_map(report) and is_binary(path) do
    try do
      File.write(path, JSON.encode!(report) <> "\n")
    rescue
      exception -> {:error, exception}
    end
  end

  defp stringify_top_keys(map) do
    Map.new(map, fn
      {key, value} when is_atom(key) -> {Atom.to_string(key), value}
      {key, value} when is_binary(key) -> {key, value}
      {key, _value} -> raise ArgumentError, "invalid report key: #{inspect(key)}"
    end)
  end

  defp require_report_fields!(report) do
    keys = Map.keys(report)
    missing = @report_keys -- keys
    extra = keys -- (@report_keys ++ ["result"])

    if missing != [] or extra != [] do
      raise ArgumentError,
            "invalid report: missing fields #{inspect(Enum.sort(missing))}, unknown fields #{inspect(Enum.sort(extra))}"
    end
  end

  defp validate_schema_version!(1), do: :ok

  defp validate_schema_version!(other) do
    raise ArgumentError,
          "invalid report schema_version: expected integer 1, got: #{inspect(other)}"
  end

  defp fetch_report_list!(report, key) do
    case Map.fetch!(report, key) do
      list when is_list(list) ->
        list

      other ->
        raise ArgumentError, "report #{key} must be a list, got: #{inspect(other)}"
    end
  end

  defp fetch_report_completeness!(report) do
    case Map.fetch!(report, "completeness") do
      completeness when is_map(completeness) ->
        completeness

      other ->
        raise ArgumentError, "report completeness must be a map, got: #{inspect(other)}"
    end
  end

  defp fetch_report_summary!(report) do
    case Map.fetch!(report, "summary") do
      summary when is_map(summary) ->
        summary

      other ->
        raise ArgumentError, "report summary must be a map, got: #{inspect(other)}"
    end
  end

  defp validate_summary!(summary, expected_summary) do
    metric_kinds = Site.kinds()
    summary_keys = Map.keys(summary)
    missing = metric_kinds -- summary_keys
    unknown = summary_keys -- metric_kinds

    if missing != [] do
      raise ArgumentError, "report summary is missing metrics: #{inspect(missing)}"
    end

    if unknown != [] do
      raise ArgumentError, "report summary contains unknown metrics: #{inspect(unknown)}"
    end

    Enum.each(metric_kinds, fn metric ->
      validate_summary_entry!(
        metric,
        Map.fetch!(summary, metric),
        Map.fetch!(expected_summary, metric)
      )
    end)
  end

  defp validate_summary_entry!(metric, entry, expected) when is_map(entry) do
    keys = Map.keys(entry)
    missing = @summary_keys -- keys
    unknown = keys -- @summary_keys

    if missing != [] or unknown != [] do
      raise ArgumentError,
            "invalid summary entry for #{metric}: missing keys #{inspect(missing)}, unknown keys #{inspect(unknown)}"
    end

    covered = entry["covered"]
    total = entry["total"]
    percent = entry["percent"]

    unless is_integer(covered) and covered >= 0 and is_integer(total) and total >= 0 and
             covered <= total do
      raise ArgumentError,
            "invalid summary entry for #{metric}: covered/total must be non-negative integers with covered <= total, got #{inspect({covered, total})}"
    end

    if covered != expected["covered"] or total != expected["total"] do
      raise ArgumentError,
            "report summary for #{metric} is inconsistent with sites: " <>
              "summary=#{inspect(entry)}, sites=#{inspect(expected)}"
    end

    validate_summary_percent!(metric, percent, total, expected["percent"])
  end

  defp validate_summary_entry!(metric, entry, _expected) do
    raise ArgumentError,
          "invalid summary entry for #{metric}: expected a map, got: #{inspect(entry)}"
  end

  defp validate_summary_percent!(metric, percent, 0, _expected_percent) do
    if is_nil(percent) do
      :ok
    else
      raise ArgumentError,
            "report summary for #{metric}: percent must be null for zero denominator, got: #{inspect(percent)}"
    end
  end

  defp validate_summary_percent!(metric, percent, total, expected_percent) do
    cond do
      is_nil(percent) ->
        raise ArgumentError,
              "report summary for #{metric}: percent must be a number for total #{total}, got nil"

      not is_number(percent) ->
        raise ArgumentError,
              "invalid summary percent for #{metric}: expected a number, got: #{inspect(percent)}"

      abs(percent - expected_percent) >= 1.0e-9 ->
        raise ArgumentError,
              "report summary percent for #{metric} is inconsistent with sites: " <>
                "summary=#{inspect(percent)}, sites=#{inspect(expected_percent)}"

      true ->
        :ok
    end
  end

  defp normalize_files(files) do
    files
    |> Enum.map(&normalize_file/1)
    |> reject_duplicates(& &1["path"], "duplicate file path")
  end

  defp normalize_file(%{} = file) do
    file = stringify_keys(file)
    require_exact_keys!(file, @file_keys, "file")
    validate_path!(file["path"], "file")

    unless is_binary(file["sha256"]) and Regex.match?(@hex64, file["sha256"]) do
      raise ArgumentError,
            "invalid file sha256 for #{inspect(file["path"])}: expected 64 lowercase hex characters"
    end

    Map.take(file, @file_keys)
  end

  defp normalize_file(other) do
    raise ArgumentError, "invalid file entry: expected a map, got #{inspect(other)}"
  end

  defp normalize_sites(sites, file_paths) do
    sites
    |> Enum.map(&normalize_site(&1, file_paths))
    |> reject_duplicates(& &1["id"], "duplicate site id")
  end

  defp normalize_site(%Site{} = site, file_paths) do
    site |> Map.from_struct() |> normalize_site(file_paths)
  end

  defp normalize_site(%{} = site, file_paths) do
    site = stringify_keys(site)
    require_exact_keys!(site, @site_keys, "site")
    validate_site_fields!(site, file_paths)
    Map.take(site, @site_keys)
  end

  defp normalize_site(other, _file_paths) do
    raise ArgumentError, "invalid site: expected a map or Hering.Site, got #{inspect(other)}"
  end

  defp validate_site_fields!(site, file_paths) do
    validate_id!(site["id"])
    validate_file_ref!(site["file"], file_paths, "site")
    validate_positive_integer!(site["line"], "site line")
    validate_positive_integer!(site["column"], "site column")

    unless site["kind"] in Site.kinds() do
      raise ArgumentError, "invalid site kind: #{inspect(site["kind"])}"
    end

    unless is_nil(site["outcome"]) or (is_binary(site["outcome"]) and site["outcome"] != "") do
      raise ArgumentError, "invalid site outcome: #{inspect(site["outcome"])}"
    end

    validate_non_negative_integer!(site["hits"], "site hits")
  end

  defp normalize_locations(locations, label, file_paths) do
    locations
    |> Enum.map(&normalize_location(&1, label, file_paths))
  end

  defp normalize_location(%{} = location, label, file_paths) do
    location = stringify_keys(location)
    require_exact_keys!(location, @location_keys, label)
    validate_file_ref!(location["file"], file_paths, label)
    validate_positive_integer!(location["line"], "#{label} line")
    validate_positive_integer!(location["column"], "#{label} column")

    unless location["kind"] in Site.kinds() do
      raise ArgumentError, "invalid #{label} kind: #{inspect(location["kind"])}"
    end

    unless is_binary(location["reason"]) and location["reason"] != "" do
      raise ArgumentError, "invalid #{label} reason: #{inspect(location["reason"])}"
    end

    Map.take(location, @location_keys)
  end

  defp normalize_location(other, label, _file_paths) do
    raise ArgumentError, "invalid #{label} entry: expected a map, got #{inspect(other)}"
  end

  defp validate_id!(id) do
    unless is_binary(id) and id != "" do
      raise ArgumentError, "invalid site id: #{inspect(id)}"
    end
  end

  defp validate_file_ref!(path, file_paths, label) do
    validate_path!(path, label)

    unless MapSet.member?(file_paths, path) do
      raise ArgumentError, "#{label} references unknown file: #{inspect(path)}"
    end
  end

  defp validate_path!(path, label) do
    valid? =
      is_binary(path) and path != "" and not String.starts_with?(path, "/") and
        not String.contains?(path, "\\") and not Regex.match?(~r/\A[A-Za-z]:/, path) and
        Enum.all?(String.split(path, "/"), fn segment ->
          segment not in ["", ".", ".."]
        end)

    unless valid? do
      raise ArgumentError,
            "invalid #{label} path #{inspect(path)}: expected a normalized relative POSIX path"
    end
  end

  defp validate_positive_integer!(value, label) do
    unless is_integer(value) and value > 0 do
      raise ArgumentError, "invalid #{label}: expected a positive integer, got #{inspect(value)}"
    end
  end

  defp validate_non_negative_integer!(value, label) do
    unless is_integer(value) and value >= 0 do
      raise ArgumentError,
            "invalid #{label}: expected a non-negative integer, got #{inspect(value)}"
    end
  end

  defp require_exact_keys!(map, keys, label) do
    stringified = Map.keys(map)

    missing = keys -- stringified
    extra = stringified -- keys

    if missing != [] or extra != [] do
      raise ArgumentError,
            "invalid #{label} metadata: missing keys #{inspect(missing)}, unknown keys #{inspect(extra)}"
    end
  end

  defp stringify_keys(%{} = map) do
    Map.new(map, fn
      {key, value} when is_atom(key) -> {Atom.to_string(key), value}
      {key, value} when is_binary(key) -> {key, value}
      {key, _value} -> raise ArgumentError, "invalid metadata key: #{inspect(key)}"
    end)
  end

  defp reject_duplicates(items, key_fun, message) do
    items
    |> Enum.reduce(%{}, fn item, seen ->
      key = key_fun.(item)

      if Map.has_key?(seen, key) do
        raise ArgumentError, "#{message}: #{inspect(key)}"
      end

      Map.put(seen, key, item)
    end)
    |> Map.values()
  end

  defp default_completeness(unsupported) do
    Map.new(Site.kinds(), fn metric ->
      value =
        if Enum.any?(unsupported, &(&1["kind"] == metric)) do
          "incomplete"
        else
          "unknown"
        end

      {metric, value}
    end)
  end

  defp normalize_completeness!(completeness, unsupported) do
    completeness = stringify_keys(completeness)
    keys = Map.keys(completeness)
    metrics = Site.kinds()
    missing = metrics -- keys
    unknown = keys -- metrics

    if missing != [] or unknown != [] do
      raise ArgumentError,
            "invalid completeness metadata: missing metrics #{inspect(Enum.sort(missing))}, unknown metrics #{inspect(Enum.sort(unknown))}"
    end

    normalized =
      Map.new(metrics, fn metric ->
        value = Map.fetch!(completeness, metric)

        unless is_binary(value) and value in @completeness_values do
          raise ArgumentError,
                "invalid completeness value for #{metric}: expected one of #{inspect(@completeness_values)}, got: #{inspect(value)}"
        end

        if value == "complete" and Enum.any?(unsupported, &(&1["kind"] == metric)) do
          raise ArgumentError,
                "contradictory completeness for #{metric}: complete claimed with unsupported entries present"
        end

        {metric, value}
      end)

    normalized
  end

  defp summarize(sites) do
    Map.new(Site.kinds(), fn kind ->
      items = Enum.filter(sites, &(&1["kind"] == kind))
      total = length(items)
      covered = Enum.count(items, &(&1["hits"] > 0))
      percent = if total == 0, do: nil, else: 100 * covered / total

      {kind, %{"covered" => covered, "total" => total, "percent" => percent}}
    end)
  end
end
