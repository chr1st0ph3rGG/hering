# Differential fixture runner for WP26 (standalone; no production changes).
# Runs uninstrumented and instrumented fixtures in separate fresh BEAMs and
# compares semantics, side effects, counts, inventory and strict-gate results
# against expectations.exs.

Code.require_file(Path.join(__DIR__, "runner_lib.exs"))
Code.require_file(Path.join(__DIR__, "expectations.exs"))

expectations =
  Code.eval_file(Path.join(__DIR__, "expectations.exs")) |> elem(0)

out_path =
  case System.argv() do
    [path] -> path
    _ -> System.get_env("HERING_SPIKE_OUT")
  end

fixtures_dir = "experiments/compiler_integration/fixtures"

site_tuple = fn site ->
  {String.to_atom(site["kind"]), site["line"], site["column"], site["outcome"]}
end

inventory = fn data ->
  data.sites
  |> Enum.reject(&(&1["kind"] == "line"))
  |> Enum.map(site_tuple)
  |> Enum.sort()
end

nonzero_hits = fn data ->
  data.sites
  |> Enum.reject(&(&1["kind"] == "line"))
  |> Enum.reject(&(&1["hits"] == 0))
  |> Map.new(fn site -> {site_tuple.(site), site["hits"]} end)
end

unsupported_list = fn data ->
  data.unsupported
  |> Enum.map(fn u -> {String.to_atom(u["kind"]), u["line"], u["column"], u["reason"]} end)
  |> Enum.sort()
end

kind_counts = fn inv ->
  base = %{function: 0, statement: 0, branch: 0, condition: 0}

  Enum.reduce(inv, base, fn {kind, _, _, _}, acc ->
    Map.update(acc, kind, 1, &(&1 + 1))
  end)
end

strict_state = fn strict ->
  case strict do
    :ok -> :ok
    {:error, _} -> :rejected
    _ -> strict
  end
end

inspect_term = fn term -> inspect(term, limit: :infinity, printable_limit: :infinity) end

