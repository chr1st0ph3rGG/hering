defmodule Hering.Gate do
  @moduledoc """
  Threshold gate evaluation over canonical Hering reports.

  Thresholds are compared using exact integer arithmetic on the rational
  representation of the threshold (decimal strings and floats are converted
  to their exact decimal value), never on rounded percentages. A coverage of
  19/20 passes a 95% threshold exactly; 94999/100000 (94.999%) fails 95%.

  Policy fields (map with atom or string keys):

    * `thresholds` - map of metric name to minimum percent (number or decimal
      string, optional trailing `%`). Every thresholded metric is implicitly
      required.
    * `required` - extra metric names that must be complete even without a
      threshold.
    * `strict_unsupported` - when `true` (default), any entry in the report's
      `unsupported` list fails the gate; when `false`, unsupported entries are
      ignored for non-required metrics (required metrics with unsupported
      entries always fail as incomplete).
    * `allow_zero_denominator` - `false` (default), `true`, a list of metric
      names, or a map of metric name to boolean. Without permission a
      required or thresholded metric with zero eligible sites fails.
    * `source_root` - optional project/source root path; when present, the
      report is verified against the current source tree with
      `Report.verify_sources/2` before policy evaluation.
    * `snapshot` - optional explicit immutable snapshot identity; when present,
      the report provenance identity must match via `Report.verify_snapshot/2`.
    * `require_freshness` - `false` (default); when `true`, either a verified
      `source_root` or a matching `snapshot` identity is required. Stale or
      unverifiable reports fail closed with a `provenance` failure.
    * `require_build_freshness` - `false` (default); when `true`, requires a
      verified `source_root` plus optional report `"build"` metadata matching
      the current trusted build context (runtime, Hering source digest, safe
      lock projection, allowlisted compile config). Missing/unavailable/
      mismatched build evidence fails closed with a `provenance` failure.

  The report is validated through `Hering.Report.validate!/1` before any
  threshold or policy evaluation; malformed or summary-only reports raise
  `ArgumentError` instead of being silently accepted.

  Completeness is fail-closed: a required or thresholded metric must declare
  `"complete"` in the report's `completeness` map. `"incomplete"` or
  `"unknown"` fails the gate even when the supported-site percentage is 100%.
  With `strict_unsupported: true` (default), non-required metrics must also be
  complete; `strict_unsupported: false` relaxes only non-required,
  non-thresholded metrics. Missing/malformed completeness metadata or a
  `"complete"` claim contradicted by unsupported entries is invalid input.

  `evaluate/2` returns `{:ok, result}` when all checks pass and
  `{:error, result}` on gate failure. `result` is a machine-readable map with
  `"passed"`, `"failures"`, `"metrics"`, `"unsupported"` and `"completeness"`.
  Invalid report or policy metadata raises `ArgumentError`.
  """

  alias Hering.Report

  @metric_kinds ~w(line statement function branch condition)

  @spec evaluate(map(), map() | keyword()) :: {:ok, map()} | {:error, map()}
  def evaluate(report, policy) do
    report = Report.validate!(report)
    policy = normalize_policy(policy)
    summary = report["summary"]
    unsupported = report["unsupported"]
    completeness = report["completeness"]

    provenance_result = verify_provenance(report, policy)

    required = MapSet.new(policy.required ++ Map.keys(policy.thresholds))

    unsupported_counts =
      Enum.reduce(unsupported, %{}, fn entry, acc ->
        Map.update(acc, entry["kind"], 1, &(&1 + 1))
      end)

    {metric_results, failures} =
      Enum.reduce(@metric_kinds, {%{}, []}, fn metric, {results, failures} ->
        {result, metric_failures} =
          evaluate_metric(
            metric,
            Map.fetch!(summary, metric),
            Map.fetch!(completeness, metric),
            unsupported_counts,
            MapSet.member?(required, metric),
            Map.get(policy.thresholds, metric),
            policy
          )

        {Map.put(results, metric, result), failures ++ metric_failures}
      end)

    provenance_failures =
      case provenance_result do
        :ok ->
          []

        {:error, reason} ->
          [
            %{
              "metric" => "provenance",
              "reason" => provenance_reason(reason),
              "detail" => inspect(reason)
            }
          ]
      end

    failures = failures ++ provenance_failures
    passed? = failures == []

    result = %{
      "passed" => passed?,
      "failures" => failures,
      "metrics" => metric_results,
      "unsupported" => length(unsupported),
      "completeness" => completeness
    }

    result =
      if policy.source_root != nil or policy.snapshot != nil or policy.require_freshness or
           policy.require_build_freshness do
        Map.put(result, "provenance", %{
          "verified" => provenance_result == :ok,
          "failure" => if(match?({:error, _}, provenance_result), do: inspect(provenance_result))
        })
      else
        result
      end

    if passed?, do: {:ok, result}, else: {:error, result}
  end

  defp verify_provenance(report, policy) do
    base_result =
      cond do
        policy.source_root != nil and policy.snapshot != nil ->
          with :ok <- Report.verify_sources(report, policy.source_root),
               :ok <- Report.verify_snapshot(report, policy.snapshot) do
            :ok
          end

        policy.source_root != nil ->
          Report.verify_sources(report, policy.source_root)

        policy.snapshot != nil ->
          Report.verify_snapshot(report, policy.snapshot)

        policy.require_freshness ->
          {:error, :missing_freshness_evidence}

        true ->
          :ok
      end

    case base_result do
      :ok when policy.require_build_freshness ->
        verify_build_freshness(report, policy.source_root)

      other ->
        other
    end
  end

  defp verify_build_freshness(report, source_root) do
    root = Path.expand(source_root)
    expected = Report.build_identity(project_root: root, mix_config: current_project_config(root))
    Report.verify_build(report, expected)
  end

  defp current_project_config(root) do
    try do
      case Mix.Project.project_file() do
        project_file when is_binary(project_file) ->
          if project_file |> Path.expand() |> Path.dirname() == root do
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

  defp provenance_reason(error) do
    case error do
      :missing_provenance -> "missing_provenance"
      :missing_freshness_evidence -> "missing_freshness_evidence"
      :missing_build_identity -> "build_missing"
      {:build_unavailable, _field, _reason} -> "build_unavailable"
      {:build_mismatch, _field} -> "build_mismatch"
      {:invalid_build_identity, _reason} -> "build_unavailable"
      {:instrumentation_mismatch, _} -> "instrumentation_mismatch"
      {:snapshot_mismatch, _, _} -> "snapshot_mismatch"
      {:source_hash_mismatch, _, _, _} -> "source_hash_mismatch"
      {:missing_source, _} -> "missing_source"
      {:extra_source, _} -> "extra_source"
      {:symlink_source, _} -> "symlink_source"
      {:invalid_root, _} -> "invalid_root"
      {:invalid_report, _} -> "invalid_report"
      other -> "source_verification_failed:" <> inspect(other)
    end
  end

  defp evaluate_metric(
         metric,
         entry,
         completeness,
         unsupported_counts,
         required?,
         threshold,
         policy
       ) do
    covered = entry["covered"]
    total = entry["total"]
    percent = entry["percent"]
    unsupported_count = Map.get(unsupported_counts, metric, 0)
    checked? = required? or not is_nil(threshold)
    threshold_rational = if is_nil(threshold), do: nil, else: parse_threshold(threshold)

    {reasons, passed?} =
      cond do
        checked? and (completeness == "incomplete" or unsupported_count > 0) ->
          {["incomplete_metric"], false}

        checked? and completeness == "unknown" ->
          {["unknown_completeness"], false}

        policy.strict_unsupported and unsupported_count > 0 ->
          {["unsupported_coverage"], false}

        policy.strict_unsupported and completeness == "incomplete" ->
          {["incomplete_metric"], false}

        policy.strict_unsupported and completeness == "unknown" ->
          {["unknown_completeness"], false}

        true ->
          check_counts(metric, covered, total, threshold_rational, checked?, policy)
      end

    result = %{
      "covered" => covered,
      "total" => total,
      "percent" => percent,
      "threshold" => threshold,
      "checked" => checked?,
      "completeness" => completeness,
      "passed" => passed?,
      "failures" => reasons
    }

    failures =
      Enum.map(reasons, fn reason ->
        %{
          "metric" => metric,
          "reason" => reason,
          "covered" => covered,
          "total" => total,
          "threshold" => threshold
        }
      end)

    {result, failures}
  end

  defp check_counts(metric, covered, total, threshold_rational, checked?, policy) do
    cond do
      total == 0 and checked? and not allowed_zero?(policy, metric) ->
        {["zero_denominator"], false}

      total == 0 ->
        {[], true}

      not is_nil(threshold_rational) and not meets_threshold?(covered, total, threshold_rational) ->
        {["threshold_not_met"], false}

      true ->
        {[], true}
    end
  end

  defp meets_threshold?(covered, total, {numerator, denominator}) do
    covered * 100 * denominator >= total * numerator
  end

  defp normalize_policy(policy) when is_list(policy) do
    policy |> Map.new() |> normalize_policy()
  end

  defp normalize_policy(policy) when is_map(policy) do
    policy = stringify_keys(policy)
    thresholds = policy |> Map.get("thresholds", %{}) |> stringify_keys()
    required = policy |> Map.get("required", []) |> List.wrap() |> Enum.map(&to_string/1)

    allow_zero = Map.get(policy, "allow_zero_denominator", false)

    unless is_boolean(allow_zero) or is_list(allow_zero) or is_map(allow_zero) do
      raise ArgumentError, "invalid allow_zero_denominator: #{inspect(allow_zero)}"
    end

    strict = Map.get(policy, "strict_unsupported", true)

    unless is_boolean(strict) do
      raise ArgumentError, "invalid strict_unsupported: #{inspect(strict)}"
    end

    source_root = Map.get(policy, "source_root")

    unless is_nil(source_root) or (is_binary(source_root) and source_root != "") do
      raise ArgumentError, "invalid source_root: #{inspect(source_root)}"
    end

    snapshot = Map.get(policy, "snapshot")

    unless is_nil(snapshot) or (is_binary(snapshot) and snapshot != "") do
      raise ArgumentError, "invalid snapshot: #{inspect(snapshot)}"
    end

    require_freshness = Map.get(policy, "require_freshness", false)

    unless is_boolean(require_freshness) do
      raise ArgumentError, "invalid require_freshness: #{inspect(require_freshness)}"
    end

    require_build_freshness = Map.get(policy, "require_build_freshness", false)

    unless is_boolean(require_build_freshness) do
      raise ArgumentError,
            "invalid require_build_freshness: #{inspect(require_build_freshness)}"
    end

    if require_build_freshness and is_nil(source_root) do
      raise ArgumentError, "require_build_freshness requires source_root"
    end

    validate_metric_names!(Map.keys(thresholds) ++ required, "policy")

    %{
      thresholds: thresholds,
      required: required,
      strict_unsupported: strict,
      allow_zero_denominator: allow_zero,
      source_root: source_root,
      snapshot: snapshot,
      require_freshness: require_freshness,
      require_build_freshness: require_build_freshness
    }
  end

  defp normalize_policy(other) do
    raise ArgumentError, "policy must be a map or keyword list, got: #{inspect(other)}"
  end

  defp allowed_zero?(policy, metric) do
    case policy.allow_zero_denominator do
      true -> true
      false -> false
      list when is_list(list) -> metric in Enum.map(list, &to_string/1)
      map when is_map(map) -> Map.get(stringify_keys(map), metric) == true
      _ -> false
    end
  end

  defp validate_metric_names!(names, label) do
    unknown = Enum.reject(names, &(&1 in @metric_kinds))

    if unknown != [] do
      raise ArgumentError, "unknown metric(s) in #{label}: #{inspect(unknown)}"
    end
  end

  defp stringify_keys(map) when is_map(map) do
    Map.new(map, fn
      {key, value} when is_atom(key) -> {Atom.to_string(key), value}
      {key, value} when is_binary(key) -> {key, value}
      {key, _value} -> raise ArgumentError, "invalid policy key: #{inspect(key)}"
    end)
  end

  defp stringify_keys(other) when is_list(other) do
    other |> Map.new() |> stringify_keys()
  end

  defp stringify_keys(other) do
    raise ArgumentError, "expected a map, got: #{inspect(other)}"
  end

  defp parse_threshold(value) when is_integer(value) and value >= 0, do: {value, 1}

  defp parse_threshold(value) when is_float(value) and value >= 0 do
    value |> :erlang.float_to_binary([:short]) |> parse_decimal()
  end

  defp parse_threshold(value) when is_binary(value) do
    value = value |> String.trim() |> String.trim_trailing("%")
    parse_decimal(value)
  end

  defp parse_threshold(other) do
    raise ArgumentError, "invalid threshold: #{inspect(other)}"
  end

  defp parse_decimal(string) do
    case Regex.run(~r/\A\+?(\d+)(?:\.(\d+))?\z/, string) do
      [_, integer] ->
        {String.to_integer(integer), 1}

      [_, integer, fraction] ->
        scale = String.length(fraction)
        {String.to_integer(integer <> fraction), Integer.pow(10, scale)}

      _ ->
        raise ArgumentError, "invalid threshold: #{inspect(string)}"
    end
  end
end
