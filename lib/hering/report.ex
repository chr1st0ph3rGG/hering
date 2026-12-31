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

  Optional top-level `"build"` metadata (schema version 1) is validated and
  preserved separately from source provenance/snapshot identity; build
  freshness verification is opt-in and does not turn source identity into a
  reproducible-build proof.
  """

  alias Hering.Site

  @schema_version 1
  @report_keys ~w(schema_version files sites unsupported excluded summary completeness)
  @optional_report_keys ~w(result provenance build)
  @provenance_keys ~w(schema_version instrumentation scope snapshot)
  @scope_keys ~w(mode files roots extensions exclusions)
  @summary_keys ~w(covered total percent)
  @completeness_values ~w(complete incomplete unknown)
  @site_keys ~w(id file line column kind outcome hits)
  @location_keys ~w(file line column kind reason)
  @file_keys ~w(path sha256)
  @build_keys ~w(schema_version fingerprint context)
  @build_context_keys ~w(runtime hering lock compile_config)
  @compile_option_allowlist ~w(debug_info docs warnings_as_errors no_warnings ignore_module_conflict verbose relative_paths dump_unused)
  @default_compilers ~w(yecc leex erlang elixir)
  @hex64 ~r/\A[0-9a-f]{64}\z/

  @hering_lib_root Path.expand("..", __DIR__)

  @hering_source_files @hering_lib_root
                       |> Path.join("**/*.ex")
                       |> Path.wildcard()
                       |> Enum.map(&Path.relative_to(&1, @hering_lib_root))
                       |> Enum.sort()

  for rel <- @hering_source_files do
    @external_resource Path.join(@hering_lib_root, rel)
  end

  @hering_code_digest (
                        entries =
                          Enum.map(@hering_source_files, fn rel ->
                            content = File.read!(Path.join(@hering_lib_root, rel))

                            [
                              <<byte_size(rel)::unsigned-big-32, rel::binary>>,
                              <<byte_size(content)::unsigned-big-32, content::binary>>
                            ]
                          end)

                        :crypto.hash(:sha256, IO.iodata_to_binary(entries))
                        |> Base.encode16(case: :lower)
                      )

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
  Instrumentation identity for the owner-approved separate :cover reference
  line backend. The line metric comes directly from an isolated unmodified
  Mix `mix test --cover` run; the four other metrics still come from Hering.
  """
  @spec instrumentation_identity(:separate_cover_reference) :: map()
  def instrumentation_identity(:separate_cover_reference) do
    base = instrumentation_identity()

    Map.update!(base, "config", fn config ->
      config
      |> Map.put("line_backend", "otp_cover_separate_run")
      |> Map.put("line_origin", "isolated_mix_test_cover_reference")
      |> Map.put("test_execution", "separate_isolated_runs_require_equal_results")
    end)
  end

  def instrumentation_identity(other) do
    raise ArgumentError, "unknown instrumentation identity: #{inspect(other)}"
  end

  @doc "All instrumentation identities accepted by provenance verification."
  @spec valid_instrumentation_identities() :: [map()]
  def valid_instrumentation_identities do
    [instrumentation_identity(), instrumentation_identity(:separate_cover_reference)]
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
  Captures a bounded, versioned build-context identity.

  The optional `"build"` report metadata is separate from source provenance:
  it records runtime versions, the resolved Hering source digest, a safe
  dependency-lock projection (present/absent/unavailable distinguished) and an
  allowlisted compile-config digest. No raw lock/config/env/secret values or
  absolute paths are included. Optional capture overrides (`:runtime`,
  `:hering`, `:lock`, `:compile_config`) accept already-shaped context groups
  for deterministic verification/tests.
  """
  @spec build_identity(keyword()) :: map()
  def build_identity(opts \\ []) when is_list(opts) do
    unless Keyword.keyword?(opts) do
      raise ArgumentError, "build_identity options must be a keyword list"
    end

    unknown =
      Keyword.keys(opts) --
        [:project_root, :mix_config, :runtime, :hering, :lock, :compile_config]

    if unknown != [] do
      raise ArgumentError, "unknown build_identity options: #{inspect(unknown)}"
    end

    project_root =
      case Keyword.get(opts, :project_root, File.cwd!()) do
        root when is_binary(root) and root != "" -> Path.expand(root)
        other -> raise ArgumentError, "invalid build project_root: #{inspect(other)}"
      end

    mix_config =
      Keyword.get(opts, :mix_config) || current_project_mix_config(project_root)

    runtime = Keyword.get(opts, :runtime) || runtime_build_context()
    hering = Keyword.get(opts, :hering) || hering_build_context()
    lock = Keyword.get(opts, :lock) || lock_build_context(project_root, mix_config)

    compile_config =
      Keyword.get(opts, :compile_config) || compile_config_build_context(mix_config)

    context =
      normalize_build_context!(%{
        "runtime" => runtime,
        "hering" => hering,
        "lock" => lock,
        "compile_config" => compile_config
      })

    %{
      "schema_version" => 1,
      "fingerprint" => sha256_canonical(context),
      "context" => context
    }
  end

  @doc """
  Attaches normalized optional build metadata to a canonical report without
  changing source provenance or snapshot identity.
  """
  @spec put_build(report(), map()) :: report()
  def put_build(report, build) when is_map(report) and is_map(build) do
    report = validate!(report) |> Map.delete("build")
    Map.put(report, "build", normalize_build_identity!(build))
  end

  @doc false
  @spec normalize_build_identity!(map()) :: map()
  def normalize_build_identity!(build) when is_map(build) do
    build = stringify_keys(build)
    require_exact_keys!(build, @build_keys, "build")

    unless build["schema_version"] == 1 do
      raise ArgumentError,
            "invalid build schema_version: expected integer 1, got: #{inspect(build["schema_version"])}"
    end

    context = normalize_build_context!(build["context"])

    unless is_binary(build["fingerprint"]) and Regex.match?(@hex64, build["fingerprint"]) do
      raise ArgumentError, "invalid build fingerprint: expected 64 lowercase hex characters"
    end

    expected = sha256_canonical(context)

    unless build["fingerprint"] == expected do
      raise ArgumentError, "build fingerprint does not match canonical build context"
    end

    %{"schema_version" => 1, "fingerprint" => expected, "context" => context}
  end

  def normalize_build_identity!(other) do
    raise ArgumentError, "invalid build metadata: expected a map, got: #{inspect(other)}"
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
    canonical = maybe_attach_build(report, canonical)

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
  preserves an optional `result`, and marks metrics `incomplete` with the
  quiescence stderr notice when `active_writers` is non-empty. With `line_sites`
  supplied (separate reference line backend), only statement/function/branch/
  condition are downgraded; legacy finalization marks all five metrics
  incomplete.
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

    unknown =
      Keyword.keys(opts) --
        [:provenance, :result, :active_writers, :build, :line_sites, :instrumentation]

    if unknown != [] do
      raise ArgumentError, "unknown Report.finalize options: #{inspect(unknown)}"
    end

    line_hits = derive_line_hits(sites, snapshot)

    finalized_sites =
      case Keyword.fetch(opts, :line_sites) do
        {:ok, line_sites} when is_list(line_sites) ->
          non_line =
            sites
            |> Enum.reject(&(&1["kind"] == "line"))
            |> Enum.map(fn site -> Map.put(site, "hits", Map.get(snapshot, site["id"], 0)) end)

          non_line ++ line_sites

        :error ->
          Enum.map(sites, fn site ->
            hits =
              case site["kind"] do
                "line" -> Map.get(line_hits, site["id"], 0)
                _ -> Map.get(snapshot, site["id"], 0)
              end

            Map.put(site, "hits", hits)
          end)
      end

    report = build(files, finalized_sites, unsupported, excluded, completeness)

    report =
      case Keyword.fetch(opts, :provenance) do
        {:ok, scope} -> put_provenance(report, scope, Keyword.take(opts, [:instrumentation]))
        :error -> report
      end

    report =
      case Keyword.fetch(opts, :build) do
        {:ok, build} -> put_build(report, build)
        :error -> report
      end

    report =
      case Keyword.fetch(opts, :result) do
        {:ok, result} -> Map.put(report, "result", result)
        :error -> report
      end

    mark_active_writers(
      report,
      Keyword.get(opts, :active_writers, []),
      is_list(Keyword.get(opts, :line_sites))
    )
  end

  defp mark_active_writers(report, [], _line_from_reference?), do: report

  defp mark_active_writers(report, pids, line_from_reference?) when is_list(pids) do
    IO.puts(
      :stderr,
      "Hering evidence marked incomplete: #{length(pids)} active writer process(es) may still record hits after finalization"
    )

    metrics =
      if line_from_reference? do
        ~w(statement function branch condition)
      else
        ~w(line statement function branch condition)
      end

    completeness =
      Map.merge(report["completeness"], Map.new(metrics, fn metric -> {metric, "incomplete"} end))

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

  @doc """
  Verifies optional build metadata against an expected build identity.

  Build verification is separate from source/snapshot freshness. Missing
  legacy build metadata returns `{:error, :missing_build_identity}`;
  unavailable required fields or untracked path dependencies return
  `{:error, {:build_unavailable, field, reason}}`; the first deterministic
  field mismatch returns `{:error, {:build_mismatch, field}}`.
  """
  @spec verify_build(report(), map()) :: :ok | {:error, term()}
  def verify_build(report, expected) when is_map(report) and is_map(expected) do
    with {:ok, report} <- validated_build_report(report),
         {:ok, expected} <- normalized_expected_build(expected) do
      case Map.fetch(report, "build") do
        :error ->
          {:error, :missing_build_identity}

        {:ok, actual} ->
          compare_build_identities(actual, expected)
      end
    end
  end

  def verify_build(_report, _expected), do: {:error, {:invalid_build_identity, :not_a_map}}

  defp validated_build_report(report) do
    {:ok, validate!(report)}
  rescue
    exception in ArgumentError -> {:error, {:invalid_report, Exception.message(exception)}}
  end

  defp normalized_expected_build(expected) do
    {:ok, normalize_build_identity!(expected)}
  rescue
    exception in ArgumentError ->
      {:error, {:invalid_build_identity, Exception.message(exception)}}
  end

  defp compare_build_identities(actual, expected) do
    fields = @build_context_keys

    unavailable =
      Enum.find_value(fields, fn field ->
        actual_group = actual["context"][field]
        expected_group = expected["context"][field]

        cond do
          unavailable_group?(actual_group) ->
            {field, actual_group["reason"]}

          unavailable_group?(expected_group) ->
            {field, expected_group["reason"]}

          field == "lock" and untracked_path_dependencies?(actual_group) ->
            {field, "path_dependencies_untracked"}

          field == "lock" and untracked_path_dependencies?(expected_group) ->
            {field, "path_dependencies_untracked"}

          true ->
            nil
        end
      end)

    case unavailable do
      {field, reason} ->
        {:error, {:build_unavailable, field, reason}}

      nil ->
        mismatch =
          Enum.find(fields, fn field ->
            actual["context"][field] != expected["context"][field]
          end)

        cond do
          mismatch != nil ->
            {:error, {:build_mismatch, mismatch}}

          actual["fingerprint"] != expected["fingerprint"] ->
            {:error, {:build_mismatch, "fingerprint"}}

          true ->
            :ok
        end
    end
  end

  defp unavailable_group?(%{"status" => "unavailable"}), do: true
  defp unavailable_group?(_group), do: false

  defp untracked_path_dependencies?(%{"path_dependencies_untracked" => true}), do: true
  defp untracked_path_dependencies?(_group), do: false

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
    if provenance["instrumentation"] in valid_instrumentation_identities() do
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

  defp maybe_attach_build(report, canonical) do
    case Map.fetch(report, "build") do
      {:ok, build} -> Map.put(canonical, "build", normalize_build_identity!(build))
      :error -> canonical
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

  # --- Build identity capture/normalization --------------------------------

  defp normalize_build_context!(context) when is_map(context) do
    context = stringify_keys(context)
    require_exact_keys!(context, @build_context_keys, "build context")

    %{
      "runtime" => normalize_runtime_build!(context["runtime"]),
      "hering" => normalize_hering_build!(context["hering"]),
      "lock" => normalize_lock_build!(context["lock"]),
      "compile_config" => normalize_compile_build!(context["compile_config"])
    }
  end

  defp normalize_build_context!(other) do
    raise ArgumentError, "invalid build context: expected a map, got: #{inspect(other)}"
  end

  defp normalize_runtime_build!(group) when is_map(group) do
    group = stringify_keys(group)

    case group["status"] do
      "unavailable" ->
        normalize_unavailable_build!(group, "runtime build")

      "available" ->
        require_exact_keys!(
          group,
          ~w(status elixir otp erts mix architecture),
          "runtime build"
        )

        for key <- ~w(elixir otp erts mix architecture) do
          unless is_binary(group[key]) and group[key] != "" do
            raise ArgumentError, "invalid runtime build #{key}: expected non-empty string"
          end
        end

        group

      other ->
        raise ArgumentError, "invalid runtime build status: #{inspect(other)}"
    end
  end

  defp normalize_runtime_build!(other) do
    raise ArgumentError, "invalid runtime build: expected a map, got: #{inspect(other)}"
  end

  defp normalize_hering_build!(group) when is_map(group) do
    group = stringify_keys(group)

    case group["status"] do
      "unavailable" ->
        normalize_unavailable_build!(group, "hering build")

      "available" ->
        require_exact_keys!(group, ~w(status name version code_sha256), "hering build")

        unless is_binary(group["name"]) and group["name"] != "" and
                 is_binary(group["version"]) and group["version"] != "" do
          raise ArgumentError, "invalid hering build name/version"
        end

        unless is_binary(group["code_sha256"]) and Regex.match?(@hex64, group["code_sha256"]) do
          raise ArgumentError, "invalid hering build code_sha256"
        end

        group

      other ->
        raise ArgumentError, "invalid hering build status: #{inspect(other)}"
    end
  end

  defp normalize_hering_build!(other) do
    raise ArgumentError, "invalid hering build: expected a map, got: #{inspect(other)}"
  end

  defp normalize_lock_build!(group) when is_map(group) do
    group = stringify_keys(group)

    case group["status"] do
      "present" ->
        require_exact_keys!(group, ~w(status sha256 path_dependencies_untracked), "lock build")

        unless is_binary(group["sha256"]) and Regex.match?(@hex64, group["sha256"]) and
                 is_boolean(group["path_dependencies_untracked"]) do
          raise ArgumentError, "invalid present lock build metadata"
        end

        group

      "absent" ->
        require_exact_keys!(group, ~w(status path_dependencies_untracked), "lock build")

        unless is_boolean(group["path_dependencies_untracked"]) do
          raise ArgumentError, "invalid absent lock build metadata"
        end

        group

      "unavailable" ->
        normalize_unavailable_build!(group, "lock build")

      other ->
        raise ArgumentError, "invalid lock build status: #{inspect(other)}"
    end
  end

  defp normalize_lock_build!(other) do
    raise ArgumentError, "invalid lock build: expected a map, got: #{inspect(other)}"
  end

  defp normalize_compile_build!(group) when is_map(group) do
    group = stringify_keys(group)

    case group["status"] do
      "unavailable" ->
        normalize_unavailable_build!(group, "compile_config build")

      "available" ->
        require_exact_keys!(
          group,
          ~w(status sanitizer_version sha256),
          "compile_config build"
        )

        unless group["sanitizer_version"] == 1 and is_binary(group["sha256"]) and
                 Regex.match?(@hex64, group["sha256"]) do
          raise ArgumentError, "invalid available compile_config build metadata"
        end

        group

      other ->
        raise ArgumentError, "invalid compile_config build status: #{inspect(other)}"
    end
  end

  defp normalize_compile_build!(other) do
    raise ArgumentError, "invalid compile_config build: expected a map, got: #{inspect(other)}"
  end

  defp normalize_unavailable_build!(group, label) do
    require_exact_keys!(group, ~w(status reason), label)

    unless group["status"] == "unavailable" and is_binary(group["reason"]) and
             group["reason"] != "" do
      raise ArgumentError, "invalid #{label} unavailable metadata"
    end

    group
  end

  defp runtime_build_context do
    %{
      "status" => "available",
      "elixir" => System.version(),
      "otp" => to_string(System.otp_release()),
      "erts" => to_string(:erlang.system_info(:version)),
      "mix" => mix_build_version(),
      "architecture" => to_string(:erlang.system_info(:system_architecture))
    }
  end

  defp current_project_mix_config(root) do
    try do
      case Mix.Project.project_file() do
        path when is_binary(path) ->
          if path |> Path.expand() |> Path.dirname() == root do
            Mix.Project.config()
          else
            nil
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

  defp mix_build_version do
    case Application.spec(:mix, :vsn) do
      nil -> "unavailable"
      vsn when is_list(vsn) -> List.to_string(vsn)
      vsn when is_binary(vsn) -> vsn
      other -> to_string(other)
    end
  rescue
    _exception -> "unavailable"
  catch
    _kind, _reason -> "unavailable"
  end

  defp hering_build_context do
    version =
      case Application.spec(:hering, :vsn) do
        nil -> nil
        vsn when is_list(vsn) -> List.to_string(vsn)
        vsn when is_binary(vsn) -> vsn
        other -> to_string(other)
      end

    if is_binary(version) and version != "" do
      %{
        "status" => "available",
        "name" => "hering",
        "version" => version,
        "code_sha256" => @hering_code_digest
      }
    else
      %{"status" => "unavailable", "reason" => "version_unavailable"}
    end
  end

  defp compile_config_build_context(nil), do: unavailable_build_context("not_a_mix_project")

  defp compile_config_build_context(config) when is_list(config) or is_map(config) do
    config = if is_list(config), do: Map.new(config), else: config

    with {:ok, compilers} <- normalize_build_compilers(config_value(config, :compilers)),
         {:ok, elixirc_options} <-
           normalize_build_elixirc_options(config_value(config, :elixirc_options)),
         {:ok, erlc_options} <-
           normalize_build_erlc_options(config_value(config, :erlc_options)),
         {:ok, consolidate_protocols} <-
           normalize_build_consolidate(config_value(config, :consolidate_protocols)) do
      normalized = %{
        "compilers" => compilers,
        "elixirc_options" => elixirc_options,
        "erlc_options" => erlc_options,
        "consolidate_protocols" => consolidate_protocols
      }

      %{
        "status" => "available",
        "sanitizer_version" => 1,
        "sha256" => sha256_canonical(normalized)
      }
    else
      {:error, reason} -> unavailable_build_context(reason)
    end
  end

  defp compile_config_build_context(_config), do: unavailable_build_context("invalid_mix_config")

  defp unavailable_build_context(reason) do
    %{"status" => "unavailable", "reason" => reason}
  end

  defp config_value(config, key) do
    case Map.fetch(config, key) do
      {:ok, value} -> value
      :error -> Map.get(config, Atom.to_string(key))
    end
  end

  defp normalize_build_compilers(nil), do: {:ok, @default_compilers}

  defp normalize_build_compilers(compilers) when is_list(compilers) do
    if Enum.all?(compilers, fn compiler ->
         is_atom(compiler) or
           (is_binary(compiler) and compiler != "" and not String.contains?(compiler, "/") and
              not String.contains?(compiler, "\\"))
       end) do
      {:ok, Enum.map(compilers, &to_string/1)}
    else
      {:error, "unsupported_compile_options"}
    end
  end

  defp normalize_build_compilers(_compilers), do: {:error, "unsupported_compile_options"}

  defp normalize_build_elixirc_options(nil), do: {:ok, %{}}

  defp normalize_build_elixirc_options(options) when is_map(options) do
    normalize_build_elixirc_options(Map.to_list(options))
  end

  defp normalize_build_elixirc_options(options) when is_list(options) do
    Enum.reduce_while(options, {:ok, %{}}, fn
      {key, value}, {:ok, acc} when is_atom(key) or is_binary(key) ->
        name = to_string(key)

        if name in @compile_option_allowlist do
          case normalize_compile_option_value(value) do
            {:ok, normalized} -> {:cont, {:ok, Map.put(acc, name, normalized)}}
            :error -> {:halt, {:error, "unsupported_compile_options"}}
          end
        else
          {:halt, {:error, "unsupported_compile_options"}}
        end

      _other, _acc ->
        {:halt, {:error, "unsupported_compile_options"}}
    end)
  end

  defp normalize_build_elixirc_options(_options), do: {:error, "unsupported_compile_options"}

  defp normalize_compile_option_value(value) when is_boolean(value), do: {:ok, value}

  defp normalize_compile_option_value(value) when is_integer(value) or is_float(value),
    do: {:ok, value}

  defp normalize_compile_option_value(value) when is_atom(value) do
    {:ok, %{"atom" => Atom.to_string(value)}}
  end

  defp normalize_compile_option_value(value) when is_list(value) do
    if Enum.all?(value, &(is_atom(&1) or is_boolean(&1))) do
      {:ok, %{"list" => Enum.map(value, &to_string/1)}}
    else
      :error
    end
  end

  defp normalize_compile_option_value(_value), do: :error

  defp normalize_build_erlc_options(nil), do: {:ok, []}
  defp normalize_build_erlc_options([]), do: {:ok, []}

  defp normalize_build_erlc_options(options) when is_list(options) do
    if Enum.all?(options, &is_atom/1) do
      {:ok, Enum.map(options, &to_string/1)}
    else
      {:error, "unsupported_compile_options"}
    end
  end

  defp normalize_build_erlc_options(_options), do: {:error, "unsupported_compile_options"}

  defp normalize_build_consolidate(nil), do: {:ok, %{"status" => "absent"}}

  defp normalize_build_consolidate(value) when is_boolean(value) do
    {:ok, %{"status" => "present", "value" => value}}
  end

  defp normalize_build_consolidate(_value), do: {:error, "unsupported_compile_options"}

  defp lock_build_context(project_root, mix_config) do
    path_untracked = path_dependencies_untracked?(mix_config)
    lock_path = Path.join(project_root, "mix.lock")

    case File.read(lock_path) do
      {:ok, content} ->
        lock_from_content(content, path_untracked)

      {:error, :enoent} ->
        %{"status" => "absent", "path_dependencies_untracked" => path_untracked}

      {:error, _reason} ->
        unavailable_build_context("read_failed")
    end
  end

  defp lock_from_content(content, path_untracked) do
    parsed =
      try do
        Code.string_to_quoted(content)
      rescue
        _exception -> {:error, :parse_failed}
      catch
        _kind, _reason -> {:error, :parse_failed}
      end

    with {:ok, ast} <- parsed,
         {:ok, term} <- safe_ast_to_term(ast),
         {:ok, projection, lock_path_deps?} <- project_lock_term(term) do
      %{
        "status" => "present",
        "sha256" => sha256_canonical(%{"dependencies" => projection}),
        "path_dependencies_untracked" => path_untracked or lock_path_deps?
      }
    else
      {:error, :parse_failed} -> unavailable_build_context("parse_failed")
      _other -> unavailable_build_context("unsupported_lock_format")
    end
  end

  defp safe_ast_to_term(value) when is_atom(value) or is_number(value) or is_binary(value),
    do: {:ok, value}

  defp safe_ast_to_term({:{}, _meta, elements}) when is_list(elements) do
    with {:ok, values} <- safe_ast_list(elements) do
      {:ok, List.to_tuple(values)}
    end
  end

  defp safe_ast_to_term({:%{}, _meta, pairs}) when is_list(pairs) do
    Enum.reduce_while(pairs, {:ok, %{}}, fn
      {key_ast, value_ast}, {:ok, acc} ->
        with {:ok, key} <- safe_ast_to_term(key_ast),
             {:ok, value} <- safe_ast_to_term(value_ast),
             true <- is_binary(key) or (is_atom(key) and key not in [nil, true, false]) do
          {:cont, {:ok, Map.put(acc, to_string(key), value)}}
        else
          _other -> {:halt, {:error, :unsupported}}
        end

      _other, _acc ->
        {:halt, {:error, :unsupported}}
    end)
  end

  defp safe_ast_to_term({left, right}) do
    with {:ok, left_value} <- safe_ast_to_term(left),
         {:ok, right_value} <- safe_ast_to_term(right) do
      {:ok, {left_value, right_value}}
    else
      _other -> {:error, :unsupported}
    end
  end

  defp safe_ast_to_term(list) when is_list(list) do
    safe_ast_list(list)
  end

  defp safe_ast_to_term(_other), do: {:error, :unsupported}

  defp safe_ast_list(list) do
    Enum.reduce_while(list, {:ok, []}, fn item, {:ok, acc} ->
      case safe_ast_to_term(item) do
        {:ok, value} -> {:cont, {:ok, [value | acc]}}
        {:error, _reason} -> {:halt, {:error, :unsupported}}
      end
    end)
    |> case do
      {:ok, values} -> {:ok, Enum.reverse(values)}
      {:error, _reason} -> {:error, :unsupported}
    end
  end

  defp project_lock_term(term) when is_map(term) do
    Enum.reduce_while(Map.to_list(term), {:ok, %{}, false}, fn {name, entry},
                                                               {:ok, acc, path_deps?} ->
      with {:ok, name} <- safe_lock_string(name),
           {:ok, projected, entry_path_deps?} <- project_lock_entry(entry) do
        {:cont, {:ok, Map.put(acc, name, projected), path_deps? or entry_path_deps?}}
      else
        _other -> {:halt, {:error, :unsupported}}
      end
    end)
    |> case do
      {:ok, projection, path_deps?} -> {:ok, projection, path_deps?}
      {:error, _reason} -> {:error, :unsupported}
    end
  end

  defp project_lock_term(_term), do: {:error, :unsupported}

  defp project_lock_entry({:hex, name, version, checksum, managers, deps, repo, inner}) do
    with {:ok, name} <- safe_lock_string(name),
         {:ok, version} <- safe_lock_string(version),
         {:ok, checksum} <- safe_lock_string(checksum),
         {:ok, managers} <- safe_lock_list(managers),
         {:ok, deps} <- safe_lock_list(deps),
         {:ok, repo} <- safe_lock_string(repo),
         {:ok, inner} <- safe_lock_string(inner) do
      {:ok,
       %{
         "type" => "hex",
         "name" => name,
         "version" => version,
         "checksum" => checksum,
         "managers" => managers,
         "deps" => deps,
         "repo" => repo,
         "inner_checksum" => inner
       }, false}
    else
      _other -> {:error, :unsupported}
    end
  end

  defp project_lock_entry({:git, url, sha, opts})
       when is_binary(url) and is_binary(sha) and is_list(opts) do
    submodules =
      case Keyword.fetch(opts, :submodules) do
        {:ok, value} when is_boolean(value) -> {:ok, %{"status" => "present", "value" => value}}
        {:ok, _other} -> :error
        :error -> {:ok, %{"status" => "absent"}}
      end

    case submodules do
      {:ok, submodules} ->
        # URL/options are deliberately excluded (they can carry credentials).
        {:ok, %{"type" => "git", "commit" => sha, "submodules" => submodules}, false}

      :error ->
        {:error, :unsupported}
    end
  end

  defp project_lock_entry({:path, path}) when is_binary(path) do
    {:ok, %{"type" => "path", "content" => "untracked"}, true}
  end

  defp project_lock_entry({:path, path, _opts}) when is_binary(path) do
    {:ok, %{"type" => "path", "content" => "untracked"}, true}
  end

  defp project_lock_entry(_entry), do: {:error, :unsupported}

  defp safe_lock_list(list) when is_list(list) do
    Enum.reduce_while(list, {:ok, []}, fn item, {:ok, acc} ->
      case safe_lock_string(item) do
        {:ok, value} -> {:cont, {:ok, [value | acc]}}
        :error -> {:halt, {:error, :unsupported}}
      end
    end)
    |> case do
      {:ok, values} -> {:ok, Enum.reverse(values)}
      {:error, _reason} -> {:error, :unsupported}
    end
  end

  defp safe_lock_list(_list), do: {:error, :unsupported}

  defp safe_lock_string(value) when is_binary(value) and value != "", do: {:ok, value}

  defp safe_lock_string(value) when is_atom(value) and value not in [nil, true, false],
    do: {:ok, Atom.to_string(value)}

  defp safe_lock_string(_value), do: :error

  defp path_dependencies_untracked?(nil), do: true

  defp path_dependencies_untracked?(config) when is_list(config) or is_map(config) do
    config = if is_list(config), do: Map.new(config), else: config

    case config_value(config, :deps) do
      nil -> false
      deps when is_list(deps) -> Enum.any?(deps, &path_dependency_entry?/1)
      _other -> true
    end
  end

  defp path_dependencies_untracked?(_config), do: true

  defp path_dependency_entry?({_name, opts}) when is_list(opts) do
    Keyword.has_key?(opts, :path)
  end

  defp path_dependency_entry?({_name, opts}) when is_map(opts) do
    Map.has_key?(opts, :path) or Map.has_key?(opts, "path")
  end

  defp path_dependency_entry?(_entry), do: true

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