run_fixture = fn name, spec ->
  scenarios = Map.keys(Map.get(spec, :hits, %{})) |> Enum.sort()
  scenarios = if scenarios == [], do: spec.normative.expected_outcomes |> Map.keys() |> Enum.sort(), else: scenarios

  baseline =
    HeringSpike.Runner.run_case(
      "#{fixtures_dir}/#{name}",
      spec.module,
      scenarios,
      :baseline
    )

  instrumented =
    HeringSpike.Runner.run_case(
      "#{fixtures_dir}/#{name}",
      spec.module,
      scenarios,
      :instrumented
    )

  base_result = baseline.result
  inst_result = instrumented.result
  base_sc = Map.get(base_result, :scenarios, %{})
  inst_sc = Map.get(inst_result, :scenarios, %{})

  scenario_reports =
    Map.new(scenarios, fn scenario ->
      b = Map.get(base_sc, scenario, %{})
      i = Map.get(inst_sc, scenario, %{})

      parity =
        b[:outcome] == i[:outcome] and b[:events] == i[:events] and
          b[:counts] == i[:counts]

      expected_outcome =
        if spec.parity == :pass do
          b[:outcome]
        else
          Map.get(spec.normative.expected_outcomes, scenario)
        end

      {scenario,
       %{
         baseline: %{
           outcome: inspect_term.(b[:outcome]),
           events: inspect_term.(b[:events]),
           counts: inspect_term.(b[:counts]),
           error: b[:start_error] || b[:finish_error]
         },
         instrumented: %{
           outcome: inspect_term.(i[:outcome]),
           events: inspect_term.(i[:events]),
           counts: inspect_term.(i[:counts]),
           error: i[:start_error] || i[:finish_error]
         },
         parity: parity,
         expected_outcome: inspect_term.(expected_outcome),
         baseline_matches_expected: b[:outcome] == expected_outcome
       }}
    end)

  pass_findings =
    if spec.parity == :pass do
      first_inst = inst_sc |> Map.values() |> List.first()

      if is_nil(first_inst) or Map.has_key?(first_inst, :start_error) do
        ["instrumented fixture did not run: #{inspect_term.(Map.get(inst_result, :strict))}"]
      else
        actual_inv = inventory.(first_inst)
        expected_inv = Enum.sort(spec.inventory)
        unsupported = unsupported_list.(first_inst)
        unsupported_ok = unsupported == Enum.sort(spec.unsupported)
        completeness_ok = first_inst.completeness == spec.completeness
        strict_ok = strict_state.(inst_result.strict) == spec.strict

        hit_mismatches =
          Enum.flat_map(scenarios, fn scenario ->
            i = Map.get(inst_sc, scenario, %{})
            actual_hits = if i[:sites], do: nonzero_hits.(i), else: %{}
            expected_hits = Map.get(spec.hits, scenario, %{})

            if actual_hits == expected_hits do
              []
            else
              [
                %{
                  scenario: scenario,
                  missing: expected_hits |> Map.drop(Map.keys(actual_hits)) |> Map.new(fn {k, v} -> {inspect(k), v} end),
                  unexpected: actual_hits |> Map.drop(Map.keys(expected_hits)) |> Map.new(fn {k, v} -> {inspect(k), v} end),
                  different:
                    for {k, v} <- expected_hits,
                        Map.has_key?(actual_hits, k),
                        Map.get(actual_hits, k) != v,
                        into: %{} do
                      {inspect(k), %{expected: v, actual: Map.get(actual_hits, k)}}
                    end
                }
              ]
            end
          end)

        []
        |> then(fn findings ->
          if actual_inv == expected_inv do
            findings
          else
            findings ++
              [
                %{
                  kind: :inventory_mismatch,
                  missing: expected_inv -- actual_inv,
                  unexpected: actual_inv -- expected_inv
                }
              ]
          end
        end)
        |> then(fn findings ->
          if unsupported_ok do
            findings
          else
            findings ++
              [
                %{
                  kind: :unsupported_mismatch,
                  expected: spec.unsupported,
                  actual: unsupported
                }
              ]
          end
        end)
        |> then(fn findings ->
          if completeness_ok,
            do: findings,
            else: findings ++ [%{kind: :completeness_mismatch, expected: spec.completeness, actual: first_inst.completeness}]
        end)
        |> then(fn findings ->
          if strict_ok,
            do: findings,
            else: findings ++ [%{kind: :strict_mismatch, expected: spec.strict, actual: strict_state.(inst_result.strict)}]
        end)
        |> then(fn findings -> findings ++ hit_mismatches end)
      end
    else
      []
    end

  defect_report =
    if spec.parity == :defect do
      n = spec.normative
      first_inst = inst_sc |> Map.values() |> List.first()
      actual_inv = if first_inst && first_inst[:sites], do: inventory.(first_inst), else: []

      base_expected_mismatches =
        Enum.filter(n.expected_outcomes, fn {scenario, expected} ->
          Map.get(base_sc, scenario, %{})[:outcome] != expected
        end)

      inst_expectation_mismatches =
        Enum.filter(n.expected_outcomes, fn {scenario, expected} ->
          Map.get(inst_sc, scenario, %{})[:outcome] != expected
        end)

      findings =
        []
        |> then(fn acc ->
          if base_expected_mismatches == [] do
            acc
          else
            acc ++ [%{kind: :baseline_expectation_mismatch, scenarios: inspect_term.(base_expected_mismatches)}]
          end
        end)
        |> then(fn acc ->
          if inst_expectation_mismatches == [] do
            acc
          else
            acc ++
              [
                %{
                  kind: :semantic_mismatch,
                  scenarios:
                    Map.new(inst_expectation_mismatches, fn {scenario, expected} ->
                      {scenario, %{expected: inspect_term.(expected), actual: inspect_term.(Map.get(inst_sc, scenario, %{})[:outcome])}}
                    end)
                }
              ]
          end
        end)
        |> then(fn acc ->
          cond do
            is_nil(n[:counts]) ->
              acc

            kind_counts.(actual_inv) == n.counts ->
              acc

            true ->
              acc ++ [%{kind: :inventory_count_mismatch, expected: n.counts, actual: kind_counts.(actual_inv)}]
          end
        end)
        |> then(fn acc ->
          cond do
            is_nil(n[:unsupported]) or actual_inv == [] ->
              acc

            true ->
              actual_unsupported = unsupported_list.(first_inst)
              expected = Enum.sort(n.unsupported)

              if actual_unsupported == expected do
                acc
              else
                acc ++
                  [
                    %{
                      kind: :unsupported_mismatch,
                      missing: expected -- actual_unsupported,
                      unexpected: actual_unsupported -- expected
                    }
                  ]
              end
          end
        end)
        |> then(fn acc ->
          cond do
            is_nil(n[:completeness]) -> acc
            first_inst.completeness == n.completeness -> acc
            true -> acc ++ [%{kind: :completeness_mismatch, expected: n.completeness, actual: first_inst.completeness}]
          end
        end)
        |> then(fn acc ->
          cond do
            n[:strict] == :either_ok_or_rejected -> acc
            strict_state.(inst_result.strict) == n[:strict] -> acc
            true -> acc ++ [%{kind: :strict_mismatch, expected: n[:strict], actual: strict_state.(inst_result.strict)}]
          end
        end)
        |> then(fn acc ->
          missing = (n[:required] || []) -- actual_inv
          if missing == [], do: acc, else: acc ++ [%{kind: :required_sites_missing, missing: missing}]
        end)
        |> then(fn acc ->
          case n[:forbidden] do
            {:sites_on_line, line, kinds} ->
              forbidden =
                Enum.filter(actual_inv, fn {kind, site_line, _, _} ->
                  site_line == line and Atom.to_string(kind) in kinds
                end)

              if forbidden == [], do: acc, else: acc ++ [%{kind: :forbidden_sites_present, sites: forbidden}]

            _ ->
              acc
          end
        end)
        |> then(fn acc ->
          forbidden_unsupported = n[:forbidden_unsupported] || []

          if forbidden_unsupported == [] do
            acc
          else
            actual_unsupported = unsupported_list.(first_inst)

            present =
              Enum.filter(actual_unsupported, fn {kind, line, col, _} ->
                Enum.any?(forbidden_unsupported, fn {fk, fl, fc} -> kind == fk and line == fl and col == fc end)
              end)

            if present == [], do: acc, else: acc ++ [%{kind: :forbidden_unsupported_present, entries: present}]
          end
        end)
        |> then(fn acc ->
          if n[:must_account_line] do
            line = n.must_account_line

            accounted_sites =
              Enum.filter(actual_inv, fn {kind, site_line, _, _} ->
                site_line == line and kind in [:branch, :condition]
              end)

            accounted_unsupported =
              Enum.filter(unsupported_list.(first_inst), fn {_kind, site_line, _, _} -> site_line == line end)

            if accounted_sites != [] or accounted_unsupported != [] do
              acc
            else
              acc ++ [%{kind: :unaccounted_runtime_decision, line: line}]
            end
          else
            acc
          end
        end)

      %{
        findings: findings,
        reproduced: findings != [],
        declared_findings: spec.findings,
        actual_counts: kind_counts.(actual_inv),
        unsupported: inspect_term.(unsupported_list.(first_inst)),
        completeness: first_inst.completeness,
        strict: strict_state.(inst_result.strict),
        inventory_size: length(actual_inv)
      }
    else
      nil
    end

  %{
    module: spec.module,
    parity_expected: spec.parity,
    baseline_exit_status: baseline.exit_status,
    instrumented_exit_status: instrumented.exit_status,
    baseline_compile: inspect_term.(Map.get(base_result, :compile)),
    baseline_compile_error: base_result[:compile_error] || base_result[:compile],
    scenarios: scenario_reports,
    pass_findings: pass_findings,
    defect: defect_report,
    outputs: %{
      baseline: String.slice(baseline.output, -2000, 2000),
      instrumented: String.slice(instrumented.output, -2000, 2000)
    }
  }
