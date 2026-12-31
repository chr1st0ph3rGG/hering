defmodule Mix.Tasks.Hering.Gate do
  @shortdoc "Evaluates a Hering report against coverage thresholds"
  @moduledoc """
  Evaluates a canonical Hering JSON report against a gate policy.

      mix hering.gate --report FILE [options]

  Options:

    * `--min-line`, `--min-statement`, `--min-function`, `--min-branch`,
      `--min-condition` - minimum percent per metric (decimal strings; default
      `95` for every metric)
    * `--allow-zero` - allow required metrics with a zero denominator
    * `--no-strict-unsupported` - do not fail on unsupported entries for
      metrics that are not required
    * `--source-root DIR` - verify the report against the current source tree
      at DIR; require either this or `--snapshot` (strict freshness)
    * `--snapshot ID` - verify the report against an explicit immutable
      snapshot identity; require either this or `--source-root`
    * `--require-build-freshness` - additionally require matching optional
      report `"build"` metadata against the current trusted build context;
      requires `--source-root` and the current Mix project at that root
    * `--json PATH` - write the machine-readable gate result

  Exit codes: `0` gate passed, `3` gate failed (including stale or
  unverifiable provenance), `1` for usage, invalid JSON, invalid report or
  infrastructure errors. Reports are validated as canonical schema-v1 reports
  before policy evaluation; summary-only or malformed reports fail instead of
  producing a result. No result JSON or PASSED line is written for invalid
  input (an existing file at `--json PATH` is removed before processing, and
  consumers should still check the exit status and use a fresh path).
  """

  use Mix.Task

  @threshold_options [
    min_line: "line",
    min_statement: "statement",
    min_function: "function",
    min_branch: "branch",
    min_condition: "condition"
  ]

  @impl Mix.Task
  def run(args) do
    {opts, rest, invalid} =
      OptionParser.parse(args,
        strict: [
          report: :string,
          json: :string,
          allow_zero: :boolean,
          no_strict_unsupported: :boolean,
          source_root: :string,
          snapshot: :string,
          require_build_freshness: :boolean,
          min_line: :string,
          min_statement: :string,
          min_function: :string,
          min_branch: :string,
          min_condition: :string
        ]
      )

    report_path = opts[:report]
    json_path = opts[:json]
    source_root = opts[:source_root]
    snapshot = opts[:snapshot]
    require_build_freshness = Keyword.get(opts, :require_build_freshness, false)

    if invalid != [] or rest != [] or not is_binary(report_path) or
         (is_nil(source_root) and is_nil(snapshot)) or
         (not is_nil(source_root) and source_root == "") or
         (not is_nil(snapshot) and snapshot == "") or
         (require_build_freshness and
            (is_nil(source_root) or source_root == "")) do
      Mix.raise(
        "usage: mix hering.gate --report FILE --source-root DIR | --snapshot ID [--require-build-freshness] [--min-line PCT ...] [--allow-zero] [--json PATH]"
      )
    end

    if is_binary(json_path) do
      validate_output_path!(report_path, json_path)
      _ = File.rm(json_path)
    end

    report = read_report!(report_path)

    thresholds =
      Map.new(@threshold_options, fn {option, metric} ->
        {metric, Keyword.get(opts, option, "95")}
      end)

    policy = %{
      thresholds: thresholds,
      required: Map.keys(thresholds),
      strict_unsupported: not Keyword.get(opts, :no_strict_unsupported, false),
      allow_zero_denominator: Keyword.get(opts, :allow_zero, false),
      source_root: source_root,
      snapshot: snapshot,
      require_freshness: true,
      require_build_freshness: require_build_freshness
    }

    outcome =
      try do
        Hering.Gate.evaluate(report, policy)
      rescue
        exception in ArgumentError ->
          Mix.raise("hering.gate: #{Exception.message(exception)}")
      end

    case outcome do
      {:ok, result} ->
        write_result(json_path, result)
        print_result(result)
        :ok

      {:error, result} ->
        write_result(json_path, result)
        print_result(result)
        exit({:shutdown, 3})
    end
  end

  defp validate_output_path!(report_path, json_path) do
    if Path.expand(json_path) == Path.expand(report_path) do
      Mix.raise("gate JSON output must be separate from the input report")
    end
  end

  defp read_report!(path) do
    body =
      case File.read(path) do
        {:ok, body} -> body
        {:error, reason} -> Mix.raise("could not read report #{path}: #{inspect(reason)}")
      end

    try do
      JSON.decode!(body)
    rescue
      exception -> Mix.raise("invalid report JSON in #{path}: #{Exception.message(exception)}")
    end
  end

  defp write_result(nil, _result), do: :ok

  defp write_result(path, result) do
    case File.write(path, JSON.encode!(result) <> "\n") do
      :ok -> :ok
      {:error, reason} -> Mix.raise("could not write gate result #{path}: #{inspect(reason)}")
    end
  end

  defp print_result(result) do
    status = if result["passed"], do: "PASSED", else: "FAILED"
    Mix.shell().info("Hering gate #{status}")

    result["metrics"]
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.each(fn {metric, entry} ->
      threshold = if entry["threshold"], do: " >= #{entry["threshold"]}%", else: ""
      percent = format_percent(entry["percent"])
      mark = if entry["passed"], do: "ok", else: "FAIL"

      Mix.shell().info(
        "  #{metric}: #{entry["covered"]}/#{entry["total"]} (#{percent}%)#{threshold} " <>
          "completeness=#{entry["completeness"]} #{mark}"
      )
    end)

    Mix.shell().info(
      "  completeness: " <>
        (result["completeness"]
         |> Enum.sort_by(&elem(&1, 0))
         |> Enum.map_join(" ", fn {metric, state} -> "#{metric}=#{state}" end))
    )

    Enum.each(result["failures"], fn failure ->
      Mix.shell().error("  failure: #{failure["metric"]} #{failure["reason"]}")
    end)
  end

  defp format_percent(nil), do: "n/a"
  defp format_percent(percent), do: :erlang.float_to_binary(percent / 1, decimals: 2)
end
