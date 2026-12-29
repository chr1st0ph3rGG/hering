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
  @optional_report_keys ~w(result provenance)
  @provenance_keys ~w(schema_version instrumentation scope snapshot)
  @scope_keys ~w(mode files roots extensions exclusions)
  @summary_keys ~w(covered total percent)
  @completeness_values ~w(complete incomplete unknown)
  @site_keys ~w(id file line column kind outcome hits)
  @location_keys ~w(file line column kind reason)
  @file_keys ~w(path sha256)
  @hex64 ~r/\A[0-9a-f]{64}\z/

  @doc """
  Returns the accepted instrumentation identity (name, version and config)
  bound into report provenance.
  """
  @spec instrumentation_identity() :: map()
  def instrumentation_identity do
    %{
      "name" => "hering",
      "version" => "1",
      "config" => %{
        "parser" => "elixir",
        "syntax_columns" => true,
        "metric_kinds" => Enum.sort(Site.kinds())
      }
    }
  end

  @doc """
  Builds and attaches canonical provenance for `scope` to a report.

  The snapshot identity is a deterministic digest over the canonical source
  manifest (`files`), instrumentation identity and normalized scope.
  """
  @spec put_provenance(report(), map(), keyword()) :: report()
  def put_provenance(report, scope, opts \\ []) when is_map(report) and is_map(scope) do
    report = validate!(report) |> Map.delete("provenance")
    provenance = build_provenance(report["files"], scope, opts)
    normalize_provenance!(provenance, report["files"])
    Map.put(report, "provenance", provenance)
  end

  @doc """
  Returns the canonical snapshot identity (`sha256` hex) for `scope`, or
  `nil` when the report has no provenance.
  """
  @spec snapshot_identity(report()) :: String.t() | nil
  def snapshot_identity(report) when is_map(report) do
    case Map.get(report, "provenance") do
      %{"snapshot" => %{"identity" => identity}} -> identity
      _ -> nil
    end
  end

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
    canonical = maybe_attach_provenance(report, canonical)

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
  Derives canonical line hit counts from statement hits in `snapshot`.
  A line site's count is the sum of all statement sites on the same file/line.
  """
  @spec derive_line_hits([map()], %{String.t() => non_neg_integer()}) :: %{
          String.t() => non_neg_integer()
        }
  def derive_line_hits(sites, snapshot) when is_list(sites) and is_map(snapshot) do
    sums =
      sites
      |> Enum.filter(&(&1["kind"] == "statement"))
      |> Enum.reduce(%{}, fn statement, acc ->
        hits = Map.get(snapshot, statement["id"], 0)
        Map.update(acc, {statement["file"], statement["line"]}, hits, &(&1 + hits))
      end)

    sites
    |> Enum.filter(&(&1["kind"] == "line"))
    |> Map.new(fn line_site ->
      {line_site["id"], Map.get(sums, {line_site["file"], line_site["line"]}, 0)}
    end)
  end

  @doc """
  Shared report finalizer for fixture sessions and worker/adapter runs.

  Applies finalized `snapshot` counts to all sites (deriving line sites from
  statement hits), builds the canonical report, attaches optional provenance,
  preserves an optional `result`, and marks all metrics `incomplete` with the
  quiescence stderr notice when `active_writers` is non-empty.
  """
  @spec finalize(
          [map()],
          [map()],
          [map()],
          [map()],
          map(),
          %{String.t() => non_neg_integer()},
          keyword()
        ) :: report()
  def finalize(files, sites, unsupported, excluded, completeness, snapshot, opts \\ [])
      when is_list(files) and is_list(sites) and is_list(unsupported) and is_list(excluded) and
             is_map(completeness) and is_map(snapshot) and is_list(opts) do
    unless Keyword.keyword?(opts) do
      raise ArgumentError, "Report.finalize options must be a keyword list"
    end

    unknown = Keyword.keys(opts) -- [:provenance, :result, :active_writers]

    if unknown != [] do
      raise ArgumentError, "unknown Report.finalize options: #{inspect(unknown)}"
    end

    line_hits = derive_line_hits(sites, snapshot)

    finalized_sites =
      Enum.map(sites, fn site ->
        hits =
          case site["kind"] do
            "line" -> Map.get(line_hits, site["id"], 0)
            _ -> Map.get(snapshot, site["id"], 0)
          end

        Map.put(site, "hits", hits)
      end)

    report = build(files, finalized_sites, unsupported, excluded, completeness)

    report =
      case Keyword.fetch(opts, :provenance) do
        {:ok, scope} -> put_provenance(report, scope)
        :error -> report
      end

    report =
      case Keyword.fetch(opts, :result) do
        {:ok, result} -> Map.put(report, "result", result)
        :error -> report
      end

    mark_active_writers(report, Keyword.get(opts, :active_writers, []))
  end

  defp mark_active_writers(report, []), do: report

  defp mark_active_writers(report, pids) when is_list(pids) do
    IO.puts(
      :stderr,
      "Hering evidence marked incomplete: #{length(pids)} active writer process(es) may still record hits after finalization"
    )

    completeness =
      Map.new(~w(line statement function branch condition), fn metric ->
        {metric, "incomplete"}
      end)

    Map.put(report, "completeness", completeness)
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
    extra = keys -- (@report_keys ++ @optional_report_keys)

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

  # --- Provenance and source freshness -----------------------------------

  @doc """
  Verifies a report's source provenance against the current source tree at
  `root`. Returns `:ok` or `{:error, reason}`; never trusts cached JSON alone
  and never falls back to report-relative source coverage.
  """
  @spec verify_sources(report(), Path.t()) :: :ok | {:error, term()}
  def verify_sources(report, root) when is_map(report) and is_binary(root) do
    with {:ok, report, provenance} <- verified_report(report),
         :ok <- verify_instrumentation(provenance),
         :ok <- verify_root(root) do
      verify_scope_sources(report, provenance, root)
    end
  end

  def verify_sources(_report, _root), do: {:error, {:invalid_root, :not_a_directory}}

  @doc """
  Verifies a report against an explicit immutable snapshot identity without
  reading a source tree.
  """
  @spec verify_snapshot(report(), String.t()) :: :ok | {:error, term()}
  def verify_snapshot(report, expected) when is_map(report) and is_binary(expected) do
    with {:ok, _report, provenance} <- verified_report(report),
         :ok <- verify_instrumentation(provenance) do
      actual = provenance["snapshot"]["identity"]

      if actual == expected do
        :ok
      else
        {:error, {:snapshot_mismatch, expected, actual}}
      end
    end
  end

  def verify_snapshot(_report, _expected), do: {:error, {:invalid_snapshot, :not_a_string}}

  defp verified_report(report) do
    try do
      report = validate!(report)

      case Map.fetch(report, "provenance") do
        {:ok, provenance} -> {:ok, report, provenance}
        :error -> {:error, :missing_provenance}
      end
    rescue
      exception in ArgumentError ->
        {:error, {:invalid_report, Exception.message(exception)}}
    end
  end

  defp verify_instrumentation(provenance) do
    expected = instrumentation_identity()

    if provenance["instrumentation"] == expected do
      :ok
    else
      {:error, {:instrumentation_mismatch, provenance["instrumentation"]}}
    end
  end

  defp verify_root(root) do
    if root == "" do
      {:error, {:invalid_root, :empty}}
    else
      root = Path.expand(root)

      case File.lstat(root) do
        {:ok, %{type: :directory}} -> :ok
        {:ok, %{type: :symlink}} -> {:error, {:invalid_root, :symlink}}
        {:ok, %{type: _other}} -> {:error, {:invalid_root, :not_a_directory}}
        {:error, reason} -> {:error, {:invalid_root, reason}}
      end
    end
  end

  defp verify_scope_sources(report, provenance, root) do
    files = Enum.sort_by(report["files"], & &1["path"])
    expected = Map.new(files, &{&1["path"], &1["sha256"]})
    scope = provenance["scope"]
    root = Path.expand(root)

    case scope["mode"] do
      "files" ->
        verify_manifest_files(root, scope["files"], expected)

      "roots" ->
        case scan_scope_roots(root, scope["roots"], scope["extensions"], scope["exclusions"]) do
          {:ok, scanned} -> compare_scanned(root, scanned, expected)
          {:error, _reason} = error -> error
        end
    end
  end

  defp verify_manifest_files(root, scope_files, expected) do
    Enum.reduce_while(scope_files, :ok, fn rel, :ok ->
      case verify_file_hash(root, rel, Map.fetch!(expected, rel)) do
        :ok -> {:cont, :ok}
        {:error, _reason} = error -> {:halt, error}
      end
    end)
  end

  defp compare_scanned(root, scanned, expected) do
    scanned_set = MapSet.new(scanned)
    expected_set = MapSet.new(Map.keys(expected))

    cond do
      extra = scanned_set |> MapSet.difference(expected_set) |> Enum.sort() |> List.first() ->
        {:error, {:extra_source, extra}}

      missing = expected_set |> MapSet.difference(scanned_set) |> Enum.sort() |> List.first() ->
        {:error, {:missing_source, missing}}

      true ->
        Enum.reduce_while(Enum.sort(Map.keys(expected)), :ok, fn rel, :ok ->
          case verify_file_hash(root, rel, Map.fetch!(expected, rel)) do
            :ok -> {:cont, :ok}
            {:error, _reason} = error -> {:halt, error}
          end
        end)
    end
  end

  defp verify_file_hash(root, rel, expected_sha) do
    abs = Path.join(root, rel)

    case File.lstat(abs) do
      {:ok, %{type: :symlink}} ->
        {:error, {:symlink_source, rel}}

      {:ok, %{type: :regular}} ->
        case File.read(abs) do
          {:ok, content} ->
            actual = :crypto.hash(:sha256, content) |> Base.encode16(case: :lower)

            if actual == expected_sha do
              :ok
            else
              {:error, {:source_hash_mismatch, rel, expected_sha, actual}}
            end

          {:error, reason} ->
            {:error, {:read_failed, rel, reason}}
        end

      {:ok, _other} ->
        {:error, {:not_regular_file, rel}}

      {:error, :enoent} ->
        {:error, {:missing_source, rel}}

      {:error, reason} ->
        {:error, {:read_failed, rel, reason}}
    end
  end

  defp scan_scope_roots(root, roots, extensions, exclusions) do
    Enum.reduce_while(roots, {:ok, []}, fn scope_root, {:ok, acc} ->
      case scan_dir(root, scope_root, extensions, exclusions) do
        {:ok, found} -> {:cont, {:ok, acc ++ found}}
        {:error, _reason} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, found} -> {:ok, Enum.uniq(found)}
      error -> error
    end
  end

  defp scan_dir(root, rel_dir, extensions, exclusions) do
    abs = Path.join(root, rel_dir)

    case File.lstat(abs) do
      {:ok, %{type: :symlink}} ->
        {:error, {:symlink_source, rel_dir}}

      {:ok, %{type: :directory}} ->
        case File.ls(abs) do
          {:ok, names} ->
            Enum.reduce_while(Enum.sort(names), {:ok, []}, fn name, {:ok, acc} ->
              rel = if rel_dir == "", do: name, else: rel_dir <> "/" <> name

              if excluded_path?(rel, exclusions) do
                {:cont, {:ok, acc}}
              else
                case File.lstat(Path.join(root, rel)) do
                  {:ok, %{type: :symlink}} ->
                    {:halt, {:error, {:symlink_source, rel}}}

                  {:ok, %{type: :directory}} ->
                    case scan_dir(root, rel, extensions, exclusions) do
                      {:ok, found} -> {:cont, {:ok, acc ++ found}}
                      {:error, _reason} = error -> {:halt, error}
                    end

                  {:ok, %{type: :regular}} ->
                    if Path.extname(name) in extensions do
                      {:cont, {:ok, acc ++ [rel]}}
                    else
                      {:cont, {:ok, acc}}
                    end

                  {:ok, _other} ->
                    {:cont, {:ok, acc}}

                  {:error, reason} ->
                    {:halt, {:error, {:read_failed, rel, reason}}}
                end
              end
            end)

          {:error, reason} ->
            {:error, {:read_failed, rel_dir, reason}}
        end

      {:ok, _other} ->
        {:error, {:not_a_directory, rel_dir}}

      {:error, :enoent} ->
        {:error, {:missing_scope_root, rel_dir}}

      {:error, reason} ->
        {:error, {:read_failed, rel_dir, reason}}
    end
  end

  defp excluded_path?(rel, exclusions) do
    Enum.any?(exclusions, fn exclusion ->
      path = exclusion["path"]
      rel == path or String.starts_with?(rel, path <> "/")
    end)
  end

  defp maybe_attach_provenance(report, canonical) do
    case Map.fetch(report, "provenance") do
      {:ok, provenance} ->
        Map.put(canonical, "provenance", normalize_provenance!(provenance, canonical["files"]))

      :error ->
        canonical
    end
  end

  defp build_provenance(files, scope, opts) do
    files = normalize_files(files) |> Enum.sort_by(& &1["path"])
    instrumentation = Keyword.get(opts, :instrumentation, instrumentation_identity())
    scope = normalize_scope!(scope)
    manifest_sha256 = sha256_canonical(files)

    identity =
      sha256_canonical(%{
        "files" => files,
        "instrumentation" => instrumentation,
        "scope" => scope
      })

    %{
      "schema_version" => 1,
      "instrumentation" => instrumentation,
      "scope" => scope,
      "snapshot" => %{"manifest_sha256" => manifest_sha256, "identity" => identity}
    }
  end

  defp normalize_provenance!(provenance, files) do
    provenance = stringify_keys(provenance)
    require_exact_keys!(provenance, @provenance_keys, "provenance")

    unless provenance["schema_version"] == 1 do
      raise ArgumentError,
            "invalid provenance schema_version: expected 1, got: #{inspect(provenance["schema_version"])}"
    end

    instrumentation = normalize_instrumentation!(provenance["instrumentation"])
    scope = normalize_scope!(provenance["scope"])
    files = normalize_files(files) |> Enum.sort_by(& &1["path"])
    file_paths = Enum.map(files, & &1["path"])

    if scope["mode"] == "files" and Enum.sort(scope["files"]) != file_paths do
      raise ArgumentError,
            "provenance scope files do not match report files"
    end

    snapshot = provenance["snapshot"]

    unless is_map(snapshot) do
      raise ArgumentError, "invalid provenance snapshot: expected a map"
    end

    snapshot = stringify_keys(snapshot)
    require_exact_keys!(snapshot, ~w(manifest_sha256 identity), "snapshot")
    expected_manifest = sha256_canonical(files)

    expected_identity =
      sha256_canonical(%{
        "files" => files,
        "instrumentation" => instrumentation,
        "scope" => scope
      })

    valid_snapshot? =
      snapshot["manifest_sha256"] == expected_manifest and
        snapshot["identity"] == expected_identity

    unless valid_snapshot? do
      raise ArgumentError, "provenance snapshot does not match report files/config/scope"
    end

    %{
      "schema_version" => 1,
      "instrumentation" => instrumentation,
      "scope" => scope,
      "snapshot" => snapshot
    }
  end

  defp normalize_instrumentation!(instrumentation) when is_map(instrumentation) do
    instrumentation = stringify_keys(instrumentation)
    require_exact_keys!(instrumentation, ~w(name version config), "instrumentation")

    unless is_binary(instrumentation["name"]) and is_binary(instrumentation["version"]) and
             is_map(instrumentation["config"]) do
      raise ArgumentError, "invalid instrumentation identity"
    end

    instrumentation
  end

  defp normalize_instrumentation!(_other) do
    raise ArgumentError, "invalid provenance instrumentation: expected a map"
  end

  defp normalize_scope!(scope) when is_map(scope) do
    scope = stringify_keys(scope)
    unknown = Map.keys(scope) -- @scope_keys

    if unknown != [] do
      raise ArgumentError, "unknown provenance scope keys: #{inspect(Enum.sort(unknown))}"
    end

    mode = Map.get(scope, "mode")
    files = Map.get(scope, "files", [])
    roots = Map.get(scope, "roots", [])
    extensions = Map.get(scope, "extensions", [".ex"])
    exclusions = Map.get(scope, "exclusions", [])

    unless mode in ["files", "roots"] do
      raise ArgumentError, "invalid provenance scope mode: #{inspect(mode)}"
    end

    unless is_list(files) and is_list(roots) and is_list(extensions) and is_list(exclusions) do
      raise ArgumentError, "invalid provenance scope lists"
    end

    Enum.each(files ++ roots, fn path -> validate_path!(path, "scope path") end)

    unless Enum.all?(extensions, &(is_binary(&1) and String.starts_with?(&1, "."))) do
      raise ArgumentError, "invalid provenance extensions: #{inspect(extensions)}"
    end

    exclusions =
      Enum.map(exclusions, fn exclusion ->
        unless is_map(exclusion) do
          raise ArgumentError, "invalid provenance exclusion"
        end

        exclusion = stringify_keys(exclusion)
        require_exact_keys!(exclusion, ~w(path reason), "scope exclusion")
        validate_path!(exclusion["path"], "scope exclusion path")

        unless is_binary(exclusion["reason"]) and exclusion["reason"] != "" do
          raise ArgumentError, "invalid scope exclusion reason"
        end

        exclusion
      end)

    cond do
      mode == "files" and roots != [] ->
        raise ArgumentError, "files provenance scope requires no roots"

      mode == "roots" and (roots == [] or files != []) ->
        raise ArgumentError, "roots provenance scope requires non-empty roots and no files"

      true ->
        %{
          "mode" => mode,
          "files" => Enum.sort(files),
          "roots" => Enum.sort(roots),
          "extensions" => Enum.sort(extensions),
          "exclusions" => Enum.sort_by(exclusions, & &1["path"])
        }
    end
  end

  defp normalize_scope!(other) do
    raise ArgumentError, "invalid provenance scope: expected a map, got: #{inspect(other)}"
  end

  defp sha256_canonical(term) do
    term
    |> canonical_term()
    |> JSON.encode!()
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.encode16(case: :lower)
  end

  defp canonical_term(map) when is_map(map) do
    map
    |> Enum.map(fn {key, value} -> {to_string(key), canonical_term(value)} end)
    |> Enum.sort_by(&elem(&1, 0))
    |> Map.new()
  end

  defp canonical_term(list) when is_list(list), do: Enum.map(list, &canonical_term/1)
  defp canonical_term(other), do: other
end