end

fixture_reports =
  Map.new(expectations, fn {name, spec} ->
    {name, run_fixture.(name, spec)}
  end)

pass_failures =
  Map.new(fixture_reports, fn {name, report} ->
    failures = report.pass_findings

    scenario_failures =
      Enum.filter(report.scenarios, fn {_scenario, data} ->
        data.baseline_matches_expected == false
      end)

    {name, %{fixture_findings: failures, baseline_expectation_failures: scenario_failures}}
  end)

unexpected =
  Map.filter(pass_failures, fn {name, data} ->
    Map.get(expectations, name).parity == :pass and
      (data.fixture_findings != [] or data.baseline_expectation_failures != [])
  end)

unreproduced =
  Map.filter(fixture_reports, fn {_name, report} ->
    report.parity_expected == :defect and
      (is_nil(report.defect) or not report.defect.reproduced)
  end)

report = %{
  runtime: %{
    elixir: System.version(),
    otp_release: System.otp_release(),
    erts: to_string(:erlang.system_info(:version)),
    script: "experiments/compiler_integration/differential.exs",
    fixture_count: map_size(expectations)
  },
  fixtures: fixture_reports,
  summary: %{
    total_fixtures: map_size(expectations),
    pass_fixtures: Enum.count(expectations, fn {_, s} -> s.parity == :pass end),
    defect_fixtures: Enum.count(expectations, fn {_, s} -> s.parity == :defect end),
    unexpected_failures: Map.keys(unexpected),
    unreproduced_defects: Map.keys(unreproduced),
    status: if(map_size(unexpected) == 0 and map_size(unreproduced) == 0, do: "ok", else: "failed")
  }
}

json = report |> HeringSpike.JsonSafe.convert() |> JSON.encode!()

if out_path do
  File.mkdir_p!(Path.dirname(out_path))
  File.write!(out_path, json <> "\n")
end

IO.puts(JSON.encode!(HeringSpike.JsonSafe.convert(report.summary)))

if map_size(unexpected) > 0 or map_size(unreproduced) > 0 do
  IO.puts("UNEXPECTED: #{inspect(Map.keys(unexpected))} (#{inspect(Map.values(unexpected))})")
  IO.puts("UNREPRODUCED: #{inspect(Map.keys(unreproduced))}")
  System.halt(1)
end
