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

  `evaluate/2` returns `{:ok, result}` when all checks pass and
  `{:error, result}` on gate failure. `result` is a machine-readable map with
  `"passed"`, `"failures"`, `"metrics"` and `"unsupported"`. Invalid report or
  policy metadata raises `ArgumentError`.
  """

  @metric_kinds ~w(line statement function branch condition)

  @spec evaluate(map(), map() | keyword()) :: {:ok, map()} | {:error, map()}
  def evaluate(report, policy) when is_map(report) do
    policy = normalize_policy(policy)
    summary = fetch_summary!(report)
    unsupported = fetch_unsupported!(report)
    validate_summary_against_sites!(report, summary)

    required = MapSet.new(policy.required ++ Map.keys(policy.thresholds))

    unsupported_counts =
      Enum.reduce(unsupported, %{}, fn entry, acc ->
        kind = entry["kind"]
        Map.update(acc, kind, 1, &(&1 + 1))
      end)

    metrics =
      summary
      |> Map.keys()
      |> Kernel.++(MapSet.to_list(required))
      |> Kernel.++(Map.keys(policy.thresholds))
      |> Kernel.++(Map.keys(unsupported_counts))

    metrics =
      @metric_kinds
      |> Enum.filter(&(&1 in metrics))
      |> Kernel.++(Enum.reject(Enum.uniq(metrics), &(&1 in @metric_kinds)))

    {metric_results, failures} =
      Enum.reduce(metrics, {%{}, []}, fn metric, {results, failures} ->
        {result, metric_failures} =
          evaluate_metric(
            metric,
            summary,
            unsupported_counts,
            MapSet.member?(required, metric),
            Map.get(policy.thresholds, metric),
            policy
          )

        {Map.put(results, metric, result), failures ++ metric_failures}
      end)

    passed? = failures == []

    result = %{
      "passed" => passed?,
      "failures" => failures,
      "metrics" => metric_results,
      "unsupported" => length(unsupported)
    }

    if passed?, do: {:ok, result}, else: {:error, result}
  end

  defp evaluate_metric(metric, summary, unsupported_counts, required?, threshold, policy) do
    entry = Map.get(summary, metric)
    unsupported_count = Map.get(unsupported_counts, metric, 0)
    checked? = required? or not is_nil(threshold)
    threshold_rational = if is_nil(threshold), do: nil, else: parse_threshold(threshold)

    {covered, total, percent} =
      case entry do
        nil -> {nil, nil, nil}
        _ -> summary_counts(metric, entry)
      end

    {reasons, passed?} =
      cond do
        required? and is_nil(entry) ->
          {["incomplete_metric"], false}

        true ->
          cond do
            (required? or not is_nil(threshold)) and unsupported_count > 0 ->
              {["incomplete_metric"], false}

            policy.strict_unsupported and unsupported_count > 0 ->
              {["unsupported_coverage"], false}

            true ->
              check_counts(metric, covered, total, threshold_rational, checked?, policy)
          end
      end

    result = %{
      "covered" => covered,
      "total" => total,
      "percent" => percent,
      "threshold" => threshold,
      "checked" => checked?,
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

  defp summary_counts(metric, entry) when is_map(entry) do
    covered = Map.get(entry, "covered")
    total = Map.get(entry, "total")

    unless is_integer(covered) and covered >= 0 and is_integer(total) and total >= 0 and
             covered <= total do
      raise ArgumentError, "invalid summary entry for #{metric}: #{inspect(entry)}"
    end

    percent = if total == 0, do: nil, else: covered * 100 / total
    {covered, total, percent}
  end

  defp summary_counts(metric, entry) do
    raise ArgumentError, "invalid summary entry for #{metric}: #{inspect(entry)}"
  end

  defp fetch_summary!(report) do
    case Map.get(report, "summary") do
      summary when is_map(summary) -> summary
      other -> raise ArgumentError, "report summary must be a map, got: #{inspect(other)}"
    end
  end

  defp fetch_unsupported!(report) do
    case Map.get(report, "unsupported", []) do
      unsupported when is_list(unsupported) ->
        Enum.each(unsupported, fn entry ->
          unless is_map(entry) and is_binary(entry["kind"]) do
            raise ArgumentError, "invalid unsupported entry: #{inspect(entry)}"
          end
        end)

        unsupported

      other ->
        raise ArgumentError, "report unsupported must be a list, got: #{inspect(other)}"
    end
  end

  # When the report carries its canonical site inventory, the derived summary
  # must agree with it. This kills reports with a fabricated denominator or
  # altered hit totals before any threshold comparison runs.
  defp validate_summary_against_sites!(report, summary) do
    case Map.fetch(report, "sites") do
      {:ok, sites} when is_list(sites) ->
        computed = summarize_sites!(sites)

        Enum.each(summary, fn {metric, entry} ->
          case Map.fetch(computed, metric) do
            {:ok, expected} ->
              validate_summary_entry!(metric, entry, expected)

            :error ->
              raise ArgumentError,
                    "report summary contains unknown metric #{inspect(metric)}"
          end
        end)

        Enum.each(computed, fn {metric, expected} ->
          if expected["total"] > 0 and not Map.has_key?(summary, metric) do
            raise ArgumentError,
                  "report summary is missing metric #{inspect(metric)} present in sites"
          end
        end)

      _other ->
        :ok
    end
  end

  defp validate_summary_entry!(metric, entry, expected) when is_map(entry) do
    covered = Map.get(entry, "covered")
    total = Map.get(entry, "total")

    unless covered == expected["covered"] and total == expected["total"] do
      raise ArgumentError,
            "report summary for #{metric} is inconsistent with sites: " <>
              "summary=#{inspect(entry)}, sites=#{inspect(expected)}"
    end

    case Map.fetch(entry, "percent") do
      {:ok, percent} ->
        expected_percent = expected["percent"]

        same? =
          cond do
            is_nil(percent) or is_nil(expected_percent) ->
              is_nil(percent) and is_nil(expected_percent)

            is_number(percent) and is_number(expected_percent) ->
              abs(percent - expected_percent) < 1.0e-9

            true ->
              false
          end

        unless same? do
          raise ArgumentError,
                "report summary percent for #{metric} is inconsistent with sites"
        end

      :error ->
        :ok
    end
  end

  defp validate_summary_entry!(metric, entry, _expected) do
    raise ArgumentError, "invalid summary entry for #{metric}: #{inspect(entry)}"
  end

  defp summarize_sites!(sites) do
    counts =
      Enum.reduce(sites, Map.new(@metric_kinds, &{&1, {0, 0}}), fn site, acc ->
        case site do
          %{"kind" => kind, "hits" => hits}
          when is_binary(kind) and is_integer(hits) and hits >= 0 ->
            unless kind in @metric_kinds do
              raise ArgumentError, "invalid site kind in report sites: #{inspect(kind)}"
            end

            {covered, total} = Map.fetch!(acc, kind)
            covered = if hits > 0, do: covered + 1, else: covered
            Map.put(acc, kind, {covered, total + 1})

          other ->
            raise ArgumentError, "invalid site entry in report: #{inspect(other)}"
        end
      end)

    Map.new(@metric_kinds, fn kind ->
      {covered, total} = Map.fetch!(counts, kind)
      percent = if total == 0, do: nil, else: covered * 100 / total
      {kind, %{"covered" => covered, "total" => total, "percent" => percent}}
    end)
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

    validate_metric_names!(Map.keys(thresholds) ++ required, "policy")

    %{
      thresholds: thresholds,
      required: required,
      strict_unsupported: strict,
      allow_zero_denominator: allow_zero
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
